use std::process::{Command, Stdio};

use ai_usage_gauge_app::{parse_app_args, AppMode};

fn args(items: &[&str]) -> Vec<String> {
    items.iter().map(|s| (*s).to_owned()).collect()
}

#[test]
fn parse_app_args_supports_all_valid_modes() {
    assert_eq!(parse_app_args(args(&[])), Ok(AppMode::Resident));
    assert_eq!(
        parse_app_args(args(&["--dashboard-only"])),
        Ok(AppMode::DashboardOnly)
    );
    assert_eq!(
        parse_app_args(args(&["--ui", "dashboard"])),
        Ok(AppMode::UiDashboard { control_port: None })
    );
    assert_eq!(
        parse_app_args(args(&["--ui", "dashboard", "--control-port", "54321"])),
        Ok(AppMode::UiDashboard {
            control_port: Some(54321)
        })
    );
    assert_eq!(
        parse_app_args(args(&["--ui", "settings"])),
        Ok(AppMode::UiSettings { control_port: None })
    );
    assert_eq!(
        parse_app_args(args(&["--ui", "settings", "--control-port", "54321"])),
        Ok(AppMode::UiSettings {
            control_port: Some(54321)
        })
    );
    assert_eq!(
        parse_app_args(args(&["--control-port", "54321", "--ui", "settings"])),
        Ok(AppMode::UiSettings {
            control_port: Some(54321)
        })
    );
}

#[test]
fn parse_app_args_rejects_invalid_combinations() {
    assert!(parse_app_args(args(&["--unknown"])).is_err());
    assert!(parse_app_args(args(&["--ui"])).is_err());
    assert!(parse_app_args(args(&["--ui", "foo"])).is_err());
    assert!(parse_app_args(args(&["--control-port"])).is_err());
    assert!(parse_app_args(args(&["--control-port", "0", "--ui", "settings"])).is_err());
    assert!(parse_app_args(args(&["--control-port", "not-a-port", "--ui", "settings"])).is_err());
    assert!(parse_app_args(args(&["--control-port", "54321"])).is_err());
    assert!(parse_app_args(args(&["--dashboard-only", "--ui", "settings"])).is_err());
    assert!(parse_app_args(args(&["--dashboard-only", "--control-port", "54321"])).is_err());
    assert!(parse_app_args(args(&["--dashboard-only", "--dashboard-only"])).is_err());
    assert!(parse_app_args(args(&["--ui", "dashboard", "--ui", "settings"])).is_err());
}

#[test]
fn binary_exits_2_on_unknown_flag() {
    let bin = env!("CARGO_BIN_EXE_ai-usage-gauge-app");
    let output = Command::new(bin)
        .arg("--unknown-flag")
        .output()
        .expect("spawn ai-usage-gauge-app");

    assert_eq!(output.status.code(), Some(2));
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        !stderr.trim().is_empty(),
        "expected non-empty stderr on invalid flag"
    );
}

#[test]
fn binary_ui_settings_with_control_port_requires_stdin_token() {
    let bin = env!("CARGO_BIN_EXE_ai-usage-gauge-app");
    let output = Command::new(bin)
        .args(["--ui", "settings", "--control-port", "12345"])
        .stdin(Stdio::null())
        .output()
        .expect("spawn ai-usage-gauge-app");

    assert!(
        !output.status.success(),
        "expected non-zero exit when stdin token is missing"
    );
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        !stderr.contains("panicked"),
        "process should exit cleanly without panic, got: {stderr}"
    );
}
