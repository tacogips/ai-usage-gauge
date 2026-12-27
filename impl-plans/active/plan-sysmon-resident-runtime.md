# Implementation Plan: `plan-sysmon-resident-runtime` (Wave 1A)

- **planId**: `plan-sysmon-resident-runtime`
- **planPath**: `impl-plans/active/plan-sysmon-resident-runtime.md`
- **wave / dependsOn**: session-5 wave 1, `dependsOn: ["plan-sysmon-wave1-baseline"]`. Same-wave sibling: `plan-sysmon-resident-settings` (1B), which writes disjoint files in the same package. `plan-sysmon-gauge-app` (wave 2) depends on both.
- **designReference**: `design-docs/specs/design-system-monitor.md` §21 "1A", §8.3 (including the revision-12 wrapper and Visibility), §9.4, §5 (`system_panel_wanted`), §12 (`correctionSafe`/`gateTest`), D2, D3, D8. This plan supersedes the runtime half of `plan-sysmon-resident-app.md` §3–§7.
- **writePaths** (exactly the effective input plus `L`):
  - `odin/resident_app/system.odin` (new)
  - `odin/resident_app/app.odin`
  - `odin/resident_app/system_test.odin` (new)
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime` (`L`: logs and `progress.md`; the only artifact root)
- **External generated root (not in `writePaths`)**: `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime`
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime"]`
- **Progress record**: `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime/progress.md` (README rule 6, session 5), with an `## Attribution` block (§9).
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

This plan wires realtime system frames through `resident_app`:
1. `do_next` keeps a copy of the latest frame and the mask from `ra.Input`.
2. It derives a validated `tm.System_Input`.
3. Every authoritative tray update (`do_update`, `do_correct`) carries that input.
4. When only the system view changed, a guarded correction re-submits it. The guard is `pol.system_correct_allowed`, already committed.
5. The live dashboard scene receives frames through `ds.set_system`.
6. The System panel's collapse state persists into `view_state`.

The reviewed Quint model `.riela/design-check/system_monitor_design.qnt` (`correctionSafe`, `gateTest`) defines the guard. Production must implement it exactly.

Baseline at HEAD `f13bf3d`, re-read fresh before editing:
- `app.odin` has 964 lines.
- `do_update` is at `app.odin:252`, and it calls `tray_input(snap, toggle)` at `:253`.
- `do_correct` is at `:290`, with `@(private = "file")` at `:289`, and it calls `tray_input(&sc.accepted, toggle)` at `:291`.
- `view_of` is at `:120` (file-private), `panel_changed` at `:501`, `do_next` at `:529` (`in_ := sc.cfg.next(v, sc.cfg.user)` at `:536`), `sync_dashboard_spinner` at `:688` and `ordinary_turn` at `:708` (calls `sync_dashboard_spinner(sc)` at `:733`).
- `tray_input :: proc(s: ^Snapshot, open: bool) -> tm.Input` is at `tray.odin:20–21`, `@(private = "package")`.
- `ds.set_system` and `ds.system_toggle_count` are at `odin/dashboard_scene/system_panel.odin:8,13`.
- `toggle_collapsed` is at `dashboard_content.odin:130`, and `panel_active_now` at `settings.odin:75`.

## 2. Non-goals and forbidden edits

- **Do not edit** `tray.odin`, `usage.odin`, `settings.odin`, `settings_layout.odin`, `types.odin`, any other test file, `check.py`, `design.md`, `tests.md`, `mise.toml` or anything under `impl-plans/`.
- **Protected; never modify, format or stage:** `odin/resident_app/dashboard.odin`, `dashboard_surface_live_test.odin`, `dashboard_test_hooks.odin`, `odin/dashboard_surface/design.md`, `odin/dashboard_surface/tests.md` and `scripts/migration/surface_live.py`.
- Never edit sibling 1B files (`usage.odin`, `settings_layout.odin`, `system_ids_test.odin`, `system_settings_test.odin`).
- No new `pol.Op`, no new `Change` bit, no new `ds.Toolbar` value.
- No Settings rows, geometry or labels. That is 1B's work.
- `app.odin`: at most **20 added lines**, and the result stays under 1000 lines. All logic goes in `system.odin`.

## 3. Contract (exact names; `system.odin`, `package resident_app`, `#+build darwin`)

