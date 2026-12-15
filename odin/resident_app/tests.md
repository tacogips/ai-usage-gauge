# resident_app: test and evidence status

## Verdict: NOT VERIFIED IN THIS REVISION

The test node could not run anything. `mise exec -- python -B odin/resident_app/check.py` was
refused as needing approval, so no build, proof, model, replay, native smoke or negative control
was executed against the current sources. Nothing below counts as a pass for this revision. No
production file was modified by the test node; only this document was written.

## Reproduce

From the repository root:

    mise exec -- python -B odin/resident_app/check.py

Pass means the last line is `VERDICT PASS`, `.raven/resident-app.<nonce>/manifest.json` has
`"verdict": "PASS"`, and every stage log ends with `END-OF-LOG`. A log without that marker is
incomplete and is not evidence. Run `mise run test` separately; `check.py` does not run it.
Record the exit status and the full log path of each run.

## Why the existing PASS does not count

`.raven/resident-app.8d7a0c85f14f905b` ended `VERDICT PASS` at 05:06:46 on 2026-12-16 with all
negative controls. It predates these edits (file modification times):

| File | Modified |
|---|---|
| `policy/transition.odin` | 05:14:27 |
| `policy/transition_test.odin` | 05:19:07 |
| `model/resident.qnt` | 05:20:11 |
| `check.py` | 05:21:53 |
| `proofs/Verified.lean` | 05:25:23 |

`replay/replay_test.odin` (04:12) and `proofs/Eval.lean` (04:10) predate the policy change too, and
`Eval.lean` was not edited for the protocol-fault change. The vector set, the replay coverage and
the zero-effect counts may therefore not match the new `step`. That run also predates review
findings B1 to B6, which the gate did not detect then. Treat it as the baseline to beat, not as
evidence.

## Static checks done (no execution)

* `Verified.lean` has no `sorry` and no `axiom` (grep). It has 50 theorems; the audit stage requires
  at least one.
* `theorem quitS_quitting`, which the falsified-theorem control targets by exact text
  (`check.py:888`), is present (`Verified.lean:524`).
* Proofs lean on one `split_all` macro (`repeat' (first | split | dsimp only)`) followed by
  `simp_all` and `omega`. This is the likeliest first Lean failure: it can loop on large `step`
  case trees, time out or leave goals open. `set_option maxRecDepth 100000` is at line 941 only,
  so the `decide` examples before it may hit the default recursion limit.

## Expected first failures, in order of likelihood

1. `lean-prove`: an unsolved goal or timeout in `inv_step_*`, `first_sticky` or `step_fr`. The
   file has never been elaborated in this form.
2. `replay`: vectors from `Eval.lean` no longer match `policy.step` after the protocol-fault
   change, or the zero-effect and coverage counters trip.
3. `quint-tlc-near`: the last measured time was 100.9 s with the shrunk domains. Any growth of
   `resident.qnt` since may reach the 1500 s limit.
4. Negative controls: after the policy edit, check that each mutation still fails with its
   predicted divergence and not for an unrelated reason (a compile error would also exit
   non-zero).
5. Native smoke: evidence rules changed in `check.py`; confirm both `baseline` and `recovery`
   still show distinct attempts, completed frames and clean shutdown.

## Strengthening the gate asks for (not applied; the test node may not edit `check.py`)

* Each negative control should match the specific op and field in its log, and the path pattern
  must be `\([^)]+\)`. The checkout path contains a space, so never use `\S+` for a path.
* Add a mutation that removes `quitting` precedence in `decideS`, so the Lean control and the
  replay control are covered by different faults.
* Run the replay with the vectors regenerated from the current `Eval.lean` in the same run
  directory, and fail if the vector file is older than `Verified.lean` or `transition.odin`.
* Require every Quint trace and vector manifest to be non-empty and to contain at least one trace
  that ends in `Retired` after a failed attempt followed by a recovered one.

## Coverage state

Covered, as written and unverified:

* Policy tests: protocol faults for impossible `Idle/Live/Draining/Ended`, queued reopen label,
  apply then reconcile (success and failure), prepared/ended dirty and behind reconciliation.
* `admit_test.odin`, `lifetime_test.odin`: admission bounds; allocator refusal at every allocation
  of `prepare_attempt` with leak and bad-free tracking; reentry refusal without callbacks; hook
  guards.
* Native smoke: live scene aggregate per attempt, Live-phase pump evidence, idle draw counts,
  `completed == submitted` in frame completion.

Not covered:

* Synthetic `portable.Core` routing rows through the production adapter; executor-level
  startup-prefix, close-during-pump, direct-Ended and delayed-drain tables; the full Ready bound
  and `ds.source_build` failure matrix; display-count tests; the privacy-probe pair.
* Per-operation `Inv` preservation is now stated as `inv_step` (unelaborated); until it elaborates
  only the random walk and the Quint invariants cover it.
* Quint reachability is by directed runs with final assertions, not negated-invariant witnesses.
* Native evidence limits: commands, the snapshot replacement and the `on_init` refusal are
  labelled `source=injected`. There is no public menu-selection injector, accessory end operation,
  red-button simulator or visibility receipt, so the smoke cannot show a native click, native
  close or physical visibility. These are capabilities for the coordinator to report upstream.

## Working tree scope

`odin/tray_host/portable/portable_test.odin` (missing `#+test` at about lines 410 and 417, private
`tm.CHARTS`) and `odin/tray_model/proofs/OracleDriver.lean` are modified outside this directory
and are not part of this work. The coordinator must baseline or revert them. If the first
`check.py` gate fails on `tray_host`, this is the cause.

## Gate hygiene

* Scratch and binaries live under `.raven/resident-app.<nonce>/`; Odin scratch is under the hashed
  build root.
* All test-only Odin files must begin with `#+test`.
* Do not accept a stage whose log lacks `END-OF-LOG`, whose exit status is not recorded, or which
  timed out.
