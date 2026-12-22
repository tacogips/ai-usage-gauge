#+test
package usage_windows

import "core:testing"

@(test)
test_date_ordinal_roundtrip :: proc(t: ^testing.T) {
	testing.expect_value(t, date_ordinal(Date{1970, 1, 1}), i64(0))
	testing.expect_value(t, date_ordinal(Date{1969, 12, 31}), i64(-1))
	testing.expect_value(t, date_ordinal(Date{2000, 3, 1}), i64(11_017))
	for o := i64(-800_000); o <= 800_000; o += 997 {
		d := date_from_ordinal(o)
		testing.expectf(t, date_valid(d), "ordinal %d gave invalid date", o)
		testing.expect_value(t, date_ordinal(d), o)
	}
	// Leap rules.
	testing.expect(t, is_leap_year(2028), "2028 leap")
	testing.expect(t, !is_leap_year(2100), "2100 not leap")
	testing.expect(t, is_leap_year(2000), "2000 leap")
	testing.expect(t, date_valid(Date{2028, 2, 29}), "Feb 29 2028")
	testing.expect(t, !date_valid(Date{2026, 2, 29}), "Feb 29 2026")
	testing.expect(t, !date_valid(Date{2026, 13, 1}), "month 13")
	testing.expect(t, !date_valid(Date{2026, 0, 1}), "month 0")
	testing.expect(t, !date_valid(Date{2026, 4, 31}), "Apr 31")
}

@(test)
test_date_weekday_and_succ :: proc(t: ^testing.T) {
	testing.expect_value(t, date_weekday_from_monday(Date{1970, 1, 1}), 3) // Thursday
	testing.expect_value(t, date_weekday_from_monday(Date{2026, 3, 2}), 0) // Monday
	testing.expect_value(t, date_weekday_from_monday(Date{2026, 3, 8}), 6) // Sunday
	next, ok := date_succ(Date{2028, 2, 28})
	testing.expect(t, ok, "succ")
	testing.expect_value(t, next, Date{2028, 2, 29})
	rolled, ok2 := date_succ(Date{2026, 12, 31})
	testing.expect(t, ok2, "succ")
	testing.expect_value(t, rolled, Date{2027, 1, 1})
	_, ok3 := date_succ(Date{DATE_MAX_YEAR, 12, 31})
	testing.expect(t, !ok3, "last representable day has no successor")
}

@(test)
test_date_parse :: proc(t: ^testing.T) {
	d, err := date_parse("2026-03-08")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, d, Date{2026, 3, 8})
	for bad in ([]string{"2026-3-8", "2026/03/08", "2026-02-30", "abcd-ef-gh", "", "2026-03-081"}) {
		_, e := date_parse(bad)
		testing.expectf(t, e == .InvalidCalendar, "%q must be rejected", bad)
	}
}

@(test)
test_days_between :: proc(t: ^testing.T) {
	days, err := days_between(Date{2026, 12, 30}, Date{2027, 1, 2})
	defer delete(days)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(days), 4)
	testing.expect_value(t, days[0], Date{2026, 12, 30})
	testing.expect_value(t, days[3], Date{2027, 1, 2})
	rev, e2 := days_between(Date{2026, 3, 2}, Date{2026, 3, 1})
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, len(rev), 0)
	one, e3 := days_between(Date{2026, 3, 1}, Date{2026, 3, 1})
	defer delete(one)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, len(one), 1)
	_, e4 := days_between(Date{2026, 2, 30}, Date{2026, 3, 1})
	testing.expect_value(t, e4, Error.InvalidCalendar)
	// Stops safely at the last representable day.
	tail, e5 := days_between(Date{DATE_MAX_YEAR, 12, 30}, Date{DATE_MAX_YEAR, 12, 31})
	defer delete(tail)
	testing.expect_value(t, e5, Error.None)
	testing.expect_value(t, len(tail), 2)
}

