package usage_sources

import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

// One headless package owns the scanner, private file adapter, framer, JSON
// reader and three source decoders. No implicit roots, environment, clock or
// directory traversal: the host supplies exact files through Location.

Limits :: struct {
	max_files:              u64,
	chunk_bytes:            u64,
	max_line_bytes:         u64,
	max_depth:              int,
	max_local_entries:      u64,
	max_bank_variable_bytes: u64,
	max_total_bytes:        u64,
}

default_limits :: proc() -> Limits {
	return Limits{
		max_files = 128,
		chunk_bytes = 32 * 1024,
		max_line_bytes = 1024 * 1024,
		max_depth = 64,
		max_local_entries = 65536,
		max_bank_variable_bytes = 64 * 1024 * 1024,
		max_total_bytes = 256 * 1024 * 1024,
	}
}

Error :: enum {
	None,
	InvalidState,
	InvalidLimits,
	InvalidInput,
	Overflow,
	LimitExceeded,
	AllocationFailure,
	IO,
	UnexpectedEOF,
	Changed,
	Cancelled,
	NoSnapshot,
}

Location :: struct {
	path:          string,
	source:        Source,
	content_epoch: u64,
	conversation:  string, // Antigravity only; nonempty there
	workspace:     string, // Antigravity only, opaque attribution
	has_workspace: bool,
}

Coverage :: struct {
	since:    Instant,
	has_since: bool,
	zone_id:  string,
}

Stop :: struct {
	should_stop: proc(ctx: rawptr) -> bool,
	ctx:         rawptr,
}

Event :: struct {
	source:                  Source,
	timestamp:               Instant,
	session_id:              string,
	request_id:              string,
	message_id:              string,
	model:                   string,
	directory:               string,
	has_directory:           bool,
	effort:                  string,
	has_effort:              bool,
	input_tokens:            u64,
	output_tokens:           u64,
	cache_creation_tokens:   u64,
	cache_read_tokens:       u64,
	cache_creation_5m_tokens: u64,
	cache_creation_1h_tokens: u64,
}

TailState :: enum { Empty, Pending, Discarding }
ScanStep :: enum { Reuse, Resume, Rescan }

Counts :: struct {
	blank:           u64,
	unrelated:       u64,
	malformed:       u64,
	oversized:       u64,
	context_rows:    u64,
	missing_context: u64,
	before_since:    u64,
	candidate:       u64,
}

FileReport :: struct {
	path:                string,
	source:              Source,
	step:                ScanStep,
	tail_state:          TailState,
	old_complete_offset: u64,
	new_complete_offset: u64,
	observed_size:       u64,
	boundary_bytes_read: u64,
	payload_bytes_read:  u64,
	counts:              Counts,
	local_unique:        u64,
}

View :: struct {
	generation: u64,
	events:     []Event,
	reports:    []FileReport,
}

// Owned retained strings for a Codex file. Claude and Antigravity context is
// the file's own framing state only.
@(private)
owned_codex_context :: struct {
	session:       string,
	model:         string,
	directory:     string,
	has_directory: bool,
	effort:        string,
	has_effort:    bool,
}

@(private)
local_entry :: struct {
	ev:  Event,
	seq: u64,
}

// Bounded open-addressed identity index (full equality on probe). Slots are
// reused for replacements; capacity is counted against max_total_bytes.
@(private)
index_slot :: struct {
	occupied: bool,
	hash:     u64,
	local_idx: int,
}

@(private)
file_state :: struct {
	canonical:     string,
	source:        Source,
	content_epoch: u64,
	conversation:  string,
	workspace:     string,
	has_workspace: bool,
	since:         Instant,
	has_since:     bool,
	zone_id:       string,
	device:        u64,
	inode:         u128,
	mtime:         time.Time,
	ctime:         time.Time,
	reliable:      bool,
	complete:      u64,
	observed:      u64,
	boundary:      [256]u8,
	boundary_count: int,
	sample:        [256]u8,
	sample_count:  int,
	pending:       string,
	discarding:    bool,
	ctx_has_session_row: bool,
	ctx:           owned_codex_context,
	counts:        Counts,
	locals:        [dynamic]local_entry,
	index:         [dynamic]index_slot,
	candidate_seq: u64,
	// Pre-since, pre-winner candidates in file order (indexed runs
	// only; owned clones, freed with the file state).
	captured:      [dynamic]Event,
}

@(private)
bank :: struct {
	files:    [dynamic]file_state,
	events:   []Event, // structs copy string headers owned by file locals
	reports:  [dynamic]FileReport,
	variable: u64,
	entries:  u64,
}

Scanner :: struct {
	allocator:    mem.Allocator,
	limits:       Limits,
	initialized:  bool,
	has_snapshot: bool,
	generation:   u64,
	chunk:        []u8,
	line:         []u8,
	scratch:      []u8,
	scratch_bytes: u64,
	current:      bank,
	staging:      bank,
	zone_id:      string,
	has_since:    bool,
	since:        Instant,
	// Indexed-refresh instrumentation (refresh_indexed only).
	capture_enabled: bool,
	capture_overflow: bool,
	capture_bytes: u64,
	capture_count: u64,
	decode_calls: u64,
}

@(private)
valid_limits :: proc(l: Limits) -> bool {
	return l.max_files > 0 && l.chunk_bytes > 0 && l.max_line_bytes > 0 &&
		l.max_depth >= 1 && l.max_depth <= 64 && l.max_local_entries > 0 &&
		l.max_bank_variable_bytes > 0 && l.max_total_bytes > 0
}

init :: proc(s: ^Scanner, limits: Limits, allocator: mem.Allocator) -> Error {
	if s.initialized { return .InvalidState }
	if !valid_limits(limits) { return .InvalidLimits }
	a := allocator
	if a.procedure == nil { a = context.allocator }
	// Checked sizing for scratch buffers, charged against max_total_bytes
	// before any allocation is requested.
	if limits.chunk_bytes > u64(max(int)) || limits.max_line_bytes > u64(max(int)) / 2 {
		return .Overflow
	}
	if limits.max_line_bytes > (max(u64) - limits.chunk_bytes) / 3 {
		return .Overflow
	}
	scratch_total := limits.chunk_bytes + limits.max_line_bytes * 3
	if scratch_total > limits.max_total_bytes {
		return .LimitExceeded
	}
	chunk, err1 := make([]u8, int(limits.chunk_bytes), a)
	if err1 != nil { return .AllocationFailure }
	line, err2 := make([]u8, int(limits.max_line_bytes), a)
	if err2 != nil { delete(chunk, a); return .AllocationFailure }
	scratch, err3 := make([]u8, int(limits.max_line_bytes) * 2, a)
	if err3 != nil { delete(chunk, a); delete(line, a); return .AllocationFailure }
	s^ = Scanner{
		allocator = a,
		limits = limits,
		initialized = true,
		chunk = chunk,
		line = line,
		scratch = scratch,
		scratch_bytes = scratch_total,
	}
	s.current.files.allocator = a
	s.current.reports.allocator = a
	s.staging.files.allocator = a
	s.staging.reports.allocator = a
	return .None
}

