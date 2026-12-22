# Implementation Plan: `plan-ci-lean-inventory`

- **planId**: `plan-ci-lean-inventory`
- **planPath**: `impl-plans/active/plan-ci-lean-inventory.md`
- **dependsOn**: `["plan-usage-windows", "plan-usage-sources", "plan-dashboard-surface", "plan-login-and-build", "plan-usage-snapshot", "plan-tray-model", "plan-dashboard-scene", "plan-onboarding", "plan-gauge-app-core", "plan-tray-host", "plan-dashboard-paint", "plan-resident-app", "plan-gauge-app-host"]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§5.3)
- **writePaths**:
  - `mise.toml`
  - `tests/test_lean_inventory.py`
- **sharedPaths**: `[]`

## 1. Intent & Context

Final serial convergence plan wiring ALL 28+ tracked `*.lean` proofs and package verification gates into `mise.toml` `[tasks.test]` / CI, adding the automated Lean inventory test (`tests/test_lean_inventory.py`), and running the full repository verification matrix (including `odin check -no-entry-point -vet -vet-shadowing -vet-cast` across all 18 Odin packages and `mise run test`).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT modify any `.odin`, `.lean`, or `.qnt` files in this plan (if a gate fails due to a runtime/proof issue, report the blocker rather than editing outside `writePaths`).
- Do NOT push commits or merge/integrate remote branches (`gitPush = false`).
- Do NOT install tools or modify `vendor/`.

## 3. Exact File-Level Changes & Contracts

1. **`mise.toml`**:
   - Update `[tasks."verify:usage-scalar"]` to:
     - Prove `odin/usage_windows/proofs/KernelCorrespondence.lean` against the fresh `$d/Core.lean` extraction from `odin/usage_windows/scalar.odin`.
     - Prove `odin/usage_windows/proofs/UsageWindowsProofs.lean`.
     - Run `odin test odin/usage_windows -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/usage-windows"`.
   - Add dedicated tasks:
     - `[tasks."verify:tray-model"]` running `python -B odin/tray_model/check.py` (depends on `build:port-raven`).
     - `[tasks."verify:tray-host"]` running `python -B odin/tray_host/check.py` (depends on `build:port-raven`).
     - `[tasks."verify:dashboard-paint"]` running `python -B odin/dashboard_paint/check.py` (depends on `build:port-raven`).
   - Wire into `[tasks.test]`:
     - `verify:tray-model`
     - `verify:tray-host`
     - `verify:dashboard-paint`
     - `verify:login`
     - `verify:onboarding`
     - `verify:settings-clarity`
     - `verify:settings-persistence`
     - `python -B tests/test_lean_inventory.py`
     (Note: `PackedIdentity.lean` is already proved inside `verify:gauge-app` from `plan-gauge-app-core`, which is already in `[tasks.test]` dependencies.)
2. **`tests/test_lean_inventory.py`**:
   - Run `git ls-files '*.lean'` from repository root to discover every tracked `.lean` file.
   - Parse `mise.toml` (using stdlib `tomllib`) and trace tasks reachable from `[tasks.test]` (both `depends` and `mise run <task>` commands) plus their invoked `check.py` / `verify.py` scripts to collect the proved `.lean` set.
   - Explicitly classify the non-theorem tooling/driver files (`lean-odin/Audit.lean`, `odin/resident_app/proofs/Eval.lean`, `odin/tray_host/proofs/Eval.lean`, `odin/tray_model/proofs/OracleDriver.lean`), asserting each driver is referenced by its parent gated `check.py` / oracle stage.
   - Assert EVERY remaining tracked `*.lean` file is covered by a proof gate reachable from `mise run test`.
   - Scan every tracked `*.lean` file (excluding `lean-odin/Audit.lean`) and fail if any contains `sorry`, `admit`, or custom `axiom ` declarations (outside comments/strings), or if any tracked `*.lean` file is orphaned/unmapped.
   - Print a clear inventory summary and exit `0` only on 100% coverage.

## 4. Existing Patterns to Imitate

- `mise.toml` existing `verify:*` task definitions and `[tasks.test]` structure.
- `tests/test_dashboard_proofs.py` and `tests/build_paths.py` for Python stdlib test scripts run under `mise run test`.

## 5. Key Pitfalls & Invariants

- **Every tracked `*.lean` file accounted for**: Adding a new `.lean` file in the future without wiring it to `mise run test` MUST fail `tests/test_lean_inventory.py` immediately!
- **No background processes**: All `mise run` tasks and `test_lean_inventory.py` must run strictly in the foreground to terminal exit.
- **Keep `mise.toml` valid TOML**: Parse with Python `tomllib` immediately after editing.

## 6. Test Cases to Add

- `tests/test_lean_inventory.py`:
  - All 28+ tracked `.lean` files from `git ls-files '*.lean'` -> 100% covered by `[tasks.test]` proof gates or verified driver classification.
  - Negative unit check (internal self-test inside `test_lean_inventory.py` with synthetic unmapped path & synthetic `sorry` line) -> confirms inventory detector catches both orphaned `.lean` files and `sorry`/`admit`/custom `axiom`!

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `python3 -B tests/test_lean_inventory.py` -> exit `0`, prints 100% coverage of every `git ls-files '*.lean'` file and zero `sorry`/`admit`/custom axioms.
2. `mise run verify:usage-scalar` -> exit `0` (proves `Arithmetic.lean`, `KernelCorrespondence.lean`, `UsageWindowsProofs.lean`, and passes `odin test odin/usage_windows`).
3. `mise run test` -> exit `0` (full foreground CI gate including all newly wired `verify:tray-model`, `verify:tray-host`, `verify:dashboard-paint`, `verify:login`, `verify:onboarding`, `verify:settings-clarity`, `verify:settings-persistence`, `verify:usage-sources`, `verify:usage-snapshot`, `verify:gauge-app`, `verify:resident-app`, `verify:dashboard-surface`, `verify:codex-quota`, `verify:dashboard-panels`, `verify:menu-usage`, `verify:chart-pan`, and `test_lean_inventory.py`).
4. `python3 -B tests/gauge_bundle.py` -> exit `0` (verifies `-o:speed` bundle build and contents).
5. Static check across all 18 Odin packages (`odin check <pkg> -no-entry-point -vet -vet-shadowing -vet-cast ...` for every package under `odin/`) -> exit `0`, zero warnings/errors.

## 8. Completion Criteria & Progress Tracking

- All 5 verification commands exit `0`; `git diff` touches only `writePaths`; complete logs recorded in worker progress notes; all commits remain local on `migration/odin` (`gitPush = false`).
