use std::f32::consts::TAU;

use chrono::Utc;
use emaki_gpui::kit::bento::{bento_card, bento_loading_spinner, bento_pill_button, BentoTheme};
use emaki_gpui::kit::bento_grid::{bento_ghost_placeholder, classify_bento_row_drop};
use gpui::prelude::*;
use gpui::{div, px, Context, Div, DragMoveEvent, SharedString};

use crate::dashboard_model::{build_machine_breakdown, MetricKind};
use crate::ui::dashboard::DashboardView;
use crate::ui::dashboard_layout::{
    render_section_shell, DashboardLayoutPrefs, DashboardSectionId, DragDropPreview, DraggedSection,
};
use crate::ui::dashboard_panes::{
    build_directory_breakdown_from_series, render_directories_body, render_kpi_row,
    render_machines_body, render_subscription_options_button, render_subscription_usage_body,
};

#[derive(Debug, Clone, Copy, Default)]
pub struct SliceLoadingState {
    pub core_ready: bool,
    pub rate_limits_ready: bool,
    pub directories_ready: bool,
    pub directories_loading: bool,
    pub spinner_angle: f32,
}

impl SliceLoadingState {
    pub fn any_visible_loading(&self, prefs: &DashboardLayoutPrefs) -> bool {
        let core_needed = (prefs.is_visible(DashboardSectionId::Overview)
            || prefs.is_visible(DashboardSectionId::Chart)
            || prefs.is_visible(DashboardSectionId::Machines))
            && !self.core_ready;
        let rl_needed =
            prefs.is_visible(DashboardSectionId::Subscription) && !self.rate_limits_ready;
        let dir_needed =
            prefs.is_visible(DashboardSectionId::Directories) && !self.directories_ready;
        core_needed || rl_needed || dir_needed
    }

    pub fn advance_spinner(&mut self) {
        self.spinner_angle = (self.spinner_angle + 0.42) % TAU;
    }
}

