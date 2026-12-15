package usage_windows

// UTC instants as signed Unix floor seconds plus nanoseconds below one second.
// The full domain is never flattened into one i64 nanosecond count.

NANOS_PER_SECOND :: u32(1_000_000_000)
SECONDS_PER_HOUR :: i64(3600)
SECONDS_PER_DAY  :: i64(86_400)
I64_MAX          :: i64(0x7FFF_FFFF_FFFF_FFFF)

Instant :: struct {
	secs:  i64,
	nanos: u32,
}

instant_valid :: proc(t: Instant) -> bool {
	return t.nanos < NANOS_PER_SECOND
}

instant_less :: proc(a, b: Instant) -> bool {
	if a.secs != b.secs {
		return a.secs < b.secs
	}
	return a.nanos < b.nanos
}

instant_less_eq :: proc(a, b: Instant) -> bool {
	return !instant_less(b, a)
}

instant_cmp :: proc(a, b: Instant) -> int {
	if instant_less(a, b) {
		return -1
	}
	if instant_less(b, a) {
		return 1
	}
	return 0
}

instant_min :: proc(a, b: Instant) -> Instant {
	if instant_less(b, a) {
		return b
	}
	return a
}

instant_max :: proc(a, b: Instant) -> Instant {
	if instant_less(a, b) {
		return b
	}
	return a
}

// Checked shift by whole seconds; the nanosecond fraction is preserved.
instant_add_seconds :: proc(t: Instant, delta: i64) -> (r: Instant, ok: bool) {
	wide := i128(t.secs) + i128(delta)
	if wide < i128(I64_MIN) || wide > i128(I64_MAX) {
		return Instant{}, false
	}
	return Instant{i64(wide), t.nanos}, true
}

// t - 1ns, used to find the last day touched by a half-open interval.
instant_sub_one_nano :: proc(t: Instant) -> (r: Instant, ok: bool) {
	if t.nanos > 0 {
		return Instant{t.secs, t.nanos - 1}, true
	}
	if t.secs == I64_MIN {
		return Instant{}, false
	}
	return Instant{t.secs - 1, NANOS_PER_SECOND - 1}, true
}

// Floor division for a positive divisor.
floor_div_i64 :: proc(a: i64, b: i64) -> i64 {
	q := a / b
	if a % b < 0 {
		q -= 1
	}
	return q
}

// Floor remainder in [0, b) for a positive divisor.
floor_mod_i64 :: proc(a: i64, b: i64) -> i64 {
	r := a % b
	if r < 0 {
		r += b
	}
	return r
}