destroy :: proc(s: ^Scanner) {
	if !s.initialized { s^ = {}; return }
	a := s.allocator
	free_bank(&s.current, a)
	free_bank(&s.staging, a)
	if s.chunk != nil { delete(s.chunk, a) }
	if s.line != nil { delete(s.line, a) }
	if s.scratch != nil { delete(s.scratch, a) }
	if s.zone_id != "" { delete(s.zone_id, a) }
	s^ = {}
}

view :: proc(s: ^Scanner) -> (View, Error) {
	if !s.initialized { return {}, .InvalidState }
	if !s.has_snapshot { return {}, .NoSnapshot }
	return View{generation = s.generation, events = s.current.events, reports = s.current.reports[:]}, .None
}

@(private)
free_event_strings :: proc(ev: ^Event, a: mem.Allocator) {
	if ev.session_id != "" { delete(ev.session_id, a) }
	if ev.request_id != "" { delete(ev.request_id, a) }
	if ev.message_id != "" { delete(ev.message_id, a) }
	if ev.model != "" { delete(ev.model, a) }
	if ev.directory != "" { delete(ev.directory, a) }
	if ev.effort != "" { delete(ev.effort, a) }
	ev^ = {}
}

@(private)
free_file_state :: proc(f: ^file_state, a: mem.Allocator) {
	if f.canonical != "" { delete(f.canonical, a) }
	if f.conversation != "" { delete(f.conversation, a) }
	if f.workspace != "" { delete(f.workspace, a) }
	if f.zone_id != "" { delete(f.zone_id, a) }
	if f.pending != "" { delete(f.pending, a) }
	if f.ctx.session != "" { delete(f.ctx.session, a) }
	if f.ctx.model != "" { delete(f.ctx.model, a) }
	if f.ctx.directory != "" { delete(f.ctx.directory, a) }
	if f.ctx.effort != "" { delete(f.ctx.effort, a) }
	for &e in f.locals { free_event_strings(&e.ev, a) }
	if f.locals != nil { delete(f.locals) }
	if f.index != nil { delete(f.index) }
	for &ce in f.captured { free_event_strings(&ce, a) }
	if f.captured != nil { delete(f.captured) }
	f^ = {}
}

@(private)
free_bank :: proc(b: ^bank, a: mem.Allocator) {
	for &f in b.files { free_file_state(&f, a) }
	if b.files != nil { delete(b.files) }
	if b.reports != nil { delete(b.reports) }
	if b.events != nil { delete(b.events, a) } // strings owned by locals
	b^ = {}
	b.files.allocator = a
	b.reports.allocator = a
}

@(private)
stop_requested :: proc(s: ^Scanner, stop: Stop) -> bool {
	return stop.should_stop != nil && stop.should_stop(stop.ctx)
}

// Requested live bytes of one bank's dynamic capacities (files, reports,
// events, per-file locals and identity indexes). Counted against
// max_total_bytes alongside variable string bytes and both banks.
@(private)
bank_capacity_bytes :: proc(b: ^bank) -> u64 {
	total: u64 = u64(cap(b.files)) * u64(size_of(file_state)) +
		u64(cap(b.reports)) * u64(size_of(FileReport)) +
		u64(len(b.events)) * u64(size_of(Event))
	for &f in b.files {
		total += u64(cap(f.locals)) * u64(size_of(local_entry)) +
			u64(cap(f.index)) * u64(size_of(index_slot))
	}
	return total
}

@(private)
total_live_bytes :: proc(s: ^Scanner) -> u64 {
	return s.scratch_bytes + u64(len(s.zone_id)) +
		s.current.variable + s.staging.variable +
		bank_capacity_bytes(&s.current) + bank_capacity_bytes(&s.staging)
}

@(private)
bank_reserve_var :: proc(s: ^Scanner, b: ^bank, n: u64) -> Error {
	if n > s.limits.max_bank_variable_bytes || b.variable > s.limits.max_bank_variable_bytes - n {
		return .LimitExceeded
	}
	live := total_live_bytes(s)
	if live > s.limits.max_total_bytes || n > s.limits.max_total_bytes - live {
		return .LimitExceeded
	}
	b.variable += n
	return .None
}

@(private)
clone_str :: proc(s: ^Scanner, b: ^bank, src: string) -> (string, Error) {
	if src == "" { return "", .None }
	if e := bank_reserve_var(s, b, u64(len(src))); e != .None { return "", e }
	out, err := strings.clone(src, s.allocator)
	if err != nil {
		if b.variable >= u64(len(src)) { b.variable -= u64(len(src)) }
		return "", .AllocationFailure
	}
	return out, .None
}

@(private)
clone_event :: proc(s: ^Scanner, b: ^bank, src: Event) -> (Event, Error) {
	out: Event
	out.source = src.source
	out.timestamp = src.timestamp
	out.has_directory = src.has_directory
	out.has_effort = src.has_effort
	out.input_tokens = src.input_tokens
	out.output_tokens = src.output_tokens
	out.cache_creation_tokens = src.cache_creation_tokens
	out.cache_read_tokens = src.cache_read_tokens
	out.cache_creation_5m_tokens = src.cache_creation_5m_tokens
	out.cache_creation_1h_tokens = src.cache_creation_1h_tokens
	e: Error
	if out.session_id, e = clone_str(s, b, src.session_id); e != .None { free_event_strings(&out, s.allocator); return {}, e }
	if out.request_id, e = clone_str(s, b, src.request_id); e != .None { free_event_strings(&out, s.allocator); return {}, e }
	if out.message_id, e = clone_str(s, b, src.message_id); e != .None { free_event_strings(&out, s.allocator); return {}, e }
	if out.model, e = clone_str(s, b, src.model); e != .None { free_event_strings(&out, s.allocator); return {}, e }
	// Absent optionals carry no string, even if a decoder left residue.
	if src.has_directory {
		if out.directory, e = clone_str(s, b, src.directory); e != .None { free_event_strings(&out, s.allocator); return {}, e }
	}
	if src.has_effort {
		if out.effort, e = clone_str(s, b, src.effort); e != .None { free_event_strings(&out, s.allocator); return {}, e }
	}
	return out, .None
}

