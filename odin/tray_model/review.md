# Tray Model Implementation, Test & Proof Review

**Verdict: APPROVED (`approved: true`)**

Audited all files in `odin/tray_model/` against the approved [design.md](design.md), [design-review.md](design-review.md), the frozen Rust baseline `163980da7b7c6e8ac473dd12a56a056b564994a3` (`tray_menu.rs`, `tray_icons.rs`, `tray_runtime.rs`, `tests/tray_icons_tests.rs`), `tests/tray_reference/`, `AGENTS.md`, `odin-package-design`, and the complete verification run logs.

## Verification Log Audit

- **Aggregate & individual logs read**: `.raven/tray-model-check.log` (pointing to `~/.builds/raven/ai-usage-gauge-dc18e8fd4da8c987/tray-model.f462589a7ab9/check.log`), `manifest.json`, `deps-debug.json`, `deps-speed.json`, and all 76 individual stage logs under `logs/`.
- **Freshness**: Latest source edit in `odin/tray_model/` is `2026-12-16 04:01:04`; verification run `tray-model.f462589a7ab9` executed `04:48:xx–06:06:59`, verifying the exact current sources.
- **Command status (`VERDICT PASS`, exit `0`, 76/76 stages, 0 problems)**:
  - **Static & pixel references**:
    - `masks-check`: all 5 regenerated masks (`CLAUDE`, `CODEX`, `GEMINI`, `KIRO`, `MUSE`) match `tests/tray_reference/*.alpha`, pinned manifest SHA-256, and `masks.gen.odin` byte-for-byte.
    - `bar-reference`: all 8 frozen `tiny-skia 0.11.4` 2x bars match (`interior delta 0`, `edge deltas 22–32`, palette & span endpoints verified); independent integer coverage oracle matches `bar_reference_test.odin`.
    - `oracle-check`: `tools/oracle_vectors.py --check` matches `oracle_vectors_test.odin`.
  - **Package tests (`-vet`, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `-custom-attribute:raven_checked,raven_wrap`)**:
    - `test-debug` and `test-speed`: `74` tests each, all passing, 0 leaks/bad frees.
  - **External consumer & package boundaries**:
    - `consumer-{build,run,otool}-{debug,speed}`: `consumer ok` in both builds with `mem.Tracking_Allocator` (0 leaks/bad frees), exercising real `usage_windows.exact_event_cost` totals, boundary events, excluded directories, empty/reversed windows, absent sample, `CostOverflow`, and injected `AllocationFailure`.
    - `otool -L` on both binaries links only `/usr/lib/libSystem.B.dylib` (no AppKit/Cocoa/Foundation/Gekko).
    - `deps-py` and compiler dependency JSON (`deps-debug.json`, `deps-speed.json`): repository source closure contains only `odin/tray_model` (8 files), `odin/tray_model/consumer` (1 file), and `odin/usage_windows` (12 files), with zero test sources or forbidden subtrees.
  - **Independent Lean proofs & executable Lean oracle**:
    - `lean-prove`: `.raven/raven lean prove odin/tray_model/proofs/TrayModel.lean` passed (`275 declarations, 192 theorems, only propext/Classical.choice/Quot.sound`, no `sorry`/`admit`/new axioms).
    - `lean-oracle-{inputs,expected,frac-bits,counts,run,compare}`: `OracleDriver.lean` executed the proved Lean definitions directly on `4,901` cases (`bar=24 cents=495 count=363 frac=239 norm=1024 pie=1096 reduce=310 title=495 until=855`) and matched independent Python big-integer/`Fraction` expectations `4901/4901` with `0` differences.
    - `lean-oracle-test-{debug,speed}`: all `74` Odin tests passed against the full `4,901`-case Lean oracle file (`LEAN_ORACLE_MIN=24`) in both debug and speed builds with 0 memory errors.
  - **Quint, bounded TLC & strict ITF replay**:
    - `quint-typecheck`: exit `0`.
    - `quint-directed`: `21 passing` directed examples with all 11 required scenario end markers (`AcceptedToggle`, `LastPie`, `RejectedClicks`, `TerminalQuit`, `UnchangedInput`, `ResetOnlyTick`, `SameLabelFraction`, `Approval`, `CustomClear`, `BudgetCoupled`, `DashboardReversal`).
    - `quint-run-safe`: 40 traces, 400 samples, depth 12, invariant `safe` held.
    - 14 `quint-witness-*` runs: every modeled result and click/quit outcome proved reachable.
    - `quint-tlc`: exhaustive BFS on reduced `stepSmall` (`gen 0..5, instances {0,1}, 3 bundles, 7 click rows`; `452,089` generated, `16,744` distinct states, complete graph depth 8, 0 violations in 5s).
    - `replay-build` & `replay-clean`: `75 traces, 764 states, 7998 observable comparisons` through public `view` against real Odin `init`/`update`/`activate`, 0 leaks/bad frees.
  - **Negative controls (gated after clean baseline) & clean recheck**:
    - All 7 `replay-tamper-{gen,res,pie,token,obs,chg,intent}` controls rejected with expected diagnostics.
    - All 10 Odin source-mutation controls failed tests (4 replayed controls also caught by ITF replay).
    - All 7 Lean-oracle mutation controls caught by `oracle_lean_test.odin` (including `control-oracle-binary-tie` caught specifically by `lean_oracle_budget_classification`).
    - Both Lean falsified-boundary controls (`control-lean-strip-bound`, `control-lean-alpha-bound`) failed `omega` at the exact proof lines.
    - Clean tree digest verified intact and `recheck-clean-tests` passed (`74` tests).

