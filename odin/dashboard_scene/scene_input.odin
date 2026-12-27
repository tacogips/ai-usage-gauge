package dashboard_scene

// Host input adapters (pointer, wheel, key, resize, activation) and observation queries.

import "core:math"
import dst "state"
import po "panel_order"
import bridge "../../vendor/gekko/bridge"
import gpu "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"

@(private)
target_of_id :: proc(s: ^Scene, id: ui.ID) -> dst.Target {
	if i, found := s.reg_idx[id]; found {
		e := s.reg[i]
		switch e.kind {
		case .Range:
			return dst.Target{.Range, e.ord, .Cost}
		case .Provider:
			if e.ord < 0 {
				return dst.Target{.Provider, 0, .Cost}
			}
			if k, ok := catalog_index(s.src.catalog, e.name); ok {
				return dst.Target{.Provider, i64(k) + 1, .Cost}
			}
			return {}
		case .Day:
			n := dst.days_in_range(s.st.range)
			idx := e.ord - (s.src.first_ordinal + DAYS - n)
			if idx < 0 || idx >= n {
				return {}
			}
			return dst.Target{.Day, idx, e.metric}
		}
	}
	return {}
}

// Resolve a logical point. The half-open viewport guard runs first and all
// in-bounds coordinates are floored (target and clip edges are integral).
pick :: proc(s: ^Scene, x, y: f64) -> (Pick_Result, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	if s.busy {
		return {}, .Busy
	}
	if !inside(s, x, y) {
		return Pick_Result{kind = .Miss}, .None
	}
	p := ui.window_pick(&s.win, ui.Point{f32(math.floor(x)), f32(math.floor(y))})
	r := Pick_Result {
		kind = p.kind,
		id   = p.id,
	}
	if p.kind == .Target {
		r.target = target_of_id(s, p.id)
	}
	return r, .None
}

// AppKit asks about the activating click before dispatching mouseDown.
// Share the scroll-adjusted header hit test without mutating focus.
panel_header_at :: proc(s: ^Scene, x,y: f64) -> bool {
	panel,_ := panel_at(s,x,y,true)
	return panel != .None
}

@(private)
panel_at :: proc(s: ^Scene, x,y: f64, down: bool) -> (po.Panel,po.Side) {
	if s == nil || !s.initialized || !s.resident || s.st.status != .Ready || !inside(s,x,y) {return .None,.Before}
	mode := dst.mode_of(s.st,source_info(&s.src))
	if mode != .Normal && mode != .Empty {return .None,.Before}
	l,ok := layout_cached(s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,mode == .Empty,s.st.sidebar_folded,s.st.collapsed)
	if !ok || !l.sidebar {return .None,.Before}
	return dst.panel_hit(l,i64(x),i64(y)+s.st.sy,down,s.st.drag.source)
}

@(private)
plot_day :: proc(s: ^Scene,x,y: f64) -> dst.Target {
	if inside(s,x,y) && dst.mode_of(s.st, source_info(&s.src)) == .Normal {
		l, lok := layout_cached(s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), s.resident, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
		if lok {
			for p,metric in l.plot {
				px := f64(p.x)
				py := f64(p.y - s.st.sy)
				if x >= px && x < px + f64(p.w) && y >= py && y < py + f64(p.h) {
					// Like the GPUI column picker, include the empty space above a bar.
					n := dst.days(s.st)
					width := dst.history_width(p.w,n,s.resident)
					local := i64(x-px)+s.st.sx
					for i in i64(0)..<n {
						if local < dst.col_edge(i+1,n,width) {return {.Day,i,dst.Metric(metric)}}
					}
				}
			}
		}
	}
	return {}
}

@(private)
plot_subday :: proc(s: ^Scene, x, y: f64) -> (active: bool, ci: int, idx: int) {
	if !s.resident || s.src.granularity == .Daily || !inside(s, x, y) || dst.mode_of(s.st, source_info(&s.src)) != .Normal {
		return false, 0, 0
	}
	P := len(s.src.catalog)
	v := &s.src.views[view_index(P, s.st.range, s.st.provider)]
	nb := i64(len(v.subday_buckets))
	if nb <= 0 { return false, 0, 0 }
	l, lok := layout_cached(s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), s.resident, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	if !lok { return false, 0, 0 }
	for p, metric in l.plot {
		px := f64(p.x)
		py := f64(p.y - s.st.sy)
		if x >= px && x < px + f64(p.w) && y >= py && y < py + f64(p.h) && p.w > 0 {
			bi := clamp(i64((x - px) * f64(nb) / f64(p.w)), 0, nb - 1)
			return true, metric, int(bi)
		}
	}
	return false, 0, 0
}