@(private)
copy_file_state :: proc(s: ^Scanner, b: ^bank, src: ^file_state) -> (file_state, Error) {
	dst: file_state
	dst.source = src.source
	dst.content_epoch = src.content_epoch
	dst.has_workspace = src.has_workspace
	dst.since = src.since
	dst.has_since = src.has_since
	dst.device = src.device
	dst.inode = src.inode
	dst.mtime = src.mtime
	dst.ctime = src.ctime
	dst.reliable = src.reliable
	dst.complete = src.complete
	dst.observed = src.observed
	dst.boundary = src.boundary
	dst.boundary_count = src.boundary_count
	dst.sample = src.sample
	dst.sample_count = src.sample_count
	dst.discarding = src.discarding
	dst.counts = src.counts
	dst.candidate_seq = src.candidate_seq
	dst.locals.allocator = s.allocator
	dst.index.allocator = s.allocator
	dst.captured.allocator = s.allocator
	e: Error
	// Keep dst partially built in locals-free form; caller frees via
	// free_file_state on error after we attach cloned strings.
	if dst.canonical, e = clone_str(s, b, src.canonical); e != .None { return {}, e }
	if dst.conversation, e = clone_str(s, b, src.conversation); e != .None { free_file_state(&dst, s.allocator); return {}, e }
	if dst.workspace, e = clone_str(s, b, src.workspace); e != .None { free_file_state(&dst, s.allocator); return {}, e }
	if dst.zone_id, e = clone_str(s, b, src.zone_id); e != .None { free_file_state(&dst, s.allocator); return {}, e }
	if dst.pending, e = clone_str(s, b, src.pending); e != .None { free_file_state(&dst, s.allocator); return {}, e }
	if dst.ctx.session, e = clone_str(s, b, src.ctx.session); e != .None { free_file_state(&dst, s.allocator); return {}, e }
	if dst.ctx.model, e = clone_str(s, b, src.ctx.model); e != .None { free_file_state(&dst, s.allocator); return {}, e }
	if dst.ctx.directory, e = clone_str(s, b, src.ctx.directory); e != .None { free_file_state(&dst, s.allocator); return {}, e }
	if dst.ctx.effort, e = clone_str(s, b, src.ctx.effort); e != .None { free_file_state(&dst, s.allocator); return {}, e }
	dst.ctx.has_directory = src.ctx.has_directory
	dst.ctx.has_effort = src.ctx.has_effort
	dst.ctx_has_session_row = src.ctx_has_session_row
	for src_e in src.locals {
		cv, ce := clone_event(s, b, src_e.ev)
		if ce != .None { free_file_state(&dst, s.allocator); return {}, ce }
		if append(&dst.locals, local_entry{ev = cv, seq = src_e.seq}) == 0 {
			free_event_strings(&cv, s.allocator)
			free_file_state(&dst, s.allocator)
			return {}, .AllocationFailure
		}
		b.entries += 1
	}
	if ie := index_rebuild(s, &dst); ie != .None { free_file_state(&dst, s.allocator); return {}, ie }
	return dst, .None
}

@(private)
same_identity :: proc(a, b: Event) -> bool {
	return a.source == b.source && a.session_id == b.session_id &&
		a.request_id == b.request_id && a.message_id == b.message_id
}

@(private)
instant_lt :: proc(a, b: Instant) -> bool {
	if a.secs != b.secs { return a.secs < b.secs }
	return a.nanos < b.nanos
}

@(private)
identity_hash :: proc(ev: Event) -> u64 {
	h: u64 = 0xcbf29ce484222325
	mix := proc(h: u64, bs: []u8) -> u64 {
		h := h
		for c in bs { h = (h ~ u64(c)) * 0x100000001b3 }
		return (h ~ 0xff) * 0x100000001b3
	}
	h = mix(h, transmute([]u8)fmt_u64_source(ev.source))
	h = mix(h, transmute([]u8)ev.session_id)
	h = mix(h, transmute([]u8)ev.request_id)
	h = mix(h, transmute([]u8)ev.message_id)
	return h
}

@(private)
fmt_u64_source :: proc(src: Source) -> string {
	switch src {
	case .Claude: return "c"
	case .Codex: return "x"
	case .Antigravity: return "a"
	}
	return "?"
}

// Probe the capped identity index; returns the local index or -1. Probes are
// bounded by the table size and every hit is confirmed by full equality.
@(private)
index_lookup :: proc(f: ^file_state, ev: Event, hash: u64) -> int {
	n := len(f.index)
	if n == 0 { return -1 }
	mask := u64(n - 1)
	pos := hash & mask
	for _ in 0..<n {
		slot := &f.index[pos]
		if !slot.occupied { return -1 }
		if slot.hash == hash && same_identity(f.locals[slot.local_idx].ev, ev) {
			return slot.local_idx
		}
		pos = (pos + 1) & mask
	}
	return -1
}

@(private)
index_rehash :: proc(s: ^Scanner, f: ^file_state, new_cap: int) -> Error {
	// Charge the new table against max_total_bytes before allocating it
	// (the old table is freed only after the new one is built).
	need := u64(new_cap) * u64(size_of(index_slot))
	live := total_live_bytes(s)
	if live > s.limits.max_total_bytes || need > s.limits.max_total_bytes - live { return .LimitExceeded }
	new_index: [dynamic]index_slot
	new_index.allocator = s.allocator
	if reserve(&new_index, new_cap) != nil { return .AllocationFailure }
	for _ in 0..<new_cap { append(&new_index, index_slot{}) }
	mask := u64(new_cap - 1)
	for e, ei in f.locals {
		h := identity_hash(e.ev)
		pos := h & mask
		for new_index[pos].occupied { pos = (pos + 1) & mask }
		new_index[pos] = index_slot{occupied = true, hash = h, local_idx = ei}
	}
	if f.index != nil { delete(f.index) }
	f.index = new_index
	return .None
}

@(private)
index_rebuild :: proc(s: ^Scanner, f: ^file_state) -> Error {
	if f.index != nil { delete(f.index); f.index = nil }
	if len(f.locals) == 0 { return .None }
	cap_n := 16
	for (len(f.locals) + 1) * 10 > cap_n * 7 { cap_n *= 2 }
	if ie := index_rehash(s, f, cap_n); ie != .None { return ie }
	return .None
}

