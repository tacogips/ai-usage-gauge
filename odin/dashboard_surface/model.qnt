// Bounded model of odin/dashboard_surface.decide (see design.md, S4).
// Finite enums only (strings), no unbounded counters. Every step records
// its inputs (op, sample, page) and the production observables (prior,
// accepted, next last, alpha, fault) so the Odin replay driver
// (replay/main.odin) can recompute each decision through the real
// dashboard_surface.decide and compare every field.
// Ops: Step and Resize decide from the latched state (Resize only records
// the op; no display is requested from a draw), Panel forces the Settings
// page, Close ends the attempt without a decision, Reopen decides from a
// fresh Invalid state. Idle exclusion: `open` is the phase. Close clears
// it; while closed, Step/Resize/Panel are no-op idle records (never a
// draw: not accepted, alpha 0, no fault) and only an accepted Reopen
// re-enters the open phase.
module dashboard_surface {
  type St = {
    last: str, prior: str, op: str, sample: str, page: str,
    accepted: bool, alpha: int, fault: bool, open: bool,
  }

  var st: St

  pure val SAMPLES = Set("Invalid", "Blur", "Reduced", "Unsupported")
  pure val PAGES = Set("Dashboard", "Settings")
  pure val OPS = Set("Step", "Resize", "Panel", "Close", "Reopen")

  pure val initSt = {
    last: "Invalid", prior: "Invalid", op: "Init",
    sample: "Invalid", page: "Dashboard",
    accepted: false, alpha: 0, fault: false, open: true,
  }

  pure def allowed(prev: str, s: str): bool =
    if (prev == "Invalid") s != "Invalid"
    else if (prev == "Blur") s == "Blur" or s == "Reduced"
    else if (prev == "Reduced") s == "Reduced"
    else if (prev == "Unsupported") s == "Unsupported"
    else false

  pure def alphaOf(s: str, p: str): int =
    if (s == "Blur" and p == "Dashboard") 82
    else if (s == "Blur" and p == "Settings") 88
    else if (s == "Reduced" or s == "Unsupported") 100
    else 0

  pure def decide(prev: str, s: str, p: str): St =
    if (allowed(prev, s))
      { last: s, prior: prev, op: "", sample: s, page: p,
        accepted: true, alpha: alphaOf(s, p), fault: false, open: true }
    else
      { last: prev, prior: prev, op: "", sample: s, page: p,
        accepted: false, alpha: 0, fault: true, open: true }

  pure def stepOf(s0: St, op: str, sample: str, page: str): St =
    if (op == "Close")
      { last: s0.last, prior: s0.last, op: op, sample: "Invalid", page: "Dashboard",
        accepted: false, alpha: 0, fault: false, open: false }
    else if (not(s0.open) and op != "Reopen")
      // Idle exclusion: no draw can be emitted while closed.
      { last: s0.last, prior: s0.last, op: op, sample: sample,
        page: if (op == "Panel") "Settings" else page,
        accepted: false, alpha: 0, fault: false, open: false }
    else if (op == "Reopen")
      { ...decide("Invalid", sample, page), op: op, open: decide("Invalid", sample, page).accepted }
    else if (op == "Panel")
      { ...decide(s0.last, sample, "Settings"), op: op }
    else
      { ...decide(s0.last, sample, page), op: op }

