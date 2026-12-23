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

// st_dev is a signed 32-bit value on Darwin/OpenBSD and core:os sign-extends
// it into u64. Every snapshot source is zero-extended at the native width so
// identical devices always compare equal and the high bit never leaks.
@(private)
normalize_device :: proc(d: u64) -> u64 {
	when ODIN_OS == .Darwin || ODIN_OS == .OpenBSD {
		return u64(u32(d))
	} else {
		return d
	}
}

@(private)
snapshot_of :: proc(info: os.File_Info) -> stat_snapshot {
	// core:os creation_time is st_birthtimespec (btime), not the status
	// change time. It is never trusted as ctime: with_path_ctime overlays
	// the real (st_mtim, st_ctim) from the by-path POSIX adapter and
	// propagates allocation failure, which forces a rescan instead of a
	// silent reuse.
	return stat_snapshot{
		device = normalize_device(info.device), size = u64(info.size), inode = info.inode,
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
	when ODIN_OS == .Darwin || ODIN_OS == .Linux || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
		return fd_snapshot_posix(fh)
	} else {
	info, ferr := os.fstat(fh, s.allocator)
	if ferr != nil {
		if ferr == .Out_Of_Memory { return {}, .AllocationFailure }
		return {}, .IO
	}
	defer if info.fullpath != "" { delete(info.fullpath, s.allocator) }
	if info.size < 0 { return {}, .InvalidInput }
	return snapshot_of(info), .None
	}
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

// Retained state for a canonical path: the attempt-private retry cache first,
// then the published bank.
@(private)
find_prev :: proc(s: ^Scanner, canonical: string) -> (prev: ^file_state, from_cache: bool, idx: int) {
	for &pf, i in s.retry.files {
		if pf.canonical != "" && pf.canonical == canonical { return &pf, true, i }
	}
	for &pf, i in s.current.files {
		if pf.canonical == canonical { return &pf, false, i }
	}
	return nil, false, -1
}

@(private)
sat_sub :: proc(a, b: u64) -> u64 { return a - b if a >= b else 0 }

// Release a retry-cache entry and its accounting (borrowed entries only drop
// their alias).
@(private)
retry_drop :: proc(s: ^Scanner, idx: int) {
	f := &s.retry.files[idx]
	s.retry.variable = sat_sub(s.retry.variable, file_var_bytes(f))
	s.retry.file_cap = sat_sub(s.retry.file_cap, file_cap_bytes(f))
	s.retry.entries = sat_sub(s.retry.entries, u64(len(f.locals)))
	free_file_state(f, s.allocator)
}

// Move a retry-cache entry into the in-progress file without cloning. The
// total live bytes are unchanged by a move, so only bookkeeping transfers.
@(private)
retry_take :: proc(s: ^Scanner, b: ^bank, idx: int, dst: ^file_state) -> Error {
	f := &s.retry.files[idx]
	vb := file_var_bytes(f)
	entries := u64(len(f.locals))
	// Fail closed before mutating either bank: a move must not push the
	// staged bank past its configured limits.
	if vb > s.limits.max_bank_variable_bytes || b.variable > s.limits.max_bank_variable_bytes - vb ||
	   entries > s.limits.max_local_entries || b.entries > s.limits.max_local_entries - entries {
		return .LimitExceeded
	}
	s.retry.variable = sat_sub(s.retry.variable, vb)
	s.retry.file_cap = sat_sub(s.retry.file_cap, file_cap_bytes(f))
	s.retry.entries = sat_sub(s.retry.entries, u64(len(f.locals)))
	dst^ = f^
	f^ = {}
	b.variable += vb
	b.entries += entries
	return .None
}

@(private)
decide_checkpoint :: proc(prev: ^file_state, snap: stat_snapshot, loc: Location, cov: Coverage) -> CheckpointDecision {
	return checkpoint_decision(CheckpointInput{
		present = true, binding_matches = binding_matches(prev, loc, cov),
		metadata_reliable = prev.reliable && snap.reliable,
		identity_matches = prev.device == snap.device && prev.inode == snap.inode,
		complete = prev.complete, observed = prev.observed, size = snap.size,
		stamps_match = prev.mtime == snap.mtime && prev.ctime == snap.ctime,
	})
}

// Post-read acceptance decision (H4), pure so the model and its replay can
// exercise it directly. Equal size requires matching stamps; replacement or
// shrink is always .Changed; strict growth is .Changed unless the host opted
// the file in as append-only, in which case the retained tail must still be
// verified against the disk (.Verify_Tail).
RecheckDecision :: enum { Accept, Changed, Verify_Tail }
RecheckInput :: struct {
	same_file:    bool,
	old_size:     u64,
	new_size:     u64,
	stamps_match: bool,
	eligible:     bool,
}

recheck_decision :: proc(x: RecheckInput) -> RecheckDecision {
	if !x.same_file || x.new_size < x.old_size { return .Changed }
	if x.new_size == x.old_size {
		if x.stamps_match { return .Accept }
		return .Changed
	}
	if x.eligible { return .Verify_Tail }
	return .Changed
}

@(private)
path_stamp_equal :: proc(p, snap: stat_snapshot) -> bool {
	return p.device == snap.device && p.inode == snap.inode && p.size == snap.size &&
		p.mtime == snap.mtime && p.ctime == snap.ctime
}

// Post-read acceptance (H4). Equal size keeps the full fd + path stamp check.
// Replacement or shrink is always .Changed. Strict growth is accepted ONLY for
// a file the host declared append-only, with the same (device, inode) at fd
// and path, and the retained boundary and pending/discard-sample bytes still
// matching on disk. Unqualified growth is rejected even when tail bytes match,
// because a matching tail cannot certify an unchanged interior. The recorded
// observed size stays the scanned size; the grown suffix is read next refresh.
@(private)
recheck_after_read :: proc(s: ^Scanner, fh: ^os.File, res: resolved_file, snap: stat_snapshot,
                           st: ^file_state, boundary_read: ^u64) -> Error {
	a := s.allocator
	psnap, pe := path_snapshot(res.canonical, a)
	if pe == .AllocationFailure { return .AllocationFailure }
	if pe != .None { return .Changed }
	if fh == nil {
		// Stat-first reuse never opened the file; the path must be unchanged.
		if !path_stamp_equal(psnap, snap) { return .Changed }
		return .None
	}
	snap2, fe := fd_snapshot(s, fh)
	if fe != .None { return fe }
	switch recheck_decision(RecheckInput{
		same_file = snap2.device == snap.device && snap2.inode == snap.inode,
		old_size = snap.size, new_size = snap2.size,
		stamps_match = snap2.mtime == snap.mtime && path_stamp_equal(psnap, snap),
		eligible = res.loc.append_only_eligible,
	}) {
	case .Accept: return .None
	case .Changed: return .Changed
	case .Verify_Tail:
	}
	if psnap.device != snap.device || psnap.inode != snap.inode || psnap.size <= snap.size { return .Changed }
	bn := st.boundary_count
	if bn > 0 {
		tmp: [256]u8
		ok, n, re := verify_region(fh, tmp[:], st.complete - u64(bn), st.boundary[:bn])
		boundary_read^ += u64(n)
		if re != .None { return re }
		if !ok { return .Changed }
	}
	if st.discarding {
		sn := st.sample_count
		if sn > 0 {
			tmp: [256]u8
			ok, n, re := verify_region(fh, tmp[:], st.observed - u64(sn), st.sample[:sn])
			boundary_read^ += u64(n)
			if re != .None { return re }
			if !ok { return .Changed }
		}
	} else if len(st.pending) > 0 {
		ok, n, re := verify_region(fh, s.line, st.complete, transmute([]u8)st.pending)
		boundary_read^ += u64(n)
		if re != .None { return re }
		if !ok { return .Changed }
	}
	return .None
}

// Process one already-resolved file into staging. stop checks happen here.
// Decisions are stat-first: an unchanged file (.Reuse) is never opened, and
// its retained state is borrowed (shallow alias of s.current, or moved out of
// the private retry cache) instead of cloned. A borrowed file keeps
// borrowed_from set until commit, so a failure anywhere leaves s.current
// untouched.
@(private)
process_file :: proc(s: ^Scanner, b: ^bank, res: resolved_file, cov: Coverage, stop: Stop) -> Error {
	a := s.allocator
	prev, from_cache, prev_idx := find_prev(s, res.canonical)
	decision := CheckpointDecision.Rescan
	if prev != nil { decision = decide_checkpoint(prev, res.snap, res.loc, cov) }

	new_state: file_state
	s.active = &new_state
	defer s.active = nil
	fh: ^os.File
	defer if fh != nil { os.close(fh) }

	// A deferred row became eligible, or the stored one no longer is: only
	// reading the file again gives the same winner as a cold scan. Decided
	// before the open below, because an unchanged file is otherwise never opened.
	requote := prev != nil && s.quota_bounded &&
		(prev.quota_deferred && quota_admissible(prev.quota_deferred_at, s.quota_now) ||
		 quota_present(prev.quota) && !quota_admissible(prev.quota.at.secs, s.quota_now))
	if requote { decision = .Rescan }

	snap := res.snap
	if decision != .Reuse {
		// Open the resolved canonical path once (never the raw caller path a
		// second time). Non-blocking so a FIFO cannot stall the scan; the
		// regular-file check rejects non-regular inputs as InvalidInput.
		oerr: os.Error
		fh, oerr = os.open(res.canonical, {.Read, .Non_Blocking})
		if oerr != nil || fh == nil { fh = nil; return .IO }
		snap0, fe := fd_snapshot(s, fh)
		if fe != .None { return fe }
		if !snap0.is_regular { return .InvalidInput }
		pe: Error
		snap, pe = with_path_ctime(s, snap0, res.canonical)
		if pe == .AllocationFailure { return .AllocationFailure }
		if pe != .None { return .Changed }
		if snap.device != res.snap.device || snap.inode != res.snap.inode { return .Changed }
		if prev != nil && !requote { decision = decide_checkpoint(prev, snap, res.loc, cov) }
	}

	old_complete: u64
	boundary_read: u64
	payload_read: u64
	prev_complete, prev_observed: u64
	if prev != nil {
		old_complete = prev.complete
		prev_complete, prev_observed = prev.complete, prev.observed
	}
	e: Error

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

	if reuse {
		if from_cache {
			if te := retry_take(s, b, prev_idx, &new_state); te != .None { return te }
		} else {
			// Zero-clone: alias the published heap. Ownership transfers only
			// at the commit swap, so any later failure leaves s.current whole.
			entries := u64(len(prev.locals))
			if entries > s.limits.max_local_entries || b.entries > s.limits.max_local_entries - entries { return .LimitExceeded }
			vb := file_var_bytes(prev)
			if re := bank_reserve_var(s, b, vb); re != .None { return re }
			new_state = prev^
			new_state.borrowed_from = prev_idx + 1
			b.entries += u64(len(prev.locals))
		}
	} else if resume {
		if ce := copy_file_state(s, b, prev, &new_state); ce != .None { return ce }
		if from_cache { retry_drop(s, prev_idx) }
	} else {
		if from_cache { retry_drop(s, prev_idx) }
		new_state.locals.allocator = a
		new_state.index.allocator = a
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
			new_state.complete = prev_complete
			start = prev_observed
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
			bi := 0
			for bi < n {
				if k := framer_span(&framer, s.chunk[bi:n]); k > 0 {
					bi += k
					pos += u64(k)
					continue
				}
				action, row := framer_byte(&framer, s.chunk[bi])
				bi += 1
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
	}

	new_state.device = snap.device
	new_state.inode = snap.inode
	new_state.mtime = snap.mtime
	new_state.ctime = snap.ctime
	new_state.reliable = snap.reliable
	if reuse { new_state.observed = snap.size }

	// Recheck opened identity and path binding before acceptance (see
	// recheck_after_read): detects unlink, atomic rename replacement and
	// interior rewrites while the file was open, including on the reuse path.
	if re := recheck_after_read(s, fh, res, snap, &new_state, &boundary_read); re != .None {
		free_file_state(&new_state, a); return re
	}
	if fh != nil {
		cerr := os.close(fh)
		fh = nil
		if cerr != nil { free_file_state(&new_state, a); return .IO }
	}

	s.active = nil
	if append(&b.files, new_state) == 0 { free_file_state(&new_state, a); return .AllocationFailure }
	staged := &b.files[len(b.files)-1]
	b.file_cap += file_cap_bytes(staged)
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

// Compact merge record: sorting moves 8 bytes instead of a 224-byte
// global_ref or an Event by value. Fields are looked up through the bank.
@(private)
ref_rec :: struct { fi, li: u32 }

@(private)
ref_event :: proc(b: ^bank, r: ref_rec) -> ^Event { return &b.files[r.fi].locals[r.li].ev }

@(private)
ref_less :: proc(x, y: ref_rec, data: rawptr) -> bool {
	b := (^bank)(data)
	a, c := ref_event(b, x), ref_event(b, y)
	if a.source != c.source { return int(a.source) < int(c.source) }
	if a.session_id != c.session_id { return a.session_id < c.session_id }
	if a.request_id != c.request_id { return a.request_id < c.request_id }
	if a.message_id != c.message_id { return a.message_id < c.message_id }
	if x.fi != y.fi { return x.fi < y.fi }
	return b.files[x.fi].locals[x.li].seq < b.files[y.fi].locals[y.li].seq
}

@(private)
ref_final_less :: proc(x, y: ref_rec, data: rawptr) -> bool {
	b := (^bank)(data)
	return event_less_final(ref_event(b, x)^, ref_event(b, y)^)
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

// Move completed staged files into the attempt-private retry cache after a
// .Changed failure. Bookkeeping is recomputed from the files themselves (the
// failed file's partial reservation is not part of any file). Nothing is
// published; the cache is freed on every exit of refresh.
@(private)
retry_absorb :: proc(s: ^Scanner) -> Error {
	a := s.allocator
	st := &s.staging
	for i in 0..<len(st.files) {
		f := &st.files[i]
		s.retry.variable += file_var_bytes(f)
		s.retry.file_cap += file_cap_bytes(f)
		s.retry.entries += u64(len(f.locals))
		if append(&s.retry.files, f^) == 0 {
			// Remaining staged files are still owned by staging.
			s.retry.variable = sat_sub(s.retry.variable, file_var_bytes(f))
			s.retry.file_cap = sat_sub(s.retry.file_cap, file_cap_bytes(f))
			s.retry.entries = sat_sub(s.retry.entries, u64(len(f.locals)))
			free_bank(st, a)
			return .AllocationFailure
		}
		f^ = {}
	}
	if st.files != nil { delete(st.files) }
	if st.reports != nil { delete(st.reports) }
	st^ = {}
	st.files.allocator = a
	st.reports.allocator = a
	return .None
}

// Resolve every location to its canonical path and stat identity. Each file is
// stat-bound here once (no open/close: the path stat supplies the real ctime);
// process_file opens only files that actually need reading.
@(private)
resolve_locations :: proc(s: ^Scanner, files: []Location, resolved: ^[dynamic]resolved_file) -> Error {
	a := s.allocator
	for loc in files {
		info, serr := os.stat(loc.path, a)
		if serr == .Out_Of_Memory { return .AllocationFailure }
		if serr != nil { return .IO }
		canon_full := info.fullpath
		info.fullpath = ""
		if info.type != .Regular { delete(canon_full, a); return .InvalidInput }
		ps, pe := path_snapshot(canon_full, a)
		if pe == .AllocationFailure { delete(canon_full, a); return .AllocationFailure }
		if pe != .None { delete(canon_full, a); return .Changed }
		if !ps.is_regular { delete(canon_full, a); return .InvalidInput }
		if ps.device != normalize_device(info.device) || ps.inode != info.inode || ps.size != u64(info.size) {
			delete(canon_full, a)
			return .Changed
		}
		// Duplicate canonical paths and symlink/hard-link aliases (same
		// device and inode) would count one file twice.
		for r in resolved {
			if r.canonical == canon_full ||
			   (ps.reliable && r.snap.reliable && r.snap.device == ps.device && r.snap.inode == ps.inode) {
				delete(canon_full, a); return .InvalidInput
			}
		}
		if append(resolved, resolved_file{loc = loc, canonical = canon_full, snap = ps}) == 0 {
			delete(canon_full, a)
			return .AllocationFailure
		}
	}
	slice.sort_by(resolved[:], proc(a, b: resolved_file) -> bool { return a.canonical < b.canonical })
	return .None
}

// One complete refresh attempt. Every failure frees staging EXCEPT .Changed
// from process_file, which is left for the caller to absorb into the retry
// cache. The commit swap is the only place s.current changes.
@(private)
refresh_attempt :: proc(s: ^Scanner, files: []Location, coverage: Coverage, stop: Stop) -> Error {
	a := s.allocator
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
	if re := resolve_locations(s, files, &resolved); re != .None { return re }

	// Fresh staging bank (previous staging should be empty).
	free_bank(&s.staging, a)
	s.staging.files.allocator = a
	s.staging.reports.allocator = a
	b := &s.staging

	for r in resolved {
		if stop_requested(s, stop) { free_bank(b, a); return .Cancelled }
		if pe := process_file(s, b, r, coverage, stop); pe != .None {
			if pe != .Changed { free_bank(b, a) }
			return pe
		}
	}

	// Fast path: when every resolved file reused s.current in identical order,
	// the merged & sorted events slice is mathematically unchanged. Skip
	// ref/winner sorting and allocation; move s.current.events at commit.
	all_reused := s.has_snapshot && len(b.files) == len(s.current.files)
	if all_reused {
		for &f, fi in b.files {
			if f.borrowed_from != fi + 1 {
				all_reused = false
				break
			}
		}
	}

	if !all_reused {
		// Merge local winners. Temporary merge arrays are charged against
		// max_total_bytes alongside every bank before they are allocated: compact
		// refs (<= entries), compact winners (<= entries) and the events slice.
		total_entries: u64
		for &f in b.files { total_entries += u64(len(f.locals)) }
		merge_bytes := total_entries * u64(2 * size_of(ref_rec) + size_of(Event))
		{
			live := total_live_bytes(s)
			if live > s.limits.max_total_bytes || merge_bytes > s.limits.max_total_bytes - live {
				free_bank(b, a); return .LimitExceeded
			}
		}
		refs: [dynamic]ref_rec
		refs.allocator = a
		if reserve(&refs, int(total_entries)) != nil { free_bank(b, a); return .AllocationFailure }
		for fi in 0..<len(b.files) {
			for li in 0..<len(b.files[fi].locals) {
				append(&refs, ref_rec{fi = u32(fi), li = u32(li)})
			}
		}
		slice.sort_by_with_data(refs[:], ref_less, b)
		winners: [dynamic]ref_rec
		winners.allocator = a
		if reserve(&winners, len(refs)) != nil { delete(refs); free_bank(b, a); return .AllocationFailure }
		i := 0
		for i < len(refs) {
			j := i + 1
			best := refs[i]
			for j < len(refs) && same_identity(ref_event(b, refs[j])^, ref_event(b, refs[i])^) {
				if stop_requested(s, stop) { delete(winners); delete(refs); free_bank(b, a); return .Cancelled }
				if winner_replaced(ref_event(b, refs[j]).source, ref_event(b, best).timestamp, ref_event(b, refs[j]).timestamp) {
					best = refs[j]
				}
				j += 1
			}
			append(&winners, best)
			i = j
		}
		delete(refs)
		slice.sort_by_with_data(winners[:], ref_final_less, b)
		evs: []Event
		if len(winners) > 0 {
			err: mem.Allocator_Error
			evs, err = make([]Event, len(winners), a)
			if err != nil { delete(winners); free_bank(b, a); return .AllocationFailure }
			for w, k in winners { evs[k] = ref_event(b, w)^ }
		}
		delete(winners)
		b.events = evs
	}

	if stop_requested(s, stop) { free_bank(b, a); return .Cancelled }

	zc := s.zone_id
	zone_cloned := false
	if !all_reused || s.zone_id != coverage.zone_id {
		live := total_live_bytes(s)
		need := u64(len(coverage.zone_id))
		if live > s.limits.max_total_bytes || need > s.limits.max_total_bytes - live {
			free_bank(b, a); return .LimitExceeded
		}
		zerr: mem.Allocator_Error
		zc, zerr = strings.clone(coverage.zone_id, a)
		if zerr != nil { free_bank(b, a); return .AllocationFailure }
		zone_cloned = true
	}

	// Commit: no failure is possible past this point. Borrowed (.Reuse) files
	// move their heap from the old bank to the new one; the old bank then
	// frees only what was not moved.
	for &f in b.files {
		if f.borrowed_from > 0 {
			s.current.files[f.borrowed_from-1].moved = true
			f.borrowed_from = 0
		}
	}
	if all_reused {
		b.events = s.current.events
		s.current.events = nil
	}
	old := s.current
	s.current = s.staging
	s.staging = {}
	s.staging.files.allocator = a
	s.staging.reports.allocator = a
	free_bank(&old, a)
	s.generation += 1
	if !all_reused { s.content_generation += 1 }
	if zone_cloned {
		if s.zone_id != "" { delete(s.zone_id, a) }
		s.zone_id = zc
	}
	s.has_since = coverage.has_since
	s.since = coverage.since
	s.has_snapshot = true
	return .None
}

// Refresh the published snapshot. A .Changed observation (a file moved under
// the scan) is retried up to max_changed_retries times; completed files are
// kept in an attempt-private cache, revalidated before reuse, and never
// published. The published snapshot changes only by the final atomic commit.
refresh :: proc(s: ^Scanner, files: []Location, coverage: Coverage, stop: Stop = {}, max_changed_retries: u32 = 0) -> Error {
	if !s.initialized { return .InvalidState }
	if u64(len(files)) > s.limits.max_files { return .LimitExceeded }
	if s.generation == max(u64) { return .Overflow }
	if len(coverage.zone_id) == 0 || !utf8.valid_string(coverage.zone_id) { return .InvalidInput }
	if coverage.has_since && coverage.since.nanos >= 1_000_000_000 { return .InvalidInput }
	for loc in files { if !valid_location_shape(loc) { return .InvalidInput } }
	if stop_requested(s, stop) { return .Cancelled }

	a := s.allocator
	defer { free_bank(&s.retry, a); s.active = nil }
	for attempt: u32 = 0;; attempt += 1 {
		err := refresh_attempt(s, files, coverage, stop)
		if err != .Changed || attempt >= max_changed_retries {
			if err == .Changed { free_bank(&s.staging, a) }
			return err
		}
		if stop_requested(s, stop) { free_bank(&s.staging, a); return .Cancelled }
		if ae := retry_absorb(s); ae != .None { return ae }
	}
}
