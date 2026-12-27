# Implementation Plan: `plan-sysmon-dashboard-panel`

- **planId**: `plan-sysmon-dashboard-panel`
- **planPath**: `impl-plans/active/plan-sysmon-dashboard-panel.md`
- **wave / dependsOn**: session-3 wave 1, `[]` (committed plans only). `plan-sysmon-core` and `plan-sysmon-panel-order` are committed (HEAD `2406274` and `350bb50`) and are accepted dependencies. Wave-1 sibling: `plan-sysmon-tray-model`.
- **designReference**: `design-docs/specs/design-system-monitor.md` revision 8 §1, §9.1–§9.4, §9.2.1 (memory bar, SYS-DES-14), §10 ("dashboard_scene", output roots, `#+test` ownership), §11, §12.3, D6, D17, D18, D20; user-QA Q3
- **Session 3 supersedes paths and gates**: see "Amendment 2026-12-27 (session 3, design revision 8)" at the end.
- **writePaths**:
  - `odin/dashboard_scene/system_panel.odin`
  - `odin/dashboard_scene/system_panel_test.odin`
  - `odin/dashboard_scene/scene.odin`
  - `odin/dashboard_scene/scene_input.odin`
  - `odin/dashboard_scene/build.odin`
  - `odin/dashboard_scene/scene_test.odin` (only add a `#+test` first line; session 3)
  - `odin/dashboard_scene/state/state_test.odin` (only add a `#+test` first line; session 3)
  - `odin/dashboard_scene/state/compact_test.odin` (only add a `#+test` first line; session 3)
  - `odin/dashboard_scene/design.md`
  - `odin/dashboard_scene/tests.md`
  - `impl-plans/progress/plan-sysmon-dashboard-panel.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` (log root `L`; the only artifact root)
- **External generated root (not a repository path, so not in `writePaths`)**: `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel`. `.raven` is a symlink that resolves outside the working directory (plan-contract-validate round 1). README rule 3 and AGENTS.md authorize writing binaries and closure exports inside your own `G`.
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel"]`
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Render the btm-inspired System panel inside the `.System` section placed by `plan-sysmon-panel-order` (`Layout.sections[.System]`, `Layout.system`). It contains:
- two 60-second step-area graphs, CPU and Memory;
- wrapped per-core bars;
- a memory breakdown bar with legend rows;
- semi-transparent hover tooltips.

Rendering uses quads and labels only (existing `b_fill`/`rounded`/`panel_text`/`glass_panel`). There is no `dashboard_paint` or Gekko change.

Data arrives through `set_system`, which `plan-sysmon-resident-app` calls. Collapse uses the existing header button slot.

## 2. Non-goals and forbidden edits

- Never add a `Toolbar` enum value, and do not edit `toolbar.odin`. Protected `odin/resident_app/dashboard.odin` switches over `ds.Toolbar` completely. Collapse routing is in §4 (`scene_input.odin`).
- Do not edit `state/*` (owned by the panel-order plan, wave 1), `panels.odin`, `charts.odin` or `dashboard_paint`.
- Hover stays outside the reducer: no new `dst.Event` kinds and no `dst.State` fields.
- `scene.odin` is 809 lines. Add only fields and small hooks there; put everything else in `system_panel.odin`.

## 3. Contract (exact; `plan-sysmon-resident-app` depends on it)

```
set_system :: proc(s: ^Scene, f: ^sm.Frame) -> (changed: bool, err: Error)
system_toggle_count :: proc(s: ^Scene) -> u64   // increments on each System collapse click handled in on_pointer
Sys_Hover_Kind :: enum u8 { None, Cpu_Plot, Mem_Plot, Core, Mem_Segment }
```

`Scene` gains these non-reducer fields:
- `sys_frame: sm.Frame`, `sys_have: bool`;
- `sys_hover_kind: Sys_Hover_Kind`, `sys_hover_idx: int`;
- `sys_collapse_pressed: bool`, `sys_toggle_serial: u64`.

