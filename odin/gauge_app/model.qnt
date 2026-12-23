// Bounded model of odin/gauge_app coordinator `step` (state.odin),
// mirroring proofs/Verified.lean `step`. Every action records its
// inputs in op_* fields; the Odin replay driver (replay/main.odin)
// drives the real `gauge_app.step` with exactly those inputs and
// compares every modelled observable (state fields and Effects)
// after init and each step.
//
// Modelling choices, matching production for the modelled ops:
// - Edit_Query/Edit_Display are VALID patches only (production
//   validates inside the transition; invalid patches are inert and
//   covered by Odin unit tests, not by this model). Edit_Query
//   bumps the epoch, Edit_Display never does.
// - IDs/epochs/revisions use the production bound MAXV=max(u64):
//   checked_succ failure there stops admission. Nondet choices stay
//   small (0..3) so traces are short, but counters may grow past 3
//   through repeated dispatch/edit/offer steps, exactly as in
//   production; exhaustion at the production bound is covered by a
//   fabricated-state Odin unit test. TLC uses bounded.qnt, which
//   bounds transition depth; check.py stages that copy with MAXV=8
//   (TLC rejects the 2^64-1 literal), exercising exhaustion earlier.
// - Complete outcome "Canceled" leaves status unchanged with no
//   publish, matching proofs/Verified.lean and production step
//   (a worker-reported Canceled is displayed via the Cancel event).
// - Settings/projection payloads, deadlines and the binding key are
//   not modelled: they do not influence coordinator decisions.
//   now_mono is fixed nonzero in replay traces only for deadline
//   bookkeeping, which is covered by Odin unit tests.
module gauge_app {
  pure val MAXV = 18446744073709551615

  type St = {
    stopping: bool, busy: bool, pending: bool, canceled: bool,
    epoch: int, issued_job: int, running_epoch: int, last_consumed: int,
    accepted_data: int, issued_rev: int, accepted_rev: int, outstanding: int,
    error_retry: bool, has_success: bool, has_error: bool, started: bool,
    status: str,
    op: str, op_id: int, op_epoch: int, op_rev: int, op_outcome: str,
    eff_dispatch: bool, eff_dispatch_id: int, eff_dispatch_epoch: int,
    eff_publish: str, eff_offer_rev: int, eff_stop: bool,
    eff_signal_stop: bool, eff_retire: bool,
  }

  var st: St

  pure val initSt = {
    stopping: false, busy: false, pending: false, canceled: false,
    epoch: 1, issued_job: 0, running_epoch: 0, last_consumed: 0,
    accepted_data: 0, issued_rev: 1, accepted_rev: 1, outstanding: 0,
    error_retry: false, has_success: false, has_error: false, started: false,
    status: "Loading",
    op: "init", op_id: 0, op_epoch: 0, op_rev: 0, op_outcome: "",
    eff_dispatch: false, eff_dispatch_id: 0, eff_dispatch_epoch: 0,
    eff_publish: "None", eff_offer_rev: 0, eff_stop: false,
    eff_signal_stop: false, eff_retire: false,
  }

  pure def publish_of(status: str): str = status

  // try_dispatch with base publish/retire preserved (Complete path).
  pure def try_dispatch(s: St, base_publish: str, base_retire: bool): St =
    if (s.issued_job >= MAXV)
      { ...s, stopping: true, busy: false, pending: false, canceled: false,
        eff_dispatch: false, eff_publish: base_publish, eff_retire: base_retire,
        eff_stop: true }
    else
      { ...s, busy: true, pending: false, canceled: false,
        issued_job: s.issued_job + 1, running_epoch: s.epoch,
        eff_dispatch: true, eff_dispatch_id: s.issued_job + 1,
        eff_dispatch_epoch: s.epoch, eff_publish: base_publish,
        eff_retire: base_retire }

