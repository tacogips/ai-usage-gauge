package usage_snapshot_windows

// Exact signed decimal USD: a 96-bit magnitude and a scale of 0 through 28,
// the value domain of the Rust reference. Values are canonical: zero has
// scale 0 and no sign, and a nonzero fraction never ends in a zero digit, so
// numerically equal canonical values compare equal with ==.
//
// Nothing here converts through floating point, saturates or wraps. A result
// that needs rounding is InexactCost; one outside the domain is CostOverflow.

DECIMAL_MAX_SCALE :: 28
DECIMAL_MAG_LIMIT :: u128(1) << 96 // exclusive bound of the magnitude

Decimal :: struct {
	mag:   u128,
	scale: u8,
	neg:   bool,
}

DECIMAL_ZERO :: Decimal{}

decimal_valid :: proc(d: Decimal) -> bool {
	if d.mag >= DECIMAL_MAG_LIMIT || d.scale > DECIMAL_MAX_SCALE {
		return false
	}
	if d.mag == 0 {
		return !d.neg && d.scale == 0
	}
	if d.scale > 0 && d.mag % 10 == 0 {
		return false
	}
	return true
}

decimal_is_zero :: proc(d: Decimal) -> bool {
	return d.mag == 0
}

decimal_sign :: proc(d: Decimal) -> int {
	if d.mag == 0 {
		return 0
	}
	return -1 if d.neg else 1
}

decimal_neg :: proc(d: Decimal) -> Decimal {
	if d.mag == 0 {
		return d
	}
	r := d
	r.neg = !d.neg
	return r
}

// Canonical decimal from a coefficient and scale. Rejects scale above 28 and
// a coefficient of 96 bits or more, and strips trailing fractional zeros.
decimal_make :: proc(mag: u128, scale: u32, neg: bool) -> (Decimal, Error) {
	if scale > DECIMAL_MAX_SCALE || mag >= DECIMAL_MAG_LIMIT {
		return Decimal{}, .InvalidDecimal
	}
	if mag == 0 {
		return Decimal{}, .None
	}
	m := mag
	s := scale
	for s > 0 && m % 10 == 0 {
		m /= 10
		s -= 1
	}
	return Decimal{mag = m, scale = u8(s), neg = neg}, .None
}

decimal_from_i64 :: proc(n: i64) -> Decimal {
	if n == 0 {
		return Decimal{}
	}
	if n < 0 {
		// Widen before negating: -I64_MIN does not fit i64.
		return Decimal{mag = u128(-i128(n)), neg = true}
	}
	return Decimal{mag = u128(n)}
}

// Parse [+-]digits[.digits]. No exponent, no whitespace, no empty integer or
// fraction part, at most 28 fractional digits, magnitude below 2^96.
decimal_parse :: proc(text: string) -> (Decimal, Error) {
	n := len(text)
	i := 0
	neg := false
	if i < n && (text[i] == '+' || text[i] == '-') {
		neg = text[i] == '-'
		i += 1
	}
	mag: u128
	int_digits := 0
	for i < n && text[i] >= '0' && text[i] <= '9' {
		d := u128(text[i] - '0')
		if mag > (DECIMAL_MAG_LIMIT - 1 - d) / 10 {
			return Decimal{}, .InvalidDecimal
		}
		mag = mag * 10 + d
		int_digits += 1
		i += 1
	}
	if int_digits == 0 {
		return Decimal{}, .InvalidDecimal
	}
	frac_digits := 0
	if i < n && text[i] == '.' {
		i += 1
		for i < n && text[i] >= '0' && text[i] <= '9' {
			d := u128(text[i] - '0')
			if mag > (DECIMAL_MAG_LIMIT - 1 - d) / 10 {
				return Decimal{}, .InvalidDecimal
			}
			mag = mag * 10 + d
			frac_digits += 1
			i += 1
		}
		if frac_digits == 0 {
			return Decimal{}, .InvalidDecimal
		}
	}
	if i != n || frac_digits > DECIMAL_MAX_SCALE {
		return Decimal{}, .InvalidDecimal
	}
	return decimal_make(mag, u32(frac_digits), neg)
}

// Canonical result from a wide magnitude at a nonnegative scale.
decimal_from_big :: proc(b: Big, scale: int, neg: bool) -> (Decimal, Error) {
	m := b
	s := scale
	for s > 0 {
		q, rem := big_divmod_small(m, 10)
		if rem != 0 {
			break
		}
		m = q
		s -= 1
	}
	if big_is_zero(m) {
		return Decimal{}, .None
	}
	if s > DECIMAL_MAX_SCALE {
		return Decimal{}, .InexactCost
	}
	v, fits := big_to_u128(m)
	if !fits || v >= DECIMAL_MAG_LIMIT {
		return Decimal{}, .CostOverflow
	}
	return Decimal{mag = v, scale = u8(s), neg = neg}, .None
}

// Coefficient of d aligned to a larger or equal scale.
decimal_aligned :: proc(d: Decimal, scale: int) -> (Big, bool) {
	return big_mul_pow10(big_from_u128(d.mag), scale - int(d.scale))
}

