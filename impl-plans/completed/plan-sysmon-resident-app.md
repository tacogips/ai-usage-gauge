# Implementation Plan: `plan-sysmon-resident-app`

- **planId**: `plan-sysmon-resident-app`
- **planPath**: `impl-plans/active/plan-sysmon-resident-app.md`
- **wave / dependsOn**: session-3 wave 3, `["plan-sysmon-dashboard-panel", "plan-sysmon-tray-host", "plan-menubar-remaining-rate"]`. `plan-sysmon-tray-model` is reached transitively. `plan-sysmon-policy-guard` (commit `350bb50`) and `plan-sysmon-resident-contract` (HEAD `2406274`) are committed accepted dependencies. Wave-3 sibling: `plan-sysmon-gauge-app`. The end-of-file session-3 amendment overrides outputs and gates.
- **designReference**: `design-docs/specs/design-system-monitor.md` §2 data flow, §5 (`system_panel_wanted`), §7, §8.1, §8.3, §9.4, §10 ("resident_app"), §12 guard coverage, D2, D3, D8; user-QA Q2
- **writePaths**:
  - `odin/resident_app/system.odin`
  - `odin/resident_app/system_test.odin`
  - `odin/resident_app/system_settings_test.odin`
  - `odin/resident_app/app.odin`
  - `odin/resident_app/tray.odin`
  - `odin/resident_app/usage.odin`
  - `odin/resident_app/settings.odin`
  - `odin/resident_app/settings_layout.odin` (added by the session-4 round-1 checkpoint amendment at end of file; `settings_chrome` only)
  - `odin/resident_app/system_ids_test.odin`
  - `odin/resident_app/settings_test.odin`
  - `odin/resident_app/usage_keyboard_test.odin`
  - `odin/resident_app/settings_visual_test.odin`
  - `odin/resident_app/settings_geometry_replay_test.odin`
  - `odin/resident_app/check.py`
  - `odin/resident_app/design.md`
  - `odin/resident_app/tests.md`
  - `impl-plans/progress/plan-sysmon-resident-app.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app` (log root `L`; the only artifact root)
- **External generated root (not a repository path, so not in `writePaths`)**: `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app`. `.raven` is a symlink that resolves outside the working directory (plan-contract-validate round 1). README rule 3 and AGENTS.md authorize writing binaries and closure exports inside your own `G`.
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app"]`
- **sharedPathNotes**:
  - `odin/resident_app/settings_test.odin`, `odin/resident_app/usage_keyboard_test.odin`, `odin/resident_app/settings_visual_test.odin` and `odin/resident_app/settings_geometry_replay_test.odin`: update only expectations changed by the two new Settings rows (help-text position, Tab sequence, label count). Never weaken unrelated assertions.
  - `odin/resident_app/system_ids_test.odin`: replace the temporary `usage_bounds == {}` assertion from the contract plan with the real geometry assertions.
  - `odin/resident_app/check.py`: touch it only if the mirror or closure checks need the new `system.odin` or its test files listed; otherwise leave it unchanged.
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Wire system frames through `resident_app`:
1. `do_next` keeps the latest frame and the mask from `Input`.
2. It derives a validated `tm.System_Input`.
3. Every authoritative tray update carries that input.
4. When only the system view changed, a guarded correction (`pol.system_correct_allowed`) re-submits it.
5. The live dashboard scene receives frames through `ds.set_system`.
6. The System collapse state persists into `view_state`.
7. Settings → Menu bar shows the CPU and Memory rows and routes them through the preserved key and pointer paths.

The Quint model in `.riela/design-check/system_monitor_design.qnt` (`correctionSafe`, `gateTest`) passed review (comm-000008). Production must implement that guard exactly.

## 2. Non-goals and forbidden edits

- **Never edit** `odin/resident_app/dashboard.odin`, `dashboard_surface_live_test.odin` or `dashboard_test_hooks.odin`. The keyboard path reaches the new IDs through symbolic `USAGE_BACK` (design §7), and scene seeding goes through `sync_system`.
- No new `pol.Op`, no new `Change` bit, no `ds.Toolbar` value.
- Do not edit `types.odin`; the contract plan already added the fields. If a field is missing, log it as drift and stop.
- `app.odin` is 964 lines. Add ≤ 20 lines there: one `system: System_Scope` field in `Scope`, the hook calls and the `panel_changed` comparison. All logic goes in `system.odin`.

## 3. Contract (internal; exact names)

