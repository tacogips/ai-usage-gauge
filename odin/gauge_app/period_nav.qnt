// Period navigation async race, explicit Cancel, stale Err, and Yesterday
// instant-projection model.
// Mirrors `app_next`, `execute_effects`, and `fill_ready` in `odin/gauge_app/app/main.odin`.
//
// Properties verified by Rust simulator and exhaustive bounded TLC:
//   1. A stale worker completion (Ok OR Err with `workerHistory != reqHistory`)
//      never overwrites the displayed period or sets `status = "Error"`.
//   2. Explicit user Cancel (`cancel` action) clears `pending` and prevents
//      automatic redispatch when the canceled worker completes.
//   3. An internal cancel or stale completion (when `not(userCanceled)` and
//      `not(stopping)`) immediately redispatches for `reqHistory` if the held
//      projection does not match `reqHistory`, so the app never stalls idle in
//      `Ready` showing an outdated period.
//   4. Switching between Today (0) and Yesterday (1) while holding a
//      `lastProjHistory == 0` snapshot projects `displayedHistory = reqHistory`
//      immediately without waiting for disk scan.
module period_nav {
  pure val MAX_H = 3

  var reqHistory: int       // c.history_days (0 = Today, 1 = Yesterday, 2..MAX_H = older)
  var workerBusy: bool      // c.state.busy
  var workerHistory: int    // c.dispatched_history_days of the in-flight worker job
  var pending: bool         // c.state.pending
  var userCanceled: bool    // c.state.canceled (explicit user Cancel Refresh)
  var status: str           // "Loading" | "Ready" | "Error" | "Canceled"
  var hasProj: bool         // c.state.has_projection
  var lastProjHistory: int  // c.state.last_projection.history_days
  var displayedHistory: int // b.snap.source.history_days currently shown
  var stopping: bool        // c.state.stopping or v.quitting

  pure def effHistory(req: int, proj: int): int =
    if (req == 1 and proj == 0) 1 else proj

  action init = all {
    reqHistory' = 0,
    workerBusy' = true,
    workerHistory' = 0,
    pending' = false,
    userCanceled' = false,
    status' = "Loading",
    hasProj' = false,
    lastProjHistory' = 0,
    displayedHistory' = 0,
    stopping' = false,
  }

  // User clicks Today (0), Yesterday (1), or Previous/Next period (0..MAX_H).
  action navigate(lag: int): bool = all {
    not(stopping),
    lag >= 0, lag <= MAX_H, lag != reqHistory,
    reqHistory' = lag,
    // Instant projection between 0 and 1 when we already hold a history_days==0 snapshot.
    displayedHistory' = if (status == "Ready" and hasProj and lastProjHistory == 0 and (lag == 0 or lag == 1))
                          effHistory(lag, lastProjHistory)
                        else displayedHistory,
    // If busy, mark pending (signal_stop); if idle, dispatch immediately for `lag`.
    workerBusy' = true,
    workerHistory' = if (workerBusy) workerHistory else lag,
    pending' = (workerBusy),
    userCanceled' = if (workerBusy) userCanceled else false,
    status' = status,
    hasProj' = hasProj,
    lastProjHistory' = lastProjHistory,
    stopping' = stopping,
  }

  // User explicitly clicks Cancel Refresh while a worker scan is in flight.
  action cancel: bool = all {
    not(stopping),
    workerBusy,
    not(userCanceled),
    pending' = false,
    userCanceled' = true,
    status' = "Canceled",
    reqHistory' = reqHistory,
    workerBusy' = workerBusy,
    workerHistory' = workerHistory,
    hasProj' = hasProj,
    lastProjHistory' = lastProjHistory,
    displayedHistory' = displayedHistory,
    stopping' = stopping,
  }

  // Worker completes its in-flight scan (outcome: "Ok", "Err", or "Canceled").
  action complete(outcome: str): bool = all {
    workerBusy,
    if (stopping) all {
      workerBusy' = false,
      pending' = false,
      userCanceled' = false,
      reqHistory' = reqHistory,
      workerHistory' = workerHistory,
      status' = status,
      hasProj' = hasProj,
      lastProjHistory' = lastProjHistory,
      displayedHistory' = displayedHistory,
      stopping' = stopping,
    } else {
      // Unconditional stale_period check for BOTH Ok and Err completions.
      val stale = (outcome == "Ok" or outcome == "Err") and workerHistory != reqHistory
      val effOutcome = if (stale) "Canceled" else outcome
      val live = not(userCanceled)
      val adopt = live and effOutcome == "Ok"
      val adoptErr = live and effOutcome == "Err"
      val needSync = not(userCanceled) and effOutcome == "Canceled" and
                     (not(hasProj) or lastProjHistory != reqHistory)
      val redispatch = pending or (not(userCanceled) and (stale or needSync))
      val nextStatus =
        if (adopt) "Ready"
        else if (adoptErr) "Error"
        else status
      all {
        reqHistory' = reqHistory,
        workerBusy' = redispatch,
        workerHistory' = if (redispatch) reqHistory else workerHistory,
        pending' = false,
        userCanceled' = false,
        status' = nextStatus,
        hasProj' = if (adopt) true else hasProj,
        lastProjHistory' = if (adopt) workerHistory else lastProjHistory,
        displayedHistory' = if (adopt) effHistory(reqHistory, workerHistory) else displayedHistory,
        stopping' = stopping,
      }
    }
  }

