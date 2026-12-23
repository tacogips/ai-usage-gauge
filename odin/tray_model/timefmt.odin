package tray_model

import uw "../usage_windows"

// Local-date and countdown arithmetic over explicit UTC offsets. Nothing
// reads a clock or a time zone database.

@(private)
MAX_OFFSET :: i32(86399)

// Epoch-day range of usage_windows.Date -9999-01-01 .. 9999-12-31.
@(private)
epoch_day_min :: proc() -> i64 {
	return uw.date_ordinal(uw.Date{-9999, 1, 1}) - uw.date_ordinal(uw.Date{1970, 1, 1})
}

@(private)
epoch_day_max :: proc() -> i64 {
	return uw.date_ordinal(uw.Date{9999, 12, 31}) - uw.date_ordinal(uw.Date{1970, 1, 1})
}

@(private)
stamp_valid :: proc(s: Stamp) -> bool {
	if !s.present {
		return true
	}
	return uw.instant_valid(s.at) && s.offset >= -MAX_OFFSET && s.offset <= MAX_OFFSET && local_day_ok(s.at, s.offset)
}

@(private)
local_day_ok :: proc(t: uw.Instant, offset: i32) -> bool {
	_, _, ok := local_split(t, offset)
	return ok
}

// Local epoch day and nonnegative second of day. The day must lie inside the
// usage_windows calendar domain.
@(private)
local_split :: proc(t: uw.Instant, offset: i32) -> (day: i64, sod: u32, ok: bool) {
	wide := i128(t.secs) + i128(offset)
	d := wide / 86400
	r := wide % 86400
	if r < 0 {
		r += 86400
		d -= 1
	}
	if d < i128(epoch_day_min()) || d > i128(epoch_day_max()) {
		return 0, 0, false
	}
	return i64(d), u32(r), true
}

// Month and day of an epoch day inside the calendar domain.
@(private)
month_day :: proc(day: i64) -> (month, dom: u8) {
	date := uw.date_from_ordinal(day + uw.date_ordinal(uw.Date{1970, 1, 1}))
	return date.month, date.day
}

// Whole seconds until `reset`, floor of the positive nanosecond difference
// divided by 10^9; zero for past and equal instants.
@(private)
seconds_until :: proc(reset, now: uw.Instant) -> i128 {
	if !uw.instant_less(now, reset) {
		return 0
	}
	diff := i128(reset.secs) - i128(now.secs)
	if reset.nanos < now.nanos {
		diff -= 1
	}
	return diff
}

// Countdown text parts for the given seconds.
@(private)
Countdown_Kind :: enum u8 {
	Now,
	LessThanMinute,
	Minutes,
	Hours,
	Days,
}

@(private)
countdown_parts :: proc(secs: i128) -> (kind: Countdown_Kind, major, minor: u64) {
	if secs <= 0 {
		return .Now, 0, 0
	}
	if secs < 60 {
		return .LessThanMinute, 0, 0
	}
	if secs < 3600 {
		return .Minutes, u64(secs / 60), 0
	}
	if secs < 86400 {
		return .Hours, u64(secs / 3600), u64((secs % 3600) / 60)
	}
	return .Days, u64(secs / 86400), u64((secs % 86400) / 3600)
}
