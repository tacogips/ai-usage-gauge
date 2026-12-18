package dashboard_state

// Pure integer geometry shared by the production scene and the headless replay.
// No floating point decides a column, bar or bound. Imports core only.

MAX_EXTENT :: 16384
MAX_DAYS :: 30
MAX_PROVIDERS :: 4096
MIN_DAY_W :: 24
COLUMN_INSET :: 2

// Logical extent and scale are accepted only when integral, scale is exactly 1
// or 2, and each physical extent (logical * scale) lies in 1..MAX_EXTENT.
metrics_valid :: proc(w, h, scale: i64) -> bool {
	if scale != 1 && scale != 2 {
		return false
	}
	if w < 1 || h < 1 {
		return false
	}
	return w * scale <= MAX_EXTENT && h * scale <= MAX_EXTENT
}

// Left edge of column i of n over width w: floor(i*w/n).
col_edge :: proc(i, n, w: i64) -> i64 {
	return i * w / n
}

// Column i of n over width w, relative to the history origin. Columns inset
// both sides by COLUMN_INSET only when w >= 5n; a zero-width column is omitted
// (ok=false).
column_span :: proc(i, n, w: i64) -> (x0, x1: i64, ok: bool) {
	if n < 1 || n > MAX_DAYS || i < 0 || i >= n || w < 0 {
		return 0, 0, false
	}
	a := col_edge(i, n, w)
	b := col_edge(i + 1, n, w)
	inset: i64 = COLUMN_INSET if w >= 5 * n else 0
	x0 = a + inset
	x1 = b - inset
	if x1 <= x0 {
		return a, a, false
	}
	return x0, x1, true
}

history_width :: proc(plot_w, n: i64) -> i64 {
	return max(plot_w, MIN_DAY_W * n)
}

@(private)
POW10 := [?]u128 {
	1,
	10,
	100,
	1_000,
	10_000,
	100_000,
	1_000_000,
	10_000_000,
	100_000_000,
	1_000_000_000,
	10_000_000_000,
	100_000_000_000,
	1_000_000_000_000,
	10_000_000_000_000,
	100_000_000_000_000,
	1_000_000_000_000_000,
	10_000_000_000_000_000,
	100_000_000_000_000_000,
	1_000_000_000_000_000_000,
	10_000_000_000_000_000_000,
	100_000_000_000_000_000_000,
	1_000_000_000_000_000_000_000,
	10_000_000_000_000_000_000_000,
	100_000_000_000_000_000_000_000,
	1_000_000_000_000_000_000_000_000,
	10_000_000_000_000_000_000_000_000,
	100_000_000_000_000_000_000_000_000,
	1_000_000_000_000_000_000_000_000_000,
	10_000_000_000_000_000_000_000_000_000,
}

DECIMAL_MAX_SCALE :: 28
DECIMAL_MAG_LIMIT :: u128(1) << 96

// a / 10^sa <= b / 10^sb, exactly, without leaving u128.
dec_le :: proc(a: u128, sa: u8, b: u128, sb: u8) -> (le: bool, ok: bool) {
	if sa > DECIMAL_MAX_SCALE || sb > DECIMAL_MAX_SCALE || a >= DECIMAL_MAG_LIMIT || b >= DECIMAL_MAG_LIMIT {
		return false, false
	}
	if sa == sb {
		return a <= b, true
	}
	if sa < sb {
		// a * 10^d <= b  <=>  a <= floor(b / 10^d)
		return a <= b / POW10[sb - sa], true
	}
	// a <= b * 10^d  <=>  ceil(a / 10^d) <= b
	p := POW10[sa - sb]
	return (a + p - 1) / p <= b, true
}

// The largest k in 0..h with k * peak <= h * value, for value = a/10^sa and
// peak = b/10^sb, but at least 1 when value is positive and h positive. Zero
// when h = 0 or value = 0 (including peak = 0). ok=false for h outside
// 0..MAX_EXTENT, invalid domains or value > peak. Tokens use scale 0.
bar_len :: proc(h: i64, a: u128, sa: u8, b: u128, sb: u8) -> (len: i64, ok: bool) {
	if h < 0 || h > MAX_EXTENT {
		return 0, false
	}
	le, dok := dec_le(a, sa, b, sb)
	if !dok || !le {
		return 0, false
	}
	if h == 0 || a == 0 {
		return 0, true
	}
	// a > 0 and a/10^sa <= b/10^sb, so b > 0.
	n0 := u128(h) * a // < 2^14 * 2^96
	q: u128
	if sb >= sa {
		q = n0 / b
		r := n0 % b
		for _ in 0 ..< int(sb - sa) {
			t := r * 10 // r < b < 2^96
			q = q * 10 + t / b
			r = t % b
		}
	} else {
		q = (n0 / b) / POW10[sa - sb]
	}
	k := i64(q)
	if k > h {
		return 0, false
	}
	return max(1, k), true
}

// Convert one wheel event to signed 1/256-point integers. Rejects nonfinite
// values or either raw delta above 32768 in magnitude. Lines are 32 pt.
quantize_wheel :: proc(dx, dy: f64, precise: bool) -> (qx, qy: i64, ok: bool) {
	LIMIT :: 32768.0
	if !(dx - dx == 0) || !(dy - dy == 0) {
		return 0, 0, false
	}
	if dx > LIMIT || dx < -LIMIT || dy > LIMIT || dy < -LIMIT {
		return 0, 0, false
	}
	m := 1.0 if precise else 32.0
	return i64(dx * m * 256.0), i64(dy * m * 256.0), true
}

// Apply one wheel delta to one axis. rem is the signed residue in 1/256 pt.
// The negated delta is added to the residue, whole points advance the offset
// toward zero, and residue is dropped on overshoot or when it points outward
// at an endpoint.
scroll_axis :: proc(off, rem, q, max_off: i64) -> (new_off, new_rem: i64) {
	r := rem - q
	steps := r / 256
	r = r % 256
	target := off + steps
	n := clamp(target, 0, max_off)
	if n != target {
		r = 0
	}
	if (n == 0 && r < 0) || (n == max_off && r > 0) {
		r = 0
	}
	return n, r
}

// Half-open viewport containment: 0 <= x < w and 0 <= y < h with finite
// coordinates. The scene applies it before any UI picking or wheel routing, so
// the right and bottom edges are outside.
viewport_contains :: proc(w, h: i64, x, y: f64) -> bool {
	finite_ := x - x == 0 && y - y == 0
	return finite_ && x >= 0 && y >= 0 && x < f64(w) && y < f64(h)
}
