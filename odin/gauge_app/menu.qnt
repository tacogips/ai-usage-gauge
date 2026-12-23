module menu {
  // Native menu publication, replacement and activation. Ids are the stable
  // logical model ids; rows are the installed order ("|" is a separator).
  val published = "open_dashboard,refresh,open_settings,|,budget_summary,|,quit"
  val commands = Set("open_dashboard", "refresh", "open_settings", "quit")
  val hiddenIds = Set("pie_budget", "launch_at_login", "show_cost", "use_default_refresh", "cost_only", "refresh_interval")
  val attempts = commands.union(hiddenIds).union(Set("budget_summary"))

  var rev: int
  var hasOverride: bool
  var rows: str
  var op: str
  var id: str
  var staleEvent: bool
  var outcome: str
  var effect: str
  var opSafe: bool

  pure def admit(i: str, stale: bool): str =
    if (stale) "stale"
    else if (commands.contains(i)) "ok"
    else if (i == "budget_summary") "disabled"
    else "hidden"

  pure def effectOf(i: str): str =
    if (i == "open_dashboard") "OpenDashboard"
    else if (i == "refresh") "Refresh"
    else if (i == "open_settings") "OpenSettings"
    else if (i == "quit") "Quit"
    else "None"

  action init = all {
    rev' = 1, hasOverride' = false, rows' = published, op' = "init", id' = "",
    staleEvent' = false, outcome' = "published", effect' = "None", opSafe' = true
  }

  // A replacement changes a hidden preference input and the revision; the
  // installed rows are unchanged.
  action publish = all {
    rev' = rev + 1, hasOverride' = not(hasOverride), rows' = published, op' = "publish", id' = "",
    staleEvent' = false, outcome' = "published", effect' = "None", opSafe' = (rows == published)
  }

  action activate(i: str, stale: bool): bool = {
    val result = admit(i, stale)
    all {
      rev' = rev, hasOverride' = hasOverride, rows' = rows, op' = "activate", id' = i,
      staleEvent' = stale, outcome' = result,
      effect' = if (result == "ok") effectOf(i) else "None",
      opSafe' = all {
        result != "ok" or commands.contains(i),
        not(stale) or result == "stale",
        not(hiddenIds.contains(i)) or result != "ok"
      }
    }
  }

  action attempt = {
    nondet i = attempts.oneOf()
    nondet s = Set(false, true).oneOf()
    activate(i, s)
  }

  action step = any { publish, attempt }

  val safe = all {
    rows == published,
    opSafe,
    rev >= 1,
    outcome != "ok" or commands.contains(id),
    outcome == "ok" or effect == "None",
    staleEvent implies outcome == "stale"
  }

  run hiddenRejectedTest = init.then(activate("pie_budget", false)).expect(outcome == "hidden" and effect == "None")
  run staleRejectedTest = init.then(publish).then(activate("quit", true)).expect(outcome == "stale" and effect == "None")
  run settingsAdmittedTest = init.then(activate("open_settings", false)).expect(outcome == "ok" and effect == "OpenSettings")
}

module menu_bounded {
  import menu.* from "./menu"
  var depth: int
  action boundedInit = all { init, depth' = 0 }
  action boundedStep = all { depth < 6, step, depth' = depth + 1 }
  val boundedSafe = safe and depth >= 0 and depth <= 6
}
