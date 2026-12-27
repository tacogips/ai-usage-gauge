# Implementation Plan: `plan-sysmon-panel-order`

- **planId**: `plan-sysmon-panel-order`
- **planPath**: `impl-plans/active/plan-sysmon-panel-order.md`
- **wave / dependsOn**: wave 1, `[]`
- **designReference**: `design-docs/specs/design-system-monitor.md` §9.1, §9.2 ("Height"), §10 ("dashboard_scene" order bullets), D5
- **writePaths**:
  - `odin/dashboard_scene/panel_order/order.odin`
  - `odin/dashboard_scene/panel_order/Order.lean`
  - `odin/dashboard_scene/panel_order/order.qnt`
  - `odin/dashboard_scene/panel_order/surface.qnt`
  - `odin/dashboard_scene/panel_order/replay/main.odin`
  - `odin/dashboard_scene/panel_order/design.md`
  - `odin/dashboard_scene/state/layout.odin`
  - `odin/dashboard_scene/state/state_test.odin`
  - `odin/dashboard_scene/drag_test.odin`
  - `odin/dashboard_scene/collapse_test.odin`
  - `odin/dashboard_scene/resident_test.odin`
  - `odin/gauge_app/app/order.odin`
  - `odin/gauge_app/app/view_prefs_test.odin`
  - `mise.toml`
  - `impl-plans/progress/plan-sysmon-panel-order.md`
- **sharedPaths**: `[]`
- **sharedPathNotes**:
  - `mise.toml`: change only the `verify:dashboard-panels` expectation `A234` to `A2345` (line ~274). `plan-sysmon-gauge-app` edits other `mise.toml` sections later.
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Add a fifth reorderable, collapsible dashboard panel, `.System`, to the panel-order model and the resident layout. It must persist through the existing records.

This plan only places an empty `.System` section with the correct heights. `plan-sysmon-dashboard-panel` draws its content. The generic drag handles (`panels.odin:262`) and collapse buttons (`build.odin:549-557`) already loop over `po.DEFAULT`, so they appear automatically.

## 2. Non-goals and forbidden edits

- **Do NOT add a `Toolbar` enum value** (e.g. `Collapse_System`) in `dashboard_scene/toolbar.odin`.
  - `odin/resident_app/dashboard.odin:617-636` (protected) switches over `ds.Toolbar` completely and would stop compiling.
  - `toolbar_hit` keeps its explicit `[4]Toolbar{.Collapse_*}` loop, so a click on the System collapse slot falls through to `ds.on_pointer`. `plan-sysmon-dashboard-panel` handles it there.
- Do not touch `panels.odin`, `build.odin`, `scene.odin`, `scene_input.odin` or `toolbar.odin` (dashboard-panel plan).
- Gesture geometry is unchanged.
- The non-resident layout never shows `.System` (B-08 visibility rule).
- File name `dashboard-panels-v1` is unchanged, and so is `gauge_app/config.odin`.

## 3. Contract (exact)

In `panel_order/order.odin`:
- `Panel :: enum u8 { None, Overview, Subscription, Charts, Detail, System }`
- `Order.items: [5]Panel`
- `DEFAULT :: [5]Panel{.Overview, .Subscription, .Charts, .Detail, .System}`
- `ALL_PANELS` includes `.System`.
- `valid`, `step` and `paired` use `len(o.items)-1` or `len(o.items)` in place of the literal 3 or 4. Ranges `p > .Detail` become `p > .System`.
- `Record :: [5]u8`. `LEGACY_RECORD_LEN :: 4`.
- `encode` writes 5 bytes: `.System` = `'5'`, or `'E'` when paired (+16 rule).
- `decode(data)` accepts `len == 5`, or `len == 4` (legacy). For legacy input, decode the 4 items and append `.System` unpaired. `valid` must still hold. Any other length fails.

In `state/layout.odin`:
- `SYSTEM_H_WIDE :: 266` (42+16+120+8+64+16) and `SYSTEM_H_NARROW :: 474` (42 + 2·(16+120+8+64) + 16).
- `Layout` gains `system: Rect_I` (the body rect inside the section, 16 pt inset like the others).
- `place` gets `case .System:`. Wide when the panel's `cw >= WIDE_W`. Collapsed → `COLLAPSED_H` and `l.system.h = 0`.
- `shown(.System, …)` returns `!empty` (the same rule as Charts/Detail).

In `gauge_app/app/order.odin`:
- `read_order` accepts file size 4 or 5. Read exactly that many bytes, then `po.decode`.
- `panel_bit(.System) = 1 << 4`.
- `decode_view` accepts `buf[2] < 32` and loops over all five panels.

## 4. File-level changes