@(private)
over_plot :: proc(s: ^Scene,x,y: f64) -> bool {
	return plot_day(s,x,y).kind == .Day
}

on_pointer :: proc(s: ^Scene, kind: dst.Pointer_Kind, x, y: f64) -> (Outcome, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	t: dst.Target
	if kind != .Leave {
		if !finite(x) || !finite(y) {
			return Outcome{reject = .Invalid}, .None
		}
		r, e := pick(s, x, y)
		if e != .None {
			return {}, e
		}
		t = r.target
	}
	panel,side := po.Panel.None,po.Side.Before
	if s != nil && (kind == .Down || s.st.drag.source != .None) {
		panel,side = panel_at(s,x,y,kind == .Down)
	}
	ev := dst.Event{kind=.Pointer,pk=kind,target=t,panel=panel,side=side}
	if s != nil && s.resident && kind != .Leave {
		if abs(x) > 1e8 {return Outcome{reject=.Invalid},.None}
		ev.qx = i64(x*256)
		if kind == .Move || kind == .Enter || kind == .Down {
			day := plot_day(s,x,y)
			if day.kind == .Day {
				ev.over_plot = true
				ev.target = day
			}
		}
	}
	sub_changed := false
	if s.resident && s.src.granularity != .Daily {
		na, nci, nidx := false, 0, 0
		if kind == .Move || kind == .Enter || kind == .Down {
			na, nci, nidx = plot_subday(s, x, y)
		}
		if na != s.subday_hover_active || (na && (nci != s.subday_hover_ci || nidx != s.subday_hover_idx)) {
			s.subday_hover_active, s.subday_hover_ci, s.subday_hover_idx = na, nci, nidx
			sub_changed = true
		}
	}
	sys_kind, sys_idx := Sys_Hover_Kind.None, 0
	if kind == .Move || kind == .Enter || kind == .Down { sys_kind, sys_idx = system_hit(s,x,y) }
	sys_changed := sys_kind != s.sys_hover_kind || sys_idx != s.sys_hover_idx
	s.sys_hover_kind, s.sys_hover_idx = sys_kind, sys_idx
	sys_click := false
	if s.resident && s.st.status == .Ready && kind != .Leave && inside(s, x, y) {
		l, ok := layout_cached(s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), true, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
		r := system_collapse_slot(l)
		hit := ok && l.sections[.System].w > 0 && x >= f64(r.x) && x < f64(r.x+r.w) && y+f64(s.st.sy) >= f64(r.y) && y+f64(s.st.sy) < f64(r.y+r.h)
		if kind == .Down && hit { s.sys_collapse_pressed = true; ev.target = {}; ev.panel = .None; ev.over_plot = false }
		if kind == .Up && s.sys_collapse_pressed { sys_click = hit; s.sys_collapse_pressed = false; if hit { ev.target = {}; ev.panel = .None; ev.over_plot = false } }
	} else if kind == .Leave || kind == .Up { s.sys_collapse_pressed = false }
	prev_kf := s.keyboard_focus
	kf_changed := false
	if (kind == .Down || kind == .Up) && s.keyboard_focus {
		s.keyboard_focus = false
		kf_changed = true
	}
	out, err := dispatch(s, ev)
	if err != .None {
		s.keyboard_focus = prev_kf
		return out, err
	}
	if sys_click && s.resident && s.st.status == .Ready && !s.busy {
		if e := toggle_panel_commit(s, .System); e != .None { return {}, e }
		s.sys_toggle_serial += 1
		out.changed = true
	}
	if (sub_changed || sys_changed || kf_changed) && !out.changed {
		if ce := stage_and_commit(s, s.st, &s.src, s.reason); ce != .None {
			s.keyboard_focus = prev_kf
			return {}, ce
		}
		out.changed = true
	}
	return out, err
}

on_wheel :: proc(s: ^Scene, x, y, dx, dy: f64, precise: bool, shift := false) -> (Outcome, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	if !finite(x) || !finite(y) {
		return Outcome{reject = .Invalid}, .None
	}
	qx, qy, ok := dst.quantize_wheel(dx, dy, precise)
	if !ok {
		return Outcome{reject = .Invalid}, .None
	}
	ev := dst.Event {
		kind     = .Wheel,
		qx       = qx,
		qy       = qy,
		over_doc = inside(s, x, y),
	}
	ev.over_plot = over_plot(s,x,y)
	ev.shift = shift
	if s.resident && ev.over_plot && !precise {
		ev.qx,ev.qy = i64(dx*40*256),i64(dy*40*256)
	}
	return dispatch(s, ev)
}

