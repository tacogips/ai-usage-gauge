use std::collections::{BTreeMap, BTreeSet};

use chrono::{DateTime, Duration, NaiveDate, TimeZone, Timelike, Utc};
use chrono_tz::Tz;
use emaki_gpui::kit::charts::{ChartBucket, ChartSeries};
use gpui::SharedString;
use percent_encoding::{utf8_percent_encode, NON_ALPHANUMERIC};
use rust_decimal::prelude::ToPrimitive;
use serde::{Deserialize, Serialize};

use ai_usage_core::aggregation::blocks::local_midnight_utc;
use ai_usage_core::types::{
    BudgetSummary, ChartColors, MachineCollectionState, MachineDescriptor, MachineStatus,
    MetricRecord, ProviderRateLimits, RateLimitProvider, RateLimitStatus, RateLimitWindow,
    RateLimitsResponse, ResetCycle, SessionCountStatus,
};

use crate::tray_menu::{format_reset_countdown, format_reset_datetime};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum RangePreset {
    Recent12h,
    #[default]
    Today,
    Yesterday,
    Week,
    Month,
}

impl RangePreset {
    pub const ALL: [Self; 5] = [
        Self::Recent12h,
        Self::Today,
        Self::Yesterday,
        Self::Week,
        Self::Month,
    ];
    pub fn as_api_str(self) -> &'static str {
        match self {
            Self::Recent12h => "recent12h",
            Self::Today => "today",
            Self::Yesterday => "yesterday",
            Self::Week => "week",
            Self::Month => "month",
        }
    }
    pub fn label(self) -> &'static str {
        match self {
            Self::Recent12h => "12h",
            Self::Today => "Today",
            Self::Yesterday => "Yesterday",
            Self::Week => "Week",
            Self::Month => "Month",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Granularity {
    Min15,
    #[default]
    Hourly,
    Hour6,
    Daily,
}

impl Granularity {
    pub const ALL: [Self; 4] = [Self::Min15, Self::Hourly, Self::Hour6, Self::Daily];
    pub fn as_api_str(self) -> &'static str {
        match self {
            Self::Min15 => "15min",
            Self::Hourly => "hourly",
            Self::Hour6 => "6hour",
            Self::Daily => "daily",
        }
    }
    pub fn label(self) -> &'static str {
        match self {
            Self::Min15 => "15m",
            Self::Hourly => "1h",
            Self::Hour6 => "6h",
            Self::Daily => "Daily",
        }
    }
    pub fn step_seconds(self) -> i64 {
        match self {
            Self::Min15 => 900,
            Self::Hourly => 3_600,
            Self::Hour6 => 21_600,
            Self::Daily => 86_400,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum MetricKind {
    #[default]
    Cost,
    Tokens,
}

impl MetricKind {
    pub const ALL: [Self; 2] = [Self::Cost, Self::Tokens];
    pub fn label(self) -> &'static str {
        match self {
            Self::Cost => "Cost",
            Self::Tokens => "Tokens",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum StackBy {
    #[default]
    Model,
    Machine,
    Directory,
    Effort,
}

impl StackBy {
    pub const ALL: [Self; 4] = [Self::Model, Self::Machine, Self::Directory, Self::Effort];
    pub fn label(self) -> &'static str {
        match self {
            Self::Model => "Model",
            Self::Machine => "Machine",
            Self::Directory => "Directory",
            Self::Effort => "Effort",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DashboardFilterState {
    pub range: RangePreset,
    pub custom_range: Option<(NaiveDate, NaiveDate)>,
    pub granularity: Granularity,
    pub metric: MetricKind,
    pub stack_by: StackBy,
    pub selected_models: BTreeSet<String>,
    pub selected_machines: Vec<String>,
    pub selected_directories: BTreeMap<String, BTreeSet<String>>,
}

impl DashboardFilterState {
    pub fn toggle_machine(&mut self, machine_id: &str) {
        if let Some(pos) = self
            .selected_machines
            .iter()
            .position(|id| id == machine_id)
        {
            self.selected_machines.remove(pos);
            self.selected_directories.remove(machine_id);
        } else {
            self.selected_machines.push(machine_id.to_owned());
        }
    }

    pub fn select_all_machines(&mut self) {
        self.selected_machines.clear();
    }

    pub fn toggle_directory(&mut self, machine_id: &str, directory: &str) {
        let entry = self
            .selected_directories
            .entry(machine_id.to_owned())
            .or_default();
        if !entry.remove(directory) {
            entry.insert(directory.to_owned());
        }
        if entry.is_empty() {
            self.selected_directories.remove(machine_id);
        }
    }

    pub fn is_model_selected(&self, model: &str) -> bool {
        self.selected_models.is_empty() || self.selected_models.contains(model)
    }

    pub fn is_directory_selected(&self, machine_id: &str, directory: &str) -> bool {
        self.selected_directories
            .get(machine_id)
            .is_some_and(|dirs| dirs.contains(directory))
    }

    fn scope_query(&self, mut parts: Vec<String>, include_dirs: bool) -> String {
        if self.selected_machines.is_empty() {
            parts.push("machine=all".to_owned());
        } else {
            for id in &self.selected_machines {
                parts.push(format!("machine={}", encode_query(id)));
            }
        }
        if include_dirs {
            for (machine, dirs) in &self.selected_directories {
                if !self.selected_machines.is_empty()
                    && !self.selected_machines.iter().any(|m| m == machine)
                {
                    continue;
                }
                for dir in dirs {
                    parts.push(format!(
                        "directory={}",
                        encode_query(&format!("{machine}:{dir}"))
                    ));
                }
            }
        }
        parts.join("&")
    }

    fn range_query_parts(&self) -> Vec<String> {
        match self.custom_range {
            Some((start, end)) => vec![
                "range=custom".to_owned(),
                format!("start={}", start.format("%Y-%m-%d")),
                format!("end={}", end.format("%Y-%m-%d")),
            ],
            None => vec![format!("range={}", self.range.as_api_str())],
        }
    }

    pub fn metrics_query(&self) -> String {
        self.scope_query(self.range_query_parts(), true)
    }
    pub fn cost_series_query(&self) -> String {
        let mut parts = self.range_query_parts();
        parts.push(format!("granularity={}", self.granularity.as_api_str()));
        if self.stack_by == StackBy::Directory {
            parts.push("directoryBreakdown=true".to_owned());
        } else if self.stack_by == StackBy::Effort {
            parts.push("effortBreakdown=true".to_owned());
        }
        self.scope_query(parts, true)
    }
    pub fn budget_query(&self) -> String {
        self.scope_query(Vec::new(), true)
    }
    pub fn directory_series_query(&self) -> String {
        let mut parts = self.range_query_parts();
        parts.extend(["granularity=daily".into(), "directoryBreakdown=true".into()]);
        self.scope_query(parts, true)
    }
    pub fn subdirectories_query(&self) -> String {
        self.scope_query(Vec::new(), false)
    }
}

fn encode_query(value: &str) -> String {
    utf8_percent_encode(value, NON_ALPHANUMERIC).to_string()
}

// Wire Response DTOs

fn default_session_status() -> SessionCountStatus {
    SessionCountStatus::Unavailable
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MetricsApiPayload {
    #[serde(default)]
    pub range: String,
    #[serde(default)]
    pub total_cost_usd: f64,
    #[serde(default)]
    pub total_tokens: u64,
    #[serde(default)]
    pub input_tokens: u64,
    #[serde(default)]
    pub output_tokens: u64,
    #[serde(default)]
    pub cache_creation_tokens: u64,
    #[serde(default)]
    pub cache_read_tokens: u64,
    #[serde(default)]
    pub records: Vec<MetricRecord>,
    #[serde(default)]
    pub session_count: Option<u64>,
    #[serde(default = "default_session_status")]
    pub session_count_status: SessionCountStatus,
    #[serde(default)]
    pub session_observed_through: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CostSeriesPointDto {
    pub timestamp: DateTime<Utc>,
    #[serde(default)]
    pub machine: String,
    #[serde(default)]
    pub model: String,
    #[serde(default)]
    pub directory: Option<String>,
    #[serde(default)]
    pub effort: Option<String>,
    #[serde(rename = "costUSD", default)]
    pub cost_usd: f64,
    #[serde(default)]
    pub total_tokens: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct CostSeriesApiPayload {
    pub range: String,
    pub granularity: String,
    pub timeline_start: Option<DateTime<Utc>>,
    pub timeline_end_exclusive: Option<DateTime<Utc>>,
    pub points: Vec<CostSeriesPointDto>,
    #[serde(rename = "totalUSD")]
    pub total_usd: f64,
}

fn default_reset_cycle() -> ResetCycle {
    ResetCycle::Daily
}
fn default_refresh_interval() -> u32 {
    30
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BudgetApiPayload {
    #[serde(default = "default_reset_cycle")]
    pub reset_cycle: ResetCycle,
    #[serde(default = "default_refresh_interval")]
    pub refresh_interval_seconds: u32,
    pub budget: BudgetSummary,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SubdirectoriesApiPayload {
    pub directories: BTreeMap<String, Vec<String>>,
    pub names: BTreeMap<String, BTreeMap<String, String>>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct MachinesApiPayload {
    pub machines: Vec<MachineDescriptor>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct MachineStatusApiPayload {
    pub machines: Vec<MachineStatus>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct LoadStatusApiPayload {
    pub phase: String,
    pub message: String,
    pub is_loading: bool,
}

// Formatting & Pure Transformations

pub fn format_usd(amount: f64) -> String {
    if !amount.is_finite() {
        return "$0.00".to_owned();
    }
    if amount.abs() >= 1000.0 {
        format!("${amount:.0}")
    } else if amount.abs() >= 100.0 {
        format!("${amount:.1}")
    } else {
        format!("${amount:.2}")
    }
}

pub fn format_compact_tokens(tokens: u64) -> String {
    let val = tokens as f64;
    if val >= 1_000_000_000.0 {
        format!("{:.1}B", val / 1_000_000_000.0)
    } else if val >= 1_000_000.0 {
        format!("{:.1}M", val / 1_000_000.0)
    } else if val >= 1_000.0 {
        format!("{:.1}K", val / 1_000.0)
    } else {
        tokens.to_string()
    }
}

pub fn format_sessions_kpi(
    count: Option<u64>,
    status: SessionCountStatus,
    observed_through: Option<DateTime<Utc>>,
    tz: Tz,
) -> (String, String) {
    match (status, count) {
        (SessionCountStatus::Exact, Some(n)) => {
            let detail = match observed_through {
                Some(ts) => format!(
                    "Distinct sessions (as of {})",
                    ts.with_timezone(&tz).format("%H:%M")
                ),
                None => "Distinct sessions".to_owned(),
            };
            (n.to_string(), detail)
        }
        (SessionCountStatus::Partial, Some(n)) => (
            format!("{n}+"),
            "Verified sessions only (incomplete scope)".to_owned(),
        ),
        _ => (
            "\u{2014}".to_owned(),
            "Unavailable for selected scope".to_owned(),
        ),
    }
}

fn deepest_component_truncated(path: &str) -> String {
    let trimmed = path.trim().trim_end_matches(['/', '\\']);
    let leaf = trimmed
        .rsplit(['/', '\\'])
        .find(|seg| !seg.is_empty())
        .unwrap_or(trimmed);
    let base = if leaf.is_empty() { "/" } else { leaf };
    base.chars().take(10).collect()
}

pub fn allocate_directory_labels(
    catalog: &SubdirectoriesApiPayload,
) -> BTreeMap<(String, String), String> {
    let mut keys: Vec<(String, String)> = catalog
        .directories
        .iter()
        .flat_map(|(m, dirs)| dirs.iter().map(move |d| (m.clone(), d.clone())))
        .collect();
    keys.sort();
    keys.dedup();

    let mut used = BTreeSet::new();
    let mut labels = BTreeMap::new();
    for (machine, path) in keys {
        let base = catalog
            .names
            .get(&machine)
            .and_then(|m| m.get(&path))
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .map_or_else(|| deepest_component_truncated(&path), str::to_owned);
        let label = if used.insert(base.clone()) {
            base
        } else {
            (2usize..)
                .map(|n| format!("{base}-{n}"))
                .find(|cand| used.insert(cand.clone()))
                .unwrap_or(base)
        };
        labels.insert((machine, path), label);
    }
    labels
}

// Stacked Bar Chart Data Builder (AppInvariants.lean Section 11)

fn floor_bucket_utc(ts: DateTime<Utc>, gran: Granularity, tz: Tz) -> DateTime<Utc> {
    let local = ts.with_timezone(&tz);
    let at = |h, m| {
        local
            .date_naive()
            .and_hms_opt(h, m, 0)
            .and_then(|n| tz.from_local_datetime(&n).earliest())
            .map_or(ts, |dt| dt.with_timezone(&Utc))
    };
    match gran {
        Granularity::Daily => local_midnight_utc(local.date_naive(), tz),
        Granularity::Hour6 => at((local.hour() / 6) * 6, 0),
        Granularity::Hourly => at(local.hour(), 0),
        Granularity::Min15 => at(local.hour(), (local.minute() / 15) * 15),
    }
}

fn next_bucket_utc(bucket: DateTime<Utc>, gran: Granularity, tz: Tz) -> DateTime<Utc> {
    match gran {
        Granularity::Daily => {
            let day = bucket.with_timezone(&tz).date_naive();
            local_midnight_utc(day.succ_opt().unwrap_or(day), tz)
        }
        _ => bucket + Duration::seconds(gran.step_seconds()),
    }
}

fn clamped_upper_bound(
    end: DateTime<Utc>,
    gran: Granularity,
    now: DateTime<Utc>,
    tz: Tz,
) -> DateTime<Utc> {
    match gran {
        Granularity::Daily => {
            let today = now.with_timezone(&tz).date_naive();
            end.min(local_midnight_utc(today.succ_opt().unwrap_or(today), tz))
        }
        _ => end.min(now + Duration::seconds(1)),
    }
}

fn series_key_and_label(
    pt: &CostSeriesPointDto,
    stack_by: StackBy,
    dir_labels: &BTreeMap<(String, String), String>,
) -> (String, String) {
    let model = if pt.model.trim().is_empty() {
        "Unknown"
    } else {
        &pt.model
    };
    match stack_by {
        StackBy::Model => (model.to_owned(), model.to_owned()),
        StackBy::Machine => {
            let m = if pt.machine.trim().is_empty() {
                "local"
            } else {
                &pt.machine
            };
            (m.to_owned(), m.to_owned())
        }
        StackBy::Directory => match pt
            .directory
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            Some(path) => {
                let label = dir_labels
                    .get(&(pt.machine.clone(), path.to_owned()))
                    .cloned()
                    .unwrap_or_else(|| deepest_component_truncated(path));
                (format!("{}:{path}", pt.machine), label)
            }
            None => ("__no_directory__".to_owned(), "No directory".to_owned()),
        },
        StackBy::Effort => match pt
            .effort
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            Some(effort) => {
                let label = format!("{model} ({effort})");
                (label.clone(), label)
            }
            None => (model.to_owned(), model.to_owned()),
        },
    }
}

pub use crate::dashboard_colors::{deterministic_series_color, hex_to_hsla};

pub fn build_stacked_chart_data(
    series: &CostSeriesApiPayload,
    filter: &DashboardFilterState,
    dir_labels: &BTreeMap<(String, String), String>,
    colors: &ChartColors,
    is_dark: bool,
    now: DateTime<Utc>,
    tz: Tz,
) -> (Vec<ChartSeries>, Vec<ChartBucket>) {
    let gran = filter.granularity;
    let (resp_start, resp_end) = if series.granularity == gran.as_api_str() {
        (series.timeline_start, series.timeline_end_exclusive)
    } else {
        (None, None)
    };
    let default_end = match gran {
        Granularity::Daily => {
            let today = now.with_timezone(&tz).date_naive();
            local_midnight_utc(today.succ_opt().unwrap_or(today), tz)
        }
        _ => now + Duration::seconds(1),
    };
    let upper_limit = clamped_upper_bound(resp_end.unwrap_or(default_end), gran, now, tz);

    let mut series_meta: BTreeMap<String, (String, f64)> = BTreeMap::new();
    let mut bucket_values: BTreeMap<DateTime<Utc>, BTreeMap<String, f64>> = BTreeMap::new();
    for pt in &series.points {
        let model_name = match pt.model.trim() {
            "" => "unknown",
            s => s,
        };
        if !filter.is_model_selected(model_name) {
            continue;
        }
        let bucket_ts = floor_bucket_utc(pt.timestamp, gran, tz);
        if bucket_ts >= upper_limit {
            continue;
        }
        let val = match filter.metric {
            MetricKind::Cost => pt.cost_usd.max(0.0),
            MetricKind::Tokens => pt.total_tokens as f64,
        };
        let (key, label) = series_key_and_label(pt, filter.stack_by, dir_labels);
        series_meta
            .entry(key.clone())
            .and_modify(|(_, t)| *t += val)
            .or_insert((label, val));
        *bucket_values
            .entry(bucket_ts)
            .or_default()
            .entry(key)
            .or_insert(0.0) += val;
    }

    let mut axis_set: BTreeSet<DateTime<Utc>> = bucket_values.keys().copied().collect();
    if let (Some(t_start), Some(t_end)) = (resp_start, resp_end) {
        let clamped_end = clamped_upper_bound(t_end, gran, now, tz);
        let mut cursor = floor_bucket_utc(t_start, gran, tz);
        while cursor < clamped_end && axis_set.len() < 512 {
            axis_set.insert(cursor);
            let next = next_bucket_utc(cursor, gran, tz);
            if next <= cursor {
                break;
            }
            cursor = next;
        }
    }

    let mut ordered: Vec<(String, String, f64)> = series_meta
        .into_iter()
        .map(|(k, (l, t))| (k, l, t))
        .collect();
    ordered.sort_by(|a, b| b.2.total_cmp(&a.2).then_with(|| a.0.cmp(&b.0)));

    let chart_series = ordered
        .iter()
        .map(|(key, label, _)| ChartSeries {
            label: SharedString::from(label.clone()),
            color: deterministic_series_color(key, filter.stack_by, colors, is_dark),
        })
        .collect();
    let chart_buckets = axis_set
        .into_iter()
        .map(|ts| {
            let local = ts.with_timezone(&tz);
            let fmt = if gran == Granularity::Daily {
                "%m/%d"
            } else {
                "%H:%M"
            };
            let map = bucket_values.get(&ts);
            let values = ordered
                .iter()
                .map(|(k, _, _)| map.and_then(|m| m.get(k).copied()).unwrap_or(0.0))
                .collect();
            ChartBucket {
                label: SharedString::from(local.format(fmt).to_string()),
                values,
            }
        })
        .collect();
    (chart_series, chart_buckets)
}

// Subscription Cards (All 5 Providers)

#[derive(Debug, Clone, PartialEq)]
pub struct SubscriptionQuotaRow {
    pub label: String,
    pub remaining_percent: Option<f32>,
    pub percent_label: String,
    pub reset_subtitle: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ProviderSubscriptionCard {
    pub provider: RateLimitProvider,
    pub display_name: &'static str,
    pub status: RateLimitStatus,
    pub status_badge: Option<&'static str>,
    pub primary_remaining_percent: Option<f32>,
    pub primary_value_text: String,
    pub rows: Vec<SubscriptionQuotaRow>,
}

fn format_window_reset(resets_at: Option<DateTime<Utc>>, now: DateTime<Utc>, tz: Tz) -> String {
    match resets_at {
        Some(ts) => format!(
            "Resets {} ({})",
            format_reset_datetime(ts, now, tz),
            format_reset_countdown(ts, now)
        ),
        None => "Reset: \u{2014}".to_owned(),
    }
}

fn build_quota_window_row(
    label: &str,
    window: Option<&RateLimitWindow>,
    now: DateTime<Utc>,
    tz: Tz,
) -> SubscriptionQuotaRow {
    let rem = window.map(|w| w.remaining_percent.clamp(0.0, 100.0) as f32);
    SubscriptionQuotaRow {
        label: label.to_owned(),
        remaining_percent: rem,
        percent_label: rem.map_or_else(|| "\u{2014}".to_owned(), |v| format!("{v:.0}%")),
        reset_subtitle: format_window_reset(window.and_then(|w| w.resets_at), now, tz),
    }
}

fn status_badge_text(status: RateLimitStatus) -> Option<&'static str> {
    match status {
        RateLimitStatus::Ok => None,
        RateLimitStatus::Stale => Some("Stale"),
        RateLimitStatus::Unauthorized => Some("Unauthorized"),
        RateLimitStatus::Unavailable => Some("Unavailable"),
    }
}

pub fn build_subscription_cards(
    rl: Option<&RateLimitsResponse>,
    now: DateTime<Utc>,
    tz: Tz,
) -> Vec<ProviderSubscriptionCard> {
    let find = |target: RateLimitProvider| -> Option<&ProviderRateLimits> {
        rl.and_then(|r| r.providers.iter().find(|p| p.provider == target))
    };

    let mut cards = Vec::with_capacity(5);
    for (provider, display_name) in [
        (RateLimitProvider::Claude, "Claude Code"),
        (RateLimitProvider::Codex, "Codex"),
        (RateLimitProvider::Gemini, "Gemini"),
        (RateLimitProvider::Muse, "Muse"),
    ] {
        let p = find(provider);
        let status = p.map_or(RateLimitStatus::Unavailable, |x| x.status);
        let weekly =
            build_quota_window_row("Weekly (/W)", p.and_then(|x| x.weekly.as_ref()), now, tz);
        let five_h = build_quota_window_row(
            "5-Hour (/5h)",
            p.and_then(|x| x.five_hour.as_ref()),
            now,
            tz,
        );
        let primary = match (weekly.remaining_percent, five_h.remaining_percent) {
            (Some(w), Some(f)) => Some(w.min(f)),
            (w, f) => w.or(f),
        };
        cards.push(ProviderSubscriptionCard {
            provider,
            display_name,
            status,
            status_badge: status_badge_text(status),
            primary_remaining_percent: primary,
            primary_value_text: primary
                .map_or_else(|| "\u{2014}".to_owned(), |v| format!("{v:.0}%")),
            rows: vec![weekly, five_h],
        });
    }

    let kiro = find(RateLimitProvider::Kiro);
    let kiro_status = kiro.map_or(RateLimitStatus::Unavailable, |x| x.status);
    let (kiro_rem, kiro_pct_label, kiro_reset) =
        match kiro.and_then(|p| p.credits.as_ref()).filter(|c| c.enabled) {
            Some(c) => {
                let reset = format_window_reset(c.resets_at, now, tz);
                if let Some(used) = c.used_percent {
                    let rem = (100.0 - used).clamp(0.0, 100.0) as f32;
                    (Some(rem), format!("{rem:.0}%"), reset)
                } else if let Some(bal) = c.balance {
                    (None, format!("{bal:.0} cr"), reset)
                } else {
                    (None, "\u{2014}".to_owned(), reset)
                }
            }
            None => (None, "\u{2014}".to_owned(), "Reset: \u{2014}".to_owned()),
        };
    cards.push(ProviderSubscriptionCard {
        provider: RateLimitProvider::Kiro,
        display_name: "Kiro",
        status: kiro_status,
        status_badge: status_badge_text(kiro_status),
        primary_remaining_percent: kiro_rem,
        primary_value_text: kiro_pct_label.clone(),
        rows: vec![SubscriptionQuotaRow {
            label: "Credits".to_owned(),
            remaining_percent: kiro_rem,
            percent_label: kiro_pct_label,
            reset_subtitle: kiro_reset,
        }],
    });
    cards
}

// Machines & Directory Breakdowns

#[derive(Debug, Clone, PartialEq)]
pub struct MachineBreakdownRow {
    pub id: String,
    pub display_name: String,
    pub health: MachineCollectionState,
    pub health_label: &'static str,
    pub cost_usd: f64,
    pub total_tokens: u64,
    pub share_fraction: f32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DirectoryBreakdownRow {
    pub machine: String,
    pub full_path: String,
    pub label: String,
    pub cost_usd: f64,
    pub total_tokens: u64,
    pub share_fraction: f32,
}

fn share_fraction(part: f64, total: f64) -> f32 {
    if total > 0.0 {
        (part / total).clamp(0.0, 1.0) as f32
    } else {
        0.0
    }
}

fn record_machine(rec: &MetricRecord) -> &str {
    if rec.machine.is_empty() {
        "local"
    } else {
        rec.machine.as_str()
    }
}

pub fn build_machine_breakdown(
    machines: &MachinesApiPayload,
    statuses: &MachineStatusApiPayload,
    metrics: &MetricsApiPayload,
) -> Vec<MachineBreakdownRow> {
    let mut totals: BTreeMap<String, (f64, u64)> = BTreeMap::new();
    for rec in &metrics.records {
        let entry = totals
            .entry(record_machine(rec).to_owned())
            .or_insert((0.0, 0));
        entry.0 += rec.cost_usd.to_f64().unwrap_or(0.0).max(0.0);
        entry.1 = entry.1.saturating_add(rec.total_tokens);
    }
    let status_map: BTreeMap<&str, &MachineStatus> = statuses
        .machines
        .iter()
        .map(|s| (s.id.as_str(), s))
        .collect();
    let grand_cost: f64 = totals.values().map(|(c, _)| *c).sum();

    let mut rows: Vec<MachineBreakdownRow> = machines
        .machines
        .iter()
        .filter(|m| m.enabled)
        .map(|m| {
            let (cost_usd, total_tokens) = totals.get(&m.id).copied().unwrap_or((0.0, 0));
            let st = status_map.get(m.id.as_str()).copied();
            let health = st.map_or(MachineCollectionState::NeverCollected, |s| {
                s.collection_state
            });
            let health_label = match (st.is_some_and(|s| s.collection_in_progress), health) {
                (true, _) | (false, MachineCollectionState::NeverCollected) => "Loading",
                (false, MachineCollectionState::Healthy) => "Healthy",
                (false, MachineCollectionState::Stale) => "Stale",
                (false, MachineCollectionState::Error) => "Error",
                (false, MachineCollectionState::Disabled) => "Disabled",
            };
            MachineBreakdownRow {
                id: m.id.clone(),
                display_name: m.display_name.clone(),
                health,
                health_label,
                cost_usd,
                total_tokens,
                share_fraction: share_fraction(cost_usd, grand_cost),
            }
        })
        .collect();
    rows.sort_by(|a, b| {
        b.cost_usd
            .total_cmp(&a.cost_usd)
            .then_with(|| a.id.cmp(&b.id))
    });
    rows
}

pub fn build_directory_breakdown(
    catalog: &SubdirectoriesApiPayload,
    metrics: &MetricsApiPayload,
    dir_labels: &BTreeMap<(String, String), String>,
) -> Vec<DirectoryBreakdownRow> {
    let mut totals: BTreeMap<(String, String), (f64, u64)> = BTreeMap::new();
    for (machine, dirs) in &catalog.directories {
        for dir in dirs {
            totals
                .entry((machine.clone(), dir.clone()))
                .or_insert((0.0, 0));
        }
    }
    for rec in &metrics.records {
        let Some(dir) = rec
            .directory
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        else {
            continue;
        };
        let entry = totals
            .entry((record_machine(rec).to_owned(), dir.to_owned()))
            .or_insert((0.0, 0));
        entry.0 += rec.cost_usd.to_f64().unwrap_or(0.0).max(0.0);
        entry.1 = entry.1.saturating_add(rec.total_tokens);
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
                    .unwrap_or_else(|| deepest_component_truncated(&full_path)),
                share_fraction: share_fraction(cost_usd, grand_cost),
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
