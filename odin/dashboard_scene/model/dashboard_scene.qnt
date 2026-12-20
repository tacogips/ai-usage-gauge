// Model of the dashboard scene reducer (odin/dashboard_scene/state).
//
// The layout facts below are LITERALS written independently of production
// code: viewport presets 0 = 319x200 (undersized), 1 = 320x200, 2 = 1024x760
// with two providers (A, B) and the 30-day acceptance fixture. The replay
// runner compares them with the real layout before replaying any trace.
//
//   preset 1: content 1100, plot x 76 w 224, cost plot y 514, token plot y 690,
//             provider slots at y = 112 + 36 * (i / 2), 7-day history fits
//             (max scroll x 0), 30-day history 720 wide (max scroll x 496)
//   preset 2: content 796, plot x 76 w 928, cost plot y 250, token plot y 426,
//             provider slots at y 112, history always fits (max scroll x 0)
//
// Fixture facts: calendar day 0 = Mar 2, 28 = Mar 30, 29 = Mar 31. Data days:
// All {0, 28, 29}, A {0, 28}, B {28, 29}. Only Today/A has no contribution.
//
// Operand domains are finite. Pointer targets are either None, a target that
// is fully visible and has a bar (so the replay can find a pick coordinate
// inside it), or a malformed target that must be rejected.

module dashboard_scene {
  type Tgt = { k: str, i: int, m: int }
  type Press = { on: bool, t: Tgt, g: int }
  type S = {
    status: str, vp: int, scale: int, active: bool, range: int, prov: int,
    fk: str, fi: int, hover: Tgt, press: Press, pin: int, cursor: int,
    sx: int, sy: int, rx: int, ry: int, gen: int
  }
  type Ev = {
    op: str, pk: str, tk: str, ti: int, tm: int, qx: int, qy: int,
    doc: bool, plot: bool, key: str, st: str, vp: int, sc: int, flag: bool,
    ok: bool, reject: str, quit: bool
  }
  type R = { s: S, reject: str, quit: bool }
  type Off = { mx: int, my: int }
  type Ax = { o: int, r: int }
  // Derived observations computed by the model's own functions.
  type Obs = { mode: str, detail: int, mx: int, my: int }
  // The frozen layout facts, written out so the replay can compare them with
  // the production layout before any step (c = content height, pw = plot
  // width, py0/py1 = cost/token plot top, pry = provider slot top, my/mx =
  // maximum scroll, rgy = range slot top; suffix = preset).
  type Lay = {
    c1: int, c2: int, pw1: int, pw2: int, py0_1: int, py0_2: int, py1_1: int, py1_2: int,
    pry0_1: int, pry1_1: int, pry2_1: int, pry0_2: int, pry1_2: int, pry2_2: int,
    my1: int, my2: int, mx7_1: int, mx30_1: int, mx7_2: int, mx30_2: int,
    rgy_1: int, rgy_2: int
  }

  var st: S
  var prev: S
  var ev: Ev
  var obs: Obs
  var lay: Lay

  pure val NO_T: Tgt = { k: "None", i: 0, m: 0 }
  pure val NO_P: Press = { on: false, t: { k: "None", i: 0, m: 0 }, g: 0 }
  pure val NEG1: int = 0 - 1
  pure val BLANK: Ev = {
    op: "", pk: "", tk: "", ti: 0, tm: 0, qx: 0, qy: 0, doc: false, plot: false,
    key: "", st: "", vp: 0, sc: 0, flag: false, ok: true, reject: "", quit: false
  }

  // ------------------------------------------------------------- literals

  pure def vw(vp: int): int = if (vp == 0) 319 else if (vp == 1) 320 else 1024
  pure def vh(vp: int): int = if (vp == 2) 760 else 200
  pure def size_ok(vp: int): bool = vp >= 1
  pure def content_h(vp: int): int = if (vp == 1) 1100 else 796
  pure def plot_w(vp: int): int = if (vp == 1) 224 else 928
  pure def plot_y(vp: int): int = if (vp == 1) 514 else 250
  pure def prov_y(vp: int, i: int): int = if (vp == 1) 112 + 36 * (i / 2) else 112
  pure def days_of(r: int): int = if (r == 0) 1 else if (r == 1) 7 else 30
  pure def hist_w(vp: int, n: int): int = if (24 * n > plot_w(vp)) 24 * n else plot_w(vp)
  pure def imax(a: int, b: int): int = if (a > b) a else b
  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def clamp(x: int, lo: int, hi: int): int = if (x < lo) lo else if (x > hi) hi else x

