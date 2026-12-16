use ai_usage_core::rate_limits::store::RateLimitObservationFileStore;
use ai_usage_core::rate_limits::transport::RedactedSecret;
use ai_usage_core::types::RateLimitObservation;
use std::collections::BTreeMap;

#[test]
fn independent_stores_preserve_concurrent_upserts() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("rate-limits.json");
    let observation = RateLimitObservation {
        plan_type: None,
        observed_at: chrono::Utc::now(),
        windows: vec![],
        credits: None,
    };
    std::thread::scope(|scope| {
        for key in ["claude", "kiro"] {
            let path = &path;
            let observation = &observation;
            scope.spawn(move || {
                let store = RateLimitObservationFileStore::new(path);
                for _ in 0..30 {
                    store.upsert(key, observation).unwrap();
                }
            });
        }
    });
    let values = RateLimitObservationFileStore::new(&path).load().unwrap();
    assert_eq!(values.len(), 2);
    assert_eq!(values.get("claude"), Some(&observation));
    assert_eq!(values.get("kiro"), Some(&observation));
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(path).unwrap().permissions().mode() & 0o777,
            0o600
        );
    }
}

#[test]
fn secret_formats_are_redacted() {
    let secret = RedactedSecret::new("test-secret".into());
    assert_eq!(format!("{secret}"), "[REDACTED]");
    assert_eq!(format!("{secret:?}"), "[REDACTED]");
}

#[test]
fn observation_store_round_trips() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("state").join("rate-limits.json");
    let store = RateLimitObservationFileStore::new(&path);
    let observation = RateLimitObservation {
        plan_type: Some("test".into()),
        observed_at: chrono::Utc::now(),
        windows: vec![],
        credits: None,
    };
    let values = ["claude", "codex", "gemini"]
        .into_iter()
        .map(|name| (name.to_string(), observation.clone()))
        .collect::<BTreeMap<_, _>>();
    store.save(&values).unwrap();
    assert_eq!(store.load().unwrap(), values);
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(path).unwrap().permissions().mode() & 0o777,
            0o600
        );
    }
}

macro_rules! async_fixtures { ($($item:item)*) => { $($item)* }; }

#[rustfmt::skip]
async_fixtures! {
#[test]
fn null_window_fields_preserve_valid_siblings_and_reject_invalid_values() {
    use ai_usage_core::rate_limits::{claude, codex};
    let now = chrono::Utc::now();
    let result = claude::parse(&serde_json::json!({"five_hour":{"utilization":null},"seven_day":{"utilization":53.0},"extra_usage":{"is_enabled":true}}), None, now).unwrap();
    assert_eq!(result.windows.len(), 1);
    assert_eq!(result.windows[0].remaining_percent, 47.0);
    assert!(result.credits.unwrap().enabled);
    for input in [serde_json::json!({"five_hour":{"utilization":null}}), serde_json::json!({"five_hour":{}})] {
        assert!(claude::parse(&input, None, now).unwrap().windows.is_empty());
    }
    for value in [serde_json::json!(-5), serde_json::json!("bad")] {
        assert_eq!(claude::parse(&serde_json::json!({"five_hour":{"utilization":value}}), None, now).unwrap_err(), RateLimitErrorCode::InvalidResponse);
    }
    assert_eq!(claude::parse(&serde_json::json!({"five_hour":"bad"}), None, now).unwrap_err(), RateLimitErrorCode::InvalidResponse);
    for primary in [serde_json::json!({"used_percent":10,"limit_window_seconds":null}), serde_json::json!({"used_percent":null,"limit_window_seconds":18000}), serde_json::json!({"used_percent":10}), serde_json::json!({"limit_window_seconds":18000})] {
        let input = serde_json::json!({"rate_limit":{"primary_window":primary,"secondary_window":{"used_percent":20,"limit_window_seconds":604800}}});
        let result = codex::parse_live(&input, now).unwrap();
        assert_eq!(result.windows.len(), 1);
        assert_eq!(result.windows[0].window_seconds, 604800);
    }
    for primary in [serde_json::json!("bad"), serde_json::json!({"used_percent":"bad","limit_window_seconds":18000}), serde_json::json!({"used_percent":-1,"limit_window_seconds":18000}), serde_json::json!({"used_percent":10,"limit_window_seconds":0}), serde_json::json!({"used_percent":10,"limit_window_seconds":-1}), serde_json::json!({"used_percent":10,"limit_window_seconds":"bad"})] {
        assert_eq!(codex::parse_live(&serde_json::json!({"rate_limit":{"primary_window":primary}}), now).unwrap_err(), RateLimitErrorCode::InvalidResponse);
    }
}
use ai_usage_core::rate_limits::{
    claude::ClaudeFetcher,
    codex::CodexFetcher,
    formatting, gemini,
    service::{RateLimitFetcher, RateLimitUsageService},
    transport::RateLimitHttpTransport,
};
use ai_usage_core::types::{
    PieChartId, RateLimitErrorCode, RateLimitStatus, RateLimitWindow, RateLimitWindowKind,
};
use chrono::{DateTime, Utc};
use serde_json::{json, Value};
use std::{
    future::Future,
    pin::Pin,
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    },
    time::Duration,
};

