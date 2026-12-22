# Implementation Plan: `plan-dashboard-paint`

- **planId**: `plan-dashboard-paint`
- **planPath**: `impl-plans/active/plan-dashboard-paint.md`
- **dependsOn**: `[]` *(Wave 1 dependencies `plan-dashboard-scene`, `plan-dashboard-surface` already committed at `97c1418` and archived under `impl-plans/completed/`)*
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§4, §5.2)
- **writePaths**:
  - `odin/dashboard_paint/paint.odin`
  - `odin/dashboard_paint/decide.odin`
  - `odin/dashboard_paint/paint_test.odin`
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

- All 3 verification commands exit `0`; `git diff` touches only `writePaths`; logs recorded in worker progress notes.
