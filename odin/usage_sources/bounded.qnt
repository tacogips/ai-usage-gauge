// The TLC backend explores the reachable graph. Count actual scanner
// transitions explicitly so the bound is independent of CLI depth flags.
// Keep the original model unchanged for long replay and randomized runs.
module bounded {
  import usage_sources.* from "./model"
  var depth: int

  action boundedInit = all { init, depth' = 0 }
  action boundedStep = any {
    all { depth < 8, step, depth' = depth + 1 },
    all { depth == 8, st' = st, depth' = depth },
  }
  val boundedSafe = depth >= 0 and depth <= 8 and safe
  val belowLimit = depth < 8
}
