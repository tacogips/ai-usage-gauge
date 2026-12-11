mod tray_runtime;

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use chrono::{DateTime, NaiveDate, Utc};
use chrono_tz::Tz;
use tauri::{Manager, WindowEvent};
use tokio::sync::Notify;

use ai_usage_core::aggregation::collector::{
    FetchFuture, MachineCollector, MachineSnapshotFetcher, MachineSnapshotStore, ResetCacheFuture,
};
use ai_usage_core::aggregation::snapshot_service::SnapshotService;
use ai_usage_core::cache::DashboardDirectoryNameStore;
use ai_usage_core::config::{BootstrapLogger, ConfigStore};
use ai_usage_core::dashboard::MachineDashboardRouter;
use ai_usage_core::paths::AppPaths;
use ai_usage_core::pricing::{LiteLlmPricingCache, ReqwestPricingTransport};
use ai_usage_core::rate_limits::service::RateLimitUsageService;
use ai_usage_core::remote::registry::MachineRegistryStore;
use ai_usage_core::state::{
    PieChartSelection, RatioTextSelection, ResetWindowCalculator, StateStore,
};
use ai_usage_core::types::{
    AppConfiguration, AppState, DirectoryNameLifecycle, MachineDescriptor, MachineKind,
    MachineRegistry, MachineRuntimeReconciler, PieChartId, ResetCycle, SanitizedCollectionError,
};

use ai_usage_gauge_app::dialogs::{
    build_settings_snapshot, pie_chart_from_key, render_dialog_html, SettingsToggleRequest,
};
use ai_usage_gauge_app::ipc::{dispatch_ipc_request, DashboardIpcRequest, DashboardIpcResponse};
use ai_usage_gauge_app::launch_at_login::{LaunchAtLoginController, LaunchAtLoginState};

pub(crate) struct AppRuntime {
    router: Arc<MachineDashboardRouter>,
    collector: Arc<MachineCollector>,
    fetcher_state: Arc<tokio::sync::RwLock<AppState>>,
    snapshot_service: Arc<std::sync::Mutex<SnapshotService>>,
    pricing_cache_path: PathBuf,
    rate_limits: Option<Arc<RateLimitUsageService>>,
    state_store: StateStore,
    config: AppConfiguration,
    tz: Tz,
    wake_render: Arc<Notify>,
    wake_refresh: Arc<Notify>,
}

#[tauri::command]
async fn dashboard_request(
    window: tauri::WebviewWindow,
    runtime: tauri::State<'_, Arc<AppRuntime>>,
    request: DashboardIpcRequest,
) -> Result<DashboardIpcResponse, String> {
    if window.label() != "main" {
        return Err("Unknown dashboard window".into());
    }
    dispatch_ipc_request(&runtime.router, request).await
}

struct LocalTrayFetcher {
    service: Arc<std::sync::Mutex<SnapshotService>>,
    wake_render: Arc<Notify>,
    state: Arc<tokio::sync::RwLock<AppState>>,
    config: AppConfiguration,
    tz: Tz,
}

impl MachineSnapshotFetcher for LocalTrayFetcher {
    fn fetch<'a>(
        &'a self,
        descriptor: &'a MachineDescriptor,
        desired_from: Option<NaiveDate>,
        now: DateTime<Utc>,
    ) -> FetchFuture<'a> {
        Box::pin(async move {
            if descriptor.kind != MachineKind::Local {
                return Err(SanitizedCollectionError {
                    code: "transport_failed".into(),
                    message: "SSH remote fetch requires configured SSH runner".into(),
                    detail: None,
                    remediation: None,
                });
            }
            let service = self.service.clone();
            let descriptor = descriptor.clone();
            let state = self.state.read().await.clone();
            let config = self.config.clone();
            let tz = self.tz;
            tokio::task::spawn_blocking(move || {
                let mut svc = service
                    .lock()
                    .map_err(|_| "local snapshot service lock poisoned".to_owned())?;
                svc.refresh_local(&descriptor, &state, &config, now, tz, desired_from)
            })
            .await
            .map_err(|e| SanitizedCollectionError {
                code: "cache_failed".into(),
                message: format!("local snapshot task failed: {e}"),
                detail: None,
                remediation: None,
            })?
            .map_err(|msg| SanitizedCollectionError {
                code: "cache_failed".into(),
                message: msg,
                detail: None,
                remediation: None,
            })
        })
    }

    fn reset_cache<'a>(&'a self, machine_id: &'a str) -> ResetCacheFuture<'a> {
        let is_local = machine_id == "local";
        let service = self.service.clone();
        let wake = self.wake_render.clone();
        Box::pin(async move {
            if !is_local {
                return;
            }
            let _ = tokio::task::spawn_blocking(move || {
                if let Ok(mut svc) = service.lock() {
                    svc.reset_cache_state();
                }
            })
            .await;
            wake.notify_one();
        })
    }
}