  // External refresh request (e.g. periodic timer or Refresh button).
  action refresh: bool = all {
    not(stopping),
    if (workerBusy) all {
      pending' = true,
      userCanceled' = userCanceled,
      workerBusy' = workerBusy,
      workerHistory' = workerHistory,
      reqHistory' = reqHistory,
      status' = status,
      hasProj' = hasProj,
      lastProjHistory' = lastProjHistory,
      displayedHistory' = displayedHistory,
      stopping' = stopping,
    } else all {
      workerBusy' = true,
      workerHistory' = reqHistory,
      pending' = false,
      userCanceled' = false,
      reqHistory' = reqHistory,
      status' = status,
      hasProj' = hasProj,
      lastProjHistory' = lastProjHistory,
      displayedHistory' = displayedHistory,
      stopping' = stopping,
    }
  }

  action quit: bool = all {
    not(stopping),
    stopping' = true,
    pending' = false,
    userCanceled' = userCanceled,
    reqHistory' = reqHistory,
    workerBusy' = workerBusy,
    workerHistory' = workerHistory,
    status' = status,
    hasProj' = hasProj,
    lastProjHistory' = lastProjHistory,
    displayedHistory' = displayedHistory,
  }

  action stutter: bool = all {
    reqHistory' = reqHistory,
    workerBusy' = workerBusy,
    workerHistory' = workerHistory,
    pending' = pending,
    userCanceled' = userCanceled,
    status' = status,
    hasProj' = hasProj,
    lastProjHistory' = lastProjHistory,
    displayedHistory' = displayedHistory,
    stopping' = stopping,
  }

  action step = any {
    {
      nondet lag = 0.to(MAX_H).oneOf()
      navigate(lag)
    },
    cancel,
    {
      nondet out = Set("Ok", "Err", "Canceled").oneOf()
      complete(out)
    },
    refresh,
    quit,
    stutter,
  }

  // Safety invariants:
  // 1. Whenever alive, idle, and in Ready state, displayedHistory == reqHistory.
  // 2. When idle and alive, `pending` and `userCanceled` are always false.
  // 3. `displayedHistory` and `reqHistory` always stay within [0, MAX_H].
  val safe = and {
    (not(stopping) and not(workerBusy) and status == "Ready") implies (displayedHistory == reqHistory),
    (not(stopping) and not(workerBusy)) implies (not(pending) and not(userCanceled)),
    reqHistory >= 0 and reqHistory <= MAX_H,
    displayedHistory >= 0 and displayedHistory <= MAX_H,
  }

  // Directed regression scenarios:
  // 1. Rapid Today -> Yesterday -> Today while scan is in flight.
  run rapidTodayYesterdayTest = init
    .then(complete("Ok"))
    .expect(status == "Ready" and hasProj and displayedHistory == 0 and not(workerBusy))
    .then(navigate(1))
    .expect(displayedHistory == 1 and workerBusy and workerHistory == 1)
    .then(navigate(0))
    .expect(displayedHistory == 0 and workerBusy and pending)
    .then(complete("Ok"))
    .expect(displayedHistory == 0 and workerBusy and workerHistory == 0)
    .then(complete("Ok"))
    .expect(not(workerBusy) and status == "Ready" and displayedHistory == 0 and safe)

  // 2. Explicit user Cancel Refresh must NOT auto-restart when worker completes.
  run explicitCancelNoRestartTest = init
    .then(navigate(2))
    .expect(workerBusy and workerHistory == 0 and pending)
    .then(cancel)
    .expect(workerBusy and not(pending) and userCanceled and status == "Canceled")
    .then(complete("Canceled"))
    .expect(not(workerBusy) and not(userCanceled) and status == "Canceled" and safe)

  // 3. Stale Err completion from an older period must NOT overwrite status with Error.
  run staleErrIgnoredTest = init
    .then(complete("Ok"))
    .expect(status == "Ready" and displayedHistory == 0)
    .then(navigate(2))
    .then(navigate(3))
    .then(complete("Err"))
    // Stale Err for period 2 is discarded and period 3 is dispatched cleanly.
    .expect(status == "Ready" and workerBusy and workerHistory == 3 and safe)
    .then(complete("Ok"))
    .expect(status == "Ready" and displayedHistory == 3 and not(workerBusy) and safe)
}

module period_nav_bounded {
  import period_nav.*

  var depth: int

  action boundedInit = all {
    depth' = 0,
    init,
  }

  action boundedStep = any {
    all {
      depth < 7,
      depth' = depth + 1,
      step,
    },
    all {
      depth' = depth,
      stutter,
    },
  }

  val boundedSafe = safe
}
