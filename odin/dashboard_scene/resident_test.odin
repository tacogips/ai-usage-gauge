#+test
package dashboard_scene

import "core:fmt"
import "core:math"
import "core:testing"
import dst "state"
import uw "../usage_windows"
import bridge "../../vendor/gekko/bridge"
import gpu "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"

has_full_fill :: proc(s: ^Scene) -> bool {
	vp := observe(s).state.vp
	for cmd in view(s).commands {
		if cmd.kind == .Decoration && cmd.rect.left == 0 && cmd.rect.top == 0 &&
		   cmd.rect.width == f32(vp.w) && cmd.rect.height == f32(vp.h) {
			return true
		}
	}
	return false
}

// The four C_WHITE edge decorations of the resident inner focus stroke
// inside the focused selected button rect (inset 2, thickness 2).
inner_focus_edges :: proc(s: ^Scene, r: ui.Rect) -> int {
	want := [4]ui.Rect {
		{left = r.left + 2, top = r.top + 2, width = r.width - 4, height = 2},
		{left = r.left + 2, top = r.top + r.height - 4, width = r.width - 4, height = 2},
		{left = r.left + 2, top = r.top + 4, width = 2, height = r.height - 8},
		{left = r.left + r.width - 4, top = r.top + 4, width = 2, height = r.height - 8},
	}
	found: [4]int
	for cmd in view(s).commands {
		if cmd.kind != .Decoration || cmd.color != C_WHITE {
			continue
		}
		for w, i in want {
			if cmd.rect == w {
				found[i] += 1
			}
		}
	}
	if found[0] == 1 && found[1] == 1 && found[2] == 1 && found[3] == 1 { return 4 }
	if found[0] + found[1] + found[2] + found[3] > 0 { return 5 }
	return 0
}

rect_of :: proc(c: ui.Command) -> ui.Rect {
	return c.rect
}

