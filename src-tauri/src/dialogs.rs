use chrono::Utc;
use chrono_tz::Tz;
use rust_decimal::Decimal;
use serde::{Deserialize, Serialize};

use ai_usage_core::state::{ResetWindowCalculator, StateStore};
use ai_usage_core::types::{AppState, PieChartId, ResetCycle};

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
        "codex5h" => Some(PieChartId::Codex5h),
        "codexWeekly" => Some(PieChartId::CodexWeekly),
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

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SettingsToggleItem {
    pub key: String,
    pub label: String,
    pub checked: bool,
    pub disabled: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SettingsSnapshot {
    pub menu_usage: Vec<SettingsToggleItem>,
    pub usage_icons: Vec<SettingsToggleItem>,
    pub ratio_cost: bool,
    pub ratio_labels: Vec<SettingsToggleItem>,
    pub reset_cycle: String,
    pub launch_at_login: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SettingsToggleRequest {
    pub kind: String,
    #[serde(default)]
    pub key: String,
}

pub fn build_settings_snapshot(state: &AppState, launch_at_login: bool) -> SettingsSnapshot {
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
        launch_at_login,
    }
}

pub fn render_dialog_html(dialog: &str) -> (&'static str, String) {
    if dialog == "settings" {
        return ("text/html; charset=utf-8", render_settings_html());
    }
    if dialog == "settings.js" {
        return (
            "application/javascript; charset=utf-8",
            render_settings_js(),
        );
    }
    let title = match dialog {
        "budget" => "Set Budget",
        "custom-hours" => "Custom Aggregation Hours",
        "refresh-interval" => "Refresh Interval",
        "display-settings" => "Menu Bar Display",
        _ => "Settings",
    };
    let html = format!(
        r#"<!doctype html><html><head><meta charset="utf-8"><title>{title}</title>
<style>body{{font-family:-apple-system,sans-serif;padding:16px;background:#1e1e1e;color:#eee}}input,button{{padding:6px 10px;margin-top:8px}}</style>
</head><body><h3>{title}</h3><p>Use the native menu controls or CLI to update {dialog}.</p></body></html>"#
    );
    ("text/html; charset=utf-8", html)
}

fn render_settings_html() -> String {
    r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Settings</title>
<style>
  :root {
    --bg: #1c1d21;
    --card: #26282e;
    --border: #363942;
    --text: #eceef2;
    --muted: #9aa0ad;
    --accent: #3b82f6;
    --btn-bg: #32353e;
    --btn-hover: #3e424d;
  }
  @media (prefers-color-scheme: light) {
    :root {
      --bg: #f4f5f7;
      --card: #ffffff;
      --border: #dcdfe5;
      --text: #1b1d22;
      --muted: #646a76;
      --accent: #2563eb;
      --btn-bg: #ebedf2;
      --btn-hover: #dfe3eb;
    }
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    padding: 16px;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
    font-size: 13px;
    background: var(--bg);
    color: var(--text);
    user-select: none;
  }
  .section {
    background: var(--card);
    border: 1px solid var(--border);
    border-radius: 10px;
    padding: 12px 14px;
    margin-bottom: 12px;
  }
  .section-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    margin-bottom: 10px;
  }
  h2 {
    margin: 0;
    font-size: 12px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.04em;
    color: var(--muted);
  }
  .actions { display: flex; gap: 6px; }
  .btn {
    border: 1px solid var(--border);
    background: var(--btn-bg);
    color: var(--text);
    border-radius: 6px;
    padding: 2px 8px;
    font-size: 11px;
    cursor: pointer;
  }
  .btn:hover { background: var(--btn-hover); }
  .grid {
    display: grid;
    grid-template-columns: 1fr 1fr;
    gap: 6px 12px;
  }
  label.opt {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 3px 2px;
    cursor: pointer;
    border-radius: 5px;
  }
  label.opt.disabled {
    opacity: 0.55;
    cursor: not-allowed;
  }
  input[type="checkbox"], input[type="radio"] {
    accent-color: var(--accent);
    margin: 0;
    width: 14px;
    height: 14px;
  }
  .cycles {
    display: flex;
    gap: 14px;
    flex-wrap: wrap;
  }
  .divider {
    height: 1px;
    background: var(--border);
    margin: 8px 0;
  }
</style>
</head>
<body>
  <div id="root">Loading settings...</div>
  <script src="/settings.js"></script>
</body>
</html>"#
        .to_owned()
}

fn render_settings_js() -> String {
    r#"const root = document.getElementById("root");

async function fetchSettings() {
  const res = await fetch("/api/settings");
  if (!res.ok) throw new Error("Failed to load settings");
  return res.json();
}

async function toggleSetting(kind, key = "") {
  const res = await fetch("/api/settings/toggle", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ kind, key }),
  });
  if (!res.ok) throw new Error("Failed to update setting");
  render(await res.json());
}