`set_system` semantics:
- nil, uninitialized or closed scene → `.Closed`. Busy → `.Busy`. Reentrancy is the same as the other mutators (see `set_refreshing`, `scene.odin:456`).
- Copy `f^` into `sys_frame` and set `sys_have = true`.
- Re-stage via `stage_and_commit(s, s.st, &s.src, s.reason)` only when all of these hold: resident, status Ready, `.System ∉ s.st.collapsed`, and `Layout.sections[.System]` intersects the viewport (the current `sy`). Only then return `changed = true`.
- On stage failure, restore the previous `sys_frame`/`sys_have` and return the error. The previous view stays committed.
- Not staged (collapsed, off-screen, not resident) → store the frame and return `changed = false, err = .None`.

## 4. File-level changes

- **`system_panel.odin`** (new). It contains:
  - `compose_system_panel(b: ^Builder)`, called from `build.odin` when `!b_collapsed(&b, .System)` and `sections[.System].w > 0`.
  - The header-only rendering when collapsed: title `System`, the same as Charts/Details at `panels.odin:252-260`.
  - Hit-test helpers `system_hit(s, x, y) -> (Sys_Hover_Kind, int)` and `system_collapse_slot(l)`, which returns `dst.collapse_slot(l.sections[.System])`.
  - `compose_system_tooltip(b)`.
  - Layout inside `l.system`: wide (`cw ≥ WIDE_W`) puts CPU in the left column and Memory in the right; narrow stacks them. Column parts are a 16 pt label, a 120 pt graph, an 8 pt gap and a 64 pt strip.
  - **Graph**:
    - 60 columns. Column `c` covers ages `[59-c, 60-c)` seconds, with `age = frame.now_ns - p.at_ns`.
    - Iterate `sm.history_at` from oldest to newest, so the newer point wins a shared column.
    - A present point draws a step-area quad (series tint, alpha 0x40) plus a 2 pt top edge. Absent or no point → gap.
    - Grid at 25/50/75 % and a `100%` axis label.
  - **Cores** (CPU column, 64 pt strip):
    - `per_row = max(1, (col_w+1)/3)`, `rows = ceil(ncores/per_row)`;
    - `bar_w = (col_w-(per_row-1))/per_row`, `row_h = (64-(rows-1)*2)/rows`;
    - draw every core `0..ncores-1`; skip a core whose `core_present` is false.
  - **Memory**: one stacked bar (App, Wired, Compressed, Cached, Free), then these legend rows:
    - `Used 11.2 / 32.0 GB (35%) · Available 20.8 GB`
    - `App … · Wired … · Compressed …`
    - `Active … · Cached …`
    - `Swap 0.5 / 2.0 GB`, or `Swap unavailable`.
  - **Header right**: `CPU 23%  Memory 35%`. CPU line: `user 15% · sys 8% · nice 0% · idle 77%`.
  - **Placeholders**: no frame → `Waiting for first sample…`; CPU absent → `CPU —`.
  - **Tooltip**: a card in the `compose_hover_tooltip` style (`charts.odin:416`), drawn last and clamped to the viewport.
    - Plot column with a point: `-Ns`, `CPU 23% (user 15% · sys 8% · nice 0% · idle 77%)` and `Memory 35% · 11.2 / 32.0 GB`, all from **that point**. A series absent in that point shows `—`.
    - Gap column: `-Ns · no sample`.
    - Core: `Core 3 · 45%` (current frame).
    - Memory segment: `Wired · 2.0 GB · 6%` (current frame).
  - GB formatting: GiB tenths, the same formula as tray (`(bytes*10 + 2^29) >> 30` in `u128`).
- **`scene.odin`**:
  - Import `sm "../sys_metrics"` and add the §3 fields.
  - Add `set_system` and `system_toggle_count`, or put them in `system_panel.odin`, which is preferred.
  - Clear `sys_hover_*` wherever `subday_hover_active = false` is cleared today (scene.odin:425, 450, 504, 643, 719).
  - Extract the body of `toggle_panel` after its guards into `@(private) toggle_panel_commit(s, panel) -> Error`. `toggle_panel` keeps its guards and calls it.