fn local_timezone() -> Tz {
    iana_time_zone::get_timezone()
        .ok()
        .and_then(|name| name.parse::<Tz>().ok())
        .unwrap_or(chrono_tz::UTC)
}

fn default_cycle_from_term(term: &str) -> ResetCycle {
    match term {
        "hourly" => ResetCycle::Hourly,
        "weekly" => ResetCycle::Weekly,
        "monthly" => ResetCycle::Monthly,
        _ => ResetCycle::Daily,
    }
}

fn antigravity_root_from_env(env: &HashMap<String, String>) -> Option<PathBuf> {
    if let Some(p) = env
        .get("AI_USAGE_GAUGE_ANTIGRAVITY_DIR")
        .or_else(|| env.get("CCUSAGE_GAUGE_ANTIGRAVITY_DIR"))
    {
        let trimmed = p.trim();
        if trimmed.is_empty() {
            return None;
        }
        return Some(PathBuf::from(trimmed));
    }
    env.get("HOME")
        .map(|h| PathBuf::from(h).join(".gemini/antigravity-cli"))
}

fn build_runtime(paths: &AppPaths) -> Result<Arc<AppRuntime>, String> {
    paths.migrate_legacy_if_needed();
    let logger = BootstrapLogger::new(
        paths.log_dir.clone(),
        None,
        "ai-usage-gauge-app",
        Utc::now,
        5 * 1024 * 1024,
        Duration::from_secs(7 * 86_400),
    );
    logger.activate();

    let config = ConfigStore::new(paths.config_file.clone())
        .load_or_create()
        .map_err(|e| e.to_string())?;
    let state_store = StateStore::new(paths.state_file.clone());
    let state = state_store
        .load(default_cycle_from_term(&config.default_reset_term))
        .map_err(|e| e.to_string())?;
    let mut registry = MachineRegistryStore::new(paths.machines_file.clone())
        .load()
        .map_err(|e| e.to_string())?;
    let dir_store = DashboardDirectoryNameStore::new(&paths.dashboard_state_file);
    let mut ids: Vec<String> = registry.machines.iter().map(|m| m.id.clone()).collect();
    ids.push("local".into());
    let _ = dir_store.reconcile_machine_registry(&ids);

    if !registry.machines.iter().any(|m| m.id == "local") {
        registry.machines.insert(
            0,
            MachineDescriptor {
                id: "local".into(),
                display_name: "Local".into(),
                kind: MachineKind::Local,
                enabled: true,
                ssh: None,
                codex_session_dirs: registry.local_session_sources.codex_session_dirs.clone(),
                claude_config_dirs: registry.local_session_sources.claude_config_dirs.clone(),
                include_default_codex_dir: registry.local_session_sources.include_default_codex_dir,
                include_default_claude_dir: registry
                    .local_session_sources
                    .include_default_claude_dir,
            },
        );
    }

    let env: HashMap<String, String> = std::env::vars().collect();
    let cache_path = paths
        .aggregation_cache_file_for_machine("local")
        .map_err(|e| e.to_string())?;
    let tz = local_timezone();
    let store = MachineSnapshotStore::new();
    let wake_render = Arc::new(Notify::new());
    let wake_refresh = Arc::new(Notify::new());
    let initial_pricing =
        LiteLlmPricingCache::new(paths.litellm_pricing_cache_file.clone()).engine();
    let snapshot_service = Arc::new(std::sync::Mutex::new(SnapshotService::new(
        cache_path,
        initial_pricing,
        antigravity_root_from_env(&env),
        env,
    )));
    // Pre-seed SQLite historical cache immediately (< 5ms, zero JSONL I/O) before live scan starts.
    let cached_seed = registry
        .machines
        .iter()
        .find(|m| m.id == "local")
        .and_then(|local_desc| {
            snapshot_service.lock().ok()?.load_cached_snapshot(
                local_desc,
                &state,
                &config,
                Utc::now(),
                tz,
            )
        });
    let fetcher_state = Arc::new(tokio::sync::RwLock::new(state.clone()));
    let fetcher = Arc::new(LocalTrayFetcher {
        service: snapshot_service.clone(),
        wake_render: wake_render.clone(),
        state: fetcher_state.clone(),
        config: config.clone(),
        tz,
    });
    let collector = Arc::new(MachineCollector::new(
        store.clone(),
        fetcher,
        config.poll_interval_seconds,
    ));

    let reg_clone: MachineRegistry = registry;
    let col_clone = collector.clone();
    tauri::async_runtime::block_on(async move {
        let _ = col_clone.reconcile_registry(&reg_clone, 1).await;
        if let Some(seed) = cached_seed {
            store.publish_progress("local", seed, Utc::now()).await;
        }
    });

    let rate_limits = RateLimitUsageService::production(paths).ok().map(Arc::new);
    let router = Arc::new(MachineDashboardRouter::new(
        paths.clone(),
        config.clone(),
        state,
        collector.clone(),
        rate_limits.clone(),
        tz,
    ));

    Ok(Arc::new(AppRuntime {
        router,
        collector,
        fetcher_state,
        snapshot_service,
        pricing_cache_path: paths.litellm_pricing_cache_file.clone(),
        rate_limits,
        state_store,
        config,
        tz,
        wake_render,
        wake_refresh,
    }))
}

