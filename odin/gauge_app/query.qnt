module query {
  // One offline query invocation (docs/migration/gauge-headless-usage.md).
  // phase: 0 start, 1 parsed, 2 leased, 3 scanned, 4 decided, 6 published,
  // 7 ended without a document (argument error, busy, hard failure, abort).
  var phase: int
  var leased: bool
  var exact: bool
  var unpriced: int
  var quotaOk: bool
  var windows: int
  var status: str
  var totals: bool
  var published: bool

  // Every action assigns all variables, so each `step` branch has the same
  // effect. A boolean right-hand side needs parentheses: `x' = a and b`
  // parses as `(x' = a) and b`.
  action init = all {
    phase' = 0, leased' = false, exact' = false, unpriced' = 0, quotaOk' = false,
    windows' = 0, status' = "none", totals' = false, published' = false,
  }

  action parseOk = all {
    phase == 0,
    phase' = 1, leased' = leased, exact' = exact, unpriced' = unpriced, quotaOk' = quotaOk,
    windows' = windows, status' = status, totals' = totals, published' = published,
  }

  // Parse failure and contention end the run before any lease is held.
  action refuse = all {
    phase == 0 or phase == 1,
    phase' = 7, leased' = leased, exact' = exact, unpriced' = unpriced, quotaOk' = quotaOk,
    windows' = windows, status' = "fail", totals' = totals, published' = published,
  }

  action lease = all {
    phase == 1,
    phase' = 2, leased' = true, exact' = exact, unpriced' = unpriced, quotaOk' = quotaOk,
    windows' = windows, status' = status, totals' = totals, published' = published,
  }

  action scan(ex: bool, u: int, q: bool, w: int): bool = all {
    phase == 2,
    phase' = 3, leased' = leased, exact' = ex, unpriced' = u, quotaOk' = q,
    windows' = w, status' = status, totals' = totals, published' = published,
  }

  // Totals need every condition; otherwise the run is partial and carries none.
  action decide = all {
    phase == 3,
    phase' = 4, leased' = leased, exact' = exact, unpriced' = unpriced, quotaOk' = quotaOk,
    windows' = windows,
    status' = if (exact and unpriced == 0 and quotaOk) "ok" else "partial",
    totals' = (exact and unpriced == 0 and quotaOk),
    published' = published,
  }

  // Hard failure or interruption anywhere before publication: nothing is
  // published and the lease is released.
  action abort = all {
    phase >= 1 and phase <= 4,
    phase' = 7, leased' = false, exact' = exact, unpriced' = unpriced, quotaOk' = quotaOk,
    windows' = windows, status' = "fail", totals' = false, published' = false,
  }

  // The lease is released before the allocator check and publication.
  action publish = all {
    phase == 4,
    phase' = 6, leased' = false, exact' = exact, unpriced' = unpriced, quotaOk' = quotaOk,
    windows' = windows, status' = status, totals' = totals, published' = true,
  }

  // Ended runs only stutter, so a terminal state is not a deadlock.
  action done = all {
    phase == 6 or phase == 7,
    phase' = phase, leased' = leased, exact' = exact, unpriced' = unpriced, quotaOk' = quotaOk,
    windows' = windows, status' = status, totals' = totals, published' = published,
  }

  action step = {
    nondet ex = Set(true, false).oneOf()
    nondet u = Set(0, 1, 2).oneOf()
    nondet q = Set(true, false).oneOf()
    nondet w = Set(0, 1, 2).oneOf()
    any { parseOk, refuse, lease, scan(ex, u, q, w), decide, abort, publish, done }
  }

  val safe = and {
    published implies (not(leased) and (status == "ok" or status == "partial")),
    totals implies (exact and unpriced == 0 and quotaOk and status == "ok"),
    (status == "partial") implies not(totals),
    (phase == 7) implies (not(published) and not(totals)),
  }

  run okRun = init.then(parseOk).then(lease).then(scan(true, 0, true, 1)).then(decide).then(publish)
    .expect(published and status == "ok" and totals and not(leased))
  run partialRun = init.then(parseOk).then(lease).then(scan(true, 1, true, 1)).then(decide).then(publish)
    .expect(published and status == "partial" and not(totals))
  run abortRun = init.then(parseOk).then(lease).then(scan(true, 0, true, 1)).then(abort)
    .expect(phase == 7 and not(published) and not(leased))
}
