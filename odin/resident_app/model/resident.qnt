// Resident policy model. Enum tags are case-sensitive strings matching the Odin names.
// The transition function is a port of policy.step; the `safe` invariants are stated
// independently over pre/post facts. The replay in ../replay re-executes production step
// on every decoded input and compares the model's post-state and effects.
//
// Integer domains: ids and revisions are plain ints. NONE is the absent id (0 normally, -1
// in the near-limit instance where offsets 0..2 stand for B+0..B+2, B = max(u64) - 2).
// MAXV is the exhaustion value (offset 2 in near mode, unreachable in normal mode).
module resident {
  const NONE: int
  const MAXV: int
  const CAP: int

  type State = {
    phase: str, serial: int, outstanding: int, accepted: int, applied: int, ended: int,
    released: int, pendingOpen: bool, quitting: bool, initialized: bool, attached: bool,
    invalidateClaimed: bool, clean: bool, modelToggle: bool, modelPrefsDirty: bool,
    trayModelClosed: bool, hostBehind: bool, resyncUsed: bool, quitSource: str,
    first: str, terminal: str, request: str, candidate: int, prepared: bool,
    closeDue: bool, pollDue: bool, routeDue: bool, releaseClaimed: bool, returning: bool
  }

  type Input = {
    op: str, attempt: int, revision: int, command: str,
    ikind: str, iflag: bool, imask: int, host: str, fault: str,
    consumed: bool, committed: bool, behind: bool, toggle: bool, quit: bool,
    changed: bool, ok: bool, detached: bool
  }

  type Effects = {
    poll: bool, notify: bool, update: bool, correct: bool, resync: bool, prepare: bool,
    rollback: bool, apply: bool, display: bool, retire: bool, release: bool,
    invalidate: bool, respond: bool, rejected: bool, coalesced: bool, canceled: bool,
    toggle: bool, ikind: str, iflag: bool, imask: int, reply: str, serial: int,
    revision: int, fault: str
  }

  type SE = { s: State, e: Effects }

  pure val S0: State = {
    phase: "Idle", serial: 0, outstanding: NONE, accepted: 0, applied: NONE, ended: 0,
    released: 0, pendingOpen: false, quitting: false, initialized: false, attached: false,
    invalidateClaimed: false, clean: false, modelToggle: false, modelPrefsDirty: false,
    trayModelClosed: false, hostBehind: false, resyncUsed: false, quitSource: "None",
    first: "None", terminal: "None", request: "Wait", candidate: NONE, prepared: false,
    closeDue: false, pollDue: false, routeDue: false, releaseClaimed: false, returning: false
  }

  pure val E0: Effects = {
    poll: false, notify: false, update: false, correct: false, resync: false, prepare: false,
    rollback: false, apply: false, display: false, retire: false, release: false,
    invalidate: false, respond: false, rejected: false, coalesced: false, canceled: false,
    toggle: false, ikind: "None", iflag: false, imask: 0, reply: "Wait", serial: NONE,
    revision: NONE, fault: "None"
  }

  pure val I0: Input = {
    op: "Idle", attempt: NONE, revision: NONE, command: "Wait", ikind: "None", iflag: false,
    imask: 0, host: "Ok", fault: "None", consumed: false, committed: false, behind: false,
    toggle: false, quit: false, changed: false, ok: false, detached: false
  }

  // ---- helpers -------------------------------------------------------------

  pure def isOrdinary(p: str): bool =
    p == "Idle" or p == "Issued" or p == "Live" or p == "Closing" or p == "Draining"

  pure def isFatal(f: str): bool =
    f == "Input" or f == "Exhausted" or f == "Protocol" or f == "Terminal" or f == "Cleanup"

  pure def nonzero(f: str, d: str): str = if (f == "None") d else f
  pure def firstOf(old: str, f: str): str = if (old == "None") f else old

  pure def record(n: State, f: str): State =
    if (n.first == "None") { ...n, first: f } else n

  pure def quitS(n: State, src: str): State =
    { ...n, quitting: true,
      quitSource: if (n.quitSource == "None") src else n.quitSource,
      pendingOpen: false, request: "Quit", candidate: NONE }

  pure def fatalS(p: SE, f: str): SE = {
    val n1 = record(p.s, f)
    val n2 = { ...n1, terminal: firstOf(n1.terminal, f) }
    { s: quitS(n2, "Fatal"), e: { ...p.e, fault: f } }
  }

  pure def hostFatal(p: SE, h: str): SE =
    if (h == "Lost") fatalS({ s: { ...p.s, attached: false }, e: p.e }, "Protocol")
    else if (h == "Fatal") fatalS(p, "Terminal")
    else p

  pure def wantResync(p: SE): SE =
    if (p.s.quitting) p
    else if (p.s.resyncUsed) fatalS(p, "Protocol")
    else { s: p.s, e: { ...p.e, resync: true } }

  pure def closeout(p: SE): SE =
    if (not(p.s.initialized)) { s: { ...p.s, phase: "Done" }, e: p.e }
    else if (not(p.s.invalidateClaimed))
      { s: { ...p.s, invalidateClaimed: true }, e: { ...p.e, invalidate: true } }
    else p

  pure def rank(a: str): int =
    if (a == "Wait") 0 else if (a == "Open") 1 else if (a == "Close") 2 else 3

  pure def merge(a: str, b: str): str = if (rank(b) <= rank(a)) a else b