  pure def data_day(prov: int, d: int): bool =
    if (prov == 0) (d == 0 or d == 28 or d == 29)
    else if (prov == 1) (d == 0 or d == 28)
    else (d == 28 or d == 29)

  // ------------------------------------------------------------- modes

  pure def view_empty(s: S): bool = s.range == 0 and s.prov == 1

  pure def mode(s: S): str =
    if (not(size_ok(s.vp))) "Undersized"
    else if (s.status == "Loading") "Loading"
    else if (s.status == "Error") "Error"
    else if (view_empty(s)) "Empty"
    else "Normal"

  pure def controls_on(s: S): bool = s.active and (mode(s) == "Normal" or mode(s) == "Empty")
  pure def history_on(s: S): bool = s.active and mode(s) == "Normal"

  pure def mk_off(mx: int, my: int): Off = { mx: mx, my: my }
  pure def mk_ax(o: int, r: int): Ax = { o: o, r: r }

  pure def max_off(s: S): Off = {
    val m = mode(s)
    val my = imax(0, content_h(s.vp) - vh(s.vp))
    val mx = hist_w(s.vp, days_of(s.range)) - plot_w(s.vp)
    if (m == "Normal") mk_off(mx, my)
    else if (m == "Empty") mk_off(0, my)
    else mk_off(0, 0)
  }

  pure def detail_day(s: S): int =
    if (s.hover.k == "Day") s.hover.i
    else if (s.pin >= 0) s.pin
    else if (s.fk == "Day") s.cursor
    else days_of(s.range) - 1

  // -------------------------------------------------------------- scroll

  pure def tdiv256(r: int): int = if (r >= 0) r / 256 else 0 - ((0 - r) / 256)

  pure def scroll_axis(off: int, rem: int, q: int, mx: int): Ax = {
    val r = rem - q
    val steps = tdiv256(r)
    val res = r - steps * 256
    val target = off + steps
    val n = clamp(target, 0, mx)
    val res2 = if (n != target) 0 else res
    val res3 = if ((n == 0 and res2 < 0) or (n == mx and res2 > 0)) 0 else res2
    mk_ax(n, res3)
  }

  pure def focus_top(s: S): int =
    if (s.fk == "Range") 76
    else if (s.fk == "Provider") prov_y(s.vp, s.fi)
    else plot_y(s.vp)

  pure def focus_h(s: S): int = if (s.fk == "Day") 120 else 28

  // Smallest scroll that brings the focused item into the viewport.
  pure def reveal(s: S): S =
    if (s.fk == "None") s
    else {
      val mo = max_off(s)
      val top = focus_top(s)
      val bottom = top + focus_h(s)
      val h = vh(s.vp)
      val ny0 = if (focus_h(s) >= h or top < s.sy) top else if (bottom > s.sy + h) bottom - h else s.sy
      val ny = clamp(ny0, 0, mo.my)
      val s1 = { ...s, sy: ny, ry: if (ny != s.sy) 0 else s.ry }
      if (s.fk == "Day" and mo.mx > 0) reveal_x(s1, mo.mx) else s1
    }

  pure def reveal_x(s1: S, mx: int): S = {
    val n = days_of(s1.range)
    val pw = plot_w(s1.vp)
    val hw = hist_w(s1.vp, n)
    val a = (s1.cursor * hw) / n
    val b = ((s1.cursor + 1) * hw) / n
    val nx0 = if (a < s1.sx) a else if (b > s1.sx + pw) b - pw else s1.sx
    val nx = clamp(nx0, 0, mx)
    { ...s1, sx: nx, rx: if (nx != s1.sx) 0 else s1.rx }
  }

  pure def select_filter(s: S, kind: str, idx: int): S = {
    val changed = if (kind == "Range") s.range != idx else s.prov != idx
    val s1 = if (kind == "Range") { ...s, fk: "Range", fi: idx, range: if (changed) idx else s.range }
             else { ...s, fk: "Provider", fi: idx, prov: if (changed) idx else s.prov }
    if (changed) {
      val s3 = { ...s1, pin: NEG1, cursor: days_of(s1.range) - 1, rx: 0, ry: 0, sy: 0, sx: 0 }
      reveal({ ...s3, sx: max_off(s3).mx })
    } else s1
  }

  pure def defaults(s: S): S = {
    val s1 = { ...s, range: 1, prov: 0, fk: "None", fi: 0, hover: NO_T, press: NO_P,
               pin: NEG1, cursor: 6, rx: 0, ry: 0, sy: 0, sx: 0 }
    { ...s1, sx: max_off(s1).mx }
  }