  action init = { st' = initSt }

  action step = {
    nondet op: str = OPS.oneOf()
    nondet sample: str = SAMPLES.oneOf()
    nondet page: str = PAGES.oneOf()
    st' = stepOf(st, op, sample, page)
  }

  // Deterministic actions for the named _run witnesses.
  action doStep(sample: str, page: str): bool = all { st' = stepOf(st, "Step", sample, page) }
  action doResize(sample: str, page: str): bool = all { st' = stepOf(st, "Resize", sample, page) }
  action doPanel(sample: str): bool = all { st' = stepOf(st, "Panel", sample, "Settings") }
  action doClose: bool = all { st' = stepOf(st, "Close", "Invalid", "Dashboard") }
  action doReopen(sample: str, page: str): bool = all { st' = stepOf(st, "Reopen", sample, page) }

  pure def inSamples(s: str): bool =
    s == "Invalid" or s == "Blur" or s == "Reduced" or s == "Unsupported"
  pure def inPages(p: str): bool = p == "Dashboard" or p == "Settings"
  pure def inOps(o: str): bool =
    o == "Init" or o == "Step" or o == "Resize" or o == "Panel" or o == "Close" or o == "Reopen"

  val safe = inSamples(st.last) and inSamples(st.sample) and inPages(st.page) and inOps(st.op) and (st.alpha == 0 or st.alpha == 82 or st.alpha == 88 or st.alpha == 100) and (st.accepted implies st.open and st.alpha == alphaOf(st.sample, st.page) and st.fault == false and (st.op == "Reopen" implies st.prior == "Invalid" and st.last == st.sample) and (st.op != "Reopen" and st.op != "Init" and st.op != "Close" implies st.last == st.sample)) and ((not(st.accepted) and st.op != "Init" and st.op != "Close" and (st.open or st.op == "Reopen")) implies st.alpha == 0 and st.last == st.prior and st.fault) and (st.op == "Close" implies not(st.accepted) and st.alpha == 0 and not(st.fault) and st.last == st.prior and not(st.open)) and (st.op == "Init" implies st.last == "Invalid" and st.alpha == 0 and st.open) and ((st.prior == "Reduced" or st.prior == "Unsupported") and st.op != "Reopen" implies st.last == st.prior) and ((st.accepted and (st.prior == "Reduced" or st.prior == "Unsupported")) implies st.alpha == 100) and ((not(st.open) and st.op != "Reopen") implies not(st.accepted) and st.alpha == 0 and not(st.fault) and st.last == st.prior)

  run blur_run =
    init.then(doStep("Blur", "Dashboard"))
      .expect(st.accepted and st.alpha == 82 and st.last == "Blur")

  run downgrade_run =
    init.then(doStep("Blur", "Dashboard")).then(doStep("Reduced", "Settings"))
      .expect(st.accepted and st.alpha == 100 and st.last == "Reduced")

  run reduced_fallback_run =
    init.then(doStep("Reduced", "Dashboard"))
      .expect(st.accepted and st.alpha == 100 and st.last == "Reduced")

  run unsupported_run =
    init.then(doStep("Unsupported", "Settings"))
      .expect(st.accepted and st.alpha == 100 and st.last == "Unsupported")

  run rejected_upgrade_run =
    init.then(doStep("Reduced", "Dashboard")).then(doStep("Blur", "Dashboard"))
      .expect(not(st.accepted) and st.alpha == 0 and st.fault and st.last == "Reduced" and st.prior == "Reduced")

  run rejected_cause_change_run =
    init.then(doStep("Blur", "Dashboard")).then(doStep("Unsupported", "Dashboard"))
      .expect(not(st.accepted) and st.last == "Blur" and st.fault)

  run resize_run =
    init.then(doStep("Blur", "Dashboard")).then(doResize("Blur", "Settings"))
      .expect(st.accepted and st.alpha == 88 and st.last == "Blur" and st.op == "Resize")

  run panel_run =
    init.then(doStep("Blur", "Dashboard")).then(doPanel("Blur"))
      .expect(st.accepted and st.alpha == 88 and st.page == "Settings" and st.op == "Panel")

  run close_reopen_run =
    init.then(doStep("Blur", "Dashboard")).then(doClose).then(doReopen("Blur", "Dashboard"))
      .expect(st.accepted and st.alpha == 82 and st.last == "Blur" and st.op == "Reopen" and st.open)

  run closed_idle_run =
    init.then(doStep("Blur", "Dashboard")).then(doClose).then(doStep("Blur", "Dashboard"))
      .expect(not(st.accepted) and st.alpha == 0 and not(st.fault) and not(st.open) and st.last == "Blur" and st.prior == "Blur" and st.op == "Step")
}