@(test)
test_day_table_validation :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 3, 6}, 6, ny_zone)
	defer delete(days)
	testing.expect_value(t, day_table_validate(DayTable{days}), Error.None)
	testing.expect_value(t, day_table_validate(DayTable{}), Error.None)

	// March 8 starts 05:00 UTC and lasts 23 hours; the next day starts 04:00 UTC.
	mar8, found := day_index_for_date(DayTable{days}, Date{2026, 3, 8})
	testing.expect(t, found, "Mar 8 present")
	testing.expect_value(t, days[mar8].start, at(2026, 3, 8, 5))
	testing.expect_value(t, days[mar8].end, at(2026, 3, 9, 4))
	testing.expect_value(t, days[mar8].end.secs - days[mar8].start.secs, i64(23 * 3600))

	// Gap between adjacent days.
	gap := build_days(Date{2026, 3, 6}, 4, ny_zone)
	defer delete(gap)
	gap[2].start.secs += 1
	testing.expect_value(t, day_table_validate(DayTable{gap}), Error.InvalidCalendar)
	// Overlap.
	over := build_days(Date{2026, 3, 6}, 4, ny_zone)
	defer delete(over)
	over[1].end.secs += 3600
	testing.expect_value(t, day_table_validate(DayTable{over}), Error.InvalidCalendar)
	// Zero length.
	zero := build_days(Date{2026, 3, 6}, 3, ny_zone)
	defer delete(zero)
	zero[1].end = zero[1].start
	testing.expect_value(t, day_table_validate(DayTable{zero}), Error.InvalidCalendar)
	// Duplicate label.
	dup := build_days(Date{2026, 3, 6}, 3, ny_zone)
	defer delete(dup)
	dup[2].date = dup[1].date
	testing.expect_value(t, day_table_validate(DayTable{dup}), Error.InvalidCalendar)
	// Skipped local date label.
	skip := build_days(Date{2026, 3, 6}, 3, ny_zone)
	defer delete(skip)
	skip[2].date = Date{2026, 3, 9}
	testing.expect_value(t, day_table_validate(DayTable{skip}), Error.UnsupportedDate)
	// Malformed instant and date.
	nano := build_days(Date{2026, 3, 6}, 2, ny_zone)
	defer delete(nano)
	nano[0].start.nanos = 1_000_000_000
	testing.expect_value(t, day_table_validate(DayTable{nano}), Error.InvalidCalendar)
	baddate := build_days(Date{2026, 3, 6}, 2, ny_zone)
	defer delete(baddate)
	baddate[0].date = Date{2026, 2, 30}
	testing.expect_value(t, day_table_validate(DayTable{baddate}), Error.InvalidCalendar)
}

@(test)
test_day_lookup_boundaries :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 3, 6}, 6, ny_zone)
	defer delete(days)
	table := DayTable{days}
	i, ok := day_index_for_instant(table, at(2026, 3, 8, 5))
	testing.expect(t, ok, "start inclusive")
	testing.expect_value(t, table.days[i].date, Date{2026, 3, 8})
	j, ok2 := day_index_for_instant(table, Instant{secs = at(2026, 3, 8, 5).secs - 1, nanos = 999_999_999})
	testing.expect(t, ok2, "just before is the previous day")
	testing.expect_value(t, table.days[j].date, Date{2026, 3, 7})
	_, ok3 := day_index_for_instant(table, table.days[len(table.days) - 1].end)
	testing.expect(t, !ok3, "final exclusive boundary is outside")
	_, ok4 := day_index_for_instant(table, at(2026, 1, 1))
	testing.expect(t, !ok4, "before the table")
	_, ok5 := day_index_for_date(table, Date{2026, 3, 12})
	testing.expect(t, !ok5, "date after the table")
}

