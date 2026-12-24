package gauge_app

import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import snap "../usage_snapshot"
import SW "../usage_snapshot/windows"
import S "../usage_sources"

// One worker thread, one request slot, one completion slot. The main thread
// never waits for disk: it polls the atomic completion flag on ordinary
// turns. Slot handshakes use a mutex+condvar (release/acquire equivalent);
// the stop and completion-ready flags are atomics for polling and scan stops.

// Reuse_Key identifies every non-scan input the cached projection depends
// on. The cached projection is reusable only when this key is unchanged.
Reuse_Key :: struct {
	binding_epoch: u64,
	binding_key:   u64,
	enabled_mask:  u32,
	cycle:         Cycle_Kind,
	has_budget:    bool,
	budget_cents:  u64,
	history_days:  i64,
	today_ord:     i64,
	since_secs:    i64,
}

Worker :: struct {
	cfg:            ^Config,
	allocator:      mem.Allocator,
	thread:         ^thread.Thread,
	mutex:          sync.Mutex,
	cond:           sync.Cond,
	req_job:        Job,
	req_slot:       i8,
	has_req:        bool,
	comp:           Result,
	has_comp:       bool,
	comp_ready:     u32, // atomic: 1 while a completion awaits pickup
	cancel_flag:    u32, // atomic: per-job cooperative cancellation
	shutdown_flag:  u32, // atomic: permanent thread shutdown (stop_worker only)
	started:        bool,
	joined:         bool,
	// Two heap Projection slots with four owners (Free, Worker_Writing,
	// Pending_Completion, Retained); owner states are guarded by mutex.
	slots:          ^[SLOT_COUNT]Projection,
	slot_owner:     [SLOT_COUNT]Slot_Owner,
	sync_next:      int, // synchronous refresh(): round-robin slot for tests
	// Worker-owned scan/snapshot state (worker thread only, except tests
	// calling refresh synchronously before start).
	scanner:        S.Scanner,
	scanner_ready:  bool,
	owner:          snap.Owner,
	owner_ready:    bool,
	binding_epoch:  u64,
	has_binding:    bool,
	binding_key:    u64,
	// Pre-scan rollback cutoff: advanced right after snap.finish succeeds
	// (before quality checks) and on fast-path reuse.
	last_cutoff_secs: i64,
	last_cutoff_nanos: u32,
	has_cutoff:     bool,
	// Cached projection reuse state: advanced only after quality and
	// projection success, or fast-path reuse.
	has_last_ok:        bool,
	last_ok_scan_gen:   u64,
	last_ok_cutoff_secs: i64,
	last_ok_cutoff_nanos: u32,
	last_ok_key:        Reuse_Key,
	cache:              ^Projection, // last successful projection (heap)
	// Growing per-job scratch (H1). Reset after every job.
	scratch_arena:  mem.Dynamic_Arena,
	scratch_ready:  bool,
	// Optional worker-side pre-scan recheck hook (injected by the host so
	// this package never imports onboarding).
	recheck:        proc(ctx: rawptr, enabled_mask: u32, scratch: mem.Allocator) -> bool,
	recheck_ctx:    rawptr,
	// Optional full-directory streaming cache scanner (automatic production launches).
	dir_scan:       proc(ctx: rawptr, job: Job, now_secs: i64, now_nanos: u32, tz_off: i32, stop: ^u32, proj: ^Projection) -> (ok: bool, handled: bool),
	dir_scan_ctx:   rawptr,
	// Zone rules for the log quota's reset labels, set by the host before
	// start_worker.
	limits_host:    Limits_Host,
	// Test seam: fixed UTC clock (seconds/nanos) replacing time.now.
	fixed_now:      bool,
	fixed_secs:     i64,
	fixed_nanos:    u32,
	// Test barriers (B5/G4): while test_read_gate / test_deliver_gate
	// is nonzero, a pass pauses before scan / before posting its
	// completion, counting arrivals in test_read_hits /
	// test_deliver_hits. Zero in production: one atomic load per job.
	test_read_gate:    u32,
	test_deliver_gate: u32,
	test_read_hits:    u32,
	test_deliver_hits: u32,
	// Test seam: number of full snap.finish runs (fast-path skips excluded).
	finish_count:      u64,
	test_cap_override: int, // >0 replaces REUSE_COMPARE_MAX_BYTES
	// Scalar evidence of the latest pass, kept even when a quality gate
	// withholds the Result. Reset on every pass; consumed by the offline
	// queries only (query.odin). The resident Result gate is unchanged.
	evidence:          Query_Evidence,
}

