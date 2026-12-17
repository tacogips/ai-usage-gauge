# Review: `odin/usage_snapshot` (Final Stage Review)

## Verdict

**APPROVED** (`approved: true`)

Approval is scoped strictly to the `odin/usage_snapshot` stage against `docs/migration/README.md`, `odin/usage_snapshot/design.md`, `odin/usage_snapshot/design-review.md`, `odin/usage_snapshot/proofs/Verified.lean`, `odin/usage_sources`, `odin/usage_windows`, `docs/migration/{sources.tsv,cases.tsv}`, the Rust reference tree under `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`, and the fresh unmodified stock-gate verification log `.raven/gauge-usage_snapshot-check.log` (`2026-12-18 06:48:41`, strictly newer than every file under `odin/usage_snapshot/`, latest edit `06:37:46`).

All three prior blocking defects (`B1`–`B3`) and all in-scope non-blocking items (`N2`–`N3`) were resolved and independently verified via full source inspection, reference reconciliation, and read-only execution probes. Zero implementation files were modified during this review, and `git status --short` confirms no edits outside `odin/usage_snapshot/`.

---

## Resolution of Prior Findings

### B1 (Resolved): Use-after-free on `if`-scoped `defer delete`, early-exit `scratch` leak, and tracked/poisoned `scratch` coverage
- All four `if ... { defer delete(...) }` statements are now proc/loop-scoped `defer if ... { delete(...) }` (`odin/usage_snapshot/pricing.odin:398-407`, `odin/usage_snapshot/build.odin:1496-1505`, `odin/usage_snapshot/build.odin:1711-1713`).
- `defer for &m in machs` is registered at `odin/usage_snapshot/build.odin:1513-1523` before the pricing loop, with `history_dyn: [dynamic]int` owned on `MachInfo` so every early exit frees `history_dyn`, `sel_dyn`, and `act_dyn`.
- `price_event` handles `scratch == {}` by defaulting to `context.allocator` (`pricing.odin:390-393`).
- `test_b1_tracked_poison_and_default_scratch_no_uaf` (`snapshot_test.odin:2749-2785`) exercises `price_event` and 2-machine `finish` under tracked `context.allocator`, `{}`, and free-poisoning `Poison_Alloc`; `test_rf1_stepping_fail_alloc_and_stop_and_caps` backs `Fail_Alloc` with tracked `context.allocator`.
- **Independent probe**: 2-machine stepping `Fail_Alloc` + `Poison_Alloc` + `mem.Tracking_Allocator` passed all **158** scratch failure points and **125** owner failure points with zero leaks, zero bad frees, and zero UAFs.

