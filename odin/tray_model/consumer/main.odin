package consumer

import "core:fmt"
import "core:mem"
import "core:os"
import tm ".."
import uw "../../usage_windows"

// External consumer: real usage_windows totals through the public tray_model
// reducers. Synthetic data only. Exits nonzero on any mismatch, leak or bad
// free. Only the exported surface of tray_model is used.

MAX_MAG :: u128(79228162514264337593543950335) // 2^96 - 1

event :: proc(secs: i64, dir: string, cost: uw.Decimal) -> uw.PricedEvent {
	return uw.PricedEvent {
		timestamp = uw.Instant{secs = secs},
		agent = "claude",
		model = "m",
		session_id = "s",
		directory = uw.some_string(dir),
		cost = cost,
	}
}

// Canonical decimal for an integral number of cents (no trailing fraction zeros).
canonical_cents :: proc(cents: i64) -> uw.Decimal {
	d := uw.Decimal{mag = u128(cents), scale = 2}
	for d.scale > 0 && d.mag % 10 == 0 {
		d.mag /= 10
		d.scale -= 1
	}
	return d
}

Probe :: struct {
	d:     uw.Decimal,
	equal: bool,
}

// An allocator that always fails, for injected allocation failure.
fail_alloc :: proc(
	_: rawptr,
	mode: mem.Allocator_Mode,
	_: int,
	_: int,
	_: rawptr,
	_: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	#partial switch mode {
	case .Free, .Free_All:
		return nil, nil
	}
	return nil, .Out_Of_Memory
}

fail :: proc(msg: string, args: ..any) -> int {
	fmt.eprintf("consumer: ")
	fmt.eprintfln(msg, ..args)
	return 1
}

base_input :: proc(spend: uw.Decimal, present: bool, now: uw.Instant) -> tm.Input {
	return tm.Input {
		sample = tm.Sample{present = present, spend = spend},
		budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = tm.BUDGET_BIT,
		ratio_mask = tm.BUDGET_BIT,
		menu_mask = tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT,
		show_cost = true,
		default_refresh = 60,
		now = now,
	}
}

label_of :: proc(v: tm.View, id: string) -> string {
	for e in v.entries {
		if e.id == id {
			return e.label
		}
	}
	return "<missing>"
}

// The 2x strip of a fresh model fed with `spend`. The caller deletes it.
strip_for :: proc(spend: uw.Decimal, scratch: []u8, now: uw.Instant) -> ([]u8, bool) {
	m := new(tm.Model)
	defer free(m)
	if tm.init(m, 7) != .None {
		return nil, false
	}
	inp := base_input(spend, true, now)
	if e, _ := tm.update(m, &inp, scratch); e != .None {
		return nil, false
	}
	v, ve := tm.view(m)
	if ve != .None || len(v.strip.px2) == 0 {
		return nil, false
	}
	out := make([]u8, len(v.strip.px2))
	copy(out, v.strip.px2)
	return out, true
}

