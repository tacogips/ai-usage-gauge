use ai_usage_core::state::StateStore;
use ai_usage_core::types::{
    AppState, BudgetSummary, CostSnapshot, PieChartId, ProviderRateLimits, RateLimitCreditUnit,
    RateLimitCredits, RateLimitProvider, RateLimitStatus, RateLimitsResponse, ResetCycle,
};
use ai_usage_gauge_app::launch_at_login::{LaunchAtLoginController, LaunchAtLoginState};
use ai_usage_gauge_app::settings_model::{
    apply_budget_update, apply_custom_hours_update, apply_refresh_interval_update,
    validate_budget_usd, validate_custom_hours, validate_refresh_interval_seconds,
};
use ai_usage_gauge_app::tray_menu::TrayViewModel;
use chrono::{DateTime, Utc};
use rust_decimal::Decimal;
use std::collections::BTreeMap;
use tempfile::TempDir;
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

#[test]
fn tray_view_model_formats_titles_tooltips_and_sole_icon_invariant() {
    let state = sample_state();
    let now = Utc::now();
    let snap = CostSnapshot {
        generated_at: now,
        active_boundary_at: now,
        cost_since_reset_usd: Decimal::from(12),
        budget: BudgetSummary::new(Decimal::from(12), Some(Decimal::from(50))),
        reset_cycle: ResetCycle::Daily,
        refresh_interval_seconds: 30,
        points: vec![],
        dashboard_metrics: vec![],
        dashboard_sessions: vec![],
        rolling_events: vec![],
        live_day_watermark: None,
        session_meta: Default::default(),
    };
    let rl = RateLimitsResponse {
        generated_at: now,
        scope: "local".into(),
        providers: vec![ProviderRateLimits {
            provider: RateLimitProvider::Claude,
            status: RateLimitStatus::Ok,
            error_code: None,
            message: None,
            plan_type: Some("max".into()),
            fetched_at: Some(now),
            stale: false,
            five_hour: None,
            weekly: None,
            other_windows: vec![],
            credits: Some(RateLimitCredits {
                unit: RateLimitCreditUnit::Usd,
                enabled: true,
                unlimited: false,
                used: Some(10.0),
                limit: Some(20.0),
                balance: None,
                used_percent: Some(50.0),
                resets_at: None,
            }),
        }],
    };

    let vm_ok = TrayViewModel::build(&state, Some(&snap), Some(&rl), None, false, 20, false);
    assert_eq!(vm_ok.status_title, "$12");
    assert!(
        !vm_ok.tooltip.contains("Claude Code credit"),
        "mouse-over tooltip should not show usage lines"
    );
    assert_eq!(vm_ok.dashboard_toggle_label, "Open dashboard window");
    // Budget is sole remaining checked icon -> disabled.
    let budget_item = vm_ok
        .usage_icon_items
        .iter()
        .find(|i| i.id == PieChartId::Budget)
        .unwrap();
    assert!(budget_item.checked);
    assert!(!budget_item.enabled);

    let vm_warn = TrayViewModel::build(&state, Some(&snap), None, Some("oops"), true, 20, false);
    assert_eq!(vm_warn.status_title, "$12 !");
    assert!(vm_warn.tooltip.contains("Warning: oops"));
    assert_eq!(vm_warn.dashboard_toggle_label, "Close dashboard");

    let mut bad_cmd_state = state.clone();
    bad_cmd_state.command_paths.agy = Some("/nonexistent/invalid-agy".into());
    let vm_cmd_err = TrayViewModel::build(
        &bad_cmd_state,
        Some(&snap),
        Some(&rl),
        None,
        false,
        20,
        false,
    );
    assert!(vm_cmd_err
        .render_state
        .command_error_providers
        .contains(&RateLimitProvider::Gemini));
    assert!(vm_cmd_err.tooltip.contains("Warning: Gemini (agy)"));
    assert!(vm_cmd_err.tooltip.contains("/nonexistent/invalid-agy"));

    let vm_none = TrayViewModel::build(&state, None, None, None, false, 20, false);
    assert_eq!(vm_none.status_title, "$—");

    let vm_err_none = TrayViewModel::build(&state, None, None, Some("err"), false, 20, false);
    assert_eq!(vm_err_none.status_title, "$!");

    // `menu_bar_cost_only: true` hides only the budget percentage text; vendor usage icons remain visible.
    let mut cost_only_state = sample_state();
    cost_only_state.menu_bar_cost_only = true;
    cost_only_state.menu_bar_pie_charts = vec![
        PieChartId::ClaudeWeekly,
        PieChartId::CodexWeekly,
        PieChartId::GeminiWeekly,
    ];
    cost_only_state.menu_bar_ratio_labels = vec![PieChartId::Budget, PieChartId::ClaudeWeekly];
    let vm_cost_only = TrayViewModel::build(
        &cost_only_state,
        Some(&snap),
        Some(&rl),
        None,
        false,
        20,
        false,
    );
    assert!(vm_cost_only
        .render_state
        .entries
        .iter()
        .all(|e| e.id != PieChartId::Budget));
    assert_eq!(vm_cost_only.render_state.entries.len(), 3);
    assert!(vm_cost_only
        .render_state
        .entries
        .iter()
        .all(|e| e.show_icon));
}

