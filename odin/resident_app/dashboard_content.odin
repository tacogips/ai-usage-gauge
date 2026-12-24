#+build darwin
package resident_app

// Dashboard content projection, grouping/granularity drain, and view-state persistence.

import "core:math"
import "core:mem"
import ds "../dashboard_scene"
import dst "../dashboard_scene/state"
import po "../dashboard_scene/panel_order"
import tray_data "../tray_model"

// ---- content ----------------------------------------------------------------------

// Applies the accepted snapshot to the attempt's one scene.
@(private = "package")
drain_group :: proc(a: ^Attempt) {
	act := a.mb.toolbar
	if act != .Group && act != .Group_Prev && act != .Gran_15m && act != .Gran_1h && act != .Gran_6h && act != .Gran_Day { return }
	a.mb.toolbar = .None
	sc := a.scope
	if sc.s.phase != .Live || sc.s.quitting || a.mb.fault || a.mb.closed || a.mb.quit ||
	   panel_active_now(a) || !sc.have_accepted || sc.accepted.content != .Ready ||
	   a.tool_generation != ds.observe(&a.sc).state.generation { return }
	prev_group := a.grouping
	prev_gran := a.granularity
	#partial switch act {
	case .Group:      a.grouping = ds.Grouping((int(prev_group) + 1) % len(ds.Grouping))
	case .Group_Prev: a.grouping = ds.Grouping((int(prev_group) + len(ds.Grouping) - 1) % len(ds.Grouping))
	case .Gran_15m:   a.granularity = .Min15
	case .Gran_1h:    a.granularity = .Hourly
	case .Gran_6h:    a.granularity = .SixHour
	case .Gran_Day:   a.granularity = .Daily
	}
	if a.grouping == prev_group && a.granularity == prev_gran { return }
	requested := a.grouping
	// A regroup chosen by the user drops the saved provider, not reapplies it.
	was_applied := a.view_applied
	if requested != prev_group { a.view_applied = true }
	if apply_content(a,&sc.accepted,sc.allocator) != .None {
		a.grouping = prev_group
		a.granularity = prev_gran
		a.view_applied = was_applied
		return
	}
	if requested != prev_group {
		a.user_grouping = requested
		set_view_key(&sc.view_state, requested, "")
	}
	a.mb.changed = true
}

@(private = "package")
ready_projection :: proc(s: ^Snapshot, grouping: type_of(s.source.grouping), granularity: ds.Granularity = .Daily) -> type_of(s.source) {
	input := s.source
	input.grouping = grouping
	input.granularity = granularity
	input.budget = {configured = s.tray.budget.present, measured = s.tray.sample.present,
	                weekly = s.tray.cycle.kind == .Weekly, spend = s.tray.sample.spend, limit = s.tray.budget.value}
	if s.tray.cycle.kind == .CustomHours {input.budget.custom_hours = u32(s.tray.cycle.hours)}
	if s.tray.response_present {
		input.subscriptions.count = 0
		for provider in s.tray.providers {
			if input.subscriptions.count >= len(input.subscriptions.items) { break }
			percent :: proc(w: tray_data.Window) -> i16 {
				if !w.present || !w.remaining.present || math.is_nan(w.remaining.value) || math.is_inf(w.remaining.value) { return -1 }
				return i16(math.round(clamp(w.remaining.value,0,100)))
			}
			i := input.subscriptions.count
			item := ds.Subscription{u8(provider.key),-1,-1,provider.status != .Ok}
			if provider.status == .Ok || provider.status == .Stale {
				if provider.key == .Kiro {
					c := provider.credits
					if c.present && c.enabled && c.used.present && c.used.value >= 0 && !math.is_nan(c.used.value) {
						// Overage (> 100% used) shows 0% remaining, never a negative.
						item.weekly_or_credit = i16(math.round(100-min(c.used.value,100)))
					}
				} else {
					item.weekly_or_credit, item.five_hour = percent(provider.weekly), percent(provider.five_hour)
				}
			}
			input.subscriptions.items[i] = item
			input.subscriptions.count += 1
		}
	}
	return input
}

