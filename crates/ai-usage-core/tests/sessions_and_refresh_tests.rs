use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

use ai_usage_core::aggregation::blocks::local_midnight_utc;
use ai_usage_core::aggregation::collector::{
    FetchFuture, MachineCollector, MachineSnapshotFetcher, MachineSnapshotStore, RefreshAllOutcome,
};
use ai_usage_core::aggregation::merge::{CostSnapshotMerge, MachineSnapshotInput};
use ai_usage_core::cache::UsageAggregationCache;
use ai_usage_core::dashboard::query::{DashboardQueryService, DirectoryFilter};
use ai_usage_core::dashboard::router::{MachineDashboardRouter, RouterRequest};
use ai_usage_core::dashboard::sessions::{
    compute_session_summary, extract_daily_sessions, DailySessionEntry, DailySessionGap,
    SessionCountStatus, SnapshotSessionMeta,
};
use ai_usage_core::paths::AppPaths;
use ai_usage_core::types::{
    AppConfiguration, AppState, BudgetSummary, ChartColors, CostSnapshot, DashboardDataDisposition,
    LocalSessionSources, MachineCollectionState, MachineDescriptor, MachineKind, MachineRegistry,
    MachineStatus, MetricRecord, PieChartId, PricedUsageEvent, ResetCycle,
    SanitizedCollectionError, SessionMetricRecord, TimestampedUsageEvent, UsageDataQuality,
};
use chrono::{DateTime, NaiveDate, Utc};
use rust_decimal::Decimal;
use serde_json::Value;
use tempfile::TempDir;
use tokio::sync::Notify;

fn ts(s: &str) -> DateTime<Utc> {
    DateTime::parse_from_rfc3339(s).unwrap().with_timezone(&Utc)
}

fn priced_event(
    at: &str,
    agent: &str,
    session_id: &str,
    directory: Option<&str>,
) -> PricedUsageEvent {
    PricedUsageEvent {
        event: TimestampedUsageEvent {
            identity: format!("{agent}-{session_id}-{at}"),
            timestamp: ts(at),
            agent: agent.to_owned(),
            session_id: session_id.to_owned(),
            request_id: "r1".to_owned(),
            message_id: "m1".to_owned(),
            model: "claude-sonnet-4".to_owned(),
            input_tokens: 100,
            output_tokens: 50,
            cache_creation_tokens: 0,
            cache_read_tokens: 0,
            cache_creation_5m_tokens: 0,
            cache_creation_1h_tokens: 0,
            directory: directory.map(ToOwned::to_owned),
            effort: None,
        },
        cost_usd: Decimal::new(5, 2),
    }
}

fn base_state() -> AppState {
    AppState {
        budget_usd: Some(Decimal::from(100)),
        budget_machine_ids: vec![],
        reset_cycle: ResetCycle::Daily,
        baseline: None,
        refresh_interval_seconds: Some(30),
        menu_bar_pie_charts: vec![PieChartId::Budget],
        menu_bar_ratio_labels: vec![PieChartId::Budget],
        menu_bar_show_cost: true,
        menu_bar_cost_only: false,
        menu_usage_items: PieChartId::menu_usage_cases(),
        command_paths: Default::default(),
    }
}

fn snapshot_with_events(
    generated_at: DateTime<Utc>,
    events: Vec<PricedUsageEvent>,
    covered_days: Vec<&str>,
    obs_from: Option<DateTime<Utc>>,
    obs_through: Option<DateTime<Utc>>,
) -> CostSnapshot {
    let (daily_sessions, daily_session_gaps) =
        extract_daily_sessions(&events, "local", chrono_tz::UTC);
    CostSnapshot {
        generated_at,
        active_boundary_at: generated_at,
        cost_since_reset_usd: Decimal::ZERO,
        budget: BudgetSummary::new(Decimal::ZERO, Some(Decimal::from(100))),
        reset_cycle: ResetCycle::Daily,
        refresh_interval_seconds: 30,
        points: vec![],
        dashboard_metrics: vec![],
        dashboard_sessions: vec![],
        rolling_events: events,
        live_day_watermark: None,
        session_meta: SnapshotSessionMeta {
            daily_sessions,
            daily_session_gaps,
            session_covered_days: covered_days.into_iter().map(ToOwned::to_owned).collect(),
            raw_events_observed_from: obs_from,
            raw_events_observed_through: obs_through,
        },
    }
}

