module first_run {
  // Automatic start with no observations. Two independent providers
  // represent partial updates, sign-in after launch and failed polls.
  var op: str
  var codex: bool
  var agy: bool
  var seen: Set[str]
  var running: bool

  action init = all {
    op' = "init", codex' = false, agy' = false, seen' = Set(), running' = true
  }
  action poll(provider: str): bool = all {
    op' = provider,
    running' = running,
    codex' = (codex or provider == "codex"),
    agy' = (agy or provider == "agy"),
    seen' = if (provider == "miss") seen else seen.union(Set(provider))
  }
  action step = any { poll("codex"), poll("agy"), poll("miss") }
  val safe = and {
    running, codex == seen.contains("codex"), agy == seen.contains("agy")
  }
  run firstRunTest = init.then(poll("miss")).expect(not(codex) and not(agy))
    .then(poll("agy")).expect(agy and not(codex))
    .then(poll("codex")).then(poll("miss")).expect(agy and codex)
}
