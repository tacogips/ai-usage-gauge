package usage_snapshot

// Deterministic pricing-table fingerprint (design N2): covers the book
// revision, every caller entry, the private fallback table and every
// Antigravity scheduled rate/cutover branch, so any rate update changes
// the digest even when the revision number is forgotten. Pure: no
// allocation, no IO. windows/ is untouched.

@(private)
sha256_ctx :: struct {
	h:      [8]u32,
	buf:    [64]u8,
	buflen: int,
	total:  u64,
}

@(private)
sha256_k := [64]u32{
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

@(private)
rotr32 :: proc(x: u32, n: u32) -> u32 { return (x >> n) | (x << (32 - n)) }

@(private)
sha256_transform :: proc(c: ^sha256_ctx, block: []u8) {
	w: [64]u32
	for i in 0 ..< 16 {
		w[i] = (u32(block[i * 4]) << 24) | (u32(block[i * 4 + 1]) << 16) | (u32(block[i * 4 + 2]) << 8) | u32(block[i * 4 + 3])
	}
	for i in 16 ..< 64 {
		s0 := rotr32(w[i - 15], 7) ~ rotr32(w[i - 15], 18) ~ (w[i - 15] >> 3)
		s1 := rotr32(w[i - 2], 17) ~ rotr32(w[i - 2], 19) ~ (w[i - 2] >> 10)
		w[i] = w[i - 16] + s0 + w[i - 7] + s1
	}
	a, b, cc, d, e, f, g, h := c.h[0], c.h[1], c.h[2], c.h[3], c.h[4], c.h[5], c.h[6], c.h[7]
	for i in 0 ..< 64 {
		s1 := rotr32(e, 6) ~ rotr32(e, 11) ~ rotr32(e, 25)
		ch := (e & f) ~ (~e & g)
		t1 := h + s1 + ch + sha256_k[i] + w[i]
		s0 := rotr32(a, 2) ~ rotr32(a, 13) ~ rotr32(a, 22)
		maj := (a & b) ~ (a & cc) ~ (b & cc)
		t2 := s0 + maj
		h, g, f, e, d, cc, b, a = g, f, e, d + t1, cc, b, a, t1 + t2
	}
	c.h[0] += a; c.h[1] += b; c.h[2] += cc; c.h[3] += d
	c.h[4] += e; c.h[5] += f; c.h[6] += g; c.h[7] += h
}

@(private)
sha256_init :: proc(c: ^sha256_ctx) {
	c.h = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19}
	c.buflen = 0
	c.total = 0
}

@(private)
sha256_update :: proc(c: ^sha256_ctx, data: []u8) {
	c.total += u64(len(data))
	pos := 0
	if c.buflen > 0 {
		need := 64 - c.buflen
		take := min(need, len(data))
		copy(c.buf[c.buflen:], data[:take])
		c.buflen += take
		pos += take
		if c.buflen == 64 {
			sha256_transform(c, c.buf[:])
			c.buflen = 0
		}
	}
	for pos + 64 <= len(data) {
		sha256_transform(c, data[pos:pos + 64])
		pos += 64
	}
	if pos < len(data) {
		copy(c.buf[:], data[pos:])
		c.buflen = len(data) - pos
	}
}

@(private)
sha256_final :: proc(c: ^sha256_ctx) -> [32]u8 {
	bitlen := c.total * 8
	update_byte(c, 0x80)
	for c.buflen != 56 {
		update_byte(c, 0)
	}
	lenbuf: [8]u8
	for i in 0 ..< 8 {
		lenbuf[i] = u8(bitlen >> uint(56 - 8 * i))
	}
	// Feed length without touching total (already captured).
	for b in lenbuf {
		c.buf[c.buflen] = b
		c.buflen += 1
		if c.buflen == 64 {
			sha256_transform(c, c.buf[:])
			c.buflen = 0
		}
	}
	out: [32]u8
	for i in 0 ..< 8 {
		out[i * 4] = u8(c.h[i] >> 24)
		out[i * 4 + 1] = u8(c.h[i] >> 16)
		out[i * 4 + 2] = u8(c.h[i] >> 8)
		out[i * 4 + 3] = u8(c.h[i])
	}
	return out
}

@(private)
update_byte :: proc(c: ^sha256_ctx, b: u8) {
	c.buf[c.buflen] = b
	c.buflen += 1
	if c.buflen == 64 {
		sha256_transform(c, c.buf[:])
		c.buflen = 0
	}
}

@(private)
fp_u64 :: proc(c: ^sha256_ctx, v: u64) {
	buf: [8]u8
	for i in 0 ..< 8 { buf[i] = u8(v >> uint(8 * i)) }
	sha256_update(c, buf[:])
}

@(private)
fp_u32 :: proc(c: ^sha256_ctx, v: u32) {
	buf: [4]u8
	for i in 0 ..< 4 { buf[i] = u8(v >> uint(8 * i)) }
	sha256_update(c, buf[:])
}

@(private)
fp_bool :: proc(c: ^sha256_ctx, v: bool) {
	b: [1]u8 = {1 if v else 0}
	sha256_update(c, b[:])
}

@(private)
fp_str :: proc(c: ^sha256_ctx, s: string) {
	fp_u64(c, u64(len(s)))
	sha256_update(c, transmute([]u8)s)
}

@(private)
fp_entry :: proc(c: ^sha256_ctx, e: RateEntry) {
	fp_str(c, e.model)
	fp_u64(c, e.input)
	fp_u64(c, e.output)
	fp_bool(c, e.has_read); fp_u64(c, e.read)
	fp_bool(c, e.has_5m); fp_u64(c, e.five)
	fp_bool(c, e.has_1h); fp_u64(c, e.oneh)
	fp_bool(c, e.has_upper_input); fp_u64(c, e.upper_input)
	fp_bool(c, e.has_upper_output); fp_u64(c, e.upper_output)
	fp_bool(c, e.has_upper_read); fp_u64(c, e.upper_read)
	fp_bool(c, e.has_upper_creation); fp_u64(c, e.upper_creation)
}

// rate_book_fingerprint hashes revision + entries + private fallback
// table + every Antigravity schedule branch (both sides of each
// cutover). Anchor for the omitted-pricing-key mutation control:
// `fp_u64(c, book.revision)` must stay first.
rate_book_fingerprint :: proc(book: RateBook) -> [32]u8 {
	c: sha256_ctx
	sha256_init(&c)
	tag := "GAUGE-RATES-V1"
	sha256_update(&c, transmute([]u8)tag)
	fp_u64(&c, book.revision)
	fp_u64(&c, u64(len(book.entries)))
	for e in book.entries { fp_entry(&c, e) }
	fb := fallback_table()
	fp_u64(&c, u64(len(fb)))
	for e in fb { fp_entry(&c, e) }
	// Antigravity schedules: probe both sides of every cutover plus
	// open-ended times so cutover edits change the digest.
	agy_models := [5]string{"gemini-4-neon", "gemini-4-hydrogen", "gemini-4-argon", "gemini-4-carbon", "gemini-3.8-flash"}
	probe_secs := [6]i64{0, 1_796_083_199, 1_796_083_200, 1_798_761_599, 1_798_761_600, max(i64) - 1}
	for m in agy_models {
		for s in probe_secs {
			e, ok := agy_schedule_entry(m, s)
			fp_bool(&c, ok)
			if ok { fp_entry(&c, e) }
			fp_u64(&c, u64(s))
		}
	}
	return sha256_final(&c)
}