  pure def desired(s: State): bool =
    if (s.quitting or s.trayModelClosed) false
    else if (s.phase == "Idle")
      (s.request == "Open" or s.pendingOpen) and s.request != "Close"
    else if (s.phase == "Closing" or s.phase == "Draining" or s.phase == "Retired") false
    else if (s.phase == "Preparing" or s.phase == "Issued" or s.phase == "Live")
      s.request != "Close"
    else false

  pure def route(n: State, kind: str): State =
    if (kind == "OpenDashboard") { ...n, request: merge(n.request, "Open"), modelToggle: true }
    else if (kind == "CloseDashboard") { ...n, request: merge(n.request, "Close"), modelToggle: false }
    else if (kind == "ClearRefreshOverride" or kind == "SetShowCost" or kind == "SetBudgetDisplay"
             or kind == "SetPieMask" or kind == "SetRatioMask") { ...n, modelPrefsDirty: true }
    else if (kind == "Quit") quitS({ ...n, trayModelClosed: true }, "Tray")
    else n

  pure def beginTurn(n: State): State =
    { ...n, request: "Wait", closeDue: n.closeDue and n.phase == "Closing",
      resyncUsed: false, pollDue: true, routeDue: false }

  pure def reconcile(n: State, e: Effects): SE = {
    val want = desired(n)
    if (n.quitting) { s: n, e: e }
    else if ((n.modelToggle != want or n.modelPrefsDirty) and not(n.trayModelClosed))
      { s: n, e: { ...e, correct: true, toggle: want } }
    else if (n.hostBehind) wantResync({ s: n, e: e })
    else { s: n, e: e }
  }

  pure def protoS(s: State): SE = fatalS({ s: s, e: E0 }, "Protocol")

  pure def decideS(p: SE): SE = {
    val n = p.s
    val e = p.e
    if (n.quitting) p
    else if (n.phase == "Preparing" or n.phase == "Returned" or n.phase == "Done") p
    else if (n.phase == "Idle") {
      val canc = n.request == "Close" and n.pendingOpen
      val n1 = if (n.request == "Close") { ...n, pendingOpen: false } else n
      val e1 = if (canc) { ...e, canceled: true } else e
      if ((n1.request == "Open" or n1.pendingOpen) and n1.request != "Close") {
        if (n1.serial == MAXV) fatalS({ s: n1, e: e1 }, "Exhausted")
        else { s: { ...n1, phase: "Preparing", pendingOpen: false, prepared: false },
               e: { ...e1, prepare: true, revision: n1.accepted } }
      } else reconcile(n1, e1)
    } else if (n.phase == "Issued" or n.phase == "Live") {
      if (n.request == "Open") reconcile(n, { ...e, coalesced: true })
      else if (n.request == "Close") reconcile({ ...n, phase: "Closing", closeDue: true }, e)
      else if (n.phase == "Live" and n.applied < n.accepted)
        { s: n, e: { ...e, apply: true, revision: n.accepted } }
      else reconcile(n, e)
    } else {
      // Closing, Draining, Retired
      if (n.request == "Open")
        reconcile({ ...n, pendingOpen: true }, if (n.pendingOpen) { ...e, coalesced: true } else e)
      else if (n.request == "Close")
        reconcile({ ...n, pendingOpen: false }, if (n.pendingOpen) { ...e, canceled: true } else e)
      else reconcile(n, e)
    }
  }

  pure def replyS(p: SE): SE = {
    val n = p.s
    val e = { ...p.e, respond: true }
    if (n.quitting) {
      if (n.phase == "Preparing")
        { s: { ...n, phase: "Idle", prepared: false }, e: { ...e, rollback: true, reply: "Quit" } }
      else { s: n, e: { ...e, reply: "Quit" } }
    } else if (n.phase == "Preparing") {
      if (not(n.prepared)) { s: n, e: { ...e, reply: "Wait" } }
      else if (n.hostBehind) {
        val q = fatalS({ s: { ...n, phase: "Idle", prepared: false }, e: { ...e, rollback: true } }, "Protocol")
        { s: q.s, e: { ...q.e, reply: "Quit" } }
      } else
        { s: { ...n, serial: n.serial + 1, outstanding: n.serial + 1, applied: n.accepted,
               prepared: false, phase: "Issued", request: "Wait" },
          e: { ...e, serial: n.serial + 1, revision: n.accepted, reply: "Open" } }
    } else if (n.phase == "Closing" and n.closeDue)
      { s: { ...n, closeDue: false }, e: { ...e, reply: "Close" } }
    else { s: n, e: e }
  }

  // ---- the transition ------------------------------------------------------

