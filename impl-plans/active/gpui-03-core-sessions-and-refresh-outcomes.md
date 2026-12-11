# GPUI-03: Core Distinct Sessions KPI and Coalesced Refresh Outcomes

**Plan ID**: `gpui-03-core-sessions-and-refresh-outcomes`
**Status**: Completed
**Design Reference**: `design-docs/specs/design-pure-gpui-migration.md#committed-coalesced-refresh-post-controlrefresh`, `design-docs/specs/design-pure-gpui-migration.md#distinct-sessions-kpi-data-contract-ai-usage-core-additive-extension`
**Wave**: 2 (parallel with `gpui-04-packaging-scripts-and-linux-ci`)
**Depends On**: `gpui-01-workspace-and-app-scaffold`

## Purpose and Context

Implement the two small additive `ai-usage-core` contracts required by the accepted v0.9.0 design (`GPUI-DESIGN-03` and `GPUI-DESIGN-04`):
1. `MachineCollector::refresh_all_with_outcomes` so callers (such as `POST /control/refresh`) learn exact per-machine success/failure outcomes of the current coalesced refresh attempts independently of whether older cached/stale snapshots remain in `MachineSnapshotStore`.
2. Accurate, granularity-invariant distinct **Sessions** KPI tracking backed by valid non-empty `TimestampedUsageEvent.session_id`, explicit raw-event scan provenance (`raw_events_observed_from` / `raw_events_observed_through`) propagated verbatim through `CostSnapshotMerge::merge`, additive local-only SQLite `daily_sessions` / `daily_session_gaps` / `session_coverage_ranges` tables, and additive `sessionCount` / `sessionCountStatus` / `sessionObservedThrough` fields on `GET /api/metrics`.

## Non-Goals

- Do NOT modify existing SQLite `PRAGMA user_version = 1`, legacy `coverage_ranges` / `directory_coverage_ranges` / `antigravity_coverage_ranges` semantics, or remote SSH cache schemas.
- Do NOT break existing `MachineCollector::refresh_all`, `UsageAggregationCache::merge_day`, or `UsageAggregationCache::save_live_day` signatures (keep them delegating with defaults so existing callers/tests remain compatible).
- Do NOT change existing cost/token range bounds, rolling-cost calculation, or live-day watermark skip optimization.
- Do NOT exceed 1000 lines in ANY `.rs` file (`types.rs` is currently 983 lines and `aggregation_cache.rs` is 984 lines; put all new session types/query logic in `crates/ai-usage-core/src/dashboard/sessions.rs` and SQLite DDL/queries in `crates/ai-usage-core/src/cache/session_store.rs`).

## Target Files and Contracts

### 1. Per-Machine Coalesced Refresh Outcomes (`GPUI-DESIGN-04`)

- `crates/ai-usage-core/src/aggregation/collector.rs`:
  - Add `#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)] pub struct RefreshAllOutcome { pub attempted: Vec<String>, pub succeeded: Vec<String>, pub failed: Vec<String> }`.
  - Add `pub async fn refresh_all_with_outcomes(&self, desired_from: Option<NaiveDate>, now: DateTime<Utc>) -> RefreshAllOutcome`: spawns `refresh_machine_inner` per enabled machine id, collects `(id, ok)` from `JoinSet`, sorts `attempted`/`succeeded`/`failed` deterministically, and returns `RefreshAllOutcome`. Because `refresh_machine_inner` joins any in-flight leader and returns the leader's `bool`, single-flight coalescing (`AppInvariants.lean` Section 4) is preserved.
  - Keep `pub async fn refresh_all(...)` calling `let _ = self.refresh_all_with_outcomes(desired_from, now).await;`.

### 2. Distinct Sessions Types, Provenance, and Query Logic (`GPUI-DESIGN-03`)

