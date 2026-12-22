#+test
package usage_windows

import "core:mem"
import "core:testing"

// Dashboard composition: machine-scoped filter, CostRecord point selection and
// the cost-series projection. Synthetic rows only.

// New York around the 2026-11-01 fall-back: EDT until 06:00 UTC, then EST.
ny_fall_offsets :: proc() -> [2]OffsetSegment {
	return [2]OffsetSegment {
		{start = at(2026, 10, 1), end = at(2026, 11, 1, 6), offset_seconds = -4 * 3600},
		{start = at(2026, 11, 1, 6), end = at(2026, 11, 20), offset_seconds = -5 * 3600},
	}
}

@(test)
test_machine_filter_semantics :: proc(t: ^testing.T) {
	sel := []MachineSelector {
		{machine = "a", directories = {"x", "y"}},
		{machine = "b", directories = {}},
		{machine = "a", directories = {"y", "z"}},
	}
	f, err := machine_filter_build(sel)
	defer machine_filter_destroy(&f)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, machine_filter_active(f), "active")
	testing.expect_value(t, len(f.machines), 2)
	testing.expect(t, machine_filter_matches(f, "a", some_string("x")), "a/x")
	testing.expect(t, machine_filter_matches(f, "a", some_string("z")), "a/z merged by union")
	testing.expect(t, !machine_filter_matches(f, "a", OptString{}), "absent directory excluded")
	testing.expect(t, !machine_filter_matches(f, "a", some_string("")), "present empty is not a member")
	testing.expect(t, !machine_filter_matches(f, "a", some_string("w")), "a/w")
	testing.expect(t, !machine_filter_matches(f, "b", some_string("x")), "empty set matches nothing")
	testing.expect(t, !machine_filter_matches(f, "c", some_string("x")), "missing machine excluded")

	none, nerr := machine_filter_build(nil)
	testing.expect_value(t, nerr, Error.None)
	testing.expect(t, !machine_filter_active(none), "inactive")
	testing.expect(t, machine_filter_matches(none, "anything", OptString{}), "inactive accepts all")

	_, berr := machine_filter_build([]MachineSelector{{machine = ""}})
	testing.expect_value(t, berr, Error.InvalidPartition)
}

@(test)
test_machine_filter_alloc_failure :: proc(t: ^testing.T) {
	sel := []MachineSelector{{machine = "a", directories = {"x", "y"}}, {machine = "b", directories = {"z"}}}
	reached := false
	for limit in 0 ..< 40 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = limit,
		}
		f, err := machine_filter_build(sel, fail_allocator(&fa), fail_allocator(&fa))
		if err == .None {
			testing.expect(t, machine_filter_matches(f, "b", some_string("z")), "built filter works")
			machine_filter_destroy(&f, fail_allocator(&fa))
			reached = true
			break
		}
		testing.expectf(t, err == .AllocationFailure, "limit %d: %v", limit, err)
	}
	testing.expect(t, reached, "some budget succeeds")
}

