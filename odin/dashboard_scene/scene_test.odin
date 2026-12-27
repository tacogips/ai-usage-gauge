#+test
package dashboard_scene

import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import dst "state"
import uw "../usage_windows"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

// Compute the visible midpoint without consulting the picker under test.
replay_point :: proc(s: ^Scene, t: dst.Target) -> (x, y: f64, ok: bool) {
	for c in ui.window_commands(&s.win) {
		if c.kind != .Target || target_of_id(s, c.id) != t || c.clip.empty { continue }
		b, valid := ui.rect_bounds(c.rect)
		if !valid { continue }
		x0, y0 := max(b.x0, c.clip.b.x0, 0), max(b.y0, c.clip.b.y0, 0)
		x1, y1 := min(b.x1, c.clip.b.x1, f32(s.st.vp.w)), min(b.y1, c.clip.b.y1, f32(s.st.vp.h))
		if x1 > x0 && y1 > y0 {
			return math.floor(f64(x0 + x1) / 2), math.floor(f64(y0 + y1) / 2), true
		}
	}
	return 0, 0, false
}

// ---------------------------------------------------------------- fixtures

Fixture :: struct {
	days:     []uw.DayBoundary,
	offsets:  []uw.OffsetSegment,
	sessions: []uw.SessionRecord,
}

day_instant :: proc(march_day: int, hour, minute: i64) -> uw.Instant {
	ord := uw.date_ordinal(uw.Date{2026, 3, u8(march_day)})
	return uw.Instant{secs = ord * 86400 + hour * 3600 + minute * 60}
}

fixture_row :: proc(t: uw.Instant, agent, cost: string, i, o, c, r: u64, est: bool, model: string, effort: uw.OptString) -> uw.SessionRecord {
	d, _ := uw.decimal_parse(cost)
	return uw.SessionRecord {
		timestamp = t,
		agent = agent,
		model = model,
		cost = d,
		input_tokens = i,
		output_tokens = o,
		cache_creation_tokens = c,
		cache_read_tokens = r,
		total_tokens = 999_999, // deliberately wrong; production must ignore it
		quality = .SessionEstimated if est else .Timestamped,
		machine = "local",
		effort = effort,
	}
}

// The 30-day UTC calendar of the acceptance fixture with exactly `rows`.
fixture_only :: proc(rows: ..uw.SessionRecord) -> Fixture {
	f: Fixture
	f.days = make([]uw.DayBoundary, 30)
	for i in 0 ..< 30 {
		d := uw.Date{2026, 3, u8(2 + i)}
		start := uw.date_ordinal(d) * 86400
		f.days[i] = uw.DayBoundary{d, uw.Instant{secs = start}, uw.Instant{secs = start + 86400}}
	}
	f.offsets = make([]uw.OffsetSegment, 1)
	f.offsets[0] = uw.OffsetSegment{f.days[0].start, f.days[29].end, 0}
	if len(rows) > 0 {
		f.sessions = make([]uw.SessionRecord, len(rows))
		copy(f.sessions, rows)
	}
	return f
}

// The acceptance rows plus the excluded sentinels, then any extra rows.
fixture_make :: proc(extra: ..uw.SessionRecord) -> Fixture {
	first := day_instant(2, 0, 0)
	pre := first
	pre.secs -= 1
	pre.nanos = 999_999_999
	end := day_instant(31, 23, 59)
	end.secs += 60 // exactly April 1 00:00 UTC
	base := [?]uw.SessionRecord {
		fixture_row(pre, "A", "9", 1, 1, 1, 1, false, "m", {}),
		fixture_row(first, "A", "1.25", 10, 2, 3, 5, false, "m1", {}),
		fixture_row(day_instant(30, 0, 0), "A", "0.1", 1, 2, 3, 4, false, "m1", uw.some_string("high")),
		fixture_row(day_instant(30, 12, 0), "A", "0.2", 5, 6, 7, 8, true, "m2", {}),
		fixture_row(day_instant(30, 23, 45), "B", "0.005", 9, 1, 0, 0, false, "m3", uw.some_string("low")),
		fixture_row(day_instant(31, 23, 45), "B", "2.0001", 100, 20, 30, 50, false, "m3", {}),
		fixture_row(end, "A", "9", 1, 1, 1, 1, false, "m", {}),
	}
	f := fixture_only()
	f.sessions = make([]uw.SessionRecord, len(base) + len(extra))
	copy(f.sessions, base[:])
	copy(f.sessions[len(base):], extra)
	return f
}

fixture_destroy :: proc(f: ^Fixture) {
	delete(f.days)
	delete(f.offsets)
	delete(f.sessions)
	f^ = {}
}

fixture_input :: proc(f: Fixture) -> Source_Input {
	return Source_Input{table = uw.DayTable{days = f.days}, offsets = f.offsets, sessions = f.sessions, end = f.days[29].end}
}

usd_text :: proc(d: uw.Decimal) -> string {
	s, _ := uw.decimal_to_string(d, context.temp_allocator)
	return s
}

ready_scene :: proc(t: ^testing.T, s: ^Scene, w, h, scale: i64) -> Fixture {
	testing.expect_value(t, init(s, w, h, scale), Error.None)
	f := fixture_make()
	testing.expect_value(t, replace_source(s, fixture_input(f)), Error.None)
	return f
}

has_label :: proc(v: View, want: string) -> bool {
	for l in v.labels {
		if l.text == want {
			return true
		}
	}
	return false
}

target_count :: proc(v: View) -> int {
	n := 0
	for c in v.commands {
		if c.kind == .Target {
			n += 1
		}
	}
	return n
}

// Every label fits its cell (or is a lone ellipsis) and carries a clip that
// lies inside the cell and the viewport.
check_labels :: proc(t: ^testing.T, s: ^Scene) {
	v := view(s)
	for l in v.labels {
		fits := l.line.metrics.advance <= f64(l.cell.w) + 1e-9 || l.text == ELLIPSIS
		testing.expectf(t, fits, "label %q advance %v exceeds cell %v", l.text, l.line.metrics.advance, l.cell.w)
		c := l.clip
		testing.expect(t, c.w > 0 && c.h > 0)
		testing.expect(t, c.x >= max(l.cell.x, 0) && c.y >= max(l.cell.y, 0))
		testing.expect(t, c.x + c.w <= min(l.cell.x + l.cell.w, s.st.vp.w))
		testing.expect(t, c.y + c.h <= min(l.cell.y + l.cell.h, s.st.vp.h))
		testing.expect(t, utf8.valid_string(l.text))
	}
}

