use std::collections::HashMap;
use std::fs;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::os::unix::fs::{symlink, PermissionsExt};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use chrono::{DateTime, NaiveDate, Utc};
use rust_decimal::Decimal;
use serde_json::{json, Value};
use tempfile::TempDir;
use tokio::sync::oneshot;

use ai_usage_core::aggregation::collector::{
    FetchFuture, MachineCollector, MachineSnapshotFetcher, MachineSnapshotStore,
};
use ai_usage_core::paths::AppPaths;
use ai_usage_core::state::StateStore;
use ai_usage_core::types::{
    AppConfiguration, AppState, BudgetSummary, CostSnapshot, LocalSessionSources,
    MachineDescriptor, MachineKind, MachineRegistry, MachineRuntimeReconciler, PieChartId,
    ResetCycle, SanitizedCollectionError,
};

use ai_usage_gauge_app::control_protocol::{
    probe_control_health, ControlRefreshResponse, CONTROL_TOKEN_HEADER, MAX_CONTROL_BODY_BYTES,
};
use ai_usage_gauge_app::control_server::start_control_server;
use ai_usage_gauge_app::runtime::{build_test_runtime, try_acquire_resident_ownership, AppRuntime};
use ai_usage_gauge_app::settings_model::{SettingsSnapshot, SettingsToggleRequest};
use ai_usage_gauge_app::state_lock::{
    generate_control_token, read_control_descriptor, remove_control_descriptor_if_pid,
    write_control_descriptor, ControlDescriptor, StateFileLock, CONTROL_DESCRIPTOR_FILENAME,
};

