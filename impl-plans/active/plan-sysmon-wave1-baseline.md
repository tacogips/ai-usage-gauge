# Implementation Plan: `plan-sysmon-wave1-baseline`

- **planId**: `plan-sysmon-wave1-baseline`
- **planPath**: `impl-plans/active/plan-sysmon-wave1-baseline.md`
- **wave / dependsOn**: session-5 **wave 0**, `dependsOn: []`. It runs alone. It is the executor of the design's `beforeWave1` stage. `plan-sysmon-resident-runtime` and `plan-sysmon-resident-settings` (wave 1) both depend on it.
- **designReference**: `design-docs/specs/design-system-monitor.md` §21 "Session-5 Reconcile order" (`beforeWave1`), "Joined-tree check (SYS-DES-S5-05, round 4)", "Joined-tree script and self-test", and the round-5 table.
- **writePaths**:
  - `tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py` (source file; Step 4 wrote it; this plan may fix defects the self-test reveals)
  - `tmp/sysmon-cpu-mem-20261227/reconcile` (the reconcile evidence root; the only artifact root)
- **External generated root (not in `writePaths`)**: `.raven/sysmon-cpu-mem-20261227/reconcile`. The scratch self-test repository goes in `.raven/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest/`. Step 0a also creates the archive-only `.raven`/`tmp` roots (empty directories only).
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/reconcile"]`
- **Progress record**: `tmp/sysmon-cpu-mem-20261227/reconcile/progress-wave1-baseline.md`
- Shared rules: `impl-plans/active/README-sysmon.md` (session-5 rules 3, 5, 6 and the "Session-5 Reconcile order")

## 1. Intent and context

The design requires a pre-dispatch baseline before either Wave-1 worker starts. In order: Step 4 checks 1–3, step 0a, the joined-tree self-test, then the capture. The afterWave1 joined-tree check compares the joined tree against this baseline.

The orchestrator has no pre-wave Reconcile stage (README amendment history, session 3 round 1). The Step 4 sandbox cannot run `git status` or `python3`, because both need approval there. So this one-worker wave 0 runs `beforeWave1` after the workflow's checkpoint commit and before wave 1. That also keeps the checkpoint commit's own status changes out of the comparison.

Running this wave edits no repository source.

## 2. Plan-level clarifications (report each one in the final report)

These are recorded for Step 5. If any is rejected, it goes back to Step 2 as a design revision.
1. **Executor.** `beforeWave1` runs as this wave-0 plan. The design text has no executor, because there is no pre-wave Reconcile stage. As a result the Step 4 check-2 predicate lists four plans (see §5 command 2), and the Step 8 archive has 16 files: 14 plans, README-sysmon.md and the manifest.
2. **Orchestrator evidence roots.** The Riela runtime writes `tmp/riela-fanout/<uuid>/…` and `tmp/opus-terra-waves/opus-terra-design-and-implement-review-loop-session-5/…` inside the checkout during every wave. `tmp/` is not gitignored. `joined_tree.py` therefore exempts exactly these two orchestrator prefixes, in addition to the three design evidence roots. This is not a global `tmp/` exemption: every other `tmp/` path stays under rules 1 and 2.
3. **Checkpoint-commit tolerance.** If the workflow commits between capture and check, the check adds `git diff --name-only <baseline head> HEAD` to the compared path set. A baseline path under `design-docs/` or `impl-plans/active/` that is now clean passes rule 1 only if its HEAD blob digest equals the baseline digest, meaning it was committed unchanged. Self-tests T9 (pass) and T10 (fail) cover this.

## 3. Non-goals and forbidden actions

