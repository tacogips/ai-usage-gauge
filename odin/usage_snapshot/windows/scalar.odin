package usage_snapshot_windows

// Scalar kernel in the Raven IR core fragment: bool, fixed-width integers,
// fixed-backing enums, pure procedures, `if` and exhaustive `switch`. These
// are the production procedures that raven-ir extracts to Quint and Lean; the
// collection traversal, strings, decimals and allocation stay in ordinary
// Odin and are covered by differential tests only.
//
// Vendored copy for usage_snapshot (see VENDORED.md): the upstream
// @(raven_checked) attributes are stripped so this package compiles under
// the stock gate, which passes no -custom-attribute flag. Native Odin
// integers wrap, so every formerly checked arithmetic procedure has a
// companion `*_fits` guard that callers must test first; the guard is itself
// extracted and proved to be exactly the representability condition.

I64_MIN        :: i64(-0x8000_0000_0000_0000)
U64_MAX        :: u64(0xFFFF_FFFF_FFFF_FFFF)
BUCKET_SECONDS :: i64(900)
HOUR_SECONDS   :: i64(3600)

// Which contribution a (day, agent, model) partition uses. Evaluated in this
// order; the first applicable rule wins.
Source :: enum u8 {
	Interior, // cached daily totals (or directory-matching cached sessions)
	TodayWatermark, // sessions before w plus raw at or after w
	TodaySessions, // startup pre-seed: raw is empty, sessions exist
	TodayRaw, // exact raw events
	HistoricalRaw, // no watermark and raw exists
	HistoricalSessions, // cached sessions
	Legacy, // complete-partition decision with cost allocation
}

choose_source :: proc(
	is_today: bool,
	interior: bool,
	has_watermark: bool,
	legacy: bool,
	raw_nonempty: bool,
	sessions_nonempty: bool,
) -> Source {
	if interior {
		return .Interior
	}
	if is_today {
		if has_watermark {
			return .TodayWatermark
		}
		if !raw_nonempty && sessions_nonempty {
			return .TodaySessions
		}
		return .TodayRaw
	}
	if legacy {
		return .Legacy
	}
	if !has_watermark && raw_nonempty {
		return .HistoricalRaw
	}
	return .HistoricalSessions
}

// start <= t < end on (seconds, nanoseconds) pairs.
in_half_open :: proc(
	t_secs: i64,
	t_nanos: u32,
	start_secs: i64,
	start_nanos: u32,
	end_secs: i64,
	end_nanos: u32,
) -> bool {
	at_or_after := t_secs > start_secs || (t_secs == start_secs && t_nanos >= start_nanos)
	before_end := t_secs < end_secs || (t_secs == end_secs && t_nanos < end_nanos)
	return at_or_after && before_end
}

// Remainder of secs modulo a positive width, in [0, width).
floor_remainder :: proc(secs: i64, width: i64) -> i64 {
	r := secs % width
	if r < 0 {
		return r + width
	}
	return r
}

// True when flooring secs to a multiple of width stays inside i64.
floor_multiple_fits :: proc(secs: i64, width: i64) -> bool {
	r := floor_remainder(secs, width)
	return secs >= I64_MIN + r
}

// secs floored to a multiple of width (width > 0). Underflow is a proof
// obligation discharged by floor_multiple_fits.
floor_multiple :: proc(secs: i64, width: i64) -> i64 {
	return secs - floor_remainder(secs, width)
}

add_u64_fits :: proc(a: u64, b: u64) -> bool {
	return a <= U64_MAX - b
}

add_u64 :: proc(a: u64, b: u64) -> u64 {
	return a + b
}

// hours * 3600 cannot overflow i64 for any u32, so this stays total.
hours_to_seconds :: proc(hours: u32) -> i64 {
	return i64(hours) * 3600
}

// Watermark alignment: a UTC quarter-hour boundary with zero nanoseconds.
watermark_aligned :: proc(secs: i64, nanos: u32) -> bool {
	return nanos == 0 && floor_remainder(secs, BUCKET_SECONDS) == 0
}

// Live-day coverage split: a timestamp in [start, end) belongs to exactly one
// of the cached range [start, w) and the live range [w, end).
cached_part :: proc(
	t_secs: i64,
	t_nanos: u32,
	start_secs: i64,
	start_nanos: u32,
	w_secs: i64,
	w_nanos: u32,
) -> bool {
	return in_half_open(t_secs, t_nanos, start_secs, start_nanos, w_secs, w_nanos)
}
