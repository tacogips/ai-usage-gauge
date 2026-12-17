package main

// Latency and peak-allocation measurement for odin/usage_snapshot
// (design.md S-Failure order / Integration: cold versus unchanged/append
// latency at 1k, 10k and the 65536-event cap, recording toolchain and
// corpus shape). Pure compute over synthetic in-memory events; the
// monotonic tick timer is only used to measure durations. Every cell is
// verified against totals computed independently from the generated
// slices before it is reported: any mismatch exits nonzero. One JSON
// object per line goes to stdout.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:time"
import snap ".."
import S "../../usage_sources"
import W "../windows"

JAN1 :: i64(1704067200) // 2024-01-01T00:00:00Z
DAYS :: 8
SIZES :: [3]int{1000, 10_000, 65_536}

Counter :: struct {
	track: mem.Tracking_Allocator,
}

counter_alloc :: proc(c: ^Counter) -> mem.Allocator {
	mem.tracking_allocator_init(&c.track, context.allocator)
	return mem.tracking_allocator(&c.track)
}

fail :: proc(msg: string) {
	fmt.eprintln("bench: FAIL", msg)
	os.exit(1)
}

expect :: proc(cond: bool, msg: string) {
	if !cond { fail(msg) }
}

make_days :: proc(a: mem.Allocator) -> []W.DayBoundary {
	days := make([]W.DayBoundary, DAYS, a)
	base := W.date_ordinal(W.Date{year = 2024, month = 1, day = 1})
	for i in 0 ..< DAYS {
		days[i] = W.DayBoundary{
			date = W.date_from_ordinal(base + i64(i)),
			start = W.Instant{secs = (base + i64(i)) * 86400},
			end = W.Instant{secs = (base + i64(i) + 1) * 86400},
		}
	}
	return days
}

make_events :: proc(a: mem.Allocator, n: int, now: i64, dense: bool) -> ([]S.Event, u64) {
	events := make([]S.Event, n, a)
	sum: u64
	span := now - JAN1 - 3600
	for i in 0 ..< n {
		src := S.Source.Claude
		if i % 3 == 1 { src = .Codex }
		if i % 3 == 2 { src = .Antigravity }
		inp := u64(100 + i % 97)
		sum += inp
		secs := JAN1 + i64(i) * 37 % span
		sess := fmt.aprintf("sess%d", i / 10, allocator = a)
		if dense {
			// One session, one hour: partition row counts stay minimal,
			// isolating per-event cost from per-row cost.
			secs = JAN1 + i64(i % 3600)
			sess = "sess0"
		}
		events[i] = S.Event{
			source = src,
			timestamp = S.Instant{secs = secs},
			session_id = sess,
			request_id = fmt.aprintf("req%d", i, allocator = a),
			model = "m",
			input_tokens = inp,
			output_tokens = u64(i % 13),
		}
	}
	return events, sum
}

measure :: proc(
	name: string, size: int, phase: string,
	o: ^snap.Owner, req: snap.Request, inp: []snap.Input,
	want_events, want_input: u64, counter: ^Counter, scratch: mem.Allocator,
) {
	counter.track.peak_memory_allocated = 0
	// Fresh scratch arena per phase: arena deletes do not reclaim space,
	// so a shared arena would exhaust across phases at the event cap.
	arena_data := make([]byte, 512 * 1024 * 1024)
	defer delete(arena_data)
	arena := mem.Arena{data = arena_data}
	phase_scratch := mem.arena_allocator(&arena)
	_ = scratch
	tk, berr := snap.begin(o, req)
	expect(berr == .None, "begin")
	start := time.tick_now()
	ferr := snap.finish(o, tk, inp, {}, phase_scratch)
	ns := i64(time.tick_diff(start, time.tick_now()))
	if ferr != .None {
		fmt.eprintfln("bench: FAIL finish err=%v size=%d phase=%s", ferr, size, phase)
		os.exit(1)
	}
	v, verr := snap.view(o)
	expect(verr == .None, "view")
	expect(v.selected.totals.events == want_events, "events total")
	expect(v.selected.totals.input == want_input, "input total")
	expect(v.selected.quality == .Exact, "exact quality")
	fmt.printfln(
		"{{\"size\":%d,\"phase\":\"%s\",\"ns\":%d,\"peak_bytes\":%d,\"events\":%d,\"input\":%d}}",
		size, phase, ns, counter.track.peak_memory_allocated, v.selected.totals.events, v.selected.totals.input,
	)
	_ = name
}

