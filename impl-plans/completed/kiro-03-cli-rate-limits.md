# Plan kiro-03-cli-rate-limits: CLI Rate-Limits Commands and Kiro Output Rendering

- **planId**: `kiro-03-cli-rate-limits`
- **dependsOn**: `["kiro-01-core-types-and-fetcher"]`
- **writePaths**:
  - `crates/ai-usage-cli/src/cli.rs`
  - `crates/ai-usage-cli/src/main.rs`
  - `crates/ai-usage-cli/src/runtime.rs`
  - `crates/ai-usage-cli/src/client.rs`
  - `crates/ai-usage-cli/src/rendering.rs`
  - `crates/ai-usage-cli/tests/cli_tests.rs`
  - `target`
- **sharedPaths**: `[]`
- **artifactRoots**:
  - `target`
- **designReferences**:
  - `design-docs/specs/design-subscription-rate-limits.md` ("CLI Integration")
  - `design-docs/specs/command.md`

## Intent and Repository Context

Expose subscription rate limits (Claude Code, Codex, Gemini, and Amazon Kiro) from `crates/ai-usage-cli` both directly via `ai-usage-gauge rate-limits [--json]` (no running server required) and via the loopback HTTP client command `ai-usage-gauge client [--port <port>] [--json] dashboard rate-limits` (`GET /api/rate-limits`).

Existing repository code to imitate:
- `crates/ai-usage-cli/src/cli.rs:Commands::UsageSnapshot`, `DashboardActions`.
- `crates/ai-usage-cli/src/runtime.rs:run_usage_snapshot` (bootstrap logger activation, JSON vs human-readable printing, sanitized errors).
- `crates/ai-usage-cli/src/client.rs:run_dashboard_action` (`GET /api/*` dispatch and `render_value`).
- `crates/ai-usage-core/src/rate_limits/formatting.rs:credit_summary`, `reset_text` (reuse core formatting rather than duplicating credit math).
- `crates/ai-usage-cli/tests/cli_tests.rs:client_subcommands_round_trip_and_map_exit_codes`.

## Non-Goals

- Do NOT modify `crates/ai-usage-core/`, `src-tauri/`, `frontend/`, `Cargo.toml`, `README.md`, `llms.txt`, or `design-docs/`.
- Do NOT touch `.agents/skills/apple-notarization-setup/SKILL.md` or `.agents/skills/macos-cask-release/SKILL.md`.
- Do NOT break `--help` or `--version` no-storage invariants (`help_and_version_create_zero_files_in_isolated_home`).
- Do NOT print credentials, token paths, or raw CLI stdout/stderr.
- Do NOT run live `kiro-cli` in automated unit tests; isolate `PATH` and `HOME` or inject mock fetchers/loopback routers in `cli_tests.rs`.

## Target Files, Symbols, and Contracts

1. **`crates/ai-usage-cli/src/cli.rs`**:
   - Update `#[command(about = ...)]` to mention Claude Code, Codex, Gemini, and Kiro.
   - Add `Commands::RateLimits { #[arg(long)] json: bool }` (`ai-usage-gauge rate-limits [--json]`).
   - Add `DashboardActions::RateLimits` (`ai-usage-gauge client [--port <port>] [--json] dashboard rate-limits`).

2. **`crates/ai-usage-cli/src/main.rs`**:
   - Dispatch `Commands::RateLimits { json }` on a Tokio runtime to `runtime::run_rate_limits(&paths, json)`.

3. **`crates/ai-usage-cli/src/runtime.rs`**:
   - Add `pub async fn run_rate_limits(paths: &AppPaths, json: bool) -> Result<(), i32>`:
     - Calls `paths.migrate_legacy_if_needed()` and `activate_bootstrap_logger(paths)`.
     - Constructs `RateLimitUsageService::production(paths)` and awaits `service.current().await`.
     - If `json`, prints `serde_json::to_string_pretty(&response)`.
     - Otherwise prints concise human-readable lines via `rendering::render_rate_limits(&response, Utc::now())`.

