# GPUI-01: Workspace Upgrade, Tauri Removal, and `crates/ai-usage-app` Scaffold

**Plan ID**: `gpui-01-workspace-and-app-scaffold`
**Status**: Pending
**Design Reference**: `design-docs/specs/design-pure-gpui-migration.md#workspace-crate-boundaries-and-toolchain`, `design-docs/specs/command.md#public-commands`
**Wave**: 1 (parallel with `gpui-02-frontend-tauri-removal`)
**Depends On**: None

## Purpose and Context

Remove all Tauri crates, configs, and `src-tauri/` from the Rust workspace, bump the workspace Rust toolchain to `1.100.0` (already installed in `mise`) and package version to `0.9.0`, and establish the compiling `crates/ai-usage-app` (`ai-usage-gauge-app`) crate consuming `../emaki/crates/emaki-gpui` plus `tray-icon`, `muda`, `tiny-skia`, and macOS `objc2`/`dispatch2`. Carry over the platform-independent tray rendering, menu view-model, Launch at Login, and pure Rust settings model modules plus clean empty module stubs so subsequent plans (`gpui-03` through `gpui-07`) build cleanly without editing `Cargo.toml`, `Cargo.lock`, or `crates/ai-usage-app/src/lib.rs`.

## Non-Goals

- Do NOT modify `frontend/` files (owned by `gpui-02-frontend-tauri-removal`).
- Do NOT modify `scripts/build-*.sh`, `scripts/render-homebrew-formula.sh`, or `.github/workflows/linux-amd64-build.yml` (owned by `gpui-04-packaging-scripts-and-linux-ci`).
- Do NOT implement resident daemon runtime, control server, tray AppKit loop, or GPUI views yet (owned by `gpui-05` and `gpui-06`).
- Do NOT touch pre-existing unstaged/untracked files (`.ign/*`, `.claude/*`, `.codex/*`, `scripts/riela-status.py`).
- Do NOT add `CARGO_TARGET_DIR` redirection; use the repository default `target/` directory.
- Do NOT change `crates/ai-usage-core` or `crates/ai-usage-cli` Rust edition from `2021` (Cargo `resolver = "3"` builds `edition = "2021"` workspace crates seamlessly alongside `edition = "2024"` `emaki-gpui`).

## Target Files and Contracts

### Workspace Metadata and Toolchain

- `VERSION`: update from `0.8.0` to `0.9.0`.
- `Resources/MenuBarInfo.plist`: update `CFBundleShortVersionString` and `CFBundleVersion` from `0.8.0` to `0.9.0`. Keep `CFBundleExecutable` = `ai-usage-gauge-app`, `LSUIElement` = `true`, and `LSMultipleInstancesProhibited` = `true`.
- `mise.toml`:
  - Update `[tools]` `rust = "1.100.0"`.
  - Remove `depends = ["frontend:build"]` from `build`, `desktop:build`, `desktop:test`, `build:homebrew-cask`, and `build:homebrew`.
  - Update `desktop:build` and `desktop:test` descriptions from `"Tauri"` to `"GPUI"`.
  - Preserve `frontend:*`, `smoke:dashboard`, `smoke:assets`, `verify:lean`, `test`, `lint`, `app:build`, `app:run`, and `e2e:build`.
- `Cargo.toml`:
  - Set `resolver = "3"`, `members = ["crates/ai-usage-core", "crates/ai-usage-cli", "crates/ai-usage-app"]`, `[workspace.package] version = "0.9.0"`, `edition = "2021"`.
  - Remove `tauri` and `tauri-build` from `[workspace.dependencies]`.
  - Add `[workspace.dependencies]`:
    - `emaki-gpui = { path = "../emaki/crates/emaki-gpui" }`
    - `gpui = { package = "gpui-pre", version = "=0.3.14", default-features = false }`
    - `gpui_platform = { package = "gpui-pre-platform", version = "=0.3.14", default-features = false }`
    - `tray-icon = "0.25"`
    - `muda = "0.20"`
- `Cargo.lock`: regenerate via Cargo so `ai-usage-core`, `ai-usage-cli`, and `ai-usage-gauge-app` are at `0.9.0` and ZERO entries exist for `tauri`, `tauri-build`, `tauri-macros`, `wry`, or `tao`.

### Remove `src-tauri/` and Create `crates/ai-usage-app/`

