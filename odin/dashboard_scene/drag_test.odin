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
	_, blur := on_active(&s,false)
	testing.expect_value(t,blur,Error.None)
	for y in ([2]f64{330,371.9}) {testing.expect(t,panel_header_at(&s,450,y))}
	for point in ([6][2]f64{{450,329},{450,372},{450,418},{880,34},{70,174},{265,350}}) {
		testing.expect(t,!panel_header_at(&s,point.x,point.y))
	}
	testing.expect(t,!observe(&s).state.active && observe(&s).state.drag.source == .None)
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
	// Actual focus loss and a changed viewport must still cancel capture.
	for resize in ([2]bool{false,true}) {
		pointer(t,&s,.Down,350)
		pointer(t,&s,.Drag,100)
		testing.expect(t,observe(&s).state.drag.dragged)
		if resize {
			_,_ = on_resize(&s,961,720,1,961,720)
			_,_ = on_resize(&s,960,720,1,960,720)
		} else {
			_,_ = on_active(&s,false)
			_,_ = on_active(&s,true)
		}
		testing.expect_value(t,observe(&s).state.drag,po.Gesture{})
		pointer(t,&s,.Up,100)
		testing.expect_value(t,po.resolve(observe(&s).state.order).items,po.DEFAULT)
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
	testing.expect(t, po.valid(order) && order.items[0] == .Subscription)
	pointer(t,&s,.Down,90)
	pointer(t,&s,.Drag,270)
	pointer(t,&s,.Leave,270)
	testing.expect(t,s.st.drag.source == .Subscription && s.st.drag.dragged && s.st.drag.over == .None)
	pointer(t,&s,.Up,-20)
	testing.expect_value(t,s.st.drag,po.Gesture{})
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

@(test)
empty_usage_still_shows_quota :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) {return}
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	input := fixture_input(f)
	input.sessions = nil
	input.budget = {}
	input.subscriptions = {count=2,items={0={0,-1,0,false},1={3,72,-1,false}}}
	if !testing.expect_value(t,replace_source(&s,input),Error.None) {return}
	testing.expect_value(t,observe(&s).mode,dst.Mode.Empty)
	testing.expect(t,label_y(&s,"No usage for these filters") > 0)
	testing.expect(t,label_y(&s,"Credits") > 0)
	missing, exhausted, credits := false,false,false
	for l in view(&s).labels {
		if l.cell.h != 24 {continue}
		if l.text == "—" && l.cell.y < 300 {missing = true}
		if l.text == "0%" && l.cell.y > 330 {exhausted = true}
		if l.text == "72%" && l.cell.y > 330 {credits = true}
	}
	testing.expect(t,missing && exhausted && credits)
}

@(test)
panel_record_domain :: proc(t: ^testing.T) {
	accepted := 0
	symbols := "12345ABCDE"
	for n in 0..<100000 {
		v := n
		data: po.Record
		for &b in data {
			b = symbols[v%10]
			v /= 10
		}
		o,ok := po.decode(data[:])
		if !ok {continue}
		accepted += 1
		out,encoded := po.encode(o)
		testing.expect(t,encoded && out == data && po.valid(o))
	}
	testing.expect_value(t,accepted,960)
	for text in ([4]string{"","123","123456","123x"}) {
		_,ok := po.decode(transmute([]u8)text)
		testing.expect(t,!ok)
	}
}

