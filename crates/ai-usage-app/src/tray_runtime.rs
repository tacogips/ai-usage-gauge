use ai_usage_core::paths::AppPaths;

pub const VENDOR_SECTIONS_INSERT_INDEX: usize = 5;

#[cfg(target_os = "macos")]
pub fn run_resident_tray(paths: AppPaths) -> Result<(), String> {
    macos::run_resident_tray(paths)
}

#[cfg(not(target_os = "macos"))]
pub fn run_resident_tray(_paths: AppPaths) -> Result<(), String> {
    Err("resident macOS menu-bar tray runtime is only supported on macOS".into())
}

#[cfg(target_os = "macos")]
mod macos {
    use std::cell::RefCell;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    use std::time::{Duration, SystemTime};

    use chrono::Utc;
    use dispatch2::DispatchQueue;
    use muda::{Icon as MenuIcon, IconMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem};
    use objc2::MainThreadMarker;
    use objc2_app_kit::{NSApplication, NSApplicationActivationPolicy};
    use tokio::sync::Mutex;
    use tray_icon::{Icon as TrayIconImage, TrayIcon, TrayIconBuilder};

    use ai_usage_core::paths::AppPaths;
    use ai_usage_core::pricing::{LiteLlmPricingCache, ReqwestPricingTransport};
    use ai_usage_core::types::{DashboardDataDisposition, PieChartId};

    use super::VENDOR_SECTIONS_INSERT_INDEX;
    use crate::child_manager::{ChildManager, UiWindowKind};
    use crate::control_server::{start_control_server, ControlServerHandle};
    use crate::launch_at_login::{LaunchAtLoginController, LaunchAtLoginState};
    use crate::runtime::{build_runtime, try_acquire_resident_ownership, AppRuntime};
    use crate::state_lock::{generate_control_token, write_control_descriptor, ControlDescriptor};
    use crate::tray_icons::{
        render_usage_bar_icon, RenderedTrayIcon, TrayIconRenderer, TrayPresentationDedup,
    };
    use crate::tray_menu::{build_vendor_menu_sections, TrayViewModel};

    const MENU_ID_OPEN_DASHBOARD: &str = "open_dashboard";
    const MENU_ID_REFRESH: &str = "refresh";
    const MENU_ID_SETTINGS: &str = "open_settings";
    const MENU_ID_BUDGET_SUMMARY: &str = "budget_summary";
    const MENU_ID_QUIT: &str = "quit";

    enum DynamicMenuItem {
        Separator(PredefinedMenuItem),
        Text(MenuItem),
        Gauge(IconMenuItem),
    }

    type VendorRowFingerprint = (String, String, Option<u64>);
    type VendorSectionFingerprint = (String, bool, Vec<VendorRowFingerprint>);

    struct MainThreadTrayState {
        tray_icon: TrayIcon,
        menu: Menu,
        budget_summary_item: MenuItem,
        dynamic_items: Vec<DynamicMenuItem>,
        last_budget_summary: String,
        last_vendor_fingerprint: Vec<VendorSectionFingerprint>,
    }

    thread_local! {
        static TRAY_STATE: RefCell<Option<MainThreadTrayState>> = const { RefCell::new(None) };
    }

    struct VendorRowUpdate {
        id_prefix: String,
        label_text: String,
        reset_text: String,
        remaining_bits: Option<u64>,
        bar_icon: RenderedTrayIcon,
    }

    struct VendorSectionUpdate {
        key: String,
        header_text: String,
        needs_login: bool,
        rows: Vec<VendorRowUpdate>,
    }

    struct TrayUiUpdate {
        icon: Option<RenderedTrayIcon>,
        title: Option<String>,
        tooltip: Option<String>,
        budget_summary: String,
        vendor_sections: Vec<VendorSectionUpdate>,
    }

    struct ResidentShutdown {
        started: AtomicBool,
        runtime: Arc<AppRuntime>,
        control_server: Mutex<Option<ControlServerHandle>>,
        child_manager: Arc<ChildManager>,
    }

