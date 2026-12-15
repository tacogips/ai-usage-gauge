#+test
package usage_windows

import "core:testing"

NOV :: proc(d: u8) -> Date {
	return Date{2026, 11, d}
}

@(test)
test_exact_event_cost_half_open_windows :: proc(t: ^testing.T) {
	events := []PricedEvent {
		ev(at(2026, 11, 25, 11, 6), dec(t, "1")),
		ev(at(2026, 11, 25, 11, 7), dec(t, "2"), directory = some_string("d1")),
		ev(at(2026, 11, 25, 11, 8), dec(t, "3")),
		ev(at(2026, 11, 25, 12, 7), dec(t, "4")),
	}
	start := at(2026, 11, 25, 11, 7)
	end := at(2026, 11, 25, 12, 7)
	got, err := exact_event_cost(events, start, end, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "5"))

	// Selected directory.
	only, e2 := exact_event_cost(events, start, end, []string{"d1"})
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, only, dec(t, "2"))
	// Duplicate selectors never multiply a cost.
	dup, e3 := exact_event_cost(events, start, end, []string{"d1", "d1", "d1"})
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, dup, dec(t, "2"))

	// Plus or minus one nanosecond around each endpoint.
	before_start := Instant{secs = start.secs - 1, nanos = 999_999_999}
	after_start := Instant{secs = start.secs, nanos = 1}
	end_minus := Instant{secs = end.secs - 1, nanos = 999_999_999}
	end_plus := Instant{secs = end.secs, nanos = 1}
	v1, _ := exact_event_cost(events, before_start, end, nil)
	testing.expect_value(t, v1, dec(t, "5")) // includes 11:07 sharp
	v2, _ := exact_event_cost(events, after_start, end, nil)
	testing.expect_value(t, v2, dec(t, "3")) // 11:07 sharp excluded
	v3, _ := exact_event_cost(events, start, end_minus, nil)
	testing.expect_value(t, v3, dec(t, "5"))
	v4, _ := exact_event_cost(events, start, end_plus, nil)
	testing.expect_value(t, v4, dec(t, "9")) // the 12:07 event is now inside

	// Adjacent splits add up; empty and reversed windows are zero.
	mid := at(2026, 11, 25, 11, 30)
	l, _ := exact_event_cost(events, start, mid, nil)
	r, _ := exact_event_cost(events, mid, end, nil)
	sum, _ := decimal_add(l, r)
	testing.expect_value(t, sum, got)
	z1, e5 := exact_event_cost(events, start, start, nil)
	testing.expect_value(t, e5, Error.None)
	testing.expect_value(t, z1, Decimal{})
	z2, _ := exact_event_cost(events, end, start, nil)
	testing.expect_value(t, z2, Decimal{})
}

@(test)
test_exact_scan_filters_and_validation :: proc(t: ^testing.T) {
	events := []PricedEvent {
		ev(at(2026, 11, 25, 1), dec(t, "1")), // absent directory
		ev(at(2026, 11, 25, 1), dec(t, "2"), directory = some_string("")),
		ev(at(2026, 11, 25, 1), dec(t, "4"), directory = some_string("a")),
	}
	start := at(2026, 11, 25)
	end := at(2026, 11, 26)
	all, _ := exact_event_cost(events, start, end, nil)
	testing.expect_value(t, all, dec(t, "7")) // empty set accepts every row
	absent_only, _ := exact_event_cost(events, start, end, []string{""})
	testing.expect_value(t, absent_only, dec(t, "2")) // present-empty differs from absent
	none, _ := exact_event_cost(events, start, end, []string{"zzz"})
	testing.expect_value(t, none, Decimal{})

	bad := []PricedEvent{ev(Instant{secs = 0, nanos = 1_000_000_000}, dec(t, "1"))}
	_, e1 := exact_event_cost(bad, start, end, nil)
	testing.expect_value(t, e1, Error.InvalidTimestamp)
	badcost := []PricedEvent{ev(at(2026, 11, 25, 1), Decimal{mag = 10, scale = 1})} // not canonical
	_, e2 := exact_event_cost(badcost, start, end, nil)
	testing.expect_value(t, e2, Error.InvalidDecimal)
	// start >= end returns zero before any row is inspected.
	z, e3 := exact_event_cost(bad, end, start, nil)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, z, Decimal{})
	// Overflow is an error, not a saturated sum.
	max := dec(t, "79228162514264337593543950335")
	big := []PricedEvent{ev(at(2026, 11, 25, 1), max), ev(at(2026, 11, 25, 2), dec(t, "1"))}
	_, e4 := exact_event_cost(big, start, end, nil)
	testing.expect_value(t, e4, Error.CostOverflow)
}