struct MockTransport(Value);
impl RateLimitHttpTransport for MockTransport {
    fn get<'a>(
        &'a self,
        _: &'static str,
        _: Vec<(&'static str, RedactedSecret)>,
    ) -> Pin<Box<dyn Future<Output = Result<Value, RateLimitErrorCode>> + Send + 'a>> {
        Box::pin(std::future::ready(Ok(self.0.clone())))
    }
}
#[tokio::test]
async fn claude_fetch_and_expiry() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join(".credentials.json");
    std::fs::write(&path, json!({"claudeAiOauth":{"accessToken":"test-token","expiresAt": 4102444800000_i64,"subscriptionType":"max"}}).to_string()).unwrap();
    let response = json!({"five_hour":{"utilization":45,"resets_at":"2026-10-31T13:00:00.013669+00:00"},"seven_day":{"utilization":80},"extra_usage":{"is_enabled":true,"used_credits":1234,"monthly_limit":5000}});
    let fetcher = ClaudeFetcher::new(dir.path().into(), Arc::new(MockTransport(response)))
        .with_credential_reader(Arc::new(|home| {
            std::fs::read(home.join(".credentials.json"))
                .map_err(|_| RateLimitErrorCode::CredentialsMissing)
        }));
    let result = fetcher.fetch(Utc::now()).await.unwrap();
    assert_eq!(result.plan_type.as_deref(), Some("max"));
    assert_eq!(result.windows[0].remaining_percent, 55.0);
    assert_eq!(result.credits.unwrap().used, Some(12.34));
    std::fs::write(
        path,
        json!({"claudeAiOauth":{"accessToken":"test-token","expiresAt":0}}).to_string(),
    )
    .unwrap();
    assert_eq!(
        fetcher.fetch(Utc::now()).await.unwrap_err(),
        RateLimitErrorCode::TokenExpired
    );
}
#[tokio::test]
async fn codex_live_and_reverse_fallback() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("auth.json"),
        json!({"tokens":{"access_token":"test-token","account_id":"test-account"}}).to_string(),
    )
    .unwrap();
    let fetcher = CodexFetcher::new(
        dir.path().into(),
        Arc::new(MockTransport(
            json!({"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":20,"limit_window_seconds":604800}},"credits":{"has_credits":true,"balance":"30"}}),
        )),
    );
    let result = fetcher.fetch(Utc::now()).await.unwrap();
    assert_eq!(result.windows[0].kind, RateLimitWindowKind::Weekly);
    assert_eq!(result.credits.unwrap().balance, Some(30.0));
    assert!(ai_usage_core::rate_limits::codex::parse_live(
        &json!({"rate_limit":{"primary_window":{"used_percent":3,"limit_window_seconds":0}}}),
        Utc::now()
    )
    .is_err());
    let sessions = dir.path().join("sessions");
    std::fs::create_dir(&sessions).unwrap();
    let line = |percent| {
        json!({"timestamp":"2026-11-26T00:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":percent,"window_minutes":300}}}}).to_string()
    };
    std::fs::write(
        sessions.join("a.jsonl"),
        format!("{}\n{}\n", line(10), line(25)),
    )
    .unwrap();
    assert_eq!(fetcher.fallback().unwrap().windows[0].used_percent, 25.0);
}
fn observation(now: DateTime<Utc>) -> RateLimitObservation {
    RateLimitObservation {
        plan_type: None,
        observed_at: now,
        windows: vec![RateLimitWindow {
            kind: RateLimitWindowKind::FiveHour,
            window_seconds: 18000,
            used_percent: 45.0,
            remaining_percent: 55.0,
            resets_at: None,
        }],
        credits: None,
    }
}
struct CountingFetcher(AtomicUsize);
impl RateLimitFetcher for CountingFetcher {
    fn fetch(
        &self,
        now: DateTime<Utc>,
    ) -> Pin<Box<dyn Future<Output = Result<RateLimitObservation, RateLimitErrorCode>> + Send + '_>>
    {
        Box::pin(async move {
            let count = self.0.fetch_add(1, Ordering::SeqCst);
            tokio::time::sleep(Duration::from_millis(20)).await;
            if count == 0 {
                Ok(observation(now))
            } else {
                Err(RateLimitErrorCode::NetworkError)
            }
        })
    }
}
#[tokio::test]
async fn service_coalesces_throttles_and_preserves_stale() {
    let fetcher = Arc::new(CountingFetcher(AtomicUsize::new(0)));
    let service = RateLimitUsageService::new(
        fetcher.clone(),
        fetcher.clone(),
        fetcher.clone(),
        fetcher.clone(),
        fetcher.clone(),
        None,
    );
    let now = Utc::now();
    let (a, b) = tokio::join!(service.entry(0, now), service.entry(0, now));
    assert_eq!(a.status, RateLimitStatus::Ok);
    assert_eq!(b.status, RateLimitStatus::Ok);
    assert_eq!(fetcher.0.load(Ordering::SeqCst), 1);
    assert_eq!(
        service
            .entry(0, now + chrono::Duration::seconds(299))
            .await
            .status,
        RateLimitStatus::Ok
    );
    let stale = service.entry(0, now + chrono::Duration::seconds(300)).await;
    assert_eq!(stale.status, RateLimitStatus::Stale);
    let response = ai_usage_core::types::RateLimitsResponse {
        generated_at: now,
        scope: "local".into(),
        providers: vec![stale],
    };
    assert_eq!(
        formatting::ratio_label(PieChartId::Claude5h, Some(&response)),
        "45%"
    );
    assert_eq!(
        formatting::compact_menu_line(PieChartId::Claude5h, Some(&response), now),
        "Claude Code 5h · 55% left · reset time unknown (stale)"
    );
}
#[cfg(unix)]
#[test]
fn gemini_pty_fixture_and_timeout() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let script = dir.path().join("agy");
    std::fs::write(&script,"#!/bin/sh\nprintf '%s' '{\"product\":\"antigravity\",\"plan_tier\":\"pro\",\"quota\":{\"gemini-5h\":{\"remaining_fraction\":0.55},\"gemini-weekly\":{\"remaining_fraction\":0.8}}}' > status.json\nread line\n").unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o700)).unwrap();
    let result = gemini::fetch(&script, Duration::from_secs(2)).unwrap();
    assert_eq!(result.plan_type.as_deref(), Some("pro"));
    assert_eq!(result.windows.len(), 2);
    let pid_file = dir.path().join("pid");
    std::fs::write(&script, format!("#!/bin/sh\necho $$ > '{}'\nexec sleep 30\n", pid_file.display())).unwrap();
    let start = std::time::Instant::now();
    assert_eq!(
        gemini::fetch(&script, Duration::from_millis(100)).unwrap_err(),
        RateLimitErrorCode::Timeout
    );
    assert!(start.elapsed() < Duration::from_secs(3));
    let pid: i32 = std::fs::read_to_string(pid_file).unwrap().trim().parse().unwrap();
    assert_eq!(unsafe { libc::kill(pid, 0) }, -1);
}