fn healthy_status(id: &str, kind: MachineKind) -> MachineStatus {
    MachineStatus {
        id: id.to_owned(),
        display_name: id.to_owned(),
        kind,
        enabled: true,
        collection_state: MachineCollectionState::Healthy,
        snapshot_available: true,
        collection_in_progress: false,
        stale: false,
        coverage_start: Some("2026-12-01".into()),
        snapshot_generated_at: Some(ts("2026-12-10T14:00:00Z")),
        last_attempt_at: Some(ts("2026-12-10T14:00:00Z")),
        last_success_at: Some(ts("2026-12-10T14:00:00Z")),
        consecutive_failure_count: 0,
        unavailable_since: None,
        stale_since: None,
        last_error_at: None,
        last_error: None,
        last_hour_data_gap: None,
        refresh_interval_seconds: 30,
    }
}

fn machine_desc(id: &str, kind: MachineKind) -> MachineDescriptor {
    MachineDescriptor {
        id: id.into(),
        display_name: id.into(),
        kind,
        enabled: true,
        ssh: None,
        codex_session_dirs: vec![],
        claude_config_dirs: vec![],
        include_default_codex_dir: true,
        include_default_claude_dir: true,
    }
}

fn registry_of(machines: Vec<MachineDescriptor>) -> MachineRegistry {
    MachineRegistry {
        schema_version: 1,
        local_session_sources: LocalSessionSources {
            codex_session_dirs: vec![],
            claude_config_dirs: vec![],
            include_default_codex_dir: true,
            include_default_claude_dir: true,
        },
        machines,
    }
}

fn local_summary(
    snap: &CostSnapshot,
    start: &str,
    end: &str,
) -> ai_usage_core::types::SessionSummary {
    compute_session_summary(
        snap,
        &["local".into()],
        ts(start),
        ts(end),
        &DirectoryFilter::default(),
        chrono_tz::UTC,
    )
}

#[test]
fn two_distinct_sessions_in_one_15min_bucket_count_as_two() {
    let events = vec![
        priced_event("2026-12-10T10:02:00Z", "claude", "sess-a", Some("/repo/a")),
        priced_event("2026-12-10T10:07:00Z", "claude", "sess-b", Some("/repo/a")),
    ];
    let snap = snapshot_with_events(
        ts("2026-12-10T12:00:00Z"),
        events,
        vec!["2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T12:00:00Z")),
    );
    let summary = local_summary(&snap, "2026-12-10T00:00:00Z", "2026-12-11T00:00:00Z");
    assert_eq!(summary.count, Some(2));
    assert_eq!(summary.status, SessionCountStatus::Exact);
}

#[test]
fn one_session_spanning_buckets_and_midnight_counts_as_one() {
    let events = vec![
        priced_event("2026-12-09T23:50:00Z", "codex", "sess-span", None),
        priced_event("2026-12-10T00:10:00Z", "codex", "sess-span", None),
        priced_event("2026-12-10T00:35:00Z", "codex", "sess-span", None),
    ];
    let snap = snapshot_with_events(
        ts("2026-12-10T06:00:00Z"),
        events,
        vec!["2026-12-09", "2026-12-10"],
        Some(ts("2026-12-09T00:00:00Z")),
        Some(ts("2026-12-10T06:00:00Z")),
    );
    let whole_two_days = local_summary(&snap, "2026-12-09T00:00:00Z", "2026-12-11T00:00:00Z");
    assert_eq!(whole_two_days.count, Some(1));
    assert_eq!(whole_two_days.status, SessionCountStatus::Exact);

    let rolling = local_summary(&snap, "2026-12-09T18:00:00Z", "2026-12-10T06:00:00Z");
    assert_eq!(rolling.count, Some(1));
    assert_eq!(rolling.status, SessionCountStatus::Exact);
}

#[test]
fn same_day_gap_returns_exact_zero() {
    let events = vec![
        priced_event("2026-12-10T08:00:00Z", "claude", "sess-1", None),
        priced_event("2026-12-10T22:00:00Z", "claude", "sess-1", None),
    ];
    let snap = snapshot_with_events(
        ts("2026-12-10T23:00:00Z"),
        events,
        vec!["2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T23:00:00Z")),
    );
    let summary = local_summary(&snap, "2026-12-10T09:00:00Z", "2026-12-10T21:00:00Z");
    assert_eq!(summary.count, Some(0));
    assert_eq!(summary.status, SessionCountStatus::Exact);
}

