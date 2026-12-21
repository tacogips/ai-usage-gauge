package tray_model

import "core:math"
import uw "../usage_windows"

// Exact numeric helpers. All are pure and allocation free.

@(private)
U192 :: [3]u64

@(private)
pow10_u128 :: proc(n: u8) -> u128 {
	r := u128(1)
	for _ in 0 ..< n {
		r *= 10
	}
	return r
}

@(private)
mul_wide :: proc(a, b: u128) -> U192 {
	a0, a1 := u64(a), u64(a >> 64)
	b0, b1 := u64(b), u64(b >> 64)
	p00 := u128(a0) * u128(b0)
	p01 := u128(a0) * u128(b1)
	p10 := u128(a1) * u128(b0)
	p11 := u128(a1) * u128(b1)
	r0 := u64(p00)
	mid := (p00 >> 64) + u128(u64(p01)) + u128(u64(p10))
	r1 := u64(mid)
	hi := (mid >> 64) + (p01 >> 64) + (p10 >> 64) + u128(u64(p11))
	r2 := u64(hi)
	return U192{r0, r1, r2}
}

@(private)
u192_cmp :: proc(a, b: U192) -> int {
	for i := 2; i >= 0; i -= 1 {
		if a[i] != b[i] {
			return -1 if a[i] < b[i] else 1
		}
	}
	return 0
}

@(private)
u192_shl1 :: proc(a: U192) -> U192 {
	return U192{a[0] << 1, a[1] << 1 | a[0] >> 63, a[2] << 1 | a[1] >> 63}
}

@(private)
u192_sub :: proc(a, b: U192) -> U192 {
	r: U192
	borrow := u64(0)
	for i in 0 ..< 3 {
		d := a[i] - b[i]
		b1 := u64(1) if a[i] < b[i] else 0
		d2 := d - borrow
		b2 := u64(1) if d < borrow else 0
		r[i] = d2
		borrow = b1 + b2
	}
	return r
}

// The cross-multiplied rational N/D of spend/budget. Products stay below 2^190.
@(private)
ratio_parts :: proc(spend, budget: uw.Decimal) -> (n, d: U192) {
	n = mul_wide(spend.mag, pow10_u128(budget.scale))
	d = mul_wide(budget.mag, pow10_u128(spend.scale))
	return
}

// Classification of spend/budget: absent without a positive budget, +0 for
// nonpositive spend, 1 for spend >= budget, else the exact positive rational
// rounded once to the nearest even binary64.
@(private)
budget_fraction :: proc(spend, budget: uw.Decimal) -> (f: f64, present: bool) {
	if budget.mag == 0 || budget.neg {
		return 0, false
	}
	if spend.mag == 0 || spend.neg {
		return 0, true
	}
	n, d := ratio_parts(spend, budget)
	if u192_cmp(n, d) >= 0 {
		return 1, true
	}
	shifts := 0
	for u192_cmp(n, d) < 0 {
		n = u192_shl1(n)
		shifts += 1
	}
	r := u192_sub(n, d)
	mant := u64(1) << 52
	for i in 0 ..< 52 {
		r = u192_shl1(r)
		if u192_cmp(r, d) >= 0 {
			r = u192_sub(r, d)
			mant |= u64(1) << u64(51 - i)
		}
	}
	c := u192_cmp(u192_shl1(r), d)
	if c > 0 || (c == 0 && mant & 1 == 1) {
		mant += 1
	}
	exp := u64(1023 - shifts)
	if mant == u64(1) << 53 {
		mant = u64(1) << 52
		exp += 1
	}
	bits := exp << 52 | (mant & (u64(1) << 52 - 1))
	return transmute(f64)bits, true
}

// Normalize NaN and both infinities to absent.
@(private)
norm_opt :: proc(o: OptF64) -> OptF64 {
	if !o.present || math.is_nan(o.value) || math.is_inf(o.value) {
		return OptF64{}
	}
	return o
}

// Round half away from zero and saturate to i64 (the Rust `as i64` cast).
@(private)
round_away_i64 :: proc(x: f64) -> i64 {
	if math.is_nan(x) {
		return 0
	}
	r := math.round(x)
	if r >= 9223372036854775808.0 {
		return max(i64)
	}
	if r <= -9223372036854775808.0 {
		return min(i64)
	}
	return i64(r)
}