@(private = "package")
restore_attempt_filters :: proc(a: ^Attempt) {
	if a.scope == nil { return }
	if !a.filter_applied && a.scope.filter_state.valid {
		a.filter_applied = true
		f := a.scope.filter_state
		if f.range <= u8(dst.Range.Days30) {
			_ = ds.select_range(&a.sc, dst.Range(f.range))
		}
		if f.sidebar_folded {
			_ = ds.toggle_sidebar(&a.sc)
		}
	}
	// After the range, and never against a fallback grouping's catalog. A
	// missing key stays saved for a later window.
	v := &a.scope.view_state
	if !a.view_applied && v.valid && v.grouping == a.grouping {
		a.view_applied = true
		if v.key_len > 0 {
			_, _ = ds.select_provider(&a.sc, view_key(v))
		}
	}
}

// Record the provider after a user action. `all_activated` records All even
// when it was already selected (the saved key was missing from the catalog).
@(private = "package")
remember_provider :: proc(a: ^Attempt, before: i64, all_activated: bool) {
	if a.scope == nil { return }
	st := ds.observe(&a.sc).state
	if st.status != .Ready || a.grouping != a.user_grouping { return }
	if st.provider == before && !all_activated { return }
	key := ""
	cat := ds.catalog(&a.sc)
	if st.provider > 0 && st.provider <= i64(len(cat)) {
		key = cat[st.provider - 1]
	}
	set_view_key(&a.scope.view_state, a.grouping, key)
}

@(private = "package")
toggle_collapsed :: proc(a: ^Attempt, panel: po.Panel) {
	if ds.toggle_panel(&a.sc, panel) != .None { return }
	a.mb.changed = true
	if a.scope == nil { return }
	v := &a.scope.view_state
	if !v.valid {
		set_view_key(v, a.user_grouping, "")
	}
	v.collapsed = ds.observe(&a.sc).state.collapsed
}

@(private = "package")
apply_content :: proc(a: ^Attempt, s: ^Snapshot, allocator: mem.Allocator) -> ds.Error {
	switch s.content {
	case .Ready:
		if sc := a.scope; sc != nil && sc.has_admitted_source {
			// The admitted source is valid only for the accepted revision and the
			// grouping it was built for; anything else is stale.
			if sc.admitted_revision == sc.accepted.revision && sc.admitted_revision == s.revision && sc.admitted_source.grouping == a.grouping && sc.admitted_source.granularity == a.granularity {
				// Transfer is single-use: replace_source_data consumes it either way.
				err := ds.replace_source_data(&a.sc, &sc.admitted_source)
				sc.admitted_source = {}
				sc.has_admitted_source = false
				sc.admitted_revision = 0
				if err == .None { restore_attempt_filters(a) }
				return err
			}
			drop_admitted_source(sc)
		}
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena, allocator, allocator)
		defer mem.dynamic_arena_destroy(&arena)
		scratch := mem.dynamic_arena_allocator(&arena)
		for {
			input, ok := sanitized_projection(s, a.grouping, scratch, a.granularity)
			if !ok {
				return .Alloc
			}
			err := ds.replace_source(&a.sc, input, scratch)
			// An unadmitted key in a non-default grouping falls back to Agents
			// rather than failing the application and closing the window.
			if err == .None || a.grouping == .Agents || err == .Alloc || err == .Closed || err == .Busy {
				if err == .None { restore_attempt_filters(a) }
				return err
			}
			a.grouping = .Agents
		}
	case .Loading:
		return ds.set_status(&a.sc, .Loading, s.reason)
	case .Error:
		return ds.set_status(&a.sc, .Error, s.reason)
	}
	return .Rejected
}