decimal_add :: proc(a, b: Decimal) -> (Decimal, Error) {
	if a.mag == 0 {
		return b, .None
	}
	if b.mag == 0 {
		return a, .None
	}
	if a.scale == b.scale {
		// Both magnitudes are below 2^96, so u128 cannot wrap here.
		m: u128
		neg: bool
		if a.neg == b.neg {
			m = a.mag + b.mag
			neg = a.neg
		} else if a.mag >= b.mag {
			m = a.mag - b.mag
			neg = a.neg
		} else {
			m = b.mag - a.mag
			neg = b.neg
		}
		if m >= DECIMAL_MAG_LIMIT {
			return Decimal{}, .CostOverflow
		}
		r, err := decimal_make(m, u32(a.scale), neg)
		if err != .None {
			return Decimal{}, .CostOverflow
		}
		return r, .None
	}
	scale := max(int(a.scale), int(b.scale))
	x, okx := decimal_aligned(a, scale)
	y, oky := decimal_aligned(b, scale)
	if !okx || !oky {
		return Decimal{}, .CostOverflow
	}
	sum: Big
	neg: bool
	if a.neg == b.neg {
		s, fits := big_add(x, y)
		if !fits {
			return Decimal{}, .CostOverflow
		}
		sum = s
		neg = a.neg
	} else if big_cmp(x, y) >= 0 {
		sum = big_sub(x, y)
		neg = a.neg
	} else {
		sum = big_sub(y, x)
		neg = b.neg
	}
	return decimal_from_big(sum, scale, neg)
}

decimal_sub :: proc(a, b: Decimal) -> (Decimal, Error) {
	return decimal_add(a, decimal_neg(b))
}

// Three-way numeric comparison; exact for every valid pair.
decimal_cmp :: proc(a, b: Decimal) -> int {
	sa := decimal_sign(a)
	sb := decimal_sign(b)
	if sa != sb {
		return -1 if sa < sb else 1
	}
	if sa == 0 {
		return 0
	}
	if a.scale == b.scale {
		c := 0
		if a.mag < b.mag {
			c = -1
		} else if a.mag > b.mag {
			c = 1
		}
		return c if sa > 0 else -c
	}
	scale := max(int(a.scale), int(b.scale))
	x, _ := decimal_aligned(a, scale)
	y, _ := decimal_aligned(b, scale)
	c := big_cmp(x, y)
	return c if sa > 0 else -c
}

gcd_u128 :: proc(a, b: u128) -> u128 {
	x := a
	y := b
	for y != 0 {
		x, y = y, x % y
	}
	return x
}

// Exactly c * w / r. The whole product over the divisor is evaluated as a
// rational: after cancelling common factors the divisor must contain only
// the primes 2 and 5, otherwise the quotient is not a finite decimal and the
// result is InexactCost. A zero divisor is DivisionByZero.
decimal_mul_div :: proc(c, w, r: Decimal) -> (Decimal, Error) {
	if r.mag == 0 {
		return Decimal{}, .DivisionByZero
	}
	if c.mag == 0 || w.mag == 0 {
		return Decimal{}, .None
	}
	neg := (c.neg != w.neg) != r.neg
	cm := c.mag
	wm := w.mag
	rm := r.mag
	g := gcd_u128(cm, rm)
	cm /= g
	rm /= g
	g = gcd_u128(wm, rm)
	wm /= g
	rm /= g

	twos := 0
	for rm % 2 == 0 {
		rm /= 2
		twos += 1
	}
	fives := 0
	for rm % 5 == 0 {
		rm /= 5
		fives += 1
	}
	if rm != 1 {
		return Decimal{}, .InexactCost
	}

	n, fits := big_mul(big_from_u128(cm), big_from_u128(wm))
	if !fits {
		return Decimal{}, .CostOverflow
	}
	// n / (2^a 5^b) = n * 2^(m-a) * 5^(m-b) / 10^m with m = max(a, b).
	m := max(twos, fives)
	for _ in 0 ..< m - twos {
		next, ok := big_mul_small(n, 2)
		if !ok {
			return Decimal{}, .CostOverflow
		}
		n = next
	}
	for _ in 0 ..< m - fives {
		next, ok := big_mul_small(n, 5)
		if !ok {
			return Decimal{}, .CostOverflow
		}
		n = next
	}
	scale := int(c.scale) + int(w.scale) - int(r.scale) + m
	if scale < 0 {
		next, ok := big_mul_pow10(n, -scale)
		if !ok {
			return Decimal{}, .CostOverflow
		}
		n = next
		scale = 0
	}
	return decimal_from_big(n, scale, neg)
}

// Decimal text, for diagnostics and tests. The caller owns the result.
decimal_to_string :: proc(d: Decimal, allocator := context.allocator) -> (string, Error) {
	digits: [48]u8
	n := 0
	m := d.mag
	if m == 0 {
		digits[0] = '0'
		n = 1
	} else {
		for m > 0 {
			digits[n] = u8('0') + u8(m % 10)
			m /= 10
			n += 1
		}
	}
	for n < int(d.scale) + 1 {
		digits[n] = '0'
		n += 1
	}
	out_len := n
	if d.neg {
		out_len += 1
	}
	if d.scale > 0 {
		out_len += 1
	}
	buf, aerr := make([]u8, out_len, allocator)
	if aerr != nil {
		return "", .AllocationFailure
	}
	used := 0
	if d.neg {
		buf[used] = '-'
		used += 1
	}
	for i := n - 1; i >= 0; i -= 1 {
		buf[used] = digits[i]
		used += 1
		if i == int(d.scale) && d.scale > 0 {
			buf[used] = '.'
			used += 1
		}
	}
	return string(buf[:used]), .None
}
