# Gauge tray host implementation

**Status: not complete. Edits in this retry are unverified.** Of my shell commands, only a plain `rm` ran. Every `mise`, `odin`, `python` and compound command was refused, so I did not compile, test or run anything. The command node must run `mise exec -- python -B odin/tray_host/check.py` and read the first failing stage.

The last independent run (`.raven/tray-host.f704e4ebeff8`, log `.raven/tray-host-check.log`) passed all 80 stages. The review of that run (`review.md`) then rejected it for five blocking groups. This retry addresses part of groups 1, 2 and 5. Everything else is listed under "Not done".

## Files

| File | Content |
| --- | --- |
| `portable/map.odin` | Checked view predicate: signed-length and span checks, text rules, canonical image absence and Gauge geometry, separator rules, IDs, row count, position+1 numbering. |
| `portable/host.odin` | Core state (desired D, installed B), single-use pending operation, publication prepare and finish, revision ceiling, authority drop, ordered routing decision, activation returning one intent. |
| `mapping.odin` | `si.Spec`/`si.Row` mapping with `Image_Pair{one 1.0, two 2.0}`, no copy. |
| `host.odin` | Public `Host` API with main-thread, nil, alignment, busy, dirty and closing guards. |
| `consumer/main.odin` | Separate short-lived accessory process. |
| `proofs/TrayHost.lean`, `proofs/Eval.lean` | Lean theorems and the independent oracle evaluator. |
| `model/host.qnt`, `replay/main.odin`, `oracle/main.odin` | Quint model, replay driver against `portable`, differential oracle. |
| `check.py` | Fail-closed gate. Products go under `.raven/tray-host.<random>/`. |

## Changed in this retry (unverified)

Review finding 1, single-use prepare/finish contract (`portable/host.odin`):
* `Core.pending` holds one `Pending` (`None`, `Attach`, `Replace`, `Detach`).
* `begin_publication` is the prepare step for attach and replacement. It sets `pending` and returns `Busy` at `Guard` if one is already pending.
* `prepare_detach` is the prepare step for detach. It returns `Busy` if one is pending and `Not_Attached` if there is no B.
* `commit_attach` and `commit_replace` now return `bool`. Each requires the matching pending kind and consumes it. A mismatched or repeated finish returns false and changes nothing.
* `abandon_pending` consumes a pending operation after a refused native call, without advancing B. `drop_installed` also consumes it.
* `route` and `activate` return `Busy` while one is pending, so nothing intervenes between prepare and finish.
* `host.odin`, `replay/main.odin`, `oracle/main.odin` and the portable test fixture call these in order. Failed attach, replacement, overflow sampling and detach abandon the pending operation.
* The `View` is a by-value loan. Completion ends it, and no code retains it after finish. There is no runtime enforcement of that; the design's "expires" is by convention here.
* New test `pending_operation_is_single_use`.

Finding 2, tests:
* `all_actions_route_once` now includes `ratio_budget` and the false comment is gone. The two fixtures use opposite `show_cost`, `cost_only` and `login_enabled` values. The test asserts exact `flag` and `mask` for the coupled budget intent, the pie masks and the nonbudget ratio masks.
* `consumer/main.odin` now asserts that the attach revision starts at the lifetime, that `update_b` advances the revision by exactly 1 with the same lifetime and a new generation, that a clean `resync` does no model or native work, that unchanged update attempts no publication, and that reattach gets a different lifetime.

Finding 5, gate:
* `check.py` fails on a stale `_apalache-out` at the repository root. I removed the stale directory (a generated artifact from earlier runs).
* `consumer()` now requires the milestone sequence to equal the expected list exactly, in order, with a single `complete`.

## Changed in retry 3 (unverified: every toolchain command was refused again)

Finding 1, prepare/finish contract:
* `Core.prepared` records the model token (instance, generation, closed) taken by `begin_publication`. `commit_attach` and `commit_replace` return false and change nothing unless the view passed to them matches it.
* `begin_publication` now requires `attached == replacing` (`Already_Attached` / `Not_Attached` at `Guard`). `commit_attach` also rejects `lifetime == 0` and an already attached core.
* `refresh_desired` returns `Busy` while an operation is pending.
* `drop_installed` is split. `finish_detach` completes a prepared detach and returns false unless a detach is pending. `lose_ownership` is the unconditional `Invalid_Handle` teardown used by `native_fail`.
* `host.odin` `publish` and `do_detach` check the finish results. A refused finish abandons the pending operation, reports `Invalid_View` and never sets `publication_committed`. `replay` and `oracle` check the results too.
* New test `prepare_finish_guards`; new mutation control `commit-accepts-foreign-view`.

Finding 2: `all_actions_route_once` now asserts the expected `SetBudgetDisplay` mask (`ratio_mask` with the budget bit cleared when on, set when off), not just agreement between the two rows.

Finding 5 (partial): `portable-test-*` requires exactly as many tests as there are `@(test)` in `portable_test.odin`. Mutation-control tests use `PORTABLE_TIMEOUT`. `manifest.json` records tool versions, dependency revisions and source SHA-256 values. Stale `UNVERIFIED` comments are removed.

Check first: `prepared_matches` and the `Core` field order (`scratch` must stay first); the mutation anchor `|| !prepared_matches(c, v) {` must occur exactly twice; the new test assumes `setup` leaves the core attached with lifetime 5.

## Not done (still)

Group 2 (tests): the attached native lifecycle and fault-injection tests in `host_test.odin` (failed replacement, resync, invalidate retry while Closing, A→B→A, detach refusal, reattach, overflow and poll refusal, genuine `Invalid_Handle`, `Misaligned`, `Closed` before `Nil_Input`, failing allocator, allocation and native-call counts, malformed staging). Also the remaining mapping tests (empty clears, long tooltips, unavailable bars, approval, disabled checked, closed view), the remaining `check_view_rejections` and the lifetime and boundary portable tests. Consumer: `Row.images` and long tooltip need providers in the fixture.

Group 3 (proofs and oracle): the list-level mapping, warning bound, full paired-media, publication induction and per-reason routing theorems in `TrayHost.lean`. Oracle: `-o:speed`, the Closed verdict, `image_absent`, malformed strides, full row lists. Gate: theorem inventory, `.olean` existence, axiom audit and `-DwarningAsError=true` on `Eval.lean`.

Group 4 (Quint and replay): `model/host.qnt` still has one slot, a reused lifetime and small bounds, and omits quit, overflow, `Lost_Ownership`, `Revision_Exhausted`, stale handle and foreign instance. Replay does not import `vendor/raven/quint-odin`, and random and directed coverage are not reported separately.

Group 5 (gate): `deps.py` and `lean prove` still run in the repository root. Also missing: consumer `deps.py`, forbidden-subtree rules, `otool` linkage, external visibility probes, the five required negative controls, pristine staged baselines, a separate 30 s native runtime timeout, exact test names and manifest tool and hash metadata.

## Risks to check first

1. The new `Pending` code and every caller changed. A missed `abandon_pending` on a failure path leaves the host `Busy` on the next operation.
2. `all_actions_route_once`: `tm.CHARTS` field names (`pie`, `ratio`, `bit`) and that `inp.cost_only` and `inp.show_cost` exist on `tm.Input`. `fixture()` sets `ratio_mask` to the budget bit, which the flag assertion relies on.
3. The consumer asserts that reattach returns a different lifetime, per Gekko's contract.
4. The consumer milestone list in `check.py` must match what `consumer/main.odin` prints (`pump_` prefix plus name).
5. Debug and speed replay time for 100 random traces of 60 steps.
