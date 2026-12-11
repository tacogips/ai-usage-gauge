# Design: v0.9.0 Pure GPUI Migration, Zero-GPU Menu-Bar Architecture, and Translucent Bento UI

## Status

Proposed for implementation (v0.9.0; revised to address Step 3 design review rounds 1 and 2 covering `GPUI-DESIGN-01` through `GPUI-DESIGN-05`).

Source: runtime workflow input (`local:v0.9.0-pure-gpui-migration`: "Migrate ai-usage-gauge to 0.9.0 pure GPUI (remove Tauri), zero-GPU menu-bar architecture, and translucent Bento UI via ../emaki"). No remote GitHub issue URL, Codex-agent reference, reference repository, or Cursor CLI mapping was supplied.

## Baseline Assessment

This specification builds on the existing v0.8.0 pure-Rust specifications and updates only the desktop host, UI, IPC, frontend Tauri transport removal, toolchain, CI resolution, and packaging boundaries while preserving all `ai-usage-core` domain contracts:

- `design-docs/specs/architecture.md` (updated): transitions the desktop application boundary from single-process Tauri v2 (`src-tauri`, embedded WebView SPA) to the v0.9.0 pure-Rust zero-GPU menu-bar daemon + on-demand GPUI child process (`crates/ai-usage-app`). All `ai-usage-core` contracts (configuration, mutable state, reset windows, incremental local JSONL usage scanning, pricing, SQLite caches, directory provenance, reasoning effort, remote SSH collection, subscription rate limits, `MachineDashboardRouter`, loopback HTTP `serve`, and bootstrap logging) remain authoritative and unchanged, with one small additive extension for distinct session-identity tracking.
- `design-docs/specs/command.md` (updated): updates `ai-usage-gauge dashboard` and documents the `ai-usage-gauge-app` UI flags (`--dashboard-only`, `--ui dashboard`, `--ui settings`) including resident control discovery and serialized state writes, while preserving all CLI subcommands, exit codes, and `AI_USAGE_GAUGE_DESKTOP_EXECUTABLE` / `CCUSAGE_GAUGE_DESKTOP_EXECUTABLE` override precedence.
- `design-docs/specs/design-rust-tauri-migration.md` (baseline retained for core domain history; desktop Tauri host section superseded): its native Rust incremental JSONL engine, pricing engine, SQLite cache upgrade rules, rate-limit fetchers, and on-disk compatibility matrix remain unchanged; its Tauri v2 tray/WebView host and custom-protocol HTML dialog sections are superseded by this specification.
- `verification/AppInvariants.lean` (preserved): all 16 formal Lean 4 invariant sections (including sole-icon lock, budget conservation, rate-limit backoff, collector fencing, single-flight coalescing, HTTP mutation gate, `cost_only` invariant, progressive dashboard unblocking, chart display mode, no-future-bucket timeline bounds, cycle synchronization between router and fetcher, and Kiro credit invariants) remain enforced and must pass `mise run verify:lean`.

## Scope and Goals

1. **Complete Tauri removal**: Eliminate `tauri`, `tauri-build`, `tauri-macros`, `wry`, `tao`, `src-tauri/tauri.conf.json`, `src-tauri/build.rs`, `src-tauri/gen/`, all WebView/HTML dialog code, AND the legacy `@tauri-apps/api` dependency and `desktopTransport.ts` (`dashboard_request`) adapter in `frontend/`. Move the desktop crate from `src-tauri/` to `crates/ai-usage-app/` while preserving package/binary name `ai-usage-gauge-app` and library name `ai_usage_gauge_app`.
2. **Zero-GPU resident menu-bar architecture**: Run resident menu-bar mode using native AppKit (`NSApplication` with `ActivationPolicy::Accessory`) + `tray-icon` + `muda` + `tiny-skia` + Tokio pollers + an authenticated ephemeral loopback HTTP control server without initializing GPUI, Metal, or any GPU context.
3. **On-demand GPUI child processes**: Launch Dashboard (`--ui dashboard`, `--dashboard-only`) and Settings (`--ui settings`) windows in dedicated short-lived GPUI child processes spawned from the same executable so closing all GPUI windows exits the child cleanly and macOS reclaims 100% of Metal/GPU/VRAM resources.
4. **Translucent Bento GPUI UI via `../emaki/crates/emaki-gpui`**: Build native macOS vibrancy Dashboard and Settings windows using `gpui::WindowBackgroundAppearance::Blurred`, `emaki_gpui::kit::bento`, and `emaki_gpui::kit::charts::{DonutGauge, QuotaBar, StackedBarChart}`.
5. **Toolchain, Linux CI resolution, packaging, and version bump**: Pin `rust = "1.100.0"` in `mise.toml` and `.github/workflows/linux-amd64-build.yml`, specify reproducible sibling `../emaki` provisioning for clean Linux checkouts, decouple desktop builds and packaging scripts from Tauri and `frontend/dist`, and bump version to `0.9.0` in `VERSION`, `Cargo.toml`, `Cargo.lock`, and `Resources/MenuBarInfo.plist`.

## Workspace, Crate Boundaries, and Toolchain

### Cargo Workspace Layout

| Crate Path | Package Name | Output | Ownership |
| --- | --- | --- | --- |
| `crates/ai-usage-core` | `ai-usage-core` | rlib | Core domain, scanners, pricing, SQLite caches (including additive `daily_sessions`, `daily_session_gaps`, and `session_coverage_ranges` for exact distinct session counts), rate limits, remote SSH collector (with per-machine attempt outcomes on coalesced refresh), `MachineDashboardRouter`, `DashboardHTTPServer`, `DashboardAPIClient`, desktop executable resolution. No GUI, AppKit, or GPUI dependencies so headless Linux builds compile only core + CLI. |
| `crates/ai-usage-cli` | `ai-usage-cli` | `ai-usage-gauge` | Unchanged headless CLI (`config-check`, `usage-snapshot`, `rate-limits`, `serve`, `dashboard`, `client ...`). |
| `crates/ai-usage-app` | `ai-usage-gauge-app` | `ai-usage-gauge-app` | Pure Rust macOS desktop application containing both the zero-GPU resident menu-bar runtime (`AppKit` + `tray-icon` + `muda` + `tiny-skia` + authenticated loopback control server) and the on-demand GPUI UI runtime (`emaki-gpui` Dashboard and Settings views). |

### Dependency and Rust Version Contract