#[test]
fn launch_at_login_mock_toggles_cleanly() {
    std::env::set_var("CCUSAGE_GAUGE_E2E_OPEN_MENU", "1");
    assert_eq!(
        LaunchAtLoginController::set_enabled(true).unwrap(),
        LaunchAtLoginState::On
    );
    assert_eq!(LaunchAtLoginController::status(), LaunchAtLoginState::On);
    assert_eq!(
        LaunchAtLoginController::set_enabled(false).unwrap(),
        LaunchAtLoginState::Off
    );
    std::env::remove_var("CCUSAGE_GAUGE_E2E_OPEN_MENU");
}

#[test]
fn dialog_validation_and_persistence() {
    let temp = TempDir::new().unwrap();
    let store = StateStore::new(temp.path().join("state.json"));
    let state = sample_state();

    assert!(validate_budget_usd(Some(Decimal::from(-1))).is_err());
    assert!(validate_custom_hours(0).is_err());
    assert!(validate_refresh_interval_seconds(Some(0)).is_err());

    let s1 = apply_budget_update(&store, &state, Some(Decimal::from(75))).unwrap();
    assert_eq!(s1.budget_usd, Some(Decimal::from(75)));

    let s2 = apply_custom_hours_update(&store, &s1, 6, chrono_tz::UTC).unwrap();
    assert_eq!(s2.reset_cycle, ResetCycle::CustomHours(6));

    let s3 = apply_refresh_interval_update(&store, &s2, Some(15)).unwrap();
    assert_eq!(s3.refresh_interval_seconds, Some(15));
    let _unused: BTreeMap<String, String> = BTreeMap::new();
}

