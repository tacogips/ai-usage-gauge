# GPUI-06: Translucent Bento GPUI Dashboard, Settings UI, and Unified UI Backend

**Plan ID**: `gpui-06-gpui-bento-ui`
**Status**: Completed
**Design Reference**: `design-docs/specs/design-pure-gpui-migration.md#translucent-bento-gpui-ui-contract`, `design-docs/specs/design-pure-gpui-migration.md#authoritative-settings-writer-exclusive-ownership-and-shutdown-transitions`, `design-docs/specs/design-pure-gpui-migration.md#committed-coalesced-refresh-post-controlrefresh`
**Wave**: 4
**Depends On**: `gpui-05-resident-daemon-and-tray`

## Purpose and Context

Build the native on-demand GPUI Dashboard and Settings windows consuming `../emaki/crates/emaki-gpui` (`WindowBackgroundAppearance::Blurred`, `emaki_gpui::kit::bento`, `DonutGauge`, `QuotaBar`, `StackedBarChart`), along with the headless-testable Dashboard view model (`dashboard_model.rs`) and the unified `UiBackend` layer (`ControlHttpBackend`, `OfflineSettingsBackend`, `InProcessBackend`) that handles direct-vs-resident discovery, serialized offline fallback, committed Refresh ordering, and immediate Settings live-sync.

## Non-Goals

- Do NOT modify `crates/ai-usage-app/src/main.rs` (wired in `gpui-07-app-wiring-and-full-gate`) or resident daemon files owned by `gpui-05`.
- Do NOT reimplement `BentoTheme`, `bento_card`, `bento_section_header`, `bento_stat_tile`, `DonutGauge`, `QuotaBar`, or `StackedBarChart` locally — consume them directly from `emaki_gpui::kit::bento` and `emaki_gpui::kit::charts`.
- Do NOT block the GPUI UI thread on network/disk I/O; execute all `UiBackend` calls on background executors (`cx.background_executor()` / Tokio handle) and apply results back onto entities asynchronously.
- Do NOT exceed 1000 lines in ANY `.rs` file.

## Target Files and Contracts

### 1. `crates/ai-usage-app/src/dashboard_model.rs` (Pure, Headless-Testable View Model)

- Filter enums & state:
  - `RangePreset { Recent12h, Today, Yesterday, Week, Month }` (mapping to `recent12h`, `today`, `yesterday`, `week`, `month`).
  - `Granularity { Min15, Hourly, Hour6, Daily }` (mapping to `15min`, `hourly`, `6hour`, `daily`).
  - `MetricKind { Cost, Tokens }`.
  - `StackBy { Model, Machine, Directory, Effort }` (sending `directoryBreakdown=true` ONLY for `Directory`, `effortBreakdown=true` ONLY for `Effort`).
  - `DashboardFilterState`: holds active `range`, `granularity`, `metric`, `stack_by`, `selected_machines: Vec<String>` (empty = all), `selected_directories: BTreeMap<String, BTreeSet<String>>`, plus query-string builders for `/api/metrics`, `/api/cost-series`, `/api/budget`, `/api/subdirectories`.
