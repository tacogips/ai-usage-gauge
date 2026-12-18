package dashboard_scene

// Additional offscreen baseline: projection and pixel boxes, repeated-build
// determinism across sizes and scales (commands, clips, IDs and label bitmap
// bytes), contrasting ink across modes, clipped and newly exposed picking, and
// the remaining admission and buffer-poisoning cases. Windowless: nothing here
// opens a window or touches the GPU.

import "core:mem"
import "core:strings"
import "core:testing"
import dst "state"
import uw "../usage_windows"
import bridge "../../vendor/gekko/bridge"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

Size :: struct {
	w, h: i64,
}

SIZES := [?]Size{{1024, 760}, {375, 600}, {320, 200}, {319, 200}, {320, 199}}

// ------------------------------------------------- projection and pixel boxes

@(test)
test_project_and_pixel_boxes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for scale in i64(1) ..= 2 {
		s: Scene
		f := ready_scene(t, &s, 1024, 760, scale)
		defer fixture_destroy(&f)
		defer destroy(&s)

		quads: [4096]gpu.Quad
		n, err := project(&s, quads[:])
		testing.expect_value(t, err, bridge.Project_Error.None)
		testing.expect(t, n > 0 && n <= len(view(&s).commands))

		// Too little room: nothing written, the required count is reported.
		short: [1]gpu.Quad
		need, serr := project(&s, short[:])
		testing.expect_value(t, serr, bridge.Project_Error.Short_Output)
		testing.expect_value(t, need, n)

		pw := int(1024 * scale)
		ph := int(760 * scale)
		teal_seen := false
		indigo_seen := false
		for q in quads[:n] {
			box, ok := gpu.quad_pixel_box(q, 1024, 760, pw, ph)
			testing.expect(t, ok)
			testing.expect(t, box.left >= 0 && box.top >= 0 && box.left < box.right && box.top < box.bottom)
			testing.expect(t, box.right <= pw && box.bottom <= ph)
			whole := q.bounds.x == f64(i64(q.bounds.x)) && q.bounds.y == f64(i64(q.bounds.y)) && q.bounds.width == f64(i64(q.bounds.width)) && q.bounds.height == f64(i64(q.bounds.height))
			if whole && q.bounds.x >= 0 && q.bounds.y >= 0 && q.bounds.x + q.bounds.width <= 1024 && q.bounds.y + q.bounds.height <= 760 {
				// Integral bounds inside the viewport map to exactly bounds * scale.
				sc := f64(scale)
				testing.expect_value(t, box.left, int(q.bounds.x * sc))
				testing.expect_value(t, box.top, int(q.bounds.y * sc))
				testing.expect_value(t, box.right, int((q.bounds.x + q.bounds.width) * sc))
				testing.expect_value(t, box.bottom, int((q.bounds.y + q.bounds.height) * sc))
			}
			if q.rgba == [4]f32(C_TEAL) && q.bounds.height > 8 {
				// The latest day's cost bar: 129 x 120 pt at x = 76 + 797.
				teal_seen = true
				testing.expect(t, box.bottom - box.top >= int(8 * scale))
				testing.expect(t, box.right > box.left)
				testing.expect(t, box.bottom - box.top >= int(8 * scale))
			}
			if q.rgba == [4]f32(C_INDIGO) && q.bounds.height > 8 {
				indigo_seen = true
				testing.expect(t, box.bottom - box.top >= int(8 * scale))
			}
		}
		testing.expect(t, teal_seen, "cost bar quad missing")
		testing.expect(t, indigo_seen, "token bar quad missing")

		// Committed target colors match the semantic chart colors.
		c, ok := find_day_command(view(&s), &s, 6, .Cost)
		testing.expect(t, ok)
		testing.expect_value(t, c.color, C_TEAL)
		c, ok = find_day_command(view(&s), &s, 6, .Tokens)
		testing.expect(t, ok)
		testing.expect_value(t, c.color, C_INDIGO)

		// A closed scene projects nothing.
		destroy(&s)
		_, cerr := project(&s, quads[:])
		testing.expect_value(t, cerr, bridge.Project_Error.Closed)
	}
}

