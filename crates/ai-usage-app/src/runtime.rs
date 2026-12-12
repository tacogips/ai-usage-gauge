use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use chrono::{DateTime, NaiveDate, Utc};
use chrono_tz::Tz;
use tokio::sync::{oneshot, Mutex, Notify, RwLock};

use ai_usage_core::aggregation::collector::{
    FetchFuture, MachineCollector, MachineSnapshotFetcher, MachineSnapshotStore, ResetCacheFuture,
};
use ai_usage_core::aggregation::snapshot_service::SnapshotService;
use ai_usage_core::cache::DashboardDirectoryNameStore;
use ai_usage_core::config::{BootstrapLogger, ConfigStore};
use ai_usage_core::dashboard::MachineDashboardRouter;
use ai_usage_core::paths::AppPaths;
use ai_usage_core::pricing::{LiteLlmPricingCache, PricingEngine};
use ai_usage_core::rate_limits::service::RateLimitUsageService;
use ai_usage_core::remote::registry::MachineRegistryStore;
use ai_usage_core::state::StateStore;
use ai_usage_core::types::{
    AppConfiguration, AppState, DirectoryNameLifecycle, MachineDescriptor, MachineKind,
    MachineRegistry, MachineRuntimeReconciler, RateLimitsResponse, ResetCycle,
    SanitizedCollectionError,
};

use crate::control_protocol::{constant_time_eq, probe_control_health, ControlRefreshResponse};
use crate::launch_at_login::{LaunchAtLoginController, LaunchAtLoginState};
use crate::settings_model::{
    apply_settings_toggle_to_state, build_settings_snapshot, SettingsSnapshot,
    SettingsToggleRequest,
};
use crate::state_lock::{
    is_pid_alive, read_control_descriptor, remove_control_descriptor_if_pid, StateFileLock,
};

#[derive(Debug, Default)]
struct MutationAuthority {
    active: bool,
    expected_pid: Option<u32>,
    expected_token: Option<String>,
}

pub struct AppRuntime {
    pub paths: AppPaths,
    pub router: Arc<MachineDashboardRouter>,
    pub collector: Arc<MachineCollector>,
    pub fetcher_state: Arc<RwLock<AppState>>,
    pub snapshot_service: Arc<std::sync::Mutex<SnapshotService>>,
    pub pricing_cache_path: PathBuf,
    pub rate_limits: Option<Arc<RateLimitUsageService>>,
    pub latest_rate_limits: Arc<RwLock<Option<RateLimitsResponse>>>,
    pub state_store: StateStore,
    pub config: AppConfiguration,
    pub tz: Tz,
    pub wake_render: Arc<Notify>,
    pub wake_refresh: Arc<Notify>,
    pub wake_rate_limits: Arc<Notify>,
    mutation_gate: Arc<Mutex<MutationAuthority>>,
    _logger: Option<BootstrapLogger>,
}

pub fn local_timezone() -> Tz {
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

fn local_descriptor_from_registry(reg: &MachineRegistry) -> MachineDescriptor {
    MachineDescriptor {
        id: "local".into(),
        display_name: "Local".into(),
        kind: MachineKind::Local,
        enabled: true,
        ssh: None,
        codex_session_dirs: reg.local_session_sources.codex_session_dirs.clone(),
        claude_config_dirs: reg.local_session_sources.claude_config_dirs.clone(),
        include_default_codex_dir: reg.local_session_sources.include_default_codex_dir,
        include_default_claude_dir: reg.local_session_sources.include_default_claude_dir,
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

struct LiveLocalFetcher {
    service: Arc<std::sync::Mutex<SnapshotService>>,
    state: Arc<RwLock<AppState>>,
    config: AppConfiguration,
    tz: Tz,
}

impl MachineSnapshotFetcher for LiveLocalFetcher {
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
        })
    }
}

/// Exclusive resident startup check under `<state_dir>/state.lock`.
/// Returns `Ok(None)` when a live resident already owns `<state_dir>` (alive PID and
/// authenticated HTTP `200` on `/api/health`). Otherwise returns `Ok(Some(lock))` so the
/// caller can load state, bind its control server, write `control.json`, and activate
/// mutation authority before dropping `lock`.
pub fn try_acquire_resident_ownership(state_dir: &Path) -> Result<Option<StateFileLock>, String> {
    let lock = StateFileLock::acquire(state_dir)?;
    if let Some(desc) = read_control_descriptor(state_dir)? {
        if is_pid_alive(desc.pid) && probe_control_health(desc.port, &desc.token) {
            return Ok(None);
        }
    }
    Ok(Some(lock))
}