// Admit one candidate into a file's local winners via the identity index.
// Replacements release the old strings' byte budget before reserving the new
// ones, so same-key corrections at capacity reclaim instead of failing.
@(private)
admit_local :: proc(s: ^Scanner, b: ^bank, f: ^file_state, ev: Event) -> Error {
	hash := identity_hash(ev)
	if found := index_lookup(f, ev, hash); found >= 0 {
		e := &f.locals[found]
		if winner_replaced(ev.source, e.ev.timestamp, ev.timestamp) {
			freed := event_var_len(e.ev)
			if b.variable >= freed { b.variable -= freed } else { b.variable = 0 }
			cv, ce := clone_event(s, b, ev)
			if ce != .None {
				b.variable += freed // old strings remain owned; restore budget
				return ce
			}
			free_event_strings(&e.ev, s.allocator)
			e.ev = cv
			e.seq = f.candidate_seq
		}
		return .None
	}
	if b.entries >= s.limits.max_local_entries { return .LimitExceeded }
	// Ensure index capacity before appending (rehash covers existing locals
	// only); the new slot is then placed without a second rehash.
	if len(f.index) == 0 {
		if ie := index_rehash(s, f, 16); ie != .None { return ie }
	} else if (len(f.locals) + 1) * 10 > len(f.index) * 7 {
		new_cap := len(f.index) * 2
		if new_cap < 16 { new_cap = 16 }
		if ie := index_rehash(s, f, new_cap); ie != .None { return ie }
	}
	cv, ce := clone_event(s, b, ev)
	if ce != .None { return ce }
	local_idx := len(f.locals)
	if append(&f.locals, local_entry{ev = cv, seq = f.candidate_seq}) == 0 {
		cv_len := event_var_len(cv)
		free_event_strings(&cv, s.allocator)
		if b.variable >= cv_len { b.variable -= cv_len }
		return .AllocationFailure
	}
	b.entries += 1
	{
		mask := u64(len(f.index) - 1)
		pos := hash & mask
		for f.index[pos].occupied { pos = (pos + 1) & mask }
		f.index[pos] = index_slot{occupied = true, hash = hash, local_idx = local_idx}
	}
	return .None
}

@(private)
replace_owned :: proc(s: ^Scanner, b: ^bank, slot: ^string, src: string) -> Error {
	// Release the replaced string's budget before reserving the new one so
	// same-size replacement at capacity reclaims instead of failing.
	old_len := u64(len(slot^))
	if b.variable >= old_len { b.variable -= old_len } else { b.variable = 0 }
	cv, e := clone_str(s, b, src)
	if e != .None {
		b.variable += old_len
		return e
	}
	if slot^ != "" { delete(slot^, s.allocator) }
	slot^ = cv
	return .None
}

@(private)
framer_restore :: proc(f: ^LineFramer, sample: [256]u8, sample_count: int, pending: string, discarding: bool, limit: int) {
	f.sample = {}
	for i in 0..<sample_count { f.sample[i] = sample[i] }
	f.sample_count = sample_count
	f.sample_next = sample_count % 256
	f.state = {}
	if discarding {
		f.state.discarding = true
		f.state.length = u64(limit)
	} else {
		f.state.length = u64(len(pending))
		copy(f.buffer, pending)
	}
}

@(private)
before_since_cov :: proc(cov: Coverage, ts: Instant) -> bool {
	return cov.has_since && instant_lt(ts, cov.since)
}

// capture_candidate retains one pre-since candidate (file order) for
// the indexed generation. Bounded by the index limits, never by the
// scanner bank: over-limit capture stops and marks overflow so the
// caller discards staging and continues with an ordinary result.
@(private)
capture_candidate :: proc(s: ^Scanner, b: ^bank, f: ^file_state, ev: Event) -> Error {
	if !s.capture_enabled || s.capture_overflow { return .None }
	text_bytes := u64(len(ev.session_id) + len(ev.request_id) + len(ev.message_id) + len(ev.model) + len(ev.directory) + len(ev.effort))
	if s.capture_count >= 65536 || text_bytes > 64 * 1024 * 1024 || s.capture_bytes > 64 * 1024 * 1024 - min(text_bytes, 64 * 1024 * 1024) {
		s.capture_overflow = true
		return .None
	}
	// Clone with the scanner allocator (not bank-charged).
	out: Event
	out.source = ev.source
	out.timestamp = ev.timestamp
	out.has_directory = ev.has_directory
	out.has_effort = ev.has_effort
	out.input_tokens = ev.input_tokens
	out.output_tokens = ev.output_tokens
	out.cache_creation_tokens = ev.cache_creation_tokens
	out.cache_read_tokens = ev.cache_read_tokens
	out.cache_creation_5m_tokens = ev.cache_creation_5m_tokens
	out.cache_creation_1h_tokens = ev.cache_creation_1h_tokens
	cl :: proc(src: string, a: mem.Allocator) -> (string, bool) {
		if src == "" { return "", true }
		o, err := strings.clone(src, a)
		return o, err == nil
	}
	ok := true
	if out.session_id, ok = cl(ev.session_id, s.allocator); !ok { free_event_strings(&out, s.allocator); s.capture_overflow = true; return .None }
	if out.request_id, ok = cl(ev.request_id, s.allocator); !ok { free_event_strings(&out, s.allocator); s.capture_overflow = true; return .None }
	if out.message_id, ok = cl(ev.message_id, s.allocator); !ok { free_event_strings(&out, s.allocator); s.capture_overflow = true; return .None }
	if out.model, ok = cl(ev.model, s.allocator); !ok { free_event_strings(&out, s.allocator); s.capture_overflow = true; return .None }
	if ev.has_directory {
		if out.directory, ok = cl(ev.directory, s.allocator); !ok { free_event_strings(&out, s.allocator); s.capture_overflow = true; return .None }
	}
	if ev.has_effort {
		if out.effort, ok = cl(ev.effort, s.allocator); !ok { free_event_strings(&out, s.allocator); s.capture_overflow = true; return .None }
	}
	if f.captured == nil { f.captured.allocator = s.allocator }
	if append(&f.captured, out) == 0 {
		free_event_strings(&out, s.allocator)
		s.capture_overflow = true
		return .None
	}
	s.capture_count += 1
	s.capture_bytes += text_bytes
	return .None
}