main :: proc() {
	arena_data := make([]byte, 64 * 1024 * 1024)
	arena := mem.Arena{data = arena_data}
	arena_alloc := mem.arena_allocator(&arena)

	counter: Counter
	counting := counter_alloc(&counter)

	days := make_days(arena_alloc)
	offs := make([]W.OffsetSegment, 1, arena_alloc)
	offs[0] = W.OffsetSegment{start = days[0].start, end = days[DAYS - 1].end}
	now := JAN1 + 7 * 86400

	entries := make([]snap.RateEntry, 1, arena_alloc)
	entries[0] = snap.RateEntry{
		model = "m", input = 1_000_000, output = 2_000_000,
		has_read = true, read = 500_000,
	}

	req := snap.Request{
		now = W.Instant{secs = now},
		cycle = W.Cycle{kind = .Daily},
		sel_start = days[0].start,
		sel_end = days[DAYS - 1].end,
		zone_id = "UTC",
		days = days,
		offsets = offs,
		rates = snap.RateBook{revision = 1, entries = entries},
		bindings = []snap.Binding{
			{
				machine = "m1", epoch = 1, sources_mask = snap.SRC_ALL,
				coverage = S.Coverage{zone_id = "UTC"},
			},
		},
	}

	sizes := SIZES
	for size in sizes {
		// Fresh arena per size: event slices plus per-event identity
		// strings for the 65536-event cap must not exhaust a shared arena.
		size_arena_data := make([]byte, 256 * 1024 * 1024)
		size_arena := mem.Arena{data = size_arena_data}
		size_alloc := mem.arena_allocator(&size_arena)
		dense := os.get_env_alloc("BENCH_SHAPE", context.temp_allocator) == "dense"
		events, sum := make_events(size_alloc, size, now, dense)
		o: snap.Owner
		expect(snap.init(&o, snap.default_limits(), counting) == .None, "init")

		inp1 := []snap.Input{
			{machine = "m1", epoch = 1, status = .Fresh, observed_through = S.Instant{secs = now}, has_observed = true, view = S.View{generation = 1, events = events}},
		}
		measure("cold", size, "cold", &o, req, inp1, u64(size), sum, &counter, size_alloc)

		// Unchanged requery: generation advances, cutoff identical.
		inp2 := []snap.Input{
			{machine = "m1", epoch = 1, status = .Fresh, observed_through = S.Instant{secs = now}, has_observed = true, view = S.View{generation = 2, events = events}},
		}
		measure("unchanged", size, "unchanged", &o, req, inp2, u64(size), sum, &counter, size_alloc)

		// Append: one extra event (replacement views are rebuilt whole).
		// At the 65536-event cap the appended view drops the last generated
		// event so the total stays within max_events (cap+1 must fail with
		// LimitExceeded, which the capacity tests already cover).
		base_n := size
		base_sum := sum
		if size == 65_536 {
			base_n = size - 1
			base_sum = sum - events[size - 1].input_tokens
		}
		appended := make([]S.Event, base_n + 1, size_alloc)
		expect(len(appended) == base_n + 1, "appended slice")
		copy(appended, events[:base_n])
		appended[base_n] = S.Event{
			source = .Claude,
			timestamp = S.Instant{secs = now - 60},
			session_id = "sess-append",
			request_id = "req-append",
			model = "m",
			input_tokens = 7,
		}
		inp3 := []snap.Input{
			{machine = "m1", epoch = 1, status = .Fresh, observed_through = S.Instant{secs = now}, has_observed = true, view = S.View{generation = 3, events = appended}},
		}
		measure("append", size, "append", &o, req, inp3, u64(base_n + 1), base_sum + 7, &counter, size_alloc)

		// Optional repeat loop at the cap (BENCH_REPEAT) so external
		// profilers can attach; generations advance, cutoff identical.
		if size == 65_536 {
			repeat := 0
			if rv := os.get_env_alloc("BENCH_REPEAT", context.temp_allocator); len(rv) > 0 {
				if parsed, pok := strconv.parse_int(rv); pok {
					repeat = parsed
				}
			}
			for k in 0 ..< repeat {
				inp_rep := []snap.Input{
					{machine = "m1", epoch = 1, status = .Fresh, observed_through = S.Instant{secs = now}, has_observed = true, view = S.View{generation = u64(4 + k), events = events}},
				}
				measure("repeat", size, "repeat", &o, req, inp_rep, u64(size), sum, &counter, size_alloc)
			}
		}

		snap.destroy(&o)
	}
	fmt.eprintln("bench: ok")
}
