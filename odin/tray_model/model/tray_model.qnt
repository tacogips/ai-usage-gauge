// Bounded model of the tray_model package: lifecycle, tokens, selections,
// display preferences, provider and sample classes, the eight dirty
// components, value intents and the observable menu state.
//
// Not modelled (covered by Odin tests, the Lean oracle and pixel references):
// exact text beyond the decision classes below, pixels, decimals, validation
// failures and storage capacity.
//
// Replay: odin/tray_model/replay/main.odin decodes every state of an ITF trace,
// applies only the action inputs (`last.tag`, a, b, c, s, u) to the real Odin
// `init`/`update`/`activate`, and compares the result name, dirty bits, intent
// and every observable of `obs` (ordered by the public `view`) after each step.
//
// Encodings
//   life   0 Zero, 1 Init (nothing published), 2 Published, 3 Closed
//   gen    generation relative to a base; MAX_GEN stands for max(u64)
//   pie    normalized pie set over chart ids 0..3 (Budget, Claude 5h,
//          Claude weekly, Codex 5h)
//   inp    the complete accepted input of the last update or action:
//            ratio  set of ratio chart ids (raw, 0 is Budget)
//            co     cost_only flag
//            sc     show_cost
//            dash   dashboard_open
//            cu     custom refresh: 0 none, 1 = 30 s, 2 = 45 s
//            lg     0 login off, 1 login on, 2 requires approval
//            sm     sample class: 0 absent, 1 spend 2.00, 2 spend 2.001
//                   (same title and summary, 20% label, different fraction bits)
//            pv     provider class: 0 no response, 1 Claude weekly used 40
//                   remaining 60 with reset, 2 same but used 40.2 and
//                   remaining 59.8 (identical labels, different bits),
//                   3 response without Claude
//            tk     clock: 0 base, 1 base + 1 s, 2 base + 1801 s (the reset
//                   +1830 s moves from "30m" to "<1m")
//            er     local error present
//   last   {tag, a, b, c, s, u, res, chg, it}
//            Init:    a = instance
//            Update:  s = requested pie, u = replacement input
//            Toggle:  a = instance, b = token, c = pie chart (4 = unknown id)
//            Quit, Refresh: a = instance, b = token
//            Click:   a = instance, b = token, c = row (0 dashboard, 1 use
//                     default refresh, 2 launch at login, 3 show cost,
//                     4 cost only, 5..8 ratio rows 0..3, 9 settings,
//                     10 refresh interval text, 11 approval text, 12 unknown)
//            End:     res is a scenario marker, no action is applied
//          chg: set of dirty component indices 0 Title, 1 Tooltip, 2 StripKey,
//               3 BudgetSummary, 4 VendorRows, 5 Controls, 6 Diagnostics,
//               7 Structure
//          it:  value intent {k, flag, mask}
module tray_model {
  pure val MAX_GEN = 5
  pure val CHARTS = 0.to(11)
  pure val MENU_CHARTS = 0.to(9)
  pure val BASE_CHARTS = 0.to(3)
  pure val ALLCH = 0.to(7)

  type Inp = { ratio: Set[int], co: bool, sc: bool, dash: bool, cu: int, lg: int, sm: int, pv: int, tk: int, er: bool, menu: Set[int], used: List[int] }
  type Intent = { k: str, flag: bool, mask: Set[int] }
  type Last = { tag: str, a: int, b: int, c: int, s: Set[int], u: Inp, res: str, chg: Set[int], it: Intent }
  type Item = { sel: bool, icon: bool, txt: bool, f: int }
  type Key = { un: bool, er: bool, i0: Item, i1: Item, i2: Item, i3: Item, i4: Item, i5: Item, i6: Item, i7: Item, i8: Item, i9: Item, i10: Item, i11: Item }
  type Vend = { h: int, rem: int, rs: int, menu: Set[int], credit7: int, credit10: int, credit11: int }
  type Ctrl = { dash: bool, cu: int, lg: int, sc: bool, b: bool, ratio: Set[int], pie: Set[int], closed: bool }
  type Stru = { ap: bool, er: bool, cust: bool, pie: Set[int], menu: Set[int] }
  type Proj = { title: int, tip: bool, key: Key, summ: int, vend: Vend, ctrl: Ctrl, diag: bool, stru: Stru }
  type Obs = {
    pen: Set[int], rck: Set[int], cck: bool, sc: bool, ud: bool, ude: bool, lck: bool, len: bool,
    ap: bool, dash: bool, n: int, title: int, tip: bool, h: int, rem: int, rs: int, closed: bool
  }

  var life: int
  var instance: int
  var gen: int
  var pie: Set[int]
  var inp: Inp
  var obs: Obs
  var last: Last

