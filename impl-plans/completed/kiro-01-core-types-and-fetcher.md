# Plan kiro-01-core-types-and-fetcher: Core Types, Kiro CLI Fetcher, Service Expiry, and Serialized Cache Store

- **planId**: `kiro-01-core-types-and-fetcher`
- **dependsOn**: `[]`
- **writePaths**:
  - `crates/ai-usage-core/src/types.rs`
  - `crates/ai-usage-core/src/rate_limits/mod.rs`
  - `crates/ai-usage-core/src/rate_limits/kiro.rs`
  - `crates/ai-usage-core/src/rate_limits/claude.rs`
  - `crates/ai-usage-core/src/rate_limits/codex.rs`
  - `crates/ai-usage-core/src/rate_limits/store.rs`
  - `crates/ai-usage-core/src/rate_limits/service.rs`
  - `crates/ai-usage-core/src/rate_limits/formatting.rs`
  - `crates/ai-usage-core/tests/paths_types_tests.rs`
  - `crates/ai-usage-core/tests/rate_limits_tests.rs`
  - `target`
- **sharedPaths**: `[]`
- **artifactRoots**:
  - `target`
- **designReferences**:
  - `design-docs/specs/design-subscription-rate-limits.md` ("Amazon Kiro Usage Support (Rust + Tauri v2)")
  - `design-docs/specs/architecture.md`

## Intent and Repository Context

Add Amazon Kiro subscription usage support to `crates/ai-usage-core` so downstream crates (`ai-usage-cli`, `src-tauri`, and the SolidJS dashboard via `/api/rate-limits`) receive a fourth local provider (`"kiro"`) with structured credit usage, UTC reset timestamp, uniform expiry across all cached paths, cross-process safe persistence, and display formatting.

