// Draft, active and published selections for source onboarding with two
// contenders (1 and 2) and two source choices (1 and 2). Revisions run 0..2.
// Every action records its inputs in op/who/arg and every modelled value is an
// observable that replay/main.odin compares against the production
// transition model_apply in ../model.odin.
//
// Out of scope here (covered by Odin tests): file contents, path validation,
// OS behaviour of rename/fsync/fcntl, dialogs. `external` models a writer that
// is outside the Gauge lease protocol replacing the owned record.
module onboarding {
  pure val LIMIT = 2

  var published: int
  var rev: int
  var holder: int
  var d1: int
  var d2: int
  var b1: int
  var b2: int
  var ap1: bool
  var ap2: bool
  var last: str
  var op: str
  var who: int
  var arg: int

  pure def verdict(approved: bool, valid: bool, lease: bool, expected: int, stored: int): str =
    if (not(approved and valid and lease)) "denied"
    else if (expected != stored) "stale"
    else if (stored >= LIMIT) "overflow"
    else "allowed"

  pure def at1(i: int, cur: int, v: int): int = if (i == 1) v else cur
  pure def at2(i: int, cur: int, v: int): int = if (i == 2) v else cur
  pure def bat1(i: int, cur: bool, v: bool): bool = if (i == 1) v else cur
  pure def bat2(i: int, cur: bool, v: bool): bool = if (i == 2) v else cur
  pure def dOf(i: int, a: int, b: int): int = if (i == 1) a else b
  pure def aOf(i: int, a: bool, b: bool): bool = if (i == 1) a else b

  action assign_all(p: int, r: int, h: int, x1: int, x2: int, c1: int, c2: int,
             e1: bool, e2: bool, l: str, o: str, w: int, g: int): bool = all {
    published' = p, rev' = r, holder' = h, d1' = x1, d2' = x2, b1' = c1, b2' = c2,
    ap1' = e1, ap2' = e2, last' = l, op' = o, who' = w, arg' = g,
  }

  // Quint cannot convert an action shared by init and step into TLA+, so init
  // assigns the variables directly instead of calling assign_all.
  action init: bool = all {
    published' = 0, rev' = 0, holder' = 0, d1' = 0, d2' = 0, b1' = 0, b2' = 0,
    ap1' = false, ap2' = false, last' = "none", op' = "init", who' = 0, arg' = 0,
  }

  action acquire(i: int): bool =
    if (holder != 0)
      assign_all(published, rev, holder, d1, d2, b1, b2, ap1, ap2, "denied", "acquire", i, 0)
    else
      assign_all(published, rev, i, d1, d2, b1, b2, ap1, ap2, "none", "acquire", i, 0)

  action release(i: int): bool =
    assign_all(published, rev, if (holder == i) 0 else holder, d1, d2, b1, b2,
        bat1(i, ap1, false), bat2(i, ap2, false), "none", "release", i, 0)

  action edit(i: int, s: int): bool =
    if (holder != i or s < 1 or s > 2)
      assign_all(published, rev, holder, d1, d2, b1, b2, ap1, ap2, "denied", "edit", i, s)
    else
      assign_all(published, rev, holder,
          at1(i, d1, s), at2(i, d2, s),
          at1(i, b1, if (dOf(i, d1, d2) == 0) rev else b1),
          at2(i, b2, if (dOf(i, d1, d2) == 0) rev else b2),
          bat1(i, ap1, false), bat2(i, ap2, false), "none", "edit", i, s)

  action approve(i: int): bool =
    if (dOf(i, d1, d2) == 0)
      assign_all(published, rev, holder, d1, d2, b1, b2, ap1, ap2, "denied", "approve", i, 0)
    else
      assign_all(published, rev, holder, d1, d2, b1, b2,
          bat1(i, ap1, true), bat2(i, ap2, true), "none", "approve", i, 0)

