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
- **sharedPaths**: `[]`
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

1. `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/resident_app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon/resident_contract_test` → exit 0. Existing keyboard tests still pass, because the new IDs have zero bounds.
3. `odin check odin/gauge_app/app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
4. `python3 -B -m unittest tests/test_resident_mirror.py` → exit 0. It reads `APP_DIRS` from `check.py`.
5. `python3 -B .agents/odin-safety/check.py odin/resident_app/types.odin odin/resident_app/usage.odin odin/resident_app/system_ids_test.odin` → exit 0. The repo-wide check runs at reconcile.

## 7. Done criteria

- §3 is exact.
- Commands 1–5 exit 0, with logs under `.raven/sysmon/plan-sysmon-resident-contract/`.
- `git diff --stat -- odin/resident_app/dashboard.odin` is empty.
- The progress log is complete.