on_key :: proc(s: ^Scene, code: u16, mods: dst.Mods, repeat: bool) -> (Outcome, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	prev_kf := s.keyboard_focus
	act := dst.key_action(code, mods, repeat)
	if act == .Tab || act == .Shift_Tab || act == .Left || act == .Right || act == .Home || act == .End || act == .Activate {
		s.keyboard_focus = true
	} else if act == .Escape {
		s.keyboard_focus = false
	}
	out, err := dispatch(s, dst.Event{kind = .Key, key = act})
	if err != .None || out.reject != .None {
		s.keyboard_focus = prev_kf
		return out, err
	}
	if s.st.focus.kind == .None {
		s.keyboard_focus = false
	}
	if s.keyboard_focus != prev_kf && !out.changed {
		if ce := stage_and_commit(s, s.st, &s.src, s.reason); ce != .None {
			s.keyboard_focus = prev_kf
			return {}, ce
		}
		out.changed = true
	}
	return out, err
}

// Logical size, scale and the actual drawable pixel extent must agree
// exactly: integral points, scale 1 or 2, pixels = points * scale.
on_resize :: proc(s: ^Scene, w, h, scale: f64, pixel_w, pixel_h: int) -> (Outcome, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	bad := Outcome {
		reject = .Invalid,
	}
	if !finite(w) || !finite(h) || !finite(scale) {
		return bad, .None
	}
	if w != math.floor(w) || h != math.floor(h) || w < 1 || h < 1 || w > dst.MAX_EXTENT || h > dst.MAX_EXTENT {
		return bad, .None
	}
	if scale != 1 && scale != 2 {
		return bad, .None
	}
	if f64(pixel_w) != w * scale || f64(pixel_h) != h * scale {
		return bad, .None
	}
	return dispatch(s, dst.Event{kind = .Resize, w = i64(w), h = i64(h), scale = i64(scale)})
}

on_active :: proc(s: ^Scene, active: bool) -> (Outcome, Error) {
	return dispatch(s, dst.Event{kind = .Activate, flag = active})
}

// ------------------------------------------------------------- observation

view :: proc(s: ^Scene) -> View {
	if s == nil || !s.initialized {
		return {}
	}
	return View{commands = ui.window_commands(&s.win), labels = s.labels[:]}
}

observe :: proc(s: ^Scene) -> Observation {
	info := source_info(&s.src)
	mx, my := dst.max_offsets(s.st, info)
	return Observation {
		state = s.st,
		mode = dst.mode_of(s.st, info),
		detail_day = dst.detail_day(s.st),
		max_sx = mx,
		max_sy = my,
		providers = len(s.src.catalog),
	}
}

catalog :: proc(s: ^Scene) -> []string {
	return s.src.catalog
}

// Read-only aggregate of one (range, provider) view; provider 0 is All.
query_view :: proc(s: ^Scene, r: dst.Range, p: i64) -> (^View_Data, bool) {
	P := len(s.src.catalog)
	if s.src.views == nil || p < 0 || p > i64(P) {
		return nil, false
	}
	return &s.src.views[view_index(P, r, p)], true
}

// Lend the committed window to bridge.project with caller-provided storage.
project :: proc(s: ^Scene, quads: []gpu.Quad) -> (int, bridge.Project_Error) {
	if s == nil || !s.initialized || s.busy {
		return 0, .Closed
	}
	return bridge.project(&s.win, quads)
}

// A visible interior point for a semantic target in the committed frame, such
// that picking there returns the target. Used by the replay consumer.
find_target_point :: proc(s: ^Scene, t: dst.Target) -> (x, y: f64, ok: bool) {
	if t.kind == .None {
		return -1, -1, true
	}
	for c in ui.window_commands(&s.win) {
		if c.kind != .Target || target_of_id(s, c.id) != t || c.clip.empty {
			continue
		}
		rb, rok := ui.rect_bounds(c.rect)
		if !rok {
			continue
		}
		x0 := max(rb.x0, c.clip.b.x0, 0)
		y0 := max(rb.y0, c.clip.b.y0, 0)
		x1 := min(rb.x1, c.clip.b.x1, f32(s.st.vp.w))
		y1 := min(rb.y1, c.clip.b.y1, f32(s.st.vp.h))
		if !(x1 > x0 && y1 > y0) {
			continue
		}
		px := f64(math.floor(f64(x0 + x1) / 2))
		py := f64(math.floor(f64(y0 + y1) / 2))
		r, e := pick(s, px, py)
		if e == .None && r.kind == .Target && r.id == c.id {
			return px, py, true
		}
	}
	return 0, 0, false
}
