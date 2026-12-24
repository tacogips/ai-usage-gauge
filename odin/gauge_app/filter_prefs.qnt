// Quint state machine for Dashboard Filter Persistence (`dashboard-filters-v1`).
// Models live filter edits, atomic disk persistence, window close/reopen,
// and app restart across valid, missing, or failed-write disk states.
module filter_prefs {
  type FilterPrefs = {
    grouping: int,       // 0 = Agents, 1 = Models, 2 = Machines, 3 = Directories, 4 = Efforts
    range: int,          // 0 = Today, 1 = Days7, 2 = Days30
    granularity: int,    // 0 = Daily, 1 = Min15, 2 = Hourly, 3 = Hour6
    sidebarFolded: bool
  }

  pure val DEFAULT_PREFS: FilterPrefs = {
    grouping: 0,
    range: 1,
    granularity: 0,
    sidebarFolded: false
  }

  pure def isValid(f: FilterPrefs): bool =
    f.grouping >= 0 and f.grouping < 5 and
    f.range >= 0 and f.range < 3 and
    f.granularity >= 0 and f.granularity < 4

  var live: FilterPrefs
  var windowOpen: bool
  var windowFilters: FilterPrefs
  var diskPresent: bool
  var diskCorrupt: bool
  var disk: FilterPrefs

  action init = {
    nondet present = oneOf(Set(false, true))
    nondet corrupt = oneOf(Set(false, true))
    nondet g = oneOf(Set(0, 1, 2, 3, 4))
    nondet r = oneOf(Set(0, 1, 2))
    nondet gr = oneOf(Set(0, 1, 2, 3))
    nondet sf = oneOf(Set(false, true))
    val saved = { grouping: g, range: r, granularity: gr, sidebarFolded: sf }
    val restored = if (present and not(corrupt)) saved else DEFAULT_PREFS
    all {
      diskPresent' = present,
      diskCorrupt' = corrupt,
      disk' = saved,
      live' = restored,
      windowOpen' = false,
      windowFilters' = restored,
    }
  }

  action openWindow = all {
    not(windowOpen),
    windowOpen' = true,
    windowFilters' = live,
    live' = live,
    diskPresent' = diskPresent,
    diskCorrupt' = diskCorrupt,
    disk' = disk,
  }

  action closeWindow = all {
    windowOpen,
    windowOpen' = false,
    windowFilters' = windowFilters,
    live' = live,
    diskPresent' = diskPresent,
    diskCorrupt' = diskCorrupt,
    disk' = disk,
  }

  action applyEdit(target: FilterPrefs, saveOk: bool): bool = all {
    windowOpen,
    isValid(target),
    live' = target,
    windowFilters' = target,
    windowOpen' = true,
    // Atomic save: on failure, the prior disk record stays untouched.
    diskPresent' = if (saveOk) true else diskPresent,
    diskCorrupt' = if (saveOk) false else diskCorrupt,
    disk' = if (saveOk) target else disk,
  }

  action setGrouping = {
    nondet g = oneOf(Set(0, 1, 2, 3, 4))
    nondet ok = oneOf(Set(false, true))
    applyEdit({ ...live, grouping: g }, ok)
  }

  action setRange = {
    nondet r = oneOf(Set(0, 1, 2))
    nondet ok = oneOf(Set(false, true))
    applyEdit({ ...live, range: r }, ok)
  }

  action setGranularity = {
    nondet gr = oneOf(Set(0, 1, 2, 3))
    nondet ok = oneOf(Set(false, true))
    applyEdit({ ...live, granularity: gr }, ok)
  }

  action toggleSidebar = {
    nondet ok = oneOf(Set(false, true))
    applyEdit({ ...live, sidebarFolded: not(live.sidebarFolded) }, ok)
  }

  action restartApp = {
    val restored = if (diskPresent and not(diskCorrupt)) disk else DEFAULT_PREFS
    all {
      live' = restored,
      windowOpen' = false,
      windowFilters' = restored,
      diskPresent' = diskPresent,
      diskCorrupt' = diskCorrupt,
      disk' = disk,
    }
  }

  action step = any {
    openWindow,
    closeWindow,
    setGrouping,
    setRange,
    setGranularity,
    toggleSidebar,
    restartApp,
  }

  // Invariants
  val inv_valid = isValid(live) and isValid(windowFilters) and isValid(disk)
  val inv_window_matches_live = windowOpen implies (windowFilters == live)
  val inv_clean_disk_valid = (diskPresent and not(diskCorrupt)) implies isValid(disk)
  val inv = inv_valid and inv_window_matches_live and inv_clean_disk_valid
}
