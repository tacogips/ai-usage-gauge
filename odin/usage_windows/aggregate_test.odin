#+test
package usage_windows

import "core:testing"

// ------------------------------------------------------------------ aggregation

@(test)
test_aggregate_tokyo_single_date_two_directories :: proc(t: ^testing.T) {
	days := build_days(Date{2025, 12, 31}, 4, tokyo_zone)
	defer delete(days)
	table := DayTable{days}
	e1 := ev(at(2026, 1, 1, 14, 6), dec(t, "1"), directory = some_string("a"))
	e1.input_tokens = 3
	e1.output_tokens = 1
	e2 := ev(at(2026, 1, 1, 14, 8), dec(t, "2"), directory = some_string("b"))
	e2.input_tokens = 2
	e2.output_tokens = 2
	agg, err := aggregate_events([]PricedEvent{e1, e2}, table)
	defer aggregation_destroy(&agg)
	testing.expect_value(t, err, Error.None)

	// 14:06Z and 14:08Z are 23:06 and 23:08 on the same Tokyo date.
	testing.expect_value(t, len(agg.daily), 1)
	row := agg.daily[0]
	testing.expect_value(t, row.date, Date{2026, 1, 1})
	testing.expect_value(t, row.cost, dec(t, "3"))
	testing.expect_value(t, row.input_tokens, u64(5))
	testing.expect_value(t, row.output_tokens, u64(3))
	testing.expect_value(t, row.total_tokens, u64(8))
	testing.expect_value(t, row.machine, LOCAL_MACHINE)
	testing.expect(t, !row.directory.present && !row.effort.present, "daily rows carry no directory or effort")

	// One 15-minute bucket, two directories: two session rows in key order.
	testing.expect_value(t, len(agg.sessions), 2)
	testing.expect_value(t, agg.sessions[0].timestamp, at(2026, 1, 1, 14, 0))
	testing.expect_value(t, agg.sessions[0].directory.value, "a")
	testing.expect_value(t, agg.sessions[1].directory.value, "b")
	testing.expect_value(t, agg.sessions[0].quality, Quality.Timestamped)
	testing.expect_value(t, agg.sessions[1].total_tokens, u64(4))
}

@(test)
test_aggregate_chart_bucket_costs :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 11, 24}, 3, utc_zone)
	defer delete(days)
	events := []PricedEvent {
		ev(at(2026, 11, 25, 11, 6), dec(t, "1")),
		ev(at(2026, 11, 25, 11, 7), dec(t, "2")),
		ev(at(2026, 11, 25, 11, 8), dec(t, "3")),
		ev(at(2026, 11, 25, 12, 7), dec(t, "4")),
	}
	agg, err := aggregate_events(events, DayTable{days})
	defer aggregation_destroy(&agg)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(agg.sessions), 2)
	testing.expect_value(t, agg.sessions[0].cost, dec(t, "6")) // 11:00 bucket
	testing.expect_value(t, agg.sessions[1].cost, dec(t, "4")) // 12:00 bucket
}

@(test)
test_aggregate_negative_timestamp_floor :: proc(t: ^testing.T) {
	days := build_days(Date{1969, 12, 31}, 3, tokyo_zone)
	defer delete(days)
	events := []PricedEvent{ev(Instant{secs = -1}, dec(t, "1"))}
	agg, err := aggregate_events(events, DayTable{days})
	defer aggregation_destroy(&agg)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, agg.sessions[0].timestamp, Instant{secs = -900})
	testing.expect_value(t, agg.daily[0].date, Date{1970, 1, 1}) // 08:59:59 in Tokyo
}