@(test)
test_interval_calendar_cycles_new_york :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 2, 25}, 45, ny_zone) // Feb 25 .. Apr 10
	defer delete(days)
	table := DayTable{days}
	segs := []OffsetSegment{{start = at(2026, 3, 8, 7), end = at(2026, 11, 1, 6), offset_seconds = -4 * 3600}}
	now := at(2026, 3, 8, 16, 30)

	s, e, err := aggregation_interval(Cycle{kind = .Hourly}, now, table, segs)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2026, 3, 8, 16))
	testing.expect_value(t, e, at(2026, 3, 8, 17))

	s, e, err = aggregation_interval(Cycle{kind = .Daily}, now, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2026, 3, 8, 5))
	testing.expect_value(t, e, at(2026, 3, 9, 4))

	s, e, err = aggregation_interval(Cycle{kind = .Weekly}, now, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2026, 3, 2, 5)) // Monday March 2, EST midnight
	testing.expect_value(t, e, at(2026, 3, 9, 4)) // next Monday, EDT midnight

	s, e, err = aggregation_interval(Cycle{kind = .Monthly}, now, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2026, 3, 1, 5))
	testing.expect_value(t, e, at(2026, 4, 1, 4))

	// Daily scheduled boundary is the left endpoint.
	b, berr := scheduled_boundary(Cycle{kind = .Daily}, now, table, nil)
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, b, at(2026, 3, 8, 5))
}

@(test)
test_interval_hourly_fall_back_and_half_hours :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 10, 30}, 6, ny_zone) // Oct 30 .. Nov 4
	defer delete(days)
	table := DayTable{days}
	segs := []OffsetSegment {
		{start = at(2026, 3, 8, 7), end = at(2026, 11, 1, 6), offset_seconds = -4 * 3600},
		{start = at(2026, 11, 1, 6), end = at(2027, 3, 14, 7), offset_seconds = -5 * 3600},
	}
	// Nov 1 is a 25-hour day.
	nov1, ok := day_index_for_date(table, Date{2026, 11, 1})
	testing.expect(t, ok, "Nov 1 present")
	testing.expect_value(t, days[nov1].end.secs - days[nov1].start.secs, i64(25 * 3600))
	// Both occurrences of 01:30 local keep their own hour.
	first := at(2026, 11, 1, 5, 30) // 01:30 EDT
	second := at(2026, 11, 1, 6, 30) // 01:30 EST
	s1, e1, err1 := aggregation_interval(Cycle{kind = .Hourly}, first, table, segs)
	testing.expect_value(t, err1, Error.None)
	testing.expect_value(t, s1, at(2026, 11, 1, 5))
	testing.expect_value(t, e1, at(2026, 11, 1, 6))
	s2, e2, err2 := aggregation_interval(Cycle{kind = .Hourly}, second, table, segs)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, s2, at(2026, 11, 1, 6))
	testing.expect_value(t, e2, at(2026, 11, 1, 7))

	// Half-hour zone: 00:10 UTC is 05:40 in Kolkata, so the hour began 23:30 UTC.
	kdays := build_days(Date{2026, 1, 8}, 6, kolkata_zone)
	defer delete(kdays)
	ksegs := []OffsetSegment{{start = at(2025, 1, 1), end = at(2027, 1, 1), offset_seconds = 19_800}}
	now := at(2026, 1, 10, 0, 10, 30, 5)
	s3, e3, err3 := aggregation_interval(Cycle{kind = .Hourly}, now, DayTable{kdays}, ksegs)
	testing.expect_value(t, err3, Error.None)
	testing.expect_value(t, s3, at(2026, 1, 9, 23, 30))
	testing.expect_value(t, e3, at(2026, 1, 10, 0, 30))
}

