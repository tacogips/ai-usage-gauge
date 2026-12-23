// Finite model of launch-at-login decisions. Statuses: 0 Off, 1 On,
// 2 Requires_Approval, 3 Unavailable. Kinds: 0 Unavailable, 1 Unconfirmed,
// 2 Confirmed, 3 Pending (same order as Login_Outcome_Kind).
module login {
  pure def plan(pre: int, on: bool): int =   // 0 Reject, 1 Observe, 2 Write
    if (pre == 0) (if (on) 2 else 1)
    else if (pre == 1) (if (on) 1 else 2)
    else 0

  pure def verdict(on: bool, got: int, rb: int): int = {
    val want = if (on) 1 else 0
    if (got == 3) 0
    else if (got != rb) 1
    else if (rb == want) 2
    else if (on and rb == 2) 3
    else 1
  }

  // (kind, displayed login, write attempts) for one typed request.
  pure def request(pre: int, on: bool, got: int, rb: int): { kind: int, login: int, writes: int } = {
    val p = plan(pre, on)
    if (p == 0) { kind: if (pre == 2) 3 else 0, login: if (pre == 2) 2 else 3, writes: 0 }
    else if (p == 1) { kind: 2, login: pre, writes: 0 }
    else {
      val k = verdict(on, got, rb)
      { kind: k, login: if (k == 2 or k == 3) rb else 3, writes: 1 }
    }
  }

  // Operations: 0 startup, 1 open settings, 2 import, 3 external change, 4 intent.
  var os: int            // the OS-owned status
  var shown: int         // in-memory observation
  var op: int
  var inputs: int        // requested direction (-1 none)
  var implicit_writes: int // writes made by any operation other than an intent
  var intent_writes: int // writes made by the latest operation
  var delegated: int     // unrelated effects (queries, saves, workers)
  var persisted: int     // login values persisted
  var last_kind: int
  var last_pre: int
  var last_want: int
  var last_rb: int

  action init = {
    nondet s = 0.to(3).oneOf()
    all {
      os' = s, shown' = s, // startup observes read-only
      op' = 0, inputs' = -1, implicit_writes' = 0, intent_writes' = 0,
      delegated' = 0, persisted' = 0, last_kind' = -1, last_pre' = -1, last_want' = -1, last_rb' = -1,
    }
  }

  action observe(o: int): bool = all {
    op' = o, inputs' = -1, shown' = os, os' = os,
    implicit_writes' = implicit_writes, intent_writes' = 0,
    delegated' = delegated, persisted' = persisted,
    last_kind' = last_kind, last_pre' = last_pre, last_want' = last_want, last_rb' = last_rb,
  }

  action external = {
    nondet s = 0.to(3).oneOf()
    all {
      os' = s, op' = 3, inputs' = -1, shown' = shown,
      implicit_writes' = implicit_writes, intent_writes' = 0, delegated' = delegated,
      persisted' = persisted,
      last_kind' = last_kind, last_pre' = last_pre, last_want' = last_want, last_rb' = last_rb,
    }
  }

  action intent = {
    nondet on = Set(false, true).oneOf()
    nondet after = 0.to(3).oneOf()   // status once a write (if any) has happened
    nondet got = 0.to(3).oneOf()     // what the write reports
    val r = request(os, on, got, after)
    val wrote = r.writes == 1
    all {
      op' = 4, inputs' = if (on) 1 else 0,
      os' = if (wrote) after else os,
      shown' = if (r.kind == 2 or r.kind == 3) r.login else shown,
      implicit_writes' = implicit_writes,
      intent_writes' = r.writes, delegated' = delegated, persisted' = persisted,
      last_kind' = r.kind, last_pre' = os, last_want' = if (on) 1 else 0,
      last_rb' = if (wrote) after else os,
    }
  }

  action step = any {
    observe(1),  // open settings
    observe(2),  // import: observation only
    external,
    intent,
  }

  val noImplicitWrites = implicit_writes == 0 and (op == 4 or intent_writes == 0)
  val atMostOneWritePerIntent = intent_writes <= 1
  val noDelegatedEffects = delegated == 0 and persisted == 0
  // Confirmed only when the independent status equals the request.
  val noFalseSuccess = last_kind != 2 or last_rb == last_want
  // Pending follows an opt-in, or a rejected request while approval is still
  // outstanding (no write; the display stays Requires_Approval).
  val noPendingAsSuccess = last_kind != 3 or last_want == 1 or (last_pre == 2 and intent_writes == 0)
  // Writes happen only Off -> On or On -> Off.
  val writeOnlyOnValidTransition = intent_writes == 0 or
    (last_pre == 0 and last_want == 1) or (last_pre == 1 and last_want == 0)
  val approvalNeverWrites = last_pre != 2 or intent_writes == 0
  val safe = noImplicitWrites and atMostOneWritePerIntent and noDelegatedEffects
    and noFalseSuccess and noPendingAsSuccess and writeOnlyOnValidTransition and approvalNeverWrites

  run startupDoesNotWriteTest = init.then(observe(1)).then(observe(2)).expect(implicit_writes == 0 and intent_writes == 0)
  run writeMatrixTest = all {
    assert(request(0, true, 1, 1) == { kind: 2, login: 1, writes: 1 }),
    assert(request(1, false, 0, 0) == { kind: 2, login: 0, writes: 1 }),
    assert(request(1, true, 1, 1).writes == 0),
    assert(request(2, true, 1, 1) == { kind: 3, login: 2, writes: 0 }),
    assert(request(3, true, 1, 1) == { kind: 0, login: 3, writes: 0 }),
    assert(request(0, true, 3, 1).kind == 0),   // failure despite matching readback
    assert(request(0, true, 1, 0).kind == 1),   // readback disagrees
    assert(request(0, true, 2, 2).kind == 3),   // pending approval, not success
    assert(request(1, false, 2, 2).kind == 1),  // opt-out never pending
    init,
  }
}
