package dashboard_scene

import po "panel_order"
import dst "state"

Toolbar :: enum u8 {
	None, Settings, Refresh, Group, Previous, Next, Latest,
	Group_Prev, Yesterday, Gran_15m, Gran_1h, Gran_6h, Gran_Day,
	Sidebar_Toggle,
	// Panel header buttons; their slots come from the live layout.
	Collapse_Overview, Collapse_Subscription, Collapse_Charts, Collapse_Detail,
}

// The panel a collapse action toggles; .None for every other action.
collapse_panel :: proc(action: Toolbar) -> po.Panel {
	#partial switch action {
	case .Collapse_Overview: return .Overview
	case .Collapse_Subscription: return .Subscription
	case .Collapse_Charts: return .Charts
	case .Collapse_Detail: return .Detail
	}
	return .None
}

@(private)
toolbar_slot :: proc(width: i64, action: Toolbar, folded := false) -> dst.Rect_I {
	switch action {
	case .None:       return {}
	case .Settings:   return {width - 88, 23, 28, 28}
	case .Refresh:    return {width - 54, 23, 28, 28}
	case .Sidebar_Toggle:
		return {24, 23, 28, 28} if folded else {209, 25, 28, 28}
	case .Previous, .Next, .Latest:
		return {139 + 33 * (i64(action) - i64(Toolbar.Previous)), 75, 28, 26}
	case .Yesterday:  return {83, 104, 47, 26}
	case .Gran_15m:   return {32, 136, 47, 24}
	case .Gran_1h:    return {83, 136, 47, 24}
	case .Gran_6h:    return {134, 136, 47, 24}
	case .Gran_Day:   return {185, 136, 48, 24}
	case .Group_Prev: return {32, 166, 24, 28}
	case .Group:      return {56, 166, 120, 28}
	case .Collapse_Overview, .Collapse_Subscription, .Collapse_Charts, .Collapse_Detail: return {}
	}
	return {}
}

@(private)
chart_nav_slot :: proc(section: dst.Rect_I, action: Toolbar) -> dst.Rect_I {
	if section.w < 240 { return {} }
	c := dst.collapse_slot(section)
	#partial switch action {
	case .Previous: return {c.x - 96, c.y, 26, 26}
	case .Next:     return {c.x - 66, c.y, 26, 26}
	case .Latest:   return {c.x - 36, c.y, 26, 26}
	}
	return {}
}

toolbar_hit :: proc(s: ^Scene, x,y: f64) -> Toolbar {
	if s == nil || !s.resident || !s.st.active || !inside(s,x,y) { return .None }
	v := observe(s)
	// Period navigation and Refresh stay live in Error so the user can
	// retry; Loading and Undersized have no toolbar, and the grouping
	// button needs a catalog.
	scrolls := v.mode == .Normal || v.mode == .Empty
	if !scrolls && v.mode != .Error { return .None }
	folded := s.st.sidebar_folded
	l, ok := layout_cached(s,s.st.vp.w,s.st.vp.h,i64(v.providers),true,0,{},false,folded)
	if !ok || !l.sidebar { return .None }
	sy := s.st.sy if scrolls else 0
	history := s.src.history_days if scrolls else s.held.history_days
	for action in ([13]Toolbar{.Sidebar_Toggle,.Settings,.Refresh,.Group,.Group_Prev,.Previous,.Next,.Latest,.Yesterday,.Gran_15m,.Gran_1h,.Gran_6h,.Gran_Day}) {
		if folded && action != .Sidebar_Toggle && action != .Settings && action != .Refresh { continue }
		if (action == .Sidebar_Toggle || action == .Group || action == .Group_Prev || action == .Yesterday || action >= .Gran_15m) && !scrolls {continue}
		if (action == .Latest || action == .Next) && history == 0 {continue}
		r := toolbar_slot(l.w,action,folded)
		if x >= f64(r.x) && x < f64(r.x+r.w) && y >= f64(r.y-sy) && y < f64(r.y+r.h-sy) {
			return action
		}
	}
	if !scrolls {return .None}
	body, body_ok := layout_cached(s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,v.mode == .Empty,folded,s.st.collapsed)
	if !body_ok || !body.sidebar { return .None }
	for action in ([4]Toolbar{.Collapse_Overview,.Collapse_Subscription,.Collapse_Charts,.Collapse_Detail}) {
		section := body.sections[collapse_panel(action)]
		if section.w == 0 { continue }
		r := dst.collapse_slot(section)
		if x >= f64(r.x) && x < f64(r.x+r.w) && y >= f64(r.y-sy) && y < f64(r.y+r.h-sy) {
			return action
		}
	}
	if v.mode == .Normal && .Charts not_in s.st.collapsed {
		if csec := body.sections[.Charts]; csec.w > 0 {
			for action in ([3]Toolbar{.Previous, .Next, .Latest}) {
				if (action == .Latest || action == .Next) && history == 0 { continue }
				r := chart_nav_slot(csec, action)
				if r.w > 0 && x >= f64(r.x) && x < f64(r.x + r.w) && y >= f64(r.y - sy) && y < f64(r.y + r.h - sy) {
					return action
				}
			}
		}
	}
	return .None
}