fn test_paths(dir: &TempDir) -> AppPaths {
    let mut env = HashMap::new();
    env.insert(
        "AI_USAGE_GAUGE_HOME".into(),
        dir.path().to_string_lossy().to_string(),
    );
    let paths = AppPaths::from_env(&env, dir.path());
    fs::create_dir_all(&paths.config_dir).unwrap();
    fs::set_permissions(&paths.config_dir, fs::Permissions::from_mode(0o700)).unwrap();
    fs::create_dir_all(&paths.state_dir).unwrap();
    fs::set_permissions(&paths.state_dir, fs::Permissions::from_mode(0o700)).unwrap();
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

fn sample_snapshot(now: DateTime<Utc>, cost: i64) -> CostSnapshot {
    CostSnapshot {
        generated_at: now,
        active_boundary_at: now,
        cost_since_reset_usd: Decimal::from(cost),
        budget: BudgetSummary::new(Decimal::from(cost), Some(Decimal::from(50))),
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

fn local_descriptor() -> MachineDescriptor {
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

fn remote_descriptor(id: &str) -> MachineDescriptor {
    MachineDescriptor {
        id: id.into(),
        display_name: id.into(),
        kind: MachineKind::Ssh,
        enabled: true,
        ssh: None,
        codex_session_dirs: vec![],
        claude_config_dirs: vec![],
        include_default_codex_dir: true,
        include_default_claude_dir: true,
    }
}

struct MockFetcher {
    delay: Duration,
    fail_local: AtomicBool,
    fail_remote: AtomicBool,
}

impl MockFetcher {
    fn new(delay: Duration, fail_local: bool, fail_remote: bool) -> Self {
        Self {
            delay,
            fail_local: AtomicBool::new(fail_local),
            fail_remote: AtomicBool::new(fail_remote),
        }
    }
}

impl MachineSnapshotFetcher for MockFetcher {
    fn fetch<'a>(
        &'a self,
        descriptor: &'a MachineDescriptor,
        _desired_from: Option<NaiveDate>,
        now: DateTime<Utc>,
    ) -> FetchFuture<'a> {
        let delay = self.delay;
        let is_local = descriptor.id == "local";
        let should_fail = if is_local {
            self.fail_local.load(Ordering::SeqCst)
        } else {
            self.fail_remote.load(Ordering::SeqCst)
        };
        Box::pin(async move {
            if !delay.is_zero() {
                tokio::time::sleep(delay).await;
            }
            if should_fail {
                Err(SanitizedCollectionError {
                    code: "transport_failed".into(),
                    message: "simulated collection failure".into(),
                    detail: None,
                    remediation: None,
                })
            } else {
                Ok(sample_snapshot(now, if is_local { 12 } else { 7 }))
            }
        })
    }
}

async fn make_runtime_with_machines(
    paths: AppPaths,
    machines: Vec<MachineDescriptor>,
    fetcher: Arc<dyn MachineSnapshotFetcher>,
) -> Arc<AppRuntime> {
    let store = MachineSnapshotStore::new();
    let collector = Arc::new(MachineCollector::new(store, fetcher, 30));
    let registry = MachineRegistry {
        schema_version: 3,
        local_session_sources: LocalSessionSources {
            codex_session_dirs: vec![],
            claude_config_dirs: vec![],
            include_default_codex_dir: true,
            include_default_claude_dir: true,
        },
        machines,
    };
    collector.reconcile_registry(&registry, 1).await.unwrap();
    let state_store = StateStore::new(paths.state_file.clone());
    let state = sample_state();
    state_store.save(&state).unwrap();
    build_test_runtime(
        paths,
        sample_config(),
        state,
        collector,
        state_store,
        None,
        chrono_tz::UTC,
    )
}

fn raw_http_request(
    port: u16,
    method: &str,
    path: &str,
    host: Option<&str>,
    token: Option<&str>,
    body: &[u8],
) -> (u16, String) {
    let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .unwrap();
    let mut req = format!("{method} {path} HTTP/1.1\r\n");
    if let Some(h) = host {
        req.push_str(&format!("Host: {h}\r\n"));
    }
    if let Some(t) = token {
        req.push_str(&format!("{CONTROL_TOKEN_HEADER}: {t}\r\n"));
    }
    req.push_str(&format!(
        "Content-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    ));
    stream.write_all(req.as_bytes()).unwrap();
    if !body.is_empty() {
        let _ = stream.write_all(body);
    }
    let mut resp = Vec::new();
    let _ = stream.read_to_end(&mut resp);
    let text = String::from_utf8_lossy(&resp).to_string();
    let status = text
        .lines()
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .and_then(|code| code.parse::<u16>().ok())
        .unwrap_or(0);
    let body_str = text
        .split_once("\r\n\r\n")
        .map(|(_, b)| b.to_owned())
        .unwrap_or_default();
    (status, body_str)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn control_server_auth_gate_and_routes() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let fetcher = Arc::new(MockFetcher::new(Duration::ZERO, false, false));
    let runtime =
        make_runtime_with_machines(paths.clone(), vec![local_descriptor()], fetcher).await;
    let token = generate_control_token();
    let handle = start_control_server(runtime.clone(), token.clone())
        .await
        .unwrap();
    let port = handle.port;
    let pid = std::process::id();
    write_control_descriptor(
        &paths.state_dir,
        &ControlDescriptor {
            pid,
            port,
            token: token.clone(),
            started_at: Utc::now(),
        },
    )
    .unwrap();
    runtime
        .activate_resident_ownership(pid, token.clone())
        .await;

    let valid_host = format!("127.0.0.1:{port}");

    // Reject OPTIONS -> 405
    let (status, _) = raw_http_request(
        port,
        "OPTIONS",
        "/api/health",
        Some(&valid_host),
        Some(&token),
        b"",
    );
    assert_eq!(status, 405);

    // Reject bad Host -> 403
    let (status, _) = raw_http_request(
        port,
        "GET",
        "/api/health",
        Some("evil.example:80"),
        Some(&token),
        b"",
    );
    assert_eq!(status, 403);

    // Reject missing token -> 403
    let (status, _) = raw_http_request(port, "GET", "/api/health", Some(&valid_host), None, b"");
    assert_eq!(status, 403);

    // Reject wrong token -> 403
    let (status, _) = raw_http_request(
        port,
        "GET",
        "/api/health",
        Some(&valid_host),
        Some("wrong-token"),
        b"",
    );
    assert_eq!(status, 403);

    // Reject oversized body (> 1 MiB) -> 413
    let oversized = vec![b'a'; MAX_CONTROL_BODY_BYTES + 16];
    let (status, _) = raw_http_request(
        port,
        "POST",
        "/control/settings/toggle",
        Some(&valid_host),
        Some(&token),
        &oversized,
    );
    assert_eq!(status, 413);

    // Accept valid token on /api/health
    assert!(probe_control_health(port, &token));
    let (status, _) = raw_http_request(
        port,
        "GET",
        "/api/health",
        Some(&valid_host),
        Some(&token),
        b"",
    );
    assert_eq!(status, 200);

    // Accept valid token on PATCH /api/machines/local
    let patch_body = br#"{"includeDefaultCodexDir":true}"#;
    let (status, _) = raw_http_request(
        port,
        "PATCH",
        "/api/machines/local",
        Some(&valid_host),
        Some(&token),
        patch_body,
    );
    assert_eq!(status, 200);

    // Accept valid token on GET /control/settings and verify launchAtLoginRequiresApproval field
    let (status, body) = raw_http_request(
        port,
        "GET",
        "/control/settings",
        Some(&valid_host),
        Some(&token),
        b"",
    );
    assert_eq!(status, 200);
    let val: Value = serde_json::from_str(&body).unwrap();
    assert!(val.get("launchAtLoginRequiresApproval").is_some());

    // Accept valid token on POST /control/settings/toggle
    let toggle_body = serde_json::to_vec(&SettingsToggleRequest {
        kind: "ratioCost".into(),
        key: String::new(),
    })
    .unwrap();
    let (status, body) = raw_http_request(
        port,
        "POST",
        "/control/settings/toggle",
        Some(&valid_host),
        Some(&token),
        &toggle_body,
    );
    assert_eq!(status, 200);
    let snap: SettingsSnapshot = serde_json::from_str(&body).unwrap();
    assert!(!snap.ratio_cost);

    // Accept valid token on POST /control/refresh
    let (status, body) = raw_http_request(
        port,
        "POST",
        "/control/refresh",
        Some(&valid_host),
        Some(&token),
        b"",
    );
    assert_eq!(status, 200);
    let refresh: ControlRefreshResponse = serde_json::from_str(&body).unwrap();
    assert_eq!(refresh.status, "ok");
    assert_eq!(refresh.succeeded, vec!["local".to_owned()]);
    assert!(refresh.failed.is_empty());

    // Unknown route -> 404
    let (status, _) = raw_http_request(
        port,
        "GET",
        "/control/unknown",
        Some(&valid_host),
        Some(&token),
        b"",
    );
    assert_eq!(status, 404);

    handle.stop().await;
}

#[test]
fn control_descriptor_fail_closed_security_and_pid_cleanup() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let control_path = paths.state_dir.join(CONTROL_DESCRIPTOR_FILENAME);

    // 1. Rejects symlink control.json
    let target = dir.path().join("target.json");
    fs::write(&target, b"{}").unwrap();
    fs::set_permissions(&target, fs::Permissions::from_mode(0o600)).unwrap();
    symlink(&target, &control_path).unwrap();
    assert!(read_control_descriptor(&paths.state_dir).is_err());
    fs::remove_file(&control_path).unwrap();

    // 2. Rejects mode 0644 control.json
    let desc = ControlDescriptor {
        pid: 999_999,
        port: 43210,
        token: generate_control_token(),
        started_at: Utc::now(),
    };
    write_control_descriptor(&paths.state_dir, &desc).unwrap();
    fs::set_permissions(&control_path, fs::Permissions::from_mode(0o644)).unwrap();
    assert!(read_control_descriptor(&paths.state_dir).is_err());

    // Restore 0600 and test dead-PID descriptor is ignored by try_acquire_resident_ownership
    fs::set_permissions(&control_path, fs::Permissions::from_mode(0o600)).unwrap();
    let acquired = try_acquire_resident_ownership(&paths.state_dir).unwrap();
    assert!(acquired.is_some());
    drop(acquired);

    // 3. remove_control_descriptor_if_pid only removes when PID matches
    remove_control_descriptor_if_pid(&paths.state_dir, 123_456).unwrap();
    assert!(control_path.exists());
    remove_control_descriptor_if_pid(&paths.state_dir, 999_999).unwrap();
    assert!(!control_path.exists());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn duplicate_resident_startup_detects_live_owner() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let fetcher = Arc::new(MockFetcher::new(Duration::ZERO, false, false));
    let runtime =
        make_runtime_with_machines(paths.clone(), vec![local_descriptor()], fetcher).await;
    let token = generate_control_token();
    let handle = start_control_server(runtime.clone(), token.clone())
        .await
        .unwrap();
    let desc = ControlDescriptor {
        pid: std::process::id(),
        port: handle.port,
        token: token.clone(),
        started_at: Utc::now(),
    };
    write_control_descriptor(&paths.state_dir, &desc).unwrap();
    runtime
        .activate_resident_ownership(desc.pid, token.clone())
        .await;

    // Second startup attempt must observe live owner and return Ok(None) without overwriting control.json.
    let state_dir = paths.state_dir.clone();
    let second = tokio::task::spawn_blocking(move || try_acquire_resident_ownership(&state_dir))
        .await
        .unwrap()
        .unwrap();
    assert!(second.is_none());
    let still_present = read_control_descriptor(&paths.state_dir).unwrap().unwrap();
    assert_eq!(still_present, desc);

    handle.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn revoke_before_release_shutdown_drains_active_and_rejects_queued() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let fetcher = Arc::new(MockFetcher::new(Duration::ZERO, false, false));
    let runtime =
        make_runtime_with_machines(paths.clone(), vec![local_descriptor()], fetcher).await;
    let token = generate_control_token();
    let pid = std::process::id();
    write_control_descriptor(
        &paths.state_dir,
        &ControlDescriptor {
            pid,
            port: 12345,
            token: token.clone(),
            started_at: Utc::now(),
        },
    )
    .unwrap();
    runtime.activate_resident_ownership(pid, token).await;

    let (entered_tx, entered_rx) = oneshot::channel();
    let (proceed_tx, proceed_rx) = oneshot::channel();

    // Task 1: active in-flight toggle (ratioCost: true -> false)
    let rt1 = runtime.clone();
    let t1 = tokio::spawn(async move {
        rt1.apply_settings_toggle_with_barrier(
            SettingsToggleRequest {
                kind: "ratioCost".into(),
                key: String::new(),
            },
            entered_tx,
            proceed_rx,
        )
        .await
    });

    // Wait until Task 1 holds mutation_gate.
    entered_rx.await.unwrap();

    // Task 2: revoke_and_release_ownership queues behind Task 1 on FIFO mutation_gate.
    let rt2 = runtime.clone();
    let t2 = tokio::spawn(async move {
        rt2.revoke_and_release_ownership().await;
    });
    tokio::time::sleep(Duration::from_millis(25)).await;

    // Task 3: queued mutation arrives behind Task 2.
    let rt3 = runtime.clone();
    let t3 = tokio::spawn(async move {
        rt3.apply_settings_toggle(SettingsToggleRequest {
            kind: "cycle".into(),
            key: "weekly".into(),
        })
        .await
    });
    tokio::time::sleep(Duration::from_millis(25)).await;

    // Release Task 1 so it drains and commits.
    proceed_tx.send(()).unwrap();

    let res1 = t1.await.unwrap();
    t2.await.unwrap();
    let res3 = t3.await.unwrap();

    // Active edit succeeded and committed.
    let snap1 = res1.expect("in-flight mutation must drain and commit");
    assert!(!snap1.ratio_cost);

    // Queued edit was rejected with 503 resident_shutting_down.
    let err3 = res3.expect_err("queued mutation must fail with 503");
    assert_eq!(err3.0, 503);
    assert_eq!(err3.1, "resident_shutting_down");

    // Ownership revoked and control.json removed.
    assert!(!runtime.is_mutation_active().await);
    assert!(read_control_descriptor(&paths.state_dir).unwrap().is_none());

    // Subsequent offline write under state.lock preserves Task 1's committed edit.
    let _offline_lock = StateFileLock::acquire(&paths.state_dir).unwrap();
    let store = StateStore::new(paths.state_file.clone());
    let mut offline_state = store.load(ResetCycle::Daily).unwrap();
    assert!(!offline_state.menu_bar_show_cost);
    assert_eq!(offline_state.reset_cycle, ResetCycle::Daily);
    offline_state.reset_cycle = ResetCycle::Monthly;
    store.save(&offline_state).unwrap();

    let reloaded = store.load(ResetCycle::Daily).unwrap();
    assert!(!reloaded.menu_bar_show_cost);
    assert_eq!(reloaded.reset_cycle, ResetCycle::Monthly);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn persist_before_publish_failure_leaves_memory_untouched() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let fetcher = Arc::new(MockFetcher::new(Duration::ZERO, false, false));
    let runtime =
        make_runtime_with_machines(paths.clone(), vec![local_descriptor()], fetcher).await;
    let token = generate_control_token();
    let handle = start_control_server(runtime.clone(), token.clone())
        .await
        .unwrap();
    let pid = std::process::id();
    write_control_descriptor(
        &paths.state_dir,
        &ControlDescriptor {
            pid,
            port: handle.port,
            token: token.clone(),
            started_at: Utc::now(),
        },
    )
    .unwrap();
    runtime
        .activate_resident_ownership(pid, token.clone())
        .await;

    // Make state.json path unwritable by replacing it with a directory so StateStore::save fails.
    fs::remove_file(&paths.state_file).unwrap();
    fs::create_dir(&paths.state_file).unwrap();

    let valid_host = format!("127.0.0.1:{}", handle.port);
    let body = serde_json::to_vec(&SettingsToggleRequest {
        kind: "cycle".into(),
        key: "weekly".into(),
    })
    .unwrap();
    let (status, resp_body) = raw_http_request(
        handle.port,
        "POST",
        "/control/settings/toggle",
        Some(&valid_host),
        Some(&token),
        &body,
    );
    assert_eq!(status, 503);
    let err_json: Value = serde_json::from_str(&resp_body).unwrap();
    assert_eq!(err_json["error"], json!("state_persist_failed"));

    // Both router.state and fetcher_state must remain untouched (still Daily).
    assert_eq!(
        runtime.router.state.read().await.reset_cycle,
        ResetCycle::Daily
    );
    assert_eq!(
        runtime.fetcher_state.read().await.reset_cycle,
        ResetCycle::Daily
    );

    handle.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn cycle_toggle_synchronizes_router_and_fetcher_state() {
    let dir = TempDir::new().unwrap();
    let paths = test_paths(&dir);
    let fetcher = Arc::new(MockFetcher::new(Duration::ZERO, false, false));
    let runtime =
        make_runtime_with_machines(paths.clone(), vec![local_descriptor()], fetcher).await;
    let token = generate_control_token();
    let handle = start_control_server(runtime.clone(), token.clone())
        .await
        .unwrap();
    let pid = std::process::id();
    write_control_descriptor(
        &paths.state_dir,
        &ControlDescriptor {
            pid,
            port: handle.port,
            token: token.clone(),
            started_at: Utc::now(),
        },
    )
    .unwrap();
    runtime
        .activate_resident_ownership(pid, token.clone())
        .await;

    let valid_host = format!("127.0.0.1:{}", handle.port);
    let body = serde_json::to_vec(&SettingsToggleRequest {
        kind: "cycle".into(),
        key: "weekly".into(),
    })
    .unwrap();
    let (status, resp_body) = raw_http_request(
        handle.port,
        "POST",
        "/control/settings/toggle",
        Some(&valid_host),
        Some(&token),
        &body,
    );
    assert_eq!(status, 200);
    let snap: SettingsSnapshot = serde_json::from_str(&resp_body).unwrap();
    assert_eq!(snap.reset_cycle, "weekly");

    assert_eq!(
        runtime.router.state.read().await.reset_cycle,
        ResetCycle::Weekly
    );
    assert_eq!(
        runtime.fetcher_state.read().await.reset_cycle,
        ResetCycle::Weekly
    );
    let persisted = StateStore::new(paths.state_file)
        .load(ResetCycle::Daily)
        .unwrap();
    assert_eq!(persisted.reset_cycle, ResetCycle::Weekly);

    handle.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn committed_coalesced_refresh_returns_200_503_and_207() {
    // Part 1: Delayed collector waits for commit before returning 200, then total failure with
    // cached stale snapshot still returns 503.
    let dir1 = TempDir::new().unwrap();
    let paths1 = test_paths(&dir1);
    let fetcher1 = Arc::new(MockFetcher::new(Duration::from_millis(120), false, false));
    let runtime1 =
        make_runtime_with_machines(paths1.clone(), vec![local_descriptor()], fetcher1.clone())
            .await;
    let token1 = generate_control_token();
    let handle1 = start_control_server(runtime1.clone(), token1.clone())
        .await
        .unwrap();
    let host1 = format!("127.0.0.1:{}", handle1.port);

    let start = Instant::now();
    let (status, body) = raw_http_request(
        handle1.port,
        "POST",
        "/control/refresh",
        Some(&host1),
        Some(&token1),
        b"",
    );
    assert!(start.elapsed() >= Duration::from_millis(100));
    assert_eq!(status, 200);
    let ok_resp: ControlRefreshResponse = serde_json::from_str(&body).unwrap();
    assert_eq!(ok_resp.status, "ok");
    assert_eq!(ok_resp.succeeded, vec!["local".to_owned()]);
    assert!(ok_resp.failed.is_empty());

    // Now switch local fetcher to fail; prior snapshot remains cached as Stale, yet refresh MUST return 503.
    fetcher1.fail_local.store(true, Ordering::SeqCst);
    let (status, body) = raw_http_request(
        handle1.port,
        "POST",
        "/control/refresh",
        Some(&host1),
        Some(&token1),
        b"",
    );
    assert_eq!(status, 503);
    let fail_resp: ControlRefreshResponse = serde_json::from_str(&body).unwrap();
    assert_eq!(fail_resp.status, "failed");
    assert!(fail_resp.succeeded.is_empty());
    assert_eq!(fail_resp.failed, vec!["local".to_owned()]);
    // Verify stale snapshot is indeed retained in the store.
    let statuses = runtime1.collector.store.statuses().await;
    assert!(statuses[0].snapshot_available);
    assert!(statuses[0].stale);
    handle1.stop().await;

    // Part 2: Partial multi-machine failure returns 207 with exact succeeded and failed arrays.
    let dir2 = TempDir::new().unwrap();
    let paths2 = test_paths(&dir2);
    let fetcher2 = Arc::new(MockFetcher::new(Duration::ZERO, false, true));
    let runtime2 = make_runtime_with_machines(
        paths2,
        vec![local_descriptor(), remote_descriptor("remote-a")],
        fetcher2,
    )
    .await;
    let token2 = generate_control_token();
    let handle2 = start_control_server(runtime2, token2.clone())
        .await
        .unwrap();
    let host2 = format!("127.0.0.1:{}", handle2.port);

    let (status, body) = raw_http_request(
        handle2.port,
        "POST",
        "/control/refresh",
        Some(&host2),
        Some(&token2),
        b"",
    );
    assert_eq!(status, 207);
    let partial_resp: ControlRefreshResponse = serde_json::from_str(&body).unwrap();
    assert_eq!(partial_resp.status, "partial");
    assert_eq!(partial_resp.succeeded, vec!["local".to_owned()]);
    assert_eq!(partial_resp.failed, vec!["remote-a".to_owned()]);
    handle2.stop().await;
}