// Count alpha > 0 samples that land inside the label's physical clip box.
ink_in_clip :: proc(t: ^testing.T, l: Label, scale: int) -> int {
	bm: text.Bitmap
	e := text.rasterize(&bm, l.line, l.color, {f64(scale), f64(scale)})
	testing.expect_value(t, e, text.Error.None)
	defer text.bitmap_destroy(&bm)
	ox := int(math.floor(l.pen.x * f64(scale) + 0.5)) + bm.left
	oy := int(math.floor(l.pen.y * f64(scale) + 0.5)) + bm.top
	left := int(l.clip.x) * scale
	top := int(l.clip.y) * scale
	right := int(l.clip.x + l.clip.w) * scale
	bottom := int(l.clip.y + l.clip.h) * scale
	n := 0
	for y in 0 ..< bm.height {
		for x in 0 ..< bm.width {
			px := ox + x
			py := oy + y
			if px >= left && px < right && py >= top && py < bottom && bm.pixels[y * bm.stride + 4 * x + 3] > 0 {
				n += 1
			}
		}
	}
	return n
}

// ----------------------------------------------------------------- totals

@(test)
test_fixture_totals :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	f := ready_scene(t, &s, 1024, 760, 1)
	defer fixture_destroy(&f)
	defer destroy(&s)

	cat := catalog(&s)
	testing.expect_value(t, len(cat), 2)
	testing.expect_value(t, cat[0], "A")
	testing.expect_value(t, cat[1], "B")

	check :: proc(t: ^testing.T, s: ^Scene, r: dst.Range, p: i64, cost: string, tokens, in_, out_, cr, rd: u64) {
		v, ok := query_view(s, r, p)
		testing.expect(t, ok)
		testing.expect_value(t, usd_text(v.total.t.cost), cost)
		testing.expect_value(t, v.total.tokens, tokens)
		testing.expect_value(t, v.total.t.input, in_)
		testing.expect_value(t, v.total.t.output, out_)
		testing.expect_value(t, v.total.t.creation, cr)
		testing.expect_value(t, v.total.t.read, rd)
	}
	check(t, &s, .Days7, 0, "2.3051", 246, 115, 29, 40, 62)
	check(t, &s, .Days7, 1, "0.3", 36, 6, 8, 10, 12)
	check(t, &s, .Days7, 2, "2.0051", 210, 109, 21, 30, 50)
	check(t, &s, .Days30, 0, "3.5551", 266, 125, 31, 43, 67)
	check(t, &s, .Today, 0, "2.0001", 200, 100, 20, 30, 50)

	today_a, _ := query_view(&s, .Today, 1)
	testing.expect(t, today_a.empty && !today_a.total.present)

	week, _ := query_view(&s, .Days7, 0)
	testing.expect_value(t, usd_text(week.days[5].t.cost), "0.305")
	testing.expect_value(t, week.days[5].tokens, 46)
	testing.expect(t, week.days[5].estimated)
	testing.expect_value(t, usd_text(week.days[6].t.cost), "2.0001")
	testing.expect_value(t, week.days[6].tokens, 200)
	testing.expect(t, !week.days[6].estimated)
	testing.expect(t, !week.days[0].present)

	// Observation matches the reducer defaults.
	o := observe(&s)
	testing.expect_value(t, o.mode, dst.Mode.Normal)
	testing.expect_value(t, o.state.range, dst.Range.Days7)
	testing.expect_value(t, o.state.cursor, 6)
	testing.expect_value(t, o.detail_day, 6)
}

@(test)
test_fixture_substitution_and_shuffle :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init(&s, 1024, 760, 1), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	// Reverse the row order: totals must be identical.
	n := len(f.sessions)
	for i in 0 ..< n / 2 {
		f.sessions[i], f.sessions[n - 1 - i] = f.sessions[n - 1 - i], f.sessions[i]
	}
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	v, _ := query_view(&s, .Days30, 0)
	testing.expect_value(t, usd_text(v.total.t.cost), "3.5551")
	// A one-1e-28 change shows up exactly.
	for &r in f.sessions {
		if r.agent == "B" && r.cost.scale == 4 {
			r.cost, _ = uw.decimal_parse("2.0000999999999999999999999999")
		}
	}
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	v, _ = query_view(&s, .Days30, 0)
	testing.expect_value(t, usd_text(v.total.t.cost), "3.5550999999999999999999999999")
}