    impl ResidentShutdown {
        fn trigger(self: &Arc<Self>, tokio_handle: &tokio::runtime::Handle) {
            if self.started.swap(true, Ordering::SeqCst) {
                return;
            }
            let shutdown = self.clone();
            tokio_handle.spawn(async move {
                shutdown.runtime.revoke_and_release_ownership().await;
                if let Some(handle) = shutdown.control_server.lock().await.take() {
                    handle.stop().await;
                }
                let cm = shutdown.child_manager.clone();
                let _ = tokio::task::spawn_blocking(move || cm.terminate_all()).await;
                DispatchQueue::main().exec_async(|| {
                    if let Some(mtm) = MainThreadMarker::new() {
                        let app = NSApplication::sharedApplication(mtm);
                        app.terminate(None);
                    }
                });
            });
        }
    }

    fn init_main_thread_tray(mtm: MainThreadMarker) -> Result<(), String> {
        let app = NSApplication::sharedApplication(mtm);
        app.setActivationPolicy(NSApplicationActivationPolicy::Accessory);

        let menu = Menu::new();
        let open_dashboard =
            MenuItem::with_id(MENU_ID_OPEN_DASHBOARD, "Open dashboard", true, None);
        let refresh = MenuItem::with_id(MENU_ID_REFRESH, "Refresh", true, None);
        let settings = MenuItem::with_id(MENU_ID_SETTINGS, "Settings...", true, None);
        let top_sep = PredefinedMenuItem::separator();
        let budget_summary_item = MenuItem::with_id(
            MENU_ID_BUDGET_SUMMARY,
            "Daily usage unavailable",
            false,
            None,
        );
        let bottom_sep = PredefinedMenuItem::separator();
        let quit = MenuItem::with_id(MENU_ID_QUIT, "Quit", true, None);

        menu.append(&open_dashboard)
            .map_err(|e| format!("failed to append open_dashboard: {e}"))?;
        menu.append(&refresh)
            .map_err(|e| format!("failed to append refresh: {e}"))?;
        menu.append(&settings)
            .map_err(|e| format!("failed to append settings: {e}"))?;
        menu.append(&top_sep)
            .map_err(|e| format!("failed to append top separator: {e}"))?;
        menu.append(&budget_summary_item)
            .map_err(|e| format!("failed to append budget summary: {e}"))?;
        menu.append(&bottom_sep)
            .map_err(|e| format!("failed to append bottom separator: {e}"))?;
        menu.append(&quit)
            .map_err(|e| format!("failed to append quit: {e}"))?;

        let tray_icon = TrayIconBuilder::new()
            .with_menu(Box::new(menu.clone()))
            .with_tooltip("AI Usage Gauge")
            .with_title("$—")
            .with_icon_as_template(true)
            .build()
            .map_err(|e| format!("failed to build TrayIcon: {e}"))?;

        TRAY_STATE.with(|slot| {
            *slot.borrow_mut() = Some(MainThreadTrayState {
                tray_icon,
                menu,
                budget_summary_item,
                dynamic_items: Vec::new(),
                last_budget_summary: "Daily usage unavailable".into(),
                last_vendor_fingerprint: Vec::new(),
            });
        });
        Ok(())
    }

    fn sync_vendor_sections_in_menu(
        state: &mut MainThreadTrayState,
        sections: &[VendorSectionUpdate],
    ) {
        let fingerprint: Vec<VendorSectionFingerprint> = sections
            .iter()
            .map(|s| {
                (
                    s.header_text.clone(),
                    s.needs_login,
                    s.rows
                        .iter()
                        .map(|r| (r.label_text.clone(), r.reset_text.clone(), r.remaining_bits))
                        .collect(),
                )
            })
            .collect();

        if state.last_vendor_fingerprint == fingerprint {
            return;
        }
        state.last_vendor_fingerprint = fingerprint;

        for item in state.dynamic_items.drain(..) {
            match item {
                DynamicMenuItem::Separator(ref sep) => {
                    let _ = state.menu.remove(sep);
                }
                DynamicMenuItem::Text(ref mi) => {
                    let _ = state.menu.remove(mi);
                }
                DynamicMenuItem::Gauge(ref imi) => {
                    let _ = state.menu.remove(imi);
                }
            }
        }

        let mut insert_at = VENDOR_SECTIONS_INSERT_INDEX;
        for section in sections {
            let sep = PredefinedMenuItem::separator();
            let _ = state.menu.insert(&sep, insert_at);
            insert_at += 1;
            state.dynamic_items.push(DynamicMenuItem::Separator(sep));

            let header = MenuItem::with_id(
                format!("vendor_hdr_{}", section.key),
                &section.header_text,
                false,
                None,
            );
            let _ = state.menu.insert(&header, insert_at);
            insert_at += 1;
            state.dynamic_items.push(DynamicMenuItem::Text(header));

            if section.needs_login {
                let login = MenuItem::with_id(
                    format!("login_{}", section.key),
                    "Sign in again…",
                    true,
                    None,
                );
                let _ = state.menu.insert(&login, insert_at);
                insert_at += 1;
                state.dynamic_items.push(DynamicMenuItem::Text(login));
            }

            for row in &section.rows {
                let icon = MenuIcon::from_rgba(
                    row.bar_icon.rgba.clone(),
                    row.bar_icon.width,
                    row.bar_icon.height,
                )
                .ok();
                let gauge = IconMenuItem::with_id(
                    format!("vendor_gauge_{}", row.id_prefix),
                    &row.label_text,
                    false,
                    icon,
                    None,
                );
                let _ = state.menu.insert(&gauge, insert_at);
                insert_at += 1;
                state.dynamic_items.push(DynamicMenuItem::Gauge(gauge));

                let reset = MenuItem::with_id(
                    format!("vendor_reset_{}", row.id_prefix),
                    &row.reset_text,
                    false,
                    None,
                );
                let _ = state.menu.insert(&reset, insert_at);
                insert_at += 1;
                state.dynamic_items.push(DynamicMenuItem::Text(reset));
            }
        }
    }