// --------------------------------------------- determinism across size and scale

bitmaps_equal :: proc(a, b: ^Label, scale: f64) -> bool {
	ba, bb: text.Bitmap
	if text.rasterize(&ba, a.line, a.color, {scale, scale}) != .None {
		return false
	}
	defer text.bitmap_destroy(&ba)
	if text.rasterize(&bb, b.line, b.color, {scale, scale}) != .None {
		return false
	}
	defer text.bitmap_destroy(&bb)
	if ba.width != bb.width || ba.height != bb.height || ba.stride != bb.stride || ba.left != bb.left || ba.top != bb.top {
		return false
	}
	return mem.compare(ba.pixels, bb.pixels) == 0
}

@(test)
test_repeated_builds_deterministic_everywhere :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for sz in SIZES {
		for scale in i64(1) ..= 2 {
			s1, s2: Scene
			f1 := ready_scene(t, &s1, sz.w, sz.h, scale)
			f2 := ready_scene(t, &s2, sz.w, sz.h, scale)
			defer fixture_destroy(&f1)
			defer fixture_destroy(&f2)
			defer destroy(&s1)
			defer destroy(&s2)
			// A rebuild of the first scene with identical inputs.
			f3 := fixture_make()
			defer fixture_destroy(&f3)
			testing.expect_value(t, replace_source(&s1, fixture_input(f3)), Error.None)

			a := view(&s1)
			b := view(&s2)
			testing.expectf(t, len(a.commands) == len(b.commands), "%vx%v@%v command count", sz.w, sz.h, scale)
			for i in 0 ..< min(len(a.commands), len(b.commands)) {
				ca, cb := a.commands[i], b.commands[i]
				testing.expect_value(t, ca.kind, cb.kind)
				testing.expect_value(t, ca.rect, cb.rect)
				testing.expect_value(t, ca.color, cb.color)
				testing.expect_value(t, ca.id, cb.id)
				testing.expect_value(t, ca.clip.b, cb.clip.b)
				testing.expect_value(t, ca.clip.empty, cb.clip.empty)
			}
			testing.expectf(t, len(a.labels) == len(b.labels), "%vx%v@%v label count", sz.w, sz.h, scale)
			for i in 0 ..< min(len(a.labels), len(b.labels)) {
				la, lb := &a.labels[i], &b.labels[i]
				testing.expect_value(t, la.text, lb.text)
				testing.expect_value(t, la.cell, lb.cell)
				testing.expect_value(t, la.clip, lb.clip)
				testing.expect_value(t, la.pen, lb.pen)
				testing.expect_value(t, la.color, lb.color)
				testing.expectf(t, bitmaps_equal(la, lb, f64(scale)), "label %q bitmap differs", la.text)
			}
		}
	}
}

// ------------------------------------------------------------- ink and contrast

luma :: proc(c: [4]f32) -> f64 {
	return 0.2126 * f64(c[0]) + 0.7152 * f64(c[1]) + 0.0722 * f64(c[2])
}

// The last painted non-thin command under the label's clip center, else the canvas.
backdrop_of :: proc(v: View, l: Label) -> [4]f32 {
	cx := f64(l.clip.x) + f64(l.clip.w) / 2
	cy := f64(l.clip.y) + f64(l.clip.h) / 2
	out := [4]f32(C_BG)
	for c in v.commands {
		if c.clip.empty || c.color[3] == 0 {
			continue
		}
		rb, ok := ui.rect_bounds(c.rect)
		if !ok || rb.x1 - rb.x0 <= 3 || rb.y1 - rb.y0 <= 3 {
			continue
		}
		x0 := f64(max(rb.x0, c.clip.b.x0))
		y0 := f64(max(rb.y0, c.clip.b.y0))
		x1 := f64(min(rb.x1, c.clip.b.x1))
		y1 := f64(min(rb.y1, c.clip.b.y1))
		if cx >= x0 && cx < x1 && cy >= y0 && cy < y1 {
			out = c.color
		}
	}
	return out
}