#[test]
fn half_open_boundaries_include_start_and_exclude_effective_end() {
    let events = vec![
        priced_event("2026-12-10T09:00:00Z", "claude", "at-start", None),
        priced_event("2026-12-10T14:00:00Z", "claude", "at-end", None),
    ];
    let snap = snapshot_with_events(
        ts("2026-12-10T14:00:00Z"),
        events,
        vec!["2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T14:00:00Z")),
    );
    let summary = local_summary(&snap, "2026-12-10T09:00:00Z", "2026-12-10T14:00:01Z");
    assert_eq!(summary.count, Some(1));
    assert_eq!(summary.status, SessionCountStatus::Exact);
    assert_eq!(summary.observed_through, Some(ts("2026-12-10T14:00:00Z")));
}

#[test]
fn recent12h_after_commit_preserves_exact_and_observed_through_across_merge() {
    let obs_through = ts("2026-12-10T14:00:00Z");
    let query_now = ts("2026-12-10T14:00:01Z");
    let query_start = ts("2026-12-10T02:00:01Z");

    for (events, expected_count) in [
        (vec![], 0u64),
        (
            vec![priced_event("2026-12-10T09:00:00Z", "claude", "s1", None)],
            1u64,
        ),
    ] {
        let local_snap = snapshot_with_events(
            obs_through,
            events,
            vec!["2026-12-10"],
            Some(ts("2026-12-10T00:00:00Z")),
            Some(obs_through),
        );
        let merged = CostSnapshotMerge::merge(
            &[MachineSnapshotInput {
                status: healthy_status("local", MachineKind::Local),
                snapshot: Some(local_snap),
            }],
            &base_state(),
            "local",
            DashboardDataDisposition::Current,
            query_now,
            chrono_tz::UTC,
        );
        assert_eq!(
            merged.snapshot.session_meta.raw_events_observed_through,
            Some(obs_through)
        );
        let summary = compute_session_summary(
            &merged.snapshot,
            &merged.scope.included_machine_ids,
            query_start,
            query_now,
            &DirectoryFilter::default(),
            chrono_tz::UTC,
        );
        assert_eq!(summary.count, Some(expected_count));
        assert_eq!(summary.status, SessionCountStatus::Exact);
        assert_eq!(summary.observed_through, Some(obs_through));
    }
}

#[test]
fn warm_cache_watermark_inside_recent12h_emits_partial_or_unavailable_never_exact() {
    let with_session = snapshot_with_events(
        ts("2026-12-10T14:00:00Z"),
        vec![priced_event("2026-12-10T11:00:00Z", "codex", "s1", None)],
        vec!["2026-12-10"],
        Some(ts("2026-12-10T10:00:00Z")),
        Some(ts("2026-12-10T14:00:00Z")),
    );
    let partial = local_summary(
        &with_session,
        "2026-12-10T02:00:00Z",
        "2026-12-10T14:00:00Z",
    );
    assert_eq!(partial.count, Some(1));
    assert_eq!(partial.status, SessionCountStatus::Partial);

    let zero_sessions = snapshot_with_events(
        ts("2026-12-10T14:00:00Z"),
        vec![],
        vec!["2026-12-10"],
        Some(ts("2026-12-10T10:00:00Z")),
        Some(ts("2026-12-10T14:00:00Z")),
    );
    let unavail = local_summary(
        &zero_sessions,
        "2026-12-10T02:00:00Z",
        "2026-12-10T14:00:00Z",
    );
    assert_eq!(unavail.count, None);
    assert_eq!(unavail.status, SessionCountStatus::Unavailable);
    assert_eq!(unavail.observed_through, None);
}

#[test]
fn recent12h_crossing_midnight_with_cached_yesterday_is_never_exact() {
    let snap = snapshot_with_events(
        ts("2026-12-10T06:00:00Z"),
        vec![priced_event("2026-12-10T02:00:00Z", "claude", "s1", None)],
        vec!["2026-12-09", "2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T06:00:00Z")),
    );
    let summary = local_summary(&snap, "2026-12-09T18:00:00Z", "2026-12-10T06:00:00Z");
    assert_ne!(summary.status, SessionCountStatus::Exact);
    assert_eq!(summary.status, SessionCountStatus::Partial);
    assert_eq!(summary.count, Some(1));
}