- **`scene_input.odin`** (`on_pointer`, next to the `subday_hover` block at :154-168):
  - On Move/Enter/Down: compute `system_hit`. If kind or index changed, update the fields and mark the frame for re-stage, the same way as `sub_changed`. Leave or a miss clears them.
  - **System collapse click** (contract, SYSMON-PLAN-02). Protected `dashboard.odin` repaints only through `hook_outcome` (`dashboard.odin:193-216`), and only when the returned `out.changed` is true (which sets `a.mb.changed`). `resident_app` cannot cover for a missed repaint: `set_system` does not stage while `.System` is collapsed. So:
    1. **Before dispatch.**
       - On `.Down` inside `system_collapse_slot` (resident, status Ready): set `sys_collapse_pressed = true`, and neutralise the reducer event with `ev.target = {}` and `ev.panel = .None`. No provider, plot or day press and no drag may start. `panel_hit` already excludes the collapse slot from drags; keep that and assert it.
       - On `.Up` with `sys_collapse_pressed` and the pointer still inside the slot: neutralise `ev` the same way and remember `sys_click := true`.
       - Any other Up, a Leave, or an Up outside the slot clears `sys_collapse_pressed` without toggling.
    2. **Dispatch.** Call the existing `out, err := dispatch(s, ev)`. If `err != .None`, return as today; no toggle and no serial change.
    3. **After dispatch.** Follow the `sub_changed`/`kf_changed` block pattern at `scene_input.odin:182-188`. If `sys_click`, clear `sys_collapse_pressed`, then call `toggle_panel_commit(s, .System)`. `dispatch` has returned and released `s.busy`. `toggle_panel_commit` sets and releases `s.busy` itself, as `toggle_panel` does at `scene.odin:434-435`. Re-check the `toggle_panel` guards (resident, Ready, not busy) first.
       - **Success**: set `out.changed = true` and increment `sys_toggle_serial`. If the hover state also changed, the toggle's commit already restaged, so skip the extra `stage_and_commit`.
       - **Error**: return `({}, e)`. `sys_toggle_serial` and `s.st.collapsed` stay unchanged and the previous committed view remains. `toggle_panel_commit` only assigns `s.st = cand` after a successful `stage_and_commit`.
- **`build.odin`**: in the Normal branch call `compose_system_panel(&b)` after the Detail block (`build.odin:523-526`). If resident and `.System` is not collapsed, call `compose_system_tooltip(&b)` after `compose_hover_tooltip`. In Empty mode System is not shown, per layout `shown()`.
- **`design.md` / `tests.md`**: describe the panel, the hover fields, `set_system`, the collapse routing without a Toolbar value (with the reason), and the quad budget of about 410 quads and ≤ 26 labels.

## 5. Patterns to imitate

- Hover outside the reducer: `subday_hover_*` in `scene.odin:57-59` and `scene_input.odin:154-168`; tooltip `compose_hover_tooltip` at `charts.odin:416-…`.
- Panel chrome: `glass_panel`, `panel_text`, `b_fill`, `rounded` in `panels.odin`/`build.odin`.
- Mutator guard and rollback: `set_refreshing` and `toggle_panel` at `scene.odin:430-475`.

## 6. Pitfalls

- Column age uses `frame.now_ns`, not the newest point's time. A point aged exactly 60 s or more is not drawn.
- With 128 cores at the narrowest resident content (col_w ≈ 256 − 32), `per_row = 75`, so 2 rows. Never drop cores. Hit rectangles must be ≥ 2×20 pt.
- A historical tooltip must read `mem_used`/`mem_total` from the hovered point, even when the current frame differs.
- Stay inside `MAX_QUADS`/`MAX_LABELS`. Use the existing degradation path; never allocate per frame beyond the builder buffers.
- Calling the public `toggle_panel` from inside `on_pointer` while busy returns `.Busy`. Use the extracted helper.
- Do not re-stage on hover when the hover state did not change, so the frame is not invalidated every Move.

