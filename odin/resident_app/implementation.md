# Implementation status: odin/resident_app

## Verification status of this revision

**None of the changes in the "Retry 5" section was compiled, type-checked, proved or run by the
implementing session.** Its own shell commands (python, odin, lean, quint, mise) were refused for
approval, so every edit was made with the file tools only. The command node runs
`mise exec -- python -B odin/resident_app/check.py`; its PASS manifest under
`.raven/resident-app.<nonce>/manifest.json` is the only acceptable evidence. The previous real run
(`.raven/resident-app.8d7a0c85f14f905b`, 46 stages, `VERDICT PASS`) is evidence only for the code
before Retry 5, and that code was rejected in review (`review.md`).

No git writes. No edits outside `odin/resident_app/`.

## Coordinator items (not actionable here)

* **Dependency edits outside this directory.** `git status` shows `odin/tray_host/portable/portable_test.odin`
  (`#+test`, `expected_chart_bit`) and `odin/tray_model/proofs/OracleDriver.lean` (`trimAscii.toString`)
  modified in the working tree. They were not made by this work and may not be edited or reverted
  here. They are what lets `pre-tray-host*` pass (the portable test otherwise lacks `#+test` and reads
  the private `tm.CHARTS`). The coordinator must either commit them as a separate reviewed
  dependency change or restore them and provide another fix, so that the resident_app diff touches
  only `odin/resident_app/`.
* **Missing public capabilities** (unchanged): no menu-selection injector, no accessory end
  operation, no red-button simulator, no compositor visibility receipt. Native evidence therefore
  cannot include a native click, a native close or physical visibility; the smoke labels commands,
  the replacement and the `on_init` refusal `source=injected` and labels pump, poll, driver, scene
  query and GPU data by their real source.
* `odin/dashboard_paint/recovery_test.odin:265` (`rerr` shadowing) and `quint-odin` vet errors are
  upstream; `-vet-packages` avoids them.

## What exists

| Path | Content |
|---|---|
| `policy/transition.odin` | Allocation-free `step(State, Input) -> (State, Effects)`. No imports. |
| `policy/transition_test.odin` | Direct table tests plus a seeded random walk. |
| `types.odin` | Public API only: `run`, `Config`, `Snapshot`, `Input`, `Command`, `View`, `Event`, `Report`, limits, enums. |
| `admit.odin`, `tray.odin`, `dashboard.odin`, `app.odin` | Package-private: admission, host-report and intent translation, attempt/hooks/painter lifetime, executor. Darwin only. |
| `consumer/main.odin` | External executable using the public API only (`--once` finite mode). |
| `api_test/public_test.odin` | External refusal tests through the public surface (no native work). |
| `admit_test.odin`, `tray_test.odin`, `lifetime_test.odin`, `native_smoke_test.odin` | Internal `#+test` files: admission bounds, translation tables, allocator-refusal rollback, reentry refusal, hook guards, and the two native scenarios. |
| `proofs/Verified.lean`, `proofs/Eval.lean` | Lean port of `step`, theorems, vector emitter. |
| `model/resident.qnt` | Quint port of `step`, independent `safe` invariants, directed runs, normal and near instances. |
| `replay/replay_test.odin` | Replays Lean vectors and every Quint ITF trace against production `policy.step`. |
| `check.py` | The gate. |
| `ownership.md`, `design.md`, `design-review.md`, `review.md`, `tests.md` | Documents. |

## Retry 5: repairs for the seven blocking review findings

### B1 policy and executor defects (fixed, unverified)

Policy (`policy/transition.odin`, mirrored in `proofs/Verified.lean` and `model/resident.qnt`):

* `desired` is false in `Closing`, `Draining` and `Retired`. A queued reopen stays labeled Open
  (toggle false) until admission; only `Idle` with a selected open and `Preparing/Issued/Live`
  can be true. (design.md:125)
* One `reconcile` (authoritative correction, then at most one resync, never while quitting)
  is the single tail of `Decide`, `Prepared` (success and failure), `Applied` (success and failure)
  and `Ended`. Prepared and Ended now also honor `model_prefs_dirty` and `host_behind`.
* `Decide` with a live apply to run returns after emitting `apply` and no correct/resync;
  `Applied` emits the correction or resync once the real publication outcome is known. A failed
  application moves to `Closing` and therefore corrects the toggle to false first.
  The executor runs `handle(Applied effects)` from `do_apply`.
* Impossible driver boundaries are protocol faults, not silent no-ops: `Idle` with a stamp that
  is not the last serial, with an outstanding loan or a pending release claim, or in any phase
  other than Idle/Retired; `Live`, `Draining`, `Ended` with a stale or future stamp or in a wrong phase,
  including a duplicate `Ended`. They latch `Protocol`, quit, and never release or retire.

Executor (`app.odin`, `dashboard.odin`):

* `ordinary_turn` drains hook facts before the pump (a startup hook quit or fault skips the pump)
  and again after it. `handle_ended` flushes hooks, feeds `Ended` first, and counts/records the
  last Ended only when the policy retired (`e.retire`).