@(test)
resident_scene_has_no_root_fill :: proc(t: ^testing.T) {
	rs: Scene
	testing.expect_value(t, init_resident(&rs, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&rs)
	testing.expect(t, !has_full_fill(&rs), "resident scene must not occlude the backdrop gap")
	os: Scene
	testing.expect_value(t, init(&os, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&os)
	testing.expect(t, has_full_fill(&os), "ordinary scene keeps its root fill")
	// Resident palette: muted text and teal are the dark-panel values.
	testing.expect_value(t, RESIDENT_MUTED, Color{0.80,0.82,0.86,1})
	testing.expect_value(t, RESIDENT_TEAL, Color{0.25,0.85,0.65,1})
	testing.expect_value(t, RESIDENT_SWATCHES[3], Color{0.72,0.88,0.33,1})
}

@(test)
resident_no_full_fill_all_modes_and_inner_focus_stroke :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rs: Scene
	testing.expect_value(t, init_resident(&rs, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&rs)
	// Loading (fresh scene).
	testing.expect_value(t, observe(&rs).mode, dst.Mode.Loading)
	testing.expect(t, !has_full_fill(&rs), "Loading: no full-viewport decoration")
	// Error.
	testing.expect_value(t, set_status(&rs, .Error, "Disk offline"), Error.None)
	testing.expect_value(t, observe(&rs).mode, dst.Mode.Error)
	testing.expect(t, !has_full_fill(&rs), "Error: no full-viewport decoration")
	// Normal with data.
	f := fixture_make()
	defer fixture_destroy(&f)
	testing.expect_value(t, replace_source(&rs, fixture_input(f)), Error.None)
	testing.expect_value(t, observe(&rs).mode, dst.Mode.Normal)
	testing.expect(t, !has_full_fill(&rs), "Normal: no full-viewport decoration")
	// Pointer clicks (including double-clicks) on a range control must keep the
	// clean selected style without flashing a keyboard focus ring.
	rx, ry, rok := replay_point(&rs, dst.Target{.Range, 1, .Cost})
	testing.expect(t, rok)
	for _ in 0 ..< 2 {
		_, down_err := on_pointer(&rs, .Down, rx, ry)
		_, up_err := on_pointer(&rs, .Up, rx, ry)
		testing.expect_value(t, down_err, Error.None)
		testing.expect_value(t, up_err, Error.None)
		click_strokes := 0
		for cmd in view(&rs).commands {
			if cmd.kind == .Target && inner_focus_edges(&rs, rect_of(cmd)) > 0 {
				click_strokes += 1
			}
		}
		testing.expect_value(t, click_strokes, 0)
	}
	// Keyboard navigation (Tab onto Range 1) activates the resident white inner
	// focus stroke inside its selected fill.
	_, tab1_err := on_key(&rs, dst.KEY_TAB, {}, false) // Range 1 -> Range 2
	_, tab2_err := on_key(&rs, dst.KEY_TAB, {.Shift}, false) // Range 2 -> Range 1
	testing.expect_value(t, tab1_err, Error.None)
	testing.expect_value(t, tab2_err, Error.None)
	st := observe(&rs).state
	testing.expect_value(t, st.focus, dst.Focus{.Range, 1})
	testing.expect_value(t, st.range, dst.Range.Days7)
	stroke_count := 0
	for cmd in view(&rs).commands {
		if cmd.kind == .Target && inner_focus_edges(&rs, rect_of(cmd)) > 0 {
			stroke_count += 1
			testing.expect_value(t, inner_focus_edges(&rs, rect_of(cmd)), 4)
			testing.expect_value(t, target_of_id(&rs, cmd.id), dst.Target{.Range, 1, .Cost})
		}
	}
	testing.expect_value(t, stroke_count, 1)
	// The resident target is transparent; its selected paint must precede it.
	selected_fill := false
	for cmd in view(&rs).commands {
		if cmd.kind == .Target && target_of_id(&rs, cmd.id) == (dst.Target{.Range, 1, .Cost}) {
			testing.expect_value(t, cmd.color, Color{})
			want := ui.Rect{cmd.rect.left + 1, cmd.rect.top + 1 + f32(BUTTON_RADIUS), cmd.rect.width - 2, cmd.rect.height - 2 - 2 * f32(BUTTON_RADIUS)}
			for prior in view(&rs).commands {
				if prior.kind == .Target && prior.id == cmd.id { break }
				if prior.kind == .Decoration && prior.color == SELECT_FILL && prior.rect == want { selected_fill = true }
			}
		}
	}
	testing.expect(t, selected_fill, "resident selected fill precedes transparent Week target")

	// Empty (valid source, no rows).
	g := fixture_only()
	defer fixture_destroy(&g)
	testing.expect_value(t, replace_source(&rs, fixture_input(g)), Error.None)
	testing.expect_value(t, observe(&rs).mode, dst.Mode.Empty)
	testing.expect(t, !has_full_fill(&rs), "Empty: no full-viewport decoration")
	// Undersized.
	testing.expect_value(t, replace_source(&rs, fixture_input(f)), Error.None)
	_, re := on_resize(&rs, 319, 200, 1, 319, 200)
	testing.expect_value(t, re, Error.None)
	testing.expect_value(t, observe(&rs).mode, dst.Mode.Undersized)
	testing.expect(t, !has_full_fill(&rs), "Undersized: no full-viewport decoration")
	// Ordinary scene: focused selected control has no inner white stroke.
	os: Scene
	testing.expect_value(t, init(&os, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&os)
	testing.expect_value(t, replace_source(&os, fixture_input(f)), Error.None)
	ox, oy, ook := replay_point(&os, dst.Target{.Range, 1, .Cost})
	testing.expect(t, ook)
	_, down_err := on_pointer(&os, .Down, ox, oy)
	_, up_err := on_pointer(&os, .Up, ox, oy)
	testing.expect_value(t, down_err, Error.None)
	testing.expect_value(t, up_err, Error.None)
	any_stroke := false
	selected := false
	for cmd in view(&os).commands {
		if cmd.kind == .Target && target_of_id(&os, cmd.id) == (dst.Target{.Range, 1, .Cost}) {
			selected = cmd.color == C_BTN_ON
		}
		if cmd.kind == .Target && inner_focus_edges(&os, rect_of(cmd)) > 0 {
			any_stroke = true
		}
	}
	testing.expect(t, selected, "ordinary selected Week target has selected fill")
	testing.expect(t, !any_stroke, "ordinary scene has no resident inner stroke")
}

@(test)
resident_refresh_preserves_range_when_undersized :: proc(t: ^testing.T) {
	f := fixture_make()
	defer fixture_destroy(&f)
	s: Scene
	if !testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None) { return }
	defer destroy(&s)
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	x, y, ok := replay_point(&s, dst.Target{.Range, 2, .Cost})
	if !testing.expect(t, ok) { return }
	for k in ([2]dst.Pointer_Kind{.Down, .Up}) {
		_, e := on_pointer(&s, k, x, y)
		testing.expect_value(t, e, Error.None)
	}
	_, e := on_resize(&s, 319, 200, 1, 319, 200)
	testing.expect_value(t, e, Error.None)
	before := observe(&s)
	testing.expect_value(t, before.state.range, dst.Range.Days30)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	after := observe(&s)
	testing.expect_value(t, after.state.generation, before.state.generation + 1)
	testing.expect_value(t, after.state.range, before.state.range)
	_, e = on_resize(&s, 960, 720, 1, 960, 720)
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, observe(&s).state.range, before.state.range)
}

@(test)
resident_refresh_preserves_inactive_range :: proc(t: ^testing.T) {
	f := fixture_make()
	defer fixture_destroy(&f)
	for range_index in ([2]i64{0, 2}) {
		s: Scene
		testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
		defer destroy(&s)
		testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
		x, y, ok := find_target_point(&s, dst.Target{.Range, range_index, .Cost})
		if !testing.expect(t, ok) { return }
		_, e1 := on_pointer(&s, .Down, x, y)
		_, e2 := on_pointer(&s, .Up, x, y)
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, e2, Error.None)
		before := observe(&s).state.range
		testing.expect_value(t, i64(before), range_index)
		_, e := on_active(&s, false)
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
		testing.expect_value(t, observe(&s).state.range, before)
		prior := observe(&s)
		regrouped := fixture_input(f)
		regrouped.grouping = .Models
		testing.expect_value(t, replace_source(&s, regrouped), Error.None)
		testing.expect_value(t, observe(&s).state.range, before)
		testing.expect_value(t, observe(&s).state.generation, prior.state.generation + 1)
		testing.expect_value(t, s.src.grouping, Grouping.Models)
	}
}

