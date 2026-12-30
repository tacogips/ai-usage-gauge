// Bounded model of dashboard_paint's capture stream (odin/dashboard_paint).
//
// Two distinct live scenes A and B, one painter, at most one owned output.
// The model keeps the decisions that matter for the accepted invariant: owner
// stability, exact sequence successor, extent publication, rollback on every
// rejection, output independence from the painter and fresh streams on reinit.
// Label and fill counts are modeled only as lower bounds (see labels/quads
// below); the real Capacity outcomes are compared by the replay.
//
// Reduction versus design.md's full comparison tuple: reducer generation, hover
// and wheel residues are not modeled numerically. hover and wheel are modeled as
// a republication of the scene (`rev`); the replay asserts the real reducer
// generation is unchanged by hover and that wheel moves scroll offsets. Pixel
// bytes are compared by the replay against a separate real reference capture.
// u64 exhaustion is covered by scalar vectors (oracle_test.odin), not here.

module dashboard_paint {
  type Scn = { st: str, w: int, h: int, sc: int, rev: int }
  type Pn = {
    live: bool, mode: str, mq: int, ml: int, owner: str, seq: int,
    aw: int, ah: int, asc: int, owns: bool, pw: int, ph: int, caps: int
  }
  type Last = {
    op: str, target: str, mode: str, lim: int, fix: str, vp: int, fault: str,
    serr: str, perr: str
  }

  var A: Scn
  var B: Scn
  var P: Pn
  var Q: Pn   // painter before the last action
  var L: Last

  pure val SC0: Scn = { st: "Loading", w: 1024, h: 760, sc: 1, rev: 0 }
  pure val P0: Pn = {
    live: false, mode: "", mq: 0, ml: 0, owner: "", seq: 0,
    aw: 0, ah: 0, asc: 0, owns: false, pw: 0, ph: 0, caps: 0
  }
  pure val L0: Last = {
    op: "start", target: "", mode: "", lim: 0, fix: "", vp: 0, fault: "none",
    serr: "", perr: ""
  }

  // Lower bounds common to every status: each scene shows at least two labels
  // and one fill. Budgets 0 and 1 (mqOf/mlOf) therefore always overflow. The
  // replay compares the resulting Capacity against the real painter.
  pure def labels(st: str): int = 2
  pure def quads(st: str): int = 1
  pure def mqOf(l: int): int = if (l == 1) 0 else 8192
  pure def mlOf(l: int): int = if (l == 1) 0 else if (l == 2) 1 else 8192
  pure def statusOf(f: str): str =
    if (f == "march") "Normal" else if (f == "empty") "Empty" else if (f == "error") "Error" else "Loading"
  pure def vpW(vp: int): int = 1024
  pure def vpH(vp: int): int = 760
  pure def vpS(vp: int): int = if (vp == 1) 2 else 1
  pure def scnOf(t: str, a: Scn, b: Scn): Scn = if (t == "A") a else b

  pure def rec(op: str, t: str, m: str, l: int, f: str, vp: int, fault: str, serr: str, perr: str): Last =
    { op: op, target: t, mode: m, lim: l, fix: f, vp: vp, fault: fault, serr: serr, perr: perr }

  action init = all {
    A' = SC0, B' = SC0, P' = P0, Q' = P0, L' = L0
  }

  // ---- painter lifecycle ----
  action act_init(m: str, l: int): bool = all {
    Q' = P, A' = A, B' = B,
    if (P.live) all {
      P' = P,
      L' = rec("init", "", m, l, "", 0, "none", "", "Already_Initialized")
    } else all {
      // Fresh stream. An owned output survives until released.
      P' = { ...P0, live: true, mode: m, mq: mqOf(l), ml: mlOf(l), owns: P.owns, pw: P.pw, ph: P.ph },
      L' = rec("init", "", m, l, "", 0, "none", "", "")
    }
  }

  action act_destroy = all {
    P.live,
    Q' = P, A' = A, B' = B,
    P' = { ...P0, owns: P.owns, pw: P.pw, ph: P.ph },
    L' = rec("destroy", "", "", 0, "", 0, "none", "", "")
  }

  // ---- scene publication ----
  action act_replace(t: str, f: str): bool = {
    val s = scnOf(t, A, B)
    val bad = (f == "badcal") or (f == "alloc")
    val n = { ...s, st: statusOf(f), rev: s.rev + 1 }
    all {
      Q' = P, P' = P,
      A' = if (not(bad) and t == "A") n else A,
      B' = if (not(bad) and t == "B") n else B,
      L' = rec("replace", t, "", 0, f, 0, "none", if (f == "badcal") "Calendar" else if (f == "alloc") "Alloc" else "", "")
    }
  }

  action act_resize(t: str, vp: int): bool = {
    val s = scnOf(t, A, B)
    val changed = s.sc != vpS(vp)
    val n = { ...s, w: vpW(vp), h: vpH(vp), sc: vpS(vp), rev: s.rev + (if (changed) 1 else 0) }
    all {
      Q' = P, P' = P,
      A' = if (t == "A") n else A,
      B' = if (t == "B") n else B,
      L' = rec("resize", t, "", 0, "", vp, "none", "", "")
    }
  }