// Percent label value of a fraction: f * 100, rounded half away, saturated.
@(private)
ratio_percent :: proc(f: f64) -> i64 {
	return round_away_i64(f * 100.0)
}

@(private)
clamp_f64 :: proc(x, lo, hi: f64) -> f64 {
	if x < lo {
		return lo
	}
	if x > hi {
		return hi
	}
	return x
}

// Unsigned decimal digits appended to `out`; returns the new length or -1.
@(private)
put_u128 :: proc(out: []u8, at: int, v: u128) -> int {
	tmp: [40]u8
	n := 0
	x := v
	if x == 0 {
		tmp[0] = '0'
		n = 1
	}
	for x > 0 {
		tmp[n] = u8('0' + x % 10)
		x /= 10
		n += 1
	}
	if at + n > len(out) {
		return -1
	}
	for i in 0 ..< n {
		out[at + i] = tmp[n - 1 - i]
	}
	return at + n
}

// Title: dollar sign, then minus (not on a zero result), then the integral
// cost rounded half to even.
@(private)
title_amount :: proc(d: uw.Decimal) -> (q: u128, neg: bool) {
	p := pow10_u128(d.scale)
	q = d.mag / p
	rem := d.mag % p
	if d.scale > 0 {
		twice := rem * 2
		if twice > p || (twice == p && q & 1 == 1) {
			q += 1
		}
	}
	neg = d.neg && q != 0
	return
}

// Unsigned cents floor(mag * 100 / 10^scale).
@(private)
cents_of :: proc(d: uw.Decimal) -> (cents: u128, neg: bool) {
	cents = d.mag * 100 / pow10_u128(d.scale)
	neg = d.neg && cents != 0
	return
}

// Finite binary64 rounded to an integer string. Ties to even; the sign of the
// input is kept even when the magnitude rounds to zero (-0.0 prints "-0").
// Uses up to 310 ASCII bytes. Returns the new length or -1.
@(private)
put_f64_round0 :: proc(out: []u8, at: int, x: f64) -> int {
	if at < 0 || at > len(out) {
		return -1
	}
	tmp: [320]u8
	n := put_f64_round0_into(tmp[:], 0, x)
	if n < 0 || n > len(out) - at {
		return -1
	}
	copy(out[at:at+n], tmp[:n])
	return at + n
}

@(private)
put_f64_round0_into :: proc(out: []u8, at: int, x: f64) -> int {
	bits := transmute(u64)x
	neg := bits >> 63 == 1
	ex := int((bits >> 52) & 0x7FF)
	frac := bits & (u64(1) << 52 - 1)
	m: u64
	e: int
	if ex == 0 {
		m = frac
		e = -1074
	} else {
		m = frac | u64(1) << 52
		e = ex - 1075
	}
	pos := at
	if neg {
		if pos >= len(out) {
			return -1
		}
		out[pos] = '-'
		pos += 1
	}
	if e < 0 {
		shift := u64(-e)
		q: u64
		if shift < 64 {
			q = m >> shift
			rem := m & (u64(1) << shift - 1)
			half := u64(1) << (shift - 1)
			if rem > half || (rem == half && q & 1 == 1) {
				q += 1
			}
		}
		return put_u128(out, pos, u128(q))
	}
	// m * 2^e as decimal digits (little endian), e <= 971.
	digits: [320]u8
	n := 0
	mm := m
	if mm == 0 {
		digits[0] = 0
		n = 1
	}
	for mm > 0 {
		digits[n] = u8(mm % 10)
		mm /= 10
		n += 1
	}
	for _ in 0 ..< e {
		carry := u8(0)
		for i in 0 ..< n {
			v := digits[i] * 2 + carry
			digits[i] = v % 10
			carry = v / 10
		}
		if carry > 0 {
			digits[n] = carry
			n += 1
		}
	}
	if pos + n > len(out) {
		return -1
	}
	for i in 0 ..< n {
		out[pos + i] = '0' + digits[n - 1 - i]
	}
	return pos + n
}