#[test]
fn vendor_menu_sections_group_by_vendor_with_weekly_and_5h_gauges_and_resets() {
    use ai_usage_core::types::{RateLimitWindow, RateLimitWindowKind};
    use ai_usage_gauge_app::tray_menu::build_vendor_menu_sections;
    use chrono::Duration;

    let now = DateTime::parse_from_rfc3339("2026-11-28T00:00:00Z")
        .unwrap()
        .with_timezone(&Utc);
    let tz: chrono_tz::Tz = "Asia/Tokyo".parse().unwrap(); // 09:00 JST
    let rl = RateLimitsResponse {
        generated_at: now,
        scope: "local".into(),
        providers: vec![ProviderRateLimits {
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
                used_percent: 12.0,
                remaining_percent: 88.0,
                resets_at: Some(now + Duration::hours(2) + Duration::minutes(15)),
            }),
            weekly: Some(RateLimitWindow {
                kind: RateLimitWindowKind::Weekly,
                window_seconds: 604_800,
                used_percent: 45.0,
                remaining_percent: 55.0,
                resets_at: Some(now + Duration::days(5) + Duration::hours(3)),
            }),
            other_windows: vec![],
            credits: None,
        }],
    };

    let sections = build_vendor_menu_sections(Some(&rl), now, tz);
    assert_eq!(sections.len(), 5);
    assert_eq!(sections[0].provider, RateLimitProvider::Claude);
    assert_eq!(sections[3].provider, RateLimitProvider::Muse);
    assert_eq!(sections[4].provider, RateLimitProvider::Kiro);
    assert_eq!(sections[0].header_text, "Claude Code");
    assert_eq!(sections[0].rows.len(), 2);

    // Weekly (/W) row first, then 5h (/5h) row, showing remaining % with figure-space alignment.
    let weekly = &sections[0].rows[0];
    assert_eq!(weekly.period_label, "/W");
    assert_eq!(weekly.remaining_percent, Some(55.0));
    assert_eq!(weekly.label_text, "\u{2007}55% /W");
    assert_eq!(weekly.reset_text, "Reset: 12/03 12:00 (5d 3h)");

    let five_h = &sections[0].rows[1];
    assert_eq!(five_h.period_label, "/5h");
    assert_eq!(five_h.remaining_percent, Some(88.0));
    assert_eq!(five_h.label_text, "\u{2007}88% /5h");
    assert_eq!(five_h.reset_text, "Reset: 11:15 (2h 15m)");

    // Missing providers show Unavailable header and aligned placeholder gauge rows.
    assert_eq!(sections[1].header_text, "Codex — Unavailable");
    assert_eq!(sections[1].rows[0].remaining_percent, None);
    assert_eq!(
        sections[1].rows[0].label_text,
        "\u{2007}\u{2012}\u{2012}% /W"
    );
    assert_eq!(sections[1].rows[0].reset_text, "Reset: -");

    // 1-digit, 2-digit, 3-digit, and unavailable percentages all share 4-char tabular width.
    use ai_usage_gauge_app::tray_menu::format_aligned_percent;
    assert_eq!(format_aligned_percent(Some(5.0)), "\u{2007}\u{2007}5%");
    assert_eq!(format_aligned_percent(Some(45.0)), "\u{2007}45%");
    assert_eq!(format_aligned_percent(Some(100.0)), "100%");
    assert_eq!(format_aligned_percent(None), "\u{2007}\u{2012}\u{2012}%");
    for s in [
        format_aligned_percent(Some(5.0)),
        format_aligned_percent(Some(45.0)),
        format_aligned_percent(Some(100.0)),
        format_aligned_percent(None),
    ] {
        assert_eq!(s.chars().count(), 4);
    }
}

#[test]
fn kiro_credit_tray_and_menu_display() {
    use ai_usage_gauge_app::tray_menu::build_vendor_menu_sections;
    let now = DateTime::parse_from_rfc3339("2026-11-28T00:00:00Z")
        .unwrap()
        .with_timezone(&Utc);
    let mut state = sample_state();
    state.menu_bar_pie_charts = vec![PieChartId::KiroCredit];
    state.menu_bar_ratio_labels = vec![PieChartId::KiroCredit];
    let mut rl = RateLimitsResponse {
        generated_at: now,
        scope: "local".into(),
        providers: vec![ProviderRateLimits {
            provider: RateLimitProvider::Kiro,
            status: RateLimitStatus::Ok,
            error_code: None,
            message: None,
            plan_type: Some("KIRO PRO+".into()),
            fetched_at: Some(now),
            stale: false,
            five_hour: None,
            weekly: None,
            other_windows: vec![],
            credits: Some(RateLimitCredits {
                unit: RateLimitCreditUnit::Credits,
                enabled: true,
                unlimited: false,
                used: Some(25.0),
                limit: Some(100.0),
                balance: Some(75.0),
                used_percent: Some(25.0),
                resets_at: Some(now + chrono::Duration::days(5)),
            }),
        }],
    };
    let vm = TrayViewModel::build(&state, None, Some(&rl), None, false, 20, false);
    let entry = vm
        .render_state
        .entries
        .iter()
        .find(|e| e.id == PieChartId::KiroCredit)
        .unwrap();
    assert_eq!(entry.fraction, Some(0.25));
    assert!(entry.show_icon);
    assert_eq!(entry.ratio_label.as_deref(), Some("25%"));
    assert!(!vm.tooltip.contains("Kiro credit"));
    assert!(vm
        .usage_icon_items
        .iter()
        .any(|item| item.id == PieChartId::KiroCredit));
    let tz = chrono_tz::Asia::Tokyo;
    let sections = build_vendor_menu_sections(Some(&rl), now, tz);
    let kiro = sections
        .iter()
        .find(|s| s.provider == RateLimitProvider::Kiro)
        .unwrap();
    assert_eq!(kiro.header_text, "Kiro");
    assert_eq!(kiro.rows.len(), 1);
    assert_eq!(kiro.rows[0].remaining_percent, Some(75.0));
    assert_eq!(kiro.rows[0].label_text, "\u{2007}75% Credit");
    assert_eq!(kiro.rows[0].reset_text, "Reset: 12/03 09:00 (5d)");

    rl.providers[0].status = RateLimitStatus::Unavailable;
    rl.providers[0].credits = None;
    let sections_unavail = build_vendor_menu_sections(Some(&rl), now, tz);
    let kiro_unavail = sections_unavail
        .iter()
        .find(|s| s.provider == RateLimitProvider::Kiro)
        .unwrap();
    assert_eq!(kiro_unavail.header_text, "Kiro — Unavailable");
    assert_eq!(kiro_unavail.rows[0].remaining_percent, None);
    assert_eq!(
        kiro_unavail.rows[0].label_text,
        "\u{2007}\u{2012}\u{2012}% Credit"
    );
    assert_eq!(kiro_unavail.rows[0].reset_text, "Reset: -");
}

