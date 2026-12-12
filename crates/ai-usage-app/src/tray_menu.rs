use chrono::{DateTime, Utc};
use chrono_tz::Tz;
use rust_decimal::prelude::ToPrimitive;
use rust_decimal::Decimal;

use ai_usage_core::state::{PieChartSelection, RatioTextSelection};
use ai_usage_core::types::{
    AppState, CostSnapshot, MenuBarStatusEntry, PieChartId, ProviderRateLimits, RateLimitProvider,
    RateLimitStatus, RateLimitWindow, RateLimitsResponse,
};

use crate::tray_icons::TrayRenderState;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UsageIconMenuItem {
    pub id: PieChartId,
    pub label: String,
    pub checked: bool,
    pub enabled: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MenuStructureFingerprint {
    pub selected_charts: Vec<PieChartId>,
    pub has_error: bool,
    pub has_custom_refresh: bool,
    pub launch_requires_approval: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TrayViewModel {
    pub render_state: TrayRenderState,
    pub status_title: String,
    pub tooltip: String,
    pub budget_summary_line: String,
    pub rate_limit_lines: Vec<String>,
    pub usage_icon_items: Vec<UsageIconMenuItem>,
    pub dashboard_toggle_label: String,
    pub refresh_interval_label: String,
    pub structure: MenuStructureFingerprint,
}

impl TrayViewModel {
    #[allow(clippy::too_many_arguments)]
    pub fn build(
        state: &AppState,
        snapshot: Option<&CostSnapshot>,
        rate_limits: Option<&RateLimitsResponse>,
        error_message: Option<&str>,
        dashboard_open: bool,
        config_poll_interval: u32,
        launch_requires_approval: bool,
    ) -> Self {
        let has_error = error_message.is_some();
        let effective_refresh = state
            .refresh_interval_seconds
            .unwrap_or(config_poll_interval);

        let status_title = if !state.menu_bar_show_cost {
            String::new()
        } else {
            match (snapshot, has_error) {
                (Some(s), false) => format_cost_title(s.cost_since_reset_usd, false),
                (Some(s), true) => format_cost_title(s.cost_since_reset_usd, true),
                (None, true) => "$!".into(),
                (None, false) => "$—".into(),
            }
        };

        let budget_fraction =
            snapshot.and_then(|s| s.budget.visual_fraction.and_then(|d| d.to_f64()));
        let is_budget_unset = state.budget_usd.is_none();
        let is_budget_unknown = snapshot.is_none() && !is_budget_unset;

        let pies = PieChartSelection::normalized(&state.menu_bar_pie_charts);
        let ratios = RatioTextSelection::normalized(&state.menu_bar_ratio_labels);
        let mut entries = Vec::new();
        for id in PieChartId::menu_bar_cases() {
            // `menu_bar_cost_only` suppresses only the budget percentage text,
            // never the selected vendor/budget usage gauge icons.
            let show_ratio =
                ratios.contains(&id) && (id != PieChartId::Budget || !state.menu_bar_cost_only);
            let show_icon = pies.contains(&id) || (show_ratio && id != PieChartId::Budget);
            if !show_icon && !show_ratio {
                continue;
            }
            let fraction = match id {
                PieChartId::Budget => budget_fraction,
                _ => rate_limit_fraction(rate_limits, id),
            };
            let ratio_label = if show_ratio {
                fraction.map(|f| format!("{}%", (f * 100.0).round() as i64))
            } else {
                None
            };
            entries.push(MenuBarStatusEntry {
                id,
                fraction,
                show_icon,
                ratio_label,
                is_budget_unset: id == PieChartId::Budget && is_budget_unset,
                is_budget_unknown: id == PieChartId::Budget && is_budget_unknown,
            });
        }

        let cmd_statuses =
            ai_usage_core::rate_limits::command_paths::command_path_statuses(&state.command_paths);
        let mut command_error_providers = Vec::new();
        let mut command_warning_lines = Vec::new();
        for st in &cmd_statuses {
            if !st.executable {
                let provider = match st.id.as_str() {
                    "agy" => Some(RateLimitProvider::Gemini),
                    "codex" => Some(RateLimitProvider::Codex),
                    "muse" => Some(RateLimitProvider::Muse),
                    "kiro" => Some(RateLimitProvider::Kiro),
                    _ => None,
                };
                if let Some(p) = provider {
                    command_error_providers.push(p);
                }
                let detail = if let Some(cfg) = &st.configured_path {
                    format!("cannot execute '{cfg}'")
                } else {
                    format!("'{}' not found in $PATH", st.default_command)
                };
                command_warning_lines.push(format!("Warning: {} ({detail})", st.label));
            }
        }

        let render_state = TrayRenderState {
            entries,
            is_usage_unavailable: snapshot.is_none(),
            has_warnings: has_error,
            command_error_providers,
        };

        let cycle_label = match state.reset_cycle {
            ai_usage_core::types::ResetCycle::Hourly => "Hourly".to_owned(),
            ai_usage_core::types::ResetCycle::Daily => "Daily".to_owned(),
            ai_usage_core::types::ResetCycle::Weekly => "Weekly".to_owned(),
            ai_usage_core::types::ResetCycle::Monthly => "Monthly".to_owned(),
            ai_usage_core::types::ResetCycle::CustomHours(h) => format!("{h}h"),
        };
        let budget_summary_line = match snapshot {
            Some(s) => match s.budget.budget_usd {
                Some(b) => format!(
                    "{cycle_label} spent ${:.2} / ${:.2}",
                    s.cost_since_reset_usd, b
                ),
                None => format!(
                    "{cycle_label} spent ${:.2} (no budget set)",
                    s.cost_since_reset_usd
                ),
            },
            None => format!("{cycle_label} usage unavailable"),
        };

        let mut rate_limit_lines = Vec::new();
        if let Some(rl) = rate_limits {
            for p in &rl.providers {
                let name = match p.provider {
                    RateLimitProvider::Claude => "Claude Code",
                    RateLimitProvider::Codex => "Codex",
                    RateLimitProvider::Gemini => "Gemini",
                    RateLimitProvider::Kiro => "Kiro",
                    RateLimitProvider::Muse => "Muse",
                };
                if let Some(w) = &p.five_hour {
                    rate_limit_lines.push(format!("{name} 5h: {:.0}%", w.used_percent));
                }
                if let Some(w) = &p.weekly {
                    rate_limit_lines.push(format!("{name} weekly: {:.0}%", w.used_percent));
                }
            }
        }

        let mut tooltip_lines = Vec::new();
        if let Some(err) = error_message {
            tooltip_lines.push(format!("Warning: {err}"));
        }
        tooltip_lines.extend(command_warning_lines);
        let tooltip = tooltip_lines.join("\n");

        let checked_count = state.menu_bar_pie_charts.len();
        let usage_icon_items = PieChartId::menu_bar_cases()
            .into_iter()
            .map(|id| {
                let checked = state.menu_bar_pie_charts.contains(&id);
                UsageIconMenuItem {
                    id,
                    label: pie_chart_label(id).to_owned(),
                    checked,
                    // Disable unchecking when it is the sole remaining checked icon.
                    enabled: !(checked && checked_count <= 1),
                }
            })
            .collect();

        let dashboard_toggle_label = if dashboard_open {
            "Close dashboard".into()
        } else {
            "Open dashboard window".into()
        };

        let refresh_interval_label = format!("Every {effective_refresh} seconds");

        let structure = MenuStructureFingerprint {
            selected_charts: state.menu_bar_pie_charts.clone(),
            has_error,
            has_custom_refresh: state.refresh_interval_seconds.is_some(),
            launch_requires_approval,
        };

        Self {
            render_state,
            status_title,
            tooltip,
            budget_summary_line,
            rate_limit_lines,
            usage_icon_items,
            dashboard_toggle_label,
            refresh_interval_label,
            structure,
        }
    }
}

fn format_cost_title(cost: Decimal, warning: bool) -> String {
    let rounded = cost.round_dp(0);
    if warning {
        format!("${rounded} !")
    } else {
        format!("${rounded}")
    }
}

fn rate_limit_fraction(rl: Option<&RateLimitsResponse>, id: PieChartId) -> Option<f64> {
    let rl = rl?;
    let target_provider = id.provider()?;
    let p = rl
        .providers
        .iter()
        .find(|p| p.provider == target_provider)?;
    match id {
        PieChartId::Claude5h | PieChartId::Codex5h | PieChartId::Gemini5h | PieChartId::Muse5h => {
            p.five_hour.as_ref().map(|w| w.used_percent / 100.0)
        }
        PieChartId::ClaudeWeekly
        | PieChartId::CodexWeekly
        | PieChartId::GeminiWeekly
        | PieChartId::MuseWeekly => p.weekly.as_ref().map(|w| w.used_percent / 100.0),
        PieChartId::ClaudeCredit | PieChartId::CodexCredit | PieChartId::KiroCredit => p
            .credits
            .as_ref()
            .and_then(|c| c.used_percent)
            .map(|v| v / 100.0),
        PieChartId::Budget => None,
    }
}

fn pie_chart_label(id: PieChartId) -> &'static str {
    match id {
        PieChartId::Budget => "Budget",
        PieChartId::Claude5h => "Claude 5h",
        PieChartId::ClaudeWeekly => "Claude Weekly",
        PieChartId::ClaudeCredit => "Claude Credit",
        PieChartId::Codex5h => "Codex 5h",
        PieChartId::CodexWeekly => "Codex Weekly",
        PieChartId::CodexCredit => "Codex Credit",
        PieChartId::Gemini5h => "Gemini 5h",
        PieChartId::GeminiWeekly => "Gemini Weekly",
        PieChartId::KiroCredit => "Kiro Credit",
        PieChartId::Muse5h => "Muse 5h",
        PieChartId::MuseWeekly => "Muse Weekly",
    }
}

/// Format a relative duration until `resets_at` (e.g. `5d 3h`, `2h 15m`, `45m`, `<1m`, `now`).
pub fn format_reset_countdown(resets_at: DateTime<Utc>, now: DateTime<Utc>) -> String {
    let secs = (resets_at - now).num_seconds();
    if secs <= 0 {
        return "now".into();
    }
    if secs < 60 {
        return "<1m".into();
    }
    if secs < 3_600 {
        return format!("{}m", secs / 60);
    }
    if secs < 86_400 {
        let hours = secs / 3_600;
        let mins = (secs % 3_600) / 60;
        return if mins == 0 {
            format!("{hours}h")
        } else {
            format!("{hours}h {mins}m")
        };
    }
    let days = secs / 86_400;
    let hours = (secs % 86_400) / 3_600;
    if hours == 0 {
        format!("{days}d")
    } else {
        format!("{days}d {hours}h")
    }
}

/// Format `resets_at` in the local timezone: `HH:MM` when same local date as `now`, otherwise `MM/DD HH:MM`.
pub fn format_reset_datetime(resets_at: DateTime<Utc>, now: DateTime<Utc>, tz: Tz) -> String {
    let local_reset = resets_at.with_timezone(&tz);
    let local_now = now.with_timezone(&tz);
    if local_reset.date_naive() == local_now.date_naive() {
        local_reset.format("%H:%M").to_string()
    } else {
        local_reset.format("%m/%d %H:%M").to_string()
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct MenuGaugeRow {
    pub chart_id: PieChartId,
    pub key: &'static str,
    pub period_label: &'static str,
    pub remaining_percent: Option<f64>,
    pub label_text: String,
    pub reset_text: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct VendorMenuSection {
    pub provider: RateLimitProvider,
    pub key: &'static str,
    pub header_text: String,
    pub rows: Vec<MenuGaugeRow>,
}

/// Right-aligns a percentage to 3 tabular digit widths using Unicode Figure Space (`U+2007`)
/// and Figure Dash (`U+2012`) so `%` and the following period label stay vertically aligned
/// in proportional macOS menu fonts (SF Pro).
pub fn format_aligned_percent(used_percent: Option<f64>) -> String {
    const FIGURE_SPACE: char = '\u{2007}';
    const FIGURE_DASH: char = '\u{2012}';
    match used_percent.filter(|v| v.is_finite()) {
        Some(pct) => {
            let rounded = pct.clamp(0.0, 100.0).round() as u64;
            let digits = rounded.to_string();
            let pad = 3usize.saturating_sub(digits.len());
            let mut out = String::with_capacity(pad * 3 + digits.len() + 1);
            for _ in 0..pad {
                out.push(FIGURE_SPACE);
            }
            out.push_str(&digits);
            out.push('%');
            out
        }
        None => format!("{FIGURE_SPACE}{FIGURE_DASH}{FIGURE_DASH}%"),
    }
}

fn format_reset_line(resets_at: Option<DateTime<Utc>>, now: DateTime<Utc>, tz: Tz) -> String {
    match resets_at {
        Some(ts) => format!(
            "Reset: {} ({})",
            format_reset_datetime(ts, now, tz),
            format_reset_countdown(ts, now),
        ),
        None => "Reset: -".into(),
    }
}

fn build_window_row(
    chart_id: PieChartId,
    key: &'static str,
    period_label: &'static str,
    window: Option<&RateLimitWindow>,
    now: DateTime<Utc>,
    tz: Tz,
) -> MenuGaugeRow {
    match window {
        Some(w) => MenuGaugeRow {
            chart_id,
            key,
            period_label,
            remaining_percent: Some(w.remaining_percent),
            label_text: format!(
                "{} {period_label}",
                format_aligned_percent(Some(w.remaining_percent))
            ),
            reset_text: format_reset_line(w.resets_at, now, tz),
        },
        None => MenuGaugeRow {
            chart_id,
            key,
            period_label,
            remaining_percent: None,
            label_text: format!("{} {period_label}", format_aligned_percent(None)),
            reset_text: "Reset: -".into(),
        },
    }
}

fn build_credit_row(
    chart_id: PieChartId,
    key: &'static str,
    provider: Option<&ProviderRateLimits>,
    now: DateTime<Utc>,
    tz: Tz,
) -> MenuGaugeRow {
    if let Some(c) = provider
        .and_then(|p| p.credits.as_ref())
        .filter(|c| c.enabled)
    {
        let (remaining_percent, label_text) = if let Some(used_pct) = c.used_percent {
            let rem = (100.0 - used_pct).clamp(0.0, 100.0);
            (
                Some(rem),
                format!("{} Credit", format_aligned_percent(Some(rem))),
            )
        } else if let Some(bal) = c.balance {
            (None, format!("{bal:.0} Credit"))
        } else {
            (None, format!("{} Credit", format_aligned_percent(None)))
        };
        return MenuGaugeRow {
            chart_id,
            key,
            period_label: "Credit",
            remaining_percent,
            label_text,
            reset_text: format_reset_line(c.resets_at, now, tz),
        };
    }
    MenuGaugeRow {
        chart_id,
        key,
        period_label: "Credit",
        remaining_percent: None,
        label_text: format!("{} Credit", format_aligned_percent(None)),
        reset_text: "Reset: -".into(),
    }
}

fn format_vendor_header(
    vendor_label: &str,
    rl: Option<&RateLimitsResponse>,
    provider: Option<&ProviderRateLimits>,
) -> String {
    match (rl, provider) {
        (None, _) => vendor_label.to_owned(),
        (Some(_), None) => format!("{vendor_label} — Unavailable"),
        (Some(_), Some(p)) => match p.status {
            RateLimitStatus::Ok => vendor_label.to_owned(),
            RateLimitStatus::Stale => format!("{vendor_label} — Stale"),
            RateLimitStatus::Unauthorized => format!("{vendor_label} — Unauthorized"),
            RateLimitStatus::Unavailable => format!("{vendor_label} — Unavailable"),
        },
    }
}

/// Builds per-vendor tray menu sections, each containing colored usage bar rows
/// (Weekly and 5h for Claude Code, Codex, and Gemini; Credit for Kiro) with percentage text
/// on the right and reset datetime + remaining time below each gauge.
pub fn build_vendor_menu_sections(
    rl: Option<&RateLimitsResponse>,
    now: DateTime<Utc>,
    tz: Tz,
) -> Vec<VendorMenuSection> {
    let find_provider = |target: RateLimitProvider| {
        rl.and_then(|r| r.providers.iter().find(|p| p.provider == target))
    };

    let window_vendors = [
        (
            RateLimitProvider::Claude,
            "claude",
            "Claude Code",
            PieChartId::ClaudeWeekly,
            PieChartId::Claude5h,
        ),
        (
            RateLimitProvider::Codex,
            "codex",
            "Codex",
            PieChartId::CodexWeekly,
            PieChartId::Codex5h,
        ),
        (
            RateLimitProvider::Gemini,
            "gemini",
            "Gemini",
            PieChartId::GeminiWeekly,
            PieChartId::Gemini5h,
        ),
        (
            RateLimitProvider::Muse,
            "muse",
            "Muse",
            PieChartId::MuseWeekly,
            PieChartId::Muse5h,
        ),
    ];

    let mut sections = Vec::with_capacity(5);
    for (provider, key, label, weekly_id, five_h_id) in window_vendors {
        let p = find_provider(provider);
        sections.push(VendorMenuSection {
            provider,
            key,
            header_text: format_vendor_header(label, rl, p),
            rows: vec![
                build_window_row(
                    weekly_id,
                    "weekly",
                    "/W",
                    p.and_then(|x| x.weekly.as_ref()),
                    now,
                    tz,
                ),
                build_window_row(
                    five_h_id,
                    "5h",
                    "/5h",
                    p.and_then(|x| x.five_hour.as_ref()),
                    now,
                    tz,
                ),
            ],
        });
    }

    let kiro = find_provider(RateLimitProvider::Kiro);
    sections.push(VendorMenuSection {
        provider: RateLimitProvider::Kiro,
        key: "kiro",
        header_text: format_vendor_header("Kiro", rl, kiro),
        rows: vec![build_credit_row(
            PieChartId::KiroCredit,
            "credit",
            kiro,
            now,
            tz,
        )],
    });

    sections
}