## Resolution of All Prior Review Blockers

1. **Lean proofs & executable Lean oracle (`proofs/TrayModel.lean`, `proofs/OracleDriver.lean`, `tools/lean_oracle.py`, `oracle_lean_test.odin`)**:
   - Symbolic finite-set proofs (`norm_legal`, `norm_idempotent`, `norm_keeps_nonempty`, `click_is_symmetric_difference`, `click_preserves_bounds`, `rejected_click_keeps_state`, `rejected_iff_sole_selected`, `click_twice_restores`) replace exhaustive kernel reductions while preserving arithmetic membership independence.
   - Added complete theorems for `accept_iff`, `nextGen_*`, `no_dirty_iff_equal` / `genAfter`, `roundHE_*`, `cents_bounds` / `cents_digits` / `showMinus_iff`, exact cross-product `classify_*`, binary64 `decodeM`/`decodeE`/`leThr`/`classOf_*`/`colorOfBits`/`threshold_neighbours`, full-integer `secsUntil_floor`, `cd_*`, `strip{1,2}_last_byte`, and `alphaOut_bounds`/`chanOut_bounds`/`transparent_is_black`.
   - `oracle_lean_test.odin` differentially verifies production `title_amount`, `cents_of`, `countdown_parts`, `seconds_until`, `budget_fraction` + `ratio_parts` (192-bit `N`/`D` and exact binary64 bits, including ratios just below `1` that round up to `1.0` such as `(2^96 - 2)/(2^96 - 1)`), `bar_color`, `reduce_block`, pie normalization, and pie click enablement/intents through `update`/`view`/`activate`.

2. **Expanded Quint specification & observable ITF replay (`model/tray_model.qnt`, `replay/main.odin`)**:
   - Models `ratio`, `cost_only`/Budget coupling, `show_cost`, `dashboard_open`, custom refresh override/clear, login/approval, sample & provider classes (including same-label distinct-bit updates), clock tick, all 8 dirty components, value intents, and 17 menu observables.
   - `nondet` choices are scoped per action; `replay/main.odin` applies only decoded inputs and checks result, dirty bits, intent, lifecycle/token/pie, and every modeled `obs` field via public `view`.

3. **Functional, dirty-bit, aliasing, rollback & canary tests (`model_edge_test.odin`, `model_more_test.odin`, `coverage_diff_test.odin`)**:
   - Covers Kiro balance-only, disabled credit, nonfinite credit/window fields, `CommandId.Other`, ratio-only Budget vs vendor, filtered empty sections, `Unauthorized`/`Unavailable` headers, `.Tooltip`-only and combined dirty bits, same-label `remaining` IEEE bit change, custom-to-custom refresh, unchanged tick and sub-cent unset-budget stability, input-overlapping-model rejection, `activate` ID borrowing current `View`, late rollback with hidden input preservation (and removal of the unchecked tail in `model_more_test.odin`), and strip/bar output buffer canaries.
   - Independently audited the straight-span optimization in `pixels.odin:566-593` (`render_usage_bar`): track `[9,211)`, outer/inner `±0.75px` border (`48/64` hits on rows `9,10,25,26`), fill clipping (`f == 0` has `fill_w = 0`, `f > 0` enters `x + 1 <= 1 + fill_w - fill_r` only when `fill_w > 16` where `fill_r == 8.0` and `rx + fill_r == 9`), and exact binary64 arithmetic on `f32`-promoted `fill_w in [6, 218]` are mathematically equivalent to the full 8×8 stencil and corroborated by `coverage_diff_test.odin` and `bar_reference_test.odin`.

4. **Package hygiene**:
   - `odin/tray_model/tools/_refactor.py` removed; no modifications outside `odin/tray_model/`.

## Non-Blocking Notes

- `odin/tray_model/implementation.md` and `odin/tray_model/tests.md` retain pre-verification `NOT VERIFIED` headers written before the coordinator executed `tray-model.f462589a7ab9`; this `review.md` and `.raven/tray-model-check.log` record the current passing verification.
- `replay-build.log` emits a benign Odin escape-analysis warning at `replay/main.odin:327` (`tm.update(m, &inp, scratch)` on stack-local `provs`); `tm.update` deep-copies `inp.providers` into caller-owned bank storage and retains no input pointer.
- The comment above `BUNDLES` in `model/tray_model.qnt:398` mentions pie charts `{0, 1}` while `stepToggleSmall:418` explores `0.to(2)` (`{0, 1, 2}`), and TLC exhaustively checked the full `stepSmall` state graph (depth 8) beyond `--max-steps 6`.
