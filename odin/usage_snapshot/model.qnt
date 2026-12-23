// Bounded model of odin/usage_snapshot ticket fencing, generation
// high-water marks, per-machine supply disposition, rate-revision
// monotonicity and post-destroy fencing (design I1, fixture RF2): two
// machines, three serials, actions through depth six. Every action
// records its inputs in op_* fields; the Odin replay driver
// (odin/usage_snapshot/replay/main.odin) drives a real snap.Owner
// through init/begin/finish/cancel/view/destroy with exactly those
// inputs and compares every observable (serials, view, marks, rate
// revision, machine statuses, returned Error) after each step.
//
// Generation marks advance only through a matching finish supply
// (doSupplyPublish), never through detached accept/reject actions.
// A Fresh supply after Stale/Missing for the same machine is a
// recovery ("Recovered"). Missing/Stale supplies that admit nothing
// required under the pending disposition end in "NoData". Rate
// revisions are captured at begin (pending_rate) and must not regress
// against the last accepted revision at finish.
//
// Not modelled: pricing arithmetic, calendar coverage, allocation
// failure ordinals. Those are covered by native Odin tests and
// proofs/Verified.lean.
module usage_snapshot {
  pure val MAX_SERIAL = 3
  pure val MAX_GEN = 2

  type St = {
    next_serial: int,
    pending: int,
    published: int,
    destroyed: bool,
    gen_a: int,
    gen_b: int,
    res: str,
    op_serial: int,
    op_machine: str,
    op_gen: int,
    status_a: str,
    status_b: str,
    disp: str,
    pending_disp: str,
    rate_rev: int,
    pending_rate: int,
    op_status: str,
    op_kind: int,
  }

  var st: St

  // Production ticket_may_publish.
  pure def may_publish(has_pending: bool, pending: int, ticket: int): bool =
    has_pending and pending != 0 and pending == ticket

  // Production mark_accepts, simplified to equal-generation bound identity
  // (the replay driver always supplies the same observed cutoff).
  pure def mark_ok(has_mark: bool, mark_gen: int, new_gen: int, fresh: bool, regressing: bool, equal_same: bool): bool =
    if (new_gen <= 0) false
    else if (not(has_mark)) true
    else if (new_gen < mark_gen) false
    else if (new_gen == mark_gen) equal_same
    else if (fresh) not(regressing)
    else true

  pure val initSt = {
    next_serial: 0, pending: 0, published: 0, destroyed: false,
    gen_a: 0, gen_b: 0, res: "Init", op_serial: 0, op_machine: "", op_gen: 0,
    status_a: "None", status_b: "None", disp: "Current", pending_disp: "Current",
    rate_rev: 1, pending_rate: 1, op_status: "", op_kind: 0,
  }

  action init = all {
    st' = initSt,
  }

