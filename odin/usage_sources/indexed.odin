package usage_sources

import "core:mem"
import "core:os"
import "core:slice"
import "core:time"
import "core:unicode/utf8"

// Opt-in indexed refresh: disposable derived generations keyed by
// (canonical path, source kind, conversation/workspace, content
// epoch, device/inode, schema, parser generation, rate fingerprint).
// The scanner owns the record schema and reconstruction; storage IO
// is borrowed through Index_IO supplied by the host (no reverse
// import of the storage package). Warm hits verify the SHA-256 of the
// complete prefix and replay normalized pre-since candidates with
// zero body decoder calls; only the tail past `complete` is decoded.

INDEX_SCHEMA_V :: u64(1)
PARSER_GENERATION :: u64(1)
IDX_MAX_SECTIONS :: 128
IDX_MAX_CANDIDATES :: 65536
IDX_MAX_TEXT_BYTES :: 64 * 1024 * 1024
IDX_MAX_FIELD_BYTES :: 4096
IDX_MAX_FILE_BYTES :: 128 * 1024 * 1024
IDX_SECTION_MAGIC :: u32(0x47495331) // "GIS1"

Index_Key :: struct {
	schema:           u64,
	parser:           u64,
	rate_fingerprint: [32]u8,
}

Index_Stats :: struct {
	decoder_calls:       u64,
	prefix_bytes:        u64,
	tail_bytes:          u64,
	replayed_candidates: u64,
	staged_bytes:        u64,
	hits:                u64,
	misses:              u64,
	index_unchanged:     bool,
	index_overflow:      bool,
	index_corrupt:       bool,
	write_failed:        bool,
}

Index_Read_At :: proc(ctx: rawptr, offset: u64, buf: []u8) -> (int, Error)
Index_Write :: proc(ctx: rawptr, buf: []u8) -> Error
Index_Write_At :: proc(ctx: rawptr, offset: u64, buf: []u8) -> Error

Index_IO :: struct {
	ctx:      rawptr,
	read_at:  Index_Read_At,
	write:    Index_Write,
	write_at: Index_Write_At,
	has_index: bool,
}

@(private)
section_meta :: struct {
	canonical:     string,
	conversation:  string,
	workspace:     string,
	has_workspace: bool,
	source:        Source,
	content_epoch: u64,
	parser:        u64,
	schema:        u64,
	device:        u64,
	inode_lo:      u64,
	inode_hi:      u64,
	mtime_secs:    i64,
	mtime_nanos:   u32,
	ctime_secs:    i64,
	ctime_nanos:   u32,
	observed:      u64,
	complete:      u64,
	prefix_sha:    [32]u8,
	counts:        Counts,
	ctx_has_session_row: bool,
	ctx_session:   string,
	ctx_model:     string,
	ctx_directory: string,
	ctx_has_directory: bool,
	ctx_effort:    string,
	ctx_has_effort: bool,
	cand_offset:   u64,
	cand_count:    u64,
	cand_bytes:    u64,
}

free_section_meta :: proc(m: ^section_meta, a: mem.Allocator) {
	if m.canonical != "" { delete(m.canonical, a) }
	if m.conversation != "" { delete(m.conversation, a) }
	if m.workspace != "" { delete(m.workspace, a) }
	if m.ctx_session != "" { delete(m.ctx_session, a) }
	if m.ctx_model != "" { delete(m.ctx_model, a) }
	if m.ctx_directory != "" { delete(m.ctx_directory, a) }
	if m.ctx_effort != "" { delete(m.ctx_effort, a) }
	m^ = {}
}

// --- bounded payload reader over Index_IO.read_at ---------------------------

@(private)
idx_reader :: struct {
	io:      Index_IO,
	buf:     [8192]u8,
	pos:     int,
	end:     int,
	file_pos: u64, // file offset of buf[0]
	next:    u64, // file offset after buffered end
	eof:     bool,
}

idx_reader_init :: proc(r: ^idx_reader, io: Index_IO) {
	r.io = io
	r.pos = 0
	r.end = 0
	r.file_pos = 0
	r.next = 0
	r.eof = false
}

idx_seek :: proc(r: ^idx_reader, offset: u64) {
	r.pos = 0
	r.end = 0
	r.file_pos = offset
	r.next = offset
	r.eof = false
}

idx_fill :: proc(r: ^idx_reader) -> bool {
	if r.eof { return false }
	if r.pos < r.end { return true }
	r.file_pos = r.next
	n, e := r.io.read_at(r.io.ctx, r.next, r.buf[:])
	if e != .None || n <= 0 {
		r.eof = true
		r.pos = 0
		r.end = 0
		return false
	}
	r.next += u64(n)
	r.pos = 0
	r.end = n
	return true
}

idx_read_byte :: proc(r: ^idx_reader) -> (u8, bool) {
	if !idx_fill(r) { return 0, false }
	v := r.buf[r.pos]
	r.pos += 1
	return v, true
}

idx_read_exact :: proc(r: ^idx_reader, out: []u8) -> bool {
	got := 0
	for got < len(out) {
		if !idx_fill(r) { return false }
		take := min(len(out) - got, r.end - r.pos)
		copy(out[got:], r.buf[r.pos:r.pos + take])
		r.pos += take
		got += take
	}
	return true
}

