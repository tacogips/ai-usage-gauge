# Plan kiro-06-core-file-length-splits: Zero-Behavior-Change Core Module Splits (< 1000 Lines)

- **planId**: `kiro-06-core-file-length-splits`
- **dependsOn**: `["kiro-01-core-types-and-fetcher", "kiro-03-cli-rate-limits", "kiro-04-tauri-tray-and-icons"]`
- **writePaths**:
  - `crates/ai-usage-core/src/aggregation/mod.rs`
  - `crates/ai-usage-core/src/aggregation/snapshot_service.rs`
  - `crates/ai-usage-core/src/aggregation/snapshot_scan.rs`
  - `crates/ai-usage-core/src/aggregation/collector.rs`
  - `crates/ai-usage-core/src/aggregation/merge.rs`
  - `crates/ai-usage-core/src/dashboard/mod.rs`
  - `crates/ai-usage-core/src/dashboard/router.rs`
  - `crates/ai-usage-core/src/dashboard/router_helpers.rs`
  - `crates/ai-usage-core/src/dashboard/assets.rs`
  - `crates/ai-usage-core/src/dashboard/machine_routes.rs`
  - `crates/ai-usage-core/src/pricing/fallback_table.rs`
  - `crates/ai-usage-core/src/scanner/claude.rs`
  - `crates/ai-usage-core/src/scanner/codex.rs`
  - `crates/ai-usage-core/tests/dashboard_router_tests.rs`
  - `crates/ai-usage-core/tests/scanner_tests.rs`
  - `crates/ai-usage-core/tests/sqlite_stores_tests.rs`
  - `target`
- **sharedPaths**: `[]`
- **artifactRoots**:
  - `target`
- **designReferences**:
  - `design-docs/specs/design-subscription-rate-limits.md` ("Workspace Rust file-length compliance (< 1000 lines)")

## Intent and Repository Context

Resolve the two pre-existing >1000-line Rust source file violations in `crates/ai-usage-core` (`snapshot_service.rs` at 1123 lines and `router.rs` at 1155 lines) through strictly structural, zero-behavior-change extractions into cohesive sibling modules (`snapshot_scan.rs` and `router_helpers.rs`), so that together with `kiro-04-tauri-tray-and-icons`'s split of `src-tauri/src/main.rs`, the workspace-wide Rust `< 1000 lines` gate exits `0` with zero violations.

This plan runs in Wave 3 after Wave 1 (`kiro-01`) and Wave 2 (`kiro-03`, `kiro-04`) complete so no concurrent Rust build can observe an intermediate split state in the shared working directory.

Existing repository code to imitate:
- `crates/ai-usage-core/src/dashboard/mod.rs` + `crates/ai-usage-core/src/dashboard/machine_routes.rs`: sibling module extending `impl MachineDashboardRouter` via `mod machine_routes;` without changing any public paths.
- `crates/ai-usage-core/src/aggregation/mod.rs`: module declarations for aggregation helpers (`blocks`, `buckets`, `collector`, `merge`, `rolling`, `snapshot_service`).

## Non-Goals

- Do NOT change any runtime behavior, HTTP status codes, JSON response shapes, caching/scanning logic, or public symbol paths.
- Do NOT modify `crates/ai-usage-core/src/rate_limits/`, `crates/ai-usage-core/src/types.rs`, `crates/ai-usage-cli/`, `src-tauri/`, `frontend/`, `README.md`, `llms.txt`, `Cargo.toml`, or `design-docs/`.
- Do NOT touch `.agents/skills/apple-notarization-setup/SKILL.md` or `.agents/skills/macos-cask-release/SKILL.md`.

## Target Files, Symbols, and Contracts

1. **Aggregation split (`crates/ai-usage-core/src/aggregation/`)**:
   - `crates/ai-usage-core/src/aggregation/mod.rs`: declare `mod snapshot_scan;` (or `pub(crate) mod snapshot_scan;`).
   - `crates/ai-usage-core/src/aggregation/snapshot_scan.rs` (new, ~330 lines): move the pure local file-discovery, recency-partitioning, and parallel time-slice / historical-range scan helpers currently at lines 803-1123 of `snapshot_service.rs`:
     - `pub(crate) struct DiscoveredFile` (or moved with `pub(crate)` visibility so both `snapshot_service.rs` and `snapshot_scan.rs` use it cleanly)
     - `pub fn local_day_bounds(day: NaiveDate, tz: Tz) -> (DateTime<Utc>, DateTime<Utc>)`
     - `pub(crate) fn discover_local_files(...)`
     - `fn file_mtime_unix_secs(...)`
     - `fn collect_jsonl(...)`
     - `pub(crate) fn partition_files_by_recency(...)`
     - `struct SliceJob`
     - `pub(crate) fn run_time_slice_workers(...)`
     - `pub(crate) fn scan_historical_range(...)`
     - `pub(crate) fn insert_dedup(...)`
   - `crates/ai-usage-core/src/aggregation/snapshot_service.rs` (~805 lines): import helpers from `super::snapshot_scan` and re-export `pub use super::snapshot_scan::local_day_bounds;` so `ai_usage_core::aggregation::snapshot_service::local_day_bounds` remains unchanged for all external callers and tests.

