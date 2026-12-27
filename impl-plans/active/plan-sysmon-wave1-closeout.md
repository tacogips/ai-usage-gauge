# Implementation Plan: `plan-sysmon-wave1-closeout`

- **planId**: `plan-sysmon-wave1-closeout`
- **planPath**: `impl-plans/active/plan-sysmon-wave1-closeout.md`
- **wave / dependsOn**: session-6 **wave 2**, `dependsOn: ["plan-sysmon-resident-runtime", "plan-sysmon-resident-settings"]`. It runs alone. `plan-sysmon-gauge-app` (now wave 3) depends on it.
- **designReference**: `design-docs/specs/design-system-monitor.md` §21 "Session-5 Reconcile order" (`afterWave1` steps 3–6), §10 "Flag and mode alignment (Reconcile step 0b)", D19; `impl-plans/active/README-sysmon.md` steps 0b and 0c and the "`afterWave1`" list.
- **Created by**: Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1, session 6). See §8.
- **writePaths**:
  - `mise.toml` (step 0b flag and mode additions only)
  - `tests/settings_gesture.py` (step 0b, lines 59–62 only)
  - `odin/gauge_app/check.py` (step 0b, lines 641–652, 687 and 701 only)
  - `odin/resident_app/check.py` (step 0b, `TEST_FLAGS` lines 53–58 only)
  - `tmp/sysmon-cpu-mem-20261227/reconcile/check-modes-alignment.log` (the 0b completion log. This is the exact file the `afterWave2` precondition reads.)
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-wave1-closeout` (this plan's log root and progress record; artifact root)
  - The nine archive-only log roots for the 0c logs, each one an artifact root: `tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard`, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-panel-order`, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-core`, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler`, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract`, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model`, `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate`, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel`, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host`
- **External generated roots (not in `writePaths`)**: `.raven/sysmon-cpu-mem-20261227/plan-sysmon-wave1-closeout`, plus each archive-only plan's `G` (`.raven/sysmon-cpu-mem-20261227/<planId>`), which step 0a created in wave 0. The 0c binaries and ITF traces go only there.
- **sharedPaths**: `[]`
- **artifactRoots**: the closeout log root plus the nine archive-only log roots above.
- **Progress record**: `tmp/sysmon-cpu-mem-20261227/plan-sysmon-wave1-closeout/progress.md`

## 1. Intent and context

The design's `afterWave1` stage is ordered: (1) worker statuses and protected hashes, (2) the combined 29-test run and strict closure, (3) the joined-tree check, (4) step 0b, (5) step 0c, (6) dispatch gauge-app. In session 6, the serial reconcile node after wave 1 ran steps 1–3. Step 3 ran as an isolated-output precheck. It did not run 0b or 0c, and it listed them as `notRunHere`. The gauge-app worker then correctly stopped with `blocked` (`tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/readiness.log`), because its plan requires 0b and 0c before it starts.

The orchestrator has no pre-wave-2 Reconcile stage that runs repository writers. This mirrors the session-5 decision for `beforeWave1` (`plan-sysmon-wave1-baseline`). So this one-worker wave executes the rest of `afterWave1`, in the design order:
- adopt step 3's recorded result;
- run step 0b;
- run step 0c.

Gauge-app is dispatched only after this plan is accepted. The design order and content are unchanged. Only the executor is different.

## 2. Plan-level clarifications (report each one in the final report)

