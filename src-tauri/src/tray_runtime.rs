use crate::{show_dashboard_window, AppRuntime};
use ai_usage_core::state::{PieChartSelection, RatioTextSelection, ResetWindowCalculator};
use ai_usage_core::types::{PieChartId, RateLimitProvider, ResetCycle};
use ai_usage_gauge_app::launch_at_login::{LaunchAtLoginController, LaunchAtLoginState};
use ai_usage_gauge_app::tray_icons::{TrayIconRenderer, TrayPresentationDedup};
use ai_usage_gauge_app::tray_menu::{format_provider_menu_lines, TrayViewModel};
use chrono::Utc;
use std::sync::Arc;
use std::time::Duration;
use tauri::image::Image;
use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem, Submenu};
use tauri::tray::TrayIconBuilder;
use tauri::Manager;
use tokio::sync::Notify;

fn pie_chart_id_key(id: PieChartId) -> &'static str {
    match id {
        PieChartId::Budget => "budget",
        PieChartId::Claude5h => "claude5h",
        PieChartId::ClaudeWeekly => "claudeWeekly",
        PieChartId::ClaudeCredit => "claudeCredit",
        PieChartId::Codex5h => "codex5h",
        PieChartId::CodexWeekly => "codexWeekly",
        PieChartId::CodexCredit => "codexCredit",
        PieChartId::Gemini5h => "gemini5h",
        PieChartId::GeminiWeekly => "geminiWeekly",
        PieChartId::KiroCredit => "kiroCredit",
    }
}

fn pie_chart_from_key(key: &str) -> Option<PieChartId> {
    match key {
        "budget" => Some(PieChartId::Budget),
        "claude5h" => Some(PieChartId::Claude5h),
        "claudeWeekly" => Some(PieChartId::ClaudeWeekly),
        "codex5h" => Some(PieChartId::Codex5h),
        "codexWeekly" => Some(PieChartId::CodexWeekly),
        "gemini5h" => Some(PieChartId::Gemini5h),
        "geminiWeekly" => Some(PieChartId::GeminiWeekly),
        "kiroCredit" => Some(PieChartId::KiroCredit),
        _ => None,
    }
}

fn pie_chart_menu_label(id: PieChartId) -> &'static str {
    match id {
        PieChartId::Budget => "Budget",
        PieChartId::Claude5h => "Claude Code 5h",
        PieChartId::ClaudeWeekly => "Claude Code weekly",
        PieChartId::ClaudeCredit => "Claude Code credit",
        PieChartId::Codex5h => "Codex 5h",
        PieChartId::CodexWeekly => "Codex weekly",
        PieChartId::CodexCredit => "Codex credit",
        PieChartId::Gemini5h => "Gemini 5h",
        PieChartId::GeminiWeekly => "Gemini weekly",
        PieChartId::KiroCredit => "Kiro credit",
    }
}