- **`Order.lean`, `order.qnt`, `surface.qnt`**: extend the panel domain to 5 and update every literal 4/3 bound and the decode/encode lemmas (legacy 4-byte decode appends System). Keep the existing theorem names. Add `legacy4_decodes_with_system` (or the equivalent named Quint test `legacyTest`). Zero `sorry`/`admit`.
- **`panel_order/replay/main.odin`**: replace the `i >= 4` bound (line ~61) with `len(order.items)`, and accept 5-item states.
- **`state/state_test.odin`, `drag_test.odin`, `collapse_test.odin`, `resident_test.odin`**: update only expectations broken by the fifth panel (content height, panel count, DEFAULT order). Add tests from §6. Do not weaken unrelated assertions.
- **`mise.toml`**: in `verify:dashboard-panels`, change `test "$(cat "$d/state/dashboard-panels-v1")" = A234` to `= A2345`. The corrupt seed `printf '2214'` stays, because it is still invalid.
- **`panel_order/design.md`**: document the 5-item order, the legacy decode, `'5'`/`'E'`, and the fact that an older binary falls back to its default for a 5-byte record.

## 5. Patterns to imitate

- `place` cases and collapsed handling: `layout.odin:174-215` (`.Detail` case and `#partial switch` for collapsed bodies).
- Record I/O: `gauge_app/app/order.odin:18-30` (`read_order`) and `:202-213` (`decode_view`).
- Existing panel-order Quint tests: `order.qnt` `…Test` runs; the replay checker `replay/main.odin`.

## 6. Tests: situation → expected

- `valid(Order{items=DEFAULT})` → true. Duplicate `.System` → false. `.System in left` as the last item → false.
- `step`: drag `.System` before `.Overview` → `items[0] == .System`; the other four keep their relative order. Pairing `.Detail` with `.System` is allowed when the row is wide.
- `encode(DEFAULT)` → `"12345"`. `encode` with `.Detail` paired to `.System` → `…'D'…'5'`.
- `decode("1234")` → DEFAULT with `.System` unpaired at index 4. `decode("A234")` → Overview paired with Subscription, `.System` appended. `decode("123")` / `decode("123456")` / `decode("12245")` → fail.
- `read_order` with a 4-byte legacy file → decoded order. With 5 bytes → decoded. With 6 bytes → `{}` (resolves to default).
- `decode_view` with `buf[2] = 0x10` → `.System in collapsed`. `buf[2] = 32` → fail. Round-trip `encode_view`/`decode_view` with every 5-bit mask.
- layout resident, width 960: `.System` section height 266−16. Collapsed → `COLLAPSED_H−16` and `l.system.h == 0`. Width that gives `cw < WIDE_W` → 474−16. Empty mode → `.System` not shown. Non-resident layout → `sections[.System].w == 0`.

## 7. Verification (foreground; exit code and log path for each)

1. `odin check odin/dashboard_scene -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/dashboard_scene -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon/dashboard_scene_order_test` → exit 0.
3. `odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon/gauge_app_order_test` → exit 0.
4. `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0. This proves the protected `dashboard.odin` still compiles unchanged.
5. `mise run verify:dashboard-panels` → exit 0, covering Lean, both Quint models, the replay, the rejection check and the G2 restart, including `A2345`. If no window-server session is available, record the G2 steps as blocked with their output, and still run steps 1–4 of that task individually: `.raven/raven lean prove`, `.raven/raven quint check`, `quint test … --match 'Test$'`, and the replay.
6. `python3 -B .agents/odin-safety/check.py odin/dashboard_scene/panel_order/order.odin odin/dashboard_scene/panel_order/replay/main.odin odin/dashboard_scene/state/layout.odin odin/dashboard_scene/state/state_test.odin odin/dashboard_scene/drag_test.odin odin/dashboard_scene/collapse_test.odin odin/dashboard_scene/resident_test.odin odin/gauge_app/app/order.odin odin/gauge_app/app/view_prefs_test.odin` → exit 0. The repo-wide check runs at reconcile.

Commands 3, 4 and 5 compile `tray_model` and `resident_app/policy`, which wave-1 siblings `plan-sysmon-tray-model` and `plan-sysmon-policy-guard` are editing. Apply README rule 9 when they fail: if every diagnostic points into those plans' files, record `blocked-by-sibling <planId>` with the log path, do not edit those files, and re-run after the wave joins.
7. `git diff --stat -- odin/resident_app/dashboard.odin odin/dashboard_scene/toolbar.odin` → empty.

## 8. Done criteria

- §3 contract exactly as written.
- Commands 1–7 pass, or are recorded as blocked with evidence, with logs under `.raven/sysmon/plan-sysmon-panel-order/`.
- Legacy 4-byte records load.
- The progress log is complete.
