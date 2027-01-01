#+test
#+build darwin
package resident_app

// Headless executor unit tests: the driver procedures run against a Scope with a
// tracking allocator and an observer, with the policy state set up through its public
// fields. No native pump runs; no native completion is invented. Paths that need a real
// tray host (update, correct, resync) are covered by the native smoke instead. Where an
// invalidation of a zeroed host is needed the test requires the main thread and says so.

import "core:mem"
import "core:sync"
import "core:testing"
import pol "policy"
import th "../tray_host"
import tm "../tray_model"
import win "gekko:window"

@(private = "file")
X_Log :: struct {
	ev: [64]Event,
	n:  int,
}

@(private = "file")
x_record :: proc(e: Event, user: rawptr) {
	l := (^X_Log)(user)
	if l.n < len(l.ev) {
		l.ev[l.n] = e
		l.n += 1
	}
}

@(private = "file")
x_count :: proc(l: ^X_Log, o: Origin, st: Stage, d: Disposition) -> (c: int) {
	for i in 0 ..< l.n {
		e := l.ev[i]
		if e.origin == o && e.stage == st && e.disposition == d {
			c += 1
		}
	}
	return
}

@(private = "file")
x_scope :: proc(l: ^X_Log, a: mem.Allocator) -> Scope {
	return Scope{cfg = Config{observe = x_record, user = l}, allocator = a, accepted = loading_snapshot()}
}

@(private = "file")
x_next_in: Input

@(private = "file")
x_next :: proc(v: View, user: rawptr) -> Input {
	return x_next_in
}

// Invalidating a zeroed host is an idempotent no-op only on the main thread.
@(private = "file")
x_main_thread :: proc(t: ^testing.T) -> bool {
	h := new(th.Host)
	defer free(h)
	rep := th.invalidate(h)
	if rep.outcome == .Wrong_Thread {
		testing.expect(t, false, "host invalidation requires the main thread")
		return false
	}
	return true
}

@(test)
exec_do_prepare_failure_counts_one_rollback :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ref := Refusing{inner = mem.tracking_allocator(&track), fail_at = 1}
	log: X_Log
	sc := x_scope(&log, mem.Allocator{procedure = refusing_proc, data = &ref})
	sc.s = pol.State{phase = .Preparing, initialized = true, attached = true}

	do_prepare(&sc, 0)

	testing.expect_value(t, ref.refused, 1)
	testing.expect_value(t, sc.report.rollbacks, u64(1)) // one count, not two
	testing.expect_value(t, sc.report.failures, u64(1))
	testing.expect_value(t, sc.report.first_error.code, Error.Allocation)
	testing.expect_value(t, sc.report.first_error.stage, Stage.Prepare)
	testing.expect_value(t, sc.report.first_terminal.code, Error.None) // not terminal
	testing.expect_value(t, sc.s.phase, pol.Phase.Idle)
	testing.expect_value(t, sc.s.first, pol.Fault.Attempt)
	testing.expect_value(t, sc.s.terminal, pol.Fault.None)
	testing.expect(t, sc.attempt == nil)
	testing.expect_value(t, x_count(&log, .Internal, .Prepare, .Failed), 1)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
