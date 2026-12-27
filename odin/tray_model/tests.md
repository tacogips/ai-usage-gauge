# tray_model test evidence

## Status: NOT RE-VERIFIED after the retry-18 edits

The last passing run (`tray-model.c3a312308620`) covered 57 stages of the earlier
sources. Run `tray-model.6ed287012969` (retry 18 sources) passed all Quint, TLC,
replay and tamper stages but failed `lean-prove`, `lean-oracle-run`, `test-debug`
and `test-speed`; negative controls were skipped. The causes are not known to the
editing session (no command execution, logs unreadable). Retry 19 only hardened
Lean tactics and the driver; it is unverified until a fresh `check.py` run.

## Reproduce

From the repository root:

    mise exec -- python -B odin/tray_model/check.py

Read the `VERDICT` line, then `.raven/tray-model.<id>/check.log`,
`manifest.json` and `logs/<stage>.log`. `check.py` exits nonzero on a missing
tool or artifact, a failed or incomplete stage, a missing required stage, a
leak, a bad free, too few tests (minimum 70), missing trace coverage or scenario
markers, a dependency outside `odin/tray_model` and `odin/usage_windows`, a Lean
oracle difference, or an ineffective control. It never calls `mise run test` and
writes nothing into the source tree.

Stages: `masks-check`, `bar-reference`, `oracle-check`, `test-debug`,
`test-speed`, `consumer-{build,run,otool}-{debug,speed}`, `deps-py`,
`lean-prove`, `lean-oracle-{inputs,expected,frac-bits,counts,run,compare}`,
`lean-oracle-test-{debug,speed}`, `quint-typecheck`, `quint-directed`,
`quint-run-safe`, 14 `quint-witness-*`, `quint-tlc` (reduced `stepSmall`),
`replay-build`, `replay-clean`, 7 `replay-tamper-*`, then (only after the clean
baseline) 10 source controls (`control-*-test`, four also `-replay`), 7 Lean
oracle controls (`control-oracle-*`), 2 falsified Lean boundaries and
`recheck-clean-tests`.

## Independent checks

- `model_more_test.odin` (hand-derived expectations) and `model_edge_test.odin`
  (provider and credit edges, dirty bits, aliasing, rollback, canaries).
- `oracle_vectors_test.odin` (Python big-integer oracle, checked in) and
  `oracle_lean_test.odin` (cases computed by the proved Lean definitions, themselves
  compared with an independent Python computation before Odin sees them).
- Independent 2x2 reduction (`reduce_ref`), frozen tiny-skia masks and bars.
- Consumer: 25% strip equality, empty window, absent sample, `CostOverflow`,
  injected allocation failure; both builds, `otool` linkage.
- Quint directed runs with scenario end markers, random runs, witnesses, TLC;
  strict ITF replay on the real transitions with tamper controls.
- Harness self-checks run before anything else.

## Missing evidence

- A run of any of the above after the retry-18 edits.
- Time and state counts of `quint-tlc` on `stepSmall` (unmeasured).

## System status coverage

`system_test.odin` exercises System_Input validation, system row labels and ordering, procedural artwork and strip projection. The legacy 12-chart maximum is 3682 pixels; adding both maximum system labels reaches 3890. A zero System_Input preserves the existing pinned output and replay behavior. VendorRows denotes vendor and system status rows, and generation follows projected output.

## Remaining rate coverage

`remaining_test.odin` checks all 11 charts, Gemini 5h, rounding and absent values, Budget and system utilization. Replay and observed usage exercise remaining fill direction.
