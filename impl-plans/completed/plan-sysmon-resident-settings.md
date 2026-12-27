# Implementation Plan: `plan-sysmon-resident-settings` (Wave 1B)

- **planId**: `plan-sysmon-resident-settings`
- **planPath**: `impl-plans/active/plan-sysmon-resident-settings.md`
- **wave / dependsOn**: session-6 wave 1 (planned in session 5), `dependsOn: ["plan-sysmon-wave1-baseline"]`. Same-wave sibling: `plan-sysmon-resident-runtime` (1A). `plan-sysmon-gauge-app` (wave 2) depends on both.
- **designReference**: `design-docs/specs/design-system-monitor.md` §21 "1B" and A-S5-1, §7 (IDs, Keyboard path, Geometry, "Labels and help (revision 12)", Hit test), §10 tag table, D24; user-QA Q6 in `design-docs/user-qa/system-monitor-defaults.md`. This plan supersedes the Settings half of `plan-sysmon-resident-app.md` §4–§7 and its session-4 round-1 `settings_layout.odin` amendment.
- **writePaths** (base plus the approved A-S5-1 paths plus `L`):
  - `odin/resident_app/usage.odin`
  - `odin/resident_app/settings_layout.odin`
  - `odin/resident_app/system_ids_test.odin`
  - `odin/resident_app/system_settings_test.odin` (new)
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings` (`L`: logs and `progress.md`; the only artifact root)
  - `odin/resident_app/settings.odin` (A-S5-1, approved in session 6)
  - `odin/resident_app/types.odin` (A-S5-1, approved in session 6)
  - `odin/resident_app/settings_test.odin` (A-S5-1, approved in session 6)
  - `odin/resident_app/usage_keyboard_test.odin` (A-S5-1, approved in session 6)
- **scopeAmendment** (manifest): `{"id": "A-S5-1", "paths": ["odin/resident_app/settings.odin", "odin/resident_app/types.odin", "odin/resident_app/settings_test.odin", "odin/resident_app/usage_keyboard_test.odin"], "approved": true}`. The user approved it in the session-6 `workflowInput`.
- **External generated root (not in `writePaths`)**: `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings`
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings"]`
- **Progress record**: `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings/progress.md`, with an `## Attribution` block (§9).
- Shared rules: `impl-plans/active/README-sysmon.md`

## 0. Dispatch gate (run first; never skip)

1. `jq -e '.plans[] | select(.planId=="plan-sysmon-resident-settings") | .scopeAmendment.approved == true' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json`
   - If it does not print `true` (exit ≠ 0), write `L/progress.md` with `status: blocked-awaiting-scope-approval`, the command and its exit status. Make **no source edit**, and stop.
   - Do not implement a reduced scope and do not weaken any gate. The four base files cannot meet the §7 labels or keep the focused tests green (design §21 D24).
2. `test -s tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json` and `grep -q "selftest PASS" tmp/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest.log`. If either fails, stop with no edit and report `blocked-awaiting-baseline-capture`.
3. When the amendment is approved, a checkpoint amendment has already appended the four A-S5-1 paths to `writePaths` in this plan and in the manifest. It has also recorded `orchestration-changes.txt`. Confirm all four paths are in this plan's `writePaths` before editing them.

## 1. Intent and context

This plan adds the **CPU** and **Memory** rows to Settings → Menu bar: geometry, hit testing, Tab order through the preserved key ingress, painted control backgrounds, labels and the help anchor. It also tags `system_ids_test.odin` as a test file.