2. **Dashboard router split (`crates/ai-usage-core/src/dashboard/`)**:
   - `crates/ai-usage-core/src/dashboard/mod.rs`: declare `mod router_helpers;` (right beside `mod machine_routes;`).
   - `crates/ai-usage-core/src/dashboard/router_helpers.rs` (new, ~380 lines): move lines 786-1155 of `router.rs`:
     - `impl MachineDashboardRouter` methods: `pub(super) async fn handle_subdirectories(...)`, `pub(super) async fn handle_set_directory_name(...)`, `pub(super) async fn handle_clear_cache(...)`.
     - Pure query/range/loopback helpers: `pub struct QueryParams` + `impl QueryParams`, `pub(super) fn parse_query(...)`, `pub(super) fn resolve_range_bounds(...)`, `pub(super) fn is_valid_loopback_host(...)`, `pub(super) fn is_valid_loopback_origin(...)`.
   - `crates/ai-usage-core/src/dashboard/router.rs` (~790 lines): adjust field/helper visibility on `MachineDashboardRouter` to `pub(super)` where needed by `router_helpers` (matching `machine_routes.rs`), import helpers from `super::router_helpers`, and re-export `pub use super::router_helpers::QueryParams;` so `ai_usage_core::dashboard::router::QueryParams` remains unchanged.

3. **Formatting-only `rustfmt --edition 2021` alignment for baseline `ai-usage-core` files**:
   - Run `rustfmt --edition 2021` (formatting-only, zero logic or behavior edits) on the 10 pre-existing unformatted `crates/ai-usage-core` files so `cargo fmt -p ai-usage-core -- --check` and the downstream `cargo fmt --all -- --check` workspace gate exit `0`:
     - `crates/ai-usage-core/src/aggregation/collector.rs`
     - `crates/ai-usage-core/src/aggregation/merge.rs`
     - `crates/ai-usage-core/src/dashboard/assets.rs`
     - `crates/ai-usage-core/src/dashboard/machine_routes.rs`
     - `crates/ai-usage-core/src/pricing/fallback_table.rs`
     - `crates/ai-usage-core/src/scanner/claude.rs`
     - `crates/ai-usage-core/src/scanner/codex.rs`
     - `crates/ai-usage-core/tests/dashboard_router_tests.rs`
     - `crates/ai-usage-core/tests/scanner_tests.rs`
     - `crates/ai-usage-core/tests/sqlite_stores_tests.rs`

## Key Invariants and Pitfalls

- **Preserve exact re-exports**: callers may import `ai_usage_core::aggregation::snapshot_service::local_day_bounds` or `ai_usage_core::dashboard::router::QueryParams`. Re-exporting both from their original modules guarantees 100% API compatibility.
- **Formatting-only on baseline files**: do NOT make any semantic, logic, or test-assertion changes in the 10 baseline formatting-only files; apply `rustfmt --edition 2021` only.
- **Zero dead-code / clippy warnings**: keep `pub(super)` / `pub(crate)` visibility tight so `cargo clippy --locked -p ai-usage-core --all-targets -- -D warnings` passes with zero warnings.
- **Keep all 16 owned `.rs` files strictly under 1000 lines**.

## Test Cases

Existing integration suites verify exact behavioral preservation without modification:
- `aggregation_tests` -> all local scan, recency partition, parallel time-slice, historical range, and cache persistence tests pass unchanged.
- `dashboard_router_tests` -> all query parsing, range resolution, loopback host/origin mutation gate, subdirectory listing/rename, and cache-clear route tests pass unchanged.
- `scanner_tests` and `sqlite_stores_tests` -> all scanner and SQLite cache/store tests pass unchanged after formatting-only alignment.

## Verification Commands and Acceptance Criteria

