#+test
package usage_windows

import "core:testing"

@(private = "file")
Daily_Rng :: struct {
	s: u64,
}

@(private = "file")
rng_next :: proc(l: ^Daily_Rng, bound: u64) -> u64 {
	l.s = l.s * 6364136223846793005 + 1442695040888963407
	return (l.s >> 33) % bound
}

@(private = "file")
Daily_Key :: struct {
	day:     int,
	machine: string,
	agent:   string,
	model:   string,
}

@(private = "file")
Daily_Acc :: struct {
	cents:    u128,
	in_t:     u64,
	out_t:    u64,
	create_t: u64,
	read_t:   u64,
	total:    u64,
}

// Plain daily series against an independent linear rescan: fractional costs,
// all four token columns, quality Daily, touched-day selection.
@(test)
test_differential_plain_daily_series_against_rescans :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 10, 30}, 7, ny_zone)
	defer delete(days)
	table := DayTable{days}
	agents := []string{"a", "b"}
	models := []string{"m1", "m2"}
	machines := []string{"local", "box"}
	rng := Daily_Rng {
		s = 20_261_216,
	}
	for round in 0 ..< 24 {
		n := 1 + int(rng_next(&rng, 30))
		rows := make([]DailyRecord, n)
		defer delete(rows)
		// Keep the oracle independent of decimal normalization. For example
		// 120 cents becomes magnitude 12 at scale 1, not 12 cents.
		raw_cents := make([]u128, n)
		defer delete(raw_cents)
		for i in 0 ..< n {
			raw_cents[i] = u128(1 + rng_next(&rng, 100_000))
			c, cerr := decimal_make(raw_cents[i], 2, false)
			testing.expect_value(t, cerr, Error.None)
			di := int(rng_next(&rng, 7))
			r := DailyRecord {
				date                  = days[di].date,
				agent                 = agents[rng_next(&rng, 2)],
				model                 = models[rng_next(&rng, 2)],
				cost                  = c,
				input_tokens          = rng_next(&rng, 1000),
				output_tokens         = rng_next(&rng, 1000),
				cache_creation_tokens = rng_next(&rng, 1000),
				cache_read_tokens     = rng_next(&rng, 1000),
				machine               = machines[rng_next(&rng, 2)],
			}
			r.total_tokens = r.input_tokens + r.output_tokens + r.cache_creation_tokens + r.cache_read_tokens
			rows[i] = r
		}
		w0 := days[0].start.secs + i64(rng_next(&rng, 5 * 86_400))
		w1 := w0 + 1 + i64(rng_next(&rng, 2 * 86_400))
		q := SeriesQuery {
			granularity = .Daily,
			start       = Instant{secs = w0},
			end         = Instant{secs = w1},
		}
		got, err := cost_series(nil, rows, q, table, nil)
		defer series_destroy(&got)
		testing.expectf(t, err == .None, "round %d: %v", round, err)

		// Oracle: touched days are those whose [start, next start) meets [w0, w1).
		touched: [7]bool
		for i in 0 ..< 7 {
			lo := days[i].start.secs
			hi := days[i + 1].start.secs if i + 1 < 7 else lo + 86_400
			touched[i] = lo < w1 && hi > w0
		}
		keys := make([dynamic]Daily_Key)
		defer delete(keys)
		accs := make([dynamic]Daily_Acc)
		defer delete(accs)
		for r, row_index in rows {
			di := -1
			for i in 0 ..< 7 {
				if days[i].date == r.date {
					di = i
				}
			}
			if di < 0 || !touched[di] {
				continue
			}
			k := Daily_Key{di, r.machine, r.agent, r.model}
			slot := -1
			for kk, i in keys {
				if kk == k {
					slot = i
				}
			}
			if slot < 0 {
				append(&keys, k)
				append(&accs, Daily_Acc{})
				slot = len(keys) - 1
			}
			accs[slot].cents += raw_cents[row_index]
			accs[slot].in_t += r.input_tokens
			accs[slot].out_t += r.output_tokens
			accs[slot].create_t += r.cache_creation_tokens
			accs[slot].read_t += r.cache_read_tokens
			accs[slot].total += r.total_tokens
		}
		testing.expectf(t, len(got.points) == len(keys), "round %d: %d points, oracle %d", round, len(got.points), len(keys))
		for p in got.points {
			testing.expect_value(t, p.quality, SeriesQuality.Daily)
			found := false
			for kk, i in keys {
				if days[kk.day].date == p.date && kk.machine == p.machine && kk.agent == p.agent && kk.model == p.model {
					found = true
					want, _ := decimal_make(accs[i].cents, 2, false)
					testing.expect_value(t, p.cost, want)
					testing.expect_value(t, p.input_tokens, accs[i].in_t)
					testing.expect_value(t, p.output_tokens, accs[i].out_t)
					testing.expect_value(t, p.cache_creation_tokens, accs[i].create_t)
					testing.expect_value(t, p.cache_read_tokens, accs[i].read_t)
					testing.expect_value(t, p.total_tokens, accs[i].total)
					testing.expect_value(t, p.bucket, days[kk.day].start)
				}
			}
			testing.expectf(t, found, "round %d: unexpected point %v", round, p.date)
		}
	}
}