Baseline at HEAD `f13bf3d`, re-read fresh:
- `usage.odin` has 240 lines. The IDs are `SYSTEM_CPU_MENU … SYSTEM_MEM_VALUE` = `USAGE_NONE+3 … +8` and `USAGE_BACK = USAGE_NONE+9` (`:11–21`). Also present: `system_cell` (`:50`) and `system_bit` (`:55`).
- `usage_bounds` is at `:188` and has the temporary `if is_system_setting(id) {return {}}` at `:190`. `usage_hit` is at `:208`.
- `settings_layout.odin` has 241 lines. `settings_chrome :: proc(a:^Attempt,width,height:f64,sc:int) -> bool` is at `:140`, and its vendor loop `for id in u8(2)..=u8(USAGE_BUDGET_PERCENT)` is at `:159–173`.
- `settings.odin` has 325 lines. `settings_labels` is at `:157` (help at All/None bottom + 8, `:204–206`) and `add` at `:165`.
- `types.odin:105` has `PANEL_MAX_LABELS :: 64`, and `PANEL_MAX_KEYS :: 8`.
- `system_ids_test.odin` has line 1 `#+build darwin`, line 2 `package resident_app` and line 19 `testing.expect(t, usage_bounds(id,960,720) == {})`. Its tests are `system_id_contract` (`:7`) and `legacy_usage_bounds_contract` (`:26`).
- The protected `dashboard.odin:735–753` Tab loop walks the IDs `1 … USAGE_BACK` in painted order and skips zero bounds. `dashboard.odin:359` calls `settings_chrome(a,width,height,…)`, and `dashboard.odin:91/903` use `PANEL_MAX_LABELS` by name.

Geometry facts (design §21 table; pitch `min(42, int((h-105)/13))`, rows 13 = CPU and 14 = Memory, hidden iff `y+pitch-2 > h`):

| Size | CPU | Memory | Help | Labels |
|---|---|---|---|---|
| 960×720 | 631–672 visible | 673–714 visible | hidden (714+24 > 720) | 65 |
| 300×320 | 293–308 visible | hidden | hidden | 61 |
| 960×800 (h ≥ 738) | visible | visible | shown below Memory | 66 |

## 2. Non-goals and forbidden edits