### B2 (Resolved): Interior offset hole rejection in `validate_calendar`
- `odin/usage_snapshot/owner.odin:397-416` enforces contiguous offset coverage across `[table_start, table_end)` (complemented by `shifted_date_ok` at every day's `[start, end - 1ns]`).
- Regression test `test_b2_interior_offset_hole_rejected` (`snapshot_test.odin:2788-2813`) verifies rejection of a mid-day interior hole and acceptance of contiguous segments.
- **Independent probe**: confirmed rejection (`InvalidCalendar`) for trailing hole + future segment and multi-day interior hole on day 2 with `now` on day 1.

### B3 (Resolved): Equal-generation mark bounds after `Historical Stale` and block `Reason_IncompleteCoverage`
- `odin/usage_snapshot/build.odin:1396-1401` computes `same_bounds` against `m.observed` while passing `basis = m.fresh_observed if (is_fresh && m.has_fresh) else m.observed` into `mark_accepts` for strictly increasing Fresh generations. Verified by `test_b3_equal_gen_after_historical_stale` (`snapshot_test.odin:2816-2837`) and an independent probe confirming `Fresh(gen=3, obs=now-1800)` after `Fresh(gen=1, obs=now) -> Historical Stale(gen=2, obs=now-3600)` is rejected (`InvalidInput`) while `Fresh(gen=3, obs=now)` succeeds.
- `odin/usage_snapshot/build.odin:2327-2334` propagates `Reason_IncompleteCoverage` onto blocks when `out.selected.reasons` carries it, verified by `test_b3_block_carries_incomplete_coverage_reason` (`snapshot_test.odin:2840-2859`).

### Prior N2 & N3 (Resolved)
- `odin/usage_snapshot/check.py` Lean differential expanded from 28 to **43 entries**, directly invoking `UsageSnapshot.roundHalfToEven100`, `tierCost`, `priceEvent100`, `computeBudget`, and `finishSuccess` from `proofs/Verified.lean`.
- Production forbidden-import audit now scans both `odin/usage_snapshot/*.odin` and `odin/usage_snapshot/windows/*.odin` (all 17 production files clean).
- `/tmp/usage-snapshot-tlc-*` temp directory is cleaned via `atexit` and explicit `shutil.rmtree` (`check.py:533, 584`).
- `bfs_mirror` enumerates the exact per-status generation sets from `model.qnt` (`189,999` distinct states, matching real TLC).
- `odin/usage_snapshot/replay/main.odin:435-441` supplies valid generations on rate-regression `FinishFail` so the rate-regression guard (`build.odin:1462`) is specifically exercised.

---

## Non-Blocking Findings & Coordinator Integration Items

- **N1 (Coordinator-required de-vendoring of `odin/usage_snapshot/windows/` before Gate 3 / `gauge_app`)**:
  - `odin/usage_snapshot/windows/` is an audited verbatim copy of the 13 production `.odin` files of `odin/usage_windows` with only the three `@(raven_checked)` lines removed (enforced by `check.py` stage 7b), required solely because unmodified `scripts/migration/verify.py:20` and `vendor/raven/cli/quint.odin:49` omit `-custom-attribute:raven_checked,raven_wrap`.
  - Before Gate 3 (`gauge_app`), the coordinator should add `-custom-attribute:raven_checked,raven_wrap` to `scripts/migration/verify.py` and `vendor/raven/cli/quint.odin`, switch `odin/usage_snapshot` to `import W "../usage_windows"`, and remove `odin/usage_snapshot/windows/` to eliminate the nominal type split with `odin/usage_windows`.
- **N4 (Stray empty `SANY4IsTxPmgvo/` root directory)**:
  - An empty `SANY4IsTxPmgvo/` directory (untracked by `git status`, from an earlier SANY invocation outside this package) remains at repository root and can be removed by the coordinator.
- **N5 (`fresh_observed` monotonic guard on equal-generation `Fresh` commit — `build.odin:2392-2395`)**:
  - If an equal-generation `Fresh` input is committed at `m.observed < m.fresh_observed` (only reachable after a synthetic `Fresh(gen=1, obs=T) -> Historical Stale(gen=2, obs=T-3600) -> Fresh(gen=2, obs=T-3600)` sequence), `new_marks[found_i].fresh_observed = obs` overwrites `fresh_observed` downward. Guarding with `if !new_marks[found_i].has_fresh || W.instant_less(new_marks[found_i].fresh_observed, obs)` preserves strict monotonicity of `fresh_observed`.
- **N6 (Cross-machine coverage reason propagation onto `BlockRow` — `build.odin:2327-2334`)**:
  - In a multi-machine request where `m1` is clean with full coverage and `m2` is `Missing` (or `NotAdmitted`/`Stale`/tainted), `out.selected.quality` is `.Partial` with `Reason_MissingInput` (`0x2`), while `out.blocks[0]` (belonging to `m1`) is downgraded to `quality = .Partial` with `reasons = 0x0` (observed in read-only probe `probe5_block_mixed`). While `View.selected.reasons` and `View.machines` report the cross-machine reason accurately and each block carries its own machine's stale/taint/pricing/uncertain-prefix reasons plus `Reason_IncompleteCoverage`, propagating the selected-summary coverage/availability reason bits when downgrading `BlockRow.quality` (or scoping `BlockRow.quality` to its own machine) would guarantee `BlockRow.reasons != 0` whenever `BlockRow.quality != .Exact`.

---

## Reference & Inventory Reconciliation

Independently re-verified against `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`:

- **Pricing fallback table**: `crates/ai-usage-core/src/pricing/fallback_table.rs` vs `odin/usage_snapshot/pricing.odin` — **52/52** exact match on every model key and `(input, output)` picodollar rate; `engine.rs` resolution/defaults and `antigravity.rs` UTC cutovers (`1796083200`, `1798761600`) verified.
- **Inventory (`docs/migration/sources.tsv`, `docs/migration/cases.tsv`)**:
  - `sources.tsv`: **193** snapshot-tagged paths (**183** present in reference tree; **10** inventory-only `frontend/tests/*.test.ts`).
  - `cases.tsv`: **290** snapshot-tagged rows (**274** present; **16** inventory-only across those 10 absent frontend test files).
- **Replacement decisions**: Confirmed aligned with approved `design.md` §§I1–I4 — immutable offline versioned `RateBook` replacing HTTP LiteLLM cache; complete scanner-winner rebuilds replacing SQLite proportional shares/watermarks; per-request `W.aggregation_interval` recomputation replacing persisted baseline repair; typed Odin `View` replacing wire formats; package Lean proofs (`Verified.lean`) + Quint/TLC + real-`Owner` ITF replay replacing Rust Aeneas smoke.
- **Fixture IDs**: `AG1`, `PR1`, `PR2`, `TM1`, `TM2`, `TM3`, `Q1`, `RF1`, `RF2`, `PF1` all implemented and exercised across `snapshot_test.odin` (50 tests), `consumer/main.odin`, `bench/main.odin`, `model.qnt`, `replay/main.odin`, and `proofs/Verified.lean`.
- **Remaining gaps (accepted for this stage / deferred to coordinator & later gates)**:
  - Absent bodies for the 10 `frontend/tests/*.test.ts` files (16 cases) in the supplied reference tree (inventory-only; semantics verified against `frontend/src/*.ts` and fixtures `AG1`/`Q1`/`RF2`).
  - Coordinator integration items: **N1** (de-vendor `windows/` once gates pass `-custom-attribute:raven_checked,raven_wrap`), **N4** (clean empty root `SANY4IsTxPmgvo/`), and repository-wide `mise run test`.
  - Optional follow-up polish: **N5** (`fresh_observed` max guard) and **N6** (cross-machine `BlockRow.reasons` bitmask).

---

## Verification Evidence Audited

- **Fresh stock-gate log**: `.raven/gauge-usage_snapshot-check.log` (`2026-12-18 06:48:41`, newer than all files under `odin/usage_snapshot/`, latest edit `06:37:46`; `git diff HEAD --stat` empty; `git status --short` shows only `?? odin/usage_snapshot/`):
  - `scripts/migration/verify.py usage_snapshot` ran **unmodified** and exited `0` across all 9 top-level commands:
    1. `.raven/raven lean prove odin/usage_snapshot/proofs/Verified.lean`: `exit 0` (`708` declarations, `300` theorems, standard axioms only).
    2. `odin test odin/usage_snapshot -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1`: `exit 0` (`50/50` tests passed in `929.734ms`).
    3. `odin test odin/usage_snapshot -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1`: `exit 0` (`50/50` tests passed in `36.881ms`).
    4. `.raven/raven quint check odin/usage_snapshot/model.qnt`: `exit 0`.
    5. `quint test odin/usage_snapshot/model.qnt --backend rust --match _run$`: `exit 0` (`13/13` directed runs passing).
    6. `.raven/raven quint test odin/usage_snapshot/model.qnt safe 1000 60 12345` with `RAVEN_RUNNER=odin/usage_snapshot/replay`: `exit 0` (`replay: ok checks=16`, `replay-trace: ok files=1000 checks=444021`).
    7. `python -B odin/usage_snapshot/check.py` (stage logs under `.raven/usage_snapshot._jvqt76a/`): `exit 0` — Lean audit (`0`), Odin `-o:none`/`-o:speed` (`50/50`, `0`), Quint check/directed (`13/13`, `0`), **real TLC exhaustive verification** (`1,674,331` states generated, `189,999` distinct states, `0` left on queue, depth `12`, `[ok] No violation found (12648ms)`, `0`), real TLC broken-invariant negative witness (`exit 1`), real-`Owner` ITF replay (`1,013` files, `444,751` checks, all 12 `res` tags witnessed, `0`) + tampered-trace control (`exit 1`), **43-entry** Odin `--table` & Lean `lean --run` differential vs Python oracle (`0`), external consumer over real `usage_sources` scanner files (`0`) + tampered-fixture control (`exit 1`), benchmark matrix at `1k`/`10k`/`65536` (`0`), `deps.py` closure for package + consumer (`0`), production forbidden-import & `#+test` audits (`17` prod files clean), vendored drift audit (`13` files clean), all three mutant controls (`ticket-guard` none/speed, `inclusive-end` none/speed, `mark-equal` none + replay-killed, all `exit 1`), and restored-tree `odin test` (`50/50`, `0`).
    8. `python -B tests/ui_boundary.py`: `exit 0`.
    9. Final `.raven/raven lean prove odin/usage_snapshot/proofs/Verified.lean`: `exit 0`.
- **Independent read-only reviewer checks run**:
  - `fallback_table.rs` vs `pricing.odin` (`52/52` exact match), `sources.tsv` (`193`/`183`/`10`), `cases.tsv` (`290`/`274`/`16`), `windows/*.odin` vs `odin/usage_windows/*.odin` (`13` files clean), forbidden-import scan across all `17` production `.odin` files (clean), and `.raven/gauge-usage_snapshot-check.log` exit-status audit (`9/9` top-level `exit 0`; every check stage and negative control verified).
  - Read-only Odin execution probe (under `.raven/review-probe.*`, cleaned on exit):
    - `probe1_2mach_scratch_step`: 158/158 2-machine scratch `Fail_Alloc` + `Poison_Alloc` + `Tracking_Allocator` steps clean (zero leaks, zero bad frees).
    - `probe2_2mach_owner_step`: 125/125 2-machine owner `Fail_Alloc` + `Poison_Alloc` + `Tracking_Allocator` steps clean.
    - `probe3_calendar_holes`: trailing hole + future segment and multi-day interior hole rejected (`InvalidCalendar`).
    - `probe4_fresh_highwater`: `Fresh(gen=3, obs < fresh_observed)` rejected (`InvalidInput`) and `Fresh(gen=3, obs == fresh_observed)` accepted (`None`).
    - `probe5_block_mixed`: observed `N6` cross-machine `BlockRow.reasons == 0` on clean machine `m1` when `m2` is `Missing`.