  pure def stepQ(s: State, i: Input): SE = {
    val none: SE = { s: s, e: E0 }
    val stale = i.attempt != s.serial or s.outstanding != s.serial
    if (s.phase == "Done") none
    else if (i.op == "Init") {
      if (s.initialized or s.phase != "Idle") none
      else if (i.ok) { s: { ...s, initialized: true }, e: E0 }
      else fatalS(none, nonzero(i.fault, "Terminal"))
    } else if (i.op == "Attach") {
      if (not(s.initialized) or s.attached or s.phase != "Idle") none
      else if (i.ok) { s: { ...s, attached: true }, e: E0 }
      else fatalS(none, nonzero(i.fault, "Terminal"))
    } else if (i.op == "Idle") {
      if (i.attempt != s.serial) protoS(s)
      else if (s.phase == "Idle") {
        if (s.outstanding != NONE or s.releaseClaimed) protoS(s)
        else { s: beginTurn(s), e: E0 }
      } else if (s.phase == "Retired") {
        if (s.releaseClaimed) none
        else { s: { ...s, releaseClaimed: true }, e: { ...E0, release: true, serial: s.serial } }
      } else protoS(s)
    } else if (i.op == "Live") {
      if (stale) protoS(s)
      else if (s.phase == "Issued") { s: beginTurn({ ...s, phase: "Live" }), e: E0 }
      else if (s.phase == "Live" or s.phase == "Closing") { s: beginTurn(s), e: E0 }
      else protoS(s)
    } else if (i.op == "Draining") {
      if (stale) protoS(s)
      else if (s.phase == "Issued" or s.phase == "Live" or s.phase == "Closing" or s.phase == "Draining")
        { s: beginTurn({ ...s, phase: "Draining" }), e: E0 }
      else protoS(s)
    } else if (i.op == "Ended") {
      if (stale) protoS(s)
      else if (s.phase == "Issued" or s.phase == "Live" or s.phase == "Closing" or s.phase == "Draining") {
        val n = { ...s, phase: "Retired", ended: s.serial, outstanding: NONE, resyncUsed: false,
                  pollDue: false, routeDue: false, closeDue: false, request: "Wait" }
        val p0: SE = { s: n, e: { ...E0, retire: true, serial: s.serial } }
        val p1: SE =
          if (i.fault != "None") {
            val q: SE = { s: record(p0.s, i.fault), e: { ...p0.e, fault: i.fault } }
            if (isFatal(i.fault)) fatalS(q, i.fault) else q
          } else p0
        reconcile(p1.s, p1.e)
      } else protoS(s)
    } else if (i.op == "Pump") {
      if (not(isOrdinary(s.phase)) or not(s.pollDue)) none
      else {
        val n = { ...s, pollDue: false }
        if (not(i.ok)) fatalS({ s: n, e: E0 }, nonzero(i.fault, "Terminal"))
        else if (s.attached and not(s.hostBehind) and not(s.quitting))
          { s: { ...n, routeDue: true }, e: { ...E0, poll: true } }
        else { s: n, e: E0 }
      }
    } else if (i.op == "Hook") {
      if (stale) none
      else if (s.phase == "Issued" or s.phase == "Live" or s.phase == "Closing" or s.phase == "Draining") {
        val failed = i.fault != "None"
        val n1 = if (failed) record(s, i.fault) else s
        val e1 = if (failed) { ...E0, fault: i.fault } else E0
        val n2 = if (failed and s.phase == "Live") { ...n1, phase: "Closing", closeDue: true } else n1
        val n3 =
          if (i.quit)
            { ...n2, quitting: true,
              quitSource: if (n2.quitSource == "None") "Hook" else n2.quitSource,
              pendingOpen: false, request: "Quit" }
          else n2
        val e2 = if (i.changed and s.phase == "Live" and not(failed) and not(n3.quitting))
                   { ...e1, display: true } else e1
        { s: n3, e: e2 }
      } else none
    } else if (i.op == "Poll") {
      if (not(s.routeDue)) none
      else {
        val n = { ...s, routeDue: false }
        val p: SE =
          if (i.host == "Ok" or i.host == "Drop") { s: { ...n, hostBehind: i.behind }, e: E0 }
          else if (i.host == "ReplaceFailed")
            { s: record({ ...n, hostBehind: true }, "Publish"), e: { ...E0, fault: "Publish" } }
          else if (i.host == "Lost") fatalS({ s: { ...n, attached: false }, e: E0 }, "Protocol")
          else if (i.host == "InvalidInput") fatalS({ s: n, e: E0 }, "Input")
          else fatalS({ s: n, e: E0 }, "Terminal")
        if ((i.host == "Ok" or i.host == "ReplaceFailed") and i.consumed and i.committed
            and i.ikind != "None")
          { s: route(p.s, i.ikind),
            e: { ...p.e, notify: true, ikind: i.ikind, iflag: i.iflag, imask: i.imask } }
        else p
      }
    } else if (i.op == "Source") {
      if (s.quitting or not(isOrdinary(s.phase))) { s: s, e: { ...E0, canceled: s.quitting } }
      else if (i.command == "Wait") none
      else if (i.command == "Quit") { s: quitS(s, "Source"), e: E0 }
      else if (i.attempt != s.serial) { s: s, e: { ...E0, rejected: true } }
      else { s: { ...s, request: merge(s.request, i.command) }, e: E0 }
    } else if (i.op == "Offer") {
      if (s.quitting) { s: s, e: { ...E0, canceled: true } }
      else if (not(i.ok) or i.revision == NONE or i.revision <= s.accepted)
        { s: s, e: { ...E0, rejected: true } }
      else { s: { ...s, candidate: i.revision },
             e: { ...E0, update: true, revision: i.revision, toggle: desired(s) } }
    } else if (i.op == "Update") {
      if (s.candidate == NONE) none
      else {
        val n = { ...s, candidate: NONE }
        val p: SE =
          if (i.committed) {
            val n2 = { ...n, accepted: s.candidate, modelToggle: i.toggle, modelPrefsDirty: false,
                       hostBehind: i.behind or i.host == "ReplaceFailed" }
            if (i.host == "ReplaceFailed") { s: record(n2, "Publish"), e: { ...E0, fault: "Publish" } }
            else { s: n2, e: E0 }
          } else if (i.host == "InvalidInput")
            { s: record(n, "Input"), e: { ...E0, rejected: true, fault: "Input" } }
          else { s: n, e: { ...E0, rejected: true } }
        hostFatal(p, i.host)
      }
    } else if (i.op == "Decide") decideS({ s: s, e: E0 })
    else if (i.op == "Prepared") {
      if (s.phase != "Preparing") none
      else if (i.ok and not(s.quitting) and s.request != "Close") {
        reconcile({ ...s, prepared: true }, E0)
      } else {
        val n = { ...s, prepared: false, phase: "Idle", request: "Wait", pendingOpen: false }
        val p: SE =
          if (not(i.ok)) { s: record(n, "Attempt"), e: { ...E0, rollback: true, fault: "Attempt" } }
          else { s: n, e: { ...E0, rollback: true, canceled: true } }
        reconcile(p.s, p.e)
      }
    } else if (i.op == "Correct") {
      val p: SE =
        if (i.committed) {
          val n = { ...s, modelToggle: i.toggle, modelPrefsDirty: false,
                    hostBehind: i.behind or i.host == "ReplaceFailed" }
          if (i.host == "ReplaceFailed") { s: record(n, "Publish"), e: { ...E0, fault: "Publish" } }
          else { s: n, e: E0 }
        } else fatalS(none, "Input")
      val q = hostFatal(p, i.host)
      if (q.s.hostBehind and not(q.s.quitting) and q.s.phase != "Done") wantResync(q) else q
    } else if (i.op == "Resync") {
      val n = { ...s, resyncUsed: true }
      if (not(i.ok)) fatalS({ s: n, e: E0 }, "Terminal")
      else if (i.behind) fatalS({ s: { ...n, hostBehind: true }, e: E0 }, "Protocol")
      else { s: { ...n, hostBehind: false }, e: E0 }
    } else if (i.op == "Applied") {
      if (s.phase != "Live" or s.quitting) none
      else if (i.ok) {
        if (s.applied < s.accepted) reconcile({ ...s, applied: s.accepted }, { ...E0, display: i.changed })
        else reconcile(s, E0)
      } else
        reconcile(record({ ...s, phase: "Closing", closeDue: true }, "Attempt"), { ...E0, fault: "Attempt" })
    } else if (i.op == "Reply") replyS({ s: s, e: E0 })
    else if (i.op == "Released") {
      if (s.phase != "Retired" or not(s.releaseClaimed) or i.attempt != s.serial) none
      else {
        val n = { ...s, released: s.serial, releaseClaimed: false, applied: NONE,
                  prepared: false, phase: "Idle" }
        if (s.returning) closeout({ s: { ...n, phase: "Returned" }, e: E0 })
        else { s: n, e: E0 }
      }
    } else if (i.op == "Fail") {
      val p: SE = { s: record(s, i.fault), e: { ...E0, fault: i.fault } }
      if (isFatal(i.fault)) fatalS(p, i.fault) else p
    } else if (i.op == "Return") {
      val n = { ...s, returning: true, pollDue: false, routeDue: false }
      val p0: SE =
        if (i.fault != "None") {
          val n1 = record(n, i.fault)
          { s: { ...n1, terminal: if (isFatal(i.fault)) firstOf(n1.terminal, i.fault) else n1.terminal },
            e: { ...E0, fault: i.fault } }
        } else { s: n, e: E0 }
      val p: SE =
        if (not(i.ok) and i.fault == "None") {
          val n1 = record(p0.s, "Terminal")
          { s: { ...n1, terminal: firstOf(n1.terminal, "Terminal") }, e: p0.e }
        } else p0
      if (s.outstanding != NONE) {
        val n1 = record(p.s, "Protocol")
        closeout({ s: { ...n1, terminal: firstOf(n1.terminal, "Protocol"), phase: "Returned" },
                   e: { ...p.e, fault: "Protocol" } })
      } else if (s.phase == "Retired") {
        if (s.releaseClaimed) p
        else { s: { ...p.s, releaseClaimed: true }, e: { ...p.e, release: true, serial: s.serial } }
      } else {
        val e1 = if (s.phase == "Preparing") { ...p.e, rollback: true } else p.e
        val n1 = if (s.phase == "Preparing") { ...p.s, prepared: false } else p.s
        closeout({ s: { ...n1, phase: "Returned" }, e: e1 })
      }
    } else if (i.op == "Invalidated") {
      if (s.phase != "Returned" or not(s.invalidateClaimed)) none
      else {
        val good = i.ok and (i.detached or not(s.attached))
        val n = { ...s, attached: false, clean: good, phase: "Done" }
        if (good) { s: n, e: E0 }
        else { s: record({ ...n, terminal: firstOf(n.terminal, "Cleanup") }, "Cleanup"),
               e: { ...E0, fault: "Cleanup" } }
      }
    } else none
  }