In `system.odin`:
```
System_Scope :: struct {
	frame: sm.Frame, have_frame: bool, mask: u8,
	tray: tm.System_Input, submitted: tm.System_Input,
	pushed_attempt, pushed_seq, toggle_seen: u64,
}
system_tray_of :: proc(f: ^sm.Frame, have: bool, mask: u8) -> tm.System_Input
system_take_input :: proc(sc: ^Scope, in_: ^Input)   // called from do_next
system_panel_wanted :: proc(sc: ^Scope) -> bool       // used by view_of
sync_system :: proc(sc: ^Scope)                       // called from ordinary_turn after sync_dashboard_spinner
```

`system_tray_of`:
- Percentages use `(p + 5) / 10` (permille → %).
- `strip = (mask>>1 & 1) | (mask>>2 & 1)<<1 | (mask>>4 & 1)<<2 | (mask>>5 & 1)<<3`, i.e. CPU icon, CPU value, Mem icon, Mem value.
- `rows = (mask & 1) | (mask>>3 & 1)<<1`.
- Copy present flags and bytes. If the result fails `tm.system_input_valid`, return a value with the same `strip`/`rows` and every payload absent. Never submit an invalid value.

## 4. File-level changes

- **`app.odin`**:
  - `Scope.system: System_Scope`.
  - In `do_next`, after `in_ := sc.cfg.next(...)`, call `system_take_input(sc, &in_)`. It copies `in_.system^` when non-nil, copies `in_.system_mask`, and recomputes `sc.system.tray`.
  - `view_of` sets `system_panel_wanted = system_panel_wanted(sc)`. That is true iff phase is Live, the attempt is non-nil and `scene_ready`, `!mb.closed`, Settings is not active (`!panel_active_now`), and `.System ∉ ds.observe(&a.sc).state.collapsed`.
  - `ordinary_turn`: after `sync_dashboard_spinner(sc)` (inside the same `!sc.s.quitting` block), call `sync_system(sc)`.
  - `panel_changed` also compares `system_mask`.
- **`tray.odin`**:
  - `tray_input :: proc(sc: ^Scope, s: ^Snapshot, open: bool) -> tm.Input` sets `in_.system = sc.system.tray`.
  - Update both call sites in `app.odin` (`do_update` :253, `do_correct` :291).
  - After the model accepts an update or correction (the existing success path), record `sc.system.submitted = in_.system`. On rejection, leave it unchanged.
- **`system.odin`**, `sync_system(sc)` runs in this order:
  1. **Tray**: if `sc.system.tray != sc.system.submitted && pol.system_correct_allowed(sc.s)`, call `do_correct(sc, sc.s.model_toggle, 0)`. A replacement failure leaves the host behind and resync follows, as today.
  2. **Scene**: if Live, attempt `scene_ready`, not closed or faulted, Settings inactive, `have_frame`, and (`frame.seq != pushed_seq || attempt serial != pushed_attempt`): call `ds.set_system(&a.sc, &sc.system.frame)`. On `err == .None` record `pushed_seq`/`pushed_attempt`. If `changed`, call `win.request_display(a.win)`. This also seeds a newly opened window. Copy the guard style of `sync_dashboard_spinner` (`app.odin:689-704`).
  3. **Collapse persistence**: if `ds.system_toggle_count(&a.sc) != toggle_seen`, set `toggle_seen` and copy `.System` membership from `ds.observe(&a.sc).state.collapsed` into `sc.view_state.collapsed`. If `!view_state.valid`, initialise it the way `toggle_collapsed` does (`dashboard_content.odin:130-139`). On a new attempt, reset `toggle_seen` to the scene's current count, without copying.
- **`usage.odin`** (Settings geometry and routing, design §7):
  - `usage_bounds`: remove the temporary `{}` return. System IDs use rows `len(USAGE_ROWS)+2` (CPU) and `+3` (Memory), with column = `system_cell` col and the **unchanged** pitch formula. `y+pitch-2 > h` returns `{}`.
  - `usage_hit` open-page loop: after `1..USAGE_BUDGET_PERCENT`, also scan `SYSTEM_CPU_MENU..SYSTEM_MEM_VALUE`, skipping zero-width rectangles.
  - Add `system_on(p, id) -> bool`, i.e. `p.system_mask & system_bit(id) != 0`.