@(test)
test_admission_rejections :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	f := ready_scene(t, &s, 1024, 760, 1)
	defer fixture_destroy(&f)
	defer destroy(&s)
	before := observe(&s)
	cmds := len(view(&s).commands)
	labels := len(view(&s).labels)
	committed_commands := make([]ui.Command, cmds, context.temp_allocator)
	copy(committed_commands, view(&s).commands)
	committed_targets := make([]dst.Target, cmds, context.temp_allocator)
	for cmd, i in committed_commands {
		if cmd.kind == .Target { committed_targets[i] = target_of_id(&s, cmd.id) }
	}
	committed_labels := make([]string, labels, context.temp_allocator)
	for label, i in view(&s).labels {
		committed_labels[i] = strings.clone(label.text, context.temp_allocator)
	}

	expect_reject :: proc(t: ^testing.T, s: ^Scene, extra: uw.SessionRecord, want: Error, before: Observation, cmds, labels: int, commands: []ui.Command, texts: []string, targets: []dst.Target) {
		g := fixture_make(extra)
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(s, fixture_input(g)), want)
		testing.expect_value(t, observe(s), before)
		testing.expect_value(t, len(view(s).commands), cmds)
		testing.expect_value(t, len(view(s).labels), labels)
		if len(view(s).commands) == len(commands) {
			for cmd, i in view(s).commands {
				testing.expect_value(t, cmd, commands[i])
				if cmd.kind == .Target { testing.expect_value(t, target_of_id(s, cmd.id), targets[i]) }
			}
		}
		if len(view(s).labels) == len(texts) {
			for label, i in view(s).labels { testing.expect_value(t, label.text, texts[i]) }
		}
	}
	mar31 := day_instant(31, 1, 0)
	// A = 1000 on March 2, + 1e-28 on March 30, B = 1 - 1e-28: the days sum to
	// 1001 but A overflows the 96-bit domain.
	{
		g := fixture_only(
			fixture_row(day_instant(2, 1, 0), "A", "1000", 0, 0, 0, 0, false, "m", {}),
			fixture_row(day_instant(30, 1, 0), "A", "0.0000000000000000000000000001", 0, 0, 0, 0, false, "m", {}),
			fixture_row(day_instant(30, 1, 0), "B", "0.9999999999999999999999999999", 0, 0, 0, 0, false, "m", {}),
		)
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.Cost_Overflow)
		testing.expect_value(t, observe(&s), before)
	}
	neg := fixture_row(mar31, "A", "1", 0, 0, 0, 0, false, "m", {})
	neg.cost, _ = uw.decimal_parse("-0.01")
	expect_reject(t, &s, neg, .Negative_Cost, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	expect_reject(t, &s, fixture_row(mar31, "", "1", 0, 0, 0, 0, false, "m", {}), .Malformed, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	expect_reject(t, &s, fixture_row(mar31, "A\nB", "1", 0, 0, 0, 0, false, "m", {}), .Malformed, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	expect_reject(t, &s, fixture_row(mar31, "A B", "1", 0, 0, 0, 0, false, "m", {}), .Malformed, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	expect_reject(t, &s, fixture_row(mar31, "A\x7fB", "1", 0, 0, 0, 0, false, "m", {}), .Malformed, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	// Admission accepts this key, but the visible sidebar cannot shape it.
	too_long, _ := strings.repeat("x", text.MAX_TEXT_BYTES + 1, context.allocator)
	defer delete(too_long)
	expect_reject(t, &s, fixture_row(mar31, too_long, "1", 0, 0, 0, 0, false, "m", {}), .Text, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	bad_utf8 := [?]u8{'A', 0xff, 'B'}
	expect_reject(t, &s, fixture_row(mar31, string(bad_utf8[:]), "1", 0, 0, 0, 0, false, "m", {}), .Malformed, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	// A malformed key outside the interval is rejected as well.
	expect_reject(t, &s, fixture_row(uw.Instant{secs = 0}, "", "1", 0, 0, 0, 0, false, "m", {}), .Malformed, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	// Component sum overflow, also on an excluded sentinel.
	expect_reject(t, &s, fixture_row(mar31, "A", "1", max(u64), 1, 0, 0, false, "m", {}), .Token_Overflow, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	sentinel := fixture_row(uw.Instant{secs = 0}, "Z", "1", max(u64), 1, 0, 0, false, "m", {})
	expect_reject(t, &s, sentinel, .Token_Overflow, before, cmds, labels, committed_commands, committed_labels, committed_targets)
	// Same-group token overflow.
	{
		g := fixture_make(
			fixture_row(mar31, "A", "1", max(u64), 0, 0, 0, false, "m", {}),
			fixture_row(mar31, "A", "1", 1, 0, 0, 0, false, "m", {}),
		)
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.Token_Overflow)
		testing.expect_value(t, observe(&s), before)
	}
	// Calendar defects.
	{
		g := fixture_make()
		defer fixture_destroy(&g)
		in_ := fixture_input(g)
		short := in_
		short.table.days = g.days[1:]
		testing.expect_value(t, replace_source(&s, short), Error.Calendar)
		shifted := g.days[3]
		g.days[3].start.secs += 1
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.Calendar)
		g.days[3] = shifted
		none := in_
		none.offsets = nil
		testing.expect_value(t, replace_source(&s, none), Error.Calendar)
		nonzero := g.offsets[0]
		g.offsets[0].offset_seconds = 3600
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.Calendar)
		g.offsets[0] = nonzero
		wrong_end := in_
		wrong_end.end.secs -= 86400
		testing.expect_value(t, replace_source(&s, wrong_end), Error.Calendar)
		testing.expect_value(t, observe(&s), before)
	}
	// A sentinel-only agent creates no catalog entry.
	{
		g := fixture_make(fixture_row(uw.Instant{secs = 0}, "Z", "1", 1, 1, 1, 1, false, "m", {}))
		defer fixture_destroy(&g)
		testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.None)
		testing.expect_value(t, len(catalog(&s)), 2)
	}
}

@(test)
test_empty_zero_and_missing_sources :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init(&s, 1024, 760, 1), Error.None)
	defer destroy(&s)
	// No rows at all: a valid source with an empty catalog.
	g := fixture_only()
	defer fixture_destroy(&g)
	testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.None)
	o := observe(&s)
	testing.expect_value(t, o.mode, dst.Mode.Empty)
	v := view(&s)
	testing.expect(t, has_label(v, "No usage for these filters"))
	testing.expect_value(t, target_count(v), 4) // 3 ranges + All; no day targets
	// One zero row still counts as data.
	z := fixture_only(fixture_row(day_instant(31, 1, 0), "A", "0", 0, 0, 0, 0, false, "m", {}))
	defer fixture_destroy(&z)
	testing.expect_value(t, replace_source(&s, fixture_input(z)), Error.None)
	o = observe(&s)
	testing.expect_value(t, o.mode, dst.Mode.Normal)
	testing.expect_value(t, target_count(view(&s)), 5) // ranges + All + A, zero bars have none
}

// ------------------------------------------------------- geometry and pick

find_day_command :: proc(v: View, s: ^Scene, index: i64, metric: dst.Metric) -> (ui.Command, bool) {
	for c in v.commands {
		if c.kind == .Target && target_of_id(s, c.id) == (dst.Target{.Day, index, metric}) {
			return c, true
		}
	}
	return {}, false
}

@(test)
test_bar_geometry_and_pick_at_both_scales :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for scale in i64(1) ..= 2 {
		s: Scene
		f := ready_scene(t, &s, 1024, 760, scale)
		defer fixture_destroy(&f)
		defer destroy(&s)
		v := view(&s)
		// Latest day (Mar 31) holds the peak of both charts: full 120 pt bars.
		cost_bar, ok := find_day_command(v, &s, 6, .Cost)
		testing.expect(t, ok)
		testing.expect_value(t, cost_bar.rect.height, 120)
		tok_bar, ok2 := find_day_command(v, &s, 6, .Tokens)
		testing.expect(t, ok2)
		testing.expect_value(t, tok_bar.rect.height, 120)
		// March 30 cost 0.305 / 2.0001 -> floor(120 * 0.305 / 2.0001) = 18; tokens 46/200 -> 27.
		c30, ok3 := find_day_command(v, &s, 5, .Cost)
		testing.expect(t, ok3)
		testing.expect_value(t, c30.rect.height, 18)
		t30, ok4 := find_day_command(v, &s, 5, .Tokens)
		testing.expect(t, ok4)
		testing.expect_value(t, t30.rect.height, 27)
		// Days without data have no bars; plots are 928 wide: columns of floor(i*928/7) with inset 2.
		_, none := find_day_command(v, &s, 0, .Cost)
		testing.expect(t, !none)
		// Column 6 of 7 over 928: [795, 928), inset 2 each side -> [797, 926).
		testing.expect_value(t, cost_bar.rect.left, 76 + 797)
		testing.expect_value(t, cost_bar.rect.width, 129)
		// Physical pixel centers map to ((x+0.5)/s, (y+0.5)/s).
		sc := f64(scale)
		left := int(f64(cost_bar.rect.left) * sc)
		top := int(f64(cost_bar.rect.top) * sc)
		right := int(f64(cost_bar.rect.left + cost_bar.rect.width) * sc)
		bottom := int(f64(cost_bar.rect.top + cost_bar.rect.height) * sc)
		mid_x := (left + right) / 2
		mid_y := (top + bottom) / 2
		want := dst.Target{.Day, 6, .Cost}
		at :: proc(t: ^testing.T, s: ^Scene, sc: f64, px, py: int) -> dst.Target {
			r, e := pick(s, (f64(px) + 0.5) / sc, (f64(py) + 0.5) / sc)
			testing.expect_value(t, e, Error.None)
			return r.target
		}
		testing.expect_value(t, at(t, &s, sc, mid_x, mid_y), want)
		testing.expect_value(t, at(t, &s, sc, left, mid_y), want)
		testing.expect_value(t, at(t, &s, sc, left - 1, mid_y), dst.Target{})
		testing.expect_value(t, at(t, &s, sc, right - 1, mid_y), want)
		testing.expect_value(t, at(t, &s, sc, right, mid_y), dst.Target{})
		testing.expect_value(t, at(t, &s, sc, mid_x, top), want)
		testing.expect_value(t, at(t, &s, sc, mid_x, top - 1), dst.Target{})
		testing.expect_value(t, at(t, &s, sc, mid_x, bottom - 1), want)
		testing.expect_value(t, at(t, &s, sc, mid_x, bottom), dst.Target{})
		// Controls resolve to their semantic keys.
		r, _ := pick(&s, 30, 90)
		testing.expect_value(t, r.target, dst.Target{.Range, 0, .Cost})
		// Outside the viewport (guard first) and nonfinite are misses.
		r, _ = pick(&s, 1024, 10)
		testing.expect_value(t, r.kind, ui.Pick_Kind.Miss)
		r, _ = pick(&s, -0.25, 10)
		testing.expect_value(t, r.kind, ui.Pick_Kind.Miss)
		zero := 0.0
		r, _ = pick(&s, zero / zero, 10)
		testing.expect_value(t, r.kind, ui.Pick_Kind.Miss)
		// find_target_point agrees with pick.
		px, py, found := find_target_point(&s, want)
		testing.expect(t, found)
		r, _ = pick(&s, px, py)
		testing.expect_value(t, r.target, want)
	}
}

