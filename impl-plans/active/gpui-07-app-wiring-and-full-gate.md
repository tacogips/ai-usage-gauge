# GPUI-07: Binary Mode Wiring, CLI/Sync Integration Tests, and Full Release Verification Gate

**Plan ID**: `gpui-07-app-wiring-and-full-gate`
**Status**: Completed
**Design Reference**: `design-docs/specs/design-pure-gpui-migration.md#execution-modes`, `design-docs/specs/design-pure-gpui-migration.md#verification-gates`, `design-docs/specs/command.md#desktop-binary-modes-ai-usage-gauge-app`
**Wave**: 5 (final serial integration and full verification gate)
**Depends On**: `gpui-02-frontend-tauri-removal`, `gpui-04-packaging-scripts-and-linux-ci`, `gpui-05-resident-daemon-and-tray`, `gpui-06-gpui-bento-ui`

## Purpose and Context

Wire `crates/ai-usage-app/src/main.rs` so the single `ai-usage-gauge-app` binary dispatches cleanly between zero-GPU resident menu-bar mode (default), `--dashboard-only`, `--ui dashboard [--control-port <port>]`, and `--ui settings [--control-port <port>]` BEFORE any AppKit or GPUI initialization. Add CLI-argument and process-mode integration tests, then execute the complete v0.9.0 verification gate across Rust workspace tests, strict clippy, Lean 4 formal proofs, frontend browser dashboard checks/smoke, zero-Tauri scans, `0.9.0` version checks, `<1000`-line file-length check, local `.app` bundle build (without requiring `frontend/dist`), and Homebrew Formula/Cask `--dry-run` checks.

## Non-Goals

- Do NOT commit, push, merge, or modify git branches (workflow handles local commit; `gitPush: false`).
- Do NOT touch pre-existing unstaged/untracked files (`.ign/*`, `.claude/*`, `.codex/*`, `scripts/riela-status.py`).
- Do NOT claim live interactive macOS GUI visual/Activity-Monitor checks were executed if running headlessly; record them explicitly as pending interactive macOS verification.

## Target Files and Contracts

### 1. `crates/ai-usage-app/src/main.rs` and `crates/ai-usage-app/src/lib.rs`

- Implement pure testable CLI parser `pub enum AppMode { Resident, DashboardOnly, UiDashboard { control_port: Option<u16> }, UiSettings { control_port: Option<u16> } }` and `pub fn parse_app_args<I: IntoIterator<Item = String>>(args: I) -> Result<AppMode, String>` (exported via `lib.rs` or `main.rs` + `lib.rs` so integration tests verify every flag combination):
  - No args -> `AppMode::Resident`.
  - `--dashboard-only` -> `AppMode::DashboardOnly`.
  - `--ui dashboard [--control-port <port>]` -> `AppMode::UiDashboard { control_port }`.
  - `--ui settings [--control-port <port>]` -> `AppMode::UiSettings { control_port }`.
  - Reject invalid `--ui <other>`, missing/non-numeric/zero `--control-port`, duplicate/conflicting flags, or unknown args -> print error to `stderr` and exit `2`.
- Mode dispatch in `main()` strictly BEFORE any AppKit or GPUI initialization:
  - `AppMode::Resident`: calls `tray_runtime::run_resident_menu_bar(&paths)` (which acquires exclusive ownership via `try_acquire_resident_ownership`, starts Tokio + `AppRuntime` + `control_server` + `ChildManager`, writes `control.json`, runs `NSApplication` Accessory loop, and routes `Quit`/`SIGINT`/`SIGTERM` through the unified revoke-before-release shutdown). NEVER touches GPUI or Metal.
  - `AppMode::DashboardOnly`: builds Tokio runtime + `AppRuntime` + `InProcessBackend` (zero TCP listener) + starts background refresh task, then calls `ui::run_dashboard_window(...)`.
  - `AppMode::UiDashboard { control_port: Some(port) }`: reads bearer token from `stdin` via `control_protocol::read_token_from_stdin()`, constructs `ControlHttpBackend` (`allow_offline_fallback = false`), calls `ui::run_dashboard_window(...)`.
  - `AppMode::UiDashboard { control_port: None }`: resolves backend via `ui::backend::resolve_direct_dashboard_backend(&paths, ...)` (attaches to live resident if present, else standalone `InProcessBackend`), calls `ui::run_dashboard_window(...)`.
  - `AppMode::UiSettings { control_port: Some(port) }`: reads bearer token from `stdin`, constructs `ControlHttpBackend` (`allow_offline_fallback = false`), calls `ui::run_settings_window(...)`.
  - `AppMode::UiSettings { control_port: None }`: resolves backend via `ui::backend::resolve_direct_settings_backend(&paths)` (attaches to live resident if present, else `OfflineSettingsBackend`), calls `ui::run_settings_window(...)`.

### 2. `crates/ai-usage-app/tests/app_cli_and_sync_tests.rs`