fn any_window_visible(app: &tauri::AppHandle) -> bool {
    ["main", "settings"].iter().any(|label| {
        app.get_webview_window(label)
            .and_then(|w| w.is_visible().ok())
            .unwrap_or(false)
    })
}

pub(crate) fn show_dashboard_window(app: &tauri::AppHandle) {
    #[cfg(target_os = "macos")]
    let _ = app.set_activation_policy(tauri::ActivationPolicy::Regular);
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.unminimize();
        let _ = win.show();
        let _ = win.set_focus();
    }
}

fn hide_window_and_update_policy(app: &tauri::AppHandle, label: &str) {
    if let Some(win) = app.get_webview_window(label) {
        let _ = win.hide();
    }
    #[cfg(target_os = "macos")]
    if !any_window_visible(app) {
        let _ = app.set_activation_policy(tauri::ActivationPolicy::Accessory);
    }
}

pub(crate) fn show_settings_window(app: &tauri::AppHandle) {
    #[cfg(target_os = "macos")]
    let _ = app.set_activation_policy(tauri::ActivationPolicy::Regular);
    if let Some(win) = app.get_webview_window("settings") {
        let _ = win.unminimize();
        let _ = win.show();
        let _ = win.set_focus();
        return;
    }
    let url = tauri::WebviewUrl::CustomProtocol(
        "ai-usage-dialog://localhost/settings"
            .parse()
            .expect("valid settings url"),
    );
    if let Ok(win) = tauri::WebviewWindowBuilder::new(app, "settings", url)
        .title("Settings")
        .inner_size(460.0, 620.0)
        .min_inner_size(380.0, 440.0)
        .resizable(true)
        .center()
        .build()
    {
        let app_handle_close = app.clone();
        win.on_window_event(move |event| {
            if let WindowEvent::CloseRequested { api, .. } = event {
                api.prevent_close();
                hide_window_and_update_policy(&app_handle_close, "settings");
            }
        });
        let _ = win.set_focus();
    }
}