1. **Executor.** This wave-2 plan runs `afterWave1` steps 3 (adoption), 4 (0b) and 5 (0c). Gauge-app moves to wave 3. The Step 8 archive has 17 files: 15 plans, README-sysmon.md and the manifest.
2. **Step 3 is adopted, not rerun.** The joined-tree check already ran on the stable joined tree after both wave-1 workers stopped. Evidence:
   - Log `tmp/sysmon-cpu-mem-20261227/reconcile/serial-wave-002/joined-tree-precheck.log` reads `violations 0` / `exit=0`.
   - It used the literal `--baseline-sha 0e1fdda814390ecd323b1e25765e9a0aa73118208b9f44c0a09075a066033dcf` and `--script-sha d6480e6c356be95f2f12a924d091a7a3d9eaec64fa832c367253c8468737bb3b`.
   - It ran in the isolated `--out tmp/sysmon-cpu-mem-20261227/reconcile/serial-wave-002/joined-tree-precheck`, which holds byte-identical copies of `tree-before-wave1.json`, `orchestration-changes.txt` and `protected-before.log`, plus the check's own `tree-after-wave1.json` (head `34dd1e9…`, 413 entries, no `plan-sysmon-gauge-app` path).

   A rerun now would compare a tree that also holds the blocked gauge-app readiness log and this amendment's checkpoint. Neither is in the wave-1 scope, so a rerun is not a valid afterWave1 audit. Never edit `joined_tree.py` and never recapture. Step 3 is satisfied when §4 step 2 proves the precheck evidence is intact and that the nine wave-1 files have not changed since the check.
3. **Worker exception.** The general rule is "workers never run `mise run verify:*`". This plan alone may run `env -u ODIN_CHECK_RELEASE mise run verify:check-modes`, the 0b completion check. That task is pure Python (`tests/check_modes/check.py`, `tests/check_modes/test_check.py`). It may also run the nine 0c recheck command lists verbatim, which include `lean` and `quint` for panel-order. It runs alone in its wave, so the serialization rule still holds.

## 3. Non-goals and forbidden actions

- Do not edit any file outside `writePaths`. This includes every `odin/**/*.odin` file, all of `odin/gauge_app/app/`, the protected six, `impl-plans/**` and `design-docs/**`. Every file in `tmp/sysmon-cpu-mem-20261227/reconcile/` other than `check-modes-alignment.log` is off limits too. In particular `joined_tree.py`, `tree-before-wave1.json`, `orchestration-changes.txt`, `protected-before.log` and `serial-wave-002/**` must stay byte-identical.
- Do not touch the README "Do not touch" list for 0b: the valid `$modes` loops, the `run_odin` body (`mise.toml:592`), `odin/tray_host/check.py`, `odin/tray_model/check.py`, `odin/dashboard_scene/check.py`, `odin/dashboard_paint/check.py`, `tests/stage2_itf.py`, `tests/stage3_quint_connect.py`, `odin/usage_windows/tools/verify.py` and `scripts/migration/surface_live.py`.
- Do not add `verify:sys-metrics`. That is gauge-app's edit.
- 0b adds flags only. Never change test names, counts, `grep` assertions or other flags, and never remove an existing flag.
- Do not run `build:port-raven`, `.raven/raven`, `deps.py`, `mise run test`, or any `mise run verify:*` other than `verify:check-modes`.
- Do not repair a failing 0c recheck. Record it and report `blocked`. The failure is owned by the plan whose path the diagnostic names: 1A or 1B for `odin/resident_app/**`, otherwise a scope blocker.
- Do not run git commit, add, stash, checkout, reset, worktree or branch.

## 4. Steps (foreground, from the repository root; record each exit status and full log path in progress.md; a failed step stops everything after it)

