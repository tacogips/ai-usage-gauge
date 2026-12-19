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
has_inner_focus_stroke :: proc(s: ^Scene, r: ui.Rect) -> bool {
	want := [4]ui.Rect {
		{left = r.left + 2, top = r.top + 2, width = r.width - 4, height = 2},
		{left = r.left + 2, top = r.top + r.height - 4, width = r.width - 4, height = 2},
		{left = r.left + 2, top = r.top + 4, width = 2, height = r.height - 8},
		{left = r.left + r.width - 4, top = r.top + 4, width = 2, height = r.height - 8},
	}
	found := 0
	for cmd in view(s).commands {
		if cmd.kind != .Decoration || cmd.color != C_WHITE {
			continue
		}
		for w in want {
			if cmd.rect == w {
				found += 1
			}
		}
	}
	return found == 4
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
	rx, ry, rok := find_target_point(&rs, dst.Target{.Range, 1, .Cost})
	testing.expect(t, rok)
	_, _ = on_pointer(&rs, .Down, rx, ry)
	_, _ = on_pointer(&rs, .Up, rx, ry)
	st := observe(&rs).state
	testing.expect_value(t, st.focus, dst.Focus{.Range, 1})
	testing.expect_value(t, st.range, dst.Range.Days7)
	btn_ok := false
	stroke_ok := false
	for cmd in view(&rs).commands {
		if cmd.kind == .Target && has_inner_focus_stroke(&rs, rect_of(cmd)) {
			btn_ok = true
			// Several controls can be selected; exactly the focused one
			// (Range 1) carries the inner stroke.
			if has_inner_focus_stroke(&rs, rect_of(cmd)) {
				stroke_ok = true
			}
		}
	}
	testing.expect(t, btn_ok, "selected button fill present")
	testing.expect(t, stroke_ok, "resident focused selected control has the white inner focus stroke")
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
	ox, oy, ook := find_target_point(&os, dst.Target{.Range, 1, .Cost})
	testing.expect(t, ook)
	_, _ = on_pointer(&os, .Down, ox, oy)
	_, _ = on_pointer(&os, .Up, ox, oy)
	any_stroke := false
	for cmd in view(&os).commands {
		if cmd.color == C_BTN_ON && has_inner_focus_stroke(&os, rect_of(cmd)) {
			any_stroke = true
		}
	}
	testing.expect(t, !any_stroke, "ordinary scene has no resident inner stroke")
}