- **`settings.odin`**:
  - Draw the two rows below the All/None row. Labels are `CPU` and `Memory`, with the same column titles as the vendor rows: `Visible`/`Icon`/`Icon + value`, and "Included with value" when the value is on and the icon is off.
  - Draw with the same cell drawing as `settings.odin:182-200`, reading `system_on`.
  - Move the help text (`settings.odin:204-206`) below the last visible system row.
  - Skip hidden rows (zero bounds).
- **`design.md` / `tests.md`**: describe the data flow, `System_Scope`, the guard, correction ordering, the scene push rule, collapse persistence without a Toolbar value, and the Settings rows and IDs.

## 5. Patterns to imitate

- `sync_dashboard_spinner` (`app.odin:689-704`) for guarded scene pushes plus `request_display`.
- `do_correct` (`app.odin:290`) and the `.Correct` feed for corrections.
- `toggle_collapsed` (`dashboard_content.odin:130-139`) for `view_state.collapsed` updates.
- Vendor cell drawing and usage geometry: `settings.odin:182-206`, `usage.odin:170-214`.

## 6. Pitfalls

- **Ordering**: the tray poll in `ordinary_turn` runs before `do_next` and `sync_system`. Never move it. A stale queued click must still be rejected (existing token checks).
- Never call `do_correct` while `candidate != 0` or `model_prefs_dirty`. The guard covers this; do not bypass it "to be quick".
- `system.submitted` changes only on model acceptance, not on submission. Otherwise a rejected correction would never retry.
- `Input.system` is borrowed: copy the frame before `do_next` returns. Never keep the pointer.
- A Settings row is hidden at the 300×320 minimum (Memory). Hidden means zero bounds: not painted, not hit, skipped by Tab.
- Existing controls must keep their exact bounds. Assert this against a table captured before editing.
- `toggle_usage` in gauge_app handles activation (gauge-app plan). This package only reports the key or pointer through the existing paths.

## 7. Tests: situation → expected

`system_test.odin`:
- `system_tray_of`:
  - mask `0b001001` → `rows = 0b11`, `strip = 0`;
  - mask `0b110110` → `strip = 0xF`;
  - permille 234 → 23 %, 235 → 24 %;
  - invalid bytes (`used > total`) → memory payload absent.
- Correction guard table using real `Scope` fixtures (the pattern in `tray_routing_test.odin`):
  - `tray ≠ submitted` with the guard true → exactly one correction carrying the new system value;
  - `model_prefs_dirty` → none, and the next authoritative update carries the system value;
  - `candidate != 0` → none;
  - `host_behind` → none;
  - quitting → none.
- A snapshot update (`do_update`) carries `sc.system.tray`.
- A same-turn tray click is routed before the correction.
- `set_system` push: Live and expanded → called once per new `seq`; reopen (new attempt) → pushed again with the same `seq`; collapsed → still called, `changed = false`, no `request_display`.
- Collapse persistence and repaint: simulate a System collapse click (`ds.on_pointer` Down/Up on `dst.collapse_slot(layout.sections[.System])`) →
  - the Up returns `out.changed == true` and `err == .None`. This is the signal protected `hook_outcome` (`dashboard.odin:193-216`) turns into `a.mb.changed`.
  - Pass that outcome to the package-level `hook_outcome(a, out, err, .Input)` (`dashboard.odin:193`; call it only, never edit it) on the attempt fixture used by existing resident tests → `a.mb.changed == true`. No current test calls `h_pointer` directly, so do not depend on it.
  - After `sync_system`, `.System in sc.view_state.collapsed`.
  - A second click → `out.changed == true` and `.System` is cleared from `view_state.collapsed`.
- `system_panel_wanted`: false when Settings is active, when `.System` is collapsed, or when not Live; true otherwise.

`system_settings_test.odin`:
- Geometry at 960×720: both rows visible, and every pre-existing control keeps its exact bounds. At 300×320 the Memory row is `{}` and the CPU row is visible or hidden per the formula (assert the computed value).
- `usage_hit` on each visible system cell → that ID.
- Keyboard at 960×720, with the preserved `h_key` driven through the existing test harness (the pattern in `usage_keyboard_test.odin`):
  - from Show/Hide all, Tab visits CPU Menu → CPU Icon → CPU Value → Mem Menu → Mem Icon → Mem Value → Back;
  - Shift-Tab reverses;
  - at 300×320, Tab skips the hidden Memory row;
  - Space/Return produce a `Panel_Key` only for the submitted visible focus;
  - a queued Tab followed by Space is inert.
- Drawing: labels `CPU`/`Memory` and the help text below the last visible system row.

## 8. Verification (foreground; exit code and log path for each)