@(test)
test_ink_and_contrast_across_modes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for sz in SIZES {
		for scale in i64(1) ..= 2 {
			// Normal: every label has visible ink and contrasts with its backdrop.
			{
				s: Scene
				f := ready_scene(t, &s, sz.w, sz.h, scale)
				v := view(&s)
				mode := observe(&s).mode
				for l in v.labels {
					testing.expectf(t, ink_in_clip(t, l, int(scale)) > 0, "%q no ink %vx%v@%v", l.text, sz.w, sz.h, scale)
					if mode == .Normal {
						d := luma(l.color) - luma(backdrop_of(v, l))
						testing.expectf(t, d > 0.3 || d < -0.3, "%q low contrast %v on %vx%v", l.text, d, sz.w, sz.h)
					}
				}
				check_labels(t, &s)
				// Scrolled to the end of the document.
				for _ in 0 ..< 8 {
					_, _ = on_key(&s, dst.KEY_PAGE_DOWN, {}, false)
				}
				v = view(&s)
				for l in v.labels {
					testing.expectf(t, ink_in_clip(t, l, int(scale)) > 0, "scrolled %q no ink %vx%v@%v", l.text, sz.w, sz.h, scale)
				}
				check_labels(t, &s)
				fixture_destroy(&f)
				destroy(&s)
			}
			// Loading, Error and Empty keep their messages visible.
			{
				s: Scene
				testing.expect_value(t, init(&s, sz.w, sz.h, scale), Error.None)
				for l in view(&s).labels {
					testing.expectf(t, ink_in_clip(t, l, int(scale)) > 0, "loading %q no ink", l.text)
				}
				testing.expect_value(t, set_status(&s, .Error, "Disk offline"), Error.None)
				for l in view(&s).labels {
					testing.expectf(t, ink_in_clip(t, l, int(scale)) > 0, "error %q no ink", l.text)
				}
				g := fixture_only()
				testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.None)
				for l in view(&s).labels {
					testing.expectf(t, ink_in_clip(t, l, int(scale)) > 0, "empty %q no ink", l.text)
				}
				fixture_destroy(&g)
				destroy(&s)
			}
		}
	}
}

// -------------------------------------------------- clipped and exposed picks

// Independent expectation: the last (topmost) target command whose rectangle
// intersected with its clip contains the point, half-open, inside the viewport.
expected_target :: proc(s: ^Scene, x, y: f64) -> dst.Target {
	res: dst.Target
	if !(x >= 0 && x < f64(s.st.vp.w) && y >= 0 && y < f64(s.st.vp.h)) {
		return res
	}
	for c in ui.window_commands(&s.win) {
		if c.kind != .Target || c.clip.empty {
			continue
		}
		rb, ok := ui.rect_bounds(c.rect)
		if !ok {
			continue
		}
		x0 := f64(max(rb.x0, c.clip.b.x0))
		y0 := f64(max(rb.y0, c.clip.b.y0))
		x1 := f64(min(rb.x1, c.clip.b.x1))
		y1 := f64(min(rb.y1, c.clip.b.y1))
		if x >= x0 && x < x1 && y >= y0 && y < y1 {
			res = target_of_id(s, c.id)
		}
	}
	return res
}

check_picks_everywhere :: proc(t: ^testing.T, s: ^Scene, scale: i64, tag: string) {
	pw := int(s.st.vp.w * scale)
	ph := int(s.st.vp.h * scale)
	sc := f64(scale)
	for py := 0; py < ph; py += 11 {
		for px := 0; px < pw; px += 11 {
			x := (f64(px) + 0.5) / sc
			y := (f64(py) + 0.5) / sc
			r, e := pick(s, x, y)
			if e != .None {
				testing.expectf(t, false, "%s pick error %v", tag, e)
				return
			}
			want := expected_target(s, x, y)
			if r.target != want {
				testing.expectf(t, false, "%s pixel (%v,%v): got %v want %v", tag, px, py, r.target, want)
				return
			}
		}
	}
}