/// Builds the full headless `AppRuntime` without any Tauri or GPUI dependency.
pub fn build_runtime(
    paths: &AppPaths,
    tokio_handle: &tokio::runtime::Handle,
) -> Result<Arc<AppRuntime>, String> {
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
        .map_err(|e| format!("failed to load config: {e}"))?;
    let state_store = StateStore::new(paths.state_file.clone());
    let state = state_store
        .load(default_cycle_from_term(&config.default_reset_term))
        .map_err(|e| format!("failed to load state: {e}"))?;
    let mut registry = MachineRegistryStore::new(paths.machines_file.clone())
        .load()
        .map_err(|e| format!("failed to load machine registry: {e}"))?;

    let dir_store = DashboardDirectoryNameStore::new(&paths.dashboard_state_file);
    let mut ids: Vec<String> = registry.machines.iter().map(|m| m.id.clone()).collect();
    ids.push("local".into());
    let _ = dir_store.reconcile_machine_registry(&ids);

    let local_desc = local_descriptor_from_registry(&registry);
    if !registry.machines.iter().any(|m| m.id == "local") {
        registry.machines.insert(0, local_desc.clone());
    }

    let env: HashMap<String, String> = std::env::vars().collect();
    let cache_path = paths
        .aggregation_cache_file_for_machine("local")
        .map_err(|e| format!("failed to resolve local cache path: {e}"))?;
    let tz = local_timezone();
    let pricing_cache_path = paths.litellm_pricing_cache_file.clone();
    let pricing = LiteLlmPricingCache::new(pricing_cache_path.clone()).engine();
    let mut svc = SnapshotService::new(cache_path, pricing, antigravity_root_from_env(&env), env);

    let now = Utc::now();
    let preseeded = svc.load_cached_snapshot(&local_desc, &state, &config, now, tz);
    let snapshot_service = Arc::new(std::sync::Mutex::new(svc));
    let fetcher_state = Arc::new(RwLock::new(state.clone()));

    let fetcher = Arc::new(LiveLocalFetcher {
        service: snapshot_service.clone(),
        state: fetcher_state.clone(),
        config: config.clone(),
        tz,
    });
    let store = MachineSnapshotStore::new();
    let collector = Arc::new(MachineCollector::new(
        store,
        fetcher,
        config.poll_interval_seconds,
    ));

    tokio_handle.block_on(async {
        let _ = collector.reconcile_registry(&registry, 1).await;
        if let Some(snap) = preseeded {
            collector.store.publish_progress("local", snap, now).await;
        }
    });

    let rate_limits = RateLimitUsageService::production(paths).ok().map(|rl| {
        rl.set_command_paths(state.command_paths.clone());
        Arc::new(rl)
    });
    let initial_rate_limits = rate_limits.as_ref().and_then(|rl| rl.cached_snapshot(now));
    let latest_rate_limits = Arc::new(RwLock::new(initial_rate_limits));

    let router = Arc::new(MachineDashboardRouter::new(
        paths.clone(),
        config.clone(),
        state,
        collector.clone(),
        rate_limits.clone(),
        tz,
    ));

    Ok(Arc::new(AppRuntime {
        paths: paths.clone(),
        router,
        collector,
        fetcher_state,
        snapshot_service,
        pricing_cache_path,
        rate_limits,
        latest_rate_limits,
        state_store,
        config,
        tz,
        wake_render: Arc::new(Notify::new()),
        wake_refresh: Arc::new(Notify::new()),
        wake_rate_limits: Arc::new(Notify::new()),
        mutation_gate: Arc::new(Mutex::new(MutationAuthority::default())),
        _logger: Some(logger),
    }))
}