```bash
rustfmt --edition 2021 --check crates/ai-usage-core/src/aggregation/mod.rs crates/ai-usage-core/src/aggregation/snapshot_service.rs crates/ai-usage-core/src/aggregation/snapshot_scan.rs crates/ai-usage-core/src/aggregation/collector.rs crates/ai-usage-core/src/aggregation/merge.rs crates/ai-usage-core/src/dashboard/mod.rs crates/ai-usage-core/src/dashboard/router.rs crates/ai-usage-core/src/dashboard/router_helpers.rs crates/ai-usage-core/src/dashboard/assets.rs crates/ai-usage-core/src/dashboard/machine_routes.rs crates/ai-usage-core/src/pricing/fallback_table.rs crates/ai-usage-core/src/scanner/claude.rs crates/ai-usage-core/src/scanner/codex.rs crates/ai-usage-core/tests/dashboard_router_tests.rs crates/ai-usage-core/tests/scanner_tests.rs crates/ai-usage-core/tests/sqlite_stores_tests.rs
cargo fmt -p ai-usage-core -- --check
cargo test --locked -p ai-usage-core --test aggregation_tests --test dashboard_router_tests --test scanner_tests --test sqlite_stores_tests
cargo clippy --locked -p ai-usage-core --all-targets -- -D warnings
wc -l crates/ai-usage-core/src/aggregation/mod.rs crates/ai-usage-core/src/aggregation/snapshot_service.rs crates/ai-usage-core/src/aggregation/snapshot_scan.rs crates/ai-usage-core/src/aggregation/collector.rs crates/ai-usage-core/src/aggregation/merge.rs crates/ai-usage-core/src/dashboard/mod.rs crates/ai-usage-core/src/dashboard/router.rs crates/ai-usage-core/src/dashboard/router_helpers.rs crates/ai-usage-core/src/dashboard/assets.rs crates/ai-usage-core/src/dashboard/machine_routes.rs crates/ai-usage-core/src/pricing/fallback_table.rs crates/ai-usage-core/src/scanner/claude.rs crates/ai-usage-core/src/scanner/codex.rs crates/ai-usage-core/tests/dashboard_router_tests.rs crates/ai-usage-core/tests/scanner_tests.rs crates/ai-usage-core/tests/sqlite_stores_tests.rs
```

Done when:
- All five commands exit `0`.
- All `aggregation_tests`, `dashboard_router_tests`, `scanner_tests`, and `sqlite_stores_tests` pass with zero behavior regressions.
- `cargo fmt -p ai-usage-core -- --check` exits `0`.
- Every owned `.rs` file is strictly under 1000 lines (`snapshot_service.rs` < 1000, `snapshot_scan.rs` < 1000, `router.rs` < 1000, `router_helpers.rs` < 1000, and all formatted baseline files < 1000).

## Amendment 2026-12-02 (blocked-wave-scope-or-contract, round 1)

- Authorized the repository's configured default Cargo output directory `target` (gitignored via `.gitignore`) in `writePaths` and `artifactRoots`, replacing `tmp/cargo-target/kiro-06-core-file-length-splits`.
- Removed `CARGO_TARGET_DIR` redirection from the verification commands so Cargo writes directly to `target`. Never stage or commit `target/`.

## Amendment 2026-12-02 (blocked-wave-scope-or-contract, round 2)

- Amended the standalone `rustfmt` verification command to pass `--edition 2021` (`rustfmt --edition 2021 --check ...`), matching `[workspace.package] edition = "2021"` in `Cargo.toml`, so existing `async` code in `crates/ai-usage-core/src/dashboard/router.rs` and `router_helpers.rs` parses cleanly.
- Authorized the 10 exact pre-existing unformatted `crates/ai-usage-core` files in `writePaths` strictly for formatting-only `rustfmt --edition 2021` alignment, with `cargo fmt -p ai-usage-core -- --check` and `--test scanner_tests --test sqlite_stores_tests` added to verification, so downstream `kiro-05-docs-and-full-gate`'s `cargo fmt --all -- --check` workspace gate exits `0` without modifying Rust files during the docs/gate wave.

## Progress Log

Record progress only in this worker's own progress note; read each target file fresh before editing, verify pre/post content hashes to detect drift, never modify `impl-plans/active/` or run concurrent git operations, and keep all edits strictly within `writePaths`.

### Implementation progress

- Extracted scan and dashboard helpers into sibling modules; retained the original public re-exports.
- Applied formatting-only alignment to the ten authorized baseline files.
- Required verification and author self-check are recorded in the plan-local evidence directory; formal reviews and final integration remain downstream.

- Verification: standalone rustfmt, package cargo fmt, four targeted integration suites (62 passed), package clippy, line counts, workspace clippy, and workspace tests all exited 0. Logs: `tmp/kiro-usage-20261202/kiro-06-core-file-length-splits/`.
- Completion criteria met for this implementation: all 16 owned Rust files are below 1000 lines (maximum 966), and both original public re-exports remain available.