@(test)
test_aggregate_midnight_straddling_bucket_and_variants :: proc(t: ^testing.T) {
	// Kolkata local midnight is 18:30 UTC. The daily split follows local
	// midnight exactly, one nanosecond apart, and the 18:15 and 18:30 UTC
	// buckets are separate session rows.
	days := build_days(Date{2026, 1, 8}, 5, kolkata_zone)
	defer delete(days)
	before := ev(at(2026, 1, 9, 18, 29, 59, 999_999_999), dec(t, "1"))
	after := ev(at(2026, 1, 9, 18, 30), dec(t, "2"))
	agg, err := aggregate_events([]PricedEvent{before, after}, DayTable{days})
	defer aggregation_destroy(&agg)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(agg.daily), 2)
	testing.expect_value(t, agg.daily[0].date, Date{2026, 1, 9})
	testing.expect_value(t, agg.daily[1].date, Date{2026, 1, 10})
	testing.expect_value(t, len(agg.sessions), 2) // 18:15 and 18:30 buckets

	// Effort and directory keep otherwise equal events apart; absent < present.
	a := ev(at(2026, 1, 9, 1), dec(t, "1"))
	b := ev(at(2026, 1, 9, 1), dec(t, "1"), directory = some_string(""))
	c := ev(at(2026, 1, 9, 1), dec(t, "1"))
	c.effort = some_string("high")
	agg2, err2 := aggregate_events([]PricedEvent{c, b, a}, DayTable{days})
	defer aggregation_destroy(&agg2)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, len(agg2.sessions), 3)
	testing.expect(t, !agg2.sessions[0].directory.present && !agg2.sessions[0].effort.present, "absent first")
	testing.expect(t, !agg2.sessions[1].directory.present && agg2.sessions[1].effort.present, "effort next")
	testing.expect(t, agg2.sessions[2].directory.present, "present directory last")
	testing.expect_value(t, len(agg2.daily), 1)
	testing.expect_value(t, agg2.daily[0].cost, dec(t, "3"))
}

@(test)
test_aggregate_errors_are_explicit :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 11, 24}, 3, utc_zone)
	defer delete(days)
	table := DayTable{days}
	// Empty input emits no rows.
	empty, e0 := aggregate_events(nil, table)
	defer aggregation_destroy(&empty)
	testing.expect_value(t, e0, Error.None)
	testing.expect_value(t, len(empty.daily) + len(empty.sessions), 0)

	// Each token component overflows independently.
	for component in 0 ..< 4 {
		a := ev(at(2026, 11, 25, 1), dec(t, "1"))
		b := ev(at(2026, 11, 25, 1), dec(t, "1"))
		switch component {
		case 0:
			a.input_tokens, b.input_tokens = U64_MAX, 1
		case 1:
			a.output_tokens, b.output_tokens = U64_MAX, 1
		case 2:
			a.cache_creation_tokens, b.cache_creation_tokens = U64_MAX, 1
		case 3:
			a.cache_read_tokens, b.cache_read_tokens = U64_MAX, 1
		}
		_, e := aggregate_events([]PricedEvent{a, b}, table)
		testing.expectf(t, e == .TokenOverflow, "component %d: got %v", component, e)
	}
	// Components that fit alone but whose total does not.
	c := ev(at(2026, 11, 25, 1), dec(t, "1"))
	c.input_tokens = U64_MAX
	c.output_tokens = 1
	_, e1 := aggregate_events([]PricedEvent{c}, table)
	testing.expect_value(t, e1, Error.TokenOverflow)

	// Cost overflow.
	max := dec(t, "79228162514264337593543950335")
	_, e2 := aggregate_events([]PricedEvent{ev(at(2026, 11, 25, 1), max), ev(at(2026, 11, 25, 1), dec(t, "1"))}, table)
	testing.expect_value(t, e2, Error.CostOverflow)

	// Negative bucket underflow: flooring I64_MIN + 7 would go below i64.
	_, e3 := aggregate_events([]PricedEvent{ev(Instant{secs = I64_MIN + 7}, dec(t, "1"))}, table)
	testing.expect_value(t, e3, Error.InvalidBucket)
	// One step above the boundary the floor is representable; the event is
	// then merely outside the day table.
	_, e4 := aggregate_events([]PricedEvent{ev(Instant{secs = I64_MIN + 8}, dec(t, "1"))}, table)
	testing.expect_value(t, e4, Error.MissingBoundary)
	// Event outside the table.
	_, e5 := aggregate_events([]PricedEvent{ev(at(2027, 1, 1), dec(t, "1"))}, table)
	testing.expect_value(t, e5, Error.MissingBoundary)
	// Bad nanoseconds.
	_, e6 := aggregate_events([]PricedEvent{ev(Instant{secs = 5, nanos = 1_000_000_000}, dec(t, "1"))}, table)
	testing.expect_value(t, e6, Error.InvalidTimestamp)
}