- Delete `src-tauri/` completely (`Cargo.toml`, `build.rs`, `tauri.conf.json`, `gen/`, `src/`, `assets/`, `tests/`).
- Create `crates/ai-usage-app/Cargo.toml`:
  - `[package]` `name = "ai-usage-gauge-app"`, `version.workspace = true`, `edition.workspace = true`, `license.workspace = true`.
  - `[lib]` `name = "ai_usage_gauge_app"`, `path = "src/lib.rs"`.
  - `[[bin]]` `name = "ai-usage-gauge-app"`, `path = "src/main.rs"`.
  - `[dependencies]`: `ai-usage-core = { path = "../ai-usage-core" }`, `emaki-gpui.workspace = true`, `gpui.workspace = true`, `gpui_platform.workspace = true`, `tray-icon.workspace = true`, `muda.workspace = true`, `serde.workspace = true`, `serde_json.workspace = true`, `png.workspace = true`, `tiny-skia.workspace = true`, `tokio.workspace = true`, `chrono.workspace = true`, `chrono-tz.workspace = true`, `iana-time-zone.workspace = true`, `rust_decimal.workspace = true`, `url.workspace = true`, `percent-encoding.workspace = true`, `hyper.workspace = true`, `hyper-util.workspace = true`, `http-body-util.workspace = true`, `reqwest.workspace = true`, `libc.workspace = true`, `uuid.workspace = true`.
  - `[target.'cfg(target_os = "macos")'.dependencies]`:
    - `gpui_platform = { workspace = true, features = ["runtime_shaders", "font-kit"] }`
    - `objc2 = "0.6"`
    - `objc2-app-kit = { version = "0.3", features = ["NSApplication", "NSRunningApplication", "NSResponder", "objc2-foundation"] }`
    - `objc2-foundation = { version = "0.3", features = ["NSThread", "NSRunLoop"] }`
    - `dispatch2 = "0.3"`
  - `[dev-dependencies]`: `tempfile.workspace = true`.
- Copy `src-tauri/assets/claude-template.png` and `src-tauri/assets/chatgpt-template.png` to `crates/ai-usage-app/assets/`.
- Migrate unchanged pure modules (BEFORE deleting `src-tauri/`):
  - `crates/ai-usage-app/src/tray_icons.rs` (from `src-tauri/src/tray_icons.rs`; verify `include_bytes!("../assets/...")` resolves cleanly).
  - `crates/ai-usage-app/src/tray_menu.rs` (from `src-tauri/src/tray_menu.rs`).
  - `crates/ai-usage-app/src/launch_at_login.rs` (from `src-tauri/src/launch_at_login.rs`).
  - `crates/ai-usage-app/tests/tray_icons_tests.rs` (from `src-tauri/tests/tray_icons_tests.rs`).
  - `crates/ai-usage-app/tests/menu_and_settings_model_tests.rs`: migrate the 5 pure non-IPC unit tests from `src-tauri/tests/ipc_and_menu_tests.rs:195-488` (`tray_view_model_formats_titles_tooltips_and_sole_icon_invariant`, `launch_at_login_mock_toggles_cleanly`, `dialog_validation_and_persistence`, `vendor_menu_sections_group_by_vendor_with_weekly_and_5h_gauges_and_resets`, `kiro_credit_tray_and_menu_display`), plus unit assertions for `SettingsSnapshot.launch_at_login_requires_approval` and `apply_settings_toggle_to_state`.
