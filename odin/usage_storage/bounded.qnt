// Depth-bounded wrapper for TLC exhaustive verification of
// odin/usage_storage/model.qnt (same pattern as gauge_app).
// check.py stages the TLC copy with MAXV=8 because TLC rejects
// the production 2^64-1 literal; exhaustion branches trigger
// earlier there while simulator/replay keep the production bound.
module bounded {
  import usage_storage.* from "./model"
  var depth: int

  action boundedInit = all { init, depth' = 0 }
  action boundedStep = any {
    all { depth < 8, step, depth' = depth + 1 },
    all { depth == 8, st' = st, depth' = depth },
  }
  val boundedSafe = depth >= 0 and depth <= 8 and safe
}