- New module `crates/ai-usage-core/src/dashboard/sessions.rs` (exported via `crates/ai-usage-core/src/dashboard/mod.rs` and re-exported in `crates/ai-usage-core/src/types.rs` with minimal line additions to keep `types.rs < 1000` lines):
  - `#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct DailySessionEntry { pub day: String, pub machine: String, pub agent: String, pub session_id: String, #[serde(skip_serializing_if = "Option::is_none")] pub directory: Option<String> }`
  - `#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct DailySessionGap { pub day: String, pub machine: String, #[serde(skip_serializing_if = "Option::is_none")] pub directory: Option<String> }`
  - `#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub enum SessionCountStatus { Exact, Partial, Unavailable }`
  - `#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct SnapshotSessionMeta { #[serde(default, skip_serializing_if = "Vec::is_empty")] pub daily_sessions: Vec<DailySessionEntry>, #[serde(default, skip_serializing_if = "Vec::is_empty")] pub daily_session_gaps: Vec<DailySessionGap>, #[serde(default, skip_serializing_if = "Vec::is_empty")] pub session_covered_days: Vec<String>, #[serde(default, skip_serializing_if = "Option::is_none")] pub raw_events_observed_from: Option<DateTime<Utc>>, #[serde(default, skip_serializing_if = "Option::is_none")] pub raw_events_observed_through: Option<DateTime<Utc>> }`
  - Helper `extract_daily_sessions(events: &[PricedUsageEvent], machine: &str, tz: Tz) -> (Vec<DailySessionEntry>, Vec<DailySessionGap>)`:
    - Only `!event.session_id.trim().is_empty()` creates a `DailySessionEntry` (trimmed `session_id`).
    - Empty/whitespace `event.session_id` (e.g. Claude records without `sessionId` in `crates/ai-usage-core/src/scanner/claude.rs:130`) NEVER inserts a `DailySessionEntry`; instead records a `DailySessionGap { day, machine, directory }`.
  - Helper `compute_session_summary(snapshot: &CostSnapshot, included_machines: &[String], start: DateTime<Utc>, end: DateTime<Utc>, dir_filter: &DirectoryFilter, tz: Tz) -> SessionSummary { pub count: Option<u64>, pub status: SessionCountStatus, pub observed_through: Option<DateTime<Utc>> }`:
    - Determine whether `[start, end)` aligns to local midnights (whole local calendar days) or includes a partially selected sub-interval `[part_start, part_end)` (e.g., `recent12h`).
    - For partially selected sub-intervals on `local`:
      - Require `obs_from = snapshot.session_meta.raw_events_observed_from` and `obs_through = snapshot.session_meta.raw_events_observed_through`.
      - If either is `None`, mark `incomplete_coverage = true`.
      - Otherwise compute `effective_end = part_end.min(obs_through)`. If `part_start >= effective_end`, mark `incomplete_coverage = true`. Else filter `snapshot.rolling_events` by `part_start <= e.timestamp && e.timestamp < effective_end` and `dir_filter.matches("local", e.directory.as_deref())`: non-empty `session_id` inserts `("local", agent, trimmed_id)`; empty `session_id` sets `has_missing_identity = true`. Mark `incomplete_coverage = true` if `obs_from > part_start`. Set `observed_through = (effective_end < end).then_some(effective_end)`.
    - For whole local calendar days `[d_start, d_end]` on `local`:
      - Check coverage of every day in `[d_start, d_end]` against `session_covered_days` (today is included in `session_covered_days` ONLY when scanned from `obs_from <= today_midnight` OR when a v0.9+ `live_day_session_watermarks` baseline from `today_start` was persisted and merged; never infer session coverage solely from a legacy pre-v0.9 `live_day_watermarks` row).
      - Filter `daily_sessions` by `d_start <= day <= d_end`, `included_machines`, and `dir_filter`; insert `(machine, agent, session_id)` into a `BTreeSet`.
      - Check `daily_session_gaps` matching `d_start <= day <= d_end`, `included_machines`, and `dir_filter` to set `has_missing_identity = true`.
    - For any included non-`"local"` (remote SSH) machine: mark `incomplete_coverage = true`.
    - Classification (strictly aligned with `design-pure-gpui-migration.md:258,272-275`):
      - `Exact`: at least one covered machine/day/sub-interval, `!incomplete_coverage`, and `!has_missing_identity` -> `count = Some(set.len())`, `status = Exact`.
      - `Unavailable`: `included_machines.is_empty()`, OR no selected eligible machine/day/sub-interval has authoritative observation coverage, OR `(set.is_empty() && has_missing_identity)`, OR an incomplete rolling/sub-day slice (`incomplete_coverage`) with `set.is_empty()` and no authoritatively covered whole calendar day -> `count = None`, `status = Unavailable`, `observed_through = None` (so watermarked/incomplete rolling 0-session scopes emit `Unavailable` `"—"` rather than `Partial` `"0+"`).
      - `Partial`: otherwise (at least one verified session in `set`, or at least one authoritatively covered whole calendar day with `!has_missing_identity`, alongside incomplete coverage or missing identity elsewhere) -> `count = Some(set.len())`, `status = Partial`.