@(test)
test_cost_point_selection :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 11, 8}, 5, utc_zone)
	defer delete(days)
	table := DayTable{days}
	recs := []CostRecord {
		{timestamp = at(2026, 11, 9, 23, 59, 59, 999_999_999), cost = dec(t, "1"), machine = "local"},
		{timestamp = at(2026, 11, 10), cost = dec(t, "2"), machine = "local", directory = some_string("p")},
		{timestamp = at(2026, 11, 10, 12), cost = dec(t, "4"), machine = "box", directory = some_string("p")},
		{timestamp = at(2026, 11, 11), cost = dec(t, "8"), machine = "local"},
	}
	none: MachineFilter
	idx, err := select_cost_points_for_day(recs, table, Date{2026, 11, 10}, none)
	defer delete(idx)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(idx), 2)
	total, terr := cost_points_total(recs, idx)
	testing.expect_value(t, terr, Error.None)
	testing.expect_value(t, total, dec(t, "6")) // +-1ns around both day edges

	f, ferr := machine_filter_build([]MachineSelector{{machine = "box", directories = {"p"}}})
	defer machine_filter_destroy(&f)
	testing.expect_value(t, ferr, Error.None)
	idx2, e2 := select_cost_points(recs, at(2026, 11, 9), at(2026, 11, 12), f)
	defer delete(idx2)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, len(idx2), 1)
	testing.expect_value(t, idx2[0], 2)

	empty, e3 := select_cost_points(recs, at(2026, 11, 10), at(2026, 11, 10), none)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, len(empty), 0)
	rev, e4 := select_cost_points(recs, at(2026, 11, 11), at(2026, 11, 10), none)
	testing.expect_value(t, e4, Error.None)
	testing.expect_value(t, len(rev), 0)

	_, e5 := select_cost_points_for_day(recs, table, Date{2026, 12, 1}, none)
	testing.expect_value(t, e5, Error.MissingBoundary)
	bad := []CostRecord{{timestamp = Instant{secs = 0, nanos = 1_000_000_000}}}
	_, e6 := select_cost_points(bad, at(2026, 11, 10), at(2026, 11, 11), none)
	testing.expect_value(t, e6, Error.InvalidTimestamp)
	_, e7 := cost_points_total(recs, []int{9})
	testing.expect_value(t, e7, Error.InvalidPartition)
}

@(test)
test_cost_series_fall_back_wall_clock :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 10, 30}, 6, ny_zone)
	defer delete(days)
	table := DayTable{days}
	offs := ny_fall_offsets()
	// 01:30 EDT and 01:30 EST are the same wall time on the 25 hour day.
	rows := []SessionRecord {
		sess(at(2026, 11, 1, 5, 30), dec(t, "1")),
		sess(at(2026, 11, 1, 6, 30), dec(t, "2")),
		sess(at(2026, 11, 2, 4, 30), dec(t, "4")), // 23:30 EST, still Nov 1 local
	}
	rows[1].quality = .SessionEstimated
	rows[1].input_tokens = 7
	rows[1].total_tokens = 7
	start := at(2026, 11, 1)
	end := at(2026, 11, 3)

	hourly, err := cost_series(rows, nil, SeriesQuery{granularity = .Hourly, start = start, end = end}, table, offs[:])
	defer series_destroy(&hourly)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(hourly.points), 2)
	// Midnight Nov 1 local is 04:00 UTC; wall 01:00 gives 05:00 UTC.
	testing.expect_value(t, hourly.points[0].bucket, at(2026, 11, 1, 5))
	testing.expect_value(t, hourly.points[0].date, Date{2026, 11, 1})
	testing.expect_value(t, hourly.points[0].cost, dec(t, "3"))
	testing.expect_value(t, hourly.points[0].quality, SeriesQuality.SessionEstimated)
	testing.expect_value(t, hourly.points[0].total_tokens, u64(7))
	testing.expect_value(t, hourly.points[0].machine, "local")
	// Wall 23:00 on a 25 hour day is 23 hours after 04:00 UTC, not 24.
	testing.expect_value(t, hourly.points[1].bucket, at(2026, 11, 2, 3))
	testing.expect_value(t, hourly.points[1].quality, SeriesQuality.Timestamped)

	q15, e15 := cost_series(rows, nil, SeriesQuery{granularity = .Min15, start = start, end = end}, table, offs[:])
	defer series_destroy(&q15)
	testing.expect_value(t, e15, Error.None)
	testing.expect_value(t, q15.points[0].bucket, at(2026, 11, 1, 5, 30))

	six, e6 := cost_series(rows, nil, SeriesQuery{granularity = .SixHour, start = start, end = end}, table, offs[:])
	defer series_destroy(&six)
	testing.expect_value(t, e6, Error.None)
	testing.expect_value(t, len(six.points), 2)
	testing.expect_value(t, six.points[0].bucket, at(2026, 11, 1, 4))
	// Wall 23:30 floors to 18:00, which is 18 hours after 04:00 UTC.
	testing.expect_value(t, six.points[1].bucket, at(2026, 11, 1, 22))

	// A daily series with a directory breakdown is still session based.
	rows[0].directory = some_string("p")
	rows[0].effort = some_string("hi")
	by_dir, e7 := cost_series(
		rows,
		nil,
		SeriesQuery{granularity = .Daily, start = start, end = end, by_directory = true},
		table,
		offs[:],
	)
	defer series_destroy(&by_dir)
	testing.expect_value(t, e7, Error.None)
	testing.expect_value(t, len(by_dir.points), 2)
	testing.expect_value(t, by_dir.points[0].directory, OptString{})
	testing.expect_value(t, by_dir.points[0].cost, dec(t, "6"))
	testing.expect_value(t, by_dir.points[1].directory, some_string("p"))
	testing.expect_value(t, by_dir.points[1].cost, dec(t, "1"))
	testing.expect_value(t, by_dir.points[1].effort, OptString{})
	both, e8 := cost_series(
		rows,
		nil,
		SeriesQuery{granularity = .Daily, start = start, end = end, by_directory = true, by_effort = true},
		table,
		offs[:],
	)
	defer series_destroy(&both)
	testing.expect_value(t, e8, Error.None)
	testing.expect_value(t, both.points[1].effort, some_string("hi"))
}