#[test]
fn progressive_mid_scan_and_stale_snapshot_before_part_start_are_never_exact() {
    let progressive = snapshot_with_events(
        ts("2026-12-10T14:00:00Z"),
        vec![priced_event("2026-12-10T12:00:00Z", "claude", "s1", None)],
        vec![],
        None,
        None,
    );
    let prog_rolling = local_summary(&progressive, "2026-12-10T02:00:00Z", "2026-12-10T14:00:00Z");
    assert_eq!(prog_rolling.status, SessionCountStatus::Unavailable);
    assert_eq!(prog_rolling.count, None);

    let old_snap = snapshot_with_events(
        ts("2026-12-10T01:00:00Z"),
        vec![priced_event("2026-12-10T00:30:00Z", "claude", "s1", None)],
        vec!["2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T01:00:00Z")),
    );
    let stale_rolling = local_summary(&old_snap, "2026-12-10T02:00:00Z", "2026-12-10T14:00:00Z");
    assert_eq!(stale_rolling.status, SessionCountStatus::Unavailable);
    assert_eq!(stale_rolling.count, None);
}

#[test]
fn watermarked_live_day_union_preserves_morning_sessions_and_pre_v09_upgrade_is_safe() {
    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("aggregates-local.sqlite3");
    let mut cache = UsageAggregationCache::open(&db_path, "local").unwrap();
    let fp = "fp-v09";
    let gen = cache.begin_source_attempt(fp).unwrap();

    let day = "2026-12-10";
    let day_start = ts("2026-12-10T00:00:00Z").timestamp() as f64;
    let day_end = ts("2026-12-11T00:00:00Z").timestamp() as f64;
    let wm = ts("2026-12-10T10:00:00Z").timestamp();

    // First full-day live save (replace_from <= start) establishes v0.9 baseline with morning session.
    let morning = vec![DailySessionEntry {
        day: day.into(),
        machine: "local".into(),
        agent: "claude".into(),
        session_id: "morning-1".into(),
        directory: Some("/repo/a".into()),
    }];
    cache
        .save_live_day_with_sessions(
            day,
            day_start,
            day_end,
            day_start,
            wm,
            &[],
            &[],
            &morning,
            &[],
            fp,
            gen,
        )
        .unwrap();
    assert!(cache.has_live_day_session_watermark(day));

    // Second watermarked tail save (replace_from > start) unions afternoon session without deleting morning.
    let afternoon = vec![DailySessionEntry {
        day: day.into(),
        machine: "local".into(),
        agent: "codex".into(),
        session_id: "afternoon-1".into(),
        directory: Some("/repo/b".into()),
    }];
    let wm2 = ts("2026-12-10T15:00:00Z").timestamp();
    cache
        .save_live_day_with_sessions(
            day,
            day_start,
            day_end,
            wm as f64,
            wm2,
            &[],
            &[],
            &afternoon,
            &[],
            fp,
            gen,
        )
        .unwrap();

    // Also merge yesterday so cache_metadata exists and load() returns Some.
    let y_start = ts("2026-12-09T00:00:00Z").timestamp() as f64;
    let y_end = day_start;
    cache
        .merge_day_with_sessions("2026-12-09", y_start, y_end, &[], &[], &[], &[], fp, gen)
        .unwrap();

    let loaded = cache
        .load(ts("2026-12-10T16:00:00Z").timestamp() as f64, 30, Some(fp))
        .unwrap()
        .unwrap();
    let ids: BTreeSet<&str> = loaded
        .session_meta
        .daily_sessions
        .iter()
        .map(|e| e.session_id.as_str())
        .collect();
    assert!(ids.contains("morning-1"));
    assert!(ids.contains("afternoon-1"));
    assert!(loaded
        .session_meta
        .session_covered_days
        .contains(&day.to_owned()));

    // Pre-v0.9 legacy cache: only legacy `save_live_day` (live_day_watermarks without live_day_session_watermarks).
    let legacy_db = dir.path().join("legacy-local.sqlite3");
    let mut legacy_cache = UsageAggregationCache::open(&legacy_db, "local").unwrap();
    let lgen = legacy_cache.begin_source_attempt(fp).unwrap();
    legacy_cache
        .merge_day("2026-12-09", y_start, y_end, &[], &[], fp, lgen)
        .unwrap();
    legacy_cache
        .save_live_day(day, day_start, day_end, day_start, wm, &[], &[], fp, lgen)
        .unwrap();
    assert!(!legacy_cache.has_live_day_session_watermark(day));
    let legacy_loaded = legacy_cache
        .load(ts("2026-12-10T16:00:00Z").timestamp() as f64, 30, Some(fp))
        .unwrap()
        .unwrap();
    assert!(!legacy_loaded
        .session_meta
        .session_covered_days
        .contains(&day.to_owned()));

    let mut legacy_snap =
        snapshot_with_events(ts("2026-12-10T16:00:00Z"), vec![], vec![], None, None);
    legacy_snap.live_day_watermark = Some(ts("2026-12-10T10:00:00Z"));
    legacy_snap.session_meta = legacy_loaded.session_meta;
    let legacy_summary =
        local_summary(&legacy_snap, "2026-12-10T00:00:00Z", "2026-12-11T00:00:00Z");
    assert_eq!(legacy_summary.status, SessionCountStatus::Unavailable);
}

