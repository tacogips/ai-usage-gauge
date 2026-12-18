package usage_storage

import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// Durable preferences (preferences.bin, magic GAUGEP01): user
// configuration only. No login state, tokens, prompts or raw lines.

MAX_PREFS_FILE_BYTES :: 2 * 1024 * 1024
MAX_FILES_COUNT :: 128
MAX_PATH_BYTES :: 2048
MAX_CONVERSATION_BYTES :: 256
MAX_DIR_BYTES :: 4096
MAX_LABEL_SCALARS :: 200
MAX_LABEL_BYTES :: 800
MAX_NAMES :: 256
MAX_FILTERS :: 128
MAX_PREFS_DECODE_BYTES :: 4 * 1024 * 1024

SRC_TAG_CLAUDE :: u8(1)
SRC_TAG_CODEX :: u8(2)
SRC_TAG_ANTIGRAVITY :: u8(3)
CYCLE_TAG_DAILY :: u8(1)
CYCLE_TAG_WEEKLY :: u8(2)

SRC_BIT_CLAUDE :: u32(1 << 0)
SRC_BIT_CODEX :: u32(1 << 1)
SRC_BIT_ANTIGRAVITY :: u32(1 << 2)
SRC_BITS_ALL :: u32(SRC_BIT_CLAUDE | SRC_BIT_CODEX | SRC_BIT_ANTIGRAVITY)
CHART_LEGACY_BITS :: u32(1 << 3 | 1 << 6)
MASK_SUPPORTED :: u32(0xFF7) // tray CHART_VALID_MASK 0xFFF minus legacy bits 3,6

File_Tuple :: struct {
	source_tag:   u8,
	path:         string,
	conversation: string, // Antigravity only; "" otherwise
}

Name_Pair :: struct {
	directory: string,
	label:     string,
}

Preferences :: struct {
	files:        []File_Tuple,
	enabled_mask: u32,
	has_budget:   bool,
	budget_cents: u64,
	cycle_tag:    u8,
	refresh_secs: u32,
	pie_mask:     u32,
	ratio_mask:   u32,
	show_cost:    bool,
	cost_only:    bool,
	names:        []Name_Pair, // sorted by directory, unique
	directories:  []string, // selected filters, sorted, unique
}

is_control_rune :: proc(r: rune) -> bool {
	return r < 0x20 || (r >= 0x7f && r < 0xa0)
}

// prepare_directory_label applies directory_name_store.rs:152 order
// (N5): reject any Unicode control character in the RAW input before
// trimming, then trim whitespace; empty trimmed output means delete;
// enforce <=200 Unicode scalars and <=800 UTF-8 bytes. The result is
// cloned in `allocator` ("" when delete is true).
prepare_directory_label :: proc(raw: string, allocator: mem.Allocator) -> (label: string, delete: bool, err: Error) {
	if !utf8.valid_string(raw) { return "", false, .Invalid }
	for r in raw {
		if is_control_rune(r) { return "", false, .Invalid }
	}
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 { return "", true, .None }
	if len(trimmed) > MAX_LABEL_BYTES { return "", false, .Limit }
	scalars := 0
	for _ in trimmed {
		scalars += 1
		if scalars > MAX_LABEL_SCALARS { return "", false, .Limit }
	}
	out, cerr := strings.clone(trimmed, allocator)
	if cerr != nil { return "", false, .Allocation }
	return out, false, .None
}

valid_utf8_bounded :: proc(s: string, max_bytes: int) -> bool {
	return len(s) <= max_bytes && utf8.valid_string(s) && !strings.contains_rune(s, 0)
}

configured_bits :: proc(p: ^Preferences) -> u32 {
	mask: u32
	for f in p.files {
		switch f.source_tag {
		case SRC_TAG_CLAUDE: mask |= SRC_BIT_CLAUDE
		case SRC_TAG_CODEX: mask |= SRC_BIT_CODEX
		case SRC_TAG_ANTIGRAVITY: mask |= SRC_BIT_ANTIGRAVITY
		}
	}
	return mask
}

