use std::collections::BTreeSet;

use chrono::{Duration as ChronoDuration, NaiveDate};
use emaki_gpui::kit::bento::{bento_card, BentoTheme};
use emaki_gpui::kit::icon_button::tooltip_view;
use gpui::prelude::*;
use gpui::{
    canvas, div, hsla, point, px, AnyElement, Context, Div, FontWeight, Hsla, PathBuilder,
    SharedString,
};

use ai_usage_core::types::CommandPathStatus;

use crate::dashboard_model::{
    deterministic_series_color, DashboardFilterState, Granularity, MetricKind, RangePreset, StackBy,
};
use crate::ui::backend::DashboardBundle;
use crate::ui::command_paths::{missing_commands_summary, render_warning_icon};
use crate::ui::dashboard::DashboardView;
use crate::ui::dashboard_layout::{
    bento_icon_theme, opaque_color, render_hide_icon, render_refresh_icon,
    render_settings_gear_icon,
};

pub fn collect_available_models(bundle: Option<&DashboardBundle>) -> Vec<String> {
    let mut models = BTreeSet::new();
    if let Some(b) = bundle {
        for pt in &b.cost_series.points {
            let name = pt.model.trim();
            models.insert(if name.is_empty() {
                "unknown".to_owned()
            } else {
                name.to_owned()
            });
        }
        for rec in &b.metrics.records {
            let name = rec.model.trim();
            if !name.is_empty() {
                models.insert(name.to_owned());
            }
        }
    }
    models.into_iter().collect()
}

pub fn render_dashboard_sidebar(
    filter: &DashboardFilterState,
    bundle: Option<&DashboardBundle>,
    is_dark: bool,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> AnyElement {
    let header = div()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .w_full()
        .child(
            div()
                .text_sm()
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(theme.text_primary)
                .child("Filters"),
        )
        .child(
            sidebar_toggle_button(("sidebar-toggle", 0usize), false, theme).on_click(cx.listener(
                |this, _, _, cx| {
                    this.toggle_sidebar(cx);
                },
            )),
        );

    let range_section = render_range_section(filter, theme, cx);
    let models_section = render_models_section(filter, bundle, is_dark, theme, cx);
    let machines_section = render_machines_section(filter, bundle, theme, cx);

    let panel = bento_card(theme)
        .w_full()
        .gap(px(14.0))
        .child(header)
        .child(section_divider(theme))
        .child(range_section)
        .child(section_divider(theme))
        .child(models_section)
        .child(section_divider(theme))
        .child(machines_section);

    div()
        .id("dashboard-left-pane")
        .flex_none()
        .w(px(252.0))
        .h_full()
        .pl(px(14.0))
        .pt(px(34.0))
        .pb(px(16.0))
        .overflow_y_scroll()
        .child(panel)
        .into_any_element()
}

fn render_range_section(
    filter: &DashboardFilterState,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> Div {
    let mut preset_row = div().flex().flex_row().flex_wrap().gap(px(4.0));
    for (idx, preset) in RangePreset::ALL.into_iter().enumerate() {
        let active = filter.range == preset && filter.custom_range.is_none();
        preset_row = preset_row.child(
            pill_button(("sb-range", idx), preset.label(), active, theme).on_click(cx.listener(
                move |this, _, _, cx| {
                    this.select_range_preset(preset, cx);
                },
            )),
        );
    }

    let window_label = active_window_label(filter);
    let at_latest = filter.custom_range.is_none();
    let next_btn = if at_latest {
        disabled_header_icon_btn(">", theme).into_any_element()
    } else {
        header_icon_btn(("sb-pan-next", 0usize), ">", theme)
            .on_click(cx.listener(|this, _, _, cx| {
                this.pan_period(1, cx);
            }))
            .into_any_element()
    };
    let now_btn = if at_latest {
        disabled_header_icon_btn(">>", theme).into_any_element()
    } else {
        header_icon_btn(("sb-pan-latest", 0usize), ">>", theme)
            .on_click(cx.listener(|this, _, _, cx| {
                this.reset_to_latest_period(cx);
            }))
            .into_any_element()
    };

    let nav_row = div()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .gap(px(4.0))
        .w_full()
        .child(
            header_icon_btn(("sb-pan-prev", 0usize), "<", theme).on_click(cx.listener(
                |this, _, _, cx| {
                    this.pan_period(-1, cx);
                },
            )),
        )
        .child(
            div()
                .flex_1()
                .text_center()
                .text_xs()
                .font_weight(FontWeight::MEDIUM)
                .text_color(theme.text_secondary)
                .truncate()
                .child(window_label),
        )
        .child(next_btn)
        .child(now_btn);

    div()
        .flex()
        .flex_col()
        .gap(px(6.0))
        .w_full()
        .child(section_label("Date Range", theme))
        .child(preset_row)
        .child(nav_row)
}

fn render_models_section(
    filter: &DashboardFilterState,
    bundle: Option<&DashboardBundle>,
    is_dark: bool,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> Div {
    let models = collect_available_models(bundle);
    let all_selected = filter.selected_models.is_empty();

    let header = div()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .w_full()
        .child(section_label("Models", theme))
        .child(
            pill_button(("sb-models-all", 0usize), "All", all_selected, theme).on_click(
                cx.listener(|this, _, _, cx| {
                    this.select_all_models(cx);
                }),
            ),
        );

    let mut list = div().flex().flex_col().gap(px(4.0)).w_full();
    if models.is_empty() {
        list = list.child(
            div()
                .text_xs()
                .text_color(theme.text_muted)
                .child("No models in range"),
        );
    } else {
        for (idx, model) in models.into_iter().enumerate() {
            let selected = filter.selected_models.contains(&model);
            let included = filter.is_model_selected(&model);
            let swatch_color = bundle
                .map(|b| {
                    deterministic_series_color(&model, StackBy::Model, &b.chart_colors, is_dark)
                })
                .unwrap_or(theme.accent);
            let model_id = model.clone();

            let row = div()
                .id(("sb-model-row", idx))
                .flex()
                .flex_row()
                .items_center()
                .gap(px(7.0))
                .w_full()
                .px(px(8.0))
                .py(px(5.0))
                .rounded(px(6.0))
                .bg(if selected {
                    theme.accent_muted
                } else {
                    theme.surface_subtle
                })
                .border_1()
                .border_color(if selected {
                    theme.accent
                } else {
                    theme.border_subtle
                })
                .opacity(if included { 1.0 } else { 0.48 })
                .cursor_pointer()
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.toggle_model_filter(&model_id, cx);
                }))
                .child(
                    div()
                        .flex_none()
                        .size(px(8.0))
                        .rounded_full()
                        .bg(swatch_color),
                )
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .text_xs()
                        .font_weight(if selected {
                            FontWeight::SEMIBOLD
                        } else {
                            FontWeight::NORMAL
                        })
                        .text_color(theme.text_primary)
                        .truncate()
                        .child(SharedString::from(model)),
                );
            list = list.child(row);
        }
    }

    div()
        .flex()
        .flex_col()
        .gap(px(6.0))
        .w_full()
        .child(header)
        .child(list)
}