@(test)
test_commands_identical_across_scales :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s1, s2: Scene
	f1 := ready_scene(t, &s1, 1024, 760, 1)
	f2 := ready_scene(t, &s2, 1024, 760, 2)
	defer fixture_destroy(&f1)
	defer fixture_destroy(&f2)
	defer destroy(&s1)
	defer destroy(&s2)
	a := view(&s1)
	b := view(&s2)
	testing.expect_value(t, len(a.commands), len(b.commands))
	for i in 0 ..< min(len(a.commands), len(b.commands)) {
		testing.expect_value(t, a.commands[i].rect, b.commands[i].rect)
		testing.expect_value(t, a.commands[i].color, b.commands[i].color)
		testing.expect_value(t, a.commands[i].kind, b.commands[i].kind)
	}
	// Rebuilding with identical inputs is deterministic.
	count := len(a.commands)
	f3 := fixture_make()
	defer fixture_destroy(&f3)
	testing.expect_value(t, replace_source(&s1, fixture_input(f3)), Error.None)
	testing.expect_value(t, len(view(&s1).commands), count)
}

// ---------------------------------------------------------------- labels

@(test)
test_visible_labels_and_ink :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for scale in 1 ..= 2 {
		s: Scene
		f := ready_scene(t, &s, 1024, 760, i64(scale))
		defer fixture_destroy(&f)
		defer destroy(&s)
		v := view(&s)
		wanted := [?]string {
			"Usage overview",
			"2026-03-25 – 2026-03-31 UTC",
			"Today",
			"7 days",
			"30 days",
			"All providers",
			"[1]",
			"[2]",
			"A",
			"B",
			"Cost",
			"$2.3051",
			"246",
			"Daily cost (USD)",
			"Daily tokens",
			"$2.00", // peak label: rounded to cents
			"200",
			"2026-03-31",
			"$2.0001 · 200 tokens",
			"input 100 · output 20 · cache creation 30 · cache read 50",
			"Providers",
			"03-31",
			"0",
		}
		for w in wanted {
			testing.expectf(t, has_label(v, w), "missing visible label %q at %vx", w, scale)
		}
		check_labels(t, &s)
		for l in v.labels {
			testing.expectf(t, ink_in_clip(t, l, scale) > 0, "label %q has no visible ink at %vx", l.text, scale)
		}
	}
}