@(test)
resident_refresh_reindexes_after_inactive :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	if !testing.expect_value(t, init_resident(&s, 1024, 760, 1, context.allocator), Error.None) { return }
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	g := fixture_make(fixture_row(day_instant(31, 12, 0), "0", "1", 1, 1, 1, 1, false, "m", {}))
	defer fixture_destroy(&g)
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	x, y, ok := find_target_point(&s, dst.Target{.Provider, 2, .Cost})
	if !testing.expect(t, ok) { return }
	for k in ([2]dst.Pointer_Kind{.Down, .Up}) {
		_, e := on_pointer(&s, k, x, y)
		testing.expect_value(t, e, Error.None)
	}
	testing.expect_value(t, s.st.provider, i64(2))
	_, e := on_active(&s, false)
	testing.expect_value(t, e, Error.None)
	before := observe(&s)
	if !testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.None) { return }
	after := observe(&s)
	testing.expect_value(t, after.state.generation, before.state.generation + 1)
	testing.expect_value(t, after.state.range, before.state.range)
	testing.expect_value(t, after.state.sx, min(before.state.sx, after.max_sx))
	testing.expect_value(t, after.state.provider, i64(3))
	_, e = on_active(&s, true)
	testing.expect_value(t, e, Error.None)
	x, y, ok = find_target_point(&s, dst.Target{.Day, 5, .Cost})
	if !testing.expect(t, ok) { return }
	_, e = on_pointer(&s, .Move, x, y)
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, observe(&s).detail_day, i64(5))
	testing.expect_value(t, s.src.dates[29], f.days[29].date)
	v, found := query_view(&s, after.state.range, after.state.provider)
	if testing.expect(t, found) {
		testing.expect_value(t, v.days[6].tokens, u64(200))
		testing.expect_value(t, usd_text(v.days[6].t.cost), "2.0001")
	}
}

