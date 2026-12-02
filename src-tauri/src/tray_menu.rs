use chrono::{DateTime, Utc};
use chrono_tz::Tz;
use rust_decimal::prelude::ToPrimitive;
use rust_decimal::Decimal;

use ai_usage_core::state::{PieChartSelection, RatioTextSelection};
use ai_usage_core::types::{
    AppState, CostSnapshot, MenuBarStatusEntry, PieChartId, RateLimitProvider, RateLimitsResponse,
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

        let render_state = TrayRenderState {
            entries,
            is_usage_unavailable: snapshot.is_none(),
            has_warnings: has_error,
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
        let mut credit_lines = Vec::new();
        if let Some(rl) = rate_limits {
            for p in &rl.providers {
                let name = match p.provider {
                    RateLimitProvider::Claude => "Claude Code",
                    RateLimitProvider::Codex => "Codex",
                    RateLimitProvider::Gemini => "Gemini",
                    RateLimitProvider::Kiro => "Kiro",
                };
                if let Some(w) = &p.five_hour {
                    rate_limit_lines.push(format!("{name} 5h: {:.0}%", w.used_percent));
                }
                if let Some(w) = &p.weekly {
                    rate_limit_lines.push(format!("{name} weekly: {:.0}%", w.used_percent));
                }
                if let Some(c) = &p.credits {
                    if c.enabled {
                        if let Some(pct) = c.used_percent {
                            credit_lines.push(format!("{name} credit: {pct:.0}%"));
                        } else if let Some(bal) = c.balance {
                            credit_lines.push(format!("{name} credit: {bal:.0} balance"));
                        }
                    }
                }
            }
        }

        let tooltip = if let Some(err) = error_message {
            format!("AI Usage Gauge — Warning: {err}")
        } else {
            let mut lines = vec![format!("AI Usage Gauge — {budget_summary_line}")];
            lines.extend(rate_limit_lines.iter().cloned());
            lines.extend(credit_lines);
            lines.join("\n")
        };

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
        PieChartId::Claude5h | PieChartId::Codex5h | PieChartId::Gemini5h => {
            p.five_hour.as_ref().map(|w| w.used_percent / 100.0)
        }
        PieChartId::ClaudeWeekly | PieChartId::CodexWeekly | PieChartId::GeminiWeekly => {
            p.weekly.as_ref().map(|w| w.used_percent / 100.0)
        }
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

/// Format a vendor's tray menu into two aligned lines so reset timestamps never shift usage columns:
/// - Line 1: `<Vendor>: 5h <pct>% | Weekly <pct>% | Credit <pct>%`
/// - Line 2: `  Reset: 5h in <rel> (<dt>) | Weekly in <rel> (<dt>)`
pub fn format_provider_menu_lines(
    rl: Option<&RateLimitsResponse>,
    provider: RateLimitProvider,
    label: &str,
    now: DateTime<Utc>,
    tz: Tz,
) -> (String, String) {
    let Some(p) = rl.and_then(|r| r.providers.iter().find(|p| p.provider == provider)) else {
        return (format!("{label}: unavailable"), "  Reset: -".into());
    };
    let mut usage_parts = Vec::new();
    let mut reset_parts = Vec::new();
    if let Some(w) = &p.five_hour {
        usage_parts.push(format!("5h {:.0}%", w.used_percent));
        if let Some(resets_at) = w.resets_at {
            reset_parts.push(format!(
                "5h {} ({})",
                format_reset_datetime(resets_at, now, tz),
                format_reset_countdown(resets_at, now),
            ));
        }
    }
    if let Some(w) = &p.weekly {
        usage_parts.push(format!("Weekly {:.0}%", w.used_percent));
        if let Some(resets_at) = w.resets_at {
            reset_parts.push(format!(
                "Weekly {} ({})",
                format_reset_datetime(resets_at, now, tz),
                format_reset_countdown(resets_at, now),
            ));
        }
    }
    if let Some(c) = &p.credits {
        if c.enabled {
            if let Some(resets_at) = c.resets_at {
                reset_parts.push(format!(
                    "Credit {} ({})",
                    format_reset_datetime(resets_at, now, tz),
                    format_reset_countdown(resets_at, now)
                ));
            }
            if let Some(pct) = c.used_percent {
                usage_parts.push(format!("Credit {:.0}%", pct));
            } else if let Some(bal) = c.balance {
                usage_parts.push(format!("Credit {:.0}", bal));
            }
        }
    }
    let usage_line = if usage_parts.is_empty() {
        format!("{label}: {:?}", p.status)
    } else {
        format!("{label}: {}", usage_parts.join(" | "))
    };
    let reset_line = if reset_parts.is_empty() {
        "  Reset: -".into()
    } else {
        format!("  Reset: {}", reset_parts.join(" | "))
    };
    (usage_line, reset_line)
}
