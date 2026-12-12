use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use chrono::{DateTime, NaiveDate, TimeZone, Utc};
use chrono_tz::Tz;
use rust_decimal::Decimal;
use tempfile::TempDir;

use ai_usage_core::aggregation::collector::{
    FetchFuture, MachineCollector, MachineSnapshotFetcher, MachineSnapshotStore, ResetCacheFuture,
};
use ai_usage_core::paths::AppPaths;
use ai_usage_core::state::StateStore;
use ai_usage_core::types::{
    AppConfiguration, AppState, BudgetSummary, ChartColors, CostSnapshot, LocalSessionSources,
    MachineCollectionState, MachineDescriptor, MachineKind, MachineRegistry,
    MachineRuntimeReconciler, MachineStatus, MetricRecord, PieChartId, ProviderRateLimits,
    RateLimitCreditUnit, RateLimitCredits, RateLimitProvider, RateLimitStatus, RateLimitWindow,
    RateLimitWindowKind, RateLimitsResponse, ResetCycle, SanitizedCollectionError,
    SessionCountStatus,
};

use ai_usage_gauge_app::control_server::start_control_server;
use ai_usage_gauge_app::dashboard_model::{
    allocate_directory_labels, build_directory_breakdown, build_machine_breakdown,
    build_stacked_chart_data, build_subscription_cards, format_sessions_kpi, CostSeriesApiPayload,
    CostSeriesPointDto, DashboardFilterState, Granularity, MachineStatusApiPayload,
    MachinesApiPayload, MetricKind, MetricsApiPayload, RangePreset, StackBy,
    SubdirectoriesApiPayload,
};
use ai_usage_gauge_app::runtime::build_test_runtime;
use ai_usage_gauge_app::settings_model::SettingsToggleRequest;
use ai_usage_gauge_app::state_lock::{
    ensure_safe_state_dir, generate_control_token, write_control_descriptor, ControlDescriptor,
};
use ai_usage_gauge_app::ui::backend::{
    resolve_direct_settings_backend, BackendError, ControlHttpBackend, InProcessBackend,
    OfflineSettingsBackend, UiBackend,
};

fn utc(y: i32, m: u32, d: u32, h: u32, min: u32, s: u32) -> DateTime<Utc> {
    Utc.with_ymd_and_hms(y, m, d, h, min, s).unwrap()
}

fn empty_snapshot(now: DateTime<Utc>) -> CostSnapshot {
    CostSnapshot {
        generated_at: now,
        active_boundary_at: now,
        cost_since_reset_usd: Decimal::ZERO,
        budget: BudgetSummary {
            budget_usd: Some(Decimal::from(50)),
            spent_usd: Decimal::ZERO,
            remaining_usd: Some(Decimal::from(50)),
            overage_usd: Decimal::ZERO,
            usage_percentage: Some(Decimal::ZERO),
            visual_fraction: Some(Decimal::ZERO),
        },
        reset_cycle: ResetCycle::Daily,
        refresh_interval_seconds: 30,
        points: vec![],
        dashboard_metrics: vec![],
        dashboard_sessions: vec![],
        rolling_events: vec![],
        live_day_watermark: None,
        session_meta: Default::default(),
    }
}

struct ConfigurableFetcher {
    delay: Duration,
    fail_local: Arc<AtomicBool>,
    fail_remote: Arc<AtomicBool>,
}

impl MachineSnapshotFetcher for ConfigurableFetcher {
    fn fetch<'a>(
        &'a self,
        descriptor: &'a MachineDescriptor,
        _desired_from: Option<NaiveDate>,
        now: DateTime<Utc>,
    ) -> FetchFuture<'a> {
        let id = descriptor.id.clone();
        let delay = self.delay;
        let fail = if id == "local" {
            self.fail_local.load(Ordering::SeqCst)
        } else {
            self.fail_remote.load(Ordering::SeqCst)
        };
        Box::pin(async move {
            if !delay.is_zero() {
                tokio::time::sleep(delay).await;
            }
            if fail {
                return Err(SanitizedCollectionError {
                    code: "fetch_failed".into(),
                    message: format!("simulated failure for {id}"),
                    detail: None,
                    remediation: None,
                });
            }
            Ok(empty_snapshot(now))
        })
    }

    fn reset_cache<'a>(&'a self, _machine_id: &'a str) -> ResetCacheFuture<'a> {
        Box::pin(async {})
    }
}