    fn apply_tray_ui_update(update: TrayUiUpdate) {
        TRAY_STATE.with(|slot| {
            let mut borrow = slot.borrow_mut();
            let Some(state) = borrow.as_mut() else {
                return;
            };

            if let Some(rendered) = update.icon {
                if let Ok(icon) =
                    TrayIconImage::from_rgba(rendered.rgba, rendered.width, rendered.height)
                {
                    let _ = state.tray_icon.set_icon_with_as_template(Some(icon), true);
                }
            }
            if let Some(title) = update.title {
                state.tray_icon.set_title(Some(&title));
            }
            if let Some(tooltip) = update.tooltip {
                let value = (!tooltip.is_empty()).then_some(tooltip.as_str());
                let _ = state.tray_icon.set_tooltip(value);
            }
            if state.last_budget_summary != update.budget_summary {
                state.budget_summary_item.set_text(&update.budget_summary);
                state.last_budget_summary = update.budget_summary;
            }
            sync_vendor_sections_in_menu(state, &update.vendor_sections);
        });
    }

    fn spawn_background_tasks(
        tokio_handle: &tokio::runtime::Handle,
        runtime: Arc<AppRuntime>,
        child_manager: Arc<ChildManager>,
        shutdown: Arc<ResidentShutdown>,
    ) {
        // Task A: Rate-limit poller.
        {
            let rt = runtime.clone();
            tokio_handle.spawn(async move {
                loop {
                    if let Some(rl) = &rt.rate_limits {
                        let resp = rl.current().await;
                        *rt.latest_rate_limits.write().await = Some(resp);
                        rt.wake_render.notify_one();
                    }
                    tokio::select! {
                        _ = tokio::time::sleep(Duration::from_secs(60)) => {}
                        _ = rt.wake_rate_limits.notified() => {}
                    }
                }
            });
        }

        // Task B: Usage collector poller.
        {
            let rt = runtime.clone();
            tokio_handle.spawn(async move {
                loop {
                    rt.collector.refresh_all(None, Utc::now()).await;
                    rt.wake_render.notify_one();
                    let poll_secs = {
                        let st = rt.router.state.read().await;
                        st.refresh_interval_seconds
                            .unwrap_or(rt.config.poll_interval_seconds)
                            .max(1)
                    };
                    tokio::select! {
                        _ = tokio::time::sleep(Duration::from_secs(u64::from(poll_secs))) => {}
                        _ = rt.wake_refresh.notified() => {}
                    }
                }
            });
        }

        // Task C: Non-blocking tray diff renderer.
        {
            let rt = runtime.clone();
            let cm = child_manager.clone();
            tokio_handle.spawn(async move {
                let renderer = TrayIconRenderer::new();
                let mut dedup = TrayPresentationDedup::default();
                loop {
                    let state = rt.router.state.read().await.clone();
                    let rate_limits = rt.latest_rate_limits.read().await.clone();
                    let now = Utc::now();
                    let merged = rt
                        .collector
                        .merged_snapshot(
                            &state,
                            "local",
                            DashboardDataDisposition::Current,
                            now,
                            rt.tz,
                        )
                        .await;
                    let local_snapshot =
                        (!merged.scope.included_machine_ids.is_empty()).then_some(&merged.snapshot);
                    let statuses = rt.collector.store.statuses().await;
                    let error_msg = statuses
                        .iter()
                        .find(|s| s.id == "local")
                        .and_then(|s| s.last_error.as_ref())
                        .map(|e| e.message.clone());

                    let launch_requires_approval =
                        LaunchAtLoginController::status() == LaunchAtLoginState::RequiresApproval;
                    let dashboard_open = cm.is_running(UiWindowKind::Dashboard);
                    let vm = TrayViewModel::build(
                        &state,
                        local_snapshot,
                        rate_limits.as_ref(),
                        error_msg.as_deref(),
                        dashboard_open,
                        rt.config.poll_interval_seconds,
                        launch_requires_approval,
                    );

                    let icon = if dedup.update_icon(&vm.render_state) {
                        renderer.render_strip(&vm.render_state)
                    } else {
                        None
                    };
                    let title = if dedup.update_title(&vm.status_title) {
                        Some(vm.status_title.clone())
                    } else {
                        None
                    };
                    let tooltip = if dedup.update_tooltip(&vm.tooltip) {
                        Some(vm.tooltip.clone())
                    } else {
                        None
                    };

                    let allowed: &[PieChartId] = &state.menu_usage_items;
                    let vendor_sections: Vec<VendorSectionUpdate> =
                        build_vendor_menu_sections(rate_limits.as_ref(), now, rt.tz)
                            .into_iter()
                            .filter_map(|section| {
                                let rows: Vec<VendorRowUpdate> = section
                                    .rows
                                    .into_iter()
                                    .filter(|row| allowed.contains(&row.chart_id))
                                    .map(|row| VendorRowUpdate {
                                        id_prefix: format!("{}_{}", section.key, row.key),
                                        label_text: row.label_text,
                                        reset_text: row.reset_text,
                                        remaining_bits: row.remaining_percent.map(f64::to_bits),
                                        bar_icon: render_usage_bar_icon(row.remaining_percent),
                                    })
                                    .collect();
                                let needs_login = !ai_usage_core::paths::is_sandboxed()
                                    && rate_limits.as_ref().is_some_and(|limits| {
                                        limits.providers.iter().any(|p| {
                                            p.provider == section.provider && p.needs_login()
                                        })
                                    });
                                let selected_icon = state
                                    .menu_bar_pie_charts
                                    .iter()
                                    .any(|id| id.provider() == Some(section.provider));
                                if rows.is_empty() && !(needs_login && selected_icon) {
                                    None
                                } else {
                                    Some(VendorSectionUpdate {
                                        needs_login,
                                        key: section.key.to_owned(),
                                        header_text: section.header_text,
                                        rows,
                                    })
                                }
                            })
                            .collect();

                    let update = TrayUiUpdate {
                        icon,
                        title,
                        tooltip,
                        budget_summary: vm.budget_summary_line,
                        vendor_sections,
                    };
                    DispatchQueue::main().exec_async(move || {
                        apply_tray_ui_update(update);
                    });

                    tokio::select! {
                        _ = rt.wake_render.notified() => {}
                        _ = tokio::time::sleep(Duration::from_secs(30)) => {}
                    }
                }
            });
        }

        // Task D: LiteLLM 24h pricing refresh.
        {
            let rt = runtime.clone();
            tokio_handle.spawn(async move {
                let mut pricing_cache = LiteLlmPricingCache::new(rt.pricing_cache_path.clone());
                loop {
                    let engine = pricing_cache
                        .refresh(&ReqwestPricingTransport::default(), SystemTime::now())
                        .await;
                    if let Ok(mut svc) = rt.snapshot_service.lock() {
                        svc.pricing = engine;
                    }
                    tokio::time::sleep(Duration::from_secs(24 * 3600)).await;
                }
            });
        }

        // Signal watcher: SIGINT / SIGTERM -> unified revoke-before-release shutdown.
        {
            let handle = tokio_handle.clone();
            let shutdown = shutdown.clone();
            tokio_handle.spawn(async move {
                use tokio::signal::unix::{signal, SignalKind};
                let mut sigint = signal(SignalKind::interrupt()).ok();
                let mut sigterm = signal(SignalKind::terminate()).ok();
                tokio::select! {
                    _ = async {
                        if let Some(s) = sigint.as_mut() {
                            s.recv().await;
                        } else {
                            std::future::pending::<()>().await;
                        }
                    } => {}
                    _ = async {
                        if let Some(s) = sigterm.as_mut() {
                            s.recv().await;
                        } else {
                            std::future::pending::<()>().await;
                        }
                    } => {}
                }
                shutdown.trigger(&handle);
            });
        }
    }