@(test)
test_exact_session_cost :: proc(t: ^testing.T) {
	rows := []SessionRecord {
		sess(at(2026, 11, 25, 11, 0), dec(t, "1"), directory = some_string("x")),
		sess(at(2026, 11, 25, 11, 15), dec(t, "2"), directory = some_string("y")),
		sess(at(2026, 11, 25, 11, 30), dec(t, "4"), machine = "box"),
	}
	got, err := exact_session_cost(rows, at(2026, 11, 25, 11, 15), at(2026, 11, 25, 11, 31), nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "6"))
	only, _ := exact_session_cost(rows, at(2026, 11, 25), at(2026, 11, 26), []string{"y"})
	testing.expect_value(t, only, dec(t, "2"))
	empty := []SessionRecord{sess(at(2026, 11, 25), dec(t, "1"), machine = "")}
	_, e2 := exact_session_cost(empty, at(2026, 11, 25), at(2026, 11, 26), nil)
	testing.expect_value(t, e2, Error.InvalidPartition)
}

// ---------------------------------------------------------------- legacy logic

@(test)
test_legacy_decision_matrix :: proc(t: ^testing.T) {
	raw := []PricedEvent{ev(at(2026, 11, 20, 1), dec(t, "6"), tokens = 5), ev(at(2026, 11, 20, 2), dec(t, "4"), tokens = 5)}
	d, err := legacy_partition_decision(nil, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, d, LegacyDecision.Absent)

	// Missing daily rows.
	d, _ = legacy_partition_decision(nil, raw)
	testing.expect_value(t, d, LegacyDecision.PartialOrUnverifiable)
	// Equal totals.
	good := []DailyRecord{daily(NOV(20), dec(t, "8"), tokens = 10)}
	d, _ = legacy_partition_decision(good, raw)
	testing.expect_value(t, d, LegacyDecision.Complete)
	// Multiple daily rows add up.
	two := []DailyRecord{daily(NOV(20), dec(t, "3"), tokens = 4), daily(NOV(20), dec(t, "5"), tokens = 6)}
	d, _ = legacy_partition_decision(two, raw)
	testing.expect_value(t, d, LegacyDecision.Complete)
	// Same total, swapped components.
	swapped := []DailyRecord{daily(NOV(20), dec(t, "8"))}
	swapped[0].output_tokens = 10
	d, _ = legacy_partition_decision(swapped, raw)
	testing.expect_value(t, d, LegacyDecision.PartialOrUnverifiable)
	// All zero tokens: complete only when both full costs are zero.
	zraw := []PricedEvent{ev(at(2026, 11, 20, 1), Decimal{})}
	zdaily := []DailyRecord{daily(NOV(20), Decimal{})}
	d, _ = legacy_partition_decision(zdaily, zraw)
	testing.expect_value(t, d, LegacyDecision.Complete)
	zraw2 := []PricedEvent{ev(at(2026, 11, 20, 1), dec(t, "1"))}
	d, _ = legacy_partition_decision(zdaily, zraw2)
	testing.expect_value(t, d, LegacyDecision.PartialOrUnverifiable)
	zdaily2 := []DailyRecord{daily(NOV(20), dec(t, "1"))}
	d, _ = legacy_partition_decision(zdaily2, zraw)
	testing.expect_value(t, d, LegacyDecision.PartialOrUnverifiable)

	// Token component overflow is an error, not a decision.
	huge := []PricedEvent{ev(at(2026, 11, 20, 1), dec(t, "1"))}
	huge[0].input_tokens = U64_MAX
	huge[0].output_tokens = 1
	_, e := legacy_partition_decision(good, huge)
	testing.expect_value(t, e, Error.TokenOverflow)
}

