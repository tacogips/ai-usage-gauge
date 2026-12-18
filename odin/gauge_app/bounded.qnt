// Depth-bounded wrapper for TLC exhaustive verification of
// odin/gauge_app/model.qnt. TLC explores the reachable graph, so
// transition depth is counted explicitly (the production counter
// bound MAXV alone leaves an infinite graph). The original model
// stays unchanged for simulator replay at the production bound;
// check.py stages the TLC copy with MAXV=8 because TLC rejects the
// production 2^64-1 literal, so exhaustion branches trigger earlier.
module bounded {
  import gauge_app.* from "./model"
  var depth: int

  action boundedInit = all { init, depth' = 0 }
  action boundedStep = any {
    all { depth < 8, step, depth' = depth + 1 },
    all { depth == 8, st' = st, depth' = depth },
  }
  val boundedSafe = depth >= 0 and depth <= 8 and safe
}
