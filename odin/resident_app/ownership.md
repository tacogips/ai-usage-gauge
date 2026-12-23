# Ownership and failure precedence

Contract summary for `odin/resident_app` as implemented. `design.md` is the reviewed
design; where this file and the code differ from it, `implementation.md` lists the
deviation.

## Ownership

| Resource | Owner | Created | Released |
|---|---|---|---|
| Run guard (process `u32`) | `run` | atomic CAS 0→1 on entry | `defer` store 0, after cleanup |
| `Scope` | `run` (allocated with `cfg.allocator`) | after config and initial snapshot admission | freed after the final `Report` is copied |
| `th.Host` (tray model + status item installation) | `Scope`, operated only through `tray_host` | `th.init` | `th.invalidate` exactly once for every initialized host; freed only when cleanup is complete |
| Accessory application | Gekko `status_item` | `si.begin_accessory` | never ended (no public end operation); outlives `run` |
| Attempt (scene, painter, `gp.Host`, mailbox) | `Scope.attempt`, one at a time | `prepare_attempt` (unissued) | `release_attempt`, only after the matching `Ended` callback returned (or for an unissued rollback) |
| Window, MTKView, renderer | Gekko `window`, borrowed through `win.Window` during hooks | `Resident_Request` Open | Gekko, before `Ended` is delivered; the adapter's `on_close` drops our pointer |
| Snapshot storage | caller | caller | the accepted revision stays borrowed until a later `View` shows a different `accepted_revision` or `run` returns |
| Retained accepted snapshot | `Scope.accepted` (top-level copy; nested data borrowed) | on model acceptance | with the scope |

At most one attempt owns borrowed hook data. Its hook user pointer is `&attempt.host`;
it stays valid from preparation until `release_attempt`. Only the matching `Ended`
retires it (`policy` phase `Retired`); release is a separate claimed step
(`release_claimed`), performed at the next Idle boundary or after the driver returned.
Release never happens from Closing, Draining, a timeout, a stale or duplicate callback.
A missing `Ended` with an outstanding loan at driver return is a protocol fault: the
attempt is quarantined (never freed).

`policy.step` owns every decision. The executor performs each authorized effect once
and feeds its real outcome back. Hooks only record mailbox facts and request a window
stop; they never run a driver, publish the tray, or free owners.

## Turn order (ordinary Idle/Live/Draining boundary)

1. `Idle`/`Live`/`Draining` boundary fed to policy (a retired attempt is released first).
2. `si.pump_once(16)` exactly once; hook facts drained first, then the pump result.
3. A pump success authorizes at most one `th.poll_one` (never while the host is Behind).
   Only a consumed, committed poll with a non-`None` intent routes.
4. Unless quitting: `next` once. Command first, then one replacement (admission, then
   `th.update` with the toggle computed by policy).
5. `Decide`: preparation, live application, authoritative correction, resync, in that order.
6. `Reply`: Open / Close / Quit / Wait. `Ended` never answers Open.

## Failure precedence

1. The first observed error and its stage are immutable (`first_error`); the first fatal
   one is kept separately (`first_terminal`); cleanup failure is kept separately again.
2. Hook facts are processed in delivery order before the enclosing operation's result.
3. At `Ended` the driver's own failure and the adapter's local mailbox failure are both
   recorded; a generic `Init_Rejected`/`Draw_Rejected` does not hide local detail.
4. Attempt-local failures (preparation, scene, paint, refused init, native session,
   drain timeout) are `Fault.Attempt`: reported, toggle reconciled, a new request is
   required. They never loop on a bad snapshot.
5. Fatal faults (`Input`, `Exhausted`, `Protocol`, `Terminal`, `Cleanup`) set the sticky
   quit (`quit_source = Fatal`), cancel pending opens and every later `th.update`/`th.resync`,
   and return Quit at the earliest boundary. Final `Ended` is still consumed.
6. Severity: incomplete cleanup > other terminal failure > recovered error > clean. An
   injected failure is still a reported error; only its test accepts it.
   An impossible driver boundary (stale, future or duplicate stamp, wrong phase, `Idle` with a
   loan outstanding) is a `Protocol` fault: it never retires or releases anything, is not
   counted as an `Ended`, and latches quit.
   The tray toggle is false in Closing, Draining and Retired: a queued reopen stays labeled Open
   until it is admitted.
7. After the driver returns, `th.invalidate` runs exactly once (detach included). Cleanup
   is complete only if the host reports `cleanup_complete`, phase Zero, no installation,
   and an actual successful detach when still attached. Otherwise the host storage is
   kept (quarantined) and the run is `Incomplete`.
