module budget {
  // Sets contain production chart bit positions; 99 represents all other vendors.
  val charts = Set(0, 1, 12)
  val vendors = Set(1, 12, 99)
  var pie: Set[int]
  var ratio: Set[int]
  var menu: Set[int]
  var costOnly: bool
  var op: str
  var input: int
  var outcome: str
  var transitionSafe: bool

  pure def flip(s: Set[int], b: int): Set[int] =
    if (s.contains(b)) s.exclude(Set(b)) else s.union(Set(b))

  action init = all {
    pie' = Set(0), ratio' = Set(0), menu' = vendors, costOnly' = false,
    op' = "init", input' = 0, outcome' = "init", transitionSafe' = true
  }

  // IDs are the actual Settings controls: Claude 5h 2-4, credit 8-10,
  // All/None 35/36 and Budget 37/38.
  action press(id: int): bool = {
    val bit = if (Set(2, 3, 4).contains(id)) 1 else if (Set(8, 9, 10).contains(id)) 12 else 0
    val icon = Set(3, 9, 37).contains(id)
    val percent = Set(4, 10, 38).contains(id)
    val menuCell = Set(2, 8).contains(id)
    val blocked = icon and pie == Set(bit)
    val nextPie = if (icon and not(blocked)) flip(pie, bit) else pie
    val budgetOn = ratio.contains(0) and not(costOnly)
    val nextRatio = if (id == 38) {
      if (budgetOn) ratio.exclude(Set(0)) else ratio.union(Set(0))
    } else if (percent) flip(ratio, bit) else ratio
    val nextCost = if (id == 38) budgetOn else costOnly
    val nextMenu = if (id == 35) vendors else if (id == 36) Set() else if (menuCell) flip(menu, bit) else menu
    all {
      pie' = nextPie, ratio' = nextRatio, costOnly' = nextCost, menu' = nextMenu,
      op' = "press", input' = id, outcome' = if (blocked) "blocked" else "applied",
      transitionSafe' = all {
        not(blocked) or (nextPie == pie and nextRatio == ratio and nextCost == costOnly and nextMenu == menu),
        not(icon) or (nextRatio == ratio and nextCost == costOnly and nextMenu == menu),
        not(percent) or (nextPie == pie and nextMenu == menu),
        id != 38 or (nextRatio.contains(0) == not(budgetOn) and nextCost == budgetOn),
        not(menuCell or id == 35 or id == 36) or (nextPie == pie and nextRatio == ratio and nextCost == costOnly)
      }
    }
  }
  action step = {
    nondet id = Set(2, 3, 4, 8, 9, 10, 35, 36, 37, 38).oneOf()
    press(id)
  }
  val safe = pie != Set() and pie.subseteq(charts) and ratio.subseteq(charts) and menu.subseteq(vendors) and transitionSafe
}

module budget_bounded {
  import budget.* from "./budget"
  var depth: int
  action boundedInit = all { init, depth' = 0 }
  action boundedStep = all { depth < 8, step, depth' = depth + 1 }
  val boundedSafe = safe and depth >= 0 and depth <= 8
}
