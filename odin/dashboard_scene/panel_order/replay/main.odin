package main

import po ".."
import dst "../../state"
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
	case "scroll": a = .Scroll
	case "cancel": a = .Cancel
	case: return false
	}
	side,ok := q.integer(row["zone"])
	if !ok || side < 0 || side > 3 {return false}
	po.step(&s.order,&s.gesture,a,po.Panel(n),po.Side(side))
	return true
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	held, h := q.integer(row["held"])
	over, o := q.integer(row["over"])
	moved, m := row["moved"].(bool)
	rows, ok := row["rows"].(json.Array)
	if !ok || len(rows) < 2 || len(rows) > 4 || !h || !o || !m || held != i64(s.gesture.source) ||
	   over != i64(s.gesture.over) || moved != s.gesture.dragged {return false}
	if s.order != {} && !po.valid(s.order) {return false}
	order := po.resolve(s.order)
	i := 0
	for entry in rows {
		items,found := entry.(json.Array)
		if !found || len(items) < 1 || len(items) > 2 {return false}
		for item,j in items {
			v, got := q.integer(item)
			if !got || i >= 4 || v != i64(order.items[i]) ||
			   (order.items[i] in order.left) != (j+1 < len(items)) {return false}
			i += 1
		}
	}
	if i != 4 {return false}
	// Replay every model state against the layout and the real header picker.
	for w in ([11]i64{320,575,576,619,620,739,740,825,826,870,960}) {
		l, laid_out := dst.layout_compute(w,720,2,true,5,order)
		if !laid_out || l.card_w < 250 || l.sub_width < 250 {return false}
		for id,j in order.items {
			r := l.sections[id]
			hit,_ := dst.panel_hit(l,r.x+r.w-25,r.y+24,true,.None)
			if hit != id || r.x < 0 || r.x+r.w > w || r.y+r.h > l.content_h {return false}
			if j > 0 {
				prev := order.items[j-1]
				paired := prev in order.left && ((620 <= w && w < 740) || w >= 870)
				if paired != (l.sections[prev].y == r.y) || l.sections[prev].y > r.y {return false}
			}
		}
	}
	return true
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	model := q.Model(State){selector="op",matches=matches}
	model.actions = make(type_of(model.actions))
	defer delete(model.actions)
	for op in ([7]string{"init","down","drag","up","cancel","restart","scroll"}) {model.actions[op] = act}
	for file in os.args[1:] {
		s: State
		if !q.replay(model,&s,file) {os.exit(1)}
	}
	fmt.println("Replayed",len(os.args)-1,"traces")
}
