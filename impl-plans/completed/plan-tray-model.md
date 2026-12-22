# Implementation Plan: `plan-tray-model`

- **planId**: `plan-tray-model`
- **planPath**: `impl-plans/active/plan-tray-model.md`
- **dependsOn**: `["plan-usage-windows"]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§4, §5.1 item 3, §5.2)
- **writePaths**:
  - `odin/tray_model/model.odin`
  - `odin/tray_model/pixels.odin`
  - `odin/tray_model/project.odin`
  - `odin/tray_model/masks.gen.odin`
  - `odin/tray_model/tools/gen_masks.py`
  - `odin/tray_model/tools/lean_oracle.py`
  - `odin/tray_model/model/tray_model.qnt`
  - `odin/tray_model/replay/main.odin`
  - `odin/tray_model/proofs/TrayModel.lean`
  - `odin/tray_model/proofs/OracleDriver.lean`
  - `odin/tray_model/model_test.odin`
  - `odin/tray_model/model_more_test.odin`
  - `odin/tray_model/model_edge_test.odin`
  - `odin/tray_model/oracle_lean_test.odin`
  - `odin/tray_model/check.py`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 3 performance bottlenecks and Wave 4 Lean/Quint verification drifts in `odin/tray_model`:
- **P-06 / review-tray P1**: Cache/reuse rendered bar pixels across `tm.update` calls when `(rem_present, rem_bits)` matches the published slot, and reuse rendered strip pixels when `StripKey` matches (avoiding ~2.8M `in_round_rect` evaluations on unchanged updates).
- **P-06 (`masks.gen.odin`)**: Precompute `artwork_build` 3×3 erosion / outline / cumulative interior mass tables statically in `masks.gen.odin` via `tools/gen_masks.py` (preserving frozen reference mask checksums).
- **review-tray P3**: Avoid advancing generation (and triggering native NSMenu rebuilds) on `tm.update` / `slot_diff` when ONLY unpublished/hidden entries differ, while explicitly preserving `activate("open_dashboard")` `dashboard_focus = true` and `+1` generation token invalidation (`tray_model/design.md:70`, `model_more_test.odin:692–715` `dashboard_reopen_keeps_old_tokens_dead`), updating `model.odin`, `TrayModel.lean`, `tray_model.qnt`, and `model_more_test.odin` in lockstep.
- **Wave 4 Drift #3 (`TrayModel.lean` + `tools/lean_oracle.py`)**: Update chart count from `10` (`n < 1024`) to `12` (`0x3FFF`), align `+Inf`/`NaN` in `colorOfBits` with Odin `bar_color` (class 0), and add differential cases for bits 12, 13, and >13.
- **Wave 4 Ranked #10 (`budget_fraction`)**: Extend `TrayModel.lean` beyond rational classification to cover `U192 -> binary64` nearest-even significand construction (52 fractional bits, tie-to-even rounding, carry renormalization), proving finiteness, exact nearest-even rounding, and `[0.0, 1.0]` clamping.

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT alter the rendered pixel output of any bar or strip (cached/precomputed output MUST remain bit-for-bit identical to fresh renders and pass all frozen `tests/tray_reference/` hashes).
- Do NOT edit `odin/tray_host/` (owned by `plan-tray-host`) or `mise.toml`.
- Keep `odin/tray_model` 100% headless (zero Gekko/AppKit/Cocoa imports, verified by `deps.py` inside `tray_model/check.py`).

## 3. Exact File-Level Changes & Contracts

1. **Pixel caching & precomputed erosion (`odin/tray_model/model.odin`, `pixels.odin`, `project.odin`, `masks.gen.odin`, `tools/gen_masks.py`)**:
   - In `model.odin:452-465`, compare the candidate slot's bar keys `(rem_present, rem_bits)` and `StripKey` against the currently published slot BEFORE invoking `render_usage_bar` / `render_strip`: when a matching key exists in the published slot, copy the pre-rendered 1x & 2x pixel bytes directly (`~40 KB` copy vs ~11 ms rasterization); rasterize fresh ONLY when the key changed or no published slot exists.
   - Update `tools/gen_masks.py` and regenerate `masks.gen.odin` to embed precomputed eroded interior, outline, and bottom-up cumulative interior mass tables for the static 36×36 vendor masks while preserving all pinned source blob & 1296-byte mask SHA-256 checks.
2. **Skip generation bumps for unpublished-only `tm.update` / `slot_diff` differences (`odin/tray_model/model.odin`, `model/tray_model.qnt`, `proofs/TrayModel.lean`, `model_more_test.odin`)**:
   - On `tm.update`, keep canonical bank switching on hidden/unpublished entry differences (unpublished `slot_diff` entries / hidden preference rows / diagnostics-only changes) without setting visible dirty bits or advancing `generation`, so identical visible menus never force an `NSMenu` teardown/rebuild in `tray_host`.
   - **Preserve `activate("open_dashboard")` contract**: NEVER skip the `+1` generation advance or `dashboard_focus = true` update in `activate("open_dashboard")`; stale pre-click generation tokens MUST continue to be invalidated (`tray_model/design.md:70`, `model_more_test.odin:692-715` `dashboard_reopen_keeps_old_tokens_dead`).
   - Keep `tray_model.qnt`, `TrayModel.lean`, `model_test.odin`, `model_more_test.odin`, and `tray_model/replay` synchronized with the exact dirty-bit predicate (published entries, title, tooltip, strip, budget summary, vendor rows, published controls, and visible structure).
3. **Wave 4 Drift #3 & Ranked #10 (`odin/tray_model/proofs/TrayModel.lean`, `OracleDriver.lean`, `tools/lean_oracle.py`, `oracle_lean_test.odin`)**:
   - Update `TrayModel.lean:101,190-243` from 10 charts (`n < 1024`) to 12 charts (`0x3FFF` mask domain with legacy bits 3 & 6 stripped, matching `types.odin:140-144` and `tray_model.qnt`).
   - Fix `colorOfBits` (`TrayModel.lean:499-500`) so `+Inf` and positive `NaN` map to class 0 (matching `pixels.odin:480` `bar_color`).
   - Add Ranked #10 `budget_fraction` theorems modeling `U192 -> binary64` nearest-even significand generation (52 fractional bits + tie-to-even + carry renormalization), proving finiteness, exact nearest-even rounding, and `[0.0, 1.0]` clamping, with boundary witnesses for repeating `1/3`, exact halfway tie `1/2 + 2^-54` (even vs odd significand), and clamps (`spend <= 0 -> +0.0`, `spend >= budget -> 1.0`).
   - Update `tools/lean_oracle.py:124` and `OracleDriver.lean` to cover all 12 chart bits including bits 12, 13, and out-of-domain >13.
   - Zero `sorry`, zero `admit`, zero custom axioms.

## 4. Existing Patterns to Imitate

- `odin/tray_model/model.odin:slot_diff` for logical slot equality and two-slot commit semantics.
- `odin/tray_model/tools/gen_masks.py` for deterministic offline table generation with pinned checksums.
- `odin/tray_model/check.py` for end-to-end verification (deps, Lean, oracle, Quint, TLC, replay, pixel references, mutants).

## 5. Key Pitfalls & Invariants

- **Bit-exactness**: Cached bar/strip buffers and precomputed erosion tables MUST produce byte-identical pixels to uncached renders; add a test asserting cached render == fresh render byte-for-byte.
- **Hidden-change rollback**: When an update has ONLY unpublished changes followed by a late error (e.g., injected capacity error), BOTH candidate bank and candidate slot must still be discarded atomically without corrupting active state.
- **Mutant controls in `tray_model/check.py`**: Ensure all mutant controls in `check.py` remain killed after the 12-chart and unpublished-diff updates.

## 6. Test Cases to Add

- Repeated `tm.update` with identical bar `(rem_present, rem_bits)` and `StripKey` -> byte-identical 1x/2x images matching fresh render, generation unchanged.
- Flipping unpublished-only entries on `tm.update` -> canonical bank updates without advancing `generation` (zero visible dirty bits); visible change (e.g., spend, bar %, tooltip, published row) advances `generation` by 1; `activate("open_dashboard")` STILL sets `dashboard_focus = true` and advances `generation` by 1 (preserving `dashboard_reopen_keeps_old_tokens_dead` in `model_more_test.odin:692-715`).
- 12-chart masks: bit 12 (`1<<12`), bit 13 (`1<<13`), bits 0+10 selected (Budget still clickable), and bit 14 (`1<<14` rejected) -> Lean oracle and Odin agree 100%.
- `colorOfBits` on `+Inf`, `-Inf`, `+NaN`, `-NaN`, and threshold neighbors `15/35/65` -> Lean oracle and Odin `bar_color` agree 100%.
- `budget_fraction` witnesses: `1/3`, `1/2 + 2^-54` even/odd ties, `spend <= 0`, `spend >= budget` -> proved in Lean and verified against `numeric.odin`.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/tray_model -vet -vet-shadowing -vet-cast -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings.
2. `python3 -B odin/tray_model/check.py` -> exit `0` (passes `deps.py`, Lean `TrayModel.lean`, 12-chart oracle compare, Quint + TLC + replay, pixel reference hashes, memory tracking in debug & speed, and mutation controls).

## 8. Completion Criteria & Progress Tracking

- Both commands exit `0`; `git diff` touches only `writePaths`; full log paths recorded in worker progress notes.