  // Hover and wheel republish the scene without touching the painter.
  action act_touch(op: str, t: str): bool = {
    val s = scnOf(t, A, B)
    val n = { ...s, rev: s.rev + 1 }
    all {
      Q' = P, P' = P,
      A' = if (t == "A") n else A,
      B' = if (t == "B") n else B,
      L' = rec(op, t, "", 0, "", 0, "none", "", "")
    }
  }

  // ---- paint ----
  action act_capture(t: str, f: str): bool = {
    val s = scnOf(t, A, B)
    val perr =
      if (not(P.live) or P.mode != "Capture") "Not_Ready"
      else if (P.owner != "" and P.owner != t) "Not_Ready"
      else if (labels(s.st) > P.ml or quads(s.st) > P.mq) "Capacity"
      else if (f == "Completion") "GPU"
      else ""
    all {
      not(P.owns),
      Q' = P, A' = A, B' = B,
      P' = if (perr == "")
             { ...P, owner: t, seq: P.seq + 1, aw: s.w, ah: s.h, asc: s.sc,
               owns: true, pw: s.w * s.sc, ph: s.h * s.sc, caps: P.caps + 1 }
           else P,
      L' = rec("capture", t, "", 0, "", 0, f, "", perr)
    }
  }

  action act_release = all {
    P.owns,
    Q' = P, A' = A, B' = B,
    P' = { ...P, owns: false, pw: 0, ph: 0 },
    L' = rec("release", "", "", 0, "", 0, "none", "", "")
  }

  // ---- nondeterministic steps ----
  action step = any {
    nondet m = oneOf(Set("Capture", "Window"))
    nondet l = oneOf(Set(0, 1, 2))
    act_init(m, l),
    act_destroy,
    nondet t = oneOf(Set("A", "B"))
    nondet f = oneOf(Set("loading", "error", "empty", "march", "badcal", "alloc"))
    act_replace(t, f),
    nondet t = oneOf(Set("A", "B"))
    nondet vp = oneOf(Set(0, 1))
    act_resize(t, vp),
    nondet t = oneOf(Set("A", "B"))
    nondet op = oneOf(Set("hover", "wheel"))
    act_touch(op, t),
    nondet t = oneOf(Set("A", "B"))
    nondet f = oneOf(Set("none", "Completion"))
    act_capture(t, f),
    act_release
  }

  // Reduced domain for TLC (design.md): Capture mode, budget (8192, 8192), fixed
  // actions, at most two successful captures per lifetime.
  action tlc_step = any {
    all { not(P.live), act_init("Capture", 0) },
    act_destroy,
    nondet t = oneOf(Set("A", "B"))
    nondet vp = oneOf(Set(0, 1))
    act_resize(t, vp),
    nondet t = oneOf(Set("A", "B"))
    nondet f = oneOf(Set("march", "badcal"))
    act_replace(t, f),
    all {
      P.caps < 2,
      nondet t = oneOf(Set("A", "B"))
      nondet f = oneOf(Set("none", "Completion"))
      act_capture(t, f)
    },
    act_release
  }

  // ---- invariants ----
  val stream = and {
    P.seq >= 0,
    P.live implies ((P.owner == "") == (P.seq == 0)),
    P.live implies (P.seq == 0 implies (P.aw == 0 and P.ah == 0 and P.asc == 0)),
    (P.live and P.seq > 0) implies (P.asc == 1 or P.asc == 2),
    P.live implies (P.caps == P.seq),
    P.live implies (P.mode == "Capture" or P.mode == "Window"),
    not(P.live) implies (P.seq == 0 and P.owner == "" and P.caps == 0)
  }

  val output = and {
    P.owns implies (P.pw > 0 and P.ph > 0),
    not(P.owns) implies (P.pw == 0 and P.ph == 0)
  }

  // Relations between the previous and the current painter.
  val transition = and {
    // A rejected capture is the identity on the painter.
    (L.op == "capture" and L.perr != "") implies (P == Q),
    // An accepted capture advances by exactly one, keeps or establishes the
    // owner, and publishes the scene's extent.
    (L.op == "capture" and L.perr == "") implies and {
      P.seq == Q.seq + 1,
      P.owner == L.target,
      Q.owner == "" or Q.owner == L.target,
      P.aw == scnOf(L.target, A, B).w,
      P.ah == scnOf(L.target, A, B).h,
      P.asc == scnOf(L.target, A, B).sc,
      P.pw == P.aw * P.asc,
      P.ph == P.ah * P.asc
    },
    // Within one lifetime the owner never changes and the sequence never decreases.
    (Q.live and P.live and Q.owner != "") implies (P.owner == Q.owner and P.seq >= Q.seq),
    // Releasing never touches the stream.
    (L.op == "release") implies (P.seq == Q.seq and P.owner == Q.owner and not(P.owns)),
    // A painter's stream starts fresh on init.
    (L.op == "init" and L.perr == "") implies (P.seq == 0 and P.owner == "" and P.live)
  }

  val safe = and { stream, output, transition }

