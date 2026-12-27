# System monitor implementation plans (shared rules)

Source of truth: `design-docs/specs/design-system-monitor.md` (Revision 3, accepted by Step 3 review
comm-000008) and `design-docs/user-qa/system-monitor-defaults.md` (Q1–Q4). Issue: workflowInput
"Add realtime CPU and memory usage monitoring to menu bar icon, popover, and dashboard (btm-inspired)",
`workflowMode: issue-resolution`, `gitPush=false`. No Codex reference applies.

## Plans and waves

| Wave | planId | dependsOn |
|---|---|---|
| 1 | `plan-sysmon-core` | – |
| 1 | `plan-sysmon-tray-model` | – |
| 1 | `plan-sysmon-panel-order` | – |
| 1 | `plan-sysmon-policy-guard` | – |
| 2 | `plan-sysmon-darwin-sampler` | core |
| 2 | `plan-sysmon-tray-host` | tray-model |
| 2 | `plan-sysmon-dashboard-panel` | core, panel-order |
| 2 | `plan-sysmon-resident-contract` | core |
| 3 | `plan-sysmon-resident-app` | resident-contract, dashboard-panel, tray-model, tray-host, policy-guard |
| 3 | `plan-sysmon-gauge-app` | resident-contract, darwin-sampler, panel-order, core |

A file may be owned by two plans only when one transitively depends on the other:
- `mise.toml`: panel-order (wave 1), then gauge-app (wave 3).
- `odin/resident_app/usage.odin`, `odin/resident_app/check.py` and `odin/resident_app/system_ids_test.odin`: resident-contract (wave 2), then resident-app (wave 3).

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
3. **Compile and test modes.** Use `odin check` for compile checks and `-o:none` for tests. Use `-o:speed` only when `ODIN_CHECK_RELEASE=1` (modes come from `python3 -B scripts/check_modes.py modes`). Generated binaries and traces go under `.raven/` or `-out:.raven/<name>`.
4. **Ownership and drift.**
   - Edit only your own `writePaths`.
   - Before each edit, read the file fresh and record its SHA-256 in your progress log (`shasum -a 256 <file>`). Record it again after the edit.
   - If an owned file changed between your read and your write, or a non-owned file you rely on changed shape, stop and log the drift. Do not merge blindly; serial repair happens after the wave joins.
   - This plan file is the immutable intent snapshot. Do not edit it.
5. **Git.** Do not run git commit, stash, checkout, reset, worktree or branch commands. The workflow commits serially.
6. **Progress log.** Each plan writes only `impl-plans/progress/<planId>.md`. Record:
   - each task started and finished;
   - file hashes before and after each edit;
   - every verification command with its exit code and full log path (`.raven/sysmon/<planId>/<step>.log`);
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
   | 1 | panel-order | `odin test odin/gauge_app/app`, `odin check odin/resident_app`, `mise run verify:dashboard-panels` | tray-model, policy-guard |
   | 2 | dashboard-panel | `odin check odin/resident_app` | resident-contract |
   | 3 | resident-app and gauge-app | each other's package tests | each other |

   When such a gate fails:
   - If every diagnostic points into a same-wave sibling's `writePaths`, record `blocked-by-sibling <planId>` in your progress log with the log path. Do not edit the sibling's files.
   - Re-run the gate after the wave joins.
   - A diagnostic in your own `writePaths` is yours to fix.

   A plan is complete only when all its gates pass on the joined tree. A gate still blocked after the join is reported as blocked, never as passed.

## Reconcile stage (serial, after each wave joins, and before final integration review)

Run from the repo root, in the foreground, recording exit codes and log paths:
1. Re-run every gate that a plan recorded as `blocked-by-sibling`.
2. `mise run verify:safety` → exit 0. This is the repo-wide memory-safety check required by AGENTS.md after Odin changes.
3. After wave 3: `mise run test` → exit 0. If a window-server step is unavailable, record it as blocked with its output.
4. `shasum -a 256` of the six protected files → equal to the hashes recorded before wave 1.
