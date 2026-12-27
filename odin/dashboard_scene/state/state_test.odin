#+test
package dashboard_state

import "core:testing"
import po "../panel_order"

// Independent expectations: literals derived by hand from design.md, never by
// calling the production decision under test.

@(test)
test_bar_len_boundaries :: proc(t: ^testing.T) {
	// Tokens (scale 0).
	cases := [?]struct {
		h:    i64,
		v, p: u128,
		want: i64,
	} {
		{120, 0, 0, 0}, // zero peak, zero value
		{120, 0, 10, 0},
		{0, 5, 10, 0},
		{120, 1, 1_000_000, 1}, // positive values stay visible
		{120, 10, 10, 120},
		{120, 5, 10, 60},
		{120, 3, 7, 51}, // floor(360/7)
		{16384, 1, 3, 5461},
	}
	for c in cases {
		got, ok := bar_len(c.h, c.v, 0, c.p, 0)
		testing.expectf(t, ok && got == c.want, "bar_len(%v,%v,%v) = %v ok=%v want %v", c.h, c.v, c.p, got, ok, c.want)
	}
	// value above peak, height out of range.
	_, ok := bar_len(120, 11, 0, 10, 0)
	testing.expect(t, !ok)
	_, ok = bar_len(16385, 1, 0, 1, 0)
	testing.expect(t, !ok)
	_, ok = bar_len(-1, 1, 0, 1, 0)
	testing.expect(t, !ok)
}

@(test)
test_bar_len_decimal_scales :: proc(t: ^testing.T) {
	// 0.305 vs 2.0001: floor(120 * 0.305 / 2.0001) = floor(18.298...) = 18.
	got, ok := bar_len(120, 305, 3, 20001, 4)
	testing.expect(t, ok && got == 18)
	// 2.0001 vs 2.0001.
	got, ok = bar_len(120, 20001, 4, 20001, 4)
	testing.expect(t, ok && got == 120)
	// Value with the larger scale: 0.5 vs 0.50 canonical forms never mix, but
	// 1e-28 vs 1 still yields the visible minimum.
	got, ok = bar_len(120, 1, 28, 1, 0)
	testing.expect(t, ok && got == 1)
	// 96-bit limits: max magnitude at scale 28 vs the same value.
	maxm := (u128(1) << 96) - 1
	got, ok = bar_len(16384, maxm, 28, maxm, 28)
	testing.expect(t, ok && got == 16384)
	// value > peak across scales: 1.0 vs 0.99.
	_, ok = bar_len(120, 1, 0, 99, 2)
	testing.expect(t, !ok)
	// bad domains.
	_, ok = bar_len(120, 1, 29, 1, 0)
	testing.expect(t, !ok)
	_, ok = bar_len(120, u128(1) << 96, 0, u128(1) << 96, 0)
	testing.expect(t, !ok)
}

@(test)
test_columns :: proc(t: ^testing.T) {
	// N = 30, W = 720: 24 per column, inset 2 each side (W >= 150).
	x0, x1, ok := column_span(0, 30, 720)
	testing.expect(t, ok && x0 == 2 && x1 == 22)
	x0, x1, ok = column_span(29, 30, 720)
	testing.expect(t, ok && x0 == 698 && x1 == 718)
	// W = 150 = 5N is the first inset width; W = 149 uses zero inset.
	x0, x1, ok = column_span(0, 30, 150)
	testing.expect(t, ok && x0 == 2 && x1 == 3)
	x0, x1, ok = column_span(0, 30, 149)
	testing.expect(t, ok && x0 == 0 && x1 == 4)
	// Zero-width columns are omitted.
	_, _, ok = column_span(0, 30, 29)
	testing.expect(t, !ok)
	// Invalid operands.
	_, _, ok = column_span(0, 0, 10)
	testing.expect(t, !ok)
	_, _, ok = column_span(0, 31, 1000)
	testing.expect(t, !ok)
	_, _, ok = column_span(30, 30, 1000)
	testing.expect(t, !ok)
	// Adjacent columns share seams: partition of the span without inset.
	for w in i64(0) ..< 200 {
		for n in i64(1) ..= 30 {
			testing.expect(t, col_edge(0, n, w) == 0 && col_edge(n, n, w) == w)
		}
	}
}