  // ------------------------------------------------------------- results

  pure def ok_r(s: S): R = { s: s, reject: "", quit: false }
  pure def quit_r(s: S): R = { s: s, reject: "", quit: true }
  pure def rej(s: S, why: str): R = { s: s, reject: why, quit: false }

  pure def eligible(s: S, t: Tgt): bool =
    if (t.k == "None") true
    else if (t.k == "Range") controls_on(s) and t.i >= 0 and t.i < 3
    else if (t.k == "Provider") controls_on(s) and t.i >= 0 and t.i <= 2
    else history_on(s) and t.i >= 0 and t.i < days_of(s.range)

  pure def well_formed(t: Tgt): bool =
    if (t.k == "None") (t.i == 0 and t.m == 0)
    else if (t.k == "Range") (t.i >= 0 and t.i < 3 and t.m == 0)
    else if (t.k == "Provider") (t.i >= 0 and t.i <= 2 and t.m == 0)
    else (t.i >= 0 and t.i < 30)

  pure def activate_target(s: S, t: Tgt): S =
    if (t.k == "Range" or t.k == "Provider") select_filter(s, t.k, t.i)
    else { ...s, fk: "Day", fi: 0, cursor: t.i, pin: if (s.pin == t.i) NEG1 else t.i }

  // ----------------------------------------------------------- transitions

  pure def resize_clamped(s1: S, changed: bool): S = {
    val s2 = if (changed) { ...s1, rx: 0, ry: 0 } else s1
    val mo = max_off(s2)
    { ...s2, sx: clamp(s2.sx, 0, mo.mx), sy: clamp(s2.sy, 0, mo.my) }
  }

  pure def resize_recovered(s1: S): S = {
    val s2 = { ...s1, fk: "None", fi: 0, hover: NO_T, press: NO_P, sy: 0, rx: 0, ry: 0 }
    { ...s2, sx: max_off(s2).mx }
  }

  pure def apply_resize(s: S, vp: int, sc: int): R =
    if (vp < 0 or vp > 2 or (sc != 1 and sc != 2)) rej(s, "Invalid")
    else if (not(size_ok(vp)))
      ok_r({ ...s, vp: vp, scale: sc, fk: "None", fi: 0, hover: NO_T, press: NO_P, sx: 0, sy: 0, rx: 0, ry: 0 })
    else if (not(size_ok(s.vp))) ok_r(resize_recovered({ ...s, vp: vp, scale: sc }))
    else ok_r(resize_clamped({ ...s, vp: vp, scale: sc }, s.vp != vp or s.scale != sc))

  pure def apply_active(s: S, flag: bool): R =
    if (flag) ok_r({ ...s, active: true })
    else ok_r({ ...s, active: false, fk: "None", fi: 0, rx: 0, ry: 0 })

  pure def apply_status(s: S, v: str): R =
    if (v == "Ready") rej(s, "Invalid")
    else {
      val s1 = defaults({ ...s, status: v })
      ok_r({ ...s1, sx: 0, sy: 0 })
    }

  pure def apply_source(s: S): R = ok_r(defaults({ ...s, status: "Ready" }))

  pure def apply_pointer(s: S, pk: str, t: Tgt): R =
    if (not(well_formed(t))) rej(s, "Invalid")
    else {
      val t2 = if (eligible(s, t)) t else NO_T
      val hv = if (t2.k == "Day") t2 else NO_T
      if (pk == "Leave") ok_r({ ...s, hover: NO_T, press: NO_P })
      else if (pk == "Down") {
        val pr = if (t2.k != "None") { on: true, t: t2, g: s.gen } else NO_P
        ok_r({ ...s, hover: hv, press: pr })
      } else if (pk == "Up") {
        val p = s.press
        val s1 = { ...s, hover: hv, press: NO_P }
        if (p.on and t2.k != "None" and p.t == t2 and p.g == s.gen) ok_r(activate_target(s1, t2))
        else ok_r(s1)
      } else ok_r({ ...s, hover: hv })
    }

  pure def wheel_applied(s: S, qx: int, qy: int, doc: bool, pl: bool): S = {
    val mo = max_off(s)
    val ax = if (pl) scroll_axis(s.sx, s.rx, qx, mo.mx) else mk_ax(s.sx, s.rx)
    val ay = if (doc) scroll_axis(s.sy, s.ry, qy, mo.my) else mk_ax(s.sy, s.ry)
    { ...s, sx: ax.o, rx: ax.r, sy: ay.o, ry: ay.r, hover: NO_T, press: NO_P }
  }

