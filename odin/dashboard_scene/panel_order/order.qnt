module order {
  var rows: List[List[int]]
  var held: int
  var over: int
  var moved: bool
  var op: str
  var hit: int
  var zone: int
  var hidden: int // 0 = every panel shown, else the hidden panel id

  action init = all {
    rows' = [[1],[2],[3],[4],[5]], held' = 0, over' = 0, moved' = false, op' = "init", hit' = 0, zone' = 0, hidden' = 0
  }

  // A row that pairs the target with a hidden panel is not a visible row:
  // split it so the target is a single, as layout_compute shows it.
  pure def split_hidden(xs: List[List[int]], p: int, q: int, h: int): List[List[int]] =
    xs.foldl([], (acc,row) =>
      if (h != 0 and row.length() == 2 and row.nth(0) != p and row.nth(1) != p
          and (row.nth(0) == h or row.nth(1) == h) and (row.nth(0) == q or row.nth(1) == q))
        acc.append([row.nth(0)]).append([row.nth(1)])
      else acc.append(row))

  // 0 before, 1 after, 2 left, 3 right. Remove first, then insert.
  pure def drop(xs0: List[List[int]], p: int, q: int, side: int, h: int): List[List[int]] =
    split_hidden(xs0, p, q, h).foldl([], (acc,row) => {
      val rest = row.foldl([], (keep,x) => if (x == p) keep else keep.append(x))
      if (rest.length() == 0) acc
      else if (not(rest.indices().exists(i => rest.nth(i) == q))) acc.append(rest)
      else if (side == 2 and rest.length() == 1) acc.append([p,q])
      else if (side == 3 and rest.length() == 1) acc.append([q,p])
      else if (side == 0 or side == 2) acc.append([p]).append(rest)
      else acc.append(rest).append([p])
    })

  action send(kind: str, id: int, side: int): bool = {
    val drag = kind == "drag" and held != 0
    val dropping = kind == "up" and moved and id != 0 and id != held
    all {
      op' = kind, hit' = id, zone' = side,
      rows' = if (dropping) drop(rows,held,id,side,hidden) else rows,
      hidden' = hidden,
      held' = if (kind == "down") id else if (drag or kind == "scroll") held else 0,
      moved' = (drag or (kind == "scroll" and moved)),
      over' = if (drag) id else 0
    }
  }
  // The panel disappears from layout (no subscriptions). Gestures in flight
  // survive; the hidden panel can no longer be hit.
  action hide = all {
    op' = "hide", hit' = 0, zone' = 0, hidden' = 2,
    rows' = rows, held' = held, over' = over, moved' = moved
  }
  action step = {
    nondet k = Set("down","drag","up","cancel","restart","scroll","hide").oneOf()
    nondet i = 0.to(5).oneOf()
    nondet z = 0.to(3).oneOf()
    if (k == "hide") hide
    else if (i == hidden and hidden != 0) send(k,0,z)
    else send(k,i,z)
  }
  val panels = rows.foldl([], (acc,row) => acc.concat(row))
  val safe = panels.length() == 5 and panels.indices().map(i => panels.nth(i)) == 1.to(5)
    and rows.indices().forall(i => 1.to(2).contains(rows.nth(i).length()))
    and (moved implies held != 0)
  run systemTest = init.then(send("down",5,0)).then(send("drag",1,0)).then(send("up",1,0))
    .expect(rows == [[5],[1],[2],[3],[4]] and safe)
  run scrollTest = init.then(send("down",1,0)).then(send("drag",2,0))
    .then(send("scroll",0,0)).expect(held == 1 and moved and over == 0 and safe)
    .then(send("up",2,1)).expect(rows == [[2],[1],[3],[4],[5]] and safe)
  run forwardTest = init.then(send("down",1,0)).then(send("drag",3,1)).then(send("up",3,1))
    .expect(rows == [[2],[3],[1],[4],[5]] and safe)
  run backwardTest = init.then(send("down",4,0)).then(send("drag",1,0)).then(send("up",1,0))
    .expect(rows == [[4],[1],[2],[3],[5]] and safe)
  run cancelTest = init.then(send("down",2,0)).then(send("drag",1,2)).then(send("cancel",0,0)).then(send("up",1,2))
    .expect(rows == [[1],[2],[3],[4],[5]] and safe)
  run restartTest = init.then(send("down",2,0)).then(send("drag",1,2)).then(send("up",1,2))
    .then(send("down",3,0)).then(send("drag",2,0)).then(send("restart",0,0)).then(send("up",2,0))
    .expect(rows == [[2,1],[3],[4],[5]] and held == 0 and not(moved) and safe)
  run twoPairsTest = init.then(send("down",2,0)).then(send("drag",1,3)).then(send("up",1,3))
    .then(send("down",4,0)).then(send("drag",3,2)).then(send("up",3,2))
    .expect(rows == [[1,2],[4,3],[5]] and safe)
    .then(send("down",3,0)).then(send("drag",2,3)).then(send("up",2,3))
    .expect(rows == [[1,2],[3],[4],[5]] and safe)
    .then(send("down",1,0)).then(send("drag",2,3)).then(send("up",2,3))
    .expect(rows == [[2,1],[3],[4],[5]] and safe)
  // Subscription is paired with Overview, then hidden: Charts dropped on
  // Overview's left pairs with Overview only, exactly as layout shows it.
  run hiddenPairTest = init.then(send("down",2,0)).then(send("drag",1,3)).then(send("up",1,3))
    .expect(rows == [[1,2],[3],[4],[5]] and safe)
    .then(hide).expect(rows == [[1,2],[3],[4],[5]] and hidden == 2 and safe)
    .then(send("down",3,0)).then(send("drag",1,2)).then(send("up",1,2))
    .expect(rows == [[3,1],[2],[4],[5]] and safe)
  run hiddenAfterTest = init.then(send("down",2,0)).then(send("drag",1,3)).then(send("up",1,3))
    .then(hide)
    .then(send("down",3,0)).then(send("drag",1,1)).then(send("up",1,1))
    .expect(rows == [[1],[3],[2],[4],[5]] and safe)
}
