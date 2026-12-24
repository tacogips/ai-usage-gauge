// Quint state machine for Dashboard Filter Persistence (`dashboard-filters-v1`)
// and the saved view (`dashboard-view-v1`: provider key and collapsed panels).
// Models live edits, atomic disk persistence of the two records independently,
// window close/reopen, source replacement and app restart.
module filter_prefs {
  type FilterPrefs = {
    grouping: int,       // 0 = Agents, 1 = Models, 2 = Machines, 3 = Directories, 4 = Efforts
    range: int,          // 0 = Today, 1 = Days7, 2 = Days30
    granularity: int,    // 0 = Daily, 1 = Min15, 2 = Hourly, 3 = Hour6
    sidebarFolded: bool
  }

  // key 0 means All; 1..3 name providers of the grouping's catalog.
  type ViewPrefs = { grouping: int, collapsed: Set[int], key: int }

  pure val DEFAULT_PREFS: FilterPrefs = {
    grouping: 0,
    range: 1,
    granularity: 0,
    sidebarFolded: false
  }

  pure val KEYS = Set(1, 2, 3)
  pure val PANELS = Set(0, 1, 2, 3)
  pure val DEFAULT_VIEW: ViewPrefs = { grouping: 0, collapsed: Set(), key: 0 }

  pure def isValid(f: FilterPrefs): bool =
    f.grouping >= 0 and f.grouping < 5 and
    f.range >= 0 and f.range < 3 and
    f.granularity >= 0 and f.granularity < 4

  // A key belongs to one grouping.
  pure def normalize(v: ViewPrefs, grouping: int): ViewPrefs =
    if (v.grouping == grouping) v
    else { grouping: grouping, collapsed: v.collapsed, key: 0 }

  pure def restoreSelected(v: ViewPrefs, catalog: Set[int]): int =
    if (catalog.contains(v.key)) v.key else 0

  var live: FilterPrefs
  var windowOpen: bool
  var windowFilters: FilterPrefs
  var diskPresent: bool
  var diskCorrupt: bool
  var disk: FilterPrefs
  var viewLive: ViewPrefs
  var viewDisk: ViewPrefs
  var viewDiskPresent: bool
  var viewDiskCorrupt: bool
  var catalog: Set[int]
  var selected: int

  action init = {
    nondet present = oneOf(Set(false, true))
    nondet corrupt = oneOf(Set(false, true))
    nondet g = oneOf(Set(0, 1, 2, 3, 4))
    nondet r = oneOf(Set(0, 1, 2))
    nondet gr = oneOf(Set(0, 1, 2, 3))
    nondet sf = oneOf(Set(false, true))
    nondet vPresent = oneOf(Set(false, true))
    nondet vCorrupt = oneOf(Set(false, true))
    nondet vg = oneOf(Set(0, 1, 2, 3, 4))
    nondet vk = oneOf(Set(0, 1, 2, 3))
    nondet vc = oneOf(PANELS.powerset())
    nondet cat = oneOf(KEYS.powerset())
    val saved = { grouping: g, range: r, granularity: gr, sidebarFolded: sf }
    val restored = if (present and not(corrupt)) saved else DEFAULT_PREFS
    val savedView = { grouping: vg, collapsed: vc, key: vk }
    val restoredView = if (vPresent and not(vCorrupt)) savedView else DEFAULT_VIEW
    all {
      diskPresent' = present,
      diskCorrupt' = corrupt,
      disk' = saved,
      live' = restored,
      windowOpen' = false,
      windowFilters' = restored,
      viewLive' = normalize(restoredView, restored.grouping),
      viewDisk' = savedView,
      viewDiskPresent' = vPresent,
      viewDiskCorrupt' = vCorrupt,
      catalog' = cat,
      selected' = 0,
    }
  }

  // Deterministic start used by the directed runs.
  action initFresh = all {
    diskPresent' = false,
    diskCorrupt' = false,
    disk' = DEFAULT_PREFS,
    live' = DEFAULT_PREFS,
    windowOpen' = false,
    windowFilters' = DEFAULT_PREFS,
    viewLive' = DEFAULT_VIEW,
    viewDisk' = DEFAULT_VIEW,
    viewDiskPresent' = false,
    viewDiskCorrupt' = false,
    catalog' = KEYS,
    selected' = 0,
  }

  action keepView = all {
    viewLive' = viewLive,
    viewDisk' = viewDisk,
    viewDiskPresent' = viewDiskPresent,
    viewDiskCorrupt' = viewDiskCorrupt,
  }

  action keepFilters = all {
    live' = live,
    diskPresent' = diskPresent,
    diskCorrupt' = diskCorrupt,
    disk' = disk,
  }

  action openWindow = all {
    not(windowOpen),
    windowOpen' = true,
    windowFilters' = live,
    keepFilters,
    keepView,
    catalog' = catalog,
    selected' = restoreSelected(viewLive, catalog),
  }

  action closeWindow = all {
    windowOpen,
    windowOpen' = false,
    windowFilters' = windowFilters,
    keepFilters,
    keepView,
    catalog' = catalog,
    selected' = 0,
  }

  action saveView(target: ViewPrefs, ok: bool): bool = all {
    viewLive' = target,
    viewDisk' = if (ok) target else viewDisk,
    viewDiskPresent' = if (ok) true else viewDiskPresent,
    viewDiskCorrupt' = if (ok) false else viewDiskCorrupt,
  }

