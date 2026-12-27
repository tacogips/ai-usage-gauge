# Implementation Plan: `plan-sysmon-resident-contract`

- **planId**: `plan-sysmon-resident-contract`
- **planPath**: `impl-plans/active/plan-sysmon-resident-contract.md`
- **wave / dependsOn**: wave 2, `["plan-sysmon-core"]`
- **designReference**: `design-docs/specs/design-system-monitor.md` §5 (`ra.Input`, `ra.View.system_panel_wanted`), §7 (IDs), D8
- **writePaths**:
  - `odin/resident_app/types.odin`
  - `odin/resident_app/usage.odin`
  - `odin/resident_app/system_ids_test.odin`
  - `odin/resident_app/check.py`
  - `impl-plans/progress/plan-sysmon-resident-contract.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract` (artifact root; amendment round 1)
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract"]` (session 3: archive-only; only the Reconcile recheck writes here). The external generated root `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract` is not an artifact root because `.raven` resolves outside the working directory (README rule 3, plan-contract-validate round 1).
- **Session 3 status**: committed in HEAD `2406274`. This is an archive-only accepted dependency, never dispatched. See the end-of-file amendment.
- **sharedPathNotes**:
  - `odin/resident_app/usage.odin`: this plan adds only constants and helpers. `plan-sysmon-resident-app` (wave 3) later replaces the temporary `usage_bounds` early return with real geometry.
  - `odin/resident_app/check.py`: this plan adds only `odin/sys_metrics` to `APP_DIRS`. `plan-sysmon-resident-app` may extend it later.
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Pin the cross-package `resident_app` surface early, so that wave 3 `plan-sysmon-gauge-app` (the producer) and `plan-sysmon-resident-app` (the consumer) can work in parallel. This plan adds data fields and ID constants only. It adds no behavior.

## 2. Non-goals and forbidden edits

- Do not edit `app.odin`, `tray.odin`, `settings*.odin`, the new `system.odin` (wave 3), or any protected file.
- No geometry, drawing, routing or sync logic.

## 3. Contract (exact)

In `types.odin` (add `import sm "../sys_metrics"`):
- `Input` gains `system: ^sm.Frame` (nil = no new sample this turn; borrowed until `next` returns) and `system_mask: u8` (the `system-monitor-v1` bits, sent every turn). Append both after `idle_timeout_ms`.
- `View` gains `system_panel_wanted: bool` (appended).
- `Settings_Panel` gains `system_mask: u8` (appended).

In `usage.odin`, replacing the current `USAGE_BACK :: USAGE_NONE+3`:
```
SYSTEM_CPU_MENU  :: USAGE_NONE+3
SYSTEM_CPU_ICON  :: USAGE_NONE+4
SYSTEM_CPU_VALUE :: USAGE_NONE+5
SYSTEM_MEM_MENU  :: USAGE_NONE+6
SYSTEM_MEM_ICON  :: USAGE_NONE+7
SYSTEM_MEM_VALUE :: USAGE_NONE+8
USAGE_BACK       :: USAGE_NONE+9
is_system_setting :: proc(id: u8) -> bool                 // SYSTEM_CPU_MENU ..= SYSTEM_MEM_VALUE
system_cell       :: proc(id: u8) -> (row, col: int, ok: bool) // row 0 CPU / 1 Memory; col 0 menu, 1 icon, 2 value
system_bit        :: proc(id: u8) -> u8                   // 1 << (row*3 + col); 0 when !is_system_setting
```
- `GENERAL_COST … CYCLE_CUSTOM` keep their definitions relative to `USAGE_BACK`, so they shift by +6 and stay contiguous.
- `usage_cell` already returns `ok=false` for these IDs (`id >= USAGE_ALL`). Leave it unchanged and test it.
- **Temporary safety**: `usage_bounds` returns `{}` for `is_system_setting(id)`, as the first statement after the size check. The ids are then hidden, inert and skipped by the preserved Tab loop until wave 3 adds geometry.

In `check.py`: add `"odin/sys_metrics"` to `APP_DIRS`, because `resident_app` now imports it directly. Add a forbid of `odin/sys_metrics/darwin` to the resident dependency stage, following the existing `dependency_stage(..., forbid=[...])` usage.

## 4. Pitfalls

- The shift of `GENERAL_*`/`FETCH_*`/`CACHE_CLEAR`/`CYCLE_CUSTOM` is intended. Search tests for numeric literals that encode the old values (`grep -rn "USAGE_BACK\|GENERAL_COST" odin/resident_app odin/gauge_app`). Symbolic uses need no change. Record any literal you find as drift for wave 3; do not edit files you do not own.
- `bit_set`/`u8` mask bits: bit `row*3+col` means bit 0 CPU menu, 1 CPU icon, 2 CPU value, 3 Mem menu, 4 Mem icon, 5 Mem value (design §6).
- The protected `dashboard.odin:735-761` cycles over `1 … USAGE_BACK`. Do not change that range semantics. The new IDs must lie strictly between `USAGE_BUDGET_PERCENT` and `USAGE_BACK`.

## 5. Tests (`system_ids_test.odin`, `#+build darwin` like its siblings): situation → expected