#[test]
fn cache_invalidation_clears_session_tables_on_fingerprint_mismatch_and_retention_expiry() {
    let dir = TempDir::new().unwrap();
    let db_path = dir.path().join("inv-local.sqlite3");
    let mut cache = UsageAggregationCache::open(&db_path, "local").unwrap();
    let fp1 = "fp-1";
    let gen1 = cache.begin_source_attempt(fp1).unwrap();

    let y_start = ts("2026-12-09T00:00:00Z").timestamp() as f64;
    let y_end = ts("2026-12-10T00:00:00Z").timestamp() as f64;
    let t_end = ts("2026-12-11T00:00:00Z").timestamp() as f64;
    let entries = vec![DailySessionEntry {
        day: "2026-12-09".into(),
        machine: "local".into(),
        agent: "claude".into(),
        session_id: "s-hist".into(),
        directory: None,
    }];
    let gaps = vec![DailySessionGap {
        day: "2026-12-09".into(),
        machine: "local".into(),
        directory: None,
    }];
    cache
        .merge_day_with_sessions(
            "2026-12-09",
            y_start,
            y_end,
            &[],
            &[],
            &entries,
            &gaps,
            fp1,
            gen1,
        )
        .unwrap();
    cache
        .save_live_day_with_sessions(
            "2026-12-10",
            y_end,
            t_end,
            y_end,
            y_end as i64,
            &[],
            &[],
            &[],
            &[],
            fp1,
            gen1,
        )
        .unwrap();
    assert!(cache.has_live_day_session_watermark("2026-12-10"));

    // 1. Fingerprint mismatch clears all 4 local session tables.
    let fp2 = "fp-2";
    let gen2 = cache.begin_source_attempt(fp2).unwrap();
    assert!(!cache.has_live_day_session_watermark("2026-12-10"));
    cache
        .merge_day_with_sessions(
            "2026-12-08",
            y_start - 86_400.0,
            y_start,
            &[],
            &[],
            &[],
            &[],
            fp2,
            gen2,
        )
        .unwrap();
    let after_fp = cache
        .load(Utc::now().timestamp() as f64, 30, Some(fp2))
        .unwrap()
        .unwrap();
    assert!(after_fp.session_meta.daily_sessions.is_empty());
    assert!(after_fp.session_meta.daily_session_gaps.is_empty());
    assert_eq!(
        after_fp.session_meta.session_covered_days,
        vec!["2026-12-08"]
    );

    // 2. Retention expiration clears all 4 local session tables.
    cache
        .save_live_day_with_sessions(
            "2026-12-10",
            y_end,
            t_end,
            y_end,
            y_end as i64,
            &[],
            &[],
            &[DailySessionEntry {
                day: "2026-12-10".into(),
                machine: "local".into(),
                agent: "claude".into(),
                session_id: "s-live".into(),
                directory: None,
            }],
            &[DailySessionGap {
                day: "2026-12-10".into(),
                machine: "local".into(),
                directory: None,
            }],
            fp2,
            gen2,
        )
        .unwrap();
    assert!(cache.has_live_day_session_watermark("2026-12-10"));
    let far_future = Utc::now().timestamp() as f64 + 100.0 * 86_400.0;
    assert!(cache.load(far_future, 30, Some(fp2)).unwrap().is_none());
    assert!(!cache.has_live_day_session_watermark("2026-12-10"));
}

#[test]
fn cost_snapshot_applying_preserves_session_meta_verbatim() {
    let snap = snapshot_with_events(
        ts("2026-12-10T14:00:00Z"),
        vec![priced_event("2026-12-10T12:00:00Z", "claude", "s1", None)],
        vec!["2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T14:00:00Z")),
    );
    let mut new_state = base_state();
    new_state.reset_cycle = ResetCycle::Hourly;
    let applied = snap.applying(&new_state, ts("2026-12-10T14:05:00Z"), chrono_tz::UTC);
    assert_eq!(applied.session_meta, snap.session_meta);
}