@(test)
test_metrics_valid :: proc(t: ^testing.T) {
	testing.expect(t, metrics_valid(1024, 760, 1))
	testing.expect(t, metrics_valid(8192, 8192, 2))
	testing.expect(t, !metrics_valid(8193, 100, 2)) // 16386 px
	testing.expect(t, metrics_valid(16384, 16384, 1))
	testing.expect(t, !metrics_valid(16385, 1, 1))
	testing.expect(t, !metrics_valid(100, 100, 3))
	testing.expect(t, !metrics_valid(0, 100, 1))
}

@(test)
test_layout_literals :: proc(t: ^testing.T) {
	l, ok := layout_compute(1024, 760, 2)
	testing.expect(t, ok)
	testing.expect_value(t, l.range_top, 76)
	testing.expect_value(t, l.prov_top, 112)
	testing.expect_value(t, l.cards_top, 152)
	testing.expect_value(t, l.plot[0], Rect_I{76, 250, 928, 120})
	testing.expect_value(t, l.plot[1], Rect_I{76, 426, 928, 120})
	testing.expect_value(t, l.content_h, 796)
	testing.expect_value(t, max_scroll_y(l), 36)
	testing.expect_value(t, max_scroll_x(l, 30), 0)

	l, ok = layout_compute(320, 200, 2)
	testing.expect(t, ok)
	testing.expect_value(t, l.prov_top, 112)
	testing.expect_value(t, l.cards_top, 188)
	testing.expect_value(t, l.plot[0], Rect_I{76, 514, 224, 120})
	testing.expect_value(t, l.plot[1], Rect_I{76, 690, 224, 120})
	testing.expect_value(t, l.content_h, 1100)
	testing.expect_value(t, max_scroll_y(l), 900)
	testing.expect_value(t, max_scroll_x(l, 30), 496)
	testing.expect_value(t, max_scroll_x(l, 7), 0)
	testing.expect_value(t, provider_slot(l, 2), Rect_I{20, 148, 128, 28})

	_, ok = layout_compute(319, 200, 2)
	testing.expect(t, !ok)
	_, ok = layout_compute(320, 199, 2)
	testing.expect(t, !ok)
}

@(test)
test_scroll_axis :: proc(t: ^testing.T) {
	// A positive wheel delta scrolls toward zero. 1 pt = 256.
	off, rem := scroll_axis(10, 0, 256, 100)
	testing.expect(t, off == 9 && rem == 0)
	off, rem = scroll_axis(10, 0, -300, 100)
	testing.expect(t, off == 11 && rem == 44)
	// residue accumulates and carries over
	off, rem = scroll_axis(10, 200, -100, 100)
	testing.expect(t, off == 11 && rem == 44)
	// overshoot discards residue
	off, rem = scroll_axis(99, 0, -1000, 100)
	testing.expect(t, off == 100 && rem == 0)
	// outward residue at an endpoint is dropped
	off, rem = scroll_axis(0, 0, 100, 100)
	testing.expect(t, off == 0 && rem == 0)
	off, rem = scroll_axis(100, 0, -100, 100)
	testing.expect(t, off == 100 && rem == 0)
	// zero range
	off, rem = scroll_axis(0, 0, -99999, 0)
	testing.expect(t, off == 0 && rem == 0)
}

@(test)
test_quantize_wheel :: proc(t: ^testing.T) {
	qx, qy, ok := quantize_wheel(1.0, -2.5, true)
	testing.expect(t, ok && qx == 256 && qy == -640)
	qx, qy, ok = quantize_wheel(1.0, 1.0, false) // lines: 32 pt
	testing.expect(t, ok && qx == 8192 && qy == 8192)
	qx, qy, ok = quantize_wheel(0.001, -0.001, true) // truncates toward zero
	testing.expect(t, ok && qx == 0 && qy == 0)
	_, _, ok = quantize_wheel(32768.5, 0, true)
	testing.expect(t, !ok)
	zero := 0.0
	_, _, ok = quantize_wheel(zero / zero, 0, true)
	testing.expect(t, !ok)
	_, _, ok = quantize_wheel(1.0 / zero, 0, true)
	testing.expect(t, !ok)
	_, _, ok = quantize_wheel(32768, -32768, true)
	testing.expect(t, ok)
}