4. **`crates/ai-usage-cli/src/client.rs`**:
   - Handle `DashboardActions::RateLimits => client.get_json("/api/rate-limits").await`.
   - When `!json_out` and `action` is `RateLimits`, if `serde_json::from_value::<RateLimitsResponse>(val.clone())` succeeds, render via `rendering::render_rate_limits(&parsed, Utc::now())`, falling back to `render_value(&val, false)`.

5. **`crates/ai-usage-cli/src/rendering.rs`**:
   - Add `pub fn render_rate_limits(response: &RateLimitsResponse, now: DateTime<Utc>) -> String`:
     - Emits header line (`generatedAt`, `scope`) and one concise line per provider (`Claude Code`, `Codex`, `Gemini`, `Kiro`) showing:
       - status (`ok`, `stale`, `unauthorized`, `unavailable`) and optional plan type in brackets/parens;
       - any `five_hour` / `weekly` window `used_percent` and `formatting::reset_text`;
       - any `credits` formatted via `formatting::credit_summary(c)` plus `formatting::reset_text(c.resets_at, now)` when `c.resets_at.is_some()`;
       - fixed `message` when status is not `Ok` and no usage metrics exist.
     - No emojis in output.

6. **`crates/ai-usage-cli/tests/cli_tests.rs`**:
   - Add integration tests for both `client dashboard rate-limits` and `rate-limits --json`.

## Key Invariants and Pitfalls

- **`--help` and `--version` side-effect free**: adding `Commands::RateLimits` must not initialize storage or loggers before command parsing.
- **Isolated `rate-limits` CLI test**: set `CCUSAGE_GAUGE_HOME`, `HOME`, and `PATH=""` when invoking the compiled CLI binary in `cli_tests.rs` so unit tests never hit live network endpoints, Keychain, or real `kiro-cli`/`agy`, and verify all four providers (`claude`, `codex`, `gemini`, `kiro`) appear in the JSON array with Kiro reporting `cli_missing` when `PATH=""` and no standard location exists (or verify provider presence + schema cleanly without assuming `/opt/homebrew/bin/kiro-cli` is absent on the host!).
  - **Crucial host pitfall**: `kiro::discover()` also checks `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin` even when `PATH=""`! On a developer machine where `/opt/homebrew/bin/kiro-cli` is installed, invoking `ai-usage-gauge rate-limits --json` with an empty temp `HOME` will run `kiro-cli` against the isolated temp `HOME` (returning `credentials_missing` or `unavailable` cleanly in ~5s, NOT `cli_missing`). Therefore, for fast deterministic `cli_tests.rs` assertions on Kiro `ok` payload and text rendering, wire a `RateLimitUsageService::new(...)` with mock fetchers into `MachineDashboardRouter` in `client_subcommands_round_trip_and_map_exit_codes` and test `client --port <p> --json dashboard rate-limits` AND `client --port <p> dashboard rate-limits`, plus unit-test `rendering::render_rate_limits` directly (or via `client dashboard rate-limits` human output)!
- Keep every `.rs` file in `crates/ai-usage-cli/src/` strictly under 1000 lines.

## Test Cases (`crates/ai-usage-cli/tests/cli_tests.rs`)

- `ai-usage-gauge --help` -> exits 0, lists `rate-limits`, creates zero files in isolated home.
- `client --port <p> --json dashboard rate-limits` against a loopback `MachineDashboardRouter` backed by `RateLimitUsageService::new(...)` with a mock Kiro fetcher returning `KIRO PRO+`, `used=10`, `limit=1928`, `resets_at=2027-01-01T00:00:00Z` -> exits 0, JSON contains `"provider": "kiro"`, `"status": "ok"`, `"planType": "KIRO PRO+"`, `"credits": { "unit": "credits", ... "resetsAt": "2027-01-01T00:00:00Z" }`.
- `client --port <p> dashboard rate-limits` (human-readable mode) -> exits 0, output contains `"Kiro"`, `"KIRO PRO+"`, and `"10 / 1,928 credits"`.
- `rate-limits --json` with isolated `CCUSAGE_GAUGE_HOME` and `HOME` -> exits 0, emits valid JSON with `"scope": "local"` and 4 providers (`claude`, `codex`, `gemini`, `kiro`) without crashing or leaking secrets.

