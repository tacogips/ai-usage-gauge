# Adapt the app to the newest Gekko (`gauge-deps`)

**Outcome.** The app compiles with Gekko `ddeb3a9`, which includes the popover from this project's branch at `2a3ee61`.
Ordinary tray and dashboard interactions stay the same. The changed failure and activation behavior is listed below.
Raven and Quint did not move in this slice.

**Journey.** Left click on the status item opens the dashboard. Right click opens the popover. Refresh keeps it open and its
rows change in place; every other row closes it. All of this is as before. New: the tests publish the same popover that ships.

## What is really broken

The audit said `observe`, `observe_gp`, `hooks_armed`, `hooks_arm`, `hooks_reset` and `Mode_Observed` are gone. They are not.
They stand in `vendor/gekko/scene_paint/hooks.odin:58-135` and `odin/dashboard_paint/paint.odin:283-325` under
`when SCENE_PAINT_TEST_HOOKS` and `when DASHBOARD_PAINT_TEST_HOOKS`, as at the old pin. The audit compiled without these
two defines; `raven.json` and `odin/dashboard_paint/check.py:59` pass them. With them `dashboard_paint/replay` checks clean.
**Do not change or remove these calls.** The `raven_checked`, `transmute`, `tags` and missing `main` lines are the same at the old pin.

Its filter on `Error:` also hid the one real compile error, which has no such word: `Unhandled switch case: Stalled`.

| Library | Changed interface | Files here | Work |
| --- | --- | --- | --- |
| Gekko `window` | `Failure` has a new last value `Stalled` (`window/types.odin:230`) | `odin/resident_app/app.odin:626` | must handle it; stops `resident_app`, its `api_test` and `consumer`, and `gauge_app/app` |
| Gekko `accessibility` | imports its new packages `nodes` and `press` | `odin/resident_app/check.py:112` | closure check reports "unexpected directories" |
| Gekko `status_item` | `test_perform_action` accepts an item with a popover (`native.odin:882`) | `odin/tray_host/mapping.odin:70-71` | the switch `!ODIN_TEST` lost its reason; delete it |
| Gekko `status_item` | popover is built before the commit | none | behaviour note 1 |
| Gekko `window` | new hooks, `Config` fields, `Reason.Replaced`, more private names | none | all optional; no use here names a hidden one |
| Gekko `scene_paint`, `text` | label weight, sprite index | none | zero value keeps the old weight; pixel tests pass |
| Gekko `dialogs` | activates only an inactive accessory app | none | behaviour note 3 |

Found by type checking every package and its tests with the real flags at both pins, then by one build of each package named
under "Measured".

## Invariants

1. `classify` stays an exhaustive switch without `#partial`: the next new failure must stop the compiler again.
2. `Stalled` ends one attempt and is recoverable, like `Drain_Timeout`. It is never `.Terminal`, which would quit the app.
   Only Gekko's unattended mode produces it, and this app does not use that mode, so users cannot meet it today.
3. The spec that tests publish has the same `popover`, `primary_action_id` and `keep_open` as the shipped one.
4. Exactly one row is primary ("Dashboard", enabled), exactly one keeps the menu open (Refresh, also while it reads "Refreshing…").
5. The production closure of `resident_app` names each package. New ones are listed one by one, never by a prefix.

## Boundaries, API, ownership, failure

No package, public procedure, type or file format changes. `map_spec` stays package-private; its rows still borrow the model's
buffers for one facade call. No new allocation, thread, callback or pointer, so there are no new lifetimes. If Gekko cannot build the
popover, `si.attach` or `si.update` returns `Native_Failure`; `publish` (`host.odin`) already maps it to `Native_Error`,
keeps the installed revision and allows a retry. Gekko stores nothing on disk, and no reader or writer here changes, so old
settings need no conversion; `verify:settings-persistence` in the gate reads the saved records as before.

## Behaviour that changes because of Gekko (copy to the notes)

1. Popover cannot be built: before, attach succeeded and the item had no popover. Now attach or update fails and the previous
   menu stays. Reason: Gekko stages native objects before it commits. The app reports the error as for any refused update.
2. A popover row whose action is refused no longer closes the popover; it closes only when the action was queued or the queue
   was full. The popover and its button also have accessibility labels now.
3. The file dialog does not activate the app again when it is already active. The app is an accessory, so an inactive one still activates.
4. Activation of the dashboard is unchanged: Gekko's "once per process" rule is for ordinary runs, and `run_resident`, used here, still activates on every open.

## Lean and Quint

Nothing new. There is no new state, transition or arithmetic here: one case joins an existing class and two constants lose a test
switch. Gekko proves the popover state (`status_item/state/popover.odin`, `lifecycle.qnt`). Existing models stay as they are.

`verify:formal` exists already, is the first entry of `[tasks.test] depends`, and keeps exactly this content:

```toml
[tasks."verify:formal"]
description = "Check this project's proofs, models, generated code and replays"
depends = ["builds:prepare"]
run = "bin/raven verify --jobs 2"
```

## Acceptance

