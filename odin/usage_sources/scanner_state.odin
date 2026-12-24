package usage_sources

import "core:mem"
import "core:strings"
import "core:time"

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
	// Opt-in promise by the host that this file is only ever appended to.
	// Default false: matching tail bytes cannot certify an unchanged interior,
	// so unqualified growth during a scan is always rejected as .Changed.
	append_only_eligible: bool,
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
	ctx:           owned_codex_context,
	quota:         Codex_Quota,
	// Earliest quota row passed over as too far ahead of the refresh clock.
	quota_deferred:    bool,
	quota_deferred_at: i64,
	counts:        Counts,
	locals:        [dynamic]local_entry,
	index:         [dynamic]index_slot,
	candidate_seq: u64,
	// borrowed_from is 1 + the index in s.current.files whose heap this staged
	// file aliases (a zero-clone .Reuse); ownership moves only at commit.
	// moved marks a current-bank file whose heap now belongs to the new bank.
	borrowed_from: int,
	moved:         bool,
}

@(private)
bank :: struct {
	files:    [dynamic]file_state,
	events:   []Event, // structs copy string headers owned by file locals
	reports:  [dynamic]FileReport,
	variable: u64,
	entries:  u64,
	// Running sum of file_cap_bytes over files in this bank, so the live-bytes
	// check is O(1) instead of a walk over every file per cloned string.
	file_cap: u64,
}

Scanner :: struct {
	allocator:    mem.Allocator,
	limits:       Limits,
	initialized:  bool,
	has_snapshot:       bool,
	generation:         u64,
	content_generation: u64,
	chunk:              []u8,
	line:         []u8,
	scratch:      []u8,
	scratch_bytes: u64,
	current:      bank,
	staging:      bank,
	// Attempt-private cache of files completed by a refresh attempt that later
	// failed with .Changed. Never published; counted against max_total_bytes.
	retry:        bank,
	active:       ^file_state, // file under construction (counted while live)
	zone_id:      string,
	has_since:    bool,
	since:        Instant,
	// Refresh clock bounding quota rows; unbounded until set_quota_now.
	quota_bounded: bool,
	quota_now:     i64,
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
	s.retry.files.allocator = a
	s.retry.reports.allocator = a
	return .None
}