- Wire response DTOs (`MetricsApiPayload` including `session_count: Option<u64>`, `session_count_status: SessionCountStatus`, `session_observed_through: Option<DateTime<Utc>>`; `CostSeriesApiPayload`; `BudgetApiPayload`; `SubdirectoriesApiPayload`; `MachinesApiPayload`; `MachineStatusApiPayload`; `LoadStatusApiPayload`).
- Pure transformations:
  - `format_sessions_kpi(count: Option<u64>, status: SessionCountStatus, observed_through: Option<DateTime<Utc>>, tz: Tz) -> (String, String)`:
    - `Exact` -> `("<count>", "Distinct sessions")` (or `"Distinct sessions (as of HH:MM)"` when `observed_through` is present).
    - `Partial` -> `("<count>+", "Verified sessions only (incomplete scope)")`.
    - `Unavailable` -> `("\u{2014}", "Unavailable for selected scope")`.
  - `allocate_directory_labels(catalog: &SubdirectoriesApiPayload) -> BTreeMap<(String, String), String>`: global one-pass deterministic allocation sorted by `(machine, full_path)`, using explicit name when present or deepest path component truncated to 10 Unicode code points, resolving global collisions with `-2`, `-3`, ... suffixes.
  - `build_stacked_chart_data(series: &CostSeriesApiPayload, filter: &DashboardFilterState, dir_labels: &BTreeMap<(String, String), String>, colors: &ChartColors, is_dark: bool, now: DateTime<Utc>, tz: Tz) -> (Vec<ChartSeries>, Vec<ChartBucket>)`:
    - Strictly enforces `AppInvariants.lean` Section 11: stale granularity guard (`series.granularity != requested` -> ignore timeline bounds), sub-daily upper bound clamped to `now + 1s`, daily upper bound clamped to next local midnight (no future buckets!).
    - Groups values by `StackBy::{Model, Machine, Directory, Effort}` using `MetricKind::{Cost, Tokens}`.
    - Deterministic `Hsla` color assignment honoring `ChartColors` and stable series identity keys.
  - `build_subscription_cards(rl: Option<&RateLimitsResponse>, now: DateTime<Utc>, tz: Tz) -> Vec<ProviderSubscriptionCard>`: covers all 5 providers (`Claude Code`, `Codex`, `Gemini`, `Muse`, `Kiro`) with remaining-% values, reset datetime + countdown strings (reusing `tray_menu::format_reset_datetime` / `format_reset_countdown`), credit balance fallback for Kiro, and status labels.
  - `build_machine_breakdown(...)` and `build_directory_breakdown(...)`: aggregated cost, tokens, share fraction, health state, and label for the Machines & Directory Bento panes.

### 2. `crates/ai-usage-app/src/ui/backend.rs` (Unified Backend Abstraction)

- `pub struct DashboardBundle { pub metrics: MetricsApiPayload, pub cost_series: CostSeriesApiPayload, pub budget: BudgetApiPayload, pub rate_limits: RateLimitsResponse, pub subdirectories: SubdirectoriesApiPayload, pub machines: MachinesApiPayload, pub machine_status: MachineStatusApiPayload, pub load_status: LoadStatusApiPayload, pub chart_colors: ChartColors }`.
- `pub enum BackendError { PersistFailed(String), ResidentShuttingDown, TransportUnconfirmed(String), Other(String) }`.
- `#[async_trait]`-free boxed-future `pub trait UiBackend: Send + Sync`:
  - `load_dashboard(&self, filter: &DashboardFilterState) -> Result<DashboardBundle, BackendError>`
  - `refresh_committed(&self) -> Result<(u16, ControlRefreshResponse), BackendError>`
  - `load_settings(&self) -> Result<SettingsSnapshot, BackendError>`
  - `toggle_setting(&self, req: SettingsToggleRequest) -> Result<SettingsSnapshot, BackendError>`
- Concrete implementations:
  - `ControlHttpBackend`: authenticates with `Host: 127.0.0.1:<port>` + `X-AI-Usage-Gauge-Control-Token` against the resident control server. For direct-launched UI (`allow_offline_fallback = true`), handles `503 resident_shutting_down` and pre-response transport errors per `GPUI-DESIGN-02` (acquiring `StateFileLock` to check `control.json`, transitioning to `OfflineSettingsBackend`, reloading authoritative `state.json`, and surfacing unconfirmed-outcome notice on transport drop rather than faking success).
  - `OfflineSettingsBackend`: acquires `StateFileLock` on every toggle, re-checks `control.json` + live PID + `/api/health` under lock (auto-forwarding to `ControlHttpBackend` if a resident started!), otherwise reloads fresh `state.json`, calls `settings_model::apply_settings_toggle_to_state(&fresh, &req, tz, Utc::now())` (from `gpui-01`; or `LaunchAtLoginController::set_enabled` for `"launchAtLogin"`), persists via `StateStore::save` BEFORE acknowledging, returns `settings_model::build_settings_snapshot(&saved, LaunchAtLoginController::status())`, and returns `BackendError::PersistFailed` if save fails.
  - `InProcessBackend`: wraps `Arc<AppRuntime>` for standalone `--dashboard-only` or standalone `--ui dashboard` with zero TCP listener; dispatches `/api/*` via `MachineDashboardRouter` (`is_trusted_ipc: true`), calls `runtime.refresh_committed()` for Refresh, and calls `runtime.apply_settings_toggle()` for Settings.
  - `pub fn resolve_direct_settings_backend(paths: &AppPaths) -> Arc<dyn UiBackend>` and `pub fn resolve_direct_dashboard_backend(paths: &AppPaths, tokio_handle: &tokio::runtime::Handle) -> Result<Arc<dyn UiBackend>, String>`: probes `<state_dir>/control.json` (fail-closed) + live PID + `/api/health` and returns `ControlHttpBackend` if a live resident is running, else `OfflineSettingsBackend` / `InProcessBackend`.