  pure def apply_wheel(s: S, qx: int, qy: int, doc: bool, plot: bool): R =
    if (not(controls_on(s))) rej(s, "Disabled")
    else if (not(doc)) rej(s, "Ignored")
    else ok_r(wheel_applied(s, qx, qy, doc, plot and history_on(s)))

  pure def tab_focus(s: S, k: str): S = {
    val total = if (history_on(s)) 7 else 6
    val cur = if (s.fk == "Range") s.fi else if (s.fk == "Provider") 3 + s.fi else if (s.fk == "Day") 6 else NEG1
    val fwd = if (cur < 0) 0 else (cur + 1) % total
    val back = if (cur < 0) total - 1 else (cur - 1 + total) % total
    val nxt = if (k == "Tab") fwd else back
    val fk = if (nxt < 3) "Range" else if (nxt < 6) "Provider" else "Day"
    val fi = if (nxt < 3) nxt else if (nxt < 6) nxt - 3 else 0
    reveal({ ...s, fk: fk, fi: fi, hover: NO_T, press: NO_P })
  }

  pure def move_cursor(s: S, k: str): S = {
    val last = days_of(s.range) - 1
    val c = if (k == "Left") imax(0, s.cursor - 1)
            else if (k == "Right") imin(last, s.cursor + 1)
            else if (k == "Home") 0
            else last
    reveal({ ...s, cursor: c, hover: NO_T, press: NO_P })
  }

  pure def page(s: S, k: str): S = {
    val mo = max_off(s)
    val d = if (k == "Page_Up") 0 - vh(s.vp) else vh(s.vp)
    { ...s, sy: clamp(s.sy + d, 0, mo.my), ry: 0, hover: NO_T, press: NO_P }
  }

  pure def apply_key(s: S, k: str): R =
    if (k == "None") rej(s, "Ignored")
    else if (k == "Quit") quit_r(s)
    else if (not(s.active) or not(controls_on(s))) rej(s, "Disabled")
    else if (k == "Tab" or k == "Shift_Tab") ok_r(tab_focus(s, k))
    else if (k == "Left" or k == "Right" or k == "Home" or k == "End")
      (if (s.fk != "Day" or not(history_on(s))) rej(s, "Ignored") else ok_r(move_cursor(s, k)))
    else if (k == "Activate")
      (if (s.fk == "None") rej(s, "Ignored")
       else if (s.fk == "Range" or s.fk == "Provider") ok_r(select_filter(s, s.fk, s.fi))
       else ok_r({ ...s, pin: if (s.pin == s.cursor) NEG1 else s.cursor }))
    else if (k == "Escape") ok_r({ ...s, hover: NO_T, press: NO_P, pin: NEG1 })
    else ok_r(page(s, k))

  pure def key_differs(a: S, b: S): bool =
    a.status != b.status or a.vp != b.vp or a.scale != b.scale or a.active != b.active
    or a.range != b.range or a.prov != b.prov or a.sx != b.sx or a.sy != b.sy

  pure def bumped(old: S, r: R): R = {
    val n = { ...r.s, gen: old.gen + 1, hover: NO_T, press: NO_P }
    { s: n, reject: "", quit: r.quit }
  }

  // Generation advances once for a replaced source or status, or when the
  // view-affecting fields changed; hover and press are then cancelled.
  pure def finish(old: S, r: R, force_bump: bool): R =
    if (r.reject != "") r
    else if (force_bump or key_differs(r.s, old)) bumped(old, r)
    else r

  // --------------------------------------------------------------- actions

  pure def observe(s: S): Obs = {
    val mo = max_off(s)
    { mode: mode(s), detail: detail_day(s), mx: mo.mx, my: mo.my }
  }

  pure def init_state(vp: int, sc: int): S = {
    status: "Loading", vp: vp, scale: sc, active: true, range: 1, prov: 0,
    fk: "None", fi: 0, hover: NO_T, press: NO_P, pin: NEG1, cursor: 6,
    sx: 0, sy: 0, rx: 0, ry: 0, gen: 0
  }

