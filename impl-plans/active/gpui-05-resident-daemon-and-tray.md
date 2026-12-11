# GPUI-05: Zero-GPU Resident Daemon, Exclusive Control Server, and Native Tray Runtime

**Plan ID**: `gpui-05-resident-daemon-and-tray`
**Status**: Completed
**Design Reference**: `design-docs/specs/design-pure-gpui-migration.md#process-architecture-and-zero-gpu-invariant`, `design-docs/specs/design-pure-gpui-migration.md#loopback-control-ipc-and-authoritative-settings-writer-contract`, `design-docs/specs/design-pure-gpui-migration.md#resident-menu-bar-tray-contract`
**Wave**: 3
**Depends On**: `gpui-01-workspace-and-app-scaffold`, `gpui-03-core-sessions-and-refresh-outcomes`

## Purpose and Context

Implement the complete zero-GPU resident menu-bar backend inside `crates/ai-usage-app`: advisory `<state_dir>/state.lock` + fail-closed `<state_dir>/control.json` discovery, authenticated ephemeral `127.0.0.1:0` loopback control server, single-owner `AppRuntime` with persist-before-publish Settings mutations and revoke-before-release shutdown, committed coalesced `POST /control/refresh`, `ChildManager` for on-demand GPUI children, and the native macOS AppKit (`NSApplication` `ActivationPolicy::Accessory`) + `tray-icon` + `muda` + `dispatch2` menu-bar loop without ever initializing GPUI or Metal.

## Non-Goals

- Do NOT import `gpui`, `gpui_platform`, or `emaki_gpui` in ANY file owned by this plan (`state_lock.rs`, `control_protocol.rs`, `child_manager.rs`, `runtime.rs`, `control_server.rs`, `tray_runtime.rs`) — zero-GPU isolation is strictly enforced at the module boundary.
- Do NOT implement GPUI Dashboard or Settings windows (owned by `gpui-06-gpui-bento-ui`).
- Do NOT wire `crates/ai-usage-app/src/main.rs` yet (owned by `gpui-07-app-wiring-and-full-gate`).
- Do NOT allow `ChildManager` to read, write, or delete `<state_dir>/control.json`.

## Target Files and Contracts

### 1. `crates/ai-usage-app/src/state_lock.rs`

- `pub struct StateFileLock`: RAII advisory file lock acquired via `libc::flock(fd, LOCK_EX)` on `<state_dir>/state.lock` (creating `<state_dir>` with `0700` and lock file with `0600` when absent; failing closed on symlinks/hard-links/non-regular/unsafe ownership or mode).
- `#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct ControlDescriptor { pub pid: u32, pub port: u16, pub token: String, pub started_at: DateTime<Utc> }`.
- `pub fn read_control_descriptor(state_dir: &Path) -> Result<Option<ControlDescriptor>, String>`: fail-closed check (`0700` dir, regular single-link `0600` file owned by current uid); returns `Ok(None)` if absent.
- `pub fn write_control_descriptor(state_dir: &Path, desc: &ControlDescriptor) -> Result<(), String>`: atomic temp-file + `0600` chmod + rename in same `0700` directory.
- `pub fn remove_control_descriptor_if_pid(state_dir: &Path, expected_pid: u32) -> Result<(), String>`: removes `control.json` ONLY if its `pid == expected_pid`.
- `pub fn is_pid_alive(pid: u32) -> bool`: Unix `libc::kill(pid as i32, 0)` returning `true` on `0` or `EPERM`, `false` on `ESRCH`.
- `pub fn generate_control_token() -> String`: 256-bit random hex string (64 lowercase hex chars, e.g., two `uuid::Uuid::new_v4()` values concatenated as 32-char simple hex strings = 64 hex chars).

### 2. `crates/ai-usage-app/src/control_protocol.rs`

