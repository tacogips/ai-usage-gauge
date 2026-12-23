# Implementation Plan: `plan-dashboard-paint`

- **planId**: `plan-dashboard-paint`
- **planPath**: `impl-plans/active/plan-dashboard-paint.md`
- **dependsOn**: `[]` *(Wave 1 dependencies `plan-dashboard-scene`, `plan-dashboard-surface` already committed at `97c1418` and archived under `impl-plans/completed/`)*
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§4, §5.2)
- **writePaths**:
  - `odin/dashboard_paint/paint.odin`
  - `odin/dashboard_paint/decide.odin`
  - `odin/dashboard_paint/paint_test.odin`
  - `odin/dashboard_paint/recovery_test.odin`
  - `odin/dashboard_paint/proofs/Verified.lean`
  - `odin/dashboard_paint/check.py`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve Wave 3 performance overhead and Wave 4 tautological Lean proof in `odin/dashboard_paint`:
- **P-08 & P-15 (`paint.odin:220,240-250`)**: Align `paint.odin` with `dashboard_scene`'s cached shaped-line text path (avoid redundant CoreText shaping / unused `^gtext.Line` handling) and eliminate redundant `layout_compute` via `observe(s)` inside `paint.submit`.
- **Wave 4 (`odin/dashboard_paint/proofs/Verified.lean:121-123`)**: Replace the tautological `Eq.symm` `metrics_exact` theorem with domain-checked non-negative/finite scaled pixel metric bounds (preserving the exact theorem name `theorem metrics_exact ` required by `tests/test_dashboard_proofs.py:28`!).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT rename `theorem metrics_exact `, `theorem ff_fail `, `theorem ff_bounds `, or `theorem view_products ` in `odin/dashboard_paint/proofs/Verified.lean` — `tests/test_dashboard_proofs.py` parses those exact theorem prefixes!
- Do NOT edit `tests/test_dashboard_proofs.py`, `odin/dashboard_scene/`, `odin/resident_app/`, or `mise.toml`.

## 3. Exact File-Level Changes & Contracts

1. **`odin/dashboard_paint/paint.odin`**:
   - At `paint.odin:220`, read `vp := s.st.vp` directly (`Scene.st` is public in `odin/dashboard_scene/scene.odin:26`) instead of calling `scene.observe(s)` -> `layout_compute`, eliminating redundant layout recomputation inside `paint.submit` with zero edits to `odin/dashboard_scene/`.
   - Ensure text submission (`paint.odin:240-250`) works cleanly with `dashboard_scene`'s cached text labels without requiring unused `^gtext.Line` allocations.
2. **`odin/dashboard_paint/proofs/Verified.lean`**:
   - Strengthen `theorem metrics_exact ` (starting at column 0 with `theorem metrics_exact `) from tautological `(pw = w*s ∧ ph = h*s) ↔ (w*s = pw ∧ h*s = ph)` into a non-trivial domain-checked theorem proving that admitted positive logical dimensions `(w, h)` and scale `s ∈ {1, 2}` yield strictly positive, overflow-free physical pixel dimensions `pw = w * s`, `ph = h * s` bounded by the painter's maximum surface limits (`1 ≤ pw ≤ 16384`, `1 ≤ ph ≤ 16384`), and rejecting zero/out-of-domain metrics.
   - **CRITICAL (`check.py:637-640` `control-lean-bound` constraint)**: Because `odin/dashboard_paint/check.py:637-640` mutates `ViewOk` in `Verified.lean` and passes `lean_errors = {"view_products": "omega could not prove the goal:"}` to `lean_failure_matches` (which enforces an EXACT failure set `seen == {"view_products"}`), state `metrics_exact` over explicit standalone domain hypotheses (`1 ≤ w`, `1 ≤ h`, `w ≤ 16384`, `h ≤ 16384`, `s = 1 ∨ s = 2`, `w * s ≤ 16384`, `h * s ≤ 16384`, `pw = w * s`, `ph = h * s`) — do NOT unfold `ViewOk` directly inside `metrics_exact` so mutating `ViewOk` fails ONLY `view_products`!
   - Strengthen the unwind/cleanup lemmas if needed so they model resource-step cleanup ordering cleanly.
   - Zero `sorry`, zero `admit`, zero custom axioms.
3. **`odin/dashboard_paint/check.py`**:
   - Update the stale `suppress-scratch-clear` mutant anchor at `odin/dashboard_paint/check.py:353` (which currently searches for `'for l, i in v.labels'`, matching 0 lines in `paint.odin:237-240`) to match `paint.odin`'s actual loop header (`'for i in 0 ..< n'`) so all negative controls pass cleanly.
4. **`odin/dashboard_paint/paint_test.odin`**:
   - Add regression test verifying `paint.submit` succeeds with `dashboard_scene`'s cached labels and produces identical visual frames with zero memory leaks under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

## 4. Existing Patterns to Imitate

- `odin/dashboard_paint/proofs/Verified.lean` existing `view_products` / `ff_bounds` theorem format (preserving line-start `theorem <name> ` syntax for `test_dashboard_proofs.py`).
- `odin/dashboard_paint/check.py` stage structure.

