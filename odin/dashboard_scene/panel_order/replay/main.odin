package main

import po ".."
import q "../../../../vendor/raven/quint-odin"
import "core:encoding/json"
import "core:fmt"
import "core:os"

State :: struct { order: po.Order, gesture: po.Gesture }
act :: proc(s: ^State, row: q.Row) -> bool {
	n, valid := q.integer(row["hit"])
	if !valid || n < 0 || n > 4 {return false}
	op, _ := row["op"].(string)
	a: po.Action
	switch op {
	case "init": s^ = {}; return n == 0
	case "restart":
		bytes, saved := po.encode(po.resolve(s.order))
		if !saved {return false}
		o, loaded := po.decode(bytes[:])
		s^ = {order=o}
		return loaded
	case "down": a = .Down
	case "drag": a = .Drag
	case "up": a = .Up
	case "cancel": a = .Cancel
	case: return false
	}
	po.step(&s.order,&s.gesture,a,po.Panel(n))
	return true
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	held, h := q.integer(row["held"])
	over, o := q.integer(row["over"])
	moved, m := row["moved"].(bool)
	items, ok := row["panels"].(json.Array)
	if !ok || len(items) != 4 || !h || !o || !m || held != i64(s.gesture.source) ||
	   over != i64(s.gesture.over) || moved != s.gesture.dragged {return false}
	if s.order != {} && !po.valid(s.order) {return false}
	for p,i in po.resolve(s.order) {
		v, got := q.integer(items[i])
		if !got || v != i64(p) {return false}
	}
	return true
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	model := q.Model(State){selector="op",matches=matches}
	model.actions = make(type_of(model.actions))
	defer delete(model.actions)
	for op in ([6]string{"init","down","drag","up","cancel","restart"}) {model.actions[op] = act}
	for file in os.args[1:] {
		s: State
		if !q.replay(model,&s,file) {os.exit(1)}
	}
	fmt.println("Replayed",len(os.args)-1,"traces")
}
