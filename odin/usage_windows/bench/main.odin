package main

// Synthetic benchmark matrix for odin/usage_windows (design.md, Ownership and
// measurement). Pure compute: no file, network, clock-of-day or environment
// access; the monotonic timer is only used to measure durations. Every cell
// is verified before it is reported:
//   * raw exact scans and scans over aggregated session rows must equal an
//     inline oracle (windows are 15-minute aligned so both agree exactly);
//   * sorted and shuffled orders of the same rows must give the same
//     aggregation digest.
// One JSON object per line goes to stdout. tools/bench.py adds build flags,
// hardware and the command, and writes the report next to the binary.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:time"
import uw "../../usage_windows"

SEED :: u64(20_261_215)
DAYS :: 14
MATRIX_SIZES :: [3]int{1000, 10_000, 100_000}

Rng :: struct {
	s: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.s = r.s * 6364136223846793005 + 1442695040888963407
	return r.s >> 33
}

Shape :: struct {
	name:   string,
	agents: int,
	models: int,
	dirs:   int,
}

names :: proc(prefix: string, n: int) -> []string {
	out := make([]string, n)
	for i in 0 ..< n {
		out[i] = fmt.aprintf("%s-%d", prefix, i)
	}
	return out
}

base_secs :: proc() -> i64 {
	return uw.date_ordinal(uw.Date{2026, 11, 1}) * 86_400
}

gen_events :: proc(n: int, shape: Shape, rng: ^Rng, agents, models, dirs: []string) -> []uw.PricedEvent {
	out := make([]uw.PricedEvent, n)
	for i in 0 ..< n {
		cost, _ := uw.decimal_make(u128(1 + rng_next(rng) % 1000), 2, false)
		ev := uw.PricedEvent {
			timestamp    = uw.Instant{secs = base_secs() + i64(rng_next(rng) % u64(DAYS * 86_400)), nanos = u32(rng_next(rng) % 1_000_000_000)},
			agent        = agents[int(rng_next(rng)) % shape.agents],
			model        = models[int(rng_next(rng)) % shape.models],
			session_id   = "s",
			input_tokens = rng_next(rng) % 1000,
			cost         = cost,
		}
		if rng_next(rng) % 8 != 0 {
			ev.directory = uw.some_string(dirs[int(rng_next(rng)) % shape.dirs])
		}
		out[i] = ev
	}
	return out
}

build_table :: proc() -> []uw.DayBoundary {
	days := make([]uw.DayBoundary, DAYS)
	first := uw.date_ordinal(uw.Date{2026, 11, 1})
	for i in 0 ..< DAYS {
		o := first + i64(i)
		days[i] = uw.DayBoundary {
			date  = uw.date_from_ordinal(o),
			start = uw.Instant{secs = o * 86_400},
			end   = uw.Instant{secs = (o + 1) * 86_400},
		}
	}
	return days
}

fnv_u64 :: proc(h: u64, v: u64) -> u64 {
	x := h
	for i in 0 ..< 8 {
		x = (x ~ ((v >> (u64(i) * 8)) & 0xFF)) * 1099511628211
	}
	return x
}

fnv_str :: proc(h: u64, s: string) -> u64 {
	x := fnv_u64(h, u64(len(s)))
	for i in 0 ..< len(s) {
		x = (x ~ u64(s[i])) * 1099511628211
	}
	return x
}

fnv_opt :: proc(h: u64, s: uw.OptString) -> u64 {
	x := fnv_u64(h, 1 if s.present else 0)
	if s.present {
		x = fnv_str(x, s.value)
	}
	return x
}

fnv_dec :: proc(h: u64, d: uw.Decimal) -> u64 {
	x := fnv_u64(h, u64(d.mag))
	x = fnv_u64(x, u64(d.mag >> 64))
	x = fnv_u64(x, u64(d.scale))
	return fnv_u64(x, 1 if d.neg else 0)
}

digest_aggregation :: proc(a: uw.Aggregation) -> u64 {
	h := u64(14695981039346656037)
	for r in a.daily {
		h = fnv_u64(h, u64(r.date.year))
		h = fnv_u64(h, u64(r.date.month) * 100 + u64(r.date.day))
		h = fnv_str(h, r.agent)
		h = fnv_str(h, r.model)
		h = fnv_dec(h, r.cost)
		h = fnv_u64(h, r.input_tokens)
		h = fnv_u64(h, r.total_tokens)
	}
	for r in a.sessions {
		h = fnv_u64(h, u64(r.timestamp.secs))
		h = fnv_str(h, r.agent)
		h = fnv_str(h, r.model)
		h = fnv_opt(h, r.directory)
		h = fnv_opt(h, r.effort)
		h = fnv_dec(h, r.cost)
		h = fnv_u64(h, r.input_tokens)
		h = fnv_u64(h, r.total_tokens)
	}
	return h
}

// Cost in whole cents; every benchmark cost has at most two decimals.
cents_of :: proc(d: uw.Decimal) -> u128 {
	v := d.mag
	for _ in 0 ..< 2 - int(d.scale) {
		v *= 10
	}
	return v
}

oracle_window :: proc(events: []uw.PricedEvent, lo, hi: i64) -> u128 {
	total: u128
	for e in events {
		if e.timestamp.secs >= lo && e.timestamp.secs < hi {
			total += cents_of(e.cost)
		}
	}
	return total
}

Window :: struct {
	lo: i64,
	hi: i64,
}

make_windows :: proc(count: int) -> []Window {
	out := make([]Window, count)
	for i in 0 ..< count {
		lo := base_secs() + 86_400 + i64(i) * 7200
		out[i] = Window{lo, lo + 5 * 86_400}
	}
	return out
}