@(test)
test_cost_series_plain_daily_uses_daily_rows :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 10, 30}, 6, ny_zone)
	defer delete(days)
	table := DayTable{days}
	drows := []DailyRecord {
		daily(Date{2026, 10, 31}, dec(t, "100"), tokens = 1),
		daily(Date{2026, 11, 1}, dec(t, "1"), tokens = 2),
		daily(Date{2026, 11, 1}, dec(t, "2"), tokens = 3),
		daily(Date{2026, 11, 1}, dec(t, "5"), model = "n", tokens = 4),
		daily(Date{2026, 11, 2}, dec(t, "8"), tokens = 5),
	}
	// A session row exists but plain daily series ignore it.
	srows := []SessionRecord{sess(at(2026, 11, 1, 12), dec(t, "1000"))}
	q := SeriesQuery {
		granularity = .Daily,
		start       = at(2026, 11, 1, 12),
		end         = at(2026, 11, 2, 12),
	}
	s, err := cost_series(srows, drows, q, table, nil)
	defer series_destroy(&s)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(s.points), 3)
	testing.expect_value(t, s.points[0].date, Date{2026, 11, 1})
	testing.expect_value(t, s.points[0].model, "m")
	testing.expect_value(t, s.points[0].cost, dec(t, "3"))
	testing.expect_value(t, s.points[0].total_tokens, u64(5))
	testing.expect_value(t, s.points[0].bucket, at(2026, 11, 1, 4))
	testing.expect_value(t, s.points[1].model, "n")
	for p in s.points {
		testing.expect_value(t, p.quality, SeriesQuality.Daily)
	}
	testing.expect_value(t, s.points[2].date, Date{2026, 11, 2})

	// End on the final boundary of Nov 1 touches only Nov 1.
	q.end = at(2026, 11, 2, 5)
	q.start = at(2026, 11, 1, 4)
	s2, e2 := cost_series(srows, drows, q, table, nil)
	defer series_destroy(&s2)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, len(s2.points), 2)

	// Reversed and empty windows return before any calendar lookup.
	bad_table := DayTable{days = []DayBoundary{{date = Date{2026, 2, 30}}}}
	s3, e3 := cost_series(srows, drows, SeriesQuery{start = at(2026, 11, 2), end = at(2026, 11, 1)}, bad_table, nil)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, len(s3.points), 0)
	_, e4 := cost_series(srows, drows, q, bad_table, nil)
	testing.expect_value(t, e4, Error.InvalidCalendar)

	// An uncovered touched day is a boundary error.
	q.end = at(2026, 12, 25)
	_, e5 := cost_series(srows, drows, q, table, nil)
	testing.expect_value(t, e5, Error.MissingBoundary)
}