- Never edit any file outside `writePaths`. That includes every `odin/**` file, `mise.toml`, `impl-plans/**`, `design-docs/**` and the six protected files.
- Never run git commands that change the checkout: commit, add, stash, checkout, reset, worktree or branch. Git write commands are allowed **only** with `-C <scratch repository>` inside `.raven/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest/`, and the script does that itself.
- Do not run step 0b or 0c. They belong to `afterWave1`, after the joined-tree check.
- Do not run `build:port-raven`, `deps.py` or `mise run verify:*`. Step 0a's `mise run builds:prepare` is the only mise task, and it runs in this wave alone.
- Do not weaken `joined_tree.py`: no extra exemptions, no skipped rule, no relaxed comparison. Fix only a real defect that a self-test case shows, and record the diff and the reason.

## 4. Steps (foreground; full output to `tmp/sysmon-cpu-mem-20261227/reconcile/<step>.log`; record each exit status and log path in the progress record)

Run every step from the repository root. Write paths out in full, with no brace expansion.
1. `mkdir -p tmp/sysmon-cpu-mem-20261227/reconcile .raven/sysmon-cpu-mem-20261227/reconcile`, then `test -d` on both → exit 0.
2. **Step 4 checks 1–3** (log `reconcile/step4-checks.log`). Use the three commands in §5, unchanged. Each must exit 0, and the two `jq -e` commands must print `true`.
3. **Step 0a** (log `reconcile/prepare.log`). Run README step 0a exactly as written: `mise run builds:prepare`, the 18 archive-only `mkdir -p` lines and `mkdir -p tmp/sysmon-cpu-mem-20261227/reconcile`, `test -d` of all 19 directories, then `shasum -a 256` of the six protected files → `reconcile/protected-before.log` in `shasum` format (`<hash>  <path>`).
4. **Self-test** (log `reconcile/joined-tree-selftest.log`, written by the script):
   `python3 -B tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py selftest --scratch .raven/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest --log tmp/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest.log` → exit 0. The last line must be `selftest PASS (11 cases, 0 failed)`. Required case outcomes:
   - T0: exit 0. It follows the prescribed order: capture → sibling edits plus evidence and orchestrator files → check (exit 0) → only then the simulated 0b/0c writes. It also asserts that the digest equals `shasum -a 256`.
   - T1 (further edit to a baseline-dirty file), T2 (deleted baseline untracked file), T3 (unexpected new file), T4 (revert to HEAD), T5 (unattributed change), T6 (disallowed `O` line), T7 (check after the 0b/0c writes) and T8 (missing capture): each exits non-zero for the stated rule.
   - T9: checkpoint commit of an unchanged file → exit 0.
   - T10: committed content changed → non-zero.
5. **Capture**: `python3 -B tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py capture --root . --out tmp/sysmon-cpu-mem-20261227/reconcile` → exit 0 (log `reconcile/capture.log`). Then `test -s tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json` → exit 0.
6. **Capture hashes**: `shasum -a 256 tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py`. Copy both lines **verbatim into your final report**, which is the Riela communication record outside the checkout, and into the progress record. `afterWave1` passes them as `--baseline-sha` and `--script-sha`.
7. After the capture, touch nothing else. Any later write outside the reconcile root would change the baseline you just recorded.

## 5. Step 4 checks 1–3 (exact; supersede the design's three-plan check 2 per §2.1)

1. `python3 -B -m json.tool impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → exit 0.
2. Run the `jq -e` predicate from `impl-plans/active/README-sysmon.md` "Session-5 manifest checks", check 2, verbatim → `true`.
3. Run the predicate from the same section, check 3, verbatim → `true`.

## 6. Done criteria (mechanical)

- Steps 1–6 exit 0, and each log is complete.
- `joined-tree-selftest.log` ends with `selftest PASS (11 cases, 0 failed)`.
- `tree-before-wave1.json`, `status-before-wave1.z` and `protected-before.log` exist.
- The final report contains both capture SHA-256 lines.
- `git status --porcelain=v1 --untracked-files=all` shows no change outside `tmp/sysmon-cpu-mem-20261227/`, `tmp/riela-fanout/` and `tmp/opus-terra-waves/` compared with before step 1. Record both outputs in the progress record.
- Nothing is staged.

If step 2, 3 or 4 fails, do not capture. Report `blocked` with the failing log path. Wave 1 must not start without a capture.