@(test)
test_key_action :: proc(t: ^testing.T) {
	testing.expect_value(t, key_action(KEY_TAB, {}, false), Key_Action.Tab)
	testing.expect_value(t, key_action(KEY_TAB, {.Shift}, false), Key_Action.Shift_Tab)
	testing.expect_value(t, key_action(KEY_TAB, {.Control}, false), Key_Action.None)
	testing.expect_value(t, key_action(KEY_LEFT, {.Shift}, false), Key_Action.None)
	testing.expect_value(t, key_action(KEY_Q, {.Command}, false), Key_Action.Quit)
	testing.expect_value(t, key_action(KEY_Q, {.Command}, true), Key_Action.None)
	testing.expect_value(t, key_action(KEY_Q, {.Command, .Shift}, false), Key_Action.None)
	testing.expect_value(t, key_action(KEY_Q, {}, false), Key_Action.None)
	testing.expect_value(t, key_action(KEY_LEFT, {}, true), Key_Action.Left)
	testing.expect_value(t, key_action(KEY_PAGE_DOWN, {}, true), Key_Action.Page_Down)
	testing.expect_value(t, key_action(KEY_SPACE, {}, true), Key_Action.None)
	testing.expect_value(t, key_action(KEY_RETURN, {}, false), Key_Action.Activate)
	testing.expect_value(t, key_action(KEY_ESCAPE, {}, true), Key_Action.None)
}

// Fixture: two providers (A, B). Only Today/A has no contribution.
fixture_source :: proc() -> Source {
	@(static) empty := [9]bool{false, true, false, false, false, false, false, false, false}
	return Source{providers = 2, empty = empty[:]}
}

ready_state :: proc(t: ^testing.T, w, h, scale: i64) -> State {
	s, ok := init(Viewport{w, h, scale})
	testing.expect(t, ok)
	r := dispatch(&s, fixture_source(), Event{kind = .Source})
	testing.expect_value(t, r.reject, Reject.None)
	return s
}

@(test)
test_init_and_defaults :: proc(t: ^testing.T) {
	s := ready_state(t, 320, 200, 1)
	testing.expect_value(t, s.status, Status.Ready)
	testing.expect_value(t, s.range, Range.Days7)
	testing.expect_value(t, s.provider, 0)
	testing.expect_value(t, s.focus, Focus{})
	testing.expect_value(t, s.pin, -1)
	testing.expect_value(t, s.cursor, 6)
	testing.expect_value(t, s.sx, 0) // 7 days fit the plot
	testing.expect_value(t, s.sy, 0)
	testing.expect_value(t, s.generation, 1)
	testing.expect_value(t, detail_day(s), 6)
	_, ok := init(Viewport{100000, 10, 1})
	testing.expect(t, !ok)
}

@(test)
test_tab_cycle_and_reveal :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 320, 200, 1)
	// Tab visits 3 ranges, 3 providers, then the day cursor, then wraps.
	for _ in 0 ..< 7 {
		r := dispatch(&s, src, Event{kind = .Key, key = .Tab})
		testing.expect_value(t, r.reject, Reject.None)
	}
	testing.expect_value(t, s.focus, Focus{.Day, 0})
	dispatch(&s, src, Event{kind = .Key, key = .Tab})
	testing.expect_value(t, s.focus, Focus{.Range, 0})
	dispatch(&s, src, Event{kind = .Key, key = .Shift_Tab})
	testing.expect_value(t, s.focus, Focus{.Day, 0})
	// Day focus reveals the cost plot (document y 514..634 in a 200-high view):
	// the smallest scroll that fits puts its bottom edge at the viewport bottom.
	testing.expect_value(t, s.sy, 434)
	// Left/Right/Home/End move the cursor.
	dispatch(&s, src, Event{kind = .Key, key = .Home})
	testing.expect_value(t, s.cursor, 0)
	dispatch(&s, src, Event{kind = .Key, key = .Left})
	testing.expect_value(t, s.cursor, 0)
	dispatch(&s, src, Event{kind = .Key, key = .End})
	testing.expect_value(t, s.cursor, 6)
	dispatch(&s, src, Event{kind = .Key, key = .Activate})
	testing.expect_value(t, s.pin, 6)
	testing.expect_value(t, detail_day(s), 6)
	dispatch(&s, src, Event{kind = .Key, key = .Escape})
	testing.expect_value(t, s.pin, -1)
}

