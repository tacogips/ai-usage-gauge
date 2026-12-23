package usage_snapshot_windows

// Fixed-width unsigned scratch integer (640 bits) for exact decimal arithmetic.
// The widest reachable intermediate is below 520 bits: a 192-bit numerator
// times 2^95 or 5^95 (about 2^220) times 10^28 (about 2^93). Every operation
// still reports overflow instead of wrapping.

BIG_LIMBS :: 20

Big :: struct {
	limbs: [BIG_LIMBS]u32, // little endian
}

big_from_u128 :: proc(v: u128) -> Big {
	b: Big
	x := v
	for i in 0 ..< 4 {
		b.limbs[i] = u32(x & 0xFFFF_FFFF)
		x >>= 32
	}
	return b
}

big_is_zero :: proc(b: Big) -> bool {
	for i in 0 ..< BIG_LIMBS {
		if b.limbs[i] != 0 {
			return false
		}
	}
	return true
}

big_cmp :: proc(a, b: Big) -> int {
	for i := BIG_LIMBS - 1; i >= 0; i -= 1 {
		if a.limbs[i] != b.limbs[i] {
			return -1 if a.limbs[i] < b.limbs[i] else 1
		}
	}
	return 0
}

big_add :: proc(a, b: Big) -> (r: Big, ok: bool) {
	carry: u64
	for i in 0 ..< BIG_LIMBS {
		s := u64(a.limbs[i]) + u64(b.limbs[i]) + carry
		r.limbs[i] = u32(s & 0xFFFF_FFFF)
		carry = s >> 32
	}
	return r, carry == 0
}

// a - b; the caller guarantees a >= b.
big_sub :: proc(a, b: Big) -> Big {
	r: Big
	borrow: i64
	for i in 0 ..< BIG_LIMBS {
		d := i64(a.limbs[i]) - i64(b.limbs[i]) - borrow
		if d < 0 {
			d += i64(1) << 32
			borrow = 1
		} else {
			borrow = 0
		}
		r.limbs[i] = u32(d)
	}
	return r
}

big_mul_small :: proc(a: Big, m: u32) -> (r: Big, ok: bool) {
	carry: u64
	for i in 0 ..< BIG_LIMBS {
		p := u64(a.limbs[i]) * u64(m) + carry
		r.limbs[i] = u32(p & 0xFFFF_FFFF)
		carry = p >> 32
	}
	return r, carry == 0
}

// Quotient and remainder by a nonzero u32.
big_divmod_small :: proc(a: Big, d: u32) -> (q: Big, rem: u32) {
	r: u64
	for i := BIG_LIMBS - 1; i >= 0; i -= 1 {
		cur := (r << 32) | u64(a.limbs[i])
		q.limbs[i] = u32(cur / u64(d))
		r = cur % u64(d)
	}
	return q, u32(r)
}

big_mul :: proc(a, b: Big) -> (r: Big, ok: bool) {
	wide: [2 * BIG_LIMBS]u32
	for i in 0 ..< BIG_LIMBS {
		if a.limbs[i] == 0 {
			continue
		}
		carry: u64
		for j in 0 ..< BIG_LIMBS {
			p := u64(a.limbs[i]) * u64(b.limbs[j]) + u64(wide[i + j]) + carry
			wide[i + j] = u32(p & 0xFFFF_FFFF)
			carry = p >> 32
		}
		wide[i + BIG_LIMBS] = u32(carry)
	}
	for i in 0 ..< BIG_LIMBS {
		r.limbs[i] = wide[i]
	}
	for i in BIG_LIMBS ..< 2 * BIG_LIMBS {
		if wide[i] != 0 {
			return r, false
		}
	}
	return r, true
}

big_mul_pow10 :: proc(a: Big, k: int) -> (r: Big, ok: bool) {
	r = a
	left := k
	for left >= 9 {
		next, fits := big_mul_small(r, 1_000_000_000)
		if !fits {
			return r, false
		}
		r = next
		left -= 9
	}
	scale := u32(1)
	for _ in 0 ..< left {
		scale *= 10
	}
	return big_mul_small(r, scale)
}

big_to_u128 :: proc(a: Big) -> (v: u128, ok: bool) {
	for i in 4 ..< BIG_LIMBS {
		if a.limbs[i] != 0 {
			return 0, false
		}
	}
	for i := 3; i >= 0; i -= 1 {
		v = (v << 32) | u128(a.limbs[i])
	}
	return v, true
}
