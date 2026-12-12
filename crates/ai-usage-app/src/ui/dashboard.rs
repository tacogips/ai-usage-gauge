use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use chrono::Utc;
use chrono_tz::Tz;
use emaki_gpui::kit::bento::{bento_disabled_header_icon_btn, bento_header_icon_btn, BentoTheme};
use emaki_gpui::kit::bento_icons::render_sliders_icon;
use emaki_gpui::kit::charts::{ChartTheme, StackedBarChart, StackedBarConfig, StackedBarEvent};
use gpui::prelude::*;
use gpui::{
    div, px, AnyElement, Context, Entity, SharedString, Subscription, Task, Window,
    WindowAppearance,
};

use ai_usage_core::types::CommandPathStatus;

use crate::dashboard_model::{
    allocate_directory_labels, build_stacked_chart_data, format_compact_tokens, format_usd,
    DashboardFilterState, Granularity, MetricKind, RangePreset, StackBy,
};
use crate::settings_model::SettingsToggleRequest;
use crate::ui::backend::{DashboardBundle, UiBackend};
use crate::ui::command_paths::{CommandPathsEditor, CommandPathsEvent};
use crate::ui::dashboard_grid::{append_bento_rows, SliceLoadingState};
use crate::ui::dashboard_layout::{
    render_layout_settings_modal, render_section_shell, DashboardLayoutPrefs, DashboardSectionId,
    DragDropPreview, DraggedSection,
};
use crate::ui::dashboard_panes::render_subscription_options_popup;
use crate::ui::dashboard_sidebar::{
    active_window_label, render_chart_options_popup, render_dashboard_sidebar, render_top_header,
    shift_filter_period,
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
    pub(crate) tz: Tz,
    pub(crate) filter: DashboardFilterState,
    pub(crate) bundle: Option<DashboardBundle>,
    pub(crate) dir_labels: BTreeMap<(String, String), String>,
    chart: Entity<StackedBarChart>,
    is_cost_metric: Arc<AtomicBool>,
    last_is_dark: Option<bool>,
    is_loading: bool,
    is_refreshing: bool,
    banner: Option<DashboardBanner>,
    pub(crate) sidebar_collapsed: bool,
    pub(crate) layout_prefs: DashboardLayoutPrefs,
    layout_path: PathBuf,
    layout_settings_open: bool,
    chart_options_open: bool,
    pub(crate) subscription_options_open: bool,
    cmd_paths_open: bool,
    pub(crate) command_paths: Vec<CommandPathStatus>,
    cmd_editor: Entity<CommandPathsEditor>,
    pub(crate) drag_preview: Option<DragDropPreview>,
    pub(crate) slice_state: SliceLoadingState,
    load_generation: u64,
    _chart_sub: Subscription,
    _cmd_sub: Subscription,
    _poll_task: Option<Task<()>>,
    _spinner_task: Option<Task<()>>,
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
        let cmd_editor = cx.new(|cx| CommandPathsEditor::new(Vec::new(), true, cx));
        let cmd_sub = cx.subscribe(
            &cmd_editor,
            |this, _, event: &CommandPathsEvent, cx| match event {
                CommandPathsEvent::SavePath { id, path } => {
                    this.save_command_path(id.clone(), path.clone(), cx);
                }
                CommandPathsEvent::Close => {
                    this.cmd_paths_open = false;
                    cx.notify();
                }
            },
        );

        let layout_path = DashboardLayoutPrefs::default_path();
        let layout_prefs = DashboardLayoutPrefs::load_from_path(&layout_path);

        let mut view = Self {
            backend,
            tokio_handle,
            tz,
            filter: DashboardFilterState::default(),
            bundle: Some(DashboardBundle::empty(Utc::now())),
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
            subscription_options_open: false,
            cmd_paths_open: false,
            command_paths: Vec::new(),
            cmd_editor,
            drag_preview: None,
            slice_state: SliceLoadingState::default(),
            load_generation: 0,
            _chart_sub: chart_sub,
            _cmd_sub: cmd_sub,
            _poll_task: None,
            _spinner_task: None,
        };
        view.load_data(cx);
        view.load_command_paths(cx);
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
        if self.chart_options_open {
            self.subscription_options_open = false;
        }
        cx.notify();
    }

    pub(crate) fn toggle_subscription_options(&mut self, cx: &mut Context<Self>) {
        self.subscription_options_open = !self.subscription_options_open;
        if self.subscription_options_open {
            self.chart_options_open = false;
        }
        cx.notify();
    }

    pub(crate) fn close_subscription_options(&mut self, cx: &mut Context<Self>) {
        if self.subscription_options_open {
            self.subscription_options_open = false;
            cx.notify();
        }
    }

    pub(crate) fn toggle_provider_visible(&mut self, key: &str, cx: &mut Context<Self>) {
        self.layout_prefs.toggle_provider_visible(key);
        let _ = self.layout_prefs.save_to_path(&self.layout_path);
        cx.notify();
    }

    pub(crate) fn show_all_providers(&mut self, cx: &mut Context<Self>) {
        self.layout_prefs.show_all_providers();
        let _ = self.layout_prefs.save_to_path(&self.layout_path);
        cx.notify();
    }

    pub(crate) fn open_command_paths_modal(&mut self, cx: &mut Context<Self>) {
        self.layout_settings_open = false;
        self.chart_options_open = false;
        self.subscription_options_open = false;
        self.cmd_paths_open = true;
        self.load_command_paths(cx);
        cx.notify();
    }

    fn load_command_paths(&mut self, cx: &mut Context<Self>) {
        let backend = self.backend.clone();
        let handle = self.tokio_handle.clone();
        cx.spawn(async move |weak, cx| {
            let res = handle
                .spawn(async move { backend.load_settings().await })
                .await;
            let _ = weak.update(cx, |this, cx| {
                if let Ok(Ok(snap)) = res {
                    this.command_paths = snap.command_paths.clone();
                    this.cmd_editor
                        .update(cx, |ed, cx| ed.sync_statuses(snap.command_paths, cx));
                    cx.notify();
                }
            });
        })
        .detach();
    }

    fn save_command_path(&mut self, id: String, path: String, cx: &mut Context<Self>) {
        let req = SettingsToggleRequest {
            kind: "commandPath".to_owned(),
            key: format!("{id}={path}"),
        };
        let backend = self.backend.clone();
        let handle = self.tokio_handle.clone();
        cx.spawn(async move |weak, cx| {
            let res = handle
                .spawn(async move { backend.toggle_setting(req).await })
                .await;
            let _ = weak.update(cx, |this, cx| match res {
                Ok(Ok(snap)) => {
                    this.command_paths = snap.command_paths.clone();
                    this.cmd_editor
                        .update(cx, |ed, cx| ed.sync_statuses(snap.command_paths, cx));
                    this.trigger_refresh(cx);
                    cx.notify();
                }
                Ok(Err(err)) => {
                    this.banner = Some(DashboardBanner {
                        kind: BannerKind::Error,
                        message: format!("Failed to save command path: {err}"),
                    });
                    cx.notify();
                }
                Err(_) => {}
            });
        })
        .detach();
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
        if id == DashboardSectionId::Directories
            && self.layout_prefs.is_visible(id)
            && !self.slice_state.directories_ready
        {
            self.load_directories_only(self.load_generation, cx);
            self.ensure_spinner_timer(cx);
        }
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
        if !self.slice_state.directories_ready {
            self.load_directories_only(self.load_generation, cx);
            self.ensure_spinner_timer(cx);
        }
        cx.notify();
    }

    pub(crate) fn select_range_preset(&mut self, preset: RangePreset, cx: &mut Context<Self>) {
        if self.filter.range != preset || self.filter.custom_range.is_some() {
            self.filter.range = preset;
            self.filter.custom_range = None;
            self.chart
                .update(cx, |chart, cx| chart.scroll_to_latest(cx));
            self.invalidate_cost_slices_and_reload(cx);
        }
    }

    pub(crate) fn select_granularity(&mut self, gran: Granularity, cx: &mut Context<Self>) {
        if self.filter.granularity != gran {
            self.filter.granularity = gran;
            self.invalidate_cost_slices_and_reload(cx);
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

    fn needs_directories_slice(&self) -> bool {
        self.layout_prefs
            .is_visible(DashboardSectionId::Directories)
            || self.filter.stack_by == StackBy::Directory
            || !self.filter.selected_directories.is_empty()
    }

    fn invalidate_cost_slices_and_reload(&mut self, cx: &mut Context<Self>) {
        self.slice_state.core_ready = false;
        if self.needs_directories_slice() {
            self.slice_state.directories_ready = false;
        }
        self.load_data(cx);
        cx.notify();
    }

    fn ensure_spinner_timer(&mut self, cx: &mut Context<Self>) {
        if self._spinner_task.is_some() || !self.slice_state.any_visible_loading(&self.layout_prefs)
        {
            return;
        }
        let task = cx.spawn(async move |weak, cx| loop {
            cx.background_executor()
                .timer(Duration::from_millis(45))
                .await;
            let keep_spinning = weak
                .update(cx, |this, cx| {
                    if this.slice_state.any_visible_loading(&this.layout_prefs) {
                        this.slice_state.advance_spinner();
                        cx.notify();
                        true
                    } else {
                        this._spinner_task = None;
                        false
                    }
                })
                .unwrap_or(false);
            if !keep_spinning {
                break;
            }
        });
        self._spinner_task = Some(task);
    }

    fn load_directories_only(&mut self, generation: u64, cx: &mut Context<Self>) {
        if self.slice_state.directories_loading {
            return;
        }
        self.slice_state.directories_loading = true;
        let backend = self.backend.clone();
        let filter = self.filter.clone();
        let handle = self.tokio_handle.clone();
        cx.spawn(async move |weak, cx| {
            let result = handle
                .spawn(async move { backend.load_directories_slice(&filter).await })
                .await;
            let _ = weak.update(cx, |this, cx| {
                this.slice_state.directories_loading = false;
                if this.load_generation != generation {
                    return;
                }
                if let Ok(Ok(slice)) = result {
                    this.dir_labels = allocate_directory_labels(&slice.subdirectories);
                    if let Some(bundle) = &mut this.bundle {
                        bundle.directory_series = slice.directory_series;
                        bundle.subdirectories = slice.subdirectories;
                    }
                    this.slice_state.directories_ready = true;
                    if this.filter.stack_by == StackBy::Directory {
                        let is_dark = this.last_is_dark.unwrap_or(true);
                        this.sync_chart_data(is_dark, cx);
                    }
                    cx.notify();
                }
            });
        })
        .detach();
    }

    fn load_data(&mut self, cx: &mut Context<Self>) {
        self.load_generation = self.load_generation.wrapping_add(1);
        let generation = self.load_generation;
        self.is_loading = true;
        self.slice_state.directories_loading = false;
        self.ensure_spinner_timer(cx);

        // 1. Core slice (Overview, Chart, Machines, Sidebar) — < 10ms from pre-seeded cache.
        {
            let backend = self.backend.clone();
            let filter = self.filter.clone();
            let handle = self.tokio_handle.clone();
            cx.spawn(async move |weak, cx| {
                let result = handle
                    .spawn(async move { backend.load_core_slice(&filter).await })
                    .await;
                let _ = weak.update(cx, |this, cx| {
                    if this.load_generation != generation {
                        return;
                    }
                    this.is_loading = false;
                    match result {
                        Ok(Ok(core)) => {
                            let bundle = this
                                .bundle
                                .get_or_insert_with(|| DashboardBundle::empty(Utc::now()));
                            bundle.metrics = core.metrics;
                            bundle.cost_series = core.cost_series;
                            bundle.budget = core.budget;
                            bundle.machines = core.machines;
                            bundle.machine_status = core.machine_status;
                            bundle.load_status = core.load_status;
                            bundle.chart_colors = core.chart_colors;
                            this.slice_state.core_ready = true;
                            let is_dark = this.last_is_dark.unwrap_or(true);
                            this.sync_chart_data(is_dark, cx);
                        }
                        Ok(Err(err)) => {
                            if !this.slice_state.core_ready {
                                this.banner = Some(DashboardBanner {
                                    kind: BannerKind::Error,
                                    message: format!("Failed to load dashboard data: {err}"),
                                });
                            }
                        }
                        Err(join_err) => {
                            if !this.slice_state.core_ready {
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

        // 2. Subscription Usage slice: fast cached snapshot (< 1ms) first, then live refresh in background.
        {
            let backend_cached = self.backend.clone();
            let handle_cached = self.tokio_handle.clone();
            let need_cached_first = !self.slice_state.rate_limits_ready;
            if need_cached_first {
                cx.spawn(async move |weak, cx| {
                    let res = handle_cached
                        .spawn(async move { backend_cached.load_rate_limits_slice(true).await })
                        .await;
                    let _ = weak.update(cx, |this, cx| {
                        if let Ok(Ok(rl)) = res {
                            if !rl.providers.is_empty() && !this.slice_state.rate_limits_ready {
                                if let Some(bundle) = &mut this.bundle {
                                    bundle.rate_limits = rl;
                                }
                                this.slice_state.rate_limits_ready = true;
                                cx.notify();
                            }
                        }
                    });
                })
                .detach();
            }

            let backend_live = self.backend.clone();
            let handle_live = self.tokio_handle.clone();
            cx.spawn(async move |weak, cx| {
                let res = handle_live
                    .spawn(async move { backend_live.load_rate_limits_slice(false).await })
                    .await;
                let _ = weak.update(cx, |this, cx| {
                    if let Ok(Ok(rl)) = res {
                        if let Some(bundle) = &mut this.bundle {
                            bundle.rate_limits = rl;
                        }
                        this.slice_state.rate_limits_ready = true;
                        cx.notify();
                    }
                });
            })
            .detach();
        }

        // 3. Lazy Directories slice: ONLY fetched if Directories panel is visible or needed by filter.
        if self.needs_directories_slice() {
            self.load_directories_only(generation, cx);
        } else {
            self.slice_state.directories_ready = false;
        }
    }

    pub(crate) fn trigger_refresh(&mut self, cx: &mut Context<Self>) {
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

    pub(crate) fn render_chart_card(
        &self,
        theme: &BentoTheme,
        cx: &mut Context<Self>,
    ) -> AnyElement {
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
            bento_disabled_header_icon_btn(">", theme).into_any_element()
        } else {
            bento_header_icon_btn(("chart-pan-next", 0usize), ">", theme)
                .on_click(cx.listener(|this, _, _, cx| {
                    this.pan_period(1, cx);
                }))
                .into_any_element()
        };
        let latest_btn = if at_latest {
            bento_disabled_header_icon_btn(">>", theme).into_any_element()
        } else {
            bento_header_icon_btn(("chart-pan-latest", 0usize), ">>", theme)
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
                bento_header_icon_btn(("chart-pan-prev", 0usize), "<", theme).on_click(
                    cx.listener(|this, _, _, cx| {
                        this.pan_period(-1, cx);
                    }),
                ),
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

        content = content.child(render_top_header(
            &self.filter,
            &self.command_paths,
            self.sidebar_collapsed,
            self.is_refreshing,
            self.layout_settings_open,
            !self.layout_prefs.hidden.is_empty(),
            &theme,
            cx,
        ));

        content = append_bento_rows(
            self,
            content,
            f32::from(window.viewport_size().width),
            &theme,
            cx,
        );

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
                self.bundle.as_ref().filter(|_| self.slice_state.core_ready),
                is_dark,
                &theme,
                cx,
            ));
        }

        root = root.child(main_pane);
        if self.cmd_paths_open {
            root = root.child(self.cmd_editor.clone());
        } else if self.layout_settings_open {
            root = root.child(render_layout_settings_modal(&self.layout_prefs, &theme, cx));
        } else if self.chart_options_open {
            root = root.child(render_chart_options_popup(&self.filter, &theme, cx));
        } else if self.subscription_options_open {
            root = root.child(render_subscription_options_popup(
                &self.layout_prefs.hidden_providers,
                &theme,
                cx,
            ));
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