@(test)
test_partition_cost_allocation :: proc(t: ^testing.T) {
	// Weights 1 and 3 allocate 8 as 2 and 6 before filtering.
	raw := []PricedEvent {
		ev(at(2026, 11, 20, 1), dec(t, "1"), directory = some_string("a"), tokens = 5),
		ev(at(2026, 11, 20, 2), dec(t, "3"), directory = some_string("b"), tokens = 5),
	}
	cached := []DailyRecord{daily(NOV(20), dec(t, "8"), tokens = 10)}
	part := RollingPartition{raw = raw, cached_daily = cached}
	day0 := at(2026, 11, 20)
	day1 := at(2026, 11, 21)
	all, err := partition_cost(part, day0, day1, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, all, dec(t, "8"))
	a, _ := partition_cost(part, day0, day1, []string{"a"})
	testing.expect_value(t, a, dec(t, "2"))
	b, _ := partition_cost(part, day0, day1, []string{"b"})
	testing.expect_value(t, b, dec(t, "6"))
	// Disjoint selections covering every row recover the cached cost.
	ab, _ := decimal_add(a, b)
	testing.expect_value(t, ab, all)
	// Interval restricts after allocation: only the first row.
	early, _ := partition_cost(part, day0, at(2026, 11, 20, 2), nil)
	testing.expect_value(t, early, dec(t, "2"))

	// Reversed chronology: the final row is the last in caller order.
	rev := []PricedEvent{raw[1], raw[0]}
	rpart := RollingPartition{raw = rev, cached_daily = cached}
	rb, _ := partition_cost(rpart, day0, day1, []string{"b"})
	testing.expect_value(t, rb, dec(t, "6")) // 8*3/4 = 6, final = 2
	ra, _ := partition_cost(rpart, day0, day1, []string{"a"})
	testing.expect_value(t, ra, dec(t, "2"))
}

@(test)
test_partition_cost_zero_weight_and_inexact :: proc(t: ^testing.T) {
	// Zero weight: every nonfinal share is zero; the final row takes it all.
	raw := []PricedEvent {
		ev(at(2026, 11, 20, 1), Decimal{}, directory = some_string("a"), tokens = 3),
		ev(at(2026, 11, 20, 2), Decimal{}, directory = some_string("b"), tokens = 3),
	}
	cached := []DailyRecord{daily(NOV(20), dec(t, "5"), tokens = 6)}
	part := RollingPartition{raw = raw, cached_daily = cached}
	d0 := at(2026, 11, 20)
	d1 := at(2026, 11, 21)
	a, err := partition_cost(part, d0, d1, []string{"a"})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, a, Decimal{})
	b, _ := partition_cost(part, d0, d1, []string{"b"})
	testing.expect_value(t, b, dec(t, "5"))

	// 1 * 1 / 3 is not a finite decimal: explicit error, even for an
	// unselected row, because every allocation is checked first.
	raw3 := []PricedEvent {
		ev(at(2026, 11, 20, 1), dec(t, "1"), directory = some_string("a"), tokens = 1),
		ev(at(2026, 11, 20, 2), dec(t, "2"), directory = some_string("b"), tokens = 1),
	}
	cached3 := []DailyRecord{daily(NOV(20), dec(t, "1"), tokens = 2)}
	part3 := RollingPartition{raw = raw3, cached_daily = cached3}
	_, e3 := partition_cost(part3, d0, d1, []string{"b"})
	testing.expect_value(t, e3, Error.InexactCost)
	// An empty window still checks the whole partition first.
	_, e4 := partition_cost(part3, d0, d0, nil)
	testing.expect_value(t, e4, Error.InexactCost)

	// native_or_today always selects raw, even if empty.
	nat, e5 := partition_cost(RollingPartition{raw = raw3, native_or_today = true}, d0, d1, nil)
	testing.expect_value(t, e5, Error.None)
	testing.expect_value(t, nat, dec(t, "3"))
	nothing, e6 := partition_cost(RollingPartition{cached_daily = cached3, native_or_today = true}, d0, d1, nil)
	testing.expect_value(t, e6, Error.None)
	testing.expect_value(t, nothing, Decimal{})
}