| Check | Expected outcome | Implementation result |
| --- | --- | --- |
| `odin check` of `resident_app`, `gauge_app/app`, `tray_host` with flags | exit 0; at the base the first two fail | all passed |
| `tray_host.mapping_popover_contract` (new) | one enabled Dashboard primary action and one keep-open Refresh row in both refresh states | passed; three private mutations detected |
| `tray_host.fixture_perform_id_initial_revision` (exists) | queues Refresh through the popover-backed publication at its initial revision | passed |
| `resident_app.exec_stalled_window_is_recoverable` (new) | one ended attempt, phase `Retired`, no terminal error, as for `Allocation` | passed; terminal and omitted cases detected |
| `test_compiled_panel_dependency` (exists, extended) | real closure accepted; without `press` "missing directories" | passed |
| `mise run --jobs 2 verify:formal` | proofs, models, generated bindings and replays pass | 129 passed, 20 planned skips |

Controls, each tried in a private copy:

| Mutation | Test that must fail | Message |
| --- | --- | --- |
| `popover = false` | `mapping_popover_contract` | "the menu stays open only as a popover" |
| `primary_action_id = 0` | same | `expected primary to be 1, got 0` |
| `keep_open = false` | same | `expected kept to be 1, got 0` |
| `Stalled` moved to `.Terminal` | `exec_stalled_window_is_recoverable` | `first_terminal.code to be None, got Window` |
| `Stalled` removed | compiler | `Unhandled switch case: Stalled` |

Measured with both edits in a private copy, `-o:none`, memory checks on: `tray_host` 14 scenarios, `resident_app` 132,
`dashboard_scene` 73, `dashboard_paint` with hooks 21, `gauge_app/app` 25 selected; all pass. Not run: the live window and bundle
checks, the replays, the models and the whole suite. The gate runs them.

## Instructions

Flags: `F="-vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap"`.

1. `odin/resident_app/app.odin:631`: append `.Stalled` after `.Loop_Exited` in the case that returns `.Attempt`.
2. `odin/tray_host/mapping.odin:70-71`: write `popover = true,` and `primary_action_id = primary_id,`, aligned as now.
   Leave the `!ODIN_TEST` of the credit rows in line 53; it has nothing to do with Gekko (see "Left open").
3. `odin/tray_host/host_test.odin`: add `mapping_popover_contract` after `mapping_maximal_fixture`. For `refreshing` false and
   true: fresh `p.Core` with the same deferred cleanup, `inp.refreshing`, `mapped`, `map_spec`. Expect `spec.popover`; count rows
   whose nonzero id equals `primary_action_id` (title "Dashboard", enabled) and rows with `keep_open` (title "Refresh" or
   "Refreshing…"). Both counts are 1.
4. Add that name to `NATIVE` in `odin/tray_host/check.py:160` and to the `tray-host` list of `verify:settings-clarity` in `mise.toml`.
5. `odin/tray_host/check.py`: add `MAPPING_MUTATIONS` with the first three controls above (file `mapping.odin`, exact old and new
   text, expected message). Add their anchors to the list in `negative_controls`. Run them in `source_controls`, each in
   its own copy: `copy_sources(root, ["tray_host", "tray_host/portable"])`, links from `root/vendor/gekko` and `root/vendor/raven` to
   the checkout, `odin test` with `GEKKO`, `MEM`, inline and the one test name, `expect_rc=1`, and the expected message in the
   output. A compile error is not a detection.
6. `odin/resident_app/executor_test.odin`: add `exec_stalled_window_is_recoverable` after
   `exec_window_allocation_failure_retires_only_this_attempt`, same setup, failure `.Stalled`, plus `first_terminal.code` `.None`.
7. `odin/resident_app/check.py:112`: add `vendor/gekko/accessibility/nodes` and `.../press` to `TRANSITIVE_DIRS`.
   `tests/test_resident_mirror.py`, `test_compiled_panel_dependency`: assert both are in `actual` and add the case
   `(actual - {press}, "missing directories")`.
8. After each edit run the `prebuild` type check. It passes no collection, so it leaves the Gekko packages "to their build":
   also run `odin check P $F [-no-entry-point]` for the three packages of the first acceptance row.
9. Build `tray_host` and `resident_app` tests once per flag set with `-o:none` and select the scenarios with `-tests:`.
   Check the `Finished N tests` line to confirm the requested scenarios ran.
10. Run `tests/test_resident_mirror.py`, `mise run verify:check-modes`, the safety checker with `--base 6bd4557`, and once
    `ODIN_CHECK_CONTROLS=1 python -B odin/tray_host/check.py`. Do not start the whole suite. Copy the behaviour list into the notes.

## Gekko gaps

- Title bar color and window appearance: `dashboard.odin:252-296` walks AppKit views itself. Needed: `Config.titlebar_color` and
  a dark `Config.appearance_name`.
- Bring a resident window to the front over other apps: `activate_front` (`dashboard.odin:304`) sends `activateIgnoringOtherApps:`.
  `request_focus` uses the cooperative call. Needed: `request_focus(w, ignoring_others = true)`.
- No defect was found in `vendor`. This slice saw no code that Emaki and Bukko share.

## Left open

- The credit rows still differ in tests (`mapping.odin:53`); the shipped text without an image is not tested.
- `run_resident_unattended` and `attach_unattended` could run the live checks without a visible window or status item. Worth a slice of its
  own: it changes what those checks prove.