`G` = `.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app` (binaries, `G/deps-resident/`). `L` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app` (logs). Run `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app`, `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app` and `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app` first (the worker creates its own `G`; see the blocked-wave round-1 amendment).

1. `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. **Superseded by the session-3 amendment, command 2.** A full `odin test odin/resident_app` is never a gate, because it would run the unguarded protected `dashboard_surface_live`. Use the focused, AppKit-flagged command there.
3. `odin test odin/resident_app/policy -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/resident_policy_test` → exit 0.
4. Output-free and plan-local replacements for `mise run verify:resident-app`. That task depends on `build:port-raven` and the Raven-home `verify:ui-boundary`/`verify:settings-gesture` tasks, so it runs in the Reconcile stage after wave 3, covering mirror, closure, replay and ui-boundary. Run:
   - `python3 -B -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" odin/resident_app/check.py` → exit 0 (only if you edited it).
   - Plan-local dependency closure (README rule 10): tag `resident`, package `odin/resident_app`, collection flag `-collection:gekko=vendor/gekko`, rules `-odin/sys_metrics/darwin` → `ok`.
5. `python3 -B .agents/odin-safety/check.py odin/resident_app/system.odin odin/resident_app/system_test.odin odin/resident_app/system_settings_test.odin odin/resident_app/app.odin odin/resident_app/tray.odin odin/resident_app/usage.odin odin/resident_app/settings.odin odin/resident_app/system_ids_test.odin` → exit 0. The repo-wide check runs at reconcile.

Commands 1 and 2 compile packages that wave-3 sibling `plan-sysmon-gauge-app` may be editing at the same time; `resident_app` imports nothing from `gauge_app`, but shared `sys_metrics` types may change shape. At reconcile, `mise run verify:resident-app` also builds `gauge_app/app` paths. Apply README rule 9 to failures that point only into that plan's files.
6. `wc -l odin/resident_app/app.odin odin/resident_app/system.odin odin/resident_app/usage.odin odin/resident_app/settings.odin` → each < 1000.
7. `git diff --stat -- odin/resident_app/dashboard.odin odin/resident_app/dashboard_surface_live_test.odin odin/resident_app/dashboard_test_hooks.odin` → shows only the pre-existing modifications and no new hunks. Compare with the SHA-256 recorded at start; it must be unchanged.

## 9. Done criteria

- §3 names are exact.
- Commands 1–7 pass, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/`.
- The protected files' hashes are unchanged.
- The progress log is complete.
- `mise run verify:resident-app` passes in the Reconcile stage after wave 3, followed by `mise run test`. A failure comes back to this plan for serial repair.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Trigger**: this wave-3 plan has not been dispatched yet, but it had the same defect that blocked wave 1. Its tests wrote under `.raven/sysmon/`, and `mise run verify:resident-app` depends on `build:port-raven` (`.raven/raven`) and Raven-home tasks, while `artifactRoots` was empty.
- **Decision**:
  - Declare the bounded artifact root `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app`. It is in `writePaths` and is the only `artifactRoots` entry.
  - Both test binaries and logs go there.
  - `mise run verify:resident-app` moves to the README Reconcile stage (after wave 3). It is replaced per plan by a syntax check of `check.py` and a README rule 10 closure export under `R`.
  - The SYSMON-PLAN-02 `hook_outcome`/`a.mb.changed` assertion in §7 is unchanged and still runs in command 2.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and the §7 tests.

## Amendment 2026-12-27 (design revision 4, session 2, round 2)

- **Source**: design-system-monitor.md revision 4 §8.4 and §11 (accepted by Step 3, comm-000063).
- **Decision**:
  - `dependsOn` drops `plan-sysmon-policy-guard`, because `pol.system_correct_allowed` is committed in HEAD `350bb50` and is an accepted dependency.
  - `dependsOn` adds `plan-menubar-remaining-rate`, because this plan's tests compile `odin/tray_model`, which that wave-2 plan edits.
  - The AI-usage strip now shows remaining percent (design §8.4). Nothing in this plan changes for it. Do not touch provider strip semantics; `system_tray` and the CPU/Memory items keep utilization.
  - Evidence goes only under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/`; `target/` is never used.
- **Unchanged**: planId, wave 3, `writePaths`, the §3 contract, tests and commands.

## Amendment 2026-12-27 (session 3, design revision 8)

Source: design revision 8 §1, §8.3, §9.4, §10 (`resident_app` test policy, `#+test` ownership, output roots) and §11, accepted by Step 3 comm-000112. This section overrides any earlier text it contradicts.