fn render_machines_section(
    filter: &DashboardFilterState,
    bundle: Option<&DashboardBundle>,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> Div {
    let mut row = div().flex().flex_row().flex_wrap().gap(px(4.0)).child(
        pill_button(
            ("sb-machine", 0usize),
            "All",
            filter.selected_machines.is_empty(),
            theme,
        )
        .on_click(cx.listener(|this, _, _, cx| {
            this.select_all_machines(cx);
        })),
    );

    if let Some(b) = bundle {
        for (idx, m) in b.machines.machines.iter().filter(|m| m.enabled).enumerate() {
            let active = filter.selected_machines.contains(&m.id);
            let id = m.id.clone();
            row = row.child(
                pill_button(
                    ("sb-machine", idx + 1),
                    m.display_name.clone(),
                    active,
                    theme,
                )
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.toggle_machine_filter(&id, cx);
                })),
            );
        }
    }

    div()
        .flex()
        .flex_col()
        .gap(px(6.0))
        .w_full()
        .child(section_label("Machines", theme))
        .child(row)
}

pub(crate) fn pill_button(
    id: (&'static str, usize),
    label: impl Into<SharedString>,
    active: bool,
    theme: &BentoTheme,
) -> gpui::Stateful<Div> {
    div()
        .id(id)
        .px(px(9.0))
        .py(px(4.0))
        .rounded(px(6.0))
        .bg(if active {
            theme.accent_muted
        } else {
            theme.surface_subtle
        })
        .border_1()
        .border_color(if active {
            theme.accent
        } else {
            theme.border_subtle
        })
        .text_xs()
        .font_weight(if active {
            FontWeight::SEMIBOLD
        } else {
            FontWeight::NORMAL
        })
        .text_color(if active {
            theme.text_primary
        } else {
            theme.text_secondary
        })
        .cursor_pointer()
        .child(label.into())
}

pub(crate) fn render_sliders_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let x0 = f32::from(bounds.origin.x) + 2.0;
            let x1 = f32::from(bounds.origin.x) + f32::from(bounds.size.width) - 2.0;
            let y0 = f32::from(bounds.origin.y) + 3.5;
            let y1 = f32::from(bounds.origin.y) + f32::from(bounds.size.height) * 0.5;
            let y2 = f32::from(bounds.origin.y) + f32::from(bounds.size.height) - 3.5;
            let w = (x1 - x0).max(4.0);

            let mut lines = PathBuilder::stroke(px(1.4));
            for (y, knob_t) in [(y0, 0.30f32), (y1, 0.72), (y2, 0.42)] {
                let kx = x0 + w * knob_t;
                lines.move_to(point(px(x0), px(y)));
                lines.line_to(point(px(x1), px(y)));
                // Vertical slider knob tick
                lines.move_to(point(px(kx), px(y - 2.0)));
                lines.line_to(point(px(kx), px(y + 2.0)));
            }
            if let Ok(path) = lines.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(15.0))
}