- `mise.toml` pins `rust = "1.100.0"` (matching `../emaki`'s `rust-version = "1.100"` and `edition = "2024"`).
- Root `Cargo.toml`:
  - Uses `resolver = "3"` and `members = ["crates/ai-usage-core", "crates/ai-usage-cli", "crates/ai-usage-app"]`.
  - Sets `[workspace.package] version = "0.9.0"` and keeps `edition = "2021"` for existing crates to avoid unrelated edition churn in `ai-usage-core` and `ai-usage-cli` while Cargo builds `emaki-gpui` under its own `edition = "2024"`.
  - Removes `tauri` and `tauri-build` completely.
  - Declares workspace dependencies:
    - `emaki-gpui = { path = "../emaki/crates/emaki-gpui" }`
    - `gpui = { package = "gpui-pre", version = "=0.3.14", default-features = false }`
    - `gpui_platform = { package = "gpui-pre-platform", version = "=0.3.14", default-features = false }`
    - `tray-icon = "0.25"` and `muda = "0.20"`
  - On macOS (`[target.'cfg(target_os = "macos")'.dependencies]` in `crates/ai-usage-app/Cargo.toml`):
    - `gpui_platform = { workspace = true, features = ["runtime_shaders", "font-kit"] }` (matching `../emaki/crates/emaki-gpui/Cargo.toml` so GPUI resolves a single unified feature set without duplicate compilation)
    - `objc2 = "0.6"`, `objc2-app-kit = "0.3"`, `objc2-foundation = "0.3"`, `dispatch2 = "0.3"` (matching versions already unified in lockfiles).
- `crates/ai-usage-app/assets/` retains `claude-template.png` and `chatgpt-template.png` statically embedded via `include_bytes!`.

### Clean-Checkout Linux Release Resolution (`.github/workflows/linux-amd64-build.yml`)

Cargo loads every workspace member manifest and resolves all path dependencies (including target-specific dependencies) into the shared `Cargo.lock` graph before filtering compilation by `-p ai-usage-core -p ai-usage-cli`. Consequently, a single-repo checkout of `ai-usage-gauge` without a sibling `../emaki` directory cannot satisfy `Cargo.toml`'s `emaki-gpui = { path = "../emaki/crates/emaki-gpui" }` requirement.

To keep the Linux amd64 headless CLI release workflow reproducible from a clean checkout without dropping `crates/ai-usage-app` from the root workspace or dropping `../emaki` on macOS:

1. **Toolchain update**: Update `.github/workflows/linux-amd64-build.yml` from `toolchain: "1.98.1"` to `toolchain: "1.100.0"` (matching `mise.toml` and `emaki-gpui`'s `rust-version = "1.100"`).
2. **Sibling checkout layout**: Provision the CI runner workspace with two sibling checkouts so `../emaki/crates/emaki-gpui` resolves cleanly relative to the repository root:
   - Check out `ai-usage-gauge` into `${{ github.workspace }}/ai-usage-gauge` (`path: ai-usage-gauge`, `persist-credentials: false`).
   - Check out `tacogips/emaki` at the exact pinned commit SHA matching `Cargo.lock` (baseline `4153547fcbb444fc787ddab77b59d562a441f6bc`, updated whenever `../emaki` advances) into `${{ github.workspace }}/emaki` (`repository: tacogips/emaki`, `ref: <pinned-sha>`, `path: emaki`, `persist-credentials: false`).
   - **Authorization boundary**: If `tacogips/emaki` is public, standard checkout needs no credentials. If `tacogips/emaki` is private, the workflow checkout step requires an authorized read-only token secret (e.g., `secrets.EMAKI_READ_TOKEN`) configured in repository settings. This authorization prerequisite and workflow-ownership scope note is explicitly recorded in `design-docs/user-qa/2026-12-11-gpui-migration-decisions.md`.
3. **Headless-only Linux compilation, browser assets, smoke test, and shared archive upload path**:
   - The frontend build step runs in `working-directory: ai-usage-gauge/frontend` (`bun install --frozen-lockfile`, `bun run check`, `bun test`, `bun run build`) so browser assets are built at `ai-usage-gauge/frontend/dist`.
   - The Linux amd64 build and verification step runs in `working-directory: ai-usage-gauge`:
     - `cargo test --locked -p ai-usage-core -p ai-usage-cli`
     - `cargo build --locked --release -p ai-usage-cli --target x86_64-unknown-linux-gnu`
     - Stages `dist/linux-amd64` (binary + `frontend/dist` -> `share/ai-usage-gauge/web/` + `LICENSE` + `README.md`), runs `scripts/smoke-dashboard.sh --port 18083 --binary dist/linux-amd64/bin/ai-usage-gauge --installed-assets`, and archives the release tarball at `ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz`.
   - The separate `actions/upload-artifact` step reads the exact same staged archive path: `path: ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz` with `if-no-files-found: error` preserved so a missing archive always fails CI.
   - Linux never compiles `ai-usage-gauge-app`, `emaki-gpui`, `gpui-pre`, or any GUI/X11/Wayland/AppKit crate.

### Source Module Organization (< 1000 Lines per File)

Inside `crates/ai-usage-app/src/`:

- `lib.rs`: Public library exports for unit/integration tests (`tray_icons`, `tray_menu`, `settings_model`, `control_protocol`, `launch_at_login`, `dashboard_model`, `state_lock`).
- `main.rs`: CLI argument parsing and mode dispatch strictly BEFORE any AppKit or GPUI initialization.
- `runtime.rs`: Shared `AppRuntime` bootstrap (`ai-usage-core` logger, config, locked state load, registry, SQLite seed, `SnapshotService`, `MachineCollector`, `RateLimitUsageService`, `MachineDashboardRouter`, LiteLLM pricing refresh, persist-before-publish `apply_settings_toggle`, and coalesced `refresh_committed`).
- `state_lock.rs`: User-only `0600` advisory file lock (`<state_dir>/state.lock` via `flock(LOCK_EX)`) and fail-closed `<state_dir>/control.json` discovery file read/write/cleanup helpers (verifying `0700` dir, regular single-link `0600` file, current-user ownership, and live PID).
- `control_protocol.rs`: Authenticated loopback HTTP control protocol types, request validation, constant-time bearer token verification, and HTTP client/server framing.
- `control_server.rs`: Ephemeral `127.0.0.1:0` loopback control server hosted inside the resident daemon.
- `child_manager.rs`: Spawns and tracks at most one child process per UI kind (`dashboard`, `settings`), hands off the per-session bearer token over stdin, activates an already-running child PID via `NSRunningApplication`, reaps exited children, and provides bounded `terminate_all()` (`SIGTERM` -> up to 500ms -> `SIGKILL`) invoked by the resident shutdown coordinator. `ChildManager` never reads, writes, or removes `<state_dir>/control.json`.
- `tray_runtime.rs`: macOS AppKit `NSApplication` (`ActivationPolicy::Accessory`) + `tray-icon` + `muda` setup, main-thread `thread_local!` state, `dispatch2` main-thread diff application, background Tokio pollers (rate-limit poller, usage collector poller, non-blocking tray renderer), and menu event handlers.
- `tray_icons.rs`: Platform-independent `tiny-skia` template status strip renderer (Budget, Claude, Codex, Gemini, Muse, Kiro fill logos + opaque ratio glyphs) and colored remaining-% menu usage bar renderer (`<=15%` red, `<=35%` yellow, `<=65%` green-yellow, `>65%` green).
- `tray_menu.rs`: Pure `TrayViewModel`, `build_vendor_menu_sections`, figure-space tabular percentage alignment (`U+2007`/`U+2012`), `/W` / `/5h` / `Credit` rows, and reset datetime + countdown formatters.
- `settings_model.rs`: Pure Rust settings state snapshot, toggle request types, validation helpers (`validate_budget_usd`, `validate_custom_hours`, `validate_refresh_interval_seconds`, `apply_*_update`), and `PieChartId` key/label mapping (replaces the HTML-rendering parts of `dialogs.rs`).
- `launch_at_login.rs`: Unchanged macOS `SMAppService.mainAppService` FFI + `CCUSAGE_GAUGE_E2E_OPEN_MENU=1` mock.
- `dashboard_model.rs`: Pure, headless-testable data transformations for Dashboard KPIs (including exact/partial/unavailable `Sessions` display formatting), bucket timeline generation (enforcing `AppInvariants.lean` Section 11 no-future-bucket bounds), series grouping (`model`, `machine`, `subdirectory`, `modelEffort`), deterministic series color assignment, global directory label allocation, and machine/directory breakdown aggregation.
- `ui/mod.rs`: Shared GPUI application bootstrap (`WindowBackgroundAppearance::Blurred`, transparent titlebar, `NSApplicationActivationPolicy::Regular` promotion + `cx.activate(true)`, `on_window_closed` -> `cx.quit()`, `Cmd+W`/`Cmd+Q` keybindings).
- `ui/backend.rs`: Unified `UiBackend` abstraction supporting `ControlHttpBackend` (tray-spawned child or direct UI attached to a discovered live resident) and `OfflineOrStandaloneBackend` (standalone `--dashboard-only`, or direct `--ui settings` using locked `state.lock` read-modify-write when no resident is running).
- `ui/dashboard.rs`: Root GPUI Dashboard view (top control bar, coalesced committed Refresh flow, background polling, responsive Bento grid, state synchronization).
- `ui/dashboard_panes.rs`: Modular Bento panes for KPI stat tiles (Total Cost, Budget `DonutGauge`, Total Tokens, distinct `Sessions`), Subscription Usage card (`QuotaBar` + `DonutGauge` for all 5 providers), and Machines & Directory breakdown panes.
- `ui/settings.rs`: Translucent Bento Settings GPUI view with persist-before-publish toggle updates, inline error banner on failure, and live-sync updates.

## Process Architecture and Zero-GPU Invariant

### Execution Modes

`ai-usage-gauge-app` selects one mode in `main()` before initializing any windowing or graphics framework:

1. **Resident Menu-Bar Mode (`ai-usage-gauge-app`, default)**:
   - Acquires `<state_dir>/state.lock` (`LOCK_EX`) and checks `<state_dir>/control.json` for an existing live resident owner (valid mode-`0600` file, alive PID, and authenticated `200` `/api/health`). If a live resident already owns this state directory, logs `resident_already_running`, releases `state.lock`, and exits cleanly (`0`) without publishing a second descriptor, binding a control server, or mutating state.
   - When confirmed as the sole owner: loads the latest `state.json` from disk, initializes `NSApplication::sharedApplication` with `NSApplicationActivationPolicy::Accessory` on the main thread, builds `AppRuntime`, starts the background Tokio runtime + ephemeral loopback control server (`127.0.0.1:0`), enables `mutation_active = true`, atomically writes `<state_dir>/control.json` (mode `0600`), and releases `state.lock`.
   - Builds `muda::Menu` and `tray_icon::TrayIcon` on the main thread and runs `NSApp.run()`.
   - **Zero-GPU invariant**: Never calls `gpui::Application`, `gpui_platform::current_platform`, Metal APIs, or GPU context creation. GPU utilization and VRAM allocation in the resident process are strictly `0`.
   - If `config.dashboard_autostart` is `true`, the resident spawns the on-demand `--ui dashboard --control-port <port>` child process after the control server starts; the resident process itself still initializes zero GPU resources.
   - On clean exit (`Quit`, `SIGINT`, `SIGTERM`), follows the revoke-before-release shutdown sequence below (revoking resident mutation authority before removing `<state_dir>/control.json` under `state.lock`), stops the control server, and terminates tracked UI child processes.
2. **Dashboard GPUI Mode (`ai-usage-gauge-app --ui dashboard [--control-port <port>]` or `--dashboard-only`)**:
   - Launches GPUI via `Application::with_platform(gpui_platform::current_platform(false))`, opens one translucent Bento Dashboard window, and terminates the process cleanly (`cx.quit()`) as soon as all GPUI windows close.
   - **Backend selection**:
     - `--ui dashboard --control-port <port>`: reads the one-line bearer token from `stdin` and attaches to `ControlHttpBackend` against `127.0.0.1:<port>`.
     - `--ui dashboard` (direct invocation without `--control-port`): probes `<state_dir>/control.json` (validating ownership/mode, live PID, and loopback `/api/health`); if a live resident responds, attaches to `ControlHttpBackend` so no second collector or SQLite contention is created. If no live resident is present, runs standalone `InProcessBackend` with zero TCP listener.
     - `--dashboard-only` (invoked by `ai-usage-gauge dashboard`): runs standalone `InProcessBackend` with zero TCP listener, preserving the exact documented CLI `dashboard` isolation contract.
3. **Settings GPUI Mode (`ai-usage-gauge-app --ui settings [--control-port <port>]`)**:
   - Launches GPUI, opens one translucent Bento Settings window, and exits cleanly when closed.
   - **Backend selection and authoritative writer contract**:
     - `--ui settings --control-port <port>`: reads the one-line bearer token from `stdin` and attaches to the resident's `ControlHttpBackend`.
     - `--ui settings` (direct invocation without `--control-port`): probes `<state_dir>/control.json`; if a live resident responds, attaches directly to the resident's `ControlHttpBackend` so every edit goes through the resident's single authoritative writer and live-syncs the tray immediately. If no resident is running, runs in `OfflineSettingsBackend` (serialized under `<state_dir>/state.lock` as specified below).
4. **Invalid CLI arguments**: Print a concise error to `stderr` and exit with code `2`.

### Child Process Lifecycle and macOS `.app` Bundle Activation

- **Spawning inside `AIUsageGauge.app`**: `LSMultipleInstancesProhibited = true` in `Resources/MenuBarInfo.plist` is enforced by LaunchServices (`open`, Finder), not by POSIX `fork`/`exec` (`std::process::Command::new(std::env::current_exe()?)`). Spawning the same binary from inside `AIUsageGauge.app/Contents/MacOS/ai-usage-gauge-app` therefore succeeds reliably.
- **Overriding inherited `LSUIElement = true`**: Because macOS AppKit reads `LSUIElement = true` from the enclosing `.app/Contents/Info.plist` for child executables inside `Contents/MacOS/`, every GPUI child process explicitly sets `NSApplicationActivationPolicy::Regular` and invokes `cx.activate(true)` (and `NSApp.activateIgnoringOtherApps(true)` if needed) upon opening its window so the Dashboard or Settings window immediately comes to the foreground and accepts keyboard input (`Cmd+W`, `Cmd+Q`, Escape).
- **Single-window-per-kind de-duplication and shutdown delegation**: `ChildManager` in the resident process tracks `Option<TrackedChild>` separately for `Dashboard` and `Settings`.
  - Before spawning, it polls `try_wait()` to reap exited children.
  - If a child of the requested kind is still running, the resident activates that child's PID via `NSRunningApplication::runningApplicationWithProcessIdentifier(pid)` instead of spawning a second duplicate process.
  - `ChildManager` owns ONLY child-process lifecycle (`terminate_all()` sends `SIGTERM` to active UI children, waits up to 500ms for clean exit, and force-kills stragglers). It never touches `<state_dir>/control.json` or the control listener.
  - Every resident exit trigger (tray menu `Quit`, `SIGINT`, and `SIGTERM`) routes through the single resident shutdown coordinator (`Revoke-before-release resident shutdown` below), which revokes mutation authority and removes `<state_dir>/control.json` under `state.lock` BEFORE stopping the control listener, invoking `ChildManager::terminate_all()`, and terminating `NSApp`.

## Loopback Control IPC and Authoritative Settings Writer Contract

### Transport, Discovery, and Security Gate

- The resident daemon binds strictly to `127.0.0.1:0` (IPv4 loopback, OS-assigned ephemeral port). It never binds `0.0.0.0`, IPv6 any-address, or the user's `dashboardPort` (avoiding collision with `ai-usage-gauge serve`).
- At startup, the resident generates a 256-bit cryptographically random hex token in memory (`64` hex chars).
- **Tray-spawned children**: When spawning a GPUI child with `--control-port <port>`, the resident configures `Stdio::piped()` on child `stdin`, writes `<token>\n`, flushes, and closes the write end. The token never appears in process arguments (`argv`), environment variables, or persistent logs.
- **Direct-invocation discovery (`<state_dir>/control.json`)**: While holding `<state_dir>/state.lock`, the resident atomically writes `<state_dir>/control.json` (`{"pid":<u32>,"port":<u16>,"token":"<64-hex>","startedAt":"<iso8601>"}`) with mode `0600` inside the `0700` current-user-owned state directory. Both writer and reader fail closed on symlinks, hard links, non-regular files, wrong ownership, or permissions broader than `0600` (never following or repairing unsafe objects). Stale descriptors whose PID is dead (`kill(pid, 0)` fails with `ESRCH`) or whose loopback port refuses connection are ignored (and replaced atomically under `state.lock` when a new resident starts).
- Every HTTP request to the resident control server passes a fail-closed gate BEFORE body decoding or route dispatch:
  1. Reject `OPTIONS` with `405 method_not_allowed`.
  2. Require exact `Host` header matching `127.0.0.1:<port>`.
  3. Require exact constant-time match on `X-AI-Usage-Gauge-Control-Token: <token>`; missing or mismatched token returns `403 forbidden`.
  4. Enforce request body limit `<= 1 MiB` (`MAX_IPC_BODY_BYTES`).
- Once authenticated:
  - Requests to `/api/*` dispatch directly to `MachineDashboardRouter::route(...)` with `is_trusted_ipc: true` (reusing all dashboard query, machine, subdirectory, rate-limit, budget, and state routes identically).
  - `GET /control/settings` returns `200` with `SettingsSnapshot` JSON (`router.state` + `LaunchAtLoginController::status()`).
  - `POST /control/settings/toggle` decodes `SettingsToggleRequest` and executes the serialized persist-before-publish mutation flow below.
  - `POST /control/refresh` executes the committed coalesced refresh flow below and returns `200` (or `503` on total failure) ONLY after collection and rate-limit updates have committed.

### Authoritative Settings Writer, Exclusive Ownership, and Shutdown Transitions

To guarantee strictly one authoritative writer at every moment across startup, duplicate launch, queued mutations, shutdown, and offline fallback—with zero stale full-file overwrites, immediate tray sync, and honest persistence acknowledgment:

1. **Strict deadlock-free lock hierarchy**:
   - All resident operations acquire locks strictly in the fixed order:
     1. In-process `settings_mutation_gate` (mutex guarding `mutation_active: bool` and resident settings commits),
     2. Cross-process advisory `<state_dir>/state.lock` (`flock(LOCK_EX)`, mode `0600`),
     3. In-process `router.state` / `fetcher_state` write locks.
   - No path ever acquires `settings_mutation_gate` while holding `state.lock`, guaranteeing shutdown and queued requests can never deadlock.
2. **Exclusive resident ownership on startup (reject duplicate resident)**:
   - Startup acquires `state.lock` (`LOCK_EX`) and checks `<state_dir>/control.json` (fail-closed on unsafe object/mode).
   - If an existing descriptor points to a live PID (`kill(pid, 0) == 0`) that answers `200` on `GET /api/health` with its recorded token, the second resident MUST NOT publish a descriptor, start a control server, or accept mutations: it releases `state.lock`, logs `resident_already_running`, and exits cleanly (`0`).
   - Only when no live owner exists does the resident load the latest `state.json` from disk (picking up any prior offline edits), bind its ephemeral control server, set `mutation_active = true`, atomically publish `control.json`, and release `state.lock`.
3. **Resident mutation (`POST /control/settings/toggle`) — Authority-Checked Persist-Before-Publish**:
   - Acquires `settings_mutation_gate`. If `!mutation_active`, immediately releases the gate and returns HTTP `503 {"error":"resident_shutting_down","message":"Resident is shutting down; setting was not saved."}` (explicitly rejecting queued or late writes with zero disk mutation).
   - Acquires `state.lock` (`LOCK_EX`) and verifies that `<state_dir>/control.json` still matches self `pid` and `token` (failing closed with `503` if ownership is no longer held).
   - Clones current authoritative `router.state` into `candidate` and applies the requested toggle (enforcing sole-icon lock for `icon`, `menu_bar_cost_only` rules for `Budget` ratio, and `ResetWindowCalculator::changing` for `cycle`). For `launchAtLogin`, calls `LaunchAtLoginController::set_enabled` and fails closed if `Err`.
   - For all `AppState` mutations, persists `candidate` atomically via `StateStore::save(&candidate)` **before** mutating in-memory state.
   - **On persistence failure**: Leaves `router.state` and `fetcher_state` untouched, releases `state.lock` then `settings_mutation_gate`, does not wake the tray with unsaved state, and returns HTTP `503 {"error":"state_persist_failed","message":"Could not save settings."}`.
   - **On persistence success**: Commits `candidate` into `router.state` (and atomically into `fetcher_state` when `reset_cycle` changed, preserving `AppInvariants.lean` Section 15), releases `state.lock` then `settings_mutation_gate`, signals `wake_render.notify_one()` (and `wake_refresh.notify_one()` when `reset_cycle` changed), and returns HTTP `200` with the authoritative `SettingsSnapshot`.
4. **Revoke-before-release resident shutdown (unified for tray `Quit`, `SIGINT`, and `SIGTERM`)**:
   - All shutdown entry points invoke this single ordered transition (never removing `<state_dir>/control.json` in `ChildManager` or before authority revocation):
   - Step 1: Acquire `settings_mutation_gate` (draining any single in-progress resident mutation and blocking all queued mutations).
   - Step 2: Set `mutation_active = false` so no queued or future resident mutation can ever acquire `state.lock` or write `state.json`.
   - Step 3: While holding `settings_mutation_gate`, acquire `state.lock` (`LOCK_EX`), remove `<state_dir>/control.json` (only if recorded `pid == self`), and release `state.lock`.
   - Step 4: Release `settings_mutation_gate`. Any queued resident toggle handlers immediately observe `mutation_active == false` and fail closed with `503 resident_shutting_down` without touching `state.lock` or `state.json`.
   - Step 5: Stop the loopback control listener, invoke `ChildManager::terminate_all()` (`SIGTERM` -> up to 500ms wait -> `SIGKILL`), and terminate `NSApp`.
   - Because `control.json` is removed only AFTER `mutation_active = false` and while draining is complete under `state.lock`, offline Settings can NEVER write while any resident write can still commit.
5. **Offline / direct Settings writer (`OfflineSettingsBackend`, when no live resident owns `<state_dir>`)**:
   - On every toggle:
     1. Acquires `state.lock` (`LOCK_EX`).
     2. While holding `state.lock`, checks `<state_dir>/control.json` for a live resident (alive PID + authenticated `/api/health`). If a live resident is present, releases `state.lock`, transitions to `ControlHttpBackend`, and dispatches the toggle to the resident's `POST /control/settings/toggle`.
     3. Otherwise (confirmed no live resident and resident mutation authority is absent/revoked), reloads the latest `state.json` from disk under `state.lock`, applies only the requested toggle to that fresh state, persists atomically via `StateStore::save(&candidate)`, and releases `state.lock`.
     4. Acknowledges the toggle ONLY after `StateStore::save` succeeds; returns `Err` without mutating displayed state if persistence fails.
6. **Resident shutdown / crash while direct Settings is open**:
   - On HTTP `503 resident_shutting_down`: direct Settings knows unambiguously that the resident rejected the write without mutating disk; it transitions to `OfflineSettingsBackend` (under `state.lock`), reloads authoritative `state.json`, and cleanly executes or prompts retry without stale overwrites.
   - On pre-response transport error (connection reset/refused with ambiguous commit status): neither tray-spawned nor direct Settings ever fakes success. Tray-spawned Settings displays an inline error banner (`"Resident menu-bar service is unavailable; setting was not confirmed."`). Direct Settings acquires `state.lock` to verify resident absence, transitions to `OfflineSettingsBackend`, reloads authoritative `state.json` from disk so checkboxes reflect exact persisted truth, and displays a visible inline notice that the previous request's outcome was unconfirmed.

### Committed Coalesced Refresh (`POST /control/refresh`)

- `MachineCollector` exposes per-machine attempt outcomes (`RefreshAllOutcome { attempted: Vec<String>, succeeded: Vec<String>, failed: Vec<String> }`) collected from each single-flight `refresh_machine_inner` task (preserving `AppInvariants.lean` Section 4 `single_flight_waiter_matches_leader`, so coalesced waiters receive the leader's exact attempt outcome).
- When `POST /control/refresh` is invoked on the resident daemon (or `backend.refresh()` in standalone mode):
  1. It awaits `runtime.collector.refresh_all_with_outcomes(None, Utc::now()).await` concurrently with `runtime.rate_limits.current().await` (when configured, updating `latest_rate_limits` under its own coalescing lock).
  2. Only AFTER both complete and new snapshots/failure statuses are committed to `MachineSnapshotStore` and `latest_rate_limits`, it signals `wake_render.notify_one()` so the tray reflects the committed refresh or stale/warning status immediately.
  3. Response status is derived **strictly from the completed current attempts**, NEVER from whether older cached/last-good snapshots remain in `MachineSnapshotStore`:
     - **Success** (`failed.is_empty()`): HTTP `200 {"status":"ok","refreshedAt":"<iso8601>","succeeded":[...],"failed":[],"machines":[...]}`.
     - **Partial failure** (`!succeeded.is_empty() && !failed.is_empty()`): HTTP `207 {"status":"partial","refreshedAt":"<iso8601>","succeeded":[...],"failed":[...],"machines":[...]}`.
     - **Total failure** (`!attempted.is_empty() && succeeded.is_empty()`, even when every failed machine still retains an older last-good snapshot marked `Stale`): HTTP `503 {"status":"failed","error":"refresh_failed","message":"Refresh failed for all enabled machines.","succeeded":[],"failed":[...],"machines":[...]}`.
- Dashboard GPUI Refresh flow:
  - Clicking `Refresh` sets `is_refreshing = true` (coalescing duplicate clicks while a refresh task is active), keeps the GUI thread completely responsive, and retains all last-good displayed data.
  - A background async task awaits `backend.refresh().await`. Only AFTER that completion resolves does it act on the outcome:
    - On `"ok"` (`200`): reloads dependent resources (`metrics`, `cost-series`, `budget`, `rate-limits`, `subdirectories`, `machines`, `machine-status`), updates the view, clears any prior refresh error banner, and clears `is_refreshing`.
    - On `"partial"` (`207`): reloads dependent resources so newly succeeded machines update immediately while failed machines retain last-good data, displays a visible non-blocking warning banner (`"Partial refresh: <N> machine(s) failed — showing last known data"`), and clears `is_refreshing`.
    - On `"failed"` (`503`) or transport/timeout error: retains all last-good displayed data untouched, displays a visible non-blocking error banner (`"Refresh failed — showing last known data"`), and clears `is_refreshing`.

## Resident Menu-Bar Tray Contract

All existing menu-bar visuals and behaviors are preserved verbatim without Tauri:

- **Status strip (`tray_icon::TrayIcon`)**:
  - 2x Retina template RGBA image (`36px` tall = `18pt @2x`, `with_icon_as_template(true)`) rendered by `TrayIconRenderer` using `tiny-skia`: area-proportional fill icons for `Budget`, `Claude`, `Codex`, `Gemini`, `Muse`, and `Kiro`, plus opaque anti-aliased monospaced-digit ratio glyphs (`45%`, `--`) when selected in `menuBarRatioLabels`.
  - Status title displays formatted USD cost (`$12`, `$—`, `$!`, `$12 !`) when `menuBarShowCost` is enabled, or empty when disabled.
  - Tooltip displays warning text on error, or budget summary + rate-limit summaries + active credit lines.
  - Anti-flicker deduplication (`TrayPresentationDedup`) skips icon/title/tooltip updates when inputs have not changed.
- **Native tray menu (`muda::Menu`)**:
  - Top action items (enabled): `Open dashboard`, `Refresh`, `Settings...`.
  - Separator + disabled (`enabled: false`) budget summary row (`<Cycle> spent $X.XX / $Y.YY` or `(no budget set)`).
  - Per-vendor display-only (`enabled: false`) sections for `Claude Code`, `Codex`, `Gemini`, `Muse`, and `Kiro`, filtered dynamically by `AppState.menu_usage_items`:
    - Section separator + disabled vendor header (`<Vendor>` or `<Vendor> — Stale|Unauthorized|Unavailable`).
    - Per-window / credit `muda::IconMenuItem` (`enabled: false`) carrying a `220x36` @2x colored remaining-% bar rendered by `render_usage_bar_icon` (`<=15%` red `(239,68,68)`, `<=35%` yellow `(234,179,8)`, `<=65%` green-yellow `(132,204,22)`, `>65%` green `(34,197,94)`) and figure-space (`U+2007`/`U+2012`) right-aligned percentage + `/W`, `/5h`, or `Credit` label.
    - Companion disabled `muda::MenuItem` showing `Reset: <HH:MM or MM/DD HH:MM> (<countdown>)` or `Reset: -`.
  - Bottom separator + `Quit`.
- **Main-thread safety**:
  - `TrayIcon`, `muda::Menu`, and all `MenuItem`/`IconMenuItem` handles are created and owned exclusively in a main-thread `thread_local!`.
  - Background Tokio tasks (`Task A` rate-limit poller, `Task B` usage collector poller, `Task C` non-blocking diff renderer, `Task D` LiteLLM 24h pricing refresh) never touch AppKit objects directly; `Task C` computes visual diffs and dispatches a `Send` `TrayUiUpdate` payload onto the main thread via `dispatch2::DispatchQueue::main().exec_async(...)`.
  - `muda::MenuEvent::set_event_handler` routes clicks (`open_dashboard`, `open_settings`, `refresh`, `quit`) to `ChildManager` (for open/focus), coalesced background refresh, and the unified revoke-before-release resident shutdown coordinator (for `quit`).

## Distinct Sessions KPI Data Contract (`ai-usage-core` Additive Extension)

To ensure the Dashboard's **Sessions** KPI tile reports an accurate distinct session count backed by real in-range observation evidence, strictly invariant to chart granularity (`15m`, `1h`, `6h`, `Daily`), never mislabeling 15-minute buckets or aggregate rows as sessions, and never fabricating or merging sessions from missing IDs:

1. **Identity validity and definition**:
   - A `TimestampedUsageEvent` contributes a valid session identity ONLY when `!event.session_id.trim().is_empty()` (Claude Code non-empty `sessionId`, Codex `session_meta.id` / file stem, Antigravity conversation UUID).
   - Events with missing or whitespace-only `session_id` (such as Claude JSONL assistant records where `envelope.session_id` is `None` in `crates/ai-usage-core/src/scanner/claude.rs`) are **NEVER** inserted into the distinct session set and **NEVER** merged into a synthetic `""` session. Instead, any matching in-range event lacking a valid `session_id` marks identity coverage as incomplete for that scope.
   - Two distinct valid sessions whose events fall in the same 15-minute bucket count as **2**.
   - One valid session whose events span multiple 15-minute buckets or multiple days within `[start, end)` counts as **1**.
   - Changing chart granularity (`15min`, `hourly`, `6hour`, `daily`) NEVER alters `sessionCount` or `sessionCountStatus` for the same `[start, end)`, `machine`, and `directory` filters.
2. **Exact in-range observation evidence & additive `ai-usage-core` storage contract**:
   - **Partially selected days (half-open `[start, end)` where `start` or `end` is not a local midnight, e.g., `recent12h`)**:
     - Do **NOT** use day-level min/max extrema (which would falsely count a session with events at `08:00` and `22:00` during `[09:00, 21:00)`), and do **NOT** infer raw coverage from `retention_floor` or from empty `rolling_events` (because `SnapshotService` narrows live scans via `live_scan_floor`, skips pre-watermark files via `cached_today_watermark`, and publishes progressive partial-slice snapshots).
     - Record the actual raw-event interval scanned by `SnapshotService` explicitly on `CostSnapshot`:
       - `#[serde(default, skip_serializing_if = "Option::is_none")] pub raw_events_observed_from: Option<DateTime<Utc>>`
       - `#[serde(default, skip_serializing_if = "Option::is_none")] pub raw_events_observed_through: Option<DateTime<Utc>>`
       - Populated strictly from actual scan provenance:
         - Pre-seeded SQLite-only startup snapshot (`load_cached_snapshot`) or progressive mid-scan snapshot (incomplete time slices): `raw_events_observed_from = None`, `raw_events_observed_through = None`.
         - Completed watermarked live-day scan (`cached_today_watermark = Some(wm)`): `raw_events_observed_from = Some(wm)`, `raw_events_observed_through = Some(now)` (explicitly excluding the SQLite-cached `[today_start, wm)` prefix whose raw files were skipped).
         - Completed non-watermarked scan covering `[live_scan_floor, today]`: `raw_events_observed_from = Some(local_midnight_utc(live_scan_floor, tz))`, `raw_events_observed_through = Some(now)`.
     - **Merge propagation (`crates/ai-usage-core/src/aggregation/merge.rs`)**: Inside `CostSnapshotMerge::merge`, when `id == "local"` is eligible and included, carry forward `snap.raw_events_observed_from`, `snap.raw_events_observed_through`, `snap.daily_sessions`, `snap.daily_session_gaps`, and `snap.session_covered_days` verbatim into the merged `CostSnapshot` alongside `snap.rolling_events` and `snap.live_day_watermark`. When `local` is absent or excluded, leave those local bounds `None` / empty. Never substitute multi-machine `latest_generated_at` or request `now` for `raw_events_observed_through`.
     - **Effective rolling cutoff and half-open evaluation on `local`**:
       - Existing `/api/metrics` cost/token range bounds `[start, end)` remain unchanged.
       - For any partially selected sub-interval `[part_start, part_end)` on `local` (for example `recent12h` resolved at request time `now`, which is normally slightly later than the last committed scan clock `obs_through`), anchor the effective Sessions observation cutoff to the committed local scan bound:
         - When `raw_events_observed_from == Some(obs_from)` and `raw_events_observed_through == Some(obs_through)`:
           - Compute `effective_end = min(part_end, obs_through)`.
           - If `part_start >= effective_end` (the committed snapshot predates the entire requested interval), the interval has zero observed coverage (`incomplete_coverage = true`).
           - Otherwise, evaluate exact unfloored `CostSnapshot.rolling_events` strictly within half-open `part_start <= event.timestamp < effective_end` and `dir_filter.matches("local", event.directory.as_deref())`: valid non-empty `event.session_id` values insert `("local", event.agent, event.session_id)` into the distinct set; empty/whitespace `event.session_id` values set `has_missing_identity = true` without adding to the set.
           - The partial interval has **authoritative raw coverage** iff `obs_from <= part_start && part_start < effective_end` (so an ordinary `recent12h` read at `14:00:01` against a complete snapshot committed through `14:00:00` with `obs_from <= 02:00:01` returns `"exact"` for both `0` and nonzero sessions over `[02:00:01, 14:00:00)`).
           - Whenever `obs_from > part_start` (e.g., a warm-cache watermark at `10:00` inside `[02:00, 14:00)`, or a `12h` window crossing midnight into cached Yesterday where `obs_from == today_midnight > part_start`), mark `incomplete_coverage = true` so the query NEVER returns `"exact"` (reporting `"partial"` with `"<count>+"` when verified sessions were observed inside `[obs_from, effective_end)`, or `"unavailable"` with `"—"` when none were observed).
         - When `raw_events_observed_from` or `raw_events_observed_through` is `None` (pre-seeded SQLite-only startup snapshot, progressive mid-scan snapshot, or excluded `local` machine), mark `incomplete_coverage = true` so the query NEVER returns `"exact"`.
       - Existing SQLite live-day watermark and rolling-cost behavior remain completely preserved.
   - **Whole local calendar days (where `[start, end)` aligns to local midnights, e.g., `today`, `yesterday`, `week`, `month`, `custom`)**:
     - Every event recorded on local calendar day `d` lies strictly inside `[local_midnight(d), local_midnight(d + 1))`, so per-day distinct session membership is exact.
     - Carry additive `#[serde(default, skip_serializing_if = "Vec::is_empty")] pub daily_sessions: Vec<DailySessionEntry>` (`{ day, machine, agent, session_id, directory }`, strictly non-empty `session_id`), `#[serde(default, skip_serializing_if = "Vec::is_empty")] pub daily_session_gaps: Vec<DailySessionGap>` (`{ day, machine, directory }` recording days/directories containing at least one empty-`session_id` event), and `#[serde(default, skip_serializing_if = "Vec::is_empty")] pub session_covered_days: Vec<String>` on `CostSnapshot`.
     - In `aggregates-local.sqlite3` (`UsageAggregationCache`, preserving `PRAGMA user_version = 1` and zero destructive reset of legacy caches), idempotently create three additive local-only tables:
       - `daily_sessions(day TEXT NOT NULL, agent TEXT NOT NULL, session_id TEXT NOT NULL, directory TEXT NOT NULL, PRIMARY KEY(day, agent, session_id, directory))` (empty string `""` in `directory` encodes `None`; `session_id` is always non-empty).
       - `daily_session_gaps(day TEXT NOT NULL, directory TEXT NOT NULL, PRIMARY KEY(day, directory))` (records presence of any missing-`session_id` event for `(day, directory)`).
       - `session_coverage_ranges(since_day TEXT NOT NULL, through_day TEXT NOT NULL, PRIMARY KEY(since_day, through_day))`.
     - Native local day writes (completed historical days and watermarked live-day updates) persist `daily_sessions` and `daily_session_gaps` in the same SQLite transaction as `daily_metrics` and `session_metrics`.
   - **Legacy local days and remote SSH machines**: Pre-v0.9 cached local days lacking `session_coverage_ranges` whose original logs are absent, and remote SSH machines (whose remote `ccusage --json` aggregate payloads lack session-level identity/directory attribution), are classified as uncovered (`incomplete_coverage = true`) with zero fabricated counts.
3. **Coverage classification and additive `/api/metrics` fields**:
   - Deduplicate all valid matching session observations across selected eligible machines and days by `(machine, agent, session_id)` into a set of size `distinct_count`.
   - Classify `sessionCountStatus`:
     - `"exact"`: Every selected eligible machine and day/sub-day portion in `[start, end)` has authoritative observation coverage AND `has_missing_identity == false` -> `sessionCount: Some(distinct_count)`, `sessionCountStatus: "exact"`.
     - `"partial"`: At least one selected eligible machine/day has authoritative coverage AND either another selected machine/day lacks coverage OR `has_missing_identity == true` (with `distinct_count > 0`, or verified covered days alongside incomplete scope) -> `sessionCount: Some(distinct_count)`, `sessionCountStatus: "partial"`. (Exception: if `distinct_count == 0` AND `has_missing_identity == true` with no confirmed valid sessions anywhere in scope, emit `"unavailable"` rather than misleading `"0+"`.)
     - `"unavailable"`: No selected eligible machine/day has authoritative observation coverage (e.g., SSH-only filter, unbackfilled legacy-only scope, unsupported historical partial-day query, or no snapshot), OR only missing-ID events exist with zero valid IDs -> `sessionCount: None`, `sessionCountStatus: "unavailable"`.
   - Emit `sessionCount` (omitted when `None`), `sessionCountStatus`, and optional `sessionObservedThrough` (RFC 3339 timestamp set to `effective_end` whenever a rolling/partial Sessions interval is anchored to the committed snapshot's `raw_events_observed_through` earlier than the requested `end`) additively in `GET /api/metrics` (backward-compatible with all existing CLI and browser consumers).
4. **Dashboard KPI rendering**:
   - `"exact"`: value `"<count>"`, detail `"Distinct sessions"` (or `"Distinct sessions (as of HH:MM)"` when `sessionObservedThrough` is present).
   - `"partial"`: value `"<count>+"`, detail `"Verified sessions only (incomplete scope)"`.
   - `"unavailable"` (or missing fields): value `"—"` (`U+2014`), detail `"Unavailable for selected scope"`.

## Translucent Bento GPUI UI Contract

Both GPUI windows use `gpui::WindowBackgroundAppearance::Blurred`, a transparent titlebar, and `emaki_gpui::kit::bento::BentoTheme::from_window_appearance(window.appearance())` so surfaces, borders, text, and charts adapt automatically to macOS Light and Dark appearances.

### Dashboard GPUI Window (`--ui dashboard` / `--dashboard-only`)

Default window size `1080 x 760` (min `820 x 560`), scrollable vertical Bento layout over `.bg(theme.window_tint)`:

1. **Top Control Bar (`bento_card`)**:
   - **Range presets**: `12h` (`recent12h`), `Today` (`today`), `Yesterday` (`yesterday`), `Week` (`week`), `Month` (`month`). Default: `Today` (or restored from `GET /api/dashboard-state`).
   - **Granularity**: `15m` (`15min`), `1h` (`hourly`), `6h` (`6hour`), `Daily` (`daily`).
   - **Metric**: `Cost` (USD), `Tokens` (total tokens).
   - **Stack-by**: `Model` (`model`), `Machine` (`machine`), `Directory` (`subdirectory`, passes `directoryBreakdown=true`), `Effort` (`modelEffort`, passes `effortBreakdown=true`).
   - **Machine filter**: `All` toggle plus one pill per enabled machine from `GET /api/machines`; selecting specific machines scopes `machine=<id>` across `metrics`, `cost-series`, `budget`, and `subdirectories` queries (clearing directory filters for unchecked machines).
   - **Refresh button**: Triggers the coalesced committed refresh flow (`backend.refresh().await` before dependent reloads), keeping the window responsive and retaining last-good data while pending or on error.
2. **KPI Bento Stat Tiles Row**:
   - Four translucent KPI tiles across a horizontal row:
     - **Total Cost**: `bento_stat_tile("Total Cost", "$X.XX", range_label, &theme)`.
     - **Budget**: Translucent tile embedding `emaki_gpui::kit::charts::DonutGauge` (`mode(QuotaBarMode::Used)`, `with_threshold_colors()`, `bento_theme(&theme)`) displaying budget utilization % and `$spent / $budget` + remaining/overage + active cycle label (or `No budget` when unset).
     - **Total Tokens**: `bento_stat_tile("Total Tokens", compact_total, "In / Out / Cache", &theme)`.
     - **Sessions**: `bento_stat_tile("Sessions", session_value, session_detail, &theme)` backed strictly by `GET /api/metrics`'s `sessionCount` / `sessionCountStatus` contract above (exact count, `"<count>+"` when partial, `"—"` when unavailable; never bucket count).
3. **Subscription Usage Bento Card**:
   - `bento_card(&theme)` with `bento_section_header("Subscription Usage", updated_subtitle, &theme)`.
   - Renders all five providers (`Claude Code`, `Codex`, `Gemini`, `Muse`, `Kiro`) in a responsive Bento sub-grid:
     - Window providers (`Claude Code`, `Codex`, `Gemini`, `Muse`): compact `DonutGauge` (remaining-% health in `QuotaBarMode::Remaining` with `with_threshold_colors()`) + two `QuotaBar` rows (`QuotaBarMode::Remaining`, `ThresholdStops::default()` = `15% / 35% / 65%`, `bento_theme(&theme)`, label `Weekly (/W)` / `5-Hour (/5h)`, `reset_subtitle` formatted with local datetime + countdown).
     - Credit provider (`Kiro`): `DonutGauge` + `QuotaBar` (remaining credit % when `used_percent` is available, or balance readout + reset subtitle; muted status badge when `Stale`/`Unauthorized`/`Unavailable`).
4. **Interactive Stacked Bar Chart Bento Pane**:
   - `bento_card(&theme)` with `bento_section_header(metric_title, stack_and_total_subtitle, &theme)`.
   - Embeds `Entity<emaki_gpui::kit::charts::StackedBarChart>` configured with `ChartTheme::from_bento(&theme)`, currency or compact-token `ValueFormatter`, `show_legend: true`, `show_gridlines: true`.
   - Provides interactive hover tooltip breakdown, width-aware X-axis labels, and clickable legend series toggles directly from `StackedBarChart`.
   - Bucket timeline construction strictly enforces `AppInvariants.lean` Section 11 (clamping sub-daily end to `now + 1s`, daily end to next local midnight, guarding stale granularity responses) and Section 9 (`chartDisplayMode`: loading indicator when empty and loading, chart whenever rows exist, empty message when loaded and empty).
5. **Machines & Directory Breakdown Bento Panes**:
   - Two side-by-side `bento_card(&theme)` panes:
     - **Machines**: Enabled machines with health status badge (`Healthy`, `Stale`, `Error`, `Loading`), range cost & tokens, proportional share bar, and click-to-filter interaction.
     - **Directories**: Discovered directories from `GET /api/subdirectories` with globally unique allocated labels (explicit display name if set, otherwise deepest path component truncated to 10 Unicode code points with `-2`/`-3` collision suffixes), range cost & tokens, and click-to-toggle directory filter.

### Settings GPUI Window (`--ui settings`)

Default window size `480 x 660` (min `400 x 480`), scrollable translucent Bento cards over `.bg(theme.window_tint)`:

1. **Inline error / status banner**: Hidden by default; displayed at the top of the Bento stack whenever a save fails (`503 state_persist_failed` or transport/disk error) while retaining the last confirmed `SettingsSnapshot` on screen.
2. **Menu usage** (`bento_card`):
   - Header with `All` (`menuUsageAll`) and `None` (`menuUsageNone`) compact Bento action buttons.
   - 2-column grid of continuous multi-toggle checkboxes for every `PieChartId::menu_usage_cases()` item (Weekly, 5h, and Credit items across Claude Code, Codex, Gemini, Muse, and Kiro).
3. **Usage icons (Menu bar)** (`bento_card`):
   - 2-column grid of checkboxes for every `PieChartId::menu_bar_cases()` item.
   - Enforces the **sole-icon lock invariant** (`AppInvariants.lean` Section 1): when only one icon is checked, that checkbox is visually disabled and clicking it performs no change.
4. **Ratio text (Menu bar)** (`bento_card`):
   - `Cost (USD)` checkbox (`ratioCost`), divider, and 2-column grid of per-item `%` checkboxes (`ratio`) preserving `menu_bar_cost_only` rules for `Budget %`.
5. **Aggregation period** (`bento_card`):
   - Horizontal radio/pill selectors for `Hourly`, `Daily`, `Weekly`, `Monthly` (`cycle`). Changing the cycle recomputes the reset baseline, persists `AppState` before publishing, updates both `router.state` and `fetcher_state` atomically, and wakes refresh + tray render.
6. **General** (`bento_card`):
   - `Launch at Login` checkbox (`launchAtLogin`) backed by `LaunchAtLoginController` (`SMAppService`), displaying an inline muted approval note when status is `RequiresApproval`.
7. **Live-sync behavior**:
   - Every toggle persists via `UiBackend::toggle_setting(...)` (routed to the resident's authoritative writer whether opened from the tray menu OR invoked directly via `--ui settings` while the resident is running, and serialized under `state.lock` when offline), updates local Settings state ONLY from the confirmed persisted `SettingsSnapshot`, and live-syncs the resident tray without closing the Settings window.

## Build, Frontend Cleanup, Packaging, and Release Changes

- **Frontend Tauri removal (`frontend/` preserved for `ai-usage-gauge serve` browser access)**:
  - Remove `"@tauri-apps/api"` from `frontend/package.json` and regenerate `frontend/bun.lock` (updating/removing any obsolete lockfile artifact so zero `@tauri-apps/api` entries remain).
  - Delete `frontend/src/desktopTransport.ts` and `frontend/tests/desktopTransport.test.ts`.
  - Update `frontend/src/api.ts` to call standard browser `fetch(path, { ...init, signal: controller.signal })` directly as the sole browser transport, preserving `AbortController` timeout/cancellation, `DashboardRequestError`/`DashboardRequestTimeoutError`, `204` handling, and `mutationJSON`'s `X-AI-Usage-Gauge-Mutation: 1` authentication header.
- **`mise.toml`**:
  - `rust = "1.100.0"`.
  - Remove `depends = ["frontend:build"]` from `build`, `desktop:build`, `desktop:test`, `build:homebrew-cask`, and `build:homebrew`.
  - Update task descriptions from Tauri to GPUI.
  - Retain `frontend:*`, `smoke:dashboard`, and `smoke:assets` tasks for the optional CLI HTTP browser dashboard (`ai-usage-gauge serve`).
- **`.github/workflows/linux-amd64-build.yml`**:
  - Update Rust toolchain to `1.100.0`, check out `ai-usage-gauge` into `ai-usage-gauge` and pinned sibling `tacogips/emaki` into `emaki`, build browser assets in `ai-usage-gauge/frontend`, run headless CLI tests/build/smoke in `working-directory: ai-usage-gauge`, stage the tarball at `ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz`, and point `actions/upload-artifact` at `ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz` with `if-no-files-found: error`.
- **`scripts/build-local-app.sh` & `scripts/build-e2e-app.sh`**:
  - Build `-p ai-usage-cli -p ai-usage-gauge-app`, stage both binaries plus `Resources/AppIcon.icns` and `Resources/MenuBarInfo.plist`, and stop requiring or copying `frontend/dist` into `Contents/Resources/Web`.
- **`scripts/build-homebrew-cask-release.sh`**:
  - Update usage/description to pure Rust + GPUI, build `--locked --release -p ai-usage-cli -p ai-usage-gauge-app --target "$triple"`, stage `AIUsageGauge.app` without requiring `frontend/dist`, and keep Developer ID signing, notarization, stapling, and DMG creation unchanged.
- **`scripts/build-homebrew-release.sh` & `scripts/render-homebrew-formula.sh`**:
  - Update usage/description to pure Rust + GPUI, build `--locked --release -p ai-usage-cli -p ai-usage-gauge-app --target "$triple"`, and stage `frontend/dist` into `share/ai-usage-gauge/web/` only if `frontend/dist/index.html` exists so formula builds succeed without `frontend/dist`; guard `share.install "share/ai-usage-gauge" if File.directory?("share/ai-usage-gauge")` in the rendered formula.
- **`crates/ai-usage-core/src/dashboard/desktop_executable.rs` & `crates/ai-usage-cli/src/cli.rs`**:
  - Replace stale `"Tauri dashboard executable..."` wording with `"GPUI dashboard executable..."` while keeping `AI_USAGE_GAUGE_DESKTOP_EXECUTABLE` / `CCUSAGE_GAUGE_DESKTOP_EXECUTABLE` precedence and behavior identical.
- **Version `0.9.0`**:
  - Update `VERSION`, root `Cargo.toml`, `Cargo.lock`, and `Resources/MenuBarInfo.plist` (`CFBundleShortVersionString` and `CFBundleVersion`) to `0.9.0`.

## Rollout Constraints and Verification Plan

### Constraints

- Local-only run (`gitPush: false`): commit locally only when asked/scheduled; never push or alter pre-existing unstaged/untracked working tree files (`.ign/*`, `.claude/*`, `.codex/*`, `scripts/riela-status.py`).
- External sibling path dependency `../emaki/crates/emaki-gpui` must remain present beside the repository checkout for workspace builds, macOS Homebrew packaging, and Linux CI workspace resolution (pinned commit SHA in `.github/workflows/linux-amd64-build.yml`).
- Every Rust source file under `crates/ai-usage-app/src/` must remain under 1000 lines.

### Verification Gates

1. **Zero-Tauri verification (Rust + Frontend)**:
   - Confirm zero `tauri`, `tauri-build`, `tauri-macros`, `wry`, or `tao` entries exist in `Cargo.toml` or `Cargo.lock`, and `src-tauri/` is completely removed.
   - Confirm `rg -n '@tauri-apps/api|dashboard_request' frontend/package.json frontend/bun.lock frontend/src` returns zero matches.
2. **Workspace build, tests, lint, and Lean proofs**:
   - `cargo test --locked --workspace`
   - `cargo clippy --locked --workspace --all-targets -- -D warnings`
   - `mise run verify:lean`
3. **Browser dashboard regression gate (after removing `@tauri-apps/api` and `desktopTransport.ts`)**:
   - `mise run frontend:check`
   - `mise run frontend:test`
   - `mise run smoke:dashboard`
4. **Linux amd64 clean-checkout release gate**:
   - From `ai-usage-gauge/` alongside pinned sibling `../emaki` under Rust `1.100.0` (matching `.github/workflows/linux-amd64-build.yml`):
     - Build browser assets in `ai-usage-gauge/frontend` (`bun install --frozen-lockfile`, `bun run check`, `bun test`, `bun run build`)
     - `cargo test --locked -p ai-usage-core -p ai-usage-cli`
     - `cargo build --locked --release -p ai-usage-cli --target x86_64-unknown-linux-gnu`
     - Stage `dist/linux-amd64` and pass `scripts/smoke-dashboard.sh --port 18083 --binary dist/linux-amd64/bin/ai-usage-gauge --installed-assets`
     - Produce `ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz` and verify `actions/upload-artifact` references that exact path with `if-no-files-found: error`.
5. **Unit & integration coverage in `crates/ai-usage-core` and `crates/ai-usage-app`**:
   - **Control server, exclusive ownership & authoritative Settings writer (`GPUI-DESIGN-02`)**: auth gate (missing/wrong token, bad `Host`, `OPTIONS`, oversized body); `<state_dir>/control.json` fail-closed permissions + stale-PID handling; duplicate resident startup detecting live owner and exiting without publishing a descriptor or mutating state; tray `Quit` / `SIGINT` / `SIGTERM` routed through the single revoke-before-release shutdown sequence with an active edit and a queued edit (active edit drains, queued edit receives `503 resident_shutting_down`, descriptor removed only after `mutation_active = false`, and offline writes begin only after revocation); direct `--ui settings` discovering and routing through a running resident; distinct overlapping edits surviving restart and waking the tray; offline locked read-modify-write under `state.lock`; failed `StateStore::save` returning `503` without mutating in-memory state or falsely acknowledging success.
   - **Distinct Sessions KPI (`GPUI-DESIGN-03`)**: ordinary `recent12h` read after a complete local commit (e.g., snapshot observed through `14:00:00`, request at `14:00:01`) returning `"exact"` for both `0` and nonzero sessions with `sessionObservedThrough` propagated through `CostSnapshotMerge::merge`; two distinct sessions in one 15-minute bucket (`sessionCount == 2`), one session spanning two buckets/days (`sessionCount == 1`), same-day gap (`08:00` & `22:00` with query `[09:00, 21:00)` -> `0` `exact`), exact half-open boundary inclusion/exclusion (`ts == start` included, `ts == effective_end` excluded), missing/empty `session_id` records never merged or counted as a session and downgrading coverage (`partial`/`unavailable`), warm-cache rolling regressions (warm startup watermark inside `recent12h`, `recent12h` crossing midnight with cached Yesterday, snapshot older than `part_start`, and progressive mid-scan snapshot—all asserting incomplete raw coverage never returns `"exact"` while full coverage produces identical `"exact"` results on cold and warm paths), granularity change invariance (`15min`/`hourly`/`6hour`/`daily`), machine and directory filter scoping, and SSH-only `"unavailable"` (`"—"`).
   - **Committed coalesced Refresh (`GPUI-DESIGN-04`)**: delayed collector test proving `POST /control/refresh` waits for committed completion before returning and reload happens only after completion; cached total failure (prior snapshot retained as `Stale` while current attempt fails -> HTTP `503` + visible refresh error banner + old data retained); partial multi-machine failure (`207` + partial warning banner + succeeded machines updated + failed machines retain last-good data); concurrent refresh coalescing.
   - **Tray & Dashboard model**: template fill icons, colored remaining-% bar thresholds (`<=15%`, `<=35%`, `<=65%`, `>65%`), vendor section formatting, figure-space alignment, reset datetime/countdown, no-future-bucket timeline clamping, stale-granularity guard, stacked series grouping (`model`, `machine`, `subdirectory`, `modelEffort`), global directory label collision suffixes, and CLI argument parsing.
6. **Packaging dry-runs and local app bundle build**:
   - `scripts/build-homebrew-cask-release.sh --dry-run`
   - `scripts/build-homebrew-release.sh --dry-run`
   - `scripts/build-local-app.sh` (verifying it succeeds with no `frontend/dist` dependency)
   - Verify `VERSION`, `Cargo.toml`, `Cargo.lock`, and `Resources/MenuBarInfo.plist` all report `0.9.0`.
7. **Known interactive verification boundary**: Live macOS visual vibrancy inspection, Light/Dark appearance switching, `.app` bundle child activation focus, resident+direct Settings interactive test, and Activity Monitor `0% GPU` measurement require interactive macOS desktop verification outside headless unit tests.