@(private)
test_gate_wait :: proc(w: ^Worker, read_gate: bool) {
	gate := &w.test_read_gate if read_gate else &w.test_deliver_gate
	if sync.atomic_load(gate) == 0 { return }
	if read_gate {
		sync.atomic_add(&w.test_read_hits, 1)
	} else {
		sync.atomic_add(&w.test_deliver_hits, 1)
	}
	// Shutdown always releases a held gate: destroy_worker ->
	// stop_worker sets shutdown_flag before joining, so an early
	// test assertion failure can never deadlock cleanup (B4).
	for sync.atomic_load(gate) != 0 && sync.atomic_load(&w.shutdown_flag) == 0 {
		time.sleep(1 * time.Millisecond)
	}
}

worker_stop_cb :: proc(ctx: rawptr) -> bool {
	w := (^Worker)(ctx)
	return sync.atomic_load(&w.cancel_flag) != 0 || sync.atomic_load(&w.shutdown_flag) != 0
}

@(private)
stop_requested :: proc(stop: S.Stop) -> bool {
	return stop.should_stop != nil && stop.should_stop(stop.ctx)
}

worker_stop :: proc(w: ^Worker) -> S.Stop {
	return S.Stop{should_stop = worker_stop_cb, ctx = w}
}

init_worker :: proc(w: ^Worker, cfg: ^Config, allocator: mem.Allocator) -> bool {
	if w == nil || cfg == nil { return false }
	a := allocator
	if a.procedure == nil { a = context.allocator }
	w^ = {}
	w.cfg = cfg
	w.allocator = a
	w.req_slot = SLOT_NONE
	aerr: mem.Allocator_Error
	w.slots, aerr = new([SLOT_COUNT]Projection, a)
	if aerr != nil || w.slots == nil { w.slots = nil; return false }
	w.cache, aerr = new(Projection, a)
	if aerr != nil || w.cache == nil {
		free(w.slots, a)
		w.slots = nil; w.cache = nil
		return false
	}
	mem.dynamic_arena_init(&w.scratch_arena, a, a, 64 * 1024, 64 * 1024)
	w.scratch_ready = true
	return true
}

destroy_worker :: proc(w: ^Worker) {
	if w == nil { return }
	if w.started && !w.joined {
		stop_worker(w)
	}
	if w.thread != nil {
		thread.destroy(w.thread)
		w.thread = nil
	}
	if w.scanner_ready {
		S.destroy(&w.scanner)
		w.scanner_ready = false
	}
	if w.owner_ready {
		snap.destroy(&w.owner)
		w.owner_ready = false
	}
	// Slots are freed only after the thread joined and any pending
	// completion is dropped with the worker.
	if w.slots != nil { free(w.slots, w.allocator) }
	if w.cache != nil { free(w.cache, w.allocator) }
	if w.scratch_ready { mem.dynamic_arena_destroy(&w.scratch_arena) }
	w^ = {}
}

// lend_free_slot_locked claims a Free slot as Worker_Writing. Caller holds mutex.
// identity_duplicate: a (device, inode) pair already seen. A zero device
// means the identity is unknown and is never a duplicate.
@(private)
identity_duplicate :: proc(seen_dev, seen_ino: []u64, dev, ino: u64) -> bool {
	if dev == 0 { return false }
	for k in 0 ..< len(seen_dev) {
		if seen_dev[k] == dev && seen_ino[k] == ino { return true }
	}
	return false
}

@(private)
lend_free_slot_locked :: proc(w: ^Worker) -> i8 {
	for i in 0 ..< SLOT_COUNT {
		if w.slot_owner[i] == .Free {
			w.slot_owner[i] = .Worker_Writing
			return i8(i)
		}
	}
	return SLOT_NONE
}

// worker_release_slot returns the exact Pending_Completion/Retained slot to
// Free. SLOT_NONE, out-of-range and already-free/in-flight slots are inert.
worker_release_slot :: proc(w: ^Worker, slot: i8) {
	if w == nil || slot < 0 || int(slot) >= SLOT_COUNT { return }
	sync.lock(&w.mutex)
	defer sync.unlock(&w.mutex)
	o := w.slot_owner[slot]
	if o == .Pending_Completion || o == .Retained { w.slot_owner[slot] = .Free }
}

// worker_retain_slot promotes a consumed Pending_Completion slot to Retained.
worker_retain_slot :: proc(w: ^Worker, slot: i8) {
	if w == nil || slot < 0 || int(slot) >= SLOT_COUNT { return }
	sync.lock(&w.mutex)
	defer sync.unlock(&w.mutex)
	if w.slot_owner[slot] == .Pending_Completion { w.slot_owner[slot] = .Retained }
}

// worker_settle applies the slot effects of one coordinator step: promote
// the accepted slot first, then release the exact old/rejected slot. The
// host calls it strictly before dispatching queued work.
worker_settle :: proc(w: ^Worker, eff: Effects) {
	worker_retain_slot(w, eff.retain_slot)
	worker_release_slot(w, eff.release_slot)
}

