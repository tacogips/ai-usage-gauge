package gauge_app

import "core:mem"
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
	stop_flag:      u32, // atomic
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
}

worker_stop_cb :: proc(ctx: rawptr) -> bool {
	w := (^Worker)(ctx)
	return sync.atomic_load(&w.stop_flag) != 0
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
	if w.arena_buf != nil { delete(w.arena_buf, w.allocator) }
	w^ = {}
}

worker_loop :: proc(data: rawptr) {
	w := (^Worker)(data)
	for {
		sync.lock(&w.mutex)
		for !w.has_req && sync.atomic_load(&w.stop_flag) == 0 {
			sync.cond_wait(&w.cond, &w.mutex)
		}
		if !w.has_req && sync.atomic_load(&w.stop_flag) != 0 {
			sync.unlock(&w.mutex)
			break
		}
		job := w.req_job
		w.has_req = false
		sync.unlock(&w.mutex)

		scratch := mem.arena_allocator(&w.arena)
		res := refresh_worker(w, job, scratch)
		mem.arena_free_all(&w.arena)

		sync.lock(&w.mutex)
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
	sync.atomic_store(&w.stop_flag, 1)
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
	sync.atomic_store(&w.stop_flag, 1)
	sync.lock(&w.mutex)
	sync.cond_broadcast(&w.cond)
	sync.unlock(&w.mutex)
}

// clear_stop rearms cancellation after a canceled job's completion is drained
// (the flag is never reused before that point, per design invariant 1).
clear_stop :: proc(w: ^Worker) {
	if w == nil { return }
	if sync.atomic_load(&w.comp_ready) == 0 {
		sync.atomic_store(&w.stop_flag, 0)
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

// take_completion drains the completion slot exactly once.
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

// refresh_worker runs one job synchronously on the worker (or, in tests,
// on the calling thread before the worker starts). scratch is reset by
// the caller after each job.
refresh_worker :: proc(w: ^Worker, job: Job, scratch: mem.Allocator) -> Result {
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

	stop := worker_stop(w)
	if sync.atomic_load(&w.stop_flag) != 0 {
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	}

	// 37-day UTC calendar: [today-29, today+8) covers the 30-day selected
	// window, daily active, and every UTC weekly active interval.
	today_ord := SW.floor_div_i64(now_secs, SW.SECONDS_PER_DAY)
	first_ord := today_ord - 29
	if first_ord < i64(min(i32)) * 366 - 100000 { return fail_result(job, .Clock, 2, "Date out of range; retry") }
	days37 := make([]SW.DayBoundary, 37, scratch)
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

	// Locations filtered to enabled kinds, in configured order.
	locs := make([dynamic]S.Location, 0, len(cfg.files), scratch)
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
	if e := S.refresh(&w.scanner, locs[:], cov, stop); e != .None {
		if e == .Cancelled || sync.atomic_load(&w.stop_flag) != 0 {
			return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
		}
		stage := Stage.Scan
		code: u32 = u32(rune(e))
		reason := "Source scan failed; check the selected files and retry"
		if e == .IO { reason = "A selected file is missing or unreadable; repair it and retry" }
		if e == .AllocationFailure { stage = .Allocation; reason = "Out of memory during scan; retry" }
		return fail_result(job, stage, code, reason)
	}
	if sync.atomic_load(&w.stop_flag) != 0 {
		return Result{id = job.id, epoch = job.epoch, outcome = .Canceled}
	}
	sv, serr := S.view(&w.scanner)
	if serr != .None {
		return fail_result(job, .Scan, 9, "No scan data; retry")
	}
	malformed: u64
	for rep in sv.reports { malformed += rep.counts.malformed }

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
	}
	tk, berr := snap.begin(&w.owner, req)
	if berr != .None {
		stage := Stage.Snapshot
		if berr == .AllocationFailure { stage = .Allocation }
		return fail_result(job, stage, u32(rune(berr)), "Snapshot begin failed; retry")
	}
	if sync.atomic_load(&w.stop_flag) != 0 {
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
		if ferr == .Cancelled || sync.atomic_load(&w.stop_flag) != 0 {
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
	if !view.selected.has_totals || !view.active.has_totals {
		d := Diagnostic{stage = .Quality, code = 1, unpriced = view.selected.totals.unpriced, malformed = malformed}
		set_reason(&d, "Usage totals unavailable; retry")
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}
	if view.selected.token_quality != .Exact || view.selected.cost_quality != .Exact ||
	   view.active.token_quality != .Exact || view.active.cost_quality != .Exact {
		d := Diagnostic{stage = .Quality, code = 2, unpriced = view.selected.totals.unpriced, malformed = malformed}
		set_reason(&d, "Partial usage data; showing no totals until a complete scan succeeds")
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}
	unpriced := view.selected.totals.unpriced + view.active.totals.unpriced
	if unpriced > 0 {
		d := Diagnostic{stage = .Quality, code = 3, unpriced = unpriced, malformed = malformed}
		set_reason(&d, "Some usage has no price; totals withheld until pricing covers every record")
		return Result{id = job.id, epoch = job.epoch, outcome = .Err, diagnostic = d}
	}
	if !view.active.totals.has_cost && view.active.totals.events > 0 {
		d := Diagnostic{stage = .Quality, code = 4, unpriced = unpriced, malformed = malformed}
		set_reason(&d, "Spend unavailable for the active cycle; retry")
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

	res := Result{id = job.id, epoch = job.epoch, outcome = .Ok, projection = proj}
	return res
}

add_u64 :: proc(a, b: u64) -> (u64, bool) {
	if a > max(u64) - b { return 0, false }
	return a + b, true
}

@(private)
sum_cells :: proc(proj: Projection, today_only: bool, today_ord: i64) -> (inp, outp, cre, rd, tot: u64, cost: SW.Decimal) {
	for ci in 0 ..< proj.cell_count {
		c := proj.cells[ci]
		if today_only && c.date_ordinal != today_ord { continue }
		inp += c.input
		outp += c.output
		cre += c.creation
		rd += c.read
		tot += c.total_tokens
		added, aerr := SW.decimal_add(cost, c.cost)
		if aerr == .None { cost = added }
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
	inp, outp, cre, rd, tot, cost := sum_cells(proj, today_only, today_ord)
	bad := inp != totals.input || outp != totals.output || cre != totals.creation ||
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

// refresh is the public synchronous entry (design API): run one job on the
// calling thread using a worker whose scan/snapshot state is initialized.
// The thread loop uses the same core via refresh_worker.
refresh :: proc(w: ^Worker, job: Job, stop: S.Stop, scratch: mem.Allocator) -> Result {
	_ = stop // cooperative stop reads the worker atomic flag; stop mirrors it
	return refresh_worker(w, job, scratch)
}

