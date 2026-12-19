package main

import p ".."
import q "../../../../vendor/raven/quint-odin"
import "core:os"
import "core:fmt"

State :: struct {pan: p.State, pos,period,page_delta: i64, started: bool}

act :: proc(s: ^State, row: q.Row) -> bool {
	x,a := q.integer(row["x"])
	y,b := q.integer(row["y"])
	shift,c := row["shift"].(bool)
	op,_ := row["op"].(string)
	if !a || !b || !c || x < -100000 || x > 100000 || y < -100000 || y > 100000 {return false}
	if !s.started {
		s^ = {pos=25600,started=true}
		return op=="init" && x==0 && y==0 && !shift
	}
	k: p.Action
	switch op {
	case "down": k = .Down
	case "drag": k = .Drag
	case "wheel": k = .Wheel
	case "up": k = .Up
	case "cancel": k = .Cancel
	case: return false
	}
	before := s.pos
	s.pos,s.period = p.step(&s.pan,s.pos,25600,k,x,y,shift)
	s.page_delta = p.page_delta(before,s.pos,y) if k == .Wheel else 0
	return true
}

matches :: proc(s: ^State,row: q.Row) -> bool {
	pos,a := q.integer(row["pos"])
	last,b := q.integer(row["last"])
	edge,c := q.integer(row["edge"])
	period,d := q.integer(row["period"])
	held,e := row["held"].(bool)
	page,f := q.integer(row["pageDelta"])
	return f && s.page_delta == page && a && b && c && d && e && s.pos==pos && s.period==period &&
	       s.pan.held==held && s.pan.last==last && s.pan.edge==edge
}

main :: proc() {
	if len(os.args)<2 {os.exit(2)}
	model := q.Model(State){selector="op",matches=matches}
	model.actions = make(type_of(model.actions))
	defer delete(model.actions)
	for op in ([6]string{"init","down","drag","up","cancel","wheel"}) {model.actions[op]=act}
	for file in os.args[1:] {
		s: State
		if !q.replay(model,&s,file) {os.exit(1)}
	}
	fmt.println("Replayed",len(os.args)-1,"traces")
}
