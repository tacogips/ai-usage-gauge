#+test
package usage_snapshot

import "core:fmt"
import "core:mem"
import "core:testing"
import S "../usage_sources"
import W "windows"

// ----- helpers -----

jan1 :: i64(1704067200) // 2024-01-01T00:00:00Z

@(private)
day_secs :: proc(y: i32, m: u8, d: u8) -> i64 {
	return W.date_ordinal(W.Date{year = y, month = m, day = d}) * 86400
}

@(private)
utc_days :: proc(t: ^testing.T, first: W.Date, n: int, offset: i32 = 0) -> []W.DayBoundary {
	// Caller owns; tests leak via temp allocator implicitly through static
	// arrays in each test instead. This helper allocates from context.
	days := make([]W.DayBoundary, n, context.temp_allocator)
	base := W.date_ordinal(first)
	for i in 0 ..< n {
		days[i] = W.DayBoundary{
			date = W.date_from_ordinal(base + i64(i)),
			start = W.Instant{secs = (base + i64(i)) * 86400 - i64(offset)},
			end = W.Instant{secs = (base + i64(i) + 1) * 86400 - i64(offset)},
		}
	}
	return days
}

@(private)
utc_offsets :: proc(days: []W.DayBoundary, offset: i32 = 0) -> []W.OffsetSegment {
	offs := make([]W.OffsetSegment, 1, context.temp_allocator)
	offs[0] = W.OffsetSegment{start = days[0].start, end = days[len(days) - 1].end, offset_seconds = offset}
	return offs
}

@(private)
custom_book :: proc() -> RateBook {
	// model "m": $1/M input, $2/M output, $0.5/M read, $1.25/M 5m, $2/M 1h.
	entries := make([]RateEntry, 1, context.temp_allocator)
	entries[0] = RateEntry{
		model = "m", input = 1_000_000, output = 2_000_000,
		has_read = true, read = 500_000, has_5m = true, five = 1_250_000,
		has_1h = true, oneh = 2_000_000,
	}
	return RateBook{revision = 1, entries = entries}
}

@(private)
test_book :: proc() -> RateBook {
	// pricing_tests.rs JSON rates in picodollars/token.
	entries := make([]RateEntry, 1, context.temp_allocator)
	entries[0] = RateEntry{
		model = "test-model", input = 1_000_000, output = 2_000_000,
		has_read = true, read = 500_000, has_5m = true, five = 3_000_000,
		has_1h = true, oneh = 4_000_000, has_upper_input = true, upper_input = 2_000_000,
	}
	return RateBook{revision = 1, entries = entries}
}

@(private)
ev :: proc(
	src: S.Source, secs: i64, session, req, msg, model: string,
	input, output, creation, read, five, oneh: u64,
	dir: string = "", has_dir: bool = false, effort: string = "", has_eff: bool = false,
	nanos: u32 = 0,
) -> S.Event {
	return S.Event{
		source = src, timestamp = S.Instant{secs = secs, nanos = nanos},
		session_id = session, request_id = req, message_id = msg, model = model,
		directory = dir, has_directory = has_dir, effort = effort, has_effort = has_eff,
		input_tokens = input, output_tokens = output,
		cache_creation_tokens = creation, cache_read_tokens = read,
		cache_creation_5m_tokens = five, cache_creation_1h_tokens = oneh,
	}
}

@(private)
binding :: proc(machine: string, epoch: u64 = 1, has_since: bool = false, since_secs: i64 = 0) -> Binding {
	return Binding{
		machine = machine, epoch = epoch, sources_mask = SRC_ALL,
		coverage = S.Coverage{
			since = S.Instant{secs = since_secs}, has_since = has_since, zone_id = "UTC",
		},
	}
}

@(private)
fresh_input :: proc(machine: string, epoch: u64, gen: u64, obs: i64, events: []S.Event) -> Input {
	return Input{
		machine = machine, epoch = epoch, status = .Fresh,
		observed_through = S.Instant{secs = obs}, has_observed = true,
		view = S.View{generation = gen, events = events},
	}
}

@(private)
base_request :: proc(days: []W.DayBoundary, offsets: []W.OffsetSegment, now: W.Instant, machines: []string) -> Request {
	bs := make([]Binding, len(machines), context.temp_allocator)
	for m, i in machines {
		bs[i] = binding(m)
	}
	return Request{
		now = now, cycle = W.Cycle{kind = .Daily},
		sel_start = days[0].start, sel_end = days[len(days) - 1].end,
		zone_id = "UTC", days = days, offsets = offsets,
		rates = RateBook{revision = 1}, disposition = .Current, bindings = bs,
	}
}

@(private)
setup_owner :: proc(t: ^testing.T) -> Owner {
	o: Owner
	testing.expect(t, init(&o, default_limits(), context.allocator) == .None, "init")
	return o
}

@(private)
dec_eq :: proc(t: ^testing.T, d: W.Decimal, text: string, msg: string) {
	want, e := W.decimal_parse(text)
	testing.expect(t, e == .None, "parse want")
	testing.expect(t, W.decimal_cmp(d, want) == 0, msg)
}

@(private)
always_stop :: proc(ctx: rawptr) -> bool { return true }

// ----- PR1 pricing -----

@(test)
test_pr1_pricing_vectors :: proc(t: ^testing.T) {
	book := test_book()
	// pricing_tests.rs:123 vector.
	p, err := price_event(.Claude, "TEST-MODEL-20250514", 1000, 250_000, 0, 100, 40, 20, 30, book, context.temp_allocator)
	testing.expect(t, err == .None && !p.unpriced, "pr1 priced")
	dec_eq(t, p.cost, "0.300350", "pr1 0.300350")

	// Sonnet defaults with zero input tokens.
	p2, _ := price_event(.Claude, "claude-sonnet-4", 1000, 0, 0, 100, 40, 0, 30, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, p2.cost, "0.0004545", "sonnet defaults")

	// Tier boundaries on the custom book ($1/M input).
	wants := [3]string{"0.199999", "0.2", "0.200001"}
	ns := [3]u64{199_999, 200_000, 200_001}
	for want, n in wants {
		nn := ns[n]
		pp, _ := price_event(.Codex, "m", 0, nn, 0, 0, 0, 0, 0, custom_book(), context.temp_allocator)
		dec_eq(t, pp.cost, want, "tier boundary")
	}

	// Explicit zero read lane vs absent (absent = input/10 = $0.1/M).
	zero_book := RateBook{revision = 1, entries = []RateEntry{
		{model = "z", input = 1_000_000, output = 0, has_read = true, read = 0},
	}}
	pz, _ := price_event(.Codex, "z", 0, 0, 0, 0, 1_000_000, 0, 0, zero_book, context.temp_allocator)
	dec_eq(t, pz.cost, "0", "explicit zero read")
	abs_book := RateBook{revision = 1, entries = []RateEntry{
		{model = "a", input = 1_000_000, output = 0},
	}}
	pa, _ := price_event(.Codex, "a", 0, 0, 0, 0, 1_000_000, 0, 0, abs_book, context.temp_allocator)
	dec_eq(t, pa.cost, "0.1", "absent read defaults to input/10")

	// Invalid split: counters retained by caller, event unpriced.
	pi, _ := price_event(.Claude, "m", 0, 10, 0, 10, 0, 8, 8, custom_book(), context.temp_allocator)
	testing.expect(t, pi.unpriced && pi.invalid_split && pi.cost.mag == 0, "invalid split")

	// Aliases: prefix + date suffix against fallback table.
	pal, _ := price_event(.Claude, "anthropic/claude-sonnet-4-2025-08-07", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, pal.cost, "3", "alias anthropic prefix+date")
	pal2, _ := price_event(.Codex, "openai/gpt-5:0", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, pal2.cost, "1.25", "alias :0 strip")

	// Family fallback is estimated.
	pf, _ := price_event(.Claude, "claude-opus-9", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, pf.estimated && !pf.unpriced, "family estimated")
	dec_eq(t, pf.cost, "5", "family opus rate")

	// Reserved names stay unpriced even with an override present.
	res_book := RateBook{revision = 1, entries = []RateEntry{
		{model = "unknown", input = 1_000_000, output = 1_000_000},
	}}
	pr, _ := price_event(.Claude, "UNKNOWN", 0, 100, 0, 0, 0, 0, 0, res_book, context.temp_allocator)
	testing.expect(t, pr.unpriced, "reserved unknown")
	pr2, _ := price_event(.Claude, "<synthetic>", 0, 100, 0, 0, 0, 0, 0, res_book, context.temp_allocator)
	testing.expect(t, pr2.unpriced, "reserved angle")

	// Ordinary miss: unpriced, zero known cost.
	pm, _ := price_event(.Claude, "no-such-model", 0, 100, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, pm.unpriced && pm.cost.mag == 0, "miss unpriced")

	// Half-picodollar ties to even.
	q0, _ := round_half_even_100(50)
	q1, _ := round_half_even_100(150)
	q2, _ := round_half_even_100(250)
	testing.expect_value(t, q0, u128(0))
	testing.expect_value(t, q1, u128(2))
	testing.expect_value(t, q2, u128(2))

	// Overflow aborts instead of wrapping.
	big_book := RateBook{revision = 1, entries = []RateEntry{
		{model = "big", input = max(u64), output = 0},
	}}
	_, oerr := price_event(.Claude, "big", 0, max(u64), 0, 0, 0, 0, 0, big_book, context.temp_allocator)
	testing.expect(t, oerr == .CostOverflow, "cost overflow")
}

@(test)
test_pr2_antigravity_schedule :: proc(t: ^testing.T) {
	empty := RateBook{revision = 1}
	price1m :: proc(src: S.Source, model: string, secs: i64) -> (W.Decimal, bool, bool) {
		p, _ := price_event(src, model, secs, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
		return p.cost, p.unpriced, p.estimated
	}
	// Cutoff minus one second, equality, plus one (nanos tested via secs).
	c1, _, _ := price1m(.Antigravity, "gemini-4-argon", 1_796_083_199)
	dec_eq(t, c1, "2", "argon before cutoff")
	c2, _, _ := price1m(.Antigravity, "gemini-4-argon", 1_796_083_200)
	dec_eq(t, c2, "4", "argon at cutoff")
	c3, _, _ := price1m(.Antigravity, "gemini-4-carbon", 1_796_083_201)
	dec_eq(t, c3, "4", "carbon after cutoff")
	f1, _, _ := price1m(.Antigravity, "gemini-3.8-flash", 1_798_761_599)
	dec_eq(t, f1, "0.75", "flash before cutoff")
	f2, _, _ := price1m(.Antigravity, "gemini-3.8-flash", 1_798_761_600)
	dec_eq(t, f2, "1.5", "flash at cutoff")
	n1, _, _ := price1m(.Antigravity, "gemini-4-neon", 0)
	dec_eq(t, n1, "3", "neon")
	h1, _, _ := price1m(.Antigravity, "gemini-4-hydrogen", 0)
	dec_eq(t, h1, "1.5", "hydrogen")
	// Provider prefix + snapshot suffix variants (review note 5).
	v1, _, _ := price1m(.Antigravity, "google/gemini-4-neon-20260101", 0)
	dec_eq(t, v1, "3", "agy prefix+suffix")
	v2, _, _ := price1m(.Antigravity, "gemini/gemini-4-hydrogen:0", 0)
	dec_eq(t, v2, "1.5", "agy :0 suffix")
	// Provider isolation: same name from Claude misses the agy schedule and
	// the fallback table (argon is schedule-only) => unpriced; neon is in
	// the fallback table at $3/M for any provider.
	iso, iso_unp, _ := price1m(.Claude, "gemini-4-argon", 1_796_083_199)
	testing.expect(t, iso_unp && iso.mag == 0, "non-agy isolation unpriced")
	iso2, _, _ := price1m(.Claude, "gemini-4-neon", 0)
	dec_eq(t, iso2, "3", "fallback neon any provider")
	// Read lane from schedule: neon read $0.15/M.
	pr, _ := price_event(.Antigravity, "gemini-4-neon", 0, 0, 0, 0, 1_000_000, 0, 0, empty, context.temp_allocator)
	dec_eq(t, pr.cost, "0.15", "neon read lane")
}

// ----- RF2 lifecycle / ordering -----

@(test)
test_rf2_owner_lifecycle :: proc(t: ^testing.T) {
	// Zeroed owner: InvalidState everywhere (review note 9).
	z: Owner
	_, verr := view(&z)
	testing.expect(t, verr == .InvalidState, "zero view")
	testing.expect(t, cancel(&z, Ticket{serial = 1}) == .InvalidState, "zero cancel")
	testing.expect(t, finish(&z, Ticket{serial = 1}, nil, {}, context.temp_allocator) == .InvalidState, "zero finish")
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	req := base_request(days, offs, W.Instant{secs = jan1 + 36 * 3600}, {"m1"})
	_, berr := begin(&z, req)
	testing.expect(t, berr == .InvalidState, "zero begin")

	o := setup_owner(t)
	defer destroy(&o)
	_, verr2 := view(&o)
	testing.expect(t, verr2 == .NoSnapshot, "initialized no snapshot")

	now := req.now.secs
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "claude-sonnet-4", 100, 0, 0, 0, 0, 0)}
	inp := []Input{fresh_input("m1", 1, 1, now, evs)}

	ta, _ := begin(&o, req)
	tb, _ := begin(&o, req) // supersedes A
	testing.expect(t, tb.serial == ta.serial + 1, "serials increase")
	testing.expect(t, finish(&o, ta, inp, {}, context.temp_allocator) == .StaleTicket, "superseded A stale")
	// Failed begin preserves pending B.
	bad := req
	bad.sel_start, bad.sel_end = req.sel_end, req.sel_start
	_, berr2 := begin(&o, bad)
	testing.expect(t, berr2 == .InvalidInput, "reversed selection rejected")
	testing.expect(t, finish(&o, tb, inp, {}, context.temp_allocator) == .None, "B publishes")
	v, _ := view(&o)
	testing.expect_value(t, v.serial, tb.serial)
	testing.expect_value(t, v.selected.totals.events, u64(1))
	// Duplicate completion is stale; nothing changes.
	testing.expect(t, finish(&o, tb, inp, {}, context.temp_allocator) == .StaleTicket, "duplicate stale")

	// Cancel consumes only the matching ticket.
	tc, _ := begin(&o, req)
	testing.expect(t, cancel(&o, ta) == .StaleTicket, "cancel old stale")
	testing.expect(t, cancel(&o, tc) == .None, "cancel pending")
	testing.expect(t, finish(&o, tc, inp, {}, context.temp_allocator) == .StaleTicket, "cancelled cannot publish")

	// Generation regression rejected, published preserved.
	td, _ := begin(&o, req)
	inp2 := []Input{fresh_input("m1", 1, 2, now, evs)}
	testing.expect(t, finish(&o, td, inp2, {}, context.temp_allocator) == .None, "gen2 publishes")
	te, _ := begin(&o, req)
	testing.expect(t, finish(&o, te, inp, {}, context.temp_allocator) == .InvalidInput, "gen regression")
	v2, _ := view(&o)
	testing.expect_value(t, v2.serial, td.serial)

	// Equal generation with different observed_through rejected (note 3).
	tf, _ := begin(&o, req)
	inp3 := []Input{fresh_input("m1", 1, 2, now - 3600, evs)}
	testing.expect(t, finish(&o, tf, inp3, {}, context.temp_allocator) == .InvalidInput, "equal gen diff cutoff")
	// Equal generation requery with identical bounds succeeds.
	tg, _ := begin(&o, req)
	testing.expect(t, finish(&o, tg, inp2, {}, context.temp_allocator) == .None, "equal gen requery")

	// Rate revision: lower rejected; equal-but-different contents rejected.
	req_lo := req
	req_lo.rates = RateBook{revision = 1, entries = []RateEntry{{model = "m", input = 5}}}
	th, _ := begin(&o, req)
	testing.expect(t, finish(&o, th, inp2, {}, context.temp_allocator) == .None, "baseline rev1 empty book")
	// (baseline above used rev1 empty; now equal rev different contents)
	ti, _ := begin(&o, req_lo)
	testing.expect(t, finish(&o, ti, inp2, {}, context.temp_allocator) == .InvalidRate, "equal rev diff contents")

	// Destroyed owner: InvalidState; destroy is safe twice.
	destroy(&o)
	_, verr3 := view(&o)
	testing.expect(t, verr3 == .InvalidState, "destroyed view")
	destroy(&o)
}

@(test)
test_rf2_stop_cancels_and_preserves :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "claude-sonnet-4", 100, 0, 0, 0, 0, 0)}
	inp := []Input{fresh_input("m1", 1, 1, now, evs)}
	t1, _ := begin(&o, req)
	testing.expect(t, finish(&o, t1, inp, {}, context.temp_allocator) == .None, "first publishes")
	before, _ := view(&o)
	t2, _ := begin(&o, req)
	stop := S.Stop{should_stop = always_stop}
	err := finish(&o, t2, inp, stop, context.temp_allocator)
	testing.expect(t, err == .Cancelled, "stop cancels")
	after, _ := view(&o)
	testing.expect_value(t, after.serial, before.serial)
	// Ticket was consumed by the matching finish attempt.
	testing.expect(t, finish(&o, t2, inp, {}, context.temp_allocator) == .StaleTicket, "cancelled ticket consumed")
}

// ----- AG1 conservation -----

@(test)
test_ag1_two_machine_conservation :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600 // Jan 2 12:00
	req := base_request(days, offs, W.Instant{secs = now}, {"m1", "m2"})
	req.rates = custom_book()
	m1_events := []S.Event{
		ev(.Claude, jan1 + 10 * 3600, "s1", "r1", "msg1", "m", 100, 50, 0, 10, 0, 0, "/work", true, "high", true),
		ev(.Codex, jan1 + 23 * 3600 + 45 * 60, "s1", "r2", "", "m", 200, 0, 0, 0, 0, 0),
		ev(.Codex, jan1 + 24 * 3600 + 15 * 60, "s1", "r3", "", "m", 300, 0, 0, 0, 0, 0),
		ev(.Antigravity, jan1 + 25 * 3600, "conv1", "9", "9", "m", 400, 0, 0, 0, 0, 0, "/ag", true),
	}
	m2_events := []S.Event{
		// Cross-machine duplicate identity survives on m2.
		ev(.Claude, jan1 + 10 * 3600, "s1", "r1", "msg1", "m", 7, 0, 0, 0, 0, 0),
	}
	inp := []Input{
		fresh_input("m1", 1, 1, now, m1_events),
		fresh_input("m2", 1, 1, now, m2_events),
	}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "finish")
	v, _ := view(&o)
	sel := v.selected
	testing.expect_value(t, sel.totals.events, u64(5))
	testing.expect_value(t, sel.totals.input, u64(1007))
	testing.expect_value(t, sel.totals.output, u64(50))
	testing.expect_value(t, sel.totals.read, u64(10))
	testing.expect_value(t, sel.distinct_sessions, u64(4))
	testing.expect(t, sel.quality == .Exact, "exact coverage")
	// Partitions conserve.
	sum_m, sum_p, sum_mod, sum_det: u64
	for r in sel.machines { sum_m += r.totals.input }
	for r in sel.providers { sum_p += r.totals.input }
	for r in sel.models { sum_mod += r.totals.input }
	for r in sel.details { sum_det += r.totals.input }
	testing.expect_value(t, sum_m, u64(1007))
	testing.expect_value(t, sum_p, u64(1007))
	testing.expect_value(t, sum_mod, u64(1007))
	testing.expect_value(t, sum_det, u64(1007))
	// Model grouping merges identical model across providers by provider key:
	// providers claude/codex/agy present.
	testing.expect_value(t, len(sel.providers), 3)
	// Daily conservation + cross-midnight session in daily rows on both days.
	din: u64
	jan2_seen := false
	for r in v.daily {
		din += r.totals.input
		if r.date == (W.Date{year = 2024, month = 1, day = 2}) && r.totals.input >= 300 {
			jan2_seen = true
		}
	}
	testing.expect_value(t, din, u64(1007))
	testing.expect(t, jan2_seen, "cross-midnight day2 row")
	// Session (quarter-hour) conservation.
	sin: u64
	for r in v.sessions { sin += r.totals.input }
	testing.expect_value(t, sin, u64(1007))
	// Hourly graph rows exist for the 23:45 and 00:15 events (distinct dates).
	testing.expect(t, len(v.hourly) >= 2, "hourly rows")
	testing.expect(t, len(v.six_hour) >= 1, "six-hour rows")

	// Duplicate identity within one machine is rejected.
	o2 := setup_owner(t)
	defer destroy(&o2)
	dup_events := []S.Event{
		ev(.Claude, jan1 + 3600, "s", "r", "m", "m", 1, 0, 0, 0, 0, 0),
		ev(.Claude, jan1 + 3600, "s", "r", "m", "m", 2, 0, 0, 0, 0, 0),
	}
	req1 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req1.rates = custom_book()
	tk2, _ := begin(&o2, req1)
	dup_inp := []Input{fresh_input("m1", 1, 1, now, dup_events)}
	testing.expect(t, finish(&o2, tk2, dup_inp, {}, context.temp_allocator) == .InvalidInput, "dup identity")
}