worker_loop :: proc(data: rawptr) {
	w := (^Worker)(data)
	for {
		sync.lock(&w.mutex)
		for !w.has_req && sync.atomic_load(&w.shutdown_flag) == 0 {
			sync.cond_wait(&w.cond, &w.mutex)
		}
		// Shutdown wins over a queued job: never start work once stopping.
		if sync.atomic_load(&w.shutdown_flag) != 0 {
			if w.has_req {
				if w.req_slot >= 0 { w.slot_owner[w.req_slot] = .Free }
				w.has_req = false
				w.req_slot = SLOT_NONE
			}
			sync.unlock(&w.mutex)
			break
		}
		job := w.req_job
		slot := w.req_slot
		w.has_req = false
		sync.unlock(&w.mutex)

		scratch := mem.dynamic_arena_allocator(&w.scratch_arena)
		res: Result
		refresh_into(w, job, worker_stop(w), scratch, &res, &w.slots[slot])
		mem.dynamic_arena_free_all(&w.scratch_arena)
		res.projection_slot = slot
		if res.outcome != .Ok { res.projection = nil }
		test_gate_wait(w, false) // delivery barrier (tests only)

		sync.lock(&w.mutex)
		w.slot_owner[slot] = .Pending_Completion
		w.comp = res
		w.has_comp = true
		sync.atomic_store(&w.comp_ready, 1)
		sync.unlock(&w.mutex)
	}
}

start_worker :: proc(w: ^Worker) -> bool {
	if w == nil || w.started { return false }
	w.thread = thread.create_and_start_with_data(w, worker_loop, nil, .Normal, false, "gauge-worker")
	if w.thread == nil { return false }
	w.started = true
	return true
}

stop_worker :: proc(w: ^Worker) {
	if w == nil { return }
	sync.atomic_store(&w.cancel_flag, 1)
	sync.atomic_store(&w.shutdown_flag, 1)
	sync.lock(&w.mutex)
	sync.cond_broadcast(&w.cond)
	sync.unlock(&w.mutex)
	if w.started && !w.joined && w.thread != nil {
		thread.join(w.thread)
		w.joined = true
	}
}

// signal_stop cooperatively cancels in-flight scan/fold work without joining.
signal_stop :: proc(w: ^Worker) {
	if w == nil { return }
	// Per-job cancellation only: never misread as thread shutdown (B1).
	sync.atomic_store(&w.cancel_flag, 1)
	sync.lock(&w.mutex)
	sync.cond_broadcast(&w.cond)
	sync.unlock(&w.mutex)
}

// clear_stop rearms cancellation after a canceled job's completion is drained
// (the flag is never reused before that point, per design invariant 1).
clear_stop :: proc(w: ^Worker) {
	if w == nil { return }
	if sync.atomic_load(&w.comp_ready) == 0 && sync.atomic_load(&w.shutdown_flag) == 0 {
		sync.atomic_store(&w.cancel_flag, 0)
	}
}

// dispatch queues the single request slot and lends a Free projection slot
// as Worker_Writing (never touching Retained). The coordinator guarantees
// the request slot is free (busy fencing); a dispatch onto a full request
// slot or without a Free projection slot is refused.
dispatch :: proc(w: ^Worker, job: Job) -> bool {
	if w == nil || w.slots == nil { return false }
	sync.lock(&w.mutex)
	defer sync.unlock(&w.mutex)
	if w.has_req { return false }
	slot := lend_free_slot_locked(w)
	if slot == SLOT_NONE { return false }
	w.req_job = job
	w.req_slot = slot
	w.has_req = true
	sync.cond_broadcast(&w.cond)
	return true
}

completion_ready :: proc(w: ^Worker) -> bool {
	return w != nil && sync.atomic_load(&w.comp_ready) != 0
}

// take_completion drains the completion slot exactly once, in O(1) and
// without copying a Projection. The slot stays Pending_Completion until
// worker_settle releases or retains it.
take_completion :: proc(w: ^Worker) -> (Result, bool) {
	if w == nil || sync.atomic_load(&w.comp_ready) == 0 { return {}, false }
	sync.lock(&w.mutex)
	defer sync.unlock(&w.mutex)
	if !w.has_comp {
		sync.atomic_store(&w.comp_ready, 0)
		return {}, false
	}
	res := w.comp
	w.comp = {}
	w.has_comp = false
	sync.atomic_store(&w.comp_ready, 0)
	return res, true
}

@(private)
now_utc :: proc(w: ^Worker) -> (secs: i64, nanos: u32) {
	if w.fixed_now { return w.fixed_secs, w.fixed_nanos }
	total := time.time_to_unix_nano(time.now())
	s := SW.floor_div_i64(total, 1_000_000_000)
	n := u32(total - s * 1_000_000_000)
	return s, n
}

@(private)
fail_result :: proc(job: Job, stage: Stage, code: u32, reason: string) -> Result {
	d: Diagnostic
	d.stage = stage
	d.code = code
	set_reason(&d, reason)
	return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
}

