#+test
package dashboard_scene

import "core:testing"
import dst "state"
import cp "chart_pan"

@(test)
chart_resident_input :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	if !testing.expect_value(t,init_resident(&s,800,600,1,context.allocator),Error.None) {return}
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None)
	_,_ = on_wheel(&s,400,300,0,-120,true)
	testing.expect_value(t,s.st.sy,i64(120))
	testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None)
	testing.expect_value(t,s.st.sy,i64(120))
	_,_ = on_wheel(&s,400,300,0,120,true)
	for k in ([2]dst.Pointer_Kind{.Down,.Up}) {
		_,e := dispatch(&s,{kind=.Pointer,pk=k,target={.Range,2,.Cost}})
		testing.expect_value(t,e,Error.None)
	}
	_,_ = on_wheel(&s,400,300,0,-300,true)
	v := observe(&s)
	l,laid := dst.layout_compute(800,600,i64(v.providers),true)
	r := l.plot[0]
	x,y := f64(r.x+55),f64(r.y-v.state.sy+15)
	m := v.max_sx
	if !testing.expect(t,laid && m > 100 && v.state.sx == m && m+r.w == 780 && over_plot(&s,x,y)) {return}
	_,_ = on_wheel(&s,x,y,-10,-4,true)
	testing.expect(t,s.st.sx == m && s.st.sy == 304)
	_,_ = on_wheel(&s,x,y,0,4,true)
	_,_ = on_pointer(&s,.Down,x,y)
	_,_ = on_pointer(&s,.Up,x,y)
	testing.expect(t,s.st.pin == -1 && !s.st.chart.held && s.st.sx == m)
	// A single fixed-point unit moves the chart even when the visible
	// pixel stays the same. Only the outward event reaches the page.
	unit := 1.0/256.0
	_,_ = on_wheel(&s,x,y,-unit,-2,true)
	testing.expect(t,s.st.sx == m && s.st.rx == 0 && s.st.sy == 302)
	_,_ = on_wheel(&s,x,y,unit,-2,true)
	testing.expect(t,s.st.sx == m-1 && s.st.rx == 255 && s.st.sy == 302)
	_,_ = on_pointer(&s,.Down,x,y)
	_,_ = on_pointer(&s,.Up,x,y)
	testing.expect(t,s.st.rx == 255 && !s.st.chart.held && s.st.pin == -1)
	_,_ = on_wheel(&s,x,y,0,-unit,true,true)
	testing.expect(t,s.st.sx == m && s.st.rx == 0 && s.st.sy == 302 && s.st.ry == 0)
	_,_ = on_wheel(&s,x,y,0,2,true)
	_,_ = on_wheel(&s,x,y,20,-8,true)
	testing.expect(t,s.st.sx == m-20 && s.st.sy == 300)
	_,_ = on_wheel(&s,x,y,0,1,false,true)
	testing.expect(t,s.st.sx == m-60 && s.st.sy == 300)
	testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None)
	 testing.expect(t,s.st.sx == m-60 && s.st.sy == 300)
	// A longer history returns to the newest edge; a shorter one anchors left.
	longer := fixture_input(f)
	longer.history_days = 60
	testing.expect_value(t, replace_source(&s, longer), Error.None)
	long_view := observe(&s)
	testing.expect(t, long_view.state.sx == long_view.max_sx && !long_view.state.away_from_end)
	testing.expect_value(t, long_view.state.sy, i64(300))
	shorter := fixture_input(f)
	shorter.history_days = 30
	testing.expect_value(t, replace_source(&s, shorter), Error.None)
	short_view := observe(&s)
	testing.expect(t, short_view.state.sx == 0 && short_view.state.away_from_end)
	// Restore the position expected by the remaining interaction checks.
	_,_ = on_wheel(&s,x,y,-f64(m-60),0,true)
	_,_ = on_wheel(&s,x,y,0,-4,true)
	testing.expect(t,s.st.sx == m-60 && s.st.sy == 304)
	_,_ = on_pointer(&s,.Down,x,y)
	_,_ = on_wheel(&s,x,y,40,-4,true)
	testing.expect(t,s.st.sx == m-60 && s.st.sy == 308 && s.st.chart.held)
	_,_ = on_pointer(&s,.Drag,x+40,y)
	testing.expect(t,s.st.sx == m-100 && s.st.hover.kind == .None)
	_,_ = on_pointer(&s,.Leave,0,0)
	_,_ = on_pointer(&s,.Drag,x+1000,y)
	testing.expect(t,s.st.sx == 0 && s.st.chart.held)
	small,_ := on_pointer(&s,.Drag,x+1079,y)
	edge,_ := on_pointer(&s,.Drag,x+1080,y)
	testing.expect(t,small.period == 0 && edge.period == -1)
	_,_ = on_pointer(&s,.Up,x+1080,y)
	_,_ = on_pointer(&s,.Down,x,y)
	_,_ = on_active(&s,false)
	testing.expect(t,!s.st.chart.held && s.st.pin == -1)
}

@(test)
resident_refresh_clamps_vertical_offset :: proc(t: ^testing.T) {
 s: Scene
 if !testing.expect_value(t, init_resident(&s, 800, 600, 1, context.allocator), Error.None) { return }
 defer destroy(&s)
 large := fixture_make()
 defer fixture_destroy(&large)
 small := fixture_only(fixture_row(day_instant(31, 1, 0), "A", "1", 1, 1, 1, 1, false, "m", {}))
 defer fixture_destroy(&small)
 if !testing.expect_value(t, replace_source(&s, fixture_input(large)), Error.None) { return }
 _, e := on_wheel(&s, 400, 300, 0, -10000, true)
 testing.expect_value(t, e, Error.None)
 old := observe(&s).state.sy
 if !testing.expect_value(t, replace_source(&s, fixture_input(small)), Error.None) { return }
 v := observe(&s)
 testing.expect(t, v.max_sy > 0 && old > v.max_sy)
 testing.expect_value(t, v.state.sy, v.max_sy)
}

@(test)
negative_pan_limit_is_zero :: proc(t: ^testing.T) {
	st: cp.State
	pos, _ := cp.step(&st, 100, -5, .Wheel, -50)
	testing.expect_value(t, pos, i64(0))
	pos, _ = cp.step(&st, 0, -5, .Wheel, 3)
	testing.expect_value(t, pos, i64(0))
}