## 7. Tests (`system_panel_test.odin`): situation → expected

- `set_system` on a Live resident scene with System expanded and on screen → `changed = true`, frame copied. While collapsed → `changed = false`, frame stored, and the panel shows the new data after expanding.
- `set_system` with a forced stage failure (use the existing failure-injection pattern in `scene_test.odin`) → error returned, previous frame retained.
- Busy → `.Busy`; closed → `.Closed`.
- Panel heights: wide 266, narrow 474, collapsed `COLLAPSED_H` (via layout).
- 128 cores at the minimum resident width → 128 core quads, each hit rect ≥ 2×20; `system_hit` on each bar returns `(.Core, k)`.
- Graph: history with a 3 s gap → gap columns at the right ages; a point aged 59.5 s → column 0; aged 60 s → not drawn.
- Hover tooltip on a historical column whose point has `mem_used` different from the frame → tooltip text uses the point's value. Gap column → `-Ns · no sample`.
- Collapse click: Down then Up on the System collapse slot →
  - the Up returns `out.changed == true` and `err == .None`;
  - `.System in observe().state.collapsed`, and the re-laid-out `sections[.System].h == COLLAPSED_H-16`;
  - `system_toggle_count` +1;
  - after the Down, `observe().state.drag.source == .None` and `state.press.valid == false`.
- A second click expands it again: `out.changed == true`, count +2.
- Down in the slot then Up outside → no toggle, `system_toggle_count` and `state.collapsed` unchanged, and `sys_collapse_pressed` cleared. `out` reflects only the reducer's handling of that Up.
- Stage failure during the toggle (the existing failure-injection pattern in `scene_test.odin`) → the Up returns the error; `system_toggle_count` and `state.collapsed` are unchanged; the previous frame is still observed.
- Quad budget: a full frame plus a tooltip stays ≤ 450 System quads and ≤ 26 System labels.
- Empty mode → no System quads.

## 8. Verification (foreground; exit code and log path for each)

`G` = `.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` (binaries and closure exports). `L` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` (logs). The session-3 amendment's verification list is authoritative. Commands 1–7 below remain part of it.

1. `odin check odin/dashboard_scene -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/dashboard_scene -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/dashboard_scene_test` → exit 0, with all existing tests passing.
3. `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0. The protected `dashboard.odin` still compiles.
4. Plan-local dependency closure (README rule 10): tag `scene`, package `odin/dashboard_scene`, collection flag `-collection:gekko=vendor/gekko`, rules `-odin/sys_metrics/darwin` → `ok`. Do not add a `+` rule. `python3 -B odin/dashboard_scene/check.py` writes `.raven/dashboard-scene.<random>/` and `.raven/dashboard-scene-check.log`, so it runs only in the Reconcile stage after wave 2, together with `mise run verify:dashboard-panels`.
Command 3 compiles `odin/resident_app`, which wave-2 sibling `plan-sysmon-resident-contract` is editing. Apply README rule 9 if every diagnostic points into that plan's files.

5. `python3 -B .agents/odin-safety/check.py odin/dashboard_scene/system_panel.odin odin/dashboard_scene/system_panel_test.odin odin/dashboard_scene/scene.odin odin/dashboard_scene/scene_input.odin odin/dashboard_scene/build.odin` → exit 0. The repo-wide check runs at reconcile.
6. `wc -l odin/dashboard_scene/scene.odin odin/dashboard_scene/system_panel.odin odin/dashboard_scene/build.odin odin/dashboard_scene/scene_input.odin` → each < 1000.
7. `git diff --stat -- odin/dashboard_scene/toolbar.odin` → empty. `shasum -a 256 odin/resident_app/dashboard.odin` → equal to the hash recorded at plan start. That file carries pre-existing modifications, so its `git diff` is never empty.

## 9. Done criteria