- Constants: `pub const CONTROL_TOKEN_HEADER: &str = "x-ai-usage-gauge-control-token";`, `pub const MAX_CONTROL_BODY_BYTES: usize = 1_048_576;`.
- `pub fn constant_time_eq(a: &[u8], b: &[u8]) -> bool`.
- `#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct ControlRefreshResponse { pub status: String, pub refreshed_at: DateTime<Utc>, pub succeeded: Vec<String>, pub failed: Vec<String>, pub machines: Vec<serde_json::Value> }`.
- `pub fn validate_control_request(method: &str, host: Option<&str>, token_header: Option<&str>, expected_port: u16, expected_token: &str, body_len: usize) -> Result<(), (u16, &'static str, &'static str)>`:
  - Rejects `OPTIONS` with `405 method_not_allowed`.
  - Requires exact `Host` == `format!("127.0.0.1:{expected_port}")` (`403 forbidden_host`).
  - Requires `constant_time_eq(token, expected_token)` (`403 forbidden`).
  - Enforces `body_len <= MAX_CONTROL_BODY_BYTES` (`413 payload_too_large`).
- `pub fn write_token_to_stdin(mut stdin: std::process::ChildStdin, token: &str) -> std::io::Result<()>` and `pub fn read_token_from_stdin() -> Result<String, String>` (reads one trimmed line, validates non-empty).
- `pub fn probe_control_health(port: u16, token: &str) -> bool`: synchronous short-timeout (500ms connect/read/write timeouts) probe implemented directly over `std::net::TcpStream::connect_timeout` sending a raw HTTP/1.1 request (`GET /api/health HTTP/1.1\r\nHost: 127.0.0.1:<port>\r\nX-AI-Usage-Gauge-Control-Token: <token>\r\nConnection: close\r\n\r\n`) and returning `true` iff the response status line indicates HTTP `200` (NEVER use `reqwest::blocking` — root `Cargo.toml` does not enable the `blocking` feature — and NEVER spin up a nested `tokio::runtime::Runtime`).

### 3. `crates/ai-usage-app/src/child_manager.rs`

- `#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum UiWindowKind { Dashboard, Settings }`.
- `pub struct ChildManager`: holds `Mutex<HashMap<UiWindowKind, std::process::Child>>`.
  - `pub fn new() -> Self`.
  - `pub fn open_or_focus(&self, kind: UiWindowKind, control_port: u16, control_token: &str) -> Result<(), String>`:
    - Reaps exited child via `try_wait()`.
    - If a child of `kind` is still alive: activates its PID on macOS via `NSRunningApplication::runningApplicationWithProcessIdentifier(pid)` -> `activateWithOptions(NSApplicationActivationOptions::ActivateIgnoringOtherApps)` and returns `Ok(())` without spawning a duplicate.
    - Otherwise spawns `std::env::current_exe()?` with `--ui dashboard|settings --control-port <port>` and `Stdio::piped()` stdin, writes `<token>\n` via `write_token_to_stdin` and closes stdin, stores child handle.
  - `pub fn terminate_all(&self)`: sends `SIGTERM` (`libc::kill(pid, SIGTERM)`) to all tracked children, polls `try_wait()` for up to 500ms total, `kill()` + `wait()` any stragglers. NEVER touches `<state_dir>/control.json`.

### 4. `crates/ai-usage-app/src/runtime.rs`

