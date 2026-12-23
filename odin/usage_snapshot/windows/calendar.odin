package usage_snapshot_windows

// Gregorian dates, validated local-day boundary tables and reset cycles.
//
// This package never reads a time zone database. A caller-side zone adapter
// resolves every local day to UTC boundaries and passes them as a DayTable.
// Adapter obligations (the core can verify structure but not zone history):
//   * an ambiguous local midnight resolves to the earlier instant;
//   * a nonexistent midnight resolves to the first valid local second within
//     the following 86,399 seconds, or the adapter fails;
//   * a local date skipped entirely by the zone is not representable.

DATE_MIN_YEAR :: i32(-9999)
DATE_MAX_YEAR :: i32(9999)

Date :: struct {
	year:  i32,
	month: u8,
	day:   u8,
}

is_leap_year :: proc(year: i32) -> bool {
	return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

days_in_month :: proc(year: i32, month: u8) -> u8 {
	switch month {
	case 1, 3, 5, 7, 8, 10, 12:
		return 31
	case 4, 6, 9, 11:
		return 30
	case 2:
		return 29 if is_leap_year(year) else 28
	}
	return 0
}

date_valid :: proc(d: Date) -> bool {
	if d.year < DATE_MIN_YEAR || d.year > DATE_MAX_YEAR {
		return false
	}
	if d.month < 1 || d.month > 12 || d.day < 1 {
		return false
	}
	return d.day <= days_in_month(d.year, d.month)
}

// Days since 1970-01-01 of a valid date (proleptic Gregorian).
date_ordinal :: proc(d: Date) -> i64 {
	y := i64(d.year)
	m := i64(d.month)
	if m <= 2 {
		y -= 1
	}
	era := (y if y >= 0 else y - 399) / 400
	yoe := y - era * 400
	shifted := m - 3 if m > 2 else m + 9
	doy := (153 * shifted + 2) / 5 + i64(d.day) - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146_097 + doe - 719_468
}

date_from_ordinal :: proc(ordinal: i64) -> Date {
	z := ordinal + 719_468
	era := (z if z >= 0 else z - 146_096) / 146_097
	doe := z - era * 146_097
	yoe := (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
	y := yoe + era * 400
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	day := doy - (153 * mp + 2) / 5 + 1
	month := mp + 3 if mp < 10 else mp - 9
	if month <= 2 {
		y += 1
	}
	return Date{year = i32(y), month = u8(month), day = u8(day)}
}

date_less :: proc(a, b: Date) -> bool {
	return date_ordinal(a) < date_ordinal(b)
}

date_equal :: proc(a, b: Date) -> bool {
	return a.year == b.year && a.month == b.month && a.day == b.day
}

// Next calendar day; false at the last representable day.
date_succ :: proc(d: Date) -> (Date, bool) {
	next := date_from_ordinal(date_ordinal(d) + 1)
	if !date_valid(next) {
		return Date{}, false
	}
	return next, true
}

// Days from Monday (0) through Sunday (6). 1970-01-01 was a Thursday.
date_weekday_from_monday :: proc(d: Date) -> int {
	return int(floor_mod_i64(date_ordinal(d) + 3, 7))
}

// Strict YYYY-MM-DD with years 0000 through 9999.
date_parse :: proc(text: string) -> (Date, Error) {
	if len(text) != 10 || text[4] != '-' || text[7] != '-' {
		return Date{}, .InvalidCalendar
	}
	digit :: proc(c: u8) -> (int, bool) {
		if c < '0' || c > '9' {
			return 0, false
		}
		return int(c - '0'), true
	}
	positions := [8]int{0, 1, 2, 3, 5, 6, 8, 9}
	vals: [8]int
	for p, k in positions {
		v, ok := digit(text[p])
		if !ok {
			return Date{}, .InvalidCalendar
		}
		vals[k] = v
	}
	d := Date {
		year  = i32(vals[0] * 1000 + vals[1] * 100 + vals[2] * 10 + vals[3]),
		month = u8(vals[4] * 10 + vals[5]),
		day   = u8(vals[6] * 10 + vals[7]),
	}
	if !date_valid(d) {
		return Date{}, .InvalidCalendar
	}
	return d, .None
}

// Inclusive date enumeration in order, empty for reversed bounds, stopping at
// the last representable day. The caller owns the result.
days_between :: proc(first, last: Date, allocator := context.allocator) -> (days: []Date, err: Error) {
	if !date_valid(first) || !date_valid(last) {
		return nil, .InvalidCalendar
	}
	a := date_ordinal(first)
	b := date_ordinal(last)
	if a > b {
		return nil, .None
	}
	n := int(b - a) + 1
	out, aerr := make([]Date, n, allocator)
	if aerr != nil {
		return nil, .AllocationFailure
	}
	for i in 0 ..< n {
		out[i] = date_from_ordinal(a + i64(i))
	}
	return out, .None
}

// ------------------------------------------------------------------ day table

// One local day: its label and the UTC half-open interval [start, end).
DayBoundary :: struct {
	date:  Date,
	start: Instant,
	end:   Instant,
}

// Ordered local days with shared adjacent endpoints. Borrowed by queries.
DayTable :: struct {
	days: []DayBoundary,
}

// Structure check: valid labels and instants, positive lengths, strictly
// increasing starts, shared adjacent endpoints and consecutive labels.
day_table_validate :: proc(t: DayTable) -> Error {
	for day, i in t.days {
		if !date_valid(day.date) || !instant_valid(day.start) || !instant_valid(day.end) {
			return .InvalidCalendar
		}
		if !instant_less(day.start, day.end) {
			return .InvalidCalendar
		}
		if i == 0 {
			continue
		}
		prev := t.days[i - 1]
		if day.start != prev.end {
			return .InvalidCalendar // gap, overlap or non-increasing start
		}
		step := date_ordinal(day.date) - date_ordinal(prev.date)
		if step < 1 {
			return .InvalidCalendar // duplicate or reversed label
		}
		if step > 1 {
			return .UnsupportedDate // a local date was skipped
		}
	}
	return .None
}

// Index of the day whose interval contains x. The table must be valid.
day_index_for_instant :: proc(t: DayTable, x: Instant) -> (int, bool) {
	lo := 0
	hi := len(t.days) // first day with start > x
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if instant_less(x, t.days[mid].start) {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	if lo == 0 {
		return 0, false
	}
	idx := lo - 1
	if !instant_less(x, t.days[idx].end) {
		return 0, false
	}
	return idx, true
}

// Index of the day labelled d. The table must be valid.
day_index_for_date :: proc(t: DayTable, d: Date) -> (int, bool) {
	if len(t.days) == 0 {
		return 0, false
	}
	off := date_ordinal(d) - date_ordinal(t.days[0].date)
	if off < 0 || off >= i64(len(t.days)) {
		return 0, false
	}
	return int(off), true
}

// The UTC interval of one local date.
day_interval :: proc(t: DayTable, d: Date) -> (start, end: Instant, err: Error) {
	if e := day_table_validate(t); e != .None {
		return Instant{}, Instant{}, e
	}
	if !date_valid(d) {
		return Instant{}, Instant{}, .InvalidCalendar
	}
	idx, ok := day_index_for_date(t, d)
	if !ok {
		return Instant{}, Instant{}, .MissingBoundary
	}
	return t.days[idx].start, t.days[idx].end, .None
}

// ------------------------------------------------------------ offset segments

// A fixed UTC offset valid over [start, end), used only for the hourly cycle
// (the wall clock at "now"; day boundaries come from the day table).
OffsetSegment :: struct {
	start:          Instant,
	end:            Instant,
	offset_seconds: i32, // local = UTC + offset
}

// Structure check: valid instants and offsets, positive lengths and no
// overlap, even when offsets agree, so coverage of any instant is unambiguous.
offsets_validate :: proc(segments: []OffsetSegment) -> Error {
	for seg in segments {
		if !instant_valid(seg.start) || !instant_valid(seg.end) || !instant_less(seg.start, seg.end) {
			return .InvalidCalendar
		}
		if seg.offset_seconds <= -i32(SECONDS_PER_DAY) || seg.offset_seconds >= i32(SECONDS_PER_DAY) {
			return .InvalidCalendar
		}
	}
	// Sorted tables (the normal shape) need one adjacent-pair pass: with starts
	// non-decreasing, any overlap implies an adjacent overlap, because the
	// intervals are half-open and non-empty. An unsorted table keeps the exact
	// pairwise check, so accept/reject decisions never change.
	sorted := true
	for k in 1 ..< len(segments) {
		prev := segments[k - 1]
		cur := segments[k]
		if instant_less(cur.start, prev.start) {
			sorted = false
			break
		}
		if instant_less(cur.start, prev.end) {
			return .InvalidCalendar
		}
	}
	if sorted {
		return .None
	}
	for a, i in segments {
		for j in i + 1 ..< len(segments) {
			b := segments[j]
			if instant_less(a.start, b.end) && instant_less(b.start, a.end) {
				return .InvalidCalendar
			}
		}
	}
	return .None
}

// Offset of the segment covering `now`; the segments must already be valid.
offset_lookup :: proc(segments: []OffsetSegment, now: Instant) -> (i32, Error) {
	for seg in segments {
		if instant_less_eq(seg.start, now) && instant_less(now, seg.end) {
			return seg.offset_seconds, .None
		}
	}
	return 0, .MissingBoundary
}

offset_at :: proc(segments: []OffsetSegment, now: Instant) -> (i32, Error) {
	if e := offsets_validate(segments); e != .None {
		return 0, e
	}
	return offset_lookup(segments, now)
}

// --------------------------------------------------------------- reset cycles

CycleKind :: enum u8 {
	Hourly,
	Daily,
	Weekly,
	Monthly,
	CustomHours,
}

Cycle :: struct {
	kind:  CycleKind,
	hours: u32, // CustomHours only; must be positive
}

// The aggregation interval [start, end) of a reset cycle at an explicit now.
// The scheduled boundary is the left endpoint. Calendar cycles span whole
// local days taken from the table; an interval is never derived by adding
// 24 elapsed hours.
aggregation_interval :: proc(
	cycle: Cycle,
	now: Instant,
	table: DayTable,
	offsets: []OffsetSegment,
) -> (
	start, end: Instant,
	err: Error,
) {
	if !instant_valid(now) {
		return Instant{}, Instant{}, .InvalidTimestamp
	}
	if cycle.kind == .CustomHours {
		if cycle.hours == 0 {
			return Instant{}, Instant{}, .InvalidCycle
		}
		s, ok := instant_add_seconds(now, -hours_to_seconds(cycle.hours))
		if !ok {
			return Instant{}, Instant{}, .InvalidTimestamp
		}
		return s, now, .None
	}
	if e := day_table_validate(table); e != .None {
		return Instant{}, Instant{}, e
	}
	idx, found := day_index_for_instant(table, now)
	if !found {
		return Instant{}, Instant{}, .MissingBoundary
	}
	today := table.days[idx]

	switch cycle.kind {
	case .Hourly:
		off, oerr := offset_at(offsets, now)
		if oerr != .None {
			return Instant{}, Instant{}, oerr
		}
		local_secs := i128(now.secs) + i128(off)
		local_day := i64(local_secs / i128(SECONDS_PER_DAY))
		if local_secs < 0 && local_secs % i128(SECONDS_PER_DAY) != 0 {
			local_day -= 1
		}
		if local_day != date_ordinal(today.date) {
			return Instant{}, Instant{}, .InvalidCalendar
		}
		into_wide := local_secs % i128(SECONDS_PER_HOUR)
		if into_wide < 0 {
			into_wide += i128(SECONDS_PER_HOUR)
		}
		into_hour := i64(into_wide)
		s, ok1 := instant_add_seconds(Instant{secs = now.secs, nanos = 0}, -into_hour)
		if !ok1 {
			return Instant{}, Instant{}, .InvalidTimestamp
		}
		e, ok2 := instant_add_seconds(s, SECONDS_PER_HOUR)
		if !ok2 {
			return Instant{}, Instant{}, .InvalidTimestamp
		}
		return s, e, .None
	case .Daily:
		return today.start, today.end, .None
	case .Weekly:
		first := idx - date_weekday_from_monday(today.date)
		last := first + 6
		if first < 0 || last >= len(table.days) {
			return Instant{}, Instant{}, .MissingBoundary
		}
		return table.days[first].start, table.days[last].end, .None
	case .Monthly:
		first := idx - (int(today.date.day) - 1)
		last := first + int(days_in_month(today.date.year, today.date.month)) - 1
		if first < 0 || last >= len(table.days) {
			return Instant{}, Instant{}, .MissingBoundary
		}
		return table.days[first].start, table.days[last].end, .None
	case .CustomHours:
		// handled above
	}
	return Instant{}, Instant{}, .InvalidCycle
}

scheduled_boundary :: proc(
	cycle: Cycle,
	now: Instant,
	table: DayTable,
	offsets: []OffsetSegment,
) -> (
	Instant,
	Error,
) {
	s, _, err := aggregation_interval(cycle, now, table, offsets)
	return s, err
}