@(test)
test_range_selection_resets :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 320, 200, 1)
	dispatch(&s, src, Event{kind = .Key, key = .Tab})
	dispatch(&s, src, Event{kind = .Key, key = .Tab})
	dispatch(&s, src, Event{kind = .Key, key = .Tab}) // Range 2 = 30 days
	testing.expect_value(t, s.focus, Focus{.Range, 2})
	gen := s.generation
	dispatch(&s, src, Event{kind = .Key, key = .Activate})
	testing.expect_value(t, s.range, Range.Days30)
	testing.expect_value(t, s.cursor, 29)
	testing.expect_value(t, s.sx, 496) // newest day: 720 - 224
	testing.expect_value(t, s.sy, 0)
	testing.expect_value(t, s.pin, -1)
	testing.expect_value(t, s.generation, gen + 1)
	// Selecting the same range again changes nothing but focus.
	before := s
	dispatch(&s, src, Event{kind = .Key, key = .Activate})
	testing.expect_value(t, s, before)
}

@(test)
test_click_press_release :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 1024, 760, 1)
	day := Target{.Day, 6, .Cost}
	dispatch(&s, src, Event{kind = .Pointer, pk = .Move, target = day})
	testing.expect_value(t, s.hover, day)
	testing.expect_value(t, detail_day(s), 6)
	dispatch(&s, src, Event{kind = .Pointer, pk = .Down, target = day})
	testing.expect(t, s.press.valid)
	// Release over the other chart's bar of the same date does not activate.
	dispatch(&s, src, Event{kind = .Pointer, pk = .Up, target = Target{.Day, 6, .Tokens}})
	testing.expect_value(t, s.pin, -1)
	testing.expect(t, !s.press.valid)
	// Matching release pins and focuses the day cursor.
	dispatch(&s, src, Event{kind = .Pointer, pk = .Down, target = day})
	dispatch(&s, src, Event{kind = .Pointer, pk = .Up, target = day})
	testing.expect_value(t, s.pin, 6)
	testing.expect_value(t, s.focus, Focus{.Day, 0})
	// Clicking the pinned day again unpins.
	dispatch(&s, src, Event{kind = .Pointer, pk = .Down, target = day})
	dispatch(&s, src, Event{kind = .Pointer, pk = .Up, target = day})
	testing.expect_value(t, s.pin, -1)
	// A stale press (generation changed by a resize) is not activated.
	dispatch(&s, src, Event{kind = .Pointer, pk = .Down, target = day})
	dispatch(&s, src, Event{kind = .Resize, w = 1000, h = 760, scale = 1})
	testing.expect(t, !s.press.valid)
	dispatch(&s, src, Event{kind = .Pointer, pk = .Up, target = day})
	testing.expect_value(t, s.pin, -1)
	// Provider click selects, clears the pin and resets the cursor.
	dispatch(&s, src, Event{kind = .Pointer, pk = .Down, target = Target{.Provider, 1, .Cost}})
	dispatch(&s, src, Event{kind = .Pointer, pk = .Up, target = Target{.Provider, 1, .Cost}})
	testing.expect_value(t, s.provider, 1)
	testing.expect_value(t, s.focus, Focus{.Provider, 1})
	// Malformed targets reject without change.
	before := s
	r := dispatch(&s, src, Event{kind = .Pointer, pk = .Move, target = Target{.Provider, 9, .Cost}})
	testing.expect_value(t, r.reject, Reject.Invalid)
	testing.expect_value(t, s, before)
}

