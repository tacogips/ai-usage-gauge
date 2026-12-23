module pan {
  var pos: int
  var pageDelta: int
  var held: bool
  var last: int
  var edge: int
  var period: int
  var op: str
  var x: int
  var y: int
  var shift: bool
  pure val limit = 100*256
  pure def bound(v: int): int = if (v < 0) 0 else if (v > limit) limit else v

  action init = all {
    pos'=limit, pageDelta'=0, held'=false, last'=0, edge'=0, period'=0,
    op'="init", x'=0, y'=0, shift'=false
  }
  action send(k: str, a: int, b: int, sh: bool): bool = {
    val drag = held and k == "drag"
    val drop = k == "up" or k == "cancel"
    val dx = if (a != 0 or not(sh)) a else b
    val consumed = k=="wheel" and not(held) and
      ((dx > 0 and pos > 0) or (dx < 0 and pos < limit))
    val delta = last-a
    val raw = if (not(drag)) 0
      else if (pos <= 128 and delta < 0) (if (edge < 0) edge else 0) + delta
      else if (pos >= limit-128 and delta > 0) (if (edge > 0) edge else 0) + delta
      else 0
    val dir = if (raw <= -20480) -1 else if (raw >= 20480) 1 else 0
    all {
      pageDelta'=if (k=="wheel" and not(consumed)) b else 0,
      op'=k, x'=a, y'=b, shift'=sh,
      held'=(not(drop) and (held or k=="down")),
      last'=if (drop) 0 else if (drag or k=="down") a else last,
      edge'=if (k=="wheel") edge else if (dir!=0) 0 else raw,
      period'=dir,
      pos'=if (drag) bound(pos+delta) else if (k=="wheel" and not(held)) bound(pos-dx) else pos
    }
  }
  action step = {
    nondet k = Set("down","drag","up","cancel","wheel").oneOf()
    nondet a = Set(-40000,-20480,-128,0,1,129,20479,20480,40000).oneOf()
    nondet b = Set(-2560,0,2560).oneOf()
    nondet sh = Set(true,false).oneOf()
    send(k,a,b,sh)
  }
  val safe = (pageDelta==0 or (op=="wheel" and pageDelta==y)) and pos >= 0 and pos <= limit and edge > -20480 and edge < 20480
    and (held or (last == 0 and edge == 0)) and (period == 0 or (held and op=="drag" and edge==0))

  run clickTest = init.then(send("down",120,0,false))
    .expect(held and last==120 and pos==limit and period==0)
    .then(send("drag",120,0,false)).expect(held and pos==limit and period==0 and edge==0)
    .then(send("up",120,0,false))
    .expect(not(held) and last==0 and edge==0 and pos==limit and period==0)
    .then(send("wheel",0,2560,true)).expect(pos==23040 and pageDelta==0 and not(held))
    .then(send("down",400,0,false)).then(send("up",400,0,false))
    .expect(not(held) and pos==23040 and period==0 and edge==0)
    .then(send("wheel",0,-512,false)).expect(pos==23040 and pageDelta == -512)
    .then(send("wheel",-512,128,true)).expect(pos==23552 and pageDelta==0)
  run edgeClickTest = init.then(send("down",120,0,false)).then(send("up",120,0,false))
    .then(send("wheel",-1,512,false)).expect(pos==limit and pageDelta==512)
    .then(send("wheel",1,512,false)).expect(pos==limit-1 and pageDelta==0)
    .then(send("wheel",40000,0,false)).expect(pos==0)
    .then(send("down",90,0,false)).then(send("up",90,0,false))
    .then(send("wheel",0,1,true)).expect(pos==0 and pageDelta==1)
    .then(send("wheel",0,-1,true)).expect(pos==1 and pageDelta==0 and not(held) and period==0)
  run wheelTest = init.then(send("wheel",0,2560,false)).expect(pos==limit and pageDelta==2560)
    .then(send("wheel",0,2560,true)).expect(pos==23040)
    .then(send("wheel",512,-2560,true)).expect(pos==22528 and pageDelta==0)
    .then(send("wheel",40000,2560,false)).expect(pos==0 and pageDelta==0)
    .then(send("wheel",1,-2560,false)).expect(pos==0 and pageDelta == -2560)
    .then(send("wheel",-40000,2560,false)).expect(pos==limit and pageDelta==0)
    .then(send("wheel",-1,2560,false)).expect(pos==limit and pageDelta==2560)
  run leftTest = init.then(send("down",0,0,false)).then(send("drag",30000,0,false))
    .expect(pos==0 and edge==0).then(send("drag",50479,0,false)).expect(period==0)
    .then(send("drag",50480,0,false)).expect(period == -1 and edge==0)
  run rightTest = init.then(send("down",0,0,false)).then(send("drag",-20480,0,false))
    .expect(period==1 and edge==0).then(send("cancel",0,0,false)).expect(not(held))
  run captureTest = init.then(send("down",0,0,false)).then(send("wheel",256,-2560,false))
    .expect(pos==limit and held and pageDelta == -2560).then(send("drag",2560,0,false)).expect(pos==23040)
    .then(send("up",0,0,false)).then(send("drag",0,0,false)).expect(pos==23040)
}