- `pub struct AppRuntime`: owns `paths: AppPaths`, `router: Arc<MachineDashboardRouter>`, `collector: Arc<MachineCollector>`, `fetcher_state: Arc<tokio::sync::RwLock<AppState>>`, `snapshot_service: Arc<std::sync::Mutex<SnapshotService>>`, `pricing_cache_path: PathBuf`, `rate_limits: Option<Arc<RateLimitUsageService>>`, `latest_rate_limits: Arc<tokio::sync::RwLock<Option<RateLimitsResponse>>>`, `state_store: StateStore`, `config: AppConfiguration`, `tz: Tz`, `wake_render: Arc<Notify>`, `wake_refresh: Arc<Notify>`, `wake_rate_limits: Arc<Notify>`, and `mutation_gate: Arc<tokio::sync::Mutex<MutationAuthority>>` where `struct MutationAuthority { active: bool, expected_pid: Option<u32>, expected_token: Option<String> }`.
- `pub fn build_runtime(paths: &AppPaths, tokio_handle: &tokio::runtime::Handle) -> Result<Arc<AppRuntime>, String>`: mirrors the headless runtime assembly in `crates/ai-usage-cli/src/runtime.rs` (`AppPaths::migrate_legacy_if_needed`, `BootstrapLogger`, `ConfigStore::load_or_default`, `StateStore::load_or_default`, `MachineRegistryStore` + synthetic `local` descriptor, `DashboardDirectoryNameStore::reconcile_machine_registry`, `LiteLlmPricingCache`, `SnapshotService`, `RateLimitUsageService::production`, `MachineDashboardRouter`), pre-seeding SQLite cache and initial cached rate limits without any Tauri or GPUI dependency.
- **Exclusive resident startup & revoke-before-release shutdown** (`GPUI-DESIGN-02`, fixed lock order `mutation_gate -> state.lock -> router.state/fetcher_state`):
  - `pub fn try_acquire_resident_ownership(state_dir: &Path) -> Result<Option<StateFileLock>, String>`: acquires `StateFileLock`, checks `read_control_descriptor`: if live PID AND `probe_control_health(desc.port, &desc.token)` -> returns `Ok(None)` (caller logs `resident_already_running` and exits `0`). Otherwise returns `Ok(Some(lock))` so caller loads `state.json`, binds control server, writes `control.json`, sets `mutation_gate.active = true`, and drops `lock`.
  - `pub async fn apply_settings_toggle(&self, req: SettingsToggleRequest) -> Result<SettingsSnapshot, (u16, &'static str, String)>`:
    1. Acquire `mutation_gate`. If `!auth.active` -> return `Err((503, "resident_shutting_down", ...))`.
    2. Acquire `StateFileLock::acquire(&self.paths.state_dir)` (if resident ownership active, verify `control.json` still matches `expected_pid`/`expected_token`, failing closed with `503` if lost).
    3. Clone `router.state` -> call `settings_model::apply_settings_toggle_to_state(&current, &req, self.tz, Utc::now())` (from `gpui-01`; map `Err` to `400 invalid_settings_toggle`). For `Ok(None)` (`"launchAtLogin"`), toggle via `LaunchAtLoginController::set_enabled(...)` and notify `wake_render`; for `Ok(Some(candidate))`, continue to step 4.
    4. Persist `self.state_store.save(&candidate)` **before** mutating live memory; on error, return `Err((503, "state_persist_failed", ...))` with `router.state` and `fetcher_state` untouched!
    5. Only after `Ok(())`: commit `candidate` to `router.state` (and `fetcher_state` on `cycle` change per `AppInvariants.lean` Section 15), drop `state_lock` then `mutation_gate`, notify `wake_render` (and `wake_refresh` on `cycle`), return `Ok(settings_model::build_settings_snapshot(&candidate, LaunchAtLoginController::status()))`.
  - `pub async fn revoke_and_release_ownership(&self)`:
    1. Acquire `mutation_gate` (draining any in-flight mutation).
    2. Set `auth.active = false`.
    3. Acquire `StateFileLock`, call `remove_control_descriptor_if_pid(&self.paths.state_dir, std::process::id())`, drop `StateFileLock`.
    4. Release `mutation_gate`.
  - `pub async fn refresh_committed(&self) -> (u16, ControlRefreshResponse)`: (`GPUI-DESIGN-04`) awaits `collector.refresh_all_with_outcomes(None, Utc::now())` concurrently with `rate_limits.current()` (updating `latest_rate_limits`), signals `wake_render.notify_one()`, and derives status strictly from `outcome`: `200 ok` (`failed.is_empty()`), `207 partial` (`!succeeded.is_empty() && !failed.is_empty()`), or `503 failed` (`!attempted.is_empty() && succeeded.is_empty()`, even when stale snapshots remain).
  - Also export a testable helper `apply_settings_toggle_for_test` / `build_test_runtime` or constructor accepting injected `MachineCollector` and `StateStore` so integration tests run deterministically with delayed/failing fetchers and read-only state dirs.

