#+test
package usage_windows

import "core:testing"

@(test)
test_decimal_parse_and_canonical :: proc(t: ^testing.T) {
	a := dec(t, "1.50")
	testing.expect_value(t, a.mag, u128(15))
	testing.expect_value(t, a.scale, u8(1))
	testing.expect(t, decimal_valid(a), "canonical")
	z := dec(t, "-0.000")
	testing.expect_value(t, z, Decimal{})
	testing.expect_value(t, dec(t, "+7"), Decimal{mag = 7})
	testing.expect_value(t, dec(t, "100"), Decimal{mag = 100})
	small := dec(t, "0.0000000000000000000000000001") // 28 places
	testing.expect_value(t, small, Decimal{mag = 1, scale = 28})
}

@(test)
test_decimal_parse_rejects_malformed :: proc(t: ^testing.T) {
	bad := []string {
		"",
		"-",
		"+",
		".5",
		"5.",
		"1e3",
		"1_0",
		" 1",
		"1 ",
		"--1",
		"0x10",
		"1.12345678901234567890123456789", // 29 fractional digits
		"79228162514264337593543950336", // 2^96
		"NaN",
	}
	for text in bad {
		_, err := decimal_parse(text)
		testing.expectf(t, err == .InvalidDecimal, "%q should be rejected, got %v", text, err)
	}
	max_ok, err := decimal_parse("79228162514264337593543950335")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, max_ok.mag, DECIMAL_MAG_LIMIT - 1)
}

@(test)
test_decimal_make_rules :: proc(t: ^testing.T) {
	_, e1 := decimal_make(1, 29, false)
	testing.expect_value(t, e1, Error.InvalidDecimal)
	_, e2 := decimal_make(DECIMAL_MAG_LIMIT, 0, false)
	testing.expect_value(t, e2, Error.InvalidDecimal)
	d, e3 := decimal_make(1_000, 3, true)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, d, Decimal{mag = 1, neg = true})
	zero, e4 := decimal_make(0, 5, true)
	testing.expect_value(t, e4, Error.None)
	testing.expect_value(t, zero, Decimal{})
}

@(test)
test_decimal_add_exact :: proc(t: ^testing.T) {
	sum, err := decimal_add(dec(t, "0.1"), dec(t, "0.2"))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sum, dec(t, "0.3"))

	// Cancellation, signs and canonical zero.
	z, e2 := decimal_add(dec(t, "1.25"), dec(t, "-1.25"))
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, z, Decimal{})
	m, e3 := decimal_add(dec(t, "-3"), dec(t, "1.5"))
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, m, dec(t, "-1.5"))
	trailing, e4 := decimal_add(dec(t, "0.5"), dec(t, "0.5"))
	testing.expect_value(t, e4, Error.None)
	testing.expect_value(t, trailing, dec(t, "1"))

	// Different scales with 28 fractional digits.
	tiny, e5 := decimal_add(dec(t, "1"), dec(t, "0.0000000000000000000000000001"))
	testing.expect_value(t, e5, Error.None)
	testing.expect_value(t, tiny, dec(t, "1.0000000000000000000000000001"))

	d, e6 := decimal_sub(dec(t, "0.3"), dec(t, "0.1"))
	testing.expect_value(t, e6, Error.None)
	testing.expect_value(t, d, dec(t, "0.2"))
}

@(test)
test_decimal_add_overflow_and_no_partial :: proc(t: ^testing.T) {
	max := dec(t, "79228162514264337593543950335")
	_, e1 := decimal_add(max, dec(t, "1"))
	testing.expect_value(t, e1, Error.CostOverflow)
	_, e2 := decimal_add(neg_of(max), dec(t, "-1"))
	testing.expect_value(t, e2, Error.CostOverflow)
	// Opposite signs cannot overflow.
	back, e3 := decimal_add(max, neg_of(max))
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, back, Decimal{})
	// 2^96-1 plus a fraction needs more than 96 bits at the finer scale.
	_, e4 := decimal_add(max, dec(t, "0.5"))
	testing.expect_value(t, e4, Error.CostOverflow)
	// Large value plus tiny fraction where the exact sum has too many digits.
	_, e5 := decimal_add(dec(t, "7922816251426433759354395033"), dec(t, "0.0000000000000000000000000001"))
	testing.expect_value(t, e5, Error.CostOverflow)
}

neg_of :: proc(d: Decimal) -> Decimal {
	return decimal_neg(d)
}

@(test)
test_decimal_compare :: proc(t: ^testing.T) {
	testing.expect_value(t, decimal_cmp(dec(t, "0.1"), dec(t, "0.10")), 0)
	testing.expect_value(t, decimal_cmp(dec(t, "-1"), dec(t, "0.5")), -1)
	testing.expect_value(t, decimal_cmp(dec(t, "2"), dec(t, "1.9999999999999999999999999999")), 1)
	testing.expect_value(t, decimal_cmp(dec(t, "-2"), dec(t, "-1.5")), -1)
	testing.expect_value(t, decimal_cmp(Decimal{}, Decimal{}), 0)
}