## 5. Key Pitfalls & Invariants

- **`tests/test_dashboard_proofs.py` compatibility**: Immediately run `python3 -B -m unittest discover -s tests -p test_dashboard_proofs.py` after editing `Verified.lean` so `lean_failure_matches` continues to pass 100%!
- **`check.py:637-640` `control-lean-bound` single-theorem failure set**: `control-lean-bound` mutates `ViewOk` and asserts `seen == {"view_products"}` exactly; keeping `metrics_exact`'s domain hypotheses standalone (not unfolding `ViewOk`) guarantees `metrics_exact` never fails when `ViewOk` is mutated!
- **`check.py:353` `suppress-scratch-clear` mutant anchor**: Fix the stale `'for l, i in v.labels'` anchor to `'for i in 0 ..< n'` matching `paint.odin:237-240`, and keep all existing Lean and Odin mutant controls passing.

## 6. Test Cases to Add

- `Verified.lean`: `metrics_exact` proves positive bounded pixel scaling for admitted `(w, h, s)` and rejects `w = 0` or `s = 0`.
- `paint_test.odin`: repeated `paint.submit` over cached `dashboard_scene` frames -> zero leaks, zero extra `layout_compute` recomputations.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/dashboard_paint -no-entry-point -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings.
2. `python3 -B -m unittest discover -s tests -p test_dashboard_proofs.py` -> exit `0`, all tests pass.
3. `python3 -B odin/dashboard_paint/check.py` -> exit `0` (passes Lean `Verified.lean`, oracle, Quint + replay, Odin paint tests in debug & speed, and mutants).

## 8. Completion Criteria & Progress Tracking

- All 3 verification commands exit `0` (with explicit non-zero `testsRun` and `failureCount: 0` reported for behavioral tests and `verificationGaps: []`); `git diff` touches only `writePaths`; logs recorded in worker progress notes.

## Amendment 2026-12-22 (blocked-wave-scope-or-contract, round 1)

Resolves `checkpointAmendment` blockers for `plan-dashboard-paint`:
1. **Authorized extra writePath**: Added `odin/dashboard_paint/recovery_test.odin` to `writePaths` (zero overlap with any other active plan; `odin/dashboard_scene/example` is NOT added because the fix lives solely in `odin/dashboard_paint/check.py`).
2. **`odin/dashboard_paint/recovery_test.odin:290-310` (`test_failed_capture_after_resize_and_growth_sweep`)**: Commit `28be0f9` intentionally removed `C_HOVER` outline painting on non-resident charts in `odin/dashboard_scene/build.odin` ("Keep chart paint stable on hover"), leaving the old hover assertion at `recovery_test.odin:306` stale. Do NOT restore `C_HOVER` in `dashboard_scene/build.odin`. Instead update `recovery_test.odin:290-310` so the warm changed capture triggers a real visible change on `dst.Target{kind = .Day, index = 3, metric = .Cost}` via click/pin (`.Down` + `.Up` at `(dx, dy)`, which draws `C_PIN` and `C_FOCUS` rings inside visible `plot[0]` at `640 x 400`, then clears pin/focus via `.Escape` key before the next `k` iteration) while keeping the warm allocation-fault sweep and `string(wpx.data) != string(big_ref.data)` assertion intact.
3. **`odin/dashboard_paint/check.py:458-463` (`deps-original-example`)**: `.agents/skills/odin-package-design/scripts/deps.py:21-26` requires `entry.resolve().is_relative_to(Path.cwd().resolve())`, so passing `tree / "odin" / "dashboard_scene" / "example"` (under external symlink `.raven`) with `cwd=ROOT` fails with exit `2`. Update `deps-original-example` in `odin/dashboard_paint/check.py` to execute `deps.py` with `cwd=tree` and arguments `[sys.executable, "-B", str(ROOT / DEPS), "odin/dashboard_scene/example", "--attribute", "raven_checked", "--attribute", "raven_wrap"]` (using `cwd=tree` in `run.stage` or `subprocess` helper).
4. **Remaining deliverable & reporting**: Also add the `paint_test.odin` cached-label regression test (§3.4 / §6), run `python3 -B odin/dashboard_paint/check.py` cleanly through all negative controls to exit `0`, and report `"kind": "behavioral-test"`, `"exitStatus": 0`, `"testsRun": >0`, `"failureCount": 0` for both `test_dashboard_proofs.py` and `odin/dashboard_paint/check.py` with `verificationGaps: []`.

### Progress log (Step 6)
- paint.odin: `vp := s.st.vp` replaces `scene.observe(s).state.vp`.
- check.py: suppress-scratch-clear anchor now `for i in 0 ..< n {`.
- Verified.lean: `metrics_exact` now domain-checked (standalone hypotheses); added `metrics_zero_scale`.
- Gates: odin check exit 0; test_dashboard_proofs exit 0 (2 tests); check.py exit 1 from failures that exist without this change: recovery_test.odin:306 "hover must change the warm capture" (reproduced with the original observe line; file outside writePaths) and deps-original-example (`odin/dashboard_scene/example` missing from the ctl/orig copy). Negative controls were not run.
- Not done: paint_test.odin cached-label regression test.