  pure def trans(s0: St, op: str, oid: int, oepoch: int, orev: int, outcome: str): St = {
    val s = { ...s0, op: op, op_id: oid, op_epoch: oepoch, op_rev: orev,
              op_outcome: outcome, eff_dispatch: false, eff_dispatch_id: 0,
              eff_dispatch_epoch: 0, eff_publish: "None", eff_offer_rev: 0,
              eff_stop: false, eff_signal_stop: false, eff_retire: false }
    if (op == "Quit") {
      if (s.stopping) s
      else { ...s, stopping: true, pending: false,
             eff_signal_stop: s.busy, eff_stop: true }
    } else if (op == "Start") {
      val s1 = { ...s, started: true }
      if (s1.stopping) s1
      else if (s1.busy) { ...s1, pending: true }
      else try_dispatch(s1, "None", false)
    } else if (op == "Due") {
      if (s.stopping or s.busy) s else try_dispatch(s, "None", false)
    } else if (op == "Refresh") {
      if (s.stopping) s
      else if (s.busy) { ...s, pending: true }
      else try_dispatch(s, "None", false)
    } else if (op == "EditQuery") {
      if (s.stopping) s
      else if (s.epoch >= MAXV)
        { ...s, stopping: true, pending: false, eff_signal_stop: s.busy, eff_stop: true }
      else {
        // Production Edit_Query clears has_success/has_error (and
        // projection, unmodelled) so no stale error survives the epoch.
        val s1 = { ...s, epoch: s.epoch + 1, has_success: false,
                   has_error: false, status: "Loading" }
        if (s1.busy)
          { ...s1, pending: true, eff_signal_stop: true, eff_publish: "Loading" }
        else try_dispatch(s1, "Loading", false)
      }
    } else if (op == "EditDisplay") {
      if (s.stopping) s
      else { ...s, eff_publish: publish_of(s.status) }
    } else if (op == "Cancel") {
      if (s.stopping) s
      else if (s.busy)
        { ...s, pending: false, canceled: true, status: "Canceled",
          eff_signal_stop: true, eff_publish: "Canceled" }
      else { ...s, pending: false }
    } else if (op == "Complete") {
      if (not(s.busy) or oid != s.issued_job or oepoch != s.running_epoch or not(s.last_consumed < oid))
        s
      else {
        val was_canceled = s.canceled
        val sb = { ...s, busy: false, canceled: false, last_consumed: oid,
                   eff_retire: true }
        if (sb.stopping) sb
        else {
          val live = not(was_canceled) and oepoch == sb.epoch
          val sd = if (live and outcome == "Ok" and sb.accepted_data < oid)
                     { ...sb, accepted_data: oid, has_success: true,
                       has_error: false, status: "Ready" }
                   else if (live and outcome == "Err")
                     { ...sb, status: "Error", has_error: true }
                   else if (live and outcome == "Canceled")
                     sb
                   else sb
          val pub = if (live and outcome == "Ok" and s.accepted_data < oid) "Ready"
                    else if (live and outcome == "Err") "Error" else "None"
          val sd2 = { ...sd, eff_publish: pub }
          if (sd2.pending) try_dispatch({ ...sd2, pending: false }, pub, true)
          else sd2
        }
      }
    } else if (op == "Offer") {
      if (s.stopping or s.outstanding != 0) s
      else if (s.issued_rev >= MAXV)
        { ...s, stopping: true, pending: false, eff_signal_stop: s.busy, eff_stop: true }
      else
        { ...s, issued_rev: s.issued_rev + 1, outstanding: s.issued_rev + 1,
          eff_offer_rev: s.issued_rev + 1 }
    } else if (op == "Ack") {
      if (s.outstanding == 0) s
      else if (orev == s.outstanding)
        { ...s, accepted_rev: orev, outstanding: 0, error_retry: false }
      else if (orev == s.accepted_rev) s
      else { ...s, stopping: true, pending: false,
             eff_signal_stop: s.busy, eff_stop: true }
    } else if (op == "Reject") {
      if (s.outstanding == 0 or orev != s.outstanding) s
      else if (s.stopping) { ...s, outstanding: 0 }
      else if (not(s.error_retry))
        { ...s, outstanding: 0, error_retry: true, status: "Error",
          eff_publish: "Error" }
      else
        { ...s, outstanding: 0, stopping: true, pending: false,
          eff_signal_stop: s.busy, eff_stop: true }
    } else s
  }