destroy :: proc(s: ^Scanner) {
	if !s.initialized { s^ = {}; return }
	a := s.allocator
	free_bank(&s.current, a)
	free_bank(&s.staging, a)
	free_bank(&s.retry, a)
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

// Monotonic counter that advances only when a committed refresh changed the
// published events or file reports (stays unchanged across all-.Reuse refreshes).
content_generation :: proc(s: ^Scanner) -> u64 {
	if s == nil || !s.initialized || !s.has_snapshot { return 0 }
	return s.content_generation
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
	// A borrowed file aliases heap owned by s.current; a moved one has had its
	// heap handed to the committed bank. Neither may free it.
	if f.borrowed_from > 0 || f.moved { f^ = {}; return }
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

// Dynamic capacity owned by one file: its locals and identity index.
@(private)
file_cap_bytes :: proc(f: ^file_state) -> u64 {
	return u64(cap(f.locals)) * u64(size_of(local_entry)) + u64(cap(f.index)) * u64(size_of(index_slot))
}

// Variable string bytes (and entry count) owned by one file.
@(private)
file_var_bytes :: proc(f: ^file_state) -> u64 {
	n := u64(len(f.canonical) + len(f.conversation) + len(f.workspace) + len(f.zone_id) +
		len(f.pending) + len(f.ctx.session) + len(f.ctx.model) + len(f.ctx.directory) + len(f.ctx.effort))
	for &e in f.locals { n += event_var_len(e.ev) }
	return n
}

// Requested live bytes of one bank's dynamic capacities (files, reports,
// events, per-file locals and identity indexes), O(1) via the running
// file_cap counter. Counted against max_total_bytes alongside variable
// string bytes and every bank.
@(private)
bank_capacity_bytes :: proc(b: ^bank) -> u64 {
	return u64(cap(b.files)) * u64(size_of(file_state)) +
		u64(cap(b.reports)) * u64(size_of(FileReport)) +
		u64(len(b.events)) * u64(size_of(Event)) + b.file_cap
}

@(private)
total_live_bytes :: proc(s: ^Scanner) -> u64 {
	total := s.scratch_bytes + u64(len(s.zone_id)) +
		s.current.variable + s.staging.variable + s.retry.variable +
		bank_capacity_bytes(&s.current) + bank_capacity_bytes(&s.staging) + bank_capacity_bytes(&s.retry)
	// The in-progress file is not in any bank yet; its growth still counts.
	if s.active != nil { total += file_cap_bytes(s.active) }
	return total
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
copy_file_state :: proc(s: ^Scanner, b: ^bank, src: ^file_state, dst: ^file_state) -> Error {
	dst^ = {}
	dst.source = src.source
	dst.quota = src.quota
	dst.quota_deferred = src.quota_deferred
	dst.quota_deferred_at = src.quota_deferred_at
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
	e: Error
	// Keep dst partially built in locals-free form; caller frees via
	// free_file_state on error after we attach cloned strings.
	if dst.canonical, e = clone_str(s, b, src.canonical); e != .None { return e }
	if dst.conversation, e = clone_str(s, b, src.conversation); e != .None { free_file_state(dst, s.allocator); return e }
	if dst.workspace, e = clone_str(s, b, src.workspace); e != .None { free_file_state(dst, s.allocator); return e }
	if dst.zone_id, e = clone_str(s, b, src.zone_id); e != .None { free_file_state(dst, s.allocator); return e }
	if dst.pending, e = clone_str(s, b, src.pending); e != .None { free_file_state(dst, s.allocator); return e }
	if dst.ctx.session, e = clone_str(s, b, src.ctx.session); e != .None { free_file_state(dst, s.allocator); return e }
	if dst.ctx.model, e = clone_str(s, b, src.ctx.model); e != .None { free_file_state(dst, s.allocator); return e }
	if dst.ctx.directory, e = clone_str(s, b, src.ctx.directory); e != .None { free_file_state(dst, s.allocator); return e }
	if dst.ctx.effort, e = clone_str(s, b, src.ctx.effort); e != .None { free_file_state(dst, s.allocator); return e }
	dst.ctx.has_directory = src.ctx.has_directory
	dst.ctx.has_effort = src.ctx.has_effort
	if n := u64(len(src.locals)); n > s.limits.max_local_entries || b.entries > s.limits.max_local_entries - n {
		free_file_state(dst, s.allocator)
		return .LimitExceeded
	}
	// Reserve the whole locals array once, charged against max_total_bytes
	// (the in-progress file is counted through s.active) before cloning.
	if len(src.locals) > 0 {
		if re := reserve_locals(s, dst, len(src.locals)); re != .None { free_file_state(dst, s.allocator); return re }
	}
	for src_e in src.locals {
		cv, ce := clone_event(s, b, src_e.ev)
		if ce != .None { free_file_state(dst, s.allocator); return ce }
		if append(&dst.locals, local_entry{ev = cv, seq = src_e.seq}) == 0 {
			free_event_strings(&cv, s.allocator)
			free_file_state(dst, s.allocator)
			return .AllocationFailure
		}
		b.entries += 1
	}
	if ie := index_rebuild(s, dst); ie != .None { free_file_state(dst, s.allocator); return ie }
	return .None
}

// Grow f.locals to hold at least `want` entries, charging the new array (the
// old one is still live while reserve reallocates) against max_total_bytes
// BEFORE allocating. f is the in-progress file, so its current capacity is
// already part of total_live_bytes through s.active.
@(private)
reserve_locals :: proc(s: ^Scanner, f: ^file_state, want: int) -> Error {
	if want <= cap(f.locals) { return .None }
	new_cap := max(want, 8)
	if want == cap(f.locals) + 1 { new_cap = max(cap(f.locals) * 2, 8) }
	if new_cap < want { new_cap = want }
	need := u64(new_cap) * u64(size_of(local_entry))
	live := total_live_bytes(s)
	if live > s.limits.max_total_bytes || need > s.limits.max_total_bytes - live { return .LimitExceeded }
	if reserve(&f.locals, new_cap) != nil { return .AllocationFailure }
	return .None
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
	if len(f.locals) == cap(f.locals) {
		if re := reserve_locals(s, f, len(f.locals) + 1); re != .None { return re }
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

@(private)
process_row :: proc(s: ^Scanner, b: ^bank, f: ^file_state, line: string, cov: Coverage) -> Error {
	scratch := s.scratch
	depth := s.limits.max_depth
	if f.source == .Claude {
		row, disp := decode_claude(line, scratch, depth)
		switch disp {
		case .Unrelated: f.counts.unrelated += 1
		case .Malformed: f.counts.malformed += 1
		case .Candidate:
			if before_since_cov(cov, row.timestamp) { f.counts.before_since += 1; return .None }
			f.counts.candidate += 1
			ev := Event{
				source = .Claude, timestamp = row.timestamp,
				session_id = row.session, request_id = row.request, message_id = row.message,
				model = row.model, directory = row.directory if row.has_directory else "", has_directory = row.has_directory,
				effort = row.effort, has_effort = row.has_effort,
				input_tokens = row.input, output_tokens = row.output,
				cache_creation_tokens = row.cache_creation, cache_read_tokens = row.cache_read,
				cache_creation_5m_tokens = row.cache_5m, cache_creation_1h_tokens = row.cache_1h,
			}
			e := admit_local(s, b, f, ev)
			f.candidate_seq += 1
			return e
		}
		return .None
	}
	if f.source == .Antigravity {
		row, disp := decode_antigravity(line, scratch, depth)
		switch disp {
		case .Unrelated: f.counts.unrelated += 1
		case .Malformed: f.counts.malformed += 1
		case .Candidate:
			if before_since_cov(cov, row.timestamp) { f.counts.before_since += 1; return .None }
			f.counts.candidate += 1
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
			e := admit_local(s, b, f, ev)
			f.candidate_seq += 1
			return e
		}
		return .None
	}
	// Codex
	row := decode_codex(line, scratch, depth)
	admit_quota(s,f,row.quota)
	switch row.kind {
	case .Unrelated:
		f.counts.unrelated += 1
	case .Malformed:
		f.counts.malformed += 1
	case .Session:
		f.counts.context_rows += 1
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
		if before_since_cov(cov, row.timestamp) { f.counts.before_since += 1; return .None }
		f.counts.candidate += 1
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

