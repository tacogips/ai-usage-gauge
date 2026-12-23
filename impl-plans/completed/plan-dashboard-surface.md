# Implementation Plan: `plan-dashboard-surface`

- **planId**: `plan-dashboard-surface`
- **planPath**: `impl-plans/active/plan-dashboard-surface.md`
- **dependsOn**: `[]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§3.4)
- **writePaths**:
  - `odin/dashboard_surface/surface.odin`
  - `odin/dashboard_surface/surface_test.odin`
- **sharedPaths**: `[]`

## 1. Intent & Context

Fix the defensive validation bug in `odin/dashboard_surface/surface.odin:88-94` where `straight` accepts a forged `Plan` with `alpha_pct == 0` instead of rejecting it (internal audit Low #9).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT alter `odin/dashboard_surface/proofs/Verified.lean` or `model.qnt` unless needed to stay consistent with rejecting `alpha_pct == 0` (the existing exhaustive 32-case proof already covers valid plans; confirm `verify:dashboard-surface` passes unchanged).
- Do NOT touch any file outside `writePaths`.

## 3. Exact File-Level Changes & Contracts

1. **`odin/dashboard_surface/surface.odin:88-94` (`straight`)**:
   - Validate `plan.alpha_pct` explicitly (reject `alpha_pct == 0` or out-of-range forged `Plan` values cleanly, matching the valid domain enforced by `plan()`).
2. **`odin/dashboard_surface/surface_test.odin`**:
   - Add unit test constructing a forged `Plan{alpha_pct = 0, ...}` and asserting `straight` rejects it cleanly without producing transparent/corrupt surface parameters.

## 4. Existing Patterns to Imitate

- `odin/dashboard_surface/surface.odin:plan` for domain checks on `Plan` fields.
- `odin/dashboard_surface/surface_test.odin` for existing table-driven surface tests.

## 5. Key Pitfalls & Invariants

- Do not break valid `Plan` transitions produced by `plan()` (alpha 44/100 or opaque 100/100 as verified by `dashboard_surface/proofs/Verified.lean`).
- Keep `dashboard_surface` 100% headless with zero Gekko/AppKit imports.

## 6. Test Cases to Add

- Forged `Plan` with `alpha_pct == 0` passed to `straight` -> rejected (returns error/false per `straight` signature).
- Valid `Plan` produced by `plan()` -> accepted with unchanged output bytes.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/dashboard_surface -vet -vet-shadowing -vet-cast` -> exit `0`, zero warnings.
2. `mise run verify:dashboard-surface` -> exit `0` (passes Lean proof, Quint check/replay, and Odin tests).

## 8. Completion Criteria & Progress Tracking

- Both commands exit `0`; `git diff` touches only `writePaths`; record command outcomes in worker progress log.
