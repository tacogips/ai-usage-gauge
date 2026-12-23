// Finite abstraction of the tray host publication and routing lifecycle.
// Independent of the Odin code; replayed against odin/tray_host/portable by
// replay/main.odin.//
// Replay contract: only the action inputs are applied to production code. The
// input of each action is `op` plus `arg` (update: changes, event: mutating)
// and `evRev` (event: the offered native revision). Every other variable is an
// expectation that is compared, never used to drive the real transitions.
//
// Reduced: one slot, one native lifetime per attach (lifetime 1), instance
// fixed, quit not modeled (covered by portable tests and Lean routing). A
// mutating event is `open_dashboard`, the one published mutating row; every
// grant advances D (the dashboard activation always stages a new generation).
module host {
  pure val MAX_REV = 3
  pure val MAX_GEN = 3

  var gen: int            // desired model generation D
  var closed: bool        // quit accepted (never set; see header)
  var attached: bool
  var brev: int           // installed revision B (0 when detached)
  var bgen: int           // generation bound by B
  var delivered: int      // events accepted so far
  var op: str
  var arg: bool           // update: changes; event: mutating; else false
  var granted: bool       // last event was accepted
  var evRev: int          // revision of the last event offered
  var evGen: int          // generation bound by B when that event arrived
  var turns: int

  action init: bool = all {
    turns' = 0,
    gen' = 0, closed' = false, attached' = false, brev' = 0, bgen' = 0,
    delivered' = 0, op' = "init", arg' = false, granted' = false, evRev' = 0, evGen' = 0,
  }

  // A changing update moves D; an equal projection does not.
  action update(changes: bool): bool = all {
    not(closed), gen < MAX_GEN, turns' = turns + 1,
    gen' = if (changes) gen + 1 else gen,
    closed' = closed, attached' = attached, brev' = brev, bgen' = bgen,
    delivered' = delivered, op' = "update", arg' = changes, granted' = false,
    evRev' = evRev, evGen' = evGen,
  }

  action attachOk: bool = all {
    not(attached), not(closed), brev < MAX_REV, turns' = turns + 1,
    attached' = true, brev' = brev + 1, bgen' = gen,
    gen' = gen, closed' = closed, delivered' = delivered,
    op' = "attach", arg' = false, granted' = false, evRev' = evRev, evGen' = evGen,
  }

  // A failed publication leaves B and everything else untouched.
  action publishFail: bool = all {
    attached, bgen != gen, turns' = turns + 1,
    gen' = gen, closed' = closed, attached' = attached, brev' = brev, bgen' = bgen,
    delivered' = delivered, op' = "publish_fail", arg' = false, granted' = false,
    evRev' = evRev, evGen' = evGen,
  }

  action resyncOk: bool = all {
    attached, bgen != gen, brev < MAX_REV, turns' = turns + 1,
    brev' = brev + 1, bgen' = gen,
    gen' = gen, closed' = closed, attached' = attached, delivered' = delivered,
    op' = "resync", arg' = false, granted' = false, evRev' = evRev, evGen' = evGen,
  }

  action detach: bool = all {
    attached, turns' = turns + 1,
    attached' = false, brev' = 0, bgen' = 0,
    gen' = gen, closed' = closed, delivered' = delivered,
    op' = "detach", arg' = false, granted' = false, evRev' = evRev, evGen' = evGen,
  }

  // An event carries only (revision). Authority needs the exact installed
  // revision, a synchronized generation and an open model.
  action event(rev: int, mutating: bool): bool = {
    val ok = attached and rev == brev and rev != 0 and bgen == gen and not(closed)
    all {
      attached, turns' = turns + 1,
      granted' = ok,
      delivered' = if (ok) delivered + 1 else delivered,
      gen' = if (ok and mutating) gen + 1 else gen,
      closed' = closed, attached' = attached, brev' = brev, bgen' = bgen,
      op' = "event", arg' = mutating, evRev' = rev, evGen' = bgen,
    }
  }

  action advance = any {
    update(true), update(false), attachOk, publishFail, resyncOk, detach,
    nondet r = 0.to(MAX_REV + 1).oneOf()
    nondet m = Set(true, false).oneOf()
    event(r, m),
  }

  action step = advance

  // TLC explores the reachable graph; bound it by turns without clipping any
  // model counter.
  action tlcStep = any {
    all { turns < 5, step },
    all {
      turns' = turns, gen' = gen, closed' = closed, attached' = attached,
      brev' = brev, bgen' = bgen, delivered' = delivered, op' = op, arg' = arg,
      granted' = granted, evRev' = evRev, evGen' = evGen,
    },
  }

  // A delivery happened only through the exact installed revision of a
  // synchronized, open publication; a revision never exceeds the bound.
  val safe = all {
    brev >= 0 and brev <= MAX_REV,
    attached implies brev >= 1,
    not(attached) implies brev == 0,
    granted implies (attached and evRev == brev and evRev > 0 and evGen == bgen and not(closed) and (gen == bgen or gen == bgen + 1)),
    delivered >= 0,
  }

  // Witnesses: each is violated by some reachable state, proving the
  // behaviour is reachable (the check runs them expecting a violation).
  val noGranted = not(granted)
  val noMutGrant = not(granted and arg)
  val noStaleEvent = not(op == "event" and not(granted) and attached and evRev != brev)
  val noStaleGenEvent = not(op == "event" and not(granted) and attached and evRev == brev and bgen != gen)
  val noResync = op != "resync"
  val noPublishFail = op != "publish_fail"
  val noReattach = not(op == "attach" and delivered > 0)
  val noBehind = not(attached and bgen != gen)

  run attachRun = init.then(attachOk).then(event(1, false)).expect(granted and delivered == 1)
  run staleRevRun = init.then(attachOk).then(event(2, false)).expect(not(granted))
  run zeroRevRun = init.then(attachOk).then(event(0, false)).expect(not(granted))
  run mutRun = init.then(attachOk).then(event(1, true)).then(event(1, false))
    .expect(not(granted) and delivered == 1 and gen == 1 and bgen == 0)
  run resyncRun = init.then(attachOk).then(event(1, true)).then(resyncOk)
    .then(event(1, false)).then(event(2, false)).expect(granted and delivered == 2)
  run failRun = init.then(attachOk).then(update(true)).then(publishFail)
    .then(event(1, false)).then(resyncOk).then(event(2, false)).expect(granted and brev == 2)
  run reattachRun = init.then(attachOk).then(update(true)).then(detach).then(attachOk)
    .then(event(1, false)).expect(granted and bgen == 1)
  run noChangeRun = init.then(update(false)).then(attachOk).then(event(1, false))
    .expect(granted and gen == 0)
  run lateUpdateRun = init.then(attachOk).then(update(true)).then(event(1, false))
    .expect(not(granted) and bgen == 0 and gen == 1)
}