@(test)
test_hover_pin_detail_and_estimated :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	f := ready_scene(t, &s, 1024, 760, 1)
	defer fixture_destroy(&f)
	defer destroy(&s)
	// Hover March 30's cost bar: the detail strip switches and says Estimated.
	x, y, ok := find_target_point(&s, dst.Target{.Day, 5, .Cost})
	testing.expect(t, ok)
	out, err := on_pointer(&s, .Move, x, y)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, out.changed)
	v := view(&s)
	testing.expect(t, has_label(v, "2026-03-30 · Estimated"))
	testing.expect(t, has_label(v, "$0.305 · 46 tokens"))
	// Pin through click, then leave: the pin stays.
	_, _ = on_pointer(&s, .Down, x, y)
	_, _ = on_pointer(&s, .Up, x, y)
	_, _ = on_pointer(&s, .Leave, 0, 0)
	o := observe(&s)
	testing.expect_value(t, o.state.pin, 5)
	testing.expect_value(t, o.detail_day, 5)
	testing.expect(t, has_label(view(&s), "2026-03-30 · Estimated"))
	// Escape unpins; the focused day cursor (5, set by the click) still wins over latest.
	_, _ = on_key(&s, dst.KEY_ESCAPE, {}, false)
	testing.expect_value(t, observe(&s).state.pin, -1)
	testing.expect_value(t, observe(&s).detail_day, 5)
	// Selecting a provider through its button.
	px, py, pok := find_target_point(&s, dst.Target{.Provider, 1, .Cost})
	testing.expect(t, pok)
	_, _ = on_pointer(&s, .Down, px, py)
	_, _ = on_pointer(&s, .Up, px, py)
	o = observe(&s)
	testing.expect_value(t, o.state.provider, 1)
	testing.expect(t, has_label(view(&s), "$0.3"))
	// Range selection to Today with provider A -> empty message and no day bars.
	rx, ry, rok := find_target_point(&s, dst.Target{.Range, 0, .Cost})
	testing.expect(t, rok)
	_, _ = on_pointer(&s, .Down, rx, ry)
	_, _ = on_pointer(&s, .Up, rx, ry)
	testing.expect_value(t, observe(&s).mode, dst.Mode.Empty)
	testing.expect(t, has_label(view(&s), "No usage for these filters"))
	testing.expect_value(t, target_count(view(&s)), 6) // 3 ranges + All + A + B; no day bars
}

@(test)
test_keyboard_navigation_and_scroll :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	f := ready_scene(t, &s, 320, 200, 2)
	defer fixture_destroy(&f)
	defer destroy(&s)
	// Tab to the day cursor (7 stops), then pin it.
	for _ in 0 ..< 7 {
		_, e := on_key(&s, dst.KEY_TAB, {}, false)
		testing.expect_value(t, e, Error.None)
	}
	o := observe(&s)
	testing.expect_value(t, o.state.focus, dst.Focus{.Day, 0})
	testing.expect_value(t, o.state.sy, 434)
	_, _ = on_key(&s, dst.KEY_SPACE, {}, false)
	testing.expect_value(t, observe(&s).state.pin, 6)
	// Wheel scrolls the document; page keys clamp; resize reflows.
	_, _ = on_wheel(&s, 10, 10, 0, -50, true)
	testing.expect_value(t, observe(&s).state.sy, 484)
	for _ in 0 ..< 10 {
		_, _ = on_key(&s, dst.KEY_PAGE_DOWN, {}, false)
	}
	o = observe(&s)
	testing.expect_value(t, o.state.sy, o.max_sy)
	testing.expect_value(t, o.max_sy, 900)
	check_labels(t, &s)
	_, e := on_resize(&s, 1024, 760, 1, 1024, 760)
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, observe(&s).state.sy, 36) // clamped to the new document
	// Inconsistent metrics are rejected without change.
	before := observe(&s)
	out, _ := on_resize(&s, 1024.5, 760, 2, 2049, 1520)
	testing.expect_value(t, out.reject, dst.Reject.Invalid)
	out, _ = on_resize(&s, 800, 600, 2, 1601, 1200)
	testing.expect_value(t, out.reject, dst.Reject.Invalid)
	testing.expect_value(t, observe(&s), before)
	// Command+Q reports quit without changing anything.
	out, _ = on_key(&s, dst.KEY_Q, {.Command}, false)
	testing.expect(t, out.quit)
}

@(test)
test_loading_error_undersized_and_recovery :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init(&s, 640, 480, 1), Error.None)
	defer destroy(&s)
	v := view(&s)
	testing.expect(t, has_label(v, "Loading usage…"))
	testing.expect_value(t, target_count(v), 0)
	// Error with a bad reason shows the fixed fallback.
	testing.expect_value(t, set_status(&s, .Error, "bad\nreason"), Error.None)
	testing.expect(t, has_label(view(&s), DEFAULT_REASON))
	testing.expect_value(t, set_status(&s, .Error, "Disk offline"), Error.None)
	testing.expect(t, has_label(view(&s), "Disk offline"))
	long, _ := strings.repeat("x", 161, context.temp_allocator)
	testing.expect_value(t, set_status(&s, .Error, long), Error.None)
	testing.expect(t, has_label(view(&s), DEFAULT_REASON))
	testing.expect_value(t, set_status(&s, .Ready), Error.Rejected)
	// A source replaces the error.
	f := fixture_make()
	defer fixture_destroy(&f)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	testing.expect_value(t, observe(&s).mode, dst.Mode.Normal)
	// Loading removes every previous value and target.
	testing.expect_value(t, set_status(&s, .Loading), Error.None)
	v = view(&s)
	testing.expect_value(t, target_count(v), 0)
	testing.expect(t, !has_label(v, "$2.3051"))
	// Undersized: no targets, resize prompt, then recover.
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	_, e := on_resize(&s, 319, 200, 1, 319, 200)
	testing.expect_value(t, e, Error.None)
	v = view(&s)
	testing.expect_value(t, target_count(v), 0)
	testing.expect(t, has_label(v, "Resize to 320 × 200"))
	out, _ := on_key(&s, dst.KEY_TAB, {}, false)
	testing.expect_value(t, out.reject, dst.Reject.Disabled)
	_, _ = on_resize(&s, 320, 200, 1, 320, 200)
	testing.expect_value(t, observe(&s).mode, dst.Mode.Normal)
	check_labels(t, &s)
}

