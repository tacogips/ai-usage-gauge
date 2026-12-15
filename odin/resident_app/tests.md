# resident_app: independent test review and evidence

## Verdict: NOT VERIFIED BY THIS NODE. The last real run failed on 4 negative controls, and one more cause of that failure is now fixed. A rerun is required.

This node could not execute `check.py`. `mise exec -- python -B odin/resident_app/check.py`
was refused with "requires approval", both direct and redirected. Only read-only
`grep` and file reads ran. Nothing below was produced by this node's own run.

## Reproduce (command node, repository root)

    mise exec -- python -B odin/resident_app/check.py

Success is `VERDICT PASS` on the last line and `"verdict": "PASS"` in
`.raven/resident-app.<nonce>/manifest.json`. Every stage log must end with
`END-OF-LOG`.

## Evidence from the last real run: `.raven/resident-app.17caf1eb193baf29`

Source: `.raven/resident-app-workflow.log` and the stage logs under that run's `logs/`.

- Passed: policy, app, API and consumer tests in debug and speed. Also Lean
  proofs, Quint directed, random and TLC, replay, dependency and closure
  checks, consumer runs, native smoke `baseline` and `recovery` (staged and
  direct), the public API probe, `ctl-pristine` and `ctl-theorem`.
- Failed: `ctl-stale-routing`, `ctl-release-before-ended`, `ctl-quit-dominance`
  and `ctl-vector`. All four reported "missing expected output" even though
  the mutated code did diverge.

## Independent finding: the Retry 4 regex fix was incomplete

Retry 4 changed the `vector ... (\S+)` patterns to `\([^)]+\)`. The checkout
path is `/Volumes/Samsung SSD/...`, and it contains a space. The log of
`ctl-quit-dominance` shows the divergence in the other form:

    first divergence: trace /Volumes/Samsung SSD/builds/.../lifecycleTest.itf.json step 32 op Decide: effects field correct expected false actual true

The pattern `trace \S+ step` cannot match that. So `ctl-quit-dominance` would
have kept failing with a false "did not fail with the predicted divergence",
even after the Retry 4 fix.

Fix applied in `odin/resident_app/check.py` (gate file, not production):
`trace \S+ step` became `trace .+ step` in the Ended, Released and Decide
patterns (lines 681, 685, 689). Each pattern still requires the specific op,
so a control that fails for another reason is still rejected. A search for other
`\S+` patterns that touch paths found none; line 293 parses `key=value` evidence
fields only.

Not re-run. Expected after rerun: all four controls pass.

## Still open

- Upstream: `odin/tray_host/portable/portable_test.odin` (missing `#+test`
  near lines 410 and 417, private `tm.CHARTS`). The last run passed anyway
  with the file's local modification, so this may be resolved. Confirm in the
  rerun's `pre-tray-host*` stages.
- Coverage gaps the implementer reported, not strengthened by this node: no
  proof of per-operation invariant preservation (only `Inv` initialisation);
  Quint reachability is by directed runs, not negated-invariant witnesses; no
  privacy-probe, allocator-refusal or rollback tests; native smoke labels
  clicks, close and the `on_init` refusal as `source=injected`, because no
  public injector exists.
- Gate hygiene to keep: the checkout path contains a space, so any new
  expected-output pattern must not use `\S+` for a path.