@(test)
test_pick_matches_clipped_and_scrolled_geometry :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for sz in [?]Size{{375, 600}, {320, 200}} {
		for scale in i64(1) ..= 2 {
			s: Scene
			f := ready_scene(t, &s, sz.w, sz.h, scale)
			defer fixture_destroy(&f)
			defer destroy(&s)
			check_picks_everywhere(t, &s, scale, "initial")
			// Thirty days overflow horizontally; walk the day cursor to the first
			// column so older bars are newly exposed and newer ones clipped away.
			px, py, ok := find_target_point(&s, dst.Target{.Range, 2, .Cost})
			testing.expect(t, ok)
			_, _ = on_pointer(&s, .Down, px, py)
			_, _ = on_pointer(&s, .Up, px, py)
			testing.expect_value(t, observe(&s).state.range, dst.Range.Days30)
			check_picks_everywhere(t, &s, scale, "30 days")
			for _ in 0 ..< 40 {
				if observe(&s).state.focus.kind == .Day {
					break
				}
				_, _ = on_key(&s, dst.KEY_TAB, {}, false)
			}
			_, _ = on_key(&s, dst.KEY_HOME, {}, false)
			check_picks_everywhere(t, &s, scale, "home")
			_, _ = on_key(&s, dst.KEY_END, {}, false)
			check_picks_everywhere(t, &s, scale, "end")
			_, _ = on_key(&s, dst.KEY_PAGE_DOWN, {}, false)
			check_picks_everywhere(t, &s, scale, "paged")
			// Breakdown rows are display-only: picking inside them is always a Miss
			// unless a target covers the point (the property above), never a row.
			for c in view(&s).commands {
				if c.kind == .Target {
					testing.expect(t, target_of_id(&s, c.id).kind != .None)
				}
			}
		}
	}
}

// ------------------------------------------------------- admission and poisoning

@(test)
test_additional_admission_cases :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	f := ready_scene(t, &s, 1024, 760, 1)
	defer fixture_destroy(&f)
	defer destroy(&s)
	before := observe(&s)
	cmds := len(view(&s).commands)

	reject_any :: proc(t: ^testing.T, s: ^Scene, g: Fixture, before: Observation, cmds: int, tag: string) {
		e := replace_source(s, fixture_input(g))
		testing.expectf(t, e != .None, "%s was admitted", tag)
		testing.expect_value(t, observe(s), before)
		testing.expect_value(t, len(view(s).commands), cmds)
	}

	// Bad timestamp (nanoseconds out of range) is malformed.
	{
		row := fixture_row(day_instant(31, 1, 0), "A", "1", 1, 1, 1, 1, false, "m", {})
		row.timestamp.nanos = 1_000_000_000
		g := fixture_make(row)
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.Malformed)
		testing.expect_value(t, observe(&s), before)
	}
	// Invalid decimal (scale beyond 28 digits).
	{
		row := fixture_row(day_instant(31, 1, 0), "A", "1", 1, 1, 1, 1, false, "m", {})
		row.cost = uw.Decimal {
			mag   = 1,
			scale = 40,
		}
		g := fixture_make(row)
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.Malformed)
		testing.expect_value(t, observe(&s), before)
	}
	// Cross-group token overflow: two providers on one day exceed u64 together.
	{
		g := fixture_only(
			fixture_row(day_instant(31, 1, 0), "A", "1", max(u64), 0, 0, 0, false, "m", {}),
			fixture_row(day_instant(31, 2, 0), "B", "1", 1, 0, 0, 0, false, "m", {}),
		)
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.Token_Overflow)
		testing.expect_value(t, observe(&s), before)
	}
	// Cross-day token overflow in the 30-day total.
	{
		g := fixture_only(
			fixture_row(day_instant(2, 1, 0), "A", "1", max(u64), 0, 0, 0, false, "m", {}),
			fixture_row(day_instant(31, 1, 0), "A", "1", 1, 0, 0, 0, false, "m", {}),
		)
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.Token_Overflow)
		testing.expect_value(t, observe(&s), before)
	}
	// An empty source whose offsets do not cover the whole interval.
	{
		g := fixture_only()
		defer fixture_destroy(&g)
		g.offsets[0].end = g.days[28].end
		reject_any(t, &s, g, before, cmds, "uncovered empty source")
	}
	// Maximum valid values are admitted and shown exactly.
	{
		g := fixture_only(fixture_row(day_instant(31, 1, 0), "A", "79228162514264337593543950335", max(u64), 0, 0, 0, false, "m", {}))
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.None)
		v, ok := query_view(&s, .Days30, 0)
		testing.expect(t, ok)
		testing.expect_value(t, usd_text(v.total.t.cost), "79228162514264337593543950335")
		testing.expect_value(t, v.total.tokens, max(u64))
		check_labels(t, &s)
	}
	// A same-key point split in two rows keeps every total.
	{
		g := fixture_make()
		defer fixture_destroy(&g)
		for &r in g.sessions {
			if r.agent == "B" && r.cost.scale == 4 {
				r.cost, _ = uw.decimal_parse("1.0000")
				r.input_tokens = 50
				r.output_tokens = 10
				r.cache_creation_tokens = 15
				r.cache_read_tokens = 25
			}
		}
		half := fixture_row(day_instant(31, 23, 45), "B", "1.0001", 50, 10, 15, 25, false, "m3", {})
		split := make([]uw.SessionRecord, len(g.sessions) + 1)
		defer delete(split)
		copy(split, g.sessions)
		split[len(g.sessions)] = half
		in_ := fixture_input(g)
		in_.sessions = split
		testing.expect_value(t, replace_source(&s, in_), Error.None)
		v, _ := query_view(&s, .Days30, 0)
		testing.expect_value(t, usd_text(v.total.t.cost), "3.5551")
		testing.expect_value(t, v.total.tokens, 266)
	}
}

