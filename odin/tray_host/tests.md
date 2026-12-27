# tray_host test evidence

## Test turn after the prepare/finish token edits (latest; nothing executed)

Status: **UNVERIFIED, NO PASSING EVIDENCE FOR THE CURRENT TREE.** Running
`mise exec -- python -B odin/tray_host/check.py` (plain, and with a log
redirect) was refused with "requires approval". No production file, `check.py`
or test file was changed. Only read-only inspection ran.

Static checks made (reading only):

* `commit-accepts-foreign-view` anchor `|| !prepared_matches(c, v) {` occurs
  exactly twice in `portable/host.odin` (lines 247 and 260), as `check.py:230`
  expects.
* `Core.scratch` is still the first field (line 111); `prepared` is at 116.
* `portable_test.odin` has 13 `@(test)` entries, which the gate's count check
  compares against.
* Confirm with a fault-injection test that a mismatched `commit_attach` or
  `commit_replace` result in `host.odin` `publish` is not reported as committed.
* Open work in `implementation.md` (attached native lifecycle and fault tests,
  consumer `Row.images`, missing Lean theorems, model extensions, five negative
  controls) means the task is incomplete even if the gate goes green.

Reproduce (command node, repository root):

    mise exec -- python -B odin/tray_host/check.py

Accept only on exit 0, `manifest.json` `"passed": true`, and no `MISSING` or
`SKIPPED` stage. Read the first failing stage, then the `control-*`,
`replay-tamper-*` and `oracle-*` stages, which have not run against these
sources. Last real evidence is run `tray-host.2d4a9b77a3dd`, which predates
the token edits.

---

## Earlier turns

## Test turn after the pending-operation edits (latest; nothing executed)

Status: **UNVERIFIED, NO PASSING EVIDENCE FOR THE CURRENT TREE.** Every
attempt to run `mise exec -- python -B odin/tray_host/check.py` was refused
("This command requires approval"), plain and with a log redirect. Compound
and `ls --time-style` commands were also refused or failed. Only file reads
and read-only `ls`/`grep` ran. No production file, `check.py` or test file was
changed this turn.

Last real evidence: run `tray-host.f704e4ebeff8` (`.raven/tray-host-check.log`,
80 stages ok, exit 0). It predates the pending-operation prepare/finish
rewrite, the `all_actions_route_once` changes, the consumer assertions and the
exact-milestone gate, so it does not cover the current sources.

Static findings (read of `host.odin` lines 200-250 and 398-419; not run):

* `publish` ignores the `bool` returned by `p.commit_attach` and
  `p.commit_replace`. A mismatched finish returns false and changes nothing,
  but `publication_committed = true` is still set and `true` returned. If that
  happened, the report would claim a commit that did not occur. Suggested
  strengthening for the implementer: fail with an internal error when either
  returns false, plus a fault-injection test that forces a mismatch.
* Every failure path after `begin_publication` and `prepare_detach` calls
  `abandon_pending` (lines 210, 229, 243, 413). I found no path that leaves
  `pending` set, so the "Busy on next op" risk in `implementation.md` looks
  covered by reading only.
* `implementation.md` still lists as not done: attached native lifecycle and
  fault tests, consumer `Row.images`, the missing Lean theorems, the model
  extensions and five negative controls. Under the task's "fail on missing
  evidence" rule the task is incomplete even if the gate goes green.

Reproduce (command node, repository root):

    mise exec -- python -B odin/tray_host/check.py

Accept only on exit 0, `manifest.json` `"passed": true`, and no `MISSING` or
`SKIPPED` stage. Read the first failing stage, then the new `control-*`,
`replay-tamper-*` and `oracle-*` stages, which have not run against these
sources.

---

## Test turn after the open_dashboard/replay-mask fixes (latest; nothing executed)

Status: **UNVERIFIED, GATE NOT GREEN.** `mise exec -- python -B
odin/tray_host/check.py` (plain, redirected and `cd` variants) was refused
("requires approval"). Neither `python3` nor `odin` ran. Only file reads and
one `check.py` edit were possible.

Evidence read: run `tray-host.502aee9aaa02` (exit 1). Every stage was `ok`
except three. Evidence for each:

* `portable-test-debug`/`-speed`: `all_actions_route_once` failed ("expected
  OpenDashboard, got CloseDashboard"). The current test source expects
  `CloseDashboard` when `open == 1`, so this should be fixed (static read).
* `replay-clean`: `random_20261215_14 step 4 action update: gen got 2, model 1`.
  `replay/main.odin` now copies `rep.intent.mask` into `d.pie` after an
  activation (line 196). Plausible fix, not run.
* `negative-controls` SKIPPED again. Tamper, mutation and oracle controls
  have run only once (`827daa0fcb38`, before the review-fix edits).

New finding and gate change (the only edit this turn, `check.py`):

* **Debug portable tests took 232.7 s of a 300 s timeout** (log: `Finished 11
  tests in 3m49s`; speed took 5.3 s). The new `all_actions_route_once` does
  about 58 `setup()` calls (each `tm.update` on a 64 KiB scratch) in a debug
  build. On a loaded machine the stage would fail as a timeout, unrelated to
  correctness. `check.py` now passes `PORTABLE_TIMEOUT = 900` to both portable
  stages. Unrun; syntax was checked by reading only.
* The same per-`tm.update` debug cost likely explains the replay slowness
  noted in the previous section (about 3 s per trace). Still unprofiled. A
  cheaper fix is a shared setup per fixture in the test, which is a test
  change I did not make blind.

Acceptance is unchanged: exit 0, `manifest.json` `"passed": true`, no
`MISSING`/`SKIPPED`. Look at, in order: the two portable stages, `replay-clean`,
then the first-ever post-review `control-*`, `replay-tamper-*`, `oracle-*`.
The stale `_apalache-out/` in the repo root must be removed by hand first, or
the new top-level-entry check may fail.

---

## Test turn after the review-fix pass (latest; nothing executed)

Status: **UNVERIFIED. The current tree has no passing evidence.** This turn
`mise exec -- python -B odin/tray_host/check.py` was refused ("This command
requires approval"), as were `cd`/redirect/subshell variants. No production
file, `check.py` or test was changed, because an edit I cannot run is not
evidence.

Evidence read this turn:

* `.raven/tray-host-check.log` (run `tray-host.827daa0fcb38`, 00:24) ends
  `PASS`, exit 0, with every stage `ok`, including all four `replay-tamper-*`,
  the mutation controls and the four oracle controls. Those controls ran
  for the first time there.
* That log is **stale**. `find -newer` shows these changed after it: `check.py`,
  `host.odin`, `host_test.odin`, `consumer/main.odin`, `portable/host.odin`,
  `portable/map.odin`, `portable/portable_test.odin`, `replay/main.odin` and
  `proofs/TrayHost.lean`. It therefore proves nothing about the review-fix
  changes (`check_view` byte span, `enter` scan, snapshot on refusal, `Report`
  type change, Lean `route` restricted to kinds 3 and 4, new native and
  portable tests, a changed replay output format, 2x50x60 random traces, the
  exact-`expect_rc` rule, the `deps.py` closure and the top-level-entry check).
* The implementer's own risk list is the best guide to the first failure:
  `using base` pointer conversion and the `([^]tm.Entry)(nil)[:1]` slice
  (compile), `all_actions_route_once` enablement assumptions, `deps.py` flag
  semantics, the `quint verify` completion text, and replay time for the
  larger random set (replay was already about 173 s for 57 traces; the new set
  is larger and `replay-clean` has a 900 s limit).
* `_apalache-out/` in the repository root is stale output from earlier runs.
  Remove it by hand before the run, or the new top-level-entry check may
  fail on it.

Acceptance for the command node: exit 0, `manifest.json` with
`"passed": true`, and no `MISSING` or `SKIPPED` record. A pass before the edits
above does not count. Check these first: native and portable compile errors,
`replay-clean` runtime, `deps-*`, then `control-*` and `oracle-*`.

Still-open gate weaknesses (unchanged, static): no Lean `sorry`/axiom scan, no
leak check on the consumer process, and the mutant set does not cover the
single-use prepare/finish interface that is not yet implemented.

---

## Test turn after Retry 6 (latest; nothing executed)

Status: **UNVERIFIED, GATE NOT GREEN.** `mise exec -- python -B
odin/tray_host/check.py` was refused ("requires approval") in the foreground,
and redirected or `cd`-compound variants were refused too. No production file
or `check.py` was changed this turn. No test was added, because an edit I
cannot run is not evidence.

Evidence read this turn:

* `.raven/tray-host-check.log` (run `tray-host.e39ec4cba415`, exit 1): every
  stage `ok` (portable, 7 native tests x2 modes, consumer x2, ui-boundary,
  lean-prove/olean, quint typecheck/directed/random, eight witnesses, TLC,
  replay-build, oracle build/odin/lean/compare) except `replay-clean`, which
  timed out (rc=-9) at the old 300 s limit. `negative-controls` SKIPPED, so
  tamper, mutation and oracle controls have still never run.
* Retry 6 raised `REPLAY_TIMEOUT` to 900 s. Static check: `check.py:249` uses
  it. This is a plausible fix (an earlier run passed in 173 s), not a proven one.

New findings from reading `check.py` against the sources (all static):

1. **Control replays still use the 300 s default.** `mutation_controls` runs
   `control-<name>-replay` over all 57 traces with `BUILD_TIMEOUT`. `replay`
   stops at the first mismatch, but traces are sorted `directed_*`, `random_*`,
   `w_*`, and the mutants `stale-generation-accepted` and
   `replace-skips-revision` may diverge only late. At ~3 s per trace a loaded
   machine can hit 300 s and the control would fail as a timeout, the same
   failure mode as `replay-clean`. Suggested fix: pass `timeout=REPLAY_TIMEOUT`
   on that call (`check.py:473`).
2. **Mutation anchors are valid.** Each of the 8 anchor strings used by
   `MUTATIONS` and the oracle mutations occurs exactly once in
   `portable/host.odin` or `portable/map.odin` (`grep -cF` returned 1 for all).
   Copied trees keep the `../../tray_model` and `../usage_windows` import
   layout, so the mutant builds should resolve.
3. **Replay is slow, cause unknown.** 733 states in 173 s is 0.24 s per state.
   `setup()` runs `tm.update` on a 64 KiB scratch per trace in a debug build.
   Profile before relying on the 900 s margin.
4. The open weaknesses 2 to 10 listed below are unchanged. In particular the
   gate checks no sorry/axiom scan for Lean and no leak check for the consumer.

How to reproduce and what to accept: run the command in the next section from
the repository root; accept only exit 0, `manifest.json` with `"passed": true`,
and no `MISSING`/`SKIPPED` record. First look at `replay-clean`, then
`control-*`, `replay-tamper-*` and `oracle-*` records, which have never run.

---

Status (previous turn): **GATE NOT GREEN, CURRENT TREE UNVERIFIED.** In this test turn
every command that executes a tool (`mise exec -- python -B
odin/tray_host/check.py`, and a `python3` helper) was refused with "requires
approval". File reads worked. The gate was not run against the current
`check.py`. No production file was changed and no test was added. An
unexecuted test is not evidence.

## Reproduce

```
mise exec -- python -B odin/tray_host/check.py
```

Writes `.raven/tray-host.<random>/{logs,bin,manifest.json}`. Accept only if
the exit status is 0, `manifest.json` has `"passed": true`, and no record is
MISSING or SKIPPED. Keep the exit status and the full log path.

## Latest executed run: `.raven/tray-host.1fb14b00e4d9/` (manifest read this turn, `passed: false`)

Passed: portable tests (debug 4.1 s, speed 36.6 s), the seven native host
tests in debug and speed, consumer build and run in both modes,
`ui-boundary`, `lean-prove`, `lean-olean`, `quint-typecheck`,
`quint-directed`, `quint-run-rust`, `quint-verify-tlc` (13.8 s),
`replay-build`, `replay-clean` (173 s, 9 directed, 40 random and 8 witness
traces), `oracle-build`, `oracle-odin`, `oracle-lean` and `oracle-compare`
(5132 cases agree). Failed: the eight `quint-witness-*` stages, all exit 1 and
rejected by the gate. `negative-controls` SKIPPED, so the controls have never
run.

### Diagnosis of the eight witness failures (static, checked against a log)

`logs/quint-witness-noGranted.log` ends with `[violation] Found an issue`,
`❌ noGranted`, `error: Invariant violated`. That is the intended witness
result. The old check rejected any `error:` text. The new `quint()` check
(`check.py` lines 229-231) rejects only on `Error [QNT<n>]`, a missing
`[violation]`, or a missing `❌ <witness>`. Against that log it accepts, and
`error: Invariant violated` does not match `Error \[QNT\d+\]`. A typecheck
failure still fails (QNT code, no `[violation]`). Not re-run. The other seven
witnesses are assumed to print the same shape.

Expected next run: witnesses pass and `negative-controls` run for the first
time. Surviving mutants are the main unknown.

### Finding from this turn: vacuous witness stages (fixed in `check.py`)

Every `quint-witness-*` record said `ok` in that run, yet the model did not
typecheck. The stage expects exit 1 (an invariant violation), and a Quint
typecheck error also exits 1. Those eight "passes" proved nothing. `check.py`
now also requires a "violat" report and no `QNT` error code in the log.
Verify by rerunning: with a deliberately broken model the witness stages must
now fail.

### Gate change this turn (unexecuted)

`run()` now starts each child in its own session and kills the process group
on timeout, so a TLC or odin grandchild cannot orphan (weakness 1 below).
`check.py` has not been run since either edit (commands refused again).

## Earlier run: `.raven/tray-host.81c296a3bf78/` (stale)

Logs were written 22:57 to 23:19. Sources edited afterwards, so the run says
nothing about them: `proofs/TrayHost.lean` (23:17, the Lean log is 23:04),
`model/host.qnt` (23:21), `replay/main.odin` (23:21), `check.py` (23:22).

| Stage | Result in that run |
|---|---|
| portable-test-debug / speed | ok (4.4 s / 41.5 s) |
| host-test (7 native tests) debug and speed | all ok |
| consumer-build / consumer-run, debug and speed | ok. Run prints milestones begin_accessory, init, update_a, attach, pump_after_attach, poll_empty, update_same, update_b, pump_after_update, detach, reattach, pump_after_reattach, detach_again, complete |
| ui-boundary, quint-typecheck, quint-run-rust | ok |
| lean-prove, lean-olean | FAIL. Deprecated `if_pos` and `if_neg` (this Lean treats the deprecation as an error). Fixed later in the source, rerun needed |
| quint-verify-tlc | FAIL after 856 s. 16 M distinct states and still growing. Model shrunk later, rerun needed |
| lean-eval, oracle, replay | MISSING at that time. `replay` was written later. `Eval.lean` and the oracle still do not exist |
| negative-controls | SKIPPED by design while baselines fail |

So the earlier compile risk is retired for portable, native and consumer
code (they built and passed against the real Gekko media API). The open
risks are all in the later edits: Lean, the Quint model, `replay/main.odin`
and the new `check.py` stages.

## Expected result of a fresh run: FAIL

1. (Retired: the oracle exists and passed in `1fb14b00e4d9`.) The open item
   is the first execution of the negative controls.
2. Possible failures in the unrun edits: Lean tactics, TLC still over 900 s,
   compile errors in `replay/main.odin`, replay coverage minimums, mutants
   that survive.
3. Checks the brief requires that `check.py` does not contain, so a green
   run would overstate coverage: `deps.py` closure, `otool` linkage, the
   visibility probe, the maximal-fixture native test, the allocator-failure
   native test.

## Gate weaknesses to fix (static reading)

| # | Where | Weakness | Strengthening |
|---|---|---|---|
| 1 | `run()` | Timeout kills only the direct child. Grandchildren can orphan. | New session per child, `os.killpg` on timeout, verify the group is gone. |
| 2 | `consumer()` | A missing milestone adds a failure but the record stays `ok`. No check that no existing application was touched or a process left behind. | Require the exact milestone sequence and `complete` once. Compare the process list before and after. |
| 3 | `consumer()` | Tracking allocator flags apply only to `odin test`. The consumer has no leak detection. | Build the consumer with a tracking allocator and fail on any leak or bad free. |
| 4 | `preflight()` | `"images:"` matches anywhere in the concatenated sources. | Match the exact declarations: `Image_Pair`, `Spec.images`, `Row.images`, `MAX_TOOLTIP`. |
| 5 | `proofs()` | No scan for `sorry`, axioms, `native_decide`. The olean is not checked. | Grep for them. Assert the olean exists. `#print axioms` on `route_ok_iff`, `stale_never_ok`, `closed_never_ok`, `replace_no_wrap`, `row_capacity`, `total_cost_bound`. |
| 6 | `quint()` | The model omits slots, instances, overflow, quit and the `MAX_REV` lift, so stale handle, foreign instance and quit are unit-test-only. | Extend the model or add a replay-independent directed unit test per class. |
| 7 | `expect_tests` | Accepts `Finished N tests` plus "successful" anywhere. | Also reject `FAIL`, `leak`, `bad free`. |
| 8 | `main()` | An exception in a stage leaves no manifest. | try/finally that writes a failing manifest. |
| 9 | Portable tests | Only a count is checked. | Check test names against an expected list. |
| 10 | Native tests | Failed publication, resync, invalidation, rapid updates and no native work on unchanged data are exercised only by the consumer, not asserted by tests. | Add a native test for each. |

## Review notes on `portable/host.odin`

* `route` order (stale handle, stale revision, foreign instance, stale
  generation, closed, unknown, disabled) matches the Lean acceptance
  condition by reading. No tool has checked the Lean version since the
  rewrite.
* `route` clamps to `min(row_count, len(entries))`. That masks a shrunk view
  and nothing exercises the clamp. Add a test and a mutant.
* The `ev.lifetime == 0` and `ev.revision == 0` guards need their own cases.

## Next step for the command node

Run the command above. Fix Lean, TLC and replay failures first, then write
`Eval.lean` and the oracle, then close weaknesses 1 to 10 and re-run until
the exit status is 0 with no MISSING or SKIPPED record.

System rows `system_cpu` and `system_mem` are published as disabled information; `sep_system` remains kind-routed. The host accepts 67 entries and strips up to 1945 pixels at 1x (3890 at 2x).