- Create `crates/ai-usage-app/src/settings_model.rs`:
  - Carry over the pure Rust validation, persistence, key/label mapping, and DTO symbols from `src-tauri/src/dialogs.rs` (`DialogValidationError`, `validate_budget_usd`, `validate_custom_hours`, `validate_refresh_interval_seconds`, `apply_budget_update`, `apply_custom_hours_update`, `apply_refresh_interval_update`, `pie_chart_key`, `pie_chart_from_key`, `pie_chart_display_label`, `SettingsToggleItem`, `SettingsSnapshot`, `SettingsToggleRequest`, `build_settings_snapshot`).
  - Add `#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]` on `SettingsToggleItem`, `SettingsSnapshot`, and `SettingsToggleRequest` so both control server and GPUI `ControlHttpBackend` can serialize/deserialize them cleanly.
  - Extend `SettingsSnapshot` with `#[serde(default)] pub launch_at_login_requires_approval: bool`, and update `pub fn build_settings_snapshot(state: &AppState, launch_state: LaunchAtLoginState) -> SettingsSnapshot` so `launch_at_login = launch_state == LaunchAtLoginState::On` and `launch_at_login_requires_approval = launch_state == LaunchAtLoginState::RequiresApproval`.
  - Extract pure `pub fn apply_settings_toggle_to_state(state: &AppState, req: &SettingsToggleRequest, tz: Tz, now: DateTime<Utc>) -> Result<Option<AppState>, String>` carrying over the exact `menuUsage`, `menuUsageAll`, `menuUsageNone`, `icon` (`PieChartSelection::toggled` enforcing sole-icon lock), `ratioCost`, `ratio` (`Budget` toggling `menu_bar_cost_only` and `RatioTextSelection::toggled`), and `cycle` (`ResetWindowCalculator::new(tz).changing(...)` with fallback) semantics from `src-tauri/src/main.rs:350-476` BEFORE `src-tauri/` is deleted. Return `Ok(Some(candidate))` for `AppState` mutations, `Ok(None)` for `"launchAtLogin"`, and `Err(...)` for unknown/invalid kind or key so Wave 3 (`AppRuntime::apply_settings_toggle`) and Wave 4 (`OfflineSettingsBackend`) share one authoritative pure toggle helper without editing `settings_model.rs`.
  - Omit ALL HTML/JS functions (`render_dialog_html`, `render_settings_html`, `render_settings_js`).
- Create `crates/ai-usage-app/src/lib.rs` declaring all crate modules so Wave 3/4 plans do not edit `lib.rs`:
  - `pub mod child_manager; pub mod control_protocol; pub mod control_server; pub mod dashboard_model; pub mod launch_at_login; pub mod runtime; pub mod settings_model; pub mod state_lock; pub mod tray_icons; pub mod tray_menu; pub mod tray_runtime; pub mod ui;`
- Create minimal compiling empty placeholder files for Wave 3/4 modules (`crates/ai-usage-app/src/{state_lock,control_protocol,child_manager,runtime,control_server,tray_runtime,dashboard_model}.rs`, `crates/ai-usage-app/src/ui/mod.rs`) and a minimal compiling `crates/ai-usage-app/src/main.rs` (`fn main() {}`).

### Core and CLI Stale Tauri Wording Cleanup

- `crates/ai-usage-core/src/dashboard/desktop_executable.rs`: change `MISSING_DIAGNOSTIC` from `"Tauri dashboard executable missing..."` to `"GPUI dashboard executable missing. Run mise run desktop:build, or set AI_USAGE_GAUGE_DESKTOP_EXECUTABLE."` and update doc comment. Keep `DESKTOP_EXECUTABLE_ENV`, `LEGACY_DESKTOP_EXECUTABLE_ENV`, and resolution logic unchanged.
- `crates/ai-usage-cli/src/cli.rs`: update the `Dashboard` doc comment from `"Launch the Tauri desktop dashboard window (--dashboard-only)"` to `"Launch the GPUI desktop dashboard window (--dashboard-only)"`.

## Existing Code to Imitate

- `../emaki/Cargo.toml` (`gpui`, `gpui_platform`, `resolver = "3"`) and `../emaki/crates/emaki-gpui/Cargo.toml` (macOS `gpui_platform` features `["runtime_shaders", "font-kit"]`).
- `src-tauri/src/{tray_icons.rs,tray_menu.rs,launch_at_login.rs,dialogs.rs}` for exact tray icon, menu formatting, `SMAppService`, and settings model behavior.

## Key Pitfalls and Invariants

- Do NOT diverge `gpui_platform` macOS features from `../emaki/crates/emaki-gpui/Cargo.toml` (`runtime_shaders`, `font-kit`); matching them avoids duplicate GPUI builds and ensures CoreText text rendering works.
- Verify `Cargo.lock` contains ZERO `tauri`, `tauri-build`, `tauri-macros`, `wry`, or `tao` packages after regeneration.
- Verify `serde_json`'s `arbitrary_precision` feature in root `Cargo.toml` is preserved (required by `ai-usage-core`).
- Check every Rust file created or edited is strictly `< 1000` lines and passes `rustfmt --edition 2021 --check`.

## Test Cases and Verification