  pure val INP0: Inp = { ratio: Set(0), co: false, sc: true, dash: false, cu: 0, lg: 0, sm: 1, pv: 0, tk: 0, er: false, menu: 1.to(11), used: List(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12) }
  pure val NOINTENT: Intent = { k: "None", flag: false, mask: Set() }

  pure def norm(s: Set[int]): Set[int] = if (s.size() == 0) Set(0) else s
  pure def flip(s: Set[int], i: int): Set[int] = if (s.contains(i)) s.exclude(Set(i)) else s.union(Set(i))
  pure def mkIntent(k: str, flag: bool, mask: Set[int]): Intent = { k: k, flag: flag, mask: mask }
  pure def mkLast(tag: str, a: int, b: int, c: int, s: Set[int], u: Inp, res: str, chg: Set[int], it: Intent): Last =
    { tag: tag, a: a, b: b, c: c, s: s, u: u, res: res, chg: chg, it: it }

  // ---------------------------------------------------------- projection
  // Budget text is requested only when Budget is a ratio and cost_only is off.
  pure def bOn(r: Inp): bool = r.ratio.contains(0) and not(r.co)

  pure def titleC(r: Inp): int =
    if (not(r.sc)) 0
    else if (r.sm == 0) (if (r.er) 3 else 2)
    else (if (r.er) 4 else 1)

  pure def fracOf(r: Inp, c: int): int =
    if (c == 0) r.sm
    else if (c == 2) (if (r.pv == 1) 1 else if (r.pv == 2) 2 else 0)
    else r.used[c]

  pure def textReq(r: Inp, c: int): bool = if (c == 0) bOn(r) else r.ratio.contains(c)
  pure def hasFrac(r: Inp, c: int): bool = fracOf(r, c) != 0
  pure def mkItem(sel: bool, icon: bool, txt: bool, f: int): Item = { sel: sel, icon: icon, txt: txt, f: f }

  pure def itemOf(p: Set[int], r: Inp, c: int): Item =
    if (p.contains(c) or textReq(r, c))
      mkItem(true, p.contains(c) or (c != 0 and textReq(r, c)), textReq(r, c) and hasFrac(r, c), fracOf(r, c))
    else mkItem(false, false, false, 0)

  pure def vendH(r: Inp): int = if (r.pv == 0) 0 else if (r.pv == 3) 2 else 1
  pure def vendRem(r: Inp): int = if (r.pv == 1) 1 else if (r.pv == 2) 2 else 0
  pure def vendRs(r: Inp): int = if (r.pv == 1 or r.pv == 2) (if (r.tk == 2) 2 else 1) else 0

  pure def projOf(p: Set[int], r: Inp, closed: bool): Proj = {
    title: titleC(r),
    tip: r.er,
    key: { un: r.sm == 0, er: r.er, i0: itemOf(p, r, 0), i1: itemOf(p, r, 1), i2: itemOf(p, r, 2), i3: itemOf(p, r, 3), i4: itemOf(p, r, 4), i5: itemOf(p, r, 5), i6: itemOf(p, r, 6), i7: itemOf(p, r, 7), i8: itemOf(p, r, 8), i9: itemOf(p, r, 9), i10: itemOf(p, r, 10), i11: itemOf(p, r, 11) },
    summ: if (r.sm == 0) 0 else 1,
    vend: { h: if (r.menu.size() > 0) vendH(r) else 0,
      rem: if (r.menu.contains(2)) vendRem(r) else 0,
      rs: if (r.menu.contains(2)) vendRs(r) else 0, menu: r.menu,
      credit7: if (r.menu.contains(7)) r.used[7] else 0,
      credit10: if (r.menu.contains(10)) r.used[10] else 0,
      credit11: if (r.menu.contains(11)) r.used[11] else 0 },
    ctrl: { dash: r.dash, cu: r.cu, lg: r.lg, sc: r.sc, b: bOn(r), ratio: r.ratio, pie: p, closed: closed },
    diag: r.pv == 1 or r.pv == 2,
    stru: { ap: r.lg == 2, er: r.er, cust: r.cu != 0, pie: p, menu: r.menu },
  }

  // Dirty components: one bit per differing component.
  pure def diffs(a: Proj, b: Proj): Set[int] =
    ALLCH.filter(i =>
      if (i == 0) a.title != b.title
      else if (i == 1) a.tip != b.tip
      else if (i == 2) a.key != b.key
      else if (i == 3) a.summ != b.summ
      else if (i == 4) a.vend != b.vend
      else if (i == 5) a.ctrl != b.ctrl
      else if (i == 6) a.diag != b.diag
      else a.stru != b.stru)

  pure def chgOf(p0: Set[int], r0: Inp, c0: bool, p1: Set[int], r1: Inp, c1: bool): Set[int] =
    diffs(projOf(p0, r0, c0), projOf(p1, r1, c1))