- `USAGE_BUDGET_PERCENT < SYSTEM_CPU_MENU`, the six IDs are consecutive, and `SYSTEM_MEM_VALUE + 1 == USAGE_BACK`, `GENERAL_COST == USAGE_BACK + 1`.
- `system_cell`: CPU_MENU → (0,0); MEM_VALUE → (1,2); USAGE_BACK → ok=false.
- `system_bit` values are `1,2,4,8,16,32`.
- `usage_cell(id)` is ok=false for all six; `usage_enabled(&panel, id)` → true.
- `usage_bounds(id, 960, 720)` → `{}` for all six (temporary; wave 3 replaces this test).
- Every pre-existing ID < `USAGE_BACK` keeps its exact `usage_bounds` at 960×720 and 300×320 (compare with a table captured from the current code before editing).

## 6. Verification (foreground; exit code and log path for each)

`G` = `.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract` (binaries) and `L` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract` (logs). Reconcile step 0a creates both.

1. `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. Session 3 (design §10 `resident_app` policy): never a full package run. Run `odin test odin/resident_app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=resident_app.system_id_contract,resident_app.legacy_usage_bounds_contract -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract/resident_contract_test` → exit 0, with `Finished 2 tests` in `L/resident_contract_test.log`.
3. `odin check odin/gauge_app/app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
4. Output-free `check.py` checks:
   - `python3 -B -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" odin/resident_app/check.py` → exit 0.
   - `grep -n '"odin/sys_metrics"' odin/resident_app/check.py` → present in `APP_DIRS`.
   - `grep -n 'odin/sys_metrics/darwin' odin/resident_app/check.py` → present in the resident dependency-stage forbid list.
   - Plan-local dependency closure (README rule 10): tag `resident`, package `odin/resident_app`, collection flag `-collection:gekko=vendor/gekko`, rules `-odin/sys_metrics/darwin` → `ok`.
   - `python3 -B -m unittest tests/test_resident_mirror.py` runs `vendor/raven/cli/build_paths.py` and creates temporary directories, so it runs only in the Reconcile stage after wave 2.
5. `python3 -B .agents/odin-safety/check.py odin/resident_app/types.odin odin/resident_app/usage.odin odin/resident_app/system_ids_test.odin` → exit 0. The repo-wide check runs at reconcile.

## 7. Done criteria

- §3 is exact.
- Commands 1–5 exit 0, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract/`.
- The SHA-256 of `odin/resident_app/dashboard.odin` equals the value recorded at plan start. The file has pre-existing modifications, so `git diff --stat` is not empty; compare hashes instead.
- The progress log is complete.
- `python3 -B -m unittest tests/test_resident_mirror.py` passes in the Reconcile stage after wave 2. A failure comes back to this plan for serial repair.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Trigger**: this wave-2 plan has not been dispatched yet, but it had the same defect that blocked wave 1. Its test wrote `.raven/sysmon/resident_contract_test`, and the `tests/test_resident_mirror.py` unittest writes generated build-path state and temporary directories outside any declared root, while `artifactRoots` was empty.
- **Decision**:
  - Declare the bounded artifact root `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract`. It is in `writePaths` and is the only `artifactRoots` entry.
  - The test binary and logs go there.
  - The mirror unittest moves to the README Reconcile stage (after wave 2). It is replaced per plan by an output-free syntax check, greps of the two `check.py` edits and a README rule 10 closure export under `R`.
  - Corrected done criterion: `odin/resident_app/dashboard.odin` already carries pre-existing modifications, so "`git diff --stat` empty" could never hold. The criterion is now hash equality with the value recorded at start, which matches README rule 1 and reconcile step 5.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and the §5 tests.

## Amendment 2026-12-27 (design revision 4, session 2, round 2)

- New wave-2 sibling overlap (README rule 9): `odin test odin/resident_app` and `odin check odin/gauge_app/app` compile `odin/tray_model` (and `odin/gauge_app/app/usage_test.odin` when tests are compiled), which `plan-menubar-remaining-rate` edits in the same wave. Diagnostics that point only into its files are recorded as `blocked-by-sibling plan-menubar-remaining-rate` and re-run after the join.
- Evidence goes only under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract/`; `target/` is never used. Everything else is unchanged.

## Amendment 2026-12-27 (session 3, design revision 8): archive-only

- Committed in HEAD `2406274`: `types.odin`, `usage.odin`, `check.py` and `system_ids_test.odin`. The plan is not dispatched and not reimplemented.
- Reconcile step 0c (before wave 1, again after wave 3) runs §6 command 1 and the focused command 2 above, with both AppKit defines and exactly the two contract names, so it never selects `dashboard_surface_live`. Command 3 also runs. Binaries go to `.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract/`, and logs to `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract/`.
- After wave 3, `plan-sysmon-resident-app` has added `#+test` to `system_ids_test.odin` (kept below `#+build darwin`), and the recheck must still report both names.
- `tests/test_resident_mirror.py` runs inside `mise run verify:resident-app` after wave 3.
- At Step 8 the workflow `plan-archive` node moves this file to `impl-plans/completed/`.