### 3. `crates/ai-usage-app/src/ui/mod.rs`

- `pub fn run_dashboard_window(backend: Arc<dyn UiBackend>, tokio_handle: tokio::runtime::Handle, tz: Tz)`
- `pub fn run_settings_window(backend: Arc<dyn UiBackend>, tokio_handle: tokio::runtime::Handle)`
- Common GPUI window bootstrap:
  - `Application::with_platform(gpui_platform::current_platform(false)).run(move |cx| { ... })`.
  - macOS activation override: explicitly calls `NSApplication::sharedApplication(mtm).setActivationPolicy(NSApplicationActivationPolicy::Regular)` and `cx.activate(true)` so child processes spawned from inside `AIUsageGauge.app` (`LSUIElement = true`) appear in front and receive keyboard input.
  - Registers `cx.on_window_closed(|cx| { if cx.windows().is_empty() { cx.quit(); } })` and standard `Cmd+W` (close window) / `Cmd+Q` (quit) actions so closing all GPUI windows exits the process cleanly and reclaims 100% of Metal/GPU/VRAM.
  - Opens window with `WindowOptions { window_background: WindowBackgroundAppearance::Blurred, titlebar: Some(TitlebarOptions { title: Some(...), appears_transparent: true, ..Default::default() }), window_bounds: ..., ..Default::default() }`.

### 4. `crates/ai-usage-app/src/ui/dashboard.rs` and `crates/ai-usage-app/src/ui/dashboard_panes.rs`

- Root `DashboardView` (`ui/dashboard.rs`):
  - Computes `let theme = BentoTheme::from_window_appearance(window.appearance());` and `let chart_theme = ChartTheme::from_bento(&theme);` dynamically on render so macOS Light and Dark appearance changes apply automatically; paints root container with `.bg(theme.window_tint)`.
  - Top translucent `bento_card` control bar: range presets (`12h`, `Today`, `Yesterday`, `Week`, `Month`), granularity (`15m`, `1h`, `6h`, `Daily`), metric (`Cost`, `Tokens`), stack-by (`Model`, `Machine`, `Directory`, `Effort`), machine filter pills (`All` + enabled machines), and `Refresh` button.
  - Refresh button (`GPUI-DESIGN-04`): coalesces clicks (`is_refreshing`), keeps GUI responsive and retains last-good data while pending, awaits `backend.refresh_committed()` asynchronously before reloading dependent resources: `200 ok` -> reload & clear banner; `207 partial` -> reload & show partial warning banner; `503 failed`/error -> retain last-good data & show `"Refresh failed — showing last known data"` banner.
  - Holds `Entity<emaki_gpui::kit::charts::StackedBarChart>`, syncing `series`, `buckets`, `ChartTheme::from_bento(&theme)`, and value formatter (`$...` vs compact tokens) whenever data, filters, or appearance change. Preserves interactive hover tooltips, width-aware X-axis labels, and legend series toggles natively from `StackedBarChart`.
  - Background refresh timer reschedules from `budget.refresh_interval_seconds` (plus faster 1s poll while `load_status.is_loading`). Never blocks the dashboard once any data exists (`AppInvariants.lean` Section 8).