  pure val LAY: Lay = {
    c1: content_h(1), c2: content_h(2), pw1: plot_w(1), pw2: plot_w(2),
    py0_1: plot_y(1), py0_2: plot_y(2), py1_1: plot_y(1) + 176, py1_2: plot_y(2) + 176,
    pry0_1: prov_y(1, 0), pry1_1: prov_y(1, 1), pry2_1: prov_y(1, 2),
    pry0_2: prov_y(2, 0), pry1_2: prov_y(2, 1), pry2_2: prov_y(2, 2),
    my1: content_h(1) - vh(1), my2: content_h(2) - vh(2),
    mx7_1: hist_w(1, 7) - plot_w(1), mx30_1: hist_w(1, 30) - plot_w(1),
    mx7_2: hist_w(2, 7) - plot_w(2), mx30_2: hist_w(2, 30) - plot_w(2),
    rgy_1: 76, rgy_2: 76
  }

  action record(op: str, r: R, e: Ev): bool = all {
    st' = r.s,
    prev' = st,
    ev' = { ...e, op: op, ok: r.reject == "", reject: r.reject, quit: r.quit },
    obs' = observe(r.s),
    lay' = lay,
  }

  action init_at(vp: int, sc: int): bool = all {
    st' = init_state(vp, sc),
    prev' = init_state(vp, sc),
    ev' = { ...BLANK, op: "init", vp: vp, sc: sc },
    obs' = observe(init_state(vp, sc)),
    lay' = LAY,
  }

  action a_resize(vp: int, sc: int): bool =
    record("resize", finish(st, apply_resize(st, vp, sc), false), { ...BLANK, vp: vp, sc: sc })

  action a_active(flag: bool): bool =
    record("active", finish(st, apply_active(st, flag), false), { ...BLANK, flag: flag })

  action a_status(v: str): bool =
    record("status", finish(st, apply_status(st, v), true), { ...BLANK, st: v })

  action a_source: bool =
    record("source", finish(st, apply_source(st), true), BLANK)

  action a_pointer(pk: str, t: Tgt): bool =
    record("pointer", finish(st, apply_pointer(st, pk, t), false),
           { ...BLANK, pk: pk, tk: t.k, ti: t.i, tm: t.m })

  action a_wheel(qx: int, qy: int, doc: bool, plot: bool): bool =
    record("wheel", finish(st, apply_wheel(st, qx, qy, doc, plot), false),
           { ...BLANK, qx: qx, qy: qy, doc: doc, plot: plot })

  action a_key(k: str): bool =
    record("key", finish(st, apply_key(st, k), false), { ...BLANK, key: k })

  // ------------------------------------------------------ operand domains

  pure val TARGETS: Set[Tgt] = Set(
    NO_T,
    { k: "Range", i: 0, m: 0 }, { k: "Range", i: 1, m: 0 }, { k: "Range", i: 2, m: 0 },
    { k: "Provider", i: 0, m: 0 }, { k: "Provider", i: 1, m: 0 }, { k: "Provider", i: 2, m: 0 },
    { k: "Provider", i: 9, m: 0 }, { k: "Day", i: 30, m: 0 },
    { k: "Day", i: 0, m: 0 }, { k: "Day", i: 5, m: 0 }, { k: "Day", i: 6, m: 0 },
    { k: "Day", i: 28, m: 0 }, { k: "Day", i: 29, m: 0 },
    { k: "Day", i: 0, m: 1 }, { k: "Day", i: 5, m: 1 }, { k: "Day", i: 6, m: 1 },
    { k: "Day", i: 28, m: 1 }, { k: "Day", i: 29, m: 1 }
  )
  pure val KEYS: Set[str] = Set("None", "Tab", "Shift_Tab", "Left", "Right", "Home", "End",
                                "Page_Up", "Page_Down", "Activate", "Escape", "Quit")
  pure val PKS: Set[str] = Set("Enter", "Move", "Drag", "Leave", "Down", "Up")
  pure val WHEEL: Set[int] = Set(0 - 8192, 0, 128, 8192)

  // A target the replay can reach: fully inside the viewport with a bar.
  pure def pickable(s: S, t: Tgt): bool =
    if (t.k == "None") true
    else if (t.k == "Range")
      controls_on(s) and t.i < 3 and 76 - s.sy >= 0 and 104 - s.sy <= vh(s.vp)
    else if (t.k == "Provider")
      controls_on(s) and t.i <= 2 and prov_y(s.vp, t.i) - s.sy >= 0
      and prov_y(s.vp, t.i) + 28 - s.sy <= vh(s.vp)
    else {
      val n = days_of(s.range)
      val hw = hist_w(s.vp, n)
      val py = plot_y(s.vp) + 176 * t.m
      val inset = if (hw >= 5 * n) 2 else 0
      history_on(s) and t.i < n and data_day(s.prov, 30 - n + t.i)
      and py - s.sy >= 0 and py + 120 - s.sy <= vh(s.vp)
      and (t.i * hw) / n + inset >= s.sx and ((t.i + 1) * hw) / n - inset <= s.sx + plot_w(s.vp)
    }