@(test)
test_cost_series_errors :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 10, 30}, 6, ny_zone)
	defer delete(days)
	table := DayTable{days}
	offs := ny_fall_offsets()
	q := SeriesQuery {
		granularity = .Hourly,
		start       = at(2026, 11, 1),
		end         = at(2026, 11, 3),
	}
	// Row outside every day.
	_, e2 := cost_series([]SessionRecord{sess(at(2026, 12, 25), dec(t, "1"))}, nil, SeriesQuery{granularity = .Hourly, start = at(2026, 11, 1), end = at(2027, 1, 1)}, table, offs[:])
	testing.expect_value(t, e2, Error.MissingBoundary)
	// Offsets that do not cover the instant.
	short := [1]OffsetSegment{{start = at(2026, 11, 1), end = at(2026, 11, 1, 2), offset_seconds = -4 * 3600}}
	_, e3 := cost_series([]SessionRecord{sess(at(2026, 11, 1, 5), dec(t, "1"))}, nil, q, table, short[:])
	testing.expect_value(t, e3, Error.MissingBoundary)
	// An offset that disagrees with the day table.
	wrong := [1]OffsetSegment{{start = at(2026, 10, 1), end = at(2026, 12, 1), offset_seconds = 20 * 3600}}
	_, e4 := cost_series([]SessionRecord{sess(at(2026, 11, 1, 5), dec(t, "1"))}, nil, q, table, wrong[:])
	testing.expect_value(t, e4, Error.InvalidCalendar)
	// Overlapping offsets, bad row values and overflow.
	overlap := [2]OffsetSegment {
		{start = at(2026, 10, 1), end = at(2026, 12, 1), offset_seconds = -4 * 3600},
		{start = at(2026, 11, 1), end = at(2026, 12, 1), offset_seconds = -4 * 3600},
	}
	_, e5 := cost_series([]SessionRecord{sess(at(2026, 11, 1, 5), dec(t, "1"))}, nil, q, table, overlap[:])
	testing.expect_value(t, e5, Error.InvalidCalendar)
	huge := []SessionRecord{sess(at(2026, 11, 1, 5), dec(t, "79228162514264337593543950335")), sess(at(2026, 11, 1, 5, 1), dec(t, "1"))}
	_, e6 := cost_series(huge, nil, q, table, offs[:])
	testing.expect_value(t, e6, Error.CostOverflow)
	tok := []SessionRecord{sess(at(2026, 11, 1, 5), dec(t, "1")), sess(at(2026, 11, 1, 5, 1), dec(t, "1"))}
	tok[0].input_tokens = max(u64)
	tok[1].input_tokens = 1
	_, e7 := cost_series(tok, nil, q, table, offs[:])
	testing.expect_value(t, e7, Error.TokenOverflow)
	nomachine := []SessionRecord{sess(at(2026, 11, 1, 5), dec(t, "1"), machine = "")}
	_, e8 := cost_series(nomachine, nil, q, table, offs[:])
	testing.expect_value(t, e8, Error.InvalidPartition)
}

@(test)
test_cost_series_alloc_failure :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 10, 30}, 6, ny_zone)
	defer delete(days)
	table := DayTable{days}
	offs := ny_fall_offsets()
	rows := []SessionRecord {
		sess(at(2026, 11, 1, 5, 30), dec(t, "1"), directory = some_string("p")),
		sess(at(2026, 11, 1, 6, 30), dec(t, "2"), agent = "b"),
	}
	q := SeriesQuery {
		granularity  = .Hourly,
		start        = at(2026, 11, 1),
		end          = at(2026, 11, 3),
		by_directory = true,
	}
	base, berr := cost_series(rows, nil, q, table, offs[:])
	testing.expect_value(t, berr, Error.None)
	defer series_destroy(&base)
	reached := false
	for limit in 0 ..< 80 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = limit,
		}
		s, err := cost_series(rows, nil, q, table, offs[:], fail_allocator(&fa), fail_allocator(&fa))
		if err == .None {
			testing.expect_value(t, len(s.points), len(base.points))
			s.allocator = context.allocator // fail_allocator frees through the backing store
			series_destroy(&s)
			reached = true
			break
		}
		testing.expectf(t, err == .AllocationFailure, "limit %d: %v", limit, err)
		testing.expect_value(t, len(s.points), 0)
	}
	testing.expect(t, reached, "some budget succeeds")
}

