# System monitor implementation plans (shared rules)

Source of truth: `design-docs/specs/design-system-monitor.md` (Revision 4 round 3, accepted by Step 3 review
comm-000063; revision 3 was accepted in comm-000008) and `design-docs/user-qa/system-monitor-defaults.md` (Q1–Q4). Issue: workflowInput
"Add realtime CPU and memory usage monitoring to menu bar icon, popover, and dashboard (btm-inspired)",
`workflowMode: issue-resolution`, `gitPush=false`. No Codex reference applies.

## Plans and waves

Session 2 (design revision 4, accepted by Step 3 comm-000063). `plan-sysmon-policy-guard` and `plan-sysmon-panel-order` are committed in HEAD `350bb50`. They are **accepted dependencies**: they are not dispatched, only rechecked (Reconcile step 0 and after wave 3), and archived at Step 8. The new `plan-menubar-remaining-rate` implements design §8.4.

| Wave | planId | dependsOn |
|---|---|---|
| accepted | `plan-sysmon-policy-guard` | – (HEAD `350bb50`) |
| accepted | `plan-sysmon-panel-order` | – (HEAD `350bb50`) |
| 1 | `plan-sysmon-core` | – |
| 1 | `plan-sysmon-tray-model` | – |
| 2 | `plan-sysmon-darwin-sampler` | core |
| 2 | `plan-sysmon-tray-host` | tray-model |
| 2 | `plan-sysmon-dashboard-panel` | core |
| 2 | `plan-sysmon-resident-contract` | core |
| 2 | `plan-menubar-remaining-rate` | tray-model |
| 3 | `plan-sysmon-resident-app` | resident-contract, dashboard-panel, tray-model, tray-host, menubar-remaining-rate |
| 3 | `plan-sysmon-gauge-app` | resident-contract, darwin-sampler, core, menubar-remaining-rate |

A file may be owned by two plans only when one transitively depends on the other:
- `odin/resident_app/usage.odin`, `odin/resident_app/check.py` and `odin/resident_app/system_ids_test.odin`: resident-contract (wave 2), then resident-app (wave 3).
- `odin/tray_model/project.odin`, `odin/tray_model/model_more_test.odin`, `odin/tray_model/design.md` and `odin/tray_model/tests.md`: tray-model (wave 1), then menubar-remaining-rate (wave 2).
- `mise.toml` is owned only by gauge-app. The panel-order `A2345` edit is already in HEAD.

## Rules for every plan

1. **Protected files.** Never modify, revert, format or stage these files:
   - `odin/dashboard_surface/design.md`
   - `odin/dashboard_surface/tests.md`
   - `odin/resident_app/dashboard.odin`
   - `odin/resident_app/dashboard_surface_live_test.odin`
   - `odin/resident_app/dashboard_test_hooks.odin`
   - `scripts/migration/surface_live.py`

   Never add a value to an enum that `odin/resident_app/dashboard.odin` switches over completely, especially `ds.Toolbar`. That would break compilation of a file that cannot be edited.
2. **No vendored changes.** Never change `vendor/gekko` or `vendor/raven`.
3. **Compile and test modes; generated output (amended 2026-12-27, round 1).** Use `odin check` for compile checks and `-o:none` for tests. Use `-o:speed` only when `ODIN_CHECK_RELEASE=1` (modes come from `python3 -B scripts/check_modes.py modes`).
   - Every plan has exactly one artifact root, `tmp/sysmon-cpu-mem-20261227/<planId>`. It is listed in the plan's `writePaths` and declared as its only `artifactRoots` entry. Create it first with `mkdir -p tmp/sysmon-cpu-mem-20261227/<planId>`.
   - All generated binaries, object files, traces, dependency reports and logs go only under that root, for example `-out:tmp/sysmon-cpu-mem-20261227/<planId>/<name>`.
   - Never run `odin build` or `odin test` without an `-out:` inside your root, because the default output lands in the working directory.
   - A per-plan gate never writes to `.raven/`. That rules out `mise run build:port-raven`, `.raven/raven …`, `mise run verify:*`, the package `check.py` drivers that create `.raven/<name>.<random>/`, `deps.py` (which builds in the Raven home) and `tests/test_resident_mirror.py`. These aggregate gates run only in the serial Reconcile stage below.
   - `tmp/` is not gitignored. Never stage anything under `tmp/`.
4. **Ownership and drift.**
   - Edit only your own `writePaths`.
   - Before each edit, read the file fresh and record its SHA-256 in your progress log (`shasum -a 256 <file>`). Record it again after the edit.
   - If an owned file changed between your read and your write, or a non-owned file you rely on changed shape, stop and log the drift. Do not merge blindly; serial repair happens after the wave joins.
   - This plan file is the immutable intent snapshot. Do not edit it.
