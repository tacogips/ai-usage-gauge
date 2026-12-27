# System monitor implementation plans (shared rules)

Source of truth: `design-docs/specs/design-system-monitor.md` revision 12 (§21, session 5), accepted by Step 3 review comm-000209. Revision 11 was accepted earlier in comm-000173, and revisions 3, 4 and 8 in comm-000008, comm-000063 and comm-000112. The user QA defaults Q1–Q5 are in `design-docs/user-qa/system-monitor-defaults.md`. Q6 (scope amendment A-S5-1) has **no default** and needs explicit user approval before `plan-sysmon-resident-settings` edits anything.

Issue: the effective `workflowInput` of `opus-terra-design-and-implement-review-loop-session-5`, "Finish final sysmon resident-app (split into 2 parallel plans) and gauge-app wiring, then archive all completed plans". `workflowMode: issue-resolution`, `gitPush=false`. No GitHub issue or Codex reference applies.

**Session 7 overrides everything below (2026-12-27, `opus-terra-design-and-implement-review-loop-session-7`, Step 3 comm-000311).**
- Only `plan-sysmon-gauge-app` is active: wave 1, `dependsOn: []`, no readiness gate. The 13 other plans are committed at HEAD `20e3d72` and are archive-only. None of them is dispatched or rechecked.
- The plan's "Amendment 2026-12-27 (session 7)" section and the dispatch JSON `reconcile.afterGaugeApp` are the only executable gates. The topology table, rule 9, rule 10, the "Reconcile stage" steps 0a/0b/0c and R1–R4/R6, the "Session-5 Reconcile order", the session-5 manifest checks and the session-5 Step 8 below are history.
- Rules still in force: 1 (protected files), 2, 3 (output roots `G`/`L`, `-o:none`, no worker `mise run`), 3a (AppKit defines for `odin/gauge_app/app`), 4 (fresh reads, hashes, drift), 5, 6 (progress in `L/progress.md`; no Attribution block needed), 7 (per-plan safety check), 8. R5 recovery and the native-stage classification apply to `afterGaugeApp` step 5, and R7 applies to the Step 8 commit.
- Step 8 archives 17 files: the 15 plan files, this README and `sysmon-cpu-mem-20261227-dispatch.json`.
- Round-1 checkpoint amendment (2026-12-27, integration-paths-outside-writePaths, after b5638dd), following the plan's "Amendment 2026-12-27 (integration-paths-outside-writePaths, round 1)" section:
  - INT-S7-01: the `mise.toml` `odin test` lines become package-first.
  - INT-S7-02: the gauge-app writePaths gain six `odin/gauge_app` files, for safety findings only.
  - `odin/tray_host/consumer/main.odin` is scope amendment A-S7-1 (`approved:false`). `afterGaugeApp` step 1 and Step 8 stay blocked until user-QA Q7 in `design-docs/user-qa/system-monitor-defaults.md` is answered.
- Round-2 checkpoint amendment (2026-12-27, after 797f101, last round), following the plan's "Amendment 2026-12-27 (integration-paths-outside-writePaths, round 2)" section:
  - A-S7-2 (user-QA Q8, test infrastructure only) adds `odin/resident_app/system_test.odin`, `odin/dashboard_scene/check.py`, `odin/dashboard_paint/check.py` and `odin/tray_model/check.py` to the writePaths, for INT-S7-R2-01..03.
  - `odin/tray_host/consumer/main.odin` is owned conditionally. It may be edited only after a Q7 Answer (a).

**Session 5 overrides.** Where this README's session-3/4 text conflicts with the "Session 5" sections below (topology, rules 6 and 9, Reconcile order, manifest checks), the session-5 text wins.

## Plans and waves (design §20, session-4 topology, D21)

Nine plans are committed. They are **archive-only accepted dependencies**: never dispatched, only rechecked in Reconcile (step 0c and again in the final `afterWave2` stage), then archived at Step 8. Session 4 is serial because `odin/gauge_app/app/main.odin:22` imports `resident_app`.

| Wave | planId | dependsOn | State |
|---|---|---|---|
| committed | `plan-sysmon-policy-guard` | – | commit `350bb50` |
| committed | `plan-sysmon-panel-order` | – | commit `350bb50` |
| committed | `plan-sysmon-core` | – | commit `2406274` |
| committed | `plan-sysmon-darwin-sampler` | – | commit `2406274` |
| committed | `plan-sysmon-resident-contract` | – | commit `2406274` |
| committed | `plan-sysmon-tray-model` | – | HEAD `820c9c0` |
| committed | `plan-menubar-remaining-rate` | – | HEAD `820c9c0` |
| committed | `plan-sysmon-dashboard-panel` | – | HEAD `820c9c0` |
| committed | `plan-sysmon-tray-host` | – | HEAD `820c9c0` |
| superseded | `plan-sysmon-resident-app` | – | never implemented; split into 1A and 1B in session 5; archive only |
| 0 | `plan-sysmon-wave1-baseline` | – | session 5: executes `beforeWave1` (checks 1–3, 0a, self-test, capture) |
| 1 (parallel) | `plan-sysmon-resident-runtime` (1A) | `plan-sysmon-wave1-baseline` | session 5 |
| 1 (parallel) | `plan-sysmon-resident-settings` (1B; edits only after Q6 approval) | `plan-sysmon-wave1-baseline` | session 5 |
| 2 | `plan-sysmon-wave1-closeout` | `plan-sysmon-resident-runtime`, `plan-sysmon-resident-settings` | session 6 round 1: executes `afterWave1` steps 3 (adopted precheck), 0b and 0c |
| 3 | `plan-sysmon-gauge-app` | `plan-sysmon-resident-runtime`, `plan-sysmon-resident-settings`, `plan-sysmon-wave1-closeout` | after `afterWave1` passes (session 6 round 1: wave 3) |
| archive | 17 files: the 15 plan files (nine committed, the superseded resident-app, baseline, 1A, 1B, closeout, gauge-app), this README and `sysmon-cpu-mem-20261227-dispatch.json` move to `impl-plans/completed/` | after the `afterWave2` Reconcile stage | workflow `plan-archive` node (Step 8) |

Before editing, each active plan reads the current file and keeps the committed names and contracts. It never recreates scaffolding that is already there.

A file has two owners only when one owner runs strictly after the other:
- `odin/resident_app/usage.odin`, `system_ids_test.odin`: first committed `plan-sysmon-resident-contract`, then `plan-sysmon-resident-settings` (session-5 wave 1). `odin/resident_app/check.py` is edited only by Reconcile step 0b (`TEST_FLAGS` define only), in `afterWave1` after the joined-tree check.
- `mise.toml`: Reconcile step 0b (in `afterWave1`, before gauge-app is dispatched), then `plan-sysmon-gauge-app` (wave 2), which reads it fresh and keeps the 0b additions. gauge-app adds only `verify:sys-metrics`.
- `tests/settings_gesture.py` and `odin/gauge_app/check.py`: Reconcile step 0b only. No plan edits them.
- Session 6 round 1: step 0b on these four files (`mise.toml`, `tests/settings_gesture.py`, `odin/gauge_app/check.py`, `odin/resident_app/check.py`) is executed by `plan-sysmon-wave1-closeout` (wave 2). Gauge-app then edits `mise.toml` in wave 3. Each wave has one owner.