@(test)
test_partition_partial_uses_retained_sessions :: proc(t: ^testing.T) {
	// Cached daily says 4 but the raw log holds 10: partial. The retained
	// sessions are authoritative: 10 in total, 6 for the deleted directory.
	raw := []PricedEvent{ev(at(2026, 11, 20, 1), dec(t, "10"), directory = some_string("kept"), tokens = 10)}
	cached := []DailyRecord{daily(NOV(20), dec(t, "4"), tokens = 4)}
	sessions := []SessionRecord {
		sess(at(2026, 11, 20, 0, 15), dec(t, "4"), directory = some_string("kept")),
		sess(at(2026, 11, 20, 0, 30), dec(t, "6"), directory = some_string("deleted")),
	}
	part := RollingPartition{raw = raw, cached_daily = cached, cached_sessions = sessions}
	d0 := at(2026, 11, 20)
	d1 := at(2026, 11, 21)
	all, err := partition_cost(part, d0, d1, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, all, dec(t, "10"))
	del, _ := partition_cost(part, d0, d1, []string{"deleted"})
	testing.expect_value(t, del, dec(t, "6"))
}

// ------------------------------------------------------------------ selected period

Fixture :: struct {
	days: []DayBoundary,
}

utc_fixture :: proc() -> Fixture {
	return Fixture{days = build_days(Date{2026, 11, 10}, 21, utc_zone)}
}

@(test)
test_selected_period_retention_scenario :: proc(t: ^testing.T) {
	fx := utc_fixture()
	defer delete(fx.days)
	table := DayTable{fx.days}
	now := at(2026, 11, 25, 12, 7)
	cycle := Cycle{kind = .CustomHours, hours = 240}
	start, end, ierr := aggregation_interval(cycle, now, table, nil)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, start, at(2026, 11, 15, 12, 7))

	raw := []PricedEvent {
		ev(at(2026, 11, 15, 12, 6), dec(t, "100")), // before start
		ev(at(2026, 11, 15, 12, 8), dec(t, "2")),
		ev(at(2026, 11, 25, 9), dec(t, "5")), // today
	}
	dailies := []DailyRecord{daily(NOV(16), dec(t, "4")), daily(NOV(12), dec(t, "1000"))}
	inputs := RollingInputs {
		local_raw_events = raw,
		daily_metrics    = dailies,
		today            = NOV(25),
		retention_floor  = NOV(17),
	}
	got, err := selected_period_cost(cycle, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "11"))

	// Exact floor: Nov 16 is no longer before the floor, so the cached daily
	// is not used; with no raw or sessions for that day it contributes zero.
	inputs.retention_floor = NOV(16)
	got, err = selected_period_cost(cycle, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "7"))

	// A noncustom cycle never takes the interior shortcut.
	inputs.retention_floor = NOV(17)
	got, err = selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "7"))

	// Midnight end: the last touched day is the day before.
	got, err = selected_period_cost(cycle, start, at(2026, 11, 25), inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "6")) // Nov 16 cached 4 + Nov 15 raw 2; today excluded

	// With a directory filter the interior day uses only matching sessions.
	sessions := []SessionRecord {
		sess(at(2026, 11, 16, 3), dec(t, "1.5"), directory = some_string("x")),
		sess(at(2026, 11, 16, 4), dec(t, "2.5"), directory = some_string("y")),
		sess(at(2026, 11, 16, 5), dec(t, "9")), // absent directory
	}
	inputs.session_metrics = sessions
	inputs.local_raw_events = raw
	got, err = selected_period_cost(cycle, start, end, inputs, table, []string{"x"})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "1.5"))
	// Unfiltered interior day uses the daily total, not the sessions.
	got, err = selected_period_cost(cycle, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "11"))
}

