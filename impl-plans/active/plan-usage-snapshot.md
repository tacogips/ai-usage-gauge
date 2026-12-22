# Implementation Plan: `plan-usage-snapshot`

- **planId**: `plan-usage-snapshot`
- **planPath**: `impl-plans/active/plan-usage-snapshot.md`
- **dependsOn**: `["plan-usage-windows", "plan-usage-sources"]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§2.1, §2.2, §3.5, §4, §5.1 item 5, §5.2)
- **writePaths**:
  - `odin/usage_snapshot/types.odin`
  - `odin/usage_snapshot/owner.odin`
  - `odin/usage_snapshot/build.odin`
  - `odin/usage_snapshot/pricing.odin`
  - `odin/usage_snapshot/snapshot_test.odin`
  - `odin/usage_snapshot/model.qnt`
  - `odin/usage_snapshot/proofs/Verified.lean`
  - `odin/usage_snapshot/replay/main.odin`
  - `odin/usage_snapshot/check.py`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 1–4 findings in `odin/usage_snapshot`:
- **H1 / B-10**: Enforce `Limits.max_scratch_bytes` in `finish` using a byte-counting scratch allocator adapter returning `.LimitExceeded` on exceedance.
- **H2**: Add current missing models (`claude-opus-5-6`, `claude-sonnet-5-6`, `claude-3-5-sonnet-20241022`) to `pricing.odin`.
- **H3**: Treat all-zero billable-token events (`input == 0 && output == 0 && cache_creation == 0 && cache_read == 0`, including `<synthetic>`) as exact `$0` (`unpriced` not incremented, `estimated` not set) before reserved-name/table lookup.
- **B-22a & B-22b**: Fix `validate_calendar` contiguity skip (`seg.start >= table_end`) in `owner.odin:398-415`; charge `[dynamic]` excess capacity in `Builder` `max_bank_bytes` and stop allocating once `limit_exceeded` triggers (`build.odin:358-389`).
- **Wave 3 performance**: Add optional `Section_Mask` on `Request` (defaulting to all sections so existing callers stay compatible; `gauge_app` requests only `daily` + totals); gate production debug `exact_event_cost` re-sum behind `ODIN_TEST` / debug; eliminate duplicate sorts & `GraphItem` copies (`build.odin:684-840,1715-2268`); zero-alloc ASCII lowercase (stack/fast-path when already lowercase) & compile-time sorted `fallback_data` (`pricing.odin:19-96,430-436`).
- **Wave 4 Drift #5 (M3, M4, L2, L4)**: Reconcile `odin/usage_snapshot/proofs/Verified.lean` and `check.py` with `owner.odin`/`build.odin` (N4 `has_fresh`/`fresh_observed` fence + sequence monotonicity theorem, `.stale` `equal_same_bounds`, `beginOp` live-ticket supersession + `u64` serial exhaustion, `finishOp` stale-ticket rejection leaving replacement intact + lower-revision `.InvalidInput` + equal-revision changed-book `.InvalidRate` + equal-revision matching-book publish, and wiring `check.py` differential directly to proved `beginOp`, `finishOp`, `markAccepts`, `markUpdate`).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/usage_snapshot/windows/*.odin` (owned by `plan-usage-windows`; `check.py` stage 7b verifies parity).
- Do NOT break existing `Section_Mask = {}` zero-value callers: zero value MUST mean "all sections" (or expose `ALL_SECTIONS` default) so every existing test and replay runner continues to receive full snapshots without edits!
- Do NOT change `odin/gauge_app/` or `mise.toml`.

## 3. Exact File-Level Changes & Contracts

1. **Additive `Request` section mask (`odin/usage_snapshot/types.odin`)**:
   - Define `Section_Flag :: enum u8 { Daily, Sessions, Hourly, Six_Hour, Blocks, Budget, Details }` and `Section_Mask :: bit_set[Section_Flag; u16]`.
   - Add `sections: Section_Mask` to `Request`; when `req.sections == {}` (zero-valued default), treat as ALL sections enabled so existing callers are 100% unaffected. When non-empty (e.g., `{.Daily}` from `gauge_app`), build ONLY the requested sections plus mandatory totals.
2. **Scratch byte budget enforcement (`odin/usage_snapshot/build.odin`)**:
   - Wrap `scratch` at `finish` entry with a lightweight byte-counting `mem.Allocator` adapter tracking live bytes against `owner.limits.max_scratch_bytes` (handling `.Alloc`, `.Alloc_Non_Zeroed`, `.Resize`, `.Resize_Non_Zeroed`, `.Free`, `.Free_All`). On exceedance, return `.Out_Of_Memory` which `finish` maps to `.LimitExceeded`.
3. **Pricing & zero-token normalization (`odin/usage_snapshot/pricing.odin`)**:
   - Before checking reserved names (`<synthetic>`) or pricing tables, check if `ev.input == 0 && ev.output == 0 && ev.cache_creation == 0 && ev.cache_read == 0`: if so, return exact `$0` (`unpriced = false`, `estimated = false`).
   - Add current models (`claude-opus-5-6`, `claude-sonnet-5-6`, `claude-3-5-sonnet-20241022`) with exact entries in compile-time sorted order.
   - Keep `fallback_data` pre-sorted at compile time (add `#assert` or test verifying sorted order) so runtime merge-sort on every call is eliminated.
   - Replace per-event heap-allocating `lower_ascii` with a fast check (return input slice directly if already lowercase ASCII; else use a stack `[256]u8` buffer for model names `<= 256` bytes before falling back to scratch).