    pub fn run_resident_tray(paths: AppPaths) -> Result<(), String> {
        let mtm = MainThreadMarker::new()
            .ok_or_else(|| "resident tray runtime must be started on the main thread".to_owned())?;

        // 1. Exclusive resident ownership check under state.lock.
        let Some(startup_lock) = try_acquire_resident_ownership(&paths.state_dir)? else {
            eprintln!("resident_already_running");
            return Ok(());
        };

        // 2. Build Tokio runtime and AppRuntime.
        let tokio_rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| format!("failed to build Tokio runtime: {e}"))?;
        let runtime = build_runtime(&paths, tokio_rt.handle())?;

        // 3. Bind ephemeral control server, publish control.json, enable mutation authority.
        let token = generate_control_token();
        let control_handle = tokio_rt
            .block_on(start_control_server(runtime.clone(), token.clone()))
            .map_err(|e| format!("failed to start control server: {e}"))?;
        let port = control_handle.port;
        let pid = std::process::id();

        let descriptor = ControlDescriptor {
            pid,
            port,
            token: token.clone(),
            started_at: Utc::now(),
        };
        write_control_descriptor(&paths.state_dir, &descriptor)?;
        tokio_rt.block_on(runtime.activate_resident_ownership(pid, token.clone()));
        drop(startup_lock);

