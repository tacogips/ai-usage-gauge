module surface {
  // 960 x 720 resident dashboard. Inputs are logical points, never panel IDs.
  var op: str
  var x: int
  var y: int
  var active: bool
  var captured: bool
  var dragging: bool
  var first: bool
  var rings: List[int]

  action init = all {
    op' = "init", x' = 0, y' = 0, captured' = false, dragging' = false,
    active' = true, first' = false, rings' = [25,61,47,59,25,75]
  }
  action input(k: str, px: int, py: int): bool = {
    val grab = px >= 266 and px < 944 and
      (if (first) py >= 74 and py < 116 else py >= 330 and py < 372)
    val after = px >= 266 and px < 944 and py >= 472 and py < 514
    val before = px >= 266 and px < 944 and py >= 60 and py < 127
    val keep = k == "leave" or k == "enter" or k == "drag" or k == "focus" or k == "metrics"
    all {
      active' = if (k == "blur") false else (active or k == "focus"),
      op' = k, x' = px, y' = py, rings' = rings,
      captured' = if (k == "down") grab else captured and keep,
      dragging' = (captured and keep and (dragging or k == "drag")),
      first' = (if (dragging and k == "up") (if (first) not(after) else before) else first)
    }
  }
  run surfaceTest = init.then(input("blur",0,0))
    .then(input("down",920,354)).expect(captured and not(active))
    .then(input("focus",0,0)).then(input("drag",920,94))
    .then(input("blur",0,0)).expect(not(captured) and not(dragging))
    .then(input("up",920,94)).expect(not(first))
    .then(input("down",920,354))
    .then(input("focus",0,0)).then(input("drag",920,94))
    .then(input("metrics",0,0)).expect(captured and dragging)
    .then(input("up",920,59)).expect(not(first) and not(captured))
    .then(input("down",920,354)).then(input("drag",920,94))
    .then(input("leave",970,94)).expect(captured and dragging)
    .then(input("up",970,94)).expect(not(first) and not(captured))
    .then(input("down",920,354)).then(input("drag",920,94))
    .then(input("leave",970,94)).then(input("drag",1100,100))
    .then(input("enter",954,90)).expect(captured and dragging)
    .then(input("drag",920,67)).then(input("up",920,67))
    .expect(first and not(captured))
    .then(input("down",920,98)).then(input("drag",920,496))
    .expect(first and dragging).then(input("up",920,496))
    .expect(not(first) and not(captured))
    .then(input("down",920,354)).then(input("drag",920,94))
    .then(input("up",920,94)).expect(first and not(captured))
}