@(private)
instant_lt_pair :: proc(a_secs: i64, a_nanos: u32, b_secs: i64, b_nanos: u32) -> bool {
	if a_secs != b_secs { return a_secs < b_secs }
	return a_nanos < b_nanos
}

// Quota_Commit records whether S.refresh committed a scan so the live
// completion can carry the committed Codex log quota even when spend later
// fails quality or projection checks.
@(private)
Quota_Commit :: struct {
	committed: bool,
	quota:     Codex_Quota,
}

// Owned, bounded copy of the pre-refresh published view's snapshot inputs.
@(private)
Pre_Report :: struct {
	path_len:   int,
	source:     S.Source,
	counts:     S.Counts,
	tail_state: S.TailState,
}

@(private)
event_bytes :: proc(ev: ^S.Event) -> int {
	return size_of(S.Event) + len(ev.session_id) + len(ev.request_id) + len(ev.message_id) +
		len(ev.model) + len(ev.directory) + len(ev.effort)
}

@(private)
view_within_cap :: proc(pv: S.View, cap_bytes: int) -> bool {
	total := size_of(Pre_Report) * len(pv.reports)
	if total > cap_bytes { return false }
	for &ev in pv.events {
		total += event_bytes(&ev)
		if total > cap_bytes { return false }
	}
	return true
}

// reset_projection zeroes only the scalar metadata of a Projection, leaving
// unused cells and identity pool bytes untouched (avoiding 640 KiB memset and
// physical page faults on sparse projections).
token_quality_acceptable :: proc(s: snap.Summary) -> bool {
	if s.token_quality == .Exact { return true }
	if s.token_quality != .Partial { return false }
	// Oversized JSONL lines (>1 MiB tool outputs, base64 images, request blobs)
	// are routine non-usage records in agent logs and never clear on retry.
	// Allow Partial when Oversized is the only token-quality defect.
	non_oversized_defects :: snap.Reason_Stale | snap.Reason_MissingInput |
		snap.Reason_NotAdmitted | snap.Reason_IncompleteCoverage |
		snap.Reason_Malformed | snap.Reason_MissingContext |
		snap.Reason_Pending
	return (s.reasons & non_oversized_defects) == 0
}

@(private)
all_before :: proc(events: []S.Event, secs: i64, nanos: u32) -> bool {
	for &ev in events {
		if !instant_lt_pair(ev.timestamp.secs, ev.timestamp.nanos, secs, nanos) { return false }
	}
	return true
}

// refresh_into runs one job on the worker thread (or synchronously in
// tests) writing the projection into the caller's heap slot, so the stack
// stays small. out.projection is set only for .Ok.
refresh_into :: proc(w: ^Worker, job: Job, stop: S.Stop, scratch: mem.Allocator, out: ^Result, proj_out: ^Projection) {
	q: Quota_Commit
	out^ = refresh_core(w, job, stop, scratch, proj_out, &q)
	if q.committed {
		out.codex_quota_committed = true
		out.codex_quota = q.quota
		out.codex_binding_key = w.binding_key
	}
	if out.outcome == .Ok { out.projection = proj_out } else { out.projection = nil }
}