// ----------------------------------------------------------------------- blocks

@(test)
test_blocks_cross_midnight_and_gap :: proc(t: ^testing.T) {
	events := []PricedEvent {
		ev(at(2026, 11, 24, 22, 5), dec(t, "1"), model = "z"),
		ev(at(2026, 11, 25, 1, 5), dec(t, "2"), model = "a"),
	}
	blocks, err := build_blocks(events, at(2026, 11, 25), at(2026, 11, 26))
	defer cost_records_destroy(blocks)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(blocks), 1)
	testing.expect_value(t, blocks[0].timestamp, at(2026, 11, 24, 22))
	testing.expect_value(t, blocks[0].cost, dec(t, "3"))
	testing.expect_value(t, len(blocks[0].models), 2)
	testing.expect_value(t, blocks[0].models[0], "a")
	testing.expect_value(t, blocks[0].models[1], "z")
	testing.expect_value(t, blocks[0].machine, LOCAL_MACHINE)
	testing.expect(t, !blocks[0].directory.present, "blocks carry no directory")

	// A five-hour gap opens a new block (>=, not >).
	gap := []PricedEvent {
		ev(at(2026, 11, 25, 0, 5), dec(t, "1"), model = "a"),
		ev(at(2026, 11, 25, 5, 5), dec(t, "2"), model = "a"),
	}
	two, e2 := build_blocks(gap, at(2026, 11, 25), at(2026, 11, 26))
	defer cost_records_destroy(two)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, len(two), 2)
	testing.expect_value(t, two[0].timestamp, at(2026, 11, 25, 0))
	testing.expect_value(t, two[1].timestamp, at(2026, 11, 25, 5))

	// One nanosecond short of five hours stays in the block.
	near := []PricedEvent {
		ev(at(2026, 11, 25, 0, 5), dec(t, "1")),
		ev(at(2026, 11, 25, 4, 59, 59, 999_999_999), dec(t, "2")),
	}
	one, e3 := build_blocks(near, at(2026, 11, 25), at(2026, 11, 26))
	defer cost_records_destroy(one)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, len(one), 1)
	testing.expect_value(t, one[0].cost, dec(t, "3"))
}

@(test)
test_blocks_order_range_and_errors :: proc(t: ^testing.T) {
	// Out-of-order input is replayed in stable time order.
	events := []PricedEvent {
		ev(at(2026, 11, 25, 2, 0), dec(t, "4")),
		ev(at(2026, 11, 25, 1, 0), dec(t, "1")),
		ev(at(2026, 11, 25, 1, 0), dec(t, "2")), // coincident
	}
	blocks, err := build_blocks(events, at(2026, 11, 25), at(2026, 11, 26))
	defer cost_records_destroy(blocks)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(blocks), 1)
	testing.expect_value(t, blocks[0].cost, dec(t, "7"))
	testing.expect_value(t, blocks[0].timestamp, at(2026, 11, 25, 1))

	// A block that ends before the range starts, or starts at/after its end,
	// is excluded; a block overlapping from before is included whole.
	hist := []PricedEvent{ev(at(2026, 11, 20, 1), dec(t, "1")), ev(at(2026, 11, 25, 1), dec(t, "2"))}
	late, e2 := build_blocks(hist, at(2026, 11, 24), at(2026, 11, 25, 1))
	defer cost_records_destroy(late)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, len(late), 0) // second block starts exactly at range end
	none, e3 := build_blocks(nil, at(2026, 11, 24), at(2026, 11, 25))
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, len(none), 0)

	_, e4 := build_blocks([]PricedEvent{ev(Instant{secs = I64_MIN + 1}, dec(t, "1"))}, at(2026, 1, 1), at(2026, 1, 2))
	testing.expect_value(t, e4, Error.InvalidBucket)
	max := dec(t, "79228162514264337593543950335")
	_, e5 := build_blocks([]PricedEvent{ev(at(2026, 11, 25, 1), max), ev(at(2026, 11, 25, 1, 5), dec(t, "1"))}, at(2026, 11, 25), at(2026, 11, 26))
	testing.expect_value(t, e5, Error.CostOverflow)
}