@(test)
test_caller_buffers_poisoned_after_replace :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init(&s, 1024, 760, 1), Error.None)
	defer destroy(&s)

	agent, aerr := strings.clone("HeapAgent")
	testing.expect(t, aerr == nil)
	model, merr := strings.clone("heap-model")
	testing.expect(t, merr == nil)
	g := fixture_only(fixture_row(day_instant(31, 1, 0), "x", "1.5", 3, 4, 5, 6, false, "m", {}))
	g.sessions[0].agent = agent
	g.sessions[0].model = model
	testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.None)
	cmds := len(view(&s).commands)
	nlabels := len(view(&s).labels)
	has_before := has_label(view(&s), "HeapAgent")
	testing.expect(t, has_before)

	// Poison every borrowed byte, then free the caller's storage.
	mem.set(raw_data(agent), 'Z', len(agent))
	mem.set(raw_data(model), 'Z', len(model))
	mem.set(raw_data(g.sessions), 0xAA, len(g.sessions) * size_of(uw.SessionRecord))
	mem.set(raw_data(g.days), 0xAA, len(g.days) * size_of(uw.DayBoundary))
	mem.set(raw_data(g.offsets), 0xAA, len(g.offsets) * size_of(uw.OffsetSegment))
	delete(agent)
	delete(model)
	fixture_destroy(&g)

	testing.expect_value(t, len(view(&s).commands), cmds)
	testing.expect_value(t, len(view(&s).labels), nlabels)
	testing.expect(t, has_label(view(&s), "HeapAgent"))
	cat := catalog(&s)
	testing.expect_value(t, len(cat), 1)
	testing.expect_value(t, cat[0], "HeapAgent")
	v, ok := query_view(&s, .Days30, 1)
	testing.expect(t, ok)
	testing.expect_value(t, usd_text(v.total.t.cost), "1.5")
	testing.expect_value(t, v.total.tokens, 18)
	// Interaction after poisoning still works against the committed copy.
	_, e := on_key(&s, dst.KEY_TAB, {}, false)
	testing.expect_value(t, e, Error.None)
	check_labels(t, &s)
}