## Rules for every plan

1. **Protected files.** Never modify, revert, format or stage these files:
   - `odin/dashboard_surface/design.md`
   - `odin/dashboard_surface/tests.md`
   - `odin/resident_app/dashboard.odin`
   - `odin/resident_app/dashboard_surface_live_test.odin`
   - `odin/resident_app/dashboard_test_hooks.odin`
   - `scripts/migration/surface_live.py`

   Never add a value to an enum that `odin/resident_app/dashboard.odin` switches over completely, especially `ds.Toolbar`.
2. **No vendored changes.** Never change `vendor/gekko` or `vendor/raven`.
3. **Modes and output roots (design §10, SYS-DES-13; replaces the round-1 single tmp root).**
   - Use `odin check` for compile checks. Every `odin test` uses `-o:none`, never `-o:speed`. Per-plan gates run with `ODIN_CHECK_RELEASE` and `GAUGE_G2` unset.
   - Each plan has two output roots, and no other plan shares either. Only `L` is a repository path: it is in the plan's `writePaths` and is its only `artifactRoots` entry. `G` is an external generated root. It is declared as `externalGeneratedRoot` in the dispatch manifest and never appears in `writePaths` or `artifactRoots`, because `.raven` resolves outside the working directory (plan-contract-validate round 1, comm-000116). AGENTS.md and this rule authorize writes inside your own `G`:
     - `G = .raven/sysmon-cpu-mem-20261227/<planId>` (generated root; external, not tracked). Every `-out:` binary, object file, closure export (rule 10), ITF trace and generated fixture goes here. `.raven` is a symlink into the per-checkout Raven build directory (resolved now: `/Users/taco/.builds/raven/ai-usage-gauge-dc18e8fd4da8c987`). Each worker creates its own `G` as its first command (`mkdir -p G`, then `test -d G`; blocked-wave round 1). A missing `G` is never a blocker. `mkdir -p` also creates the shared parent `.raven/sysmon-cpu-mem-20261227` if it is absent in the worker's view, and concurrent `mkdir -p` calls on distinct `G` paths are safe. **Session 6 (SYS-DES-S6-03): there is no fallback.** The earlier `G' = L/bin` rule is history and is not executed. The worker logs `mkdir -p G` and `test -d G` to `L/setup-generated-root.log`. A successful setup is a precondition for every `odin check`, `odin test`, `odin build` and `deps-*` step. If either command exits nonzero, the worker records the full log path and exit status in `L/progress.md`, runs no compile, writes no binary anywhere (in particular nothing under `tmp/`), and reports `blocked-generated-root`. Workers only write inside their own `G`, and never create anything else at the `.raven/` top level.
     - `L = tmp/sysmon-cpu-mem-20261227/<planId>` (log root). Every verification log goes here as `L/<step>.log`. A log holds the full combined output, and the progress log records the command, its exit status and the log path. Binaries never go to `L` (session 6: no exception). Logs never go to `G`. Run `mkdir -p L` before the first command.
   - Never run `odin build` or `odin test` without an `-out:` inside your own `G`.
   - Workers never run the shared Raven-home writers: `mise run build:port-raven`, `.raven/raven …`, `deps.py`, `mise run verify:*`, the package `check.py` drivers, `tests/test_resident_mirror.py`. These run only in the serial Reconcile stage.
   - This repository has no `target/`. No plan creates, requires or reads it. `tmp/` is not gitignored, so never stage anything under it. A truncated log is not a pass.
3a. **AppKit and `resident_app` test policy (design §10).**
   - Every `odin test odin/gauge_app/app` passes `-o:none -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1`. A run without both defines is never recorded as a pass.
   - Never run a full `odin test odin/resident_app`. Every run passes both AppKit defines and a literal `-define:ODIN_TEST_NAMES=` list. The list never contains `resident_app.dashboard_surface_live`. Never pass `SETTINGS_GEOMETRY_REPLAY`, `GAUGE_GESTURE_VECTORS`, `VISUAL_PATH`, `SURFACE_*` or `GAUGE_*_FIXTURE`.
   - The log must report `Finished N tests`, where N is the length of the list. A smaller N fails the gate.
   - `odin/resident_app/policy` is a separate headless package. Test it as a whole.
4. **Ownership and drift.**
   - Edit only your own `writePaths`.
   - Before each edit, read the file fresh and record `shasum -a 256 <file>` in your progress log (session 5: `tmp/sysmon-cpu-mem-20261227/<planId>/progress.md`, rule 6). Record it again after the edit.
   - If an owned file changed between your read and your write, or a non-owned file you rely on changed shape, stop and log the drift. Never merge blindly: serial repair happens after the wave joins.
   - Your plan file is the immutable intent snapshot. Do not edit it.
5. **Git.** Never run git commit, stash, checkout, reset, worktree or branch commands. The workflow commits serially.
6. **Progress log (session 5, SYS-DES-S5-01).** Each session-5 plan writes its progress record only to `tmp/sysmon-cpu-mem-20261227/<planId>/progress.md` (inside its log root). The wave-0 baseline plan writes `tmp/sysmon-cpu-mem-20261227/reconcile/progress-wave1-baseline.md`. No plan writes under `impl-plans/progress/`, and progress records are never staged or committed. Record:
   - each task started and finished;
   - hashes before and after each edit;
   - every verification command with its exit status and full log path `L/<step>.log`;
   - every changed test expectation, as old → new with the reason;
   - every deviation from the plan, with the reason;
   - for 1A and 1B, a final `## Attribution` block: `edited:` followed by one line per changed file, `- <path> before=<sha256|absent> after=<sha256>`.