// ----- TM1 intervals, buckets, blocks -----

@(test)
test_tm1_selection_and_blocks :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	at :: proc(h, m: int) -> i64 { return jan1 + i64(h) * 3600 + i64(m) * 60 }
	evs := []S.Event{
		ev(.Claude, at(11, 6), "s", "r1", "", "m", 1, 0, 0, 0, 0, 0),
		ev(.Claude, at(11, 7), "s", "r2", "", "m", 2, 0, 0, 0, 0, 0),
		ev(.Claude, at(11, 8), "s", "r3", "", "m", 3, 0, 0, 0, 0, 0),
		ev(.Claude, at(12, 7), "s", "r4", "", "m", 4, 0, 0, 0, 0, 0),
	}
	// [11:07, 12:07) -> tokens 2+3 = $5 at $1/M (input tokens are dollars/1e6).
	req.sel_start = W.Instant{secs = at(11, 7)}
	req.sel_end = W.Instant{secs = at(12, 7)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "tm1a finish")
	v, _ := view(&o)
	testing.expect_value(t, v.selected.totals.input, u64(5))
	// Adjacent nanoseconds: event at end-1ns included, at end excluded.
	o2 := setup_owner(t)
	defer defer_destroy2(&o2)
	evs2 := []S.Event{
		ev(.Claude, at(11, 7), "s", "r2", "", "m", 2, 0, 0, 0, 0, 0, "", false, "", false, 0),
		ev(.Claude, at(12, 7), "s", "r4", "", "m", 4, 0, 0, 0, 0, 0, "", false, "", false, 999_999_999),
	}
	// r4 at 12:07:00.999... is at/after end (12:07:00) -> excluded.
	tk2, _ := begin(&o2, req)
	testing.expect(t, finish(&o2, tk2, []Input{fresh_input("m1", 1, 1, now, evs2)}, {}, context.temp_allocator) == .None, "tm1b finish")
	v2, _ := view(&o2)
	testing.expect_value(t, v2.selected.totals.input, u64(2))

	// Empty selection: no blocks even though a block spans the instant.
	o3 := setup_owner(t)
	defer destroy(&o3)
	req3 := req
	req3.sel_start = W.Instant{secs = at(11, 30)}
	req3.sel_end = req3.sel_start
	tk3, _ := begin(&o3, req3)
	testing.expect(t, finish(&o3, tk3, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "tm1c finish")
	v3, _ := view(&o3)
	testing.expect_value(t, len(v3.blocks), 0)
	testing.expect(t, v3.selected.quality == .Exact && v3.selected.has_totals, "empty exact")

	// Cross-midnight block retains both events for day two.
	o4 := setup_owner(t)
	defer destroy(&o4)
	req4 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req4.rates = custom_book()
	evs4 := []S.Event{
		ev(.Claude, jan1 + 23 * 3600 + 45 * 60, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0),
		ev(.Claude, jan1 + 24 * 3600 + 15 * 60, "s", "r2", "", "m", 20, 0, 0, 0, 0, 0),
	}
	tk4, _ := begin(&o4, req4)
	testing.expect(t, finish(&o4, tk4, []Input{fresh_input("m1", 1, 1, now, evs4)}, {}, context.temp_allocator) == .None, "tm1d finish")
	v4, _ := view(&o4)
	testing.expect_value(t, len(v4.blocks), 1)
	if len(v4.blocks) == 1 {
		testing.expect_value(t, v4.blocks[0].last.secs, jan1 + 24 * 3600 + 15 * 60)
		testing.expect_value(t, v4.blocks[0].start.secs, jan1 + 23 * 3600)
	}

	// Exact five-hour break from block start opens a new block.
	o5 := setup_owner(t)
	defer destroy(&o5)
	evs5 := []S.Event{
		ev(.Claude, at(10, 15), "s", "r1", "", "m", 1, 0, 0, 0, 0, 0),
		ev(.Claude, at(15, 0), "s", "r2", "", "m", 1, 0, 0, 0, 0, 0),
	}
	req5 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req5.rates = custom_book()
	tk5, _ := begin(&o5, req5)
	testing.expect(t, finish(&o5, tk5, []Input{fresh_input("m1", 1, 1, now, evs5)}, {}, context.temp_allocator) == .None, "tm1e finish")
	v5, _ := view(&o5)
	testing.expect_value(t, len(v5.blocks), 2)

	// Uncertain prefix: coverage starts <5h before first relevant event.
	o6 := setup_owner(t)
	defer destroy(&o6)
	req6 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req6.rates = custom_book()
	req6.bindings = []Binding{binding("m1", 1, true, jan1 + 9 * 3600)}
	evs6 := []S.Event{ev(.Claude, at(10, 15), "s", "r1", "", "m", 1, 0, 0, 0, 0, 0)}
	tk6, _ := begin(&o6, req6)
	testing.expect(t, finish(&o6, tk6, []Input{fresh_input("m1", 1, 1, now, evs6)}, {}, context.temp_allocator) == .None, "tm1f finish")
	v6, _ := view(&o6)
	testing.expect_value(t, len(v6.blocks), 1)
	if len(v6.blocks) == 1 {
		testing.expect(t, v6.blocks[0].uncertain_prefix, "uncertain prefix flagged")
	}
}

@(private)
defer_destroy2 :: proc(o: ^Owner) { destroy(o) }

@(test)
test_tm1_pre_epoch_bucket :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 1969, month = 12, day = 31}, 2)
	offs := utc_offsets(days)
	now := W.Instant{secs = 3600} // 1970-01-01 01:00Z
	req := base_request(days, offs, now, {"m1"})
	req.rates = custom_book()
	req.sel_start = W.Instant{secs = -3600}
	req.sel_end = W.Instant{secs = 3600}
	evs := []S.Event{ev(.Claude, -1, "s", "r1", "", "m", 1000, 0, 0, 0, 0, 0, "", false, "", false, 500_000_000)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, 3600, evs)}, {}, context.temp_allocator) == .None, "pre-epoch finish")
	v, _ := view(&o)
	testing.expect_value(t, len(v.sessions), 1)
	if len(v.sessions) == 1 {
		testing.expect_value(t, v.sessions[0].bucket, i64(-900))
	}
}

// ----- TM2 DST, cycles, budget -----

@(private)
dst_spring_days :: proc(t: ^testing.T) -> []W.DayBoundary {
	// US Eastern spring forward 2024-03-10: Mar9 05Z->Mar10 05Z (24h EST),
	// Mar10 05Z->Mar11 04Z (23h), Mar11 04Z->Mar12 04Z (24h EDT).
	days := make([]W.DayBoundary, 3, context.temp_allocator)
	mar9 := day_secs(2024, 3, 9)
	days[0] = W.DayBoundary{date = {2024, 3, 9}, start = {secs = mar9 + 5 * 3600}, end = {secs = mar9 + 29 * 3600}}
	days[1] = W.DayBoundary{date = {2024, 3, 10}, start = {secs = mar9 + 29 * 3600}, end = {secs = mar9 + 52 * 3600}}
	days[2] = W.DayBoundary{date = {2024, 3, 11}, start = {secs = mar9 + 52 * 3600}, end = {secs = mar9 + 76 * 3600}}
	return days
}

@(test)
test_tm2_spring_forward_budget :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := dst_spring_days(t)
	mar9 := day_secs(2024, 3, 9)
	offs := make([]W.OffsetSegment, 2, context.temp_allocator)
	offs[0] = W.OffsetSegment{start = days[0].start, end = {secs = mar9 + 31 * 3600}, offset_seconds = -5 * 3600}
	offs[1] = W.OffsetSegment{start = {secs = mar9 + 31 * 3600}, end = days[2].end, offset_seconds = -4 * 3600}
	now_secs := mar9 + 29 * 3600 + 7 * 3600 // Mar10 12:00Z = 08:00 EDT
	req := base_request(days, offs, W.Instant{secs = now_secs}, {"m1"})
	// base_request sets zone UTC; fix zone to match binding coverage below.
	req.zone_id = "US/Eastern"
	req.bindings[0].coverage.zone_id = "US/Eastern"
	req.rates = custom_book()
	// Budget cap $2; spend $3 (3M tokens at $1/M) in the Mar10 cycle.
	budget2, _ := W.decimal_parse("2")
	req.has_budget = true
	req.budget = budget2
	evs := []S.Event{ev(.Claude, now_secs - 3600, "s", "r1", "", "m", 3_000_000, 0, 0, 0, 0, 0)}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "tm2 begin")
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now_secs, evs)}, {}, context.temp_allocator) == .None, "tm2 finish")
	v, _ := view(&o)
	// Daily cycle = Mar10 local day: 23 elapsed hours.
	testing.expect_value(t, v.active.effective_start.secs, mar9 + 29 * 3600)
	testing.expect_value(t, v.active.effective_end.secs, now_secs)
	dec_eq(t, v.budget.spent, "3", "tm2 spend")
	dec_eq(t, v.budget.overage, "1", "tm2 overage")
	testing.expect(t, v.budget.has_pct && v.budget.pct_num == 150 && v.budget.pct_den == 1, "tm2 pct 150/1")
	testing.expect(t, v.budget.has_visual && v.budget.visual_num == 1 && v.budget.visual_den == 1, "tm2 visual full")
	dec_eq(t, v.budget.remaining, "0", "tm2 remaining zero")

	// Zero spend: ratios canonical 0/1, remaining = cap.
	o2 := setup_owner(t)
	defer destroy(&o2)
	tk2, _ := begin(&o2, req)
	testing.expect(t, finish(&o2, tk2, []Input{fresh_input("m1", 1, 1, now_secs, nil)}, {}, context.temp_allocator) == .None, "tm2 zero finish")
	v2, _ := view(&o2)
	testing.expect(t, v2.budget.has_pct && v2.budget.pct_num == 0 && v2.budget.pct_den == 1, "zero pct 0/1")
	testing.expect(t, v2.budget.has_visual && v2.budget.visual_num == 0 && v2.budget.visual_den == 1, "zero visual 0/1")
	dec_eq(t, v2.budget.remaining, "2", "zero remaining cap")
	// Thirds: spend $1 against cap $3 -> pct 100/3 reduced, visual 1/3.
	cap3, _ := W.decimal_parse("3")
	req3 := req
	req3.budget = cap3
	evs3 := []S.Event{ev(.Claude, now_secs - 3600, "s", "r1", "", "m", 1_000_000, 0, 0, 0, 0, 0)}
	o3 := setup_owner(t)
	defer destroy(&o3)
	tk3, _ := begin(&o3, req3)
	testing.expect(t, finish(&o3, tk3, []Input{fresh_input("m1", 1, 1, now_secs, evs3)}, {}, context.temp_allocator) == .None, "thirds finish")
	v3, _ := view(&o3)
	testing.expect(t, v3.budget.pct_num == 100 && v3.budget.pct_den == 3, "pct 100/3")
	testing.expect(t, v3.budget.visual_num == 1 && v3.budget.visual_den == 3, "visual 1/3")
}

@(test)
test_tm2_fall_back_fold_graph :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	// Nov 3 2024 fall back: Nov2 04Z->Nov3 04Z (24h EDT), Nov3 04Z->Nov4 05Z
	// (25h), Nov4 05Z->Nov5 05Z (24h EST).
	days := make([]W.DayBoundary, 3, context.temp_allocator)
	nov2 := day_secs(2024, 11, 2)
	days[0] = W.DayBoundary{date = {2024, 11, 2}, start = {secs = nov2 + 4 * 3600}, end = {secs = nov2 + 28 * 3600}}
	days[1] = W.DayBoundary{date = {2024, 11, 3}, start = {secs = nov2 + 28 * 3600}, end = {secs = nov2 + 53 * 3600}}
	days[2] = W.DayBoundary{date = {2024, 11, 4}, start = {secs = nov2 + 53 * 3600}, end = {secs = nov2 + 77 * 3600}}
	offs := make([]W.OffsetSegment, 2, context.temp_allocator)
	offs[0] = W.OffsetSegment{start = days[0].start, end = {secs = nov2 + 30 * 3600}, offset_seconds = -4 * 3600}
	offs[1] = W.OffsetSegment{start = {secs = nov2 + 30 * 3600}, end = days[2].end, offset_seconds = -5 * 3600}
	now_secs := nov2 + 28 * 3600 + 10 * 3600 // Nov3 14:00Z
	req := base_request(days, offs, W.Instant{secs = now_secs}, {"m1"})
	req.zone_id = "US/Eastern"
	req.bindings[0].coverage.zone_id = "US/Eastern"
	req.rates = custom_book()
	req.cycle = W.Cycle{kind = .Daily}
	// Active daily interval spans 25h: scheduled start Nov3 04Z.
	// Two events at repeated wall 01:30: 05:30Z (EDT) and 06:30Z (EST).
	t1 := nov2 + 28 * 3600 + (1 * 3600 + 1800) + 1 * 3600 // 05:30Z? computed below
	_ = t1
	ev_a := nov2 + 29 * 3600 + 1800 // Nov3 05:30Z
	ev_b := nov2 + 30 * 3600 + 1800 // Nov3 06:30Z
	evs := []S.Event{
		ev(.Claude, ev_a, "s", "r1", "", "m", 100, 0, 0, 0, 0, 0),
		ev(.Claude, ev_b, "s", "r2", "", "m", 200, 0, 0, 0, 0, 0),
	}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "fold begin")
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now_secs, evs)}, {}, context.temp_allocator) == .None, "fold finish")
	v, _ := view(&o)
	testing.expect_value(t, v.active.requested_start.secs, nov2 + 28 * 3600)
	testing.expect_value(t, v.active.requested_end.secs, nov2 + 53 * 3600)
	// Repeated wall label merges into one hourly row with both events.
	testing.expect_value(t, len(v.hourly), 1)
	if len(v.hourly) == 1 {
		testing.expect_value(t, v.hourly[0].wall_secs, i64(3600))
		testing.expect_value(t, v.hourly[0].totals.input, u64(300))
	}
}

@(test)
test_tm2_weekly_monthly_cycles :: proc(t: ^testing.T) {
	// Weekly (Monday) and monthly (incl. leap Feb and December rollover)
	// over plain UTC day tables.
	run_cycle :: proc(t: ^testing.T, first: W.Date, ndays: int, now_secs: i64, kind: W.CycleKind) -> Summary {
		o := setup_owner(t)
		defer destroy(&o)
		days := utc_days(t, first, ndays)
		offs := utc_offsets(days)
		req := base_request(days, offs, W.Instant{secs = now_secs}, {"m1"})
		req.cycle = W.Cycle{kind = kind}
		tk, berr := begin(&o, req)
		testing.expect(t, berr == .None, "cycle begin")
		testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now_secs, nil)}, {}, context.temp_allocator) == .None, "cycle finish")
		v, _ := view(&o)
		return v.active
	}
	// Wed 2024-03-13 12:00Z -> Monday 2024-03-11 start.
	act_w := run_cycle(t, W.Date{year = 2024, month = 3, day = 9}, 10, day_secs(2024, 3, 13) + 12 * 3600, .Weekly)
	testing.expect_value(t, act_w.requested_start.secs, day_secs(2024, 3, 11))
	testing.expect_value(t, act_w.requested_end.secs, day_secs(2024, 3, 18))
	// Leap February 2024 monthly.
	act_f := run_cycle(t, W.Date{year = 2024, month = 1, day = 29}, 35, day_secs(2024, 2, 15) + 12 * 3600, .Monthly)
	testing.expect_value(t, act_f.requested_start.secs, day_secs(2024, 2, 1))
	testing.expect_value(t, act_f.requested_end.secs, day_secs(2024, 3, 1))
	// December rollover monthly.
	act_d := run_cycle(t, W.Date{year = 2024, month = 11, day = 29}, 35, day_secs(2024, 12, 15) + 12 * 3600, .Monthly)
	testing.expect_value(t, act_d.requested_start.secs, day_secs(2024, 12, 1))
	testing.expect_value(t, act_d.requested_end.secs, day_secs(2025, 1, 1))
	// Hourly cycle: now 12:34:56 -> [12:00, 13:00) clipped to now.
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now_h := jan1 + 12 * 3600 + 34 * 60 + 56
	req := base_request(days, offs, W.Instant{secs = now_h, nanos = 7}, {"m1"})
	req.cycle = W.Cycle{kind = .Hourly}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "hourly begin")
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now_h, nil)}, {}, context.temp_allocator) == .None, "hourly finish")
	v, _ := view(&o)
	testing.expect_value(t, v.active.requested_start.secs, jan1 + 12 * 3600)
	testing.expect_value(t, v.active.requested_end.secs, jan1 + 13 * 3600)
	testing.expect_value(t, v.active.effective_end.secs, now_h)
}

// ----- TM3 pinned active history -----

