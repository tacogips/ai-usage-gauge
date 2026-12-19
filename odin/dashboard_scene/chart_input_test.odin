#+test
package dashboard_scene

import "core:testing"
import dst "state"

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