        // 4. Initialize native AppKit tray icon + muda menu on the main thread.
        init_main_thread_tray(mtm)?;

        let child_manager = Arc::new(ChildManager::new());
        let shutdown = Arc::new(ResidentShutdown {
            started: AtomicBool::new(false),
            runtime: runtime.clone(),
            control_server: Mutex::new(Some(control_handle)),
            child_manager: child_manager.clone(),
        });

        // 5. Spawn background Tokio pollers, diff renderer, pricing updater, and signal watcher.
        spawn_background_tasks(
            tokio_rt.handle(),
            runtime.clone(),
            child_manager.clone(),
            shutdown.clone(),
        );

        // 6. Wire native muda menu click handler.
        {
            let cm = child_manager.clone();
            let rt = runtime.clone();
            let sd = shutdown.clone();
            let handle = tokio_rt.handle().clone();
            let token_for_menu = token.clone();
            let login_lock = Arc::new(Mutex::new(()));
            MenuEvent::set_event_handler(Some(move |event: MenuEvent| match event.id.as_ref() {
                MENU_ID_OPEN_DASHBOARD => {
                    let _ = cm.open_or_focus(UiWindowKind::Dashboard, port, &token_for_menu);
                }
                MENU_ID_SETTINGS => {
                    let _ = cm.open_or_focus(UiWindowKind::Settings, port, &token_for_menu);
                }
                MENU_ID_REFRESH => {
                    let rt_refresh = rt.clone();
                    handle.spawn(async move {
                        let _ = rt_refresh.refresh_committed().await;
                    });
                }
                MENU_ID_QUIT => {
                    sd.trigger(&handle);
                }
                id => {
                    if let Some(provider) = crate::vendor_login::provider(id) {
                        if let Ok(guard) = login_lock.clone().try_lock_owned() {
                            let runtime = rt.clone();
                            handle.spawn(async move {
                                let _guard = guard;
                                crate::vendor_login::run(&runtime, provider).await;
                            });
                        }
                    }
                }
            }));
        }

        // 7. Honor dashboard_autostart if enabled.
        if runtime.config.dashboard_autostart {
            let _ = child_manager.open_or_focus(UiWindowKind::Dashboard, port, &token);
        }

        runtime.wake_render.notify_one();

        // 8. Run AppKit event loop until NSApp.terminate(None).
        let app = NSApplication::sharedApplication(mtm);
        app.run();
        Ok(())
    }
}