Existing repository code to imitate:
- `crates/ai-usage-core/src/types.rs:RateLimitProvider`, `RateLimitCredits`, `PieChartId`: serde `rename_all = "camelCase"`, canonical `PieChartId::ALL` ordering, and `PieChartId::menu_bar_cases()`.
- `crates/ai-usage-core/src/rate_limits/gemini.rs:discover`, `executable`, `fetch`: binary discovery across absolute `PATH` entries plus `$HOME/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, and private `0700` `tempfile::Builder` working directory cleanup.
- `crates/ai-usage-core/src/rate_limits/claude.rs:parse`: `used_percent` preferring provider-reported percentage first, then falling back to `used / limit * 100.0` when `limit > 0.0`.
- `crates/ai-usage-core/src/config/bootstrap_log.rs` (`libc::flock(fd, libc::LOCK_EX)` / `LOCK_UN`): existing Unix advisory file-lock idiom in this crate (`libc` and `tempfile` are already workspace dependencies of `ai-usage-core`).
- `crates/ai-usage-core/src/rate_limits/store.rs:RateLimitObservationFileStore`: `0700` parent dir and atomic `0600` `NamedTempFile` replacement.
- `crates/ai-usage-core/src/rate_limits/formatting.rs:title`, `credit_summary`, `credit_lines`, `ratio_label`, `compact_menu_line`.

## Non-Goals

- Do NOT modify `Cargo.toml`, `Cargo.lock`, `crates/ai-usage-cli/`, `src-tauri/`, `frontend/`, `README.md`, `llms.txt`, or `design-docs/`.
- Do NOT touch, revert, or read `.agents/skills/apple-notarization-setup/SKILL.md` or `.agents/skills/macos-cask-release/SKILL.md`.
- Do NOT read, log, store, or inspect any credentials or token files under `~/.kiro` or `~/Library/Application Support/kiro-cli`.
- Do NOT add local Kiro JSONL cost scanning or remote SSH Kiro collection.
- Do NOT change Claude, Codex, or Gemini expiry rules, retry backoff math, cache file path (`rate-limits.json`), cache JSON schema (`BTreeMap<String, RateLimitObservation>`), or permissions (`0700`/`0600`).
- Do NOT call the live `kiro-cli` binary in unit tests; unit tests must use fake fixture scripts and string fixtures only.

## Target Files, Symbols, and Contracts

1. **`crates/ai-usage-core/src/types.rs`**:
   - Add `RateLimitProvider::Kiro` after `Gemini` (serializes as `"kiro"`).
   - Add optional field to `RateLimitCredits`:
     ```rust
     #[serde(default, skip_serializing_if = "Option::is_none")]
     pub resets_at: Option<DateTime<Utc>>,
     ```
   - Update `PieChartId`:
     - Add `KiroCredit` after `GeminiWeekly` (serializes as `"kiroCredit"`).
     - Update `PieChartId::ALL: [Self; 10]` to append `Self::KiroCredit`.
     - Update `PieChartId::is_credit(self)` to match `Self::ClaudeCredit | Self::CodexCredit | Self::KiroCredit`.
     - Update `PieChartId::provider(self)` to map `Self::KiroCredit => Some(RateLimitProvider::Kiro)`.
     - Update `PieChartId::menu_bar_cases()` to return the 8 menu-bar-eligible variants: `Self::ALL.into_iter().filter(|id| !matches!(id, Self::ClaudeCredit | Self::CodexCredit)).collect()`.
   - Keep `crates/ai-usage-core/src/types.rs` strictly under 1000 lines (currently 926 lines).

2. **`crates/ai-usage-core/src/rate_limits/claude.rs` and `codex.rs`**:
   - Populate `resets_at: None` on the existing `RateLimitCredits` struct literals. No other behavioral changes.

3. **`crates/ai-usage-core/src/rate_limits/mod.rs`**:
   - Export `pub mod kiro;`.

4. **`crates/ai-usage-core/src/rate_limits/kiro.rs`** (new module, strictly under 1000 lines):
   - `pub fn discover() -> Option<PathBuf>`: same ordered search as `gemini::discover()` for executable regular file `"kiro-cli"`.
   - `pub fn strip_ansi(input: &str) -> String`: strips ANSI CSI (`ESC [ ... 0x40..=0x7E`), OSC (`ESC ] ...` terminated by BEL `0x07` or ST `ESC \`), and 2-byte `ESC <byte>` sequences; normalizes `\r\n` and `\r` to `\n`.
   - `pub fn parse(raw: &str, now: DateTime<Utc>) -> Result<RateLimitObservation, RateLimitErrorCode>`:
     - Header line (`Estimated Usage | resets on YYYY-MM-DD | <PLAN>`): extracts trimmed non-empty `plan_type` from the 3rd `|` segment (`KIRO PRO+`, `KIRO FREE`, `KIRO PRO`, `KIRO PRO MAX`, `KIRO POWER`, or any non-empty label) and parses `resets on YYYY-MM-DD` (case-insensitive) via `chrono::NaiveDate::parse_from_str(..., "%Y-%m-%d")` into UTC midnight `DateTime<Utc>` (`and_hms_opt(0, 0, 0)`). Missing/unparseable date yields `None`.
     - Covered plan credits (primary): matches `Credits (<used> of <limit> covered in plan)` with optional trailing `, <pct>%` (supports decimals and thousands commas; rejects negative or non-finite values with `InvalidResponse`). Produces `RateLimitCredits { unit: RateLimitCreditUnit::Credits, enabled: true, unlimited: false, used: Some(used), limit: Some(limit), balance: Some((limit - used).max(0.0)), used_percent, resets_at }` where `used_percent = parsed_pct.or_else(|| (limit > 0.0).then(|| used / limit * 100.0))`.
     - Bonus/trial & overage/add-on variations: coexisting `Bonus credits`, `Trial credits: <used>/<limit> ...`, `Additional credits:`, `Add-on credits ...`, `Overage ...`, and footer URL lines are tolerated and must NEVER overwrite a parsed covered-plan `Credits (... covered in plan)` entry. When no covered-plan line exists, fall back to parsing `Trial credits: <used>/<limit>` or `Bonus credits: <used>/<limit>` into `RateLimitCredits` with derived `balance` and `used_percent`. If neither exists, return `Err(RateLimitErrorCode::InvalidResponse)`.
     - Returns `RateLimitObservation { plan_type, observed_at: now, windows: vec![], credits: Some(credits) }`.
   - `pub fn classify_error(stripped_output: &str) -> RateLimitErrorCode`: case-insensitive inspection of combined stripped stdout+stderr:
     - `"not logged in"`, `"kiro-cli login"`, `"kiro_api_key"`, `"no credentials"` -> `CredentialsMissing`
     - `"unauthorized"`, `"token expired"`, `"session expired"`, `"invalid token"`, `"authentication failed"`, `"401"`, `"403"` -> `Unauthorized`
     - `"rate limit"`, `"too many requests"`, `"429"`, `"throttl"` -> `RateLimited`
     - Otherwise -> `InvalidResponse`
   - `pub fn fetch(binary: &Path, timeout: Duration) -> Result<RateLimitObservation, RateLimitErrorCode>`:
     - Computes ONE shared `deadline = Instant::now() + timeout` across execution, pipe draining, and the compatibility retry (never grant a fresh timeout on retry).
     - Runs fixed argv `["chat", "--v2", "--no-interactive", "/usage"]` via `Command::new(binary)` (no shell), `current_dir` set to a private `0700` `tempfile::Builder` temp dir, `stdin(Stdio::null())`, `stdout(Stdio::piped())`, `stderr(Stdio::piped())`, `env("NO_COLOR", "1")`.
     - On Unix, places the child in its own process group (`CommandExt::process_group(0)` so `pgid == child.id()`) and records `pgid` immediately after spawn.
     - Drains stdout and stderr using cancellable non-blocking reads (`O_NONBLOCK` + `libc::poll` bounded by remaining time until `deadline`; NO unbounded blocking `read_to_end` and NO unbounded reader thread `.join()`). Captures at most 64 KiB (`65_536` bytes) per stream and continues reading and discarding bytes beyond 64 KiB until EOF or `deadline`.
     - Polls `child.try_wait()` alongside pipe EOF:
       - Reaps the direct child as soon as it exits, while continuing non-blocking pipe draining only until both pipes hit EOF or `Instant::now() >= deadline`.
       - If `Instant::now() >= deadline` while the direct child is still running OR a descendant helper keeps stdout/stderr open after early parent exit: stops waiting immediately, terminates the CLI-owned process group (`libc::kill(-(pgid as i32), libc::SIGKILL)` on Unix plus `child.kill()` if not yet reaped), reaps within a bounded cleanup budget (<= 250 ms), closes both read descriptors, and returns `Err(RateLimitErrorCode::Timeout)`.
       - On normal completion (exit + EOF on both pipes), cleans up the process group via a guard so no residual CLI-owned helper survives.
     - Compatibility fallback: if exit is non-zero and stripped combined output mentions `--v2` alongside an unknown/unexpected argument indicator (e.g. `"unexpected argument"` / `"unrecognized"` / `"unknown option"`), retry once with `["chat", "--no-interactive", "/usage"]` using the remaining time before the SAME `deadline` (if `Instant::now() >= deadline`, return `Err(RateLimitErrorCode::Timeout)` without spawning).
     - On success (`exit.success()`): parse stripped stdout via `parse(&stripped_stdout, Utc::now())`; if parse fails, inspect stripped combined stdout+stderr with `classify_error` (so auth errors printed with exit 0 still map to `CredentialsMissing` / `Unauthorized` / `RateLimited`, otherwise `InvalidResponse`).
     - On non-zero exit: return `Err(classify_error(&stripped_combined))`.
     - Spawn `ErrorKind::NotFound` -> `Err(RateLimitErrorCode::CliMissing)`.

5. **`crates/ai-usage-core/src/rate_limits/store.rs`**:
   - Add `pub fn upsert(&self, key: &str, observation: &RateLimitObservation) -> io::Result<()>`:
     - Ensures parent directory exists (`0700` on Unix).
     - Acquires an in-process mutex (shared or per-store) AND on Unix opens a fresh companion lock file `<parent>/<filename>.lock` (`0600`) with `OpenOptions::new().create(true).write(true)` and locks it via `libc::flock(fd, libc::LOCK_EX)` (releasing via `LOCK_UN` / drop guard on return). Note: opening a fresh `File` description per call ensures `flock` serializes both independent processes AND independent `RateLimitObservationFileStore` instances in the same process.
     - Inside the lock: loads the latest on-disk map via `self.load()` (treating `NotFound` as empty `BTreeMap`), inserts `(key.to_owned(), observation.clone())`, and atomically writes via `self.save(&map)` (`NamedTempFile` `0600` + `flush()` + `persist()`).
   - Keep `load()` and `save()` signatures intact for existing callers and tests.

6. **`crates/ai-usage-core/src/rate_limits/service.rs`**:
   - Add `KiroFetcher` implementing `RateLimitFetcher`: `kiro::discover().ok_or(Code::CliMissing)?` then `tokio::task::spawn_blocking(move || kiro::fetch(&path, Duration::from_secs(15)))`.
   - Update `RateLimitUsageService::new(claude, codex, gemini, kiro, store)` to accept 4 fetchers and construct slot 3 `(Provider::Kiro, kiro, 60)`.
   - Update `RateLimitUsageService::production(paths)` to wire `Arc::new(KiroFetcher)`.
   - Update `current()` to `tokio::join!(self.entry(0, now), self.entry(1, now), self.entry(2, now), self.entry(3, now))` returning all 4 providers.
   - Update `entry()` persistence on `Ok(observation)`: call `store.upsert(key, &observation)` (inside `spawn_blocking` or under `self.store_lock`) strictly AFTER `slot.fetcher.fetch(now).await` finishes (never hold the store lock during vendor I/O).
   - Implement uniform Kiro credit expiry helper evaluated against read time `now`:
     - **`cached_snapshot(now)`**: load `(Provider::Kiro, "kiro")` alongside Claude, Codex, Gemini. For `Provider::Kiro`, if `obs.credits.as_ref().is_none_or(|c| c.resets_at.is_some_and(|r| r <= now))`, omit the observation and return `entry(Provider::Kiro, Status::Unavailable, None, None)` instead of `Status::Ok`.
     - **Throttled / backoff cached return in `entry(index, now)`**: before returning `cached.clone()` during throttle (`now - last < interval`) or backoff (`now < retry_at`), if `slot.provider == Provider::Kiro` and `cached.credits.as_ref().is_some_and(|c| c.resets_at.is_some_and(|r| r <= now))`, return a sanitized copy with `credits: None`, `fetched_at: None`, `plan_type: None`, `stale: false`, and `status` downgraded to `Status::Unauthorized` if `matches!(cached.error_code, Some(Code::Unauthorized | Code::TokenExpired))` else `Status::Unavailable`, while preserving `error_code`, `message`, `last_attempt`, `throttles`, and `retry_at`.
     - **Fetch-error stale fallback in `entry(index, now)`**:
       - Skip stale fallback when `matches!(slot.provider, Provider::Claude | Provider::Kiro) && matches!(code, Code::Unauthorized | Code::TokenExpired)`.
       - For `Provider::Kiro`, filter candidate observation by clearing `o.credits` if `c.resets_at.is_some_and(|r| r <= now)` and retain `Some(o)` iff `o.credits.is_some()` (even when `o.windows.is_empty()`). Preserve exact existing window-based filtering for Claude, Codex, and Gemini.
   - Update `entry()` `Code::CliMissing` message to be provider-aware:
     - `Provider::Gemini => "Install the Google Antigravity CLI (agy)"`
     - `Provider::Kiro => "Install the Kiro CLI (kiro-cli)"`
     - `_ => "Required CLI was not found"`

7. **`crates/ai-usage-core/src/rate_limits/formatting.rs`**:
   - Add `Id::KiroCredit => "Kiro credit"` in `title()`.
   - Update `credit_summary(c)` for `RateLimitCreditUnit::Credits`:
     - If `(Some(u), Some(l))` -> `format!("{} / {} credits{}", number(u), number(l), c.used_percent.map(|p| format!(" ({p:.0}%)")).unwrap_or_default())`.
     - Else fall back to existing `c.balance.map(|v| format!("{} credits left", number(v))).unwrap_or_else(|| "available".into())` (preserving Codex balance-only formatting).
   - Include `Id::KiroCredit` in `credit_lines()`.

## Key Invariants and Pitfalls

- **Never join blocking pipe threads after timeout**: a descendant helper spawned by `kiro-cli` (such as an MCP server) can inherit stdout/stderr and block `read_to_end` forever even after the direct child exits or is killed. Use non-blocking `poll` + process group `SIGKILL` (`-pgid`) bounded by one shared deadline.
- **Keep draining past 64 KiB**: stopping reads at 64 KiB without discarding subsequent bytes will stall a chatty child on a full pipe buffer.
- **Never grant a second 15s timeout on `--v2` fallback**: pass the original `Instant` deadline to the fallback attempt.
- **Exact reset boundary is `<= now`**: `resets_at == now` is expired; `resets_at > now` is valid. Enforce this identically in `cached_snapshot`, throttled/backoff `entry`, and error fallback.
- **Do not leak raw CLI text**: `ProviderRateLimits.message` must only hold fixed application-owned strings.
- **Preserve Codex credit formatting**: Codex sends `unit: Credits` with `balance: Some(...)`, `used: None`, `limit: None` and must still format as `"62,500 credits left"`.

## Test Cases

1. **`crates/ai-usage-core/tests/paths_types_tests.rs`**:
   - `PieChartId::ALL` has 10 entries ending in `"kiroCredit"`.
   - `PieChartId::menu_bar_cases()` has 8 entries: contains `PieChartId::KiroCredit` and excludes `PieChartId::ClaudeCredit` and `PieChartId::CodexCredit`.
   - `RateLimitProvider::Kiro` serializes/deserializes as `"kiro"`.
   - `RateLimitCredits` without `resetsAt` deserializes cleanly with `resets_at: None` and omits `resetsAt` when `None`; with `Some(dt)` round-trips `resetsAt`.

2. **`crates/ai-usage-core/tests/rate_limits_tests.rs`**:
   - Real `kiro-cli 3.8.0` `/usage` fixture (`KIRO PRO+`, `resets on 2027-01-01`, `Bonus credits`, `Trial credits: 0.00/500 credits used, expires in 364 days`, `Credits (0.25 of 1928 covered in plan), 0.0%`, `Additional credits:`) -> `plan_type == Some("KIRO PRO+")`, `resets_at == 2027-01-01T00:00:00Z`, `used == Some(0.25)`, `limit == Some(1928.0)`, `balance == Some(1927.75)`, `used_percent == Some(0.0)`, `unit == Credits`.
   - Plan variations (`KIRO FREE`, `KIRO PRO`, `KIRO PRO MAX`, `KIRO POWER`), comma-formatted values (`1,250.50 of 2,000`), overage/add-on lines, ANSI CSI/OSC escape sequences -> parsed accurately without corruption.
   - Trial/bonus-only account without covered-plan line -> falls back to `Trial credits: 100.00/500 credits used` (`used=100`, `limit=500`, `balance=400`, `used_percent=20`).
   - Invalid/negative/unparseable output -> `Err(InvalidResponse)`.
   - Error classification fixtures: `"Not logged in. Set the KIRO_API_KEY..."` -> `CredentialsMissing`; `"401 Unauthorized"` / `"Session expired"` -> `Unauthorized`; `"429 Too Many Requests"` -> `RateLimited`; arbitrary error -> `InvalidResponse`.
   - Subprocess `--v2` compatibility fallback: fake `kiro-cli` script that rejects `--v2` with exit 2 and `"error: unexpected argument '--v2' found"` and succeeds without `--v2` -> returns `Ok(observation)` within the single deadline.
   - Inherited-pipe helper fixture (Unix): fake `kiro-cli` spawns a background `sleep 30` child inheriting stdout/stderr and either exits early OR hangs -> `kiro::fetch` returns `Err(Timeout)` within deadline + bounded cleanup (< 2s for a 150ms test timeout) and the helper PID is dead (`libc::kill(pid, 0) == -1`).
   - Oversized-output fixture (Unix): fake `kiro-cli` prints valid header + covered credits + >128 KiB trailing filler lines -> completes cleanly with `Ok(observation)` without hanging.
   - `RateLimitUsageService` 4-slot tests:
     - Existing 3-fetcher call sites updated to 4 fetchers.
     - Kiro `CliMissing` produces `"Install the Kiro CLI (kiro-cli)"`; Gemini `CliMissing` retains `"Install the Google Antigravity CLI (agy)"`.
     - Kiro credit expiry boundary (`resets_at - 1s` vs `resets_at == now`):
       - `cached_snapshot(resets_at - 1s)` -> `Status::Ok` with credits; `cached_snapshot(resets_at)` -> `Status::Unavailable` with `credits: None`.
       - Throttled & `RateLimited`-backoff `entry(3, resets_at - 1s)` -> retains credits; `entry(3, resets_at)` -> `Status::Unavailable`, `stale: false`, `credits: None`, preserving `error_code == Some(RateLimited)` and not invoking fetcher early during backoff.
       - Fetch-error fallback retains non-expired Kiro credit-only observation as `Status::Stale`, drops it at `resets_at == now` (`Status::Unavailable`), and skips fallback on `Unauthorized`.
   - Cross-process / independent-owner concurrent-writer regression on `RateLimitObservationFileStore`: two independent `RateLimitObservationFileStore` instances (spawned across threads/tasks against one temp `rate-limits.json`) concurrently call `upsert` for `"claude"` and `"kiro"` across repeated iterations -> final loaded map contains BOTH `"claude"` and `"kiro"` with valid JSON and Unix mode `0600`.
   - `formatting`: `title(PieChartId::KiroCredit) == "Kiro credit"`, `ratio_label(PieChartId::KiroCredit, ...)` formats `"26%"`, `credit_summary` formats Kiro `"500 / 1,928 credits (26%)"` and preserves Codex `"62,500 credits left"`, and `credit_lines` includes Kiro.

## Verification Commands and Acceptance Criteria

```bash
rustfmt --check crates/ai-usage-core/src/types.rs crates/ai-usage-core/src/rate_limits/mod.rs crates/ai-usage-core/src/rate_limits/kiro.rs crates/ai-usage-core/src/rate_limits/claude.rs crates/ai-usage-core/src/rate_limits/codex.rs crates/ai-usage-core/src/rate_limits/store.rs crates/ai-usage-core/src/rate_limits/service.rs crates/ai-usage-core/src/rate_limits/formatting.rs crates/ai-usage-core/tests/paths_types_tests.rs crates/ai-usage-core/tests/rate_limits_tests.rs
cargo test --locked -p ai-usage-core --test paths_types_tests --test rate_limits_tests
cargo clippy --locked -p ai-usage-core --all-targets -- -D warnings
wc -l crates/ai-usage-core/src/types.rs crates/ai-usage-core/src/rate_limits/*.rs
```

Done when:
- All four commands exit `0`.
- Every `paths_types_tests` and `rate_limits_tests` case (including inherited-pipe helper, oversized output, exact reset boundary on startup/backoff/fallback, and concurrent store upsert) passes.
- Every `.rs` file checked by `wc -l` is strictly under 1000 lines.

## Amendment 2026-12-02 (blocked-wave-scope-or-contract, round 1)

- Authorized the repository's configured default Cargo output directory `target` (gitignored via `.gitignore`) in `writePaths` and `artifactRoots`, replacing `tmp/cargo-target/kiro-01-core-types-and-fetcher`.
- Removed `CARGO_TARGET_DIR` redirection from the verification commands so Cargo writes directly to `target` without redirecting build output.
- Pending Rust plans are ordered serially via `dependsOn` so no two same-wave plans share `target`. Never stage or commit `target/`.

## Progress Log

Record progress only in this worker's own progress note; read each target file fresh before editing, verify pre/post content hashes to detect drift, never modify `impl-plans/active/` or run concurrent git operations, and keep all edits strictly within `writePaths`.

Partial implementation: added serialized observation-store upsert and wired service persistence to it after fetch; added an independent-store concurrency test. The scoped core tests passed on rerun (25 tests), and core clippy passed. The initial test run had a Gemini fixture timeout; logs are under `tmp/kiro-usage-20261202/kiro-01-core-types-and-fetcher/`. Kiro types, fetcher, expiry handling, formatting, regression cases, and the complete acceptance checks remain outstanding. This plan is not complete.

Continuation: implemented Kiro types, fetcher, service expiry and formatting, with parser, subprocess, expiry, serialization and cross-process store tests. Core clippy and scoped rustfmt passed; all checked source files are under 1000 lines. The required test command remains failing: `cargo-test-cont5.log` records four subprocess fixture failures, including existing Gemini timeouts and Kiro fixture startup timeouts. The cause is unclassified and must be resolved and the full gates rerun before completion.

Continuation verification: the unchanged source passed the required scoped test command (31 tests, zero failures), rustfmt, core clippy, and the file-length check; complete logs are `cargo-test-cont6.log`, `rustfmt-cont6.log`, `clippy-cont6.log`, and `wc-cont6.log` under `tmp/kiro-usage-20261202/kiro-01-core-types-and-fetcher/`. The earlier subprocess timeouts did not reproduce; their cause remains unconfirmed. All checked source files have fewer than 1000 lines. Implementation-phase acceptance checks are complete; independent review and downstream integration remain pending.

Adversarial review repair `kiro-01-adv-1`: warm each newly written inherited-pipe fixture script before the timed invocation, retaining both parent modes and all existing assertions. Five consecutive full rate-limit test runs passed 18/18; the required combined test passed 31/31, and rustfmt, core clippy, and the file-length check passed. Complete logs are `adv1-repeat.log`, `adv1-acceptance.log`, `adv1-rustfmt.log`, `adv1-clippy.log`, and `adv1-wc.log` under `tmp/kiro-usage-20261202/kiro-01-core-types-and-fetcher/`. Independent re-review and downstream integration remain pending.