// ------------------------------------------------------------------------ totals

@(test)
test_directory_and_session_totals :: proc(t: ^testing.T) {
	events := []PricedEvent {
		ev(at(2026, 11, 25, 1), dec(t, "1")), // absent
		ev(at(2026, 11, 25, 2), dec(t, "2"), directory = some_string("")),
		ev(at(2026, 11, 25, 3), dec(t, "4"), directory = some_string("b")),
		ev(at(2026, 11, 25, 4), dec(t, "8"), directory = some_string("a")),
		ev(at(2026, 11, 25, 5), dec(t, "16")), // absent again
		ev(at(2026, 11, 26, 5), dec(t, "32"), directory = some_string("a")), // outside
	}
	start := at(2026, 11, 25)
	end := at(2026, 11, 26)
	rows, err := directory_totals(events, start, end, nil)
	defer directory_totals_destroy(rows)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(rows), 4)
	// Absent first, then "", "a", "b".
	testing.expect(t, !rows[0].directory.present, "absent key first")
	testing.expect_value(t, rows[0].cost, dec(t, "17"))
	testing.expect_value(t, rows[0].events, 2)
	testing.expect_value(t, rows[1].directory.value, "")
	testing.expect_value(t, rows[2].directory.value, "a")
	testing.expect_value(t, rows[3].directory.value, "b")
	testing.expect_value(t, rows[3].cost, dec(t, "4"))

	filtered, e2 := directory_totals(events, start, end, []string{"a", "a"})
	defer directory_totals_destroy(filtered)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, len(filtered), 1)
	testing.expect_value(t, filtered[0].cost, dec(t, "8"))
	// Reversed windows yield nothing.
	none, e3 := directory_totals(events, end, start, nil)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, len(none), 0)

	sessions := []PricedEvent{ev(at(2026, 11, 25, 1), dec(t, "1")), ev(at(2026, 11, 25, 2), dec(t, "2")), ev(at(2026, 11, 25, 3), dec(t, "4"))}
	sessions[0].session_id = "s2"
	sessions[1].session_id = "s1"
	sessions[2].session_id = "s2"
	sessions[2].agent = "other"
	srows, e4 := session_totals(sessions, start, end, nil)
	defer session_totals_destroy(srows)
	testing.expect_value(t, e4, Error.None)
	testing.expect_value(t, len(srows), 3)
	testing.expect_value(t, srows[0].agent, "claude")
	testing.expect_value(t, srows[0].session_id, "s1")
	testing.expect_value(t, srows[1].session_id, "s2")
	testing.expect_value(t, srows[1].cost, dec(t, "1"))
	testing.expect_value(t, srows[2].agent, "other")
}

// -------------------------------------------------------------------- scalar kernel

@(test)
test_scalar_source_choice_table :: proc(t: ^testing.T) {
	// (is_today, interior, has_wm, legacy, raw, sessions) -> source
	testing.expect_value(t, choose_source(true, true, true, false, true, true), Source.Interior)
	testing.expect_value(t, choose_source(false, true, false, true, true, true), Source.Interior)
	testing.expect_value(t, choose_source(true, false, true, false, true, true), Source.TodayWatermark)
	testing.expect_value(t, choose_source(true, false, false, false, false, true), Source.TodaySessions)
	testing.expect_value(t, choose_source(true, false, false, false, true, true), Source.TodayRaw)
	testing.expect_value(t, choose_source(true, false, false, false, false, false), Source.TodayRaw)
	testing.expect_value(t, choose_source(false, false, true, true, true, true), Source.Legacy)
	testing.expect_value(t, choose_source(false, false, false, true, false, false), Source.Legacy)
	testing.expect_value(t, choose_source(false, false, false, false, true, true), Source.HistoricalRaw)
	testing.expect_value(t, choose_source(false, false, true, false, true, true), Source.HistoricalSessions)
	testing.expect_value(t, choose_source(false, false, false, false, false, true), Source.HistoricalSessions)
	testing.expect_value(t, choose_source(false, false, false, false, false, false), Source.HistoricalSessions)
}