1. **Roots**: `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-wave1-closeout .raven/sysmon-cpu-mem-20261227/plan-sysmon-wave1-closeout`, then `test -d` on both, and `test -d` on the nine archive-only `tmp/…/<planId>` and `.raven/…/<planId>` roots. Log `L/roots.log`. Any failure → `blocked-generated-root`.
2. **Step 3 adoption** (log `L/afterwave1-step3-adoption.log`). Each check must pass:
   - `shasum -a 256 tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py tmp/sysmon-cpu-mem-20261227/reconcile/orchestration-changes.txt` prints exactly `0e1fdda8…3dcf`, `d6480e6c…bb3b` and `d20e4a3e…4fdc`. Write the full values; they are in §2.2 and the manifest.
   - `cmp` of each of the three copies in `serial-wave-002/joined-tree-precheck/` (`tree-before-wave1.json`, `orchestration-changes.txt`, `protected-before.log`) against its `reconcile/` original → exit 0.
   - `grep -x 'violations 0' …/joined-tree-precheck.log` and `grep -x 'exit=0' …/joined-tree-precheck.log` → exit 0.
   - `jq -r .head …/joined-tree-precheck/tree-after-wave1.json` → `34dd1e9feec2e1bf382c96532373fe357c4f1d57`.
   - For each of the nine wave-1 files (`odin/resident_app/system_test.odin`, `usage.odin`, `settings_layout.odin`, `system_ids_test.odin`, `system_settings_test.odin`, `settings.odin`, `types.odin`, `settings_test.odin`, `usage_keyboard_test.odin`): `jq -r '.entries["<path>"].digest'` on the precheck's `tree-after-wave1.json` must equal the current `shasum -a 256 <path>`. This proves nothing has changed since the check. Also `git diff --quiet HEAD -- odin/resident_app/system.odin odin/resident_app/app.odin odin/resident_app/tray.odin` → exit 0.
   - `grep -c 'Finished 29 tests' tmp/sysmon-cpu-mem-20261227/reconcile/serial-wave-002/resident_app_test-29.log` → 1, and `grep -x ok tmp/sysmon-cpu-mem-20261227/reconcile/serial-wave-002/closure.log` → exit 0. These are afterWave1 steps 1–2 as recorded.
   - `shasum -a 256 -c tmp/sysmon-cpu-mem-20261227/reconcile/protected-before.log` → 6/6 OK.
3. **Step 0b** (README "0b. Flag and mode alignment", unchanged in content). Edit each file only after a fresh read, and record `shasum -a 256` before and after each file in `L/step0b-hashes.log`. Match every site by task name and package path; the line numbers are hints only. Apply exactly the README "AppKit sites" table and the "Mode-only sites" table:
   - `mise.toml`: 9 AppKit lines and 8 mode-only lines;
   - `tests/settings_gesture.py:59–62`;
   - `odin/gauge_app/check.py:641–652` and `687`, `701`, using `"-o:" + check_modes.modes()[0]` (import `check_modes` the way existing helper-importing drivers do, if the file does not already import it);
   - `odin/resident_app/check.py` `TEST_FLAGS`: add `"-define:ODIN_TEST_THREADS=1"`.

   Pitfalls:
   - A line already containing a valid `-o:"$mode"` loop or `-debug` is left alone.
   - Do not add AppKit defines to non-AppKit packages.
   - Keep TOML string quoting intact. Afterwards run `python3 -B -c "import tomllib,sys; tomllib.load(open(sys.argv[1],'rb'))" mise.toml` → exit 0.
4. **0b completion check**: append to `tmp/sysmon-cpu-mem-20261227/reconcile/check-modes-alignment.log`, each command followed by `exit=<n>`:
   - `grep -nE "odin test .*(gauge_app/app|resident_app|p/app)" mise.toml`: every line shows `-define:ODIN_TEST_INLINE=true`, `-define:ODIN_TEST_THREADS=1` and an `-o:`. Line 550 (`verify:settings-clarity` `run_odin`) has `-o:none`.
   - `grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug"` prints exactly one line, the `verify:settings-persistence` `run_odin` body (line 592). Before 0b it printed 16 lines.
   - `grep -n` of each Python site, showing the added flags.
   - `env -u ODIN_CHECK_RELEASE mise run verify:check-modes` → exit 0.

   The last line of the log must be `0b completion: PASS`, written only if all four checks pass.