#[test]
fn settings_snapshot_and_pure_toggle() {
    use ai_usage_gauge_app::settings_model::{
        apply_settings_toggle_to_state, build_settings_snapshot, SettingsToggleRequest,
    };
    let state = sample_state();
    let snapshot = build_settings_snapshot(&state, LaunchAtLoginState::RequiresApproval);
    assert!(snapshot.launch_at_login_requires_approval);
    assert!(!snapshot.launch_at_login);
    let req = |kind: &str, key: &str| SettingsToggleRequest {
        kind: kind.into(),
        key: key.into(),
    };
    let toggle = |state: &AppState, kind, key| {
        apply_settings_toggle_to_state(state, &req(kind, key), chrono_tz::UTC, Utc::now())
            .unwrap()
            .unwrap()
    };
    assert_eq!(
        toggle(&state, "icon", "budget").menu_bar_pie_charts,
        vec![PieChartId::Budget]
    );
    let none = toggle(&state, "menuUsageNone", "");
    assert!(none.menu_usage_items.is_empty());
    let credit = toggle(&none, "menuUsage", "kiroCredit");
    assert_eq!(credit.menu_usage_items, vec![PieChartId::KiroCredit]);
    assert_eq!(
        toggle(&credit, "menuUsageAll", "").menu_usage_items,
        PieChartId::menu_usage_cases()
    );
    assert!(!toggle(&state, "ratioCost", "").menu_bar_show_cost);
    assert!(toggle(&state, "ratio", "budget").menu_bar_cost_only);
    assert_eq!(
        toggle(&state, "cycle", "weekly").reset_cycle,
        ResetCycle::Weekly
    );
    assert!(apply_settings_toggle_to_state(
        &state,
        &req("launchAtLogin", ""),
        chrono_tz::UTC,
        Utc::now()
    )
    .unwrap()
    .is_none());
    assert!(apply_settings_toggle_to_state(
        &state,
        &req("icon", "bogus"),
        chrono_tz::UTC,
        Utc::now()
    )
    .is_err());

    let updated = toggle(&state, "commandPath", "agy=/nonexistent/custom/agy");
    assert_eq!(
        updated.command_paths.agy.as_deref(),
        Some("/nonexistent/custom/agy")
    );
    let snap = build_settings_snapshot(&updated, LaunchAtLoginState::Off);
    let agy = snap
        .command_paths
        .iter()
        .find(|c| c.id == "agy")
        .expect("agy command status");
    assert_eq!(
        agy.configured_path.as_deref(),
        Some("/nonexistent/custom/agy")
    );
    assert!(!agy.executable);

    let reset = toggle(&updated, "commandPath", "agy=");
    assert_eq!(reset.command_paths.agy, None);
    assert!(apply_settings_toggle_to_state(
        &state,
        &req("commandPath", "unknown=/bin/true"),
        chrono_tz::UTC,
        Utc::now()
    )
    .is_err());
}