validate_preferences :: proc(p: ^Preferences) -> Error {
	if p == nil { return .Invalid }
	if len(p.files) == 0 || len(p.files) > MAX_FILES_COUNT { return .Invalid }
	seen_paths: [MAX_FILES_COUNT]string
	for f, i in p.files {
		if f.source_tag != SRC_TAG_CLAUDE && f.source_tag != SRC_TAG_CODEX && f.source_tag != SRC_TAG_ANTIGRAVITY {
			return .Invalid
		}
		if !valid_utf8_bounded(f.path, MAX_PATH_BYTES) || len(f.path) == 0 { return .Invalid }
		for r in f.path { if is_control_rune(r) { return .Invalid } }
		if f.source_tag == SRC_TAG_ANTIGRAVITY {
			if !valid_utf8_bounded(f.conversation, MAX_CONVERSATION_BYTES) || len(f.conversation) == 0 { return .Invalid }
			for r in f.conversation { if is_control_rune(r) { return .Invalid } }
		} else if len(f.conversation) != 0 { return .Invalid }
		for j in 0 ..< i {
			if seen_paths[j] == f.path { return .Invalid }
		}
		seen_paths[i] = f.path
	}
	cfg := configured_bits(p)
	if p.enabled_mask == 0 || p.enabled_mask & ~cfg != 0 || p.enabled_mask & ~SRC_BITS_ALL != 0 { return .Invalid }
	if p.has_budget {
		if p.budget_cents < 1 || p.budget_cents > 99_999_999 { return .Invalid }
	} else if p.budget_cents != 0 { return .Invalid }
	if p.cycle_tag != CYCLE_TAG_DAILY && p.cycle_tag != CYCLE_TAG_WEEKLY { return .Invalid }
	if p.refresh_secs < 1 || p.refresh_secs > 3600 { return .Invalid }
	if p.pie_mask == 0 || p.pie_mask & CHART_LEGACY_BITS != 0 || p.pie_mask & ~MASK_SUPPORTED != 0 { return .Invalid }
	if p.ratio_mask & CHART_LEGACY_BITS != 0 || p.ratio_mask & ~MASK_SUPPORTED != 0 { return .Invalid }
	if len(p.names) > MAX_NAMES { return .Limit }
	for n, i in p.names {
		if !valid_utf8_bounded(n.directory, MAX_DIR_BYTES) || len(n.directory) == 0 { return .Invalid }
		if !valid_utf8_bounded(n.label, MAX_LABEL_BYTES) || len(n.label) == 0 { return .Invalid }
		for r in n.label { if is_control_rune(r) { return .Invalid } }
		if i > 0 && !(p.names[i - 1].directory < n.directory) { return .Invalid }
	}
	if len(p.directories) > MAX_FILTERS { return .Limit }
	for d, i in p.directories {
		if !valid_utf8_bounded(d, MAX_DIR_BYTES) || len(d) == 0 { return .Invalid }
		if i > 0 && !(p.directories[i - 1] < d) { return .Invalid }
	}
	return .None
}

// --- bounded LE writer/reader -------------------------------------------

@(private)
bw :: struct {
	buf: [dynamic]u8,
}

@(private)
bw_u8 :: proc(w: ^bw, v: u8) -> bool { return append(&w.buf, v) != 0 }

@(private)
bw_u32 :: proc(w: ^bw, v: u32) -> bool {
	for i in 0 ..< 4 { if !bw_u8(w, u8(v >> uint(8 * i))) { return false } }
	return true
}

@(private)
bw_u64 :: proc(w: ^bw, v: u64) -> bool {
	for i in 0 ..< 8 { if !bw_u8(w, u8(v >> uint(8 * i))) { return false } }
	return true
}