fn test_paths(dir: &TempDir) -> AppPaths {
    let mut env = HashMap::new();
    env.insert(
        "AI_USAGE_GAUGE_HOME".into(),
        dir.path().to_string_lossy().to_string(),
    );
    let paths = AppPaths::from_env(&env, dir.path());
    fs::create_dir_all(&paths.config_dir).unwrap();
    fs::set_permissions(&paths.config_dir, fs::Permissions::from_mode(0o700)).unwrap();
    ensure_safe_state_dir(&paths.state_dir).unwrap();
    fs::create_dir_all(&paths.cache_dir).unwrap();
    fs::set_permissions(&paths.cache_dir, fs::Permissions::from_mode(0o700)).unwrap();
    paths
}

fn sample_state() -> AppState {
    AppState {
        budget_usd: Some(Decimal::from(50)),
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

fn sample_config() -> AppConfiguration {
    AppConfiguration {
        ccusage_path: None,
        default_reset_term: "daily".into(),
        dashboard_port: 8787,
        dashboard_autostart: false,
        poll_interval_seconds: 30,
        cache_retention_days: 90,
        remote_retry_count: 1,
        remote_retry_delay_seconds: 1,
        remote_timeout_seconds: 5,
        chart_colors: Default::default(),
    }
}

fn local_machine() -> MachineDescriptor {
    MachineDescriptor {
        id: "local".into(),
        display_name: "Local".into(),
        kind: MachineKind::Local,
        enabled: true,
        ssh: None,
        codex_session_dirs: vec![],
        claude_config_dirs: vec![],
        include_default_codex_dir: true,
        include_default_claude_dir: true,
    }
}

// ---------------------------------------------------------------------------
// 1. dashboard_model Tests
// ---------------------------------------------------------------------------

#[test]
fn stacked_chart_clamps_future_buckets_and_guards_stale_granularity() {
    let tz: Tz = chrono_tz::UTC;
    let now = utc(2026, 12, 11, 10, 30, 0);

    // Sub-daily (Hourly): timeline ends at 24:00 today, future point at 14:00 must be excluded.
    let series = CostSeriesApiPayload {
        range: "today".into(),
        granularity: "hourly".into(),
        timeline_start: Some(utc(2026, 12, 11, 8, 0, 0)),
        timeline_end_exclusive: Some(utc(2026, 12, 12, 0, 0, 0)),
        points: vec![
            CostSeriesPointDto {
                timestamp: utc(2026, 12, 11, 9, 15, 0),
                machine: "local".into(),
                model: "claude-sonnet".into(),
                directory: None,
                effort: None,
                cost_usd: 2.5,
                total_tokens: 1_000,
            },
            CostSeriesPointDto {
                timestamp: utc(2026, 12, 11, 14, 0, 0),
                machine: "local".into(),
                model: "claude-sonnet".into(),
                directory: None,
                effort: None,
                cost_usd: 9.0,
                total_tokens: 9_000,
            },
        ],
        total_usd: 11.5,
    };
    let filter = DashboardFilterState {
        range: RangePreset::Today,
        granularity: Granularity::Hourly,
        ..Default::default()
    };
    let (chart_series, buckets) = build_stacked_chart_data(
        &series,
        &filter,
        &BTreeMap::new(),
        &ChartColors::default(),
        true,
        now,
        tz,
    );
    assert_eq!(chart_series.len(), 1);
    let labels: Vec<&str> = buckets.iter().map(|b| b.label.as_ref()).collect();
    // Only 08:00, 09:00, 10:00 (no 11:00..23:00 future buckets).
    assert_eq!(labels, vec!["08:00", "09:00", "10:00"]);
    assert_eq!(buckets[1].values, vec![2.5]);

    // Daily: timeline ends 3 days in future -> clamped to next local midnight (12/12 00:00).
    let daily_series = CostSeriesApiPayload {
        range: "week".into(),
        granularity: "daily".into(),
        timeline_start: Some(utc(2026, 12, 10, 0, 0, 0)),
        timeline_end_exclusive: Some(utc(2026, 12, 15, 0, 0, 0)),
        points: vec![],
        total_usd: 0.0,
    };
    let daily_filter = DashboardFilterState {
        range: RangePreset::Week,
        granularity: Granularity::Daily,
        ..Default::default()
    };
    let (_, daily_buckets) = build_stacked_chart_data(
        &daily_series,
        &daily_filter,
        &BTreeMap::new(),
        &ChartColors::default(),
        true,
        now,
        tz,
    );
    let daily_labels: Vec<&str> = daily_buckets.iter().map(|b| b.label.as_ref()).collect();
    assert_eq!(daily_labels, vec!["12/10", "12/11"]);

    // Stale granularity guard: requested 15min but response is daily -> ignore timeline bounds.
    let stale_filter = DashboardFilterState {
        granularity: Granularity::Min15,
        ..Default::default()
    };
    let (_, stale_buckets) = build_stacked_chart_data(
        &daily_series,
        &stale_filter,
        &BTreeMap::new(),
        &ChartColors::default(),
        true,
        now,
        tz,
    );
    assert!(
        stale_buckets.is_empty(),
        "stale granularity response must ignore response timeline bounds"
    );
}

#[test]
fn stacked_series_grouping_and_directory_collision_labels() {
    let tz: Tz = chrono_tz::UTC;
    let now = utc(2026, 12, 11, 12, 0, 0);

    let mut catalog = SubdirectoriesApiPayload::default();
    catalog.directories.insert(
        "local".into(),
        vec!["/work/alpha/project".into(), "/work/beta/project".into()],
    );
    catalog
        .directories
        .insert("remote-1".into(), vec!["/srv/project".into()]);
    let labels = allocate_directory_labels(&catalog);
    assert_eq!(
        labels.get(&("local".into(), "/work/alpha/project".into())),
        Some(&"project".to_owned())
    );
    assert_eq!(
        labels.get(&("local".into(), "/work/beta/project".into())),
        Some(&"project-2".to_owned())
    );
    assert_eq!(
        labels.get(&("remote-1".into(), "/srv/project".into())),
        Some(&"project-3".to_owned())
    );

    let series = CostSeriesApiPayload {
        range: "today".into(),
        granularity: "hourly".into(),
        timeline_start: Some(utc(2026, 12, 11, 10, 0, 0)),
        timeline_end_exclusive: Some(utc(2026, 12, 11, 11, 0, 0)),
        points: vec![
            CostSeriesPointDto {
                timestamp: utc(2026, 12, 11, 10, 10, 0),
                machine: "local".into(),
                model: "gpt-5".into(),
                directory: Some("/work/beta/project".into()),
                effort: Some("high".into()),
                cost_usd: 3.0,
                total_tokens: 300,
            },
            CostSeriesPointDto {
                timestamp: utc(2026, 12, 11, 10, 20, 0),
                machine: "remote-1".into(),
                model: "claude-opus".into(),
                directory: None,
                effort: None,
                cost_usd: 5.0,
                total_tokens: 500,
            },
        ],
        total_usd: 8.0,
    };

    // Directory stacking + query builder check
    let mut filter = DashboardFilterState {
        stack_by: StackBy::Directory,
        ..Default::default()
    };
    assert!(filter
        .cost_series_query()
        .contains("directoryBreakdown=true"));
    assert!(!filter.cost_series_query().contains("effortBreakdown=true"));
    let (dir_series, _) = build_stacked_chart_data(
        &series,
        &filter,
        &labels,
        &ChartColors::default(),
        true,
        now,
        tz,
    );
    let dir_names: Vec<&str> = dir_series.iter().map(|s| s.label.as_ref()).collect();
    assert_eq!(dir_names, vec!["No directory", "project-2"]);

    // Effort stacking + query builder check
    filter.stack_by = StackBy::Effort;
    assert!(filter.cost_series_query().contains("effortBreakdown=true"));
    assert!(!filter
        .cost_series_query()
        .contains("directoryBreakdown=true"));
    let (eff_series, _) = build_stacked_chart_data(
        &series,
        &filter,
        &labels,
        &ChartColors::default(),
        true,
        now,
        tz,
    );
    let eff_names: Vec<&str> = eff_series.iter().map(|s| s.label.as_ref()).collect();
    assert_eq!(eff_names, vec!["claude-opus", "gpt-5 (high)"]);

    // Machine stacking with Tokens metric
    filter.stack_by = StackBy::Machine;
    filter.metric = MetricKind::Tokens;
    let (mach_series, mach_buckets) = build_stacked_chart_data(
        &series,
        &filter,
        &labels,
        &ChartColors::default(),
        false,
        now,
        tz,
    );
    let mach_names: Vec<&str> = mach_series.iter().map(|s| s.label.as_ref()).collect();
    assert_eq!(mach_names, vec!["remote-1", "local"]);
    assert_eq!(mach_buckets[0].values, vec![500.0, 300.0]);
}

#[test]
fn sessions_kpi_formatting_covers_exact_partial_and_unavailable() {
    let tz: Tz = chrono_tz::UTC;
    assert_eq!(
        format_sessions_kpi(Some(7), SessionCountStatus::Exact, None, tz),
        ("7".into(), "Distinct sessions".into())
    );
    assert_eq!(
        format_sessions_kpi(
            Some(4),
            SessionCountStatus::Exact,
            Some(utc(2026, 12, 11, 14, 5, 0)),
            tz
        ),
        ("4".into(), "Distinct sessions (as of 14:05)".into())
    );
    assert_eq!(
        format_sessions_kpi(Some(3), SessionCountStatus::Partial, None, tz),
        (
            "3+".into(),
            "Verified sessions only (incomplete scope)".into()
        )
    );
    assert_eq!(
        format_sessions_kpi(None, SessionCountStatus::Unavailable, None, tz),
        ("\u{2014}".into(), "Unavailable for selected scope".into())
    );
}

#[test]
fn subscription_cards_cover_all_five_providers_and_breakdowns() {
    let tz: Tz = chrono_tz::UTC;
    let now = utc(2026, 12, 11, 10, 0, 0);
    let rl = RateLimitsResponse {
        generated_at: now,
        scope: "local".into(),
        providers: vec![
            ProviderRateLimits {
                provider: RateLimitProvider::Claude,
                status: RateLimitStatus::Ok,
                error_code: None,
                message: None,
                plan_type: Some("max".into()),
                fetched_at: Some(now),
                stale: false,
                five_hour: Some(RateLimitWindow {
                    kind: RateLimitWindowKind::FiveHour,
                    window_seconds: 18_000,
                    used_percent: 20.0,
                    remaining_percent: 80.0,
                    resets_at: Some(utc(2026, 12, 11, 12, 0, 0)),
                }),
                weekly: Some(RateLimitWindow {
                    kind: RateLimitWindowKind::Weekly,
                    window_seconds: 604_800,
                    used_percent: 45.0,
                    remaining_percent: 55.0,
                    resets_at: Some(utc(2026, 12, 14, 10, 0, 0)),
                }),
                other_windows: vec![],
                credits: None,
            },
            ProviderRateLimits {
                provider: RateLimitProvider::Kiro,
                status: RateLimitStatus::Ok,
                error_code: None,
                message: None,
                plan_type: None,
                fetched_at: Some(now),
                stale: false,
                five_hour: None,
                weekly: None,
                other_windows: vec![],
                credits: Some(RateLimitCredits {
                    unit: RateLimitCreditUnit::Credits,
                    enabled: true,
                    unlimited: false,
                    used: None,
                    limit: None,
                    balance: Some(420.0),
                    used_percent: None,
                    resets_at: Some(utc(2026, 12, 31, 0, 0, 0)),
                }),
            },
        ],
    };

    let cards = build_subscription_cards(Some(&rl), now, tz);
    assert_eq!(cards.len(), 5);
    let names: Vec<&str> = cards.iter().map(|c| c.display_name).collect();
    assert_eq!(
        names,
        vec!["Claude Code", "Codex", "Gemini", "Muse", "Kiro"]
    );
    assert_eq!(cards[0].primary_value_text, "55%");
    assert!(cards[0].rows[0].reset_subtitle.contains("3d"));
    assert_eq!(cards[4].primary_value_text, "420 cr");

    // Machine & directory breakdown check
    let machines = MachinesApiPayload {
        machines: vec![local_machine()],
    };
    let statuses = MachineStatusApiPayload {
        machines: vec![MachineStatus {
            id: "local".into(),
            display_name: "Local".into(),
            kind: MachineKind::Local,
            enabled: true,
            collection_state: MachineCollectionState::Healthy,
            snapshot_available: true,
            collection_in_progress: false,
            stale: false,
            coverage_start: None,
            snapshot_generated_at: Some(now),
            last_attempt_at: Some(now),
            last_success_at: Some(now),
            consecutive_failure_count: 0,
            unavailable_since: None,
            stale_since: None,
            last_error_at: None,
            last_error: None,
            last_hour_data_gap: None,
            refresh_interval_seconds: 30,
        }],
    };
    let metrics = MetricsApiPayload {
        range: "today".into(),
        total_cost_usd: 10.0,
        total_tokens: 1_000,
        input_tokens: 500,
        output_tokens: 500,
        cache_creation_tokens: 0,
        cache_read_tokens: 0,
        records: vec![MetricRecord {
            date: "2026-12-11".into(),
            agent: "claude".into(),
            model: "claude-sonnet".into(),
            cost_usd: Decimal::from(10),
            input_tokens: 500,
            output_tokens: 500,
            cache_creation_tokens: 0,
            cache_read_tokens: 0,
            total_tokens: 1_000,
            machine: "local".into(),
            directory: Some("/work/app".into()),
            effort: None,
        }],
        session_count: Some(2),
        session_count_status: SessionCountStatus::Exact,
        session_observed_through: None,
    };
    let m_rows = build_machine_breakdown(&machines, &statuses, &metrics);
    assert_eq!(m_rows.len(), 1);
    assert_eq!(m_rows[0].health_label, "Healthy");
    assert_eq!(m_rows[0].share_fraction, 1.0);

    let mut subdirs = SubdirectoriesApiPayload::default();
    subdirs
        .directories
        .insert("local".into(), vec!["/work/app".into()]);
    let dir_labels = allocate_directory_labels(&subdirs);
    let d_rows = build_directory_breakdown(&subdirs, &metrics, &dir_labels);
    assert_eq!(d_rows.len(), 1);
    assert_eq!(d_rows[0].label, "app");
    assert_eq!(d_rows[0].cost_usd, 10.0);
}

// ---------------------------------------------------------------------------
// 2. ui/backend Tests (multi_thread runtime to avoid blocking probe deadlock)
// ---------------------------------------------------------------------------

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn direct_settings_discovers_live_resident_and_preserves_overlapping_edits() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let store = StateStore::new(paths.state_file.clone());
    let initial = sample_state();
    store.save(&initial).unwrap();

    let collector = Arc::new(MachineCollector::new(
        MachineSnapshotStore::new(),
        Arc::new(ConfigurableFetcher {
            delay: Duration::ZERO,
            fail_local: Arc::new(AtomicBool::new(false)),
            fail_remote: Arc::new(AtomicBool::new(false)),
        }),
        30,
    ));
    let runtime = build_test_runtime(
        paths.clone(),
        sample_config(),
        initial,
        collector,
        StateStore::new(paths.state_file.clone()),
        None,
        chrono_tz::UTC,
    );

    let token = generate_control_token();
    let server = start_control_server(runtime.clone(), token.clone())
        .await
        .unwrap();
    let pid = std::process::id();
    write_control_descriptor(
        &paths.state_dir,
        &ControlDescriptor {
            pid,
            port: server.port,
            token: token.clone(),
            started_at: Utc::now(),
        },
    )
    .unwrap();
    runtime.activate_resident_ownership(pid, token).await;

    // 1. OfflineSettingsBackend discovers resident under state.lock and forwards toggle.
    let offline = OfflineSettingsBackend::new(paths.clone(), chrono_tz::UTC);
    let snap1 = offline
        .toggle_setting(SettingsToggleRequest {
            kind: "ratioCost".into(),
            key: String::new(),
        })
        .await
        .unwrap();
    assert!(!snap1.ratio_cost);

    // 2. Resident applies a distinct edit (cycle -> weekly).
    let snap2 = runtime
        .apply_settings_toggle(SettingsToggleRequest {
            kind: "cycle".into(),
            key: "weekly".into(),
        })
        .await
        .unwrap();
    assert_eq!(snap2.reset_cycle, "weekly");
    assert!(!snap2.ratio_cost);

    // 3. resolve_direct_settings_backend attaches to live resident and sees both edits.
    let direct = resolve_direct_settings_backend(&paths);
    let loaded = direct.load_settings().await.unwrap();
    assert_eq!(loaded.reset_cycle, "weekly");
    assert!(!loaded.ratio_cost);

    // Both edits survive reload from disk.
    let persisted = store.load(ResetCycle::Daily).unwrap();
    assert!(!persisted.menu_bar_show_cost);
    assert_eq!(persisted.reset_cycle, ResetCycle::Weekly);

    runtime.revoke_and_release_ownership().await;
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn offline_settings_persists_under_lock_and_fails_cleanly_on_unwritable_state() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let store = StateStore::new(paths.state_file.clone());
    let mut initial = sample_state();
    initial.menu_bar_pie_charts = vec![PieChartId::Budget, PieChartId::Claude5h];
    store.save(&initial).unwrap();

    let backend = OfflineSettingsBackend::new(paths.clone(), chrono_tz::UTC);
    let snap = backend
        .toggle_setting(SettingsToggleRequest {
            kind: "cycle".into(),
            key: "monthly".into(),
        })
        .await
        .unwrap();
    assert_eq!(snap.reset_cycle, "monthly");
    assert_eq!(
        store.load(ResetCycle::Daily).unwrap().reset_cycle,
        ResetCycle::Monthly
    );

    // Make state_file a directory? No, make state_file unwritable by replacing with a directory
    // or removing write permissions on state_dir -> wait: StateFileLock needs state_dir 0700.
    // Creating a directory at state_file causes StateStore::save atomic rename to fail cleanly!
    std::fs::remove_file(&paths.state_file).unwrap();
    std::fs::create_dir(&paths.state_file).unwrap();
    let _ = std::fs::set_permissions(&paths.state_file, std::fs::Permissions::from_mode(0o500));

    let err = backend
        .toggle_setting(SettingsToggleRequest {
            kind: "ratioCost".into(),
            key: String::new(),
        })
        .await
        .unwrap_err();
    assert!(
        matches!(err, BackendError::PersistFailed(_)),
        "expected PersistFailed, got {err:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn resident_shutdown_transitions_direct_control_backend_to_offline() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let store = StateStore::new(paths.state_file.clone());
    let initial = sample_state();
    store.save(&initial).unwrap();

    let collector = Arc::new(MachineCollector::new(
        MachineSnapshotStore::new(),
        Arc::new(ConfigurableFetcher {
            delay: Duration::ZERO,
            fail_local: Arc::new(AtomicBool::new(false)),
            fail_remote: Arc::new(AtomicBool::new(false)),
        }),
        30,
    ));
    let runtime = build_test_runtime(
        paths.clone(),
        sample_config(),
        initial,
        collector,
        StateStore::new(paths.state_file.clone()),
        None,
        chrono_tz::UTC,
    );
    let token = generate_control_token();
    let server = start_control_server(runtime.clone(), token.clone())
        .await
        .unwrap();
    let pid = std::process::id();
    write_control_descriptor(
        &paths.state_dir,
        &ControlDescriptor {
            pid,
            port: server.port,
            token: token.clone(),
            started_at: Utc::now(),
        },
    )
    .unwrap();
    runtime
        .activate_resident_ownership(pid, token.clone())
        .await;

    let tray_backend = ControlHttpBackend::new(server.port, token.clone());
    let direct_backend =
        ControlHttpBackend::new_direct(server.port, token, paths.clone(), chrono_tz::UTC);

    // Revoke resident ownership (removes control.json, sets active = false) while server still answers 503.
    runtime.revoke_and_release_ownership().await;

    // Tray-spawned backend reports ResidentShuttingDown without falling back.
    let tray_err = tray_backend
        .toggle_setting(SettingsToggleRequest {
            kind: "ratioCost".into(),
            key: String::new(),
        })
        .await
        .unwrap_err();
    assert_eq!(tray_err, BackendError::ResidentShuttingDown);

    // Direct backend receives 503 resident_shutting_down, transitions to OfflineSettingsBackend,
    // reloads disk truth under state.lock, and persists cleanly.
    let updated = direct_backend
        .toggle_setting(SettingsToggleRequest {
            kind: "cycle".into(),
            key: "hourly".into(),
        })
        .await
        .unwrap();
    assert!(direct_backend.is_offline_fallback_active());
    assert_eq!(updated.reset_cycle, "hourly");
    assert_eq!(
        store.load(ResetCycle::Daily).unwrap().reset_cycle,
        ResetCycle::Hourly
    );

    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn committed_refresh_returns_200_207_and_503_accurately() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let store = StateStore::new(paths.state_file.clone());
    let initial = sample_state();
    store.save(&initial).unwrap();

    let fail_local = Arc::new(AtomicBool::new(false));
    let fail_remote = Arc::new(AtomicBool::new(false));
    let collector = Arc::new(MachineCollector::new(
        MachineSnapshotStore::new(),
        Arc::new(ConfigurableFetcher {
            delay: Duration::from_millis(40),
            fail_local: fail_local.clone(),
            fail_remote: fail_remote.clone(),
        }),
        30,
    ));

    let reg = MachineRegistry {
        schema_version: 1,
        local_session_sources: LocalSessionSources {
            codex_session_dirs: vec![],
            claude_config_dirs: vec![],
            include_default_codex_dir: true,
            include_default_claude_dir: true,
        },
        machines: vec![
            local_machine(),
            MachineDescriptor {
                id: "remote-a".into(),
                display_name: "Remote A".into(),
                kind: MachineKind::Ssh,
                enabled: true,
                ssh: None,
                codex_session_dirs: vec![],
                claude_config_dirs: vec![],
                include_default_codex_dir: false,
                include_default_claude_dir: false,
            },
        ],
    };
    let _ = collector.reconcile_registry(&reg, 1).await;

    let runtime = build_test_runtime(
        paths.clone(),
        sample_config(),
        initial,
        collector,
        store,
        None,
        chrono_tz::UTC,
    );
    let token = generate_control_token();
    let server = start_control_server(runtime.clone(), token.clone())
        .await
        .unwrap();

    let http_backend = ControlHttpBackend::new(server.port, token);
    let in_proc_backend = InProcessBackend::new(runtime.clone());

    // 1. All succeed -> 200 ok (after delayed commit).
    let (status_ok, resp_ok) = http_backend.refresh_committed().await.unwrap();
    assert_eq!(status_ok, 200);
    assert_eq!(resp_ok.status, "ok");
    assert!(resp_ok.failed.is_empty());

    // 2. Partial failure (remote fails, local succeeds) -> 207 partial.
    fail_remote.store(true, Ordering::SeqCst);
    let (status_partial, resp_partial) = http_backend.refresh_committed().await.unwrap();
    assert_eq!(status_partial, 207);
    assert_eq!(resp_partial.status, "partial");
    assert_eq!(resp_partial.failed, vec!["remote-a".to_owned()]);

    // 3. Total failure (both fail even though prior snapshots exist in store) -> 503 failed.
    fail_local.store(true, Ordering::SeqCst);
    let (status_fail_http, resp_fail_http) = http_backend.refresh_committed().await.unwrap();
    assert_eq!(status_fail_http, 503);
    assert_eq!(resp_fail_http.status, "failed");
    assert!(resp_fail_http.succeeded.is_empty());

    let (status_fail_inproc, resp_fail_inproc) = in_proc_backend.refresh_committed().await.unwrap();
    assert_eq!(status_fail_inproc, 503);
    assert_eq!(resp_fail_inproc.status, "failed");

    server.stop().await;
}