// refresh_core runs the job; the Ok projection is written into proj.
@(private)
refresh_core :: proc(w: ^Worker, job: Job, stop: S.Stop, scratch: mem.Allocator, proj: ^Projection, q: ^Quota_Commit) -> Result {
	cfg := w.cfg
	w.evidence = {}
	now_secs, now_nanos := now_utc(w)

	// Stage a new binding before releasing the currently committed pair.
	key := binding_key_for(cfg, job.enabled_mask)
	if !w.has_binding || w.binding_key != key {
		next_epoch, ok := checked_succ(w.binding_epoch)
		if !ok { return fail_result(job, .Allocation, 1, "Binding epoch exhausted; restart the app") }
		scanner: S.Scanner
		if e := S.init(&scanner, S.default_limits(), w.allocator); e != .None {
			return fail_result(job, .Allocation, 2, "Scanner init failed; retry")
		}
		owner: snap.Owner
		lim := snap.default_limits()
		lim.max_machines = 1
		lim.max_reports = 128
		lim.max_days = MAX_HISTORY+37
		lim.max_offset_segments = 1
		if e := snap.init(&owner, lim, w.allocator); e != .None {
			S.destroy(&scanner)
			return fail_result(job, .Allocation, 3, "Snapshot init failed; retry")
		}
		if w.scanner_ready { S.destroy(&w.scanner) }
		if w.owner_ready { snap.destroy(&w.owner) }
		w.scanner = scanner
		w.owner = owner
		w.scanner_ready = true
		w.owner_ready = true
		w.binding_epoch = next_epoch
		w.binding_key = key
		w.has_binding = true
		w.has_cutoff = false
		w.has_last_ok = false
	}

	// Clock rollback guard (per binding_epoch): never regress the cutoff.
	if w.has_cutoff && instant_lt_pair(now_secs, now_nanos, w.last_cutoff_secs, w.last_cutoff_nanos) {
		return fail_result(job, .Clock, 1, "System clock moved backwards; retry after it passes the last reading")
	}

	if stop_requested(stop) {
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	}

	// The selected 30 days can precede the current budget cycle. Both
	// must have real UTC boundaries, without shifting the clock or tray.
	if job.history_days < 0 || job.history_days > MAX_HISTORY {
		return fail_result(job,.Clock,2,"Date out of range; retry")
	}
	tz_off: i32
	if !w.fixed_now && w.limits_host.offset != nil {
		if off, ok := w.limits_host.offset(w.limits_host.ctx, now_secs); ok { tz_off = off }
	}
	if w.dir_scan != nil {
		ok, handled := w.dir_scan(w.dir_scan_ctx, job, now_secs, now_nanos, tz_off, &w.cancel_flag, proj)
		if handled {
			if stop_requested(stop) {
				return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
			}
			if !ok { return fail_result(job, .Projection, 14, "Usage too large to display; retry") }
			proj.limits = log_limits(w.limits_host, S.Instant{secs = now_secs, nanos = now_nanos}, proj.codex_quota)
			return Result{id = job.id, epoch = job.epoch, outcome = .Ok}
		}
	}
	tz_secs := i64(tz_off)
	today_ord := SW.floor_div_i64(now_secs + tz_secs, SW.SECONDS_PER_DAY)
	// Checked ordinal*SECONDS_PER_DAY (N4): reject dates whose day-start
	// seconds would overflow i64 before any multiplication.
	if today_ord > max(i64) / SW.SECONDS_PER_DAY - 400 || today_ord < min(i64) / SW.SECONDS_PER_DAY + 400 + job.history_days {
		return fail_result(job, .Clock, 2, "Date out of range; retry")
	}
	last_ord := today_ord-job.history_days
	first_ord := last_ord - 29
	if first_ord < i64(min(i32)) * 366 - 100000 { return fail_result(job, .Clock, 2, "Date out of range; retry") }
	calendar, calendar_err := make([]SW.DayBoundary, 37+int(job.history_days), scratch)
	if calendar_err != nil || calendar == nil {
		return fail_result(job, .Allocation, 5, "Out of memory; retry")
	}
	for i in 0 ..< len(calendar) {
		ord := first_ord + i64(i)
		calendar[i] = SW.DayBoundary{
			date = SW.date_from_ordinal(ord),
			start = SW.Instant{secs = ord * SW.SECONDS_PER_DAY - tz_secs},
			end = SW.Instant{secs = (ord + 1) * SW.SECONDS_PER_DAY - tz_secs},
		}
		if !SW.date_valid(calendar[i].date) {
			return fail_result(job, .Clock, 3, "Date out of range; retry")
		}
	}
	cal_start := calendar[0].start
	cal_end := calendar[len(calendar)-1].end
	offs := []SW.OffsetSegment{{start = cal_start, end = cal_end, offset_seconds = tz_off}}
	sel_start := SW.Instant{secs = first_ord * SW.SECONDS_PER_DAY - tz_secs}
	sel_end := SW.Instant{secs = (last_ord + 1) * SW.SECONDS_PER_DAY - tz_secs}

	// Per-pass file identity (B6): the scanner follows symlinks
	// (posix.stat), so re-validate every enabled input each pass:
	// existing inputs must be regular files; duplicates and lock
	// aliases reject. Parse-time inode pinning is deliberately NOT
	// kept (B1): standard Unix log rotation (rename the file aside,
	// recreate a fresh regular file at the same path) replaces the
	// inode and must read the new file's contributions, matching
	// usage_sources scanner rotation support.
	{
		seen_dev: [MAX_FILES]u64
		seen_ino: [MAX_FILES]u64
		seen_n := 0
		for fi in 0 ..< len(cfg.files) {
			f := cfg.files[fi]
			if !source_enabled(job.enabled_mask, f.source) { continue }
			if lock_alias_matches(f.path, cfg.state_dir) {
				return fail_result(job, .Scan, 7, "A selected file is the state lock; remove it and retry")
			}
			dev, ino, typ, exists, alloc_failed := path_identity(f.path, scratch)
			if alloc_failed { return fail_result(job, .Allocation, 8, "Out of memory checking sources; retry") }
			if !exists {
				// Missing at parse time or deleted since: the scan
				// reports it recoverably below.
				continue
			}
			if typ != .Regular {
				return fail_result(job, .Scan, 10, "A selected source is not a regular file; repair it and retry")
			}
			if identity_duplicate(seen_dev[:seen_n], seen_ino[:seen_n], dev, ino) {
				return fail_result(job, .Scan, 12, "Duplicate source file identity; remove the duplicate and retry")
			}
			seen_dev[seen_n] = dev; seen_ino[seen_n] = ino; seen_n += 1
		}
	}

	// Locations filtered to enabled kinds, in configured order.
	locs, loc_err := make([dynamic]S.Location, 0, len(cfg.files), scratch)
	if loc_err != nil { return fail_result(job, .Allocation, 6, "Out of memory; retry") }
	defer delete(locs)
	for f in cfg.files {
		if !source_enabled(job.enabled_mask, f.source) { continue }
		loc := S.Location{path = f.path, source = f.source, append_only_eligible = true}
		if f.source == .Antigravity { loc.conversation = f.conversation }
		if append(&locs, loc) == 0 {
			return fail_result(job, .Allocation, 4, "Out of memory; retry")
		}
	}
	if len(locs) == 0 {
		return fail_result(job, .Scan, 1, "No enabled source files; enable a source in Settings")
	}

	// Worker-side config recheck (off the UI thread), injected by the host.
	if w.recheck != nil && !w.recheck(w.recheck_ctx, job.enabled_mask, scratch) {
		return fail_result(job, .Config, 1, "Configuration changed; repair it and retry")
	}

	// Coarser scanner since: the first day of the month containing the
	// first selected day, so the scanner's coverage key is stable within a
	// month. Snapshot window filtering still uses the exact selection.
	exact_since := S.Instant{secs = sel_start.secs}
	first_date := SW.date_from_ordinal(first_ord)
	coarse_ord := first_ord - i64(first_date.day) + 1
	coarse_since := S.Instant{secs = coarse_ord * SW.SECONDS_PER_DAY - tz_secs}
	cov := S.Coverage{since = coarse_since, has_since = true, zone_id = ZONE_UTC}

	rkey := Reuse_Key{
		binding_epoch = w.binding_epoch, binding_key = w.binding_key,
		enabled_mask = job.enabled_mask, cycle = job.cycle,
		has_budget = job.has_budget, budget_cents = job.budget_cents,
		history_days = job.history_days, today_ord = today_ord, since_secs = coarse_since.secs,
	}
	if !job.has_budget { rkey.budget_cents = 0 }

	// Fast-path candidate: the published pre-refresh view is exactly the
	// one the cached projection was built from, every row precedes the
	// cached cutoff, and every other input is unchanged. Comparing scanner
	// content_generation avoids deep-cloning up to 16 MiB of events/strings
	// on every idle refresh.
	pre_content_gen := u64(0)
	fast_candidate := false
	if w.has_last_ok && w.last_ok_key == rkey {
		if pv, perr := S.view(&w.scanner); perr == .None && pv.generation == w.last_ok_scan_gen &&
		   !instant_lt_pair(now_secs, now_nanos, w.last_ok_cutoff_secs, w.last_ok_cutoff_nanos) &&
		   all_before(pv.events, w.last_ok_cutoff_secs, w.last_ok_cutoff_nanos) {
			cap_bytes := REUSE_COMPARE_MAX_BYTES
			if w.test_cap_override > 0 { cap_bytes = w.test_cap_override }
			if view_within_cap(pv, cap_bytes) {
				fast_candidate = true
				pre_content_gen = S.content_generation(&w.scanner)
			}
		}
	}

	test_gate_wait(w, true) // read barrier (tests only)
	// ONE bounded refresh preserves the scanner's private retry cache
	// across the first .Changed. Fall back to the exact since when the
	// coarser coverage exceeds scanner limits.
	S.set_quota_now(&w.scanner, now_secs)
	e := S.refresh(&w.scanner, locs[:], cov, stop, 2)
	if e == .LimitExceeded && coarse_since != exact_since {
		cov.since = exact_since
		rkey.since_secs = exact_since.secs
		fast_candidate = false
		e = S.refresh(&w.scanner, locs[:], cov, stop, 2)
	}
	if e != .None {
		if e == .Cancelled || stop_requested(stop) {
			return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
		}
		stage := Stage.Scan
		code: u32 = u32(rune(e))
		reason := "Source scan failed; check the selected files and retry"
		if e == .IO { reason = "A selected file is missing or unreadable; repair it and retry" }
		if e == .AllocationFailure { stage = .Allocation; reason = "Out of memory during scan; retry" }
		return fail_result(job, stage, code, reason)
	}
	// Committed scan: carry the Codex log quota before any later failure.
	q.committed = true
	q.quota = S.codex_quota(&w.scanner)
	if stop_requested(stop) {
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	}
	sv, serr := S.view(&w.scanner)
	if serr != .None {
		return fail_result(job, .Scan, 9, "No scan data; retry")
	}

	// Fast path: unchanged snapshot input (all-.Reuse scan) -> reuse the cached projection.
	if fast_candidate && rkey == w.last_ok_key &&
	   pre_content_gen != 0 && S.content_generation(&w.scanner) == pre_content_gen {
		copy_projection(proj, w.cache)
		proj.now_secs = now_secs
		proj.now_nanos = now_nanos
		proj.codex_quota = q.quota
		proj.limits = log_limits(w.limits_host, S.Instant{secs = now_secs, nanos = now_nanos}, q.quota)
		w.last_cutoff_secs, w.last_cutoff_nanos, w.has_cutoff = now_secs, now_nanos, true
		w.last_ok_scan_gen = sv.generation
		w.last_ok_cutoff_secs, w.last_ok_cutoff_nanos = now_secs, now_nanos
		return Result{id = job.id, epoch = job.epoch, outcome = .Ok, reused = true}
	}

	malformed: u64
	for rep in sv.reports {
		next_m, mok := add_u64(malformed, rep.counts.malformed)
		if !mok { return fail_result(job, .Projection, 13, "Usage counts overflow; retry") }
		malformed = next_m
	}
	w.evidence.scanned = true
	w.evidence.malformed = malformed
	w.evidence.quota = q.quota

	sources_mask: u32
	for l in locs[:] { sources_mask |= snap.source_bit(l.source) }

	cycle: SW.Cycle
	switch job.cycle {
	case .Daily: cycle = SW.Cycle{kind = .Daily}
	case .Weekly: cycle = SW.Cycle{kind = .Weekly}
	}
	req := snap.Request{
		now = SW.Instant{secs = now_secs, nanos = now_nanos},
		cycle = cycle,
		has_budget = job.has_budget,
		budget = budget_decimal(job.budget_cents) if job.has_budget else SW.Decimal{},
		sel_start = sel_start,
		sel_end = sel_end,
		zone_id = ZONE_UTC,
		days = calendar,
		offsets = offs,
		rates = snap.RateBook{revision = RATE_REVISION},
		disposition = .Current,
		bindings = []snap.Binding{{
			machine = MACHINE,
			epoch = w.binding_epoch,
			sources_mask = sources_mask,
			coverage = cov,
		}},
		sections = snap.Section_Mask{.Daily, .Sessions},
	}
	tk, berr := snap.begin(&w.owner, req)
	if berr != .None {
		stage := Stage.Snapshot
		if berr == .AllocationFailure { stage = .Allocation }
		return fail_result(job, stage, u32(rune(berr)), "Snapshot begin failed; retry")
	}
	if stop_requested(stop) {
		_ = snap.cancel(&w.owner, tk)
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	}
	inp := []snap.Input{{
		machine = MACHINE,
		epoch = w.binding_epoch,
		status = .Fresh,
		observed_through = S.Instant{secs = now_secs, nanos = now_nanos},
		has_observed = true,
		view = sv,
	}}
	ferr := snap.finish(&w.owner, tk, inp, stop, scratch)
	if ferr != .None {
		if ferr == .Cancelled || stop_requested(stop) {
			return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
		}
		stage := Stage.Snapshot
		if ferr == .AllocationFailure { stage = .Allocation }
		return fail_result(job, stage, u32(rune(ferr)), "Snapshot finish failed; retry")
	}
	w.finish_count += 1
	// Rollback cutoff advances immediately after finish (before quality
	// checks); the reuse state below advances only on full success.
	w.last_cutoff_secs = now_secs
	w.last_cutoff_nanos = now_nanos
	w.has_cutoff = true

	view, verr := snap.view(&w.owner)
	if verr != .None {
		return fail_result(job, .Snapshot, 20, "No snapshot published; retry")
	}

	// Quality gates: never draw partial/unpriced spend as exact. Estimated
	// fallback pricing (cost_quality Partial with unpriced == 0 and exact
	// tokens) is allowed and propagates c.estimated.
	unpriced := max(view.selected.totals.unpriced,view.active.totals.unpriced)
	w.evidence.viewed = true
	w.evidence.unpriced = unpriced
	w.evidence.has_totals = view.selected.has_totals && view.active.has_totals
	w.evidence.exact = view.selected.token_quality == .Exact && view.selected.cost_quality == .Exact &&
		view.active.token_quality == .Exact && view.active.cost_quality == .Exact
	w.evidence.active_events = view.active.totals.events
	w.evidence.active_has_cost = view.active.totals.has_cost
	w.evidence.sel_tokens = view.selected.totals.total_tokens
	w.evidence.sel_has_cost = view.selected.totals.has_cost
	w.evidence.sel_cost = view.selected.totals.cost
	if !view.selected.has_totals || !view.active.has_totals {
		d := Diagnostic{stage = .Quality, code = 1, unpriced = unpriced, malformed = malformed}
		set_reason_counts(&d, "Usage totals unavailable; retry", unpriced, malformed)
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}
	if !token_quality_acceptable(view.selected) || !token_quality_acceptable(view.active) {
		d := Diagnostic{stage = .Quality, code = 2, unpriced = unpriced, malformed = malformed}
		set_reason_counts(&d, "Partial usage data; showing no totals until a complete scan succeeds", unpriced, malformed)
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}
	if unpriced > 0 {
		d := Diagnostic{stage = .Quality, code = 3, unpriced = unpriced, malformed = malformed}
		set_reason_counts(&d, "Some usage has no price; totals withheld until pricing covers every record", unpriced, malformed)
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}
	if !view.active.totals.has_cost && view.active.totals.events > 0 {
		d := Diagnostic{stage = .Quality, code = 4, unpriced = unpriced, malformed = malformed}
		set_reason_counts(&d, "Spend unavailable for the active cycle; retry", unpriced, malformed)
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}

	// The snapshot is ordered by UTC day, machine, agent and model.
	res := Result{id = job.id, epoch = job.epoch, outcome = .Ok}
	reset_projection(proj)
	proj.codex_quota = q.quota
	proj.limits = log_limits(w.limits_host, S.Instant{secs = now_secs, nanos = now_nanos}, q.quota)
	proj.now_secs = now_secs
	proj.now_nanos = now_nanos
	proj.today_ordinal = today_ord
	proj.history_days = job.history_days
	proj.sel_start = sel_start
	proj.sel_end = sel_end
	proj.has_spend = view.active.totals.has_cost
	proj.spend = view.active.totals.cost

	if d, canceled := build_cells(proj, view.daily, first_ord, last_ord, scratch, stop); canceled {
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	} else if d.stage != .None {
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}
	build_subday_cells(proj, view.sessions, max(first_ord, last_ord - 6), last_ord, tz_secs)

	// Conservation (finding 6): folded cells == selected totals, and in
	// daily mode today's cells == active totals, across every lane + cost.
	if perr := check_conservation(proj, view.selected.totals, first_ord, today_ord); perr.stage != .None {
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = perr}
	}
	if job.cycle == .Daily && job.history_days == 0 {
		if perr := check_today_active(proj, view.active.totals, today_ord); perr.stage != .None {
			return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = perr}
		}
	}

	if stop_requested(stop) {
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	}
	// Quality + projection success: advance the cached reuse state.
	copy_projection(w.cache, proj)
	w.has_last_ok = true
	w.last_ok_scan_gen = sv.generation
	w.last_ok_cutoff_secs, w.last_ok_cutoff_nanos = now_secs, now_nanos
	w.last_ok_key = rkey
	return res
}