async fn apply_settings_toggle(rt: &Arc<AppRuntime>, req: SettingsToggleRequest) -> AppState {
    match req.kind.as_str() {
        "menuUsage" => {
            if let Some(chart_id) = pie_chart_from_key(&req.key) {
                let mut st = rt.router.state.write().await;
                if st.menu_usage_items.contains(&chart_id) {
                    st.menu_usage_items.retain(|id| *id != chart_id);
                } else {
                    st.menu_usage_items.push(chart_id);
                    st.menu_usage_items = PieChartId::menu_usage_cases()
                        .into_iter()
                        .filter(|id| st.menu_usage_items.contains(id))
                        .collect();
                }
                let _ = rt.state_store.save(&st);
                let out = st.clone();
                drop(st);
                rt.wake_render.notify_one();
                return out;
            }
        }
        "menuUsageAll" => {
            let mut st = rt.router.state.write().await;
            st.menu_usage_items = PieChartId::menu_usage_cases();
            let _ = rt.state_store.save(&st);
            let out = st.clone();
            drop(st);
            rt.wake_render.notify_one();
            return out;
        }
        "menuUsageNone" => {
            let mut st = rt.router.state.write().await;
            st.menu_usage_items.clear();
            let _ = rt.state_store.save(&st);
            let out = st.clone();
            drop(st);
            rt.wake_render.notify_one();
            return out;
        }
        "icon" => {
            if let Some(chart_id) = pie_chart_from_key(&req.key) {
                let mut st = rt.router.state.write().await;
                st.menu_bar_pie_charts =
                    PieChartSelection::toggled(chart_id, &st.menu_bar_pie_charts);
                let _ = rt.state_store.save(&st);
                let out = st.clone();
                drop(st);
                rt.wake_render.notify_one();
                return out;
            }
        }
        "ratioCost" => {
            let mut st = rt.router.state.write().await;
            st.menu_bar_show_cost = !st.menu_bar_show_cost;
            let _ = rt.state_store.save(&st);
            let out = st.clone();
            drop(st);
            rt.wake_render.notify_one();
            return out;
        }
        "ratio" => {
            if let Some(chart_id) = pie_chart_from_key(&req.key) {
                let mut st = rt.router.state.write().await;
                if chart_id == PieChartId::Budget {
                    let currently_shown = st.menu_bar_ratio_labels.contains(&PieChartId::Budget)
                        && !st.menu_bar_cost_only;
                    if currently_shown {
                        st.menu_bar_cost_only = true;
                        st.menu_bar_ratio_labels
                            .retain(|id| *id != PieChartId::Budget);
                    } else {
                        st.menu_bar_cost_only = false;
                        if !st.menu_bar_ratio_labels.contains(&PieChartId::Budget) {
                            st.menu_bar_ratio_labels = RatioTextSelection::toggled(
                                PieChartId::Budget,
                                &st.menu_bar_ratio_labels,
                            );
                        }
                    }
                } else {
                    st.menu_bar_ratio_labels =
                        RatioTextSelection::toggled(chart_id, &st.menu_bar_ratio_labels);
                }
                let _ = rt.state_store.save(&st);
                let out = st.clone();
                drop(st);
                rt.wake_render.notify_one();
                return out;
            }
        }
        "cycle" => {
            let next_cycle = match req.key.as_str() {
                "hourly" => Some(ResetCycle::Hourly),
                "daily" => Some(ResetCycle::Daily),
                "weekly" => Some(ResetCycle::Weekly),
                "monthly" => Some(ResetCycle::Monthly),
                _ => None,
            };
            if let Some(cycle) = next_cycle {
                let updated = {
                    let mut st = rt.router.state.write().await;
                    if let Ok(next_state) =
                        ResetWindowCalculator::new(rt.tz).changing(&st, cycle.clone(), Utc::now())
                    {
                        *st = next_state;
                    } else {
                        st.reset_cycle = cycle;
                        st.baseline = None;
                    }
                    let _ = rt.state_store.save(&st);
                    st.clone()
                };
                *rt.fetcher_state.write().await = updated.clone();
                rt.wake_render.notify_one();
                rt.wake_refresh.notify_one();
                return updated;
            }
        }
        "launchAtLogin" => {
            let next = LaunchAtLoginController::status() != LaunchAtLoginState::On;
            let _ = LaunchAtLoginController::set_enabled(next);
            rt.wake_render.notify_one();
        }
        _ => {}
    }
    rt.router.state.read().await.clone()
}