@(private)
bw_str :: proc(w: ^bw, s: string) -> bool {
	if !bw_u32(w, u32(len(s))) { return false }
	for i in 0 ..< len(s) { if !bw_u8(w, s[i]) { return false } }
	return true
}

@(private)
br :: struct {
	buf: []u8,
	pos: int,
}

@(private)
br_remaining :: proc(r: ^br) -> int { return len(r.buf) - r.pos }

@(private)
br_u8 :: proc(r: ^br) -> (u8, bool) {
	if br_remaining(r) < 1 { return 0, false }
	v := r.buf[r.pos]
	r.pos += 1
	return v, true
}

@(private)
br_u32 :: proc(r: ^br) -> (u32, bool) {
	if br_remaining(r) < 4 { return 0, false }
	v: u32
	for i in 0 ..< 4 { v |= u32(r.buf[r.pos + i]) << uint(8 * i) }
	r.pos += 4
	return v, true
}

@(private)
br_u64 :: proc(r: ^br) -> (u64, bool) {
	if br_remaining(r) < 8 { return 0, false }
	v: u64
	for i in 0 ..< 8 { v |= u64(r.buf[r.pos + i]) << uint(8 * i) }
	r.pos += 8
	return v, true
}

// br_str checks the byte length against the remaining cursor BEFORE
// any allocation (subtraction-before-addition discipline).
@(private)
br_str :: proc(r: ^br, max_bytes: int, allocator: mem.Allocator) -> (string, bool) {
	n32, ok := br_u32(r)
	if !ok { return "", false }
	if n32 > u32(max_bytes) { return "", false }
	if u64(n32) > u64(br_remaining(r)) { return "", false }
	n := int(n32)
	s := string(r.buf[r.pos: r.pos + n])
	r.pos += n
	if !utf8.valid_string(s) { return "", false }
	out, cerr := strings.clone(s, allocator)
	if cerr != nil { return "", false }
	return out, true
}

encode_preferences_payload :: proc(p: ^Preferences, allocator: mem.Allocator) -> ([]u8, Error) {
	if e := validate_preferences(p); e != .None { return nil, e }
	w: bw
	w.buf.allocator = allocator
	defer if w.buf != nil { delete(w.buf) }
	ok := bw_u32(&w, u32(len(p.files)))
	for f in p.files {
		ok = ok && bw_u8(&w, f.source_tag) && bw_str(&w, f.path) && bw_str(&w, f.conversation)
	}
	ok = ok && bw_u32(&w, p.enabled_mask)
	ok = ok && bw_u8(&w, 1 if p.has_budget else 0) && bw_u64(&w, p.budget_cents)
	ok = ok && bw_u8(&w, p.cycle_tag) && bw_u32(&w, p.refresh_secs)
	ok = ok && bw_u32(&w, p.pie_mask) && bw_u32(&w, p.ratio_mask)
	ok = ok && bw_u8(&w, 1 if p.show_cost else 0) && bw_u8(&w, 1 if p.cost_only else 0)
	ok = ok && bw_u32(&w, u32(len(p.names)))
	for n in p.names { ok = ok && bw_str(&w, n.directory) && bw_str(&w, n.label) }
	ok = ok && bw_u32(&w, u32(len(p.directories)))
	for d in p.directories { ok = ok && bw_str(&w, d) }
	if !ok { return nil, .Allocation }
	if len(w.buf) > MAX_PREFS_FILE_BYTES { return nil, .Limit }
	out, oerr := make([]u8, len(w.buf), allocator)
	if oerr != nil { return nil, .Allocation }
	copy(out, w.buf[:])
	return out, .None
}

cnt_free_str :: proc(s: string, allocator: mem.Allocator) {
	if s != "" { delete(s, allocator) }
}