- §3 names are exact.
- Commands 1–7 pass, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/`.
- No reducer, `dst.State` or Toolbar changes.
- The progress log is complete.
- `python3 -B odin/dashboard_scene/check.py` and `mise run verify:dashboard-panels` pass in the Reconcile stage after wave 2. A failure comes back to this plan for serial repair.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Trigger**: this wave-2 plan has not been dispatched yet, but it had the same defect that blocked wave 1. Its test wrote `.raven/sysmon/dashboard_scene_test`, and `odin/dashboard_scene/check.py` writes `.raven/dashboard-scene.<random>/` and `.raven/dashboard-scene-check.log`, while `artifactRoots` was empty.
- **Decision**:
  - Declare the bounded artifact root `tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel`. It is in `writePaths` and is the only `artifactRoots` entry.
  - The test binary and logs go there.
  - `dashboard_scene/check.py` moves to the README Reconcile stage (after wave 2). It is replaced per plan by the README rule 10 closure export (no `odin/sys_metrics/darwin`) under `R`.
  - The §4 out.changed collapse contract and its §7 assertions are unchanged and still run in command 2.
  - Command 7 is corrected. The protected `dashboard.odin` has pre-existing modifications, so it is checked by SHA-256 equality with the start-of-plan hash instead of an empty `git diff`.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and the §7 tests.

## Amendment 2026-12-27 (design revision 4, session 2, round 2)

- `dependsOn` drops `plan-sysmon-panel-order`. The 5-panel order is committed in HEAD `350bb50` and is an accepted dependency, so the effective dependsOn is `["plan-sysmon-core"]`.
- New wave-2 sibling overlap (README rule 9): `odin check odin/resident_app` also compiles `odin/tray_model`, which `plan-menubar-remaining-rate` is editing in the same wave.
- Evidence goes only under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/`; `target/` is never used. Everything else is unchanged.

## Amendment 2026-12-27 (session 3, design revision 8)

Source: design revision 8, accepted by Step 3 comm-000112. This section overrides any earlier text it contradicts.

- **Wave and dependencies.**
  - Session-3 wave 1, `dependsOn: []`. Core and panel-order are committed accepted dependencies.
  - Wave-1 sibling: `plan-sysmon-tray-model`. Command 3 (`odin check odin/resident_app`) compiles `odin/tray_model`. Diagnostics only in tray-model's files are `blocked-by-sibling plan-sysmon-tray-model` (README rule 9).
  - The resident-contract sibling overlap from session 2 no longer applies, because that plan is committed.
- **Finish, do not recreate, the HEAD `2406274` scaffolding.** Read each file fresh and keep committed names.
  - Already present, keep them:
    - `set_system` and `system_toggle_count` (in `system_panel.odin`);
    - `Sys_Hover_Kind` and every §3 `Scene` field;
    - `toggle_panel_commit`, and the hover clears at `scene.odin:434/465/520/660/737`;
    - the collapse press and click routing (`scene_input.odin:171–192`);
    - `compose_system_panel` with the two 60-column graphs (`sys_graph`), called from `build.odin:527`;
    - tests `test_system_frame_guards_and_copy` and `test_system_collapse_pointer_roundtrip`.
  - Remaining work, in `system_panel.odin` unless stated:
    - per-core bars (§4 "Cores");
    - the memory stacked bar and legend under the §9.2.1 rule below;
    - header right text and the CPU line;
    - placeholders;
    - `system_hit` and `system_collapse_slot`;
    - hover hit-testing in `on_pointer` (`scene_input.odin`, next to the existing `subday_hover` block);
    - `compose_system_tooltip` and its call in `build.odin`;
    - grid lines and the `100%` label;
    - every §7 test not yet present;
    - `design.md` and `tests.md`.
  - If a committed name differs from §3, keep the committed name and log it as drift.
