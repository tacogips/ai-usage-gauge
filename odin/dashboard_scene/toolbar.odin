package dashboard_scene

import dst "state"

Toolbar :: enum u8 {None, Settings, Refresh, Group, Previous, Next, Latest}

@(private)
toolbar_slot :: proc(width: i64, action: Toolbar) -> dst.Rect_I {
	if action >= .Previous {return {139+33*(i64(action)-i64(Toolbar.Previous)),75,28,26}}
	if action == .Group { return {32,166,144,28} }
	return {width-(88 if action == .Settings else 54),23,28,28}
}

toolbar_hit :: proc(s: ^Scene, x,y: f64) -> Toolbar {
	if s == nil || !s.resident || !s.st.active || !inside(s,x,y) { return .None }
	v := observe(s)
	// Period navigation and Refresh stay live in Error so the user can
	// retry; Loading and Undersized have no toolbar, and the grouping
	// button needs a catalog.
	scrolls := v.mode == .Normal || v.mode == .Empty
	if !scrolls && v.mode != .Error { return .None }
	l, ok := layout_cached(s,s.st.vp.w,s.st.vp.h,i64(v.providers),true,0,{},false)
	if !ok || !l.sidebar { return .None }
	sy := s.st.sy if scrolls else 0
	history := s.src.history_days if scrolls else s.held.history_days
	for action in ([6]Toolbar{.Settings,.Refresh,.Group,.Previous,.Next,.Latest}) {
		if action == .Group && !scrolls {continue}
		if (action == .Latest || action == .Next) && history == 0 {continue}
		r := toolbar_slot(l.w,action)
		if x >= f64(r.x) && x < f64(r.x+r.w) && y >= f64(r.y-sy) && y < f64(r.y+r.h-sy) {
			return action
		}
	}
	return .None
}