median :: proc(xs: []i64) -> i64 {
	slice.sort(xs)
	return xs[len(xs) / 2]
}

Measure :: struct {
	median_ns: i64,
	allocs:    i64,
	peak:      i64,
}

report :: proc(n: int, shape: string, order: string, op: string, queries: int, m: Measure, result: u64) {
	fmt.printfln(
		`{{"rows":%d,"keys":"%s","order":"%s","op":"%s","queries":%d,"median_ns":%d,"allocations":%d,"peak_bytes":%d,"result":%d}}`,
		n, shape, order, op, queries, m.median_ns, m.allocs, m.peak, result,
	)
}

fail :: proc(msg: string, args: ..any) -> ! {
	fmt.eprintf("MISMATCH: ")
	fmt.eprintfln(msg, ..args)
	os.exit(1)
}

main :: proc() {
	sizes := MATRIX_SIZES
	shapes := [2]Shape{{"sparse", 50, 50, 2000}, {"dense", 2, 2, 2}}
	agents := names("agent", 50)
	models := names("model", 50)
	dirs := names("dir", 2000)
	days := build_table()
	table := uw.DayTable{days}
	fmt.printfln(`{{"seed":%d,"days":%d}}`, SEED, DAYS)

	for n in sizes {
		reps := 5 if n < 100_000 else 3
		for shape in shapes {
			rng := Rng{s = SEED + u64(n)}
			sorted := gen_events(n, shape, &rng, agents, models, dirs)
			slice.sort_by(sorted, proc(a, b: uw.PricedEvent) -> bool {
				return uw.instant_less(a.timestamp, b.timestamp)
			})
			shuffled := slice.clone(sorted)
			for i := n - 1; i > 0; i -= 1 {
				j := int(rng_next(&rng) % u64(i + 1))
				shuffled[i], shuffled[j] = shuffled[j], shuffled[i]
			}

			reference_digest: u64
			for order_i in 0 ..< 2 {
				order := "sorted" if order_i == 0 else "shuffled"
				events := sorted if order_i == 0 else shuffled

				// Setup: build both projections (the grouped index).
				times := make([]i64, reps)
				for r in 0 ..< reps {
					t0 := time.tick_now()
					timed, terr := uw.aggregate_events(events, table)
					t1 := time.tick_now()
					if terr != .None {
						fail("aggregate_events failed: %v", terr)
					}
					times[r] = time.duration_nanoseconds(time.tick_diff(t0, t1))
					uw.aggregation_destroy(&timed)
				}
				track: mem.Tracking_Allocator
				mem.tracking_allocator_init(&track, context.allocator)
				tracked := mem.tracking_allocator(&track)
				agg, aerr := uw.aggregate_events(events, table, tracked, tracked)
				if aerr != .None {
					fail("tracked aggregate_events failed: %v", aerr)
				}
				digest := digest_aggregation(agg)
				if order_i == 0 {
					reference_digest = digest
				} else if digest != reference_digest {
					fail("aggregation digest differs between sorted and shuffled rows (%d rows, %s)", n, shape.name)
				}
				report(
					n, shape.name, order, "setup_aggregate", 0,
					Measure{median(times), track.total_allocation_count, track.peak_memory_allocated}, digest,
				)
				uw.aggregation_destroy(&agg)
				mem.tracking_allocator_destroy(&track)
				delete(times)

				// Queries over the raw rows and over the aggregated sessions.
				session_agg, serr := uw.aggregate_events(events, table)
				if serr != .None {
					fail("aggregate_events failed: %v", serr)
				}
				for count in ([2]int{1, 100}) {
					windows := make_windows(count)
					want: u128
					for w in windows {
						want += oracle_window(events, w.lo, w.hi)
					}
					for op_i in 0 ..< 2 {
						op := "scan_raw" if op_i == 0 else "scan_sessions"
						run :: proc(op_i: int, events: []uw.PricedEvent, sessions: []uw.SessionRecord, windows: []Window, al: mem.Allocator) -> u128 {
							total: u128
							for w in windows {
								lo := uw.Instant{secs = w.lo}
								hi := uw.Instant{secs = w.hi}
								d: uw.Decimal
								err: uw.Error
								if op_i == 0 {
									d, err = uw.exact_event_cost(events, lo, hi, nil, al)
								} else {
									d, err = uw.exact_session_cost(sessions, lo, hi, nil, al)
								}
								if err != .None {
									fail("scan failed: %v", err)
								}
								total += cents_of(d)
							}
							return total
						}
						qtimes := make([]i64, reps)
						for r in 0 ..< reps {
							t0 := time.tick_now()
							timed_total := run(op_i, events, session_agg.sessions, windows, context.allocator)
							t1 := time.tick_now()
							qtimes[r] = time.duration_nanoseconds(time.tick_diff(t0, t1))
							if timed_total != want {
								fail("%s total %d != oracle %d (%d rows, %s, %s, %d queries)", op, timed_total, want, n, shape.name, order, count)
							}
						}
						qtrack: mem.Tracking_Allocator
						mem.tracking_allocator_init(&qtrack, context.allocator)
						got := run(op_i, events, session_agg.sessions, windows, mem.tracking_allocator(&qtrack))
						if got != want {
							fail("%s tracked total differs from the oracle", op)
						}
						report(
							n, shape.name, order, op, count,
							Measure{median(qtimes), qtrack.total_allocation_count, qtrack.peak_memory_allocated}, u64(want),
						)
						mem.tracking_allocator_destroy(&qtrack)
						delete(qtimes)
					}
					delete(windows)
				}
				uw.aggregation_destroy(&session_agg)
			}
			delete(sorted)
			delete(shuffled)
		}
	}
	fmt.println(`{"done":true}`)
}