destroy_preferences :: proc(p: ^Preferences, allocator: mem.Allocator) {
	if p == nil { return }
	a := allocator
	if a.procedure == nil { a = context.allocator }
	for f in p.files {
		cnt_free_str(f.path, a)
		cnt_free_str(f.conversation, a)
	}
	if p.files != nil { delete(p.files, a) }
	for n in p.names {
		cnt_free_str(n.directory, a)
		cnt_free_str(n.label, a)
	}
	if p.names != nil { delete(p.names, a) }
	for d in p.directories { cnt_free_str(d, a) }
	if p.directories != nil { delete(p.directories, a) }
	p^ = {}
}

// decode_preferences_payload is strict: unknown tags, duplicate or
// unsorted keys, invalid UTF-8, noncanonical booleans, trailing bytes
// and impossible counts are all .Corrupt. On failure the result is
// zero and destroyable.
decode_preferences_payload :: proc(payload: []u8, allocator: mem.Allocator) -> (Preferences, Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	if len(payload) > MAX_PREFS_DECODE_BYTES { return {}, .Limit }
	r := br{buf = payload}
	p: Preferences
	fail :: proc(p: ^Preferences, a: mem.Allocator) -> (Preferences, Error) {
		destroy_preferences(p, a)
		return {}, .Corrupt
	}
	fc, ok1 := br_u32(&r)
	if !ok1 || fc == 0 || fc > MAX_FILES_COUNT { return fail(&p, a) }
	// Each tuple needs at least 1+4+4 bytes; check before allocating.
	if u64(fc) * 9 > u64(br_remaining(&r)) { return fail(&p, a) }
	p.files, _ = make([]File_Tuple, int(fc), a)
	if p.files == nil { return {}, .Allocation }
	for i in 0 ..< int(fc) {
		tag, t_ok := br_u8(&r)
		path, p_ok := br_str(&r, MAX_PATH_BYTES, a)
		p.files[i].path = path
		if !t_ok || !p_ok { return fail(&p, a) }
		conv, c_ok := br_str(&r, MAX_CONVERSATION_BYTES, a)
		p.files[i].conversation = conv
		if !c_ok { return fail(&p, a) }
		p.files[i].source_tag = tag
	}
	en, e_ok := br_u32(&r)
	hb, hb_ok := br_u8(&r)
	cents, c_ok := br_u64(&r)
	cyc, cy_ok := br_u8(&r)
	ref, rf_ok := br_u32(&r)
	pie, pi_ok := br_u32(&r)
	ratio, ra_ok := br_u32(&r)
	sc, sc_ok := br_u8(&r)
	co, co_ok := br_u8(&r)
	if !e_ok || !hb_ok || !c_ok || !cy_ok || !rf_ok || !pi_ok || !ra_ok || !sc_ok || !co_ok { return fail(&p, a) }
	if hb > 1 || sc > 1 || co > 1 { return fail(&p, a) }
	p.enabled_mask = en
	p.has_budget = hb == 1
	p.budget_cents = cents
	p.cycle_tag = cyc
	p.refresh_secs = ref
	p.pie_mask = pie
	p.ratio_mask = ratio
	p.show_cost = sc == 1
	p.cost_only = co == 1
	nc, n_ok := br_u32(&r)
	if !n_ok || nc > MAX_NAMES { return fail(&p, a) }
	if u64(nc) * 8 > u64(br_remaining(&r)) { return fail(&p, a) }
	if nc > 0 {
		p.names, _ = make([]Name_Pair, int(nc), a)
		if p.names == nil { return fail(&p, a) }
		for i in 0 ..< int(nc) {
			dir_s, d_ok := br_str(&r, MAX_DIR_BYTES, a)
			p.names[i].directory = dir_s
			if !d_ok { return fail(&p, a) }
			lab_s, l_ok := br_str(&r, MAX_LABEL_BYTES, a)
			p.names[i].label = lab_s
			if !l_ok { return fail(&p, a) }
		}
	}
	dc, d_ok2 := br_u32(&r)
	if !d_ok2 || dc > MAX_FILTERS { return fail(&p, a) }
	if u64(dc) * 4 > u64(br_remaining(&r)) { return fail(&p, a) }
	if dc > 0 {
		p.directories, _ = make([]string, int(dc), a)
		if p.directories == nil { return fail(&p, a) }
		for i in 0 ..< int(dc) {
			s, s_ok := br_str(&r, MAX_DIR_BYTES, a)
			if !s_ok { return fail(&p, a) }
			p.directories[i] = s
		}
	}
	if br_remaining(&r) != 0 { return fail(&p, a) }
	if e := validate_preferences(&p); e != .None {
		destroy_preferences(&p, a)
		return {}, .Corrupt
	}
	return p, .None
}