pub(crate) fn render_chart_options_popup(
    filter: &DashboardFilterState,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> AnyElement {
    let mut gran_row = div().flex().flex_row().flex_wrap().gap(px(4.0));
    for (idx, gran) in Granularity::ALL.into_iter().enumerate() {
        let active = filter.granularity == gran;
        gran_row = gran_row.child(
            pill_button(("cp-gran", idx), gran.label(), active, theme).on_click(cx.listener(
                move |this, _, _, cx| {
                    this.select_granularity(gran, cx);
                },
            )),
        );
    }

    let mut metric_row = div().flex().flex_row().flex_wrap().gap(px(4.0));
    for (idx, metric) in MetricKind::ALL.into_iter().enumerate() {
        let active = filter.metric == metric;
        metric_row = metric_row.child(
            pill_button(("cp-metric", idx), metric.label(), active, theme).on_click(cx.listener(
                move |this, _, _, cx| {
                    this.select_metric(metric, cx);
                },
            )),
        );
    }

    let mut stack_row = div().flex().flex_row().flex_wrap().gap(px(4.0));
    for (idx, stack) in StackBy::ALL.into_iter().enumerate() {
        let active = filter.stack_by == stack;
        stack_row = stack_row.child(
            pill_button(("cp-stack", idx), stack.label(), active, theme).on_click(cx.listener(
                move |this, _, _, cx| {
                    this.select_stack_by(stack, cx);
                },
            )),
        );
    }

    let close_btn = div()
        .id("chart-options-close")
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
        .flex()
        .items_center()
        .justify_center()
        .cursor_pointer()
        .on_click(cx.listener(|this, _, _, cx| {
            this.close_chart_options(cx);
        }))
        .child(render_hide_icon(theme.text_secondary));

    let popup = bento_card(theme)
        .id("chart-options-dialog")
        .occlude()
        .w(px(300.0))
        .bg(opaque_color(theme.surface_elevated))
        .border_color(theme.border)
        .gap(px(12.0))
        .on_click(|_, _, cx| {
            cx.stop_propagation();
        })
        .child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .justify_between()
                .w_full()
                .child(
                    div()
                        .text_sm()
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(theme.text_primary)
                        .child("Chart Options"),
                )
                .child(close_btn),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(6.0))
                .child(section_label("Granularity", theme))
                .child(gran_row),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(6.0))
                .child(section_label("Metric", theme))
                .child(metric_row),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(6.0))
                .child(section_label("Stack By", theme))
                .child(stack_row),
        );

    div()
        .id("chart-options-backdrop")
        .absolute()
        .inset_0()
        .bg(hsla(0.0, 0.0, 0.0, 0.30))
        .flex()
        .items_center()
        .justify_center()
        .on_click(cx.listener(|this, _, _, cx| {
            this.close_chart_options(cx);
        }))
        .child(popup)
        .into_any_element()
}