  // ---- state machine -------------------------------------------------------

  var st: State
  var pre: State
  var inp: Input
  var eff: Effects
  var op: str

  action init = all {
    st' = S0, pre' = S0, inp' = I0, eff' = E0, op' = "init",
  }

  // Test-only lift: a reviewed reachable cut after startup and full release.
  pure val NEAR_CUT: State =
    { ...S0, initialized: true, attached: true, serial: 0, ended: 0, released: 0, accepted: 0 }

  action nearInit = all {
    st' = NEAR_CUT, pre' = NEAR_CUT, inp' = I0, eff' = E0, op' = "init",
  }

  action apply(i: Input): bool = {
    val r = stepQ(st, i)
    all {
      pre' = st, st' = r.s, inp' = i, eff' = r.e, op' = i.op,
    }
  }

  val OPS: Set[str] = Set(
    "Init", "Attach", "Idle", "Live", "Draining", "Ended", "Pump", "Hook", "Poll", "Source",
    "Offer", "Update", "Decide", "Prepared", "Correct", "Resync", "Applied", "Reply",
    "Released", "Fail", "Return", "Invalidated")
  val KINDS: Set[str] = Set(
    "None", "OpenDashboard", "CloseDashboard", "Refresh", "OpenSettings", "ClearRefreshOverride",
    "SetLaunchAtLogin", "SetShowCost", "SetBudgetDisplay", "SetPieMask", "SetRatioMask", "Quit")