## Verification Commands and Acceptance Criteria

```bash
rustfmt --edition 2021 --check crates/ai-usage-cli/src/cli.rs crates/ai-usage-cli/src/main.rs crates/ai-usage-cli/src/runtime.rs crates/ai-usage-cli/src/client.rs crates/ai-usage-cli/src/rendering.rs crates/ai-usage-cli/tests/cli_tests.rs
cargo test --locked -p ai-usage-cli
cargo clippy --locked -p ai-usage-cli --all-targets -- -D warnings
wc -l crates/ai-usage-cli/src/*.rs
```

Done when:
- All commands exit `0`.
- All CLI unit and integration tests pass, including Kiro JSON and human-readable rate-limits output.
- Every `.rs` file in `crates/ai-usage-cli/src/` is strictly under 1000 lines.

## Amendment 2026-12-02 (blocked-wave-scope-or-contract, round 1)

- Authorized the repository's configured default Cargo output directory `target` (gitignored via `.gitignore`) in `writePaths` and `artifactRoots`, replacing `tmp/cargo-target/kiro-03-cli-rate-limits`.
- Removed `CARGO_TARGET_DIR` redirection from the verification commands so Cargo writes directly to `target`.
- Ordered `kiro-04-tauri-tray-and-icons` after `kiro-03-cli-rate-limits` via `dependsOn` so no two same-wave plans share `target`. Never stage or commit `target/`.

## Amendment 2026-12-02 (blocked-wave-scope-or-contract, round 2)

- Amended the standalone `rustfmt` verification command to pass `--edition 2021` (`rustfmt --edition 2021 --check ...`), matching `[workspace.package] edition = "2021"` in `Cargo.toml`, because standalone `rustfmt` defaults to Rust 2015 without a repository `rustfmt.toml` and cannot parse existing `async` syntax.
- Kept `writePaths`, `sharedPaths`, `artifactRoots`, and `dependsOn` unchanged (`kiro-01-core-types-and-fetcher` is now recorded in `acceptedDependencies`).

## Progress Log

Record progress only in this worker's own progress note; read each target file fresh before editing, verify pre/post content hashes to detect drift, never modify `impl-plans/active/` or run concurrent git operations, and keep all edits strictly within `writePaths`.

### Implementation progress 2026-12-02

- Implemented direct and dashboard rate-limits commands, JSON output, and human-readable provider, window, credit and reset output using core formatting.
- Added isolated standalone JSON and mock-backed dashboard JSON/text coverage; help/version remain side-effect free. `cargo test --locked -p ai-usage-cli` passed 6 tests; CLI clippy and file-length checks passed.
- The exact standalone `rustfmt --check` command fails because it defaults to Rust 2015 and cannot parse existing async code. The same file list passes with `--edition 2021`, matching the workspace edition. An amendment to the exact gate or authorized rustfmt configuration is needed.
- Test-integrity, adversarial and integration review and final commit remain downstream.

### Implementation rerun 2026-12-02

- The round 2 amendment resolves the standalone rustfmt edition blocker. The amended rustfmt check, CLI tests (6 passed), CLI clippy, and source line count all passed on the current tree; the longest CLI source file is 398 lines. Final logs are in `tmp/kiro-usage-20261202/kiro-03-cli-rate-limits/` with the `-final.log` suffix.
- Updated the mock Kiro reset to 30 days after fetch time and checked its serialized future timestamp, avoiding calendar-dependent dashboard test failures.
- Implementation acceptance criteria are satisfied. Formal reviews and final integration/commit remain downstream.