@(test)
test_empty_loading_error_and_undersized :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 1024, 760, 1)
	// Provider A with Today is empty in the fixture.
	dispatch(&s, src, Event{kind = .Pointer, pk = .Down, target = Target{.Range, 0, .Cost}})
	dispatch(&s, src, Event{kind = .Pointer, pk = .Up, target = Target{.Range, 0, .Cost}})
	dispatch(&s, src, Event{kind = .Pointer, pk = .Down, target = Target{.Provider, 1, .Cost}})
	dispatch(&s, src, Event{kind = .Pointer, pk = .Up, target = Target{.Provider, 1, .Cost}})
	testing.expect_value(t, mode_of(s, src), Mode.Empty)
	testing.expect(t, controls_on(s, src) && !history_on(s, src))
	// Day targets are ineligible: pointer treats them as a miss.
	dispatch(&s, src, Event{kind = .Pointer, pk = .Move, target = Target{.Day, 0, .Cost}})
	testing.expect_value(t, s.hover, Target{})
	// Undersized disables everything and clears focus.
	dispatch(&s, src, Event{kind = .Resize, w = 319, h = 200, scale = 1})
	testing.expect_value(t, mode_of(s, src), Mode.Undersized)
	testing.expect_value(t, s.focus, Focus{})
	r := dispatch(&s, src, Event{kind = .Key, key = .Tab})
	testing.expect_value(t, r.reject, Reject.Disabled)
	r = dispatch(&s, src, Event{kind = .Wheel, qy = 1000, over_doc = true})
	testing.expect_value(t, r.reject, Reject.Disabled)
	// Back to normal size: top, unfocused.
	dispatch(&s, src, Event{kind = .Resize, w = 320, h = 200, scale = 2})
	testing.expect_value(t, s.sy, 0)
	testing.expect_value(t, s.focus, Focus{})
	// Loading and Error drop everything.
	dispatch(&s, src, Event{kind = .Status, status = .Loading})
	testing.expect_value(t, mode_of(s, src), Mode.Loading)
	testing.expect_value(t, s.range, Range.Days7)
	r = dispatch(&s, src, Event{kind = .Key, key = .Tab})
	testing.expect_value(t, r.reject, Reject.Disabled)
	r = dispatch(&s, src, Event{kind = .Status, status = .Ready})
	testing.expect_value(t, r.reject, Reject.Invalid)
	dispatch(&s, src, Event{kind = .Status, status = .Error})
	testing.expect_value(t, mode_of(s, src), Mode.Error)
}

@(test)
test_wheel_and_paging :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 320, 200, 1)
	// Switch to 30 days: newest scrolled to 496.
	dispatch(&s, src, Event{kind = .Pointer, pk = .Down, target = Target{.Range, 2, .Cost}})
	dispatch(&s, src, Event{kind = .Pointer, pk = .Up, target = Target{.Range, 2, .Cost}})
	testing.expect_value(t, s.sx, 496)
	// Horizontal wheel only over a plot.
	dispatch(&s, src, Event{kind = .Wheel, qx = 256 * 10, over_doc = true, over_plot = false})
	testing.expect_value(t, s.sx, 496)
	dispatch(&s, src, Event{kind = .Wheel, qx = 256 * 10, over_doc = true, over_plot = true})
	testing.expect_value(t, s.sx, 486)
	// Vertical anywhere in the document.
	dispatch(&s, src, Event{kind = .Wheel, qy = -256 * 50, over_doc = true})
	testing.expect_value(t, s.sy, 50)
	// Paging by one viewport height clamps to the document.
	dispatch(&s, src, Event{kind = .Key, key = .Page_Down})
	testing.expect_value(t, s.sy, 250)
	for _ in 0 ..< 10 {
		dispatch(&s, src, Event{kind = .Key, key = .Page_Down})
	}
	testing.expect_value(t, s.sy, 900)
	dispatch(&s, src, Event{kind = .Key, key = .Page_Up})
	testing.expect_value(t, s.sy, 700)
	// Outside the viewport: ignored entirely.
	before := s
	r := dispatch(&s, src, Event{kind = .Wheel, qy = 256, over_doc = false})
	testing.expect_value(t, r.reject, Reject.Ignored)
	testing.expect_value(t, s, before)
}

@(test)
test_blur_and_generation_overflow :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 1024, 760, 1)
	dispatch(&s, src, Event{kind = .Key, key = .Tab})
	testing.expect_value(t, s.focus, Focus{.Range, 0})
	dispatch(&s, src, Event{kind = .Activate, flag = false})
	testing.expect_value(t, s.focus, Focus{})
	r := dispatch(&s, src, Event{kind = .Key, key = .Tab})
	testing.expect_value(t, r.reject, Reject.Disabled)
	r = dispatch(&s, src, Event{kind = .Key, key = .Quit})
	testing.expect(t, r.quit)
	dispatch(&s, src, Event{kind = .Activate, flag = true})
	testing.expect_value(t, s.focus, Focus{})
	s.generation = max(u64)
	before := s
	r = dispatch(&s, src, Event{kind = .Resize, w = 900, h = 700, scale = 1})
	testing.expect_value(t, r.reject, Reject.Exhausted)
	testing.expect_value(t, s, before)
}