- **Wave and dependencies.**
  - Session-3 wave 3, `dependsOn: ["plan-sysmon-dashboard-panel", "plan-sysmon-tray-host", "plan-menubar-remaining-rate"]`.
  - Resident-contract and policy-guard are committed. Their names exist at HEAD: `ra.Input.system`/`system_mask`, `View.system_panel_wanted`, the six system IDs with `USAGE_BACK = USAGE_NONE+9`, `is_system_setting`, `system_cell`, the temporary `usage_bounds` early return, and `pol.system_correct_allowed`.
  - Wave-3 sibling: `plan-sysmon-gauge-app` (README rule 9 in both directions).
- **Baseline.** `odin/resident_app/system.odin` and `system_test.odin` do not exist yet. Read `types.odin`, `usage.odin`, `system_ids_test.odin` and `check.py` fresh. If `check.py` `TEST_FLAGS` contains `"-define:ODIN_TEST_THREADS=1"` (Reconcile step 0b; it is absent at `e3823fd`), keep it. Never add or remove it: 0b owns it, and your focused command 2 passes both AppKit defines on its own command line. Before your first edit, capture the bounds table of every existing Settings control at 960×720 and 300×320 into the progress log. §7 asserts against it.
- **`#+test` tag (SYS-DES-12).** `odin/resident_app/system_ids_test.odin` starts with `#+build darwin`. Insert `#+test` as the second line, so `#+build darwin` stays first, and change nothing else in the tag edit. The separate §4 geometry replacement in that file is still this plan's work. New test files start with `#+test` and `#+build darwin`, like `usage_keyboard_test.odin`.
- **Pinned new test names** (so the focused list is literal):
  - `system_test.odin`: `system_tray_of_mapping`, `system_correction_guard_table`, `system_update_carries_tray`, `system_click_routed_before_correction`, `system_scene_push_rules`, `system_collapse_persistence_and_repaint`, `system_panel_wanted_rules`.
  - `system_settings_test.odin`: `system_settings_geometry`, `system_settings_hit`, `system_settings_keyboard`, `system_settings_drawing`.
  - They carry the §7 cases. If you split a case further, add the name to the list below and log it.
- **Outputs (README rule 3).** `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app` holds the binaries and `G/deps-resident/`. `L = tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app` holds the logs.
- **Verification (complete list, foreground; full output to `L/<step>.log`, with exit status and log path in the progress log):**
  0. `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app`; `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app`; `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app`; `shasum -a 256` of the six protected files → recorded.
  1. `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
  2. Focused resident test (README rule 3a; never a full run, never `dashboard_surface_live`, no fixture defines). Log: `L/resident_app_test.log`:
     ```
     odin test odin/resident_app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=resident_app.system_id_contract,resident_app.legacy_usage_bounds_contract,resident_app.system_tray_of_mapping,resident_app.system_correction_guard_table,resident_app.system_update_carries_tray,resident_app.system_click_routed_before_correction,resident_app.system_scene_push_rules,resident_app.system_collapse_persistence_and_repaint,resident_app.system_panel_wanted_rules,resident_app.system_settings_geometry,resident_app.system_settings_hit,resident_app.system_settings_keyboard,resident_app.system_settings_drawing,resident_app.usage_keyboard_navigation,resident_app.budget_submitted_pointer_and_keyboard,resident_app.usage_failed_settings_frame_rejects_pointer,resident_app.usage_resize_discards_unsubmitted_candidate,resident_app.usage_promoted_icon_journey,resident_app.usage_compact_legibility,resident_app.settings_style,resident_app.usage_grid,resident_app.settings_labels_are_bounded,resident_app.settings_controls_use_visible_half_open_bounds,resident_app.usage_budget_targets_and_last_icon,resident_app.usage_hidden_targets_reject_hits,resident_app.usage_controls_do_not_overlap,resident_app.limits_dashboard_states -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/resident_app_test
     ```
     → exit 0, and the log contains `Finished 27 tests`. A smaller count means a name did not match, and the gate fails. Rename nothing to make it match. If `legacy_usage_bounds_contract` asserts the temporary `usage_bounds == {}`, its §4 replacement keeps the name.
  3. `odin test odin/resident_app/policy -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/resident_policy_test` → exit 0 (whole headless package).
  4. `python3 -B -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" odin/resident_app/check.py` → exit 0 (always run, whether or not step 0b or this plan has edited it). Then run the rule-10 closure: tag `resident`, package `odin/resident_app`, flag `-collection:gekko=vendor/gekko`, rules `-odin/sys_metrics/darwin` → `ok`, with the export in `G/deps-resident/`. The checker rejects `*_test.odin`, so the `#+test` tag must be in place.
  5. `python3 -B .agents/odin-safety/check.py odin/resident_app/system.odin odin/resident_app/system_test.odin odin/resident_app/system_settings_test.odin odin/resident_app/app.odin odin/resident_app/tray.odin odin/resident_app/usage.odin odin/resident_app/settings.odin odin/resident_app/system_ids_test.odin` → exit 0.
  6. `wc -l odin/resident_app/app.odin odin/resident_app/system.odin odin/resident_app/usage.odin odin/resident_app/settings.odin` → each < 1000.
  7. `shasum -a 256` of the six protected files → equal to command 0. `sed -n 1,2p odin/resident_app/system_ids_test.odin` → `#+build darwin` then `#+test`.