- **Memory bar (design §9.2.1, SYS-DES-14; replaces the §4 "Memory" bar sizing).** One `@(private)` edge helper, called by both the draw path and `system_hit`, computes the segments from the frame's `sm.Mem`. It runs only when `present` (`0 < T ≤ 2^50`):
  - `T = total`, `U = used`, `A = available`, all from `sm.Mem` (never recomputed);
  - `App' = min(app, U)`, `Wired' = min(wired, U − App')`, `Compressed' = U − App' − Wired'`;
  - `Cached' = min(cached, A)`, `Free' = A − Cached'`.

  Pin this signature:
  ```
  mem_segment_edges :: proc(m: ^sm.Mem, x, w: i32) -> (edges: [6]i32)  // edges[k] = x + i32((u128(w) * u128(P_k)) / u128(T))
  ```
  `P_k` is the prefix sum of the first `k` bounded segments. `edges[0] == x` and `edges[5] == x + w`, and the edges are monotone.
  - Segment `k` covers `[edges[k], edges[k+1])`, so a boundary pixel belongs to the right-hand segment. A zero-width segment is neither painted nor hoverable.
  - The tooltip `Wired · 2.0 GB · 6%` uses the bounded value and `(bytes*100 + T/2)/T`. The legend rows keep the raw `sm.Mem` values.

  Pitfalls:
  - Never compute `w*P_k` in `i32`/`u64` without `u128`.
  - Never let hover pick a segment by searching raw values.
  - Never paint outside `[x, x+w)`.
  - Never change `sys_metrics` accounting.
- **New tests in `system_panel_test.odin` (situation → expected), added to §7:**
  - (a) total 32.0, App 8.1, Wired 2.0, Compressed 1.1, Cached 4.3 GiB (byte values `= tenths * 2^30 / 10`) → bounded segments 8.1/2.0/1.1/4.3/16.5 GiB, summing to `total`.
  - (b) total 32, used 30, available 2, cached 10 GiB → Cached' 2 and Free' 0. Free has zero width, and hover at its would-be position selects nothing (`.None`, or the right-hand painted neighbour per half-open ranges).
  - (c) App 20, Wired 10, Compressed 8, total 32 GiB → 20/10/2/0/0.
  - In (a)–(c): every painted memory quad lies inside the bar rectangle; hover at each edge pixel selects the right-hand painted segment; hover over every painted pixel selects the segment painted there; `edges[0] == x`, `edges[5] == x + w`, and the edges are monotone.
  - Legend text for (a) shows the raw values, and the tooltip for Cached in (b) shows `2.0 GB`.
- **`#+test` tags (design §10, SYS-DES-12).** Before the first edit, run the baseline (commands B1 and B2 below) on the untouched tree and record both `Finished N tests` counts. Then add exactly one first line `#+test` above `package …` in `odin/dashboard_scene/scene_test.odin`, `odin/dashboard_scene/state/state_test.odin` and `odin/dashboard_scene/state/compact_test.odin`, and change nothing else in them. After all edits:
  - the state count must equal its baseline;
  - the scene count must equal its baseline plus the number of new `@(test)` procedures this plan added to `system_panel_test.odin`.

  `state/*` production files stay untouched.
