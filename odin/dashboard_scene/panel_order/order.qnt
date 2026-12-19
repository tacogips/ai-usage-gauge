module order {
  var panels: List[int]
  var held: int
  var over: int
  var moved: bool
  var op: str
  var hit: int

  action init = all {
    panels' = [1,2,3,4], held' = 0, over' = 0, moved' = false, op' = "init", hit' = 0
  }

  pure def move(xs: List[int], p: int, q: int): List[int] = {
    val k = 0.to(3).filter(i => xs.nth(i) == q).fold(0,(a,b) => a+b)
    val rest = xs.foldl([], (acc,x) => if (x == p) acc else acc.append(x))
    rest.slice(0,k).append(p).concat(rest.slice(k,3))
  }
  action send(kind: str, id: int): bool = {
    val drag = kind == "drag" and held != 0
    val dropping = kind == "up" and moved and id != 0 and id != held
    all {
      op' = kind, hit' = id,
      panels' = if (dropping) move(panels,held,id) else panels,
      held' = if (kind == "down") id else if (drag) held else 0,
      moved' = drag,
      over' = if (drag) id else 0
    }
  }
  action step = {
    nondet k = Set("down","drag","up","cancel","restart").oneOf()
    nondet i = 0.to(4).oneOf()
    send(k,i)
  }
  val safe = panels.length() == 4 and panels.indices().map(i => panels.nth(i)) == 1.to(4)
    and (moved implies held != 0)
  run forwardTest = init.then(send("down",1)).then(send("drag",3)).then(send("up",3))
    .expect(panels == [2,3,1,4] and safe)
  run backwardTest = init.then(send("down",4)).then(send("drag",1)).then(send("up",1))
    .expect(panels == [4,1,2,3] and safe)
  run cancelTest = init.then(send("down",2)).then(send("drag",1)).then(send("cancel",0)).then(send("up",1))
    .expect(panels == [1,2,3,4] and safe)
  run restartTest = init.then(send("down",2)).then(send("drag",1)).then(send("up",1))
    .then(send("down",3)).then(send("drag",2)).then(send("restart",0)).then(send("up",2))
    .expect(panels == [2,1,3,4] and held == 0 and not(moved) and safe)
}