@(private)
process_row :: proc(s: ^Scanner, b: ^bank, f: ^file_state, line: string, cov: Coverage) -> Error {
	scratch := s.scratch
	depth := s.limits.max_depth
	if f.source == .Claude {
		s.decode_calls += 1
		row, disp := decode_claude(line, scratch, depth)
		switch disp {
		case .Unrelated: f.counts.unrelated += 1
		case .Malformed: f.counts.malformed += 1
		case .Candidate:
			ev := Event{
				source = .Claude, timestamp = row.timestamp,
				session_id = row.session, request_id = row.request, message_id = row.message,
				model = row.model, directory = row.directory if row.has_directory else "", has_directory = row.has_directory,
				effort = row.effort, has_effort = row.has_effort,
				input_tokens = row.input, output_tokens = row.output,
				cache_creation_tokens = row.cache_creation, cache_read_tokens = row.cache_read,
				cache_creation_5m_tokens = row.cache_5m, cache_creation_1h_tokens = row.cache_1h,
			}
			if ce := capture_candidate(s, b, f, ev); ce != .None { return ce }
			if before_since_cov(cov, row.timestamp) { f.counts.before_since += 1; return .None }
			f.counts.candidate += 1
			e := admit_local(s, b, f, ev)
			f.candidate_seq += 1
			return e
		}
		return .None
	}
	if f.source == .Antigravity {
		s.decode_calls += 1
		row, disp := decode_antigravity(line, scratch, depth)
		switch disp {
		case .Unrelated: f.counts.unrelated += 1
		case .Malformed: f.counts.malformed += 1
		case .Candidate:
			step_buf: [24]u8
			step_str := format_i64(row.step, step_buf[:])
			ev := Event{
				source = .Antigravity, timestamp = row.timestamp,
				session_id = f.conversation, request_id = step_str, message_id = step_str,
				model = row.model, directory = f.workspace, has_directory = f.has_workspace,
				effort = row.effort, has_effort = len(row.effort) > 0,
				input_tokens = row.input, output_tokens = row.output,
				cache_creation_tokens = row.cache_creation, cache_read_tokens = row.cache_read,
			}
			if ce := capture_candidate(s, b, f, ev); ce != .None { return ce }
			if before_since_cov(cov, row.timestamp) { f.counts.before_since += 1; return .None }
			f.counts.candidate += 1
			e := admit_local(s, b, f, ev)
			f.candidate_seq += 1
			return e
		}
		return .None
	}
	// Codex
	s.decode_calls += 1
	row := decode_codex(line, scratch, depth)
	switch row.kind {
	case .Unrelated:
		f.counts.unrelated += 1
	case .Malformed:
		f.counts.malformed += 1
	case .Session:
		f.counts.context_rows += 1
		f.ctx_has_session_row = true
		changed := len(row.session) > 0 && row.session != f.ctx.session
		if changed {
			if e := replace_owned(s, b, &f.ctx.session, row.session); e != .None { return e }
			if e := replace_owned(s, b, &f.ctx.model, ""); e != .None { return e }
			if e := replace_owned(s, b, &f.ctx.effort, ""); e != .None { return e }
			f.ctx.has_effort = false
		}
		if e := replace_owned(s, b, &f.ctx.directory, row.directory if row.has_directory else ""); e != .None { return e }
		f.ctx.has_directory = row.has_directory
	case .Turn:
		f.counts.context_rows += 1
		if e := replace_owned(s, b, &f.ctx.model, row.model); e != .None { return e }
		if e := replace_owned(s, b, &f.ctx.effort, row.effort); e != .None { return e }
		f.ctx.has_effort = row.has_effort
	case .Usage:
		if len(f.ctx.model) == 0 {
			f.counts.missing_context += 1
			return .None
		}
		id_buf: [104]u8
		req, ok := codex_request_identity(row.total, id_buf[:])
		if !ok { return .Overflow }
		ev := Event{
			source = .Codex, timestamp = row.timestamp,
			session_id = f.ctx.session, request_id = req, message_id = "",
			model = f.ctx.model, directory = f.ctx.directory, has_directory = f.ctx.has_directory,
			effort = f.ctx.effort, has_effort = f.ctx.has_effort,
			input_tokens = uncached_input(row.last[0], row.last[1]),
			output_tokens = row.last[2], cache_read_tokens = row.last[1],
		}
		if ce := capture_candidate(s, b, f, ev); ce != .None { return ce }
		if before_since_cov(cov, row.timestamp) { f.counts.before_since += 1; return .None }
		f.counts.candidate += 1
		e := admit_local(s, b, f, ev)
		f.candidate_seq += 1
		return e
	}
	return .None
}

@(private)
format_i64 :: proc(v: i64, out: []u8) -> string {
	neg := v < 0
	mag: u64 = u64(v) if !neg else u64(-(v + 1)) + 1
	digits: [20]u8
	n := 0
	for {
		digits[n] = u8(mag % 10) + '0'; n += 1; mag /= 10
		if mag == 0 { break }
	}
	pos := 0
	if neg { out[pos] = '-'; pos += 1 }
	for n > 0 { n -= 1; out[pos] = digits[n]; pos += 1 }
	return string(out[:pos])
}

@(private)
event_var_len :: proc(ev: Event) -> u64 {
	return u64(len(ev.session_id) + len(ev.request_id) + len(ev.message_id) +
		len(ev.model) + len(ev.directory) + len(ev.effort))
}

@(private)
resolved_file :: struct {
	loc:       Location,
	canonical: string, // temp-owned during refresh only
	snap:      stat_snapshot,
}

@(private)
stat_snapshot :: struct {
	device, size: u64,
	inode:        u128,
	mtime, ctime: time.Time,
	is_regular:   bool,
	reliable:     bool,
}

@(private)
bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) { return false }
	for i in 0..<len(a) { if a[i] != b[i] { return false } }
	return true
}

// Read exactly to end from the current position. Returns UnexpectedEOF on a
// zero read before end (handled by caller loop).
@(private)
read_exact_into :: proc(f: ^os.File, buf: []u8) -> (int, Error) {
	got := 0
	for got < len(buf) {
		n, err := os.read(f, buf[got:])
		// core:os reports end-of-file as err == .EOF with n == 0.
		if err == .EOF { return got, .UnexpectedEOF }
		if err != nil { return got, .IO }
		if n == 0 { return got, .UnexpectedEOF }
		got += n
	}
	return got, .None
}

@(private)
snapshot_of :: proc(info: os.File_Info) -> stat_snapshot {
	// core:os creation_time is st_birthtimespec (btime), not the status
	// change time. It is never trusted as ctime: with_path_ctime overlays
	// the real (st_mtim, st_ctim) from the by-path POSIX adapter and
	// propagates allocation failure, which forces a rescan instead of a
	// silent reuse.
	return stat_snapshot{
		device = info.device, size = u64(info.size), inode = info.inode,
		mtime = info.modification_time, ctime = info.modification_time,
		is_regular = info.type == .Regular,
		reliable = info.inode != 0 && info.device != 0,
	}
}