- **Reconcile after wave 3 (not run by the worker):**
  - `mise run verify:resident-app`. This includes `tray_model/replay`, which step 0b gives `-o:none` (0b runs before the wave-3 aggregates; README step 0b), plus the mirror and `odin/resident_app/check.py` with its smoke cases (a native stage).
  - The `deps.py` gate `resident_app`.
  - The committed resident-contract recheck.
  - `verify:dashboard-surface` inside `mise run test`.

  A failure comes back here.
- **Non-goals added:**
  - no `mise.toml` or `tests/settings_gesture.py` edit;
  - no edit to `check.py` `TEST_FLAGS`; keep the step-0b define if present, and never add or remove it;
  - never add a `-define:ODIN_TEST_NAMES` entry for `dashboard_surface_live`;
  - no new Lean or Quint proof (the reviewed `correctionSafe` model already covers the guard).
- **Done criteria (mechanical):** commands 0–7 meet their expectations; `Finished 27 tests`; the progress log has the bounds table, hashes and results; nothing outside `writePaths` changed; nothing is staged.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Scope**: session 3, comm-000128. This is separate from the session-1 round-1 amendment above.
- **Applied preventively** (comm-000128): command 0 now runs `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app` before `test -d`. A missing `G` is never a stop condition.
- **Fallback (only if `mkdir -p G` exits nonzero):** `G' = tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/bin`. Substitute it in every `-out:`, `deps-resident` and closure-checker path. Record `generated-root-fallback: <exit status>` in the progress log and continue. Reconcile reruns the gates with the real `G`.
- **Step 0b independence (Step 5 SYS-PLAN-AMD-01, comm-000130).** Step 0b has not run at `e3823fd`, so `odin/resident_app/check.py` `TEST_FLAGS` lacks `-define:ODIN_TEST_THREADS=1`. The Baseline and command 4 no longer assume it. If the define is present, keep it; never add or remove it (0b owns it and runs serially in Reconcile before the wave-3 aggregates). Your focused command 2 passes both AppKit defines on the command line and does not depend on 0b.
- **Unchanged:** ownership, `dependsOn`, the focused 27-name list, tests and done criteria.

## Amendment 2026-12-27 (session 4, design revisions 10–11)

Source: design revision 11 (§8.3 "Visibility", §20, §20.1), accepted by Step 3 comm-000173. This section overrides every earlier statement it contradicts, including line 5, the "Commands 1 and 2 compile packages that wave-3 sibling…" paragraph in §8, the session-3 amendment's "Wave-3 sibling" line and README rule 9.

- **Intent (unchanged).** Wire realtime system frames through `resident_app`: Settings CPU/Memory rows, the guarded tray correction, the dashboard `set_system` push and collapse persistence (§1, §3, §4). This is the last resident-side work for the system monitor.
- **Wave and dependencies.** Session-4 **wave 1**, `dependsOn: []`. All prerequisites are committed and are `acceptedDependencies`: dashboard-panel, tray-host, menubar-remaining-rate and tray-model at HEAD `820c9c0`; policy-guard and resident-contract earlier. There is **no sibling**. `plan-sysmon-gauge-app` is wave 2 and starts only after this plan has passed commands 0–7. A gauge-app diagnostic that points into this plan's files comes back here for serial repair.
- **Baseline at HEAD `820c9c0` (read fresh before editing).**
  - `odin/resident_app/system.odin`, `system_test.odin` and `system_settings_test.odin` do not exist.
  - `usage.odin:190` still has the temporary `if is_system_setting(id) {return {}}`.
  - `tray.odin:21` is `tray_input :: proc(s: ^Snapshot, open: bool) -> tm.Input` (`@(private = "package")`), and its only callers are `app.odin:253` (`do_update`) and `app.odin:291` (`do_correct`).
  - `app.odin` has 964 lines. `view_of` (`app.odin:119–120`) and `sync_dashboard_spinner` (`:687–688`) are `@(private = "file")`. `ordinary_turn` (`:707–708`) is `@(private = "package")`.
  - `panel_active_now` (`settings.odin:75`) and `toggle_collapsed` (`dashboard_content.odin:130`) are package-visible.