@(test)
test_decimal_mul_div_exact_and_errors :: proc(t: ^testing.T) {
	// 8 * 1 / 4 = 2 and 8 * 3 / 4 = 6.
	a, e1 := decimal_mul_div(dec(t, "8"), dec(t, "1"), dec(t, "4"))
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, a, dec(t, "2"))
	b, e2 := decimal_mul_div(dec(t, "8"), dec(t, "3"), dec(t, "4"))
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, b, dec(t, "6"))
	// 1 / 8 = 0.125 is a finite decimal.
	c, e3 := decimal_mul_div(dec(t, "1"), dec(t, "1"), dec(t, "8"))
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, c, dec(t, "0.125"))
	// Thirds are never rounded.
	_, e4 := decimal_mul_div(dec(t, "1"), dec(t, "1"), dec(t, "3"))
	testing.expect_value(t, e4, Error.InexactCost)
	// Scale above 28 is never rounded either.
	_, e5 := decimal_mul_div(dec(t, "1"), dec(t, "0.0000000000000000000000000001"), dec(t, "2"))
	testing.expect_value(t, e5, Error.InexactCost)
	_, e6 := decimal_mul_div(dec(t, "1"), dec(t, "1"), Decimal{mag = 1 << 95})
	testing.expect_value(t, e6, Error.InexactCost)
	// Zero divisor.
	_, e7 := decimal_mul_div(dec(t, "1"), dec(t, "1"), Decimal{})
	testing.expect_value(t, e7, Error.DivisionByZero)
	// Zero numerator factors.
	z, e8 := decimal_mul_div(Decimal{}, dec(t, "1"), dec(t, "3"))
	testing.expect_value(t, e8, Error.None)
	testing.expect_value(t, z, Decimal{})
	// Signs: (-8 * 3) / -4 = 6.
	s, e9 := decimal_mul_div(dec(t, "-8"), dec(t, "3"), dec(t, "-4"))
	testing.expect_value(t, e9, Error.None)
	testing.expect_value(t, s, dec(t, "6"))
}

@(test)
test_decimal_mul_div_wide_intermediate :: proc(t: ^testing.T) {
	// The product of the two numerators needs about 190 bits, but cancelling
	// the divisor first gives the exact answer w.
	big := dec(t, "70000000000000000000000000000")
	w := dec(t, "79228162514264337593543950335")
	r, err := decimal_mul_div(big, w, big)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, r, w)
	// Reducible across factors: (6 * 10) / 4 = 15.
	q, e2 := decimal_mul_div(dec(t, "6"), dec(t, "10"), dec(t, "4"))
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, q, dec(t, "15"))
	// Result outside the domain: max * max / 1.
	_, e3 := decimal_mul_div(w, w, dec(t, "1"))
	testing.expect_value(t, e3, Error.CostOverflow)
}

@(test)
test_decimal_to_string_roundtrip :: proc(t: ^testing.T) {
	cases := []string{"0", "1", "-1", "0.05", "-12.375", "79228162514264337593543950335", "0.0000000000000000000000000001"}
	for text in cases {
		d := dec(t, text)
		s, err := decimal_to_string(d)
		defer delete(s)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, s, text)
	}
	f := Fail_Alloc {
		backing = context.allocator,
		limit   = 0,
	}
	_, ferr := decimal_to_string(dec(t, "1.5"), fail_allocator(&f))
	testing.expect_value(t, ferr, Error.AllocationFailure)
}

@(test)
test_bigint_basics :: proc(t: ^testing.T) {
	a := big_from_u128(0xFFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF_FFFF)
	b, ok := big_add(a, big_from_u128(1))
	testing.expect(t, ok, "no overflow at 640 bits")
	v, fits := big_to_u128(b)
	testing.expect(t, !fits, "2^128 does not fit u128")
	_ = v
	q, rem := big_divmod_small(b, 10)
	testing.expect_value(t, rem, u32(6)) // 2^128 = ...456 -> remainder 6
	back, ok2 := big_mul_small(q, 10)
	testing.expect(t, ok2, "mul")
	sum, _ := big_add(back, big_from_u128(u128(rem)))
	testing.expect_value(t, big_cmp(sum, b), 0)
	prod, ok3 := big_mul(big_from_u128(1 << 100), big_from_u128(1 << 100))
	testing.expect(t, ok3, "2^200 fits")
	testing.expect(t, !big_is_zero(prod), "nonzero")
}

@(test)
test_decimal_cmp_same_scale_fast_path :: proc(t: ^testing.T) {
	max96 := Decimal{mag = (u128(1) << 96) - 1}
	cases := []struct {
		a, b: Decimal,
		want: int,
	} {
		{Decimal{}, Decimal{neg = true}, 0},
		{Decimal{mag = 5, scale = 2}, Decimal{mag = 5, scale = 2}, 0},
		{Decimal{mag = 5, scale = 2, neg = true}, Decimal{mag = 2, scale = 2, neg = true}, -1},
		{Decimal{mag = 2, scale = 2, neg = true}, Decimal{mag = 5, scale = 2, neg = true}, 1},
		{Decimal{mag = 2, scale = 2}, Decimal{mag = 5, scale = 2}, -1},
		{Decimal{mag = 5, scale = 2}, Decimal{mag = 2, scale = 2}, 1},
		{max96, Decimal{mag = max96.mag - 1}, 1},
		{Decimal{mag = max96.mag - 1}, max96, -1},
		{Decimal{mag = 5, scale = 2, neg = true}, Decimal{mag = 2, scale = 2}, -1},
		{Decimal{mag = 50, scale = 1}, Decimal{mag = 5, scale = 0}, 0},
	}
	for c, i in cases {
		testing.expectf(t, decimal_cmp(c.a, c.b) == c.want, "case %d: got %d want %d", i, decimal_cmp(c.a, c.b), c.want)
	}
}