### 5. `crates/ai-usage-app/src/control_server.rs`

- `pub struct ControlServerHandle { pub port: u16, pub token: String, shutdown_tx: Option<oneshot::Sender<()>>, join: Option<JoinHandle<()>> }` with `pub async fn stop(mut self)`.
- `pub async fn start_control_server(runtime: Arc<AppRuntime>, token: String) -> std::io::Result<ControlServerHandle>`:
  - Binds `TcpListener::bind(("127.0.0.1", 0))`.
  - Runs hyper HTTP/1 loop enforcing `validate_control_request` BEFORE body decoding or dispatch.
  - Routes:
    - `/api/*` -> `runtime.router.route(RouterRequest { ..., is_trusted_ipc: true, expected_port: None })`.
    - `GET /control/settings` -> `200` `settings_model::build_settings_snapshot(&state, LaunchAtLoginController::status())` JSON.
    - `POST /control/settings/toggle` -> decodes `SettingsToggleRequest` (`400` on invalid JSON), calls `runtime.apply_settings_toggle(req).await`.
    - `POST /control/refresh` -> calls `runtime.refresh_committed().await`.
    - Everything else -> `404 not_found`.

### 6. `crates/ai-usage-app/src/tray_runtime.rs`

- Pure Rust macOS resident menu-bar host (`#[cfg(target_os = "macos")]` AppKit/muda/tray-icon implementation + non-macOS stub returning clear error):
  - Initializes `NSApplication::sharedApplication(mtm)` with `NSApplicationActivationPolicy::Accessory`.
  - Builds `muda::Menu` with fixed top layout (`VENDOR_SECTIONS_INSERT_INDEX = 5`: item 0 `Open dashboard`, item 1 `Refresh`, item 2 `Settings...`, item 3 `PredefinedMenuItem::separator()`, item 4 disabled `budget_summary`, followed dynamically at index 5 by disabled per-vendor sections for Claude Code/Codex/Gemini/Muse/Kiro using `muda::IconMenuItem` colored remaining-% bars and reset lines filtered by `menu_usage_items`, then bottom separator and `Quit`) and `tray_icon::TrayIconBuilder` (`with_icon_as_template(true)`), keeping `TrayPresentationDedup` and `sync_vendor_sections_in_menu` so unchanged frames are skipped and dynamic sections replace cleanly without shifting fixed items.
  - Stores `!Send` `TrayIcon` and `muda` menu handles strictly in a main-thread `thread_local!`.
  - Spawns background Tokio tasks (`Task A` rate-limit poller, `Task B` usage collector poller, `Task C` non-blocking diff renderer dispatching `Send` `TrayUiUpdate` via `dispatch2::DispatchQueue::main().exec_async(...)`, `Task D` LiteLLM 24h pricing refresh).
  - Routes `muda::MenuEvent` (`open_dashboard`, `open_settings`, `refresh`, `quit`) and `SIGINT`/`SIGTERM` signal watcher through:
    - `open_dashboard`/`open_settings` -> `child_manager.open_or_focus(...)`.
    - `refresh` -> background `runtime.refresh_committed()`.
    - `quit` / `SIGINT` / `SIGTERM` -> **single unified `shutdown_resident`** calling `runtime.revoke_and_release_ownership()`, `control_server.stop()`, `child_manager.terminate_all()`, and `NSApp.terminate(None)` on the main thread!
  - Honors `runtime.config.dashboard_autostart` by calling `child_manager.open_or_focus(UiWindowKind::Dashboard, ...)` once after control server startup.

