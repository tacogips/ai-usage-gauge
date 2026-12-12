use chrono::{DateTime, Utc};
use chrono_tz::Tz;
use rust_decimal::Decimal;
use serde::{Deserialize, Serialize};

use crate::launch_at_login::LaunchAtLoginState;
use ai_usage_core::rate_limits::command_paths::command_path_statuses;
use ai_usage_core::state::{
    PieChartSelection, RatioTextSelection, ResetWindowCalculator, StateStore,
};
use ai_usage_core::types::{AppState, CommandPathStatus, PieChartId, ResetCycle};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DialogValidationError {
    NegativeBudget,
    ZeroCustomHours,
    ZeroRefreshInterval,
    Persist(String),
}

impl std::fmt::Display for DialogValidationError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NegativeBudget => f.write_str("budget must be non-negative"),
            Self::ZeroCustomHours => f.write_str("custom hours must be positive"),
            Self::ZeroRefreshInterval => f.write_str("refresh interval must be positive"),
            Self::Persist(msg) => write!(f, "failed to persist state: {msg}"),
        }
    }
}

impl std::error::Error for DialogValidationError {}

pub fn validate_budget_usd(
    value: Option<Decimal>,
) -> Result<Option<Decimal>, DialogValidationError> {
    if let Some(v) = value {
        if v.is_sign_negative() {
            return Err(DialogValidationError::NegativeBudget);
        }
    }
    Ok(value)
}

pub fn validate_custom_hours(hours: u32) -> Result<u32, DialogValidationError> {
    if hours == 0 {
        return Err(DialogValidationError::ZeroCustomHours);
    }
    Ok(hours)
}

pub fn validate_refresh_interval_seconds(
    seconds: Option<u32>,
) -> Result<Option<u32>, DialogValidationError> {
    if seconds == Some(0) {
        return Err(DialogValidationError::ZeroRefreshInterval);
    }
    Ok(seconds)
}

pub fn apply_budget_update(
    store: &StateStore,
    state: &AppState,
    budget_usd: Option<Decimal>,
) -> Result<AppState, DialogValidationError> {
    let valid = validate_budget_usd(budget_usd)?;
    let mut next = state.clone();
    next.budget_usd = valid;
    store
        .save(&next)
        .map_err(|e| DialogValidationError::Persist(e.to_string()))?;
    Ok(next)
}

pub fn apply_custom_hours_update(
    store: &StateStore,
    state: &AppState,
    hours: u32,
    tz: Tz,
) -> Result<AppState, DialogValidationError> {
    let valid = validate_custom_hours(hours)?;
    let calc = ResetWindowCalculator::new(tz);
    let next = calc
        .changing(state, ResetCycle::CustomHours(valid), Utc::now())
        .map_err(|e| DialogValidationError::Persist(e.to_string()))?;
    store
        .save(&next)
        .map_err(|e| DialogValidationError::Persist(e.to_string()))?;
    Ok(next)
}

pub fn apply_refresh_interval_update(
    store: &StateStore,
    state: &AppState,
    seconds: Option<u32>,
) -> Result<AppState, DialogValidationError> {
    let valid = validate_refresh_interval_seconds(seconds)?;
    let mut next = state.clone();
    next.refresh_interval_seconds = valid;
    store
        .save(&next)
        .map_err(|e| DialogValidationError::Persist(e.to_string()))?;
    Ok(next)
}

pub fn pie_chart_key(id: PieChartId) -> &'static str {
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
        PieChartId::Muse5h => "muse5h",
        PieChartId::MuseWeekly => "museWeekly",
    }
}

pub fn pie_chart_from_key(key: &str) -> Option<PieChartId> {
    match key {
        "budget" => Some(PieChartId::Budget),
        "claude5h" => Some(PieChartId::Claude5h),
        "claudeWeekly" => Some(PieChartId::ClaudeWeekly),
        "claudeCredit" => Some(PieChartId::ClaudeCredit),
        "codex5h" => Some(PieChartId::Codex5h),
        "codexWeekly" => Some(PieChartId::CodexWeekly),
        "codexCredit" => Some(PieChartId::CodexCredit),
        "gemini5h" => Some(PieChartId::Gemini5h),
        "geminiWeekly" => Some(PieChartId::GeminiWeekly),
        "kiroCredit" => Some(PieChartId::KiroCredit),
        "muse5h" => Some(PieChartId::Muse5h),
        "museWeekly" => Some(PieChartId::MuseWeekly),
        _ => None,
    }
}

