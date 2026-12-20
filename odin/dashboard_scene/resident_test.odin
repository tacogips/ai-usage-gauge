#+test
package dashboard_scene

import "core:testing"
import dst "state"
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
	// Focus the selected range control (default range Days7 = Range 1)
	// by clicking it: focus and selection land together, and the
	// resident white inner stroke appears inside its C_BTN_ON fill.
	rx, ry, rok := replay_point(&rs, dst.Target{.Range, 1, .Cost})
	testing.expect(t, rok)
	_, down_err := on_pointer(&rs, .Down, rx, ry)
	_, up_err := on_pointer(&rs, .Up, rx, ry)
	testing.expect_value(t, down_err, Error.None)
	testing.expect_value(t, up_err, Error.None)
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
	_, down_err = on_pointer(&os, .Down, ox, oy)
	_, up_err = on_pointer(&os, .Up, ox, oy)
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
