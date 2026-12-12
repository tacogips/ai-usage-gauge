use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use chrono_tz::Tz;
use emaki_gpui::kit::bento::{bento_stat_tile, BentoTheme};
use emaki_gpui::kit::charts::{DonutGauge, QuotaBar, QuotaBarMode, ThresholdStops};
use emaki_gpui::kit::icon_button::tooltip_view;
use gpui::prelude::*;
use gpui::{div, px, relative, Context, Div, FontWeight, SharedString};
use rust_decimal::prelude::ToPrimitive;

use ai_usage_core::types::{
    CommandPathStatus, MachineCollectionState, RateLimitsResponse, ResetCycle,
};

use crate::dashboard_model::{
    build_subscription_cards, format_compact_tokens, format_sessions_kpi, format_usd,
    CostSeriesApiPayload, DashboardFilterState, DirectoryBreakdownRow, MachineBreakdownRow,
};
use crate::ui::backend::DashboardBundle;
use crate::ui::command_paths::{command_status_for_provider, render_warning_icon};
use crate::ui::dashboard::DashboardView;
use crate::ui::dashboard_layout::bento_icon_theme;

fn reset_cycle_label(cycle: &ResetCycle) -> String {
    match cycle {
        ResetCycle::Hourly => "Hourly".to_owned(),
        ResetCycle::Daily => "Daily".to_owned(),
        ResetCycle::Weekly => "Weekly".to_owned(),
        ResetCycle::Monthly => "Monthly".to_owned(),
        ResetCycle::CustomHours(h) => format!("{h}h"),
    }
}

pub fn render_kpi_row(
    bundle: &DashboardBundle,
    filter: &DashboardFilterState,
    tz: Tz,
    theme: &BentoTheme,
) -> Div {
    let cost_tile = bento_stat_tile(
        "Total Cost",
        format_usd(bundle.metrics.total_cost_usd),
        Some(SharedString::from(filter.range.label())),
        theme,
    )
    .flex_1()
    .min_w(px(160.0));

    let budget_tile = render_budget_tile(bundle, theme);

    let cache_tokens = bundle
        .metrics
        .cache_creation_tokens
        .saturating_add(bundle.metrics.cache_read_tokens);
    let tokens_detail = format!(
        "In {} / Out {} / Cache {}",
        format_compact_tokens(bundle.metrics.input_tokens),
        format_compact_tokens(bundle.metrics.output_tokens),
        format_compact_tokens(cache_tokens),
    );
    let tokens_tile = bento_stat_tile(
        "Total Tokens",
        format_compact_tokens(bundle.metrics.total_tokens),
        Some(SharedString::from(tokens_detail)),
        theme,
    )
    .flex_1()
    .min_w(px(160.0));

    let (session_val, session_detail) = format_sessions_kpi(
        bundle.metrics.session_count,
        bundle.metrics.session_count_status,
        bundle.metrics.session_observed_through,
        tz,
    );
    let sessions_tile = bento_stat_tile(
        "Sessions",
        session_val,
        Some(SharedString::from(session_detail)),
        theme,
    )
    .flex_1()
    .min_w(px(160.0));

    div()
        .flex()
        .flex_row()
        .flex_wrap()
        .gap(px(10.0))
        .w_full()
        .child(cost_tile)
        .child(budget_tile)
        .child(tokens_tile)
        .child(sessions_tile)
}

