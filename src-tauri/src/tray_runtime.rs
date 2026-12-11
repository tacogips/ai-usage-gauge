use crate::{show_dashboard_window, show_settings_window, AppRuntime};
use ai_usage_core::types::PieChartId;
use ai_usage_gauge_app::launch_at_login::{LaunchAtLoginController, LaunchAtLoginState};
use ai_usage_gauge_app::tray_icons::{
    render_usage_bar_icon, RenderedTrayIcon, TrayIconRenderer, TrayPresentationDedup,
};
use ai_usage_gauge_app::tray_menu::{build_vendor_menu_sections, TrayViewModel, VendorMenuSection};
use chrono::Utc;
use std::sync::Arc;
use std::time::Duration;
use tauri::image::Image;
use tauri::menu::{IconMenuItem, Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::TrayIconBuilder;
use tauri::Manager;
use tokio::sync::Notify;

#[derive(Clone)]
struct VendorRowHandles {
    chart_id: PieChartId,
    gauge: IconMenuItem<tauri::Wry>,
    reset: MenuItem<tauri::Wry>,
}

#[derive(Clone)]
struct VendorSectionHandles {
    separator: PredefinedMenuItem<tauri::Wry>,
    header: MenuItem<tauri::Wry>,
    rows: Vec<VendorRowHandles>,
}

const VENDOR_SECTIONS_INSERT_INDEX: usize = 5;

fn sync_vendor_sections_in_menu(
    menu: &Menu<tauri::Wry>,
    sections: &[VendorSectionHandles],
    enabled: &[PieChartId],
) {
    for section in sections {
        let _ = menu.remove(&section.separator);
        let _ = menu.remove(&section.header);
        for row in &section.rows {
            let _ = menu.remove(&row.gauge);
            let _ = menu.remove(&row.reset);
        }
    }
    let mut items: Vec<&dyn tauri::menu::IsMenuItem<tauri::Wry>> = Vec::new();
    for section in sections {
        let visible_rows: Vec<&VendorRowHandles> = section
            .rows
            .iter()
            .filter(|row| enabled.contains(&row.chart_id))
            .collect();
        if visible_rows.is_empty() {
            continue;
        }
        items.push(&section.separator);
        items.push(&section.header);
        for row in visible_rows {
            items.push(&row.gauge);
            items.push(&row.reset);
        }
    }
    if !items.is_empty() {
        let _ = menu.insert_items(&items, VENDOR_SECTIONS_INSERT_INDEX);
    }
}

struct VendorSectionUpdate {
    header_text: Option<String>,
    rows: Vec<(Option<String>, Option<RenderedTrayIcon>, Option<String>)>,
}

pub(crate) fn setup_tray(app: &mut tauri::App, runtime: Arc<AppRuntime>) -> tauri::Result<()> {
    let initial_state = runtime.router.state.blocking_read().clone();
    let startup_now = Utc::now();
    // Load cached rate limits synchronously (< 1ms) so vendor fill gauges and menu lines appear on frame 0.
    let initial_rl = runtime
        .rate_limits
        .as_ref()
        .and_then(|svc| svc.cached_snapshot(startup_now));
    let initial_sections = build_vendor_menu_sections(initial_rl.as_ref(), startup_now, runtime.tz);

    let summary_item = MenuItem::with_id(
        app,
        "budget_summary",
        "Loading usage...",
        false,
        None::<&str>,
    )?;
    let mut vendor_sections: Vec<VendorSectionHandles> = Vec::with_capacity(initial_sections.len());
    for section in &initial_sections {
        let separator = PredefinedMenuItem::separator(app)?;
        let header = MenuItem::with_id(
            app,
            format!("provider_{}_header", section.key),
            &section.header_text,
            false,
            None::<&str>,
        )?;
        let mut rows = Vec::with_capacity(section.rows.len());
        for row in &section.rows {
            let bar = render_usage_bar_icon(row.remaining_percent);
            let bar_img = Image::new_owned(bar.rgba, bar.width, bar.height);
            let gauge = IconMenuItem::with_id(
                app,
                format!("provider_{}_{}_gauge", section.key, row.key),
                &row.label_text,
                false,
                Some(bar_img),
                None::<&str>,
            )?;
            let reset = MenuItem::with_id(
                app,
                format!("provider_{}_{}_reset", section.key, row.key),
                &row.reset_text,
                false,
                None::<&str>,
            )?;
            rows.push(VendorRowHandles {
                chart_id: row.chart_id,
                gauge,
                reset,
            });
        }
        vendor_sections.push(VendorSectionHandles {
            separator,
            header,
            rows,
        });
    }

    let open_dash = MenuItem::with_id(app, "open_dashboard", "Open dashboard", true, None::<&str>)?;
    let refresh_item = MenuItem::with_id(app, "refresh", "Refresh", true, None::<&str>)?;
    let settings_item = MenuItem::with_id(app, "open_settings", "Settings...", true, None::<&str>)?;
    let quit_item = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
    let sep1 = PredefinedMenuItem::separator(app)?;
    let sep2 = PredefinedMenuItem::separator(app)?;

    let mut menu_items: Vec<&dyn tauri::menu::IsMenuItem<tauri::Wry>> = vec![
        &open_dash,
        &refresh_item,
        &settings_item,
        &sep1,
        &summary_item,
    ];
    for section in &vendor_sections {
        let visible_rows: Vec<&VendorRowHandles> = section
            .rows
            .iter()
            .filter(|row| initial_state.menu_usage_items.contains(&row.chart_id))
            .collect();
        if visible_rows.is_empty() {
            continue;
        }
        menu_items.push(&section.separator);
        menu_items.push(&section.header);
        for row in visible_rows {
            menu_items.push(&row.gauge);
            menu_items.push(&row.reset);
        }
    }
    menu_items.push(&sep2);
    menu_items.push(&quit_item);
    let menu = Menu::with_items(app, &menu_items)?;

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
    let wake_refresh = runtime.wake_refresh.clone();
    let wake_rate_limits = Arc::new(Notify::new());
    let latest_rate_limits = Arc::new(tokio::sync::RwLock::new(initial_rl));

    let wake_refresh_menu = wake_refresh.clone();
    let wake_rl_menu = wake_rate_limits.clone();

    let tray = tray_builder
        .on_menu_event(move |app_handle, event| match event.id().as_ref() {
            "open_dashboard" => show_dashboard_window(app_handle),
            "open_settings" => show_settings_window(app_handle),
            "refresh" => {
                wake_refresh_menu.notify_one();
                wake_rl_menu.notify_one();
            }
            "quit" => app_handle.exit(0),
            _ => {}
        })
        .build(app)?;

    let handle = app.handle().clone();
    let poll_secs = runtime.config.poll_interval_seconds.max(5);

    // Task A: Independent rate-limit poller — fetches fresh usage immediately on startup
    // without waiting for JSONL log scanning, and wakes tray render.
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
    // whenever cached rate limits, fresh rate limits, completed usage snapshots, or settings toggles fire.
    let initial_menu_usage_items = initial_state.menu_usage_items;
    tauri::async_runtime::spawn(async move {
        let mut dedup = TrayPresentationDedup::default();
        let renderer = TrayIconRenderer::new();
        let mut prev_sections: Vec<VendorMenuSection> = initial_sections;
        let mut prev_menu_usage_items: Vec<PieChartId> = initial_menu_usage_items;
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
            let next_sections = build_vendor_menu_sections(rl.as_ref(), now, runtime.tz);
            let section_updates: Vec<VendorSectionUpdate> = next_sections
                .iter()
                .zip(prev_sections.iter())
                .map(|(next, prev)| {
                    let header_text = (next.header_text != prev.header_text)
                        .then(|| next.header_text.clone());
                    let rows = next
                        .rows
                        .iter()
                        .zip(prev.rows.iter())
                        .map(|(nr, pr)| {
                            let label =
                                (nr.label_text != pr.label_text).then(|| nr.label_text.clone());
                            let bar = (nr.remaining_percent.map(f64::to_bits)
                                != pr.remaining_percent.map(f64::to_bits))
                            .then(|| render_usage_bar_icon(nr.remaining_percent));
                            let reset =
                                (nr.reset_text != pr.reset_text).then(|| nr.reset_text.clone());
                            (label, bar, reset)
                        })
                        .collect();
                    VendorSectionUpdate { header_text, rows }
                })
                .collect();
            prev_sections = next_sections;

            let menu_usage_changed = state.menu_usage_items != prev_menu_usage_items;
            let next_menu_usage_items = if menu_usage_changed {
                prev_menu_usage_items = state.menu_usage_items.clone();
                Some(state.menu_usage_items)
            } else {
                None
            };

            let update_icon = dedup.update_icon(&vm.render_state);
            let update_title = dedup.update_title(&vm.status_title);
            let update_tooltip = dedup.update_tooltip(&vm.tooltip);
            let tray_ref = tray.clone();
            let menu_ref = menu.clone();
            let summary_ref = summary_item.clone();
            let vendor_refs = vendor_sections.clone();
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
                for (handles, update) in vendor_refs.iter().zip(section_updates) {
                    if let Some(header) = update.header_text {
                        let _ = handles.header.set_text(header);
                    }
                    for (row_handles, (label_opt, bar_opt, reset_opt)) in
                        handles.rows.iter().zip(update.rows)
                    {
                        if let Some(label) = label_opt {
                            let _ = row_handles.gauge.set_text(label);
                        }
                        if let Some(bar) = bar_opt {
                            let img = Image::new_owned(bar.rgba, bar.width, bar.height);
                            let _ = row_handles.gauge.set_icon(Some(img));
                        }
                        if let Some(reset) = reset_opt {
                            let _ = row_handles.reset.set_text(reset);
                        }
                    }
                }
                if let Some(enabled_ids) = next_menu_usage_items {
                    sync_vendor_sections_in_menu(&menu_ref, &vendor_refs, &enabled_ids);
                }
            });

            wake_render.notified().await;
        }
    });

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use ai_usage_gauge_app::dialogs::{
        pie_chart_display_label, pie_chart_from_key, pie_chart_key,
    };

    #[test]
    fn kiro_menu_key_round_trips() {
        assert_eq!(
            pie_chart_from_key(pie_chart_key(PieChartId::KiroCredit)),
            Some(PieChartId::KiroCredit)
        );
        assert_eq!(pie_chart_display_label(PieChartId::KiroCredit), "Kiro credit");
        for id in PieChartId::menu_usage_cases() {
            assert_eq!(pie_chart_from_key(pie_chart_key(id)), Some(id));
        }
    }
}