// ------------------------------------------------------- differential oracle

@(private = "file")
Okey :: struct {
	bucket:  i64,
	day:     i64,
	machine: string,
	agent:   string,
	model:   string,
	dir:     OptString,
	eff:     OptString,
}

@(private = "file")
ostr_less :: proc(a, b: OptString) -> bool {
	if a.present != b.present {
		return !a.present
	}
	return a.present && a.value < b.value
}

@(private = "file")
okey_less :: proc(a, b: Okey) -> bool {
	if a.bucket != b.bucket {
		return a.bucket < b.bucket
	}
	if a.day != b.day {
		return a.day < b.day
	}
	if a.machine != b.machine {
		return a.machine < b.machine
	}
	if a.agent != b.agent {
		return a.agent < b.agent
	}
	if a.model != b.model {
		return a.model < b.model
	}
	if ostr_less(a.dir, b.dir) || ostr_less(b.dir, a.dir) {
		return ostr_less(a.dir, b.dir)
	}
	return ostr_less(a.eff, b.eff)
}

@(private = "file")
okey_same :: proc(a, b: Okey) -> bool {
	return !okey_less(a, b) && !okey_less(b, a)
}

@(private = "file")
Lcg :: struct {
	s: u64,
}

@(private = "file")
lcg_next :: proc(l: ^Lcg, bound: u64) -> u64 {
	l.s = l.s * 6364136223846793005 + 1442695040888963407
	return (l.s >> 33) % bound
}