  action doBegin: bool = all {
    not(st.destroyed),
    st.next_serial < MAX_SERIAL,
    val s = st
    st' = {
      next_serial: s.next_serial + 1, pending: s.next_serial + 1,
      published: s.published, destroyed: s.destroyed,
      gen_a: s.gen_a, gen_b: s.gen_b, res: "Begin",
      op_serial: s.next_serial + 1, op_machine: s.op_machine, op_gen: s.op_gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.disp, rate_rev: s.rate_rev, pending_rate: s.rate_rev,
      op_status: "", op_kind: 0 },
  }

  // Begin capturing an explicit rate revision (must be >= 1).
  action doBeginRate(rev: int): bool = all {
    not(st.destroyed),
    st.next_serial < MAX_SERIAL,
    rev >= 1 and rev <= 2,
    val s = st
    st' = {
      next_serial: s.next_serial + 1, pending: s.next_serial + 1,
      published: s.published, destroyed: s.destroyed,
      gen_a: s.gen_a, gen_b: s.gen_b, res: "Begin",
      op_serial: s.next_serial + 1, op_machine: s.op_machine, op_gen: s.op_gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.disp, rate_rev: s.rate_rev, pending_rate: rev,
      op_status: "", op_kind: 0 },
  }

  // Matching finish supplying both machines Fresh at their current marks
  // (or generation 1 when unmarked). Requires a non-regressing rate.
  action doFinishMatch: bool = all {
    not(st.destroyed),
    may_publish(st.pending != 0, st.pending, st.pending),
    st.pending_rate >= st.rate_rev,
    val s = st
    val ga = if (s.gen_a > 0) s.gen_a else 1
    val gb = if (s.gen_b > 0) s.gen_b else 1
    st' = {
      next_serial: s.next_serial, pending: 0, published: s.pending,
      destroyed: s.destroyed, gen_a: ga, gen_b: gb, res: "Published",
      op_serial: s.pending, op_machine: "", op_gen: 0,
      status_a: "Fresh", status_b: "Fresh", disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.pending_rate,
      pending_rate: s.pending_rate, op_status: "Fresh", op_kind: 0 },
  }

  // Matching finish that fails validation (e.g. generation 0 input or a
  // regressed rate revision): pending is consumed, published preserved.
  action doFinishFail: bool = all {
    not(st.destroyed),
    st.pending != 0,
    val s = st
    st' = {
      next_serial: s.next_serial, pending: 0, published: s.published,
      destroyed: s.destroyed, gen_a: s.gen_a, gen_b: s.gen_b, res: "FinishFail",
      op_serial: s.pending, op_machine: "", op_gen: 0,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: "", op_kind: 0 },
  }

  action doFinishStale(ticket: int): bool = all {
    not(st.destroyed),
    ticket >= 1 and ticket <= MAX_SERIAL,
    not(may_publish(st.pending != 0, st.pending, ticket)),
    val s = st
    st' = {
      next_serial: s.next_serial, pending: s.pending, published: s.published,
      destroyed: s.destroyed, gen_a: s.gen_a, gen_b: s.gen_b, res: "Stale",
      op_serial: ticket, op_machine: s.op_machine, op_gen: s.op_gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: s.op_status, op_kind: s.op_kind },
  }

  action doCancelMatch: bool = all {
    not(st.destroyed),
    st.pending != 0,
    val s = st
    st' = {
      next_serial: s.next_serial, pending: 0, published: s.published,
      destroyed: s.destroyed, gen_a: s.gen_a, gen_b: s.gen_b, res: "Cancelled",
      op_serial: s.pending, op_machine: s.op_machine, op_gen: s.op_gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: s.op_status, op_kind: s.op_kind },
  }

  action doCancelStale(ticket: int): bool = all {
    not(st.destroyed),
    ticket >= 1 and ticket <= MAX_SERIAL,
    not(may_publish(st.pending != 0, st.pending, ticket)),
    val s = st
    st' = {
      next_serial: s.next_serial, pending: s.pending, published: s.published,
      destroyed: s.destroyed, gen_a: s.gen_a, gen_b: s.gen_b, res: "CancelStale",
      op_serial: ticket, op_machine: s.op_machine, op_gen: s.op_gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: s.op_status, op_kind: s.op_kind },
  }

  // Change the disposition captured by the NEXT begin.
  action doSetDisp(d: str): bool = all {
    not(st.destroyed),
    d == "Current" or d == "Historical",
    val s = st
    st' = {
      next_serial: s.next_serial, pending: s.pending, published: s.published,
      destroyed: s.destroyed, gen_a: s.gen_a, gen_b: s.gen_b, res: "SetDisp",
      op_serial: s.op_serial, op_machine: s.op_machine, op_gen: s.op_gen,
      status_a: s.status_a, status_b: s.status_b, disp: d,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: d, op_kind: s.op_kind },
  }

  pure def other_of(machine: str): str =
    if (machine == "a") "b" else "a"

  pure def status_of(s: St, machine: str): str =
    if (machine == "a") s.status_a else s.status_b

  pure def mark_of(s: St, machine: str): int =
    if (machine == "a") s.gen_a else s.gen_b

  pure def norm_status(s: str): str =
    if (s == "None") "Fresh" else s

  pure def admitted_of(status: str, disp: str): bool =
    status == "Fresh" or (status == "Stale" and disp == "Historical")

  pure def supply_accepted(s: St, machine: str, gen: int, status: str): bool =
    if (status == "Missing") true
    else mark_ok(mark_of(s, machine) != 0, mark_of(s, machine), gen, status == "Fresh", false, true)

  pure def other_supplied_gen(s: St, machine: str): int =
    if (norm_status(status_of(s, other_of(machine))) == "Missing") 0
    else if (mark_of(s, other_of(machine)) > 0) mark_of(s, other_of(machine))
    else 1

  // Integrated supply finish: the target machine is supplied with
  // (status, gen); the other machine is re-supplied at its last
  // published status (Fresh generation 1 when never published).
  // Publishes when the target mark accepts (or target is Missing) and
  // at least one required machine is admitted under pending_disp.
  action doSupplyPublish(machine: str, gen: int, status: str): bool = all {
    not(st.destroyed),
    st.pending != 0,
    st.pending_rate >= st.rate_rev,
    machine == "a" or machine == "b",
    status == "Fresh" or status == "Stale" or status == "Missing",
    supply_accepted(st, machine, gen, status) and
      (admitted_of(status, st.pending_disp) or
       admitted_of(norm_status(status_of(st, other_of(machine))), st.pending_disp)),
    val s = st
    st' = {
      next_serial: s.next_serial, pending: 0, published: s.pending,
      destroyed: s.destroyed,
      gen_a: if (machine == "a" and status != "Missing") gen
             else if (other_of(machine) == "a" and norm_status(status_of(s, "a")) != "Missing") other_supplied_gen(s, machine)
             else s.gen_a,
      gen_b: if (machine == "b" and status != "Missing") gen
             else if (other_of(machine) == "b" and norm_status(status_of(s, "b")) != "Missing") other_supplied_gen(s, machine)
             else s.gen_b,
      res: if (status == "Fresh" and (status_of(s, machine) == "Stale" or status_of(s, machine) == "Missing")) "Recovered" else "Published",
      op_serial: s.pending, op_machine: machine, op_gen: gen,
      status_a: if (machine == "a") status else norm_status(status_of(s, other_of(machine))),
      status_b: if (machine == "b") status else norm_status(status_of(s, other_of(machine))),
      disp: s.disp, pending_disp: s.pending_disp,
      rate_rev: s.pending_rate, pending_rate: s.pending_rate,
      op_status: status, op_kind: 0 },
  }

  // Integrated supply finish admitting no required machine: NoData,
  // pending consumed, published view and marks preserved.
  action doSupplyNoData(machine: str, gen: int, status: str): bool = all {
    not(st.destroyed),
    st.pending != 0,
    st.pending_rate >= st.rate_rev,
    machine == "a" or machine == "b",
    status == "Fresh" or status == "Stale" or status == "Missing",
    supply_accepted(st, machine, gen, status) and
      not(admitted_of(status, st.pending_disp) or
       admitted_of(norm_status(status_of(st, other_of(machine))), st.pending_disp)),
    val s = st
    st' = {
      next_serial: s.next_serial, pending: 0, published: s.published,
      destroyed: s.destroyed, gen_a: s.gen_a, gen_b: s.gen_b, res: "NoData",
      op_serial: s.pending, op_machine: machine, op_gen: gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: status, op_kind: 0 },
  }

  action doSupplyReject(machine: str, gen: int, status: str): bool = all {
    not(st.destroyed),
    st.pending != 0,
    machine == "a" or machine == "b",
    (status == "Fresh" or status == "Stale"),
    val tmark = if (machine == "a") st.gen_a else st.gen_b
    not(mark_ok(tmark != 0, tmark, gen, status == "Fresh", false, true)),
    val s = st
    st' = {
      next_serial: s.next_serial, pending: 0, published: s.published,
      destroyed: s.destroyed, gen_a: s.gen_a, gen_b: s.gen_b, res: "FinishFail",
      op_serial: s.pending, op_machine: machine, op_gen: gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: status, op_kind: 0 },
  }

  // Fresh supply whose observed_through regresses below the mark's cutoff
  // (gen > mark) or differs at an equal generation: mark_ok with
  // regressing = true / equal_same = false rejects it (N4 fence). The replay
  // driver supplies observed_through = now - 1h for op_kind == 1.
  action doSupplyRejectCutoff(machine: str, gen: int): bool = all {
    not(st.destroyed),
    st.pending != 0,
    machine == "a" or machine == "b",
    val tmark = if (machine == "a") st.gen_a else st.gen_b
    all {
      tmark != 0,
      gen >= tmark,
      not(mark_ok(tmark != 0, tmark, gen, true, true, false)),
      val s = st
      st' = {
        next_serial: s.next_serial, pending: 0, published: s.published,
        destroyed: s.destroyed, gen_a: s.gen_a, gen_b: s.gen_b, res: "FinishFail",
        op_serial: s.pending, op_machine: machine, op_gen: gen,
        status_a: s.status_a, status_b: s.status_b, disp: s.disp,
        pending_disp: s.pending_disp, rate_rev: s.rate_rev,
        pending_rate: s.pending_rate, op_status: "Fresh", op_kind: 1 },
    },
  }

  action doDestroy: bool = all {
    not(st.destroyed),
    val s = st
    st' = {
      next_serial: s.next_serial, pending: 0, published: 0, destroyed: true,
      gen_a: s.gen_a, gen_b: s.gen_b, res: "Destroy",
      op_serial: s.op_serial, op_machine: s.op_machine, op_gen: s.op_gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: s.op_status, op_kind: s.op_kind },
  }

  // Post-destroy calls: begin (0), finish (1), cancel (2), view (3).
  // All must return InvalidState on the real destroyed owner.
  action doAfterDestroy(kind: int): bool = all {
    st.destroyed,
    kind >= 0 and kind <= 3,
    val s = st
    st' = {
      next_serial: s.next_serial, pending: 0, published: 0, destroyed: true,
      gen_a: s.gen_a, gen_b: s.gen_b, res: "AfterDestroy",
      op_serial: 1, op_machine: s.op_machine, op_gen: s.op_gen,
      status_a: s.status_a, status_b: s.status_b, disp: s.disp,
      pending_disp: s.pending_disp, rate_rev: s.rate_rev,
      pending_rate: s.pending_rate, op_status: s.op_status, op_kind: kind },
  }


  action step = any {
    doBegin,
    doBeginRate(1),
    doBeginRate(2),
    doFinishMatch,
    doFinishFail,
    doFinishStale(1),
    doFinishStale(2),
    doFinishStale(3),
    doCancelMatch,
    doCancelStale(1),
    doCancelStale(2),
    doCancelStale(3),
    doSetDisp("Current"),
    doSetDisp("Historical"),
    doSupplyPublish("a", 1, "Fresh"),
    doSupplyNoData("a", 1, "Fresh"),
    doSupplyReject("a", 1, "Fresh"),
    doSupplyRejectCutoff("a", 1),
    doSupplyRejectCutoff("a", 2),
    doSupplyRejectCutoff("b", 1),
    doSupplyRejectCutoff("b", 2),
    doSupplyPublish("a", 2, "Fresh"),
    doSupplyNoData("a", 2, "Fresh"),
    doSupplyReject("a", 2, "Fresh"),
    doSupplyPublish("a", 0, "Fresh"),
    doSupplyNoData("a", 0, "Fresh"),
    doSupplyReject("a", 0, "Fresh"),
    doSupplyPublish("a", 1, "Stale"),
    doSupplyNoData("a", 1, "Stale"),
    doSupplyReject("a", 1, "Stale"),
    doSupplyPublish("a", 2, "Stale"),
    doSupplyNoData("a", 2, "Stale"),
    doSupplyReject("a", 2, "Stale"),
    doSupplyPublish("a", 1, "Missing"),
    doSupplyNoData("a", 1, "Missing"),
    doSupplyReject("a", 1, "Missing"),
    doSupplyPublish("b", 1, "Fresh"),
    doSupplyNoData("b", 1, "Fresh"),
    doSupplyReject("b", 1, "Fresh"),
    doSupplyPublish("b", 2, "Fresh"),
    doSupplyNoData("b", 2, "Fresh"),
    doSupplyReject("b", 2, "Fresh"),
    doSupplyPublish("b", 0, "Fresh"),
    doSupplyNoData("b", 0, "Fresh"),
    doSupplyReject("b", 0, "Fresh"),
    doSupplyPublish("b", 1, "Stale"),
    doSupplyNoData("b", 1, "Stale"),
    doSupplyReject("b", 1, "Stale"),
    doSupplyPublish("b", 2, "Stale"),
    doSupplyNoData("b", 2, "Stale"),
    doSupplyReject("b", 2, "Stale"),
    doSupplyPublish("b", 1, "Missing"),
    doSupplyNoData("b", 1, "Missing"),
    doSupplyReject("b", 1, "Missing"),
    doDestroy,
    doAfterDestroy(0),
    doAfterDestroy(1),
    doAfterDestroy(2),
    doAfterDestroy(3),
  }

  val safe =
    st.next_serial >= 0 and st.next_serial <= MAX_SERIAL and
    st.published >= 0 and st.published <= st.next_serial and
    (st.pending == 0 or (st.pending == st.next_serial and st.pending > st.published)) and
    st.gen_a >= 0 and st.gen_a <= MAX_GEN and
    st.gen_b >= 0 and st.gen_b <= MAX_GEN and
    st.rate_rev >= 1 and st.rate_rev <= 2 and
    st.pending_rate >= 1 and st.pending_rate <= 2 and
    (st.disp == "Current" or st.disp == "Historical") and
    (st.pending_disp == "Current" or st.pending_disp == "Historical") and
    (st.status_a == "None" or st.status_a == "Fresh" or st.status_a == "Stale" or st.status_a == "Missing") and
    (st.status_b == "None" or st.status_b == "Fresh" or st.status_b == "Stale" or st.status_b == "Missing") and
    (not(st.destroyed) or (st.pending == 0 and st.published == 0))

  pure def pure_checks: bool =
    may_publish(true, 2, 2) and not(may_publish(true, 2, 1)) and
    not(may_publish(false, 2, 2)) and not(may_publish(true, 0, 0)) and
    mark_ok(false, 0, 1, true, false, true) and
    not(mark_ok(true, 2, 1, true, false, true)) and
    mark_ok(true, 2, 2, true, false, true) and
    not(mark_ok(true, 2, 2, true, false, false)) and
    mark_ok(true, 1, 2, true, false, true) and
    not(mark_ok(true, 1, 2, true, true, true)) and
    mark_ok(true, 1, 2, false, true, true)

  run publish_run =
    init.then(doBegin).then(doFinishMatch)
      .expect(st.res == "Published" and st.published == 1 and st.pending == 0 and pure_checks)

  run stale_run =
    init.then(doBegin).then(doFinishStale(2))
      .expect(st.res == "Stale" and st.pending == 1 and st.published == 0)

  run supersede_run =
    init.then(doBegin).then(doBegin).then(doFinishStale(1)).then(doFinishMatch)
      .expect(st.published == 2 and st.pending == 0)

  run cancel_run =
    init.then(doBegin).then(doCancelMatch).then(doFinishStale(1))
      .expect(st.res == "Stale" and st.published == 0 and st.pending == 0)

  run fail_preserves_run =
    init.then(doBegin).then(doFinishMatch).then(doBegin).then(doFinishFail)
      .expect(st.res == "FinishFail" and st.published == 1 and st.pending == 0)

  run mark_run =
    init.then(doBegin).then(doSupplyPublish("a", 1, "Fresh"))
      .then(doBegin).then(doSupplyPublish("a", 2, "Fresh"))
      .then(doBegin).then(doSupplyReject("a", 1, "Fresh"))
      .expect(st.gen_a == 2 and st.res == "FinishFail" and st.published == 2)

  run cutoff_regress_run =
    init.then(doBegin).then(doSupplyPublish("a", 1, "Fresh"))
      .then(doBegin).then(doSupplyRejectCutoff("a", 2))
      .expect(st.res == "FinishFail" and st.gen_a == 1 and st.published == 1 and st.op_kind == 1)

  run cutoff_equal_gen_run =
    init.then(doBegin).then(doSupplyPublish("a", 1, "Fresh"))
      .then(doBegin).then(doSupplyRejectCutoff("a", 1))
      .expect(st.res == "FinishFail" and st.gen_a == 1 and st.published == 1 and st.op_kind == 1)

  run recovery_run =
    init.then(doBegin).then(doSupplyPublish("a", 1, "Stale"))
      .then(doBegin).then(doSupplyPublish("a", 2, "Fresh"))
      .expect(st.res == "Recovered" and st.status_a == "Fresh" and st.gen_a == 2)

  run nodata_run =
    init.then(doBegin).then(doSupplyPublish("a", 1, "Missing"))
      .then(doBegin).then(doSupplyNoData("b", 1, "Missing"))
      .expect(st.res == "NoData" and st.published == 1 and st.status_a == "Missing")

  run rate_run =
    init.then(doBeginRate(2)).then(doFinishMatch)
      .then(doBeginRate(1)).then(doFinishFail)
      .expect(st.rate_rev == 2 and st.published == 1 and st.pending == 0)

  run setdisp_run =
    init.then(doSetDisp("Historical")).then(doBegin).then(doSupplyPublish("a", 1, "Stale"))
      .expect(st.disp == "Historical" and st.pending_disp == "Historical" and st.status_a == "Stale" and st.published == 1)

  run destroy_run =
    init.then(doBegin).then(doDestroy)
      .expect(st.destroyed and st.pending == 0 and st.published == 0)

  run post_destroy_run =
    init.then(doBegin).then(doDestroy).then(doAfterDestroy(1))
      .expect(st.destroyed and st.res == "AfterDestroy" and st.published == 0)

  run exhaustion_run =
    init.then(doBegin).then(doBegin).then(doBegin).then(doFinishMatch)
      .expect(st.published == 3 and st.next_serial == 3)
}