#[test]
fn empty_session_id_is_never_counted_and_downgrades_to_partial_or_unavailable() {
    let only_missing = snapshot_with_events(
        ts("2026-12-10T14:00:00Z"),
        vec![priced_event("2026-12-10T10:00:00Z", "claude", "   ", None)],
        vec!["2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T14:00:00Z")),
    );
    assert!(only_missing.session_meta.daily_sessions.is_empty());
    assert_eq!(only_missing.session_meta.daily_session_gaps.len(), 1);
    let sum_missing = local_summary(
        &only_missing,
        "2026-12-10T00:00:00Z",
        "2026-12-11T00:00:00Z",
    );
    assert_eq!(sum_missing.count, None);
    assert_eq!(sum_missing.status, SessionCountStatus::Unavailable);

    let mixed = snapshot_with_events(
        ts("2026-12-10T14:00:00Z"),
        vec![
            priced_event("2026-12-10T10:00:00Z", "claude", "", None),
            priced_event("2026-12-10T10:05:00Z", "claude", "valid-1", None),
        ],
        vec!["2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T14:00:00Z")),
    );
    let sum_mixed = local_summary(&mixed, "2026-12-10T00:00:00Z", "2026-12-11T00:00:00Z");
    assert_eq!(sum_mixed.count, Some(1));
    assert_eq!(sum_mixed.status, SessionCountStatus::Partial);
}

#[test]
fn machine_and_directory_filters_scope_sessions_accurately() {
    let snap = snapshot_with_events(
        ts("2026-12-10T14:00:00Z"),
        vec![
            priced_event("2026-12-10T09:00:00Z", "claude", "s-a", Some("/repo/a")),
            priced_event("2026-12-10T10:00:00Z", "claude", "s-b", Some("/repo/b")),
            priced_event("2026-12-10T11:00:00Z", "claude", "", Some("/repo/b")),
        ],
        vec!["2026-12-10"],
        Some(ts("2026-12-10T00:00:00Z")),
        Some(ts("2026-12-10T14:00:00Z")),
    );

    // Directory filter targeting /repo/a excludes /repo/b and its missing-ID gap -> Exact(1).
    let mut dir_a = DirectoryFilter::default();
    dir_a
        .by_machine
        .insert("local".into(), BTreeSet::from(["/repo/a".to_owned()]));
    let sum_a = compute_session_summary(
        &snap,
        &["local".into()],
        ts("2026-12-10T00:00:00Z"),
        ts("2026-12-11T00:00:00Z"),
        &dir_a,
        chrono_tz::UTC,
    );
    assert_eq!(sum_a.count, Some(1));
    assert_eq!(sum_a.status, SessionCountStatus::Exact);

    // SSH-only machine filter -> Unavailable.
    let ssh_only = compute_session_summary(
        &snap,
        &["ssh-box".into()],
        ts("2026-12-10T00:00:00Z"),
        ts("2026-12-11T00:00:00Z"),
        &DirectoryFilter::default(),
        chrono_tz::UTC,
    );
    assert_eq!(ssh_only.count, None);
    assert_eq!(ssh_only.status, SessionCountStatus::Unavailable);

    // Mixed local + SSH -> Partial.
    let mixed = compute_session_summary(
        &snap,
        &["local".into(), "ssh-box".into()],
        ts("2026-12-10T00:00:00Z"),
        ts("2026-12-11T00:00:00Z"),
        &DirectoryFilter::default(),
        chrono_tz::UTC,
    );
    assert_eq!(mixed.count, Some(2));
    assert_eq!(mixed.status, SessionCountStatus::Partial);
}

struct StaticFetcher {
    snapshots: BTreeMap<String, Result<CostSnapshot, SanitizedCollectionError>>,
}

impl MachineSnapshotFetcher for StaticFetcher {
    fn fetch<'a>(
        &'a self,
        descriptor: &'a MachineDescriptor,
        _desired_from: Option<NaiveDate>,
        _now: DateTime<Utc>,
    ) -> FetchFuture<'a> {
        let res = self
            .snapshots
            .get(&descriptor.id)
            .cloned()
            .unwrap_or_else(|| {
                Err(SanitizedCollectionError {
                    code: "transport_failed".into(),
                    message: "missing".into(),
                    detail: None,
                    remediation: None,
                })
            });
        Box::pin(async move { res })
    }
}