- **SYS-DES-S4-04: `do_correct` visibility (required).**
  - Inside the existing `app.odin` edit, change the attribute line directly above `do_correct :: proc(sc: ^Scope, toggle: bool, depth: int)` (`app.odin:289`) from `@(private = "file")` to `@(private = "package")`. Change nothing else in `do_correct`.
  - Do **not**: remove the attribute, which would export it from the package; copy its body into `system.odin`; call `tm`/`si` update functions directly from `system.odin`; or call it without `pol.system_correct_allowed(sc.s)` and the `tray != submitted` test.
  - `sync_system` may need other logic that is file-private in `app.odin`, such as the scene-ready and attempt guards of `sync_dashboard_spinner`. Recompute it in `system.odin` from package-visible `Scope`/`Attempt` fields, or raise exactly that one helper to `@(private = "package")` in the same way. Either way, stay within the ≤ 20 added `app.odin` lines and record each such choice in the progress log.
  - Never edit `dashboard.odin`, `dashboard_surface_live_test.odin` or `dashboard_test_hooks.odin`.
- **Pitfalls a careless implementation would hit.**
  - `system.submitted` changes only after the model **accepts** an update or correction, never on submission. Otherwise a rejected correction never retries.
  - The tray poll in `ordinary_turn` stays before `do_next` and `sync_system`. Do not reorder it.
  - `Input.system` is borrowed: copy the frame in `system_take_input`, and never store the pointer.
  - Changing the `tray_input` signature to `(sc, s, open)` touches only `tray.odin` and the two `app.odin` call sites. No test calls `tray_input` at HEAD (`grep -rn "tray_input(" odin/resident_app`).
- **Additional verification (after command 7; full output to `L/<step>.log` with exit status):**
  - 8. `grep -n -B1 '^do_correct ::' odin/resident_app/app.odin` → the line above `do_correct ::` is `@(private = "package")`.
  - 9. `grep -n "do_correct(" odin/resident_app/system.odin` → every call lies inside a branch guarded by `pol.system_correct_allowed`. Quote the lines in the progress log.
- **Reconcile (not run by the worker).** `afterWave1` checks the recorded exit statuses of commands 0–9 and the protected hashes before gauge-app is dispatched. The final `afterWave2` stage runs `mise run verify:resident-app`, the `deps.py` gate `resident_app` and the resident-contract recheck (README R2/R3/0c).
- **Done criteria (mechanical):**
  - commands 0–9 meet their expectations;
  - `Finished 27 tests`;
  - `do_correct` is package-private;
  - the six protected SHA-256 values are unchanged;
  - nothing outside `writePaths` changed and nothing is staged;
  - the progress log holds the bounds table, hashes, every command with its exit status and log path, and any helper-visibility decision.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Scope.** Session 4, checkpoint amendment round 1 of 2 (amendmentRound 0 → 1), from implementation-wave-outcome comm-000183. Previous checkpoint commit `2409c0c`. This section is separate from the session-1 and session-3 round-1 sections above. It overrides them and §4 only where it contradicts them.
- **Blocker (verbatim).** "The required CPU and Memory control backgrounds are painted by settings_chrome in settings_layout.odin, which is outside the assigned writePaths and sharedPaths. Its caller is in protected dashboard.odin. The existing renderer only paints controls through USAGE_BUDGET_PERCENT." Evidence: `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/render-scope.log`. The worker made no source edits.
- **Decision.**
  - Add exactly `odin/resident_app/settings_layout.odin` to `writePaths`, here and in `impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json`.
  - `odin/resident_app/dashboard.odin` is **not** added. It stays protected, and its SHA-256 must stay unchanged.
  - No design change is needed. Design §7 already requires the rows to be drawn, and the §11 rollout note routes Settings integration through `settings*.odin`.
  - planId, wave 1, `dependsOn: []`, the §3 contract, the 27-name focused test list and the gauge-app plan are unchanged.