7. **Memory safety.** Follow `.agents/odin-safety/GUIDE.md`. Per plan, run `python3 -B .agents/odin-safety/check.py <owned .odin files>` and require exit 0. The repo-wide `mise run verify:safety` runs only in Reconcile.
8. **File size.** Production `.odin` files stay under 1,000 lines. Check with `wc -l`.
9. **Sibling attribution.** Some gates compile a package that a same-wave sibling is editing:

    | Wave | Plan | Gate | Sibling |
    |---|---|---|---|
    | 1 (session 5) | `plan-sysmon-resident-runtime` (1A) | commands 1–4 (`odin/resident_app`) | `plan-sysmon-resident-settings` (1B) |
    | 1 (session 5) | `plan-sysmon-resident-settings` (1B) | commands 1–4 (`odin/resident_app`) | `plan-sysmon-resident-runtime` (1A) |
    | 0, 2 | baseline, gauge-app | – | none |

    - 1A and 1B compile the same package. A diagnostic that points only into the sibling's `writePaths` is recorded with its log path as `blocked-by-sibling` and rerun after the sibling's edit lands (R1). A worker never edits sibling files. Neither needs the other's names: each one's tests use only its own new names.
    - A worker never checks a checkout-wide `git diff` against its own paths. It checks only its own `## Attribution` entries (rule 6). The joined tree is audited serially in `afterWave1`.
    - gauge-app (wave 2) compiles `odin/resident_app` only after both Wave-1 plans and `afterWave1` have passed. A gauge-app diagnostic that points only into a Wave-1 plan's `writePaths` goes back to that plan for serial repair.
    - A diagnostic in your own files is yours to fix.
    - A plan is complete only when all its gates pass on the joined tree. A gate still blocked after the join is reported as blocked, never as passed.
10. **Plan-local dependency closure.** This replaces `deps.py` inside a plan. `<tag>` is a short name:
    ```sh
    mkdir -p G/deps-<tag>
    odin build <package> -build-mode:obj -no-entry-point -o:none <collection flags> -custom-attribute:raven_checked,raven_wrap -out:G/deps-<tag>/entry.o -export-dependencies:json -export-dependencies-file:G/deps-<tag>/files.json
    python3 -B -c '<checker below>' G/deps-<tag>/files.json <rules…>
    ```
    The checker realpaths every `source_files` entry and rejects any `*_test.odin` under `odin/` (amendment round 1, matching D18 `--forbid-tests-under odin`; untagged vendor test files are out of scope), anything under a `-dir` rule, and, when any `+dir` rule is given, every in-repo source outside the `+` directories. It prints the rejected paths, or `ok` with exit 0. Use the exact one-line checker from `sysmon-cpu-mem-20261227-dispatch.json` `closureChecker`. Reconcile still runs the real `deps.py` (step R3).

## Reconcile stage (serial; never concurrent with a wave)

Run everything from the repository root, in the foreground. Write each step's full output to `tmp/sysmon-cpu-mem-20261227/reconcile/<step>.log` and record the exit status next to the log path. Only this stage runs shared Raven-home writers.

**0a. Root preparation (before 0b, once; session 5: in `beforeWave1`, run by `plan-sysmon-wave1-baseline` before the self-test and capture).** Log: `reconcile/prepare.log`. Write every path out in full, with no brace expansion:
```sh
mise run builds:prepare
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-panel-order tmp/sysmon-cpu-mem-20261227/plan-sysmon-panel-order
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-core tmp/sysmon-cpu-mem-20261227/plan-sysmon-core
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler tmp/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-contract
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel tmp/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel
mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host
mkdir -p tmp/sysmon-cpu-mem-20261227/reconcile
```
Then `test -d` each of the 19 directories and require exit 0. Before each wave, Reconcile may run `mkdir -p` and `test -d` for `G` and `L` of every plan in that wave. This is optional (blocked-wave round 1), because each worker also creates its own `G` and `L` (rule 3).

Record the SHA-256 of the six protected files in `reconcile/protected-before.log` (`shasum -a 256 <six files>`).

**0b. Flag and mode alignment (session 5: in `afterWave1`, only after the joined-tree check has exited 0, and before step 0c and the gauge-app dispatch; see "Session-5 Reconcile order". This replaces the "first serial Reconcile stage" timing below. Content, sites and the completion check are unchanged.)** Session 4: 0b still has not run at HEAD `820c9c0` (16 non-mode lines; no `ODIN_TEST_THREADS` in `TEST_FLAGS`). In the text below, "wave 3" and "after wave 3" mean the final session-4 stage, after wave 2 (`afterWave2`). Timing decision (session-3 blocked-wave round 1, comm-000128, corrected by Step 5 SYS-PLAN-AMD-01): the orchestrator runs no pre-wave Reconcile, and at checkpoint `e3823fd` no 0b edit exists (`grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug"` prints 16 lines, and `odin/resident_app/check.py` `TEST_FLAGS` has no `ODIN_TEST_THREADS` define). 0b therefore runs once, serially, in the first post-wave Reconcile/integration stage that executes (normally after wave 1). It must run before `verify:check-modes` and `mise run test` in R2/R5 after wave 3. No worker depends on 0b: worker commands pass the AppKit defines and `-o:none` on their own command lines, and the gauge-app and resident-app checks are relative. The site tables below are anchored by task and package path, so line shifts from gauge-app's `mise.toml` edit do not change them. Design §10 "Aggregate gates and native stages" (revisions 6–8) is authoritative. For this step only, Reconcile owns the listed lines of exactly four files: `mise.toml`, `tests/settings_gesture.py`, `odin/gauge_app/check.py` and `odin/resident_app/check.py`. Each edit adds flags and changes nothing else: test names, counts, `grep` assertions and other flags stay the same. Record SHA-256 before and after each file. Line numbers are the HEAD `2406274` positions. Match each row by its package path and task too.

AppKit sites. These get both defines and an unoptimized mode:

| Site | Add |
|---|---|
| `mise.toml:131` (`"$p/app"`, `verify:codex-quota`) | `-o:none`, `-define:ODIN_TEST_THREADS=1` |
| `mise.toml:184` (mode loop) | `-define:ODIN_TEST_INLINE=true` |
| `mise.toml:187` (mode loop, `odin/resident_app`) | both defines |
| `mise.toml:269` (`verify:dashboard-panels`) | `-o:none`, `-define:ODIN_TEST_THREADS=1` |
| `mise.toml:270` (`GAUGE_G2=baseline`) | `-o:none` |
| `mise.toml:507` (`verify:menu-usage` grid) | `-o:none`, `-define:ODIN_TEST_THREADS=1` |
| `mise.toml:550` (`run_odin` body, `verify:settings-clarity`) | `-o:none` |
| `mise.toml:565` (native fixture) | `-o:none` |
| `mise.toml:627` (`manual:observed-usage`) | `-o:none` and both defines |
| `tests/settings_gesture.py:59–62` | `"-o:none"`, `"-define:ODIN_TEST_THREADS=1"` |
| `odin/gauge_app/check.py:641–652` (`test-app`, `g2-live`) | `"-o:" + check_modes.modes()[0]` |
| `odin/resident_app/check.py:53–58` `TEST_FLAGS` | `"-define:ODIN_TEST_THREADS=1"` |

Mode-only sites (revision 8). These get no AppKit define:

