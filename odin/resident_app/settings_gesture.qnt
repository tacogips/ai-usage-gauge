module settings_gesture {
  // Event order matches the native window's Enter, Leave, Move, Down, Drag, Up.
  var held: int
  var activated: int
  var event: int
  var target: int
  var prior: int

  action init = all {
    held' = 0, activated' = 0, event' = 0, target' = 0, prior' = 0
  }

  action send(e: int, t: int): bool = all {
    prior' = held, event' = e, target' = t,
    held' = if (e == 3) t else if (e == 1 or e == 5 or held != t) 0 else held,
    activated' = if (e == 5 and held == t) t else 0
  }

  action step = {
    nondet e = 0.to(5).oneOf()
    nondet t = 0.to(10).oneOf()
    send(e, t)
  }

  val safe = all {
    (activated != 0) == (event == 5 and target != 0 and prior == target),
    activated == 0 or activated == target,
    (event != 1 and event != 5) or held == 0,
    held == 0 or held == target,
    held == 0 or prior == held or event == 3
  }

  run activateTest = init.then(send(3, 3)).then(send(5, 3)).expect(activated == 3)
  run cancelTest = init.then(send(3, 7)).then(send(4, 0)).then(send(5, 7)).expect(activated == 0)
  run leaveTest = init.then(send(3, 1)).then(send(1, 1)).then(send(5, 1)).expect(activated == 0)
  run repeatedTest = init.then(send(3, 2)).then(send(5, 2)).then(send(5, 2)).expect(activated == 0)
}