  // Free exploration: every op with stamps near the current counters.
  action step = {
    nondet o = OPS.oneOf()
    nondet a = Set(NONE, st.serial, st.serial + 1).filter(x => x <= CAP).oneOf()
    nondet r = Set(NONE, st.accepted, st.accepted + 1).filter(x => x <= CAP).oneOf()
    nondet c = Set("Wait", "Open", "Close", "Quit").oneOf()
    nondet k = KINDS.oneOf()
    nondet h = Set("Ok", "Drop", "InvalidInput", "ReplaceFailed", "Lost", "Fatal").oneOf()
    nondet f = Set("None", "Attempt", "Publish", "Terminal", "Cleanup", "Exhausted").oneOf()
    nondet b1 = Bool.oneOf()
    nondet b2 = Bool.oneOf()
    nondet b3 = Bool.oneOf()
    nondet b4 = Bool.oneOf()
    nondet b5 = Bool.oneOf()
    nondet b6 = Bool.oneOf()
    apply({ op: o, attempt: a, revision: r, command: c, ikind: k, iflag: b1, imask: if (b2) 1 else 0,
            host: h, fault: f, consumed: b3, committed: b4, behind: b5, toggle: b6, quit: b1 and b2,
            changed: b3 and b5, ok: b4 or b6, detached: b1 or b5 })
  }

  // TLC schedules one executor call at a time. Do not vary unused fields:
  // inp is retained for replay, so every irrelevant choice multiplies the state space.
  val tlcFaults = Set("None", "Attempt", "Publish", "Exhausted", "Terminal", "Cleanup")
  val tlcHosts = Set("Ok", "Drop", "ReplaceFailed")
  val tlcStamps = Set(NONE, 0, 1, 2)
  // Driver Idle boundaries carry the last serial; any other stamp is a protocol fault.
  val tlcIdle = Set({ ...I("Idle"), attempt: st.serial })
  val tlcReply = Set(I("Reply"))
  val tlcDecide = Set(I("Decide"))
  val tlcReturn = tuples(tlcFaults, Bool).map(((f, b)) => { ...I("Return"), fault: f, ok: b })
  val tlcSource =
    Set(I("Source"), { ...I("Source"), command: "Quit" })
      .union(tuples(Set("Open", "Close"), tlcStamps).map(((c, a)) =>
          { ...I("Source"), command: c, attempt: a }))
  val tlcOffer = tuples(tlcStamps, Bool).map(((r, b)) => { ...I("Offer"), revision: r, ok: b })
  val tlcPoll =
    tuples(tlcHosts, Bool, Bool, Bool, Set("None", "OpenDashboard", "Quit", "SetShowCost"), Bool, Set(0, 1))
      .map(((h, c, m, b, k, flag, mask)) => {
        val routed = c and m and h != "Drop"
        { ...I("Poll"), host: h, consumed: c, committed: m, behind: b,
          ikind: if (routed) k else "None", iflag: routed and flag,
          imask: if (routed) mask else 0 }
      })
  val tlcPump = tlcFaults.map(f => { ...I("Pump"), ok: f == "None", fault: f })
  val tlcHooks = tuples(tlcFaults, Bool, Bool).map(((f, q, c)) =>
    { ...I("Hook"), attempt: st.serial, fault: f, quit: q, changed: c })
  val tlcNext = tlcSource.union(tlcOffer).union(tlcDecide)
  val tlcBoundary =
    if (st.phase == "Idle" or st.phase == "Retired") tlcIdle
    else {
      val ends = tlcFaults.map(f => { ...I("Ended"), attempt: st.serial, fault: f })
      val drain = Set({ ...I("Draining"), attempt: st.serial })
      if (st.phase == "Draining") ends.union(drain)
      else ends.union(drain).union(Set({ ...I("Live"), attempt: st.serial }))
    }
  val tlcChoices =
    if (op == "init") tlcIdle
    else if (eff.invalidate)
      tuples(Bool, Bool).map(((b, d)) => { ...I("Invalidated"), ok: b, detached: d })
    else if (eff.release) Set({ ...I("Released"), attempt: eff.serial })
    else if (op == "Released") tlcIdle
    else if (op == "Reply")
      (if (eff.reply == "Quit" and st.outstanding == NONE) tlcReturn else tlcBoundary.union(tlcReturn))
    else if (op == "Idle" or op == "Live" or op == "Draining" or op == "Hook")
      (if (st.quitting) tlcDecide
       else if (op == "Live" or op == "Draining") tlcPump.union(tlcHooks)
       else tlcPump)
    else if (eff.poll) tlcPoll
    else if (op == "Pump" or op == "Poll") (if (st.quitting) tlcDecide else tlcNext)
    else if (op == "Source") tlcOffer.union(tlcDecide)
    else if (eff.apply) tuples(Bool, Bool).map(((b, c)) => { ...I("Applied"), ok: b, changed: c })
    else if (eff.update or eff.correct)
      tuples(tlcHosts, Bool, Bool).map(((h, m, b)) =>
        { ...I(if (eff.update) "Update" else "Correct"), host: h, committed: m, behind: b, toggle: eff.toggle })
    else if (op == "Offer" or op == "Update") tlcDecide
    else if (eff.prepare) Bool.map(b => { ...I("Prepared"), ok: b })
    else if (eff.resync) tuples(Bool, Bool).map(((b, h)) => { ...I("Resync"), ok: b, behind: h })
    else tlcReply