@(test)
test_tm3_pinned_240h_and_correction :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 22)
	offs := utc_offsets(days)
	now := day_secs(2024, 1, 20) + 12 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	req.cycle = W.Cycle{kind = .CustomHours, hours = 240}
	req.sel_start = W.Instant{secs = now - 240 * 3600}
	req.sel_end = W.Instant{secs = now}
	// Directory selector restricts to /work on m1.
	req.selectors = []W.MachineSelector{{machine = "m1", directories = []string{"/work"}}}
	ev_old := ev(.Claude, day_secs(2024, 1, 5) + 3600, "old", "r0", "", "m", 999, 0, 0, 0, 0, 0, "/work", true)
	ev_pin := ev(.Claude, day_secs(2024, 1, 11) + 3600, "pin", "r1", "", "m", 100, 0, 0, 0, 0, 0, "/work", true)
	ev_offdir := ev(.Claude, day_secs(2024, 1, 12) + 3600, "off", "r2", "", "m", 555, 0, 0, 0, 0, 0, "/other", true)
	evs := []S.Event{ev_old, ev_pin, ev_offdir}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "tm3 begin")
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "tm3 finish")
	v, _ := view(&o)
	// Active pinned start is now-240h (Jan 10 12:00); only the /work pin event counts.
	testing.expect_value(t, v.active.requested_start.secs, now - 240 * 3600)
	testing.expect_value(t, v.active.totals.input, u64(100))
	testing.expect_value(t, v.selected.totals.input, u64(100))
	testing.expect(t, v.active.quality == .Exact, "tm3 exact with pin")

	// Backdated correction: same identity with smaller counters wins once
	// (done before advancing now, since Fresh observed_through cannot regress).
	ev_pin_small := ev(.Claude, day_secs(2024, 1, 11) + 3600, "pin", "r1", "", "m", 40, 0, 0, 0, 0, 0, "/work", true)
	evs3 := []S.Event{ev_old, ev_pin_small, ev_offdir}
	tk3, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk3, []Input{fresh_input("m1", 1, 2, now, evs3)}, {}, context.temp_allocator) == .None, "tm3 correction")
	v3, _ := view(&o)
	testing.expect_value(t, v3.active.totals.input, u64(40))

	// Pin advances with now: Jan11 01:00 event falls out of the 240h window.
	now2 := day_secs(2024, 1, 21) + 12 * 3600
	req2 := req
	req2.now = W.Instant{secs = now2}
	req2.sel_start = W.Instant{secs = now2 - 240 * 3600}
	req2.sel_end = W.Instant{secs = now2}
	tk2, _ := begin(&o, req2)
	testing.expect(t, finish(&o, tk2, []Input{fresh_input("m1", 1, 3, now2, evs)}, {}, context.temp_allocator) == .None, "tm3 pin advance")
	v2, _ := view(&o)
	testing.expect_value(t, v2.active.totals.input, u64(0))

	// Missing pinned start: coverage since after active start -> Partial.
	o2 := setup_owner(t)
	defer destroy(&o2)
	req4 := req
	req4.bindings = []Binding{binding("m1", 1, true, now - 100 * 3600)}
	tk4, _ := begin(&o2, req4)
	testing.expect(t, finish(&o2, tk4, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "tm3 partial finish")
	v4, _ := view(&o2)
	testing.expect(t, v4.active.quality == .Partial, "tm3 missing start partial")
}

// ----- Q1 partial / stale / NoData -----

@(private)
serial_of :: proc(o: ^Owner) -> u64 {
	v, _ := view(o)
	return v.serial
}

@(private)
stale_input :: proc(machine: string, epoch: u64, gen: u64, obs: i64, events: []S.Event) -> Input {
	return Input{
		machine = machine, epoch = epoch, status = .Stale,
		observed_through = S.Instant{secs = obs}, has_observed = true,
		view = S.View{generation = gen, events = events},
	}
}

@(test)
test_q1_current_historical_recovery :: proc(t: ^testing.T) {
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	mk :: proc(machine: string, tokens: u64) -> []S.Event {
		out := make([]S.Event, 1, context.temp_allocator)
		out[0] = ev(.Claude, jan1 + 3600, machine, "r", "", "m", tokens, 0, 0, 0, 0, 0)
		return out
	}
	e1, e2, e3 := mk("m1", 2_000_000), mk("m2", 3_000_000), mk("m3", 5_000_000)
	machines := []string{"m1", "m2", "m3"}

	// Current: stale peer excluded -> partial $5.
	o := setup_owner(t)
	defer destroy(&o)
	req := base_request(days, offs, W.Instant{secs = now}, machines)
	req.rates = custom_book()
	tk, _ := begin(&o, req)
	inp := []Input{
		fresh_input("m1", 1, 1, now, e1),
		fresh_input("m2", 1, 1, now, e2),
		stale_input("m3", 1, 1, now, e3),
	}
	testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "q1 current finish")
	v, _ := view(&o)
	testing.expect(t, v.selected.quality == .Partial, "current partial")
	dec_eq(t, v.selected.totals.cost, "5", "current cost 5")
	// Recovery: all fresh -> exact $10.
	tk2, _ := begin(&o, req)
	inp2 := []Input{
		fresh_input("m1", 1, 2, now, e1),
		fresh_input("m2", 1, 2, now, e2),
		fresh_input("m3", 1, 2, now, e3),
	}
	testing.expect(t, finish(&o, tk2, inp2, {}, context.temp_allocator) == .None, "q1 recovery finish")
	v2, _ := view(&o)
	testing.expect(t, v2.selected.quality == .Exact, "recovery exact")
	dec_eq(t, v2.selected.totals.cost, "10", "recovery cost 10")

	// Historical: stale peer included but flagged partial $10.
	o2 := setup_owner(t)
	defer destroy(&o2)
	req_h := base_request(days, offs, W.Instant{secs = now}, machines)
	req_h.rates = custom_book()
	req_h.disposition = .Historical
	tkh, _ := begin(&o2, req_h)
	testing.expect(t, finish(&o2, tkh, inp, {}, context.temp_allocator) == .None, "q1 historical finish")
	vh, _ := view(&o2)
	testing.expect(t, vh.selected.quality == .Partial, "historical partial")
	dec_eq(t, vh.selected.totals.cost, "10", "historical cost 10")

	// Total failure: all Missing -> NoData, prior view preserved.
	o3 := setup_owner(t)
	defer destroy(&o3)
	tk3, _ := begin(&o3, req)
	good := []Input{fresh_input("m1", 1, 1, now, e1), fresh_input("m2", 1, 1, now, e2), fresh_input("m3", 1, 1, now, e3)}
	testing.expect(t, finish(&o3, tk3, good, {}, context.temp_allocator) == .None, "q1 seed finish")
	seed_serial := serial_of(&o3)
	tk4, _ := begin(&o3, req)
	missing := []Input{
		{machine = "m1", epoch = 1, status = .Missing},
		{machine = "m2", epoch = 1, status = .Missing},
		{machine = "m3", epoch = 1, status = .Missing},
	}
	testing.expect(t, finish(&o3, tk4, missing, {}, context.temp_allocator) == .NoData, "total failure NoData")
	testing.expect_value(t, serial_of(&o3), seed_serial)
}

@(test)
test_q1_defects_and_empty :: proc(t: ^testing.T) {
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600

	// Clean zero: exact empty usage.
	o := setup_owner(t)
	defer destroy(&o)
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, nil)}, {}, context.temp_allocator) == .None, "clean zero finish")
	v, _ := view(&o)
	testing.expect(t, v.selected.has_totals && v.selected.quality == .Exact, "clean zero exact")
	testing.expect_value(t, v.selected.totals.cost.mag, u128(0))

	// Malformed report taints to Partial.
	o2 := setup_owner(t)
	defer destroy(&o2)
	tk2, _ := begin(&o2, req)
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r", "", "m", 10, 0, 0, 0, 0, 0)}
	inp := fresh_input("m1", 1, 1, now, evs)
	inp.view.reports = []S.FileReport{{path = "f", source = .Claude, counts = S.Counts{malformed = 1, candidate = 1}}}
	testing.expect(t, finish(&o2, tk2, []Input{inp}, {}, context.temp_allocator) == .None, "malformed finish")
	v2, _ := view(&o2)
	testing.expect(t, v2.selected.quality == .Partial, "malformed partial")
	testing.expect(t, (v2.machines[0].reasons & Reason_Malformed) != 0, "malformed reason")

	// Unknown pricing: token totals exact coverage, cost partial, count 1.
	o3 := setup_owner(t)
	defer destroy(&o3)
	tk3, _ := begin(&o3, req)
	evs3 := []S.Event{ev(.Claude, jan1 + 3600, "s", "r", "", "no-such-model", 10, 0, 0, 0, 0, 0)}
	testing.expect(t, finish(&o3, tk3, []Input{fresh_input("m1", 1, 1, now, evs3)}, {}, context.temp_allocator) == .None, "unpriced finish")
	v3, _ := view(&o3)
	testing.expect_value(t, v3.selected.totals.unpriced, u64(1))
	testing.expect(t, v3.selected.token_quality == .Exact, "unpriced token exact")
	testing.expect(t, v3.selected.cost_quality == .Partial, "unpriced cost partial")

	// Blank session: no verifiable IDs -> session quality unavailable.
	o4 := setup_owner(t)
	defer destroy(&o4)
	tk4, _ := begin(&o4, req)
	evs4 := []S.Event{ev(.Claude, jan1 + 3600, "  ", "r", "", "m", 10, 0, 0, 0, 0, 0)}
	testing.expect(t, finish(&o4, tk4, []Input{fresh_input("m1", 1, 1, now, evs4)}, {}, context.temp_allocator) == .None, "blank finish")
	v4, _ := view(&o4)
	testing.expect(t, v4.selected.session_quality == .Unavailable, "blank session unavailable")
	testing.expect_value(t, v4.selected.blank_sessions, u64(1))

	// Deliberately empty bindings succeed with exact empty usage (note 7).
	o5 := setup_owner(t)
	defer destroy(&o5)
	req5 := base_request(days, offs, W.Instant{secs = now}, {})
	tk5, _ := begin(&o5, req5)
	testing.expect(t, finish(&o5, tk5, nil, {}, context.temp_allocator) == .None, "empty bindings finish")
	v5, _ := view(&o5)
	testing.expect(t, v5.selected.has_totals && v5.selected.quality == .Exact, "empty bindings exact")
	testing.expect_value(t, v5.selected.totals.events, u64(0))

	// Selector matching zero enabled bindings also succeeds exact-empty.
	o6 := setup_owner(t)
	defer destroy(&o6)
	req6 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req6.selectors = []W.MachineSelector{{machine = "ghost", directories = []string{"/x"}}}
	tk6, _ := begin(&o6, req6)
	miss6 := []Input{{machine = "m1", epoch = 1, status = .Missing}}
	testing.expect(t, finish(&o6, tk6, miss6, {}, context.temp_allocator) == .None, "zero-required finish")
	v6, _ := view(&o6)
	testing.expect(t, v6.selected.quality == .Exact, "zero-required exact")

	// Unavailable active summary: budget derived fields all absent (note 6).
	// Coverage ends Jan2 00:00; selected = Jan1 (covered), cycle Daily
	// active = Jan2 (no overlap) while finish succeeds on selected.
	o7 := setup_owner(t)
	defer destroy(&o7)
	req7 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req7.rates = custom_book()
	b2, _ := W.decimal_parse("5")
	req7.has_budget = true
	req7.budget = b2
	req7.sel_start = W.Instant{secs = jan1}
	req7.sel_end = W.Instant{secs = jan1 + 24 * 3600}
	evs7 := []S.Event{ev(.Claude, jan1 + 3600, "s", "r", "", "m", 10, 0, 0, 0, 0, 0)}
	tk7, _ := begin(&o7, req7)
	testing.expect(t, finish(&o7, tk7, []Input{fresh_input("m1", 1, 1, jan1 + 24 * 3600, evs7)}, {}, context.temp_allocator) == .None, "unavailable-active finish")
	v7, _ := view(&o7)
	testing.expect(t, v7.selected.has_totals, "selected available")
	testing.expect(t, v7.active.quality == .Unavailable && !v7.active.has_totals, "active unavailable")
	testing.expect(t, !v7.budget.has_spent && !v7.budget.has_remaining && !v7.budget.has_pct && !v7.budget.has_visual, "budget absent when unavailable")
}

// ----- RF1 failures -----

@(private)
Fail_Alloc :: struct {
	backing: mem.Allocator,
	limit:   int,
	calls:   int,
}

@(private)
fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := cast(^Fail_Alloc)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls > f.limit {
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_rf1_scratch_failure_preserves :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r", "", "m", 10, 0, 0, 0, 0, 0)}
	inp := []Input{fresh_input("m1", 1, 1, now, evs)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "seed finish")
	seed := serial_of(&o)
	fa := Fail_Alloc{backing = context.allocator, limit = 0}
	bad_scratch := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
	tk2, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk2, inp, {}, bad_scratch) == .AllocationFailure, "scratch alloc failure")
	testing.expect_value(t, serial_of(&o), seed)
	// Overflow event aborts publication and preserves the old view.
	req_big := req
	req_big.rates = RateBook{revision = 2, entries = []RateEntry{{model = "m", input = max(u64), output = 0}}}
	tk3, _ := begin(&o, req_big)
	big := []S.Event{ev(.Claude, jan1 + 3600, "s", "r", "", "m", max(u64), 0, 0, 0, 0, 0)}
	err := finish(&o, tk3, []Input{fresh_input("m1", 1, 2, now, big)}, {}, context.temp_allocator)
	testing.expect(t, err == .CostOverflow, "overflow aborts")
	testing.expect_value(t, serial_of(&o), seed)
	// Oversized text field rejected in finish validation.
	tk4, _ := begin(&o, req)
	long_model := ev(.Claude, jan1 + 3600, "s", "r", "", "m", 1, 0, 0, 0, 0, 0)
	big_text := make([]u8, 5000, context.temp_allocator)
	for i in 0 ..< len(big_text) { big_text[i] = 'x' }
	long_model.model = string(big_text)
	err4 := finish(&o, tk4, []Input{fresh_input("m1", 1, 3, now, []S.Event{long_model})}, {}, context.temp_allocator)
	testing.expect(t, err4 == .InvalidInput, "oversized text rejected")
	testing.expect_value(t, serial_of(&o), seed)
}

@(test)
test_pr1_dashed_suffix_and_reserved_prefix :: proc(t: ^testing.T) {
	// Dashed-date suffixes (-YYYY-MM-DD) resolve to the exact fallback
	// entry, not the family estimate: opus-4 is $15/M in the table while
	// the opus family fallback is $5/M.
	pd, _ := price_event(.Claude, "claude-opus-4-2025-01-01", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, !pd.estimated && !pd.unpriced, "dashed opus exact")
	dec_eq(t, pd.cost, "15", "dashed opus table rate")

	// The shipped alias vector must be exact, not family-estimated.
	pa, _ := price_event(.Claude, "anthropic/claude-sonnet-4-2025-08-07", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, !pa.estimated && !pa.unpriced, "dashed sonnet alias exact")
	dec_eq(t, pa.cost, "3", "dashed sonnet alias rate")

	// gpt-5.2-codex table rate is $1.25/M; family fallback would be $2.5/M.
	pg, _ := price_event(.Codex, "gpt-5.2-codex-2026-02-01", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, !pg.estimated && !pg.unpriced, "dashed gpt exact")
	dec_eq(t, pg.cost, "1.25", "dashed gpt table rate")

	// Antigravity schedule resolves dashed-date variants too.
	pn, _ := price_event(.Antigravity, "gemini-4-neon-2026-01-01", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, pn.cost, "3", "agy dashed neon")
	pc, _ := price_event(.Antigravity, "google/gemini-4-carbon-2026-01-01", 1_796_083_200, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, pc.cost, "4", "agy dashed carbon at cutoff")

	// Reserved names behind a provider prefix stay unpriced even with an
	// override entry present.
	res_book := RateBook{revision = 1, entries = []RateEntry{
		{model = "unknown", input = 1_000_000, output = 1_000_000},
	}}
	pr1, _ := price_event(.Claude, "x/unknown", 0, 100, 0, 0, 0, 0, 0, res_book, context.temp_allocator)
	testing.expect(t, pr1.unpriced, "prefixed reserved unknown")
	pr2, _ := price_event(.Claude, "a/<synthetic>", 0, 100, 0, 0, 0, 0, 0, res_book, context.temp_allocator)
	testing.expect(t, pr2.unpriced, "prefixed reserved angle")
}

// ----- Test-stage independent edges (folded from scratch probes) -----

@(test)
test_pricing_oracle_edges :: proc(t: ^testing.T) {
	// A: mixed lanes, custom book ($1/M in, $2/M out).
	pa, ea := price_event(.Claude, "m", 0, 123456, 654321, 0, 0, 0, 0, custom_book(), context.temp_allocator)
	testing.expect(t, ea == .None && !pa.unpriced, "edge A priced")
	dec_eq(t, pa.cost, "1.432098", "edge A cost")

	// B: upper tier split at exactly 200000 input tokens.
	up_book := RateBook{revision = 1, entries = []RateEntry{
		{model = "u", input = 1_000_000, has_upper_input = true, upper_input = 2_000_000},
	}}
	pb1, _ := price_event(.Codex, "u", 0, 250000, 0, 0, 0, 0, 0, up_book, context.temp_allocator)
	dec_eq(t, pb1.cost, "0.3", "edge B 250k tiered")
	pb2, _ := price_event(.Codex, "u", 0, 200000, 0, 0, 0, 0, 0, up_book, context.temp_allocator)
	dec_eq(t, pb2.cost, "0.2", "edge B 200k boundary")
	pb3, _ := price_event(.Codex, "u", 0, 200001, 0, 0, 0, 0, 0, up_book, context.temp_allocator)
	dec_eq(t, pb3.cost, "0.200002", "edge B 200001 tiered")

	// C: creation defaults: five lane = creation-oneh at 1.25x input,
	// 1h lane at 2x input. 40000*1.25 + 60000*2 (per-M dollars) = $0.17.
	d_book := RateBook{revision = 1, entries = []RateEntry{{model = "d", input = 1_000_000}}}
	pc, _ := price_event(.Codex, "d", 0, 0, 0, 100000, 0, 40000, 60000, d_book, context.temp_allocator)
	dec_eq(t, pc.cost, "0.17", "edge C creation defaults")
	// C2: remainder (creation five+oneh < creation) bills at five rate:
	// five_lane=90 -> 90*1.25e6 pico; oneh=10 -> 10*2e6 pico; total $0.0001325.
	pc2, _ := price_event(.Codex, "d", 0, 0, 0, 100, 0, 10, 10, d_book, context.temp_allocator)
	dec_eq(t, pc2.cost, "0.0001325", "edge C2 remainder at five rate")

	// D: invalid-split boundary: five+oneh == creation valid; +1 invalid.
	pd1, _ := price_event(.Claude, "m", 0, 0, 0, 100, 0, 60, 40, custom_book(), context.temp_allocator)
	testing.expect(t, !pd1.unpriced && !pd1.invalid_split, "edge D split==creation valid")
	pd2, _ := price_event(.Claude, "m", 0, 0, 0, 100, 0, 61, 40, custom_book(), context.temp_allocator)
	testing.expect(t, pd2.unpriced && pd2.invalid_split, "edge D split>creation invalid")

	// E: nearest-even beyond the shipped vectors.
	cases := [][2]u128{{950, 10}, {1050, 10}, {1150, 12}, {949, 9}, {951, 10}, {350, 4}, {450, 4}}
	for c in cases {
		q, ok := round_half_even_100(c[0])
		testing.expect(t, ok && q == c[1], "edge E round half even")
	}

	// F: family fallbacks not in shipped tests.
	pf1, _ := price_event(.Codex, "gpt-5x", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, pf1.estimated && !pf1.unpriced, "edge F gpt family estimated")
	dec_eq(t, pf1.cost, "2.5", "edge F gpt family rate")
	pf2, _ := price_event(.Claude, "claude-haiku-9", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, pf2.estimated, "edge F haiku family estimated")
	dec_eq(t, pf2.cost, "1", "edge F haiku family rate")

	// G: Antigravity unknown model unpriced; combined suffixes resolve.
	pg1, _ := price_event(.Antigravity, "gemini-9-ultra", 0, 1000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, pg1.unpriced, "edge G agy unknown unpriced")
	pg2, _ := price_event(.Antigravity, "gemini-4-neon-20260101:0", 0, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, pg2.cost, "3", "edge G agy date+:0 suffix")
	pg3, _ := price_event(.Antigravity, "google/gemini-4-carbon-2026-01-01", 1_796_083_200, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, pg3.cost, "4", "edge G agy prefix+dashed-date at cutoff")
}