  // Vendor sections contain two fixed entries each. Regular gauges have a
  // reset row; compact credit gauges have no reset row.
  pure def menuCount(menu: Set[int], approval: bool): int =
    33 + 2 * Set(Set(1, 2, 10), Set(3, 4, 11), Set(5, 6), Set(8, 9), Set(7)).filter(s => s.intersect(menu).size() > 0).size()
      + 2 * menu.intersect(1.to(9)).size() + menu.intersect(Set(10, 11)).size() + (if (approval) 1 else 0)

  pure def obsOf(p: Set[int], r: Inp, closed: bool): Obs = {
    pen: if (closed) Set() else if (p.size() == 1) MENU_CHARTS.exclude(p) else MENU_CHARTS,
    rck: (if (bOn(r)) Set(0) else Set()).union(r.ratio.intersect(MENU_CHARTS).exclude(Set(0))),
    cck: not(bOn(r)),
    sc: r.sc,
    ud: r.cu == 0,
    ude: not(closed) and r.cu != 0,
    lck: r.lg == 1,
    len: not(closed) and r.lg != 2,
    ap: r.lg == 2,
    dash: r.dash,
    n: menuCount(r.menu, r.lg == 2),
    title: titleC(r),
    tip: r.er,
    h: vendH(r),
    rem: vendRem(r),
    rs: vendRs(r),
    closed: closed,
  }

  // ------------------------------------------------------------- actions
  action init = all {
    life' = 0,
    instance' = 0,
    gen' = 0,
    pie' = Set(0),
    inp' = INP0,
    obs' = obsOf(Set(0), INP0, false),
    last' = mkLast("Start", 0, 0, 0, Set(), INP0, "Start", Set(), NOINTENT),
  }

  // A rejected or inert step: state untouched, only the record of it changes.
  action keepFull(tag: str, a: int, b: int, c: int, s: Set[int], u: Inp, res: str): bool = all {
    life' = life,
    instance' = instance,
    gen' = gen,
    pie' = pie,
    inp' = inp,
    obs' = obs,
    last' = mkLast(tag, a, b, c, s, u, res, Set(), NOINTENT),
  }

  action keep(tag: str, a: int, b: int, c: int, res: str): bool = keepFull(tag, a, b, c, Set(), inp, res)

  // A marker closing a scenario; observables must still match.
  action doEnd(name: str): bool = keepFull("End", 0, 0, 0, Set(), inp, name)