## Existing Code to Imitate

- `crates/ai-usage-core/src/dashboard/http_server.rs` for hyper HTTP/1 `TcpListener` + `oneshot` graceful shutdown.
- `crates/ai-usage-core/src/config/bootstrap_logger.rs` (or `remote/registry.rs`) for `0700`/`0600` symlink/hardlink/ownership fail-closed checks and `flock`.
- `crates/ai-usage-cli/src/runtime.rs` for headless runtime assembly (`AppPaths`, `ConfigStore`, `StateStore`, `MachineRegistryStore`, `DashboardDirectoryNameStore`, `LiteLlmPricingCache`, `SnapshotService`, `RateLimitUsageService`, `MachineDashboardRouter`).
- `crates/ai-usage-app/src/{tray_menu.rs,tray_icons.rs,settings_model.rs,launch_at_login.rs}` (migrated in `gpui-01`) and `design-docs/specs/design-pure-gpui-migration.md#resident-menu-bar-tray-contract` for exact tray menu layout (`VENDOR_SECTIONS_INSERT_INDEX = 5`), `TrayPresentationDedup`, and `sync_vendor_sections_in_menu`.

## Key Pitfalls and Invariants

- Strict lock order `mutation_gate -> state.lock -> router.state/fetcher_state` MUST NEVER be inverted.
- `ChildManager` MUST NEVER touch `control.json`; only `runtime` startup and `revoke_and_release_ownership` manage `control.json`.
- `probe_control_health` MUST use `std::net::TcpStream` (500ms timeout) and NEVER `reqwest::blocking` or a nested Tokio runtime.
- Any async test calling synchronous `probe_control_health` or `try_acquire_resident_ownership` against an in-process `start_control_server` MUST use `#[tokio::test(flavor = "multi_thread", worker_threads = 2)]` or wrap the probe in `tokio::task::spawn_blocking` so a single-threaded `current_thread` runtime never deadlocks waiting on itself.
- `POST /control/refresh` MUST return `503` when every enabled machine fails even if a prior snapshot remains cached as `Stale`.
- Zero `gpui` / `emaki_gpui` imports in any file of this plan.
- Every `.rs` file strictly `< 1000` lines.

## Test Cases (`crates/ai-usage-app/tests/resident_control_and_menu_tests.rs`)

- Note: the 5 pure non-IPC `TrayViewModel`, vendor menu section, `settings_model`, and `LaunchAtLoginController` unit tests are already preserved in `crates/ai-usage-app/tests/menu_and_settings_model_tests.rs` (from `gpui-01`); this test binary focuses on the resident control server, ownership transitions, and committed Refresh contracts using `#[tokio::test(flavor = "multi_thread", worker_threads = 2)]` (or `spawn_blocking` for synchronous probes).
- Control server auth gate: rejects `OPTIONS` (`405`), bad `Host` (`403`), missing/wrong token (`403`), body `> 1 MiB` (`413`); accepts valid token on `/api/health`, `/api/machines/local` PATCH, `/control/settings` (verifying `launchAtLoginRequiresApproval` field), `/control/settings/toggle`, `/control/refresh`.
- `control.json` fail-closed security: rejects symlink or mode `0644`; ignores dead-PID descriptor; removes only when PID matches.
- Duplicate resident startup (`GPUI-DESIGN-02`): second startup detects live owner via `control.json` + `/api/health` under `state.lock` and returns `None` without overwriting `control.json` or accepting mutations.
- Revoke-before-release shutdown (`GPUI-DESIGN-02`): with one in-flight mutation and one queued mutation racing `revoke_and_release_ownership()`, active edit drains and commits, queued edit receives `503 resident_shutting_down`, `control.json` is removed only after `mutation_active == false`, and subsequent offline write preserves the committed edit.
- Persist-before-publish failure (`GPUI-DESIGN-02`): make state path unwritable -> `POST /control/settings/toggle` returns `503 state_persist_failed` and leaves `router.state` and `fetcher_state` unchanged.
- Cycle synchronization (`AppInvariants.lean` Section 15): toggling `cycle` updates BOTH `router.state.reset_cycle` and `fetcher_state.reset_cycle` atomically.
- Committed coalesced Refresh (`GPUI-DESIGN-04`): delayed collector -> `POST /control/refresh` waits for commit before returning `200`; cached total failure (prior snapshot retained as `Stale`) -> returns `503`; partial multi-machine failure -> returns `207` with exact `succeeded` and `failed` arrays.