```
System_Scope :: struct {
	frame: sm.Frame, have_frame: bool, mask: u8,
	tray: tm.System_Input, submitted: tm.System_Input,
	pushed_attempt, pushed_seq, toggle_seen: u64,
}
system_tray_of    :: proc(f: ^sm.Frame, have: bool, mask: u8) -> tm.System_Input
system_take_input :: proc(sc: ^Scope, in_: ^Input)
system_panel_wanted :: proc(sc: ^Scope) -> bool
sync_system       :: proc(sc: ^Scope)
system_tray_input :: proc(sc: ^Scope, snap: ^Snapshot, open: bool) -> tm.Input   // tray_input(snap, open) with .system = sc.system.tray
```

Declare all of them `@(private = "package")`.

`system_tray_of`:
- Percentages: permille → `(p + 5) / 10`.
- `strip = (mask>>1 & 1) | (mask>>2 & 1)<<1 | (mask>>4 & 1)<<2 | (mask>>5 & 1)<<3`, and `rows = (mask & 1) | (mask>>3 & 1)<<1`.
- Copy the present flags and byte fields from the frame when `have`.
- If the result fails `tm.system_input_valid`, return the same `strip`/`rows` with every payload absent. Never return an invalid value.

## 4. File-level changes

- **`app.odin`** (≤ 20 added lines):
  - Add `system: System_Scope` to `Scope` (`app.odin:25`).
  - `do_next`: right after `in_ := sc.cfg.next(...)` (`:536`), call `system_take_input(sc, &in_)`. That proc copies `in_.system^` when it is non-nil and copies `in_.system_mask`. It then recomputes `sc.system.tray = system_tray_of(&sc.system.frame, sc.system.have_frame, sc.system.mask)`.
  - `view_of`: set `system_panel_wanted = system_panel_wanted(sc)`. It is true iff all of these hold: the phase is Live, the attempt is non-nil and `scene_ready`, `!a.mb.closed`, `!panel_active_now(a)`, and `.System ∉ ds.observe(&a.sc).state.collapsed`.
  - `ordinary_turn`: call `sync_system(sc)` directly after `sync_dashboard_spinner(sc)` (`:733`), inside the same `!sc.s.quitting` block.
  - `panel_changed` (`:501`): also return true when `a.system_mask != b.system_mask`.
  - `do_update` (`:253`) and `do_correct` (`:291`): replace `tray_input(x, toggle)` with `system_tray_input(sc, x, toggle)`. Record `sc.system.submitted = in_.system` only inside the existing `rep.model_accepted` success path.
  - Change the attribute line directly above `do_correct ::` (`:289`) from `@(private = "file")` to `@(private = "package")`. Change nothing else in `do_correct`.
- **`system.odin`** (new): the contract in §3. `sync_system(sc)` runs in this exact order:
  1. **Tray**: if `sc.system.tray != sc.system.submitted && pol.system_correct_allowed(sc.s)`, call `do_correct(sc, sc.s.model_toggle, 0)`.
  2. **Scene** (§9.4): the conditions are Live phase, attempt `scene_ready`, not closed or faulted, Settings inactive, `have_frame`, and (`frame.seq != pushed_seq || attempt serial != pushed_attempt`). When they hold, call `changed, err := ds.set_system(&a.sc, &sc.system.frame)`. On `err == .None`, record `pushed_seq`/`pushed_attempt`. If `changed`, call `win.request_display(a.win)`. Copy the guard style of `sync_dashboard_spinner` (`app.odin:688–704`). That proc is file-private, so recompute its guards from package-visible `Scope`/`Attempt` fields. Raise one helper to `@(private = "package")` only if needed, within the 20-line budget, and record that in the progress record.
  3. **Collapse persistence**: if `ds.system_toggle_count(&a.sc) != toggle_seen`, set `toggle_seen` and copy `.System` membership from `ds.observe(&a.sc).state.collapsed` into `sc.view_state.collapsed`. If `!view_state.valid`, initialize it the way `toggle_collapsed` does (`dashboard_content.odin:130–139`). On a new attempt serial, reset `toggle_seen` to the scene's current count **without** copying.

## 5. Patterns to imitate

- Guarded scene push plus `request_display`: `app.odin:sync_dashboard_spinner`.
- Correction path and the `.Correct` feed: `app.odin:do_correct`.
- `view_state.collapsed` updates: `dashboard_content.odin:toggle_collapsed`.
- Scope fixtures in tests: `tray_routing_test.odin` and `tray_test.odin`.
- File header and tags: `usage_keyboard_test.odin` (line 1 `#+test`, line 2 `#+build darwin`).

