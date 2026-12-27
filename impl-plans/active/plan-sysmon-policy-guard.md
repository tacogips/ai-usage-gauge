# Implementation Plan: `plan-sysmon-policy-guard`

- **planId**: `plan-sysmon-policy-guard`
- **planPath**: `impl-plans/active/plan-sysmon-policy-guard.md`
- **wave / dependsOn**: wave 1, `[]`
- **designReference**: `design-docs/specs/design-system-monitor.md` §8.3 ("Guard"), §12 (`correctionSafe`, guard coverage), D3
- **writePaths**:
  - `odin/resident_app/policy/transition.odin`
  - `odin/resident_app/policy/system_guard_test.odin`
  - `impl-plans/progress/plan-sysmon-policy-guard.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard` (artifact root; amendment round 1)
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard"]`
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Add a pure, read-only predicate that tells `resident_app` when it may re-submit the tray projection to carry a new system view, without disturbing an in-flight offer, deferred preferences, host recovery or shutdown. It is the production form of the guard that the Quint model checks in `correctionSafe`. That model passed review comm-000008 (Quint `typecheck`/`test`/`run`, seed 0x5157, all exit 0).

## 2. Non-goals and forbidden edits

- No new `Op`, no new `State` field, no change to `step` or to any existing transition.
- No imports. The package stays import-free (header comment, `transition.odin:3`).
- Do not touch `matrix_test.odin`, `transition_test.odin` or any other `resident_app` file.

## 3. Contract (exact)

```
system_correct_allowed :: proc(s: State) -> bool
```
It returns true iff all of these hold:
- `s.initialized && s.attached`
- `s.accepted > 0 && s.candidate == 0`
- `!s.quitting && !s.tray_model_closed`
- `!s.host_behind && !s.model_prefs_dirty`
- `s.terminal == .None && s.phase != .Done`

Place it after `step` with a doc comment that cites design §8.3. It is used only by `plan-sysmon-resident-app` (`sync_system`).

## 4. Pitfalls

- Use `s.terminal`, which is a `Fault`, compared with `.None`. Do not use `s.first`.
- `phase != .Done` is required even though `step` returns early on `.Done`. Keep it explicit.
- Do not add the "wanted ≠ submitted" condition here. That comparison is a `resident_app` concern (it needs `tm.System_Input`).

## 5. Tests (`system_guard_test.odin`): situation → expected

- A base state with all conditions satisfied → true.
- Flip each of the 11 facts one at a time → false. That is 11 cases: `initialized`, `attached`, `accepted = 0`, `candidate = 1`, `quitting`, `tray_model_closed`, `host_behind`, `model_prefs_dirty`, `terminal = .Publish`, `phase = .Done`, plus `candidate = MAX`.
- The result does not depend on `phase` among the non-Done phases: Idle, Live and Draining all → true when the other facts hold.

## 6. Verification (foreground; exit code and log path for each)

`R` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard`. Run `mkdir -p R` first. Logs go to `R/<step>.log`.

1. `odin test odin/resident_app/policy -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:R/policy_test` → exit 0. The existing matrix and transition tests still pass.
2. `odin check odin/resident_app/policy -no-entry-point -vet` → exit 0.
3. `python3 -B .agents/odin-safety/check.py odin/resident_app/policy/transition.odin odin/resident_app/policy/system_guard_test.odin` → exit 0. The repo-wide check runs at reconcile.

## 7. Done criteria

- The signature exists exactly.
- 13+ new test cases pass, and existing policy tests are unchanged and passing.
- The progress log records hashes and results, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard/`.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Blocker**: wave 1 dispatched this plan with `artifactRoots: []`, and the required test wrote `.raven/sysmon/policy_test`. The worker stopped before any edit.
- **Decision**:
  - Declare the bounded artifact root `tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard`. It is in `writePaths` and is the only `artifactRoots` entry.
  - The test binary moves to `-out:R/policy_test`, and logs go to `R/`.
  - No other command of this plan generates output: `odin check` and the path-scoped safety checker write nothing.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and the §5 tests.

## Amendment 2026-12-27 (design revision 4, session 2, round 2): integration-only recheck

- **Status**: implemented and committed in HEAD `350bb50` (`odin/resident_app/policy/transition.odin` `system_correct_allowed`, `system_guard_test.odin`; 22/22 tests passed). This plan is **not reimplemented** and **not dispatched**. In the session-2 dispatch it is an accepted dependency of `plan-sysmon-resident-app`, and no worker edits its `writePaths`.
- **Integration recheck** (README Reconcile stage, step 0 before wave 1, and again after wave 3): §6 commands 1–3, with output under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard/` (for example `-out:tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard/policy_test` and `policy_test.log`). The policy suite must still pass, with the 22 guard cases included.
- **Archive**: moved out of `impl-plans/active` by the workflow `plan-archive` node at Step 8.