#[tokio::test]
async fn transport_rejects_redirect() {
    use ai_usage_core::rate_limits::transport::ReqwestRateLimitTransport;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut request = [0; 1024];
        let _ = socket.read(&mut request).await.unwrap();
        socket.write_all(b"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await.unwrap();
    });
    let url: &'static str = Box::leak(format!("http://{address}/").into_boxed_str());
    let transport = ReqwestRateLimitTransport::new().unwrap();
    assert_eq!(
        transport.get(url, vec![]).await.unwrap_err(),
        RateLimitErrorCode::HttpError
    );
    server.await.unwrap();
}
#[tokio::test]
async fn codex_and_gemini_throttle_for_one_minute() {
    let a = Arc::new(CountingFetcher(AtomicUsize::new(0)));
    let b = Arc::new(CountingFetcher(AtomicUsize::new(0)));
    let c = Arc::new(CountingFetcher(AtomicUsize::new(0)));
    let service = RateLimitUsageService::new(a, b.clone(), c.clone(), c.clone(), c.clone(), None);
    let now = Utc::now();
    for index in [1, 2] {
        assert_eq!(service.entry(index, now).await.status, RateLimitStatus::Ok);
        assert_eq!(
            service
                .entry(index, now + chrono::Duration::seconds(59))
                .await
                .status,
            RateLimitStatus::Ok
        );
        assert_eq!(
            service
                .entry(index, now + chrono::Duration::seconds(60))
                .await
                .status,
            RateLimitStatus::Stale
        );
    }
    assert_eq!(b.0.load(Ordering::SeqCst), 2);
    assert_eq!(c.0.load(Ordering::SeqCst), 2);
}