@(test)
test_interval_hourly_checks_and_failures :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 1, 8}, 6, utc_zone)
	defer delete(days)
	table := DayTable{days}
	now := at(2026, 1, 10, 12, 30)
	segs := []OffsetSegment{{start = at(2025, 1, 1), end = at(2027, 1, 1), offset_seconds = 0}}
	_, _, err := aggregation_interval(Cycle{kind = .Hourly}, now, table, segs)
	testing.expect_value(t, err, Error.None)

	// No offset segment covering now.
	_, _, e2 := aggregation_interval(Cycle{kind = .Hourly}, now, table, nil)
	testing.expect_value(t, e2, Error.MissingBoundary)
	// Segment half-open end: now == end is not covered.
	short := []OffsetSegment{{start = at(2025, 1, 1), end = now, offset_seconds = 0}}
	_, _, e3 := aggregation_interval(Cycle{kind = .Hourly}, now, table, short)
	testing.expect_value(t, e3, Error.MissingBoundary)
	// The offset disagrees with the day table (local date would be the 11th).
	skew := []OffsetSegment{{start = at(2025, 1, 1), end = at(2027, 1, 1), offset_seconds = 14 * 3600}}
	_, _, e4 := aggregation_interval(Cycle{kind = .Hourly}, now, table, skew)
	testing.expect_value(t, e4, Error.InvalidCalendar)
	// Invalid offset magnitude.
	huge := []OffsetSegment{{start = at(2025, 1, 1), end = at(2027, 1, 1), offset_seconds = 90_000}}
	_, _, e5 := aggregation_interval(Cycle{kind = .Hourly}, now, table, huge)
	testing.expect_value(t, e5, Error.InvalidCalendar)
	// Overlapping segments are rejected even when the offsets agree and even
	// when the overlap does not cover now.
	overlap := []OffsetSegment {
		{start = at(2025, 1, 1), end = at(2026, 6, 1), offset_seconds = 0},
		{start = at(2026, 5, 1), end = at(2027, 1, 1), offset_seconds = 0},
	}
	_, _, e5b := aggregation_interval(Cycle{kind = .Hourly}, now, table, overlap)
	testing.expect_value(t, e5b, Error.InvalidCalendar)
	// Adjacent segments (end == next start) are fine.
	adjacent := []OffsetSegment {
		{start = at(2025, 1, 1), end = at(2026, 1, 1), offset_seconds = 3600},
		{start = at(2026, 1, 1), end = at(2027, 1, 1), offset_seconds = 0},
	}
	_, _, e5c := aggregation_interval(Cycle{kind = .Hourly}, now, table, adjacent)
	testing.expect_value(t, e5c, Error.None)
	// now outside the table.
	_, _, e6 := aggregation_interval(Cycle{kind = .Daily}, at(2027, 1, 1), table, nil)
	testing.expect_value(t, e6, Error.MissingBoundary)
	// Invalid nanoseconds.
	_, _, e7 := aggregation_interval(Cycle{kind = .Daily}, Instant{secs = 0, nanos = 2_000_000_000}, table, nil)
	testing.expect_value(t, e7, Error.InvalidTimestamp)
}

@(test)
test_interval_custom_hours :: proc(t: ^testing.T) {
	now := at(2026, 11, 25, 12, 7, 0, 123)
	s, e, err := aggregation_interval(Cycle{kind = .CustomHours, hours = 240}, now, DayTable{}, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2026, 11, 15, 12, 7, 0, 123)) // fraction preserved
	testing.expect_value(t, e, now)
	_, _, e0 := aggregation_interval(Cycle{kind = .CustomHours, hours = 0}, now, DayTable{}, nil)
	testing.expect_value(t, e0, Error.InvalidCycle)
	// Maximum hours: u32 max * 3600 fits i64 seconds.
	smax, _, emax := aggregation_interval(Cycle{kind = .CustomHours, hours = max(u32)}, now, DayTable{}, nil)
	testing.expect_value(t, emax, Error.None)
	testing.expect_value(t, smax.secs, now.secs - i64(max(u32)) * 3600)
	// Shifting below the representable range fails explicitly.
	low := Instant{secs = I64_MIN + 10}
	_, _, eu := aggregation_interval(Cycle{kind = .CustomHours, hours = 1}, low, DayTable{}, nil)
	testing.expect_value(t, eu, Error.InvalidTimestamp)
}