idx_skip :: proc(r: ^idx_reader, n: u64) -> bool {
	remaining := n
	for remaining > 0 {
		if !idx_fill(r) { return false }
		avail := u64(r.end - r.pos)
		take := min(avail, remaining)
		r.pos += int(take)
		remaining -= take
	}
	return true
}

idx_u8 :: proc(r: ^idx_reader) -> (u8, bool) { return idx_read_byte(r) }

idx_u32 :: proc(r: ^idx_reader) -> (u32, bool) {
	b: [4]u8
	if !idx_read_exact(r, b[:]) { return 0, false }
	v: u32
	for i in 0 ..< 4 { v |= u32(b[i]) << uint(8 * i) }
	return v, true
}

idx_u64 :: proc(r: ^idx_reader) -> (u64, bool) {
	b: [8]u8
	if !idx_read_exact(r, b[:]) { return 0, false }
	v: u64
	for i in 0 ..< 8 { v |= u64(b[i]) << uint(8 * i) }
	return v, true
}

idx_i64 :: proc(r: ^idx_reader) -> (i64, bool) {
	v, ok := idx_u64(r)
	return i64(v), ok
}

idx_str :: proc(r: ^idx_reader, max_bytes: int, a: mem.Allocator) -> (string, bool) {
	n32, ok := idx_u32(r)
	if !ok || n32 > u32(max_bytes) { return "", false }
	if n32 == 0 { return "", true }
	buf, berr := make([]u8, int(n32), a)
	if berr != nil { return "", false }
	if !idx_read_exact(r, buf) { delete(buf, a); return "", false }
	s := string(buf)
	if !utf8.valid_string(s) { delete(buf, a); return "", false }
	return s, true
}

idx_bytes32 :: proc(r: ^idx_reader) -> ([32]u8, bool) {
	out: [32]u8
	ok := idx_read_exact(r, out[:])
	return out, ok
}

idx_tell :: proc(r: ^idx_reader) -> u64 {
	if r.pos < r.end { return r.file_pos + u64(r.pos) }
	return r.next
}

idx_str_acc :: proc(r: ^idx_reader, max_bytes: int, a: mem.Allocator, dst: ^string, good: ^bool) {
	s, ok := idx_str(r, max_bytes, a)
	dst^ = s
	good^ = good^ && ok
}

// --- SHA-256 (prefix digests; same construction as the envelope) -----------