* `begin_idle` carries `ev.attempt`, applies the saved Idle exactly once after the release ack.
  `Live` and `Draining` boundary feeds report protocol faults.
* `close_scope` decides cleanliness from the policy (`!sc.s.clean`), not a local copy.
* Fatality of a failure is `became_terminal` (a newly latched `terminal`), so a non-fatal
  `Invalid_Input` update rejection no longer sets `first_terminal`.
* `offer` reports `Failure` (code `Invalid_Snapshot` or `Revision`, stage `Validate`) in both
  `first_error` and `Event.failure`, and counts a quitting-canceled offer as `Canceled`, not
  rejected.
* `hook_outcome` only records fault detail for the first fault, does not record `fault_reject`
  for ordinary ignored input (only a refused resize is a fault). `h_init`, `h_close`, `h_draw`
  use the same guard as the auxiliary hooks: non-nil host/user, active scope attempt, matching
  `&a.host`, matching window, phase in Issued/Live/Closing/Draining and `outstanding == serial`.
* Small notes from the review: `admit` maps `ds.Error.Alloc` to `Allocation`; `begin_accessory`
  `Wrong_Thread` is reported as `Wrong_Thread`.

### B2 Lean proofs (see the Proofs section; written by a delegated pass, unverified)

### B3 Quint and controls (see the Quint section; unverified)

### B4 visibility

`Scope`, `MAX_EFFECT_DEPTH`, `g_active`, `admit`, `tray_input`, `host_class`, `policy_intent`,
`tray_intent`, `external_intent`, `Mailbox`, `Attempt`, `attempt_hooks`, `apply_content`,
`Prepare_Result`, `prepare_attempt`, `release_attempt` are `@(private = "package")`. The
test seams `test_refuse_init_serial`, `test_scope`, `test_scene_total` are `when ODIN_TEST` and
`@(private = "package")`. `policy_intent`/`tray_intent` map enums by name (exhaustive switches), not
by ordinal. `api_test` no longer calls `admit`; its admission bounds moved to `admit_test.odin`.
`probe-public-api` in `check.py` is described in the check.py section.

### B5 native smoke evidence

`native_smoke_test.odin` now: records the real `ds.query_view` 30-day all-provider token total of
the live attempt (through the `ODIN_TEST` seam) and requires attempt 1 = fixture A, attempt 2 = fixture B
(different token totals by construction; recovery requires A); logs successful positive-wait pumps
in Idle and Live phases with the timeout; derives idle-draw evidence from the observed `draw_sequence`
and `draw_calls` of every Idle observation instead of a fixed string and fails if any Idle view drew;
and `frame_done` requires `completed == submitted == finished`.

### B6 test matrix (partial; remaining gaps are listed)

Added: policy table tests (protocol faults, queued reopen, apply-then-reconcile, prepared/ended
dirty and behind, quit on Ended); `admit_test.odin` (bounds including nil/negative slices and
string limits); `lifetime_test.odin` (allocator refusal at every allocation of `prepare_attempt` with
tracking-allocator leak and bad-free checks, reentry refusal without callbacks, hook phase/host/serial
guards, unhandled-key and ignored-input non-tainting, resize fault precedence).

**Still not covered** (honest gaps): a synthetic `tray_host/portable.Core` routing table through the
production adapter; executor-level tables for startup prefixes, close during pump, direct Ended,
delayed drain with a real driver; Ready snapshot bound matrix beyond the cases above and the
`ds.source_build` failure matrix; multiline-reason fallback and display-count tests. These require
either a native pump or a heap-backed `portable.Core` harness that was not written here.

### B7 working-tree scope

Not editable from here. See the coordinator items above; `tests.md` records the current state.

## Known risks to check first

1. Compile errors anywhere: nothing was compiled. Likely places: `lifetime_test.odin` hook-table
   calls (`h.pointer(nil, &a.host, ...)` signatures), `native_smoke_test.odin` struct field alignment, the
   `test_scope` seam in `run`.
2. The new protocol-fault policy changes many Quint directed runs and Lean vectors; the Lean
   `Eval.lean` vectors are regenerated from the proved definitions, the Quint directed runs
   and `tlcChoices` were edited to carry `attempt` on `Idle`.
3. Gekko must deliver `Idle(k)` with `k` equal to the last admitted serial. The attempt field of
   `Resident_Event` is documented as the latest admitted open, refused ones included; a refused
   open never increments the policy serial but also never issues, so a divergence would show as a
   protocol fault in the native smoke recovery scenario first.
4. `dp.destroy` after Gekko's close relies on dashboard_paint's repeat safety.

## History (older retries, condensed)

* Retries 1 to 4 fixed compile errors, Lean proof scripts, TLC bounds, closure checks and the
  path-with-space regexes in the negative controls; the run `resident-app.8d7a0c85f14f905b`
  passed all 46 stages before review rejected the design-level defects above.