5. **Git.** Do not run git commit, stash, checkout, reset, worktree or branch commands. The workflow commits serially.
6. **Progress log.** Each plan writes only `impl-plans/progress/<planId>.md`. Record:
   - each task started and finished;
   - file hashes before and after each edit;
   - every verification command with its exit code and full log path (`tmp/sysmon-cpu-mem-20261227/<planId>/<step>.log`);
   - any deviation from the plan, with its reason.
7. **Memory safety.**
   - Follow the memory-safety rules in `.agents/odin-safety/GUIDE.md`: `defer` cleanup, no hidden allocation, no threads or foreign callbacks unless the plan says so.
   - Per plan, run only the path-scoped checker over your own Odin `writePaths`:
     `python3 -B .agents/odin-safety/check.py <each owned .odin file or wholly owned directory>` → exit 0.
     The checker accepts path arguments (`.agents/odin-safety/check.py` `main`, `paths` nargs).
   - Never run the repo-wide `mise run verify:safety` as a per-plan gate. It scans every `.odin` file in the shared tree and runs `odin check src`, so it belongs to reconcile (see "Reconcile stage" below).
8. **File size.** Production `.odin` files stay under 1,000 lines. Put new logic in the new files named by each plan. Check with `wc -l`.
9. **Sibling attribution and post-join re-run.** Some per-plan gates compile packages that a sibling in the same wave is editing. Known overlaps:

   | Wave | Plan | Gate | Sibling whose package it compiles |
   |---|---|---|---|
   | 2 | dashboard-panel | `odin check odin/resident_app` | resident-contract, menubar-remaining-rate |
   | 2 | tray-host | `odin test odin/tray_host` (compiles `odin/tray_model`) | menubar-remaining-rate |
   | 2 | resident-contract | `odin test odin/resident_app`, `odin check odin/gauge_app/app` | menubar-remaining-rate, dashboard-panel |
   | 2 | menubar-remaining-rate | the gauge_app/app package test (§8 command 4, AppKit defines) | resident-contract, dashboard-panel, tray-host |
   | 3 | resident-app and gauge-app | each other's package tests and `odin check` | each other |

   Every `odin test odin/gauge_app/app` uses `-o:none -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1` and an `-out:` under the plan's artifact root. Each log records the exit status and full path. No plan creates, requires or reads `target/`.

   When such a gate fails:
   - If every diagnostic points into a same-wave sibling's `writePaths`, record `blocked-by-sibling <planId>` in your progress log with the log path. Do not edit the sibling's files.
   - Re-run the gate after the wave joins.
   - A diagnostic in your own `writePaths` is yours to fix.

   A plan is complete only when all its gates pass on the joined tree. A gate still blocked after the join is reported as blocked, never as passed.
10. **Plan-local dependency closure (added 2026-12-27, round 1).** This replaces `deps.py`, which writes into the Raven home, inside a plan. `R` is your artifact root and `<tag>` a short name:
    ```sh
    mkdir -p R/deps-<tag>
    odin build <package> -build-mode:obj -no-entry-point -o:none <collection flags> -custom-attribute:raven_checked,raven_wrap -out:R/deps-<tag>/entry.o -export-dependencies:json -export-dependencies-file:R/deps-<tag>/files.json
    python3 -B -c '
    import json, os, sys
    root = os.path.realpath(".")
    rules = sys.argv[2:]
    allow = {os.path.join(root, r[1:]) for r in rules if r[0] == "+"}
    forbid = [os.path.join(root, r[1:]) for r in rules if r[0] == "-"]
    bad = []
    for f in json.load(open(sys.argv[1]))["source_files"]:
        f = os.path.realpath(f)
        inside = f.startswith(root + os.sep)
        if (f.endswith("_test.odin") or any(f.startswith(p + os.sep) for p in forbid)
                or (allow and inside and os.path.dirname(f) not in allow)):
            bad.append(os.path.relpath(f, root))
    print("\n".join(bad) or "ok")
    sys.exit(1 if bad else 0)
    ' R/deps-<tag>/files.json <rules…>
    ```
    - `+dir` allows exactly that in-repo directory. When any `+` rule is given, every other in-repo source fails, and that includes `vendor/gekko`.
    - `-dir` forbids that directory and everything below it.
    - Sources outside the repository (Odin `base`/`core`) are always allowed.
    - Exit 0 and `ok` mean the closure is as required. The Reconcile stage still runs the real `deps.py`.