@(test)
test_pricing_edge_cases :: proc(t: ^testing.T) {
	empty := RateBook{revision = 1}
	// H: reserved names behind a provider prefix must stay unpriced even
	// with an override entry (PR1 invariant, prefixed form).
	res_book := RateBook{revision = 1, entries = []RateEntry{
		{model = "unknown", input = 1_000_000, output = 1_000_000},
	}}
	ph1, _ := price_event(.Claude, "x/unknown", 0, 100, 0, 0, 0, 0, 0, res_book, context.temp_allocator)
	testing.expect(t, ph1.unpriced, "edge H prefixed reserved unknown")
	ph2, _ := price_event(.Claude, "a/<synthetic>", 0, 100, 0, 0, 0, 0, 0, res_book, context.temp_allocator)
	testing.expect(t, ph2.unpriced, "edge H prefixed reserved angle")

	// I/J: empty and non-ASCII model names price as unpriced, no crash.
	pi, _ := price_event(.Claude, "", 0, 100, 0, 0, 0, 0, 0, empty, context.temp_allocator)
	testing.expect(t, pi.unpriced, "edge I empty model unpriced")
	pj, _ := price_event(.Claude, "modèle-x", 0, 100, 0, 0, 0, 0, 0, empty, context.temp_allocator)
	testing.expect(t, pj.unpriced, "edge J utf8 model unpriced")

	// K: 96-bit pico boundary. Rate $1e12/M (1e18 pico/token... use
	// 10^12 pico/token): tokens=7e16 -> pico 7e28 < 2^96 priced;
	// tokens=8e16 -> pico 8e28 >= 2^96 CostOverflow.
	k_book := RateBook{revision = 1, entries = []RateEntry{{model = "k", input = 1_000_000_000_000}}}
	pk1, ek1 := price_event(.Claude, "k", 0, 70_000_000_000_000_000, 0, 0, 0, 0, 0, k_book, context.temp_allocator)
	testing.expect(t, ek1 == .None && !pk1.unpriced, "edge K below 2^96 priced")
	_, ek2 := price_event(.Claude, "k", 0, 80_000_000_000_000_000, 0, 0, 0, 0, 0, k_book, context.temp_allocator)
	testing.expect(t, ek2 == .CostOverflow, "edge K at/above 2^96 overflow")

	// L: ratio reduction including degenerate denominator.
	n0, d0 := ratio_reduce(0, 0)
	testing.expect(t, n0 == 0 && d0 == 1, "edge L 0/0 -> 0/1")
	n1, d1 := ratio_reduce(u128(1) << 100, u128(1) << 99)
	testing.expect(t, n1 == 2 && d1 == 1, "edge L 2^100/2^99 -> 2/1")
	n2, d2 := ratio_reduce(999983, 999979)
	testing.expect(t, n2 == 999983 && d2 == 999979, "edge L coprime unchanged")
}

@(test)
test_begin_validation_edges :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "claude-sonnet-4", 100, 0, 0, 0, 0, 0)}
	inp := []Input{fresh_input("m1", 1, 1, now, evs)}

	// Duplicate binding machines rejected at begin.
	req_dup := base_request(days, offs, W.Instant{secs = now}, {"m1", "m1"})
	_, e_dup := begin(&o, req_dup)
	testing.expect(t, e_dup == .InvalidInput, "edge dup binding")

	// Epoch zero rejected.
	req_ep := req
	req_ep.bindings = []Binding{{machine = "m1", epoch = 0, sources_mask = SRC_ALL,
		coverage = S.Coverage{zone_id = "UTC"}}}
	_, e_ep := begin(&o, req_ep)
	testing.expect(t, e_ep == .InvalidInput, "edge epoch zero")

	// Zone mismatch between binding coverage and request rejected.
	req_zone := req
	req_zone.bindings = []Binding{{machine = "m1", epoch = 1, sources_mask = SRC_ALL,
		coverage = S.Coverage{zone_id = "Europe/Berlin"}}}
	_, e_zone := begin(&o, req_zone)
	testing.expect(t, e_zone == .InvalidInput, "edge zone mismatch")

	// Overlapping offset segments rejected.
	bad_offs := make([]W.OffsetSegment, 2, context.temp_allocator)
	bad_offs[0] = W.OffsetSegment{start = days[0].start, end = days[2].end, offset_seconds = 0}
	bad_offs[1] = W.OffsetSegment{start = days[1].start, end = days[2].end, offset_seconds = 3600}
	req_cal := req
	req_cal.offsets = bad_offs
	_, e_cal := begin(&o, req_cal)
	testing.expect(t, e_cal == .InvalidCalendar, "edge overlapping offsets")

	// Uppercase / reserved / duplicate rate entry models rejected.
	req_upper := req
	req_upper.rates = RateBook{revision = 1, entries = []RateEntry{{model = "M", input = 1}}}
	_, e_up := begin(&o, req_upper)
	testing.expect(t, e_up == .InvalidRate, "edge uppercase rate model")
	req_res := req
	req_res.rates = RateBook{revision = 1, entries = []RateEntry{{model = "unknown", input = 1}}}
	_, e_res := begin(&o, req_res)
	testing.expect(t, e_res == .InvalidRate, "edge reserved rate model")
	req_drate := req
	req_drate.rates = RateBook{revision = 1, entries = []RateEntry{
		{model = "m", input = 1}, {model = "m", input = 2}}}
	_, e_drate := begin(&o, req_drate)
	testing.expect(t, e_drate == .InvalidRate, "edge duplicate rate model")

	// Zero and negative budgets rejected.
	req_b0 := req
	zero_dec, _ := W.decimal_parse("0")
	req_b0.has_budget = true
	req_b0.budget = zero_dec
	_, e_b0 := begin(&o, req_b0)
	testing.expect(t, e_b0 == .InvalidInput, "edge zero budget")
	req_bn := req
	neg_dec, _ := W.decimal_parse("-1")
	req_bn.has_budget = true
	req_bn.budget = neg_dec
	_, e_bn := begin(&o, req_bn)
	testing.expect(t, e_bn == .InvalidInput, "edge negative budget")

	// None of the failed begins disturbed the owner: a good publish works.
	tk, e_tk := begin(&o, req)
	testing.expect(t, e_tk == .None, "edge begin after failures")
	testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "edge publish after failures")

	// Wrong-machine input rejected, published view preserved.
	tk2, _ := begin(&o, req)
	ghost := []Input{fresh_input("ghost", 1, 1, now, evs)}
	e_ghost := finish(&o, tk2, ghost, {}, context.temp_allocator)
	testing.expect(t, e_ghost == .InvalidInput, "edge wrong-machine finish")
	v, _ := view(&o)
	testing.expect_value(t, v.serial, tk.serial)
}

@(test)
test_serial_exhaustion :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	o.next_serial = max(u64)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "claude-sonnet-4", 100, 0, 0, 0, 0, 0)}
	tk, err := begin(&o, req)
	testing.expect(t, err == .None && tk.serial == max(u64), "edge max serial issued")
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "edge max serial publishes")
	_, err2 := begin(&o, req)
	testing.expect(t, err2 == .Overflow, "edge exhaustion overflows, no wrap")
}

@(test)
test_conservation_lcg_and_nodata :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 5)
	offs := utc_offsets(days)
	now := jan1 + 72 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1", "m2"})
	req.rates = custom_book()

	// Deterministic pseudo-random events (LCG), all inside selection+coverage.
	state: u64 = 0x12345678
	next :: proc(s: ^u64) -> u64 {
		s^ = s^ * 6364136223846793005 + 1442695040888963407
		return s^ >> 33
	}
	mk_events :: proc(t: ^testing.T, s: ^u64, machine: string, n: int) -> []S.Event {
		evs := make([]S.Event, n, context.temp_allocator)
		srcs := [3]S.Source{.Claude, .Codex, .Antigravity}
		for i in 0 ..< n {
			secs := jan1 + i64(next(s) % (60 * 3600)) + i64(i % 3) * 3600
			evs[i] = ev(
				srcs[int(next(s) % 3)], secs,
				string([]u8{u8('a' + next(s) % 4)}),
				// unique request ids per machine prefix to avoid dup identity
				machine, "", "m",
				next(s) % 1000, next(s) % 500, 0, next(s) % 100, 0, 0)
			// request id must be unique per event; encode index+machine.
			evs[i].request_id = machine
			evs[i].message_id = fmt_int(i)
		}
		return evs
	}
	e1 := mk_events(t, &state, "m1", 25)
	e2 := mk_events(t, &state, "m2", 25)
	// Independent expected sums straight from the generated slices.
	want_in, want_out, want_read: u64
	for e in e1 { want_in += e.input_tokens; want_out += e.output_tokens; want_read += e.cache_read_tokens }
	for e in e2 { want_in += e.input_tokens; want_out += e.output_tokens; want_read += e.cache_read_tokens }

	inp := []Input{fresh_input("m1", 1, 1, now, e1), fresh_input("m2", 1, 1, now, e2)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "edge conservation finish")
	v, _ := view(&o)
	testing.expect_value(t, v.selected.totals.events, u64(50))
	testing.expect_value(t, v.selected.totals.input, want_in)
	testing.expect_value(t, v.selected.totals.output, want_out)
	testing.expect_value(t, v.selected.totals.read, want_read)
	sum_in_m: u64
	for r in v.selected.machines { sum_in_m += r.totals.input }
	testing.expect_value(t, sum_in_m, want_in)
	sum_in_p: u64
	for r in v.selected.providers { sum_in_p += r.totals.input }
	testing.expect_value(t, sum_in_p, want_in)
	sum_in_d: u64
	for r in v.daily { sum_in_d += r.totals.input }
	testing.expect_value(t, sum_in_d, want_in)

	// NoData: every required machine Missing on a fresh owner.
	o2 := setup_owner(t)
	defer destroy(&o2)
	req2 := base_request(days, offs, W.Instant{secs = now}, {"m1", "m2"})
	tk2, _ := begin(&o2, req2)
	miss := []Input{
		{machine = "m1", epoch = 1, status = .Missing},
		{machine = "m2", epoch = 1, status = .Missing},
	}
	e_nd := finish(&o2, tk2, miss, {}, context.temp_allocator)
	testing.expect(t, e_nd == .NoData, "edge all-missing NoData")
	_, e_view := view(&o2)
	testing.expect(t, e_view == .NoSnapshot, "edge NoData leaves no snapshot on fresh owner")
}

@(private)
fmt_int :: proc(i: int) -> string {
	// tiny decimal formatter for unique ids (test scratch only)
	buf: [12]u8
	n := i
	pos := len(buf)
	if n == 0 {
		return "0"
	}
	for n > 0 {
		pos -= 1
		buf[pos] = u8('0' + n % 10)
		n /= 10
	}
	out := make([]u8, len(buf) - pos, context.temp_allocator)
	copy(out, buf[pos:])
	return string(out)
}

@(test)
test_pr_upper_tiers :: proc(t: ^testing.T) {
	// Output upper tier: $2/M first 200k, $4/M above. 250k -> $0.6.
	ob := RateBook{revision = 1, entries = []RateEntry{
		{model = "o", input = 0, output = 2_000_000, has_upper_output = true, upper_output = 4_000_000},
	}}
	po, _ := price_event(.Codex, "o", 0, 0, 250000, 0, 0, 0, 0, ob, context.temp_allocator)
	dec_eq(t, po.cost, "0.6", "edge output upper tier")
	// Read upper tier: $0.5/M first 200k, $1/M above. 300k -> $0.2.
	rb := RateBook{revision = 1, entries = []RateEntry{
		{model = "r", input = 0, output = 0, has_read = true, read = 500_000, has_upper_read = true, upper_read = 1_000_000},
	}}
	pr, _ := price_event(.Codex, "r", 0, 0, 0, 0, 300000, 0, 0, rb, context.temp_allocator)
	dec_eq(t, pr.cost, "0.2", "edge read upper tier")
	// Creation upper tier applies to the five lane: $1.25/M first 200k,
	// $2.5/M above. 300k five -> $0.25+$0.25=$0.5.
	cb := RateBook{revision = 1, entries = []RateEntry{
		{model = "c", input = 1_000_000, output = 0, has_5m = true, five = 1_250_000, has_1h = true, oneh = 2_000_000, has_upper_creation = true, upper_creation = 2_500_000},
	}}
	pc, _ := price_event(.Codex, "c", 0, 0, 0, 300000, 0, 300000, 0, cb, context.temp_allocator)
	dec_eq(t, pc.cost, "0.5", "edge creation upper tier five lane")
	// Both creation lanes tier independently at 200k each:
	// five 250k: 200k*1.25+50k*2.5=$0.375; 1h 250k: 200k*2+50k*2.5=$0.525.
	pc2, _ := price_event(.Codex, "c", 0, 0, 0, 500000, 0, 250000, 250000, cb, context.temp_allocator)
	dec_eq(t, pc2.cost, "0.9", "edge creation upper tier both lanes")
}

@(test)
test_pr_suffix_combos :: proc(t: ^testing.T) {
	empty := RateBook{revision = 1}
	// Repeated :0 strips fully.
	p1, _ := price_event(.Codex, "gpt-5:0:0", 0, 1_000_000, 0, 0, 0, 0, 0, empty, context.temp_allocator)
	dec_eq(t, p1.cost, "1.25", "edge repeated :0")
	testing.expect(t, !p1.estimated, "edge repeated :0 exact")
	// -YYYYMMDD then :0 (strip :0 first, then date).
	p2, _ := price_event(.Claude, "claude-opus-4-20250101:0", 0, 1_000_000, 0, 0, 0, 0, 0, empty, context.temp_allocator)
	dec_eq(t, p2.cost, "15", "edge compact date plus :0")
	// Prefix + dashed date on gpt (exact $1.25, not family $2.5).
	p3, _ := price_event(.Codex, "openai/gpt-5.2-codex-2026-02-01", 0, 1_000_000, 0, 0, 0, 0, 0, empty, context.temp_allocator)
	dec_eq(t, p3.cost, "1.25", "edge prefix dashed gpt")
	testing.expect(t, !p3.estimated, "edge prefix dashed exact")
	// Non-date trailing 8 digits after dash is NOT a date suffix for a
	// model whose bare name would be a different table entry: use an
	// unknown family name; it must fall back to family estimate, priced.
	p4, _ := price_event(.Claude, "claude-opus-9-20250101", 0, 1_000_000, 0, 0, 0, 0, 0, empty, context.temp_allocator)
	testing.expect(t, p4.estimated, "edge opus-9 compact date family")
	dec_eq(t, p4.cost, "5", "edge opus-9 family rate")
	// Uppercase model lowercases before lookup.
	p5, _ := price_event(.Claude, "CLAUDE-Sonnet-4", 0, 1_000_000, 0, 0, 0, 0, 0, empty, context.temp_allocator)
	dec_eq(t, p5.cost, "3", "edge mixed case model")
}

@(test)
test_round_ratio_oracles :: proc(t: ^testing.T) {
	cases := [][2]u128{{0, 0}, {49, 0}, {50, 0}, {51, 1}, {99, 1}, {100, 1},
		{149, 1}, {150, 2}, {151, 2}, {250, 2}, {449, 4}, {450, 4}, {451, 5},
		{550, 6}, {999, 10}, {12345, 123}, {12350, 124}, {12351, 124}}
	for c in cases {
		q, ok := round_half_even_100(c[0])
		testing.expect(t, ok && q == c[1], "edge round oracle")
	}
	// 96-bit limit: q == 2^96 rejected, 2^96-1 accepted.
	_, ok_hi := round_half_even_100(u128(PICO_LIMIT) * 100)
	testing.expect(t, !ok_hi, "edge round at limit rejected")
	q_top, ok_top := round_half_even_100((PICO_LIMIT - 1) * 100 + 49)
	testing.expect(t, ok_top && q_top == PICO_LIMIT - 1, "edge round top accepted")

	rcases := [4]u128{0, 5, 7, 100}
	_ = rcases
	n0, d0 := ratio_reduce(0, 5)
	testing.expect(t, n0 == 0 && d0 == 1, "edge ratio 0/5")
	n1, d1 := ratio_reduce(5, 0)
	testing.expect(t, n1 == 0 && d1 == 1, "edge ratio 5/0")
	n2, d2 := ratio_reduce(7, 7)
	testing.expect(t, n2 == 1 && d2 == 1, "edge ratio 7/7")
	n3, d3 := ratio_reduce(100, 10)
	testing.expect(t, n3 == 10 && d3 == 1, "edge ratio 100/10")
	n4, d4 := ratio_reduce(u128(1) << 127, u128(1) << 126)
	testing.expect(t, n4 == 2 && d4 == 1, "edge ratio 2^127/2^126")
	n5, d5 := ratio_reduce(max(u128), max(u128))
	testing.expect(t, n5 == 1 && d5 == 1, "edge ratio max/max")
	n6, d6 := ratio_reduce(123456789, 987654321)
	testing.expect(t, n6 == 13717421 && d6 == 109739369, "edge ratio coprime-ish")
}

@(test)
test_owner_edge_cases :: proc(t: ^testing.T) {
	// Double init and invalid limits.
	o := setup_owner(t)
	defer destroy(&o)
	testing.expect(t, init(&o, default_limits(), context.allocator) == .InvalidState, "edge double init")
	zlim := default_limits()
	zlim.max_events = 0
	o2: Owner
	testing.expect(t, init(&o2, zlim, context.allocator) == .InvalidLimits, "edge zero limit")
	biglim := default_limits()
	biglim.max_bank_bytes = 500 * 1024 * 1024
	o3: Owner
	testing.expect(t, init(&o3, biglim, context.allocator) == .InvalidLimits, "edge peak over 800MiB")

	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r", "", "claude-sonnet-4", 100, 0, 0, 0, 0, 0)}
	inp := []Input{fresh_input("m1", 1, 1, now, evs)}

	// Wrong-ticket cancel preserves the pending ticket.
	tk, _ := begin(&o, req)
	testing.expect(t, cancel(&o, Ticket{serial = tk.serial + 99}) == .StaleTicket, "edge cancel wrong")
	testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "edge finish after wrong cancel")

	// Epoch mismatch on finish rejected; view preserved.
	tk2, _ := begin(&o, req)
	bad_epoch := []Input{fresh_input("m1", 9, 1, now, evs)}
	testing.expect(t, finish(&o, tk2, bad_epoch, {}, context.temp_allocator) == .InvalidInput, "edge epoch mismatch")
	v, _ := view(&o)
	testing.expect_value(t, v.serial, tk.serial)

	// Zero ticket finish is stale, not a publish.
	testing.expect(t, finish(&o, Ticket{serial = 0}, inp, {}, context.temp_allocator) == .StaleTicket, "edge zero ticket")

	// Begin validation: sources_mask 0 / stray bits, rate revision 0.
	req_m0 := req
	req_m0.bindings = []Binding{{machine = "m1", epoch = 1, sources_mask = 0, coverage = S.Coverage{zone_id = "UTC"}}}
	_, e0 := begin(&o, req_m0)
	testing.expect(t, e0 == .InvalidInput, "edge mask zero")
	req_mx := req
	req_mx.bindings = []Binding{{machine = "m1", epoch = 1, sources_mask = SRC_ALL | (1 << 9), coverage = S.Coverage{zone_id = "UTC"}}}
	_, ex := begin(&o, req_mx)
	testing.expect(t, ex == .InvalidInput, "edge mask stray bits")
	req_r0 := req
	req_r0.rates = RateBook{revision = 0}
	_, er0 := begin(&o, req_r0)
	testing.expect(t, er0 == .InvalidRate, "edge rate revision zero")

	// max_rates limit enforced.
	olim := default_limits()
	olim.max_rates = 1
	o4: Owner
	testing.expect(t, init(&o4, olim, context.allocator) == .None, "edge small-limit init")
	defer destroy(&o4)
	req_2r := req
	req_2r.rates = RateBook{revision = 1, entries = []RateEntry{{model = "a", input = 1}, {model = "b", input = 1}}}
	_, e2r := begin(&o4, req_2r)
	testing.expect(t, e2r == .LimitExceeded, "edge max_rates exceeded")
}