@(test)
test_selected_period_watermark :: proc(t: ^testing.T) {
	fx := utc_fixture()
	defer delete(fx.days)
	table := DayTable{fx.days}
	today := NOV(25)
	w := at(2026, 11, 25, 8)
	sessions := []SessionRecord {
		sess(at(2026, 11, 25, 7, 45), dec(t, "40")),
		sess(Instant{secs = w.secs - 1, nanos = 999_999_999}, dec(t, "1")), // just before w
		sess(w, dec(t, "7")), // at w: belongs to the live range
	}
	raw := []PricedEvent {
		ev(at(2026, 11, 25, 7, 50), dec(t, "15")), // duplicated recent: before w, ignored
		ev(w, dec(t, "15")),
		ev(at(2026, 11, 25, 9), dec(t, "20")),
	}
	inputs := RollingInputs {
		local_raw_events   = raw,
		session_metrics    = sessions,
		today              = today,
		retention_floor    = NOV(1),
		has_watermark      = true,
		live_day_watermark = w,
	}
	start := at(2026, 11, 25)
	end := at(2026, 11, 25, 12)
	got, err := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	// 40 + 1 cached before w, 15 + 20 raw at or after w.
	testing.expect_value(t, got, dec(t, "76"))

	// Without a watermark raw wins on today, as the raw log is authoritative.
	inputs.has_watermark = false
	got, err = selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "50")) // 15 + 15 + 20

	// Startup pre-seed: no raw yet, sessions answer.
	inputs.local_raw_events = nil
	got, err = selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "48")) // 40 + 1 + 7

	// Cached 40 plus duplicated recent 15 gives 55.
	inputs.has_watermark = true
	inputs.local_raw_events = []PricedEvent{ev(at(2026, 11, 25, 7, 55), dec(t, "15")), ev(w, dec(t, "15"))}
	inputs.session_metrics = []SessionRecord{sess(at(2026, 11, 25, 7, 45), dec(t, "40"))}
	got, err = selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "55"))
}

@(test)
test_watermark_validation :: proc(t: ^testing.T) {
	fx := utc_fixture()
	defer delete(fx.days)
	table := DayTable{fx.days}
	inputs := RollingInputs {
		today              = NOV(25),
		retention_floor    = NOV(1),
		has_watermark      = true,
		live_day_watermark = at(2026, 11, 25, 8, 7), // not a quarter hour
	}
	start := at(2026, 11, 25)
	end := at(2026, 11, 26)
	_, e1 := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, e1, Error.InvalidWatermark)
	inputs.live_day_watermark = at(2026, 11, 25, 8, 0, 0, 1) // nonzero nanoseconds
	_, e2 := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, e2, Error.InvalidWatermark)
	inputs.live_day_watermark = at(2026, 11, 24, 23, 45) // before today
	_, e3 := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, e3, Error.InvalidWatermark)
	inputs.live_day_watermark = at(2026, 11, 26, 0, 15) // after today's end
	_, e4 := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, e4, Error.InvalidWatermark)
	// Both day endpoints are accepted.
	inputs.live_day_watermark = at(2026, 11, 25)
	_, e5 := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, e5, Error.None)
	inputs.live_day_watermark = at(2026, 11, 26)
	_, e6 := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, e6, Error.None)
	// Today outside the table cannot validate a watermark.
	inputs.today = Date{2030, 1, 1}
	_, e7 := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, e7, Error.MissingBoundary)
}

@(test)
test_selected_period_historical_and_legacy_precedence :: proc(t: ^testing.T) {
	fx := utc_fixture()
	defer delete(fx.days)
	table := DayTable{fx.days}
	start := at(2026, 11, 18)
	end := at(2026, 11, 20)
	raw := []PricedEvent{ev(at(2026, 11, 18, 5), dec(t, "3"), tokens = 3)}
	sessions := []SessionRecord{sess(at(2026, 11, 18, 5), dec(t, "9"))}
	dailies := []DailyRecord{daily(NOV(18), dec(t, "3"), tokens = 3)}
	legacy_days := []Date{NOV(19)}
	base := RollingInputs {
		local_raw_events  = raw,
		daily_metrics     = dailies,
		session_metrics   = sessions,
		legacy_local_days = legacy_days,
		today             = NOV(25),
		retention_floor   = NOV(1),
	}
	cycle := Cycle{kind = .Daily}
	// Other historical day, no watermark, raw exists: raw wins.
	got, err := selected_period_cost(cycle, start, end, base, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "3"))
	// With a watermark historical days use cached sessions.
	with_w := base
	with_w.has_watermark = true
	with_w.live_day_watermark = at(2026, 11, 25, 6)
	got, err = selected_period_cost(cycle, start, end, with_w, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "9"))
	// Legacy override: the day is legacy, so the complete-partition logic runs
	// even though a watermark is set; raw (3) matches daily (3), so Complete
	// and the cached 3 is allocated to the single raw row.
	leg := base
	leg.has_watermark = true
	leg.live_day_watermark = at(2026, 11, 25, 6)
	leg.legacy_local_days = []Date{NOV(18)}
	got, err = selected_period_cost(cycle, start, end, leg, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "3"))
	// A legacy day that is also today is not legacy.
	both := base
	both.today = NOV(18)
	both.legacy_local_days = []Date{NOV(18)}
	got, err = selected_period_cost(cycle, start, end, both, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "3")) // today raw
}