## 6. Pitfalls a careless implementation would hit

- `submitted` changes only after the model **accepts**, never at submission. Otherwise a rejected correction never retries.
- Never call `do_correct` without both the `tray != submitted` test and `pol.system_correct_allowed(sc.s)`. Never bypass the guard while `candidate != 0` or `model_prefs_dirty`.
- `ra.Input.system` is borrowed until `next` returns: copy the frame value and never store the pointer.
- The tray poll in `ordinary_turn` stays before `do_next` and `sync_system`. Do not reorder it. A stale queued click is still rejected and never retargeted.
- Do not remove the `do_correct` attribute, which would export it. Do not copy its body into `system.odin`, and do not call `tm`/`si` update functions from `system.odin`.
- Never submit an invalid `System_Input`, because a `tm` rejection would become a fatal `.Input`.
- `system_test.odin` line 1 is `#+test` and line 2 is `#+build darwin` (`check.py:901–903` requires `#+test` first).

## 7. Tests (`system_test.odin`; pinned names → cases)

- `system_tray_of_mapping`:
  - mask `0b001001` → `rows == 0b11`, `strip == 0`;
  - mask `0b110110` → `strip == 0xF`;
  - permille 234 → 23 %, 235 → 24 %;
  - `mem_used > mem_total` → memory payload absent, with `strip`/`rows` kept.
- `system_correction_guard_table` (real `Scope` fixtures):
  - `tray ≠ submitted` with the guard true → exactly one correction, carrying the new system value;
  - `model_prefs_dirty` → none;
  - `candidate != 0` → none;
  - `host_behind` → none;
  - quitting → none.
- `system_update_carries_tray`: `do_update` submits an input whose `.system == sc.system.tray`. After acceptance, `submitted == tray`; after rejection, it is unchanged.
- `system_click_routed_before_correction`: a tray click and a pending system change in the same turn → the click is routed first, then the correction.
- `system_scene_push_rules`:
  - Live and expanded → `set_system` is called once per new `seq`;
  - reopen (new attempt) → pushed again with the same `seq`;
  - collapsed → still called, `changed == false` and no `request_display`;
  - Settings active → not called.
- `system_collapse_persistence_and_repaint`:
  - `ds.on_pointer` Down/Up on `dst.collapse_slot(layout.sections[.System])` → `out.changed == true`, `err == .None`;
  - passing that outcome to `hook_outcome(a, out, err, .Input)` (`dashboard.odin:193`; call only) → `a.mb.changed == true`;
  - after `sync_system`, `.System in sc.view_state.collapsed`;
  - a second click clears it.
- `system_panel_wanted_rules`:
  - false when Settings is active, when `.System` is collapsed, or when not Live; true otherwise;
  - `panel_changed` reports a `system_mask`-only difference.

## 8. Verification (foreground; full output to `L/<step>.log`; record the exit status and log path in `progress.md`)

`L = tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime`, `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime`.