- **Never edit**: `app.odin`, `system.odin`, `system_test.odin` (1A's files), `tray.odin`, `settings_visual_test.odin`, `settings_geometry_replay_test.odin`, `check.py`, `design.md`, `tests.md`, `mise.toml` and `impl-plans/**`.
- **Protected; never modify, format or stage:** `odin/resident_app/dashboard.odin`, `dashboard_surface_live_test.odin`, `dashboard_test_hooks.odin`, `odin/dashboard_surface/design.md`, `odin/dashboard_surface/tests.md` and `scripts/migration/surface_live.py`.
- No new `ds.Toolbar` value, no persisted ID and no change to the pitch formula.
- No activation logic: `toggle_usage`/`apply_system` live in gauge_app (wave 2).
- In the A-S5-1 files, change only what §4 lists.

## 3. Contract

- `usage_bounds(id, w, h)` for system IDs: row `len(USAGE_ROWS)+2` (CPU) or `+3` (Memory), column = `system_cell(id)` col, the **unchanged** pitch. `{}` when `y+pitch-2 > h`.
- `system_on :: proc(p: ^Settings_Panel, id: u8) -> bool`, which is `p.system_mask & system_bit(id) != 0`, `@(private = "package")`, in `usage.odin`.
- `usage_hit` open-page loop: after `1..USAGE_BUDGET_PERCENT`, it also scans `SYSTEM_CPU_MENU..SYSTEM_MEM_VALUE` and skips zero-width rectangles.

## 4. File-level changes

- **`usage.odin`**: remove the `:190` early return and add the system-row geometry per §3. Extend the `usage_hit` scan. Add `system_on`. Every existing control keeps its exact bounds.
- **`settings_layout.odin`**: in `settings_chrome` only, inside `if p.usage_open {`, directly after the `:159–173` loop, add a loop over `u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE)`. Its body mirrors the vendor-cell body:
  - `r := usage_bounds(id,width,height)`; `if r.width <= 0 || r.height <= 0 {continue}`;
  - the focus ring exactly as `:161–164` when `p.usage_focus == id`;
  - if `r.width >= 96`: `settings_box(w, r, ds.BUTTON_RADIUS, ds.BUTTON, sc)` then `settings_toggle_switch(w, r, system_on(p, id), true, sc, 34, 18, false)`; otherwise `settings_button(w, r, system_on(p, id), sc)`;
  - every helper failure returns `false`.

  The signature stays **byte-identical**. Do not change painting for IDs `2..USAGE_BUDGET_PERCENT`, the helpers or any other proc.
- **`system_ids_test.odin`**:
  - Insert `#+test` as the new line 1, so line 2 is `#+build darwin`.
  - Replace line 19's `== {}` with the real-bounds assertion: each system ID at 960×720 is non-empty, with `top` 631 for the CPU IDs and 673 for the Memory IDs, and `left`/`width` equal to the vendor cell in the same column. Derive the expected height from the same pitch expression as `usage_bounds`, and do not hard-code a value that the formula does not produce.
  - Keep both test names.
- **`system_settings_test.odin`** (new; line 1 `#+test`, line 2 `#+build darwin`): the four pinned tests in §7.
- **A-S5-1 files (only after approval):**
  - `settings.odin` `settings_labels`:
    - add the `CPU` and `Memory` row names;
    - add one title per visible system cell, following the vendor rule: `Visible`/`Icon`/`Icon + value`, or "Included with value" when the value is on and the icon is off, at width ≥ 570; otherwise `✓  On`/`Off`;
    - anchor the help label to the last visible row among All/None, CPU and Memory, keeping the existing `bottom + 24 ≤ h` condition;
    - skip hidden rows.
  - `types.odin`: change only `PANEL_MAX_LABELS :: 64` to `PANEL_MAX_LABELS :: 72`.
  - `settings_test.odin` `usage_grid`: change only `n == 58` to `n == 65` (`:211`).
  - `usage_keyboard_test.odin`, only these two expectations:
    - `usage_keyboard_navigation` (`:67–70`): 8 Tabs from `USAGE_BUDGET_ICON` at 300×320 give `USAGE_BUDGET_PERCENT, USAGE_ALL, USAGE_NONE, SYSTEM_CPU_MENU, SYSTEM_CPU_ICON, SYSTEM_CPU_VALUE, USAGE_BACK, USAGE_TAB`;
    - `budget_submitted_pointer_and_keyboard` (`:140–143`): `USAGE_NONE` + Tab gives `SYSTEM_CPU_MENU` at both sizes.

  Record each old → new expectation and the reason in `progress.md`.

## 5. Patterns to imitate

- Vendor cell geometry: `usage.odin:usage_bounds` (`:188–206`).
- Vendor painting: `settings_layout.odin:settings_chrome` (`:159–173`).
- Vendor labels: `settings.odin:settings_labels` (`:182–206`).
- Keyboard harness: `usage_keyboard_test.odin` (driving the preserved `h_key` path).
- Pixel assertions: `settings_test.odin:settings_style`.

## 6. Pitfalls a careless implementation would hit

- The pitch divisor stays `/13`. Changing it would move every existing control, and `settings_style`, `usage_grid` and `usage_controls_do_not_overlap` would catch it.
- Hidden means zero bounds everywhere: not painted, not hit, skipped by Tab. The Memory row at 300×320 must yield `{}` and not a clipped rectangle.
- The Tab order comes from the protected loop. Do not try to change it. It follows the IDs and bounds automatically.
- At 960×720 the help label is **hidden**. Do not place it at All/None bottom + 8 any more, because it would overlap the CPU row.
- Without `PANEL_MAX_LABELS :: 72`, `add` silently drops the 65th and 66th labels, and the tests would not notice unless they count. `system_settings_drawing` counts.
- `settings_chrome`'s signature line must match `grep` exactly. The protected caller must compile unchanged.
- `system_ids_test.odin` gets `#+test` **first** (`check.py:901–903`). The older wording "`#+build darwin` kept above `#+test`" is wrong.

## 7. Tests (`system_settings_test.odin`; pinned names → cases)

- `system_settings_geometry`:
  - 960×720 → CPU and Memory cells visible at rows 631/673;
  - every pre-existing control keeps its exact bounds, checked against a table captured into `progress.md` before the first edit;
  - 300×320 → CPU visible (293–308), Memory `{}`.
- `system_settings_hit`: `usage_hit` at the center of each visible system cell → that ID; a point in the hidden Memory row at 300×320 → not a system ID.
- `system_settings_keyboard`:
  - 960×720, from `USAGE_NONE`, Tab → CPU Menu, CPU Icon, CPU Value, Mem Menu, Mem Icon, Mem Value, Back;
  - Shift-Tab reverses;
  - 300×320 skips Memory;
  - Space/Return produce a `Panel_Key` only for the submitted visible focus;
  - a queued Tab followed by Space is inert.
- `system_settings_drawing`:
  - each visible system cell paints non-background pixels inside its `usage_bounds`, and a hidden row paints nothing;
  - the labels `CPU`/`Memory` are present;
  - help is hidden at 960×720 and lies below the Memory row at 960×800;
  - the label count is 65 at 960×720.

The existing tests carry the §4 expectation deltas.

## 8. Verification (foreground; full output to `L/<step>.log`; record the exit status and log path in `progress.md`)

`L = tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings`, `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings`.

- **0.** The §0 gate passes. `mkdir -p L`, then `mkdir -p G` and `test -d G`, logged to `L/setup-generated-root.log` (session 6, SYS-DES-S6-03: there is no fallback). If either exits nonzero, record the log path and exit status in `L/progress.md`, run no compile, write no binary and report `blocked-generated-root`. Every `-out:` stays under `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings`. Then `shasum -a 256` of the six protected files → recorded. Capture the bounds table.
- **1.** `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
- **2.** Focused test, logged to `L/resident_app_test.log`:
  ```
  odin test odin/resident_app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=resident_app.system_id_contract,resident_app.legacy_usage_bounds_contract,resident_app.system_settings_geometry,resident_app.system_settings_hit,resident_app.system_settings_keyboard,resident_app.system_settings_drawing,resident_app.usage_keyboard_navigation,resident_app.budget_submitted_pointer_and_keyboard,resident_app.usage_failed_settings_frame_rejects_pointer,resident_app.usage_resize_discards_unsubmitted_candidate,resident_app.usage_promoted_icon_journey,resident_app.usage_back_keyboard,resident_app.usage_compact_legibility,resident_app.settings_style,resident_app.usage_grid,resident_app.settings_labels_are_bounded,resident_app.label_text_never_touches_a_saturated_slot,resident_app.settings_controls_use_visible_half_open_bounds,resident_app.usage_budget_targets_and_last_icon,resident_app.usage_hidden_targets_reject_hits,resident_app.usage_controls_do_not_overlap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings/resident_app_test
  ```
  → exit 0, and the log contains `Finished 21 tests`.
- **3.** `odin test odin/resident_app/policy -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings/resident_policy_test` → exit 0.
- **4.** Closure (README rule 10) with `G/deps-resident` and rule `-odin/sys_metrics/darwin` → `ok`.
- **5.** `python3 -B .agents/odin-safety/check.py odin/resident_app/usage.odin odin/resident_app/settings_layout.odin odin/resident_app/system_ids_test.odin odin/resident_app/system_settings_test.odin odin/resident_app/settings.odin odin/resident_app/types.odin odin/resident_app/settings_test.odin odin/resident_app/usage_keyboard_test.odin` → exit 0.
- **6.** `wc -l odin/resident_app/usage.odin odin/resident_app/settings_layout.odin odin/resident_app/settings.odin` → each < 1000.
- **7.** `shasum -a 256` of the six protected files → equal to command 0.
- **8.** `sed -n 1,2p odin/resident_app/system_ids_test.odin` → `#+test` then `#+build darwin`. Do the same for `system_settings_test.odin`.
- **9.** `grep -n "^settings_chrome :: proc(a:^Attempt,width,height:f64,sc:int) -> bool" odin/resident_app/settings_layout.odin` → exactly 1 line.
- **10.** `grep -n "settings_chrome(a,width,height" odin/resident_app/dashboard.odin` → line 359, with the protected hash unchanged.
- **11.** `grep -n "^PANEL_MAX_LABELS :: 72" odin/resident_app/types.odin` → 1 line.
- **12. Attribution gate**: every `edited:` path is in this plan's `writePaths`, including the A-S5-1 paths once approved, and each file's `shasum -a 256` equals its recorded `after`.

Sibling rule (README rule 9): 1A edits `app.odin`/`system.odin` at the same time. A diagnostic that points only into 1A's files is recorded as `blocked-by-sibling` and rerun after 1A's edit lands. Never edit those files.

## 9. Progress record and attribution (`L/progress.md`)

Record:
- the §0 gate result;
- the bounds table;
- hashes before and after each edit;
- every command with its exit status and log path;
- every expectation delta (old → new and the reason);
- drift notes.

End the file with:
```
## Attribution
edited:
- odin/resident_app/usage.odin before=<sha256> after=<sha256>
- odin/resident_app/system_settings_test.odin before=absent after=<sha256>
```

That is one line per changed file, in exactly this format.

## 10. Done criteria (mechanical)

- Either the §0 gate stopped the plan with `blocked-awaiting-scope-approval` and no edit, or commands 0–12 meet their expectations, including `Finished 21 tests`.
- The protected hashes are unchanged, nothing outside `writePaths` changed, and nothing is staged.
- `progress.md` holds the attribution block.

Reconcile (`afterWave1`) runs the combined 29-name test and the joined-tree check. A failure comes back here.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

Source: implementation-wave-outcome comm-000230, previous checkpoint `2a7740720786cb2e785148861d2a80275115627d`.

- **Blocker:** scope amendment A-S5-1. The evidence is the manifest's `approved: false`. The resume criterion is "Approve A-S5-1 and checkpoint the four amended writePaths."
- **Decision:** unchanged. A blocked-wave checkpoint amendment cannot grant Q6 (`design-docs/user-qa/system-monitor-defaults.md`, no default). Only an explicit user approval, applied through README "Q6 approval checkpoint", may set `approved: true` and append the four paths. The previous run's no-edit `blocked-awaiting-scope-approval` record (`L/progress.md`, `L/scope-gate.log`) is the correct behaviour. Plan ID, `writePaths`, `dependsOn` and the §0 gate are unchanged.
- **Closure note (from 1A's round-1 decision; still applies in session 6):** the manifest `closureChecker` now rejects `*_test.odin` only under `odin/` (D18). `vendor/gekko/accessibility/*_test.odin` no longer fails command 4. Your `#+test` edit to `system_ids_test.odin` is what makes the combined `odin/resident_app` closure print `ok`, and `afterWave1` step 2 checks it. Command 4 still requires `ok`.

## Amendment 2026-12-27 (session 6, Step 4: Q6 approval checkpoint; design rev 12 unchanged)

Source: the session-6 `workflowInput` approves Q6/A-S5-1 explicitly (`design-docs/user-qa/system-monitor-defaults.md` Q6 Answer). Also Step 2 S6-D2/S6-D3 and Step 3 acceptance comm-000252.

- **Applied in this checkpoint (before wave 0):** the manifest has `scopeAmendment.approved: true` and `approvedBy`, and 1B `writePaths` now include `odin/resident_app/settings.odin`, `types.odin`, `settings_test.odin` and `usage_keyboard_test.odin`, both in this plan's header and in the manifest. The manifest also gains a `sharedPathNotes` entry for each of them. The checkpoint commit makes these files clean at the capture HEAD. Wave 0 then writes their three `orchestration-changes.txt` lines with equal before/after digests. Never edit the manifest, README or this plan.
- **§0 gate 1 now prints `true`.** Run it anyway and record its output. If it prints anything else, the checkpoint did not land: stop with `blocked-awaiting-scope-approval` and no edit. The round-1 "Decision: unchanged" above is history.
- **§0 gate 3:** confirm the four A-S5-1 paths with `jq -r '.plans[] | select(.planId=="plan-sysmon-resident-settings") | .writePaths[]' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json`. Record that output.
- **Baseline drift since `f13bf3d`:** commit `c445c87` changed only 1A's `app.odin`, `system.odin` and `system_test.odin`, and none of this plan's files. The §1 line anchors for `usage.odin`, `settings_layout.odin`, `settings.odin`, `types.odin`, `system_ids_test.odin`, `settings_test.odin` and `usage_keyboard_test.odin` still hold. Verify each one with a fresh read before editing, and record any difference as drift.
- **A stale run artifact:** the session-5 `L/progress.md` and `L/scope-gate.log` (if `tmp/` still holds them) are not evidence for this run. Start a new `L/progress.md` and keep a single `## Attribution` block. Each `before` is the file's blob digest at the capture HEAD (`git show HEAD:<path> | shasum -a 256`, or `absent` for `system_settings_test.odin`).
- **Gates:** commands 0–12, with no generated-root fallback (S6-03). Command 2 must report `Finished 21 tests`, and command 11 must print `PANEL_MAX_LABELS :: 72`.
