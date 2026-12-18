package gauge_app

import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import snap "../usage_snapshot"
import SW "../usage_snapshot/windows"
import S "../usage_sources"
import storage "../usage_storage"

// Source stamp recorded at scan end for app-side install revalidation.
File_Stamp :: struct {
	path: string, // borrowed from cfg (stable for worker lifetime)
	dev: u64,
	ino: u64,
	size: u64,
	mtime_nano: i64,
}

// One worker thread, one request slot, one completion slot. The main thread
// never waits for disk: it polls the atomic completion flag on ordinary
// turns. Slot handshakes use a mutex+condvar (release/acquire equivalent);
// the stop and completion-ready flags are atomics for polling and scan stops.

Worker :: struct {
	cfg:            ^Config,
	allocator:      mem.Allocator,
	thread:         ^thread.Thread,
	mutex:          sync.Mutex,
	cond:           sync.Cond,
	req_job:        Job,
	has_req:        bool,
	comp:           Result,
	has_comp:       bool,
	comp_ready:     u32, // atomic: 1 while a completion awaits pickup
	cancel_flag:    u32, // atomic: per-job cooperative cancellation
	shutdown_flag:  u32, // atomic: permanent thread shutdown (stop_worker only)
	started:        bool,
	joined:         bool,
	// Worker-owned scan/snapshot state (worker thread only, except tests
	// calling refresh synchronously before start).
	scanner:        S.Scanner,
	scanner_ready:  bool,
	owner:          snap.Owner,
	owner_ready:    bool,
	binding_epoch:  u64,
	has_binding:    bool,
	binding_key:    u64,
	last_cutoff_secs: i64,
	last_cutoff_nanos: u32,
	has_cutoff:     bool,
	arena:          mem.Arena,
	arena_buf:      []byte,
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
	// Storage wiring (paired slots outside the pure Result, N3):
	// the stage travels worker -> comp slot -> owner exactly once;
	// directory filters are owned clones set before dispatch.
	store:          ^storage.Store,
	req_dirs:       []string,
	stage:          storage.Stage,
	has_stage:      bool,
	comp_stage:     storage.Stage,
	has_comp_stage: bool,
	comp_stamps:    [MAX_FILES]File_Stamp,
	comp_stamp_n:   int,
	stamps:         [MAX_FILES]File_Stamp,
	stamp_n:        int,
	last_index_stats: S.Index_Stats,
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
	aerr: mem.Allocator_Error
	w.arena_buf, aerr = make([]byte, 4 * 1024 * 1024, a)
	if aerr != nil || w.arena_buf == nil { return false }
	mem.arena_init(&w.arena, w.arena_buf)
	return true
}

set_worker_store :: proc(w: ^Worker, store: ^storage.Store) {
	if w == nil { return }
	w.store = store
}

free_req_dirs :: proc(w: ^Worker) {
	if w == nil { return }
	for d in w.req_dirs { if d != "" { delete(d, w.allocator) } }
	if w.req_dirs != nil { delete(w.req_dirs, w.allocator) }
	w.req_dirs = nil
}

// set_request_dirs installs owned clones of the directory filter for
// the next dispatched job. Called on the owner thread while the
// worker is idle (coordinator fencing guarantees no in-flight job).
set_request_dirs :: proc(w: ^Worker, dirs: []string) {
	if w == nil { return }
	sync.lock(&w.mutex)
	defer sync.unlock(&w.mutex)
	free_req_dirs_locked(w)
	if len(dirs) == 0 { return }
	owned, oerr := make([]string, len(dirs), w.allocator)
	if oerr != nil || owned == nil { return }
	n := 0
	for d in dirs {
		c, cok := clone_str_a(d, w.allocator)
		if !cok { break }
		owned[n] = c
		n += 1
	}
	if n == 0 {
		delete(owned, w.allocator)
		return
	}
	w.req_dirs = owned[:n]
}

free_req_dirs_locked :: proc(w: ^Worker) {
	for d in w.req_dirs { if d != "" { delete(d, w.allocator) } }
	if w.req_dirs != nil { delete(w.req_dirs, w.allocator) }
	w.req_dirs = nil
}