  action init = all { st' = initSt }

  action doStart: bool = all { st' = trans(st, "Start", 0, 0, 0, "") }
  action doDue: bool = all { st' = trans(st, "Due", 0, 0, 0, "") }
  action doRefresh: bool = all { st' = trans(st, "Refresh", 0, 0, 0, "") }
  action doEditQuery: bool = all { st' = trans(st, "EditQuery", 0, 0, 0, "") }
  action doEditDisplay: bool = all { st' = trans(st, "EditDisplay", 0, 0, 0, "") }
  action doCancel: bool = all { st' = trans(st, "Cancel", 0, 0, 0, "") }
  action doQuit: bool = all { st' = trans(st, "Quit", 0, 0, 0, "") }
  action doOffer: bool = all { st' = trans(st, "Offer", 0, 0, 0, "") }
  action doComplete(id: int, epoch: int, outcome: str): bool = all {
    id >= 0 and id <= MAXV and epoch >= 0 and epoch <= MAXV and
    (outcome == "Ok" or outcome == "Err" or outcome == "Canceled"),
    st' = trans(st, "Complete", id, epoch, 0, outcome) }
  action doAck(rev: int): bool = all {
    rev >= 0 and rev <= MAXV, st' = trans(st, "Ack", 0, 0, rev, "") }
  action doReject(rev: int): bool = all {
    rev >= 0 and rev <= MAXV, st' = trans(st, "Reject", 0, 0, rev, "") }

  // Nondet choices are scoped per branch (N1): hoisting all five
  // outside `any` made TLC enumerate the full 8*4*4*3*4 cross product
  // for every simple op. Each branch now declares only the choices
  // it consumes, with identical reachable transitions.
  action step = any {
    {
      nondet o = Set("Start", "Due", "Refresh", "EditQuery", "EditDisplay",
                     "Cancel", "Quit", "Offer").oneOf()
      if (o == "Start") doStart
      else if (o == "Due") doDue
      else if (o == "Refresh") doRefresh
      else if (o == "EditQuery") doEditQuery
      else if (o == "EditDisplay") doEditDisplay
      else if (o == "Cancel") doCancel
      else if (o == "Quit") doQuit
      else doOffer
    },
    {
      nondet a = Set(0, 1, 2, 3).oneOf()
      nondet b = Set(0, 1, 2, 3).oneOf()
      nondet oc = Set("Ok", "Err", "Canceled").oneOf()
      doComplete(a, b, oc)
    },
    {
      nondet c = Set(0, 1, 2, 3).oneOf()
      doAck(c)
    },
    {
      nondet c = Set(0, 1, 2, 3).oneOf()
      doReject(c)
    },
  }

  val safe =
    st.epoch >= 1 and st.epoch <= MAXV and
    st.issued_job >= 0 and st.issued_job <= MAXV and
    st.running_epoch >= 0 and st.running_epoch <= MAXV and
    st.last_consumed >= 0 and st.last_consumed <= st.issued_job and
    st.accepted_data >= 0 and st.accepted_data <= st.last_consumed and
    (not(st.busy) or (st.last_consumed < st.issued_job and st.running_epoch >= 1 and st.running_epoch <= st.epoch)) and
    (st.busy or (not(st.canceled) and st.last_consumed == st.issued_job)) and
    st.accepted_rev >= 1 and st.accepted_rev <= st.issued_rev and
    st.issued_rev >= 1 and st.issued_rev <= MAXV and
    (st.outstanding == 0 or (st.outstanding == st.issued_rev and st.accepted_rev < st.outstanding)) and
    (not(st.stopping) or not(st.pending)) and
    (st.status == "Loading" or st.status == "Ready" or st.status == "Error" or st.status == "Canceled") and
    (st.eff_publish == "None" or st.eff_publish == "Loading" or st.eff_publish == "Ready" or st.eff_publish == "Error" or st.eff_publish == "Canceled") and
    (not(st.eff_dispatch) or st.eff_dispatch_id == st.issued_job)

  run cancel_requeue_run =
    init.then(doStart).then(doRefresh).then(doCancel).then(doRefresh)
      .then(doComplete(1, 1, "Ok")).then(doComplete(1, 1, "Ok")).then(doComplete(2, 1, "Ok"))
      .expect(st.accepted_data == 2 and st.status == "Ready" and not(st.pending))

  run edit_fencing_run =
    init.then(doStart).then(doEditQuery)
      .then(doComplete(1, 1, "Err")).then(doComplete(2, 2, "Ok"))
      .expect(st.epoch == 2 and st.accepted_data == 2 and st.status == "Ready")

  run offer_reject_recovery_run =
    init.then(doOffer).then(doReject(2)).then(doOffer).then(doAck(3))
      .expect(st.accepted_rev == 3 and st.outstanding == 0 and not(st.stopping))

  run double_reject_run =
    init.then(doOffer).then(doReject(2)).then(doOffer).then(doReject(3))
      .expect(st.stopping and st.eff_stop)

  run quit_absorbing_run =
    init.then(doStart).then(doQuit).then(doRefresh).then(doComplete(1, 1, "Ok"))
      .expect(st.stopping and not(st.eff_dispatch) and st.accepted_data == 0)

  run display_edit_run =
    init.then(doStart).then(doComplete(1, 1, "Ok")).then(doEditDisplay)
      .expect(st.accepted_data == 1 and st.epoch == 1 and st.eff_publish == "Ready" and not(st.eff_dispatch))

  run stale_error_run =
    init.then(doStart).then(doComplete(1, 1, "Err")).then(doRefresh).then(doComplete(2, 1, "Ok"))
      .expect(st.accepted_data == 2 and st.status == "Ready")

  run third_dispatch_run =
    init.then(doStart).then(doComplete(1, 1, "Ok"))
      .then(doStart).then(doComplete(2, 1, "Ok"))
      .then(doStart).then(doComplete(3, 1, "Ok")).then(doStart)
      .expect(not(st.stopping) and st.issued_job == 4 and st.eff_dispatch)
}