#[tokio::test]
async fn router_metrics_session_count_is_granularity_invariant() {
    let dir = TempDir::new().unwrap();
    let paths = AppPaths::from_env(
        &HashMap::from([("HOME".into(), dir.path().to_string_lossy().into_owned())]),
        dir.path(),
    );
    let now = Utc::now();
    let today = now.with_timezone(&chrono_tz::UTC).date_naive();
    let today_str = today.format("%Y-%m-%d").to_string();
    let midnight = local_midnight_utc(today, chrono_tz::UTC);
    let t1 = midnight + chrono::Duration::minutes(5);
    let t2 = midnight + chrono::Duration::minutes(10);

    let mut snap = snapshot_with_events(
        now,
        vec![
            priced_event(&t1.to_rfc3339(), "claude", "sess-1", Some("/repo/a")),
            priced_event(&t2.to_rfc3339(), "claude", "sess-2", Some("/repo/a")),
        ],
        vec![today_str.as_str()],
        Some(midnight),
        Some(now),
    );
    snap.dashboard_metrics = vec![MetricRecord {
        date: today_str.clone(),
        agent: "claude".into(),
        model: "claude-sonnet-4".into(),
        cost_usd: Decimal::new(10, 2),
        input_tokens: 200,
        output_tokens: 100,
        cache_creation_tokens: 0,
        cache_read_tokens: 0,
        total_tokens: 300,
        machine: "local".into(),
        directory: Some("/repo/a".into()),
        effort: None,
    }];
    snap.dashboard_sessions = vec![SessionMetricRecord {
        timestamp: midnight,
        agent: "claude".into(),
        model: "claude-sonnet-4".into(),
        cost_usd: Decimal::new(10, 2),
        input_tokens: 200,
        output_tokens: 100,
        cache_creation_tokens: 0,
        cache_read_tokens: 0,
        total_tokens: 300,
        data_quality: UsageDataQuality::Timestamped,
        machine: "local".into(),
        directory: Some("/repo/a".into()),
        effort: None,
    }];

    let store = MachineSnapshotStore::new();
    let registry = registry_of(vec![machine_desc("local", MachineKind::Local)]);
    store.reconcile_registry(&registry, 1, 30).await;
    let fetcher = Arc::new(StaticFetcher {
        snapshots: BTreeMap::from([("local".into(), Ok(snap))]),
    });
    let collector = Arc::new(MachineCollector::new(store, fetcher, 30));
    collector.refresh_all(None, now).await;

    let config = AppConfiguration {
        ccusage_path: None,
        default_reset_term: "daily".into(),
        dashboard_port: 17333,
        dashboard_autostart: false,
        poll_interval_seconds: 30,
        cache_retention_days: 365,
        remote_retry_count: 3,
        remote_retry_delay_seconds: 2,
        remote_timeout_seconds: 15,
        chart_colors: ChartColors::default(),
    };
    let router =
        MachineDashboardRouter::new(paths, config, base_state(), collector, None, chrono_tz::UTC);

    for gran in ["15min", "hourly", "6hour", "daily"] {
        let resp = router
            .route(RouterRequest {
                method: "GET".into(),
                path: "/api/metrics".into(),
                query: format!("range=today&granularity={gran}"),
                headers: HashMap::new(),
                body: vec![],
                is_trusted_ipc: true,
                expected_port: None,
            })
            .await;
        assert_eq!(resp.status, 200);
        let body: Value = serde_json::from_slice(&resp.body).unwrap();
        assert_eq!(body["sessionCount"], 2);
        assert_eq!(body["sessionCountStatus"], "exact");
    }

    // Direct DashboardQueryService::metrics also returns Exact(2).
    let merged = router
        .collector
        .merged_snapshot(
            &base_state(),
            "local",
            DashboardDataDisposition::Current,
            now,
            chrono_tz::UTC,
        )
        .await;
    let direct = DashboardQueryService::metrics(
        &merged.snapshot,
        midnight,
        local_midnight_utc(today.succ_opt().unwrap(), chrono_tz::UTC),
        false,
        &DirectoryFilter::default(),
        chrono_tz::UTC,
    );
    assert_eq!(direct.session_count, Some(2));
    assert_eq!(direct.session_count_status, SessionCountStatus::Exact);
}

struct SequenceFetcher {
    outcomes:
        tokio::sync::Mutex<BTreeMap<String, Vec<Result<CostSnapshot, SanitizedCollectionError>>>>,
    calls: AtomicUsize,
    gate: Option<Arc<Notify>>,
    started: Option<Arc<Notify>>,
}