@(test)
resident_selects_long_unicode_provider :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	part, _ := strings.repeat("日", 170, context.temp_allocator)
	key_bytes := make([]u8, 1 + len(part))
	key_bytes[0] = 'a'
	copy(key_bytes[1:], transmute([]u8)part)
	key := string(key_bytes)
	f := fixture_only(fixture_row(day_instant(31, 1, 0), key, "1", 1, 1, 1, 1, false, "m", {}))
	defer fixture_destroy(&f)
	s: Scene
	if !testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None) { return }
	defer destroy(&s)
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	for &b in key_bytes { b = 'x' }
	delete(key_bytes)
	f.sessions[0] = {}
	free_all(context.temp_allocator)
	// Reconstruct the expected value after releasing the caller's storage.
	expected_part, _ := strings.repeat("日", 170, context.temp_allocator)
	expected, _ := strings.concatenate({"a", expected_part}, context.temp_allocator)
	testing.expect_value(t, catalog(&s)[0], expected)
	x, y, ok := replay_point(&s, dst.Target{.Provider, 1, .Cost})
	if !testing.expect(t, ok) { return }
	for k in ([2]dst.Pointer_Kind{.Down, .Up}) {
		_, e := on_pointer(&s, k, x, y)
		if !testing.expect_value(t, e, Error.None) { return }
	}
	testing.expect_value(t, observe(&s).state.provider, i64(1))
	matched_banner := false
	for label in view(&s).labels {
		if strings.has_prefix(label.text, "Week  ·  03/25 – 03/31 UTC  ·  a日") && strings.has_suffix(label.text, ELLIPSIS) {
			matched_banner = true
		}
	}
	testing.expect(t, matched_banner)
	check_labels(t, &s)
}

@(test)
test_long_and_unicode_names :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	cat2 :: proc(a, b: string) -> string {
		s, _ := strings.concatenate({a, b}, context.temp_allocator)
		return s
	}
	long_a, _ := strings.repeat("provider-with-a-very-long-common-prefix-", 3, context.temp_allocator)
	names := [?]string {
		cat2(long_a, "alpha"),
		cat2(long_a, "beta"),
		"日本語のとても長いプロバイダー名日本語のとても長いプロバイダー名",
		"emoji 🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂🙂",
		"é́́́́́́́́ combining marks galore",
	}
	rows: [len(names)]uw.SessionRecord
	for n, i in names {
		rows[i] = fixture_row(day_instant(31, 1, i64(i)), n, "1", 1, 1, 1, 1, false, "m", {})
	}
	f := fixture_make(..rows[:])
	defer fixture_destroy(&f)
	for scale in 1 ..= 2 {
		s: Scene
		testing.expect_value(t, init(&s, 480, 600, i64(scale)), Error.None)
		testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
		check_labels(t, &s)
		// Identical prefixes stay distinguishable through their own badges.
		v := view(&s)
		testing.expect(t, has_label(v, "[1]") && has_label(v, "[2]") && has_label(v, "[6]"))
		// Every provider owns its own semantic identity.
		testing.expect_value(t, len(catalog(&s)), 7)
		destroy(&s)
		destroy(&s) // repeatable
	}
}

// ------------------------------------------------------------- lifetimes

Fail_Alloc :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int,
	failed:  bool,
	stage_window: ^ui.Window,
	stage_failed: bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.stage_window != nil && f.stage_window.building {
			commands := &f.stage_window.buffers[1-f.stage_window.committed].commands
			if cap(commands^) > 0 && old_memory == raw_data(commands^[:]) {
				f.stage_failed = true
				return nil, .Out_Of_Memory
			}
		}
		if f.fail_at > 0 && f.count == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_allocation_failure_sweep :: proc(t: ^testing.T) {
	f := fixture_make()
	defer fixture_destroy(&f)
	completed := false
	for k in 1 ..< 4000 {
		defer free_all(context.temp_allocator)
		fa := Fail_Alloc {
			backing = context.allocator,
		}
		alloc := mem.Allocator {
			procedure = fail_alloc_proc,
			data      = &fa,
		}
		s: Scene
		testing.expect_value(t, init(&s, 1024, 760, 1, alloc), Error.None)
		testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
		before := observe(&s)
		px, py, found := replay_point(&s, dst.Target{.Range, 2, .Cost})
		if !testing.expect(t, found) { destroy(&s); return }
		before_pick, pick_err := pick(&s, px, py)
		testing.expect_value(t, pick_err, Error.None)
		cmds := len(view(&s).commands)
		labels := len(view(&s).labels)
		committed_commands := make([]ui.Command, cmds, context.temp_allocator)
		copy(committed_commands, view(&s).commands)
		committed_labels := make([]string, labels, context.temp_allocator)
		for label, i in view(&s).labels {
			committed_labels[i] = strings.clone(label.text, context.temp_allocator)
		}
		// Fail the k-th allocation of one more replacement.
		fa.fail_at = fa.count + k
		e := replace_source(&s, fixture_input(f))
		if e == .None {
			testing.expect(t, !fa.failed)
			completed = true
			destroy(&s)
			break
		}
		testing.expect(t, fa.failed)
		testing.expect_value(t, observe(&s), before)
		after_pick, after_pick_err := pick(&s, px, py)
		testing.expect_value(t, after_pick_err, Error.None)
		testing.expect_value(t, after_pick, before_pick)
		testing.expect_value(t, len(view(&s).commands), cmds)
		testing.expect_value(t, len(view(&s).labels), labels)
		if len(view(&s).commands) == cmds {
			for cmd, i in view(&s).commands {
				testing.expect_value(t, cmd, committed_commands[i])
			}
		}
		if len(view(&s).labels) == labels {
			for label, i in view(&s).labels {
				testing.expect_value(t, label.text, committed_labels[i])
			}
		}
		// Recovery after the failure: the retry succeeds and the scene stays consistent.
		fa.fail_at = 0
		testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
		testing.expect_value(t, len(view(&s).commands), cmds)
		destroy(&s)
	}
	testing.expect(t, completed, "sweep did not reach an allocation-failure-free run")
}