@(test)
resident_side_drop :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) {return}
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	input := fixture_input(f)
	input.subscriptions = {count=2,items={0={0,61,-1,false},1={1,80,47,false}}}
	if !testing.expect_value(t,replace_source(&s,input),Error.None) {return}
	_,_ = on_active(&s,true)
	drop :: proc(t: ^testing.T, s: ^Scene, x,y,tx,ty: f64) {
		before := observe(s).state.order
		for k,i in ([3]dst.Pointer_Kind{.Down,.Drag,.Up}) {
			out,e := on_pointer(s,k,x if i == 0 else tx,y if i == 0 else ty)
			testing.expect_value(t,e,Error.None)
			testing.expect_value(t,out.reject,dst.Reject.None)
			if i != 2 {testing.expect_value(t,observe(s).state.order,before)}
		}
	}
	drop(t,&s,450,350,800,200)
	o := observe(&s).state.order
	testing.expect(t, .Overview in o.left && o.items[1] == .Subscription)
	testing.expect_value(t,label_y(&s,"Subscription Usage"),i64(82))
	for l in view(&s).labels {
		if l.text == "61%" {testing.expect(t,l.cell.x > 610)}
	}
	// Reflow below the minimum double width without losing the pairing.
	_,e := on_resize(&s,840,720,1,840,720)
	testing.expect_value(t,e,Error.None)
	testing.expect_value(t,label_y(&s,"Subscription Usage"),i64(338))
	testing.expect_value(t,observe(&s).state.order,o)
	_,e = on_resize(&s,960,720,1,960,720)
	testing.expect_value(t,e,Error.None)
	testing.expect_value(t,label_y(&s,"Subscription Usage"),i64(82))
	drop(t,&s,800,100,450,200)
	testing.expect(t,.Subscription in observe(&s).state.order.left)
	drop(t,&s,450,100,800,475)
	testing.expect(t,observe(&s).state.order.left == {})
	testing.expect_value(t,label_y(&s,"Subscription Usage"),i64(338))
}

@(test)
resident_chart_right_hit :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) {return}
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) {return}
	_,_ = on_active(&s,true)
	for k,i in ([3]dst.Pointer_Kind{.Down,.Drag,.Up}) {
		_,e := on_pointer(&s,k,450 if i == 0 else 800,350 if i == 0 else 200)
		testing.expect_value(t,e,Error.None)
	}
	o := observe(&s).state.order
	if !testing.expect(t,.Overview in o.left && o.items[1] == .Charts) {return}
	for scale in ([2]int{1,2}) {
		_,e := on_resize(&s,960,720,f64(scale),960*scale,720*scale)
		testing.expect_value(t,e,Error.None)
		for metric in ([2]dst.Metric{.Cost,.Tokens}) {
			x,y,found := find_target_point(&s,{.Day,5,metric})
			if !testing.expect(t,found && x >= 683 && x < 928 && y > 110 && y < 445) {return}
			_,_ = on_pointer(&s,.Move,x,y)
			testing.expect_value(t,observe(&s).state.hover,dst.Target{.Day,5,metric})
			_,_ = on_pointer(&s,.Down,x,y)
			testing.expect(t,observe(&s).state.chart.held && observe(&s).state.hover.kind == .None)
			_,_ = on_pointer(&s,.Up,x,y)
			_,_ = on_pointer(&s,.Leave,0,0)
			testing.expect(t,!observe(&s).state.chart.held && observe(&s).state.pin == -1)
			_,_ = on_pointer(&s,.Down,x,y)
			_,_ = on_pointer(&s,.Up,x,y)
			testing.expect_value(t,observe(&s).state.pin,i64(-1))
		}
	}
	x,y,found := find_target_point(&s,{.Range,2,.Cost})
	if !testing.expect(t,found) {return}
	_,_ = on_pointer(&s,.Down,x,y)
	_,_ = on_pointer(&s,.Up,x,y)
	before := observe(&s)
	testing.expect(t,before.state.sx > 0)
	_,_ = on_wheel(&s,450,145,40,0,true)
	testing.expect_value(t,observe(&s).state.sx,before.state.sx)
	_,_ = on_wheel(&s,750,145,40,0,true)
	testing.expect(t,observe(&s).state.sx < before.state.sx)
}