@(test)
test_interval_month_rollover_and_leap :: proc(t: ^testing.T) {
	days := build_days(Date{2027, 12, 1}, 31 + 31 + 29 + 31, utc_zone) // Dec 2027 .. Mar 2028
	defer delete(days)
	table := DayTable{days}
	s, e, err := aggregation_interval(Cycle{kind = .Monthly}, at(2027, 12, 31, 23, 59, 59), table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2027, 12, 1))
	testing.expect_value(t, e, at(2028, 1, 1))
	s, e, err = aggregation_interval(Cycle{kind = .Monthly}, at(2028, 2, 10), table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2028, 2, 1))
	testing.expect_value(t, e, at(2028, 3, 1)) // 29-day leap February
	// A week whose Monday precedes the table is a missing boundary.
	s, e, err = aggregation_interval(Cycle{kind = .Weekly}, at(2027, 12, 1), table, nil)
	testing.expect_value(t, err, Error.MissingBoundary) // Dec 1 2027 is a Wednesday
	// A month that is not fully covered.
	short := build_days(Date{2028, 2, 1}, 10, utc_zone)
	defer delete(short)
	_, _, err = aggregation_interval(Cycle{kind = .Monthly}, at(2028, 2, 3), DayTable{short}, nil)
	testing.expect_value(t, err, Error.MissingBoundary)
}

@(test)
test_interval_midnight_gap_adapter_boundaries :: proc(t: ^testing.T) {
	// A zone whose midnight does not exist (spring forward at 00:00, such as
	// America/Sao_Paulo before 2019) is resolved by the adapter to the first
	// valid second, so the day starts at 01:00 local: 03:00 UTC with -2h.
	// The core only checks structure, so an adapter-supplied 23-hour day is
	// a legal table.
	d0 := DayBoundary{date = Date{2018, 11, 3}, start = at(2018, 11, 3, 3), end = at(2018, 11, 4, 3)}
	d1 := DayBoundary{date = Date{2018, 11, 4}, start = at(2018, 11, 4, 3), end = at(2018, 11, 5, 2)}
	d2 := DayBoundary{date = Date{2018, 11, 5}, start = at(2018, 11, 5, 2), end = at(2018, 11, 6, 2)}
	days := []DayBoundary{d0, d1, d2}
	table := DayTable{days}
	testing.expect_value(t, day_table_validate(table), Error.None)
	s, e, err := aggregation_interval(Cycle{kind = .Daily}, at(2018, 11, 4, 12), table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2018, 11, 4, 3))
	testing.expect_value(t, e, at(2018, 11, 5, 2))
}

nepal_zone :: proc(d: Date) -> i64 {
	return 20_700 // +05:45
}

@(test)
test_interval_quarter_hour_zone :: proc(t: ^testing.T) {
	// Nepal (+05:45): 00:10 UTC on Jan 10 is 05:55 local, so the local hour
	// began at 05:00 local = 23:15 UTC on Jan 9. The day starts 18:15 UTC.
	days := build_days(Date{2026, 1, 8}, 6, nepal_zone)
	defer delete(days)
	table := DayTable{days}
	offs := [1]OffsetSegment{{start = at(2026, 1, 1), end = at(2026, 2, 1), offset_seconds = 20_700}}
	now := at(2026, 1, 10, 0, 10, 30, 5)
	s, e, err := aggregation_interval(Cycle{kind = .Hourly}, now, table, offs[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, s, at(2026, 1, 9, 23, 15))
	testing.expect_value(t, e, at(2026, 1, 10, 0, 15))
	ds, de, derr := aggregation_interval(Cycle{kind = .Daily}, now, table, offs[:])
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, ds, at(2026, 1, 9, 18, 15))
	testing.expect_value(t, de, at(2026, 1, 10, 18, 15))
	// UTC-only arithmetic would wrongly start the hour at 00:00 UTC.
	testing.expect(t, s != at(2026, 1, 10, 0), "hour start honors the quarter-hour offset")
}