- **Allowed edit in `settings_layout.odin` (baseline at HEAD `2409c0c`, 241 lines; re-read before editing).**
  - Edit `settings_chrome` (`settings_layout.odin:140`) only. Its signature `settings_chrome :: proc(a:^Attempt,width,height:f64,sc:int) -> bool` stays byte-identical, because the protected caller `dashboard.odin:359` (`if !settings_chrome(a,width,height,int(clamp(scale,1,2))) {`) must keep compiling unchanged.
  - Inside the `if p.usage_open {` branch, directly after the existing `for id in u8(2)..=u8(USAGE_BUDGET_PERCENT) {` loop (`:159–173`), add a loop over `u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE)` (`usage.odin:15–20`). Its body mirrors the existing vendor-cell body (all vendor cells satisfy `id < USAGE_ALL`, so they take the toggle path):
    - `r := usage_bounds(id,width,height)`; `if r.width <= 0 || r.height <= 0 {continue}`, so hidden rows are skipped (for example the Memory row at 300×320). `ui.Rect` fields are `left/top/width/height`;
    - focus ring exactly as `:161–164` when `p.usage_focus == id`;
    - `if r.width >= 96` → `settings_box(w, r, ds.BUTTON_RADIUS, ds.BUTTON, sc)`, then `settings_toggle_switch(w, r, system_on(p, id), true, sc, 34, 18, false)`; else `settings_button(w, r, system_on(p, id), sc)`. System cells are always enabled; there is no chart-eligibility rule;
    - every helper call returns `false` on failure exactly as `:162–171` do.
  - Do **not** change painting for IDs `2..USAGE_BUDGET_PERCENT`, the helpers `settings_box`/`settings_toggle_switch`/`settings_button`, `settings_layout`, `panel_bounds` or any other proc. Pixels and bounds of every existing control stay identical (the §7 captured bounds table and `settings_style`/`usage_grid` tests).
  - If `system_on` or the `SYSTEM_*` IDs are not visible from `settings_layout.odin`, add or raise them in `usage.odin`/`system.odin` (already owned) to `@(private = "package")`. Never edit `dashboard.odin`.
  - Label text and help-text movement stay in `settings.odin` as §4 says. `settings_layout.odin` paints control backgrounds only.
- **Tests.** The existing `system_settings_drawing` test in the 27-name list must assert that each visible system control rectangle is painted (non-background pixels inside `usage_bounds(id)`) and that a hidden row paints nothing. No new test name is added, so the run still reports `Finished 27 tests`.
- **Verification changes (also in the dispatch manifest).**
  - Command 5 appends `odin/resident_app/settings_layout.odin` to the `.agents/odin-safety/check.py` file list → exit 0.
  - Command 6 appends `odin/resident_app/settings_layout.odin` to `wc -l` → each < 1000.
  - 10. `grep -n "^settings_chrome :: proc(a:^Attempt,width,height:f64,sc:int) -> bool" odin/resident_app/settings_layout.odin` → exactly 1 line (signature unchanged).
  - 11. `grep -n "settings_chrome(a,width,height" odin/resident_app/dashboard.odin` → line 359 unchanged, and the protected SHA-256 values are unchanged.
- **Done criteria additions.** Commands 0–11 meet their expectations. The diff of `settings_layout.odin` touches only `settings_chrome`, and the progress log quotes the added loop. Nothing outside `writePaths` changed, and nothing is staged.

## Superseded (session 5, revision 12)

- **Do not dispatch. Archive only.** Design revision 12 §21 (D23, accepted by Step 3 comm-000209) splits this plan, which was never implemented, into two parallel Wave-1 plans with disjoint files:
  - `plan-sysmon-resident-runtime` (1A): `system.odin`, `app.odin`, `system_test.odin`;
  - `plan-sysmon-resident-settings` (1B): `usage.odin`, `settings_layout.odin`, `system_ids_test.odin`, `system_settings_test.odin`, plus amendment A-S5-1 pending user-QA Q6.
- This plan appears in the manifest only as `supersededPlans`. Its `writePaths`, gates and the 27-name list are void. `tray.odin`, `check.py`, `design.md`, `tests.md`, `settings_visual_test.odin`, `settings_geometry_replay_test.odin` and `impl-plans/progress/` are not edited in session 5 (design §21 "No change is needed").
- Step 8 moves this file to `impl-plans/completed/` with the other 15 files.