pub fn pie_chart_display_label(id: PieChartId) -> &'static str {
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
        PieChartId::Muse5h => "Muse 5h",
        PieChartId::MuseWeekly => "Muse weekly",
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SettingsToggleItem {
    pub key: String,
    pub label: String,
    pub checked: bool,
    pub disabled: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SettingsSnapshot {
    pub menu_usage: Vec<SettingsToggleItem>,
    pub usage_icons: Vec<SettingsToggleItem>,
    pub ratio_cost: bool,
    pub ratio_labels: Vec<SettingsToggleItem>,
    pub reset_cycle: String,
    pub launch_at_login: bool,
    #[serde(default)]
    pub launch_at_login_requires_approval: bool,
    #[serde(default)]
    pub command_paths: Vec<CommandPathStatus>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SettingsToggleRequest {
    pub kind: String,
    #[serde(default)]
    pub key: String,
}

pub fn build_settings_snapshot(
    state: &AppState,
    launch_state: LaunchAtLoginState,
) -> SettingsSnapshot {
    let menu_usage = PieChartId::menu_usage_cases()
        .into_iter()
        .map(|id| SettingsToggleItem {
            key: pie_chart_key(id).to_owned(),
            label: pie_chart_display_label(id).to_owned(),
            checked: state.menu_usage_items.contains(&id),
            disabled: false,
        })
        .collect();

    let checked_icons = state.menu_bar_pie_charts.len();
    let usage_icons = PieChartId::menu_bar_cases()
        .into_iter()
        .map(|id| {
            let checked = state.menu_bar_pie_charts.contains(&id);
            SettingsToggleItem {
                key: pie_chart_key(id).to_owned(),
                label: pie_chart_display_label(id).to_owned(),
                checked,
                disabled: checked && checked_icons <= 1,
            }
        })
        .collect();

    let ratio_labels = PieChartId::menu_bar_cases()
        .into_iter()
        .map(|id| {
            let checked = state.menu_bar_ratio_labels.contains(&id)
                && (id != PieChartId::Budget || !state.menu_bar_cost_only);
            SettingsToggleItem {
                key: pie_chart_key(id).to_owned(),
                label: format!("{} %", pie_chart_display_label(id)),
                checked,
                disabled: false,
            }
        })
        .collect();

    let reset_cycle = match state.reset_cycle {
        ResetCycle::Hourly => "hourly",
        ResetCycle::Daily => "daily",
        ResetCycle::Weekly => "weekly",
        ResetCycle::Monthly => "monthly",
        ResetCycle::CustomHours(_) => "custom",
    }
    .to_owned();

    SettingsSnapshot {
        menu_usage,
        usage_icons,
        ratio_cost: state.menu_bar_show_cost,
        ratio_labels,
        reset_cycle,
        launch_at_login: launch_state == LaunchAtLoginState::On,
        launch_at_login_requires_approval: launch_state == LaunchAtLoginState::RequiresApproval,
        command_paths: command_path_statuses(&state.command_paths),
    }
}

pub fn apply_settings_toggle_to_state(
    state: &AppState,
    req: &SettingsToggleRequest,
    tz: Tz,
    now: DateTime<Utc>,
) -> Result<Option<AppState>, String> {
    let mut next = state.clone();
    match req.kind.as_str() {
        "menuUsage" => {
            let id = pie_chart_from_key(&req.key)
                .filter(|id| PieChartId::menu_usage_cases().contains(id))
                .ok_or_else(|| "invalid menu usage key".to_owned())?;
            if next.menu_usage_items.contains(&id) {
                next.menu_usage_items.retain(|item| *item != id);
            } else {
                next.menu_usage_items.push(id);
                next.menu_usage_items = PieChartId::menu_usage_cases()
                    .into_iter()
                    .filter(|item| next.menu_usage_items.contains(item))
                    .collect();
            }
        }
        "menuUsageAll" => next.menu_usage_items = PieChartId::menu_usage_cases(),
        "menuUsageNone" => next.menu_usage_items.clear(),
        "icon" => {
            let id = pie_chart_from_key(&req.key)
                .filter(|id| PieChartId::menu_bar_cases().contains(id))
                .ok_or_else(|| "invalid icon key".to_owned())?;
            next.menu_bar_pie_charts = PieChartSelection::toggled(id, &next.menu_bar_pie_charts);
        }
        "ratioCost" => next.menu_bar_show_cost = !next.menu_bar_show_cost,
        "ratio" => {
            let id = pie_chart_from_key(&req.key)
                .filter(|id| PieChartId::menu_bar_cases().contains(id))
                .ok_or_else(|| "invalid ratio key".to_owned())?;
            if id == PieChartId::Budget {
                let shown = next.menu_bar_ratio_labels.contains(&id) && !next.menu_bar_cost_only;
                if shown {
                    next.menu_bar_cost_only = true;
                    next.menu_bar_ratio_labels.retain(|item| *item != id);
                } else {
                    next.menu_bar_cost_only = false;
                    if !next.menu_bar_ratio_labels.contains(&id) {
                        next.menu_bar_ratio_labels =
                            RatioTextSelection::toggled(id, &next.menu_bar_ratio_labels);
                    }
                }
            } else {
                next.menu_bar_ratio_labels =
                    RatioTextSelection::toggled(id, &next.menu_bar_ratio_labels);
            }
        }
        "cycle" => {
            let cycle = match req.key.as_str() {
                "hourly" => ResetCycle::Hourly,
                "daily" => ResetCycle::Daily,
                "weekly" => ResetCycle::Weekly,
                "monthly" => ResetCycle::Monthly,
                _ => return Err("invalid cycle key".to_owned()),
            };
            next = ResetWindowCalculator::new(tz)
                .changing(&next, cycle.clone(), now)
                .unwrap_or_else(|_| {
                    let mut fallback = next.clone();
                    fallback.reset_cycle = cycle;
                    fallback.baseline = None;
                    fallback
                });
        }
        "commandPath" => {
            let (id, raw_path) = req
                .key
                .split_once('=')
                .ok_or_else(|| "commandPath key must use '<id>=<path>' format".to_owned())?;
            next.command_paths.set(id, Some(raw_path.to_owned()))?;
        }
        "launchAtLogin" => return Ok(None),
        _ => return Err("invalid settings toggle kind".to_owned()),
    }
    Ok(Some(next))
}