@(test)
test_interval_midnight_fold_adapter_boundaries :: proc(t: ^testing.T) {
	// Clocks go back from 01:00 to 00:00 on Jan 10 (offset -4h then -5h), so
	// local midnight occurs twice. The adapter resolves it to the earlier
	// instant, 04:00 UTC, and the day is 25 hours long.
	days := []DayBoundary {
		{date = Date{2026, 1, 9}, start = at(2026, 1, 9, 4), end = at(2026, 1, 10, 4)},
		{date = Date{2026, 1, 10}, start = at(2026, 1, 10, 4), end = at(2026, 1, 11, 5)},
		{date = Date{2026, 1, 11}, start = at(2026, 1, 11, 5), end = at(2026, 1, 12, 5)},
	}
	table := DayTable{days}
	testing.expect_value(t, day_table_validate(table), Error.None)
	offs := [2]OffsetSegment {
		{start = at(2026, 1, 1), end = at(2026, 1, 10, 5), offset_seconds = -4 * 3600},
		{start = at(2026, 1, 10, 5), end = at(2026, 2, 1), offset_seconds = -5 * 3600},
	}
	// Both occurrences of 00:30 local keep their own hour.
	s1, e1, err1 := aggregation_interval(Cycle{kind = .Hourly}, at(2026, 1, 10, 4, 30), table, offs[:])
	testing.expect_value(t, err1, Error.None)
	testing.expect_value(t, s1, at(2026, 1, 10, 4))
	testing.expect_value(t, e1, at(2026, 1, 10, 5))
	s2, e2, err2 := aggregation_interval(Cycle{kind = .Hourly}, at(2026, 1, 10, 5, 30), table, offs[:])
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, s2, at(2026, 1, 10, 5))
	testing.expect_value(t, e2, at(2026, 1, 10, 6))
	// The daily cycle spans the earlier midnight through the next one for
	// an instant in the repeated hour as well.
	ds, de, derr := aggregation_interval(Cycle{kind = .Daily}, at(2026, 1, 10, 5, 30), table, offs[:])
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, ds, at(2026, 1, 10, 4))
	testing.expect_value(t, de, at(2026, 1, 11, 5))
	// A table that starts the day at the later midnight leaves a gap.
	bad := []DayBoundary {
		{date = Date{2026, 1, 9}, start = at(2026, 1, 9, 4), end = at(2026, 1, 10, 4)},
		{date = Date{2026, 1, 10}, start = at(2026, 1, 10, 5), end = at(2026, 1, 11, 5)},
	}
	testing.expect_value(t, day_table_validate(DayTable{bad}), Error.InvalidCalendar)
}

@(test)
test_offsets_validate_overlap_semantics :: proc(t: ^testing.T) {
	seg :: proc(a, b: i64, off: i32 = 0) -> OffsetSegment {
		return OffsetSegment{start = Instant{secs = a}, end = Instant{secs = b}, offset_seconds = off}
	}
	ok := []OffsetSegment{seg(100, 200), seg(0, 100), seg(200, 300, 3600)} // unsorted but disjoint
	testing.expect_value(t, offsets_validate(ok), Error.None)
	testing.expect_value(t, offsets_validate(nil), Error.None)
	overlap := []OffsetSegment{seg(0, 100), seg(300, 400), seg(99, 150)}
	testing.expect_value(t, offsets_validate(overlap), Error.InvalidCalendar)
	nested := []OffsetSegment{seg(0, 1000), seg(10, 20), seg(500, 600)}
	testing.expect_value(t, offsets_validate(nested), Error.InvalidCalendar)
	dup := []OffsetSegment{seg(0, 100), seg(0, 100)}
	testing.expect_value(t, offsets_validate(dup), Error.InvalidCalendar)
	empty := []OffsetSegment{seg(5, 5)}
	testing.expect_value(t, offsets_validate(empty), Error.InvalidCalendar)
	big := make([]OffsetSegment, 2000)
	defer delete(big)
	for i in 0 ..< len(big) {
		j := (i * 7919) % len(big)
		big[i] = seg(i64(j) * 10, i64(j) * 10 + 10)
	}
	testing.expect_value(t, offsets_validate(big), Error.None)
	big[1999] = seg(big[0].start.secs + 5, big[0].start.secs + 15)
	testing.expect_value(t, offsets_validate(big), Error.InvalidCalendar)
}