@(test)
resident_refresh_reacquires_metric_hover :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make()
	defer fixture_destroy(&f)
	s: Scene
	if !testing.expect_value(t, init_resident(&s, 1024, 760, 1, context.allocator), Error.None) { return }
	defer destroy(&s)
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	for metric in ([2]dst.Metric{.Cost, .Tokens}) {
		target := dst.Target{.Day, 5, metric}
		x, y, ok := find_target_point(&s, target)
		if !testing.expect(t, ok) { return }
		_, err := on_pointer(&s, .Move, x, y)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, observe(&s).state.hover, target)
		testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
		testing.expect_value(t, observe(&s).state.hover, dst.Target{})
		testing.expect_value(t, observe(&s).detail_day, i64(6))
		x, y, ok = find_target_point(&s, target)
		if !testing.expect(t, ok) { return }
		_, err = on_pointer(&s, .Move, x, y)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, observe(&s).state.hover, target)
		testing.expect_value(t, observe(&s).detail_day, i64(5))
		// Move the page, then find the hit again from the newly committed geometry.
		old_sy := observe(&s).state.sy
		_, err = on_wheel(&s, x, y, 0, -20, true)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, observe(&s).state.sy, old_sy + 20)
		testing.expect_value(t, observe(&s).state.hover, dst.Target{})
		x, y, ok = find_target_point(&s, target)
		if !testing.expect(t, ok) { return }
		_, err = on_pointer(&s, .Move, x, y)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, observe(&s).state.hover, target)
		testing.expect_value(t, observe(&s).detail_day, i64(5))
		testing.expect(t, has_label(view(&s), "2026-03-30 · Estimated"))
	}
}

center :: proc(r: dst.Rect_I) -> (f64, f64) {
	return f64(r.x) + f64(r.w) / 2, f64(r.y) + f64(r.h) / 2
}

@(test)
resident_error_keeps_toolbar_live :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	in_ := fixture_input(f)
	in_.history_days = 30
	testing.expect_value(t, replace_source(&s, in_), Error.None)
	testing.expect_value(t, set_status(&s, .Error, "Disk offline"), Error.None)
	testing.expect_value(t, observe(&s).mode, dst.Mode.Error)
	for action in ([5]Toolbar{.Settings, .Refresh, .Previous, .Next, .Latest}) {
		x, y := center(toolbar_slot(960, action))
		testing.expect_value(t, toolbar_hit(&s, x, y), action)
	}
	// The grouping button needs a catalog and stays inert.
	x, y := center(toolbar_slot(960, .Group))
	testing.expect_value(t, toolbar_hit(&s, x, y), Toolbar.None)
	// Without history, Next and Latest stay dead.
	t2: Scene
	testing.expect_value(t, init_resident(&t2, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&t2)
	testing.expect_value(t, set_status(&t2, .Error, "x"), Error.None)
	x, y = center(toolbar_slot(960, .Next))
	testing.expect_value(t, toolbar_hit(&t2, x, y), Toolbar.None)
	x, y = center(toolbar_slot(960, .Refresh))
	testing.expect_value(t, toolbar_hit(&t2, x, y), Toolbar.Refresh)
}