pub(crate) fn append_bento_rows(
    view: &DashboardView,
    mut content: Div,
    viewport_w: f32,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> Div {
    let now = Utc::now();
    let sidebar_w = if view.sidebar_collapsed { 0.0 } else { 220.0 };
    let main_w = (viewport_w - sidebar_w - 48.0).max(240.0);
    let stack_bento_rows = main_w < 760.0;
    let display_rows = view
        .layout_prefs
        .visible_rows_with_preview(view.drag_preview);
    let mut rendered_any = false;
    let angle = view.slice_state.spinner_angle;

    for (row_idx, row_ids) in display_rows.into_iter().enumerate() {
        rendered_any = true;
        let row_ids_for_move = row_ids.clone();
        let mut row_div = div()
            .id(("dashboard-row", row_idx))
            .flex()
            .when(stack_bento_rows, |d| d.flex_col())
            .when(!stack_bento_rows, |d| d.flex_row().items_stretch())
            .gap(px(12.0))
            .w_full()
            .on_drag_move::<DraggedSection>(cx.listener(
                move |this, event: &DragMoveEvent<DraggedSection>, _, cx| {
                    if !event.bounds.contains(&event.event.position) {
                        return;
                    }
                    let dragged = event.drag(cx).id;
                    let w = f32::from(event.bounds.size.width).max(1.0);
                    let h = f32::from(event.bounds.size.height).max(1.0);
                    let rel_x = (f32::from(event.event.position.x - event.bounds.origin.x) / w)
                        .clamp(0.0, 1.0);
                    let rel_y = (f32::from(event.event.position.y - event.bounds.origin.y) / h)
                        .clamp(0.0, 1.0);
                    let non_dragged: Vec<DashboardSectionId> = row_ids_for_move
                        .iter()
                        .copied()
                        .filter(|id| *id != dragged)
                        .collect();
                    if let Some(placement) = classify_bento_row_drop(rel_x, rel_y, &non_dragged) {
                        this.update_drag_preview(DragDropPreview { dragged, placement }, cx);
                    }
                },
            ))
            .on_drop(cx.listener(|this, _dragged: &DraggedSection, _, cx| {
                this.commit_drag_drop(cx);
            }));

        let panel_w = if stack_bento_rows || row_ids.len() == 1 {
            main_w
        } else {
            (main_w - 12.0) * 0.5
        };

        for section_id in row_ids {
            let is_ghost = view.drag_preview.is_some_and(|p| p.dragged == section_id);
            let cell = if is_ghost {
                bento_ghost_placeholder(section_id.label(), theme)
            } else {
                match section_id {
                    DashboardSectionId::Overview => {
                        let body = match (&view.bundle, view.slice_state.core_ready) {
                            (Some(bundle), true) => {
                                render_kpi_row(bundle, &view.filter, view.tz, theme)
                                    .into_any_element()
                            }
                            _ => bento_loading_spinner(angle, "Loading overview...", 84.0, theme),
                        };
                        render_section_shell(
                            DashboardSectionId::Overview,
                            "Overview",
                            None,
                            Some("Total cost, budget, tokens, and sessions. Drag header to move."),
                            None,
                            body,
                            theme,
                            cx,
                        )
                    }
                    DashboardSectionId::Subscription => {
                        let sub_opts_btn = render_subscription_options_button(
                            view.subscription_options_open,
                            theme,
                            cx,
                        );
                        let (updated_sub, body) =
                            match (&view.bundle, view.slice_state.rate_limits_ready) {
                                (Some(bundle), true) => {
                                    let (sub, grid) = render_subscription_usage_body(
                                        Some(&bundle.rate_limits),
                                        &view.command_paths,
                                        &view.layout_prefs.hidden_providers,
                                        panel_w,
                                        now,
                                        view.tz,
                                        theme,
                                        cx,
                                    );
                                    (sub, grid.into_any_element())
                                }
                                _ => (
                                    None,
                                    bento_loading_spinner(
                                        angle,
                                        "Loading subscription usage...",
                                        140.0,
                                        theme,
                                    ),
                                ),
                            };
                        render_section_shell(
                            DashboardSectionId::Subscription,
                            "Subscription Usage",
                            updated_sub,
                            Some("Drag header to move."),
                            Some(sub_opts_btn),
                            body,
                            theme,
                            cx,
                        )
                    }
                    DashboardSectionId::Chart => {
                        if view.slice_state.core_ready && view.bundle.is_some() {
                            view.render_chart_card(theme, cx)
                        } else {
                            let title = match view.filter.metric {
                                MetricKind::Cost => "Usage Cost Over Time",
                                MetricKind::Tokens => "Token Usage Over Time",
                            };
                            render_section_shell(
                                DashboardSectionId::Chart,
                                title,
                                None,
                                Some("Left-drag chart to pan across periods."),
                                None,
                                bento_loading_spinner(
                                    angle,
                                    "Loading usage chart...",
                                    220.0,
                                    theme,
                                ),
                                theme,
                                cx,
                            )
                        }
                    }
                    DashboardSectionId::Machines => {
                        let (sub, body) = match (&view.bundle, view.slice_state.core_ready) {
                            (Some(bundle), true) => {
                                let machines = build_machine_breakdown(
                                    &bundle.machines,
                                    &bundle.machine_status,
                                    &bundle.metrics,
                                );
                                let sub =
                                    Some(SharedString::from(format!("{} tracked", machines.len())));
                                let b = render_machines_body(&machines, &view.filter, theme, cx)
                                    .into_any_element();
                                (sub, b)
                            }
                            _ => (
                                None,
                                bento_loading_spinner(angle, "Loading machines...", 64.0, theme),
                            ),
                        };
                        render_section_shell(
                            DashboardSectionId::Machines,
                            "Machines",
                            sub,
                            Some("Click a machine to filter. Drag header to move."),
                            None,
                            body,
                            theme,
                            cx,
                        )
                    }
                    DashboardSectionId::Directories => {
                        let (sub, body) = match (&view.bundle, view.slice_state.directories_ready) {
                            (Some(bundle), true) => {
                                let directories = build_directory_breakdown_from_series(
                                    &bundle.directory_series,
                                    &view.dir_labels,
                                    &view.filter,
                                );
                                let sub = Some(SharedString::from(format!(
                                    "{} active",
                                    directories.len()
                                )));
                                let b =
                                    render_directories_body(&directories, &view.filter, theme, cx)
                                        .into_any_element();
                                (sub, b)
                            }
                            _ => (
                                None,
                                bento_loading_spinner(angle, "Loading directories...", 64.0, theme),
                            ),
                        };
                        render_section_shell(
                            DashboardSectionId::Directories,
                            "Directories",
                            sub,
                            Some("Click a directory to filter. Drag header to move."),
                            None,
                            body,
                            theme,
                            cx,
                        )
                    }
                }
            };
            row_div = row_div.child(cell);
        }
        content = content.child(row_div);
    }

    if !rendered_any {
        content = content.child(
            bento_card(theme)
                .w_full()
                .items_center()
                .py(px(28.0))
                .gap(px(10.0))
                .child(
                    div()
                        .text_sm()
                        .text_color(theme.text_muted)
                        .child("All dashboard panels are hidden."),
                )
                .child(
                    bento_pill_button(
                        ("empty-open-settings", 0usize),
                        "Open Panel Settings",
                        true,
                        theme,
                    )
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.toggle_layout_settings(cx);
                    })),
                ),
        );
    }

    content
}
