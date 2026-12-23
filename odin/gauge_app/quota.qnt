module quota {
  // -1 is absent. Timestamps are seconds relative to a synthetic epoch.
  var cached: int
  var logged: int
  var winner: int
  var op: str
  var stamp: int
  pure def choose(c:int,l:int): int =
    if (l >= 0 and l <= 160 and (l > c or c > 160)) 2
    else if (c >= 0 and c <= 160) 1 else 0
  action init = all { cached' = -1, logged' = -1, winner' = 0, op' = "init", stamp' = -1 }
  action observe(k:str, t:int): bool = {
    val c = if (k == "cache") t else cached
    val l = if (k == "clear") -1 else if (k == "log" and t > logged) t else logged
    all { cached' = c, logged' = l, winner' = choose(c,l), op' = k, stamp' = t }
  }
  action step = {
    nondet k = Set("cache","log","clear").oneOf()
    nondet t = Set(-1,0,99,100,160,161).oneOf()
    observe(k,t)
  }
  val safe = and {
    (winner == 2) implies (logged >= 0 and logged <= 160 and (cached < logged or cached > 160)),
    (winner == 1) implies (cached >= 0 and cached <= 160 and (logged <= cached or logged > 160)),
    (winner == 0) implies ((logged < 0 or logged > 160) and (cached < 0 or cached > 160))
  }
  run rotationTest = init.then(observe("cache",99)).then(observe("log",100))
    .expect(winner == 2).then(observe("log",0)).expect(winner == 2)
    .then(observe("clear",-1)).expect(winner == 1)
  run boundaryTest = init.then(observe("log",160)).expect(winner == 2)
    .then(observe("cache",160)).expect(winner == 1)
    .then(observe("log",161)).expect(winner == 1)
    .then(observe("cache",161)).expect(winner == 0)
}