#[test]
fn codex_fallback_limits_search_to_newest_ten_files() {
    let dir = tempfile::tempdir().unwrap();
    let event = json!({"timestamp":"2026-11-26T00:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":11,"window_minutes":300}}}}).to_string();
    std::fs::write(dir.path().join("old.jsonl"), event).unwrap();
    for i in 0..10 {
        std::thread::sleep(Duration::from_millis(10));
        std::fs::write(dir.path().join(format!("new-{i}.jsonl")), "{}\n").unwrap();
    }
    assert!(ai_usage_core::rate_limits::codex::fallback(dir.path()).is_none());
}

#[cfg(unix)]
#[test]
fn gemini_removes_private_working_directory() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let script = dir.path().join("agy");
    let marker = dir.path().join("working-directory");
    let body = format!("#!/bin/sh\npwd > '{}'\nls -ld . > '{}.mode'\nprintf '%s' '{{\"product\":\"antigravity\",\"quota\":{{\"gemini-5h\":{{\"remaining_fraction\":0.5}}}}}}' > status.json\nread line\n", marker.display(), marker.display());
    std::fs::write(&script, body).unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o700)).unwrap();
    gemini::fetch(&script, Duration::from_secs(2)).unwrap();
    let working = std::fs::read_to_string(&marker).unwrap();
    assert!(!std::path::Path::new(working.trim()).exists());
    assert!(std::fs::read_to_string(marker.with_extension("mode")).unwrap().starts_with("drwx------"));
}
}

#[test]
fn kiro_parse_usage_variants_and_errors() {
    use ai_usage_core::rate_limits::kiro;
    use ai_usage_core::types::{RateLimitCreditUnit, RateLimitErrorCode as Code};
    let now = chrono::Utc::now();
    let fixture = "Estimated Usage | resets on 2027-01-01 | KIRO PRO+\nBonus credits\nTrial credits: 0.00/500 credits used, expires in 364 days\nCredits (0.25 of 1928 covered in plan), 0.0%\nAdditional credits:\n Add-on credits available\nOverage: 3\n";
    let obs = kiro::parse(fixture, now).unwrap();
    assert_eq!(obs.plan_type.as_deref(), Some("KIRO PRO+"));
    assert!(obs.windows.is_empty());
    let c = obs.credits.unwrap();
    assert_eq!(c.unit, RateLimitCreditUnit::Credits);
    assert_eq!(
        (c.used, c.limit, c.balance, c.used_percent),
        (Some(0.25), Some(1928.0), Some(1927.75), Some(0.0))
    );
    assert_eq!(
        c.resets_at.unwrap().to_rfc3339(),
        "2027-01-01T00:00:00+00:00"
    );
    for plan in ["KIRO FREE", "KIRO PRO", "KIRO PRO MAX", "KIRO POWER"] {
        let text = format!("\x1b[32mEstimated Usage\x1b[0m | resets on 2027-01-01 | {plan}\r\n\x1b]8;;https://example.com\x07Credits (1,250.50 of 2,000 covered in plan), 62.5%\x1b]8;;\x1b\\\n");
        let obs = kiro::parse(&text, now).unwrap();
        assert_eq!(obs.plan_type.as_deref(), Some(plan));
        let c = obs.credits.unwrap();
        assert_eq!(
            (c.used, c.limit, c.used_percent),
            (Some(1250.5), Some(2000.0), Some(62.5))
        );
    }
    for kind in ["Trial", "Bonus"] {
        let text = format!("Estimated Usage | resets on 2027-01-01 | KIRO FREE\n{kind} credits: 100.00/500 credits used\n");
        let c = kiro::parse(&text, now).unwrap().credits.unwrap();
        assert_eq!(
            (c.used, c.limit, c.balance, c.used_percent),
            (Some(100.0), Some(500.0), Some(400.0), Some(20.0))
        );
    }
    for text in [
        "nothing",
        "Credits (-1 of 500 covered in plan)",
        "Credits (bad of 500 covered in plan)",
        "Credits (NaN of 500 covered in plan)",
    ] {
        assert_eq!(kiro::parse(text, now).unwrap_err(), Code::InvalidResponse);
    }
    for (text, code) in [
        ("Not logged in. Set KIRO_API_KEY", Code::CredentialsMissing),
        ("401 Unauthorized", Code::Unauthorized),
        ("Session expired", Code::Unauthorized),
        ("429 Too Many Requests", Code::RateLimited),
        ("unknown failure", Code::InvalidResponse),
    ] {
        assert_eq!(kiro::classify_error(text), code);
    }
}

