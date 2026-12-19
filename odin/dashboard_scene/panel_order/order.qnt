module order {
  var rows: List[List[int]]
  var held: int
  var over: int
  var moved: bool
  var op: str
  var hit: int
  var zone: int

  action init = all {
    rows' = [[1],[2],[3],[4]], held' = 0, over' = 0, moved' = false, op' = "init", hit' = 0, zone' = 0
  }

  // 0 before, 1 after, 2 left, 3 right. Remove first, then insert.
  pure def drop(xs: List[List[int]], p: int, q: int, side: int): List[List[int]] =
    xs.foldl([], (acc,row) => {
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
      rows' = if (dropping) drop(rows,held,id,side) else rows,
      held' = if (kind == "down") id else if (drag or kind == "scroll") held else 0,
      moved' = (drag or (kind == "scroll" and moved)),
      over' = if (drag) id else 0
    }
  }
  action step = {
    nondet k = Set("down","drag","up","cancel","restart","scroll").oneOf()
    nondet i = 0.to(4).oneOf()
    nondet z = 0.to(3).oneOf()
    send(k,i,z)
  }
  val panels = rows.foldl([], (acc,row) => acc.concat(row))
  val safe = panels.length() == 4 and panels.indices().map(i => panels.nth(i)) == 1.to(4)
    and rows.indices().forall(i => 1.to(2).contains(rows.nth(i).length()))
    and (moved implies held != 0)
  run scrollTest = init.then(send("down",1,0)).then(send("drag",2,0))
    .then(send("scroll",0,0)).expect(held == 1 and moved and over == 0 and safe)
    .then(send("up",2,1)).expect(rows == [[2],[1],[3],[4]] and safe)
  run forwardTest = init.then(send("down",1,0)).then(send("drag",3,1)).then(send("up",3,1))
    .expect(rows == [[2],[3],[1],[4]] and safe)
  run backwardTest = init.then(send("down",4,0)).then(send("drag",1,0)).then(send("up",1,0))
    .expect(rows == [[4],[1],[2],[3]] and safe)
  run cancelTest = init.then(send("down",2,0)).then(send("drag",1,2)).then(send("cancel",0,0)).then(send("up",1,2))
    .expect(rows == [[1],[2],[3],[4]] and safe)
  run restartTest = init.then(send("down",2,0)).then(send("drag",1,2)).then(send("up",1,2))
    .then(send("down",3,0)).then(send("drag",2,0)).then(send("restart",0,0)).then(send("up",2,0))
    .expect(rows == [[2,1],[3],[4]] and held == 0 and not(moved) and safe)
  run twoPairsTest = init.then(send("down",2,0)).then(send("drag",1,3)).then(send("up",1,3))
    .then(send("down",4,0)).then(send("drag",3,2)).then(send("up",3,2))
    .expect(rows == [[1,2],[4,3]] and safe)
    .then(send("down",3,0)).then(send("drag",2,3)).then(send("up",2,3))
    .expect(rows == [[1,2],[3],[4]] and safe)
    .then(send("down",1,0)).then(send("drag",2,3)).then(send("up",2,3))
    .expect(rows == [[2,1],[3],[4]] and safe)
}