fn main() {
    let mut dashboard_only = false;
    for arg in std::env::args().skip(1) {
        if arg == "--dashboard-only" {
            dashboard_only = true;
        } else {
            eprintln!("Unknown argument: {arg}");
            std::process::exit(2);
        }
    }

    let paths = AppPaths::production();
    let runtime = match build_runtime(&paths) {
        Ok(rt) => rt,
        Err(err) => {
            eprintln!("error: {err}");
            std::process::exit(1);
        }
    };

    let autostart = runtime.config.dashboard_autostart;
    let runtime_for_setup = runtime.clone();
    let runtime_for_protocol = runtime.clone();

    tauri::Builder::default()
        .register_asynchronous_uri_scheme_protocol("ai-usage-dialog", move |_ctx, req, responder| {
            let path = req.uri().path().trim_start_matches('/').to_owned();
            let method = req.method().clone();
            let body = req.into_body();
            let rt = runtime_for_protocol.clone();
            tauri::async_runtime::spawn(async move {
                let response = if path == "api/settings" && method == tauri::http::Method::GET {
                    let st = rt.router.state.read().await.clone();
                    let launch = LaunchAtLoginController::status() == LaunchAtLoginState::On;
                    let payload =
                        serde_json::to_vec(&build_settings_snapshot(&st, launch)).unwrap_or_default();
                    tauri::http::Response::builder()
                        .status(200)
                        .header("Content-Type", "application/json")
                        .body(payload)
                        .unwrap_or_else(|_| tauri::http::Response::new(Vec::new()))
                } else if path == "api/settings/toggle" && method == tauri::http::Method::POST {
                    match serde_json::from_slice::<SettingsToggleRequest>(&body) {
                        Ok(toggle_req) => {
                            let updated = apply_settings_toggle(&rt, toggle_req).await;
                            let launch =
                                LaunchAtLoginController::status() == LaunchAtLoginState::On;
                            let payload =
                                serde_json::to_vec(&build_settings_snapshot(&updated, launch))
                                    .unwrap_or_default();
                            tauri::http::Response::builder()
                                .status(200)
                                .header("Content-Type", "application/json")
                                .body(payload)
                                .unwrap_or_else(|_| tauri::http::Response::new(Vec::new()))
                        }
                        Err(_) => tauri::http::Response::builder()
                            .status(400)
                            .header("Content-Type", "application/json")
                            .body(br#"{"error":"invalid request"}"#.to_vec())
                            .unwrap_or_else(|_| tauri::http::Response::new(Vec::new())),
                    }
                } else {
                    let (ct, html) = render_dialog_html(&path);
                    tauri::http::Response::builder()
                        .status(200)
                        .header("Content-Type", ct)
                        .body(html.into_bytes())
                        .unwrap_or_else(|_| tauri::http::Response::new(Vec::new()))
                };
                responder.respond(response);
            });
        })
        .setup(move |app| {
            app.manage(runtime_for_setup.clone());

            if dashboard_only || autostart {
                show_dashboard_window(app.handle());
            } else {
                #[cfg(target_os = "macos")]
                app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            }

            if let Some(window) = app.get_webview_window("main") {
                if !dashboard_only {
                    let app_handle_close = app.handle().clone();
                    window.on_window_event(move |event| {
                        if let WindowEvent::CloseRequested { api, .. } = event {
                            api.prevent_close();
                            hide_window_and_update_policy(&app_handle_close, "main");
                        }
                    });
                }
            }

            // Refresh LiteLLM model unit prices in the background (ccusage-compatible, 24h cache TTL).
            {
                let pricing_path = runtime_for_setup.pricing_cache_path.clone();
                let svc_ref = runtime_for_setup.snapshot_service.clone();
                let col_ref = runtime_for_setup.collector.clone();
                let wake_ref = runtime_for_setup.wake_render.clone();
                tauri::async_runtime::spawn(async move {
                    let mut pricing_cache = LiteLlmPricingCache::new(pricing_path);
                    let transport = ReqwestPricingTransport::default();
                    let fresh = pricing_cache
                        .refresh(&transport, std::time::SystemTime::now())
                        .await;
                    if !fresh.rates.is_empty() {
                        let changed = svc_ref
                            .lock()
                            .map(|mut svc| {
                                let diff = svc.pricing.rates.len() != fresh.rates.len();
                                svc.pricing = fresh;
                                diff
                            })
                            .unwrap_or(false);
                        if changed {
                            col_ref.refresh_all(None, Utc::now()).await;
                            wake_ref.notify_one();
                        }
                    }
                });
            }

            if !dashboard_only {
                tray_runtime::setup_tray(app, runtime_for_setup.clone())?;
            } else {
                let col = runtime_for_setup.collector.clone();
                tauri::async_runtime::spawn(async move {
                    col.refresh_all(None, Utc::now()).await;
                });
            }

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![dashboard_request])
        .build(tauri::generate_context!())
        .expect("Unable to build AI Usage Gauge")
        .run(|app_handle, event| {
            #[cfg(target_os = "macos")]
            if let tauri::RunEvent::Reopen { .. } = event {
                show_dashboard_window(app_handle);
            }
            let _ = (app_handle, event);
        });
}