  pure def malformed(t: Tgt): bool = not(well_formed(t))

  pure def plot_visible(s: S): bool =
    mode(s) == "Normal" and plot_y(s.vp) + 60 - s.sy >= 0 and plot_y(s.vp) + 60 - s.sy < vh(s.vp)

  action init = {
    nondet vp = Set(0, 1, 2).oneOf()
    nondet sc = Set(1, 2).oneOf()
    init_at(vp, sc)
  }

  action n_resize = {
    nondet vp = Set(0, 1, 2, 3).oneOf()
    nondet sc = Set(1, 2, 3).oneOf()
    a_resize(vp, sc)
  }
  action n_active = {
    nondet f = Set(true, false).oneOf()
    a_active(f)
  }
  action n_status = {
    nondet v = Set("Loading", "Error", "Ready").oneOf()
    a_status(v)
  }
  action n_pointer = {
    nondet pk = PKS.oneOf()
    nondet t = TARGETS.oneOf()
    all {
      pk != "Leave" or t == NO_T,
      pickable(st, t) or malformed(t),
      a_pointer(pk, t),
    }
  }
  action n_wheel = {
    nondet qx = WHEEL.oneOf()
    nondet qy = WHEEL.oneOf()
    nondet doc = Set(true, false).oneOf()
    nondet plot = Set(true, false).oneOf()
    all {
      not(plot) or (doc and history_on(st) and plot_visible(st)),
      a_wheel(qx, qy, doc, plot),
    }
  }
  action n_key = {
    nondet k = KEYS.oneOf()
    a_key(k)
  }

  // Three rare witnesses require consecutive matching down/up events.
  // Restrict only the input choices, using the same guards and transitions as step.
  // TLC translates unused witness actions as steps. Calling init_at here
  // would give that action both init and step roles (QNT409). Keep the
  // assignments local while deriving state and observations from the same functions.
  action init_wide = {
    val vp = 2
    val sc = 1
    all {
      st' = init_state(vp, sc),
      prev' = init_state(vp, sc),
      ev' = { ...BLANK, op: "init", vp: vp, sc: sc },
      obs' = observe(init_state(vp, sc)),
      lay' = LAY,
    }
  }
  action init_narrow = {
    val vp = 1
    val sc = 1
    all {
      st' = init_state(vp, sc),
      prev' = init_state(vp, sc),
      ev' = { ...BLANK, op: "init", vp: vp, sc: sc },
      obs' = observe(init_state(vp, sc)),
      lay' = LAY,
    }
  }
  action click_control(t: Tgt): bool = all {
    pickable(st, t),
    a_pointer(if (st.press.on) "Up" else "Down", t),
  }
  action seek_empty =
    if (ev.op == "init") a_source
    else if (st.range != 0) click_control(rng(0))
    else click_control(prv(1))
  action seek_horizontal =
    if (ev.op == "init") a_source
    else if (st.range != 2) click_control(rng(2))
    else if (plot_visible(st)) a_wheel(8192, 0, true, true)
    else a_wheel(0, 0 - 8192, true, false)

  action step = any {
    n_resize, n_active, n_status, a_source, n_pointer, n_wheel, n_key,
  }

  // ------------------------------------------------------------ invariants

  val inv_scroll_bounds: bool = {
    val mo = max_off(st)
    st.sx >= 0 and st.sx <= mo.mx and st.sy >= 0 and st.sy <= mo.my
    and st.rx > 0 - 256 and st.rx < 256 and st.ry > 0 - 256 and st.ry < 256
  }

  val inv_focus: bool =
    if (st.fk == "None") st.fi == 0
    else if (st.fk == "Range") controls_on(st) and st.fi >= 0 and st.fi < 3
    else if (st.fk == "Provider") controls_on(st) and st.fi >= 0 and st.fi <= 2
    else history_on(st) and st.fi == 0

  val inv_transients: bool = {
    val hover_ok = st.hover.k == "None" or (st.hover.k == "Day" and history_on(st) and st.hover.i < days_of(st.range))
    val press_ok = not(st.press.on) or (eligible(st, st.press.t) and st.press.t.k != "None" and st.press.g == st.gen)
    hover_ok and press_ok
  }