- **Outputs (README rule 3).** `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` holds binaries and `G/deps-scene/`. `L = tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` holds logs.
- **Verification (complete list, foreground; full output to `L/<step>.log`, with exit status and log path in the progress log):**
  0. `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel`; `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel`; `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` → exit 0. The worker creates its own `G` (blocked-wave round 1 amendment); only a failing `mkdir -p` triggers the fallback at the end of this file. Record `shasum -a 256 odin/resident_app/dashboard.odin`.
  - B1 (baseline, before edits): `odin test odin/dashboard_scene -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/dashboard_scene_baseline` → record N_scene (`L/scene_baseline.log`).
  - B2 (baseline): `odin test odin/dashboard_scene/state -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/dashboard_state_baseline` → record N_state (`L/state_baseline.log`).
  1. `odin check odin/dashboard_scene -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
  2. `odin test odin/dashboard_scene -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/dashboard_scene_test` → exit 0, count = N_scene + new tests.
  2b. `odin test odin/dashboard_scene/state -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/dashboard_state_test` → exit 0, count = N_state.
  3. `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0 (rule 9 for tray-model diagnostics).
  4. Rule-10 closure, tag `scene`, package `odin/dashboard_scene`, flag `-collection:gekko=vendor/gekko`, rules `-odin/sys_metrics/darwin` → `ok`. The export goes to `G/deps-scene/`, and the checker rejects any `*_test.odin`, which is why the tags matter.
  5. `python3 -B .agents/odin-safety/check.py odin/dashboard_scene/system_panel.odin odin/dashboard_scene/system_panel_test.odin odin/dashboard_scene/scene.odin odin/dashboard_scene/scene_input.odin odin/dashboard_scene/build.odin` → exit 0.
  6. `wc -l odin/dashboard_scene/scene.odin odin/dashboard_scene/system_panel.odin odin/dashboard_scene/build.odin odin/dashboard_scene/scene_input.odin` → each < 1000.
  7. `git diff --stat -- odin/dashboard_scene/toolbar.odin odin/dashboard_scene/state/reducer.odin odin/dashboard_scene/state/layout.odin odin/dashboard_scene/state/geometry.odin odin/dashboard_scene/state/compact.odin` → empty. `shasum -a 256 odin/resident_app/dashboard.odin` → equal to the command-0 hash.
  8. `head -1 odin/dashboard_scene/scene_test.odin odin/dashboard_scene/state/state_test.odin odin/dashboard_scene/state/compact_test.odin` → each `#+test`. `grep -c "mem_segment_edges" odin/dashboard_scene/system_panel.odin` → ≥ 3 (definition, draw, hit).
- **Reconcile after wave 1 (not run by the worker):** `mise run verify:dashboard-panels` (includes `python -B odin/dashboard_scene/check.py` at `mise.toml:268`), the `deps.py` gate `dashboard_scene`, and the design-check replay with the §12.3 `seg-*` lines. It is rerun after waves 2 and 3. A failure comes back here.
- **Non-goals added:** no Lean or Quint proof in the repository for this UI wrapper (the §12.3 scratch model is a design check run in Reconcile); no `mise.toml` or driver edit; no `odin/tray_model` edit.
- **Done criteria (mechanical):** commands 0–8 and B1/B2 meet their expectations; the progress log lists the baseline and after counts and the hashes; nothing outside `writePaths` changed; nothing is staged.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Scope**: session 3, comm-000128. This is separate from the session-1 round-1 amendment above, and it takes precedence over any earlier readiness rule for `G`.
- **Blocker decided** (implementation-wave-outcome comm-000128, checkpoint `e3823fd`): wave 1 stopped at `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` (exit 1, log `tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/generated-root-check.log`). The orchestrator ran no pre-wave Reconcile, so the baselines B1/B2 had no output directory. No source file was edited.
- **Decision (additive readiness rule, no redesign):** the worker owns creation of its own `G`. Command 0 is now `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel`; `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel`; `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` → exit 0; record `shasum -a 256 odin/resident_app/dashboard.odin`. A missing `G` is never a stop condition. The parent `.raven/sysmon-cpu-mem-20261227` exists.
- **Fallback (only if `mkdir -p G` exits nonzero):** use `G' = tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/bin` (`mkdir -p` it). Replace `.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel` with `G'` in B1, B2 and every later `-out:`, `deps-scene` and closure-checker path. Record `generated-root-fallback: <mkdir exit status>` in the progress log and continue. `G'` lies inside the declared artifact root `L`. Reconcile reruns the gates with the real `G`.
- **Unchanged:** `writePaths`, `sharedPaths`, `sharedPathNotes`, `artifactRoots`, `dependsOn: []`, the memory-bar rule, the tests and the done criteria. B1/B2 still run before any edit. Keep the earlier blocked entry in `impl-plans/progress/plan-sysmon-dashboard-panel.md` and append below it.
