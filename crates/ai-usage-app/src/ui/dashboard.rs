use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use chrono::Utc;
use chrono_tz::Tz;
use emaki_gpui::kit::bento::{bento_card, BentoTheme};
use emaki_gpui::kit::charts::{ChartTheme, StackedBarChart, StackedBarConfig, StackedBarEvent};
use gpui::prelude::*;
use gpui::{
    div, px, AnyElement, Context, Div, DragMoveEvent, Entity, SharedString, Subscription, Task,
    Window, WindowAppearance,
};

use crate::dashboard_model::{
    allocate_directory_labels, build_machine_breakdown, build_stacked_chart_data,
    format_compact_tokens, format_usd, DashboardFilterState, Granularity, MetricKind, RangePreset,
    StackBy,
};
use crate::ui::backend::{DashboardBundle, UiBackend};
use crate::ui::dashboard_layout::{
    classify_row_drop, render_ghost_section_placeholder, render_layout_settings_modal,
    render_refresh_icon, render_section_shell, render_settings_gear_icon, DashboardLayoutPrefs,
    DashboardSectionId, DragDropPreview, DraggedSection,
};
use crate::ui::dashboard_panes::{
    build_directory_breakdown_from_series, render_directories_body, render_kpi_row,
    render_machines_body, render_subscription_usage_body,
};
use crate::ui::dashboard_sidebar::{
    active_window_label, disabled_header_icon_btn, header_icon_btn, pill_button,
    render_chart_options_popup, render_dashboard_sidebar, render_sliders_icon, shift_filter_period,
    sidebar_toggle_button,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BannerKind {
    Warning,
    Error,
}

#[derive(Debug, Clone)]
struct DashboardBanner {
    kind: BannerKind,
    message: String,
}

pub struct DashboardView {
    backend: Arc<dyn UiBackend>,
    tokio_handle: tokio::runtime::Handle,
    tz: Tz,
    filter: DashboardFilterState,
    bundle: Option<DashboardBundle>,
    dir_labels: BTreeMap<(String, String), String>,
    chart: Entity<StackedBarChart>,
    is_cost_metric: Arc<AtomicBool>,
    last_is_dark: Option<bool>,
    is_loading: bool,
    is_refreshing: bool,
    banner: Option<DashboardBanner>,
    sidebar_collapsed: bool,
    layout_prefs: DashboardLayoutPrefs,
    layout_path: PathBuf,
    layout_settings_open: bool,
    chart_options_open: bool,
    drag_preview: Option<DragDropPreview>,
    load_generation: u64,
    _chart_sub: Subscription,
    _poll_task: Option<Task<()>>,
}

impl DashboardView {
    pub fn new(
        backend: Arc<dyn UiBackend>,
        tokio_handle: tokio::runtime::Handle,
        tz: Tz,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let appearance = window.appearance();
        let is_dark = is_dark_appearance(appearance);
        let theme = BentoTheme::from_window_appearance(appearance);
        let is_cost_metric = Arc::new(AtomicBool::new(true));
        let formatter_flag = is_cost_metric.clone();

        let chart = cx.new(|cx| {
            StackedBarChart::new(Vec::new(), Vec::new(), cx)
                .with_bento_theme(&theme)
                .with_config(StackedBarConfig {
                    height: 220.0,
                    min_slot_width: Some(26.0),
                    show_legend: true,
                    show_gridlines: true,
                    empty_label: SharedString::from("No usage data in selected range"),
                    ..Default::default()
                })
                .with_value_formatter(move |value| {
                    if formatter_flag.load(Ordering::Relaxed) {
                        SharedString::from(format_usd(value))
                    } else {
                        SharedString::from(format_compact_tokens(value.max(0.0).round() as u64))
                    }
                })
        });

        let chart_sub = cx.subscribe(&chart, |this, _chart, event: &StackedBarEvent, cx| {
            if let StackedBarEvent::EdgePan { direction } = *event {
                this.pan_period(i32::from(direction), cx);
            }
        });

        let layout_path = DashboardLayoutPrefs::default_path();
        let layout_prefs = DashboardLayoutPrefs::load_from_path(&layout_path);

        let mut view = Self {
            backend,
            tokio_handle,
            tz,
            filter: DashboardFilterState::default(),
            bundle: None,
            dir_labels: BTreeMap::new(),
            chart,
            is_cost_metric,
            last_is_dark: Some(is_dark),
            is_loading: true,
            is_refreshing: false,
            banner: None,
            sidebar_collapsed: false,
            layout_prefs,
            layout_path,
            layout_settings_open: false,
            chart_options_open: false,
            drag_preview: None,
            load_generation: 0,
            _chart_sub: chart_sub,
            _poll_task: None,
        };
        view.load_data(cx);
        view.start_poll_loop(cx);
        view
    }

    pub fn toggle_machine_filter(&mut self, machine_id: &str, cx: &mut Context<Self>) {
        self.filter.toggle_machine(machine_id);
        self.load_data(cx);
    }

    pub fn toggle_directory_filter(
        &mut self,
        machine_id: &str,
        directory: &str,
        cx: &mut Context<Self>,
    ) {
        self.filter.toggle_directory(machine_id, directory);
        self.load_data(cx);
    }

    pub(crate) fn toggle_sidebar(&mut self, cx: &mut Context<Self>) {
        self.sidebar_collapsed = !self.sidebar_collapsed;
        cx.notify();
    }

    pub(crate) fn toggle_layout_settings(&mut self, cx: &mut Context<Self>) {
        self.layout_settings_open = !self.layout_settings_open;
        cx.notify();
    }

    pub(crate) fn close_layout_settings(&mut self, cx: &mut Context<Self>) {
        if self.layout_settings_open {
            self.layout_settings_open = false;
            cx.notify();
        }
    }

    pub(crate) fn toggle_chart_options(&mut self, cx: &mut Context<Self>) {
        self.chart_options_open = !self.chart_options_open;
        cx.notify();
    }

    pub(crate) fn close_chart_options(&mut self, cx: &mut Context<Self>) {
        if self.chart_options_open {
            self.chart_options_open = false;
            cx.notify();
        }
    }

    pub(crate) fn toggle_section_visibility(
        &mut self,
        id: DashboardSectionId,
        cx: &mut Context<Self>,
    ) {
        self.layout_prefs.toggle_visible(id);
        let _ = self.layout_prefs.save_to_path(&self.layout_path);
        cx.notify();
    }

    pub(crate) fn hide_section(&mut self, id: DashboardSectionId, cx: &mut Context<Self>) {
        if self.layout_prefs.set_visible(id, false) {
            let _ = self.layout_prefs.save_to_path(&self.layout_path);
            cx.notify();
        }
    }

    pub(crate) fn update_drag_preview(&mut self, preview: DragDropPreview, cx: &mut Context<Self>) {
        if self.drag_preview != Some(preview) {
            self.drag_preview = Some(preview);
            cx.notify();
        }
    }

    pub(crate) fn commit_drag_drop(&mut self, cx: &mut Context<Self>) {
        if let Some(preview) = self.drag_preview.take() {
            if self
                .layout_prefs
                .apply_drop(preview.dragged, preview.placement)
            {
                let _ = self.layout_prefs.save_to_path(&self.layout_path);
            }
            cx.notify();
        }
    }

    pub(crate) fn reset_layout_prefs(&mut self, cx: &mut Context<Self>) {
        self.layout_prefs = DashboardLayoutPrefs::default();
        self.drag_preview = None;
        let _ = self.layout_prefs.save_to_path(&self.layout_path);
        cx.notify();
    }

    pub(crate) fn select_range_preset(&mut self, preset: RangePreset, cx: &mut Context<Self>) {
        if self.filter.range != preset || self.filter.custom_range.is_some() {
            self.filter.range = preset;
            self.filter.custom_range = None;
            self.chart
                .update(cx, |chart, cx| chart.scroll_to_latest(cx));
            self.load_data(cx);
        }
    }

    pub(crate) fn select_granularity(&mut self, gran: Granularity, cx: &mut Context<Self>) {
        if self.filter.granularity != gran {
            self.filter.granularity = gran;
            self.load_data(cx);
        }
    }

    pub(crate) fn select_metric(&mut self, metric: MetricKind, cx: &mut Context<Self>) {
        if self.filter.metric != metric {
            self.filter.metric = metric;
            let is_dark = self.last_is_dark.unwrap_or(true);
            self.sync_chart_data(is_dark, cx);
            cx.notify();
        }
    }

    pub(crate) fn select_stack_by(&mut self, stack: StackBy, cx: &mut Context<Self>) {
        if self.filter.stack_by != stack {
            self.filter.stack_by = stack;
            self.load_data(cx);
        }
    }

    pub(crate) fn toggle_model_filter(&mut self, model: &str, cx: &mut Context<Self>) {
        if !self.filter.selected_models.remove(model) {
            self.filter.selected_models.insert(model.to_owned());
        }
        let is_dark = self.last_is_dark.unwrap_or(true);
        self.sync_chart_data(is_dark, cx);
        cx.notify();
    }

    pub(crate) fn select_all_models(&mut self, cx: &mut Context<Self>) {
        if !self.filter.selected_models.is_empty() {
            self.filter.selected_models.clear();
            let is_dark = self.last_is_dark.unwrap_or(true);
            self.sync_chart_data(is_dark, cx);
            cx.notify();
        }
    }

    pub(crate) fn select_all_machines(&mut self, cx: &mut Context<Self>) {
        if !self.filter.selected_machines.is_empty() {
            self.filter.select_all_machines();
            self.load_data(cx);
        }
    }

    pub(crate) fn reset_to_latest_period(&mut self, cx: &mut Context<Self>) {
        if self.filter.custom_range.is_some() {
            self.filter.custom_range = None;
            self.chart
                .update(cx, |chart, cx| chart.scroll_to_latest(cx));
            self.load_data(cx);
            cx.notify();
        }
    }

    pub(crate) fn pan_period(&mut self, direction: i32, cx: &mut Context<Self>) {
        let today = Utc::now().with_timezone(&self.tz).date_naive();
        if shift_filter_period(&mut self.filter, direction, today) {
            self.chart.update(cx, |chart, cx| {
                if direction < 0 {
                    chart.scroll_to_latest(cx);
                } else {
                    chart.scroll_to_start(cx);
                }
            });
            self.load_data(cx);
            cx.notify();
        }
    }

    fn sync_chart_data(&mut self, is_dark: bool, cx: &mut Context<Self>) {
        self.is_cost_metric
            .store(self.filter.metric == MetricKind::Cost, Ordering::Relaxed);
        let Some(bundle) = &self.bundle else {
            return;
        };
        let (series, buckets) = build_stacked_chart_data(
            &bundle.cost_series,
            &self.filter,
            &self.dir_labels,
            &bundle.chart_colors,
            is_dark,
            Utc::now(),
            self.tz,
        );
        self.chart.update(cx, |chart, cx| {
            chart.set_data(series, buckets, cx);
        });
    }

    fn load_data(&mut self, cx: &mut Context<Self>) {
        self.load_generation = self.load_generation.wrapping_add(1);
        let generation = self.load_generation;
        self.is_loading = true;
        let backend = self.backend.clone();
        let filter = self.filter.clone();
        let handle = self.tokio_handle.clone();

        cx.spawn(async move |weak, cx| {
            let result = handle
                .spawn(async move { backend.load_dashboard(&filter).await })
                .await;
            let _ = weak.update(cx, |this, cx| {
                if this.load_generation != generation {
                    return;
                }
                this.is_loading = false;
                match result {
                    Ok(Ok(bundle)) => {
                        this.dir_labels = allocate_directory_labels(&bundle.subdirectories);
                        this.bundle = Some(bundle);
                        let is_dark = this.last_is_dark.unwrap_or(true);
                        this.sync_chart_data(is_dark, cx);
                    }
                    Ok(Err(err)) => {
                        if this.bundle.is_none() {
                            this.banner = Some(DashboardBanner {
                                kind: BannerKind::Error,
                                message: format!("Failed to load dashboard data: {err}"),
                            });
                        }
                    }
                    Err(join_err) => {
                        if this.bundle.is_none() {
                            this.banner = Some(DashboardBanner {
                                kind: BannerKind::Error,
                                message: format!("Dashboard task failed: {join_err}"),
                            });
                        }
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn trigger_refresh(&mut self, cx: &mut Context<Self>) {
        if self.is_refreshing {
            return;
        }
        self.is_refreshing = true;
        cx.notify();

        let backend = self.backend.clone();
        let handle = self.tokio_handle.clone();

        cx.spawn(async move |weak, cx| {
            let result = handle
                .spawn(async move { backend.refresh_committed().await })
                .await;
            let _ = weak.update(cx, |this, cx| {
                this.is_refreshing = false;
                match result {
                    Ok(Ok((200, _))) => {
                        this.banner = None;
                        this.load_data(cx);
                    }
                    Ok(Ok((207, resp))) => {
                        this.banner = Some(DashboardBanner {
                            kind: BannerKind::Warning,
                            message: format!(
                                "Partial refresh: {} machine(s) failed — showing last known data",
                                resp.failed.len().max(1)
                            ),
                        });
                        this.load_data(cx);
                    }
                    Ok(Ok((_, _))) | Ok(Err(_)) | Err(_) => {
                        this.banner = Some(DashboardBanner {
                            kind: BannerKind::Error,
                            message: "Refresh failed — showing last known data".to_owned(),
                        });
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn start_poll_loop(&mut self, cx: &mut Context<Self>) {
        let task = cx.spawn(async move |weak, cx| loop {
            let delay_secs = weak
                .update(cx, |this, _| {
                    let is_backend_loading = this
                        .bundle
                        .as_ref()
                        .is_none_or(|b| b.load_status.is_loading);
                    if is_backend_loading {
                        1u64
                    } else {
                        this.bundle
                            .as_ref()
                            .map(|b| u64::from(b.budget.refresh_interval_seconds.max(5)))
                            .unwrap_or(30)
                    }
                })
                .unwrap_or(30);

            cx.background_executor()
                .timer(Duration::from_secs(delay_secs))
                .await;

            let keep_going = weak
                .update(cx, |this, cx| {
                    if !this.is_refreshing {
                        this.load_data(cx);
                    }
                })
                .is_ok();
            if !keep_going {
                break;
            }
        });
        self._poll_task = Some(task);
    }

    fn render_top_header(&self, theme: &BentoTheme, cx: &mut Context<Self>) -> Div {
        let model_summary = if self.filter.selected_models.is_empty() {
            "All models".to_owned()
        } else {
            format!("{} model(s)", self.filter.selected_models.len())
        };
        let machine_summary = if self.filter.selected_machines.is_empty() {
            "All machines".to_owned()
        } else {
            format!("{} machine(s)", self.filter.selected_machines.len())
        };
        let summary = format!(
            "{} · {} · {} · {} · {}",
            active_window_label(&self.filter),
            self.filter.granularity.label(),
            self.filter.metric.label(),
            model_summary,
            machine_summary
        );

        let icon_color = if self.is_refreshing {
            theme.accent
        } else {
            theme.text_secondary
        };
        let refresh_btn = div()
            .id("dashboard-refresh-btn")
            .size(px(26.0))
            .rounded(px(6.0))
            .bg(if self.is_refreshing {
                theme.accent_muted
            } else {
                theme.surface_subtle
            })
            .border_1()
            .border_color(if self.is_refreshing {
                theme.accent
            } else {
                theme.border_subtle
            })
            .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
            .flex()
            .items_center()
            .justify_center()
            .cursor_pointer()
            .on_click(cx.listener(|this, _, _, cx| {
                this.trigger_refresh(cx);
            }))
            .child(render_refresh_icon(icon_color));

        let mut header_row = div()
            .flex()
            .flex_row()
            .items_center()
            .justify_between()
            .gap(px(10.0))
            .w_full();

        if self.sidebar_collapsed {
            header_row = header_row.child(
                sidebar_toggle_button(("sidebar-toggle", 1usize), true, theme).on_click(
                    cx.listener(|this, _, _, cx| {
                        this.toggle_sidebar(cx);
                    }),
                ),
            );
        }

        let settings_active = self.layout_settings_open || !self.layout_prefs.hidden.is_empty();
        let settings_btn = div()
            .id("dashboard-layout-settings-btn")
            .size(px(26.0))
            .rounded(px(6.0))
            .bg(if self.layout_settings_open {
                theme.accent_muted
            } else {
                theme.surface_subtle
            })
            .border_1()
            .border_color(if settings_active {
                theme.accent
            } else {
                theme.border_subtle
            })
            .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
            .flex()
            .items_center()
            .justify_center()
            .cursor_pointer()
            .on_click(cx.listener(|this, _, _, cx| {
                this.toggle_layout_settings(cx);
            }))
            .child(render_settings_gear_icon(if settings_active {
                theme.accent
            } else {
                theme.text_secondary
            }));

        header_row = header_row
            .min_w_0()
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .overflow_hidden()
                    .text_xs()
                    .text_color(theme.text_secondary)
                    .truncate()
                    .child(summary),
            )
            .child(
                div()
                    .flex()
                    .flex_row()
                    .flex_none()
                    .items_center()
                    .gap(px(6.0))
                    .child(settings_btn)
                    .child(refresh_btn),
            );

        bento_card(theme).w_full().py(px(10.0)).child(header_row)
    }

    fn render_chart_card(&self, theme: &BentoTheme, cx: &mut Context<Self>) -> AnyElement {
        let title = match self.filter.metric {
            MetricKind::Cost => "Usage Cost Over Time",
            MetricKind::Tokens => "Token Usage Over Time",
        };
        let window_label = active_window_label(&self.filter);
        let subtitle = self.bundle.as_ref().map(|b| {
            let total_text = match self.filter.metric {
                MetricKind::Cost => format_usd(b.cost_series.total_usd),
                MetricKind::Tokens => format_compact_tokens(b.metrics.total_tokens),
            };
            SharedString::from(format!(
                "{} · Stacked by {} · {}",
                window_label,
                self.filter.stack_by.label(),
                total_text
            ))
        });

        let at_latest = self.filter.custom_range.is_none();
        let next_btn = if at_latest {
            disabled_header_icon_btn(">", theme).into_any_element()
        } else {
            header_icon_btn(("chart-pan-next", 0usize), ">", theme)
                .on_click(cx.listener(|this, _, _, cx| {
                    this.pan_period(1, cx);
                }))
                .into_any_element()
        };
        let latest_btn = if at_latest {
            disabled_header_icon_btn(">>", theme).into_any_element()
        } else {
            header_icon_btn(("chart-pan-latest", 0usize), ">>", theme)
                .on_click(cx.listener(|this, _, _, cx| {
                    this.reset_to_latest_period(cx);
                }))
                .into_any_element()
        };

        let options_btn = div()
            .id("chart-options-btn")
            .size(px(26.0))
            .rounded(px(6.0))
            .bg(if self.chart_options_open {
                theme.accent_muted
            } else {
                theme.surface_subtle
            })
            .border_1()
            .border_color(if self.chart_options_open {
                theme.accent
            } else {
                theme.border_subtle
            })
            .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
            .flex()
            .items_center()
            .justify_center()
            .cursor_pointer()
            .on_click(cx.listener(|this, _, _, cx| {
                this.toggle_chart_options(cx);
            }))
            .child(render_sliders_icon(if self.chart_options_open {
                theme.accent
            } else {
                theme.text_secondary
            }));

        let nav_row = div()
            .flex()
            .flex_row()
            .items_center()
            .gap(px(4.0))
            .child(
                header_icon_btn(("chart-pan-prev", 0usize), "<", theme).on_click(cx.listener(
                    |this, _, _, cx| {
                        this.pan_period(-1, cx);
                    },
                )),
            )
            .child(next_btn)
            .child(latest_btn)
            .child(options_btn);

        let show_loading = self.bundle.as_ref().map_or(self.is_loading, |b| {
            b.cost_series.points.is_empty() && b.load_status.is_loading
        });

        let body = if show_loading {
            div()
                .h(px(220.0))
                .w_full()
                .flex()
                .items_center()
                .justify_center()
                .text_xs()
                .text_color(theme.text_muted)
                .child("Loading usage data...")
                .into_any_element()
        } else {
            self.chart.clone().into_any_element()
        };

        render_section_shell(
            DashboardSectionId::Chart,
            title,
            subtitle,
            Some("Drag chart to pan. Drag header to move."),
            Some(nav_row),
            body,
            theme,
            cx,
        )
    }
}

impl Render for DashboardView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        if !cx.has_active_drag() && self.drag_preview.is_some() {
            self.drag_preview = None;
        }
        let appearance = window.appearance();
        let is_dark = is_dark_appearance(appearance);
        let theme = BentoTheme::from_window_appearance(appearance);

        if self.last_is_dark != Some(is_dark) {
            self.last_is_dark = Some(is_dark);
            let chart_theme = ChartTheme::from_bento(&theme);
            self.chart.update(cx, |chart, cx| {
                chart.set_theme(chart_theme, cx);
            });
            self.sync_chart_data(is_dark, cx);
        }

        let mut content = div()
            .flex()
            .flex_col()
            .gap(px(12.0))
            .w_full()
            .px(px(16.0))
            .pt(px(34.0))
            .pb(px(16.0));

        if let Some(banner) = &self.banner {
            let accent = match banner.kind {
                BannerKind::Warning => theme.warning,
                BannerKind::Error => theme.critical,
            };
            content = content.child(
                div()
                    .w_full()
                    .px(px(12.0))
                    .py(px(8.0))
                    .rounded(px(theme.tile_radius))
                    .bg(theme.surface_elevated)
                    .border_1()
                    .border_color(accent)
                    .text_xs()
                    .text_color(theme.text_primary)
                    .child(banner.message.clone()),
            );
        }

        content = content.child(self.render_top_header(&theme, cx));

        if let Some(bundle) = &self.bundle {
            let now = Utc::now();
            let display_rows = self
                .layout_prefs
                .visible_rows_with_preview(self.drag_preview);
            let mut rendered_any = false;
            for (row_idx, row_ids) in display_rows.into_iter().enumerate() {
                rendered_any = true;
                let row_ids_for_move = row_ids.clone();
                let mut row_div = div()
                    .id(("dashboard-row", row_idx))
                    .flex()
                    .flex_row()
                    .items_stretch()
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
                            let rel_x = (f32::from(event.event.position.x - event.bounds.origin.x)
                                / w)
                                .clamp(0.0, 1.0);
                            let rel_y = (f32::from(event.event.position.y - event.bounds.origin.y)
                                / h)
                                .clamp(0.0, 1.0);
                            let non_dragged: Vec<DashboardSectionId> = row_ids_for_move
                                .iter()
                                .copied()
                                .filter(|id| *id != dragged)
                                .collect();
                            if let Some(placement) = classify_row_drop(rel_x, rel_y, &non_dragged) {
                                this.update_drag_preview(
                                    DragDropPreview { dragged, placement },
                                    cx,
                                );
                            }
                        },
                    ))
                    .on_drop(cx.listener(|this, _dragged: &DraggedSection, _, cx| {
                        this.commit_drag_drop(cx);
                    }));

                for section_id in row_ids {
                    let is_ghost = self.drag_preview.is_some_and(|p| p.dragged == section_id);
                    let cell = if is_ghost {
                        render_ghost_section_placeholder(section_id, &theme)
                    } else {
                        match section_id {
                            DashboardSectionId::Overview => {
                                let kpi_body =
                                    render_kpi_row(bundle, &self.filter, self.tz, &theme)
                                        .into_any_element();
                                render_section_shell(
                                    DashboardSectionId::Overview,
                                    "Overview",
                                    None,
                                    Some("Total cost, budget, tokens, and sessions. Drag header to move."),
                                    None,
                                    kpi_body,
                                    &theme,
                                    cx,
                                )
                            }
                            DashboardSectionId::Subscription => {
                                let (updated_sub, grid) = render_subscription_usage_body(
                                    Some(&bundle.rate_limits),
                                    now,
                                    self.tz,
                                    &theme,
                                );
                                render_section_shell(
                                    DashboardSectionId::Subscription,
                                    "Subscription Usage",
                                    updated_sub,
                                    Some("Drag header to move."),
                                    None,
                                    grid.into_any_element(),
                                    &theme,
                                    cx,
                                )
                            }
                            DashboardSectionId::Chart => self.render_chart_card(&theme, cx),
                            DashboardSectionId::Machines => {
                                let machines = build_machine_breakdown(
                                    &bundle.machines,
                                    &bundle.machine_status,
                                    &bundle.metrics,
                                );
                                let sub = SharedString::from(format!("{} tracked", machines.len()));
                                let body =
                                    render_machines_body(&machines, &self.filter, &theme, cx)
                                        .into_any_element();
                                render_section_shell(
                                    DashboardSectionId::Machines,
                                    "Machines",
                                    Some(sub),
                                    Some("Click a machine to filter. Drag header to move."),
                                    None,
                                    body,
                                    &theme,
                                    cx,
                                )
                            }
                            DashboardSectionId::Directories => {
                                let directories = build_directory_breakdown_from_series(
                                    &bundle.directory_series,
                                    &self.dir_labels,
                                    &self.filter,
                                );
                                let sub =
                                    SharedString::from(format!("{} active", directories.len()));
                                let body =
                                    render_directories_body(&directories, &self.filter, &theme, cx)
                                        .into_any_element();
                                render_section_shell(
                                    DashboardSectionId::Directories,
                                    "Directories",
                                    Some(sub),
                                    Some("Click a directory to filter. Drag header to move."),
                                    None,
                                    body,
                                    &theme,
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
                    bento_card(&theme)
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
                            pill_button(
                                ("empty-open-settings", 0usize),
                                "Open Panel Settings",
                                true,
                                &theme,
                            )
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.toggle_layout_settings(cx);
                            })),
                        ),
                );
            }
        } else {
            content = content.child(
                bento_card(&theme).w_full().child(
                    div()
                        .py(px(32.0))
                        .flex()
                        .items_center()
                        .justify_center()
                        .text_sm()
                        .text_color(theme.text_muted)
                        .child("Loading AI Usage Gauge dashboard..."),
                ),
            );
        }

        let main_pane = div()
            .id("dashboard-scroll-root")
            .flex_1()
            .min_w_0()
            .h_full()
            .overflow_y_scroll()
            .on_drop(cx.listener(|this, _dragged: &DraggedSection, _, cx| {
                this.commit_drag_drop(cx);
            }))
            .child(content);

        let mut root = div()
            .relative()
            .flex()
            .flex_row()
            .size_full()
            .bg(theme.window_tint);

        if !self.sidebar_collapsed {
            root = root.child(render_dashboard_sidebar(
                &self.filter,
                self.bundle.as_ref(),
                is_dark,
                &theme,
                cx,
            ));
        }

        root = root.child(main_pane);
        if self.layout_settings_open {
            root = root.child(render_layout_settings_modal(&self.layout_prefs, &theme, cx));
        } else if self.chart_options_open {
            root = root.child(render_chart_options_popup(&self.filter, &theme, cx));
        }
        root
    }
}

fn is_dark_appearance(appearance: WindowAppearance) -> bool {
    matches!(
        appearance,
        WindowAppearance::Dark | WindowAppearance::VibrantDark
    )
}