- Test cases:
  - Existing `tray_icons_tests.rs` passes under `crates/ai-usage-app`, verifying Budget/Claude/Codex/Gemini/Muse/Kiro template fill icons, opaque ratio glyphs, and remaining-% colored bar thresholds (`<=15%`, `<=35%`, `<=65%`, `>65%`).
  - Migrated `menu_and_settings_model_tests.rs` preserves all 5 pure non-IPC unit tests from `src-tauri/tests/ipc_and_menu_tests.rs:195-488` (`TrayViewModel`, sole-icon lock, `LaunchAtLoginController` mock, `settings_model` validation/persistence, vendor menu sections with `/W`, `/5h`, figure-space alignment, and Kiro credit display) plus `build_settings_snapshot(..., LaunchAtLoginState::RequiresApproval)` and `apply_settings_toggle_to_state` semantics.
  - Existing `ai-usage-core` and `ai-usage-cli` desktop executable resolution tests pass with the updated `MISSING_DIAGNOSTIC`.
- Verification commands (run via `mise exec --` so Rust `1.100.0` is active):
  - `test ! -e src-tauri` (exit 0)
  - `rg -n 'name = "(tauri|tauri-build|tauri-macros|wry|tao)"' Cargo.lock; test $? -eq 1` (zero matches)
  - `mise exec -- rustc --version | grep -Fq "1.100.0"` (exit 0)
  - `rustfmt --edition 2021 --check crates/ai-usage-app/src/lib.rs crates/ai-usage-app/src/main.rs crates/ai-usage-app/src/tray_icons.rs crates/ai-usage-app/src/tray_menu.rs crates/ai-usage-app/src/launch_at_login.rs crates/ai-usage-app/src/settings_model.rs crates/ai-usage-app/tests/tray_icons_tests.rs crates/ai-usage-app/tests/menu_and_settings_model_tests.rs crates/ai-usage-core/src/dashboard/desktop_executable.rs crates/ai-usage-cli/src/cli.rs` (exit 0)
  - `mise exec -- cargo check --locked --workspace --all-targets` (exit 0)
  - `mise exec -- cargo test --locked -p ai-usage-gauge-app --test tray_icons_tests` (exit 0)
  - `mise exec -- cargo test --locked -p ai-usage-gauge-app --test menu_and_settings_model_tests` (exit 0)
  - `mise exec -- cargo test --locked -p ai-usage-core --test dashboard_router_tests resolve_desktop_executable` (exit 0)
  - `plutil -lint Resources/MenuBarInfo.plist` (exit 0)

## Completion Criteria

- [x] `src-tauri/` is deleted and zero Tauri/wry/tao crates exist in `Cargo.toml` or `Cargo.lock`.
- [x] `VERSION`, `Cargo.toml`, `Cargo.lock`, and `Resources/MenuBarInfo.plist` all report `0.9.0`.
- [x] `mise.toml` pins `rust = "1.100.0"` and decouples desktop tasks from `frontend:build`.
- [x] `crates/ai-usage-app` compiles cleanly with `emaki-gpui`, `gpui-pre =0.3.14`, `tray-icon`, `muda`, and `objc2`/`dispatch2`, exposes `SettingsSnapshot.launch_at_login_requires_approval`, `build_settings_snapshot`, and `apply_settings_toggle_to_state`, and passes both `tray_icons_tests` and `menu_and_settings_model_tests`.

## Progress Log

- 2026-12-11: Plan created.
- 2026-12-11: Addressed `GPUI-PLAN-01` by extending `SettingsSnapshot` with `launch_at_login_requires_approval`, extracting pure `apply_settings_toggle_to_state`, and migrating the 5 pure unit tests into `menu_and_settings_model_tests.rs` before `src-tauri/` deletion.

## Amendment 2026-12-11 (blocked-wave-scope-or-contract, round 1)