lock_alias_matches :: proc(path: string, state_dir: string) -> bool {
	// Root state dir "/" yields "/gauge.lock", not "//gauge.lock" (N3).
	suffix := "gauge.lock" if state_dir == "/" else "/gauge.lock"
	if len(path) != len(state_dir) + len(suffix) { return false }
	return strings.has_prefix(path, state_dir) && strings.has_suffix(path, suffix)
}

@(private)
append_u64_reason :: proc(d: ^Diagnostic, v: u64) {
	if int(d.reason_len) >= MAX_REASON_BYTES { return }
	tmp: [20]u8
	tn := 0
	x := v
	if x == 0 { tmp[tn] = '0'; tn += 1 }
	for x > 0 { tmp[tn] = u8('0' + x % 10); tn += 1; x /= 10 }
	for i := tn - 1; i >= 0; i -= 1 {
		if int(d.reason_len) >= MAX_REASON_BYTES { return }
		d.reason[d.reason_len] = tmp[i]
		d.reason_len += 1
	}
}

@(private)
append_reason_text :: proc(d: ^Diagnostic, text: string) {
	for i in 0 ..< len(text) {
		if int(d.reason_len) >= MAX_REASON_BYTES { return }
		d.reason[d.reason_len] = text[i]
		d.reason_len += 1
	}
}