  action saveFilters(target: FilterPrefs, ok: bool): bool = all {
    windowOpen,
    isValid(target),
    live' = target,
    windowFilters' = target,
    windowOpen' = true,
    // Atomic save: on failure, the prior disk record stays untouched.
    diskPresent' = if (ok) true else diskPresent,
    diskCorrupt' = if (ok) false else diskCorrupt,
    disk' = if (ok) target else disk,
  }

  action applyEdit(target: FilterPrefs, saveOk: bool): bool = all {
    saveFilters(target, saveOk),
    keepView,
    catalog' = catalog,
    selected' = selected,
  }

  // The two records are saved independently.
  action setGroupingTo(g: int, okFilter: bool, okView: bool, nextKeys: Set[int]): bool = all {
    g != live.grouping,
    saveFilters({ ...live, grouping: g }, okFilter),
    saveView({ grouping: g, collapsed: viewLive.collapsed, key: 0 }, okView),
    catalog' = nextKeys,
    selected' = 0,
  }

  action setGrouping = {
    nondet g = oneOf(Set(0, 1, 2, 3, 4))
    nondet okFilter = oneOf(Set(false, true))
    nondet okView = oneOf(Set(false, true))
    nondet nextKeys = oneOf(KEYS.powerset())
    setGroupingTo(g, okFilter, okView, nextKeys)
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

  action pressProviderKey(k: int, ok: bool): bool = all {
    windowOpen,
    k == 0 or catalog.contains(k),
    saveView({ grouping: live.grouping, collapsed: viewLive.collapsed, key: k }, ok),
    selected' = k,
    catalog' = catalog,
    windowOpen' = windowOpen,
    windowFilters' = windowFilters,
    keepFilters,
  }

  action pressProvider = {
    nondet k = oneOf(Set(0, 1, 2, 3))
    nondet ok = oneOf(Set(false, true))
    pressProviderKey(k, ok)
  }

  action togglePanel = {
    nondet p = oneOf(PANELS)
    nondet ok = oneOf(Set(false, true))
    val collapsed = if (viewLive.collapsed.contains(p)) viewLive.collapsed.exclude(Set(p))
                    else viewLive.collapsed.union(Set(p))
    all {
      windowOpen,
      saveView({ ...viewLive, collapsed: collapsed }, ok),
      selected' = selected,
      catalog' = catalog,
      windowOpen' = windowOpen,
      windowFilters' = windowFilters,
      keepFilters,
    }
  }

  // A new snapshot keeps the selection by key and never edits the saved one.
  action replaceWith(nextKeys: Set[int]): bool = all {
    catalog' = nextKeys,
    selected' = if (nextKeys.contains(selected)) selected else 0,
    windowOpen' = windowOpen,
    windowFilters' = windowFilters,
    keepFilters,
    keepView,
  }

  action replaceSource = {
    nondet nextKeys = oneOf(KEYS.powerset())
    replaceWith(nextKeys)
  }

  action restartApp = {
    val restored = if (diskPresent and not(diskCorrupt)) disk else DEFAULT_PREFS
    val restoredView = if (viewDiskPresent and not(viewDiskCorrupt)) viewDisk else DEFAULT_VIEW
    all {
      live' = restored,
      windowOpen' = false,
      windowFilters' = restored,
      diskPresent' = diskPresent,
      diskCorrupt' = diskCorrupt,
      disk' = disk,
      viewLive' = normalize(restoredView, restored.grouping),
      viewDisk' = viewDisk,
      viewDiskPresent' = viewDiskPresent,
      viewDiskCorrupt' = viewDiskCorrupt,
      catalog' = catalog,
      selected' = 0,
    }
  }

  action step = any {
    openWindow,
    closeWindow,
    setGrouping,
    setRange,
    setGranularity,
    toggleSidebar,
    pressProvider,
    togglePanel,
    replaceSource,
    restartApp,
  }

  // Invariants
  val inv_valid = isValid(live) and isValid(windowFilters) and isValid(disk)
  val inv_window_matches_live = windowOpen implies (windowFilters == live)
  val inv_clean_disk_valid = (diskPresent and not(diskCorrupt)) implies isValid(disk)
  val inv_selected_exists = selected == 0 or catalog.contains(selected)
  val inv_key_scope = viewLive.grouping == live.grouping
  val inv_selected_is_saved = selected == 0 or selected == viewLive.key
  val inv = inv_valid and inv_window_matches_live and inv_clean_disk_valid and
    inv_selected_exists and inv_key_scope and inv_selected_is_saved

  // The filter record is saved but the view record is not: the old key must
  // not be applied to the new grouping after a restart.
  run partialGroupingSaveRun = initFresh.then(openWindow).then(pressProviderKey(2, true))
    .then(setGroupingTo(1, true, false, KEYS)).then(restartApp).then(openWindow)
    .expect(live.grouping == 1 and viewLive.key == 0 and selected == 0 and inv)
  run missingKeyKeptRun = initFresh.then(openWindow).then(pressProviderKey(2, true))
    .then(replaceWith(Set(1))).then(closeWindow).then(restartApp)
    .expect(viewLive.key == 2 and selected == 0 and inv)
}