@(test)
test_scalar_half_open_and_floors :: proc(t: ^testing.T) {
	// start <= t < end on (secs, nanos).
	testing.expect(t, in_half_open(5, 0, 5, 0, 6, 0), "start inclusive")
	testing.expect(t, !in_half_open(6, 0, 5, 0, 6, 0), "end exclusive")
	testing.expect(t, in_half_open(5, 999_999_999, 5, 0, 6, 0), "just below end")
	testing.expect(t, !in_half_open(4, 999_999_999, 5, 0, 6, 0), "just below start")
	testing.expect(t, !in_half_open(5, 1, 5, 2, 6, 0), "nanos break ties at start")
	testing.expect(t, !in_half_open(5, 0, 5, 0, 5, 0), "empty window")

	testing.expect_value(t, floor_multiple(-1, 900), i64(-900))
	testing.expect_value(t, floor_multiple(0, 900), i64(0))
	testing.expect_value(t, floor_multiple(899, 900), i64(0))
	testing.expect_value(t, floor_multiple(900, 900), i64(900))
	testing.expect_value(t, floor_multiple(-900, 900), i64(-900))
	testing.expect_value(t, floor_multiple(-901, 900), i64(-1800))
	testing.expect(t, floor_multiple_fits(I64_MIN + 8, 900), "boundary representable")
	testing.expect(t, !floor_multiple_fits(I64_MIN + 7, 900), "one below underflows")
	testing.expect(t, floor_multiple_fits(I64_MAX, 900), "no overflow at the top")
	// The guard is exactly "secs - remainder >= I64_MIN" for hour floors too.
	for delta in 0 ..< i64(3600) {
		secs := I64_MIN + delta
		want := floor_remainder(secs, 3600) <= delta // distance to I64_MIN is exactly delta
		testing.expectf(t, floor_multiple_fits(secs, 3600) == want, "hour guard at I64_MIN+%d", delta)
	}

	testing.expect(t, add_u64_fits(U64_MAX - 1, 1), "fits exactly")
	testing.expect(t, !add_u64_fits(U64_MAX, 1), "overflows")
	testing.expect(t, add_u64_fits(0, U64_MAX), "zero plus max")
	testing.expect_value(t, add_u64(40, 2), u64(42))

	testing.expect(t, watermark_aligned(900, 0), "quarter hour")
	testing.expect(t, watermark_aligned(-900, 0), "negative quarter hour")
	testing.expect(t, !watermark_aligned(901, 0), "off by a second")
	testing.expect(t, !watermark_aligned(900, 1), "nonzero nanos")
	testing.expect_value(t, hours_to_seconds(1), i64(3600))
	testing.expect_value(t, hours_to_seconds(max(u32)), i64(max(u32)) * 3600)
}

@(test)
test_sort_is_stable_and_strings_sort :: proc(t: ^testing.T) {
	items := []string{"b", "a", "", "ab", "a", "B"}
	err := sort_strings(items)
	testing.expect_value(t, err, Error.None)
	want := []string{"", "B", "a", "a", "ab", "b"}
	for i in 0 ..< len(want) {
		testing.expect_value(t, items[i], want[i])
	}
	set, derr := dirset_build([]string{"x", "y", "x", "", "y"})
	defer dirset_destroy(&set)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, len(set.items), 3)
	testing.expect(t, dir_matches(set, some_string("")), "present empty selector")
	testing.expect(t, !dir_matches(set, OptString{}), "absent never matches a nonempty set")
	testing.expect(t, !dir_matches(set, some_string("z")), "unknown")
	testing.expect(t, dir_matches(DirSet{}, OptString{}), "an empty set accepts absent")
}