@(test)
test_token_overflow_and_incremental :: proc(t: ^testing.T) {
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600

	// Token overflow from unpriced events must abort, not wrap, and
	// preserve the previously published view.
	o := setup_owner(t)
	defer destroy(&o)
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	good := []S.Event{ev(.Claude, jan1 + 3600, "s", "r0", "", "m", 10, 0, 0, 0, 0, 0)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, good)}, {}, context.temp_allocator) == .None, "edge seed")
	seed := serial_of(&o)
	huge := []S.Event{
		ev(.Claude, jan1 + 3600, "s", "r1", "", "no-such-model", max(u64), 0, 0, 0, 0, 0),
		ev(.Claude, jan1 + 3601, "s", "r2", "", "no-such-model", max(u64), 0, 0, 0, 0, 0),
	}
	tk2, _ := begin(&o, req)
	e_tok := finish(&o, tk2, []Input{fresh_input("m1", 1, 2, now, huge)}, {}, context.temp_allocator)
	testing.expect(t, e_tok != .None, "edge token overflow aborts")
	testing.expect_value(t, serial_of(&o), seed)

	// Incremental refresh equals cold rebuild; correction shrinks totals.
	e1 := ev(.Claude, jan1 + 3600, "s1", "ra", "", "m", 100, 0, 0, 0, 0, 0)
	e2 := ev(.Claude, jan1 + 3601, "s2", "rb", "", "m", 200, 0, 0, 0, 0, 0)
	o_inc := setup_owner(t)
	defer destroy(&o_inc)
	req1 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req1.rates = custom_book()
	ta, _ := begin(&o_inc, req1)
	testing.expect(t, finish(&o_inc, ta, []Input{fresh_input("m1", 1, 1, now, []S.Event{e1})}, {}, context.temp_allocator) == .None, "edge inc step1")
	tb, _ := begin(&o_inc, req1)
	testing.expect(t, finish(&o_inc, tb, []Input{fresh_input("m1", 1, 2, now, []S.Event{e1, e2})}, {}, context.temp_allocator) == .None, "edge inc step2")
	vi, _ := view(&o_inc)

	o_cold := setup_owner(t)
	defer destroy(&o_cold)
	tc, _ := begin(&o_cold, req1)
	testing.expect(t, finish(&o_cold, tc, []Input{fresh_input("m1", 1, 1, now, []S.Event{e1, e2})}, {}, context.temp_allocator) == .None, "edge cold")
	vc, _ := view(&o_cold)
	testing.expect_value(t, vi.selected.totals.events, vc.selected.totals.events)
	testing.expect_value(t, vi.selected.totals.input, vc.selected.totals.input)
	testing.expect_value(t, vi.selected.totals.input, u64(300))
	testing.expect(t, W.decimal_cmp(vi.selected.totals.cost, vc.selected.totals.cost) == 0, "edge inc==cold cost")

	// Correction: gen3 drops e2 -> totals shrink to e1 only.
	td, _ := begin(&o_inc, req1)
	testing.expect(t, finish(&o_inc, td, []Input{fresh_input("m1", 1, 3, now, []S.Event{e1})}, {}, context.temp_allocator) == .None, "edge correction")
	v3, _ := view(&o_inc)
	testing.expect_value(t, v3.selected.totals.input, u64(100))
	testing.expect_value(t, v3.selected.totals.events, u64(1))
}

@(test)
test_agg_cost_overflow_aborts :: proc(t: ^testing.T) {
	// Design: each aggregate in picodollars must stay <= 2^96-1. Each
	// event below is 4e28 pico (< 2^96) but the sum 8e28 exceeds the
	// bound; publication must abort with CostOverflow, view preserved.
	// (W.Decimal alone allows this: normalized magnitudes stay < 2^96.)
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	good := []S.Event{ev(.Claude, jan1 + 3600, "s", "r0", "", "m", 10, 0, 0, 0, 0, 0)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, good)}, {}, context.temp_allocator) == .None, "agg overflow seed")
	seed := serial_of(&o)
	req_big := req
	req_big.rates = RateBook{revision = 2, entries = []RateEntry{{model = "k", input = 1_000_000_000_000}}}
	big := []S.Event{
		ev(.Claude, jan1 + 3600, "s", "r1", "", "k", 40_000_000_000_000_000, 0, 0, 0, 0, 0),
		ev(.Claude, jan1 + 3601, "s", "r2", "", "k", 40_000_000_000_000_000, 0, 0, 0, 0, 0),
	}
	tk2, _ := begin(&o, req_big)
	err := finish(&o, tk2, []Input{fresh_input("m1", 1, 2, now, big)}, {}, context.temp_allocator)
	testing.expect(t, err == .CostOverflow, "agg overflow aborts")
	testing.expect_value(t, serial_of(&o), seed)
	// Single event at the same rate but half tokens stays within bound.
	half := []S.Event{ev(.Claude, jan1 + 3600, "s", "r3", "", "k", 20_000_000_000_000_000, 0, 0, 0, 0, 0)}
	tk3, _ := begin(&o, req_big)
	testing.expect(t, finish(&o, tk3, []Input{fresh_input("m1", 1, 2, now, half)}, {}, context.temp_allocator) == .None, "agg within bound publishes")
}

@(test)
test_selection_bounds_clipped_to_now :: proc(t: ^testing.T) {
	// Selection is [sel_start, min(sel_end, now)): event before start
	// and at/after now excluded; at start and now-1s (max nanos) included.
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	start := days[0].start.secs
	evs := []S.Event{
		ev(.Claude, start - 1, "s", "before", "", "m", 1, 0, 0, 0, 0, 0),
		ev(.Claude, start, "s", "atstart", "", "m", 10, 0, 0, 0, 0, 0),
		ev(.Claude, now - 1, "s", "beforenow", "", "m", 100, 0, 0, 0, 0, 0, nanos = 999999999),
		ev(.Claude, now, "s", "atnow", "", "m", 1000, 0, 0, 0, 0, 0),
	}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "bounds finish")
	v, _ := view(&o)
	testing.expect_value(t, v.selected.totals.events, u64(2))
	testing.expect_value(t, v.selected.totals.input, u64(110))
}

// ----- test-stage folded probes (design I1/I4 failure paths) -----

@(test)
test_ts_duplicate_and_foreign_inputs :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "claude-sonnet-4", 100, 0, 0, 0, 0, 0)}
	dup := []Input{fresh_input("m1", 1, 1, now, evs), fresh_input("m1", 1, 1, now, evs)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, dup, {}, context.temp_allocator) == .InvalidInput, "ts duplicate machine input")
	ghost_inp := []Input{fresh_input("ghost", 1, 1, now, evs)}
	tk2, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk2, ghost_inp, {}, context.temp_allocator) == .InvalidInput, "ts foreign machine input")
	ok_inp := []Input{fresh_input("m1", 1, 1, now, evs)}
	tk3, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk3, ok_inp, {}, context.temp_allocator) == .None, "ts usable after rejects")
}

@(test)
test_ts_invalid_event_shapes :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	bad_nanos := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "m", 1, 0, 0, 0, 0, 0, nanos = 1_000_000_000)}
	tk, _ := begin(&o, req)
	inp := []Input{fresh_input("m1", 1, 1, now, bad_nanos)}
	testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .InvalidInput, "ts nanos>=1e9")
	empty_model := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "", 1, 0, 0, 0, 0, 0)}
	tk2, _ := begin(&o, req)
	inp2 := []Input{fresh_input("m1", 1, 1, now, empty_model)}
	testing.expect(t, finish(&o, tk2, inp2, {}, context.temp_allocator) == .InvalidInput, "ts empty model")
	req_c := req
	bs := make([]Binding, 1, context.temp_allocator)
	bs[0] = binding("m1")
	bs[0].sources_mask = SRC_CLAUDE
	req_c.bindings = bs
	codex_ev := []S.Event{ev(.Codex, jan1 + 3600, "s", "r1", "", "m", 1, 0, 0, 0, 0, 0)}
	tk3, _ := begin(&o, req_c)
	inp3 := []Input{fresh_input("m1", 1, 1, now, codex_ev)}
	testing.expect(t, finish(&o, tk3, inp3, {}, context.temp_allocator) == .InvalidInput, "ts source outside mask")
}

@(test)
test_ts_ticket_zero_and_reinit :: proc(t: ^testing.T) {
	o := setup_owner(t)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "m", 1, 0, 0, 0, 0, 0)}
	inp := []Input{fresh_input("m1", 1, 1, now, evs)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, Ticket{serial = 0}, inp, {}, context.temp_allocator) == .StaleTicket, "ts serial0 finish stale")
	testing.expect(t, cancel(&o, Ticket{serial = 0}) == .StaleTicket, "ts serial0 cancel stale")
	testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "ts real ticket survives")
	destroy(&o)
	testing.expect(t, init(&o, default_limits(), context.allocator) == .None, "ts reinit after destroy")
	defer destroy(&o)
	tk2, berr := begin(&o, req)
	testing.expect(t, berr == .None && tk2.serial == 1, "ts serial restarts")
	inp2 := []Input{fresh_input("m1", 1, 1, now, evs)}
	testing.expect(t, finish(&o, tk2, inp2, {}, context.temp_allocator) == .None, "ts reinit publishes")
}

@(test)
test_ts_empty_selection_and_rev0 :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req0 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req0.rates = RateBook{revision = 0}
	_, e0 := begin(&o, req0)
	testing.expect(t, e0 == .InvalidRate, "ts rev0 begin")
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.sel_start = W.Instant{secs = now}
	req.sel_end = W.Instant{secs = now}
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "m", 5, 0, 0, 0, 0, 0)}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "ts empty sel begin")
	inp := []Input{fresh_input("m1", 1, 1, now, evs)}
	ferr := finish(&o, tk, inp, {}, context.temp_allocator)
	testing.expect(t, ferr == .None, "ts empty sel finish")
	v, verr := view(&o)
	testing.expect(t, verr == .None, "ts empty sel view")
	testing.expect_value(t, v.selected.totals.events, u64(0))
	testing.expect_value(t, v.selected.totals.input, u64(0))
}

@(test)
test_ts_stale_current_not_admitted :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "m1", "m", 5, 0, 0, 0, 0, 0)}
	stale := Input{machine = "m1", epoch = 1, status = .Stale,
		observed_through = S.Instant{secs = now}, has_observed = true,
		view = S.View{generation = 1, events = evs}}
	tk, _ := begin(&o, req)
	err := finish(&o, tk, []Input{stale}, {}, context.temp_allocator)
	testing.expect(t, err == .NoData, "ts stale-only current NoData")
	_, verr := view(&o)
	testing.expect(t, verr == .NoSnapshot, "ts no snapshot after NoData")
	req_h := req
	req_h.disposition = .Historical
	tk2, _ := begin(&o, req_h)
	err2 := finish(&o, tk2, []Input{stale}, {}, context.temp_allocator)
	testing.expect(t, err2 == .None, "ts stale historical publishes")
	v, _ := view(&o)
	testing.expect(t, v.selected.quality == .Partial, "ts historical stale partial")
	testing.expect_value(t, v.selected.totals.input, u64(5))
}

// ----- B7 fixture completion -----

@(private)
Cols :: struct { ev, inp, out, cre, rd, tot, unp, est: u64, cost: u128 }

@(test)
test_ag1_present_empty_duplicate_and_full_conservation :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	// Present-empty directory/effort keys are distinct from absent keys.
	e1 := ev(.Claude, jan1 + 3600, "s", "r1", "msg1", "m", 100, 10, 20, 3, 5, 5, "", true, "", true)
	e2 := ev(.Claude, jan1 + 7200, "s", "r2", "msg2", "m", 200, 20, 0, 4, 0, 0)
	e3 := ev(.Codex, jan1 + 10800, "s2", "r3", "", "m", 300, 30, 10, 5, 10, 0)
	e4 := ev(.Codex, jan1 + 14400, "s3", "r4", "", "no-such-model", 7, 1, 0, 0, 0, 0)
	e5 := ev(.Antigravity, jan1 + 18000, "conv", "r5", "", "claude-opus-9", 11, 2, 0, 1, 0, 0)
	evs := []S.Event{e1, e2, e3, e4, e5}
	// Duplicate filter selectors must not multiply rows.
	req.selectors = []W.MachineSelector{
		{machine = "m1", directories = []string{"/work", "/work"}},
		{machine = "m1", directories = []string{"/work"}},
	}
	// All events carry /work except present-empty/absent ones; give every
	// event /work by rewriting directories except e1/e2 keys under test:
	// instead use no selector for the conservation core (below we use a
	// second owner for the duplicate-selector check).
	req.selectors = nil
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "ag1-full finish")
	v, _ := view(&o)
	sel := v.selected
	testing.expect_value(t, sel.totals.events, u64(5))
	testing.expect_value(t, sel.totals.unpriced, u64(1))
	testing.expect_value(t, sel.totals.estimated, u64(1))
	// Present-empty vs absent detail rows both present.
	found_present_empty, found_absent := false, false
	for r in sel.details {
		if r.directory.present && r.directory.value == "" && r.effort.present && r.effort.value == "" {
			found_present_empty = true
		}
		if !r.directory.present && !r.effort.present {
			found_absent = true
		}
	}
	testing.expect(t, found_present_empty, "present-empty detail row")
	testing.expect(t, found_absent, "absent detail row")
	// Full-column conservation across every partition.
	acc :: proc(c: ^Cols, tt: Totals) {
		c.ev += tt.events; c.inp += tt.input; c.out += tt.output
		c.cre += tt.creation; c.rd += tt.read; c.tot += tt.total_tokens
		c.unp += tt.unpriced; c.est += tt.estimated
		p, _ := decimal_to_pico(tt.cost)
		c.cost += p
	}
	want := Cols{ev = sel.totals.events, inp = sel.totals.input, out = sel.totals.output,
		cre = sel.totals.creation, rd = sel.totals.read, tot = sel.totals.total_tokens,
		unp = sel.totals.unpriced, est = sel.totals.estimated}
	wp, _ := decimal_to_pico(sel.totals.cost)
	want.cost = wp
	check_cols :: proc(t: ^testing.T, got, want: Cols, msg: string) {
		testing.expect(t, got.ev == want.ev && got.inp == want.inp && got.out == want.out &&
			got.cre == want.cre && got.rd == want.rd && got.tot == want.tot &&
			got.unp == want.unp && got.est == want.est && got.cost == want.cost, msg)
	}
	{
		c: Cols
		for r in sel.machines { acc(&c, r.totals) }
		check_cols(t, c, want, "machine partition conserves all columns")
		c = {}
		for r in sel.providers { acc(&c, r.totals) }
		check_cols(t, c, want, "provider partition conserves all columns")
		c = {}
		for r in sel.models { acc(&c, r.totals) }
		check_cols(t, c, want, "model partition conserves all columns")
		c = {}
		for r in sel.details { acc(&c, r.totals) }
		check_cols(t, c, want, "detail partition conserves all columns")
		c = {}
		for r in v.daily { acc(&c, r.totals) }
		check_cols(t, c, want, "daily conserves all columns")
		c = {}
		for r in v.sessions { acc(&c, r.totals) }
		check_cols(t, c, want, "sessions conserve all columns")
		c = {}
		for r in v.hourly { acc(&c, r.totals) }
		check_cols(t, c, want, "hourly conserves all columns")
		c = {}
		for r in v.six_hour { acc(&c, r.totals) }
		check_cols(t, c, want, "six-hour conserves all columns")
	}
	// Duplicate selectors do not multiply rows (second owner).
	o2 := setup_owner(t)
	defer destroy(&o2)
	req2 := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req2.rates = custom_book()
	req2.selectors = []W.MachineSelector{
		{machine = "m1", directories = []string{"/work", "/work"}},
		{machine = "m1", directories = []string{"/work"}},
	}
	w1 := ev(.Claude, jan1 + 3600, "s", "r1", "msg1", "m", 100, 0, 0, 0, 0, 0, "/work", true)
	w2 := ev(.Claude, jan1 + 7200, "s", "r2", "msg2", "m", 50, 0, 0, 0, 0, 0, "/work", true)
	tk2, _ := begin(&o2, req2)
	testing.expect(t, finish(&o2, tk2, []Input{fresh_input("m1", 1, 1, now, []S.Event{w1, w2})}, {}, context.temp_allocator) == .None, "dup-selector finish")
	v2, _ := view(&o2)
	testing.expect_value(t, v2.selected.totals.events, u64(2))
	testing.expect_value(t, v2.selected.totals.input, u64(150))
}

@(test)
test_pr1_all_fallback_pairs_and_revision_repricing :: proc(t: ^testing.T) {
	// All 55 compiled fallback pairs, input and output lanes at 1M tokens.
	testing.expect_value(t, len(fallback_data), 55)
	empty := RateBook{revision = 1}
	for entry in fallback_data {
		pin, _ := price_event(.Claude, entry.model, 0, 1_000_000, 0, 0, 0, 0, 0, empty, context.temp_allocator)
		pico, _ := decimal_to_pico(pin.cost)
		testing.expect(t, !pin.unpriced && !pin.estimated && pico == u128(entry.input) * 1_000_000, "fallback input pair")
		pout, _ := price_event(.Codex, entry.model, 0, 0, 1_000_000, 0, 0, 0, 0, empty, context.temp_allocator)
		pico2, _ := decimal_to_pico(pout.cost)
		testing.expect(t, !pout.unpriced && !pout.estimated && pico2 == u128(entry.output) * 1_000_000, "fallback output pair")
	}
	// Finish-level revision repricing of the same scan.
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book() // revision 1, m input $1/M
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "", "m", 1_000_000, 0, 0, 0, 0, 0)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "rev1 finish")
	v, _ := view(&o)
	dec_eq(t, v.selected.totals.cost, "1", "rev1 cost")
	// Same scan, generation 1 requery (same obs/since), revision 2 reprices.
	req2 := req
	req2.rates = RateBook{revision = 2, entries = []RateEntry{
		{model = "m", input = 2_000_000, output = 2_000_000, has_read = true, read = 500_000, has_5m = true, five = 1_250_000, has_1h = true, oneh = 2_000_000},
	}}
	tk2, _ := begin(&o, req2)
	testing.expect(t, finish(&o, tk2, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "rev2 finish")
	v2, _ := view(&o)
	dec_eq(t, v2.selected.totals.cost, "2", "rev2 repriced cost")
	// Equal revision with different contents is rejected at finish.
	req3 := req2
	req3.rates.entries = []RateEntry{{model = "m", input = 3_000_000, output = 2_000_000}}
	tk3, _ := begin(&o, req3)
	err3 := finish(&o, tk3, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator)
	testing.expect(t, err3 == .InvalidRate, "equal revision conflict")
	v3, _ := view(&o)
	testing.expect_value(t, v3.serial, v2.serial)
	// Duplicate override models are rejected at begin.
	req4 := req
	req4.rates = RateBook{revision = 3, entries = []RateEntry{
		{model = "m", input = 1, output = 1}, {model = "m", input = 2, output = 2},
	}}
	_, berr4 := begin(&o, req4)
	testing.expect(t, berr4 == .InvalidRate, "duplicate override rejected")
}