#[cfg(unix)]
#[test]
fn kiro_subprocess_fallback_and_oversized_output() {
    use ai_usage_core::rate_limits::kiro;
    use std::{os::unix::fs::PermissionsExt, time::Duration};
    let dir = tempfile::tempdir().unwrap();
    let script = dir.path().join("kiro-cli");
    std::fs::write(&script, "#!/bin/sh\nif [ \"$2\" = '--v2' ]; then echo \"unexpected argument --v2\" >&2; exit 2; fi\necho 'Estimated Usage | resets on 2027-01-01 | KIRO PRO+'\necho 'Credits (1 of 10 covered in plan), 10%'\nhead -c 140000 /dev/zero | tr '\\000' x\n").unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o700)).unwrap();
    let obs = kiro::fetch(&script, Duration::from_secs(5)).unwrap();
    assert_eq!(obs.credits.unwrap().used, Some(1.0));
}

#[cfg(unix)]
#[test]
fn kiro_timeout_kills_inherited_pipe_helpers() {
    use ai_usage_core::rate_limits::kiro;
    use ai_usage_core::types::RateLimitErrorCode;
    use std::{
        os::unix::fs::PermissionsExt,
        time::{Duration, Instant},
    };
    let dir = tempfile::tempdir().unwrap();
    let script = dir.path().join("kiro-cli");
    let pidfile = dir.path().join("helper.pid");
    for parent_exit in [true, false] {
        if pidfile.exists() {
            std::fs::remove_file(&pidfile).unwrap();
        }
        let body = format!(
            "#!/bin/sh\nif [ \"${{KIRO_TEST_WARMUP:-}}\" = \"1\" ]; then exit 0; fi\n/bin/sleep 30 &\necho $! > {:?}\n{}\n",
            pidfile.to_str().unwrap(),
            if parent_exit {
                "exit 0"
            } else {
                "exec /bin/sleep 30"
            }
        );
        std::fs::write(&script, body).unwrap();
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o700)).unwrap();
        assert!(std::process::Command::new(&script)
            .env("KIRO_TEST_WARMUP", "1")
            .status()
            .unwrap()
            .success());
        let start = Instant::now();
        assert_eq!(
            kiro::fetch(&script, Duration::from_millis(500)).unwrap_err(),
            RateLimitErrorCode::Timeout
        );
        assert!(start.elapsed() < Duration::from_secs(2));
        let pid: i32 = std::fs::read_to_string(&pidfile)
            .unwrap()
            .trim()
            .parse()
            .unwrap();
        let wait_end = Instant::now() + Duration::from_secs(1);
        while unsafe { libc::kill(pid, 0) } == 0 && Instant::now() < wait_end {
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(unsafe { libc::kill(pid, 0) }, -1);
    }
}

#[test]
fn kiro_credit_formatting() {
    use ai_usage_core::{
        rate_limits::{formatting, kiro},
        types::{
            PieChartId, ProviderRateLimits, RateLimitProvider, RateLimitStatus, RateLimitsResponse,
        },
    };
    let now = chrono::Utc::now();
    let c = kiro::parse("Credits (500 of 1,928 covered in plan), 26%", now)
        .unwrap()
        .credits
        .unwrap();
    assert_eq!(formatting::title(PieChartId::KiroCredit), "Kiro credit");
    assert_eq!(formatting::credit_summary(&c), "500 / 1,928 credits (26%)");
    let p = ProviderRateLimits {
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
        credits: Some(c.clone()),
    };
    let response = RateLimitsResponse {
        generated_at: now,
        scope: "local".into(),
        providers: vec![p],
    };
    assert_eq!(
        formatting::ratio_label(PieChartId::KiroCredit, Some(&response)),
        "26%"
    );
    assert_eq!(
        formatting::credit_lines(Some(&response)),
        vec!["Kiro credit: 500 / 1,928 credits (26%)"]
    );
    let mut codex = c;
    codex.used = None;
    codex.limit = None;
    codex.balance = Some(62500.0);
    assert_eq!(formatting::credit_summary(&codex), "62,500 credits left");
}