4. **Calendar & bank budget correctness + Wave 3 build perf (`odin/usage_snapshot/owner.odin`, `build.odin`)**:
   - `owner.odin:398-415` (`validate_calendar`): fix contiguity loop so `seg.start >= table_end` does NOT skip gap detection or advance `cursor` illegally.
   - `build.odin:358-389`: charge `[dynamic]` capacity (`cap(arr) * size_of(T)`) in `max_bank_bytes` accounting, and short-circuit immediately once `limit_exceeded` is set (no further allocations after limit breach).
   - `build.odin:1715-2268`: wrap production debug `exact_event_cost` re-sum cross-checks under `when ODIN_TEST || ODIN_DEBUG`; eliminate duplicate provider/model sorts (`684-840`), double binary searches, redundant 5-hour block re-sorts, and unnecessary `GraphItem` copies; skip building `sessions`, `hourly`, `six_hour`, `blocks`, `budget`, `details` when excluded by `req.sections`.
5. **Wave 4 Lean & Quint alignment (`odin/usage_snapshot/proofs/Verified.lean`, `model.qnt`, `check.py`, `replay/main.odin`)**:
   - `Verified.lean`:
     - Add `hasFresh : Bool`, `freshObserved : Nat`, `equalSameBounds` to mark state; prove sequence monotonicity (`Fresh(5,100) -> Stale(6,50) -> Fresh(7,60)` rejected, `freshObserved` never decreases over arbitrary accepted sequences).
     - Align `beginOp` to supersede any live pending ticket (even for lower `rateRev` or changed `rateBook`) and refuse at `u64::max` serial exhaustion without state mutation.
     - Align `finishOp` to check ticket ID first (stale ticket rejects leaving replacement intact), then reject lower `rateRev` (`.InvalidInput`) AND equal `rateRev` with changed `rateBook` (`.InvalidRate`), both consuming the pending ticket while preserving `(published, marks, lastRateRev, lastRateBook)`, and accept equal `rateRev` with matching `rateBook`.
     - Align `clipInterval` with Odin when `end < start` (`audit-lean` L4).
     - Zero `sorry`, zero `admit`, zero custom axioms.
   - `check.py`: replace shadow `ticketB`/`markB` helpers (`check.py:253-262`) with direct calls to the proved Lean `beginOp`, `finishOp`, `markAccepts`, and `markUpdate` functions in the differential stage (covering live-ticket supersession, stale-ticket finish, lower-rev reject, equal-rev changed-book `.InvalidRate`, equal-rev matching-book publish, and `Fresh -> Stale -> Fresh` N4 fence).
   - `model.qnt`: exercise `regressing = true` and `equal_same = false` dynamically in transitions (not only constant assertions).

## 4. Existing Patterns to Imitate

- `odin/usage_snapshot/owner.odin:622-657` & `build.odin:1459-1474` for exact Odin mark and rate-book rules.
- `odin/usage_snapshot/check.py` differential vector execution and stage-7b vendored drift check.
- `odin/usage_snapshot/snapshot_test.odin` for allocation-failure and boundary tests.

## 5. Key Pitfalls & Invariants

- **Scratch adapter free accounting**: When `.Resize` shrinks/grows or `.Free`/`.Free_All` runs, update live scratch byte count carefully (avoid underflow on zero-old-size resize) and check `max_scratch_bytes` before forwarding to underlying allocator.
- **Zero-token non-`<synthetic>` rows**: Any event with all four billable token counters equal to zero evaluates to `$0` (exact, not unpriced); a `<synthetic>` row with NON-ZERO billable tokens STILL counts as unpriced!
- **Vendor drift audit**: Do not touch `odin/usage_snapshot/windows/` — `plan-usage-windows` already updated it in Wave 1; `verify:usage-snapshot` will verify exact parity.

## 6. Test Cases to Add

- `max_scratch_bytes` set tightly (e.g., 16 KiB) with large event batch -> returns `.LimitExceeded` cleanly without leaking.
- `<synthetic>` row with all-zero tokens -> exact `$0`, `unpriced == 0`, `cost_quality == .Exact`; `<synthetic>` row with `input = 10` -> `unpriced == 1`.
- `claude-opus-5-6`, `claude-sonnet-5-6`, `claude-3-5-sonnet-20241022` -> priced cleanly (not unpriced).
- `validate_calendar` with a gap where `seg.start >= table_end` -> rejected cleanly.
- `Request{sections = {.Daily}}` -> produces identical `daily` and totals as full build while leaving excluded sections empty and reducing allocations.
- Differential & Lean: `Fresh(5,100) -> Stale(6,50) -> Fresh(7,60)` rejected; live ticket superseded by rev 4 -> stale ticket finish preserves rev 4 ticket -> rev 4 finish rejects preserving published state; equal rev 5 with changed book -> `.InvalidRate` preserving published state; equal rev 5 with identical book -> publishes.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/usage_snapshot -vet -vet-shadowing -vet-cast` -> exit `0`, zero warnings.
2. `odin test odin/usage_snapshot -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/snap-none` and `-o:speed` -> exit `0`, zero leaks/bad frees.
3. `mise run verify:usage-snapshot` -> exit `0` (passes Lean proofs, differential invoking proved `beginOp`/`finishOp`/`markAccepts`/`markUpdate`, Quint + TLC gate, vendored drift audit, and mutation controls).

## 8. Completion Criteria & Progress Tracking

- All 3 verification commands exit `0`; `git diff` touches only `writePaths`; full command logs recorded in worker progress notes.
