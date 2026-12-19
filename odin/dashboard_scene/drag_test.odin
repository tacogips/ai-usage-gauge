#+test
package dashboard_scene

import "core:testing"
import dst "state"
import po "panel_order"

label_y :: proc(s: ^Scene, name: string) -> i64 {
	for l in view(s).labels {
		if l.text == name {return l.cell.y}
	}
	return -1
}

@(test)
resident_panel_drag :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s,960,720,1,context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	input := fixture_input(f)
	input.subscriptions = {count=2,items={0={0,61,-1,false},1={1,80,47,false}}}
	testing.expect_value(t, replace_source(&s,input), Error.None)
	_, activation := on_active(&s,true)
	testing.expect_value(t, activation, Error.None)
	testing.expect(t, label_y(&s,"Overview") == 84)
	testing.expect(t, label_y(&s,"Subscription Usage") == 338)
	testing.expect(t, label_y(&s,"Claude Code") > 330 && label_y(&s,"61%") > 330)
	testing.expect(t, label_y(&s,"Codex") > 330 && label_y(&s,"47%") > 330)
	pointer :: proc(t: ^testing.T, s: ^Scene, k: dst.Pointer_Kind, y: f64) {
		o,e := on_pointer(s,k,450,y)
		testing.expect_value(t,e,Error.None)
		testing.expect_value(t,o.reject,dst.Reject.None)
	}
	before := observe(&s).state.generation
	pointer(t,&s,.Down,350)
	pointer(t,&s,.Drag,100)
	testing.expect_value(t, label_y(&s,"Overview"),i64(84))
	pointer(t,&s,.Up,100)
	testing.expect_value(t, observe(&s).state.generation,before+1)
	testing.expect_value(t, label_y(&s,"Subscription Usage"),i64(82))
	testing.expect(t, label_y(&s,"Overview") > 240)
	testing.expect(t, label_y(&s,"61%") > 74 && label_y(&s,"61%") < 244)
	testing.expect(t, label_y(&s,"47%") > 74 && label_y(&s,"47%") < 244)
	order := observe(&s).state.order
	testing.expect(t, po.valid(order) && order[0] == .Subscription)
	pointer(t,&s,.Down,90)
	pointer(t,&s,.Drag,270)
	pointer(t,&s,.Leave,270)
	pointer(t,&s,.Up,270)
	testing.expect_value(t,observe(&s).state.order,order)
	pointer(t,&s,.Down,90)
	pointer(t,&s,.Drag,270)
	testing.expect_value(t, replace_source(&s,input), Error.None)
	pointer(t,&s,.Up,270)
	testing.expect_value(t,observe(&s).state.order,order)
	testing.expect_value(t,observe(&s).state.drag,po.Gesture{})
}

@(test)
quota_domain :: proc(t: ^testing.T) {
	for w in i16(-1)..=100 {
		for h in i16(-1)..=100 {
			v := quota_primary(w,h)
			testing.expect(t, v == w || v == h)
			testing.expect(t, (v == -1) == (w == -1 && h == -1))
			testing.expect(t, (w < 0 || v <= w) && (h < 0 || v <= h))
		}
	}
}
