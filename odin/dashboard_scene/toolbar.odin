package dashboard_scene

import dst "state"

Toolbar :: enum u8 {None, Settings, Refresh, Group}

@(private)
toolbar_slot :: proc(width: i64, action: Toolbar) -> dst.Rect_I {
	if action == .Group { return {32,166,144,28} }
	return {width-(88 if action == .Settings else 54),23,28,28}
}

toolbar_hit :: proc(s: ^Scene, x,y: f64) -> Toolbar {
	if s == nil || !s.resident || !s.st.active || !inside(s,x,y) { return .None }
	v := observe(s)
	if v.mode != .Normal && v.mode != .Empty { return .None }
	l, ok := dst.layout_compute(s.st.vp.w,s.st.vp.h,i64(v.providers),true)
	if !ok || !l.sidebar { return .None }
	for action in ([3]Toolbar{.Settings,.Refresh,.Group}) {
		r := toolbar_slot(l.w,action)
		if x >= f64(r.x) && x < f64(r.x+r.w) && y >= f64(r.y-s.st.sy) && y < f64(r.y+r.h-s.st.sy) {
			return action
		}
	}
	return .None
}
