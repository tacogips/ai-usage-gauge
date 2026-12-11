use std::collections::BTreeSet;

use chrono::{DateTime, Duration, Utc};
use chrono_tz::Tz;
use serde::{Deserialize, Serialize};

use crate::aggregation::blocks::local_midnight_utc;
use crate::aggregation::rolling::days_between;
use crate::dashboard::query::DirectoryFilter;
use crate::types::{CostSnapshot, PricedUsageEvent};

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DailySessionEntry {
    pub day: String,
    pub machine: String,
    pub agent: String,
    pub session_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub directory: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DailySessionGap {
    pub day: String,
    pub machine: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub directory: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SessionCountStatus {
    Exact,
    Partial,
    Unavailable,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SnapshotSessionMeta {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub daily_sessions: Vec<DailySessionEntry>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub daily_session_gaps: Vec<DailySessionGap>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub session_covered_days: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub raw_events_observed_from: Option<DateTime<Utc>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub raw_events_observed_through: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SessionSummary {
    pub count: Option<u64>,
    pub status: SessionCountStatus,
    pub observed_through: Option<DateTime<Utc>>,
}

/// Extract deduplicated valid session identities and missing-ID gaps per local calendar day.
/// Events with empty or whitespace-only `session_id` never produce a `DailySessionEntry`;
/// instead they record a `DailySessionGap` so callers downgrade session coverage.
pub fn extract_daily_sessions(
    events: &[PricedUsageEvent],
    machine: &str,
    tz: Tz,
) -> (Vec<DailySessionEntry>, Vec<DailySessionGap>) {
    let mut entries = BTreeSet::new();
    let mut gaps = BTreeSet::new();
    for priced in events {
        let day = priced
            .event
            .timestamp
            .with_timezone(&tz)
            .format("%Y-%m-%d")
            .to_string();
        let trimmed = priced.event.session_id.trim();
        if !trimmed.is_empty() {
            entries.insert(DailySessionEntry {
                day,
                machine: machine.to_owned(),
                agent: priced.event.agent.clone(),
                session_id: trimmed.to_owned(),
                directory: priced.event.directory.clone(),
            });
        } else {
            gaps.insert(DailySessionGap {
                day,
                machine: machine.to_owned(),
                directory: priced.event.directory.clone(),
            });
        }
    }
    (entries.into_iter().collect(), gaps.into_iter().collect())
}

/// Compute granularity-invariant distinct session count and coverage classification
/// over half-open `[start, end)` for `included_machines` and `dir_filter`.
pub fn compute_session_summary(
    snapshot: &CostSnapshot,
    included_machines: &[String],
    start: DateTime<Utc>,
    end: DateTime<Utc>,
    dir_filter: &DirectoryFilter,
    tz: Tz,
) -> SessionSummary {
    if included_machines.is_empty() || start >= end {
        return SessionSummary {
            count: None,
            status: SessionCountStatus::Unavailable,
            observed_through: None,
        };
    }

    let active_machines: Vec<&str> = included_machines
        .iter()
        .map(String::as_str)
        .filter(|m| dir_filter.is_empty() || dir_filter.by_machine.contains_key(*m))
        .collect();
    if active_machines.is_empty() {
        return SessionSummary {
            count: None,
            status: SessionCountStatus::Unavailable,
            observed_through: None,
        };
    }

    let start_day = start.with_timezone(&tz).date_naive();
    let start_midnight = local_midnight_utc(start_day, tz);
    let end_inclusive_day = (end - Duration::nanoseconds(1))
        .with_timezone(&tz)
        .date_naive();
    let end_next_midnight = local_midnight_utc(
        end_inclusive_day.succ_opt().unwrap_or(end_inclusive_day),
        tz,
    );
    let is_whole_days = start == start_midnight && end == end_next_midnight;

    let mut distinct_sessions: BTreeSet<(String, String, String)> = BTreeSet::new();
    let mut has_authoritative_whole_day = false;
    let mut has_authoritative_partial = false;
    let mut incomplete_coverage = false;
    let mut has_missing_identity = false;
    let mut observed_through: Option<DateTime<Utc>> = None;

    let includes_local = active_machines.contains(&"local");
    for &machine in &active_machines {
        if machine != "local" {
            incomplete_coverage = true;
        }
    }

    if includes_local {
        if is_whole_days {
            let start_day_str = start_day.format("%Y-%m-%d").to_string();
            let end_day_str = end_inclusive_day.format("%Y-%m-%d").to_string();
            let covered_days: BTreeSet<&str> = snapshot
                .session_meta
                .session_covered_days
                .iter()
                .map(String::as_str)
                .collect();

            for day in days_between(start_day, end_inclusive_day) {
                let day_str = day.format("%Y-%m-%d").to_string();
                if covered_days.contains(day_str.as_str()) {
                    has_authoritative_whole_day = true;
                } else {
                    incomplete_coverage = true;
                }
            }

            for entry in &snapshot.session_meta.daily_sessions {
                if entry.machine != "local"
                    || entry.day < start_day_str
                    || entry.day > end_day_str
                    || !dir_filter.matches(&entry.machine, entry.directory.as_deref())
                {
                    continue;
                }
                let trimmed = entry.session_id.trim();
                if !trimmed.is_empty() {
                    distinct_sessions.insert((
                        entry.machine.clone(),
                        entry.agent.clone(),
                        trimmed.to_owned(),
                    ));
                }
            }

            for gap in &snapshot.session_meta.daily_session_gaps {
                if gap.machine != "local"
                    || gap.day < start_day_str
                    || gap.day > end_day_str
                    || !dir_filter.matches(&gap.machine, gap.directory.as_deref())
                {
                    continue;
                }
                has_missing_identity = true;
            }
        } else {
            let part_start = start;
            let part_end = end;
            match (
                snapshot.session_meta.raw_events_observed_from,
                snapshot.session_meta.raw_events_observed_through,
            ) {
                (Some(obs_from), Some(obs_through)) => {
                    let effective_end = part_end.min(obs_through);
                    if part_start >= effective_end {
                        incomplete_coverage = true;
                    } else {
                        for priced in &snapshot.rolling_events {
                            let ev = &priced.event;
                            if ev.timestamp < part_start || ev.timestamp >= effective_end {
                                continue;
                            }
                            if !dir_filter.matches("local", ev.directory.as_deref()) {
                                continue;
                            }
                            let trimmed = ev.session_id.trim();
                            if !trimmed.is_empty() {
                                distinct_sessions.insert((
                                    "local".to_owned(),
                                    ev.agent.clone(),
                                    trimmed.to_owned(),
                                ));
                            } else {
                                has_missing_identity = true;
                            }
                        }
                        if obs_from > part_start {
                            incomplete_coverage = true;
                        } else {
                            has_authoritative_partial = true;
                        }
                        observed_through = (effective_end < end).then_some(effective_end);
                    }
                }
                _ => {
                    incomplete_coverage = true;
                }
            }
        }
    }

    let has_any_authoritative = has_authoritative_whole_day || has_authoritative_partial;

    if has_any_authoritative && !incomplete_coverage && !has_missing_identity {
        return SessionSummary {
            count: Some(distinct_sessions.len() as u64),
            status: SessionCountStatus::Exact,
            observed_through,
        };
    }

    if (distinct_sessions.is_empty() && has_missing_identity)
        || (incomplete_coverage && distinct_sessions.is_empty() && !has_authoritative_whole_day)
        || (!has_any_authoritative && distinct_sessions.is_empty())
    {
        return SessionSummary {
            count: None,
            status: SessionCountStatus::Unavailable,
            observed_through: None,
        };
    }

    SessionSummary {
        count: Some(distinct_sessions.len() as u64),
        status: SessionCountStatus::Partial,
        observed_through,
    }
}