## Reconcile stage (serial, after each wave joins, and before final integration review)

Run from the repo root, in the foreground, recording exit codes and log paths. Only this stage writes to `.raven/` (amended 2026-12-27, round 1). It never runs concurrently with a fanout wave.
0. Accepted-dependency integration recheck (session 2). Run it before wave 1 and again after wave 3. Commands come from the amendment round 2 sections of the two plans:
   - `plan-sysmon-policy-guard` §6 commands 1–3, logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-policy-guard/`.
   - `plan-sysmon-panel-order` §7 commands 1–5, logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-panel-order/`. Command 3 is the flagged form: `odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:tmp/sysmon-cpu-mem-20261227/plan-sysmon-panel-order/gauge_app_order_test`, with exit 0 and 146+ tests recorded in `gauge_app_order_test.log`.
   - A failure after a wave is attributed to the plan whose diff caused it.
1. Re-run every gate that a plan recorded as `blocked-by-sibling`.
2. Run the aggregate gates moved out of the plans by the round-1 amendment, once the owning plan's wave has joined. Attribute any failure to the owning plan, and send it back for serial repair before the next wave:
   - After wave 1:
     - `mise run build:port-raven`
     - `.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/sys_metrics --attribute raven_checked --attribute raven_wrap --forbid vendor/gekko` (core)
     - `mise run verify:tray-model` (tray-model; includes Lean, the oracle, the replay and deps-py with the new forbid)
     - `mise run verify:dashboard-panels` (panel-order; window-server G2 steps that cannot run are recorded as blocked with their output, never as passed)
   - After wave 2:
     - `.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/sys_metrics/darwin --attribute raven_checked --attribute raven_wrap --forbid vendor/gekko` (darwin-sampler)
     - `mise run verify:tray-host` (tray-host; includes `Eval.lean` and the oracle comparison)
     - `python3 -B odin/dashboard_scene/check.py` and `mise run verify:dashboard-panels` (dashboard-panel)
     - `python3 -B -m unittest tests/test_resident_mirror.py` (resident-contract)
     - `mise run verify:tray-model` again (menubar-remaining-rate: Lean, oracle, Quint replay with the remaining-based strip oracle, deps-py)
     - Design §12/§12.1 replay with `out=.raven/design-check`: the §12 script plus the four `rem-*` lines. It must exit 0, every `sysmon-status.txt` line must read `exit=0`, and the `rem` test log must show 6 passing (menubar-remaining-rate)
   - After wave 3:
     - `mise run verify:resident-app` (resident-app)
     - `mise run verify:sys-metrics` and `mise run verify:check-modes` (gauge-app)
     - step 0 again (policy-guard 22/22 and the panel-order 21, 62 and 146 suites still pass)
3. `mise run verify:safety` → exit 0. This is the repo-wide memory-safety check required by AGENTS.md after Odin changes.
4. After wave 3: `mise run test` → exit 0. If a window-server step is unavailable, record it as blocked with its output.
5. `shasum -a 256` of the six protected files → equal to the hashes recorded before wave 1.
6. Stage only the files the workflow changed, explicitly. Never stage `tmp/`, `.raven/` or the protected files.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Blocker**: wave 1 (core, tray-model, panel-order, policy-guard) was dispatched with `artifactRoots: []`, while the required commands wrote `.raven/sysmon/*` test binaries, `.raven/raven` (`build:port-raven`), `.raven/tray-model.<random>/` and the Raven-home mktemp directory of `verify:dashboard-panels`. All four workers stopped before any edit. Source: implementation-wave-outcome comm-000026, previous checkpoint `536c36c`.
- **Decision** (applied to all ten plans, so that waves 2 and 3 do not hit the same blocker):
  - Each plan declares exactly one artifact root, `tmp/sysmon-cpu-mem-20261227/<planId>`. It is listed in its `writePaths`, is not shared, does not overlap any source path and lies inside the dispatch `evidenceRoot`.
  - Per-plan outputs and logs go only there (rules 3 and 6).
  - Every gate that writes into the shared `.raven/` Raven home moves to the serial Reconcile stage, step 2. Each is mapped to its owning plan and wave: `build:port-raven`, `deps.py`, `mise run verify:*`, the package `check.py` drivers and the mirror unittest.
  - Plans replace them with output-free checks (plain `lean`, `quint typecheck`/`test`, syntax checks, greps) or plan-local builds under their root (rule 10).
- **Unchanged**: plan IDs, waves, dependencies, source `writePaths`, contracts and tests.