// fstat through the scanner allocator (never context.temp_allocator); the
// cloned fullpath is released here. core:os reports btime as ctime, so the
// real (st_mtim, st_ctim) stamp is NOT taken from this snapshot: every
// caller immediately overlays it via with_path_ctime, which propagates
// .AllocationFailure instead of silently downgrading reliability. The
// post-read caller compares only device/inode/size/mtime from this fd
// snapshot, whose mtime comes from the same st_mtim source.
@(private)
fd_snapshot :: proc(s: ^Scanner, fh: ^os.File) -> (stat_snapshot, Error) {
	info, ferr := os.fstat(fh, s.allocator)
	if ferr != nil {
		if ferr == .Out_Of_Memory { return {}, .AllocationFailure }
		return {}, .IO
	}
	defer if info.fullpath != "" { delete(info.fullpath, s.allocator) }
	if info.size < 0 { return {}, .InvalidInput }
	return snapshot_of(info), .None
}

// Overlay the by-path POSIX stamp (real ctime) onto an fd snapshot. The
// by-path stat must still resolve to the same (device, inode); otherwise
// the path was replaced under the open file and the caller sees .Changed.
@(private)
with_path_ctime :: proc(s: ^Scanner, snap: stat_snapshot, path: string) -> (stat_snapshot, Error) {
	ps, pe := path_snapshot(path, s.allocator)
	if pe != .None { return snap, pe }
	if ps.device != snap.device || ps.inode != snap.inode { return snap, .Changed }
	out := snap
	out.ctime = ps.ctime
	out.mtime = ps.mtime
	out.reliable = out.reliable && ps.reliable
	return out, .None
}

// Seek to `offset` and read exactly len(expected) bytes (looping over
// short positive reads via read_exact_into), reporting whether they equal
// `expected`. Used for Verify_Growth boundary, pending and discard-sample
// checks; bytes read are returned for FileReport accounting. A mismatch
// is (false, n, .None); EOF before len(expected) is .UnexpectedEOF.
@(private)
verify_region :: proc(fh: ^os.File, buf: []u8, offset: u64, expected: []u8) -> (bool, int, Error) {
	if len(expected) > len(buf) { return false, 0, .InvalidInput }
	if se := seek_u64(fh, offset); se != .None { return false, 0, se }
	n, re := read_exact_into(fh, buf[:len(expected)])
	if re != .None { return false, n, re }
	return bytes_equal(buf[:len(expected)], expected), n, .None
}

@(private)
seek_u64 :: proc(fh: ^os.File, off: u64) -> Error {
	if off > u64(max(i64)) { return .Overflow }
	if _, se := os.seek(fh, i64(off), .Start); se != nil { return .IO }
	return .None
}

@(private)
binding_matches :: proc(f: ^file_state, loc: Location, cov: Coverage) -> bool {
	return f.source == loc.source && f.content_epoch == loc.content_epoch &&
		f.conversation == loc.conversation && f.has_workspace == loc.has_workspace &&
		(!f.has_workspace || f.workspace == loc.workspace) &&
		f.has_since == cov.has_since && (!cov.has_since || f.since == cov.since) &&
		f.zone_id == cov.zone_id
}