@(test)
test_pr2_finish_cutoff_nanos_and_repricing :: proc(t: ^testing.T) {
	// Finish-level PR2: Antigravity argon at cutoff-1ns, cutoff, cutoff+1ns
	// through begin/finish (not only price_event), missing override, and
	// revision repricing of the same scan.
	cutoff :: i64(1_796_083_200)
	o := setup_owner(t)
	defer destroy(&o)
	first_ord := cutoff / 86400 - 2
	days := utc_days(t, W.date_from_ordinal(first_ord), 5)
	offs := utc_offsets(days)
	now := cutoff + 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	// Empty rate book: scheduled pricing applies with no override present.
	run_one :: proc(t: ^testing.T, o: ^Owner, req: Request, gen: u64, secs: i64, nanos: u32, now: i64) -> Summary {
		e := ev(.Antigravity, secs, "conv", fmt_req_id(gen), "", "gemini-4-argon", 1_000_000, 0, 0, 0, 0, 0, "", false, "", false, nanos)
		tk, berr := begin(o, req)
		testing.expect(t, berr == .None, "pr2 begin")
		testing.expect(t, finish(o, tk, []Input{fresh_input("m1", 1, gen, now, []S.Event{e})}, {}, context.temp_allocator) == .None, "pr2 finish")
		v, _ := view(o)
		return v.selected
	}
	// (req_id helper inlined below via distinct request ids per generation;
	// run_one uses fmt-free ids constructed from gen digits.)
	s1 := run_one(t, &o, req, 1, cutoff - 1, 999_999_999, now)
	dec_eq(t, s1.totals.cost, "2", "pr2 cutoff-1ns pre-cutover rate")
	s2 := run_one(t, &o, req, 2, cutoff, 0, now)
	dec_eq(t, s2.totals.cost, "4", "pr2 cutoff equality post-cutover rate")
	s3 := run_one(t, &o, req, 3, cutoff, 1, now)
	dec_eq(t, s3.totals.cost, "4", "pr2 cutoff+1ns post-cutover rate")
	// Revision 2 with a conflicting argon override on the same scan: the
	// schedule is matched first for Antigravity (design I2.1), so the
	// scheduled post-cutover rate still wins.
	req2 := req
	req2.rates = RateBook{revision = 2, entries = []RateEntry{
		{model = "gemini-4-argon", input = 10_000_000, output = 10_000_000},
	}}
	s4 := run_one(t, &o, req2, 4, cutoff, 0, now)
	dec_eq(t, s4.totals.cost, "4", "pr2 schedule precedence over override")
	testing.expect_value(t, s4.totals.events, u64(1))
}

@(private)
fmt_req_id :: proc(gen: u64) -> string {
	switch gen {
	case 1: return "r1"
	case 2: return "r2"
	case 3: return "r3"
	case 4: return "r4"
	}
	return "r9"
}

@(test)
test_tm1_six_hour_straddle_multiday_chain :: proc(t: ^testing.T) {
	// Non-UTC (UTC+05:45) quarter-hour offset: UTC bucket straddling local
	// midnight splits across local dates in daily and graph rollups.
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3, 20700)
	offs := utc_offsets(days, 20700)
	now := days[1].start.secs + 7200
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	e1 := ev(.Claude, days[1].start.secs - 60, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0)
	e2 := ev(.Claude, days[1].start.secs, "s", "r2", "", "m", 20, 0, 0, 0, 0, 0)
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, []S.Event{e1, e2})}, {}, context.temp_allocator) == .None, "straddle finish")
	v, _ := view(&o)
	d1, d2 := false, false
	for r in v.daily {
		if r.date == (W.Date{year = 2024, month = 1, day = 1}) && r.totals.input == 10 { d1 = true }
		if r.date == (W.Date{year = 2024, month = 1, day = 2}) && r.totals.input == 20 { d2 = true }
	}
	testing.expect(t, d1 && d2, "straddle daily split")
	h1, h2, s1, s2 := false, false, false, false
	for r in v.hourly {
		if r.date == (W.Date{year = 2024, month = 1, day = 1}) && r.wall_secs == 82800 && r.totals.input == 10 { h1 = true }
		if r.date == (W.Date{year = 2024, month = 1, day = 2}) && r.wall_secs == 0 && r.totals.input == 20 { h2 = true }
	}
	for r in v.six_hour {
		if r.date == (W.Date{year = 2024, month = 1, day = 1}) && r.wall_secs == 64800 && r.totals.input == 10 { s1 = true }
		if r.date == (W.Date{year = 2024, month = 1, day = 2}) && r.wall_secs == 0 && r.totals.input == 20 { s2 = true }
	}
	testing.expect(t, h1 && h2, "straddle hourly buckets")
	testing.expect(t, s1 && s2, "straddle six-hour buckets")
	// Six-hour alignment within one UTC day.
	o2 := setup_owner(t)
	defer destroy(&o2)
	days2 := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs2 := utc_offsets(days2)
	now2 := jan1 + 20 * 3600
	req2 := base_request(days2, offs2, W.Instant{secs = now2}, {"m1"})
	req2.rates = custom_book()
	at :: proc(h, m: int) -> i64 { return jan1 + i64(h) * 3600 + i64(m) * 60 }
	evs2 := []S.Event{
		ev(.Claude, at(5, 59), "s", "r1", "", "m", 1, 0, 0, 0, 0, 0),
		ev(.Claude, at(6, 0), "s", "r2", "", "m", 2, 0, 0, 0, 0, 0),
		ev(.Claude, at(11, 59), "s", "r3", "", "m", 4, 0, 0, 0, 0, 0),
		ev(.Claude, at(12, 0), "s", "r4", "", "m", 8, 0, 0, 0, 0, 0),
	}
	tk2, _ := begin(&o2, req2)
	testing.expect(t, finish(&o2, tk2, []Input{fresh_input("m1", 1, 1, now2, evs2)}, {}, context.temp_allocator) == .None, "six-hour finish")
	v2, _ := view(&o2)
	b0, b6, b12 := u64(0), u64(0), u64(0)
	for r in v2.six_hour {
		switch r.wall_secs {
		case 0: b0 = r.totals.input
		case 21600: b6 = r.totals.input
		case 43200: b12 = r.totals.input
		}
	}
	testing.expect_value(t, b0, u64(1))
	testing.expect_value(t, b6, u64(6))
	testing.expect_value(t, b12, u64(8))
	// Continuous multiday 5-hour block chain: events every 4h for 3 days.
	o3 := setup_owner(t)
	defer destroy(&o3)
	days3 := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 5)
	offs3 := utc_offsets(days3)
	now3 := jan1 + 3 * 86400 + 3600
	req3 := base_request(days3, offs3, W.Instant{secs = now3}, {"m1"})
	req3.rates = custom_book()
	chain2: [dynamic]S.Event
	chain2.allocator = context.temp_allocator
	for i in 0 ..< 18 {
		append(&chain2, ev(.Claude, jan1 + 3600 + i64(i) * 4 * 3600, "s", "rr", fmt.tprintf("%d", i), "m", 1, 0, 0, 0, 0, 0))
	}
	tk3, _ := begin(&o3, req3)
	testing.expect(t, finish(&o3, tk3, []Input{fresh_input("m1", 1, 1, now3, chain2[:])}, {}, context.temp_allocator) == .None, "chain finish")
	v3, _ := view(&o3)
	testing.expect_value(t, v3.selected.totals.events, u64(18))
	// Blocks reopen every >=5h from block start: pairs (01,05),(09,13),...
	testing.expect_value(t, len(v3.blocks), 9)
	if len(v3.blocks) >= 2 {
		testing.expect_value(t, v3.blocks[0].last.secs, jan1 + 5 * 3600)
		testing.expect(t, v3.blocks[1].start.secs > v3.blocks[0].start.secs, "chain blocks ordered")
	}
	block_cost: u128
	for r in v3.blocks {
		p, _ := decimal_to_pico(r.cost)
		block_cost += p
	}
	sel_cost, _ := decimal_to_pico(v3.selected.totals.cost)
	testing.expect(t, block_cost == sel_cost, "chain block costs conserve")
}

@(test)
test_b3_block_uncertain_chain_continuation :: proc(t: ^testing.T) {
	// B3 regression: continuous chain from since=00:00 with no 5h quiet
	// gap anywhere; an intervening event defeats a naive any-earlier-event
	// check. Events 01:00, 05:30 priced in block 1; 06:15 unpriced opens
	// block 2 but its chain still descends from the uncertain prefix.
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	req.bindings = []Binding{binding("m1", 1, true, jan1)}
	at :: proc(h, m: int) -> i64 { return jan1 + i64(h) * 3600 + i64(m) * 60 }
	evs := []S.Event{
		ev(.Claude, at(1, 0), "s", "r1", "", "m", 1, 0, 0, 0, 0, 0),
		ev(.Claude, at(5, 30), "s", "r2", "", "m", 1, 0, 0, 0, 0, 0),
		ev(.Claude, at(6, 15), "s", "r3", "", "no-such-model", 1, 0, 0, 0, 0, 0),
	}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "b3 chain finish")
	v, _ := view(&o)
	testing.expect_value(t, len(v.blocks), 2)
	if len(v.blocks) == 2 {
		testing.expect(t, v.blocks[0].uncertain_prefix, "b3 first block uncertain")
		testing.expect(t, v.blocks[1].uncertain_prefix, "b3 continuation block uncertain")
		testing.expect(t, (v.blocks[1].reasons & Reason_Unpriced) != 0, "b3 unpriced reason on block")
		testing.expect(t, (v.blocks[1].reasons & Reason_UncertainBlockPrefix) != 0, "b3 uncertain reason on block")
		testing.expect(t, v.blocks[1].quality == .Partial, "b3 unpriced block partial")
		testing.expect(t, (v.blocks[0].reasons & Reason_Unpriced) == 0, "b3 priced block no unpriced reason")
	}
}

@(test)
test_tm2_midnight_gap_fold_skipped_hole_absent_cap :: proc(t: ^testing.T) {
	// Midnight gap (spring forward at local midnight): Mar 10 2024, clocks
	// jump 00:00 EST -> 01:00 EDT at 05:00Z. Mar 9 is 24h, Mar 10 is 23h.
	o := setup_owner(t)
	defer destroy(&o)
	d9 := day_secs(2024, 3, 9)
	days := make([]W.DayBoundary, 3, context.temp_allocator)
	days[0] = W.DayBoundary{date = {2024, 3, 9}, start = {secs = d9 + 5 * 3600}, end = {secs = d9 + 29 * 3600}}
	days[1] = W.DayBoundary{date = {2024, 3, 10}, start = {secs = d9 + 29 * 3600}, end = {secs = d9 + 52 * 3600}}
	days[2] = W.DayBoundary{date = {2024, 3, 11}, start = {secs = d9 + 52 * 3600}, end = {secs = d9 + 76 * 3600}}
	offs := make([]W.OffsetSegment, 2, context.temp_allocator)
	offs[0] = W.OffsetSegment{start = days[0].start, end = {secs = d9 + 29 * 3600}, offset_seconds = -5 * 3600}
	offs[1] = W.OffsetSegment{start = {secs = d9 + 29 * 3600}, end = days[2].end, offset_seconds = -4 * 3600}
	now := d9 + 29 * 3600 + 7 * 3600 // Mar 10 12:00Z = 08:00 EDT
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.zone_id = "GapZone"
	req.bindings[0].coverage.zone_id = "GapZone"
	req.rates = custom_book()
	evs := []S.Event{
		ev(.Claude, d9 + 28 * 3600 + 1800, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0), // Mar9 23:30 EST
		ev(.Claude, d9 + 29 * 3600 + 1800, "s", "r2", "", "m", 20, 0, 0, 0, 0, 0), // Mar10 01:30 EDT
	}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "gap begin")
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "gap finish")
	v, _ := view(&o)
	testing.expect_value(t, days[1].end.secs - days[1].start.secs, i64(23 * 3600))
	g9, g10 := false, false
	for r in v.daily {
		if r.date == (W.Date{year = 2024, month = 3, day = 9}) && r.totals.input == 10 { g9 = true }
		if r.date == (W.Date{year = 2024, month = 3, day = 10}) && r.totals.input == 20 { g10 = true }
	}
	testing.expect(t, g9 && g10, "gap daily split at skipped midnight hour")
	testing.expect_value(t, v.active.totals.input, u64(20))
	// Midnight fold: both 01:30 occurrences land on the same local date.
	o2 := setup_owner(t)
	defer destroy(&o2)
	nov2 := day_secs(2024, 11, 2)
	fdays := make([]W.DayBoundary, 3, context.temp_allocator)
	fdays[0] = W.DayBoundary{date = {2024, 11, 2}, start = {secs = nov2 + 4 * 3600}, end = {secs = nov2 + 28 * 3600}}
	fdays[1] = W.DayBoundary{date = {2024, 11, 3}, start = {secs = nov2 + 28 * 3600}, end = {secs = nov2 + 53 * 3600}}
	fdays[2] = W.DayBoundary{date = {2024, 11, 4}, start = {secs = nov2 + 53 * 3600}, end = {secs = nov2 + 77 * 3600}}
	foffs := make([]W.OffsetSegment, 2, context.temp_allocator)
	foffs[0] = W.OffsetSegment{start = fdays[0].start, end = {secs = nov2 + 30 * 3600}, offset_seconds = -4 * 3600}
	foffs[1] = W.OffsetSegment{start = {secs = nov2 + 30 * 3600}, end = fdays[2].end, offset_seconds = -5 * 3600}
	fnow := nov2 + 38 * 3600
	freq := base_request(fdays, foffs, W.Instant{secs = fnow}, {"m1"})
	freq.zone_id = "FoldZone"
	freq.bindings[0].coverage.zone_id = "FoldZone"
	freq.rates = custom_book()
	fevs := []S.Event{
		ev(.Claude, nov2 + 29 * 3600 + 1800, "s", "r1", "", "m", 100, 0, 0, 0, 0, 0),
		ev(.Claude, nov2 + 30 * 3600 + 1800, "s", "r2", "", "m", 200, 0, 0, 0, 0, 0),
	}
	ftk, _ := begin(&o2, freq)
	testing.expect(t, finish(&o2, ftk, []Input{fresh_input("m1", 1, 1, fnow, fevs)}, {}, context.temp_allocator) == .None, "fold finish")
	fv, _ := view(&o2)
	testing.expect_value(t, fdays[1].end.secs - fdays[1].start.secs, i64(25 * 3600))
	fold_daily := false
	for r in fv.daily {
		if r.date == (W.Date{year = 2024, month = 11, day = 3}) && r.totals.input == 300 && r.totals.events == 2 {
			fold_daily = true
		}
	}
	testing.expect(t, fold_daily, "fold both 01:30 on Nov 3")
	// Skipped local date rejected.
	o3 := setup_owner(t)
	defer destroy(&o3)
	sdays := make([]W.DayBoundary, 2, context.temp_allocator)
	sdays[0] = W.DayBoundary{date = {2024, 1, 1}, start = {secs = jan1}, end = {secs = jan1 + 2 * 86400}}
	sdays[1] = W.DayBoundary{date = {2024, 1, 3}, start = {secs = jan1 + 2 * 86400}, end = {secs = jan1 + 3 * 86400}}
	soffs := []W.OffsetSegment{{start = {secs = jan1}, end = {secs = jan1 + 3 * 86400}}}
	sreq := base_request(sdays, soffs, W.Instant{secs = jan1 + 3600}, {"m1"})
	_, serr := begin(&o3, sreq)
	testing.expect(t, serr == .UnsupportedDate, "skipped date rejected")
	// Offset hole rejected (B5): segments cover only day 1, now is day 2.
	o4 := setup_owner(t)
	defer destroy(&o4)
	hdays := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	hoffs := []W.OffsetSegment{{start = hdays[0].start, end = hdays[0].end}}
	hreq := base_request(hdays, hoffs, W.Instant{secs = jan1 + 86400 + 3600}, {"m1"})
	_, herr := begin(&o4, hreq)
	testing.expect(t, herr == .InvalidCalendar, "offset hole rejected")
	// Nil offsets rejected even with zero selected events.
	o5 := setup_owner(t)
	defer destroy(&o5)
	nreq := base_request(hdays, nil, W.Instant{secs = jan1 + 3600}, {"m1"})
	_, nerr := begin(&o5, nreq)
	testing.expect(t, nerr != .None, "nil offsets rejected")
	// Absent cap: no derived budget fields; present zero cap rejected.
	o6 := setup_owner(t)
	defer destroy(&o6)
	adays := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	aoffs := utc_offsets(adays)
	anow := jan1 + 36 * 3600
	areq := base_request(adays, aoffs, W.Instant{secs = anow}, {"m1"})
	areq.rates = custom_book()
	bzero, _ := W.decimal_parse("0")
	areq.has_budget = true
	areq.budget = bzero
	_, zerr := begin(&o6, areq)
	testing.expect(t, zerr == .InvalidInput, "zero cap rejected")
	areq.has_budget = false
	atk, _ := begin(&o6, areq)
	aevs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0)}
	testing.expect(t, finish(&o6, atk, []Input{fresh_input("m1", 1, 1, anow, aevs)}, {}, context.temp_allocator) == .None, "absent-cap finish")
	av, _ := view(&o6)
	testing.expect(t, !av.budget.has_cap && !av.budget.has_pct && !av.budget.has_visual && !av.budget.has_remaining, "absent cap derived absent")
	testing.expect(t, av.budget.has_spent && av.budget.has_overage, "absent cap spent present")
	testing.expect(t, av.budget.quality == av.active.cost_quality, "budget quality is cost quality")
}