  // ---- reachability witnesses ----
  // Each must be VIOLATED by `quint run --invariant`: the counterexample trace is
  // the proof that the behavior is reachable, and it is replayed against production.
  val w_capture_ok = not(L.op == "capture" and L.perr == "")
  val w_capture_gpu = not(L.op == "capture" and L.perr == "GPU")
  val w_capture_foreign = not(L.op == "capture" and L.perr == "Not_Ready" and P.live and P.mode == "Capture")
  val w_capture_wrong_mode = not(L.op == "capture" and L.perr == "Not_Ready" and P.live and P.mode == "Window")
  val w_capture_dead = not(L.op == "capture" and L.perr == "Not_Ready" and not(P.live))
  val w_capture_capacity = not(L.op == "capture" and L.perr == "Capacity")
  val w_double_init = not(L.op == "init" and L.perr == "Already_Initialized")
  val w_calendar = not(L.serr == "Calendar")
  val w_alloc = not(L.serr == "Alloc")
  val w_hover = not(L.op == "hover")
  val w_wheel = not(L.op == "wheel")
  val w_resize = not(L.op == "resize")
  val w_error_pub = not(L.op == "replace" and L.fix == "error" and L.serr == "")
  val w_empty_pub = not(L.op == "replace" and L.fix == "empty" and L.serr == "")
  val w_march_pub = not(L.op == "replace" and L.fix == "march" and L.serr == "")
  val w_loading_pub = not(L.op == "replace" and L.fix == "loading" and L.serr == "")
  val w_release = not(L.op == "release")
  val w_destroy_owned = not(L.op == "destroy" and P.owns)
  val w_reinit_owned = not(L.op == "init" and L.perr == "" and P.owns)
  val w_zero_limits = not(L.op == "init" and L.lim == 1 and L.perr == "")
  val w_two_captures = not(P.live and P.seq == 2)
  val w_owner_b = not(P.owner == "B")
  val w_scale_two = not(P.live and P.asc == 2 and P.owns)

  // ---- directed runs ----
  run captureRetryTest = init
    .then(act_init("Capture", 0))
    .then(act_capture("A", "Completion"))
    .then(all { assert(L.perr == "GPU" and P.seq == 0 and not(P.owns)), act_replace("A", "march") })
    .then(act_capture("A", "none"))
    .then(all { assert(P.seq == 1 and P.owner == "A" and P.owns and P.pw == 1024), act_release })
    .then(act_resize("A", 1))
    .then(act_capture("A", "none"))
    .then(all { assert(P.seq == 2 and P.pw == 2048 and P.ph == 1520), act_release })

  run foreignOwnerTest = init
    .then(act_init("Capture", 0))
    .then(act_capture("A", "none"))
    .then(act_release)
    .then(act_capture("B", "none"))
    .then(all { assert(L.perr == "Not_Ready" and P.owner == "A" and P.seq == 1 and not(P.owns)), act_capture("A", "none") })
    .then(all { assert(P.seq == 2), act_release })

  run limitsAndModeTest = init
    .then(act_init("Capture", 1))
    .then(act_capture("A", "none"))
    .then(all { assert(L.perr == "Capacity" and P.seq == 0), act_destroy })
    .then(act_init("Window", 0))
    .then(act_capture("A", "none"))
    .then(all { assert(L.perr == "Not_Ready"), act_init("Window", 0) })
    .then(all { assert(L.perr == "Already_Initialized"), act_destroy })

  run independentReleaseAndReinitTest = init
    .then(act_init("Capture", 0))
    .then(act_capture("A", "none"))
    .then(act_destroy)
    .then(all { assert(P.owns and P.pw == 1024 and P.seq == 0 and not(P.live)), act_release })
    .then(act_init("Capture", 0))
    .then(act_capture("B", "none"))
    .then(all { assert(P.owner == "B" and P.seq == 1), act_release })

  run replacementFailureTest = init
    .then(act_init("Capture", 0))
    .then(act_replace("A", "march"))
    .then(act_replace("A", "badcal"))
    .then(all { assert(L.serr == "Calendar" and A.st == "Normal"), act_replace("A", "alloc") })
    .then(all { assert(L.serr == "Alloc" and A.st == "Normal"), act_touch("hover", "A") })
    .then(act_touch("wheel", "A"))
    .then(act_replace("B", "empty"))
    .then(act_replace("B", "error"))
    .then(act_replace("B", "loading"))
    .then(act_capture("A", "none"))
    .then(all { assert(P.seq == 1), act_release })
}

// TLC enumerates reachable states even past --max-steps. Keep the depth
// variable out of the Rust simulator, directed runs and ITF schema.
module dashboard_paint_bounded {
  import dashboard_paint.*
  var turns: int
  // Refuting this witness confirms that the bounded walk reaches its full depth.
  val before_turn_limit = turns < 6
  action bounded_init = all { init, turns' = 0 }
  action bounded_step = any {
    all { turns < 6, tlc_step, turns' = turns + 1 },
    all {
      turns == 6, turns' = turns, A' = A, B' = B, P' = P, Q' = Q, L' = L,
    },
  }
}