## Verification Commands

- `rg -n 'emaki_gpui|gpui::|gpui_platform' crates/ai-usage-app/src/state_lock.rs crates/ai-usage-app/src/control_protocol.rs crates/ai-usage-app/src/child_manager.rs crates/ai-usage-app/src/runtime.rs crates/ai-usage-app/src/control_server.rs crates/ai-usage-app/src/tray_runtime.rs; test $? -eq 1` (zero matches — proves zero-GPU resident boundary!)
- `rustfmt --edition 2021 --check crates/ai-usage-app/src/state_lock.rs crates/ai-usage-app/src/control_protocol.rs crates/ai-usage-app/src/child_manager.rs crates/ai-usage-app/src/runtime.rs crates/ai-usage-app/src/control_server.rs crates/ai-usage-app/src/tray_runtime.rs crates/ai-usage-app/tests/resident_control_and_menu_tests.rs` (exit 0)
- `wc -l crates/ai-usage-app/src/state_lock.rs crates/ai-usage-app/src/control_protocol.rs crates/ai-usage-app/src/child_manager.rs crates/ai-usage-app/src/runtime.rs crates/ai-usage-app/src/control_server.rs crates/ai-usage-app/src/tray_runtime.rs` (all `< 1000`)
- `mise exec -- cargo test --locked -p ai-usage-gauge-app --test resident_control_and_menu_tests` (exit 0)
- `mise exec -- cargo clippy --locked -p ai-usage-gauge-app --all-targets -- -D warnings` (exit 0)

## Completion Criteria

- [x] Zero GPUI/Metal imports exist in any resident daemon or tray module.
- [x] Exclusive startup ownership, revoke-before-release shutdown, persist-before-publish Settings toggles, and attempt-derived committed Refresh (`200`/`207`/`503`) all pass automated tests.
- [x] Resident control server, exclusive ownership, revoke-before-release shutdown, persist-before-publish Settings toggles, and attempt-derived committed Refresh (`200`/`207`/`503`) all pass automated tests in `resident_control_and_menu_tests.rs`.

## Progress Log

- 2026-12-11: Plan created.
- 2026-12-11: Addressed `GPUI-PLAN-01` and `GPUI-PLAN-03` by consuming `settings_model::{build_settings_snapshot, apply_settings_toggle_to_state}`, specifying `std::net::TcpStream` (500ms) for `probe_control_health`, requiring multi-threaded tokio tests or `spawn_blocking` for in-process control probes, and replacing all Wave-1-deleted legacy Tauri path references with surviving `crates/ai-usage-cli/src/runtime.rs` and explicit tray contracts.
- 2026-12-12: Implemented `state_lock.rs`, `control_protocol.rs`, `child_manager.rs`, `runtime.rs`, `control_server.rs`, `tray_runtime.rs`, and `tests/resident_control_and_menu_tests.rs`; verified zero GPUI imports, `rustfmt --check`, `< 1000` lines per file, all 19 `ai-usage-gauge-app` tests passing, and `cargo clippy --locked -p ai-usage-gauge-app --all-targets -- -D warnings` passing.