@(test)
test_tm3_cycle_change_warm_prefix :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2023, month = 12, day = 30}, 17)
	offs := utc_offsets(days)
	now := jan1 + 9 * 86400 + 12 * 3600 // Jan 10 12:00Z (Wed)
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	evs: [dynamic]S.Event
	evs.allocator = context.temp_allocator
	for i in 0 ..< 10 {
		append(&evs, ev(.Claude, jan1 + i64(i) * 86400 + 3600, "s", fmt.tprintf("r%d", i), "", "m", u64(i + 1), 0, 0, 0, 0, 0))
	}
	// Daily: active is Jan 10 only (input 10).
	req.cycle = W.Cycle{kind = .Daily}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs[:])}, {}, context.temp_allocator) == .None, "tm3 daily finish")
	v1, _ := view(&o)
	testing.expect_value(t, v1.active.totals.events, u64(1))
	testing.expect_value(t, v1.active.totals.input, u64(10))
	testing.expect_value(t, v1.selected.totals.events, u64(10))
	// CustomHours(240): active reaches back 240h; warm prefix plus one new
	// event counted exactly once.
	req.cycle = W.Cycle{kind = .CustomHours, hours = 240}
	evs_warm: [dynamic]S.Event
	evs_warm.allocator = context.temp_allocator
	for e in evs { append(&evs_warm, e) }
	append(&evs_warm, ev(.Claude, jan1 + 9 * 86400 + 11 * 3600, "s", "rnew", "", "m", 100, 0, 0, 0, 0, 0))
	tk2, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk2, []Input{fresh_input("m1", 1, 2, now, evs_warm[:])}, {}, context.temp_allocator) == .None, "tm3 custom finish")
	v2, _ := view(&o)
	testing.expect_value(t, v2.active.requested_start.secs, now - 240 * 3600)
	testing.expect_value(t, v2.active.totals.events, u64(11))
	testing.expect_value(t, v2.active.totals.input, u64(155))
	// Weekly: Monday Jan 8 start; Jan 8 (8) + Jan 9 (9) + Jan 10 (10+100).
	req.cycle = W.Cycle{kind = .Weekly}
	tk3, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk3, []Input{fresh_input("m1", 1, 3, now, evs_warm[:])}, {}, context.temp_allocator) == .None, "tm3 weekly finish")
	v3, _ := view(&o)
	testing.expect_value(t, v3.active.requested_start.secs, jan1 + 7 * 86400)
	testing.expect_value(t, v3.active.totals.events, u64(4))
	testing.expect_value(t, v3.active.totals.input, u64(127))
}

@(private)
Defect_Case :: struct { counts: S.Counts, tail: S.TailState, bit: u32 }

@(test)
test_q1_each_defect_and_coverage_edges_and_excluded_latest :: proc(t: ^testing.T) {
	// Each of the five report defects individually: exact reason bits (B4).
	defects := []Defect_Case{
		{S.Counts{malformed = 1}, .Empty, Reason_Malformed},
		{S.Counts{oversized = 1}, .Empty, Reason_Oversized},
		{S.Counts{missing_context = 1}, .Empty, Reason_MissingContext},
		{S.Counts{}, .Pending, Reason_Pending},
		{S.Counts{}, .Discarding, Reason_Discarding},
	}
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 86400 // Jan 2 00:00, exactly sel_end below
	for dcase in defects {
		o := setup_owner(t)
		req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
		req.rates = custom_book()
		req.sel_start = W.Instant{secs = jan1}
		req.sel_end = W.Instant{secs = now}
		tk, _ := begin(&o, req)
		evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0)}
		inp := fresh_input("m1", 1, 1, now, evs)
		inp.view.reports = []S.FileReport{{path = "f", source = .Claude, counts = dcase.counts, tail_state = dcase.tail}}
		testing.expect(t, finish(&o, tk, []Input{inp}, {}, context.temp_allocator) == .None, "defect finish")
		v, _ := view(&o)
		testing.expect_value(t, v.selected.reasons, dcase.bit)
		testing.expect(t, v.selected.quality == .Partial && v.selected.token_quality == .Partial, "defect partial")
		testing.expect_value(t, v.machines[0].reasons, dcase.bit)
		destroy(&o)
	}
	// Left-edge coverage gap: since inside selection.
	{
		o := setup_owner(t)
		defer destroy(&o)
		now2 := jan1 + 2 * 86400 + 3600
		req := base_request(days, offs, W.Instant{secs = now2}, {"m1"})
		req.rates = custom_book()
		req.bindings = []Binding{binding("m1", 1, true, jan1 + 86400)}
		evs := []S.Event{
			ev(.Claude, jan1 + 43200, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0),
			ev(.Claude, jan1 + 86400 + 3600, "s", "r2", "", "m", 20, 0, 0, 0, 0, 0),
		}
		tk, _ := begin(&o, req)
		testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now2, evs)}, {}, context.temp_allocator) == .None, "left-edge finish")
		v, _ := view(&o)
		testing.expect(t, v.selected.quality == .Partial, "left-edge partial")
		testing.expect(t, (v.selected.reasons & Reason_IncompleteCoverage) != 0, "left-edge incomplete reason")
		testing.expect_value(t, v.selected.totals.input, u64(20))
	}
	// Right-edge coverage gap: observed_through inside selection.
	{
		o := setup_owner(t)
		defer destroy(&o)
		now3 := jan1 + 2 * 86400 + 3600
		req := base_request(days, offs, W.Instant{secs = now3}, {"m1"})
		req.rates = custom_book()
		evs := []S.Event{
			ev(.Claude, jan1 + 3600, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0),
			ev(.Claude, jan1 + 86400 + 3600, "s", "r2", "", "m", 20, 0, 0, 0, 0, 0),
		}
		tk, _ := begin(&o, req)
		testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, jan1 + 86400, evs)}, {}, context.temp_allocator) == .None, "right-edge finish")
		v, _ := view(&o)
		testing.expect(t, v.selected.quality == .Partial, "right-edge partial")
		testing.expect(t, (v.selected.reasons & Reason_IncompleteCoverage) != 0, "right-edge incomplete reason")
		testing.expect_value(t, v.selected.totals.input, u64(10))
	}
	// Excluded machine still reports latest_event (pre-filter, pre-selector).
	{
		o := setup_owner(t)
		defer destroy(&o)
		now4 := jan1 + 36 * 3600
		req := base_request(days, offs, W.Instant{secs = now4}, {"m1", "m2"})
		req.rates = custom_book()
		req.selectors = []W.MachineSelector{{machine = "m1", directories = []string{"/work"}}}
		e1 := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0, "/work", true)}
		e2 := []S.Event{ev(.Claude, jan1 + 5000, "s", "r9", "", "m", 99, 0, 0, 0, 0, 0)}
		tk, _ := begin(&o, req)
		inp := []Input{fresh_input("m1", 1, 1, now4, e1), fresh_input("m2", 1, 1, now4, e2)}
		testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "excluded finish")
		v, _ := view(&o)
		testing.expect_value(t, len(v.machines), 2)
		row2 := v.machines[1]
		testing.expect(t, row2.machine == "m2" && !row2.required && !row2.included, "excluded row flags")
		testing.expect(t, row2.has_latest && row2.latest_event.secs == jan1 + 5000, "excluded latest_event populated")
		testing.expect_value(t, v.selected.totals.input, u64(10))
	}
}

@(private)
Count_Stop :: struct { calls: int, limit: int }

@(private)
count_stop_proc :: proc(ctx: rawptr) -> bool {
	c := cast(^Count_Stop)ctx
	c.calls += 1
	return c.calls > c.limit
}

@(test)
test_rf1_stepping_fail_alloc_and_stop_and_caps :: proc(t: ^testing.T) {
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	evs := []S.Event{
		ev(.Claude, jan1 + 3600, "s", "r1", "", "m", 100, 10, 20, 3, 5, 5, "/w", true, "high", true),
		ev(.Codex, jan1 + 7200, "s2", "r2", "", "m", 50, 5, 0, 2, 0, 0),
		ev(.Antigravity, jan1 + 10800, "c1", "r3", "", "m", 25, 1, 0, 0, 0, 0),
	}
	inp := []Input{fresh_input("m1", 1, 1, now, evs)}
	// (a) Scratch stepping: every allocation limit in turn fails cleanly
	// with AllocationFailure, published bytes unchanged, no leaks (the
	// test runner's bad-memory tracking fails this test on any leak).
	{
		o := setup_owner(t)
		defer destroy(&o)
		tk, _ := begin(&o, req)
		testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "step seed finish")
		seed := serial_of(&o)
		seed_view, _ := view(&o)
		seed_tot := seed_view.selected.totals
		failures := 0
		succeeded := false
		for limit in 0 ..< 600 {
			fa := Fail_Alloc{backing = context.allocator, limit = limit}
			bad := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
			tk2, berr := begin(&o, req)
			testing.expect(t, berr == .None, "step begin")
			err := finish(&o, tk2, inp, {}, bad)
			if err == .None {
				succeeded = true
				break
			}
			failures += 1
			testing.expect(t, err == .AllocationFailure, "step scratch failure kind")
			got, _ := view(&o)
			testing.expect(t, got.serial == seed && got.selected.totals == seed_tot, "step scratch preserves view")
		}
		testing.expect(t, succeeded && failures > 0, "step scratch eventually succeeds after failures")
	}
	// (b) Owner-allocator stepping during finish (bank + marks + book).
	{
		fa := Fail_Alloc{backing = context.allocator, limit = 1 << 30}
		oa := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
		o: Owner
		testing.expect(t, init(&o, default_limits(), oa) == .None, "step owner init")
		defer destroy(&o)
		tk, _ := begin(&o, req)
		testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "step owner seed")
		seed := serial_of(&o)
		failures := 0
		succeeded := false
		for limit in 0 ..< 600 {
			fa.limit = 1 << 30
			fa.calls = 0
			tk2, _ := begin(&o, req)
			fa.calls = 0
			fa.limit = limit
			err := finish(&o, tk2, inp, {}, context.temp_allocator)
			if err == .None {
				succeeded = true
				break
			}
			failures += 1
			testing.expect(t, err == .AllocationFailure, "step owner failure kind")
			testing.expect_value(t, serial_of(&o), seed)
		}
		testing.expect(t, succeeded && failures > 0, "step owner eventually succeeds after failures")
	}
	// (c) Mid-loop stop cancellation with a counting stop over 10000 events.
	{
		o := setup_owner(t)
		defer destroy(&o)
		req_day := base_request(days, offs, W.Instant{secs = jan1 + 86400}, {"m1"})
		req_day.rates = custom_book()
		req_day.sel_start = W.Instant{secs = jan1}
		req_day.sel_end = W.Instant{secs = jan1 + 86400}
		big: [dynamic]S.Event
		big.allocator = context.temp_allocator
		for i in 0 ..< 10_000 {
			append(&big, ev(.Claude, jan1 + 3600 + i64(i), "s", fmt.tprintf("r%d", i), "", "m", 1, 0, 0, 0, 0, 0))
		}
		big_inp := []Input{fresh_input("m1", 1, 1, jan1 + 86400, big[:])}
		tk, _ := begin(&o, req_day)
		testing.expect(t, finish(&o, tk, big_inp, {}, context.temp_allocator) == .None, "stop seed finish")
		seed := serial_of(&o)
		tk2, _ := begin(&o, req_day)
		ctr := Count_Stop{limit = 15}
		stop := S.Stop{should_stop = count_stop_proc, ctx = &ctr}
		err := finish(&o, tk2, big_inp, stop, context.temp_allocator)
		testing.expect(t, err == .Cancelled, "mid-loop stop cancels")
		testing.expect_value(t, serial_of(&o), seed)
	}
	// (d) Cap and cap+1 event limits.
	{
		lim := default_limits()
		lim.max_events = 2
		o: Owner
		testing.expect(t, init(&o, lim, context.allocator) == .None, "cap init")
		defer destroy(&o)
		tk, _ := begin(&o, req)
		err := finish(&o, tk, inp, {}, context.temp_allocator)
		testing.expect(t, err == .LimitExceeded, "cap+1 events rejected")
		_, verr := view(&o)
		testing.expect(t, verr == .NoSnapshot, "cap+1 no snapshot")
		tk2, _ := begin(&o, req)
		testing.expect(t, finish(&o, tk2, []Input{fresh_input("m1", 1, 1, now, evs[:2])}, {}, context.temp_allocator) == .None, "cap events succeed")
	}
	// (e) Begin stepping: owner-allocator failures through the whole clone
	// path (rate validation indices/sort plus clone_request copies) must
	// return AllocationFailure, keep the pending ticket and the published
	// view untouched, and leak nothing (bad-memory tracking).
	{
		fa := Fail_Alloc{backing = context.allocator, limit = 1 << 30}
		oa := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
		o: Owner
		testing.expect(t, init(&o, default_limits(), oa) == .None, "begin-step init")
		defer destroy(&o)
		tk, _ := begin(&o, req)
		testing.expect(t, finish(&o, tk, inp, {}, context.temp_allocator) == .None, "begin-step seed finish")
		seed := serial_of(&o)
		seed_view, _ := view(&o)
		seed_tot := seed_view.selected.totals
		failures := 0
		succeeded := false
		for limit in 0 ..< 600 {
			fa.limit = 1 << 30
			fa.calls = 0
			tk_a, aerr := begin(&o, req)
			testing.expect(t, aerr == .None, "begin-step pending begin")
			pend_a := o.pending_serial
			fa.calls = 0
			fa.limit = limit
			_, berr := begin(&o, req)
			fa.limit = 1 << 30
			if berr == .None {
				// Supersession succeeded normally: A is now stale.
				testing.expect(t, finish(&o, tk_a, inp, {}, context.temp_allocator) == .StaleTicket, "begin-step superseded is stale")
				succeeded = true
				break
			}
			failures += 1
			testing.expect(t, berr == .AllocationFailure, "begin-step failure kind")
			testing.expect(t, o.has_pending && o.pending_serial == pend_a, "begin-step pending preserved")
			got, _ := view(&o)
			testing.expect(t, got.serial == seed && got.selected.totals == seed_tot, "begin-step view preserved")
		}
		testing.expect(t, succeeded && failures > 0, "begin-step eventually succeeds after failures")
	}
}

// ----- Latest test-stage folded probes (ts5, fresh oracle values) -----

@(test)
test_ts5_pricing_fresh_oracle :: proc(t: ^testing.T) {
	// Mixed lanes, fresh tokens: in77777@1, out88888@2, read99999@0.5,
	// creation30000 five20000(oneh7000 => five lane 23000@1.25), oneh7000@2
	// Python Fraction: 139321/400000 = 0.3483025
	p, e := price_event(.Claude, "m", 0, 77777, 88888, 30000, 99999, 20000, 7000, custom_book(), context.temp_allocator)
	testing.expect(t, e == .None && !p.unpriced && !p.invalid_split, "ts5 mixed priced")
	dec_eq(t, p.cost, "0.3483025", "ts5 mixed cost")

	// Upper tier fresh: 412345 = 200000@1 + 212345@2 per M => 0.62469
	up_book := RateBook{revision = 1, entries = []RateEntry{
		{model = "u", input = 1_000_000, has_upper_input = true, upper_input = 2_000_000},
	}}
	pu, _ := price_event(.Codex, "u", 0, 412345, 0, 0, 0, 0, 0, up_book, context.temp_allocator)
	dec_eq(t, pu.cost, "0.62469", "ts5 upper 412345")

	// Nearest-even fresh ties/non-ties.
	cases := [][2]u128{{1250, 12}, {1350, 14}, {1450, 14}, {1550, 16}, {2450, 24}, {2550, 26}, {1049, 10}, {1051, 11}}
	for c in cases {
		q, ok := round_half_even_100(c[0])
		testing.expect(t, ok && q == c[1], "ts5 round")
	}

	// Ratio reduction fresh (Python gcd).
	n1, d1 := ratio_reduce(123456, 789)
	testing.expect(t, n1 == 41152 && d1 == 263, "ts5 ratio 123456/789")
	n2, d2 := ratio_reduce(720720, 144144)
	testing.expect(t, n2 == 5 && d2 == 1, "ts5 ratio 720720/144144")

	// decimal_to_pico: negative rejected (N1), >12 frac digits rejected, 2.5 exact.
	neg, _ := W.decimal_parse("-0.5")
	_, ok_neg := decimal_to_pico(neg)
	testing.expect(t, !ok_neg, "ts5 negative decimal rejected")
	fine, _ := W.decimal_parse("1.2345678901234")
	_, ok_fine := decimal_to_pico(fine)
	testing.expect(t, !ok_fine, "ts5 scale13 rejected")
	v25, _ := W.decimal_parse("2.5")
	pico, ok25 := decimal_to_pico(v25)
	testing.expect(t, ok25 && pico == u128(2_500_000_000_000), "ts5 2.5 pico")

	// Invalid-split boundary fresh: 500+499==999 valid, 501+499>999 invalid.
	pv, _ := price_event(.Claude, "m", 0, 0, 0, 999, 0, 500, 499, custom_book(), context.temp_allocator)
	testing.expect(t, !pv.unpriced && !pv.invalid_split, "ts5 split==creation valid")
	pi, _ := price_event(.Claude, "m", 0, 0, 0, 999, 0, 501, 499, custom_book(), context.temp_allocator)
	testing.expect(t, pi.unpriced && pi.invalid_split, "ts5 split>creation invalid")
}

@(test)
test_ts5_budget_and_correction_fresh :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600 // Jan2 12:00Z, active daily starts Jan2 00:00Z
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	cap2, _ := W.decimal_parse("2")
	req.has_budget = true
	req.budget = cap2
	// Spend in active cycle: in311111@1/M + out123456@2/M = 0.558023.
	// Plus one unpriced event (unknown model) in same cycle.
	evs := []S.Event{
		ev(.Claude, now - 3600, "s", "r1", "", "m", 311111, 123456, 0, 0, 0, 0),
		ev(.Claude, now - 1800, "s", "r2", "", "nope-xyz-999", 1000, 0, 0, 0, 0, 0),
	}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "ts5 begin")
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "ts5 finish")
	v, _ := view(&o)
	dec_eq(t, v.budget.spent, "0.558023", "ts5 budget spent")
	testing.expect(t, v.budget.has_pct && v.budget.pct_num == 558023 && v.budget.pct_den == 20000, "ts5 pct 558023/20000")
	testing.expect(t, v.budget.has_visual && v.budget.visual_num == 558023 && v.budget.visual_den == 2000000, "ts5 visual")
	testing.expect(t, v.budget.quality == .Partial, "ts5 budget quality partial (unpriced)")
	testing.expect(t, v.budget.quality == v.active.cost_quality, "ts5 budget quality mirrors cost quality")
	dec_eq(t, v.budget.remaining, "1.441977", "ts5 remaining")
	testing.expect(t, v.budget.has_overage, "ts5 has_overage flag present")
	dec_eq(t, v.budget.overage, "0", "ts5 overage zero under cap")

	// Correction: same scan corrected down (gen2, only 250k input @m = $0.25,
	// unpriced event gone). Totals must shrink and equal a cold owner.
	evs2 := []S.Event{ev(.Claude, now - 3600, "s", "r1", "", "m", 250000, 0, 0, 0, 0, 0)}
	tk2, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk2, []Input{fresh_input("m1", 1, 2, now, evs2)}, {}, context.temp_allocator) == .None, "ts5 correction finish")
	v2, _ := view(&o)
	dec_eq(t, v2.active.totals.cost, "0.25", "ts5 corrected cost")
	testing.expect_value(t, v2.active.totals.events, u64(1))
	testing.expect(t, v2.budget.quality == .Exact, "ts5 corrected quality exact")

	o2 := setup_owner(t)
	defer destroy(&o2)
	tkc, _ := begin(&o2, req)
	testing.expect(t, finish(&o2, tkc, []Input{fresh_input("m1", 1, 9, now, evs2)}, {}, context.temp_allocator) == .None, "ts5 cold finish")
	vc, _ := view(&o2)
	dec_eq(t, vc.active.totals.cost, "0.25", "ts5 cold cost equals corrected")
	testing.expect_value(t, vc.active.totals.events, u64(1))
	testing.expect_value(t, vc.active.totals.input, u64(250000))
}