@(test)
test_selected_period_remote_and_local_sources :: proc(t: ^testing.T) {
	fx := utc_fixture()
	defer delete(fx.days)
	table := DayTable{fx.days}
	sessions := []SessionRecord {
		sess(at(2026, 11, 20, 1), dec(t, "10"), machine = "box"), // remote once
		sess(at(2026, 11, 20, 1), dec(t, "20"), machine = "box", directory = some_string("d")),
		sess(at(2026, 11, 22, 1), dec(t, "30"), machine = "box"), // outside the window
	}
	dailies := []DailyRecord{daily(NOV(20), dec(t, "500"), machine = "box")} // remote daily is ignored
	inputs := RollingInputs {
		daily_metrics   = dailies,
		session_metrics = sessions,
		today           = NOV(25),
		retention_floor = NOV(1),
	}
	start := at(2026, 11, 20)
	end := at(2026, 11, 21)
	got, err := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "30"))
	filtered, _ := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, []string{"d"})
	testing.expect_value(t, filtered, dec(t, "20"))
	// Remote session rows do not need table coverage.
	far := RollingInputs {
		session_metrics = []SessionRecord{sess(at(2030, 1, 1), dec(t, "1"), machine = "box")},
		today           = NOV(25),
		retention_floor = NOV(1),
	}
	z, e2 := selected_period_cost(Cycle{kind = .Daily}, start, end, far, table, nil)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, z, Decimal{})
}

@(test)
test_selected_period_errors_and_empty_days :: proc(t: ^testing.T) {
	fx := utc_fixture()
	defer delete(fx.days)
	table := DayTable{fx.days}
	inputs := RollingInputs{today = NOV(25), retention_floor = NOV(1)}
	cycle := Cycle{kind = .Daily}
	// Empty and reversed windows return zero before calendar lookup, so even
	// an unusable table is not consulted.
	z1, e1 := selected_period_cost(cycle, at(2026, 11, 20), at(2026, 11, 20), inputs, DayTable{}, nil)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, z1, Decimal{})
	z2, e2 := selected_period_cost(cycle, at(2026, 11, 21), at(2026, 11, 20), inputs, DayTable{}, nil)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, z2, Decimal{})
	// A nonempty window needs coverage.
	_, e3 := selected_period_cost(cycle, at(2026, 11, 20), at(2026, 11, 21), inputs, DayTable{}, nil)
	testing.expect_value(t, e3, Error.MissingBoundary)
	_, e4 := selected_period_cost(cycle, at(2026, 11, 20), at(2026, 12, 25), inputs, table, nil)
	testing.expect_value(t, e4, Error.MissingBoundary)
	// End at the final exclusive boundary is allowed.
	last_end := table.days[len(table.days) - 1].end
	z3, e5 := selected_period_cost(cycle, at(2026, 11, 29), last_end, inputs, table, nil)
	testing.expect_value(t, e5, Error.None)
	testing.expect_value(t, z3, Decimal{})
	// Empty days are valid days.
	z4, e6 := selected_period_cost(cycle, at(2026, 11, 10), at(2026, 11, 20), inputs, table, nil)
	testing.expect_value(t, e6, Error.None)
	testing.expect_value(t, z4, Decimal{})
	// Invalid cycle, invalid nanos, bad inputs.
	_, e7 := selected_period_cost(Cycle{kind = .CustomHours}, at(2026, 11, 20), at(2026, 11, 21), inputs, table, nil)
	testing.expect_value(t, e7, Error.InvalidCycle)
	_, e8 := selected_period_cost(cycle, Instant{nanos = 1_000_000_000}, at(2026, 11, 21), inputs, table, nil)
	testing.expect_value(t, e8, Error.InvalidTimestamp)
	badday := inputs
	badday.today = Date{2026, 2, 30}
	_, e9 := selected_period_cost(cycle, at(2026, 11, 20), at(2026, 11, 21), badday, table, nil)
	testing.expect_value(t, e9, Error.InvalidCalendar)
	// A structurally broken table is rejected.
	broken := build_days(Date{2026, 11, 10}, 5, utc_zone)
	defer delete(broken)
	broken[2].start.secs += 5
	_, e10 := selected_period_cost(cycle, at(2026, 11, 11), at(2026, 11, 12), inputs, DayTable{broken}, nil)
	testing.expect_value(t, e10, Error.InvalidCalendar)
}