- `ui/dashboard_panes.rs`:
  - `render_kpi_row`: Total Cost (`bento_stat_tile`), Budget tile embedding `emaki_gpui::kit::charts::DonutGauge` (`mode(QuotaBarMode::Used)`, `with_threshold_colors()`, `bento_theme(&theme)`), Total Tokens (`bento_stat_tile`), and Sessions (`bento_stat_tile` using `format_sessions_kpi`, never bucket count).
  - `render_subscription_usage_card`: `bento_card` + `bento_section_header("Subscription Usage", ...)` rendering all 5 providers (Claude Code, Codex, Gemini, Muse, Kiro) with `DonutGauge` + `QuotaBar` (`QuotaBarMode::Remaining`, default `15/35/65` `ThresholdStops`, `bento_theme(&theme)`, reset datetime + countdown subtitle).
  - `render_breakdown_panes`: side-by-side Machines (`bento_card`) and Directories (`bento_card`) breakdown panes with health badges, share bars, and click-to-filter callbacks.

### 5. `crates/ai-usage-app/src/ui/settings.rs`

- `SettingsView`:
  - Uses `WindowBackgroundAppearance::Blurred`, `.bg(theme.window_tint)`, and `BentoTheme::from_window_appearance(window.appearance())`.
  - Optional top translucent error/status banner displayed on `BackendError::PersistFailed`, `ResidentShuttingDown`, or `TransportUnconfirmed`, while retaining the last confirmed `SettingsSnapshot` on screen.
  - Five translucent `bento_card` sections with `bento_section_header`:
    1. **Menu usage**: `All` / `None` buttons + 2-column continuous multi-toggle checkboxes for every `PieChartId::menu_usage_cases()` item.
    2. **Usage icons (Menu bar)**: 2-column checkboxes enforcing sole-icon lock (`item.disabled` rendered visually disabled and click is a no-op).
    3. **Ratio text (Menu bar)**: `Cost (USD)` checkbox + divider + 2-column per-item `%` checkboxes.
    4. **Aggregation period**: horizontal `Hourly`, `Daily`, `Weekly`, `Monthly` selectors.
    5. **General**: `Launch at Login` checkbox (+ inline muted approval note whenever `snapshot.launch_at_login_requires_approval` is `true`, without editing `settings_model.rs`).
  - Every click dispatches `backend.toggle_setting(...)` asynchronously, updates `SettingsSnapshot` ONLY from the confirmed response, and never closes the window so continuous multi-toggling works seamlessly.

## Existing Code to Imitate

- `../emaki/crates/emaki-gpui/src/kit/bento.rs` (`BentoTheme::from_window_appearance`, `bento_card`, `bento_section_header`, `bento_stat_tile`).
- `../emaki/crates/emaki-gpui/src/kit/charts/{donut_gauge.rs,quota_bar.rs,stacked_bar.rs}` for exact builder methods (`DonutGauge::new`, `QuotaBar::new`, `StackedBarChart::new`, `StackedBarChart::set_data` / `set_theme` / `set_value_formatter`).
- `../emaki/crates/emaki-gpui/src/app.rs` for GPUI `Application::with_platform`, `WindowOptions`, and entity/async task idioms in `gpui-pre 0.3.14`.

## Key Pitfalls and Invariants

- Check `StackedBarChart`'s exact update methods in `../emaki/crates/emaki-gpui/src/kit/charts/stacked_bar.rs` before writing `dashboard.rs` (do not guess method names).
- In `OfflineSettingsBackend`, ALWAYS acquire `StateFileLock` and check `control.json` BEFORE reading `state.json` on EVERY toggle (not just at startup) so a resident started after Settings opened takes over cleanly with zero lost edits.
- Any async test in `dashboard_model_and_ui_backend_tests.rs` that invokes synchronous `probe_control_health` / `resolve_direct_*` / `OfflineSettingsBackend` against an in-process `start_control_server` MUST use `#[tokio::test(flavor = "multi_thread", worker_threads = 2)]` or wrap the synchronous probe in `tokio::task::spawn_blocking` to prevent single-threaded `current_thread` runtime deadlocks.
- Never optimistically flip a Settings checkbox permanently before `UiBackend::toggle_setting` confirms persistence; always render confirmed state + inline error banner on failure.
- Keep every file under `crates/ai-usage-app/src/` strictly `< 1000` lines.

## Test Cases (`crates/ai-usage-app/tests/dashboard_model_and_ui_backend_tests.rs`)

