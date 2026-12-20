module usage {
  var row: int
  var col: int
  var selected: Set[int]
  action init = all {row' = 0, col' = 0, selected' = Set()}
  action toggle(r: int, c: int): bool = {
    val cell = 2 + 3*r + c
    all {
      row' = r, col' = c,
      selected' = if (selected.contains(cell)) selected.exclude(Set(cell)) else selected.union(Set(cell))
    }
  }
  action step = {
    nondet r = 0.to(8).oneOf()
    nondet c = 0.to(2).oneOf()
    toggle(r,c)
  }
  val safe = selected.subseteq(2.to(28))
  run independenceTest = init.then(toggle(0,0)).then(toggle(0,1)).then(toggle(8,2))
    .then(toggle(0,0)).expect(selected == Set(3,28))
}