- **−1. Dispatch guard**: `test -s tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json` and `grep -q "selftest PASS" tmp/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest.log` → both exit 0. If either fails, stop with no edit and report `blocked-awaiting-baseline-capture`.
- **0.** `mkdir -p L`, then `mkdir -p G` and `test -d G`, logged to `L/setup-generated-root.log` (session 6, SYS-DES-S6-03: there is no fallback). If either exits nonzero, record the log path and exit status in `L/progress.md`, run no compile, write no binary and report `blocked-generated-root`. Every `-out:` stays under `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime`. Attribution `before` values for `system.odin`, `system_test.odin` and `app.odin` are `git show c445c87:<path> | shasum -a 256` (session 6, S6-04). Then `shasum -a 256` of the six protected files → recorded.
- **1.** `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
- **2.** Focused test, logged to `L/resident_app_test.log`:
  ```
  odin test odin/resident_app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=resident_app.system_tray_of_mapping,resident_app.system_correction_guard_table,resident_app.system_update_carries_tray,resident_app.system_click_routed_before_correction,resident_app.system_scene_push_rules,resident_app.system_collapse_persistence_and_repaint,resident_app.system_panel_wanted_rules,resident_app.limits_dashboard_states -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime/resident_app_test
  ```
  → exit 0, and the log contains `Finished 8 tests`. A smaller count fails the gate. Never add `dashboard_surface_live` or a fixture define.
- **3.** `odin test odin/resident_app/policy -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime/resident_policy_test` → exit 0.
- **4.** Plan-local closure (README rule 10):
  - `mkdir -p G/deps-resident`;
  - `odin build odin/resident_app -build-mode:obj -no-entry-point -o:none -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -out:G/deps-resident/entry.o -export-dependencies:json -export-dependencies-file:G/deps-resident/files.json`;
  - the manifest `closureChecker` with `G/deps-resident/files.json -odin/sys_metrics/darwin`, output to `L/closure.log` → `ok`, or exactly the one line `odin/resident_app/system_ids_test.odin` (amendment round 1, below).
- **5.** `python3 -B .agents/odin-safety/check.py odin/resident_app/system.odin odin/resident_app/system_test.odin odin/resident_app/app.odin` → exit 0.
- **6.** `wc -l odin/resident_app/app.odin odin/resident_app/system.odin` → each < 1000. The `app.odin` growth is ≤ 20 lines over 964.
- **7.** `shasum -a 256` of the six protected files → equal to command 0. `sed -n 1,2p odin/resident_app/system_test.odin` → `#+test`, then `#+build darwin`.
- **8.** `grep -n -B1 '^do_correct ::' odin/resident_app/app.odin` → the line above is `@(private = "package")`.
- **9.** `grep -n "do_correct(" odin/resident_app/system.odin` → every call is inside a branch guarded by `pol.system_correct_allowed`. Quote the lines in `progress.md`.
- **10. Attribution gate**: every `edited:` path is in this plan's `writePaths`, and `shasum -a 256` of each file equals its recorded `after`.

Sibling rule (README rule 9): 1B edits `usage.odin`/`settings_layout.odin`/tests in the same package at the same time. A command 1–4 diagnostic that points only into 1B's files is recorded as `blocked-by-sibling` with its log path, then rerun after 1B's edit lands. Never edit those files.

## 9. Progress record and attribution (`L/progress.md`)

Record:
- tasks started and finished;
- for every edit, `shasum -a 256` before and after;
- every command with its exit status and full log path;
- any helper raised to package visibility;
- drift notes.

End the file with this block, in exactly this line format (parsed by `joined_tree.py`):
```
## Attribution
edited:
- odin/resident_app/system.odin before=absent after=<sha256>
- odin/resident_app/app.odin before=<sha256> after=<sha256>
- odin/resident_app/system_test.odin before=absent after=<sha256>
```

List only files you actually changed. New files use `before=absent`.

## 10. Done criteria (mechanical)

- Commands −1 to 10 meet their expectations, including `Finished 8 tests`.
- `do_correct` is package-private.
- The protected hashes are unchanged.
- Only the three source files and `L` changed for this plan, and nothing is staged.
- `progress.md` holds the attribution block.

Reconcile (`afterWave1`, not run by the worker) runs the combined 29-name test and the joined-tree check. A failure comes back here.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

Source: implementation-wave-outcome comm-000230, previous checkpoint `2a7740720786cb2e785148861d2a80275115627d`. Plan ID, `writePaths`, `dependsOn` and wave are unchanged. There is no design change.

**Blocker decided.** `L/closure.log` rejected four paths: `odin/resident_app/system_ids_test.odin`, `vendor/gekko/accessibility/attachment_darwin_test.odin`, `press_test.odin` and `validation_test.odin`. None is in this plan's `writePaths`, and you never edit them.

1. **Vendor test files.** These three files lack `#+test`, so they enter every production closure that imports `gekko/accessibility`. Editing vendor files is a non-goal. Design D18 forbids test files under `odin/` only (`deps.py --forbid-tests-under odin`). The manifest `closureChecker` therefore now rejects `*_test.odin` only under `odin/`; every other rule is unchanged. Use the checker string from the current manifest, never the old one.
2. **`system_ids_test.odin`.** This file has no `#+test` at HEAD. The design §10 `#+test` table (line 450) assigns that edit to 1B, and the note at line 454 says `resident_app` closures include this file until it is tagged. 1B is gated on Q6. So for this plan, command 4 passes when `L/closure.log` is either `ok` (exit 0) or exactly the single line `odin/resident_app/system_ids_test.odin` (exit 1). Check it with:
   - `grep -vx 'ok' L/closure.log | grep -vx 'odin/resident_app/system_ids_test.odin' | wc -l` → `0`.
   - Any other line fails. That includes `system.odin`, `system_test.odin` and any new test file. Record which of the two accepted outputs you got in `progress.md`.
   - The strict `ok` closure of `odin/resident_app` now runs on the combined tree in `afterWave1` step 2, after 1B's `#+test` edit.