fn render_budget_tile(bundle: &DashboardBundle, theme: &BentoTheme) -> Div {
    let summary = &bundle.budget.budget;
    let spent = summary.spent_usd.to_f64().unwrap_or(0.0);
    let cycle = reset_cycle_label(&bundle.budget.reset_cycle);

    let (fraction, gauge_text, primary_line, detail_line) = match summary.budget_usd {
        Some(budget_dec) => {
            let budget_val = budget_dec.to_f64().unwrap_or(0.0);
            let frac = summary
                .visual_fraction
                .and_then(|d| d.to_f32())
                .unwrap_or_else(|| {
                    if budget_val > 0.0 {
                        (spent / budget_val).clamp(0.0, 1.0) as f32
                    } else {
                        0.0
                    }
                });
            let pct_num = summary
                .usage_percentage
                .and_then(|d| d.to_f64())
                .unwrap_or((frac * 100.0) as f64);
            let overage = summary.overage_usd.to_f64().unwrap_or(0.0);
            let remaining = summary
                .remaining_usd
                .and_then(|d| d.to_f64())
                .unwrap_or(0.0);
            let detail = if overage > 0.0 {
                format!("{cycle} · Over by {}", format_usd(overage))
            } else {
                format!("{cycle} · {} left", format_usd(remaining))
            };
            (
                frac,
                format!("{pct_num:.0}%"),
                format!("{} / {}", format_usd(spent), format_usd(budget_val)),
                detail,
            )
        }
        None => (
            0.0,
            "—".to_owned(),
            format_usd(spent),
            format!("{cycle} · No budget set"),
        ),
    };

    let gauge = DonutGauge::new(fraction)
        .size(54.0)
        .stroke_width(5.5)
        .mode(QuotaBarMode::Used)
        .with_threshold_colors()
        .bento_theme(theme)
        .value_text(gauge_text);

    div()
        .flex()
        .flex_row()
        .items_center()
        .gap(px(10.0))
        .flex_1()
        .min_w(px(210.0))
        .px(px(12.0))
        .py(px(10.0))
        .rounded(px(theme.tile_radius))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .child(gauge)
        .child(
            div()
                .flex()
                .flex_col()
                .flex_1()
                .gap(px(2.0))
                .min_w_0()
                .overflow_hidden()
                .child(
                    div()
                        .text_xs()
                        .text_color(theme.text_muted)
                        .truncate()
                        .child("Budget"),
                )
                .child(
                    div()
                        .text_sm()
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(theme.text_primary)
                        .truncate()
                        .child(primary_line),
                )
                .child(
                    div()
                        .text_xs()
                        .text_color(theme.text_secondary)
                        .truncate()
                        .child(detail_line),
                ),
        )
}

pub fn render_subscription_usage_body(
    rl: Option<&RateLimitsResponse>,
    command_paths: &[CommandPathStatus],
    now: DateTime<Utc>,
    tz: Tz,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> (Option<SharedString>, Div) {
    let cards = build_subscription_cards(rl, now, tz);
    let icon_theme = bento_icon_theme(theme);
    let updated_subtitle = rl.map(|r| {
        SharedString::from(format!(
            "Updated {}",
            r.generated_at.with_timezone(&tz).format("%H:%M")
        ))
    });

    let mut grid = div().flex().flex_row().flex_wrap().gap(px(10.0)).w_full();

    for (card_idx, card) in cards.into_iter().enumerate() {
        let cmd_warning = command_status_for_provider(command_paths, card.display_name)
            .filter(|st| !st.executable);
        let mut right_badges = div().flex().flex_row().items_center().gap(px(4.0));
        if let Some(st) = cmd_warning {
            let tip = if let Some(cfg) = &st.configured_path {
                format!("Cannot execute '{cfg}' — click to set command path")
            } else {
                format!(
                    "'{}' not found in $PATH — click to set command path",
                    st.default_command
                )
            };
            right_badges = right_badges.child(
                div()
                    .id(("provider-cmd-warn", card_idx))
                    .size(px(20.0))
                    .rounded(px(4.0))
                    .bg(theme.surface)
                    .border_1()
                    .border_color(theme.warning.opacity(0.75))
                    .flex()
                    .items_center()
                    .justify_center()
                    .cursor_pointer()
                    .tooltip(move |_, cx| tooltip_view(tip.clone(), icon_theme, cx))
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.open_command_paths_modal(cx);
                    }))
                    .child(render_warning_icon(theme.warning)),
            );
        }
        if let Some(badge) = card.status_badge {
            right_badges = right_badges.child(
                div()
                    .px(px(6.0))
                    .py(px(1.0))
                    .rounded(px(4.0))
                    .bg(theme.surface)
                    .border_1()
                    .border_color(theme.border_subtle)
                    .text_xs()
                    .text_color(theme.text_muted)
                    .child(badge),
            );
        }
        let header_row = div()
            .flex()
            .flex_row()
            .items_center()
            .justify_between()
            .gap(px(6.0))
            .w_full()
            .child(
                div()
                    .text_xs()
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_color(theme.text_primary)
                    .child(card.display_name),
            )
            .child(right_badges);

        let donut = DonutGauge::from_percent(card.primary_remaining_percent.unwrap_or(0.0))
            .size(50.0)
            .stroke_width(5.0)
            .mode(QuotaBarMode::Remaining)
            .with_threshold_colors()
            .bento_theme(theme)
            .value_text(card.primary_value_text);

        let mut bars = div().flex().flex_col().gap(px(6.0)).flex_1().min_w_0();
        for row in card.rows {
            bars = bars.child(
                QuotaBar::new(row.remaining_percent.unwrap_or(0.0))
                    .mode(QuotaBarMode::Remaining)
                    .thresholds(ThresholdStops::default())
                    .bento_theme(theme)
                    .bar_height(7.0)
                    .label(row.label)
                    .percent_label(row.percent_label)
                    .reset_subtitle(row.reset_subtitle),
            );
        }

        let tile = div()
            .flex()
            .flex_col()
            .gap(px(8.0))
            .flex_1()
            .min_w(px(185.0))
            .p(px(10.0))
            .rounded(px(theme.tile_radius))
            .bg(theme.surface_subtle)
            .border_1()
            .border_color(theme.border_subtle)
            .child(header_row)
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap(px(10.0))
                    .w_full()
                    .child(donut)
                    .child(bars),
            );

        grid = grid.child(tile);
    }

    (updated_subtitle, grid)
}