#[rustfmt::skip]
async_fixtures! {
#[tokio::test]
async fn kiro_cache_expiry_and_error_boundaries() {
    use ai_usage_core::{
        rate_limits::{
            kiro,
            service::{RateLimitFetcher, RateLimitUsageService},
        },
        types::{RateLimitErrorCode as Code, RateLimitObservation, RateLimitStatus as Status},
    };
    use std::{
        future::Future,
        pin::Pin,
        sync::{
            atomic::{AtomicUsize, Ordering},
            Arc,
        },
    };
    struct Fetch {
        outcomes: std::sync::Mutex<std::collections::VecDeque<Result<RateLimitObservation, Code>>>,
        calls: AtomicUsize,
    }
    impl RateLimitFetcher for Fetch {
        fn fetch(
            &self,
            _: chrono::DateTime<chrono::Utc>,
        ) -> Pin<Box<dyn Future<Output = Result<RateLimitObservation, Code>> + Send + '_>> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            Box::pin(std::future::ready(
                self.outcomes
                    .lock()
                    .unwrap()
                    .pop_front()
                    .unwrap_or(Err(Code::NetworkError)),
            ))
        }
    }
    let reset = chrono::DateTime::parse_from_rfc3339("2027-01-01T00:00:00Z")
        .unwrap()
        .with_timezone(&chrono::Utc);
    let obs = kiro::parse("Estimated Usage | resets on 2027-01-01 | KIRO PRO+\nCredits (5 of 10 covered in plan), 50%", reset - chrono::Duration::seconds(300)).unwrap();
    let auth = Arc::new(Fetch {
        outcomes: std::sync::Mutex::new([Err(Code::TokenExpired), Ok(obs.clone())].into()),
        calls: AtomicUsize::new(0),
    });
    let login_service = RateLimitUsageService::new(
        auth.clone(), auth.clone(), auth.clone(), auth.clone(), auth.clone(), None,
    );
    use ai_usage_core::types::RateLimitProvider;
    assert!(login_service.entry(0, reset).await.needs_login());
    login_service.invalidate_login_error(RateLimitProvider::Codex).await;
    assert!(login_service.entry(0, reset).await.needs_login());
    login_service.invalidate_login_error(RateLimitProvider::Claude).await;
    assert_eq!(login_service.entry(0, reset).await.status, Status::Ok);
    assert_eq!(auth.calls.load(Ordering::SeqCst), 2);
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("rate-limits.json");
    RateLimitObservationFileStore::new(&path)
        .upsert("kiro", &obs)
        .unwrap();
    let fetch = Arc::new(Fetch {
        outcomes: std::sync::Mutex::new(std::collections::VecDeque::new()),
        calls: AtomicUsize::new(0),
    });
    let service = RateLimitUsageService::new(
        fetch.clone(),
        fetch.clone(),
        fetch.clone(),
        fetch.clone(),
        fetch.clone(),
        Some(RateLimitObservationFileStore::new(&path)),
    );
    let before = service
        .cached_snapshot(reset - chrono::Duration::seconds(1))
        .unwrap()
        .providers
        .remove(3);
    assert_eq!(before.status, Status::Ok);
    assert!(before.credits.is_some());
    let at = service.cached_snapshot(reset).unwrap().providers.remove(3);
    assert_eq!(at.status, Status::Unavailable);
    assert!(at.credits.is_none());
    let stale = service.entry(3, reset - chrono::Duration::seconds(1)).await;
    assert_eq!(stale.status, Status::Stale);
    assert!(stale.credits.is_some());
    let expired = service.entry(3, reset).await;
    assert_eq!(expired.status, Status::Unavailable);
    assert!(!expired.stale);
    assert!(expired.credits.is_none());
    assert_eq!(fetch.calls.load(Ordering::SeqCst), 1);
    let queue = vec![Ok(obs.clone()), Err(Code::RateLimited)]
        .into_iter()
        .collect();
    let fetch = Arc::new(Fetch {
        outcomes: std::sync::Mutex::new(queue),
        calls: AtomicUsize::new(0),
    });
    let service = RateLimitUsageService::new(
        fetch.clone(),
        fetch.clone(),
        fetch.clone(),
        fetch.clone(),
        fetch.clone(),
        None,
    );
    let initial = service
        .entry(3, reset - chrono::Duration::seconds(61))
        .await;
    assert_eq!(initial.status, Status::Ok);
    let backoff = service.entry(3, reset - chrono::Duration::seconds(1)).await;
    assert_eq!(backoff.status, Status::Stale);
    assert_eq!(backoff.error_code, Some(Code::RateLimited));
    let expired = service.entry(3, reset).await;
    assert_eq!(expired.status, Status::Unavailable);
    assert_eq!(expired.error_code, Some(Code::RateLimited));
    assert!(!expired.stale);
    assert!(expired.credits.is_none());
    assert_eq!(fetch.calls.load(Ordering::SeqCst), 2);
    for (code, expected) in [
        (Code::NetworkError, Status::Unavailable),
        (Code::Unauthorized, Status::Unauthorized),
    ] {
        let fetch = Arc::new(Fetch {
            outcomes: std::sync::Mutex::new(vec![Err(code)].into_iter().collect()),
            calls: AtomicUsize::new(0),
        });
        let service = RateLimitUsageService::new(
            fetch.clone(),
            fetch.clone(),
            fetch.clone(),
            fetch.clone(),
            fetch,
            Some(RateLimitObservationFileStore::new(&path)),
        );
        let actual = service
            .entry(
                3,
                if code == Code::Unauthorized {
                    reset - chrono::Duration::seconds(1)
                } else {
                    reset
                },
            )
            .await;
        assert_eq!(actual.status, expected);
        assert!(actual.credits.is_none());
    }
    let missing = Arc::new(Fetch {
        outcomes: std::sync::Mutex::new(
            vec![
                Err(Code::CliMissing),
                Err(Code::CliMissing),
                Err(Code::CliMissing),
            ]
            .into_iter()
            .collect(),
        ),
        calls: AtomicUsize::new(0),
    });
    let service = RateLimitUsageService::new(
        missing.clone(),
        missing.clone(),
        missing.clone(),
        missing.clone(),
        missing,
        None,
    );
    assert_eq!(
        service.entry(2, reset).await.message.as_deref(),
        Some("Install the Google Antigravity CLI (agy)")
    );
    assert_eq!(
        service.entry(3, reset).await.message.as_deref(),
        Some("Install the Kiro CLI (kiro-cli)")
    );
    assert_eq!(
        service.entry(4, reset).await.message.as_deref(),
        Some("Install the Meta Muse CLI (muse)")
    );
}
}