- Test `parse_app_args`:
  - `[]` -> `Resident`
  - `["--dashboard-only"]` -> `DashboardOnly`
  - `["--ui", "dashboard"]` -> `UiDashboard { control_port: None }`
  - `["--ui", "dashboard", "--control-port", "54321"]` -> `UiDashboard { control_port: Some(54321) }`
  - `["--ui", "settings"]` -> `UiSettings { control_port: None }`
  - `["--ui", "settings", "--control-port", "54321"]` -> `UiSettings { control_port: Some(54321) }`
  - Invalid args (`--unknown`, `--ui foo`, `--control-port 0`, `--dashboard-only --ui settings`) -> `Err(...)`.
- Spawn compiled `ai-usage-gauge-app --unknown-flag` binary and assert exit code `2` and non-empty `stderr`.
- Spawn compiled `ai-usage-gauge-app --ui settings --control-port 12345` with closed empty stdin and assert clean non-zero exit (token required) without panic.

## Existing Code to Imitate

- `crates/ai-usage-cli/tests/cli_tests.rs` for spawning compiled workspace binaries via `env!("CARGO_BIN_EXE_...")` with isolated temp state directories.

## Key Pitfalls and Invariants

- Verify `scripts/build-local-app.sh` succeeds cleanly even if `frontend/dist` were absent (temporarily move or inspect script to prove zero dependency, while preserving `frontend/dist` for `mise run smoke:dashboard`!).
- Ensure `cargo test --locked --workspace` and `cargo clippy --locked --workspace --all-targets -- -D warnings` both run with `--locked` (verifying `Cargo.lock` is 100% up to date!).
- Run Lean verification directly (`lean -DwarningAsError=true -- verification/AppInvariants.lean` / `mise run verify:lean`) and check exit code `0`.

## Full Verification Gate Commands

1. **Zero-Tauri & Version `0.9.0` checks**:
   - `test ! -e src-tauri` (exit 0)
   - `rg -n 'name = "(tauri|tauri-build|tauri-macros|wry|tao)"' Cargo.lock; test $? -eq 1` (zero matches)
   - `rg -n '@tauri-apps/api|dashboard_request' frontend/package.json frontend/bun.lock frontend/src; test $? -eq 1` (zero matches)
   - `grep -Fxq '0.9.0' VERSION && grep -Fq 'version = "0.9.0"' Cargo.toml && plutil -extract CFBundleShortVersionString raw Resources/MenuBarInfo.plist | grep -Fxq '0.9.0'` (exit 0)
2. **Formatting, Rust file-length (< 1000 lines), and emoji checks**:
   - `rustfmt --edition 2021 --check crates/ai-usage-app/src/main.rs crates/ai-usage-app/src/lib.rs crates/ai-usage-app/tests/app_cli_and_sync_tests.rs` (exit 0)
   - `git ls-files --cached --others --exclude-standard -z -- '*.rs' | xargs -0 wc -l | awk '$2 != "total" && $1 >= 1000 { print; failed = 1 } END { exit failed }'` (exit 0)
3. **Workspace build, tests, clippy, and Lean 4 invariants**:
   - `mise exec -- cargo test --locked --workspace` (exit 0)
   - `mise exec -- cargo clippy --locked --workspace --all-targets -- -D warnings` (exit 0)
   - `mise exec -- lean -DwarningAsError=true -- verification/AppInvariants.lean` (exit 0; also run `mise run verify:lean` when writable tmp allows)
4. **Headless CLI build/test check**:
   - `mise exec -- cargo test --locked -p ai-usage-core -p ai-usage-cli` (exit 0)
   - `mise exec -- cargo build --locked --release -p ai-usage-cli` (exit 0)
5. **Frontend browser dashboard regression gate**:
   - `mise run frontend:check` (exit 0)
   - `mise run frontend:test` (exit 0)
   - `mise run smoke:dashboard` (exit 0)
6. **Packaging & local app bundle checks**:
   - `mise exec -- bash scripts/build-local-app.sh` (exit 0, produces `target/AIUsageGauge.app`)
   - `scripts/build-homebrew-cask-release.sh --dry-run` (exit 0)
   - `scripts/build-homebrew-release.sh --dry-run` (exit 0)

## Completion Criteria

- [x] `ai-usage-gauge-app` supports default resident zero-GPU mode, `--dashboard-only`, `--ui dashboard [--control-port <port>]`, and `--ui settings [--control-port <port>]`, exiting `2` on invalid arguments.
- [x] Every command in the Full Verification Gate above exits `0` with complete evidence.
- [x] All pre-existing working tree files (`.ign/*`, `.claude/*`, `.codex/*`, `scripts/riela-status.py`) remain untouched.

## Progress Log

- 2026-12-11: Plan created.
- 2026-12-12: Implemented `AppMode` / `parse_app_args` in `crates/ai-usage-app/src/lib.rs`, wired `crates/ai-usage-app/src/main.rs`, added `crates/ai-usage-app/tests/app_cli_and_sync_tests.rs`, installed translucent app icons in `Resources/`, passed all Full Verification Gate commands, and launched `target/AIUsageGauge.app`.