@(test)
test_differential_cost_series_against_rescans :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 10, 30}, 7, ny_zone)
	defer delete(days)
	table := DayTable{days}
	offs := ny_fall_offsets()
	agents := []string{"a", "b"}
	models := []string{"m1", "m2"}
	machines := []string{"local", "box"}
	dirs := []OptString{{}, some_string(""), some_string("x"), some_string("y")}
	efforts := []OptString{{}, some_string("hi"), some_string("lo")}
	widths := [4]i64{900, 3600, 21_600, 86_400}

	rng := Lcg {
		s = 20_261_215,
	}
	for round in 0 ..< 24 {
		n := 1 + int(lcg_next(&rng, 40))
		rows := make([]SessionRecord, n)
		defer delete(rows)
		base := at(2026, 10, 31, 4).secs
		for i in 0 ..< n {
			// Pre-sort order is arbitrary; some rows share a timestamp.
			secs := base + i64(lcg_next(&rng, 4 * 86_400))
			if lcg_next(&rng, 5) == 0 && i > 0 {
				secs = rows[i - 1].timestamp.secs
			}
			c, _ := decimal_make(u128(1 + lcg_next(&rng, 50)), 0, false)
			rows[i] = SessionRecord {
				timestamp = Instant{secs = secs, nanos = u32(lcg_next(&rng, 1_000_000_000))},
				agent = agents[lcg_next(&rng, 2)],
				model = models[lcg_next(&rng, 2)],
				cost = c,
				input_tokens = u64(i + 1),
				total_tokens = u64(i + 1),
				quality = .SessionEstimated if lcg_next(&rng, 4) == 0 else .Timestamped,
				machine = machines[lcg_next(&rng, 2)],
				directory = dirs[lcg_next(&rng, 4)],
				effort = efforts[lcg_next(&rng, 3)],
			}
		}
		g := int(lcg_next(&rng, 4))
		// Daily plain series would use daily rows; force the session path.
		by_dir := lcg_next(&rng, 2) == 0 || g == 3
		by_eff := lcg_next(&rng, 2) == 0
		use_filter := lcg_next(&rng, 2) == 0
		w0 := base + i64(lcg_next(&rng, 2 * 86_400))
		w1 := w0 + i64(lcg_next(&rng, 3 * 86_400))
		q := SeriesQuery {
			granularity  = SeriesGranularity(g),
			start        = Instant{secs = w0, nanos = u32(lcg_next(&rng, 1_000_000_000))},
			end          = Instant{secs = w1, nanos = u32(lcg_next(&rng, 1_000_000_000))},
			by_directory = by_dir,
			by_effort    = by_eff,
		}
		sel := []MachineSelector{{machine = "local", directories = {"x", ""}}, {machine = "box", directories = {"y"}}}
		f: MachineFilter
		if use_filter {
			built, ferr := machine_filter_build(sel)
			testing.expect_value(t, ferr, Error.None)
			f = built
		}
		defer machine_filter_destroy(&f)
		q.filter = f

		got, err := cost_series(rows, nil, q, table, offs[:])
		defer series_destroy(&got)
		testing.expectf(t, err == .None, "round %d: %v", round, err)

		// Oracle: linear scans over explicit boundaries, independent grouping.
		keys := make([dynamic]Okey)
		defer delete(keys)
		costs := make([dynamic]i64)
		defer delete(costs)
		toks := make([dynamic]u64)
		defer delete(toks)
		ests := make([dynamic]bool)
		defer delete(ests)
		row_key :: proc(r: SessionRecord, day: DayBoundary, off: i64, width: i64, by_dir, by_eff: bool) -> Okey {
			local := r.timestamp.secs + off
			wall := ((local % 86_400) + 86_400) % 86_400
			k := Okey {
				bucket  = day.start.secs + wall - wall % width,
				day     = date_ordinal(day.date),
				machine = r.machine,
				agent   = r.agent,
				model   = r.model,
			}
			if by_dir {
				k.dir = r.directory
			}
			if by_eff {
				k.eff = r.effort
			}
			return k
		}
		for r in rows {
			ts := r.timestamp
			in_win :=
				(ts.secs > q.start.secs || (ts.secs == q.start.secs && ts.nanos >= q.start.nanos)) &&
				(ts.secs < q.end.secs || (ts.secs == q.end.secs && ts.nanos < q.end.nanos))
			if !in_win {
				continue
			}
			if use_filter {
				ok := false
				for s in sel {
					if s.machine != r.machine || !r.directory.present {
						continue
					}
					for d in s.directories {
						if d == r.directory.value {
							ok = true
						}
					}
				}
				if !ok {
					continue
				}
			}
			day: DayBoundary
			found := false
			for d in days {
				if d.start.secs <= ts.secs && ts.secs < d.end.secs {
					day = d
					found = true
				}
			}
			testing.expect(t, found, "synthetic rows stay inside the table")
			off: i64
			for s in offs {
				if s.start.secs <= ts.secs && ts.secs < s.end.secs {
					off = i64(s.offset_seconds)
				}
			}
			k := row_key(r, day, off, widths[g], by_dir, by_eff)
			slot := -1
			for existing, i in keys {
				if okey_same(existing, k) {
					slot = i
				}
			}
			if slot < 0 {
				append(&keys, k)
				append(&costs, 0)
				append(&toks, 0)
				append(&ests, false)
				slot = len(keys) - 1
			}
			costs[slot] += i64(r.cost.mag)
			toks[slot] += r.input_tokens
			if r.quality == .SessionEstimated {
				ests[slot] = true
			}
		}
		// Selection sort by the oracle's own key order.
		for i in 0 ..< len(keys) {
			m := i
			for j in i + 1 ..< len(keys) {
				if okey_less(keys[j], keys[m]) {
					m = j
				}
			}
			keys[i], keys[m] = keys[m], keys[i]
			costs[i], costs[m] = costs[m], costs[i]
			toks[i], toks[m] = toks[m], toks[i]
			ests[i], ests[m] = ests[m], ests[i]
		}
		testing.expectf(t, len(got.points) == len(keys), "round %d: %d points, oracle %d", round, len(got.points), len(keys))
		if len(got.points) != len(keys) {
			continue
		}
		for p, i in got.points {
			testing.expect_value(t, p.bucket.secs, keys[i].bucket)
			testing.expect_value(t, p.bucket.nanos, u32(0))
			testing.expect_value(t, date_ordinal(p.date), keys[i].day)
			testing.expect_value(t, p.machine, keys[i].machine)
			testing.expect_value(t, p.agent, keys[i].agent)
			testing.expect_value(t, p.model, keys[i].model)
			testing.expect_value(t, p.directory, keys[i].dir)
			testing.expect_value(t, p.effort, keys[i].eff)
			want, _ := decimal_make(u128(costs[i]), 0, false)
			testing.expect_value(t, p.cost, want)
			testing.expect_value(t, p.input_tokens, toks[i])
			testing.expect_value(t, p.total_tokens, toks[i])
			testing.expect_value(t, p.quality, SeriesQuality.SessionEstimated if ests[i] else SeriesQuality.Timestamped)
		}
	}
}