#[cfg(unix)]
#[test]
fn observation_store_cross_process_upsert() {
    use std::{os::unix::fs::PermissionsExt, process::Command};
    if let Some(path) = std::env::var_os("AI_USAGE_UPSERT_TEST_PATH") {
        let key = std::env::var("AI_USAGE_UPSERT_TEST_KEY").unwrap();
        let observation = RateLimitObservation {
            plan_type: None,
            observed_at: chrono::Utc::now(),
            windows: vec![],
            credits: None,
        };
        let store = RateLimitObservationFileStore::new(path);
        for _ in 0..30 {
            store.upsert(&key, &observation).unwrap();
        }
        return;
    }
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("rate-limits.json");
    let mut children: Vec<_> = ["claude", "kiro"]
        .into_iter()
        .map(|key| {
            Command::new(std::env::current_exe().unwrap())
                .args(["--exact", "observation_store_cross_process_upsert"])
                .env("AI_USAGE_UPSERT_TEST_PATH", &path)
                .env("AI_USAGE_UPSERT_TEST_KEY", key)
                .spawn()
                .unwrap()
        })
        .collect();
    for child in &mut children {
        assert!(child.wait().unwrap().success());
    }
    let map = RateLimitObservationFileStore::new(&path).load().unwrap();
    assert_eq!(map.len(), 2);
    assert!(map.contains_key("claude") && map.contains_key("kiro"));
    assert_eq!(
        std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
        0o600
    );
}