| Site | Add |
|---|---|
| `mise.toml:64` (`odin/tray_model/replay`, `verify:resident-app`) | `-o:none` |
| `mise.toml:137` (`odin/usage_sources`, `verify:codex-quota`) | `-o:none` |
| `mise.toml:138` (`"$p"` = `odin/gauge_app`, `verify:codex-quota`) | `-o:none` |
| `mise.toml:266` (`odin/dashboard_paint`, `verify:dashboard-panels`) | `-o:none` |
| `mise.toml:267` (`odin/dashboard_scene`, `verify:dashboard-panels`) | `-o:none` |
| `mise.toml:426` (`odin/usage_windows`, `verify:usage-scalar`) | `-o:none` |
| `mise.toml:446` (`tests/usage_boundaries`, `test:usage-boundaries`) | `-o:none` |
| `mise.toml:483` (`odin/dashboard_scene`, `verify:chart-pan`) | `-o:none` |
| `odin/gauge_app/check.py:687` (`ctl-pristine`) and `:701` (`ctl-mutant-killed`) | `"-o:" + check_modes.modes()[0]`. `STRICT`, the mutant anchor, `expect_code=1` and the witness regex are unchanged |

Do not touch: valid `$modes` loops (`mise.toml:181/184 mode/187 mode/215/235/236/510/513/520/612`), the `run_odin` body at `:592` (its callers at `:600/602` pass `-o:"$mode"`), `odin/tray_host/check.py`, `odin/tray_model/check.py`, `odin/dashboard_scene/check.py`, `odin/dashboard_paint/check.py`, other drivers that already pass a mode, `tests/stage2_itf.py`, `tests/stage3_quint_connect.py`, `odin/usage_windows/tools/verify.py`, and the protected `scripts/migration/surface_live.py`.

Completion check (log `reconcile/check-modes-alignment.log`):
- `grep -nE "odin test .*(gauge_app/app|resident_app|p/app)" mise.toml` shows both defines and an `-o:` on every line, and line 550 has `-o:none`.
- `grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug"` prints only the `run_odin` body line 592.
- The Python sites show the added flags (`grep -n` each).
- `env -u ODIN_CHECK_RELEASE mise run verify:check-modes` exits 0.

`mise.toml` is edited by whichever of 0b and `plan-sysmon-gauge-app` (wave 2) runs first, and each keeps the other's additions. The completion check above runs after both, so the `run_odin` body line may be shifted from 592. The drivers stay with their existing owners. Step 0b edits are made by the serial Reconcile stage and committed with that stage's integration commit. They are not part of any pre-fanout checkpoint.