pub(crate) fn header_icon_btn(
    id: (&'static str, usize),
    label: &'static str,
    theme: &BentoTheme,
) -> gpui::Stateful<Div> {
    div()
        .id(id)
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
        .flex()
        .items_center()
        .justify_center()
        .text_xs()
        .text_color(theme.text_secondary)
        .cursor_pointer()
        .child(label)
}

pub(crate) fn disabled_header_icon_btn(label: &'static str, theme: &BentoTheme) -> Div {
    div()
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .flex()
        .items_center()
        .justify_center()
        .text_xs()
        .text_color(theme.text_muted)
        .opacity(0.42)
        .child(label)
}

pub(crate) fn sidebar_toggle_button(
    id: (&'static str, usize),
    collapsed: bool,
    theme: &BentoTheme,
) -> gpui::Stateful<Div> {
    let mut left_pane = div()
        .w(px(5.0))
        .h_full()
        .border_r_1()
        .border_color(theme.text_secondary);
    if !collapsed {
        left_pane = left_pane.bg(theme.text_secondary.opacity(0.45));
    }

    let icon = div()
        .w(px(16.0))
        .h(px(12.0))
        .rounded(px(2.5))
        .border_1()
        .border_color(theme.text_secondary)
        .flex()
        .flex_row()
        .overflow_hidden()
        .child(left_pane);

    div()
        .id(id)
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
        .flex()
        .items_center()
        .justify_center()
        .cursor_pointer()
        .child(icon)
}

pub(crate) fn shift_filter_period(
    filter: &mut DashboardFilterState,
    direction: i32,
    today: NaiveDate,
) -> bool {
    if direction == 0 {
        return false;
    }
    let step_days: i64 = match filter.range {
        RangePreset::Recent12h | RangePreset::Today | RangePreset::Yesterday => 1,
        RangePreset::Week => 7,
        RangePreset::Month => 30,
    };
    let (cur_start, cur_end) = filter.custom_range.unwrap_or_else(|| match filter.range {
        RangePreset::Recent12h | RangePreset::Today => (today, today),
        RangePreset::Yesterday => {
            let y = today - ChronoDuration::days(1);
            (y, y)
        }
        RangePreset::Week => (today - ChronoDuration::days(6), today),
        RangePreset::Month => (today - ChronoDuration::days(29), today),
    });

    if direction < 0 {
        let delta = ChronoDuration::days(step_days * i64::from(-direction));
        filter.custom_range = Some((cur_start - delta, cur_end - delta));
        true
    } else {
        if filter.custom_range.is_none() {
            return false;
        }
        let delta = ChronoDuration::days(step_days * i64::from(direction));
        let next_start = cur_start + delta;
        let next_end = cur_end + delta;
        if next_end >= today {
            filter.custom_range = None;
        } else {
            filter.custom_range = Some((next_start, next_end));
        }
        true
    }
}

pub(crate) fn active_window_label(filter: &DashboardFilterState) -> String {
    match filter.custom_range {
        Some((start, end)) if start == end => start.format("%Y-%m-%d").to_string(),
        Some((start, end)) => format!("{} – {}", start.format("%b %d"), end.format("%b %d")),
        None => filter.range.label().to_owned(),
    }
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn render_top_header(
    filter: &DashboardFilterState,
    command_paths: &[CommandPathStatus],
    sidebar_collapsed: bool,
    is_refreshing: bool,
    layout_settings_open: bool,
    has_hidden_sections: bool,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> Div {
    let model_summary = if filter.selected_models.is_empty() {
        "All models".to_owned()
    } else {
        format!("{} model(s)", filter.selected_models.len())
    };
    let machine_summary = if filter.selected_machines.is_empty() {
        "All machines".to_owned()
    } else {
        format!("{} machine(s)", filter.selected_machines.len())
    };
    let summary = format!(
        "{} · {} · {} · {} · {}",
        active_window_label(filter),
        filter.granularity.label(),
        filter.metric.label(),
        model_summary,
        machine_summary
    );

    let icon_color = if is_refreshing {
        theme.accent
    } else {
        theme.text_secondary
    };
    let refresh_btn = div()
        .id("dashboard-refresh-btn")
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(if is_refreshing {
            theme.accent_muted
        } else {
            theme.surface_subtle
        })
        .border_1()
        .border_color(if is_refreshing {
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

    if sidebar_collapsed {
        header_row = header_row.child(
            sidebar_toggle_button(("sidebar-toggle", 1usize), true, theme).on_click(cx.listener(
                |this, _, _, cx| {
                    this.toggle_sidebar(cx);
                },
            )),
        );
    }

    let settings_active = layout_settings_open || has_hidden_sections;
    let settings_btn = div()
        .id("dashboard-layout-settings-btn")
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(if layout_settings_open {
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

    let mut right_actions = div()
        .flex()
        .flex_row()
        .flex_none()
        .items_center()
        .gap(px(6.0));
    if let Some(warn_tip) = missing_commands_summary(command_paths) {
        let icon_theme = bento_icon_theme(theme);
        right_actions = right_actions.child(
            div()
                .id("dashboard-cmd-warn-btn")
                .size(px(26.0))
                .rounded(px(6.0))
                .bg(theme.surface_subtle)
                .border_1()
                .border_color(theme.warning.opacity(0.8))
                .hover(|s| s.bg(theme.surface_elevated).border_color(theme.warning))
                .flex()
                .items_center()
                .justify_center()
                .cursor_pointer()
                .tooltip(move |_, cx| tooltip_view(warn_tip.clone(), icon_theme, cx))
                .on_click(cx.listener(|this, _, _, cx| {
                    this.open_command_paths_modal(cx);
                }))
                .child(render_warning_icon(theme.warning)),
        );
    }
    right_actions = right_actions.child(settings_btn).child(refresh_btn);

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
        .child(right_actions);

    bento_card(theme).w_full().py(px(10.0)).child(header_row)
}

fn section_label(text: &'static str, theme: &BentoTheme) -> Div {
    div()
        .text_xs()
        .font_weight(FontWeight::SEMIBOLD)
        .text_color(theme.text_muted)
        .child(text)
}

fn section_divider(theme: &BentoTheme) -> Div {
    div().w_full().h(px(1.0)).bg(theme.border_subtle)
}
