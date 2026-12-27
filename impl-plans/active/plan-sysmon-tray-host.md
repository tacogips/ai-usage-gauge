# Implementation Plan: `plan-sysmon-tray-host`

- **planId**: `plan-sysmon-tray-host`
- **planPath**: `impl-plans/active/plan-sysmon-tray-host.md`
- **wave / dependsOn**: wave 2, `["plan-sysmon-tray-model"]`
- **designReference**: `design-docs/specs/design-system-monitor.md` §8.2 ("STRIP_MAX_W", "tray_host"), §10 ("tray_host"), D2
- **writePaths**:
  - `odin/tray_host/portable/map.odin`
  - `odin/tray_host/portable/portable_test.odin`
  - `odin/tray_host/host_test.odin`
  - `odin/tray_host/oracle/main.odin`
  - `odin/tray_host/proofs/TrayHost.lean`
  - `odin/tray_host/proofs/Eval.lean`
  - `odin/tray_host/design.md`
  - `odin/tray_host/tests.md`
  - `impl-plans/progress/plan-sysmon-tray-host.md`
- **sharedPaths**: `[]`
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Let the host publish the two new system rows and accept the wider strip and the larger entry count produced by `plan-sysmon-tray-model`:
- `SLOT_ENTRIES` 67;
- 2x strip ≤ 3890, so 1x ≤ 1945.

The token, generation and stale-click contracts are unchanged.

## 2. Non-goals and forbidden edits

- Do not edit `odin/tray_model/*`, `vendor/gekko/*` or `odin/tray_host/host.odin`. Its arrays already size from `p.MAX_ROWS` and `p.STRIP_MAX_W`; verify that, and log it if not.
- Do not make `sep_system` "published" by id. Separators are handled by kind in the mapping, as today. Confirm this with the mapping test.
- No change to routing guards (`pending`, `published`).

## 3. Contract

In `portable/map.odin`:
- `MAX_ROWS :: 67`
- `STRIP_MAX_W :: 1945`
- `published` additionally returns true for `"system_cpu"` and `"system_mem"`.

In `proofs/TrayHost.lean`:
- `maxRows := 67`, `nativeRows := 67`. `row_capacity_limits` becomes `67 … ≤ nativeRows`; Gekko allows 128.
- Strip bounds `w1 ≤ 1945` and `w2 ≤ 3890` (still ≤ 4096).
- Update the boundary witnesses for a 67-entry input.
- `Eval.lean` follows the same constants.
- Zero `sorry`/`admit`/custom axioms.

## 4. File-level changes

- **`oracle/main.odin`**: count vectors `{0,1,2,10,64}` → add 66, 67 and 68. Width vectors `…1840,1841,1842` → add 1944, 1945 and 1946. Keep the old values too.
- **`host_test.odin:436`**: change the bound `w2 <= 3682` to `<= 3890`.
- **`portable_test.odin`**:
  - `published("system_cpu")` and `published("system_mem")` → true; `published("system_x")` → false.
  - A 67-row spec maps; 68 → `.Entries`.
  - Strip `w1 = 1945` accepted; 1946 rejected.
- **`design.md` / `tests.md`**: record the new limits and the system row IDs.

## 5. Patterns to imitate

- The existing `published` switch and prefix helpers: `portable/map.odin:198-210`.
- The capacity witnesses at `TrayHost.lean:356-416`.

## 6. Tests: situation → expected

- A mapping fixture built from a `tm.View` with system rows enabled (`tm.Input.system.rows = 0x3`, data present) → `sep_system` emitted as a separator between the vendor rows and the options; `system_cpu`/`system_mem` emitted as disabled rows; routing an activation on them → not actionable (disabled).
- Full fixture with 67 entries → accepted by `check_view` and the mapping.
- 1x strip of width 1945 → accepted; 1946 → `.Image` rejection.
- Lean and Odin oracle agreement on every vector, including the new counts and widths.

## 7. Verification (foreground; exit code and log path for each)

1. `odin check odin/tray_host -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/tray_host -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon/tray_host_test` → exit 0.
3. `odin test odin/tray_host/portable -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon/tray_host_portable_test` → exit 0.
4. `mise run verify:tray-host` → exit 0, covering Lean, the oracle comparison and the replay.
5. `python3 -B .agents/odin-safety/check.py odin/tray_host/portable/map.odin odin/tray_host/portable/portable_test.odin odin/tray_host/host_test.odin odin/tray_host/oracle/main.odin` → exit 0. The repo-wide check runs at reconcile.

## 8. Done criteria

- The constants and `published` match §3.
- Commands 1–5 exit 0, with logs under `.raven/sysmon/plan-sysmon-tray-host/`.
- The progress log is complete.