// Process one already-resolved file into staging. stop checks happen here.
@(private)
process_file :: proc(s: ^Scanner, b: ^bank, res: resolved_file, cov: Coverage, stop: Stop) -> Error {
	a := s.allocator
	// Open the resolved canonical path once (never the raw caller path a
	// second time). Non-blocking so a FIFO cannot stall the scan; the
	// regular-file check below rejects non-regular inputs as InvalidInput.
	fh, oerr := os.open(res.canonical, {.Read, .Non_Blocking})
	if oerr != nil || fh == nil { return .IO }
	defer if fh != nil { os.close(fh) }
	snap0, fe := fd_snapshot(s, fh)
	if fe != .None { return fe }
	if !snap0.is_regular { return .InvalidInput }
	snap, pe := with_path_ctime(s, snap0, res.canonical)
	if pe == .AllocationFailure { return .AllocationFailure }
	if pe != .None { return .Changed }
	if snap.device != res.snap.device || snap.inode != res.snap.inode { return .Changed }

	prev: ^file_state
	if s.current.files != nil {
		for &pf in s.current.files {
			if pf.canonical == res.canonical { prev = &pf; break }
		}
	}
	old_complete: u64
	boundary_read: u64
	payload_read: u64

	new_state: file_state
	e: Error
	decision := CheckpointDecision.Rescan
	if prev != nil {
		old_complete = prev.complete
		identity_ok := prev.device == snap.device && prev.inode == snap.inode
		stamps_ok := prev.mtime == snap.mtime && prev.ctime == snap.ctime
		decision = checkpoint_decision(CheckpointInput{
			present = true, binding_matches = binding_matches(prev, res.loc, cov),
			metadata_reliable = prev.reliable && snap.reliable,
			identity_matches = identity_ok, complete = prev.complete,
			observed = prev.observed, size = snap.size, stamps_match = stamps_ok,
		})
	}

	reuse := false
	resume := false
	if decision == .Reuse {
		reuse = true
	} else if decision == .Verify_Growth {
		// Verify saved boundary, then pending (or discard sample).
		bn := prev.boundary_count
		if bn > 0 {
			tmp: [256]u8
			ok, n, re := verify_region(fh, tmp[:], prev.complete - u64(bn), prev.boundary[:bn])
			boundary_read += u64(n)
			if re != .None { return re }
			if !ok { decision = .Rescan }
		}
		if decision == .Verify_Growth && !prev.discarding && len(prev.pending) > 0 {
			// Reuse the single line buffer; no fresh heap allocation.
			ok, n, re := verify_region(fh, s.line, prev.complete, transmute([]u8)prev.pending)
			boundary_read += u64(n)
			if re != .None { return re }
			if !ok { decision = .Rescan }
		}
		if decision == .Verify_Growth && prev.discarding {
			sn := prev.sample_count
			if sn > 0 {
				tmp2: [256]u8
				ok, n, re := verify_region(fh, tmp2[:], prev.observed - u64(sn), prev.sample[:sn])
				boundary_read += u64(n)
				if re != .None { return re }
				if !ok { decision = .Rescan }
			}
		}
		if decision == .Verify_Growth { resume = true }
	}

	if reuse || resume {
		copied, ce := copy_file_state(s, b, prev)
		if ce != .None { return ce }
		new_state = copied
	} else {
		new_state.locals.allocator = a
		new_state.index.allocator = a
		new_state.captured.allocator = a
		if new_state.canonical, e = clone_str(s, b, res.canonical); e != .None { return e }
		if new_state.conversation, e = clone_str(s, b, res.loc.conversation); e != .None { free_file_state(&new_state, a); return e }
		if res.loc.has_workspace {
			if new_state.workspace, e = clone_str(s, b, res.loc.workspace); e != .None { free_file_state(&new_state, a); return e }
		}
		if new_state.zone_id, e = clone_str(s, b, cov.zone_id); e != .None { free_file_state(&new_state, a); return e }
		new_state.source = res.loc.source
		new_state.content_epoch = res.loc.content_epoch
		new_state.has_workspace = res.loc.has_workspace
		new_state.since = cov.since
		new_state.has_since = cov.has_since
		new_state.complete = 0
		if res.loc.source == .Codex {
			stem := filename_stem(res.canonical)
			if new_state.ctx.session, e = clone_str(s, b, stem); e != .None { free_file_state(&new_state, a); return e }
		}
	}

	if !reuse {
		framer := LineFramer{buffer = s.line}
		start: u64
		if resume {
			framer_restore(&framer, new_state.sample, new_state.sample_count, new_state.pending, new_state.discarding, len(s.line))
			new_state.complete = prev.complete
			start = prev.observed
			// pending bytes are retained in state; will be replaced at end.
			if e2 := bank_reserve_var(s, b, 0); e2 != .None { free_file_state(&new_state, a); return e2 }
			// Release the copied pending accounting; refill at end.
			if len(new_state.pending) > 0 { b.variable -= u64(len(new_state.pending)) }
			delete(new_state.pending, a)
			new_state.pending = ""
		}
		if se := seek_u64(fh, start); se != .None { free_file_state(&new_state, a); return se }
		end := snap.size
		pos := start
		for pos < end {
			if stop_requested(s, stop) { free_file_state(&new_state, a); return .Cancelled }
			want := int(min(u64(len(s.chunk)), end - pos))
			n, rerr := os.read(fh, s.chunk[:want])
			if rerr == .EOF { free_file_state(&new_state, a); return .UnexpectedEOF }
			if rerr != nil { free_file_state(&new_state, a); return .IO }
			if n == 0 { free_file_state(&new_state, a); return .UnexpectedEOF }
			payload_read += u64(n)
			for bi in 0..<n {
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
						free_file_state(&new_state, a); return prowe
					}
					if stop_requested(s, stop) { free_file_state(&new_state, a); return .Cancelled }
				case .Oversized:
					new_state.complete = pos
					sn := framer_sample(&framer, new_state.boundary[:])
					new_state.boundary_count = sn
					new_state.counts.oversized += 1
				}
			}
		}
		new_state.observed = end
		// Persist framing tail.
		sn2 := framer_sample(&framer, new_state.sample[:])
		new_state.sample_count = sn2
		new_state.discarding = framer.state.discarding
		if !framer.state.discarding {
			pend := framer.buffer[:int(framer.state.length)]
			if len(pend) > 0 {
				cp, ce2 := clone_str(s, b, string(pend))
				if ce2 != .None { free_file_state(&new_state, a); return ce2 }
				new_state.pending = cp
			}
		}
		// When resuming without any completion, boundary stays as copied.
		if resume && payload_read == 0 { /* complete unchanged */ }
	}

	new_state.device = snap.device
	new_state.inode = snap.inode
	new_state.mtime = snap.mtime
	new_state.ctime = snap.ctime
	new_state.reliable = snap.reliable
	if reuse {
		new_state.observed = snap.size
		if new_state.sample_count == 0 && new_state.observed > 0 {
			// sample copied from prev already ends at observed (same size)
		}
	}
	if !resume && !reuse {
		// complete already tracked; observed set above
	}

	// Recheck opened identity and path binding before acceptance: the fd
	// snapshot must still match, and a fresh by-path stat of the canonical
	// path must resolve to the same (device, inode) with unchanged
	// size/mtime/ctime. This detects unlink or atomic rename replacement
	// while the file was open, including on the reuse path.
	snap2, fe2 := fd_snapshot(s, fh)
	if fe2 != .None { free_file_state(&new_state, a); return fe2 }
	if snap2.device != snap.device || snap2.inode != snap.inode || snap2.size != snap.size ||
	   snap2.mtime != snap.mtime {
		free_file_state(&new_state, a); return .Changed
	}
	psnap, pe2 := path_snapshot(res.canonical, a)
	if pe2 == .AllocationFailure { free_file_state(&new_state, a); return .AllocationFailure }
	if pe2 != .None || psnap.device != snap.device || psnap.inode != snap.inode ||
	   psnap.size != snap.size || psnap.mtime != snap.mtime || psnap.ctime != snap.ctime {
		free_file_state(&new_state, a); return .Changed
	}
	if cerr := os.close(fh); cerr != nil { fh = nil; free_file_state(&new_state, a); return .IO }
	fh = nil

	if append(&b.files, new_state) == 0 { free_file_state(&new_state, a); return .AllocationFailure }
	staged := &b.files[len(b.files)-1]
	tail := TailState.Empty
	if staged.discarding { tail = .Discarding } else if len(staged.pending) > 0 { tail = .Pending }
	step := ScanStep.Rescan
	if reuse { step = .Reuse } else if resume { step = .Resume }
	rep := FileReport{
		path = staged.canonical, source = staged.source, step = step, tail_state = tail,
		old_complete_offset = old_complete, new_complete_offset = staged.complete,
		observed_size = staged.observed, boundary_bytes_read = boundary_read,
		payload_bytes_read = payload_read, counts = staged.counts,
		local_unique = u64(len(staged.locals)),
	}
	if append(&b.reports, rep) == 0 { return .AllocationFailure }
	return .None
}

@(private)
event_less_final :: proc(a, b: Event) -> bool {
	if a.timestamp.secs != b.timestamp.secs { return a.timestamp.secs < b.timestamp.secs }
	if a.timestamp.nanos != b.timestamp.nanos { return a.timestamp.nanos < b.timestamp.nanos }
	if a.source != b.source { return int(a.source) < int(b.source) }
	if a.session_id != b.session_id { return a.session_id < b.session_id }
	if a.request_id != b.request_id { return a.request_id < b.request_id }
	return a.message_id < b.message_id
}

@(private)
global_ref :: struct {
	file_idx, local_idx: int,
	path_order:          int,
	seq:                 u64,
	ev:                  Event,
}

@(private)
global_ref_less :: proc(a, b: global_ref) -> bool {
	if a.ev.source != b.ev.source { return int(a.ev.source) < int(b.ev.source) }
	if a.ev.session_id != b.ev.session_id { return a.ev.session_id < b.ev.session_id }
	if a.ev.request_id != b.ev.request_id { return a.ev.request_id < b.ev.request_id }
	if a.ev.message_id != b.ev.message_id { return a.ev.message_id < b.ev.message_id }
	if a.path_order != b.path_order { return a.path_order < b.path_order }
	return a.seq < b.seq
}

@(private)
clean_abs_utf8 :: proc(s: string) -> bool {
	if !utf8.valid_string(s) { return false }
	for c in transmute([]u8)s { if c == 0 { return false } }
	return true
}