  val inv_pin_cursor: bool =
    (st.pin == NEG1 or (st.pin >= 0 and st.pin < days_of(st.range)))
    and st.cursor >= 0 and st.cursor < days_of(st.range)

  val inv_clean_when_unavailable: bool =
    if (mode(st) == "Loading" or mode(st) == "Error" or mode(st) == "Undersized")
      (st.fk == "None" and st.hover == NO_T and not(st.press.on) and st.sx == 0 and st.sy == 0)
    else true

  val inv_empty_no_day: bool = mode(st) != "Empty" or (st.fk != "Day" and st.pin == NEG1)

  val inv_generation: bool = st.gen == prev.gen or st.gen == prev.gen + 1 or ev.op == "init"

  val inv_rejection_noop: bool = ev.ok or st == prev

  val inv_detail_valid: bool = detail_day(st) >= 0 and detail_day(st) < days_of(st.range)

  val safe: bool =
    inv_scroll_bounds and inv_focus and inv_transients and inv_pin_cursor
    and inv_clean_when_unavailable and inv_empty_no_day and inv_generation
    and inv_rejection_noop and inv_detail_valid

  // ------------------------------------------------------------- witnesses
  // Each witness is violated exactly when its situation is reached, so
  // `quint run --invariant w_x` must fail and emit a directed ITF trace.

  val w_pinned: bool = st.pin < 0
  val w_hover_day: bool = st.hover.k != "Day"
  val w_press_active: bool = not(st.press.on)
  val w_empty: bool = mode(st) != "Empty"
  val w_undersized: bool = mode(st) != "Undersized" or ev.op != "resize"
  val w_error: bool = mode(st) != "Error"
  val w_ready_scale2: bool = not(st.status == "Ready" and st.scale == 2)
  val w_blurred: bool = not(st.status == "Ready" and not(st.active))
  val w_scrolled_x: bool = st.sx == 0
  val w_scrolled_y: bool = st.sy == 0
  val w_range_changed: bool = not(ev.op == "pointer" and ev.pk == "Up" and ev.ok and st.range != prev.range)
  val w_provider_changed: bool = st.prov == 0
  val w_invalid: bool = ev.reject != "Invalid"
  val w_disabled: bool = ev.reject != "Disabled"
  val w_ignored: bool = ev.reject != "Ignored"
  val w_release_elsewhere: bool =
    not(ev.op == "pointer" and ev.pk == "Up" and prev.press.on and (ev.tk != prev.press.t.k or ev.ti != prev.press.t.i or ev.tm != prev.press.t.m))
  val w_recovered: bool = not(prev.status == "Error" and st.status == "Ready")
  val w_day_focus: bool = st.fk != "Day"
  val w_wheel_x: bool = not(ev.op == "wheel" and ev.ok and prev.sx != st.sx)
  val w_wheel_y: bool = not(ev.op == "wheel" and ev.ok and prev.sy != st.sy)
  val w_page: bool = not(ev.op == "key" and ev.key == "Page_Down" and ev.ok and prev.sy != st.sy)
  val w_quit: bool = not(ev.quit)

  // -------------------------------------------------------- directed runs

  pure def rng(i: int): Tgt = { k: "Range", i: i, m: 0 }
  pure def prv(i: int): Tgt = { k: "Provider", i: i, m: 0 }
  pure def day(i: int, m: int): Tgt = { k: "Day", i: i, m: m }

  run defaultsRun = init_at(2, 1).then(a_source)
    .expect(st.status == "Ready" and st.range == 1 and st.cursor == 6 and st.gen == 1 and st.sx == 0)

  run tabToDayRun = init_at(1, 2).then(a_source)
    .then(a_key("Tab")).then(a_key("Tab")).then(a_key("Tab")).then(a_key("Tab"))
    .then(a_key("Tab")).then(a_key("Tab")).then(a_key("Tab"))
    .expect(st.fk == "Day" and st.sy == 434)

  run pinAndEscapeRun = init_at(1, 1).then(a_source)
    .then(a_key("Shift_Tab")).then(a_key("Activate"))
    .expect(st.pin == 6)
    .then(a_key("Escape"))
    .expect(st.pin == NEG1)

  run range30Run = init_at(1, 1).then(a_source)
    .then(a_pointer("Down", rng(2))).then(a_pointer("Up", rng(2)))
    .expect(st.range == 2 and st.sx == 496 and st.cursor == 29 and st.fk == "Range")