@(test)
resident_error_roundtrip_keeps_view :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	// Month range and the second provider.
	x, y, ok := replay_point(&s, dst.Target{.Range, 2, .Cost})
	testing.expect(t, ok)
	_, _ = on_pointer(&s, .Down, x, y)
	_, _ = on_pointer(&s, .Up, x, y)
	x, y, ok = replay_point(&s, dst.Target{.Provider, 2, .Cost})
	testing.expect(t, ok)
	_, _ = on_pointer(&s, .Down, x, y)
	_, _ = on_pointer(&s, .Up, x, y)
	before := observe(&s).state
	testing.expect_value(t, before.range, dst.Range.Days30)
	testing.expect_value(t, before.provider, i64(2))
	testing.expect_value(t, set_status(&s, .Error, "Disk offline"), Error.None)
	st := observe(&s).state
	testing.expect_value(t, st.range, dst.Range.Days30)
	testing.expect_value(t, st.provider, i64(2))
	f2 := fixture_make()
	defer fixture_destroy(&f2)
	testing.expect_value(t, replace_source(&s, fixture_input(f2)), Error.None)
	after := observe(&s).state
	testing.expect_value(t, after.range, dst.Range.Days30)
	testing.expect_value(t, after.provider, i64(2))
	testing.expect_value(t, after.status, dst.Status.Ready)
}

@(test)
resident_identical_refresh_keeps_pin :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	// Focus the day cursor (last tab stop) and pin the latest day.
	_, _ = on_key(&s, dst.KEY_TAB, {.Shift}, false)
	_, _ = on_key(&s, dst.KEY_RETURN, {}, false)
	testing.expect_value(t, observe(&s).state.pin, i64(6))
	// An identical refresh keeps the pin.
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	testing.expect_value(t, observe(&s).state.pin, i64(6))
	// The window slides forward one day: the same date is now index 5.
	f2 := fixture_make()
	defer fixture_destroy(&f2)
	for i in 0 ..< 30 {
		d := &f2.days[i]
		d.start.secs += 86400
		d.end.secs += 86400
		d.date = uw.date_from_ordinal(uw.date_ordinal(d.date) + 1)
	}
	f2.offsets[0] = uw.OffsetSegment{f2.days[0].start, f2.days[29].end, 0}
	in2 := fixture_input(f2)
	testing.expect_value(t, replace_source(&s, in2), Error.None)
	testing.expect_value(t, observe(&s).state.pin, i64(5))
	// A pin that scrolled out of the window is dropped.
	f3 := fixture_make()
	defer fixture_destroy(&f3)
	for i in 0 ..< 30 {
		d := &f3.days[i]
		d.start.secs += 86400 * 8
		d.end.secs += 86400 * 8
		d.date = uw.date_from_ordinal(uw.date_ordinal(d.date) + 8)
	}
	f3.offsets[0] = uw.OffsetSegment{f3.days[0].start, f3.days[29].end, 0}
	testing.expect_value(t, replace_source(&s, fixture_input(f3)), Error.None)
	testing.expect_value(t, observe(&s).state.pin, i64(-1))
}

@(test)
resident_pointer_press_does_not_rebuild :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	x, y, ok := replay_point(&s, dst.Target{.Provider, 1, .Cost})
	testing.expect(t, ok)
	out, e := on_pointer(&s, .Down, x, y)
	testing.expect_value(t, e, Error.None)
	// Only the press candidate moved: nothing to redraw.
	testing.expect(t, !out.changed)
	testing.expect(t, s.st.press.valid)
	out, e = on_pointer(&s, .Up, x, y)
	testing.expect_value(t, e, Error.None)
	testing.expect(t, out.changed)
}

@(test)
source_rejects_negative_history_days :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	in_ := fixture_input(f)
	in_.history_days = -1
	testing.expect_value(t, replace_source(&s, in_), Error.Malformed)
	testing.expect_value(t, observe(&s).mode, dst.Mode.Loading)
}