  // An accepted step that moves the generation by one.
  action advance(tag: str, a: int, b: int, c: int, np: Set[int], ni: Inp, nclosed: bool, it: Intent): bool = all {
    life' = if (nclosed) 3 else 2,
    instance' = instance,
    gen' = gen + 1,
    pie' = np,
    inp' = ni,
    obs' = obsOf(np, ni, nclosed),
    last' = mkLast(tag, a, b, c, Set(), ni, "Ok",
      chgOf(pie, inp, life == 3, np, ni, nclosed).union(if (tag == "Click" and c == 0) Set(5) else Set()), it),
  }

  action doInit(i: int): bool =
    if (i == 0) keep("Init", i, 0, 0, "InvalidInstance")
    else if (life != 0) keep("Init", i, 0, 0, "AlreadyInitialized")
    else all {
      life' = 1,
      instance' = i,
      gen' = 0,
      pie' = pie,
      inp' = inp,
      obs' = obs,
      last' = mkLast("Init", i, 0, 0, Set(), inp, "Ok", Set(), NOINTENT),
    }

  // update(input): complete replacement. The first accepted update publishes
  // generation 1 with every component dirty. Later the generation advances by
  // one iff some component differs; hidden changes switch banks only.
  action doUpdate(sel: Set[int], ni: Inp): bool =
    if (life == 0) keepFull("Update", 0, 0, 0, sel, ni, "Uninitialized")
    else if (life == 3) keepFull("Update", 0, 0, 0, sel, ni, "Closed")
    else if (ni.cu == 3) keepFull("Update", 0, 0, 0, sel, ni, "InvalidInput")
    else if (life == 1) all {
      life' = 2,
      instance' = instance,
      gen' = 1,
      pie' = norm(sel),
      inp' = ni,
      obs' = obsOf(norm(sel), ni, false),
      last' = mkLast("Update", 0, 0, 0, sel, ni, "Ok", ALLCH, NOINTENT),
    }
    else if (chgOf(pie, inp, false, norm(sel), ni, false).size() == 0) all {
      life' = 2,
      instance' = instance,
      gen' = gen,
      pie' = norm(sel),
      inp' = ni,
      obs' = obsOf(norm(sel), ni, false),
      last' = mkLast("Update", 0, 0, 0, sel, ni, "NoChange", Set(), NOINTENT),
    }
    else if (gen >= MAX_GEN) keepFull("Update", 0, 0, 0, sel, ni, "GenerationExhausted")
    else all {
      life' = 2,
      instance' = instance,
      gen' = gen + 1,
      pie' = norm(sel),
      inp' = ni,
      obs' = obsOf(norm(sel), ni, false),
      last' = mkLast("Update", 0, 0, 0, sel, ni, "Ok", chgOf(pie, inp, false, norm(sel), ni, false), NOINTENT),
    }

  action upd(sel: Set[int]): bool = doUpdate(sel, INP0)

  // activate a pie checkbox for `chart`. Check order matches the Odin code.
  pure def toggleChart(code: int): int = if (code <= 3) code else if (code >= 5 and code <= 12) code - 1 else -1

  action doToggle(inst: int, g: int, code: int): bool = {
    val chart = toggleChart(code)
    if (life == 0) keep("Toggle", inst, g, code, "Uninitialized")
    else if (life == 1) keep("Toggle", inst, g, code, "Unpublished")
    else if (life == 3) keep("Toggle", inst, g, code, "Closed")
    else if (inst != instance) keep("Toggle", inst, g, code, "ForeignInstance")
    else if (g != gen) keep("Toggle", inst, g, code, "StaleGeneration")
    else if (not(MENU_CHARTS.contains(chart))) keep("Toggle", inst, g, code, "UnknownAction")
    else if (pie.contains(chart) and pie.size() == 1) keep("Toggle", inst, g, code, "DisabledAction")
    else if (gen >= MAX_GEN) keep("Toggle", inst, g, code, "GenerationExhausted")
    else advance("Toggle", inst, g, code, flip(pie, chart), inp, false, mkIntent("SetPieMask", false, flip(pie, chart)))
  }

  // activate quit: terminal; the final generation stays readable.
  action doQuit(inst: int, g: int): bool =
    if (life == 0) keep("Quit", inst, g, 0, "Uninitialized")
    else if (life == 1) keep("Quit", inst, g, 0, "Unpublished")
    else if (life == 3) keep("Quit", inst, g, 0, "Closed")
    else if (inst != instance) keep("Quit", inst, g, 0, "ForeignInstance")
    else if (g != gen) keep("Quit", inst, g, 0, "StaleGeneration")
    else if (gen >= MAX_GEN) keep("Quit", inst, g, 0, "GenerationExhausted")
    else advance("Quit", inst, g, 0, pie, inp, true, mkIntent("Quit", false, Set()))

  // activate refresh: no mutation, generation untouched, valid at the bound.
  action doRefresh(inst: int, g: int): bool =
    if (life == 0) keep("Refresh", inst, g, 0, "Uninitialized")
    else if (life == 1) keep("Refresh", inst, g, 0, "Unpublished")
    else if (life == 3) keep("Refresh", inst, g, 0, "Closed")
    else if (inst != instance) keep("Refresh", inst, g, 0, "ForeignInstance")
    else if (g != gen) keep("Refresh", inst, g, 0, "StaleGeneration")
    else okInert("Refresh", inst, g, 0, mkIntent("Refresh", false, Set()))

  // An accepted action without optimistic mutation: nothing moves.
  action okInert(tag: str, a: int, b: int, c: int, it: Intent): bool = all {
    life' = life,
    instance' = instance,
    gen' = gen,
    pie' = pie,
    inp' = inp,
    obs' = obs,
    last' = mkLast(tag, a, b, c, Set(), inp, "Ok", Set(), it),
  }

  pure def clickChart(k: int): int = if (k <= 8) k - 5 else k - 9

  pure def clickNext(r: Inp, k: int): Inp =
    if (k == 0) { ...r, dash: true }
    else if (k == 1) { ...r, cu: 0 }
    else if (k == 3) { ...r, sc: not(r.sc) }
    else if (k == 4 or k == 5) { ...r, ratio: (if (bOn(r)) r.ratio.exclude(Set(0)) else r.ratio.union(Set(0))), co: bOn(r) }
    else { ...r, ratio: flip(r.ratio, clickChart(k)) }

  pure def clickIntent(r: Inp, k: int): Intent =
    if (k == 0) mkIntent("OpenDashboard", false, Set())
    else if (k == 1) mkIntent("ClearRefreshOverride", false, Set())
    else if (k == 3) mkIntent("SetShowCost", not(r.sc), Set())
    else if (k == 4 or k == 5) mkIntent("SetBudgetDisplay", bOn(r), clickNext(r, k).ratio)
    else mkIntent("SetRatioMask", false, flip(r.ratio, clickChart(k)))

  // activate any row other than the pie checkboxes, quit and refresh.
  action doClick(inst: int, g: int, k: int): bool =
    if (life == 0) keep("Click", inst, g, k, "Uninitialized")
    else if (life == 1) keep("Click", inst, g, k, "Unpublished")
    else if (life == 3) keep("Click", inst, g, k, "Closed")
    else if (inst != instance) keep("Click", inst, g, k, "ForeignInstance")
    else if (g != gen) keep("Click", inst, g, k, "StaleGeneration")
    else if (k < 0 or k == 12 or k > 18) keep("Click", inst, g, k, "UnknownAction")
    else if (k == 11 and inp.lg != 2) keep("Click", inst, g, k, "UnknownAction")
    else if (k == 10 or k == 11) keep("Click", inst, g, k, "DisabledAction")
    else if (k == 1 and inp.cu == 0) keep("Click", inst, g, k, "DisabledAction")
    else if (k == 2 and inp.lg == 2) keep("Click", inst, g, k, "DisabledAction")
    else if (k == 2) okInert("Click", inst, g, k, mkIntent("SetLaunchAtLogin", inp.lg == 0, Set()))
    else if (k == 9) okInert("Click", inst, g, k, mkIntent("OpenSettings", false, Set()))
    else if (gen >= MAX_GEN) keep("Click", inst, g, k, "GenerationExhausted")
    else advance("Click", inst, g, k, pie, clickNext(inp, k), false, clickIntent(inp, k))

  // ------------------------------------------------------- step relations
  // Every nondeterministic choice is scoped to its own action so that the
  // branching factor of one action never multiplies another's.
  action stepInit = {
    nondet i = 0.to(2).oneOf()
    doInit(i)
  }

  action stepUpdate = {
    nondet n0 = BASE_CHARTS.powerset().oneOf()
    nondet r0 = BASE_CHARTS.powerset().oneOf()
    nondet extra = 4.to(11).oneOf()
    nondet includePie = Set(false, true).oneOf()
    nondet includeRatio = Set(false, true).oneOf()
    val n = if (includePie) n0.union(Set(extra)) else n0
    val r = if (includeRatio) r0.union(Set(extra)) else r0
    nondet co = Set(false, true).oneOf()
    nondet sc = Set(false, true).oneOf()
    nondet d = Set(false, true).oneOf()
    nondet cu = 0.to(2).oneOf()
    nondet lg = 0.to(2).oneOf()
    nondet sm = 0.to(2).oneOf()
    nondet pv = 0.to(3).oneOf()
    nondet tk = 0.to(2).oneOf()
    nondet er = Set(false, true).oneOf()
    doUpdate(n, { ratio: r, co: co, sc: sc, dash: d, cu: cu, lg: lg, sm: sm, pv: pv, tk: tk, er: er, menu: INP0.menu, used: INP0.used })
  }

  // One field of the current input changes: reset-only ticks, sample and
  // provider classes, error, refresh and login transitions.
  pure def deltaInp(r: Inp, f: int, v: int): Inp =
    if (f == 0) { ...r, sm: v % 3 }
    else if (f == 1) { ...r, pv: v }
    else if (f == 2) { ...r, tk: v % 3 }
    else if (f == 3) { ...r, er: v == 1 }
    else if (f == 4) { ...r, cu: v % 3 }
    else if (f == 5) { ...r, lg: v % 3 }
    else if (f == 6) { ...r, sc: v == 1 }
    else if (f == 7) { ...r, dash: v == 1 }
    else { ...r, co: v == 1 }

  action stepDelta = {
    nondet f = 0.to(8).oneOf()
    nondet v = 0.to(3).oneOf()
    doUpdate(pie, deltaInp(inp, f, v))
  }

  action stepToggle = {
    nondet i = Set(instance, 1, 2).oneOf()
    nondet g = Set(gen, gen + 1, 0).oneOf()
    nondet c = 0.to(12).oneOf()
    doToggle(i, g, c)
  }

  action stepQuit = {
    nondet i = Set(instance, 1, 2).oneOf()
    nondet g = Set(gen, gen + 1, 0).oneOf()
    doQuit(i, g)
  }

  action stepRefresh = {
    nondet i = Set(instance, 1, 2).oneOf()
    nondet g = Set(gen, gen + 1, 0).oneOf()
    doRefresh(i, g)
  }

  action stepClick = {
    nondet i = Set(instance, 1, 2).oneOf()
    nondet g = Set(gen, gen + 1, 0).oneOf()
    nondet k = 0.to(20).oneOf()
    doClick(i, g, k)
  }

  action step = any {
    stepInit,
    stepUpdate,
    stepDelta,
    stepToggle,
    stepQuit,
    stepRefresh,
    stepClick,
  }

  // Reduced finite instance for TLC. Bounds, reported in the log: generations
  // 0..5, instances {0, 1}, three input bundles, pie charts {0, 1}, clicks on
  // rows {0, 1, 2, 3, 4, 9, 12}, tokens {current, next, 0}.
  pure val BUNDLES = Set(
    { sel: Set(0), u: INP0 },
    { sel: Set(0, 1), u: { ...INP0, ratio: Set(0, 2), sm: 2, pv: 1, tk: 1, lg: 2 } },
    { sel: Set(1), u: { ...INP0, co: true, cu: 1, pv: 2, er: true, dash: true } },
  )

  action stepInitSmall = {
    nondet i = Set(0, 1).oneOf()
    doInit(i)
  }

  action stepUpdateSmall = {
    nondet b = BUNDLES.oneOf()
    doUpdate(b.sel, b.u)
  }

  action stepToggleSmall = {
    nondet g = Set(gen, gen + 1).oneOf()
    nondet c = 0.to(2).oneOf()
    doToggle(instance, g, c)
  }

  action stepQuitSmall = {
    nondet g = Set(gen, gen + 1).oneOf()
    doQuit(instance, g)
  }

  action stepClickSmall = {
    nondet g = Set(gen, gen + 1).oneOf()
    nondet k = Set(0, 1, 2, 3, 4, 9, 12).oneOf()
    doClick(instance, g, k)
  }

  action stepSmall = any {
    stepInitSmall,
    stepUpdateSmall,
    stepToggleSmall,
    stepQuitSmall,
    stepClickSmall,
  }

  // ---------------------------------------------------------- invariants
  val genBounded = gen >= 0 and gen <= MAX_GEN
  val publishedHasGeneration = (life >= 2) == (gen >= 1)
  val pieNonempty = pie.size() >= 1 and pie.subseteq(CHARTS)
  val instanceSetOnceInit = (life == 0) == (instance == 0)

  // Only an accepted +1 step may carry a nonempty dirty set, and every
  // accepted mutation changes something.
  val mutatingOk = last.res == "Ok" and (last.tag == "Toggle" or last.tag == "Quit" or
    (last.tag == "Click" and last.it.k != "SetLaunchAtLogin" and last.it.k != "OpenSettings"))
  val acceptedChangesNonempty = mutatingOk implies last.chg.size() > 0
  val noChangeIsClean = (last.res == "NoChange") implies last.chg.size() == 0
  val rejectedIsInert = (last.res != "Ok" and last.res != "NoChange" and last.tag != "End" and last.tag != "Start") implies
    (last.chg.size() == 0 and last.it.k == "None")
  val inertOkKeepsGeneration = (last.res == "Ok" and last.tag == "Refresh") implies last.chg.size() == 0

  // Published menu state is a function of the model state only.
  val soleSelectedPieDisabled = (life == 2 and pie.size() == 1) implies obs.pen == MENU_CHARTS.exclude(pie)
  val closedDisablesActions = (life == 3) implies (obs.pen.size() == 0 and not(obs.ude) and not(obs.len) and obs.closed)
  val approvalRowMatches = (life >= 2) implies (obs.ap == (inp.lg == 2) and obs.n == menuCount(inp.menu, inp.lg == 2))
  val vendorMenuCounts = menuCount(1.to(11), false) == 63 and menuCount(1.to(9).exclude(Set(7)), false) == 57 and
    menuCount(Set(7, 10, 11), false) == 43 and menuCount(Set(), false) == 33 and
    menuCount(1.to(11), true) == 64 and menuCount(1.to(9).exclude(Set(7)), true) == 58 and
    menuCount(Set(7, 10, 11), true) == 44 and menuCount(Set(), true) == 34
  val budgetCoupling = (life >= 2) implies ((obs.rck.contains(0) == bOn(inp)) and obs.cck == not(bOn(inp)))
  val safe = genBounded and publishedHasGeneration and pieNonempty and instanceSetOnceInit and
    acceptedChangesNonempty and noChangeIsClean and rejectedIsInert and inertOkKeepsGeneration and
    soleSelectedPieDisabled and closedDisablesActions and approvalRowMatches and vendorMenuCounts and budgetCoupling

  // Witnesses: each must be violated by some trace, proving the outcome reachable.
  val noOk = last.res != "Ok"
  val noNoChange = last.res != "NoChange"
  val noStale = last.res != "StaleGeneration"
  val noForeign = last.res != "ForeignInstance"
  val noDisabled = last.res != "DisabledAction"
  val noUnknown = last.res != "UnknownAction"
  val noExhausted = last.res != "GenerationExhausted"
  val noClosed = last.res != "Closed"
  val noUnpublished = last.res != "Unpublished"
  val noInvalidInstance = last.res != "InvalidInstance"
  val noAlready = last.res != "AlreadyInitialized"
  val noUninit = last.res != "Uninitialized"
  val noQuitOk = not(last.tag == "Quit" and last.res == "Ok")
  val noClickOk = not(last.tag == "Click" and last.res == "Ok")

  // --------------------------------------------------------- directed runs
  // Each scenario ends with a marker the replay requires and observables are
  // compared at the marker as well.

  run acceptedToggleRun =
    init.then(doInit(1)).then(upd(Set(0))).then(doToggle(1, 1, 1))
      .then(doEnd("AcceptedToggle"))
      .expect(last.res == "AcceptedToggle" and gen == 2 and pie == Set(0, 1) and obs.pen == MENU_CHARTS)

  run lastPieRun =
    init.then(doInit(1)).then(upd(Set(0)))
      .then(doToggle(1, 1, 0))
      .expect(last.res == "DisabledAction" and gen == 1)

  run lastPieMarkerRun =
    init.then(doInit(1)).then(upd(Set(2)))
      .then(doToggle(1, 1, 2))
      .then(doEnd("LastPie"))
      .expect(last.res == "LastPie" and gen == 1 and obs.pen == MENU_CHARTS.exclude(Set(2)))

  run staleAfterAcceptRun =
    init.then(doInit(1)).then(upd(Set(0, 1)))
      .then(doToggle(1, 1, 1))
      .then(doToggle(1, 1, 1))
      .expect(last.res == "StaleGeneration" and gen == 2)

  run foreignInstanceRun =
    init.then(doInit(1)).then(upd(Set(0, 1)))
      .then(doToggle(2, 1, 1))
      .expect(last.res == "ForeignInstance" and gen == 1)

  run unknownChartRun =
    init.then(doInit(1)).then(upd(Set(0, 1)))
      .then(doToggle(1, 1, 4))
      .expect(last.res == "UnknownAction" and gen == 1)

  run rejectedClicksRun =
    init.then(doInit(1)).then(upd(Set(0, 1)))
      .then(doToggle(2, 1, 1))
      .then(doToggle(1, 0, 1))
      .then(doClick(1, 1, 10))
      .then(doClick(1, 1, 1))
      .then(doClick(1, 1, 11))
      .then(doClick(1, 1, 12))
      .then(doEnd("RejectedClicks"))
      .expect(last.res == "RejectedClicks" and gen == 1 and pie == Set(0, 1))

  run quitTerminalRun =
    init.then(doInit(1)).then(upd(Set(0)))
      .then(doQuit(1, 1))
      .then(upd(Set(0, 2)))
      .expect(last.res == "Closed" and life == 3 and gen == 2)

  run terminalQuitMarkerRun =
    init.then(doInit(1)).then(upd(Set(0)))
      .then(doQuit(1, 1))
      .then(doClick(1, 2, 0))
      .then(doEnd("TerminalQuit"))
      .expect(last.res == "TerminalQuit" and life == 3 and gen == 2 and obs.closed and obs.pen == Set())

  run equalUpdateKeepsGenerationRun =
    init.then(doInit(1)).then(upd(Set(0, 3)))
      .then(upd(Set(3, 0)))
      .then(doEnd("UnchangedInput"))
      .expect(last.res == "UnchangedInput" and gen == 1)

  run emptyUpdateIsBudgetRun =
    init.then(doInit(1)).then(upd(Set(2)))
      .then(upd(Set()))
      .expect(pie == Set(0) and gen == 2)

  run unpublishedRun =
    init.then(doInit(1))
      .then(doToggle(1, 0, 0))
      .expect(last.res == "Unpublished" and life == 1)

  run exhaustionRun =
    init.then(doInit(1)).then(upd(Set(0, 1)))
      .then(doToggle(1, 1, 1))
      .then(doToggle(1, 2, 1))
      .then(doToggle(1, 3, 1))
      .then(doToggle(1, 4, 1))
      .then(doToggle(1, 5, 1))
      .expect(last.res == "GenerationExhausted" and gen == 5)

  run refreshAtBoundRun =
    init.then(doInit(1)).then(upd(Set(0, 1)))
      .then(doToggle(1, 1, 1))
      .then(doToggle(1, 2, 1))
      .then(doToggle(1, 3, 1))
      .then(doToggle(1, 4, 1))
      .then(doRefresh(1, 5))
      .expect(last.res == "Ok" and gen == 5)

  // A tick that only moves a countdown inside the same label keeps the token;
  // crossing into "<1m" dirties exactly the vendor rows.
  run resetOnlyTickRun =
    init.then(doInit(1)).then(doUpdate(Set(0), { ...INP0, pv: 1 }))
      .then(doUpdate(Set(0), { ...INP0, pv: 1, tk: 1 }))
      .then(doUpdate(Set(0), { ...INP0, pv: 1, tk: 2 }))
      .then(doEnd("ResetOnlyTick"))
      .expect(last.res == "ResetOnlyTick" and gen == 2 and obs.rs == 2 and inp.tk == 2)

  run tickKeepsLabelRun =
    init.then(doInit(1)).then(doUpdate(Set(0), { ...INP0, pv: 1 }))
      .then(doUpdate(Set(0), { ...INP0, pv: 1, tk: 1 }))
      .expect(last.res == "NoChange" and gen == 1 and inp.tk == 1)

  // Used 40 -> 40.2 and remaining 60 -> 59.8: identical labels, different bits.
  run sameLabelFractionRun =
    init.then(doInit(1)).then(doUpdate(Set(0, 2), { ...INP0, pv: 1 }))
      .then(doUpdate(Set(0, 2), { ...INP0, pv: 2 }))
      .then(doEnd("SameLabelFraction"))
      .expect(last.res == "SameLabelFraction" and gen == 2 and obs.rem == 2)

  run approvalRun =
    init.then(doInit(1)).then(doUpdate(Set(0), { ...INP0, lg: 2 }))
      .then(doClick(1, 1, 2))
      .then(doClick(1, 1, 11))
      .then(doUpdate(Set(0), { ...INP0, lg: 0 }))
      .then(doClick(1, 2, 2))
      .then(doEnd("Approval"))
      .expect(last.res == "Approval" and gen == 2 and obs.len and not(obs.ap) and obs.n == 63)

  run customRefreshClearRun =
    init.then(doInit(1)).then(doUpdate(Set(0), { ...INP0, cu: 1 }))
      .then(doClick(1, 1, 1))
      .then(doEnd("CustomClear"))
      .expect(last.res == "CustomClear" and gen == 2 and inp.cu == 0 and obs.ud and not(obs.ude))

  run budgetCoupledRun =
    init.then(doInit(1)).then(upd(Set(0)))
      .then(doClick(1, 1, 4))
      .then(doEnd("BudgetCoupled"))
      .expect(last.res == "BudgetCoupled" and gen == 2 and inp.co and inp.ratio == Set() and obs.cck)

  run dashboardReopenRun =
    init.then(doInit(1)).then(upd(Set(0)))
      .then(doClick(1, 1, 0))
      .then(doClick(1, 1, 0))
      .then(doClick(1, 2, 0))
      .then(doEnd("DashboardReopen"))
      .expect(last.res == "DashboardReopen" and gen == 3 and inp.dash)
  // Extended dispatch retains the original unknown action slot.
  run sparseToggleRun =
    init.then(doInit(1)).then(upd(Set(0, 11)))
      .then(doToggle(1, 1, 5))
      .expect(last.res == "Ok" and pie == Set(0, 4, 11) and last.it.mask == Set(0, 4, 11))

  run sparseRatioRun =
    init.then(doInit(1)).then(doUpdate(Set(0), { ...INP0, ratio: Set(0, 11) }))
      .then(doClick(1, 1, 13))
      .expect(last.res == "Ok" and inp.ratio == Set(0, 4, 11) and last.it.mask == Set(0, 4, 11))

  run creditMenuRun =
    init.then(doInit(1))
      .then(doUpdate(Set(10), { ...INP0, menu: Set(), ratio: Set(11) }))
      .expect(pie == Set(10) and inp.ratio == Set(11) and obs.n == 33 and
        projOf(pie, inp, false).key.i10.f == 11 and projOf(pie, inp, false).key.i11.f == 12)

  // Budget alone in the strip isolates the visible credit gauge from StripKey.
  run visibleCreditUpdateRun =
    init.then(doInit(1))
      .then(doUpdate(Set(0), { ...INP0, menu: Set(10) }))
      .then(doUpdate(Set(0), { ...INP0, menu: Set(10), used: List(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 80, 12) }))
      .expect(last.res == "Ok" and last.chg == Set(4) and gen == 2)
      .then(doEnd("VisibleCreditUpdate"))

  // Settings-only credit charts still affect the strip when vendor rows are hidden.
  run hiddenCreditUpdateRun =
    init.then(doInit(1))
      .then(doUpdate(Set(10), { ...INP0, menu: Set(), ratio: Set(11) }))
      .then(doUpdate(Set(10), { ...INP0, menu: Set(), ratio: Set(11), used: List(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 10, 80) }))
      .expect(last.res == "Ok" and last.chg == Set(2) and gen == 2)
      .then(doEnd("HiddenCreditUpdate"))

  run vendorMasksRun =
    init.then(doInit(1))
      .then(doUpdate(Set(0), { ...INP0, menu: 1.to(11) }))
      .then(doUpdate(Set(0), { ...INP0, menu: 1.to(9).exclude(Set(7)) }))
      .then(doUpdate(Set(0), { ...INP0, menu: Set(7, 10, 11) }))
      .then(doUpdate(Set(0), { ...INP0, menu: Set() }))
      .expect(obs.n == 33 and inp.menu == Set())

  run invalidCustomHoursRun =
    init.then(doInit(1)).then(upd(Set(0)))
      .then(doUpdate(Set(1), { ...INP0, cu: 3 }))
      .expect(last.res == "InvalidInput" and last.chg == Set() and gen == 1 and pie == Set(0))
      .then(doUpdate(Set(1), INP0))
      .expect(last.res == "Ok" and gen == 2 and pie == Set(1))

}
