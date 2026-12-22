# Implementation Plan: `plan-gauge-app-core`

- **planId**: `plan-gauge-app-core`
- **planPath**: `impl-plans/active/plan-gauge-app-core.md`
- **dependsOn**: `["plan-usage-sources", "plan-usage-snapshot", "plan-onboarding"]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§2.1–§2.5, §3.5, §4, §5.1 item 2, §5.2)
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
- **H4**: Pass `max_changed_retries = 2` into `usage_sources.refresh` from `worker.odin:388` (relying on `usage_sources`'s attempt-private `retry_cache` + default-false `append_only_eligible`).
- **B5**: Raise `IDENTITY_GROUP_LIMIT` / `MAX_CELLS` from `256` to `1024` (`IDENTITY_POOL_BYTES = 1024 * 536 = 548_864`), keep `group_index` fail-closed at `1024`, and implement deterministic ranked keyed overflow folding (`cost desc, total_tokens desc, model asc`) per `(day, machine, agent)` with literal `"other"` coalescing across all five token lanes (`input`, `output`, `creation`, `read`, `total_tokens`) + checked `Decimal` cost + `estimated` propagation.
- **B-01 / P-04 / P-11**: Implement the 2-slot 4-owner heap `Projection` ownership machine (`Free`, `WorkerWriting`, `PendingCompletion`, `Retained`) owned by `Worker`, eliminating >326 KiB pthread stack frames and ~640 KiB main-thread copies on `gauge.step()`.
- **QUOTA-INDEPENDENT-PUBLICATION (committed Codex log quota handoff)**: Add `codex_quota_committed: bool`, `codex_quota: Codex_Quota`, and `codex_binding_key: u64` onto `Result`, populated immediately after `S.refresh` succeeds (BEFORE snapshot/quality validation) so live completions carry valid present OR empty committed Codex quota even on spend `.Err`.
- **Wave 2 core fixes**: B-11 upper-bit masking (`0x3fff &~ CHART_LEGACY_MASK`) in `normalize_pie_mask`/`normalize_ratio_mask`; B-13 `dev != 0` guard in `worker.odin:361-365`; B-16 check `shutdown_flag` before starting queued job in `worker_loop` (`worker.odin:130-139`); B-17 mask `enabled_mask & configured` in `patch_changes_query` (`settings.odin:76-84`); `prefs.odin`: preserve the exact 10-byte `settings-v1` wire format (`PREFS_LEN :: 10`, `PREFS_VERSION :: 1`) and add pure `enable_newly_configured(saved: Settings, old_configured, new_configured: u32) -> Settings` enabling newly added source kinds while preserving previously disabled configured kinds; `panel.odin:45` add helper/flag so reopening an already-active Settings panel preserves unapplied draft edits.
- **Wave 3 core perf**: Pass `Section_Mask{.Daily}` to `usage_snapshot.begin`; skip `snap.finish` on a committed all-`.Reuse` refresh ONLY when a prior refresh succeeded, `pre_gen == w.last_ok_scan_gen` (comparing the scanner generation immediately BEFORE `S.refresh` against the generation recorded for the cached successful projection, while allowing `sv.generation` to advance `N -> N+1` on `.Reuse` commit), selection/binding/coverage/UTC day/query/settings/`history_days`/rate revision & book are unchanged, `now >= prior_cutoff`, AND no event in `sv.events` lies at or after `prior_cutoff` (`∀ ev ∈ sv.events, ev.timestamp < prior_cutoff`), otherwise run normal `snap.finish`; record `w.last_ok_scan_gen = sv.generation` only after successful reuse or recomputation (never after a failed snapshot/quality validation); use coarser scanner `since` (month boundary with margin) with snapshot window filtering; allocate `path_identity` `File_Info` from scratch (`worker.odin:351`); support worker-side `recheck_config` hook (`recheck_fn`/`recheck_ctx` callback injected by `gauge_app/app` to keep `gauge_app` independent of `onboarding` — verify `deps.py` stays clean!).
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
   - **Cutoff-aware snapshot reuse (`review-data` P3)**: Treat `scanner.generation` as a publication counter (it increments on every committed refresh including all-`.Reuse`, per `odin/usage_sources/scanner.odin:1288` and `odin/usage_sources/design.md:53`). Immediately BEFORE calling `S.refresh`, read the current scanner generation `pre_gen` (if a committed view exists). After `S.refresh` commits (yielding `sv` with `post_gen = sv.generation`), reuse the cached successful projection and skip `snap.finish` ONLY when ALL hold: (a) a prior refresh succeeded (`w.has_last_ok`) with recorded `w.last_ok_scan_gen`, selection/binding/coverage, UTC day, query/settings, `history_days`, rate revision/book, and prior successful observation cutoff `(last_cutoff_secs, last_cutoff_nanos)`; (b) `pre_gen == w.last_ok_scan_gen` AND every file in the newly committed `sv.reports` reported `.Reuse` for the same selection, binding, and coverage (allowing `post_gen` to advance `N -> N+1`); (c) UTC day, query/settings, `history_days`, and rate revision/book are unchanged and `now >= prior_cutoff` (preserving the clock-rollback fence); and (d) NO event in `sv.events` lies at or after the prior successful cutoff (`∀ ev ∈ sv.events, ev.timestamp < prior_cutoff`). Record `w.last_ok_scan_gen = post_gen` (and updated cutoff) ONLY after a successful reuse OR a successful recomputation (`snap.finish` + quality + projection validation); if `S.refresh` commits (advancing generation) and subsequent snapshot/quality/projection validation fails, do NOT associate the older cached projection with `post_gen` so the next poll sees `pre_gen != w.last_ok_scan_gen` and forces full `snap.finish`. Whenever any guard condition is false, run normal `snap.begin` + `snap.finish` at the new observation cutoff (`now_secs`, `now_nanos`).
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
- **Cutoff-aware reuse equivalence & scanner generation**: `usage_sources.Scanner` increments `generation` on every committed refresh including `.Reuse`, so compare the pre-refresh generation (`pre_gen`) against `w.last_ok_scan_gen` alongside committed all-`.Reuse` reports (never compare `post_gen == w.last_ok_scan_gen`, which would disable the fast path), and never advance `w.last_ok_scan_gen` on a scanner commit whose snapshot/quality validation fails. Because `snap.finish` enforces the exclusive cutoff `ev.timestamp < observed_through` and clips selected/active intervals to `req.now`, never skip `snap.finish` when any event in `sv.events` lies at or after the prior successful cutoff.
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
- Fixed-clock cutoff-aware reuse regression exercising the real `usage_sources.Scanner` (`worker_test.odin`):
  1. **Positive fast path across generation `N -> N+1`**: stable unchanged log whose rows all strictly precede `12:00:00 UTC` (e.g., `11:59:00 UTC`). First refresh at `12:00:00 UTC` commits scanner generation `1` and runs `snap.finish`; second same-day refresh at `12:02:00 UTC` with identical unchanged file, binding, coverage, query, history, and rates advances scanner generation `1 -> 2` with all `.Reuse` reports, skips `snap.finish`, advances `last_ok_scan_gen` to `2`, and matches fresh full-finish totals identically.
  2. **Cutoff-boundary row forces `snap.finish`**: stable unchanged log containing a priced row at `12:00:00 UTC` (exact first cutoff) and/or `12:01:00 UTC`. Refresh at `12:00:00 UTC` excludes the row (exclusive cutoff). Same-day refresh at `12:02:00 UTC` with unchanged file, binding, coverage, query, history, and rates MUST run `snap.finish` and include the row in both selected and active totals, matching fresh full `finish` identically.
  3. **Intervening scanner commit + failed projection validation blocks stale reuse**: after a successful poll at generation `N`, commit a scanner refresh at generation `N+1` whose snapshot/quality validation fails (e.g., unpriced row -> `.Err`) so `last_ok_scan_gen` stays `N`; the subsequent unchanged poll sees `pre_gen (N+1) != last_ok_scan_gen (N)` and MUST NOT reuse the older generation-`N` projection.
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