// set_reason_counts writes the base reason plus unpriced/malformed counts
// so UI diagnostics never hide why totals were withheld (B5).
@(private)
set_reason_counts :: proc(d: ^Diagnostic, base: string, unpriced: u64, malformed: u64) {
	set_reason(d, base)
	append_reason_text(d, " [unpriced=")
	append_u64_reason(d, unpriced)
	append_reason_text(d, " malformed=")
	append_u64_reason(d, malformed)
	append_reason_text(d, "]")
}

// refresh is the public synchronous entry (tests and tools): runs one job
// on the calling thread, lending the next heap slot round-robin. The
// returned projection pointer stays valid until the slot is reused two
// calls later. The worker thread uses refresh_into with its own lent slot.
refresh :: proc(w: ^Worker, job: Job, stop: S.Stop, scratch: mem.Allocator) -> Result {
	if w == nil || w.slots == nil { return fail_result(job, .Allocation, 1, "Worker not initialized") }
	slot := w.sync_next % SLOT_COUNT
	w.sync_next += 1
	res: Result
	refresh_into(w, job, stop, scratch, &res, &w.slots[slot])
	res.projection_slot = i8(slot)
	if res.outcome != .Ok { res.projection = nil }
	return res
}

// refresh_worker is the historical name for the synchronous entry.
refresh_worker :: proc(w: ^Worker, job: Job, stop: S.Stop, scratch: mem.Allocator) -> Result {
	return refresh(w, job, stop, scratch)
}