  action tlcStep = any {
    all { st.phase == "Done", st' = st, pre' = st, inp' = inp, eff' = E0, op' = op },
    all { st.phase != "Done", { nondet i = tlcChoices.oneOf() apply(i) } },
  }

  // ---- guided random walk ---------------------------------------------------
  // Same executor discipline as tlcChoices, but the "good" pool uses only successful
  // outcomes, matching stamps and no quit, so random traces reach opens, retirements and
  // releases. Faults, drops and quits come only from the occasional full-pool pick.
  val gStamp = Set(st.serial)
  val gRevs = Set(st.accepted + 1).filter(x => x <= CAP)
  val gCmds = tuples(Set("Open", "Close"), gStamp).map(((c, a)) =>
    { ...I("Source"), command: c, attempt: a })
  val gSource = Set(I("Source")).union(gCmds)
  val gOffer = gRevs.map(r => { ...I("Offer"), revision: r, ok: true })
  val gPoll =
    tuples(Set("None", "OpenDashboard", "CloseDashboard", "SetShowCost", "Refresh"), Bool, Set(0, 1))
      .map(((k, flag, mask)) =>
        { ...I("Poll"), consumed: true, committed: true, ikind: k, iflag: flag, imask: mask })
  val gPump = Set({ ...I("Pump"), ok: true })
  val gHooks = Bool.map(c => { ...I("Hook"), attempt: st.serial, changed: c })
  val gNext = gSource.union(gOffer).union(tlcDecide)
  val gBoundary =
    if (st.phase == "Idle" or st.phase == "Retired") tlcIdle
    else {
      val ends = Set({ ...I("Ended"), attempt: st.serial })
      val drain = Set({ ...I("Draining"), attempt: st.serial })
      if (st.phase == "Draining") ends.union(drain)
      else ends.union(drain).union(Set({ ...I("Live"), attempt: st.serial }))
    }
  val goodChoices =
    if (op == "init") tlcIdle
    else if (eff.invalidate) Set({ ...I("Invalidated"), ok: true, detached: true })
    else if (eff.release) Set({ ...I("Released"), attempt: eff.serial })
    else if (op == "Released") tlcIdle
    else if (op == "Reply") gBoundary
    else if (op == "Idle" or op == "Live" or op == "Draining" or op == "Hook")
      (if (op == "Live" or op == "Draining") gPump.union(gHooks) else gPump)
    else if (eff.poll) gPoll
    else if (op == "Pump" or op == "Poll") gNext
    else if (op == "Source") gOffer.union(tlcDecide)
    else if (eff.apply) Bool.map(c => { ...I("Applied"), ok: true, changed: c })
    else if (eff.update or eff.correct)
      Set({ ...I(if (eff.update) "Update" else "Correct"), committed: true, toggle: eff.toggle })
    else if (op == "Offer" or op == "Update") tlcDecide
    else if (eff.prepare) Set({ ...I("Prepared"), ok: true })
    else if (eff.resync) Set({ ...I("Resync"), ok: true })
    else tlcReply

  action guidedStep = any {
    all { st.phase == "Done", st' = st, pre' = st, inp' = inp, eff' = E0, op' = op },
    all {
      st.phase != "Done",
      {
        nondet roll = 0.to(19).oneOf()
        nondet i = (if (roll < 19 and not(st.quitting) and goodChoices.size() > 0) goodChoices else tlcChoices).oneOf()
        apply(i)
      },
    },
  }


  // ---- independent safety invariants over pre/post facts --------------------

  val counters: bool =
    st.released <= st.ended and st.ended <= st.serial and st.serial <= st.released + 1

  val phaseLoan: bool =
    and {
      (st.phase == "Idle" or st.phase == "Preparing") implies
        (st.outstanding == NONE and st.ended == st.serial and st.released == st.serial),
      (st.phase == "Issued" or st.phase == "Live" or st.phase == "Closing" or st.phase == "Draining") implies
        (st.outstanding == st.serial and st.ended + 1 == st.serial and st.released == st.ended),
      (st.phase == "Retired") implies
        (st.outstanding == NONE and st.ended == st.serial and st.released + 1 == st.serial),
    }

  val doneAbsorbs: bool = pre.phase == "Done" implies (st == pre)

  val openNeedsPrepared: bool =
    eff.reply == "Open" implies
      (pre.phase == "Preparing" and pre.prepared and not(pre.quitting) and not(pre.hostBehind)
       and st.phase == "Issued" and st.serial == pre.serial + 1 and st.outstanding == st.serial)

  val retireIsMatched: bool =
    eff.retire implies (pre.outstanding != NONE and pre.outstanding == inp.attempt
                        and st.phase == "Retired" and st.ended == pre.serial)

  val releaseAfterRetire: bool =
    eff.release implies (pre.phase == "Retired")

  val releasedMatches: bool =
    (st.released != pre.released) implies
      (pre.phase == "Retired" and pre.releaseClaimed and inp.op == "Released"
       and inp.attempt == pre.serial and st.released == pre.serial)

  val routeNeedsGrant: bool =
    eff.notify implies (pre.routeDue and inp.consumed and inp.committed and inp.op == "Poll"
                        and eff.ikind != "None")

  val quitSticky: bool = pre.quitting implies st.quitting

  val quitNoWork: bool =
    pre.quitting implies (not(eff.update) and not(eff.prepare) and not(eff.resync)
                          and not(eff.apply) and not(eff.correct))

  val firstSticky: bool = pre.first != "None" implies st.first == pre.first

  val monotone: bool =
    st.accepted >= pre.accepted and (st.applied <= st.accepted)

  val displayOnlyLive: bool =
    eff.display implies (pre.phase == "Live" and not(pre.quitting))

  val invalidateOnce: bool = eff.invalidate implies not(pre.invalidateClaimed)

  val idleNoLoan: bool = (pre.phase == "Idle" and st.phase == "Issued") implies false

  val safe: bool =
    and {
      counters, phaseLoan, doneAbsorbs, quitSticky, openNeedsPrepared, retireIsMatched,
      releaseAfterRetire, releasedMatches, routeNeedsGrant, quitNoWork, firstSticky,
      monotone, displayOnlyLive, invalidateOnce, idleNoLoan,
    }

  // ---- directed runs --------------------------------------------------------

  def I(o: str): Input = { ...I0, op: o }
  action startup = init.then(apply({ ...I("Init"), ok: true }))
    .then(apply({ ...I("Attach"), ok: true }))
    .then(apply({ ...I("Offer"), revision: 1, ok: true }))
    .then(apply({ ...I("Update"), committed: true }))

  // Idle boundary, a successful pump, a committed tray click and one Open for serial k,
  // decided but not yet prepared.
  action openAttempt(k: int): bool =
    apply({ ...I("Idle"), attempt: k })
      .then(apply({ ...I("Pump"), ok: true }))
      .then(apply({ ...I("Poll"), consumed: true, committed: true, ikind: "OpenDashboard" }))
      .then(apply({ ...I("Source"), command: "Open", attempt: k }))
      .then(apply(I("Decide")))

  action openTurn(k: int): bool =
    openAttempt(k)
      .then(apply({ ...I("Prepared"), ok: true }))
      .then(apply({ ...I("Correct"), committed: true, toggle: true }))
      .then(apply(I("Reply")))

  action closeRetire(k: int): bool =
    apply({ ...I("Live"), attempt: k })
      .then(apply({ ...I("Source"), command: "Close", attempt: k }))
      .then(apply(I("Decide")))
      .then(apply(I("Reply")))
      .then(apply({ ...I("Draining"), attempt: k }))
      .then(apply({ ...I("Ended"), attempt: k }))
      .then(apply({ ...I("Correct"), committed: true }))
      .then(apply({ ...I("Idle"), attempt: k }))
      .then(apply({ ...I("Released"), attempt: k }))

  // Includes an idle replacement (revision 2 accepted while no attempt exists) followed by a
  // fresh reopen that starts from the latest revision.
  run lifecycleTest =
    startup.then(openTurn(0)).then(closeRetire(1))
      .then(apply({ ...I("Offer"), revision: 2, ok: true }))
      .then(apply({ ...I("Update"), committed: true }))
      .expect(st.phase == "Idle" and st.accepted == 2 and eff.fault == "None")
      .then(openTurn(1))
      .expect(st.phase == "Issued" and st.applied == 2 and st.serial == 2)
      .then(apply({ ...I("Live"), attempt: 2 }))
      .then(apply({ ...I("Source"), command: "Quit" }))
      .then(apply(I("Decide"))).then(apply(I("Reply")))
      .then(apply({ ...I("Ended"), attempt: 2 }))
      .then(apply({ ...I("Return"), ok: true }))
      .then(apply({ ...I("Released"), attempt: 2 }))
      .then(apply({ ...I("Invalidated"), ok: true, detached: true }))
      .expect(st.phase == "Done" and st.clean and st.serial == 2 and st.released == 2 and st.accepted == 2)

  run staleRejectTest =
    startup
      .then(apply({ ...I("Offer"), revision: 1, ok: true }))
      .expect(eff.rejected and not(eff.update))

  run coalesceTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Live"), attempt: 1 }))
      .then(apply({ ...I("Source"), command: "Open", attempt: 1 }))
      .then(apply(I("Decide")))
      .expect(eff.coalesced and not(eff.prepare))

  run delayedDrainTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Live"), attempt: 1 }))
      .then(apply({ ...I("Draining"), attempt: 1 }))
      .then(apply({ ...I("Source"), command: "Open", attempt: 1 }))
      .then(apply(I("Decide")))
      .then(apply({ ...I("Draining"), attempt: 1 }))
      .then(apply({ ...I("Ended"), attempt: 1 }))
      .expect(st.phase == "Retired" and st.pendingOpen)

  run failedPreparationTest =
    startup
      .then(apply(I("Idle")))
      .then(apply({ ...I("Source"), command: "Open", attempt: 0 }))
      .then(apply(I("Decide")))
      .then(apply({ ...I("Prepared"), ok: false }))
      .expect(eff.rollback and st.phase == "Idle" and st.first == "Attempt" and st.serial == 0)

  run rejectedInitRecoveryTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Ended"), attempt: 1, fault: "Attempt" }))
      .then(apply({ ...I("Correct"), committed: true }))
      .then(apply({ ...I("Idle"), attempt: 1 }))
      .then(apply({ ...I("Released"), attempt: 1 }))
      .then(openTurn(1))
      .then(apply({ ...I("Live"), attempt: 2 }))
      .then(apply({ ...I("Ended"), attempt: 2 }))
      .expect(st.first == "Attempt" and st.ended == 2 and st.terminal == "None")

  run committedBehindResyncTest =
    startup
      .then(apply(I("Idle")))
      .then(apply({ ...I("Pump"), ok: true }))
      .then(apply({ ...I("Poll"), host: "ReplaceFailed", consumed: true, committed: true,
                    behind: true, ikind: "SetShowCost", iflag: true }))
      .expect(eff.notify and st.hostBehind and st.first == "Publish")
      .then(apply(I("Decide")))
      .then(apply({ ...I("Correct"), committed: true, behind: true }))
      .then(apply({ ...I("Resync"), ok: true }))
      .expect(not(st.hostBehind) and not(st.modelPrefsDirty))

  run quitDuringDrainTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Live"), attempt: 1 }))
      .then(apply({ ...I("Draining"), attempt: 1 }))
      .then(apply({ ...I("Source"), command: "Open", attempt: 1 }))
      .then(apply(I("Decide")))
      .then(apply({ ...I("Source"), command: "Quit" }))
      .then(apply(I("Decide")))
      .then(apply(I("Reply")))
      .expect(eff.reply == "Quit" and not(st.pendingOpen) and st.quitting)

  run detachFailureTest =
    startup
      .then(apply({ ...I("Return"), ok: true }))
      .then(apply({ ...I("Invalidated"), ok: false, detached: false }))
      .expect(st.phase == "Done" and not(st.clean) and st.terminal == "Cleanup")

  run hookFailureClosesTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Live"), attempt: 1 }))
      .then(apply({ ...I("Hook"), attempt: 1, fault: "Attempt", changed: true }))
      .then(apply({ ...I("Source"), command: "Open", attempt: 1 }))
      .then(apply(I("Decide")))
      .then(apply(I("Reply")))
      .expect(eff.reply == "Close" and not(eff.apply) and not(eff.display))

  // A queued reopen during drain stays labeled Open (toggle false) until it is admitted.
  run queuedReopenKeepsToggleFalseTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Live"), attempt: 1 }))
      .then(apply({ ...I("Draining"), attempt: 1 }))
      .then(apply({ ...I("Source"), command: "Open", attempt: 1 }))
      .then(apply(I("Decide")))
      .expect(st.pendingOpen and not(desired(st)) and eff.correct and not(eff.toggle))

  // Quit dominates: an accepted but unapplied revision is not applied once quitting.
  run quitSuppressesApplyTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Live"), attempt: 1 }))
      .then(apply({ ...I("Offer"), revision: 2, ok: true }))
      .then(apply({ ...I("Update"), committed: true, toggle: true }))
      .then(apply({ ...I("Source"), command: "Quit" }))
      .then(apply(I("Decide")))
      .expect(st.quitting and not(eff.apply) and not(eff.correct) and st.applied < st.accepted)

  // A stale Ended stamp is an impossible driver boundary: protocol fault, no retirement.
  run staleEndedIsProtocolFaultTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Ended"), attempt: 5 }))
      .expect(eff.fault == "Protocol" and not(eff.retire) and st.phase == "Issued"
              and st.quitting and st.terminal == "Protocol" and st.ended == 0)

  // Released before a matching Ended consumed the loan is ignored.
  run prematureReleasedIgnoredTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Released"), attempt: 1 }))
      .expect(st.released == 0 and st.phase == "Issued" and st.outstanding == 1
              and not(eff.release))

  // A failed live application closes the attempt and corrects the toggle to false.
  run failedAppliedClosesTest =
    startup.then(openTurn(0))
      .then(apply({ ...I("Live"), attempt: 1 }))
      .then(apply({ ...I("Offer"), revision: 2, ok: true }))
      .then(apply({ ...I("Update"), committed: true, toggle: true }))
      .then(apply(I("Decide")))
      .expect(eff.apply and not(eff.correct))
      .then(apply({ ...I("Applied"), ok: false }))
      .expect(st.phase == "Closing" and st.first == "Attempt" and eff.correct and not(eff.toggle)
              and st.applied < st.accepted)

  // Near-limit family (offsets 0..2 in resident_near, unshifted counters in resident_normal):
  // duplicate rejection, the last legal serial increment 1 -> 2 after a full
  // open/close/release cycle, then exhaustion on the next Open at the limit.
  run nearLimitTest =
    nearInit
      .then(apply({ ...I("Offer"), revision: 1, ok: true }))
      .then(apply({ ...I("Update"), committed: true }))
      .then(apply({ ...I("Offer"), revision: 2, ok: true }))
      .then(apply({ ...I("Update"), committed: true }))
      .then(apply({ ...I("Offer"), revision: 2, ok: true }))
      .expect(eff.rejected and st.accepted == 2)
      .then(openTurn(0))
      .then(closeRetire(1))
      .expect(st.serial == 1 and st.released == 1 and st.phase == "Idle")
      .then(openTurn(1))
      .expect(st.serial == 2 and st.phase == "Issued" and eff.reply == "Open")
      .then(closeRetire(2))
      .expect(st.serial == 2 and st.released == 2 and st.phase == "Idle")
      .then(openAttempt(2))
      .expect(if (MAXV == 2)
                (eff.fault == "Exhausted" and st.quitting and st.terminal == "Exhausted"
                 and not(eff.prepare) and st.serial == 2)
              else eff.prepare)
}

module resident_normal {
  import resident(NONE = 0, MAXV = 1000, CAP = 63).*
}

module resident_near {
  import resident(NONE = -1, MAXV = 2, CAP = 2).*
}