/// Deterministic test constructor accepting an injected `MachineCollector` and `StateStore`.
#[allow(clippy::too_many_arguments)]
pub fn build_test_runtime(
    paths: AppPaths,
    config: AppConfiguration,
    state: AppState,
    collector: Arc<MachineCollector>,
    state_store: StateStore,
    rate_limits: Option<Arc<RateLimitUsageService>>,
    tz: Tz,
) -> Arc<AppRuntime> {
    let fetcher_state = Arc::new(RwLock::new(state.clone()));
    let snapshot_service = Arc::new(std::sync::Mutex::new(SnapshotService::new(
        paths.cache_dir.join("aggregates-local.sqlite3"),
        PricingEngine::new(Default::default()),
        None,
        HashMap::new(),
    )));
    let router = Arc::new(MachineDashboardRouter::new(
        paths.clone(),
        config.clone(),
        state,
        collector.clone(),
        rate_limits.clone(),
        tz,
    ));
    Arc::new(AppRuntime {
        pricing_cache_path: paths.litellm_pricing_cache_file.clone(),
        paths,
        router,
        collector,
        fetcher_state,
        snapshot_service,
        rate_limits,
        latest_rate_limits: Arc::new(RwLock::new(None)),
        state_store,
        config,
        tz,
        wake_render: Arc::new(Notify::new()),
        wake_refresh: Arc::new(Notify::new()),
        wake_rate_limits: Arc::new(Notify::new()),
        mutation_gate: Arc::new(Mutex::new(MutationAuthority::default())),
        _logger: None,
    })
}

impl AppRuntime {
    /// Enables resident mutation authority after `control.json` has been published.
    pub async fn activate_resident_ownership(&self, pid: u32, token: String) {
        let mut auth = self.mutation_gate.lock().await;
        auth.active = true;
        auth.expected_pid = Some(pid);
        auth.expected_token = Some(token);
    }

    /// Returns whether resident mutation authority is currently active.
    pub async fn is_mutation_active(&self) -> bool {
        self.mutation_gate.lock().await.active
    }

    /// Authoritative persist-before-publish Settings toggle mutation.
    /// Strict lock order: `mutation_gate -> state.lock -> router.state / fetcher_state`.
    pub async fn apply_settings_toggle(
        &self,
        req: SettingsToggleRequest,
    ) -> Result<SettingsSnapshot, (u16, &'static str, String)> {
        self.apply_settings_toggle_inner(req, None).await
    }

    /// Test-only hook allowing integration tests to pause an in-flight mutation while holding
    /// `mutation_gate` to deterministically test revoke-before-release shutdown races.
    #[doc(hidden)]
    pub async fn apply_settings_toggle_with_barrier(
        &self,
        req: SettingsToggleRequest,
        entered: oneshot::Sender<()>,
        proceed: oneshot::Receiver<()>,
    ) -> Result<SettingsSnapshot, (u16, &'static str, String)> {
        self.apply_settings_toggle_inner(req, Some((entered, proceed)))
            .await
    }