  run staleReleaseRun = init_at(2, 1).then(a_source)
    .then(a_pointer("Down", day(6, 0)))
    .then(a_pointer("Up", day(6, 1)))
    .expect(st.pin == NEG1 and not(st.press.on))

  run clickPinRun = init_at(2, 2).then(a_source)
    .then(a_pointer("Down", day(5, 0))).then(a_pointer("Up", day(5, 0)))
    .expect(st.pin == 5 and st.fk == "Day" and st.cursor == 5)

  run emptyRun = init_at(2, 1).then(a_source)
    .then(a_pointer("Down", rng(0))).then(a_pointer("Up", rng(0)))
    .then(a_pointer("Down", prv(1))).then(a_pointer("Up", prv(1)))
    .expect(mode(st) == "Empty" and st.fk == "Provider")

  run undersizedRun = init_at(1, 1).then(a_source)
    .then(a_resize(0, 1))
    .expect(mode(st) == "Undersized" and st.fk == "None")
    .then(a_key("Tab"))
    .expect(not(ev.ok) and ev.reject == "Disabled")
    .then(a_resize(1, 2))
    .expect(mode(st) == "Normal" and st.sy == 0 and st.fk == "None")

  run blurRun = init_at(2, 1).then(a_source)
    .then(a_key("Tab")).then(a_active(false))
    .expect(st.fk == "None" and not(st.active))
    .then(a_key("Tab"))
    .expect(ev.reject == "Disabled")
    .then(a_active(true))
    .expect(st.active)

  run partialControl = init_at(1, 1).then(a_source)
    .then(a_wheel(0, 0 - 8192, true, false))
    .then(a_wheel(0, 0 - 8192, true, false))
    .then(a_wheel(0, 0 - 8192, true, false))
    .expect(st.sy == 96)
    .then(a_pointer("Down", rng(1))).then(a_pointer("Up", rng(1)))
    .then(a_pointer("Leave", rng(1)))
    .then(a_pointer("Move", { k: "None", i: 0, m: 0 }))
    .then(a_status("Ready"))
    .expect(ev.reject == "Invalid")

  run wheelClampRun = init_at(1, 1).then(a_source)
    .then(a_wheel(0, 0 - 8192, true, false))
    .expect(st.sy == 32)
    .then(a_wheel(0, 8192, true, false))
    .expect(st.sy == 0)

  run loadingErrorRun = init_at(2, 1).then(a_source)
    .then(a_status("Error"))
    .expect(mode(st) == "Error" and st.pin == NEG1)
    .then(a_status("Ready"))
    .expect(ev.reject == "Invalid")
    .then(a_source)
    .expect(mode(st) == "Normal")

  // ---------------------------------------------- bounded TLC wrappers
  // Each family caps the run at four actions with a terminal stutter, so the
  // generation (at most one increment per action) never wraps.

  var steps: int
  action t_init = all { init, steps' = 0 }
  // Navigation and scrolling are only meaningful once data is published, so
  // these families start from admitted Ready states (normal and Empty
  // filters, every viewport and scale) instead of the Loading state.
  pure def ready_state(vp: int, sc: int, r: int, p: int): S = {
    val b = { ...init_state(vp, sc), status: "Ready", range: r, prov: p, cursor: days_of(r) - 1, gen: 1 }
    { ...b, sx: max_off(b).mx }
  }
  action t_init_ready = {
    nondet vp = Set(0, 1, 2).oneOf()
    nondet sc = Set(1, 2).oneOf()
    nondet fp = Set({ r: 1, p: 0 }, { r: 0, p: 1 }).oneOf()
    val s0 = ready_state(vp, sc, fp.r, fp.p)
    all {
      st' = s0,
      prev' = s0,
      ev' = { ...BLANK, op: "init", vp: vp, sc: sc },
      obs' = observe(s0),
      lay' = LAY,
      steps' = 0,
    }
  }
  action t_stutter = all {
    steps >= 4, st' = st, prev' = prev, ev' = ev, obs' = obs, lay' = lay, steps' = steps,
  }
  action t_nav = any {
    all { steps < 4, any { n_key, n_resize, n_active }, steps' = steps + 1 },
    t_stutter,
  }
  action t_filter = any {
    all { steps < 4, any { n_pointer, a_source, n_status }, steps' = steps + 1 },
    t_stutter,
  }
  action t_scroll = any {
    all { steps < 4, any { n_wheel, n_key, n_resize }, steps' = steps + 1 },
    t_stutter,
  }
}