- **Blocker resolved**: `gpui-01-workspace-and-app-scaffold` blocked because sibling `../emaki` advanced from baseline `4153547fcbb444fc787ddab77b59d562a441f6bc` to `HEAD = 08e868bce4767f43306d97e4bcf165f21dde0c89` (updating `serde = "=1.0.230"` and `serde_json = "=1.0.157"` in `../emaki/Cargo.toml`, with zero uncommitted `Cargo.toml` diff across `../emaki`) and contains pre-existing local working-tree Bento/charts files (`crates/emaki-gpui/src/kit/bento.rs`, `crates/emaki-gpui/src/kit/charts/`, `crates/emaki-core/src/charts/`).
- **Approved dependency identity (per `design-docs/specs/design-pure-gpui-migration.md:62`, "updated whenever `../emaki` advances")**:
  - `gpui-01-workspace-and-app-scaffold` is explicitly authorized to build, generate `Cargo.lock`, and run all verification gates against the **existing live sibling `../emaki` checkout at `HEAD = 08e868bce4767f43306d97e4bcf165f21dde0c89` including its pre-existing working-tree files**, strictly **read-only**.
  - Do NOT checkout, reset, modify, stage, or commit any file inside `../emaki`, and do NOT block on `../emaki` being at `08e868bce4767f43306d97e4bcf165f21dde0c89` or having uncommitted Bento/charts files.
  - Because `../emaki`'s `Cargo.toml` manifests have zero working-tree diff relative to `08e868bce4767f43306d97e4bcf165f21dde0c89`, `Cargo.lock` generated against `../emaki` matches commit `08e868bce4767f43306d97e4bcf165f21dde0c89` byte-for-byte for Linux CI headless builds (`gpui-04-packaging-scripts-and-linux-ci` is amended in the same round to pin `08e868bce4767f43306d97e4bcf165f21dde0c89`).
  - No `writePaths` expansion is needed (all edits stay strictly inside `ai-usage-gauge`).

- 2026-12-11: Migrated the pure tray and settings scaffold, removed `src-tauri`, updated the workspace to 0.9.0 and Rust 1.100.0, and regenerated the lockfile. The requested `objc2-app-kit` feature `objc2-foundation` does not exist in 0.3; the explicit Foundation dependency remains. Workspace cargo check, formatting, toolchain, removal, and plist checks passed; focused tests are in progress. Review and final integration remain downstream.

- 2026-12-11: Tray icon tests passed (6), menu and settings tests passed (6), and desktop executable resolution passed (1). Scoped Clippy failed on three Rust 1.100 `fetch_update` deprecations in `crates/ai-usage-core/tests/remote_ssh_tests.rs` and `crates/ai-usage-core/src/remote/integration_regressions.rs`; both paths are outside this plan’s authorized write scope. Serial repair and a fresh lint gate remain required. Formal review and final integration remain downstream.

## Amendment 2026-12-11 (blocked-wave-scope-or-contract, round 2)

- **Blocker resolved**: Rust `1.100.0` newly deprecates `AtomicUsize::fetch_update` in favor of `try_update`, causing `cargo clippy --locked --workspace --all-targets -- -D warnings` to fail with 3 deprecation errors across two pre-existing `ai-usage-core` test files outside `gpui-01`'s original `writePaths`:
  - `crates/ai-usage-core/tests/remote_ssh_tests.rs:164`
  - `crates/ai-usage-core/src/remote/integration_regressions.rs:130`
  - `crates/ai-usage-core/src/remote/integration_regressions.rs:685`
- **Authorized writePaths expansion (exact files only, zero overlap with any other plan)**:
  - Add `crates/ai-usage-core/tests/remote_ssh_tests.rs` and `crates/ai-usage-core/src/remote/integration_regressions.rs` to `gpui-01-workspace-and-app-scaffold`'s `writePaths`.
  - **Intended edit**: Replace ONLY the three deprecated `.fetch_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1))` calls with `.try_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1))` (zero behavioral or assertion changes; do NOT weaken or skip any test).
- **Additive dependency note**: `objc2-app-kit = "0.3"` does not define an `objc2-foundation` feature; keeping `objc2-app-kit = { version = "0.3", features = ["NSApplication", "NSRunningApplication", "NSResponder"] }` alongside the explicit `objc2-foundation = { version = "0.3", features = ["NSThread", "NSRunLoop"] }` dependency is approved.
- **Additional Round-2 verification commands**:
  - `rustfmt --edition 2021 --check crates/ai-usage-core/tests/remote_ssh_tests.rs crates/ai-usage-core/src/remote/integration_regressions.rs` (exit 0)
  - `mise exec -- cargo test --locked -p ai-usage-core --test remote_ssh_tests` (exit 0)
  - `mise exec -- cargo clippy --locked --workspace --all-targets -- -D warnings` (exit 0)

- 2026-12-11: Round-2 repair replaced the three deprecated atomic calls with `try_update`, retaining their closure and ordering. All assigned verification gates passed on the current shared tree, including workspace check and Clippy; tray (6), settings (6), desktop resolution (1), and remote SSH (31) tests passed. Logs: `tmp/gpui-migration-20261211/gpui-01-workspace-and-app-scaffold/1797000345494051000-results.json`. Formal review and integration remain downstream.
