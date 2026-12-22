# Implementation Plan: `plan-tray-host`

- **planId**: `plan-tray-host`
- **planPath**: `impl-plans/active/plan-tray-host.md`
- **dependsOn**: `[]` *(Wave 1 dependency `plan-tray-model` already committed at `97c1418` and archived under `impl-plans/completed/`)*
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§3.5, §5.1 item 1, §5.2)
- **writePaths**:
  - `odin/tray_host/host.odin`
  - `odin/tray_host/host_test.odin`
  - `odin/tray_host/mapping.odin`
  - `odin/tray_host/portable/host.odin`
  - `odin/tray_host/portable/portable_test.odin`
  - `odin/tray_host/model/host.qnt`
  - `odin/tray_host/replay/main.odin`
  - `odin/tray_host/proofs/TrayHost.lean`
  - `odin/tray_host/proofs/Eval.lean`
  - `odin/tray_host/oracle/main.odin`
  - `odin/tray_host/check.py`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 2 host bugs and Wave 4 Lean/CI drifts in `odin/tray_host`:
- **B-21**: Add full `enter()` guards (thread, alignment, `MARKER`, `busy`, `closing`) to `set_defer_display` (`host.odin:614-616`) so calling it before `init` fails cleanly without poisoning `init` with `.Dirty`.
- **Low #2**: Call `si.detach(h)` when `si.attach` succeeds but `commit_attach` fails (`host.odin:386-390`) to prevent native handle leak.
- **Low #3**: Fix test-only `fixture_perform_id` / `fixture_perform_pie_budget` (`host.odin:154,181`) so the initial revision immediately after `attach` (`lifetime == revision`) is accepted cleanly instead of rejected.
- **Wave 4 Drift #1 (`TrayHost.lean`, `Eval.lean`, `oracle/main.odin`, `check.py`)**:
  - Add `published(id)` and `pending == none` guards to `route` and `route_ok_iff` in `TrayHost.lean` (matching `portable/host.odin:294,328`).
  - Derive 64/64 row capacity bounds from projection limits rather than stale 9-gauge literal arithmetic (`62 <= 64`).
  - Add **Ranked #8 (`map_spec`)** theorem proving emitted row count `<= 64`, relative order preservation of published entries, exclusion of unpublished entries, and absence of leading, trailing, or consecutive duplicate separators.
  - Fix the `.raven` symlink conflict in `odin/tray_host/check.py:59` (do NOT override `RAVEN_BUILD_ROOT` to a path inside `.raven/tray-host.*` that conflicts with the checkout's `.raven` symlink when invoking `deps.py` / `.raven/raven`).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/tray_model/` (owned by Wave 2 `plan-tray-model`), `odin/resident_app/`, or `mise.toml`.
- Keep `odin/tray_host/portable` 100% headless with zero Gekko/AppKit imports.

## 3. Exact File-Level Changes & Contracts

1. **`odin/tray_host/host.odin`**:
   - `set_defer_display` (`host.odin:614-616`): call `enter()` guard before mutating `h.defer_display` (reject uninitialized/wrong-thread/misaligned/busy/closing cleanly).
   - `attach` rollback (`host.odin:386-390`): if `commit_attach` fails after `si.attach` succeeded, call `si.detach(h)` before returning error.
   - `fixture_perform_id` / `fixture_perform_pie_budget` (`host.odin:154,181`): fix the `lifetime == revision` rejection bug so the initial post-attach revision is accepted.
2. **`odin/tray_host/proofs/TrayHost.lean`, `Eval.lean`, `oracle/main.odin`**:
   - Add `published : RowId → Bool` and `pending : Option PendingOp` to `route`; prove `route = ok ↔ (existing conditions ∧ published id ∧ pending = none)` (matching `portable/host.odin:294,328`, so enabled unpublished `ratio_claude_5h` returns `.Unknown`).
   - Derive `row_capacity` (`<= 64`) from the projection structure rather than literal `62 <= 64`.
   - Add Ranked #8 `map_spec` theorems proving: emitted length `<= 64`, relative order of published entries preserved, no unpublished entry emitted, and no leading, trailing, or consecutive duplicate separators, with boundary witnesses for maximal 64-entry input AND an input where all vendor/hidden rows between two separators are filtered out.
   - Update `Eval.lean` and `oracle/main.odin` so Lean-vs-Odin oracle comparison passes 100% across all published and unpublished rows and pending states.
   - Zero `sorry`, zero `admit`, zero custom axioms.
3. **`odin/tray_host/check.py`**:
   - Fix `env["RAVEN_BUILD_ROOT"]` (`check.py:59`) so `deps.py` and `.raven/raven` do not encounter a `.raven` symlink conflict (imitate `odin/tray_model/check.py` / `odin/resident_app/check.py` environment handling).

## 4. Existing Patterns to Imitate

- `odin/tray_host/portable/host.odin:294,328` for `pending` and `published(id)` guard ordering.
- `odin/tray_model/check.py` for clean `.raven/<run>/` scratch isolation without colliding `RAVEN_BUILD_ROOT`.

## 5. Key Pitfalls & Invariants

- **Oracle agreement at HEAD**: Verify `oracle-compare` inside `tray_host/check.py` runs both published rows (expect `.ok` when idle) and unpublished rows like `ratio_claude_5h` (expect `.Unknown`) and pending-operation rows (expect `.Busy`).
- **Separator collapsing**: Make sure `map_spec` theorem matches `mapping.odin` / `portable/map.odin` exactly on consecutive/trailing separators.

## 6. Test Cases to Add

- `set_defer_display` called on zeroed/uninitialized host -> returns error without corrupting subsequent `init`.
- `commit_attach` failure injection -> invokes `si.detach` with zero handle leaks.
- `fixture_perform_id` immediately after `attach` (`revision == lifetime`) -> succeeds.
- `TrayHost.lean` & oracle: enabled unpublished `ratio_claude_5h` -> `.Unknown`; enabled published `open_settings` while `pending != none` -> `.Busy`; `map_spec` on maximal 64-entry fixture and all-filtered-middle fixture -> `<= 64` rows, no leading/trailing/adjacent separators.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/tray_host -no-entry-point -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` and `odin check odin/tray_host/portable -no-entry-point -vet -vet-shadowing -vet-cast -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings.
2. `odin test odin/tray_host/portable -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/th-portable-test` -> exit `0`, `testsRun > 0`, `failureCount == 0`, zero leaks.
3. `python3 -B odin/tray_host/check.py` -> exit `0` (passes preflight, `deps.py` without `.raven` conflict, Lean `TrayHost.lean`, oracle-compare, Quint + TLC + replay, portable & host Odin tests in debug & speed, and mutants).

## 8. Completion Criteria & Progress Tracking

- All 3 verification steps exit `0`; `git diff` touches only `writePaths`; logs recorded in worker progress notes.

## Amendment 2026-12-22 (blocked-wave-scope-or-contract, round 1)

Resolves progress-gate blocker (`implementation-materially-unverified` due to `testsRun: 0` reported on `python3 -B odin/tray_host/check.py`):
1. **Explicit behavioral test count**: Added `odin test odin/tray_host/portable -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/th-portable-test` to §7 and dispatch `verification[]`. Report `"kind": "behavioral-test"`, `"exitStatus": 0`, `"testsRun": <exact finished count > 0>`, `"failureCount": 0` for `odin test odin/tray_host/portable` AND aggregate the actual passed stage/test count (`> 0`) from `.raven/tray-host.<id>/manifest.json` when reporting `python3 -B odin/tray_host/check.py` (never report `"testsRun": 0` for a passing behavioral test gate), with `authorSelfCheck.verificationGaps: []`.

## 9. Progress Log

- host.odin: `set_defer_display` now uses `enter()`; `si.detach(h)` on `commit_attach` failure; fixture revision checks relaxed (post-attach accepted). Test `set_defer_display_guards` added (host_test.odin, check.py NATIVE).
- TrayHost.lean: `route` gains pending/published guards (`.busy`, unpublished => `.unknown`), `route_ok_iff` updated; `row_capacity` derived from `map_spec`; Ranked #8 `mapSpec` theorems (length, order/exclusion, separators, witnesses). Eval.lean and oracle/main.odin extended (17 route columns, verdict 8 busy).
- check.py: dropped RAVEN_BUILD_ROOT override (raven .raven symlink conflict); `_apalache-out` raven link tolerated; mutation controls copy tray_model oracle seed.
- Adjacent fixes forced by Wave 1: portable_test route_rejections expects Unknown for unpublished ids; replay/main.odin no longer uses private tm.CHARTS (local bit) and drives the mutating event through `open_dashboard`; host.qnt comment.
- Verification: both odin check commands exit 0; `python3 -B odin/tray_host/check.py` exit 0 (log `tmp/odin-audit-resolution-20261222/plan-tray-host/check7.log`).
- Completion criteria met. Review/commit pending downstream.