pub fn build_directory_breakdown_from_series(
    series: &CostSeriesApiPayload,
    dir_labels: &BTreeMap<(String, String), String>,
    filter: &DashboardFilterState,
) -> Vec<DirectoryBreakdownRow> {
    let mut totals: BTreeMap<(String, String), (f64, u64)> = BTreeMap::new();
    for pt in &series.points {
        let model_name = match pt.model.trim() {
            "" => "unknown",
            s => s,
        };
        if !filter.is_model_selected(model_name) {
            continue;
        }
        let Some(dir) = pt
            .directory
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        else {
            continue;
        };
        let machine = if pt.machine.trim().is_empty() {
            "local".to_owned()
        } else {
            pt.machine.clone()
        };
        let entry = totals.entry((machine, dir.to_owned())).or_insert((0.0, 0));
        entry.0 += pt.cost_usd.max(0.0);
        entry.1 = entry.1.saturating_add(pt.total_tokens);
    }

    let grand_cost: f64 = totals.values().map(|(c, _)| *c).sum();
    let mut rows: Vec<DirectoryBreakdownRow> = totals
        .into_iter()
        .filter(|(_, (cost_usd, _))| *cost_usd > 0.0)
        .map(
            |((machine, full_path), (cost_usd, total_tokens))| DirectoryBreakdownRow {
                label: dir_labels
                    .get(&(machine.clone(), full_path.clone()))
                    .cloned()
                    .unwrap_or_else(|| {
                        full_path
                            .rsplit('/')
                            .find(|seg| !seg.is_empty())
                            .unwrap_or(&full_path)
                            .to_owned()
                    }),
                share_fraction: if grand_cost > 0.0 {
                    ((cost_usd / grand_cost) as f32).clamp(0.0, 1.0)
                } else {
                    0.0
                },
                machine,
                full_path,
                cost_usd,
                total_tokens,
            },
        )
        .collect();
    rows.sort_by(|a, b| {
        b.cost_usd
            .total_cmp(&a.cost_usd)
            .then_with(|| a.machine.cmp(&b.machine))
            .then_with(|| a.full_path.cmp(&b.full_path))
    });
    rows
}