5. **Step 0c**: run each `acceptedDependencies[].recheck` list from `impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` verbatim, in manifest order. Each command writes `tmp/sysmon-cpu-mem-20261227/<planId>/afterwave1-recheck-<k>.log`, where k is the 1-based index within that plan, followed by `exit=<n>`. Binaries go only to each plan's existing `-out:` under its `G`. Expected results (README 0c):
   - policy 22/22;
   - dashboard_scene 21; gauge_app/app 146+;
   - sys_metrics 4/4; darwin 2/2;
   - resident-contract `Finished 2 tests`;
   - tray_model 94/94;
   - Lean and Quint commands exit 0.

   Record a one-line summary per plan in progress.md.
6. **Final hashes**: `shasum -a 256 mise.toml tests/settings_gesture.py odin/gauge_app/check.py odin/resident_app/check.py tmp/sysmon-cpu-mem-20261227/reconcile/check-modes-alignment.log`, written into progress.md and the final report. Then `shasum -a 256 -c tmp/sysmon-cpu-mem-20261227/reconcile/protected-before.log` → 6/6 OK. Then `git diff --cached --quiet` → exit 0.

## 5. Tests and evidence (situation → expected)

- Precheck copies equal the originals and the nine digests are unchanged → step 3 adopted (`L/afterwave1-step3-adoption.log` ends `adopted`).
- Any digest mismatch or hash difference → `blocked`, with the failing line, and no 0b edit.
- After 0b, the modeless `odin test` count is 1 and `verify:check-modes` exits 0 → `0b completion: PASS`.
- `odin/resident_app/check.py` `TEST_FLAGS` contains `-define:ODIN_TEST_THREADS=1` exactly once.
- Each of the 9×k recheck logs ends `exit=0` with the expected count.

## 6. Done criteria (mechanically checkable)

- `L/afterwave1-step3-adoption.log` ends with `adopted`.
- `tail -1 tmp/sysmon-cpu-mem-20261227/reconcile/check-modes-alignment.log` = `0b completion: PASS`.
- `grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug" | wc -l` = 1.
- Every `tmp/sysmon-cpu-mem-20261227/<archive-only planId>/afterwave1-recheck-*.log` ends with `exit=0`, and there are 31 logs in total (3+10+2+2+3+2+3+3+3 commands, in manifest order).
- The four 0b files differ from HEAD only by added flags (`git diff -U0 -- <file>` shows no removed flag, test name or assertion), and nothing else changed outside `writePaths`.
- Protected 6/6 OK; nothing staged; `joined_tree.py`, `tree-before-wave1.json` and `orchestration-changes.txt` still hash to the literal values.

## 7. Progress record

`tmp/sysmon-cpu-mem-20261227/plan-sysmon-wave1-closeout/progress.md` records:
- each step with its exit status and log path;
- the step0b before/after hashes;
- the 0c per-plan summary;
- the final report hashes.

Write nothing under `impl-plans/progress`.

## 8. Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- Blocked plan: `plan-sysmon-gauge-app`. Dependency: "Serial afterWave1 Reconcile steps 0b and 0c". Evidence: `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/readiness.log`. Resume criterion: "Complete and record successful afterWave1 steps 0b and 0c in the required order, then redispatch plan-sysmon-gauge-app."
- Decision: this plan is created as the wave-2 executor of `afterWave1` steps 3 (adopted), 0b and 0c. `plan-sysmon-gauge-app` moves to wave 3 with `dependsOn` adding `plan-sysmon-wave1-closeout`.
- The four 0b files have one owner in this wave. `mise.toml` returns to gauge-app in wave 3 (README "`mise.toml` is edited by whichever of 0b and gauge-app runs first, and each keeps the other's additions").
- No design change: the design order (step 3 → 0b → 0c → dispatch) and content are unchanged.
- `afterWave2` keeps its 0b precondition (now satisfied by this plan's log) and `step0c again`.
- Previous checkpoint `34dd1e9feec2e1bf382c96532373fe357c4f1d57`.