@(test)
test_machine_filter_sort_buffers_use_scratch :: proc(t: ^testing.T) {
	sel := []MachineSelector{{machine = "a", directories = {"x", "y"}}, {machine = "a", directories = {"y", "z"}}}
	scratch_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&scratch_track, context.allocator)
	defer mem.tracking_allocator_destroy(&scratch_track)
	out_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&out_track, context.allocator)
	defer mem.tracking_allocator_destroy(&out_track)
	scratch := mem.tracking_allocator(&scratch_track)
	out := mem.tracking_allocator(&out_track)

	f, err := machine_filter_build(sel, scratch, out)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, scratch_track.total_allocation_count > 0, "temporary buffers come from scratch")
	testing.expect_value(t, len(scratch_track.allocation_map), 0)
	// No temporary alloc/free cycles on the long-lived allocator: machines,
	// sets and one directory backing slice are the only allocations.
	testing.expect_value(t, int(out_track.total_allocation_count), len(out_track.allocation_map))
	testing.expect_value(t, len(out_track.allocation_map), 3)
	testing.expect_value(t, len(f.sets[0].items), 3)
	testing.expect(t, machine_filter_matches(f, "a", some_string("z")), "merged set")
	testing.expect(t, machine_filter_matches(f, "a", some_string("y")), "deduplicated member")
	machine_filter_destroy(&f, out)
	testing.expect_value(t, len(out_track.allocation_map), 0)
}

@(test)
test_build_blocks_near_i64_max :: proc(t: ^testing.T) {
	base := I64_MAX - I64_MAX % HOUR_SECONDS - HOUR_SECONDS // hour aligned, within 18000 of max
	lo := Instant{secs = I64_MAX - 4000}
	hi := Instant{secs = I64_MAX}

	merge := []PricedEvent {
		ev(Instant{secs = I64_MAX - 100}, dec(t, "1")),
		ev(Instant{secs = I64_MAX - 50}, dec(t, "2")),
	}
	one, e1 := build_blocks(merge, lo, hi)
	defer cost_records_destroy(one)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, len(one), 1)
	testing.expect_value(t, one[0].cost, dec(t, "3"))

	// Exactly five hours after the (hour-aligned) block start opens a new block.
	exact := []PricedEvent {
		ev(Instant{secs = base - BLOCK_SECONDS, nanos = 5}, dec(t, "1")),
		ev(Instant{secs = base}, dec(t, "2")),
	}
	two, e2 := build_blocks(exact, Instant{secs = base - BLOCK_SECONDS}, hi)
	defer cost_records_destroy(two)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, len(two), 2)

	// One nanosecond short stays in the block.
	short := []PricedEvent {
		ev(Instant{secs = base - BLOCK_SECONDS, nanos = 5}, dec(t, "1")),
		ev(Instant{secs = base - 1, nanos = 999_999_999}, dec(t, "2")),
	}
	three, e3 := build_blocks(short, Instant{secs = base - BLOCK_SECONDS}, hi)
	defer cost_records_destroy(three)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, len(three), 1)
}