@(test)
test_replacement_staging_append_failure :: proc(t: ^testing.T) {
	f := fixture_make()
	defer fixture_destroy(&f)
	names := [?]string{"new-01", "new-02", "new-03", "new-04", "new-05", "new-06", "new-07", "new-08", "new-09", "new-10", "new-11", "new-12", "new-13", "new-14", "new-15", "new-16", "new-17", "new-18", "new-19", "new-20"}
	rows: [len(names)]uw.SessionRecord
	for name, i in names {
		rows[i] = fixture_row(day_instant(31, 1, i64(i)), name, "1", 1, 1, 1, 1, false, "m", {})
	}
	g := fixture_make(..rows[:])
	defer fixture_destroy(&g)
	fa := Fail_Alloc{backing = context.allocator}
	alloc := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
	s: Scene
	testing.expect_value(t, init_resident(&s, 1024, 760, 1, alloc), Error.None)
	defer destroy(&s)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	before := observe(&s)
	mark, id_mark := len(s.reg), s.next_id
	commands := make([]ui.Command, len(view(&s).commands), context.temp_allocator)
	copy(commands, view(&s).commands)
	labels := make([]string, len(view(&s).labels), context.temp_allocator)
	for label, i in view(&s).labels { labels[i] = strings.clone(label.text, context.temp_allocator) }
	px, py, found := replay_point(&s, dst.Target{.Range, 2, .Cost})
	testing.expect(t, found)
	picked, _ := pick(&s, px, py)
	fa.stage_window = &s.win
	e := replace_source(&s, fixture_input(g))
	fa.stage_window = nil
	testing.expect(t, fa.stage_failed, "replacement must grow staging commands")
	testing.expect_value(t, e, Error.Frame)
	testing.expect_value(t, observe(&s), before)
	testing.expect_value(t, len(s.reg), mark)
	testing.expect_value(t, s.next_id, id_mark)
	testing.expect_value(t, len(s.win.buffers[1-s.win.committed].commands), 0)
	after_pick, _ := pick(&s, px, py)
	testing.expect_value(t, after_pick, picked)
	testing.expect_value(t, len(view(&s).commands), len(commands))
	if len(view(&s).commands) == len(commands) {
		for cmd, i in view(&s).commands { testing.expect_value(t, cmd, commands[i]) }
	}
	testing.expect_value(t, len(view(&s).labels), len(labels))
	if len(view(&s).labels) == len(labels) {
		for label, i in view(&s).labels { testing.expect_value(t, label.text, labels[i]) }
	}
	testing.expect_value(t, replace_source(&s, fixture_input(g)), Error.None)
	testing.expect(t, len(s.reg) > mark)
}

@(test)
test_init_failure_sweep :: proc(t: ^testing.T) {
	completed := false
	for k in 1 ..< 200 {
		fa := Fail_Alloc {
			backing = context.allocator,
			fail_at = k,
		}
		alloc := mem.Allocator {
			procedure = fail_alloc_proc,
			data      = &fa,
		}
		s: Scene
		e := init(&s, 1024, 760, 1, alloc)
		if e == .None {
			testing.expect(t, !fa.failed)
			destroy(&s)
			completed = true
			break
		}
		testing.expect(t, fa.failed)
		testing.expect(t, !s.initialized)
	}
	testing.expect(t, completed)
}

@(test)
test_busy_guard_and_teardown :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	f := ready_scene(t, &s, 1024, 760, 1)
	defer fixture_destroy(&f)
	s.busy = true // simulate a nested call from inside a transaction
	_, e := pick(&s, 10, 10)
	testing.expect_value(t, e, Error.Busy)
	_, e = on_key(&s, dst.KEY_TAB, {}, false)
	testing.expect_value(t, e, Error.Busy)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.Busy)
	testing.expect_value(t, set_status(&s, .Loading), Error.Busy)
	s.busy = false
	destroy(&s)
	destroy(&s)
	_, e = pick(&s, 10, 10)
	testing.expect_value(t, e, Error.Closed)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.Closed)
	testing.expect_value(t, len(view(&s).commands), 0)
}

@(test)
test_compact_overview_preserves_exact_source :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make(fixture_row(day_instant(31, 8, 0), "A", "0", 164754, 0, 0, 0, false, "m1", {}))
	defer fixture_destroy(&f)
	for scale in 1 ..= 2 {
		s: Scene
		testing.expect_value(t, init(&s, 1024, 760, i64(scale)), Error.None)
		defer destroy(&s)
		testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
		total, ok := query_view(&s, .Days7, 0)
		testing.expect(t, ok)
		testing.expect_value(t, total.total.tokens, u64(165000))
		testing.expect(t, has_label(view(&s), "165.0K"))
		testing.expect(t, has_label(view(&s), "164.9K / 29"))
	}
}

// Text may change on hover, but the geometry and colors sent to Gekko must not.
@(test)
bar_hover_preserves_paint :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make()
	defer fixture_destroy(&f)
	for resident in ([2]bool{false, true}) {
		s: Scene
		start := init_resident if resident else init
		if !testing.expect_value(t, start(&s, 1024, 1200, 1, context.allocator), Error.None) {return}
		defer destroy(&s)
		testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
		before := make([]ui.Command, len(view(&s).commands))
		defer delete(before)
		copy(before, view(&s).commands)
		for metric in ([2]dst.Metric{.Cost, .Tokens}) {
			target := dst.Target{.Day, 5, metric}
			x, y, ok := find_target_point(&s, target)
			if !testing.expect(t, ok) {return}
			_, err := on_pointer(&s, .Move, x, y)
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, observe(&s).state.hover, target)
			after := view(&s).commands
			if resident {
				// Resident dashboard renders a floating breakdown tooltip popup on hover.
				testing.expect(t, len(after) > len(before))
			} else {
				if !testing.expect_value(t, len(after), len(before)) {return}
				for cmd, i in after {
					if !testing.expect_value(t, cmd, before[i]) {return}
				}
			}
		}
		if resident {
			_, lerr := on_pointer(&s, .Leave, 0, 0)
			testing.expect_value(t, lerr, Error.None)
			testing.expect_value(t, len(view(&s).commands), len(before))
		}
	}
}