  action cancel(i: int): bool =
    assign_all(published, rev, holder, at1(i, d1, 0), at2(i, d2, 0), at1(i, b1, 0), at2(i, b2, 0),
        bat1(i, ap1, false), bat2(i, ap2, false), "none", "cancel", i, 0)

  action commit(i: int): bool = {
    val v = verdict(aOf(i, ap1, ap2), dOf(i, d1, d2) != 0, holder == i, dOf(i, b1, b2), rev)
    if (v == "allowed")
      assign_all(dOf(i, d1, d2), rev + 1, holder, at1(i, d1, 0), at2(i, d2, 0), at1(i, b1, 0), at2(i, b2, 0),
          bat1(i, ap1, false), bat2(i, ap2, false), "committed", "commit", i, 0)
    else
      assign_all(published, rev, holder, d1, d2, b1, b2, ap1, ap2, v, "commit", i, 0)
  }

  action crash(i: int): bool =
    assign_all(published, rev, holder, d1, d2, b1, b2,
        bat1(i, ap1, false), bat2(i, ap2, false), "failed", "crash", i, 0)

  action external(s: int): bool =
    if (rev >= LIMIT)
      assign_all(published, rev, holder, d1, d2, b1, b2, ap1, ap2, "overflow", "external", 0, s)
    else
      assign_all(s, rev + 1, holder, d1, d2, b1, b2, ap1, ap2, "none", "external", 0, s)

  action step: bool = {
    nondet i = Set(1, 2).oneOf()
    nondet s = Set(1, 2).oneOf()
    any {
      acquire(i), release(i), edit(i, s), approve(i), cancel(i),
      commit(i), crash(i), external(s),
    }
  }

  // Published state is consistent, only a held lease can edit, approval
  // needs a draft, and the revision never leaves 0..LIMIT.
  val safe = and {
    rev >= 0 and rev <= LIMIT,
    (rev == 0) == (published == 0),
    published >= 0 and published <= 2,
    holder >= 0 and holder <= 2,
    ap1 implies d1 != 0,
    ap2 implies d2 != 0,
    d1 != 0 implies b1 <= rev,
    d2 != 0 implies b2 <= rev,
    last == "committed" implies rev >= 1,
  }

  // Witnesses. Each run starts from init and is replayed through production.
  run changeTest = init.then(acquire(1)).then(edit(1, 1)).then(approve(1)).then(commit(1))
    .expect(last == "committed" and published == 1 and rev == 1)
    .then(edit(1, 2)).then(approve(1)).then(commit(1))
    .expect(last == "committed" and published == 2 and rev == 2)
    .then(edit(1, 1)).then(approve(1)).then(commit(1))
    .expect(last == "overflow" and published == 2 and rev == 2)

  run staleTest = init.then(acquire(1)).then(edit(1, 1)).then(release(1))
    .then(acquire(2)).then(edit(2, 2)).then(approve(2)).then(commit(2))
    .expect(last == "committed" and published == 2 and rev == 1)
    .then(release(2)).then(acquire(1)).then(approve(1)).then(commit(1))
    .expect(last == "stale" and published == 2 and rev == 1 and d1 == 1)

  run externalStaleTest = init.then(acquire(1)).then(edit(1, 1)).then(approve(1))
    .then(external(2)).then(commit(1))
    .expect(last == "stale" and published == 2 and rev == 1)

  run duplicateTest = init.then(acquire(1)).then(acquire(2))
    .expect(last == "denied" and holder == 1)
    .then(edit(2, 1)).expect(last == "denied" and d2 == 0)

  run failureTest = init.then(acquire(1)).then(edit(1, 1)).then(approve(1)).then(commit(1))
    .then(edit(1, 2)).then(approve(1)).then(crash(1))
    .expect(last == "failed" and published == 1 and rev == 1 and d1 == 2 and not(ap1))
    .then(commit(1)).expect(last == "denied" and published == 1 and rev == 1)

  run cancelTest = init.then(acquire(1)).then(edit(1, 1)).then(cancel(1))
    .then(approve(1)).expect(last == "denied" and published == 0 and rev == 0)
}