@(test)
resident_compact_rings_and_drag :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make()
	defer fixture_destroy(&f)
	input := fixture_input(f)
	input.subscriptions = {count=2,items={0={0,61,-1,false},1={1,80,47,false}}}
	for w in ([6]i64{320,575,576,739,740,826}) {
		s: Scene
		if !testing.expect_value(t,init_resident(&s,w,1440,1,context.allocator),Error.None) {return}
		defer destroy(&s)
		testing.expect_value(t,replace_source(&s,input),Error.None)
		_,e := on_active(&s,true)
		testing.expect_value(t,e,Error.None)
		from_y,to_y := label_y(&s,"Subscription Usage"),label_y(&s,"Overview")
		if !testing.expect(t,from_y > to_y && to_y > 0) {return}
		x := f64(w-41)
		_,_ = on_pointer(&s,.Down,x,f64(from_y+16))
		_,_ = on_pointer(&s,.Drag,x,f64(to_y+8))
		_,_ = on_pointer(&s,.Up,x,f64(to_y+8))
		testing.expect(t,label_y(&s,"Overview") > label_y(&s,"Subscription Usage"))
		for text in ([2]string{"61%","47%"}) {
			found := false
			for l in view(&s).labels {
				if l.text == text && l.cell.h == 24 && l.cell.y < label_y(&s,"Overview") {found = true}
			}
			testing.expect(t,found)
		}
	}
}

@(test)
resident_scroll_drag :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make()
	defer fixture_destroy(&f)
	input := fixture_input(f)
	input.subscriptions.count = 5
	for &item,i in input.subscriptions.items {item = {u8(i),61,47,false}}
	s: Scene
	if !testing.expect_value(t,init_resident(&s,960,480,1,context.allocator),Error.None) {return}
	defer destroy(&s)
	testing.expect_value(t,replace_source(&s,input),Error.None)
	_,_ = on_active(&s,true)
	_,_ = on_pointer(&s,.Down,450,96)
	_,_ = on_pointer(&s,.Drag,450,370)
	testing.expect_value(t,s.st.drag.over,po.Panel.Subscription)
	// The same screen point changes from the top to the bottom drop zone.
	_,e := on_wheel(&s,450,370,0,-300,true)
	testing.expect_value(t,e,Error.None)
	testing.expect_value(t,s.st.sy,i64(300))
	testing.expect_value(t,s.st.drag.source,po.Panel.Overview)
	testing.expect_value(t,s.st.drag.over,po.Panel.None)
	_,_ = on_pointer(&s,.Up,450,370)
	testing.expect_value(t,po.resolve(s.st.order).items[0],po.Panel.Subscription)
	testing.expect_value(t,s.st.drag,po.Gesture{})
	_,_ = on_wheel(&s,450,370,0,300,true)
	testing.expect_value(t,label_y(&s,"Subscription Usage"),i64(82))
	rings := 0
	for l in view(&s).labels {
		if l.cell.h == 24 && l.text == "47%" {rings += 1}
	}
	testing.expect_value(t,rings,5)
}

@(test)
system_order_contract :: proc(t: ^testing.T) {
 o := po.Order{items=po.DEFAULT}
 testing.expect(t, po.valid(o))
 data, ok := po.encode(o)
 testing.expect(t, ok && string(data[:]) == "12345")
 for text in ([2]string{"1234", "A234"}) {
  legacy, valid := po.decode(transmute([]u8)text)
  testing.expect(t, valid && legacy.items == po.DEFAULT && .System not_in legacy.left)
 }
 duplicate := o
 duplicate.items[0] = .System
 testing.expect(t, !po.valid(duplicate))
 invalid := o
 invalid.left += {.System}
 testing.expect(t, !po.valid(invalid))
 _, valid := po.decode([]u8{'1','2','2','4','5'})
 testing.expect(t, !valid)
 g := po.Gesture{source=.System,dragged=true}
 testing.expect(t, po.step(&o,&g,.Up,.Overview,.Before))
 testing.expect_value(t, o.items, [5]po.Panel{.System,.Overview,.Subscription,.Charts,.Detail})
 o = {items=po.DEFAULT}
 g = {source=.System,dragged=true}
 testing.expect(t, po.step(&o,&g,.Up,.Detail,.Right))
 data,ok = po.encode(o)
 testing.expect(t, ok && string(data[:]) == "123D5")
}