@(test)
ordinary_regroup_retains_range :: proc(t: ^testing.T) {
	f := fixture_make()
	defer fixture_destroy(&f)
	for active in ([2]bool{true, false}) {
		s: Scene
		if !testing.expect_value(t, init(&s, 1024, 760, 1, context.allocator), Error.None) { return }
		defer destroy(&s)
		if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
		x, y, ok := replay_point(&s, dst.Target{.Range, 2, .Cost})
		if !testing.expect(t, ok) { return }
		_, e1 := on_pointer(&s, .Down, x, y)
		_, e2 := on_pointer(&s, .Up, x, y)
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, e2, Error.None)
		testing.expect_value(t, observe(&s).state.range, dst.Range.Days30)
		if !active { _, _ = on_active(&s, false) }
		before := observe(&s)
		input := fixture_input(f)
		input.grouping = .Models
		testing.expect_value(t, replace_source(&s, input), Error.None)
		after := observe(&s)
		testing.expect_value(t, after.state.range, dst.Range.Days30)
		testing.expect_value(t, after.state.cursor, i64(29))
		testing.expect_value(t, after.state.generation, before.state.generation + 1)
		testing.expect_value(t, after.state.focus, dst.Focus{})
		testing.expect_value(t, after.state.hover, dst.Target{})
		testing.expect(t, !after.state.press.valid)
		testing.expect_value(t, after.detail_day, i64(29))
		testing.expect_value(t, after.state.sx, after.max_sx)
		testing.expect_value(t, after.state.sy, i64(0))
		month, found := query_view(&s, .Days30, 0)
		if testing.expect(t, found) {
			testing.expect_value(t, usd_text(month.total.t.cost), "3.5551")
			testing.expect_value(t, month.total.tokens, u64(266))
		}
		testing.expect_value(t, s.src.dates[0], f.days[0].date)
		testing.expect_value(t, s.src.dates[29], f.days[29].date)
		testing.expect_value(t, s.src.grouping, Grouping.Models)
		frame := view(&s)
		for label in ([5]string{"2026-03-02 – 2026-03-31 UTC", "$3.5551", "266", "m1", "m3"}) {
			testing.expectf(t, has_label(frame, label), "missing regrouped frame label %q", label)
		}
		_, _, range_visible := find_target_point(&s, dst.Target{.Range, 2, .Cost})
		_, _, model_visible := find_target_point(&s, dst.Target{.Provider, 1, .Cost})
		testing.expect(t, range_visible && model_visible)
	}
}

@(test)
resident_provider_allocation_failure :: proc(t: ^testing.T) {
	completed := false
	failures := 0
	for k in 1 ..< 4000 {
	defer free_all(context.temp_allocator)
	f := fixture_make()
	defer fixture_destroy(&f)
	fa := Fail_Alloc{backing = context.allocator}
	alloc := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
	s: Scene
	if !testing.expect_value(t, init_resident(&s, 1024, 760, 1, alloc), Error.None) { return }
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	// A press alone no longer rebuilds the frame, so warm both ui buffers
	// with real rebuilds first: the failing Up must reach only build code.
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	x, y, ok := replay_point(&s, dst.Target{.Provider, 1, .Cost})
	if !testing.expect(t, ok) { return }
	_, e := on_pointer(&s, .Down, x, y)
	if !testing.expect_value(t, e, Error.None) { return }
	before := observe(&s)
	before_pick, _ := pick(&s, x, y)
	commands := make([]ui.Command, len(view(&s).commands), context.temp_allocator)
	copy(commands, view(&s).commands)
	labels := make([]string, len(view(&s).labels), context.temp_allocator)
	for label, i in view(&s).labels {
		labels[i] = strings.clone(label.text, context.temp_allocator)
	}
	fa.fail_at = fa.count + k
	out, err := on_pointer(&s, .Up, x, y)
	if err == .None {
		testing.expect(t, !fa.failed)
		completed = true
		destroy(&s)
		break
	}
	failures += 1
	testing.expect(t, fa.failed)
	testing.expect_value(t, err, Error.Alloc)
	testing.expect_value(t, out, Outcome{})
	testing.expect_value(t, observe(&s), before)
	after_pick, _ := pick(&s, x, y)
	testing.expect_value(t, after_pick, before_pick)
	if testing.expect_value(t, len(view(&s).commands), len(commands)) {
		for cmd, i in view(&s).commands { testing.expect_value(t, cmd, commands[i]) }
	}
	if testing.expect_value(t, len(view(&s).labels), len(labels)) {
		for label, i in view(&s).labels { testing.expect_value(t, label.text, labels[i]) }
	}
	fa.fail_at = 0
	_, retry := on_pointer(&s, .Up, x, y)
	testing.expect_value(t, retry, Error.None)
	testing.expect_value(t, observe(&s).state.provider, i64(1))
	destroy(&s)
	}
	testing.expect(t, completed)
	testing.expect(t, failures > 1)
}

// replace_source_data commits a source built outside the scene: ownership moves
// into the scene exactly once and the offered record is zeroed.
@(test)
test_replace_source_data_commit_transfers_ownership :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init(&s, 1024, 760, 1), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	fresh, berr := source_build(fixture_input(f), s.allocator, context.temp_allocator)
	if !testing.expect_value(t, berr, Error.None) { return }
	testing.expect(t, fresh.catalog != nil)
	testing.expect_value(t, replace_source_data(&s, &fresh), Error.None)
	testing.expect(t, fresh.catalog == nil && fresh.views == nil && fresh.empty == nil)
	testing.expect(t, s.src.catalog != nil)
	v, ok := query_view(&s, .Days30, 0)
	testing.expect(t, ok)
	testing.expect_value(t, usd_text(v.total.t.cost), "3.5551")
	// A second transfer replaces the first without a leak.
	again, aerr := source_build(fixture_input(f), s.allocator, context.temp_allocator)
	if !testing.expect_value(t, aerr, Error.None) { return }
	testing.expect_value(t, replace_source_data(&s, &again), Error.None)
	testing.expect(t, again.catalog == nil)
}

// A refused transfer destroys the offered source; the leak-checking test
// allocator proves nothing is left behind.
@(test)
test_replace_source_data_rejection_destroys_fresh :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene // never initialized: Closed
	f := fixture_make()
	defer fixture_destroy(&f)
	fresh, berr := source_build(fixture_input(f), context.allocator, context.temp_allocator)
	if !testing.expect_value(t, berr, Error.None) { return }
	testing.expect_value(t, replace_source_data(&s, &fresh), Error.Closed)
	testing.expect(t, fresh.catalog == nil && fresh.views == nil && fresh.empty == nil)
	testing.expect_value(t, replace_source_data(&s, nil), Error.Malformed)

	live: Scene
	testing.expect_value(t, init(&live, 1024, 760, 1), Error.None)
	defer destroy(&live)
	live.busy = true
	busy, berr2 := source_build(fixture_input(f), live.allocator, context.temp_allocator)
	if !testing.expect_value(t, berr2, Error.None) { return }
	testing.expect_value(t, replace_source_data(&live, &busy), Error.Busy)
	testing.expect(t, busy.catalog == nil)
	live.busy = false
}