function makeCheck(item, kind) {
  const label = document.createElement("label");
  label.className = item.disabled ? "opt disabled" : "opt";
  const input = document.createElement("input");
  input.type = "checkbox";
  input.checked = item.checked;
  input.disabled = item.disabled;
  input.addEventListener("change", () => toggleSetting(kind, item.key));
  const span = document.createElement("span");
  span.textContent = item.label;
  label.append(input, span);
  return label;
}

function makeSection(title, buttons = []) {
  const sec = document.createElement("div");
  sec.className = "section";
  const head = document.createElement("div");
  head.className = "section-head";
  const h2 = document.createElement("h2");
  h2.textContent = title;
  head.append(h2);
  if (buttons.length > 0) {
    const actions = document.createElement("div");
    actions.className = "actions";
    for (const [text, kind] of buttons) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "btn";
      btn.textContent = text;
      btn.addEventListener("click", () => toggleSetting(kind));
      actions.append(btn);
    }
    head.append(actions);
  }
  sec.append(head);
  return sec;
}

function render(data) {
  root.innerHTML = "";

  const menuUsage = makeSection("Menu usage", [
    ["All", "menuUsageAll"],
    ["None", "menuUsageNone"],
  ]);
  const muGrid = document.createElement("div");
  muGrid.className = "grid";
  for (const item of data.menuUsage) muGrid.append(makeCheck(item, "menuUsage"));
  menuUsage.append(muGrid);
  root.append(menuUsage);

  const icons = makeSection("Usage icons (Menu bar)");
  const iconGrid = document.createElement("div");
  iconGrid.className = "grid";
  for (const item of data.usageIcons) iconGrid.append(makeCheck(item, "icon"));
  icons.append(iconGrid);
  root.append(icons);

  const ratios = makeSection("Ratio text (Menu bar)");
  ratios.append(
    makeCheck({ key: "cost", label: "Cost (USD)", checked: data.ratioCost, disabled: false }, "ratioCost")
  );
  const div = document.createElement("div");
  div.className = "divider";
  ratios.append(div);
  const ratioGrid = document.createElement("div");
  ratioGrid.className = "grid";
  for (const item of data.ratioLabels) ratioGrid.append(makeCheck(item, "ratio"));
  ratios.append(ratioGrid);
  root.append(ratios);

  const cycleSec = makeSection("Aggregation period");
  const cycles = document.createElement("div");
  cycles.className = "cycles";
  for (const [key, labelText] of [
    ["hourly", "Hourly"],
    ["daily", "Daily"],
    ["weekly", "Weekly"],
    ["monthly", "Monthly"],
  ]) {
    const label = document.createElement("label");
    label.className = "opt";
    const input = document.createElement("input");
    input.type = "radio";
    input.name = "resetCycle";
    input.checked = data.resetCycle === key;
    input.addEventListener("change", () => toggleSetting("cycle", key));
    const span = document.createElement("span");
    span.textContent = labelText;
    label.append(input, span);
    cycles.append(label);
  }
  cycleSec.append(cycles);
  root.append(cycleSec);

  const general = makeSection("General");
  general.append(
    makeCheck(
      { key: "launch", label: "Launch at Login", checked: data.launchAtLogin, disabled: false },
      "launchAtLogin"
    )
  );
  root.append(general);
}

fetchSettings().then(render).catch((e) => { root.textContent = String(e); });
window.addEventListener("focus", () => {
  fetchSettings().then(render).catch(() => {});
});
"#
        .to_owned()
}