// Escape also ends a chart grab, so a later move cannot keep panning.
@(test)
test_escape_clears_chart_capture :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 320, 200, 1)
	s.resident = true
	s.chart.held = true
	s.chart.last = 100
	s.focus = Focus{.Day, 0}
	dispatch(&s, src, Event{kind = .Key, key = .Escape})
	testing.expect(t, !s.chart.held)
	testing.expect_value(t, s.chart.last, i64(0))
}

// Resident Loading/Error keeps range, provider and scroll.
@(test)
test_resident_status_keeps_view :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 320, 200, 1)
	s.resident = true
	s.range = .Days30
	s.provider = 1
	s.sy = 40
	s.pin = 3
	r := dispatch(&s, src, Event{kind = .Status, status = .Error})
	testing.expect_value(t, r.reject, Reject.None)
	testing.expect_value(t, s.status, Status.Error)
	testing.expect_value(t, s.range, Range.Days30)
	testing.expect_value(t, s.provider, i64(1))
	testing.expect_value(t, s.sy, i64(40))
	testing.expect_value(t, s.pin, i64(3))
	// A resize while in Error must not discard the remembered offset.
	dispatch(&s, src, Event{kind = .Resize, w = 330, h = 210, scale = 1})
	testing.expect_value(t, s.sy, i64(40))
}

// The non-resident reducer still resets on status, as the Quint model says.
@(test)
test_plain_status_resets_view :: proc(t: ^testing.T) {
	src := fixture_source()
	s := ready_state(t, 320, 200, 1)
	s.range = .Days30
	dispatch(&s, src, Event{kind = .Status, status = .Loading})
	testing.expect_value(t, s.range, Range.Days7)
}

// Document-space hit testing: 320 x 200 with no providers starts the first
// panel at y = 234, below the viewport, and a scrolled pointer still reaches it.
@(test)
test_offscreen_panel_hit_and_gutter :: proc(t: ^testing.T) {
	l, ok := layout_compute(320, 200, 0, true, 0, {}, false)
	testing.expect(t, ok)
	r := l.sections[.Overview]
	testing.expect_value(t, r.y, i64(234))
	testing.expect(t, r.y >= l.h, "section is below the viewport")
	testing.expect(t, l.content_h >= r.y + r.h)
	// viewport y 134 + scroll 100 = document y 234: the header.
	hit, side := panel_hit(l, r.x + 10, 134 + 100, true, .None)
	testing.expect_value(t, hit, po.Panel.Overview)
	testing.expect_value(t, side, po.Side.Before)
	// The body below the 42 point header is inert on mouse-down.
	hit, _ = panel_hit(l, r.x + 10, r.y + 42, true, .None)
	testing.expect_value(t, hit, po.Panel.None)
	// The 16 point gutter above: inert on down, "before" on a drag.
	hit, _ = panel_hit(l, r.x + 10, r.y - 1, true, .None)
	testing.expect_value(t, hit, po.Panel.None)
	hit, side = panel_hit(l, r.x + 10, r.y - 1, false, .Charts)
	testing.expect_value(t, hit, po.Panel.Overview)
	testing.expect_value(t, side, po.Side.Before)
}

// With Subscription hidden, a pair that includes it is not a row: the drop
// commits what layout previews.
@(test)
test_hidden_subscription_drop_matches_layout :: proc(t: ^testing.T) {
	order := po.Order{items = po.DEFAULT, left = {.Overview}}
	g := po.Gesture{source = .Charts, dragged = true}
	visible := visible_panels(0, false)
	testing.expect(t, .Subscription not_in visible)
	testing.expect(t, po.step(&order, &g, .Up, .Overview, .Left, visible))
	testing.expect_value(t, order.items, [5]po.Panel{.Charts, .Overview, .Subscription, .Detail, .System})
	// Only Charts pairs with Overview; Subscription is not dragged along.
	testing.expect_value(t, order.left, bit_set[po.Panel]{.Charts})
	l, laid := layout_compute(960, 720, 2, true, 0, order)
	testing.expect(t, laid)
	testing.expect_value(t, l.neighbour[.Charts], po.Panel.Overview)
	testing.expect_value(t, l.sections[.Charts].y, l.sections[.Overview].y)
}