run :: proc() -> int {
	start := uw.Instant{secs = 1_000}
	end := uw.Instant{secs = 2_000}
	events := []uw.PricedEvent {
		event(999, "/in", canonical_cents(9900)), // before start
		event(1_000, "/in", canonical_cents(125)), // exactly at start (included)
		event(1_999, "/in", canonical_cents(125)), // inside
		event(2_000, "/in", canonical_cents(9900)), // exactly at end (excluded)
		event(1_500, "/out", canonical_cents(9900)), // excluded directory
	}
	dirs := []string{"/in"}
	total, err := uw.exact_event_cost(events, start, end, dirs)
	if err != .None {
		return fail("exact_event_cost: %v", err)
	}
	if total != (uw.Decimal{mag = 25, scale = 1}) {
		return fail("total %v is not 2.5", total)
	}
	m := new(tm.Model)
	defer free(m)
	scratch, alloc_err := mem.make_aligned([]u8, tm.SCRATCH_BYTES, tm.SCRATCH_ALIGN)
	if alloc_err != nil {
		return fail("scratch allocation")
	}
	defer delete(scratch)
	if e := tm.init(m, 42); e != .None {
		return fail("init: %v", e)
	}
	inp := base_input(total, true, end)
	if e, _ := tm.update(m, &inp, scratch); e != .None {
		return fail("update: %v", e)
	}
	v, ve := tm.view(m)
	if ve != .None || v.title != "$2" {
		return fail("title %q %v", v.title, ve)
	}
	if s := label_of(v, "budget_summary"); s != "Daily spent $2.50 / $10.00" {
		return fail("summary %q", s)
	}

	// Independent geometry of the 25% strip: a 36 px icon, a 6 px gap and
	// a blank cell followed by three 12 px glyphs at 2x, half of that at 1x.
	{
		ICON_2X :: 36
		GAP_2X :: 6 + 12
		CELL_2X :: 12
		GLYPHS :: len("25%")
		W2 :: ICON_2X + GAP_2X + GLYPHS * CELL_2X
		H2 :: 36
		W1 :: W2 / 2
		H1 :: H2 / 2
		STRIDE_2X :: W2 * 4

		st := v.strip
		valid_1x := st.w1 == W1 && st.h1 == H1 && len(st.px1) == W1 * H1 * 4
		valid_2x := st.w2 == W2 && st.h2 == H2 && len(st.px2) == STRIDE_2X * H2
		if !st.template || !valid_1x || !valid_2x {
			return fail("25%% strip geometry %dx%d / %dx%d template=%v", st.w2, st.h2, st.w1, st.h1, st.template)
		}
		for scale in ([]int{2, 1}) {
			w, h := W2, H2
			icon, gap, cell := ICON_2X, GAP_2X, CELL_2X
			px := st.px2
			if scale == 1 {
				w, h = W1, H1
				icon, gap, cell = ICON_2X / 2, GAP_2X / 2, CELL_2X / 2
				px = st.px1
			}
			icon_ink := 0
			fractional: [GLYPHS]int
			peak: [GLYPHS]u8
			for y in 0 ..< h {
				for x in 0 ..< w {
					a := px[(y * w + x) * 4 + 3]
					if x < icon {
						if a != 0 { icon_ink += 1 }
					} else if x < icon + gap {
						if a != 0 { return fail("ink in gap at %d,%d", x, y) }
					} else {
						i := (x - icon - gap) / cell
						if a > 0 && a < 255 { fractional[i] += 1 }
						if a > peak[i] { peak[i] = a }
					}
					if scale == 1 {
						i := y * 2 * STRIDE_2X + x * 2 * 4 + 3
						below := i + STRIDE_2X
						sum := int(st.px2[i]) + int(st.px2[i+4]) + int(st.px2[below]) + int(st.px2[below+4])
						if int(a) != (sum + 2) / 4 { return fail("downsample mismatch at %d,%d", x, y) }
					}
				}
			}
			if icon_ink == 0 { return fail("strip has no icon ink") }
			for i in 0 ..< GLYPHS {
				if fractional[i] < 2 || peak[i] < 160 { return fail("glyph %d lacks coverage at %dx", i, scale) }
			}
		}
	}

	// 25 percent: the real usage_windows total yields exactly the strip of the
	// hand-written decimal 2.5, and a different one for 2.4 and 2.6.
	real_strip, rok := strip_for(total, scratch, end)
	if !rok {
		return fail("strip of the real total")
	}
	defer delete(real_strip)
	probes := [3]Probe{{uw.Decimal{mag = 25, scale = 1}, true}, {uw.Decimal{mag = 24, scale = 1}, false}, {uw.Decimal{mag = 26, scale = 1}, false}}
	for c in probes {
		other, ook := strip_for(c.d, scratch, end)
		if !ook {
			return fail("strip of %v", c.d)
		}
		same := mem.compare(real_strip, other) == 0
		delete(other)
		if same != c.equal {
			return fail("25%% strip equality with %v is %v, want %v", c.d, same, c.equal)
		}
	}

	// Change one event, recompute, and observe dirty bits.
	events[2] = event(1_999, "/in", canonical_cents(225))
	total, err = uw.exact_event_cost(events, start, end, dirs)
	if err != .None {
		return fail("recompute: %v", err)
	}
	inp.sample.spend = total
	old_gen := v.generation
	e2, changes := tm.update(m, &inp, scratch)
	if e2 != .None || .Title not_in changes || .BudgetSummary not_in changes || .StripKey not_in changes {
		return fail("recompute: %v %v", e2, changes)
	}
	// The old token is stale now.
	if ae, _, _ := tm.activate(m, 42, old_gen, "refresh", scratch); ae != .StaleGeneration {
		return fail("stale click accepted: %v", ae)
	}
	v, _ = tm.view(m)
	if v.title != "$4" { // 3.50 is a tie and rounds to the even 4
		return fail("title after change %q", v.title)
	}
	if ae, _, intent := tm.activate(m, 42, v.generation, "refresh", scratch); ae != .None || intent.kind != .Refresh {
		return fail("refresh: %v", ae)
	}

	// Empty event window: an included window without events costs zero, and a
	// reversed window is zero as well.
	for w in ([2][2]i64{{5_000, 6_000}, {2_000, 1_000}}) {
		zero, zerr := uw.exact_event_cost(events, uw.Instant{secs = w[0]}, uw.Instant{secs = w[1]}, dirs)
		if zerr != .None || zero != (uw.Decimal{}) {
			return fail("empty window %v: %v %v", w, zero, zerr)
		}
		zinp := base_input(zero, true, end)
		if e, _ := tm.update(m, &zinp, scratch); e != .None {
			return fail("update zero: %v", e)
		}
		v, _ = tm.view(m)
		if v.title != "$0" || label_of(v, "budget_summary") != "Daily spent $0.00 / $10.00" {
			return fail("zero projection %q %q", v.title, label_of(v, "budget_summary"))
		}
	}

	// Absent local sample stays absent even when the host has other data.
	ainp := base_input({}, false, end)
	if e, _ := tm.update(m, &ainp, scratch); e != .None {
		return fail("update absent: %v", e)
	}
	v, _ = tm.view(m)
	if v.title != "$—" || label_of(v, "budget_summary") != "Daily usage unavailable" {
		return fail("absent projection %q %q", v.title, label_of(v, "budget_summary"))
	}

	// CostOverflow: no partial total reaches the model.
	gen_before := v.generation
	big := []uw.PricedEvent {
		event(1_100, "/in", uw.Decimal{mag = MAX_MAG}),
		event(1_200, "/in", uw.Decimal{mag = MAX_MAG}),
	}
	partial, oerr := uw.exact_event_cost(big, start, end, dirs)
	if oerr != .CostOverflow || partial != (uw.Decimal{}) {
		return fail("overflow: %v %v", partial, oerr)
	}
	v, _ = tm.view(m)
	if v.generation != gen_before {
		return fail("overflow moved the generation")
	}

	// Injected allocation failure inside usage_windows: error, zero total.
	failing := mem.Allocator {
		procedure = fail_alloc,
	}
	lost, aerr := uw.exact_event_cost(events, start, end, dirs, failing)
	if aerr != .AllocationFailure || lost != (uw.Decimal{}) {
		return fail("allocation failure: %v %v", lost, aerr)
	}
	v, _ = tm.view(m)
	if v.generation != gen_before {
		return fail("allocation failure moved the generation")
	}
	tm.invalidate(m)
	return 0
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	code := run()
	bad := false
	if len(track.allocation_map) > 0 {
		fmt.eprintln("leaks:", len(track.allocation_map))
		bad = true
	}
	if len(track.bad_free_array) > 0 {
		fmt.eprintln("bad frees:", len(track.bad_free_array))
		bad = true
	}
	mem.tracking_allocator_destroy(&track)
	if code != 0 || bad {
		os.exit(1)
	}
	fmt.println("consumer ok")
}