**Resume contract (the work is incomplete; this is not a scope change).** The previous run left `app.odin` at 970 lines, `system.odin` and `system_test.odin` partly done. Its focused run found 5 of 8 tests.
- Before each edit, read the file fresh and record its `shasum -a 256`. Continue from the current content; do not revert it.
- Add the missing pinned tests with every §7 case:
  - `system_update_carries_tray`;
  - `system_click_routed_before_correction`;
  - `system_collapse_persistence_and_repaint`.
- Complete the §7 cases still missing from `system_correction_guard_table` (all five rows, using real `Scope` fixtures) and from `system_scene_push_rules` (all four situations).
- `app.odin` growth over 964 stays ≤ 20 lines.
- Attribution `before` stays the HEAD hash for `app.odin` (`67d01d441df5af6d7675efde2c99a68cb586b0b2f7edb5d51cda8308bc32fac2`) and `absent` for the two new files. `after` is the final hash.
- Rewrite the single `## Attribution` block. Never add a second one.

**Pitfalls.**
- Do not satisfy the closure gate by tagging or editing `system_ids_test.odin`. Do not add exclusions to the checker. Do not touch `vendor/`.
- Do not shrink `ODIN_TEST_NAMES` or rename pinned tests to get a count of 8.
- `hook_outcome` (`dashboard.odin:193`) may only be called, never edited.

**Done criteria (amended).** Commands −1 to 10 pass as written, with command 4 as amended. `Finished 8 tests` is required. The closure line check prints `0`. Protected hashes are unchanged.

## Amendment 2026-12-27 (session 6, Step 4; design rev 12 unchanged)

Source: session-6 `workflowInput`, Step 2 decisions S6-D1…D9 and Step 3 acceptance comm-000252. This section overrides every earlier statement it contradicts. Plan ID, `writePaths`, `dependsOn`, wave and the 8 focused names do not change.

- **Baseline is HEAD `c445c873d180cdc922bc7fa363c49c68eb769683`.** That commit contains `system.odin` (76 lines), the `app.odin` wiring (+14/−4) and `system_test.odin` with 5 pinned tests: `system_tray_of_mapping`, `system_correction_guard_table`, `system_update_carries_tray`, `system_panel_wanted_rules` and `system_scene_push_rules`. `limits_dashboard_states` already lives in `limits_projection_test.odin`. Line numbers in §1 and §4 may have drifted, so locate code by symbol after a fresh read.
- **Remaining work (session 6), only this:**
  1. Add `system_click_routed_before_correction` and `system_collapse_persistence_and_repaint` to `system_test.odin`, with every §7 case.
  2. Edge-case audit: read the committed `system_scene_push_rules` and `system_panel_wanted_rules`. Add any §7 case that is missing to the existing test proc of the same name: reopen with the same `seq` → pushed again; collapsed → `changed == false` and no `request_display`; Settings active → not called; collapsed `.System` → `system_panel_wanted == false`. Never rename a test or add a ninth pinned name.
  3. Touch `system.odin` or `app.odin` only if a pinned test exposes a real defect against §3/§4. Record each such change and its reason in `progress.md`. `app.odin` growth over 964 lines stays ≤ 20 in total, including the lines already committed.
- **Attribution (S6-04; supersedes the round-1 `67d01d…`/`absent` values).** Each file's `before` is its blob digest at `c445c87`, computed with `git show c445c87:odin/resident_app/<file> | shasum -a 256` before the first edit. Record the command and its output in `progress.md`. List only files whose content differs from `c445c87` at the end. A file you never changed must not appear in `edited:`, because `joined_tree.py` rule 3 fails an attributed-but-unchanged file.
- **Gates:** commands −1 to 10 as amended in round 1, with no generated-root fallback (command 0, S6-03). Command 2 must report `Finished 8 tests`.
- **Pitfalls:** a click test that calls `do_correct` directly proves nothing. Drive one `ordinary_turn`-level sequence with a queued tray click and `tray != submitted`, and assert the routed click is observed before the correction submission. In `system_collapse_persistence_and_repaint`, call `hook_outcome` only (`dashboard.odin` is protected).