impl MachineSnapshotFetcher for SequenceFetcher {
    fn fetch<'a>(
        &'a self,
        descriptor: &'a MachineDescriptor,
        _desired_from: Option<NaiveDate>,
        _now: DateTime<Utc>,
    ) -> FetchFuture<'a> {
        let id = descriptor.id.clone();
        Box::pin(async move {
            self.calls.fetch_add(1, Ordering::SeqCst);
            if let Some(started) = &self.started {
                started.notify_waiters();
            }
            if let Some(gate) = &self.gate {
                gate.notified().await;
            }
            let mut guard = self.outcomes.lock().await;
            guard
                .get_mut(&id)
                .and_then(|v| {
                    if v.is_empty() {
                        None
                    } else {
                        Some(v.remove(0))
                    }
                })
                .unwrap_or_else(|| {
                    Err(SanitizedCollectionError {
                        code: "transport_failed".into(),
                        message: "failed".into(),
                        detail: None,
                        remediation: None,
                    })
                })
        })
    }
}

fn two_machine_registry() -> MachineRegistry {
    registry_of(vec![
        machine_desc("local", MachineKind::Local),
        machine_desc("ssh-1", MachineKind::Ssh),
    ])
}

#[tokio::test]
async fn refresh_all_with_outcomes_reports_success_cached_total_failure_partial_and_coalescing() {
    let now = ts("2026-12-10T14:00:00Z");
    let ok_snap = snapshot_with_events(now, vec![], vec!["2026-12-10"], None, None);
    let err = || {
        Err(SanitizedCollectionError {
            code: "transport_failed".into(),
            message: "offline".into(),
            detail: None,
            remediation: None,
        })
    };

    let store = MachineSnapshotStore::new();
    store
        .reconcile_registry(&two_machine_registry(), 1, 30)
        .await;
    let fetcher = Arc::new(SequenceFetcher {
        outcomes: tokio::sync::Mutex::new(BTreeMap::from([
            // 1: all succeed; 2: all fail (stale snapshots retained); 3: partial (local ok, ssh-1 fail)
            (
                "local".into(),
                vec![Ok(ok_snap.clone()), err(), Ok(ok_snap.clone())],
            ),
            ("ssh-1".into(), vec![Ok(ok_snap.clone()), err(), err()]),
        ])),
        calls: AtomicUsize::new(0),
        gate: None,
        started: None,
    });
    let collector = MachineCollector::new(store.clone(), fetcher, 30);

    // 1. All succeed
    let out1 = collector.refresh_all_with_outcomes(None, now).await;
    assert_eq!(
        out1,
        RefreshAllOutcome {
            attempted: vec!["local".into(), "ssh-1".into()],
            succeeded: vec!["local".into(), "ssh-1".into()],
            failed: vec![],
        }
    );

    // 2. Cached total failure (stale snapshots remain in store, yet succeeded is empty!)
    let out2 = collector.refresh_all_with_outcomes(None, now).await;
    assert!(out2.succeeded.is_empty());
    assert_eq!(out2.failed, vec!["local".to_owned(), "ssh-1".to_owned()]);
    let statuses = store.statuses().await;
    assert!(statuses.iter().all(|s| s.snapshot_available && s.stale));

    // 3. Partial failure
    let out3 = collector.refresh_all_with_outcomes(None, now).await;
    assert_eq!(out3.succeeded, vec!["local".to_owned()]);
    assert_eq!(out3.failed, vec!["ssh-1".to_owned()]);

    // 4. Coalesced waiter receives leader outcome without triggering duplicate fetch.
    let gate = Arc::new(Notify::new());
    let started = Arc::new(Notify::new());
    let store2 = MachineSnapshotStore::new();
    let single_reg = MachineRegistry {
        schema_version: 1,
        local_session_sources: two_machine_registry().local_session_sources,
        machines: vec![two_machine_registry().machines.remove(0)],
    };
    store2.reconcile_registry(&single_reg, 1, 30).await;
    let coal_fetcher = Arc::new(SequenceFetcher {
        outcomes: tokio::sync::Mutex::new(BTreeMap::from([("local".into(), vec![err()])])),
        calls: AtomicUsize::new(0),
        gate: Some(gate.clone()),
        started: Some(started.clone()),
    });
    let coal_collector = Arc::new(MachineCollector::new(store2, coal_fetcher.clone(), 30));

    let c1 = coal_collector.clone();
    let c2 = coal_collector.clone();
    let t1 = tokio::spawn(async move { c1.refresh_all_with_outcomes(None, now).await });
    started.notified().await;
    let t2 = tokio::spawn(async move { c2.refresh_all_with_outcomes(None, now).await });
    tokio::task::yield_now().await;
    gate.notify_waiters();

    let r1 = t1.await.unwrap();
    let r2 = t2.await.unwrap();
    assert_eq!(r1, r2);
    assert_eq!(r1.failed, vec!["local".to_owned()]);
    assert_eq!(coal_fetcher.calls.load(Ordering::SeqCst), 1);
}