destroy_worker :: proc(w: ^Worker) {
	if w == nil { return }
	if w.started && !w.joined {
		stop_worker(w)
	}
	if w.has_stage { storage.discard(&w.stage); w.has_stage = false }
	if w.has_comp_stage { storage.discard(&w.comp_stage); w.has_comp_stage = false }
	free_req_dirs(w)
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
	if w.arena_buf != nil { delete(w.arena_buf, w.allocator) }
	w^ = {}
}

worker_loop :: proc(data: rawptr) {
	w := (^Worker)(data)
	for {
		sync.lock(&w.mutex)
		for !w.has_req && sync.atomic_load(&w.shutdown_flag) == 0 {
			sync.cond_wait(&w.cond, &w.mutex)
		}
		if !w.has_req && sync.atomic_load(&w.shutdown_flag) != 0 {
			sync.unlock(&w.mutex)
			break
		}
		job := w.req_job
		w.has_req = false
		sync.unlock(&w.mutex)

		scratch := mem.arena_allocator(&w.arena)
		res := refresh_worker(w, job, worker_stop(w), scratch)
		mem.arena_free_all(&w.arena)
		test_gate_wait(w, false) // delivery barrier (tests only)

		sync.lock(&w.mutex)
		w.comp = res
		w.has_comp = true
		if w.has_stage {
			w.comp_stage = w.stage
			w.stage = {}
			w.has_comp_stage = true
			w.has_stage = false
		}
		w.comp_stamps = w.stamps
		w.comp_stamp_n = w.stamp_n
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

// dispatch queues the single request slot. The coordinator guarantees the
// slot is free (busy fencing); a dispatch onto a full slot is refused.
dispatch :: proc(w: ^Worker, job: Job) -> bool {
	if w == nil { return false }
	sync.lock(&w.mutex)
	defer sync.unlock(&w.mutex)
	if w.has_req { return false }
	w.req_job = job
	w.has_req = true
	sync.cond_broadcast(&w.cond)
	return true
}

completion_ready :: proc(w: ^Worker) -> bool {
	return w != nil && sync.atomic_load(&w.comp_ready) != 0
}

// take_completion drains the completion slot exactly once. A paired
// stage is discarded (callers needing it use take_completion_stage).
take_completion :: proc(w: ^Worker) -> (Result, bool) {
	res, stage, has_stage, _, _, got := take_completion_stage(w)
	if got && has_stage { storage.discard(&stage) }
	return res, got
}

// take_completion_stage drains result + paired stage + source stamps
// exactly once. The stage is caller-owned on return (install or
// discard); it is the zero stage when the job staged nothing.
take_completion_stage :: proc(w: ^Worker) -> (Result, storage.Stage, bool, [MAX_FILES]File_Stamp, int, bool) {
	empty_stamps: [MAX_FILES]File_Stamp
	if w == nil || sync.atomic_load(&w.comp_ready) == 0 { return {}, {}, false, empty_stamps, 0, false }
	sync.lock(&w.mutex)
	defer sync.unlock(&w.mutex)
	if !w.has_comp {
		sync.atomic_store(&w.comp_ready, 0)
		return {}, {}, false, empty_stamps, 0, false
	}
	res := w.comp
	w.comp = {}
	w.has_comp = false
	st := w.comp_stage
	has_st := w.has_comp_stage
	w.comp_stage = {}
	w.has_comp_stage = false
	stamps := w.comp_stamps
	n := w.comp_stamp_n
	w.comp_stamp_n = 0
	sync.atomic_store(&w.comp_ready, 0)
	return res, st, has_st, stamps, n, true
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

Worker_Index_Ctx :: struct {
	reader:     ^storage.Reader,
	has_reader: bool,
	stage:      ^storage.Stage,
}

worker_idx_read :: proc(ctx: rawptr, offset: u64, buf: []u8) -> (int, S.Error) {
	c := cast(^Worker_Index_Ctx)ctx
	if !c.has_reader || c.reader == nil { return 0, .IO }
	n, e := storage.reader_read_at(c.reader, offset, buf)
	if e != .None { return n, .IO }
	return n, .None
}

worker_idx_write :: proc(ctx: rawptr, buf: []u8) -> S.Error {
	c := cast(^Worker_Index_Ctx)ctx
	e := storage.stage_write(c.stage, buf)
	#partial switch e {
	case .None: return .None
	case .Limit: return .LimitExceeded
	case .Allocation: return .AllocationFailure
	case: return .IO
	}
}

worker_idx_write_at :: proc(ctx: rawptr, offset: u64, buf: []u8) -> S.Error {
	c := cast(^Worker_Index_Ctx)ctx
	e := storage.stage_write_at(c.stage, offset, buf)
	#partial switch e {
	case .None: return .None
	case .Limit: return .LimitExceeded
	case .Allocation: return .AllocationFailure
	case: return .IO
	}
}

record_stamps :: proc(w: ^Worker) {
	w.stamp_n = 0
	cfg := w.cfg
	for f in cfg.files {
		if w.stamp_n >= MAX_FILES { break }
		info, err := os.lstat(f.path, w.allocator)
		if err != nil {
			if _, is_alloc := err.(mem.Allocator_Error); is_alloc { continue }
			continue
		}
		fullpath := info.fullpath
		w.stamps[w.stamp_n] = File_Stamp{
			path = f.path,
			dev = u64(info.device),
			ino = u64(info.inode),
			size = u64(info.size),
			mtime_nano = time.time_to_unix_nano(info.modification_time),
		}
		w.stamp_n += 1
		if fullpath != "" { delete(fullpath, w.allocator) }
	}
}

// worker_scan_indexed runs the indexed scan and stages the next
// generation (finished, in w.stage) when one is due. The owner
// thread installs or discards it after fencing (app_next).
worker_scan_indexed :: proc(w: ^Worker, job: Job, locs: []S.Location, cov: S.Coverage, stop: S.Stop) -> (S.Error, bool) {
	store := w.store
	reader, rerr := storage.open_index(store)
	has_reader := rerr == .None
	defer if has_reader { storage.close_reader(&reader) }
	base := storage.index_revision(store)
	if has_reader {
		base = storage.Revision{present = true, serial = reader.serial, digest = reader.digest}
	}
	stage, berr := storage.begin_index(store, storage.Index_Binding{
		ticket = job.id, epoch = job.epoch,
		base_present = base.present, base_serial = base.serial,
	})
	if berr != .None {
		// Frozen/exhausted store: ordinary bounded scan, uncached.
		return S.refresh(&w.scanner, locs, cov, stop), true
	}
	ctx := Worker_Index_Ctx{reader = &reader, has_reader = has_reader, stage = &stage}
	io := S.Index_IO{
		ctx = &ctx,
		read_at = worker_idx_read,
		write = worker_idx_write,
		write_at = worker_idx_write_at,
		has_index = has_reader,
	}
	fp := snap.rate_book_fingerprint(snap.RateBook{revision = RATE_REVISION})
	stats: S.Index_Stats
	e := S.refresh_indexed(&w.scanner, locs, cov, stop, io, S.Index_Key{
		schema = S.INDEX_SCHEMA_V, parser = S.PARSER_GENERATION, rate_fingerprint = fp,
	}, &stats)
	w.last_index_stats = stats
	record_stamps(w)
	if e != .None {
		storage.discard(&stage)
		return e, true
	}
	if stats.index_unchanged {
		storage.discard(&stage)
		return .None, false // generation on disk already current
	}
	if stats.index_overflow || stats.write_failed {
		storage.discard(&stage)
		return .None, true
	}
	if fe := storage.finish_stage(&stage); fe != .None {
		storage.discard(&stage)
		return .None, true
	}
	w.stage = stage
	w.has_stage = true
	return .None, false
}

// refresh_worker runs one job synchronously on the worker (or, in tests,
// on the calling thread before the worker starts). scratch is reset by
// the caller after each job.
refresh_worker :: proc(w: ^Worker, job: Job, stop: S.Stop, scratch: mem.Allocator) -> Result {
	if w.has_stage {
		storage.discard(&w.stage)
		w.has_stage = false
	}
	w.stamp_n = 0
	// Directory-filter clones are borrowed by the snapshot request
	// until finish; freed on every return path.
	defer free_req_dirs(w)
	uncached := false
	cfg := w.cfg
	now_secs, now_nanos := now_utc(w)

	// Binding change: fresh scanner + owner, new binding epoch, cutoff reset.
	if !w.has_binding || w.binding_key != job.binding_key {
		if w.scanner_ready { S.destroy(&w.scanner); w.scanner_ready = false }
		if w.owner_ready { snap.destroy(&w.owner); w.owner_ready = false }
		next_epoch := w.binding_epoch + 1
		if next_epoch == 0 { return fail_result(job, .Allocation, 1, "Binding epoch exhausted; restart the app") }
		w.binding_epoch = next_epoch
		w.binding_key = job.binding_key
		w.has_binding = true
		w.has_cutoff = false
		if e := S.init(&w.scanner, S.default_limits(), w.allocator); e != .None {
			return fail_result(job, .Allocation, 2, "Scanner init failed; retry")
		}
		w.scanner_ready = true
		lim := snap.default_limits()
		lim.max_machines = 1
		lim.max_reports = 128
		lim.max_days = 37
		lim.max_offset_segments = 1
		if e := snap.init(&w.owner, lim, w.allocator); e != .None {
			S.destroy(&w.scanner); w.scanner_ready = false
			return fail_result(job, .Allocation, 3, "Snapshot init failed; retry")
		}
		w.owner_ready = true
	}

	// Clock rollback guard (per binding_epoch): never regress the cutoff.
	if w.has_cutoff && instant_lt_pair(now_secs, now_nanos, w.last_cutoff_secs, w.last_cutoff_nanos) {
		return fail_result(job, .Clock, 1, "System clock moved backwards; retry after it passes the last reading")
	}

	if stop_requested(stop) {
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	}

	// 37-day UTC calendar: [today-29, today+8) covers the 30-day selected
	// window, daily active, and every UTC weekly active interval.
	today_ord := SW.floor_div_i64(now_secs, SW.SECONDS_PER_DAY)
	// Checked ordinal*SECONDS_PER_DAY (N4): reject dates whose day-start
	// seconds would overflow i64 before any multiplication.
	if today_ord > max(i64) / SW.SECONDS_PER_DAY - 400 || today_ord < min(i64) / SW.SECONDS_PER_DAY + 400 {
		return fail_result(job, .Clock, 2, "Date out of range; retry")
	}
	first_ord := today_ord - 29
	if first_ord < i64(min(i32)) * 366 - 100000 { return fail_result(job, .Clock, 2, "Date out of range; retry") }
	days37, d37_err := make([]SW.DayBoundary, 37, scratch)
	if d37_err != nil || days37 == nil {
		return fail_result(job, .Allocation, 5, "Out of memory; retry")
	}
	for i in 0 ..< 37 {
		ord := first_ord + i64(i)
		days37[i] = SW.DayBoundary{
			date = SW.date_from_ordinal(ord),
			start = SW.Instant{secs = ord * SW.SECONDS_PER_DAY},
			end = SW.Instant{secs = (ord + 1) * SW.SECONDS_PER_DAY},
		}
		if !SW.date_valid(days37[i].date) {
			return fail_result(job, .Clock, 3, "Date out of range; retry")
		}
	}
	cal_start := days37[0].start
	cal_end := days37[36].end
	offs := []SW.OffsetSegment{{start = cal_start, end = cal_end, offset_seconds = 0}}
	sel_start := SW.Instant{secs = first_ord * SW.SECONDS_PER_DAY}
	sel_end := SW.Instant{secs = (today_ord + 1) * SW.SECONDS_PER_DAY}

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
			dev, ino, typ, exists, alloc_failed := path_identity(f.path, w.allocator)
			if alloc_failed { return fail_result(job, .Allocation, 8, "Out of memory checking sources; retry") }
			if !exists {
				// Missing at parse time or deleted since: the scan
				// reports it recoverably below.
				continue
			}
			if typ != .Regular {
				return fail_result(job, .Scan, 10, "A selected source is not a regular file; repair it and retry")
			}
			for k in 0 ..< seen_n {
				if seen_dev[k] == dev && seen_ino[k] == ino {
					return fail_result(job, .Scan, 12, "Duplicate source file identity; remove the duplicate and retry")
				}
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
		loc := S.Location{path = f.path, source = f.source}
		if f.source == .Antigravity { loc.conversation = f.conversation }
		if append(&locs, loc) == 0 {
			return fail_result(job, .Allocation, 4, "Out of memory; retry")
		}
	}
	if len(locs) == 0 {
		return fail_result(job, .Scan, 1, "No enabled source files; enable a source in Settings")
	}

	cov := S.Coverage{since = S.Instant{secs = sel_start.secs, nanos = sel_start.nanos}, has_since = true, zone_id = ZONE_UTC}
	test_gate_wait(w, true) // read barrier (tests only)
	scan_err := S.Error.None
	if w.store != nil {
		scan_err, uncached = worker_scan_indexed(w, job, locs[:], cov, stop)
	} else {
		scan_err = S.refresh(&w.scanner, locs[:], cov, stop)
		record_stamps(w)
	}
	if e := scan_err; e != .None {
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
	if stop_requested(stop) {
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	}
	sv, serr := S.view(&w.scanner)
	if serr != .None {
		return fail_result(job, .Scan, 9, "No scan data; retry")
	}
	malformed: u64
	for rep in sv.reports {
		next_m, mok := add_u64(malformed, rep.counts.malformed)
		if !mok { return fail_result(job, .Projection, 13, "Usage counts overflow; retry") }
		malformed = next_m
	}

	sources_mask: u32
	for l in locs[:] { sources_mask |= snap.source_bit(l.source) }

	cycle: SW.Cycle
	switch job.cycle {
	case .Daily: cycle = SW.Cycle{kind = .Daily}
	case .Weekly: cycle = SW.Cycle{kind = .Weekly}
	}
	selectors := []SW.MachineSelector{}
	if len(w.req_dirs) > 0 {
		selectors = []SW.MachineSelector{{machine = MACHINE, directories = w.req_dirs}}
	}
	req := snap.Request{
		now = SW.Instant{secs = now_secs, nanos = now_nanos},
		cycle = cycle,
		has_budget = job.has_budget,
		budget = budget_decimal(job.budget_cents) if job.has_budget else SW.Decimal{},
		sel_start = sel_start,
		sel_end = sel_end,
		zone_id = ZONE_UTC,
		days = days37,
		offsets = offs,
		rates = snap.RateBook{revision = RATE_REVISION},
		disposition = .Current,
		bindings = []snap.Binding{{
			machine = MACHINE,
			epoch = w.binding_epoch,
			sources_mask = sources_mask,
			coverage = cov,
		}},
		selectors = selectors,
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
	// Commit the cutoff only after a successful finish at this observation.
	w.last_cutoff_secs = now_secs
	w.last_cutoff_nanos = now_nanos
	w.has_cutoff = true

	view, verr := snap.view(&w.owner)
	if verr != .None {
		return fail_result(job, .Snapshot, 20, "No snapshot published; retry")
	}

	// Quality gates: never draw partial/unpriced spend as exact.
	// Unpriced counted once over the selected window: the active cycle
	// (today, or the current UTC week starting <=6 days ago) is always
	// inside the 30-day selected window, so adding both double-counts.
	unpriced := view.selected.totals.unpriced
	if !view.selected.has_totals || !view.active.has_totals {
		d := Diagnostic{stage = .Quality, code = 1, unpriced = unpriced, malformed = malformed}
		set_reason_counts(&d, "Usage totals unavailable; retry", unpriced, malformed)
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}
	if view.selected.token_quality != .Exact || view.selected.cost_quality != .Exact ||
	   view.active.token_quality != .Exact || view.active.cost_quality != .Exact {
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

	// Fold daily rows by (UTC day, agent) over the 30 selected days.
	proj: Projection
	proj.now_secs = now_secs
	proj.now_nanos = now_nanos
	proj.today_ordinal = today_ord
	proj.sel_start = sel_start
	proj.sel_end = sel_end
	proj.has_spend = view.active.totals.has_cost
	proj.spend = view.active.totals.cost

	for row in view.daily {
		if stop_requested(stop) {
			return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
		}
		ord := SW.date_ordinal(row.date)
		if ord < first_ord || ord >= today_ord + 1 { continue } // future guard days excluded
		if len(row.agent) > len(proj.cells[0].agent) {
			return fail_result(job, .Projection, 1, "Source name too long to display; retry")
		}
		idx := -1
		for ci in 0 ..< proj.cell_count {
			c := &proj.cells[ci]
			if c.date_ordinal == ord && string(c.agent[:c.agent_len]) == row.agent { idx = ci }
		}
		if idx < 0 {
			if proj.cell_count >= MAX_CELLS {
				return fail_result(job, .Projection, 2, "Too many daily groups to display; retry")
			}
			idx = proj.cell_count
			proj.cell_count += 1
			c := &proj.cells[idx]
			c.date_ordinal = ord
			copy(c.agent[:], row.agent)
			c.agent_len = u8(len(row.agent))
		}
		c := &proj.cells[idx]
		t := row.totals
		sum, ok1 := add_u64(c.input, t.input)
		sum2, ok2 := add_u64(c.output, t.output)
		sum3, ok3 := add_u64(c.creation, t.creation)
		sum4, ok4 := add_u64(c.read, t.read)
		sum5, ok5 := add_u64(c.total_tokens, t.total_tokens)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 {
			return fail_result(job, .Projection, 3, "Usage total overflow; retry")
		}
		c.input, c.output, c.creation, c.read, c.total_tokens = sum, sum2, sum3, sum4, sum5
		if t.has_cost {
			added, aerr := SW.decimal_add(c.cost, t.cost)
			if aerr != .None {
				return fail_result(job, .Projection, 4, "Cost total overflow; retry")
			}
			c.cost = added
		} else if t.total_tokens > 0 || t.input > 0 || t.output > 0 {
			return fail_result(job, .Quality, 5, "Some daily cost is unavailable; retry")
		}
		if t.estimated > 0 { c.estimated = true }
	}

	// Conservation (finding 6): folded cells == selected totals, and in
	// daily mode today's cells == active totals, across every lane + cost.
	if perr := check_conservation(proj, view.selected.totals, first_ord, today_ord); perr.stage != .None {
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = perr}
	}
	if job.cycle == .Daily {
		if perr := check_today_active(proj, view.active.totals, today_ord); perr.stage != .None {
			return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = perr}
		}
	}

	res := Result{id = job.id, epoch = job.epoch, outcome = .Ok, projection = proj, uncached = uncached}
	return res
}

add_u64 :: proc(a, b: u64) -> (u64, bool) {
	if a > max(u64) - b { return 0, false }
	return a + b, true
}

@(private)
sum_cells :: proc(proj: Projection, today_only: bool, today_ord: i64) -> (inp, outp, cre, rd, tot: u64, cost: SW.Decimal, ok: bool) {
	ok = true
	for ci in 0 ..< proj.cell_count {
		c := proj.cells[ci]
		if today_only && c.date_ordinal != today_ord { continue }
		v, ok1 := add_u64(inp, c.input)
		v2, ok2 := add_u64(outp, c.output)
		v3, ok3 := add_u64(cre, c.creation)
		v4, ok4 := add_u64(rd, c.read)
		v5, ok5 := add_u64(tot, c.total_tokens)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 { return inp, outp, cre, rd, tot, cost, false }
		inp, outp, cre, rd, tot = v, v2, v3, v4, v5
		added, aerr := SW.decimal_add(cost, c.cost)
		if aerr != .None { return inp, outp, cre, rd, tot, cost, false }
		cost = added
	}
	return
}

@(private)
check_conservation :: proc(proj: Projection, totals: snap.Totals, _first_ord: i64, _today_ord: i64) -> Diagnostic {
	d: Diagnostic
	if perr := conservation_diag(proj, totals, false, 0); perr.stage != .None { return perr }
	return d
}

@(private)
check_today_active :: proc(proj: Projection, totals: snap.Totals, today_ord: i64) -> Diagnostic {
	return conservation_diag(proj, totals, true, today_ord)
}

@(private)
conservation_diag :: proc(proj: Projection, totals: snap.Totals, today_only: bool, today_ord: i64) -> Diagnostic {
	d: Diagnostic
	inp, outp, cre, rd, tot, cost, sums_ok := sum_cells(proj, today_only, today_ord)
	bad := !sums_ok || inp != totals.input || outp != totals.output || cre != totals.creation ||
		rd != totals.read || tot != totals.total_tokens
	if totals.has_cost {
		if SW.decimal_cmp(cost, totals.cost) != 0 { bad = true }
	}
	if bad {
		d.stage = .Projection
		d.code = 10
		set_reason(&d, "Daily totals disagree with selected totals; withheld display")
	}
	return d
}

@(private)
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

// refresh is the public synchronous entry (design API): run one job on the
// calling thread using a worker whose scan/snapshot state is initialized.
// The thread loop uses the same core via refresh_worker.
refresh :: proc(w: ^Worker, job: Job, stop: S.Stop, scratch: mem.Allocator) -> Result {
	return refresh_worker(w, job, stop, scratch)
}