- `dashboard_model`:
  - No-future-bucket clamping for sub-daily (`15m`/`1h`/`6h`) and daily timelines; stale granularity guard.
  - Stacked series grouping across `Model`, `Machine`, `Directory` (including global collision suffixes `-2`, `-3` and `No directory`), and `Effort`.
  - `format_sessions_kpi` outputs exact integer, `Exact` with `as of HH:MM`, `Partial` `<count>+`, and `Unavailable` `—`.
  - Subscription cards cover all 5 providers (Claude Code, Codex, Gemini, Muse, Kiro) with remaining-% and reset formatting.
- `ui/backend`:
  - Direct Settings (`OfflineSettingsBackend`) discovers a live resident via `control.json` and forwards edits through `ControlHttpBackend` so resident `router.state` and `state.json` stay in sync; distinct overlapping edits from direct Settings and resident both survive restart.
  - Offline Settings without resident reloads fresh disk state under `state.lock` and persists atomically; unwritable state path returns `BackendError::PersistFailed` without corrupting state.
  - Resident shutdown (`503 resident_shutting_down`) causes direct `ControlHttpBackend` to transition cleanly to `OfflineSettingsBackend` and reload disk truth.
  - Delayed/failing collector refresh via `ControlHttpBackend` and `InProcessBackend` returns `200`/`207`/`503` accurately after commit without blocking.

## Verification Commands

- `rustfmt --edition 2021 --check crates/ai-usage-app/src/dashboard_model.rs crates/ai-usage-app/src/ui/mod.rs crates/ai-usage-app/src/ui/backend.rs crates/ai-usage-app/src/ui/dashboard.rs crates/ai-usage-app/src/ui/dashboard_panes.rs crates/ai-usage-app/src/ui/settings.rs crates/ai-usage-app/tests/dashboard_model_and_ui_backend_tests.rs` (exit 0)
- `wc -l crates/ai-usage-app/src/dashboard_model.rs crates/ai-usage-app/src/ui/*.rs` (all `< 1000`)
- `mise exec -- cargo test --locked -p ai-usage-gauge-app --test dashboard_model_and_ui_backend_tests` (exit 0)
- `mise exec -- cargo clippy --locked -p ai-usage-gauge-app --all-targets -- -D warnings` (exit 0)

## Completion Criteria

- [x] Dashboard and Settings GPUI views use `WindowBackgroundAppearance::Blurred`, `emaki_gpui::kit::bento`, `DonutGauge`, `QuotaBar`, and `StackedBarChart`, adapting to Light and Dark macOS appearance.
- [x] All `dashboard_model` and `ui/backend` tests pass, covering direct-to-resident discovery, offline fallback, failure banners, committed Refresh, and Sessions KPI formatting.
- [x] Every file in `crates/ai-usage-app/src/` is strictly `< 1000` lines and passes `rustfmt` and `clippy -D warnings`.

## Progress Log

- 2026-12-11: Plan created.
- 2026-12-11: Addressed `GPUI-PLAN-01` and `GPUI-PLAN-03` by referencing `settings_model::{build_settings_snapshot, apply_settings_toggle_to_state}` and `snapshot.launch_at_login_requires_approval`, and requiring `#[tokio::test(flavor = "multi_thread", worker_threads = 2)]` or `spawn_blocking` for in-process control probes.
- 2026-12-12: Implemented `dashboard_model.rs`, `ui/backend.rs`, `ui/mod.rs`, `ui/dashboard.rs`, `ui/dashboard_panes.rs`, `ui/settings.rs`, and `tests/dashboard_model_and_ui_backend_tests.rs`; verified `rustfmt --check`, `< 1000` lines per file, all 27 `ai-usage-gauge-app` tests, and `clippy --all-targets -- -D warnings`.

## Amendment 2026-12-11 (blocked-wave-scope-or-contract, round 1)

- Aligned with `gpui-01-workspace-and-app-scaffold` Round 1 amendment: consume `emaki_gpui::kit::{bento, charts}` strictly read-only from the existing live sibling `../emaki` checkout at `HEAD = 08e868bce4767f43306d97e4bcf165f21dde0c89` (with its pre-existing working-tree `kit/bento.rs` and `kit/charts/` modules); never modify or reset `../emaki`. No `writePaths` changes required.