// ----- Test-stage 6 folded probes (ts6, fresh Python-Fraction oracles) -----
// Expected values computed independently outside Odin. One initial probe
// expectation was wrong (Missing inputs must carry generation 0 per the
// build validation; the probe, not production code, was corrected).

@(test)
test_ts6_pricing_fresh_oracle :: proc(t: ^testing.T) {
	// A mixed: in123457@1 out654321@2 read222222@0.5 creation40000
	// five11111@1.25 oneh22222@2 rem6667@1.25  => 1.6098765
	p, e := price_event(.Claude, "m", 0, 123457, 654321, 40000, 222222, 11111, 22222, custom_book(), context.temp_allocator)
	testing.expect(t, e == .None && !p.unpriced && !p.invalid_split, "ts6 A priced")
	dec_eq(t, p.cost, "1.6098765", "ts6 A mixed")

	// B upper input fresh: 350000 = 200000@1 + 150000@2.5 => 0.575
	up := RateBook{revision = 1, entries = []RateEntry{
		{model = "u2", input = 1_000_000, has_upper_input = true, upper_input = 2_500_000},
	}}
	pu, _ := price_event(.Codex, "u2", 0, 350000, 0, 0, 0, 0, 0, up, context.temp_allocator)
	dec_eq(t, pu.cost, "0.575", "ts6 B upper")

	// C family fallback fresh: claude-opus-9x not in table => $5/$25 estimated
	// 200000 in => $1, 100000 out => $2.5, total $3.5
	pf, _ := price_event(.Claude, "claude-opus-9x", 0, 200000, 100000, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, !pf.unpriced && pf.estimated, "ts6 C family estimated")
	dec_eq(t, pf.cost, "3.5", "ts6 C family cost")

	// D Antigravity argon cutoff 1796083200: 1M input => $2 before, $4 at/after
	pa, _ := price_event(.Antigravity, "gemini-4-argon", 1796083199, 1000000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, pa.cost, "2", "ts6 D agy before cutoff")
	pb, _ := price_event(.Antigravity, "gemini-4-argon", 1796083200, 1000000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	dec_eq(t, pb.cost, "4", "ts6 D agy at cutoff")
	// Same model from Claude source: schedule must not apply; argon in fallback? gemini-4-neon only, argon unpriced
	pc, _ := price_event(.Claude, "gemini-4-argon", 1796083200, 1000000, 0, 0, 0, 0, 0, RateBook{revision = 1}, context.temp_allocator)
	testing.expect(t, pc.unpriced, "ts6 D argon claude unpriced")

	// E nearest-even fresh ties
	cases := [][2]u128{{650, 6}, {750, 8}, {850, 8}, {950, 10}, {1050, 10}, {1150, 12}}
	for c in cases {
		q, ok := round_half_even_100(c[0])
		testing.expect(t, ok && q == c[1], "ts6 E round")
	}

	// F ratio fresh: coprime passthrough and exact 3/1
	n1, d1 := ratio_reduce(1234567, 765432)
	testing.expect(t, n1 == 1234567 && d1 == 765432, "ts6 F coprime")
	n2, d2 := ratio_reduce(999999, 333333)
	testing.expect(t, n2 == 3 && d2 == 1, "ts6 F 3/1")

	// G prefixed reserved bare name: x/<synthetic> unpriced even with override
	ob := RateBook{revision = 1, entries = []RateEntry{{model = "x/<synthetic>", input = 1_000_000}}}
	pg, _ := price_event(.Claude, "x/<synthetic>", 0, 100000, 0, 0, 0, 0, 0, ob, context.temp_allocator)
	testing.expect(t, pg.unpriced, "ts6 G prefixed reserved angle")
	ph, _ := price_event(.Claude, "UNKNOWN", 0, 100000, 0, 0, 0, 0, 0, ob, context.temp_allocator)
	testing.expect(t, ph.unpriced, "ts6 G uppercase UNKNOWN reserved")
}

@(test)
test_ts6_fencing_and_nodata_preserves :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	evs := []S.Event{ev(.Claude, now - 3600, "s", "r1", "", "m", 100000, 0, 0, 0, 0, 0)}

	// Supersede: begin A, begin B, finish A stale, finish B ok
	tk_a, _ := begin(&o, req)
	tk_b, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk_a, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .StaleTicket, "ts6 superseded stale")
	testing.expect(t, finish(&o, tk_b, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "ts6 current publishes")
	v1, _ := view(&o)
	serial1 := v1.serial

	// Cancel fencing: begin C, cancel C, finish C stale, view preserved
	tk_c, _ := begin(&o, req)
	testing.expect(t, cancel(&o, tk_c) == .None, "ts6 cancel ok")
	testing.expect(t, finish(&o, tk_c, []Input{fresh_input("m1", 1, 2, now, evs)}, {}, context.temp_allocator) == .StaleTicket, "ts6 cancelled stale")
	v2, _ := view(&o)
	testing.expect(t, v2.serial == serial1, "ts6 view preserved after cancel-finish")

	// Fresh generation with regressing observed_through rejected (InvalidInput), view preserved
	tk_d, _ := begin(&o, req)
	bad := fresh_input("m1", 1, 2, now - 7200, evs)
	testing.expect(t, finish(&o, tk_d, []Input{bad}, {}, context.temp_allocator) == .InvalidInput, "ts6 fresh regress rejected")
	v3, _ := view(&o)
	testing.expect(t, v3.serial == serial1, "ts6 view preserved after regress")

	// Equal generation different observed_through rejected
	tk_e, _ := begin(&o, req)
	eq := fresh_input("m1", 1, 1, now + 3600, evs)
	testing.expect(t, finish(&o, tk_e, []Input{eq}, {}, context.temp_allocator) == .InvalidInput, "ts6 equal-gen diff-obs rejected")

	// Missing carrying a generation is malformed shape -> InvalidInput
	tk_f0, _ := begin(&o, req)
	bad_missing := Input{machine = "m1", epoch = 1, status = .Missing, view = S.View{generation = 5}}
	testing.expect(t, finish(&o, tk_f0, []Input{bad_missing}, {}, context.temp_allocator) == .InvalidInput, "ts6 missing-with-gen rejected")

	// NoData preserves prior view: all required Missing on Current
	tk_f, _ := begin(&o, req)
	missing := Input{machine = "m1", epoch = 1, status = .Missing}
	testing.expect(t, finish(&o, tk_f, []Input{missing}, {}, context.temp_allocator) == .NoData, "ts6 nodata")
	v4, _ := view(&o)
	testing.expect(t, v4.serial == serial1, "ts6 view preserved after NoData")
}

@(test)
test_ts6_budget_fresh_exact :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	cap4, _ := W.decimal_parse("4")
	req.has_budget = true
	req.budget = cap4
	// spend 905000 in @ $1/M = $0.905, cap $4 => pct 181/8, visual 181/800, remaining 3.095
	evs := []S.Event{ev(.Claude, now - 3600, "s", "r1", "", "m", 905000, 0, 0, 0, 0, 0)}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "ts6 budget begin")
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "ts6 budget finish")
	v, _ := view(&o)
	dec_eq(t, v.budget.spent, "0.905", "ts6 budget spent")
	testing.expect(t, v.budget.has_pct && v.budget.pct_num == 181 && v.budget.pct_den == 8, "ts6 pct 181/8")
	testing.expect(t, v.budget.has_visual && v.budget.visual_num == 181 && v.budget.visual_den == 800, "ts6 visual 181/800")
	testing.expect(t, v.budget.quality == .Exact, "ts6 budget exact")
	dec_eq(t, v.budget.remaining, "3.095", "ts6 remaining")
	dec_eq(t, v.budget.overage, "0", "ts6 overage zero")
}

// ----- Review B1/B2/B3 regressions -----

@(private)
Poison_Alloc :: struct {
	backing: mem.Allocator,
}

@(private)
poison_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	p := cast(^Poison_Alloc)data
	if mode == .Free && old_memory != nil && old_size > 0 {
		mem.set(old_memory, u8(0xCD), old_size)
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_b1_tracked_poison_and_default_scratch_no_uaf :: proc(t: ^testing.T) {
	// price_event must not use book/fallback indices after freeing them.
	book := custom_book()
	p_tracked, e1 := price_event(.Claude, "m", 1000, 1_000_000, 0, 0, 0, 0, 0, book, context.allocator)
	p_default, e2 := price_event(.Claude, "m", 1000, 1_000_000, 0, 0, 0, 0, 0, book, {})
	poison := Poison_Alloc{backing = context.allocator}
	poison_a := mem.Allocator{procedure = poison_alloc_proc, data = &poison}
	p_poison, e3 := price_event(.Claude, "m", 1000, 1_000_000, 0, 0, 0, 0, 0, book, poison_a)
	p_fallback, e4 := price_event(.Claude, "claude-sonnet-4", 1000, 1_000_000, 0, 0, 0, 0, 0, RateBook{revision = 1}, poison_a)
	testing.expect(t, e1 == .None && e2 == .None && e3 == .None && e4 == .None, "b1 price errs")
	testing.expect(t, p_tracked.cost == p_default.cost && p_default.cost == p_poison.cost, "b1 price costs equal across scratch kinds")
	testing.expect(t, !p_poison.unpriced && !p_fallback.unpriced, "b1 priced not unpriced")
	dec_eq(t, p_poison.cost, "1", "b1 poison cost")

	// Multi-machine finish: hist_w must stay alive across both machines'
	// W calls under tracked, default, and free-poisoning scratch.
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1", "m2"})
	req.rates = custom_book()
	evs1 := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "", "m", 100, 10, 0, 0, 0, 0)}
	evs2 := []S.Event{ev(.Codex, jan1 + 7200, "s", "r2", "", "m", 200, 20, 0, 0, 0, 0)}
	scratches := []mem.Allocator{context.allocator, {}, poison_a}
	for gen in 1 ..= 3 {
		inp := []Input{fresh_input("m1", 1, u64(gen), now, evs1), fresh_input("m2", 1, u64(gen), now, evs2)}
		tk, berr := begin(&o, req)
		testing.expect(t, berr == .None, "b1 begin")
		ferr := finish(&o, tk, inp, {}, scratches[gen - 1])
		testing.expect(t, ferr == .None, "b1 finish under tracked/default/poison scratch")
		v, _ := view(&o)
		testing.expect_value(t, v.selected.totals.input, u64(300))
		testing.expect(t, len(v.blocks) >= 2, "b1 blocks from both machines")
	}
}

@(test)
test_b2_interior_offset_hole_rejected :: proc(t: ^testing.T) {
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 1)
	hoffs := []W.OffsetSegment{
		{start = {secs = jan1}, end = {secs = jan1 + 10 * 3600}},
		{start = {secs = jan1 + 14 * 3600}, end = {secs = jan1 + 86400}},
	}
	now := jan1 + 8 * 3600
	{
		o := setup_owner(t)
		defer destroy(&o)
		req := base_request(days, hoffs, W.Instant{secs = now}, {"m1"})
		_, berr := begin(&o, req)
		testing.expect(t, berr == .InvalidCalendar, "b2 interior hole rejected")
	}
	{
		o := setup_owner(t)
		defer destroy(&o)
		coffs := []W.OffsetSegment{
			{start = {secs = jan1}, end = {secs = jan1 + 10 * 3600}},
			{start = {secs = jan1 + 10 * 3600}, end = {secs = jan1 + 86400}},
		}
		req := base_request(days, coffs, W.Instant{secs = now}, {"m1"})
		_, berr := begin(&o, req)
		testing.expect(t, berr == .None, "b2 contiguous offsets accepted")
	}
}

@(test)
test_b3_equal_gen_after_historical_stale :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	tk1, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk1, []Input{fresh_input("m1", 1, 1, now, nil)}, {}, context.allocator) == .None, "b3 fresh gen1")
	req_h := req
	req_h.disposition = .Historical
	tk2, _ := begin(&o, req_h)
	testing.expect(t, finish(&o, tk2, []Input{stale_input("m1", 1, 2, now - 3600, nil)}, {}, context.allocator) == .None, "b3 historical stale gen2 lower obs")
	// Equal gen 2 at the old Fresh cutoff (now) no longer matches the
	// mark's observed_through (now-3600): must be rejected.
	tk3, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk3, []Input{fresh_input("m1", 1, 2, now, nil)}, {}, context.allocator) == .InvalidInput, "b3 fresh gen2 at stale-observed rejected")
	// Equal gen 2 at the mark's actual observed_through is accepted.
	tk4, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk4, []Input{fresh_input("m1", 1, 2, now - 3600, nil)}, {}, context.allocator) == .None, "b3 fresh gen2 at mark observed accepted")
}

@(test)
test_b3_block_carries_incomplete_coverage_reason :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 2 * 86400 + 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	req.rates = custom_book()
	evs := []S.Event{ev(.Claude, jan1 + 3600, "s", "r1", "", "m", 10, 0, 0, 0, 0, 0)}
	tk, _ := begin(&o, req)
	testing.expect(t, finish(&o, tk, []Input{fresh_input("m1", 1, 1, jan1 + 86400, evs)}, {}, context.allocator) == .None, "b3 block finish")
	v, _ := view(&o)
	testing.expect(t, v.selected.quality == .Partial, "b3 selected partial")
	testing.expect(t, (v.selected.reasons & Reason_IncompleteCoverage) != 0, "b3 selected incomplete")
	testing.expect(t, len(v.blocks) >= 1, "b3 block present")
	if len(v.blocks) >= 1 {
		testing.expect(t, v.blocks[0].quality == .Partial, "b3 block downgraded partial")
		testing.expect(t, (v.blocks[0].reasons & Reason_IncompleteCoverage) != 0, "b3 block carries incomplete reason")
	}
}


// ---- odin-audit-resolution additions ----

@(test)
test_fallback_table_sorted_and_current_models :: proc(t: ^testing.T) {
	for i in 1 ..< len(fallback_data) {
		testing.expect(t, fallback_data[i - 1].model < fallback_data[i].model, "fallback_data strictly byte-sorted")
	}
	empty := RateBook{revision = 1}
	for m in ([]string{"claude-opus-5-6", "claude-sonnet-5-6", "claude-3-5-sonnet-20241022", "Claude-Opus-5-6"}) {
		p, e := price_event(.Claude, m, 0, 1000, 0, 0, 0, 0, 0, empty, context.temp_allocator)
		testing.expect(t, e == .None && !p.unpriced && !p.estimated && p.cost.mag != 0, "current model priced exactly")
	}
}

@(test)
test_zero_token_events_are_exact_zero :: proc(t: ^testing.T) {
	empty := RateBook{revision = 1}
	for m in ([]string{"<synthetic>", "unknown", "no-such-model", "claude-sonnet-4"}) {
		p, e := price_event(.Claude, m, 0, 0, 0, 0, 0, 0, 0, empty, context.temp_allocator)
		testing.expect(t, e == .None && !p.unpriced && !p.estimated && p.cost.mag == 0, "all-zero tokens exact $0")
	}
	p, _ := price_event(.Claude, "<synthetic>", 0, 10, 0, 0, 0, 0, 0, empty, context.temp_allocator)
	testing.expect(t, p.unpriced, "non-zero synthetic stays unpriced")
	p2, _ := price_event(.Claude, "<synthetic>", 0, 0, 0, 0, 1, 0, 0, empty, context.temp_allocator)
	testing.expect(t, p2.unpriced, "read-only synthetic stays unpriced")
}

@(test)
test_calendar_gap_with_segment_beyond_table_rejected :: proc(t: ^testing.T) {
	o := setup_owner(t)
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	full := utc_offsets(days)
	req := base_request(days, full, W.Instant{secs = jan1 + 36 * 3600}, {"m1"})
	// Segment 0 covers only day 0; segment 1 starts past table_end.
	last_end := days[len(days) - 1].end
	segs := []W.OffsetSegment{
		{start = days[0].start, end = days[0].end, offset_seconds = 0},
		{start = W.Instant{secs = last_end.secs + 3600}, end = W.Instant{secs = last_end.secs + 7200}, offset_seconds = 0},
	}
	req.offsets = segs
	_, err := begin(&o, req)
	testing.expect(t, err == .InvalidCalendar, "gap before beyond-table segment rejected")
}

@(test)
test_max_scratch_bytes_enforced :: proc(t: ^testing.T) {
	lim := default_limits()
	lim.max_scratch_bytes = 16 * 1024
	o: Owner
	testing.expect(t, init(&o, lim, context.allocator) == .None, "init")
	defer destroy(&o)
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	evs := make([]S.Event, 600, context.temp_allocator)
	for i in 0 ..< len(evs) {
		evs[i] = ev(.Claude, jan1 + 3600 + i64(i), "s", fmt_int(i), "", "claude-sonnet-4", 10, 1, 0, 0, 0, 0)
	}
	tk, berr := begin(&o, req)
	testing.expect(t, berr == .None, "begin")
	ferr := finish(&o, tk, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.allocator)
	testing.expect(t, ferr == .LimitExceeded, "tight scratch -> LimitExceeded")
	_, verr := view(&o)
	testing.expect(t, verr == .NoSnapshot, "nothing published")

	// The same batch succeeds under a roomy budget.
	o2 := setup_owner(t)
	defer destroy(&o2)
	tk2, _ := begin(&o2, req)
	testing.expect(t, finish(&o2, tk2, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.allocator) == .None, "roomy scratch ok")
}

@(test)
test_section_mask_daily_only_matches_full :: proc(t: ^testing.T) {
	days := utc_days(t, W.Date{year = 2024, month = 1, day = 1}, 3)
	offs := utc_offsets(days)
	now := jan1 + 36 * 3600
	evs := []S.Event{
		ev(.Claude, jan1 + 3600, "s1", "r1", "", "claude-sonnet-4", 100, 10, 0, 0, 0, 0),
		ev(.Claude, jan1 + 7200, "s2", "r2", "", "claude-opus-4", 50, 5, 0, 0, 0, 0),
	}
	req := base_request(days, offs, W.Instant{secs = now}, {"m1"})
	of := setup_owner(t)
	defer destroy(&of)
	tf, _ := begin(&of, req)
	testing.expect(t, finish(&of, tf, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "full")
	vf, _ := view(&of)
	req.sections = {.Daily}
	od := setup_owner(t)
	defer destroy(&od)
	td, _ := begin(&od, req)
	testing.expect(t, finish(&od, td, []Input{fresh_input("m1", 1, 1, now, evs)}, {}, context.temp_allocator) == .None, "daily")
	vd, _ := view(&od)
	testing.expect(t, len(vf.daily) > 0 && len(vf.sessions) > 0 && len(vf.hourly) > 0, "full has sections")
	testing.expect_value(t, len(vd.daily), len(vf.daily))
	for r, i in vf.daily {
		testing.expect(t, r.date == vd.daily[i].date && r.model == vd.daily[i].model && r.totals == vd.daily[i].totals, "daily rows identical")
	}
	testing.expect(t, vd.selected.totals == vf.selected.totals && vd.active.totals == vf.active.totals, "totals identical")
	testing.expect(t, len(vd.sessions) == 0 && len(vd.hourly) == 0 && len(vd.six_hour) == 0 && len(vd.blocks) == 0, "excluded sections empty")
	testing.expect(t, len(vd.selected.details) == 0, "details excluded")
}