@(private)
sha256_ctx :: struct {
	h: [8]u32,
	buf: [64]u8,
	buflen: int,
	total: u64,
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
sha256_byte :: proc(c: ^sha256_ctx, b: u8) {
	c.buf[c.buflen] = b
	c.buflen += 1
	if c.buflen == 64 { sha256_transform(c, c.buf[:]); c.buflen = 0 }
}

@(private)
sha256_update :: proc(c: ^sha256_ctx, data: []u8) {
	c.total += u64(len(data))
	pos := 0
	if c.buflen > 0 {
		take := min(64 - c.buflen, len(data))
		copy(c.buf[c.buflen:], data[:take])
		c.buflen += take
		pos += take
		if c.buflen == 64 { sha256_transform(c, c.buf[:]); c.buflen = 0 }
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
	sha256_byte(c, 0x80)
	for c.buflen != 56 { sha256_byte(c, 0) }
	for i in 0 ..< 8 { sha256_byte(c, u8(bitlen >> uint(56 - 8 * i))) }
	out: [32]u8
	for i in 0 ..< 8 {
		out[i * 4] = u8(c.h[i] >> 24)
		out[i * 4 + 1] = u8(c.h[i] >> 16)
		out[i * 4 + 2] = u8(c.h[i] >> 8)
		out[i * 4 + 3] = u8(c.h[i])
	}
	return out
}

// hash_prefix_file streams [0..complete) of a source file, returning
// its SHA-256 and the last <=256 bytes (boundary refill source).
@(private)
hash_prefix_bytes :: proc(path: string, complete: u64, chunk: []u8) -> (digest: [32]u8, boundary: [256]u8, boundary_count: int, err: Error) {
	fh, oerr := os.open(path, {.Read, .Non_Blocking})
	if oerr != nil || fh == nil { return {}, {}, 0, .IO }
	defer os.close(fh)
	c: sha256_ctx
	sha256_init(&c)
	pos: u64
	ring: [256]u8
	ring_count := 0
	for pos < complete {
		want := int(min(u64(len(chunk)), complete - pos))
		n, rerr := os.read(fh, chunk[:want])
		if rerr != nil || n == 0 { return {}, {}, 0, .IO }
		sha256_update(&c, chunk[:n])
		for bi in 0 ..< n {
			// shift-keep last 256 (complete is <= observed; bounded work
			// per byte is fine at 32KiB chunks for correctness; the
			// common path copies in bulk below via ring append).
			ring[ring_count] = chunk[bi]
			ring_count += 1
			if ring_count == 256 {
				copy(ring[:255], ring[1:256])
				ring_count = 255
			}
		}
		pos += u64(n)
	}
	return sha256_final(&c), ring, ring_count, .None
}

source_tag_of :: proc(src: Source) -> u8 {
	switch src {
	case .Claude: return 1
	case .Codex: return 2
	case .Antigravity: return 3
	}
	return 0
}

source_of_tag :: proc(tag: u8) -> (Source, bool) {
	switch tag {
	case 1: return .Claude, true
	case 2: return .Codex, true
	case 3: return .Antigravity, true
	}
	return .Claude, false
}

// parse_index_sections reads and validates the whole payload header
// and section directory (candidates are skipped by byte count and
// re-read only for matched hits). Any structural defect makes the
// whole generation unusable: callers fall back to a cold rebuild and
// never consume a valid prefix of a corrupt envelope.
parse_index_sections :: proc(s: ^Scanner, io: Index_IO, key: Index_Key, out: ^[dynamic]section_meta) -> (rate_matches: bool, ok: bool) {
	a := s.allocator
	r: idx_reader
	idx_reader_init(&r, io)
	schema, s_ok := idx_u64(&r)
	parser, p_ok := idx_u64(&r)
	fp, _ := idx_bytes32(&r)
	count, c_ok := idx_u64(&r)
	if !s_ok || !p_ok || !c_ok { return false, false }
	rate_matches = fp == key.rate_fingerprint
	if schema != key.schema || parser != key.parser { return rate_matches, false }
	if count > IDX_MAX_SECTIONS { return rate_matches, false }
	for _ in 0 ..< int(count) {
		m: section_meta
		good := true
		magic, m_ok := idx_u32(&r)
		good = good && m_ok && magic == IDX_SECTION_MAGIC
		tag, t_ok := idx_u8(&r)
		src, src_ok := source_of_tag(tag)
		good = good && t_ok && src_ok
		m.source = src
		m.content_epoch, _ = idx_u64(&r)
		ep, ep_ok := idx_u32(&r)
		es, es_ok := idx_u32(&r)
		m.parser = u64(ep)
		m.schema = u64(es)
		good = good && ep_ok && es_ok
		idx_str_acc(&r, 2048, a, &m.canonical, &good)
		if !good { free_section_meta(&m, a); return rate_matches, false }
		idx_str_acc(&r, 256, a, &m.conversation, &good)
		hw, hw_ok := idx_u8(&r)
		m.has_workspace = hw == 1
		good = good && hw_ok && hw <= 1
		idx_str_acc(&r, 4096, a, &m.workspace, &good)
		m.device, _ = idx_u64(&r)
		m.inode_lo, _ = idx_u64(&r)
		m.inode_hi, _ = idx_u64(&r)
		m.mtime_secs, _ = idx_i64(&r)
		mn, mn_ok := idx_u32(&r)
		m.mtime_nanos = mn
		m.ctime_secs, _ = idx_i64(&r)
		cn, cn_ok := idx_u32(&r)
		m.ctime_nanos = cn
		m.observed, _ = idx_u64(&r)
		m.complete, _ = idx_u64(&r)
		m.prefix_sha, _ = idx_bytes32(&r)
		good = good && mn_ok && cn_ok && mn < 1_000_000_000 && cn < 1_000_000_000
		m.counts.blank, _ = idx_u64(&r)
		m.counts.unrelated, _ = idx_u64(&r)
		m.counts.malformed, _ = idx_u64(&r)
		m.counts.oversized, _ = idx_u64(&r)
		m.counts.context_rows, _ = idx_u64(&r)
		m.counts.missing_context, _ = idx_u64(&r)
		m.counts.before_since, _ = idx_u64(&r)
		m.counts.candidate, _ = idx_u64(&r)
		hrow, hr_ok := idx_u8(&r)
		m.ctx_has_session_row = hrow == 1
		idx_str_acc(&r, IDX_MAX_FIELD_BYTES, a, &m.ctx_session, &good)
		idx_str_acc(&r, IDX_MAX_FIELD_BYTES, a, &m.ctx_model, &good)
		hd, hd_ok := idx_u8(&r)
		m.ctx_has_directory = hd == 1
		idx_str_acc(&r, IDX_MAX_FIELD_BYTES, a, &m.ctx_directory, &good)
		he, he_ok := idx_u8(&r)
		m.ctx_has_effort = he == 1
		idx_str_acc(&r, IDX_MAX_FIELD_BYTES, a, &m.ctx_effort, &good)
		m.cand_count, _ = idx_u64(&r)
		m.cand_bytes, _ = idx_u64(&r)
		good = good && hr_ok && hd_ok && he_ok && hrow <= 1 && hd <= 1 && he <= 1
		// N4 presence/string pairing + Codex stem rule.
		if m.ctx_has_directory == false && len(m.ctx_directory) > 0 { good = false }
		if m.ctx_has_effort == false && len(m.ctx_effort) > 0 { good = false }
		if m.source == .Codex && !m.ctx_has_session_row && m.ctx_session != filename_stem(m.canonical) { good = false }
		if m.complete > m.observed { good = false }
		if m.cand_count != m.counts.candidate + m.counts.before_since { good = false }
		if m.cand_count > IDX_MAX_CANDIDATES { good = false }
		if !good {
			free_section_meta(&m, a)
			return rate_matches, false
		}
		m.cand_offset = idx_tell(&r)
		if !idx_skip(&r, m.cand_bytes) {
			free_section_meta(&m, a)
			return rate_matches, false
		}
		if append(out, m) == 0 {
			free_section_meta(&m, a)
			return rate_matches, false
		}
	}
	return rate_matches, true
}

free_sections :: proc(sections: ^[dynamic]section_meta, a: mem.Allocator) {
	for &m in sections[:] { free_section_meta(&m, a) }
	delete(sections^)
	sections^ = {}
}

// idx_read_candidate decodes one stored candidate; strings are owned
// by the caller (free_event_strings). Validates field shapes.
idx_read_candidate :: proc(r: ^idx_reader, a: mem.Allocator, want_source: Source) -> (Event, bool) {
	ev: Event
	secs, ok1 := idx_i64(r)
	nanos, ok2 := idx_u32(r)
	ev.timestamp = Instant{secs = secs, nanos = nanos}
	good := ok1 && ok2 && nanos < 1_000_000_000
	idx_str_acc(r, IDX_MAX_FIELD_BYTES, a, &ev.session_id, &good)
	if !good { free_event_strings(&ev, a); return {}, false }
	idx_str_acc(r, IDX_MAX_FIELD_BYTES, a, &ev.request_id, &good)
	idx_str_acc(r, IDX_MAX_FIELD_BYTES, a, &ev.message_id, &good)
	idx_str_acc(r, IDX_MAX_FIELD_BYTES, a, &ev.model, &good)
	hd, hd_ok := idx_u8(r)
	ev.has_directory = hd == 1
	idx_str_acc(r, IDX_MAX_FIELD_BYTES, a, &ev.directory, &good)
	good = good && hd_ok && hd <= 1
	he, he_ok := idx_u8(r)
	ev.has_effort = he == 1
	idx_str_acc(r, IDX_MAX_FIELD_BYTES, a, &ev.effort, &good)
	good = good && he_ok && he <= 1
	if ev.has_directory == false && len(ev.directory) > 0 { good = false }
	if ev.has_effort == false && len(ev.effort) > 0 { good = false }
	ev.input_tokens, _ = idx_u64(r)
	ev.output_tokens, _ = idx_u64(r)
	ev.cache_creation_tokens, _ = idx_u64(r)
	ev.cache_read_tokens, _ = idx_u64(r)
	ev.cache_creation_5m_tokens, _ = idx_u64(r)
	ev.cache_creation_1h_tokens, _ = idx_u64(r)
	ev.source = want_source
	if !good { free_event_strings(&ev, a); return {}, false }
	return ev, true
}

// --- generation writer ---------------------------------------------------------

@(private)
idx_writer :: struct {
	io: Index_IO,
	pos: u64,
	failed: bool,
}

idx_w_bytes :: proc(w: ^idx_writer, buf: []u8) {
	if w.failed { return }
	if w.pos > IDX_MAX_FILE_BYTES || u64(len(buf)) > IDX_MAX_FILE_BYTES - w.pos {
		w.failed = true
		return
	}
	if w.io.write(w.io.ctx, buf) != .None { w.failed = true; return }
	w.pos += u64(len(buf))
}

idx_w_u8 :: proc(w: ^idx_writer, v: u8) { idx_w_bytes(w, []u8{v}) }

idx_w_u32 :: proc(w: ^idx_writer, v: u32) {
	b: [4]u8
	for i in 0 ..< 4 { b[i] = u8(v >> uint(8 * i)) }
	idx_w_bytes(w, b[:])
}

idx_w_u64 :: proc(w: ^idx_writer, v: u64) {
	b: [8]u8
	for i in 0 ..< 8 { b[i] = u8(v >> uint(8 * i)) }
	idx_w_bytes(w, b[:])
}

idx_w_i64 :: proc(w: ^idx_writer, v: i64) { idx_w_u64(w, u64(v)) }

idx_w_str :: proc(w: ^idx_writer, s: string) {
	idx_w_u32(w, u32(len(s)))
	idx_w_bytes(w, transmute([]u8)s)
}

stor_times :: proc(f: ^file_state) -> (ms: i64, mn: u32, cs: i64, cn: u32) {
	mt := time.time_to_unix_nano(f.mtime)
	ct := time.time_to_unix_nano(f.ctime)
	split :: proc(v: i64) -> (i64, u32) {
		q := v / 1_000_000_000
		rem := v % 1_000_000_000
		if rem < 0 { q -= 1; rem += 1_000_000_000 }
		return q, u32(rem)
	}
	ms, mn = split(mt)
	cs, cn = split(ct)
	return
}

matched_section :: proc(sections: []section_meta, canonical: string) -> ^section_meta {
	for &m in sections {
		if m.canonical == canonical { return &m }
	}
	return nil
}

section_key_matches :: proc(sec: ^section_meta, res: resolved_file, key: Index_Key) -> bool {
	if sec.source != res.loc.source { return false }
	if sec.conversation != res.loc.conversation { return false }
	if sec.has_workspace != res.loc.has_workspace { return false }
	if sec.has_workspace && sec.workspace != res.loc.workspace { return false }
	if sec.content_epoch != res.loc.content_epoch { return false }
	if sec.schema != key.schema || sec.parser != key.parser { return false }
	if sec.device != res.snap.device { return false }
	if sec.inode_lo != u64(res.snap.inode) || sec.inode_hi != u64(res.snap.inode >> 64) { return false }
	if !res.snap.reliable { return false }
	if res.snap.size < sec.observed { return false }
	return true
}

// process_hit replays one matched section and then decodes only the
// tail past `complete`. Returns (true, .None) when handled; (false,
// .None) requests a cold rescan fallback (corrupt candidate record);
// hard errors return their Error.
process_hit :: proc(s: ^Scanner, b: ^bank, res: resolved_file, cov: Coverage, stop: Stop, io: Index_IO, sec: ^section_meta, prefix_digest: [32]u8, prefix_boundary: [256]u8, prefix_boundary_count: int, stats: ^Index_Stats) -> (bool, Error) {
	a := s.allocator
	fh, oerr := os.open(res.canonical, {.Read, .Non_Blocking})
	if oerr != nil || fh == nil { return false, .IO }
	defer if fh != nil { os.close(fh) }
	snap0, fe := fd_snapshot(s, fh)
	if fe != .None { return false, fe }
	if !snap0.is_regular { return false, .InvalidInput }
	snap, pe := with_path_ctime(s, snap0, res.canonical)
	if pe == .AllocationFailure { return false, .AllocationFailure }
	if pe != .None { return false, .Changed }
	if snap.device != res.snap.device || snap.inode != res.snap.inode { return false, .Changed }

	new_state: file_state
	e: Error
	new_state.locals.allocator = a
	new_state.index.allocator = a
	new_state.captured.allocator = a
	if new_state.canonical, e = clone_str(s, b, res.canonical); e != .None { return false, e }
	if new_state.conversation, e = clone_str(s, b, res.loc.conversation); e != .None { free_file_state(&new_state, a); return false, e }
	if res.loc.has_workspace {
		if new_state.workspace, e = clone_str(s, b, res.loc.workspace); e != .None { free_file_state(&new_state, a); return false, e }
	}
	if new_state.zone_id, e = clone_str(s, b, cov.zone_id); e != .None { free_file_state(&new_state, a); return false, e }
	new_state.source = res.loc.source
	new_state.content_epoch = res.loc.content_epoch
	new_state.has_workspace = res.loc.has_workspace
	new_state.since = cov.since
	new_state.has_since = cov.has_since
	new_state.complete = sec.complete
	new_state.counts.blank = sec.counts.blank
	new_state.counts.unrelated = sec.counts.unrelated
	new_state.counts.malformed = sec.counts.malformed
	new_state.counts.oversized = sec.counts.oversized
	new_state.counts.context_rows = sec.counts.context_rows
	new_state.counts.missing_context = sec.counts.missing_context
	// Restore Codex context (N4): before any Session row the session
	// is the canonical filename stem (validated at parse time).
	if res.loc.source == .Codex {
		new_state.ctx_has_session_row = sec.ctx_has_session_row
		if new_state.ctx.model, e = clone_str(s, b, sec.ctx_model); e != .None { free_file_state(&new_state, a); return false, e }
		if new_state.ctx.directory, e = clone_str(s, b, sec.ctx_directory); e != .None { free_file_state(&new_state, a); return false, e }
		if new_state.ctx.effort, e = clone_str(s, b, sec.ctx_effort); e != .None { free_file_state(&new_state, a); return false, e }
		new_state.ctx.has_directory = sec.ctx_has_directory
		new_state.ctx.has_effort = sec.ctx_has_effort
		if sec.ctx_has_session_row {
			if new_state.ctx.session, e = clone_str(s, b, sec.ctx_session); e != .None { free_file_state(&new_state, a); return false, e }
		} else {
			stem := filename_stem(res.canonical)
			if new_state.ctx.session, e = clone_str(s, b, stem); e != .None { free_file_state(&new_state, a); return false, e }
		}
	}
	// Replay stored candidates: zero decoder calls.
	{
		r: idx_reader
		idx_reader_init(&r, io)
		idx_seek(&r, sec.cand_offset)
		for _ in 0 ..< int(sec.cand_count) {
			ev, cok := idx_read_candidate(&r, a, sec.source)
			if !cok {
				free_file_state(&new_state, a)
				return false, .None // corrupt record: cold fallback
			}
			if stats != nil { stats.replayed_candidates += 1 }
			if ce := capture_candidate(s, b, &new_state, ev); ce != .None {
				free_event_strings(&ev, a)
				free_file_state(&new_state, a)
				return false, ce
			}
			if before_since_cov(cov, ev.timestamp) {
				new_state.counts.before_since += 1
				free_event_strings(&ev, a)
				continue
			}
			new_state.counts.candidate += 1
			ae := admit_local(s, b, &new_state, ev)
			new_state.candidate_seq += 1
			free_event_strings(&ev, a)
			if ae != .None { free_file_state(&new_state, a); return false, ae }
		}
	}
	// Tail past complete through a fresh framer (reconstructs partial
	// UTF-8 / CRLF / oversized-discard state; emits only on LF).
	framer := LineFramer{buffer = s.line}
	// Boundary at `complete` survives unless the tail completes a row.
	new_state.boundary = prefix_boundary
	new_state.boundary_count = prefix_boundary_count
	payload_read: u64
	{
		if se := seek_u64(fh, sec.complete); se != .None { free_file_state(&new_state, a); return false, se }
		end := snap.size
		pos := sec.complete
		for pos < end {
			if stop_requested(s, stop) { free_file_state(&new_state, a); return false, .Cancelled }
			want := int(min(u64(len(s.chunk)), end - pos))
			n, rerr := os.read(fh, s.chunk[:want])
			if rerr == .EOF { free_file_state(&new_state, a); return false, .UnexpectedEOF }
			if rerr != nil { free_file_state(&new_state, a); return false, .IO }
			if n == 0 { free_file_state(&new_state, a); return false, .UnexpectedEOF }
			payload_read += u64(n)
			if stats != nil { stats.tail_bytes += u64(n) }
			for bi in 0 ..< n {
				action, row := framer_byte(&framer, s.chunk[bi])
				pos += 1
				switch action {
				case .Append, .Discard:
				case .Complete:
					new_state.complete = pos
					sn := framer_sample(&framer, new_state.boundary[:])
					new_state.boundary_count = sn
					line_str := string(row)
					if json_blank_line(line_str) {
						new_state.counts.blank += 1
					} else if prowe := process_row(s, b, &new_state, line_str, cov); prowe != .None {
						free_file_state(&new_state, a)
						return false, prowe
					}
					if stop_requested(s, stop) { free_file_state(&new_state, a); return false, .Cancelled }
				case .Oversized:
					new_state.complete = pos
					sn := framer_sample(&framer, new_state.boundary[:])
					new_state.boundary_count = sn
					new_state.counts.oversized += 1
				}
			}
		}
		new_state.observed = end
		sn2 := framer_sample(&framer, new_state.sample[:])
		new_state.sample_count = sn2
		new_state.discarding = framer.state.discarding
		if !framer.state.discarding {
			pend := framer.buffer[:int(framer.state.length)]
			if len(pend) > 0 {
				cp, ce2 := clone_str(s, b, string(pend))
				if ce2 != .None { free_file_state(&new_state, a); return false, ce2 }
				new_state.pending = cp
			}
		}
		if payload_read == 0 {
			// Boundary refill from verified prefix bytes.
			new_state.boundary = prefix_boundary
			new_state.boundary_count = prefix_boundary_count
			new_state.sample = prefix_boundary
			// sample must end at observed==complete here (size unchanged
			// verified by caller stats); keep framer sample instead when
			// a tail existed.
			if sec.observed == sec.complete {
				new_state.sample_count = prefix_boundary_count
			}
		}
	}
	_ = prefix_digest
	new_state.device = snap.device
	new_state.inode = snap.inode
	new_state.mtime = snap.mtime
	new_state.ctime = snap.ctime
	new_state.reliable = snap.reliable
	// End revalidation (identity + path binding), as process_file.
	snap2, fe2 := fd_snapshot(s, fh)
	if fe2 != .None { free_file_state(&new_state, a); return false, fe2 }
	if snap2.device != snap.device || snap2.inode != snap.inode || snap2.size != snap.size || snap2.mtime != snap.mtime {
		free_file_state(&new_state, a)
		return false, .Changed
	}
	psnap, pe2 := path_snapshot(res.canonical, a)
	if pe2 == .AllocationFailure { free_file_state(&new_state, a); return false, .AllocationFailure }
	if pe2 != .None || psnap.device != snap.device || psnap.inode != snap.inode || psnap.size != snap.size || psnap.mtime != snap.mtime || psnap.ctime != snap.ctime {
		free_file_state(&new_state, a)
		return false, .Changed
	}
	if cerr := os.close(fh); cerr != nil { fh = nil; free_file_state(&new_state, a); return false, .IO }
	fh = nil
	if append(&b.files, new_state) == 0 { free_file_state(&new_state, a); return false, .AllocationFailure }
	staged := &b.files[len(b.files) - 1]
	tail := TailState.Empty
	if staged.discarding { tail = .Discarding } else if len(staged.pending) > 0 { tail = .Pending }
	step := ScanStep.Reuse
	if staged.observed > sec.observed { step = .Resume }
	rep := FileReport{
		path = staged.canonical, source = staged.source, step = step, tail_state = tail,
		old_complete_offset = sec.complete, new_complete_offset = staged.complete,
		observed_size = staged.observed, boundary_bytes_read = u64(prefix_boundary_count),
		payload_bytes_read = payload_read, counts = staged.counts,
		local_unique = u64(len(staged.locals)),
	}
	if append(&b.reports, rep) == 0 { return false, .AllocationFailure }
	return true, .None
}

// write_generation streams the new index payload from the staging
// bank (captured candidates in file order). Returns false on any IO
// or consistency failure (caller keeps the live result, discards the
// stage and reports uncached).
write_generation :: proc(s: ^Scanner, b: ^bank, io: Index_IO, key: Index_Key, stats: ^Index_Stats) -> bool {
	if io.write_at == nil { return false }
	w: idx_writer
	w.io = io
	idx_w_u64(&w, key.schema)
	idx_w_u64(&w, key.parser)
	fingerprint := key.rate_fingerprint
	idx_w_bytes(&w, fingerprint[:])
	idx_w_u64(&w, u64(len(b.files)))
	for fi in 0 ..< len(b.files) {
		f := &b.files[fi]
		if u64(len(f.captured)) != f.counts.candidate + f.counts.before_since {
			return false // captured set incomplete (overflow raced): never write a torn generation
		}
		prefix_digest, _, _, he := hash_prefix_bytes(f.canonical, f.complete, s.chunk)
		if he != .None { return false }
		// cand_bytes is patched after the candidates are written.
		idx_w_u32(&w, IDX_SECTION_MAGIC)
		idx_w_u8(&w, source_tag_of(f.source))
		idx_w_u64(&w, f.content_epoch)
		idx_w_u32(&w, u32(PARSER_GENERATION))
		idx_w_u32(&w, u32(INDEX_SCHEMA_V))
		idx_w_str(&w, f.canonical)
		idx_w_str(&w, f.conversation)
		idx_w_u8(&w, 1 if f.has_workspace else 0)
		idx_w_str(&w, f.workspace if f.has_workspace else "")
		idx_w_u64(&w, f.device)
		idx_w_u64(&w, u64(f.inode))
		idx_w_u64(&w, u64(f.inode >> 64))
		ms, mn, cs, cn := stor_times(f)
		idx_w_i64(&w, ms)
		idx_w_u32(&w, mn)
		idx_w_i64(&w, cs)
		idx_w_u32(&w, cn)
		idx_w_u64(&w, f.observed)
		idx_w_u64(&w, f.complete)
		idx_w_bytes(&w, prefix_digest[:])
		idx_w_u64(&w, f.counts.blank)
		idx_w_u64(&w, f.counts.unrelated)
		idx_w_u64(&w, f.counts.malformed)
		idx_w_u64(&w, f.counts.oversized)
		idx_w_u64(&w, f.counts.context_rows)
		idx_w_u64(&w, f.counts.missing_context)
		idx_w_u64(&w, f.counts.before_since)
		idx_w_u64(&w, f.counts.candidate)
		has_row := f.source == .Codex && f.ctx_has_session_row
		idx_w_u8(&w, 1 if has_row else 0)
		idx_w_str(&w, f.ctx.session)
		idx_w_str(&w, f.ctx.model)
		idx_w_u8(&w, 1 if f.ctx.has_directory else 0)
		idx_w_str(&w, f.ctx.directory if f.ctx.has_directory else "")
		idx_w_u8(&w, 1 if f.ctx.has_effort else 0)
		idx_w_str(&w, f.ctx.effort if f.ctx.has_effort else "")
		idx_w_u64(&w, u64(len(f.captured)))
		idx_w_u64(&w, 0) // cand_bytes patched below
		cand_start := w.pos
		for ev in f.captured {
			idx_w_i64(&w, ev.timestamp.secs)
			idx_w_u32(&w, ev.timestamp.nanos)
			idx_w_str(&w, ev.session_id)
			idx_w_str(&w, ev.request_id)
			idx_w_str(&w, ev.message_id)
			idx_w_str(&w, ev.model)
			idx_w_u8(&w, 1 if ev.has_directory else 0)
			idx_w_str(&w, ev.directory if ev.has_directory else "")
			idx_w_u8(&w, 1 if ev.has_effort else 0)
			idx_w_str(&w, ev.effort if ev.has_effort else "")
			idx_w_u64(&w, ev.input_tokens)
			idx_w_u64(&w, ev.output_tokens)
			idx_w_u64(&w, ev.cache_creation_tokens)
			idx_w_u64(&w, ev.cache_read_tokens)
			idx_w_u64(&w, ev.cache_creation_5m_tokens)
			idx_w_u64(&w, ev.cache_creation_1h_tokens)
			if w.failed { return false }
		}
		cand_bytes := w.pos - cand_start
		if io.write_at != nil {
			// cand_bytes field sits at cand_start-8.
			bb: [8]u8
			for i in 0 ..< 8 { bb[i] = u8(cand_bytes >> uint(8 * i)) }
			if io.write_at(io.ctx, cand_start - 8, bb[:]) != .None { return false }
		}
		if w.failed { return false }
	}
	stats.staged_bytes = w.pos
	return !w.failed
}

// refresh_indexed is refresh with a disposable derived generation:
// matched sections replay verified candidates with zero body decoder
// calls for the unchanged prefix; misses rescan from zero with the
// previous bank disabled (never the ordinary sample-only shortcut).
// Generation writing is skipped only on a wholly unchanged hit (N6):
// every enabled file matches its section (device, inode,
// size == old observed, mtime, ctime, complete == old complete,
// verified prefix SHA-256) and the enabled section list, canonical
// selection, schema, parser and rate fingerprint are unchanged.
refresh_indexed :: proc(s: ^Scanner, files: []Location, coverage: Coverage, stop: Stop, io: Index_IO, key: Index_Key, stats: ^Index_Stats) -> Error {
	if !s.initialized { return .InvalidState }
	if u64(len(files)) > s.limits.max_files { return .LimitExceeded }
	if s.generation == max(u64) { return .Overflow }
	if len(coverage.zone_id) == 0 || !utf8.valid_string(coverage.zone_id) { return .InvalidInput }
	if coverage.has_since && coverage.since.nanos >= 1_000_000_000 { return .InvalidInput }
	for loc in files { if !valid_location_shape(loc) { return .InvalidInput } }
	if io.read_at == nil || io.write == nil { return .InvalidInput }
	if stats != nil { stats^ = {} }
	if stop_requested(s, stop) { return .Cancelled }
	a := s.allocator
	decode_before := s.decode_calls

	// Resolve canonical paths + identities (mirrors refresh).
	resolved: [dynamic]resolved_file
	resolved.allocator = a
	defer delete(resolved)
	defer for r in resolved { if r.canonical != "" { delete(r.canonical, a) } }
	for loc in files {
		info, serr := os.stat(loc.path, a)
		if serr == .Out_Of_Memory { return .AllocationFailure }
		if serr != nil { return .IO }
		canon_full := info.fullpath
		info.fullpath = ""
		if info.type != .Regular { delete(canon_full, a); return .InvalidInput }
		fh, oerr := os.open(canon_full, {.Read, .Non_Blocking})
		if oerr != nil || fh == nil { delete(canon_full, a); return .IO }
		snap, fe := fd_snapshot(s, fh)
		cerr := os.close(fh)
		if fe != .None { delete(canon_full, a); return fe }
		if cerr != nil { delete(canon_full, a); return .IO }
		if !snap.is_regular { delete(canon_full, a); return .InvalidInput }
		if snap.device != info.device || snap.inode != info.inode || snap.size != u64(info.size) {
			delete(canon_full, a)
			return .Changed
		}
		snap2, pe := with_path_ctime(s, snap, canon_full)
		if pe == .AllocationFailure { delete(canon_full, a); return .AllocationFailure }
		if pe != .None { delete(canon_full, a); return .Changed }
		snap = snap2
		for r in resolved {
			if r.canonical == canon_full { delete(canon_full, a); return .InvalidInput }
		}
		if append(&resolved, resolved_file{loc = loc, canonical = canon_full, snap = snap}) == 0 {
			delete(canon_full, a)
			return .AllocationFailure
		}
	}
	slice.sort_by(resolved[:], proc(aa, bb: resolved_file) -> bool { return aa.canonical < bb.canonical })

	// Parse the existing generation (if any) before touching banks.
	sections: [dynamic]section_meta
	sections.allocator = a
	rate_matches := false
	sections_ok := false
	if io.has_index {
		rate_matches, sections_ok = parse_index_sections(s, io, key, &sections)
		if !sections_ok {
			free_sections(&sections, a)
			if stats != nil { stats.index_corrupt = true }
		}
	}

	// Fresh staging bank; previous bank held aside and disabled as a
	// resume source for misses, freed at commit like refresh.
	free_bank(&s.staging, a)
	s.staging.files.allocator = a
	s.staging.reports.allocator = a
	old_current := s.current
	s.current = {}
	s.current.files.allocator = a
	s.current.reports.allocator = a
	b := &s.staging
	s.capture_enabled = true
	s.capture_overflow = false
	s.capture_bytes = 0
	s.capture_count = 0

	fail_with_old :: proc(s: ^Scanner, old: bank, e: Error) -> Error {
		free_bank(&s.staging, s.allocator)
		s.staging.files.allocator = s.allocator
		s.staging.reports.allocator = s.allocator
		free_bank(&s.current, s.allocator)
		s.current = old
		s.capture_enabled = false
		return e
	}

	all_unchanged := sections_ok && rate_matches && len(sections) == len(resolved)
	for r in resolved {
		if stop_requested(s, stop) {
			free_sections(&sections, a)
			return fail_with_old(s, old_current, .Cancelled)
		}
		sec := matched_section(sections[:], r.canonical) if sections_ok else nil
		handled := false
		prefix_ok := false
		prefix_digest: [32]u8
		prefix_boundary: [256]u8
		prefix_boundary_count := 0
		file_unchanged := false
		if sec != nil && section_key_matches(sec, r, key) {
			digest, boundary, bcount, he := hash_prefix_bytes(r.canonical, sec.complete, s.chunk)
			if he == .None {
				if stats != nil { stats.prefix_bytes += sec.complete }
				prefix_digest = digest
				prefix_boundary = boundary
				prefix_boundary_count = bcount
				prefix_ok = prefix_digest == sec.prefix_sha
			}
		}
		// M4 anchor (check.py forced-warm-reparse control rewrites this):
		use_index := sec != nil && prefix_ok && section_key_matches(sec, r, key)
		if use_index {
			done, herr := process_hit(s, b, r, coverage, stop, io, sec, prefix_digest, prefix_boundary, prefix_boundary_count, stats)
			if herr != .None {
				free_sections(&sections, a)
				return fail_with_old(s, old_current, herr)
			}
			if done {
				handled = true
				if stats != nil { stats.hits += 1 }
				ms, mn, cs, cn := stor_times(&b.files[len(b.files) - 1])
				file_unchanged = r.snap.size == sec.observed &&
					ms == sec.mtime_secs && mn == sec.mtime_nanos &&
					cs == sec.ctime_secs && cn == sec.ctime_nanos &&
					b.files[len(b.files) - 1].complete == sec.complete
			}
		}
		if !handled {
			if stats != nil { stats.misses += 1 }
			all_unchanged = false
			if pe := process_file(s, b, r, coverage, stop); pe != .None {
				free_sections(&sections, a)
				return fail_with_old(s, old_current, pe)
			}
		} else if !file_unchanged {
			all_unchanged = false
		}
	}
	free_sections(&sections, a)

	overflow := s.capture_overflow || s.capture_count > IDX_MAX_CANDIDATES || s.capture_bytes > IDX_MAX_TEXT_BYTES || len(resolved) > IDX_MAX_SECTIONS
	if stats != nil {
		stats.index_overflow = overflow
		if all_unchanged && !overflow {
			stats.index_unchanged = true
		}
	}
	if !all_unchanged && !overflow {
		if write_generation(s, b, io, key, stats) {
			// generation staged; host finishes/installs the stage
		} else {
			if stats != nil { stats.write_failed = true }
		}
	}
	s.capture_enabled = false
	// Commit via the shared finalize (old current freed there).
	s.current = old_current
	if fe := finalize_bank(s, b, coverage, stop); fe != .None {
		s.capture_enabled = false
		return fe
	}
	if stats != nil {
		stats.decoder_calls = s.decode_calls - decode_before
	}
	return .None
}