**0c. Committed-plan rechecks (session 5: in `afterWave1` after 0b, which itself follows the joined-tree check; again in `afterWave2`).** No worker depends on 0c. Binaries go to each plan's `G`, and logs to its `L` as `<name>.log`. The exact commands are in `sysmon-cpu-mem-20261227-dispatch.json` `acceptedDependencies[].recheck` (nine entries):
- policy-guard: policy 22/22, `odin check odin/resident_app/policy`, path-scoped safety.
- panel-order: the `dashboard_scene` 21, state 62 and `gauge_app/app` 146+ suites (both AppKit defines), `odin check odin/resident_app`, Lean and Quint checks, with ITF under `G/itf`.
- core and darwin: `odin check` and `odin test` of `odin/sys_metrics` (4/4) and `odin/sys_metrics/darwin` (2/2).
- resident-contract: the focused `resident_app` run of `resident_app.system_id_contract,resident_app.legacy_usage_bounds_contract` with both AppKit defines, which must report `Finished 2 tests`.
- tray-model: `odin check` and `odin test odin/tray_model` (94/94).
- menubar-remaining-rate: `odin test odin/tray_model`, `odin/tray_model/replay` and `odin/gauge_app/app` (both AppKit defines; 146+ plus gauge-app's new tests after wave 2).
- dashboard-panel: `odin check` and `odin test odin/dashboard_scene` (73/73) and `odin test odin/dashboard_scene/state` (baseline count).
- tray-host: `odin check` and `odin test odin/tray_host` (16/16 host) and `odin test odin/tray_host/portable` (14/14). Session 6 round 2: the host suite runs as 14 processes, mirroring `odin/tray_host/check.py` `native_tests`:
  - `worker_rejection` with `ODIN_TEST_INLINE=false`;
  - each of the 12 main-thread scenarios alone, with `INLINE=true` and `THREADS=1`;
  - the 3 pure tests together.

  A single threaded run fails the AppKit main-thread guard (`Wrong_Thread`). The manifest has the exact 16 commands.

A failure in the final stage is attributed to the plan whose diff caused it.

**R1. After each wave joins.** Rerun every gate a plan recorded as `blocked-by-sibling`.

**R2. Aggregates.** Each runs as `env -u ODIN_CHECK_RELEASE -u GAUGE_G2 mise run <task> > tmp/sysmon-cpu-mem-20261227/reconcile/<task>-w<N>.log 2>&1`:
- after wave 1 (1A + 1B; `afterWave1`): the ordered session-5 steps in "Session-5 Reconcile order" below. No Raven-home writer runs before the joined-tree check.
- after wave 2 (gauge-app; `afterWave2`, the final stage), in order: `build:port-raven` (if not yet built), `verify:gauge-app`, `verify:resident-app`, `verify:dashboard-panels`, `verify:sys-metrics` (added by gauge-app), `verify:safety`, `verify:check-modes`; then R3 `deps.py` tags `resident_app` and `gauge_app`; then 0c again (all nine rechecks); then R4; then the full suite (R5); then R6.
- Precondition for the wave-2 list: step 0b has run and `reconcile/check-modes-alignment.log` shows every completion check passing. If 0b has not run yet, run it now, before `verify:gauge-app`.

**R3. Production dependency gates (design §10, SYS-DES-12).** Run after `mise run build:port-raven`. Each line is a full command: no shell variable, function, eval or shell-option change. Output goes to `reconcile/deps-<tag>.log`, and each must exit 0:
```
# tag sys_metrics; after wave 1 (committed recheck)
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/sys_metrics --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid vendor/gekko --forbid odin/sys_metrics/darwin
# tag darwin; after wave 1 (committed recheck)
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/sys_metrics/darwin --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid vendor/gekko
# tag tray_model; after waves 1 and 2
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/tray_model --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics --forbid vendor/gekko
# tag tray_consumer; after waves 1 and 2
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/tray_model/consumer --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics --forbid vendor/gekko --forbid vendor/raven
# tag tray_host; after wave 2
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/tray_host --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics
# tag dashboard_scene; after wave 1
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/dashboard_scene --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics/darwin
# tag resident_app; final stage after wave 2
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/resident_app --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics/darwin
# tag gauge_app; final stage after wave 2
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/gauge_app/app --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --require odin/sys_metrics/darwin
```

**R4. Design-check replay (final wave-2 stage).** Run the design §12 script with `out=.raven/design-check`, with the §12.1 `rem-*`, §12.2 `cov-*`, §12.3 `seg-*`, §20.1 `turn-*` and §21 `s5-*` lines appended. It must exit 0, and every `sysmon-status.txt` line must read `exit=0`. The test logs must show 10 (§12), 6 (`rem`), 5 (`cov`), 3 (`seg`), 5 (`turn`) and 5 (`s5`) passing tests. `sysmon-turn-run.log` must report no `turnSafe` violation at seed `0x5354`, and `sysmon-s5-run.log` no `session5Safe` violation at seed `0x5335`, each at 500 samples and 30 steps. `sysmon-s5-lean.log` must have no errors. Copy `sysmon-status.txt` into `reconcile/design-check-w2.log`.

**Native stages and classification.** These stages need a WindowServer session. They are kept unchanged and run only inside their aggregate:
- `verify:dashboard-surface`, which runs `resident_app.dashboard_surface_live` through the protected `surface_live.py`;
- `verify:dashboard-panels` `GAUGE_G2` (`mise.toml:270–275`);
- the native fixtures at `mise.toml:520`, `:565` and `:612`;
- the `odin/resident_app/check.py` smoke cases;
- `verify:gauge-app` stage `g2-live`.

A failure is `native-blocked` only when the first failing command is one of these stages and the log shows the WindowServer or AppKit session is unavailable. `native-blocked` is never a pass. Any other failure goes back to the plan whose diff caused it for serial repair, before the next wave.

**R5. Full suite and recovery (final wave-2 stage).**
1. Run `env -u ODIN_CHECK_RELEASE -u GAUGE_G2 mise run test > tmp/sysmon-cpu-mem-20261227/reconcile/test.log 2>&1` and record its exit status. The log and status are never overwritten.
2. On a non-zero exit, find the first failing task. `[tasks.test].depends` (`build:port-raven`, `verify:gauge-app`, `verify:usage-sources`, `verify:usage-snapshot`, `verify:resident-app`, `verify:ui-boundary`, `build:cli`, `verify:usage-scalar`, `test:usage-boundaries`, `verify:check-modes`) runs before any `run` entry.
3. **Failure in `depends`:** run every dependency individually, in order, as `env -u ODIN_CHECK_RELEASE -u GAUGE_G2 mise run <dep> > tmp/sysmon-cpu-mem-20261227/reconcile/test-dep-<dep>.log 2>&1`. Then run every `[tasks.test].run` entry individually from the first, each to `reconcile/test-run-<NN>.log`.
4. **Failure in `run`:** run each entry after the failing one individually, logged the same way.
5. For each `native-blocked` result, record the stage, its log and the reason. If the failure is `verify:dashboard-surface` or `verify:gauge-app` `g2-live`, also run that task alone (`reconcile/verify-dashboard-surface.log` or `reconcile/test-dep-verify-gauge-app.log`).
6. Report the original exit status and `test.log`, every individual result with its log, and the native stages still needing a WindowServer rerun. The suite counts as passed only when the original run exits 0.

**R6. Protected files.** `shasum -a 256` of the six protected files must equal `reconcile/protected-before.log`.

**R7. Staging.** Stage only files the workflow changed, explicitly. Never stage `tmp/`, `.raven/` or the protected files.

**Plan-review path check (before any wave).** `rg -n -- '-out:|--out-itf|artifactRoots|evidence root' design-docs/specs/design-system-monitor.md impl-plans/active` shows only `G` (`.raven/sysmon-cpu-mem-20261227/<planId>/`, or `G/` in plan text) for binaries and traces, and only `L` for logs. `python3 -B -m json.tool impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` exits 0. `jq -e '[.plans[], .acceptedDependencies[] | (.writePaths // []) + .artifactRoots | .[] | select(startswith(".raven"))] | length == 0' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` prints `true`.

## Session-5 Reconcile order (design §21, SYS-DES-S5-05)

This is the only order. Every step records its exit status and full log path under `tmp/sysmon-cpu-mem-20261227/reconcile/`, and a failed step stops all later steps.

**`beforeWave1`** runs in wave 0 (`plan-sysmon-wave1-baseline`), after the workflow checkpoint commit and before either Wave-1 worker starts:
1. Step 4 checks 1–3 ("Session-5 manifest checks").
2. Step 0a.
3. The joined-tree self-test (T0–T10, `reconcile/joined-tree-selftest.log` ends `selftest PASS (11 cases, 0 failed)`).
4. The capture (`joined_tree.py capture` → `tree-before-wave1.json`, `status-before-wave1.z`).
5. The two capture SHA-256 lines go into the wave-0 worker's final report.

**Common dispatch gate for 1A and 1B:** `test -s tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json` → exit 0, and the self-test log ends in PASS. **1B only:** also `jq -e '.plans[] | select(.planId=="plan-sysmon-resident-settings") | .scopeAmendment.approved == true' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → `true`. Otherwise 1B records `blocked-awaiting-scope-approval` with no edit, and Wave 2 does not start. 1A never needs Q6.

**Session 6 Q6 approval (SYS-DES-S6-01; supersedes the post-capture checkpoint below).** The user approved A-S5-1 in the session-6 `workflowInput` (`design-docs/user-qa/system-monitor-defaults.md` Q6 Answer). Step 4 applies the approval in the workflow checkpoint commit, before wave 0: `scopeAmendment.approved: true`, plus the four paths appended to 1B `writePaths` in the manifest and in `plan-sysmon-resident-settings.md`. Step 4 also rewrites `tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py`, which is absent at `c445c87`. Its orchestrator wave root is exactly `tmp/opus-terra-waves/opus-terra-design-and-implement-review-loop-session-6/`. Wave 0, immediately after the capture, writes `tmp/sysmon-cpu-mem-20261227/reconcile/orchestration-changes.txt` from scratch with exactly three lines, for the manifest, this README and `plan-sysmon-resident-settings.md`: `path<TAB>H<TAB>H<TAB>Q6 approval (session 6, pre-capture)`. Here `H` is the `shasum -a 256` of `git show <capture HEAD>:path`, and `git diff --quiet HEAD -- path` must exit 0. Wave 0 copies the `shasum -a 256` of `tree-before-wave1.json`, `joined_tree.py` and `orchestration-changes.txt` into its final report. Nothing after the capture edits these files, and the baseline is never recaptured.

**Q6 approval checkpoint (session-5 history; not executed in session 6)** (if the user approves A-S5-1 after capture):
- Set `scopeAmendment.approved: true`, and append the four paths to 1B's `writePaths`, in the manifest and in `plan-sysmon-resident-settings.md`. Add a README amendment-history line.
- For each of these three files, append `path<TAB>before-sha256<TAB>after-sha256<TAB>Q6 approval` to `tmp/sysmon-cpu-mem-20261227/reconcile/orchestration-changes.txt`.
- No other post-capture edit outside the evidence roots is authorized. The baseline is not re-captured.

**`afterWave1`** runs serially after both Wave-1 results exist, before gauge-app:
1. Check the workers' recorded exit statuses, their attribution gates and the protected SHA-256 values.
2. Run the combined 29-name focused test: the 1A list of 8 plus the 1B list of 21. Use the flags of the plan command 2 lines, `-out:.raven/sysmon-cpu-mem-20261227/reconcile/resident_app_wave1_test`, and log `reconcile/resident_app_wave1_test.log`. It must exit 0 and report `Finished 29 tests`. Then (amendment round 1) run the strict combined closure of `odin/resident_app`: README rule 10 with tag `resident` under `.raven/sysmon-cpu-mem-20261227/reconcile/deps-resident` and rule `-odin/sys_metrics/darwin`. Log `reconcile/closure-resident-wave1.log`. It must print `ok`.
3. Run the joined-tree check: `python3 -B tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py check --root . --out tmp/sysmon-cpu-mem-20261227/reconcile --manifest impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json --baseline-sha <tree-before-wave1.json sha256 from the session-6 wave-0 final report> --script-sha <joined_tree.py sha256 from the session-6 wave-0 final report>`. Log `reconcile/joined-tree.log`. It must exit 0 with `violations 0`. Reconcile copies both values literally from the session-6 wave-0 report. They are never recomputed from files after Wave 1 ran, and the baseline is never recaptured. `orchestration-changes.txt` must hash to the value in the same report. **Session 6 (SYS-DES-S6-01):** the session-5 values `9f04bcaa…06fb` and `90f2e1d6…15ba` and preconditions (a)–(d) below, including the `2a77407` before-digests, are history and are not executed. Session-5 history, amendment round 1 preconditions, in this order:
   - (a) `joined_tree.py` differs from the wave-0 script (`90f2e1d6…15ba`) only by two added `O_ALLOWED` entries: `plan-sysmon-resident-runtime.md` and `plan-sysmon-gauge-app.md`.
   - (b) Rerun the self-test with `--scratch .raven/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest-r1 --log tmp/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest-r1.log`. Its last line must be `selftest PASS (11 cases, 0 failed)`.
   - (c) Record `shasum -a 256` of `joined_tree.py` in `reconcile/amendment-r1.log`. That value is the `--script-sha`.
   - (d) Write `orchestration-changes.txt` with exactly one line per amended file: the manifest, this README, `plan-sysmon-resident-runtime.md` and `plan-sysmon-resident-settings.md`. The format is `path<TAB>sha256 of git show 2a7740720786cb2e785148861d2a80275115627d:path<TAB>current sha256<TAB>blocked-wave amendment round 1`. The current file must equal its blob at the amendment checkpoint commit (`git diff --quiet <checkpoint> -- path` exits 0). A later Q6 approval or amendment replaces that path's line and never appends a second one.
4. Step 0b.
5. Step 0c.
6. Dispatch gauge-app.

Steps 0b and 0c never run before step 3 passes.

**Session 6 round 1 executor (blocked-wave-scope-or-contract).** The wave-002 serial reconcile ran steps 1–2. Logs are `tmp/sysmon-cpu-mem-20261227/reconcile/serial-wave-002/resident_app_test-29.log` (`Finished 29 tests`) and `closure.log` (`ok`). It ran step 3 as an isolated precheck: `serial-wave-002/joined-tree-precheck.log` shows `violations 0` and `exit=0`, run with the literal session-6 shas and `--out serial-wave-002/joined-tree-precheck`. It did not run 0b or 0c, so gauge-app stopped `blocked` (`tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/readiness.log`).

The wave-2 plan `plan-sysmon-wave1-closeout` now executes the rest, in order:
- It adopts step 3. It checks that the three precheck copies `cmp`-equal their `reconcile/` originals, that the three literal hashes still hold, and that the nine wave-1 digests in the precheck's `tree-after-wave1.json` (head `34dd1e9`) equal the current files. It never edits `joined_tree.py` and never recaptures. A rerun would also see the blocked readiness log and this checkpoint, which are outside the wave-1 audit.
- It runs step 0b.
- It runs step 0c.

Gauge-app is wave 3.

**Joined-tree rules** (implemented by `joined_tree.py`; design §21):
- Evidence roots `E` are exactly `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime/`, `…/plan-sysmon-resident-settings/` and `…/reconcile/`.
- Orchestrator roots are exactly `tmp/riela-fanout/` and `tmp/opus-terra-waves/opus-terra-design-and-implement-review-loop-session-6/` (session 6, SYS-DES-S6-02; session 5 used `…-session-5/`; plan-level clarification, see the baseline plan §2). Sibling execution roots such as `…-session-5/` and `…-session-60/`, and every other `tmp/` path, stay under rules 1–2.
- `W` is 1A's three files plus 1B's four base files, plus A-S5-1 only when approved.
- `O` is the valid lines of `orchestration-changes.txt`, limited to the dispatch manifest, `plan-sysmon-resident-settings.md` and this README. Amendment round 1 adds `plan-sysmon-resident-runtime.md` and `plan-sysmon-gauge-app.md`, the plan files of pending plans that a checkpoint amendment may edit. Otherwise their committed changes would be R2 violations.
- The rules:
  1. Every baseline path outside `W ∪ O ∪ E ∪ orchestrator` keeps its digest and status. The only exception is a file committed unchanged by the workflow checkpoint under `design-docs/` or `impl-plans/active/`.
  2. Every path that is new, removed or committed since the capture must be in `W ∪ O ∪ E ∪ orchestrator`.
  3. The `W` content delta equals the union of the workers' `edited:` lists, with matching before/after hashes.
  4. Protected SHA-256 equals `reconcile/protected-before.log`.

## Session-5 manifest checks (Step 4 completion; rerun in `beforeWave1`)

1. `python3 -B -m json.tool impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → exit 0.
2. Structure, scope and order:
   ```sh
   jq -e '([.plans[].planId] == ["plan-sysmon-wave1-baseline","plan-sysmon-resident-runtime","plan-sysmon-resident-settings","plan-sysmon-wave1-closeout","plan-sysmon-gauge-app"]) and (.waves == [{wave:0,plans:["plan-sysmon-wave1-baseline"]},{wave:1,plans:["plan-sysmon-resident-runtime","plan-sysmon-resident-settings"]},{wave:2,plans:["plan-sysmon-wave1-closeout"]},{wave:3,plans:["plan-sysmon-gauge-app"]}]) and ((.plans[] | select(.planId=="plan-sysmon-resident-runtime") | .dependsOn) == ["plan-sysmon-wave1-baseline"]) and ((.plans[] | select(.planId=="plan-sysmon-resident-settings") | .dependsOn) == ["plan-sysmon-wave1-baseline"]) and ((.plans[] | select(.planId=="plan-sysmon-wave1-closeout") | .dependsOn) == ["plan-sysmon-resident-runtime","plan-sysmon-resident-settings"]) and ((.plans[] | select(.planId=="plan-sysmon-gauge-app") | .dependsOn) == ["plan-sysmon-resident-runtime","plan-sysmon-resident-settings","plan-sysmon-wave1-closeout"]) and ([.plans[] | select(.wave==2 or .wave==3) | .writePaths[]] | map(select(. == "mise.toml")) | length == 2) and ((.plans[] | select(.planId=="plan-sysmon-wave1-baseline") | .writePaths | sort) == (["tmp/sysmon-cpu-mem-20261227/reconcile","tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py"] | sort)) and ((.acceptedDependencies | length) == 9) and (.supersededPlans == ["plan-sysmon-resident-app"]) and ((.plans[] | select(.planId=="plan-sysmon-resident-runtime") | .writePaths | sort) == (["odin/resident_app/system.odin","odin/resident_app/app.odin","odin/resident_app/system_test.odin","tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime"] | sort)) and ((.plans[] | select(.planId=="plan-sysmon-resident-settings") | .scopeAmendment.paths | sort) == (["odin/resident_app/settings.odin","odin/resident_app/types.odin","odin/resident_app/settings_test.odin","odin/resident_app/usage_keyboard_test.odin"] | sort)) and ((.plans[] | select(.planId=="plan-sysmon-resident-settings")) as $p | ($p.writePaths | sort) == ((["odin/resident_app/usage.odin","odin/resident_app/settings_layout.odin","odin/resident_app/system_ids_test.odin","odin/resident_app/system_settings_test.odin","tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings"] + (if $p.scopeAmendment.approved == true then $p.scopeAmendment.paths else [] end)) | sort)) and ([.plans[] | select(.wave==1) | .writePaths[]] | group_by(.) | all(length == 1)) and ([.plans[].writePaths[] | select(startswith("impl-plans/progress"))] | length == 0) and (.reconcile.afterWave1 | join(" ") | (contains("Finished 29 tests") and contains("joined_tree.py check") and contains("tree-before-wave1.json") and contains("orchestration-changes.txt"))) and (.reconcile.beforeWave1 | join(" ") | (contains("mkdir -p tmp/sysmon-cpu-mem-20261227/reconcile") and contains("joined_tree.py capture") and contains("step0a") and contains("self-test") and contains("test -s tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json"))) and (.reconcile.afterWave1 | (map(test("joined_tree.py check")) | index(true)) as $j | (map(test("step0b")) | index(true)) as $b | (map(test("step0c")) | index(true)) as $c | ($j != null and $b != null and $c != null and $j < $b and $b < $c)) and (.reconcile.step0Timing | contains("after the joined-tree check"))' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json
   ```
   → `true`.
3. Final gates and archive:
   ```sh
   jq -e '(.reconcile | has("afterWave3") | not) and (.reconcile.afterWave2 | join(" ") | (contains("mise run verify:gauge-app") and contains("mise run verify:resident-app") and contains("mise run verify:dashboard-panels") and contains("mise run verify:sys-metrics") and contains("mise run verify:safety") and contains("mise run verify:check-modes") and contains("deps.py: resident_app, gauge_app") and contains("step0c again") and contains("turn-*") and contains("s5-*") and contains("mise run test") and contains("protected SHA-256") and (contains("verify:tray-host") | not))) and (.reconcile.archive | contains("afterWave2")) and (.reconcile.archive | contains("17 files")) and (.reconcile.step0c | contains("afterWave2")) and (.reconcile.step0Timing | contains("afterWave2"))' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json
   ```
   → `true`.
4. Progress policy: `rg -n 'impl-plans/progress' impl-plans/active/README-sysmon.md impl-plans/active/plan-sysmon-resident-runtime.md impl-plans/active/plan-sysmon-resident-settings.md impl-plans/active/plan-sysmon-gauge-app.md impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json`. Hits are allowed only in superseded pre-session-5 text and in session-5 lines that forbid the path. There must be no hit in rule 6's required path or in any `writePaths`; check 2 enforces the latter.

## Session-5 Step 8 (archive and commit)

- `git mv` the 17 archive files to `impl-plans/completed/` (session 6 round 1 adds `plan-sysmon-wave1-closeout.md`). Then `ls impl-plans/active | grep -cE '^(plan-sysmon-|plan-menubar-remaining-rate|README-sysmon|sysmon-cpu-mem-20261227-dispatch)'` → `0`, and the same over `impl-plans/completed` → `17`.
- Make one local commit on `main`, with no push, merge or base integration. Stage paths explicitly:
  - the source and test files of 1A, 1B (A-S5-1 files only if approved) and gauge-app;
  - the step-0b edits;
  - the 17 renames;
  - the design and `design-docs/user-qa/system-monitor-defaults.md`.
- Never stage `tmp/`, `.raven/`, progress records or the six protected files. `git diff --cached --name-only` must list none of them.

## Amendment history

- 2026-12-27, round 1 (comm-000026): artifact roots were declared, and Raven-home writers moved to Reconcile. The single tmp root is superseded by the `G`/`L` split (rule 3).
- 2026-12-27, session 2 (design revision 4, comm-000063): `plan-menubar-remaining-rate` was added, along with the AppKit defines and the 128-byte label limit.
- 2026-12-27, session 3 (design revisions 5–8, comm-000112): the revision-5 topology, the `G`/`L` output roots, the `resident_app` focused-name policy, explicit `deps.py --forbid-tests-under odin` gates with `#+test` tag owners, Reconcile steps 0a/0b/0c, mode alignment for every `odin test` reached by a required Reconcile gate, native-stage classification and full-suite recovery.
- 2026-12-27, session 3, plan-contract-validate round 1 (comm-000116): `writePaths[]` escaped the working directory in all six active plans. `G` was removed from every plan's `writePaths` and `artifactRoots`, including the five archive-only entries, and is now declared as `externalGeneratedRoot`. `L` is each plan's only artifact root (rule 3). Commands, `-out:` targets and the `G`/`L` split are unchanged.
- 2026-12-27, session 3, blocked-wave-scope-or-contract round 1 (implementation-wave-outcome comm-000128, checkpoint `e3823fd`): wave 1 stopped because `test -d G` failed for plan-sysmon-tray-model and plan-sysmon-dashboard-panel. The orchestrator ran no pre-wave Reconcile, so neither `G` existed. Decision: each worker creates its own `G` with `mkdir -p` before `test -d` (rule 3), with the declared fallback `G' = L/bin` if that `mkdir` fails. The Reconcile pre-wave preparation is optional. No path, ownership or design change.
- 2026-12-27, session 4 (design revisions 9–11, comm-000173): the nine committed plans are archive-only (`acceptedDependencies`, nine rechecks in 0c). Topology is serial: `plan-sysmon-resident-app` wave 1, `plan-sysmon-gauge-app` wave 2 with `dependsOn: [plan-sysmon-resident-app]` (D21). Rule 9's sibling rows are retired. 0a adds the four session-3 plans' roots. R2/R4/R5 become one final `afterWave2` stage with the `turn-*` replay. The Step 8 archive follows `afterWave2`. Both plans carry a session-4 amendment (S4-02/03 cadence and partial errors; S4-04 `do_correct` visibility). Planned outputs, ownership and the protected-file rules are unchanged.
- 2026-12-27, session 4 checkpoint amendment round 1 of 2 (blocked-wave-scope-or-contract, comm-000183, previous checkpoint `2409c0c`): `plan-sysmon-resident-app` is blocked because CPU/Memory control backgrounds are painted by `settings_chrome`. The fix adds exactly `odin/resident_app/settings_layout.odin` to its `writePaths`, limited to `settings_chrome` with the signature unchanged. `dashboard.odin` stays protected. There is no design change and no topology change. gauge-app is unchanged.
- 2026-12-27, session 5 (design revision 12, comm-000209):
  - `plan-sysmon-resident-app` is superseded by 1A `plan-sysmon-resident-runtime` and 1B `plan-sysmon-resident-settings` (parallel wave 1, disjoint files). 1B's A-S5-1 amendment is gated by Q6.
  - Wave 0 `plan-sysmon-wave1-baseline` executes `beforeWave1`, because there is no pre-wave Reconcile and the Step 4 sandbox cannot run git or python.
  - gauge-app is wave 2 and depends on 1A and 1B, with effective demand, the `app_next` regression and 14 design-check statuses.
  - Progress records live in the log roots (rule 6), and the rule-9 sibling rows are restored for 1A ↔ 1B.
  - The session-5 Reconcile order and the joined-tree audit are added (orchestrator roots and checkpoint-commit tolerance are plan-level clarifications). The archive has 16 files.
- 2026-12-27, session 5 checkpoint amendment round 1 of 2 (blocked-wave-scope-or-contract, comm-000230, previous checkpoint `2a77407`):
  - Rule 10 and the manifest `closureChecker` reject `*_test.odin` only under `odin/`, matching D18. Untagged `vendor/gekko/accessibility` test files are outside scope.
  - 1A's closure accepts `ok`, or exactly the 1B-owned `odin/resident_app/system_ids_test.odin`. The strict closure moves to `afterWave1` step 2.
  - 1A resumes to finish its pinned tests.
  - 1B is unchanged and still waits for Q6 user approval.
  - `joined_tree.py` `O_ALLOWED` adds the 1A and gauge-app plan files. `afterWave1` reruns the self-test, binds the new script sha and records `orchestration-changes.txt`.
  - There is no design, DAG, planId or `writePaths` change.
- 2026-12-27, session 6 (design rev 12 unchanged; Step 2 handoff for Step 3 comm-000250; base HEAD `c445c87`):
  - Q6/A-S5-1 is approved by the user. The approval checkpoint lands in the workflow checkpoint commit before wave 0, and wave 0 writes three `orchestration-changes.txt` lines with equal before/after digests (S6-01).
  - `afterWave1` step 3 takes `--baseline-sha` and `--script-sha` from the session-6 wave-0 report. The session-5 hashes and preconditions (a)–(d) are history.
  - Step 4 rewrites the absent `joined_tree.py`, and its orchestrator wave root is exactly `…-session-6/` (S6-02).
  - The generated-root fallback `G' = L/bin` is removed, and a successful `G` setup is a compile precondition (S6-03).
  - 1A attribution `before` values are the `c445c87` blob digests (S6-04).
  - There is no design, DAG, planId or source-ownership change. 1B `writePaths` gain the four A-S5-1 paths through the approval checkpoint.
- 2026-12-27, session 6 Step 4 (after Step 3 acceptance comm-000252): the Q6 approval checkpoint is applied. The manifest now has `scopeAmendment.approved: true` with `approvedBy`, and 1B `writePaths` and `sharedPathNotes` include the four A-S5-1 paths, in both the manifest and `plan-sysmon-resident-settings.md`. Step 4 rewrote `tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py` (unexecuted; wave 0 self-tests it first, and every rejection case must name its rule). Each of the four plans gains a session-6 amendment section. The wave-0 manifest entry gains the clean-path check, the `orchestration-changes.txt` step and the three-hash report.
- 2026-12-27, session 6 checkpoint amendment round 1 of 2 (blocked-wave-scope-or-contract, implementation-wave-outcome comm-000285, wave-003, previous checkpoint `34dd1e9`):
  - `plan-sysmon-gauge-app` was blocked because no stage ran `afterWave1` steps 0b and 0c (`tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/readiness.log`).
  - New wave-2 plan `plan-sysmon-wave1-closeout` adopts step 3 from the stable-tree precheck, with integrity proofs, then runs 0b, then 0c. It alone may run `verify:check-modes` and the nine rechecks.
  - gauge-app moves to wave 3, and its `dependsOn` adds the closeout plan.
  - The archive has 17 files. Manifest checks 2 and 3 are updated.
  - There is no design change: the `afterWave1` order and content are unchanged. 1A and 1B are accepted and unchanged.
- 2026-12-27, session 6 checkpoint amendment round 2 of 2, the final round (blocked-wave-scope-or-contract, implementation-wave-outcome comm-000295, wave-004, previous checkpoint `199c35d`):
  - `plan-sysmon-wave1-closeout` stopped in 0c at tray-host recheck 2. The single threaded `odin test odin/tray_host` failed 10/16 with `Wrong_Thread`.
  - The tray-host recheck becomes the 16-command `check.py`-style split. 0c now has 44 commands. `host_test.odin` is unchanged and no test is weakened.
  - The closeout resumes idempotently: 0b is verified, not re-applied, then 0c reruns from the first command.
  - No DAG, planId or writePaths change. This is a plan-level clarification for Step 5. If it is rejected, it becomes a design-revision blocker.
- 2026-12-27, same round-1 decision, corrected per Step 5 SYS-PLAN-AMD-01 (comm-000130): with no pre-wave Reconcile, step 0b never ran (no 0b edit at `e3823fd`). 0b now runs in the first serial Reconcile stage that executes, at the latest before the wave-3 R2/R5 gates, and its completion log is a precondition for wave-3 R2. gauge-app command 9 is relative (the non-mode line count is unchanged by its edit). resident-app keeps the `TEST_FLAGS` define if present and never adds it. Site tables, ownership, DAG and planIds are unchanged.