@(test)
test_selected_day_and_reset_cycle_cost :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 2, 25}, 45, ny_zone)
	defer delete(days)
	table := DayTable{days}
	// Events around the New York spring-forward day (23 hours long).
	raw := []PricedEvent {
		ev(at(2026, 3, 8, 4, 59), dec(t, "1")), // Mar 7 local 23:59
		ev(at(2026, 3, 8, 5), dec(t, "2")), // Mar 8 local 00:00
		ev(at(2026, 3, 9, 3, 59), dec(t, "4")), // Mar 8 local 23:59 EDT
		ev(at(2026, 3, 9, 4), dec(t, "8")), // Mar 9 local 00:00
	}
	inputs := RollingInputs {
		local_raw_events = raw,
		today            = Date{2026, 3, 8},
		retention_floor  = Date{2026, 1, 1},
	}
	got, err := selected_day_cost(Date{2026, 3, 8}, inputs, table, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, dec(t, "6"))
	// Supplied today is independent of the selected date.
	other, e2 := selected_day_cost(Date{2026, 3, 9}, inputs, table, nil)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, other, dec(t, "8"))
	_, e3 := selected_day_cost(Date{2027, 1, 1}, inputs, table, nil)
	testing.expect_value(t, e3, Error.MissingBoundary)

	segs := []OffsetSegment{{start = at(2026, 3, 8, 7), end = at(2026, 11, 1, 6), offset_seconds = -4 * 3600}}
	now := at(2026, 3, 8, 16, 30)
	daily_cost, e4 := reset_cycle_cost(Cycle{kind = .Daily}, now, segs, inputs, table, nil)
	testing.expect_value(t, e4, Error.None)
	testing.expect_value(t, daily_cost, dec(t, "6"))
	weekly, e5 := reset_cycle_cost(Cycle{kind = .Weekly}, now, segs, inputs, table, nil)
	testing.expect_value(t, e5, Error.None)
	testing.expect_value(t, weekly, dec(t, "7")) // Mar 2 05:00Z .. Mar 9 04:00Z excludes the Mar 9 event
}

@(test)
test_snapshot_clone_matches_borrowed :: proc(t: ^testing.T) {
	fx := utc_fixture()
	defer delete(fx.days)
	table := DayTable{fx.days}
	raw := []PricedEvent{ev(at(2026, 11, 25, 1), dec(t, "2"), agent = "ag", model = "mo", directory = some_string("dir"))}
	sessions := []SessionRecord{sess(at(2026, 11, 24, 1), dec(t, "3"), machine = "box")}
	inputs := RollingInputs {
		local_raw_events  = raw,
		session_metrics   = sessions,
		legacy_local_days = []Date{NOV(3)},
		today             = NOV(25),
		retention_floor   = NOV(1),
	}
	snap, err := snapshot_clone(inputs)
	testing.expect_value(t, err, Error.None)
	defer snapshot_destroy(&snap)
	start := at(2026, 11, 24)
	end := at(2026, 11, 26)
	a, ea := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, nil)
	b, eb := selected_period_cost_snapshot(Cycle{kind = .Daily}, start, end, &snap, table, nil)
	testing.expect_value(t, ea, Error.None)
	testing.expect_value(t, eb, Error.None)
	testing.expect_value(t, a, b)
	testing.expect_value(t, a, dec(t, "5"))
	// The copies do not alias the originals.
	testing.expect(t, raw_data(snap.inputs.local_raw_events[0].agent) != raw_data(raw[0].agent), "deep copy")
}
