# Implementation Plan: `plan-ci-lean-inventory`

- **planId**: `plan-ci-lean-inventory`
- **planPath**: `impl-plans/active/plan-ci-lean-inventory.md`
- **dependsOn**: `["plan-gauge-app-host"]` *(Prior Wave 1, Wave 2, and Wave 3a plans including `plan-resident-app` are already committed at `97c1418`/`6aa1232`/`2b3e17c` and archived under `impl-plans/completed/`)*
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§5.3)
- **writePaths**:
  - `tests/test_lean_inventory.py`
- **sharedPaths**:
  - `mise.toml` *(Serialized after `plan-gauge-app-host` via `dependsOn`; preserves the `-define:ODIN_TEST_INLINE=true` fix at `mise.toml:377` from Amendment 2026-12-23 round 1)*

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
   - Verify every tracked non-driver `*.lean` file (excluding `lean-odin/Audit.lean`) is free of actual proof placeholders (`sorry` or tactic-position `admit`) and custom `axiom` declarations — reusing the existing Lean axiom audit (`lean-odin/Audit.lean` via `.raven/raven lean prove` where applicable) and syntax-aware detection that preserves valid Lean definitions and identifier references such as `def admit` / `GaugeMenu.admit` in `odin/gauge_app/Menu.lean` (NEVER a naive `\badmit\b` token scan), and fail if any tracked `*.lean` file is orphaned/unmapped.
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
  - Positive control: `odin/gauge_app/Menu.lean` (containing `def admit` and six valid identifier references) MUST pass the proof-content check cleanly without exemption or edits to `Menu.lean`.
  - Negative unit controls (internal self-tests inside `tests/test_lean_inventory.py`) verifying each violation fails for its intended reason: (1) synthetic tactic `admit` (e.g., `theorem t : True := by admit`), (2) synthetic `sorry` (e.g., `theorem t : True := by sorry`), (3) synthetic custom `axiom` declaration (e.g., `axiom bogus : False`), and (4) synthetic unmapped/orphaned `.lean` file path!

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `python3 -B odin/tray_model/check.py` -> exit `0` (verifies `tray_model` Lean proofs, oracle, Quint + replay, and memory-checked Odin tests directly).
2. `python3 -B tests/test_lean_inventory.py` -> exit `0`, prints 100% coverage of every `git ls-files '*.lean'` file (28+), passes positive control `odin/gauge_app/Menu.lean`, passes all 4 negative controls (tactic `admit`, `sorry`, custom `axiom`, unmapped file), and confirms zero proof placeholders/custom axioms.
3. `mise run verify:usage-scalar` -> exit `0` (proves `Arithmetic.lean`, `KernelCorrespondence.lean`, `UsageWindowsProofs.lean`, and passes `odin test odin/usage_windows`).
4. `mise run test` -> exit `0` (full foreground CI gate including all newly wired `verify:tray-model`, `verify:tray-host`, `verify:dashboard-paint`, `verify:login`, `verify:onboarding`, `verify:settings-clarity`, `verify:settings-persistence`, `verify:usage-sources`, `verify:usage-snapshot`, `verify:gauge-app`, `verify:resident-app`, `verify:dashboard-surface`, `verify:codex-quota`, `verify:dashboard-panels`, `verify:menu-usage`, `verify:chart-pan`, and `test_lean_inventory.py`).
5. `python3 -B tests/gauge_bundle.py` -> exit `0` (verifies `-o:speed` bundle build and contents).
6. Static check across all 18 Odin packages with explicit per-iteration failure propagation (`W3-STATIC-CHECK-EXIT-STATUS`, keeping `-no-entry-point` on all 17 library packages and running the executable check only after all 17 libraries pass):
   `for pkg in odin/dashboard_paint odin/dashboard_scene odin/dashboard_scene/chart_pan odin/dashboard_scene/panel_order odin/dashboard_scene/state odin/dashboard_surface odin/gauge_app odin/gauge_app/onboarding odin/resident_app odin/resident_app/policy odin/tray_host odin/tray_host/portable odin/tray_model odin/usage_snapshot odin/usage_snapshot/windows odin/usage_sources odin/usage_windows; do odin check "$pkg" -no-entry-point -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap || exit $?; done && odin check odin/gauge_app/app -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings/errors. (Negative control verified under `/bin/zsh -e` and `/bin/bash -e`: injecting an `odin` shell stub returning `42` for `odin/dashboard_paint` and `0` otherwise MUST exit `42`, never `0`.)

## 8. Completion Criteria & Progress Tracking

- All 6 verification commands exit `0`; `git diff` touches only `writePaths` and `sharedPaths` (`mise.toml`, `tests/test_lean_inventory.py`); read each target file fresh before editing, verify pre/post hashes against unintended drift, and record complete foreground logs in the worker's own progress notes only; all commits remain local on `migration/odin` (`gitPush = false`).

## Amendment 2026-12-23 (blocked-wave-scope-or-contract, round 1)

- **Shared-path serialization with `plan-gauge-app-host`**: `mise.toml` is moved to `sharedPaths` on both `plan-gauge-app-host` (Wave 1) and `plan-ci-lean-inventory` (Wave 2, `dependsOn: ["plan-gauge-app-host"]`), preventing any same-level write clash. When updating `mise.toml` in Wave 2, read `mise.toml` fresh and preserve the `-define:ODIN_TEST_INLINE=true` flag added to `[tasks."verify:menu-usage"]` at `mise.toml:377` by `plan-gauge-app-host`.