pub fn render_machines_body(
    machines: &[MachineBreakdownRow],
    filter: &DashboardFilterState,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> Div {
    let mut list = div().flex().flex_col().gap(px(6.0)).w_full();
    if machines.is_empty() {
        list = list.child(
            div()
                .text_xs()
                .text_color(theme.text_muted)
                .child("No enabled machines."),
        );
    } else {
        for (idx, row) in machines.iter().enumerate() {
            let selected = filter.selected_machines.contains(&row.id);
            let badge_color = match row.health {
                MachineCollectionState::Healthy => theme.positive,
                MachineCollectionState::Stale => theme.warning,
                MachineCollectionState::Error => theme.critical,
                MachineCollectionState::NeverCollected | MachineCollectionState::Disabled => {
                    theme.text_muted
                }
            };
            let machine_id = row.id.clone();
            let item = div()
                .id(("machine-row", idx))
                .flex()
                .flex_col()
                .gap(px(4.0))
                .px(px(10.0))
                .py(px(7.0))
                .rounded(px(theme.tile_radius))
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
                .cursor_pointer()
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.toggle_machine_filter(&machine_id, cx);
                }))
                .child(
                    div()
                        .flex()
                        .flex_row()
                        .items_center()
                        .justify_between()
                        .gap(px(8.0))
                        .min_w_0()
                        .child(
                            div()
                                .flex()
                                .flex_row()
                                .flex_1()
                                .min_w_0()
                                .overflow_hidden()
                                .items_center()
                                .gap(px(6.0))
                                .child(
                                    div()
                                        .min_w_0()
                                        .text_xs()
                                        .font_weight(FontWeight::SEMIBOLD)
                                        .text_color(theme.text_primary)
                                        .truncate()
                                        .child(row.display_name.clone()),
                                )
                                .child(
                                    div()
                                        .flex_none()
                                        .text_xs()
                                        .text_color(badge_color)
                                        .child(row.health_label),
                                ),
                        )
                        .child(
                            div()
                                .flex_none()
                                .text_xs()
                                .text_color(theme.text_secondary)
                                .child(format!(
                                    "{} · {}",
                                    format_usd(row.cost_usd),
                                    format_compact_tokens(row.total_tokens)
                                )),
                        ),
                )
                .child(share_bar(row.share_fraction, theme));
            list = list.child(item);
        }
    }

    list
}

pub fn render_directories_body(
    directories: &[DirectoryBreakdownRow],
    filter: &DashboardFilterState,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> Div {
    let mut list = div().flex().flex_col().gap(px(6.0)).w_full();
    if directories.is_empty() {
        list = list.child(
            div()
                .text_xs()
                .text_color(theme.text_muted)
                .child("No directories discovered for this scope."),
        );
    } else {
        for (idx, row) in directories.iter().take(12).enumerate() {
            let selected = filter.is_directory_selected(&row.machine, &row.full_path);
            let machine = row.machine.clone();
            let full_path = row.full_path.clone();
            let item = div()
                .id(("directory-row", idx))
                .flex()
                .flex_col()
                .gap(px(4.0))
                .px(px(10.0))
                .py(px(7.0))
                .rounded(px(theme.tile_radius))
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
                .cursor_pointer()
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.toggle_directory_filter(&machine, &full_path, cx);
                }))
                .child(
                    div()
                        .flex()
                        .flex_row()
                        .items_center()
                        .justify_between()
                        .gap(px(8.0))
                        .min_w_0()
                        .child(
                            div()
                                .flex()
                                .flex_row()
                                .flex_1()
                                .items_center()
                                .gap(px(6.0))
                                .min_w_0()
                                .overflow_hidden()
                                .child(
                                    div()
                                        .min_w_0()
                                        .text_xs()
                                        .font_weight(FontWeight::SEMIBOLD)
                                        .text_color(theme.text_primary)
                                        .truncate()
                                        .child(row.label.clone()),
                                )
                                .child(
                                    div()
                                        .flex_none()
                                        .text_xs()
                                        .text_color(theme.text_muted)
                                        .child(row.machine.clone()),
                                ),
                        )
                        .child(
                            div()
                                .flex_none()
                                .text_xs()
                                .text_color(theme.text_secondary)
                                .child(format!(
                                    "{} · {}",
                                    format_usd(row.cost_usd),
                                    format_compact_tokens(row.total_tokens)
                                )),
                        ),
                )
                .child(share_bar(row.share_fraction, theme));
            list = list.child(item);
        }
    }

    list
}

fn share_bar(fraction: f32, theme: &BentoTheme) -> Div {
    let clamped = fraction.clamp(0.0, 1.0);
    let mut track = div()
        .w_full()
        .h(px(4.0))
        .rounded(px(2.0))
        .overflow_hidden()
        .bg(theme.border_subtle);
    if clamped > 0.0 {
        track = track.child(
            div()
                .h_full()
                .w(relative(clamped))
                .rounded(px(2.0))
                .bg(theme.accent),
        );
    }
    track
}