pub(crate) fn setup_tray(app: &mut tauri::App, runtime: Arc<AppRuntime>) -> tauri::Result<()> {
    let initial_state = runtime.router.state.blocking_read().clone();
    let startup_now = Utc::now();
    // Load cached rate limits synchronously (< 1ms) so vendor fill gauges and menu lines appear on frame 0.
    let initial_rl = runtime
        .rate_limits
        .as_ref()
        .and_then(|svc| svc.cached_snapshot(startup_now));
    let (init_claude_usage, init_claude_reset) = format_provider_menu_lines(
        initial_rl.as_ref(),
        RateLimitProvider::Claude,
        "Claude Code",
        startup_now,
        runtime.tz,
    );
    let (init_codex_usage, init_codex_reset) = format_provider_menu_lines(
        initial_rl.as_ref(),
        RateLimitProvider::Codex,
        "Codex",
        startup_now,
        runtime.tz,
    );
    let (init_gemini_usage, init_gemini_reset) = format_provider_menu_lines(
        initial_rl.as_ref(),
        RateLimitProvider::Gemini,
        "Gemini",
        startup_now,
        runtime.tz,
    );

    let (init_kiro_usage, init_kiro_reset) = format_provider_menu_lines(
        initial_rl.as_ref(),
        RateLimitProvider::Kiro,
        "Kiro",
        startup_now,
        runtime.tz,
    );

    let summary_item = MenuItem::with_id(
        app,
        "budget_summary",
        "Loading usage...",
        false,
        None::<&str>,
    )?;
    let claude_item = MenuItem::with_id(
        app,
        "provider_claude",
        &init_claude_usage,
        false,
        None::<&str>,
    )?;
    let claude_reset_item = MenuItem::with_id(
        app,
        "provider_claude_reset",
        &init_claude_reset,
        false,
        None::<&str>,
    )?;
    let codex_item = MenuItem::with_id(
        app,
        "provider_codex",
        &init_codex_usage,
        false,
        None::<&str>,
    )?;
    let codex_reset_item = MenuItem::with_id(
        app,
        "provider_codex_reset",
        &init_codex_reset,
        false,
        None::<&str>,
    )?;
    let gemini_item = MenuItem::with_id(
        app,
        "provider_gemini",
        &init_gemini_usage,
        false,
        None::<&str>,
    )?;
    let gemini_reset_item = MenuItem::with_id(
        app,
        "provider_gemini_reset",
        &init_gemini_reset,
        false,
        None::<&str>,
    )?;

    let kiro_item = MenuItem::with_id(app, "provider_kiro", &init_kiro_usage, false, None::<&str>)?;
    let kiro_reset_item = MenuItem::with_id(
        app,
        "provider_kiro_reset",
        &init_kiro_reset,
        false,
        None::<&str>,
    )?;

    // Usage icons submenu: Budget + Claude/Codex/Gemini 5h & weekly meters.
    let checked_icons = initial_state.menu_bar_pie_charts.len();
    let mut icon_check_items: Vec<(PieChartId, CheckMenuItem<tauri::Wry>)> = Vec::new();
    for id in PieChartId::menu_bar_cases() {
        let checked = initial_state.menu_bar_pie_charts.contains(&id);
        let enabled = !(checked && checked_icons <= 1);
        let item = CheckMenuItem::with_id(
            app,
            format!("icon:{}", pie_chart_id_key(id)),
            pie_chart_menu_label(id),
            enabled,
            checked,
            None::<&str>,
        )?;
        icon_check_items.push((id, item));
    }
    let icon_refs: Vec<&dyn tauri::menu::IsMenuItem<tauri::Wry>> = icon_check_items
        .iter()
        .map(|(_, item)| item as &dyn tauri::menu::IsMenuItem<tauri::Wry>)
        .collect();
    let usage_icons_submenu = Submenu::with_items(app, "Usage icons", true, &icon_refs)?;

    // Ratio text submenu: Cost (USD) + per-vendor percentage labels beside icons.
    let ratio_cost_item = CheckMenuItem::with_id(
        app,
        "ratio:cost",
        "Cost (USD)",
        true,
        initial_state.menu_bar_show_cost,
        None::<&str>,
    )?;
    let ratio_sep = PredefinedMenuItem::separator(app)?;
    let mut ratio_check_items: Vec<(PieChartId, CheckMenuItem<tauri::Wry>)> = Vec::new();
    for id in PieChartId::menu_bar_cases() {
        let checked = initial_state.menu_bar_ratio_labels.contains(&id)
            && (id != PieChartId::Budget || !initial_state.menu_bar_cost_only);
        let item = CheckMenuItem::with_id(
            app,
            format!("ratio:{}", pie_chart_id_key(id)),
            format!("{} %", pie_chart_menu_label(id)),
            true,
            checked,
            None::<&str>,
        )?;
        ratio_check_items.push((id, item));
    }
    let mut ratio_refs: Vec<&dyn tauri::menu::IsMenuItem<tauri::Wry>> =
        vec![&ratio_cost_item, &ratio_sep];
    for (_, item) in &ratio_check_items {
        ratio_refs.push(item);
    }
    let ratio_text_submenu = Submenu::with_items(app, "Ratio text", true, &ratio_refs)?;

    // Aggregation period submenu.
    let cycle_hourly = CheckMenuItem::with_id(
        app,
        "cycle:hourly",
        "Hourly",
        true,
        matches!(initial_state.reset_cycle, ResetCycle::Hourly),
        None::<&str>,
    )?;
    let cycle_daily = CheckMenuItem::with_id(
        app,
        "cycle:daily",
        "Daily",
        true,
        matches!(initial_state.reset_cycle, ResetCycle::Daily),
        None::<&str>,
    )?;
    let cycle_weekly = CheckMenuItem::with_id(
        app,
        "cycle:weekly",
        "Weekly",
        true,
        matches!(initial_state.reset_cycle, ResetCycle::Weekly),
        None::<&str>,
    )?;
    let cycle_monthly = CheckMenuItem::with_id(
        app,
        "cycle:monthly",
        "Monthly",
        true,
        matches!(initial_state.reset_cycle, ResetCycle::Monthly),
        None::<&str>,
    )?;
    let cycle_submenu = Submenu::with_items(
        app,
        "Aggregation period",
        true,
        &[&cycle_hourly, &cycle_daily, &cycle_weekly, &cycle_monthly],
    )?;

    let open_dash = MenuItem::with_id(app, "open_dashboard", "Open dashboard", true, None::<&str>)?;
    let refresh_item = MenuItem::with_id(app, "refresh", "Refresh", true, None::<&str>)?;
    let launch_enabled = LaunchAtLoginController::status() == LaunchAtLoginState::On;
    let launch_item = CheckMenuItem::with_id(
        app,
        "launch_at_login",
        "Launch at Login",
        true,
        launch_enabled,
        None::<&str>,
    )?;
    let quit_item = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
    let sep1 = PredefinedMenuItem::separator(app)?;
    let sep2 = PredefinedMenuItem::separator(app)?;
    let sep3 = PredefinedMenuItem::separator(app)?;

    let menu = Menu::with_items(
        app,
        &[
            &open_dash,
            &refresh_item,
            &sep1,
            &usage_icons_submenu,
            &ratio_text_submenu,
            &cycle_submenu,
            &launch_item,
            &sep2,
            &summary_item,
            &claude_item,
            &claude_reset_item,
            &codex_item,
            &codex_reset_item,
            &gemini_item,
            &gemini_reset_item,
            &kiro_item,
            &kiro_reset_item,
            &sep3,
            &quit_item,
        ],
    )?;

    let renderer = TrayIconRenderer::new();
    let initial_vm = TrayViewModel::build(
        &initial_state,
        None,
        initial_rl.as_ref(),
        None,
        false,
        runtime.config.poll_interval_seconds,
        LaunchAtLoginController::status() == LaunchAtLoginState::RequiresApproval,
    );
    let rendered = renderer.render_strip(&initial_vm.render_state);
    let mut tray_builder = TrayIconBuilder::with_id("main-tray")
        .icon_as_template(true)
        .title(&initial_vm.status_title)
        .tooltip(&initial_vm.tooltip)
        .menu(&menu);
    if let Some(r) = rendered {
        tray_builder = tray_builder.icon(Image::new_owned(r.rgba, r.width, r.height));
    }

    let wake_render = runtime.wake_render.clone();
    let wake_refresh = Arc::new(Notify::new());
    let wake_rate_limits = Arc::new(Notify::new());
    let latest_rate_limits = Arc::new(tokio::sync::RwLock::new(initial_rl));

    let rt_menu = runtime.clone();
    let wake_render_menu = wake_render.clone();
    let wake_refresh_menu = wake_refresh.clone();
    let wake_rl_menu = wake_rate_limits.clone();
    let icon_items_menu = icon_check_items.clone();
    let ratio_items_menu = ratio_check_items.clone();
    let ratio_cost_menu = ratio_cost_item.clone();
    let cycle_items_menu = (
        cycle_hourly.clone(),
        cycle_daily.clone(),
        cycle_weekly.clone(),
        cycle_monthly.clone(),
    );

    let tray = tray_builder
        .on_menu_event(move |app_handle, event| {
            let id_str = event.id().as_ref();
            if let Some(key) = id_str.strip_prefix("icon:") {
                if let Some(chart_id) = pie_chart_from_key(key) {
                    let rt = rt_menu.clone();
                    let wake = wake_render_menu.clone();
                    let items = icon_items_menu.clone();
                    let handle = app_handle.clone();
                    tauri::async_runtime::spawn(async move {
                        let updated = {
                            let mut st = rt.router.state.write().await;
                            st.menu_bar_pie_charts =
                                PieChartSelection::toggled(chart_id, &st.menu_bar_pie_charts);
                            let _ = rt.state_store.save(&st);
                            st.menu_bar_pie_charts.clone()
                        };
                        let count = updated.len();
                        let _ = handle.run_on_main_thread(move || {
                            for (cid, item) in &items {
                                let checked = updated.contains(cid);
                                let _ = item.set_checked(checked);
                                let _ = item.set_enabled(!(checked && count <= 1));
                            }
                        });
                        wake.notify_one();
                    });
                }
                return;
            }
            if id_str == "ratio:cost" {
                let rt = rt_menu.clone();
                let wake = wake_render_menu.clone();
                let item = ratio_cost_menu.clone();
                let handle = app_handle.clone();
                tauri::async_runtime::spawn(async move {
                    let show_cost = {
                        let mut st = rt.router.state.write().await;
                        st.menu_bar_show_cost = !st.menu_bar_show_cost;
                        let _ = rt.state_store.save(&st);
                        st.menu_bar_show_cost
                    };
                    let _ = handle.run_on_main_thread(move || {
                        let _ = item.set_checked(show_cost);
                    });
                    wake.notify_one();
                });
                return;
            }
            if let Some(key) = id_str.strip_prefix("ratio:") {
                if let Some(chart_id) = pie_chart_from_key(key) {
                    let rt = rt_menu.clone();
                    let wake = wake_render_menu.clone();
                    let items = ratio_items_menu.clone();
                    let handle = app_handle.clone();
                    tauri::async_runtime::spawn(async move {
                        let (labels, cost_only) = {
                            let mut st = rt.router.state.write().await;
                            if chart_id == PieChartId::Budget {
                                let currently_shown =
                                    st.menu_bar_ratio_labels.contains(&PieChartId::Budget)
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
                                st.menu_bar_ratio_labels = RatioTextSelection::toggled(
                                    chart_id,
                                    &st.menu_bar_ratio_labels,
                                );
                            }
                            let _ = rt.state_store.save(&st);
                            (st.menu_bar_ratio_labels.clone(), st.menu_bar_cost_only)
                        };
                        let _ = handle.run_on_main_thread(move || {
                            for (cid, item) in &items {
                                let checked = labels.contains(cid)
                                    && (*cid != PieChartId::Budget || !cost_only);
                                let _ = item.set_checked(checked);
                            }
                        });
                        wake.notify_one();
                    });
                }
                return;
            }
            if let Some(key) = id_str.strip_prefix("cycle:") {
                let next_cycle = match key {
                    "hourly" => Some(ResetCycle::Hourly),
                    "daily" => Some(ResetCycle::Daily),
                    "weekly" => Some(ResetCycle::Weekly),
                    "monthly" => Some(ResetCycle::Monthly),
                    _ => None,
                };
                if let Some(cycle) = next_cycle {
                    let rt = rt_menu.clone();
                    let wake = wake_render_menu.clone();
                    let wake_col = wake_refresh_menu.clone();
                    let (ch, cd, cw, cm) = cycle_items_menu.clone();
                    let handle = app_handle.clone();
                    tauri::async_runtime::spawn(async move {
                        let updated_state = {
                            let mut st = rt.router.state.write().await;
                            if let Ok(next_state) = ResetWindowCalculator::new(rt.tz).changing(
                                &st,
                                cycle.clone(),
                                Utc::now(),
                            ) {
                                *st = next_state;
                            } else {
                                st.reset_cycle = cycle.clone();
                                st.baseline = None;
                            }
                            let _ = rt.state_store.save(&st);
                            st.clone()
                        };
                        *rt.fetcher_state.write().await = updated_state;
                        let _ = handle.run_on_main_thread(move || {
                            let _ = ch.set_checked(matches!(cycle, ResetCycle::Hourly));
                            let _ = cd.set_checked(matches!(cycle, ResetCycle::Daily));
                            let _ = cw.set_checked(matches!(cycle, ResetCycle::Weekly));
                            let _ = cm.set_checked(matches!(cycle, ResetCycle::Monthly));
                        });
                        wake.notify_one();
                        wake_col.notify_one();
                    });
                }
                return;
            }
            match id_str {
                "open_dashboard" => {
                    show_dashboard_window(app_handle);
                }
                "refresh" => {
                    wake_refresh_menu.notify_one();
                    wake_rl_menu.notify_one();
                }
                "launch_at_login" => {
                    let next = LaunchAtLoginController::status() != LaunchAtLoginState::On;
                    let _ = LaunchAtLoginController::set_enabled(next);
                }
                "quit" => {
                    app_handle.exit(0);
                }
                _ => {}
            }
        })
        .build(app)?;

    let handle = app.handle().clone();
    let poll_secs = runtime.config.poll_interval_seconds.max(5);

    // Task A: Independent rate-limit poller — fetches fresh Claude/Codex/Gemini usage
    // immediately on startup without waiting for JSONL log scanning, and wakes tray render.
    if let Some(rl_svc) = runtime.rate_limits.clone() {
        let rl_slot = latest_rate_limits.clone();
        let wake_r = wake_render.clone();
        let wake_rl = wake_rate_limits.clone();
        tauri::async_runtime::spawn(async move {
            loop {
                let fresh = rl_svc.current().await;
                *rl_slot.write().await = Some(fresh);
                wake_r.notify_one();
                tokio::select! {
                    _ = tokio::time::sleep(Duration::from_secs(u64::from(poll_secs))) => {}
                    _ = wake_rl.notified() => {}
                }
            }
        });
    }

    // Task B: Independent usage collector poller — aggregates all vendors asynchronously in the
    // background and wakes tray render only once the full snapshot has been committed.
    {
        let col = runtime.collector.clone();
        let wake_r = wake_render.clone();
        let wake_col = wake_refresh.clone();
        tauri::async_runtime::spawn(async move {
            loop {
                col.refresh_all(None, Utc::now()).await;
                wake_r.notify_one();
                tokio::select! {
                    _ = tokio::time::sleep(Duration::from_secs(u64::from(poll_secs))) => {}
                    _ = wake_col.notified() => {}
                }
            }
        });
    }

    // Task C: Non-blocking tray renderer — never awaits I/O or network; renders immediately
    // whenever cached rate limits, fresh rate limits, completed usage snapshots, or menu toggles fire.
    tauri::async_runtime::spawn(async move {
        let mut dedup = TrayPresentationDedup::default();
        let renderer = TrayIconRenderer::new();
        loop {
            let now = Utc::now();
            let state = runtime.router.state.read().await.clone();
            let merged = runtime
                .collector
                .merged_snapshot(
                    &state,
                    "all",
                    ai_usage_core::types::DashboardDataDisposition::Current,
                    now,
                    runtime.tz,
                )
                .await;
            let rl = latest_rate_limits.read().await.clone();
            let dash_open = handle
                .get_webview_window("main")
                .and_then(|w| w.is_visible().ok())
                .unwrap_or(false);
            let snapshot_opt =
                (!merged.scope.included_machine_ids.is_empty()).then_some(&merged.snapshot);
            let vm = TrayViewModel::build(
                &state,
                snapshot_opt,
                rl.as_ref(),
                None,
                dash_open,
                runtime.config.poll_interval_seconds,
                LaunchAtLoginController::status() == LaunchAtLoginState::RequiresApproval,
            );
            let (claude_line, claude_reset_line) = format_provider_menu_lines(
                rl.as_ref(),
                RateLimitProvider::Claude,
                "Claude Code",
                now,
                runtime.tz,
            );
            let (codex_line, codex_reset_line) = format_provider_menu_lines(
                rl.as_ref(),
                RateLimitProvider::Codex,
                "Codex",
                now,
                runtime.tz,
            );
            let (gemini_line, gemini_reset_line) = format_provider_menu_lines(
                rl.as_ref(),
                RateLimitProvider::Gemini,
                "Gemini",
                now,
                runtime.tz,
            );

            let (kiro_line, kiro_reset_line) = format_provider_menu_lines(
                rl.as_ref(),
                RateLimitProvider::Kiro,
                "Kiro",
                now,
                runtime.tz,
            );
            let update_icon = dedup.update_icon(&vm.render_state);
            let update_title = dedup.update_title(&vm.status_title);
            let update_tooltip = dedup.update_tooltip(&vm.tooltip);
            let tray_ref = tray.clone();
            let summary_ref = summary_item.clone();
            let claude_ref = claude_item.clone();
            let claude_reset_ref = claude_reset_item.clone();
            let codex_ref = codex_item.clone();
            let codex_reset_ref = codex_reset_item.clone();
            let gemini_ref = gemini_item.clone();
            let gemini_reset_ref = gemini_reset_item.clone();
            let kiro_ref = kiro_item.clone();
            let kiro_reset_ref = kiro_reset_item.clone();
            let rendered_opt = if update_icon {
                renderer.render_strip(&vm.render_state)
            } else {
                None
            };
            let _ = handle.run_on_main_thread(move || {
                if let Some(r) = rendered_opt {
                    let img = Image::new_owned(r.rgba, r.width, r.height);
                    let _ = tray_ref.set_icon_with_as_template(Some(img), true);
                }
                if update_title {
                    let _ = tray_ref.set_title(Some(&vm.status_title));
                }
                if update_tooltip {
                    let _ = tray_ref.set_tooltip(Some(&vm.tooltip));
                }
                let _ = summary_ref.set_text(&vm.budget_summary_line);
                let _ = claude_ref.set_text(&claude_line);
                let _ = claude_reset_ref.set_text(&claude_reset_line);
                let _ = codex_ref.set_text(&codex_line);
                let _ = codex_reset_ref.set_text(&codex_reset_line);
                let _ = gemini_ref.set_text(&gemini_line);
                let _ = gemini_reset_ref.set_text(&gemini_reset_line);
                let _ = kiro_ref.set_text(&kiro_line);
                let _ = kiro_reset_ref.set_text(&kiro_reset_line);
            });

            wake_render.notified().await;
        }
    });

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn kiro_menu_key_round_trips() {
        assert_eq!(
            pie_chart_from_key(pie_chart_id_key(PieChartId::KiroCredit)),
            Some(PieChartId::KiroCredit)
        );
        assert_eq!(pie_chart_menu_label(PieChartId::KiroCredit), "Kiro credit");
    }
}