@(test)
closed_scene_reports_closed_before_invalid :: proc(t: ^testing.T) {
	s: Scene
	_, e := on_resize(&s, -1, 5, 1, 0, 0)
	testing.expect_value(t, e, Error.Closed)
	_, e = on_pointer(&s, .Move, math.nan_f64(), 0)
	testing.expect_value(t, e, Error.Closed)
}

@(test)
resident_quad_budget_degrades_gracefully :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rows := make([dynamic]uw.SessionRecord, context.temp_allocator)
	for i in 0 ..< 40 {
		name := fmt.tprintf("model-%02d", i)
		append(&rows, fixture_row(day_instant(31, 23, 45), "A", "1.5", 10, 2, 3, 5, false, name, {}))
	}
	f := fixture_make(..rows[:])
	defer fixture_destroy(&f)
	counts: [3]int
	for budget, i in ([3]int{0, 32768, 4096}) {
		s: Scene
		testing.expect_value(t, init_resident(&s, 3008, 1650, 2, context.allocator), Error.None)
		s.quad_budget = budget
		in_ := fixture_input(f)
		in_.grouping = .Models
		testing.expect_value(t, replace_source(&s, in_), Error.None)
		quads := make([]gpu.Quad, 200_000, context.temp_allocator)
		n, pe := project(&s, quads)
		testing.expect_value(t, pe, bridge.Project_Error.None)
		counts[i] = n
		destroy(&s)
	}
	testing.expect(t, counts[1] <= counts[0], "budgeted frame is never larger")
	testing.expect(t, counts[2] < counts[0], "a tight budget degrades corners and rings")
}

@(test)
resident_formatting_keeps_figures_whole :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	row := fixture_row(day_instant(31, 23, 45), "A", "987.65432199", 10, 2, 3, 5, false, "m", {})
	f := fixture_make(row)
	defer fixture_destroy(&f)
	in_ := fixture_input(f)
	in_.budget = Budget{configured = true, measured = true, spend = row.cost, limit = uw.Decimal{mag = 500, scale = 0}}
	d, _ := uw.decimal_parse("123.45678925")
	in_.budget.spend = d
	testing.expect_value(t, replace_source(&s, in_), Error.None)
	v := view(&s)
	testing.expect(t, has_label(v, "$989.65"), "chart peak (987.65432199 + the fixture's 2.0001) is rounded to cents")
	testing.expect(t, has_label(v, "$123.46 / $500"), "budget card keeps the limit whole")
}