#[test]
fn muse_parse_allowance_and_empty_reasons() {
    use ai_usage_core::rate_limits::muse;
    use ai_usage_core::types::{RateLimitErrorCode as Code, RateLimitWindowKind};

    let now = DateTime::parse_from_rfc3339("2026-12-11T07:00:00Z")
        .unwrap()
        .with_timezone(&Utc);
    let payload = json!({
        "schemaVersion": 1,
        "allowance": {
            "observedAtMs": 1_796_972_400_000_i64,
            "tier": "high_usage",
            "window": {
                "usedPercent": 28,
                "resetsAtMs": 1_796_990_400_000_i64,
                "windowDurationMins": 300
            },
            "weekly": {
                "usedPercent": 62,
                "resetsAtMs": 1_797_577_200_000_i64
            }
        }
    })
    .to_string();
    let obs = muse::parse(&payload, now).unwrap();
    assert_eq!(obs.plan_type.as_deref(), Some("high_usage"));
    assert_eq!(obs.windows.len(), 2);
    assert_eq!(obs.windows[0].kind, RateLimitWindowKind::FiveHour);
    assert_eq!(obs.windows[0].window_seconds, 18_000);
    assert_eq!(obs.windows[0].used_percent, 28.0);
    assert_eq!(obs.windows[0].remaining_percent, 72.0);
    assert!(obs.windows[0].resets_at.is_some());
    assert_eq!(obs.windows[1].kind, RateLimitWindowKind::Weekly);
    assert_eq!(obs.windows[1].used_percent, 62.0);
    assert_eq!(obs.windows[1].remaining_percent, 38.0);
    assert!(obs.windows[1].resets_at.is_some());

    // Logged-in subscription before first use in a new window returns 0% used / 100% remaining.
    let no_usage = json!({
        "schemaVersion": 1,
        "allowance": null,
        "reason": "server_sent_no_usage",
        "hint": "the server sent no usage data for this subscription"
    })
    .to_string();
    let empty_obs = muse::parse(&no_usage, now).unwrap();
    assert_eq!(empty_obs.windows.len(), 2);
    assert_eq!(empty_obs.windows[0].kind, RateLimitWindowKind::FiveHour);
    assert_eq!(empty_obs.windows[0].used_percent, 0.0);
    assert_eq!(empty_obs.windows[0].remaining_percent, 100.0);
    assert_eq!(empty_obs.windows[0].resets_at, None);
    assert_eq!(empty_obs.windows[1].kind, RateLimitWindowKind::Weekly);
    assert_eq!(empty_obs.windows[1].used_percent, 0.0);
    assert_eq!(empty_obs.windows[1].remaining_percent, 100.0);
    assert_eq!(empty_obs.windows[1].resets_at, None);

    // API key / no allowance / not logged in map to CredentialsMissing.
    for reason in ["api_key", "no_allowance", "not_logged_in"] {
        let raw = json!({"schemaVersion": 1, "allowance": null, "reason": reason}).to_string();
        assert_eq!(muse::parse(&raw, now).unwrap_err(), Code::CredentialsMissing);
    }
    let unauth =
        json!({"schemaVersion": 1, "allowance": null, "reason": "unauthorized"}).to_string();
    assert_eq!(muse::parse(&unauth, now).unwrap_err(), Code::Unauthorized);

    assert_eq!(
        muse::classify_error("not logged in: run `muse login` first"),
        Code::CredentialsMissing
    );
    assert_eq!(
        muse::classify_error("HTTP 401 unauthorized"),
        Code::Unauthorized
    );
    assert_eq!(
        muse::classify_error("429 too many requests"),
        Code::RateLimited
    );
}

#[cfg(unix)]
#[test]
fn muse_fetch_fixture_and_timeout() {
    use ai_usage_core::rate_limits::muse;
    use ai_usage_core::types::RateLimitErrorCode as Code;
    use std::os::unix::fs::PermissionsExt;

    let dir = tempfile::tempdir().unwrap();
    let script = dir.path().join("muse");
    std::fs::write(
        &script,
        "#!/bin/sh\nprintf '%s' '{\"schemaVersion\":1,\"allowance\":{\"observedAtMs\":1796972400000,\"tier\":\"power_usage\",\"window\":{\"usedPercent\":15,\"resetsAtMs\":1796990400000,\"windowDurationMins\":300},\"weekly\":{\"usedPercent\":40,\"resetsAtMs\":1797577200000}}}'\n",
    )
    .unwrap();
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o700)).unwrap();
    let obs = muse::fetch(&script, Duration::from_secs(2)).unwrap();
    assert_eq!(obs.plan_type.as_deref(), Some("power_usage"));
    assert_eq!(obs.windows.len(), 2);

    std::fs::write(&script, "#!/bin/sh\nexec sleep 30\n").unwrap();
    assert_eq!(
        muse::fetch(&script, Duration::from_millis(100)).unwrap_err(),
        Code::Timeout
    );
}