### 3. Additive Core Struct, Cache, SnapshotService, Merge, Query, and Router Wiring

- `crates/ai-usage-core/src/types.rs`:
  - Add ONE flattened field to `CostSnapshot`: `#[serde(default, flatten)] pub session_meta: SnapshotSessionMeta` (adds ~2 lines so `types.rs` stays strictly `< 1000` lines!).
  - Add `#[serde(default, flatten)] pub session_meta: SnapshotSessionMeta` on `AggregationCachePayload` (plus `#[serde(default, skip_serializing_if = "Vec::is_empty")] pub live_session_days: Vec<String>` or include v0.9 live-baseline days in `session_meta.session_covered_days`).
- New module `crates/ai-usage-core/src/cache/session_store.rs` (wired in `crates/ai-usage-core/src/cache/mod.rs` and `crates/ai-usage-core/src/cache/aggregation_cache.rs`):
  - **Line-count discipline**: place the new `impl UsageAggregationCache` session methods (`save_live_day_with_sessions`, `merge_day_with_sessions`) plus local-only SQLite DDL, load, and clear helpers directly inside `crates/ai-usage-core/src/cache/session_store.rs` (making `UsageAggregationCache`'s fields/helpers `pub(super)` in `aggregation_cache.rs`) so `crates/ai-usage-core/src/cache/aggregation_cache.rs` (currently 984 lines) adds only minimal hook calls and stays strictly `< 1000` lines.
  - Idempotently creates local-only tables `daily_sessions(day TEXT NOT NULL, agent TEXT NOT NULL, session_id TEXT NOT NULL, directory TEXT NOT NULL, PRIMARY KEY(day, agent, session_id, directory))`, `daily_session_gaps(day TEXT NOT NULL, directory TEXT NOT NULL, PRIMARY KEY(day, directory))`, `session_coverage_ranges(since_day TEXT NOT NULL, through_day TEXT NOT NULL, PRIMARY KEY(since_day, through_day))`, and `live_day_session_watermarks(day TEXT PRIMARY KEY, watermark_unix INTEGER NOT NULL)`.
  - **Cache reset & expiration cleanup**: clear local-only `daily_sessions`, `daily_session_gaps`, `session_coverage_ranges`, and `live_day_session_watermarks` inside BOTH `begin_source_attempt` (fingerprint mismatch reset, `aggregation_cache.rs:277-295`) AND `load` (retention expiration reset, `aggregation_cache.rs:332-350`) in the same SQLite transaction via `session_store::clear_local_session_tables(&tx)`.
  - **Watermarked live-day union & pre-v0.9 upgrade safety**:
    - In `save_live_day_with_sessions`, execute `DELETE FROM daily_sessions WHERE day=?1` and `DELETE FROM daily_session_gaps WHERE day=?1` ONLY when `replace_from <= start` (full-day scan from local midnight), and upsert `live_day_session_watermarks(day, watermark_unix)` marking today as session-tracked from `today_start`.
    - When `replace_from > start` (watermarked tail scan), NEVER delete existing `daily_sessions` or `daily_session_gaps` for `day`; instead use `INSERT OR IGNORE` (union) so previously persisted `[today_start, wm)` morning sessions are preserved.
    - When loading or evaluating `today` whole-day session coverage, treat `today` as session-covered ONLY when `obs_from <= today_midnight` OR a `live_day_session_watermarks` row exists for `today` (never inferring session coverage solely from a pre-v0.9 `live_day_watermarks` row).
  - Keep existing `save_live_day` and `merge_day` delegating with empty session slices so legacy callers/tests remain compatible.
- `crates/ai-usage-core/src/aggregation/snapshot_service.rs`:
  - Persist extracted `daily_sessions` / `daily_session_gaps` in completed-day (`merge_day_with_sessions`) and live-day (`save_live_day_with_sessions`) writes.
  - Populate `session_meta` on all three `CostSnapshot` constructions AND in `CostSnapshot::applying` (`snapshot_service.rs:785`, propagating `session_meta: self.session_meta.clone()`):
    - Line 124 (`load_cached_snapshot`): cached `daily_sessions`/`daily_session_gaps`/`session_covered_days`, `raw_events_observed_from: None`, `raw_events_observed_through: None`.
    - Line 440 (progressive mid-scan callback): `raw_events_observed_from: None`, `raw_events_observed_through: None`.
    - Line 741 (completed scan): merged cached + scanned `daily_sessions`/`daily_session_gaps`/`session_covered_days`, and `raw_events_observed_from`: `Some(wm)` when `cached_today_watermark == Some(wm)` else `Some(local_midnight_utc(live_scan_floor, tz))`, `raw_events_observed_through: Some(now)`.
    - Line 785 (`CostSnapshot::applying`): preserve `session_meta: self.session_meta.clone()`.
- `crates/ai-usage-core/src/aggregation/merge.rs`:
  - In `CostSnapshotMerge::merge` (around line 141 and line 220), carry forward `local`'s `snap.session_meta` verbatim into the merged `CostSnapshot` (leaving `SnapshotSessionMeta::default()` when `local` is not included; never overwriting `raw_events_observed_through` with `latest_generated_at` or `now`).
- `crates/ai-usage-core/src/dashboard/query.rs` and `crates/ai-usage-core/src/dashboard/router.rs`:
  - Extend `MetricsResponse` with `#[serde(skip_serializing_if = "Option::is_none")] pub session_count: Option<u64>`, `pub session_count_status: SessionCountStatus`, and `#[serde(skip_serializing_if = "Option::is_none")] pub session_observed_through: Option<DateTime<Utc>>`.
  - Pass `included_machine_ids` into `DashboardQueryService::metrics` (or add `metrics_with_scope` keeping `metrics` passing `["local"]`/inferred machines) and emit additive `sessionCount` (only when `Some`), `sessionCountStatus`, and `sessionObservedThrough` (only when `Some`) in `handle_metrics`.
- Update existing `CostSnapshot { ... }` struct literals in `crates/ai-usage-core/tests/aggregation_tests.rs`, `crates/ai-usage-core/tests/dashboard_router_tests.rs`, and `crates/ai-usage-cli/tests/cli_tests.rs` with `session_meta: Default::default()`.

## Existing Code to Imitate

- `crates/ai-usage-core/src/aggregation/collector.rs:refresh_machine_inner` and `refresh_all` for `JoinSet` + single-flight outcome collection.
- `crates/ai-usage-core/src/cache/aggregation_cache.rs:antigravity_coverage_ranges` for additive local-only SQLite table migration preserving `PRAGMA user_version = 1`.
- `crates/ai-usage-core/src/aggregation/merge.rs:141-144` for carrying `local`-only fields through `CostSnapshotMerge::merge`.

## Key Pitfalls and Invariants

- Never count empty/whitespace `session_id` as a session; always downgrade coverage via `daily_session_gaps` / `has_missing_identity`.
- Never infer raw coverage from `retention_floor` or from `rolling_events.is_empty()`.
- Keep `crates/ai-usage-core/src/types.rs` and `crates/ai-usage-core/src/cache/aggregation_cache.rs` strictly `< 1000` lines.
- Preserve `live_day_watermark` skip optimization and existing `selected_period_cost_ref` rolling-cost behavior untouched.

## Test Cases (`crates/ai-usage-core/tests/sessions_and_refresh_tests.rs`)

- Two distinct sessions in one 15-minute bucket -> `sessionCount == Some(2)`, `Exact`.
- One session spanning two 15-minute buckets and across midnight -> `sessionCount == Some(1)`, `Exact`.
- Same-day gap: events at `08:00` and `22:00`, query `[09:00, 21:00)` -> `sessionCount == Some(0)`, `Exact`.
- Half-open boundaries: event at `ts == start` included; event at `ts == effective_end` excluded.
- Ordinary `recent12h` request at `14:00:01` against a complete local snapshot observed through `14:00:00` (both `0` and nonzero sessions) -> `Exact` with `sessionObservedThrough == Some(14:00:00)`, preserved through `CostSnapshotMerge::merge`.
- Warm-cache watermark at `10:00` inside `recent12h` `[02:00, 14:00)`: with verified sessions in `[10:00, 14:00)` -> `Partial` (`Some(count)`); with zero sessions in `[10:00, 14:00)` -> `Unavailable` (`None`, `"—"`), never `Exact` or `Partial("0+")`.
- `recent12h` crossing midnight with cached Yesterday (`obs_from == today_midnight > start`) -> never `Exact`.
- Progressive mid-scan snapshot (`raw_events_observed_from == None`) -> never `Exact`.
- Snapshot older than `part_start` (`effective_end <= part_start`) -> `Unavailable`.
- Watermarked live-day union (`save_live_day_with_sessions` with `replace_from > start`) preserves previously persisted `[today_start, wm)` morning sessions while adding afternoon sessions.
- Pre-v0.9 live watermark upgrade safety: a cache containing only legacy `live_day_watermarks` (without `live_day_session_watermarks`) NEVER marks today `Exact` for whole-day session queries.
- Cache invalidation: both `begin_source_attempt` fingerprint mismatch and `load` retention expiration clear `daily_sessions`, `daily_session_gaps`, `session_coverage_ranges`, and `live_day_session_watermarks`.
- `CostSnapshot::applying` preserves `session_meta` verbatim across state/cycle re-application.
- Claude record with empty `session_id` -> never counted as a session; downgrades to `Partial` (with valid sibling sessions) or `Unavailable` (when only missing-ID events exist).
- Machine and directory filters scope `sessionCount` accurately; SSH-only machine filter -> `Unavailable`; mixed local + SSH -> `Partial`.
- Changing chart granularity (`15min`, `hourly`, `6hour`, `daily`) never alters `GET /api/metrics` `sessionCount` or `sessionCountStatus`.
- `MachineCollector::refresh_all_with_outcomes`: all succeed -> `failed.is_empty()`; cached total failure (stale snapshot retained) -> `succeeded.is_empty() && !failed.is_empty()`; partial failure -> both `succeeded` and `failed` non-empty; coalesced waiter receives leader outcome.

## Verification Commands

- `rustfmt --edition 2021 --check crates/ai-usage-core/src/types.rs crates/ai-usage-core/src/aggregation/collector.rs crates/ai-usage-core/src/aggregation/snapshot_service.rs crates/ai-usage-core/src/aggregation/merge.rs crates/ai-usage-core/src/cache/mod.rs crates/ai-usage-core/src/cache/aggregation_cache.rs crates/ai-usage-core/src/cache/session_store.rs crates/ai-usage-core/src/dashboard/mod.rs crates/ai-usage-core/src/dashboard/sessions.rs crates/ai-usage-core/src/dashboard/query.rs crates/ai-usage-core/src/dashboard/router.rs crates/ai-usage-core/tests/sessions_and_refresh_tests.rs crates/ai-usage-core/tests/aggregation_tests.rs crates/ai-usage-core/tests/dashboard_router_tests.rs crates/ai-usage-cli/tests/cli_tests.rs` (exit 0)
- `wc -l crates/ai-usage-core/src/types.rs crates/ai-usage-core/src/cache/aggregation_cache.rs crates/ai-usage-core/src/aggregation/snapshot_service.rs crates/ai-usage-core/src/dashboard/sessions.rs crates/ai-usage-core/src/cache/session_store.rs` (all `< 1000`)
- `mise exec -- cargo test --locked -p ai-usage-core --test sessions_and_refresh_tests` (exit 0)
- `mise exec -- cargo test --locked -p ai-usage-core -p ai-usage-cli` (exit 0)
- `mise exec -- cargo clippy --locked -p ai-usage-core -p ai-usage-cli --all-targets -- -D warnings` (exit 0)

## Completion Criteria

- [x] `MachineCollector::refresh_all_with_outcomes` reports per-machine attempt outcomes independently of cached snapshots.
- [x] Distinct Sessions KPI passes all exact, partial, unavailable, warm-cache, progressive, same-day-gap, missing-ID, and post-commit rolling-cutoff tests.
- [x] Every edited/added Rust file in `crates/ai-usage-core` is strictly `< 1000` lines and passes `rustfmt`, `cargo test`, and `cargo clippy -D warnings`.

## Progress Log

- 2026-12-11: Plan created.
- 2026-12-11: Addressed `GPUI-PLAN-02` by placing `impl UsageAggregationCache` session methods in `session_store.rs` (`aggregation_cache.rs < 1000` lines), clearing local session tables on fingerprint mismatch and retention expiration, preserving `[today_start, wm)` sessions via union on watermarked live-day writes with pre-v0.9 upgrade safety, propagating `session_meta` in `CostSnapshot::applying`, and aligning zero-session incomplete rolling scopes to `Unavailable`.
- 2026-12-11: Implemented `RefreshAllOutcome` / `refresh_all_with_outcomes`, `dashboard/sessions.rs`, `cache/session_store.rs`, `SnapshotService` / `CostSnapshotMerge` / `DashboardQueryService` / `MachineDashboardRouter` session wiring, and 15 integration tests in `sessions_and_refresh_tests.rs`; all rustfmt, line-count (<1000), cargo test, and clippy `-D warnings` checks passed.