@(private)
valid_location_shape :: proc(loc: Location) -> bool {
	if len(loc.path) == 0 || !os.is_absolute_path(loc.path) { return false }
	if !clean_abs_utf8(loc.path) { return false }
	switch loc.source {
	case .Claude, .Codex, .Antigravity:
	case:
		return false
	}
	// A workspace string without has_workspace is stray metadata for every
	// source and must be rejected, never cloned into retained state.
	if !loc.has_workspace && len(loc.workspace) > 0 { return false }
	if loc.source == .Antigravity {
		if len(loc.conversation) == 0 || !clean_abs_utf8(loc.conversation) { return false }
		if loc.has_workspace {
			if len(loc.workspace) == 0 || !os.is_absolute_path(loc.workspace) { return false }
			if !clean_abs_utf8(loc.workspace) { return false }
		}
	} else {
		if len(loc.conversation) > 0 || loc.has_workspace { return false }
	}
	return true
}

refresh :: proc(s: ^Scanner, files: []Location, coverage: Coverage, stop: Stop) -> Error {
	if !s.initialized { return .InvalidState }
	if u64(len(files)) > s.limits.max_files { return .LimitExceeded }
	if s.generation == max(u64) { return .Overflow }
	if len(coverage.zone_id) == 0 || !utf8.valid_string(coverage.zone_id) { return .InvalidInput }
	if coverage.has_since && coverage.since.nanos >= 1_000_000_000 { return .InvalidInput }
	for loc in files { if !valid_location_shape(loc) { return .InvalidInput } }
	if stop_requested(s, stop) { return .Cancelled }

	a := s.allocator
	// Resolve in supplied order; reject duplicate canonical paths. Each
	// file is stat-bound here once; process_file reopens the canonical
	// path and re-verifies identity against this snapshot.
	{
		live := total_live_bytes(s)
		need := u64(len(files)) * u64(size_of(resolved_file))
		if live > s.limits.max_total_bytes || need > s.limits.max_total_bytes - live {
			return .LimitExceeded
		}
	}
	resolved: [dynamic]resolved_file
	resolved.allocator = a
	defer delete(resolved)
	defer for r in resolved { if r.canonical != "" { delete(r.canonical, a) } }
	for loc in files {
		// Resolve canonical path and identity once, through the scanner
		// allocator; the opened file below is the canonical path itself,
		// never the raw caller path a second time. The by-path stat opens
		// with O_NONBLOCK internally, so a FIFO cannot stall resolution.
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
		if pe != .None {
			delete(canon_full, a)
			return .Changed
		}
		snap = snap2
		for r in resolved {
			if r.canonical == canon_full { delete(canon_full, a); return .InvalidInput }
		}
		if append(&resolved, resolved_file{loc = loc, canonical = canon_full, snap = snap}) == 0 {
			delete(canon_full, a)
			return .AllocationFailure
		}
	}
	// Canonical path byte order.
	slice.sort_by(resolved[:], proc(a, b: resolved_file) -> bool { return a.canonical < b.canonical })

	// Fresh staging bank (previous staging should be empty).
	free_bank(&s.staging, a)
	s.staging.files.allocator = a
	s.staging.reports.allocator = a
	b := &s.staging

	for r, i in resolved {
		if stop_requested(s, stop) { free_bank(b, a); return .Cancelled }
		if pe := process_file(s, b, r, coverage, stop); pe != .None {
			free_bank(b, a); return pe
		}
		// process_file indexed files in canonical order; path_order = i
		_ = i
	}

	return finalize_bank(s, b, coverage, stop)
}

// finalize_bank merges local winners across files, sorts the final
// event view and commits the staging bank (freeing the old current).
// Shared by refresh and refresh_indexed so both paths publish
// identical views for identical inputs.
@(private)
finalize_bank :: proc(s: ^Scanner, b: ^bank, coverage: Coverage, stop: Stop) -> Error {
	a := s.allocator
	// Merge local winners. Temporary merge arrays are charged against
	// max_total_bytes alongside both banks before they are allocated.
	// refs (entries), winners (<= entries) and the final events slice
	// (<= entries) are all live during the merge.
	merge_bytes := b.entries * u64(size_of(global_ref) + 2 * size_of(Event))
	{
		live := total_live_bytes(s)
		if live > s.limits.max_total_bytes || merge_bytes > s.limits.max_total_bytes - live {
			free_bank(b, a); return .LimitExceeded
		}
	}
	refs: [dynamic]global_ref
	refs.allocator = a
	for fi in 0..<len(b.files) {
		for li in 0..<len(b.files[fi].locals) {
			e := b.files[fi].locals[li]
			if append(&refs, global_ref{file_idx = fi, local_idx = li, path_order = fi, seq = e.seq, ev = e.ev}) == 0 {
				delete(refs); free_bank(b, a); return .AllocationFailure
			}
		}
	}
	slice.sort_by(refs[:], global_ref_less)
	winners: [dynamic]Event
	winners.allocator = a
	i := 0
	for i < len(refs) {
		j := i + 1
		best := refs[i]
		for j < len(refs) && same_identity(refs[j].ev, refs[i].ev) {
			if stop_requested(s, stop) { delete(winners); delete(refs); free_bank(b, a); return .Cancelled }
			if winner_replaced(refs[j].ev.source, best.ev.timestamp, refs[j].ev.timestamp) {
				best = refs[j]
			}
			j += 1
		}
		if append(&winners, best.ev) == 0 { delete(winners); delete(refs); free_bank(b, a); return .AllocationFailure }
		i = j
	}
	delete(refs)
	evs: []Event
	if len(winners) > 0 {
		evs = make([]Event, len(winners), a)
		if evs == nil { delete(winners); free_bank(b, a); return .AllocationFailure }
		copy(evs, winners[:])
	}
	delete(winners)
	slice.sort_by(evs, event_less_final)
	b.events = evs

	if stop_requested(s, stop) { free_bank(b, a); return .Cancelled }

	{
		live := total_live_bytes(s)
		need := u64(len(coverage.zone_id))
		if live > s.limits.max_total_bytes || need > s.limits.max_total_bytes - live {
			free_bank(b, a); return .LimitExceeded
		}
	}
	zc, zerr := strings.clone(coverage.zone_id, a)
	if zerr != nil { free_bank(b, a); return .AllocationFailure }

	// Commit: swap banks, free the old bank fully.
	old := s.current
	s.current = s.staging
	s.staging = {}
	s.staging.files.allocator = a
	s.staging.reports.allocator = a
	free_bank(&old, a)
	s.generation += 1
	if s.zone_id != "" { delete(s.zone_id, a) }
	s.zone_id = zc
	s.has_since = coverage.has_since
	s.since = coverage.since
	s.has_snapshot = true
	return .None
}
