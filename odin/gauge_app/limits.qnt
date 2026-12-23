module limits {
  // Publication of one refresh. Timestamps are whole seconds after the
  // epoch; -1 is absent. winner: 0 none, 1 cache, 2 log.
  var now: int
  var cacheAt: int
  var logRows: Set[int]
  var winner: int
  var at: int
  var stale: bool
  var op: str
  var arg: int

  pure def eligible(t: int, n: int): bool = t >= 0 and t <= n + 60
  pure def newest(rows: Set[int], n: int): int =
    rows.filter(t => eligible(t, n)).fold(-1, (a, t) => if (t > a) t else a)
  pure def choose(c: int, l: int, n: int): int =
    if (l >= 0 and (not(eligible(c, n)) or l > c)) 2
    else if (eligible(c, n)) 1
    else 0

  action init = all {
    now' = 100, cacheAt' = -1, logRows' = Set(), winner' = 0, at' = -1,
    stale' = false, op' = "init", arg' = -1
  }

  action observeLog(t: int): bool = all {
    logRows' = logRows.union(Set(t)), op' = "log", arg' = t,
    now' = now, cacheAt' = cacheAt, winner' = winner, at' = at, stale' = stale
  }
  action observeCache(t: int): bool = all {
    cacheAt' = t, op' = "cache", arg' = t,
    now' = now, logRows' = logRows, winner' = winner, at' = at, stale' = stale
  }
  action invalidate = all {
    cacheAt' = -1, logRows' = Set(), op' = "invalidate", arg' = -1,
    now' = now, winner' = winner, at' = at, stale' = stale
  }
  action tick(d: int): bool = all {
    now <= 400,
    now' = now + d, op' = "tick", arg' = d,
    cacheAt' = cacheAt, logRows' = logRows, winner' = winner, at' = at, stale' = stale
  }
  // A refused input changes neither the inputs nor the accepted publication.
  action refuse = all {
    op' = "refuse", arg' = -1,
    now' = now, cacheAt' = cacheAt, logRows' = logRows, winner' = winner, at' = at, stale' = stale
  }
  action publish = {
    val l = newest(logRows, now)
    val w = choose(cacheAt, l, now)
    val t = if (w == 2) l else if (w == 1) cacheAt else -1
    all {
      winner' = w, at' = t, stale' = (w != 0 and now - t > 300), op' = "publish", arg' = -1,
      now' = now, cacheAt' = cacheAt, logRows' = logRows
    }
  }

  action step = {
    nondet t = Set(0, 100, 160, 161, 400).oneOf()
    nondet d = Set(60, 301).oneOf()
    any {
      observeLog(t), observeCache(t), invalidate, tick(d), refuse, publish
    }
  }

  val safe = (op == "publish") implies and {
    (winner == 2) implies and {
      logRows.contains(at), eligible(at, now),
      logRows.forall(t => eligible(t, now) implies t <= at),
      not(eligible(cacheAt, now)) or cacheAt < at
    },
    (winner == 1) implies and {
      at == cacheAt, eligible(at, now), newest(logRows, now) <= at
    },
    (winner == 0) implies and {
      not(eligible(cacheAt, now)), newest(logRows, now) == -1, not(stale)
    },
    (winner != 0) implies (stale iff now - at > 300)
  }

  run limitsTieTest = init.then(observeCache(100)).then(observeLog(100))
    .then(publish).expect(winner == 1 and at == 100)
  run limitsFutureTest = init.then(observeLog(100)).then(observeLog(161))
    .then(publish).expect(winner == 2 and at == 100)
    .then(tick(60)).then(publish).expect(winner == 2 and at == 161)
  run limitsAgeTest = init.then(observeLog(100)).then(tick(301))
    .then(publish).expect(winner == 2 and stale)
    .then(refuse).expect(winner == 2 and stale)
    .then(invalidate).then(publish).expect(winner == 0)
  run limitsBoundaryTest = init.then(observeCache(160))
    .then(publish).expect(winner == 1 and at == 160)
    .then(observeCache(161)).then(publish).expect(winner == 0)
    .then(observeCache(100))
    .then(tick(60)).then(tick(60)).then(tick(60)).then(tick(60)).then(tick(60))
    .then(publish).expect(winner == 1 and not(stale))
    .then(tick(60)).then(publish).expect(winner == 1 and stale)
}