@(test)
resident_granularity_yesterday_arrows_and_group_scroll_reset :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make(
		fixture_row(day_instant(31, 9, 15), "A", "1.25", 100, 20, 0, 0, false, "m-alpha", {}),
		fixture_row(day_instant(31, 14, 30), "B", "2.50", 200, 40, 0, 0, false, "m-beta", {}),
	)
	defer fixture_destroy(&f)

	// 1. 15m granularity renders sub-day chart headings and buckets without leaks.
	in15 := fixture_input(f)
	in15.granularity = .Min15
	in15.subday_sessions = in15.sessions
	testing.expect_value(t, replace_source(&s, in15), Error.None)
	testing.expect(t, has_label(view(&s), "15m cost (USD)"), "15m cost heading")
	testing.expect(t, has_label(view(&s), "15m tokens"), "15m tokens heading")
	testing.expect(t, has_label(view(&s), "Yest"), "Yesterday button visible")
	testing.expect(t, has_label(view(&s), "15m"), "15m granularity button visible")

	// 2. Yesterday mode (Today range + history_days = 1) shows Yesterday caption.
	testing.expect_value(t, select_range(&s, .Today), Error.None)
	in_yest := fixture_input(f)
	in_yest.history_days = 1
	testing.expect_value(t, replace_source(&s, in_yest), Error.None)
	testing.expect(t, has_label(view(&s), "Yesterday"), "Yesterday caption")

	// 3. Left/Right arrows switch Range and Provider when focused.
	_, _ = on_active(&s, true)
	_, _ = on_key(&s, 48, {}, false) // Tab -> Range 0 (Today)
	testing.expect_value(t, observe(&s).state.focus, dst.Focus{.Range, 0})
	out_r, err_r := on_key(&s, 124, {}, false) // Right -> Week
	testing.expect(t, err_r == .None && out_r.reject == .None)
	testing.expect_value(t, observe(&s).state.range, dst.Range.Days7)

	// 4. Switching Agents -> Models while scrolled resets sy to 0 so all models are visible.
	s.st.sy = 240
	in_models := fixture_input(f)
	in_models.grouping = .Models
	testing.expect_value(t, replace_source(&s, in_models), Error.None)
	testing.expect_value(t, observe(&s).state.sy, i64(0))
	testing.expect(t, has_label(view(&s), "m-alpha") && has_label(view(&s), "m-beta"), "all models visible")

	// 5. Folding the Filters left pane hides sidebar labels and expands content width.
	testing.expect(t, !observe(&s).state.sidebar_folded)
	testing.expect_value(t, toggle_sidebar(&s), Error.None)
	testing.expect(t, observe(&s).state.sidebar_folded)
	testing.expect(t, !has_label(view(&s), "Filters"), "Filters panel hidden when folded")
	testing.expect(t, has_label(view(&s), "»"), "expand button visible when folded")
	testing.expect_value(t, toggle_sidebar(&s), Error.None)
	testing.expect(t, !observe(&s).state.sidebar_folded && has_label(view(&s), "Filters"), "Filters restored")
}

@(test)
resident_hidden_providers_compact_layout_and_yesterday_preserve :: proc(t: ^testing.T) {
	// Provider A has usage only on Mar 30 (yesterday), not Mar 31 (today).
	// Provider B has usage on Mar 31 (today).
	f := fixture_make(
		fixture_row(day_instant(30, 10, 0), "A", "1.00", 100, 20, 0, 0, false, "m-a", {}),
		fixture_row(day_instant(31, 10, 0), "B", "2.00", 200, 40, 0, 0, false, "m-b", {}),
	)
	defer fixture_destroy(&f)

	s: Scene
	testing.expect_value(t, init_resident(&s, 640, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)

	// In Week mode, both A and B are visible; select A (index 1).
	ok_sel, err_sel := select_provider(&s, "A")
	testing.expect(t, ok_sel && err_sel == .None)
	testing.expect_value(t, observe(&s).state.provider, i64(1))

	// Clicking Yesterday calls select_range(.Today, preserve_provider = true):
	// A must stay selected until the Yesterday source arrives (even though A is
	// empty on Today).
	testing.expect_value(t, select_range(&s, .Today, preserve_provider = true), Error.None)
	testing.expect_value(t, observe(&s).state.provider, i64(1))

	// Narrow layout (< 740) uses visible_provider_count (1 on Today: only B)
	// rather than total catalog size (2), avoiding wasted vertical padding.
	vis := dst.visible_provider_count(s.st, source_info(&s.src))
	testing.expect_value(t, vis, i64(1))
	l_vis, ok1 := dst.layout_compute(640, 720, vis, true)
	l_all, ok2 := dst.layout_compute(640, 720, 2, true)
	testing.expect(t, ok1 && ok2)
	testing.expect(t, l_vis.content_h < l_all.content_h, "narrow resident layout compacts hidden provider height")

	// Ordinary range switch to Today (preserve_provider = false) resets empty A -> All (0).
	testing.expect_value(t, select_range(&s, .Days7), Error.None)
	ok_sel2, err_sel2 := select_provider(&s, "A")
	testing.expect(t, ok_sel2 && err_sel2 == .None)
	testing.expect_value(t, select_range(&s, .Today), Error.None)
	testing.expect_value(t, observe(&s).state.provider, i64(0))
}