exec_close_scope_rolls_back_an_unissued_attempt_once :: proc(t: ^testing.T) {
	if !x_main_thread(t) {
		return
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	log: X_Log
	sc := x_scope(&log, mem.tracking_allocator(&track))
	sc.s = pol.State{phase = .Preparing, initialized = true}
	r := prepare_attempt(&sc, 1)
	testing.expect(t, r.ok)
	sc.host = new(th.Host, sc.allocator)

	rep := close_scope(&sc, {}, false)

	testing.expect_value(t, rep.rollbacks, u64(1))
	testing.expect_value(t, rep.releases, u64(0))
	testing.expect(t, sc.attempt == nil)
	testing.expect_value(t, sc.s.phase, pol.Phase.Done)
	testing.expect(t, rep.cleanup_attempted && rep.cleanup_complete)
	testing.expect_value(t, rep.severity, Severity.Clean)
	testing.expect(t, sc.host == nil)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
exec_finalize_severity_precedence :: proc(t: ^testing.T) {
	log: X_Log
	sc := x_scope(&log, context.allocator)
	done := pol.State{phase = .Done, clean = true}

	sc.s = done
	testing.expect_value(t, finalize(&sc).severity, Severity.Clean)
	testing.expect(t, finalize(&sc).cleanup_complete)

	sc.s = done
	sc.s.first = .Attempt
	testing.expect_value(t, finalize(&sc).severity, Severity.Recovered)
	sc.s = done
	sc.report.first_error = Failure{code = .Scene}
	testing.expect_value(t, finalize(&sc).severity, Severity.Recovered)

	sc.s = done
	sc.s.terminal = .Cleanup
	r := finalize(&sc)
	testing.expect_value(t, r.severity, Severity.Fatal)
	testing.expect_value(t, r.first_terminal.code, Error.Cleanup)

	// Incomplete outranks everything: unfinished phase or unclean cleanup.
	sc.s = done
	sc.s.terminal = .Protocol
	sc.s.clean = false
	r = finalize(&sc)
	testing.expect_value(t, r.severity, Severity.Incomplete)
	testing.expect(t, !r.cleanup_complete)
	sc.s = pol.State{phase = .Returned, clean = true, terminal = .Protocol}
	testing.expect_value(t, finalize(&sc).severity, Severity.Incomplete)
}

@(test)
exec_do_next_reports_stale_stamps :: proc(t: ^testing.T) {
	defer x_next_in = {}
	log: X_Log
	sc := x_scope(&log, context.allocator)
	sc.cfg.next = x_next
	sc.s = pol.State{phase = .Idle, initialized = true, attached = true}

	x_next_in = Input{command = .Open, attempt = 7}
	do_next(&sc)
	testing.expect_value(t, x_count(&log, .Source, .Issue, .Rejected), 1)
	testing.expect_value(t, sc.s.request, pol.Action.Wait)

	x_next_in = Input{command = .Close, attempt = 7}
	do_next(&sc)
	testing.expect_value(t, x_count(&log, .Source, .Close, .Rejected), 1)
	testing.expect_value(t, sc.s.request, pol.Action.Wait)

	// The current stamp (zero before the first open) is accepted silently.
	x_next_in = Input{command = .Open, attempt = 0}
	do_next(&sc)
	testing.expect_value(t, sc.s.request, pol.Action.Open)
	testing.expect_value(t, x_count(&log, .Source, .Issue, .Rejected), 1)

	x_next_in = {}
	before := log.n
	do_next(&sc)
	testing.expect_value(t, log.n, before)

	x_next_in = Input{command = .Quit}
	do_next(&sc)
	testing.expect(t, sc.s.quitting)
	testing.expect_value(t, sc.s.quit_source, pol.Quit_Source.Source)
}

@(test)
exec_release_attempt_accumulates_draws :: proc(t: ^testing.T) {
	log: X_Log
	sc := x_scope(&log, context.allocator)
	r := prepare_attempt(&sc, 1)
	testing.expect(t, r.ok)
	sc.attempt.mb.draws = 5
	release_attempt(&sc)
	testing.expect_value(t, sc.report.draws, u64(5))
	testing.expect(t, sc.attempt == nil)
	release_attempt(&sc) // idempotent on an empty scope
	testing.expect_value(t, sc.report.draws, u64(5))

	r = prepare_attempt(&sc, 2)
	testing.expect(t, r.ok)
	sc.attempt.mb.draws = 3
	release_attempt(&sc)
	testing.expect_value(t, sc.report.draws, u64(8))

	r = prepare_attempt(&sc, 3)
	testing.expect(t, r.ok)
	sc.report.draws = max(u64) - 1
	sc.attempt.mb.draws = 5
	release_attempt(&sc)
	testing.expect_value(t, sc.report.draws, max(u64)) // saturates
	testing.expect(t, sc.report.counter_overflow)
}

@(test)
exec_drain_hooks_reports_each_fact_once :: proc(t: ^testing.T) {
	log: X_Log
	sc := x_scope(&log, context.allocator)
	r := prepare_attempt(&sc, 1)
	testing.expect(t, r.ok)
	defer release_attempt(&sc)
	a := sc.attempt
	sc.s = pol.State{phase = .Live, serial = 1, outstanding = 1, initialized = true, attached = true}

	// A fault, a quit and a change, all latched before the turn.
	a.mb.fault = true
	a.mb.fault_code = .Scene
	a.mb.fault_stage = .Input
	a.mb.quit = true
	a.mb.changed = true
	drain_hooks(&sc)
	testing.expect_value(t, sc.report.failures, u64(1))
	testing.expect_value(t, sc.report.first_error.code, Error.Scene)
	testing.expect_value(t, sc.report.first_error.stage, Stage.Input)
	testing.expect_value(t, sc.report.first_terminal.code, Error.None)
	testing.expect_value(t, sc.s.phase, pol.Phase.Closing)
	testing.expect(t, sc.s.quitting)
	testing.expect_value(t, sc.s.quit_source, pol.Quit_Source.Hook)
	testing.expect_value(t, x_count(&log, .Hook, .Input, .Observed), 1)

	// Draining again reports nothing: fault and quit are latched, changed was consumed.
	drain_hooks(&sc)
	testing.expect_value(t, sc.report.failures, u64(1))
	testing.expect_value(t, x_count(&log, .Hook, .Input, .Observed), 1)

	// Facts of a loan that is no longer outstanding are not delivered.
	a.mb.changed = true
	sc.s.outstanding = 0
	drain_hooks(&sc)
	testing.expect_value(t, x_count(&log, .Hook, .Input, .Observed), 1)
	testing.expect(t, a.mb.changed)
}

@(test)
exec_offer_rejected_stale_and_canceled :: proc(t: ^testing.T) {
	log: X_Log
	sc := x_scope(&log, context.allocator)
	sc.s = pol.State{phase = .Idle, initialized = true, attached = true, accepted = 5}

	// Stale revision: admitted data, rejected by the policy.
	stale := loading_snapshot()
	stale.revision = 3
	offer(&sc, &stale)
	testing.expect_value(t, sc.report.rejected_updates, u64(1))
	testing.expect_value(t, sc.report.first_error.code, Error.Revision)
	testing.expect_value(t, sc.report.first_error.stage, Stage.Validate)
	testing.expect_value(t, x_count(&log, .Source, .Validate, .Rejected), 1)
	testing.expect_value(t, sc.s.accepted, u64(5))
	testing.expect_value(t, sc.s.candidate, u64(0))

	// Zero revision and a nil snapshot are rejected and counted as failures.
	zero := loading_snapshot()
	zero.revision = 0
	offer(&sc, &zero)
	offer(&sc, nil)
	testing.expect_value(t, sc.report.rejected_updates, u64(3))
	testing.expect_value(t, sc.report.failures, u64(3))
	testing.expect_value(t, x_count(&log, .Source, .Validate, .Rejected), 3)

	// Invalid content (Ready without a calendar) never reaches the host.
	bad := Snapshot{revision = 9, content = .Ready}
	offer(&sc, &bad)
	testing.expect_value(t, sc.report.rejected_updates, u64(4))
	testing.expect(t, sc.report.first_error.code != .None)
	testing.expect_value(t, sc.s.candidate, u64(0))

	// A quitting scope drops the offer unjudged: canceled, not rejected.
	sc.s.quitting = true
	late := loading_snapshot()
	late.revision = 10
	offer(&sc, &late)
	testing.expect_value(t, sc.report.rejected_updates, u64(4))
	testing.expect_value(t, x_count(&log, .Source, .Validate, .Canceled), 1)
	testing.expect_value(t, sc.s.candidate, u64(0))
}

@(test)
exec_answer_dispositions :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	log: X_Log
	sc := x_scope(&log, mem.tracking_allocator(&track))

	// Nothing to do: wait.
	sc.s = pol.State{phase = .Idle, initialized = true, attached = true}
	testing.expect_value(t, answer(&sc).action, win.Resident_Action.Wait)

	// A due close is answered once.
	sc.s = pol.State{phase = .Closing, close_due = true, serial = 1, outstanding = 1, initialized = true}
	testing.expect_value(t, answer(&sc).action, win.Resident_Action.Close)
	testing.expect_value(t, x_count(&log, .Internal, .Close, .Accepted), 1)
	testing.expect_value(t, answer(&sc).action, win.Resident_Action.Wait)
	testing.expect_value(t, x_count(&log, .Internal, .Close, .Accepted), 1)

	// Quit while an unissued attempt exists: rolled back, then Quit.
	sc.s = pol.State{phase = .Preparing, quitting = true, initialized = true}
	r := prepare_attempt(&sc, 1)
	testing.expect(t, r.ok)
	testing.expect_value(t, answer(&sc).action, win.Resident_Action.Quit)
	testing.expect(t, sc.attempt == nil)
	testing.expect_value(t, sc.report.rollbacks, u64(1))
	testing.expect_value(t, sc.s.phase, pol.Phase.Idle)
	testing.expect_value(t, sc.s.serial, u64(0))

	// A prepared attempt is issued: Open carries the attempt's own host and hooks.
	sc.s = pol.State{phase = .Preparing, prepared = true, accepted = 1, initialized = true}
	r = prepare_attempt(&sc, 1)
	testing.expect(t, r.ok)
	req := answer(&sc)
	testing.expect_value(t, req.action, win.Resident_Action.Open)
	testing.expect(t, sc.attempt != nil && req.user == rawptr(&sc.attempt.host))
	testing.expect_value(t, req.config.title, WINDOW_TITLE)
	testing.expect(t, req.config.activate)
	testing.expect_value(t, sc.s.serial, u64(1))
	testing.expect_value(t, sc.s.outstanding, u64(1))
	testing.expect_value(t, sc.report.opens, u64(1))
	testing.expect_value(t, x_count(&log, .Internal, .Issue, .Accepted), 1)
	release_attempt(&sc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
exec_window_allocation_failure_retires_only_this_attempt :: proc(t: ^testing.T) {
	log: X_Log
	sc := x_scope(&log, context.allocator)
	sc.s = pol.State{phase = .Live, serial = 1, outstanding = 1, initialized = true, attached = true}
	handle_ended(&sc, win.Resident_Event{phase = .Ended, attempt = 1, result = win.Result{failure = .Allocation}})
	testing.expect_value(t, sc.report.ended, u64(1))
	testing.expect_value(t, sc.report.first_error.code, Error.Window)
	testing.expect_value(t, sc.report.first_error.window.failure, win.Failure.Allocation)
	testing.expect_value(t, sc.report.first_terminal.code, Error.None)
	testing.expect_value(t, sc.s.phase, pol.Phase.Retired)
	testing.expect_value(t, sc.s.terminal, pol.Fault.None)
	begin_idle(&sc, 1)
	testing.expect_value(t, sc.report.releases, u64(1))
	testing.expect_value(t, sc.report.opens, u64(0))
	testing.expect_value(t, sc.s.serial, u64(1))
}

@(test)
exec_stalled_window_is_recoverable :: proc(t: ^testing.T) {
	log: X_Log
	sc := x_scope(&log, context.allocator)
	sc.s = pol.State{phase = .Live, serial = 1, outstanding = 1, initialized = true, attached = true}
	handle_ended(&sc, win.Resident_Event{phase = .Ended, attempt = 1, result = win.Result{failure = .Stalled}})
	testing.expect_value(t, sc.report.ended, u64(1))
	testing.expect_value(t, sc.report.first_error.code, Error.Window)
	testing.expect_value(t, sc.report.first_error.window.failure, win.Failure.Stalled)
	testing.expect_value(t, sc.report.first_terminal.code, Error.None)
	testing.expect_value(t, sc.s.phase, pol.Phase.Retired)
	testing.expect_value(t, sc.s.terminal, pol.Fault.None)
	begin_idle(&sc, 1)
	testing.expect_value(t, sc.report.releases, u64(1))
	testing.expect_value(t, sc.report.opens, u64(0))
	testing.expect_value(t, sc.s.serial, u64(1))
}

@(test)
exec_handle_ended_guards_stale_boundaries :: proc(t: ^testing.T) {
	log: X_Log
	sc := x_scope(&log, context.allocator)
	live := pol.State{phase = .Live, serial = 1, outstanding = 1, initialized = true, attached = true}
	sc.s = live

	// A stale stamp is a protocol fault: it neither retires nor overwrites Ended facts.
	stale := win.Resident_Event{phase = .Ended, attempt = 2, result = win.Result{failure = .Renderer}}
	handle_ended(&sc, stale)
	testing.expect_value(t, sc.report.ended, u64(0))
	testing.expect(t, !sc.report.has_ended)
	testing.expect_value(t, sc.report.last_ended.failure, win.Failure.None)
	testing.expect_value(t, sc.s.terminal, pol.Fault.Protocol)
	testing.expect_value(t, sc.report.first_terminal.code, Error.Protocol)
	testing.expect_value(t, x_count(&log, .Driver, .Ended, .Failed), 1)
	testing.expect_value(t, x_count(&log, .Driver, .Ended, .Observed), 0)

	// The matching stamp retires once and retains the real result.
	log = {}
	sc = x_scope(&log, context.allocator)
	sc.s = live
	good := win.Resident_Event{phase = .Ended, attempt = 1, result = win.Result{failure = .Renderer}}
	handle_ended(&sc, good)
	testing.expect_value(t, sc.report.ended, u64(1))
	testing.expect(t, sc.report.has_ended)
	testing.expect_value(t, sc.report.last_ended.failure, win.Failure.Renderer)
	testing.expect_value(t, sc.s.phase, pol.Phase.Retired)
	testing.expect_value(t, sc.report.first_error.code, Error.Window)
	testing.expect_value(t, sc.report.first_terminal.code, Error.None) // an attempt failure is recoverable
	testing.expect_value(t, x_count(&log, .Driver, .Ended, .Observed), 1)

	// A duplicate Ended finds no outstanding loan and cannot overwrite the retained one.
	dup := win.Resident_Event{phase = .Ended, attempt = 1, result = win.Result{failure = .Gpu}}
	handle_ended(&sc, dup)
	testing.expect_value(t, sc.report.ended, u64(1))
	testing.expect_value(t, sc.report.last_ended.failure, win.Failure.Renderer)
	testing.expect_value(t, sc.s.terminal, pol.Fault.Protocol)
}

@(test)
exec_begin_idle_releases_once_and_saves_idle :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	log: X_Log
	sc := x_scope(&log, mem.tracking_allocator(&track))
	r := prepare_attempt(&sc, 1)
	testing.expect(t, r.ok)
	sc.s = pol.State{phase = .Retired, serial = 1, ended = 1, initialized = true, attached = true}

	begin_idle(&sc, 1)
	testing.expect_value(t, sc.report.releases, u64(1))
	testing.expect_value(t, sc.s.released, u64(1))
	testing.expect_value(t, sc.s.phase, pol.Phase.Idle)
	testing.expect(t, sc.s.poll_due) // the saved Idle boundary began exactly one turn
	testing.expect(t, sc.attempt == nil)
	testing.expect_value(t, x_count(&log, .Internal, .Release, .Accepted), 1)

	// A later Idle only begins a turn: nothing is released again.
	begin_idle(&sc, 1)
	testing.expect_value(t, sc.report.releases, u64(1))
	testing.expect_value(t, sc.s.released, u64(1))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private = "file")
x_noop_action :: proc(i: tm.Intent, user: rawptr) {}

@(test)
run_refuses_scope_and_host_allocations :: proc(t: ^testing.T) {
	snap := loading_snapshot()
	// Count the allocations that precede the Scope so the refusal targets are exact and
	// the run never proceeds to a native call.
	probe := Refusing{inner = context.allocator}
	testing.expect_value(t, admit(&snap, mem.Allocator{procedure = refusing_proc, data = &probe}), Error.None)
	base := probe.count

	for k in 1 ..= 2 { // 1: the Scope, 2: the tray host
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ref := Refusing{inner = mem.tracking_allocator(&track), fail_at = base + k}
		cfg := Config {
			instance  = 1,
			initial   = &snap,
			action    = x_noop_action,
			allocator = mem.Allocator{procedure = refusing_proc, data = &ref},
		}
		rep := run(cfg)
		testing.expectf(t, ref.refused == 1, "k=%d: refused %d allocations", k, ref.refused)
		testing.expect_value(t, rep.severity, Severity.Fatal)
		testing.expect_value(t, rep.first_error.code, Error.Allocation)
		testing.expect_value(t, rep.first_error.stage, Stage.Allocate)
		testing.expect_value(t, rep.first_terminal.code, Error.Allocation)
		testing.expect_value(t, rep.pumps, u64(0))
		testing.expect_value(t, rep.attaches, u64(0))
		testing.expect_value(t, sync.atomic_load(&g_active), u32(0))
		testing.expect(t, test_scope == nil)
		testing.expectf(t, len(track.allocation_map) == 0, "k=%d: %d leaked blocks", k, len(track.allocation_map))
		testing.expectf(t, len(track.bad_free_array) == 0, "k=%d: bad frees", k)
		mem.tracking_allocator_destroy(&track)
	}
}