    async fn apply_settings_toggle_inner(
        &self,
        req: SettingsToggleRequest,
        barrier: Option<(oneshot::Sender<()>, oneshot::Receiver<()>)>,
    ) -> Result<SettingsSnapshot, (u16, &'static str, String)> {
        // 1. Acquire mutation_gate first.
        let auth = self.mutation_gate.lock().await;
        if !auth.active {
            return Err((
                503,
                "resident_shutting_down",
                "Resident is shutting down; setting was not saved.".into(),
            ));
        }

        if let Some((entered, proceed)) = barrier {
            let _ = entered.send(());
            let _ = proceed.await;
        }

        // 2. Acquire state.lock and verify resident still owns control.json.
        let state_lock = StateFileLock::acquire(&self.paths.state_dir).map_err(|e| {
            (
                503,
                "state_lock_failed",
                format!("Could not acquire state lock: {e}"),
            )
        })?;

        if auth.expected_pid.is_some() || auth.expected_token.is_some() {
            let desc = read_control_descriptor(&self.paths.state_dir)
                .map_err(|e| {
                    (
                        503,
                        "ownership_lost",
                        format!("Control descriptor validation failed: {e}"),
                    )
                })?
                .ok_or_else(|| {
                    (
                        503,
                        "ownership_lost",
                        "Control descriptor missing; resident ownership lost.".to_owned(),
                    )
                })?;
            let pid_matches = auth.expected_pid == Some(desc.pid);
            let token_matches = auth.expected_token.as_deref().is_some_and(|expected| {
                constant_time_eq(desc.token.as_bytes(), expected.as_bytes())
            });
            if !pid_matches || !token_matches {
                return Err((
                    503,
                    "ownership_lost",
                    "Resident no longer owns control descriptor.".into(),
                ));
            }
        }

        // 3. Compute candidate state.
        let current = self.router.state.read().await.clone();
        let candidate_opt = apply_settings_toggle_to_state(&current, &req, self.tz, Utc::now())
            .map_err(|msg| (400, "invalid_settings_toggle", msg))?;

        let Some(candidate) = candidate_opt else {
            // "launchAtLogin" toggle does not modify AppState.
            let target = LaunchAtLoginController::status() != LaunchAtLoginState::On;
            let updated_launch = LaunchAtLoginController::set_enabled(target)
                .map_err(|e| (503, "launch_at_login_failed", e))?;
            drop(state_lock);
            drop(auth);
            self.wake_render.notify_one();
            return Ok(build_settings_snapshot(&current, updated_launch));
        };

        // 4. Persist-before-publish: save to disk BEFORE touching router.state or fetcher_state.
        if let Err(err) = self.state_store.save(&candidate) {
            drop(state_lock);
            drop(auth);
            return Err((
                503,
                "state_persist_failed",
                format!("Could not save settings: {err}"),
            ));
        }

        // 5. Commit to live memory (updating both router.state and fetcher_state).
        let cycle_changed = req.kind == "cycle" || candidate.reset_cycle != current.reset_cycle;
        let command_paths_changed =
            req.kind == "commandPath" || candidate.command_paths != current.command_paths;
        {
            *self.router.state.write().await = candidate.clone();
            *self.fetcher_state.write().await = candidate.clone();
        }
        if command_paths_changed {
            if let Some(rl) = &self.rate_limits {
                rl.set_command_paths(candidate.command_paths.clone());
            }
        }

        drop(state_lock);
        drop(auth);

        self.wake_render.notify_one();
        if cycle_changed {
            self.wake_refresh.notify_one();
        }
        if command_paths_changed {
            self.wake_rate_limits.notify_one();
        }

        Ok(build_settings_snapshot(
            &candidate,
            LaunchAtLoginController::status(),
        ))
    }

    /// Revoke-before-release shutdown transition (`GPUI-DESIGN-02`):
    /// 1. Acquire `mutation_gate` (drains any in-flight mutation).
    /// 2. Set `active = false`.
    /// 3. Acquire `state.lock`, remove `control.json` iff PID matches, drop `state.lock`.
    /// 4. Release `mutation_gate`.
    pub async fn revoke_and_release_ownership(&self) {
        let mut auth = self.mutation_gate.lock().await;
        auth.active = false;
        let expected_pid = auth.expected_pid.unwrap_or_else(std::process::id);
        if let Ok(state_lock) = StateFileLock::acquire(&self.paths.state_dir) {
            let _ = remove_control_descriptor_if_pid(&self.paths.state_dir, expected_pid);
            drop(state_lock);
        }
        drop(auth);
    }

    /// Committed coalesced refresh (`GPUI-DESIGN-04`):
    /// Awaits both usage collection and rate-limit refresh before notifying `wake_render`
    /// and returning HTTP `200` (ok), `207` (partial), or `503` (total failure, even if
    /// prior stale snapshots remain cached).
    pub async fn refresh_committed(&self) -> (u16, ControlRefreshResponse) {
        let now = Utc::now();
        let (outcome, rate_limit_result) =
            tokio::join!(self.collector.refresh_all_with_outcomes(None, now), async {
                if let Some(rl) = &self.rate_limits {
                    Some(rl.current().await)
                } else {
                    None
                }
            });

        if let Some(rl_resp) = rate_limit_result {
            *self.latest_rate_limits.write().await = Some(rl_resp);
        }

        self.wake_render.notify_one();

        let refreshed_at = Utc::now();
        let statuses = self.collector.store.statuses().await;
        let machines: Vec<serde_json::Value> = statuses
            .into_iter()
            .filter_map(|s| serde_json::to_value(s).ok())
            .collect();

        let (http_status, status_label) = if outcome.failed.is_empty() {
            (200u16, "ok")
        } else if !outcome.succeeded.is_empty() {
            (207u16, "partial")
        } else if !outcome.attempted.is_empty() {
            (503u16, "failed")
        } else {
            (200u16, "ok")
        };

        (
            http_status,
            ControlRefreshResponse {
                status: status_label.to_owned(),
                refreshed_at,
                succeeded: outcome.succeeded,
                failed: outcome.failed,
                machines,
            },
        )
    }
}