explicit_label :: proc(names: []Name_Pair, directory: string) -> (string, bool) {
	for n in names { if n.directory == directory { return n.label, true } }
	return "", false
}

basename_of :: proc(directory: string) -> string {
	start := 0
	for i in 0 ..< len(directory) { if directory[i] == '/' { start = i + 1 } }
	if start == 0 { return directory }
	if start >= len(directory) { return directory }
	return directory[start:]
}

// resolved_label_for: catalog = explicit-name directories plus the
// queried directory, resolved in stable key order; explicit labels
// win over basename fallback and collisions get deterministic
// numbered suffixes skipping occupied labels. Cloned result.
resolved_label_for :: proc(names: []Name_Pair, directory: string, allocator: mem.Allocator) -> (string, Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	keys := make([dynamic]string, 0, len(names) + 1, a)
	defer delete(keys)
	seen := false
	for n in names {
		if n.directory == directory { seen = true }
		if append(&keys, n.directory) == 0 { return "", .Allocation }
	}
	if !seen {
		if append(&keys, directory) == 0 { return "", .Allocation }
	}
	slice.sort(keys[:])
	occupied := make([dynamic]string, 0, len(keys), a)
	owned := make([dynamic]string, 0, len(keys), a)
	defer {
		for o in owned[:] { delete(o, a) }
		delete(owned)
		delete(occupied)
	}
	result := ""
	for k in keys[:] {
		base := ""
		if lab, has := explicit_label(names, k); has { base = lab } else { base = basename_of(k) }
		candidate := base
		owning := false
		n := 2
		for {
			taken := false
			for o in occupied[:] { if o == candidate { taken = true; break } }
			if !taken { break }
			next_digits := int_to_decimal(n)
			suffixed, serr := strings.concatenate({base, " (", next_digits, ")"}, a)
			if serr != nil { return "", .Allocation }
			if owning { delete(candidate, a) }
			candidate = suffixed
			owning = true
			n += 1
			if n > 100000 { break }
		}
		if append(&occupied, candidate) == 0 { return "", .Allocation }
		if owning {
			if append(&owned, candidate) == 0 { return "", .Allocation }
		}
		if k == directory { result = candidate }
	}
	if result == "" { result = basename_of(directory) }
	out, cerr := strings.clone(result, a)
	if cerr != nil { return "", .Allocation }
	return out, .None
}

@(private)
int_to_decimal :: proc(n: int) -> string {
	buf: [16]u8
	pos := len(buf)
	v := n
	if v == 0 { pos -= 1; buf[pos] = '0' }
	for v > 0 {
		pos -= 1
		buf[pos] = u8('0' + v % 10)
		v /= 10
	}
	out, _ := strings.clone(string(buf[pos:]), context.temp_allocator)
	return out
}

display_name :: proc(names: []Name_Pair, directory: string, allocator: mem.Allocator) -> (string, Error) {
	return resolved_label_for(names, directory, allocator)
}

// Unicode-scalar count and byte length of a label (post-prepare checks).
label_scalar_count :: proc(s: string) -> int {
	n := 0
	for _ in s { n += 1 }
	return n
}

