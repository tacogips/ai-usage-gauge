# Implementation Plan: `plan-gauge-app-core`

- **planId**: `plan-gauge-app-core`
- **planPath**: `impl-plans/active/plan-gauge-app-core.md`
- **dependsOn**: `[]` *(Wave 1 dependencies `plan-usage-sources`, `plan-usage-snapshot`, `plan-onboarding` already committed at `97c1418` and archived under `impl-plans/completed/`)*
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§2.1–§2.5, §3.5, §4 Revision 10, §5.1 item 2, §5.2, §6 Revision 10)
- **writePaths**:
  - `odin/gauge_app/types.odin`
  - `odin/gauge_app/state.odin`
  - `odin/gauge_app/worker.odin`
  - `odin/gauge_app/settings.odin`
  - `odin/gauge_app/prefs.odin`
  - `odin/gauge_app/panel.odin`
  - `odin/gauge_app/quota.odin`
  - `odin/gauge_app/config.odin`
  - `odin/gauge_app/model.qnt`
  - `odin/gauge_app/bounded.qnt`
  - `odin/gauge_app/prefs.qnt`
  - `odin/gauge_app/Prefs.lean`
  - `odin/gauge_app/Usage.lean`
  - `odin/gauge_app/proofs/Verified.lean`
  - `odin/gauge_app/proofs/PackedIdentity.lean`
  - `odin/gauge_app/replay/main.odin`
  - `odin/gauge_app/check.py`
  - `odin/gauge_app/acceptance_test.odin`
  - `odin/gauge_app/alloc_test.odin`
  - `odin/gauge_app/prefs_test.odin`
  - `odin/gauge_app/state_test.odin`
  - `odin/gauge_app/worker_test.odin`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 1–4 findings in the headless `odin/gauge_app` core package:
- **H1**: Replace fixed 4 MiB `mem.Arena` in `worker.odin:99-101,141-143` with a growing scratch allocator (`mem.Dynamic_Arena` or `w.allocator` reset per job), working together with `usage_snapshot`'s enforced `Limits.max_scratch_bytes`.
- **H2**: Gate quality in `worker.odin:486-491` on `token_quality != .Exact || unpriced > 0 || malformed > 0` (NOT `cost_quality != .Exact` when fallback estimation set `estimated`), making `c.estimated` propagation and Quality code 3 (`unpriced > 0`) reachable.
- **H4**: Always call ONE single bounded `S.refresh(&w.scanner, locs[:], cov, stop, max_changed_retries = 2)` from `worker.odin:388` (preserving `usage_sources`'s attempt-private `retry_cache` across the very first warm or cold `.Changed` with default-false `append_only_eligible`).
- **B5**: Raise `IDENTITY_GROUP_LIMIT` / `MAX_CELLS` from `256` to `1024` (`IDENTITY_POOL_BYTES = 1024 * 536 = 548_864`), keep `group_index` fail-closed at `1024`, and implement deterministic ranked keyed overflow folding (`cost desc, total_tokens desc, model asc`) per `(day, machine, agent)` with literal `"other"` coalescing across all five token lanes (`input`, `output`, `creation`, `read`, `total_tokens`) + checked `Decimal` cost + `estimated` propagation.
- **B-01 / P-04 / P-11**: Implement the 2-slot 4-owner heap `Projection` ownership machine (`Free`, `WorkerWriting`, `PendingCompletion`, `Retained`) owned by `Worker`, eliminating >326 KiB pthread stack frames and ~640 KiB main-thread copies on `gauge.step()`.
- **QUOTA-INDEPENDENT-PUBLICATION (committed Codex log quota handoff)**: Add `codex_quota_committed: bool`, `codex_quota: Codex_Quota`, and `codex_binding_key: u64` onto `Result`, populated immediately after `S.refresh` succeeds (BEFORE snapshot/quality validation) so live completions carry valid present OR empty committed Codex quota even on spend `.Err`.
- **Wave 2 core fixes**: B-11 upper-bit masking (`0x3fff &~ CHART_LEGACY_MASK`) in `normalize_pie_mask`/`normalize_ratio_mask`; B-13 `dev != 0` guard in `worker.odin:361-365`; B-16 check `shutdown_flag` before starting queued job in `worker_loop` (`worker.odin:130-139`); B-17 mask `enabled_mask & configured` in `patch_changes_query` (`settings.odin:76-84`); `prefs.odin`: preserve the exact 10-byte `settings-v1` wire format (`PREFS_LEN :: 10`, `PREFS_VERSION :: 1`) and add pure `enable_newly_configured(saved: Settings, old_configured, new_configured: u32) -> Settings` enabling newly added source kinds while preserving previously disabled configured kinds; `panel.odin:45` add helper/flag so reopening an already-active Settings panel preserves unapplied draft edits.
- **Wave 3 core perf & DESIGN-CUTOFF-002..005**: Pass `Section_Mask{.Daily}` to `usage_snapshot.begin`; separate worker pre-scan rollback cutoff (`w.last_cutoff_secs`/`w.last_cutoff_nanos`/`w.has_cutoff`) from cached projection reuse state (`w.has_last_ok`, `w.last_ok_scan_gen`, `w.last_ok_cutoff_secs`/`w.last_ok_cutoff_nanos`); establish snapshot-input equivalence independently of `FileReport.step == .Reuse` via an owned, bounded job-scratch copy of `S.view(&w.scanner)` (`REUSE_COMPARE_MAX_BYTES :: 16 * 1024 * 1024`) captured before the single bounded `S.refresh(..., max_changed_retries = 2)`; use coarser scanner `since` (month boundary with margin) with snapshot window filtering; allocate `path_identity` `File_Info` from scratch (`worker.odin:351`); support worker-side `recheck_config` hook (`recheck_fn`/`recheck_ctx` callback injected by `gauge_app/app` to keep `gauge_app` independent of `onboarding` — verify `deps.py` stays clean!).
- **Wave 4 Drift #2 & Strengthened Proofs**: Update `odin/gauge_app/proofs/Verified.lean`, `PackedIdentity.lean` (and wire `PackedIdentity.lean` into `odin/gauge_app/check.py`), `Prefs.lean` (10-byte codec round-trip), and `Usage.lean` (drop 4 unused hypotheses in `icon_rejection_exact`, state over Odin's eligible mask).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/gauge_app/app/*.odin` (owned by Wave 5 `plan-gauge-app-host`) or `odin/gauge_app/onboarding/*.odin` (owned by Wave 2 `plan-onboarding`).
- Do NOT run `odin/gauge_app/check.py` stages that compile `odin/gauge_app/app` during Wave 3 if `app/main.odin` has not yet been updated to the new 2-slot API (OR keep thin compatibility wrappers/overloads if desired, and run full `mise run verify:gauge-app` in Wave 5 `plan-gauge-app-host`). Scope Wave 3 verification strictly to `odin/gauge_app`, its headless tests, replay driver, and Lean/Quint proofs!
- Keep `odin/gauge_app` 100% headless (zero Gekko, resident_app, dashboard_scene, tray_host, or onboarding imports!).

## 3. Exact File-Level Changes & Contracts

1. **2-Slot 4-Owner Heap `Projection` & Pointer-Pass Contract (`odin/gauge_app/types.odin`, `state.odin`, `worker.odin`)**:
   - Define `IDENTITY_GROUP_LIMIT :: 1024`, `IDENTITY_POOL_BYTES :: IDENTITY_GROUP_LIMIT * (IDENTITY_MACHINE_BYTES + IDENTITY_AGENT_BYTES + IDENTITY_MODEL_BYTES)` (`548_864`).
   - Define `Slot_Owner :: enum u8 { Free, Worker_Writing, Pending_Completion, Retained }` and `SLOT_NONE :: i8(-1)`.
   - `Worker` owns heap-allocated `slots: ^[2]Projection` (allocated in `init_worker`, freed in `destroy_worker` AFTER thread join and `Pending_Completion` drain) plus per-slot owner tracking.
   - `Result` carries lightweight fields only (NO embedded `Projection` value!):
     ```odin
     Result :: struct {
         id, epoch:             u64,
         outcome:               Outcome,
         diagnostic:            Diagnostic,
         projection_slot:       i8,          // lent slot (0 or 1) on EVERY posted worker completion (.Ok, .Err, .Canceled); SLOT_NONE only if unslotted
         projection:            ^Projection, // non-nil (&Worker.slots[projection_slot]) ONLY when outcome == .Ok, else nil
         codex_quota_committed: bool,        // true iff S.refresh committed a snapshot (present OR empty)
         codex_quota:           Codex_Quota,
         codex_binding_key:     u64,
     }
     ```
   - `State` holds `retained_slot: i8` (`SLOT_NONE` initially) and `last_projection: ^Projection` (pointer into the `Retained` slot, NEVER by value!).
   - Provide `step_ptr :: proc(s: ^State, ev: ^Event) -> Effects` (with `eff.release_slot: i8` initialized to `SLOT_NONE`) and `worker_release_slot(w: ^Worker, slot: i8)`:
     - Mismatched or duplicate `.Complete` events (`!(s.busy && r.id == s.issued_job && r.epoch == s.running_epoch && s.last_consumed < r.id)`) stay completely inert (`eff.retire_result = false`, `eff.release_slot = SLOT_NONE`).
     - For every matched `.Complete` (`eff.retire_result = true`):
       - On accepted `.Ok` (`!s.stopping && is_current_live && r.outcome == .Ok && s.accepted_data_job < r.id && r.projection != nil`): capture `old_retained := s.retained_slot`, promote `s.retained_slot = r.projection_slot`, `s.last_projection = r.projection`, `s.has_projection = true`, and set `eff.release_slot = old_retained` (`SLOT_NONE` if no prior retained slot).
       - On every rejected/discarded outcome (`s.stopping`, `was_canceled`, stale `r.epoch != s.settings_epoch`, `r.outcome == .Err`, `r.outcome == .Canceled`, or non-advancing job id): leave `s.retained_slot`, `s.last_projection`, and `s.has_projection` untouched (preserving the prior `Retained` projection), and set `eff.release_slot = r.projection_slot` (releasing the consumed `Pending_Completion` slot).
     - The coordinator calls `worker_release_slot(&w, eff.release_slot)` strictly BEFORE any queued redispatch (`eff.dispatch`) calls `dispatch(w, job)`. Keep `dispatch(w: ^Worker, job: Job) -> bool` lending the `Free` slot as `Worker_Writing` (never touching `Retained`), and `take_completion(w: ^Worker) -> (Result, bool)` returning the `Pending_Completion` metadata (including `projection_slot` for every outcome) in O(1) under `w.mutex` with zero `Projection` copy!
   - Provide `refresh_into :: proc(w: ^Worker, job: Job, stop: S.Stop, scratch: mem.Allocator, out: ^Result, proj_out: ^Projection)` used by `worker_loop` so stack usage stays tiny (<16 KiB) on the 512 KiB macOS pthread stack!
   - Optional worker-side pre-scan recheck hook on `Worker`: `recheck: proc(ctx: rawptr, enabled_mask: u32, scratch: mem.Allocator) -> bool`, `recheck_ctx: rawptr`, invoked on the worker thread before `S.refresh` (keeps `gauge_app` headless & free of `onboarding` imports while moving `recheck_config` off the UI thread!).
2. **Overflow folding & Quality gate (`odin/gauge_app/worker.odin`)**:
   - After `S.refresh` succeeds: immediately set `out.codex_quota_committed = true`, `out.codex_binding_key = bk`, `out.codex_quota = S.codex_quota(&w.scanner)` BEFORE `snap.begin`/`snap.finish` or quality checks!
   - Quality gate: reject on `!has_totals` (code 1), `token_quality != .Exact` (code 2), `unpriced > 0` (code 3), `!active.has_cost && active.events > 0` (code 4). Allow `cost_quality == .Partial` when `unpriced == 0 && token_quality == .Exact` (fallback estimation) and propagate `c.estimated = true`.
   - When in-window daily rows exceed `MAX_CELLS = 1024`: execute deterministic ranked keyed folding (§2.4): 1 reserved slot per distinct `(day, machine, agent)` key (`|K| <= 90 <= 1024`, fail closed error 2 if `|K| > 1024`), `free_slots = 1024 - |K|`, rank non-`"other"` models by `(cost desc, total_tokens desc, model asc)`, retain top `k_keep`, coalesce remaining non-`"other"` + any literal `"other"` into single `(day, machine, agent, "other")` row conserving all 5 token lanes (`input`, `output`, `creation`, `read`, `total_tokens`), exact `Decimal` cost, and `estimated` flag, then emit in canonical sorted order into `group_index`. Verify `check_conservation` and `check_today_active` pass!
   - Check `shutdown_flag` BEFORE starting any queued job in `worker_loop` (`worker.odin:130-139`); add `dev != 0` guard to duplicate inode check (`worker.odin:361-365`); allocate `path_identity` `File_Info` from `scratch`; use coarser scanner `since` (month start with 7-day guard margin) + `Request{sections = {.Daily}}`.
   - **Single bounded refresh, independent owned bounded pre-refresh input comparison & separated rollback/reuse cutoffs (`DESIGN-CUTOFF-002`–`005`, `review-data` P3, zero `odin/usage_sources` scope amendment)**:
     - Keep two distinct cutoffs on `Worker` (per binding):
       1. **Rollback cutoff (`w.last_cutoff_secs`, `w.last_cutoff_nanos`, `w.has_cutoff`)**: checked BEFORE `S.refresh` (`worker.odin:290–292`); if `w.has_cutoff && now < w.last_cutoff`, immediately return `Stage.Clock` code `1` BEFORE scanning (leaving `scanner.generation` unchanged and `out.codex_quota_committed == false`). Advance `w.last_cutoff = now` IMMEDIATELY after `snap.finish` succeeds (`worker.odin:467–470`, BEFORE quality or projection validation) AND on successful fast-path reuse.
       2. **Cached projection reuse state (`w.has_last_ok`, `w.last_ok_scan_gen`, `w.last_ok_cutoff_secs`, `w.last_ok_cutoff_nanos`)**: advance ONLY after successful spend quality/projection validation OR successful fast-path reuse. If `snap.finish` succeeds at `12:04` (advancing `scanner.generation` and `w.last_cutoff := 12:04`) and quality/projection validation then fails (`Stage.Quality`), `w.last_ok_scan_gen` and `w.last_ok_cutoff` stay at the prior successful projection so `pre_gen != w.last_ok_scan_gen` blocks stale reuse on the next forward poll.
     - Before calling `S.refresh`, compute `fast_path_candidate`: true iff `w.has_last_ok`, `pre_view, pre_err := S.view(&w.scanner)` succeeds with `pre_view.generation == w.last_ok_scan_gen`, selection/binding/coverage/UTC day/query/settings/`history_days`/rate revision & book are unchanged, `now >= w.last_ok_cutoff`, AND `∀ ev ∈ pre_view.events, ev.timestamp < w.last_ok_cutoff`.
     - When `fast_path_candidate == true`, capture an owned, bounded copy of `pre_view`'s snapshot-relevant inputs into the job's temporary `scratch` arena (freed on job exit, capped at `REUSE_COMPARE_MAX_BYTES :: 16 * 1024 * 1024`): (a) every `S.Event` field (`source`, `timestamp`, `session_id`, `request_id`, `message_id`, `model`, `directory`, `has_directory`, `effort`, `has_effort`, and all 6 token counters) and (b) every `FileReport` field consumed by `usage_snapshot/build.odin:1303–1311,1419–1426,1492–1523` and `worker.odin:407–411` (`len(path)`, `source`, all 8 `S.Counts` fields, and `tail_state`). If the copy exceeds `REUSE_COMPARE_MAX_BYTES` or scratch allocation fails, set `pre_snap_captured = false` (fail-closed to full `snap.finish`, never returning an error).
     - ALWAYS invoke ONE single bounded `S.refresh(&w.scanner, locs[:], cov, stop, max_changed_retries = 2)` (preserving H4 §2.3's private `retry_cache` across the very first warm or cold `.Changed` so completed file A is revalidated with zero payload reads on retry). Always populate `out.codex_quota_committed = true`, `out.codex_binding_key = bk`, `out.codex_quota = S.codex_quota(&w.scanner)` unconditionally after any committed `S.refresh`.
     - After `S.refresh` commits (yielding `sv`), skip `snap.finish` ONLY when ALL hold (independently of `FileReport.step == .Reuse`): (1) `fast_path_candidate && pre_snap_captured`, (2) `len(sv.events) == len(pre_events)` and every event matches field-for-field, (3) `len(sv.reports) == len(pre_reports)` and every report summary (`len(path)`, `source`, `counts`, `tail_state`) matches identically, and (4) `∀ ev ∈ sv.events, ev.timestamp < w.last_ok_cutoff`. On fast-path reuse, copy/update the cached projection into `proj_out` with `(now_secs, now_nanos)` and fresh `codex_quota`, and advance BOTH `w.last_cutoff = now` and `w.last_ok_scan_gen = sv.generation` / `w.last_ok_cutoff = now`. Otherwise run full `snap.begin` + `snap.finish` at `(now_secs, now_nanos)`, immediately advance `w.last_cutoff = now` after `snap.finish` succeeds, and advance `w.last_ok_scan_gen = sv.generation` / `w.last_ok_cutoff = now` ONLY after quality + projection validation also succeeds.
3. **Masks, Settings, Prefs & Panel (`types.odin`, `settings.odin`, `prefs.odin`, `panel.odin`)**:
   - `normalize_pie_mask` & `normalize_ratio_mask`: mask with `u32(0x3fff) &~ CHART_LEGACY_MASK` (`types.odin:108-116`).
   - `patch_changes_query`: compare `(cur.enabled_mask & configured) != (next.enabled_mask & configured)` (`settings.odin:76-84`).
   - `prefs.odin`: Keep `PREFS_LEN :: 10` and `PREFS_VERSION :: 1` strictly unchanged (100% compatible with `odin/gauge_app/app/prefs.odin:16-36` `read_record` and `verify:settings-persistence`). Add pure helper:
     ```odin
     enable_newly_configured :: proc(saved: Settings, old_configured, new_configured: u32) -> Settings
     ```
     computing `added := (new_configured &~ old_configured) & SRC_ALL_BITS` and, when `added != 0`, setting `next.enabled_mask = (saved.enabled_mask | added) & SRC_ALL_BITS` while keeping previously disabled configured kinds off and preserving all other fields. (Wave 5 `plan-gauge-app-host` invokes this in `odin/gauge_app/app/sources.odin` on `.Ready` Change Sources commit.)
   - `panel.odin`: add `panel_refresh_live_only` (or guard `panel_open`) so reopening Settings while already active refreshes live login status without zeroing unapplied edits.
4. **Wave 4 Lean Proofs & `check.py` (`proofs/Verified.lean`, `proofs/PackedIdentity.lean`, `Prefs.lean`, `Usage.lean`, `check.py`)**:
   - `PackedIdentity.lean`: update `256` -> `1024` and `137216` -> `548864` (`#guard 1024 * (256 + 24 + 256) == 548864`); wire `.raven/raven lean prove odin/gauge_app/proofs/PackedIdentity.lean` into `odin/gauge_app/check.py`.
   - `proofs/Verified.lean`:
     - Update 12-bit `0xFFF` to 14-bit `0x3fff` and add differential cases for bits 12, 13, and >13 in `check.py`.
     - Replace `foldCells_card_le_90` with `(day, machine, agent, model)` key, `IDENTITY_GROUP_LIMIT = 1024`, deterministic ranked keyed overflow folding, literal `"other"` coalescing, span decoding, ordering, and 5-lane + exact cost conservation per `(day, machine, agent)` (Ranked #4).
     - Align `applySettingsPatch` with `settings.odin` (all fields, `enabled & configured` non-empty subset, validating patch fields only).
     - Preserve the exact trailing `end GaugeApp` line required by `odin/gauge_app/check.py:324-325` (`lean_source()`).
   - `Prefs.lean` (Ranked #9): model actual 10-byte `settings-v1` codec `encode`/`decode`, prove `decode (encode s) = some s`, invalid byte rejection, field range validation, AND `enable_newly_configured` bitmask conservation (newly added bits enabled, previously disabled configured bits remain off, previously enabled bits remain on, non-empty valid mask preserved).
   - `Usage.lean`: remove 4 unused hypotheses from `icon_rejection_exact` and state over Odin's eligible mask.
   - Zero `sorry`, zero `admit`, zero custom axioms.

## 4. Existing Patterns to Imitate

- `odin/gauge_app/worker.odin:check_conservation` & `check_today_active` for 5-lane + exact Decimal conservation checks.
- `odin/gauge_app/worker_test.odin:full_key_capacity_and_interning` for `group_index` fail-closed boundary tests.
- `odin/gauge_app/prefs_test.odin` for codec round-trip and malformed-byte rejection tests.

## 5. Key Pitfalls & Invariants

- **Slot safety on queued redispatch & shutdown**: Every posted worker completion MUST carry the lent `projection_slot` (`0`/`1`), including `.Err` and `.Canceled`, while keeping projection validity separate (`projection != nil` iff `.Ok`). In `state.odin`, `Complete` leaves mismatched/duplicate completions inert (`eff.release_slot = SLOT_NONE`) and on matched completions sets `eff.release_slot` to the old `Retained` slot (on accepted `.Ok`) or `r.projection_slot` (on cancel/stale/`.Err`/stopping); `worker_release_slot` releases that exact slot strictly BEFORE queued redispatch whenever queued work is still permitted (`!s.stopping`), while `.Quit` clears `s.pending` and completions consumed while `s.stopping` release their lent slot without dispatching.
- **Independent snapshot-input equivalence & separated rollback/reuse cutoffs (`DESIGN-CUTOFF-002`–`005`)**: Do NOT trust `FileReport.step == .Reuse` alone to prove unchanged published input (`usage_sources/scanner.odin:946,1174–1187,1310` emits `.Reuse` for BOTH published `s.current` AND private `s.retry` candidates), and do NOT split `S.refresh` into a 0-retry probe (which would discard A's completed candidate on the first warm `.Changed`, violating H4 §2.3). Always run ONE single bounded `S.refresh(..., max_changed_retries = 2)` and compare post-refresh `sv.events` and report summaries (`len(path)`, `source`, all 8 `S.Counts` fields, `tail_state`) against the owned, bounded job-scratch copy captured from `S.view` at `pre_gen == w.last_ok_scan_gen` (fail-closed to full `snap.finish` if `REUSE_COMPARE_MAX_BYTES` is exceeded or OOM). Keep `w.last_cutoff` (pre-scan rollback cutoff, advanced immediately after `snap.finish` before quality checks and on fast-path reuse) strictly separate from `w.last_ok_scan_gen` / `w.last_ok_cutoff` (advanced only after quality + projection success or fast-path reuse).
- **Coarser `since` vs event cap**: Verify coarser month-boundary `since` never pushes scanner above 65,536 events when the 30-day window itself has fewer events (fall back to exact `sel_start` if coarser `since` returns `.LimitExceeded`!).
- **Exact 10-byte `settings-v1` wire format**: NEVER alter `PREFS_LEN :: 10` or `PREFS_VERSION :: 1`; `odin/gauge_app/app/prefs.odin:16-36` and `verify:settings-persistence` assert exact 10-byte v1 records and reject version 2 as `.Invalid`.
- **`odin/gauge_app/check.py:627` mutant anchor**: Preserve the exact single occurrence of `is_current_live := !was_canceled && r.epoch == s.settings_epoch` in `odin/gauge_app/state.odin` (along with `g6_vector_edit_epoch_fencing` assertion text and `trace.t12` mutant detection in `replay`) so `check.py` mutant controls pass without modification.
- **`odin/gauge_app/check.py:324-325` `Verified.lean` tail**: Keep `end GaugeApp` as the final non-whitespace line of `odin/gauge_app/proofs/Verified.lean` because `check.py:lean_source()` strips trailing `end GaugeApp` to append differential `main`.

## 6. Test Cases to Add

- 5,000 events through `worker_loop` / `refresh_into` -> succeeds (no 4 MiB arena failure!).
- Estimated-only model (`family_fallback`) -> succeeds with `c.estimated == true` and totals visible; unpriced non-zero model -> returns Quality code 3.
- 1,024 rows and 1,025 rows across multiple `(day, machine, agent)` keys including a folding bucket with literal `"other"` and competing models -> retains highest-cost model, coalesces literal `"other"` without duplicates, `cell_count <= 1024`, passes `check_conservation` (all 5 lanes + exact cost) and `check_today_active`.
- 2-slot live lifecycle & queued redispatch (`state_test.odin` / `worker_test.odin`): retain A in slot `0`, start B in slot `1`, and queue C; exercise live `.Canceled`, `.Err`, stale epoch, and accepted `.Ok` — asserting exact `eff.release_slot` (slot `1` released strictly BEFORE dispatching C on `.Canceled`, `.Err`, and stale epoch; old slot `0` released on accepted `.Ok`), asserting slot `0`'s retained `Projection` stays intact and readable across every rejection, asserting C dispatches into the freed slot (`eff.dispatch == true`), and asserting mismatched/duplicate completions stay inert (`eff.release_slot == SLOT_NONE`, slot ownership unchanged).
- 2-slot shutdown (`Quit` / `stopping`) retirement without redispatch (`state_test.odin`): retain A in slot `0`, start B in slot `1`, queue C, issue `.Quit` (asserting queued work C is cleared), then consume matched completion B (`.Ok`, `.Err`, or `.Canceled`) — asserting `eff.release_slot == 1` (slot `1` released exactly once), slot `0`'s retained `Projection` (`A`) remains intact and readable, and `eff.dispatch == false` (no job started during shutdown).
- Fixed-clock cutoff-aware reuse, single-call H4 retry & rollback regressions exercising the real `usage_sources.Scanner` (`worker_test.odin`):
  1. **Positive fast path across generation `N -> N+1`**: stable unchanged log whose rows all strictly precede `12:00:00 UTC` (e.g., `11:59:00 UTC`). First refresh at `12:00:00 UTC` commits scanner generation `1` and runs `snap.finish`; second same-day refresh at `12:02:00 UTC` with identical unchanged file, binding, coverage, query, history, and rates advances scanner generation `1 -> 2` with matching owned pre-refresh input snapshot, skips `snap.finish`, advances `w.last_cutoff` and `w.last_ok_scan_gen` to `2`, and matches fresh full-finish totals identically.
  2. **Cutoff-boundary row forces `snap.finish`**: stable unchanged log containing a priced row at `12:00:00 UTC` (exact first cutoff) and/or `12:01:00 UTC`. Refresh at `12:00:00 UTC` excludes the row (exclusive cutoff). Same-day refresh at `12:02:00 UTC` with unchanged file, binding, coverage, query, history, and rates MUST run `snap.finish` and include the row in both selected and active totals, matching fresh full `finish` identically.
  3. **One-`.Changed` retry with changed A & all-`.Reuse` reports (`DESIGN-CUTOFF-003`/`004`)**: at `12:00:00 UTC` commit gen `1` from priced logs A (`100` tokens @ `11:59`) and B (`50` tokens @ `11:59`) -> `150` tokens. Rewrite A's `11:59` row to `250` tokens. At `12:02:00 UTC` run ONE single bounded refresh (`max_changed_retries = 2`): let A finish staging, transiently move B's parent directory before B's path recheck (triggering one `.Changed`), and restore it before retry path resolution -> assert `rep[A].step == .Reuse && rep[A].payload_bytes_read == 0` (H4 private cache revalidated with zero payload rereads!), `rep[B].step == .Reuse`, worker recomputes full `snap.finish` (does NOT skip!), matches fresh full-finish totals at `300`, and on the subsequent unchanged `12:04:00 UTC` poll takes the fast path (`payload_bytes_read == 0`, skips `snap.finish`) while preserving `300`.
  4. **Rollback after `Stage.Quality` failure (`DESIGN-CUTOFF-005`)**: on the same binding, publish spend at `12:00:00 UTC` (gen `1`). At `12:04:00 UTC` scan a valid unpriced billable row so `snap.finish` commits (gen `2`, `codex_quota_committed == true`, `w.last_cutoff := 12:04`) while spend returns `Stage.Quality` (`w.last_ok_scan_gen` stays `1`, `w.last_ok_cutoff` stays `12:00`). Poll at `12:02:00 UTC` -> assert `Stage.Clock` code `1` BEFORE `S.refresh`, `scanner.generation` unchanged at `2`, and `codex_quota_committed == false`. Then poll at `12:05:00 UTC` -> assert `pre_gen (2) != w.last_ok_scan_gen (1)` blocks stale gen-`1` reuse and runs full `snap.finish`.
  5. **Bounded-capture cap fallback**: verify that when `REUSE_COMPARE_MAX_BYTES` is exceeded, `pre_snap_captured = false` fails closed to full `snap.finish` cleanly with zero error and fresh-finish parity.
- `codex_quota_committed`: valid Codex log + unpriced billable row -> `outcome == .Err`, `codex_quota_committed == true`, present `codex_quota`; same-path rotation to quota-free file -> `codex_quota_committed == true`, empty `codex_quota`; failed scan -> `codex_quota_committed == false`.
- Upper bits `1<<14` in `normalize_pie_mask`/`normalize_ratio_mask` -> stripped cleanly; `patch_changes_query` with unconfigured source bit -> returns `false`; `worker_loop` shutdown with `has_req == true` -> exits without starting job; `dev == 0, ino == 0` -> does not falsely trigger duplicate-inode error 12.
- `enable_newly_configured` (`prefs_test.odin`): `(saved={Claude}, old={Claude,Codex}, new={Claude,Codex,Agy}) -> {Claude,Agy}` (Codex stays disabled, Agy auto-enabled); `(saved={Claude}, old={Claude}, new={Claude,Codex}) -> {Claude,Codex}`; `(saved={Claude}, old={Claude,Codex}, new={Claude}) -> {Claude}` (no change); 10-byte `encode_prefs`/`decode_prefs` round-trip unchanged.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root (covering all headless `odin/gauge_app` builds, replay drivers, Lean/Quint/TLC checks, and `check.py` invariants):
1. `odin check odin/gauge_app -no-entry-point -vet -vet-shadowing -vet-cast` -> exit `0`, zero warnings.
2. `odin test odin/gauge_app -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/ga-none` and `odin test odin/gauge_app -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/ga-speed` -> exit `0`, zero leaks/bad frees.
3. `odin build odin/gauge_app/replay -vet -out:.raven/ga-replay && .raven/ga-replay --table` -> exit `0`, outputs full differential table (traces, 14-bit pie/ratio, budget).
4. `odin build odin/gauge_app/quota_replay -vet -out:.raven/ga-quota-replay` -> exit `0`.
5. `.raven/raven lean prove odin/gauge_app/proofs/Verified.lean`, `.raven/raven lean prove odin/gauge_app/proofs/PackedIdentity.lean`, `.raven/raven lean prove odin/gauge_app/Prefs.lean`, `.raven/raven lean prove odin/gauge_app/Usage.lean` -> all exit `0`, zero `sorry`/custom axioms.
6. `.raven/raven quint check odin/gauge_app/model.qnt`, `.raven/raven quint check odin/gauge_app/prefs.qnt`, `.raven/raven quint check odin/gauge_app/usage.qnt`, `quint test odin/gauge_app/model.qnt --backend rust --match '_run$'`, `quint test odin/gauge_app/prefs.qnt --backend rust --match 'Test$'`, and `python3 -B odin/gauge_app/test_tlc.py` -> all exit `0`.
7. `python3 -B -m py_compile odin/gauge_app/check.py`, `python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/gauge_app --forbid odin/resident_app --forbid odin/dashboard_scene --forbid odin/dashboard_paint --forbid odin/tray_model --forbid vendor/gekko --forbid odin/gauge_app/replay --forbid odin/gauge_app/app --forbid odin/gauge_app/onboarding`, `test "$(grep -c 'is_current_live := !was_canceled && r.epoch == s.settings_epoch' odin/gauge_app/state.odin)" = 1`, and `test "$(tail -n 1 odin/gauge_app/proofs/Verified.lean)" = "end GaugeApp"` -> all exit `0`.
(Full `mise run verify:gauge-app` including `odin/gauge_app/app` builds/tests runs in Wave 5 `plan-gauge-app-host`.)

## 8. Completion Criteria & Progress Tracking

- All 7 verification steps exit `0`; `git diff` touches only `writePaths`; logs recorded in worker progress notes.

## Amendment 2026-12-22 (blocked-wave-scope-or-contract, round 1)

Resolves progress-gate blocker (`implementation-materially-unverified`) for `plan-gauge-app-core`:
1. **Verification scope & `verificationGaps` rule**: Full `odin/gauge_app/check.py` (whose app stages compile downstream `odin/gauge_app/app`) is explicitly owned by Wave 3 `plan-gauge-app-host` (see §2 and §7) and MUST NOT be listed as a `verificationGap` of `plan-gauge-app-core`. Once all 19 plan-scoped commands in §7 exit `0` (including both `odin test odin/gauge_app` runs with `testsRun > 0`, `failureCount == 0`, and zero memory leaks), report `authorSelfCheck.verificationGaps: []` (record downstream Wave 2/3 integration notes under `residualRisks` only).
2. **Downstream `MAX_SESSIONS` alignment**: Wave 2 `plan-resident-app` has been amended in this same round to raise `ra.MAX_SESSIONS` to `1024` (matching `gauge.MAX_CELLS = 1024`) and update `odin/resident_app/api_test/public_test.odin`.

## 9. Progress Log (Step 6 implementation)

Evidence: `tmp/odin-audit-resolution-20261222/plan-gauge-app-core/` (`final.tsv` lists every command, exit status and log name; `diff.sha256` is `git diff -- odin/gauge_app | shasum -a 256` of the verified tree).

- Done: H1 growing `mem.Dynamic_Arena` scratch (`Worker.scratch_arena`); H2 quality gate (code 2 = token quality only, estimated pricing allowed); H4 single bounded `S.refresh(..., 2)`; B5 `IDENTITY_GROUP_LIMIT = 1024` + ranked keyed overflow folding (`build_cells`); 2-slot 4-owner heap Projection machine (`Slot_Owner`, `dispatch` lends, `take_completion` O(1), `worker_retain_slot` / `worker_release_slot` / `worker_settle`, `State.retained_slot`, `Effects.retain_slot/release_slot`, `step_ptr`); committed Codex quota handoff (`Result.codex_quota_committed/codex_quota/codex_binding_key`); DESIGN-CUTOFF-002..005 (separate `last_cutoff_*` vs `last_ok_*`, bounded pre-refresh capture `REUSE_COMPARE_MAX_BYTES`, fail-closed); masks (`0x3fff`), `identity_duplicate` dev guard, shutdown before queued job, `patch_changes_query` configured masking, `enable_newly_configured`, `panel_open_or_refresh`, `Section_Mask{.Daily}`, coarser month-start `since` with exact fallback, `Worker.recheck` hook.
- Proofs/models: Verified.lean (14-bit eligible mask, ranked overflow folding, Odin-aligned `applyPatchOdin`), PackedIdentity.lean (1024 / 548864, wired into check.py), Prefs.lean (10-byte codec round-trip, `enableNew_conserves`), Usage.lean (4 hypotheses dropped, `odinEligible`), slot machine `gauge_slots` (in `prefs.qnt`: `model.qnt` must stay single-module for quint's default main).
- Tests: 64/64 Odin tests (both -o:none/-o:speed, zero leaks), including fast path, cutoff boundary, cap fallback, Quality-rollback, one-.Changed retry cache, 5000 events, 1025-model folding, literal "other" folding, quota commit/rotation, slot lifecycle, shutdown.
- Differential: replay table vs Python oracle (43 keys) and Lean vs oracle (31 keys) match including bits 12/13/>=14.
- Downstream (not in this plan): `odin/gauge_app/app` (plan-gauge-app-host) and `resident_app` `#assert(gauge.MAX_CELLS == ra.MAX_SESSIONS)` must adopt the 2-slot pointer API / 1024 cells; `check.py` app stages are not run here. Formal review, commit owned by later steps.
- Deviation noted: the plan's "transiently move B's parent directory" was realized with the scanner's mutator technique (grow B mid-scan via the `S.Stop` callback) to force exactly one `.Changed`; parity is asserted against a fresh full finish.
