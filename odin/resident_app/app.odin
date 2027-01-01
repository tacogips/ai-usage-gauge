#+build darwin
package resident_app

// Resident driver: one main-thread accessory scope, one status item, one bounded pump
// per ordinary turn. All decisions are made by policy.step; this file executes each
// authorized effect once and feeds its real outcome back. See ownership.md.

import "core:mem"
import "core:sync"
import "core:time"
import po "../dashboard_scene/panel_order"
import ds "../dashboard_scene"
import pol "policy"
import th "../tray_host"
import si "gekko:status_item"
import win "gekko:window"

@(private = "package")
g_active: u32

@(private = "package")
MAX_EFFECT_DEPTH :: 4

@(private = "package")
Scope :: struct {
	system: System_Scope,
	panel_order: po.Order, // Last committed drop survives dashboard close and reopen.
	filter_state: Filter_State, // Last committed filter state survives close, reopen, and restart.
	view_state: View_State, // Saved provider and collapsed panels, user actions only.
	closed_attempt: u64,
	cfg:           Config,
	allocator:     mem.Allocator,
	s:             pol.State,
	host:          ^th.Host,
	accepted:      Snapshot, // top-level copy; nested data stays borrowed from the caller
	have_accepted: bool,
	attempt:       ^Attempt,
	report:        Report,
	panel_cur:     Settings_Panel,
	have_panel:    bool,
	// At most one admitted source built for the accepted revision, kept until the
	// scene adopts it (apply_content), a newer revision supersedes it or the
	// scope closes. Owned with `allocator`; release with ds.source_destroy.
	admitted_source:     ds.Source_Data,
	has_admitted_source: bool,
	admitted_revision:  u64,
	// Longest idle sleep the last `next` turn allowed; 0 unless phase is Idle.
	next_idle_timeout_ms: u32,
	// Dashboard refresh spinner animation state (zero CPU when idle).
	spin_step:              u8,
	spin_last:              time.Tick,
	refresh_feedback_until: time.Tick,
}

// Releases an unconsumed admitted source.
@(private = "package")
drop_admitted_source :: proc(sc: ^Scope) {
	if sc.has_admitted_source {
		ds.source_destroy(&sc.admitted_source)
	}
	sc.admitted_source = {}
	sc.has_admitted_source = false
	sc.admitted_revision = 0
}

// Pump sleep for one ordinary turn. Idle and Live drivers (when no worker,
// command, replacement or pending settings GPU submission needs 16 ms turns)
// may sleep longer, bounded by Gekko's maximum; AppKit events wake the pump
// immediately.
@(private = "package")
pump_timeout :: proc(phase: Phase, idle_timeout_ms: u32) -> u32 {
	if (phase != .Idle && phase != .Live) || idle_timeout_ms <= u32(PUMP_TIMEOUT_MS) {
		return u32(PUMP_TIMEOUT_MS)
	}
	return min(idle_timeout_ms, u32(MAX_IDLE_PUMP_TIMEOUT_MS))
}

// Grouping the next Ready admission should be built for: the live dashboard's
// own grouping, else the snapshot's opening default.
@(private = "package")
admission_grouping :: proc(sc: ^Scope, snap: ^Snapshot) -> ds.Grouping {
	if a := sc.attempt; a != nil && a.scene_ready && sc.s.phase == .Live {
		return a.grouping
	}
	if snap != nil {
		return snap.source.grouping
	}
	return .Agents
}

// ---- reporting ---------------------------------------------------------------------

@(private = "package")
inc :: proc(sc: ^Scope, p: ^u64) {
	if p^ == max(u64) {
		sc.report.counter_overflow = true
		return
	}
	p^ += 1
}

@(private = "file")
fail :: proc(sc: ^Scope, f: Failure, fatal: bool) {
	inc(sc, &sc.report.failures)
	if sc.report.first_error.code == .None {
		sc.report.first_error = f
	}
	if fatal && sc.report.first_terminal.code == .None {
		sc.report.first_terminal = f
	}
}

// True when the policy newly latched a terminal fault since `before` was sampled.
// Whether a fault is terminal is a policy fact, never inferred from the fault name.
@(private = "file")
became_terminal :: proc(sc: ^Scope, before: pol.Fault) -> bool {
	return before == .None && sc.s.terminal != .None
}

@(private = "file")
view_of :: proc(sc: ^Scope) -> View {
	if a := sc.attempt; a != nil && a.scene_ready && sc.s.phase == .Live && !a.mb.closed {
		st := ds.observe(&a.sc).state
		if st.status == .Ready {
			sc.filter_state = Filter_State{
				valid          = true,
				// The user's choice, not an Agents fallback.
				grouping       = a.user_grouping,
				range         = u8(st.range),
				granularity    = a.granularity,
				sidebar_folded = st.sidebar_folded,
			}
		}
	}
	v := View {
		system_panel_wanted = system_panel_wanted(sc),
		panel_order       = sc.panel_order,
		filter_state      = sc.filter_state,
		view_state        = sc.view_state,
		closed_attempt    = sc.closed_attempt,
		phase             = sc.s.phase,
		attempt           = sc.s.serial,
		accepted_revision = sc.s.accepted,
		applied_revision  = sc.s.applied,
		pending_open      = sc.s.pending_open,
		quitting          = sc.s.quitting,
	}
	if a := sc.attempt; a != nil {
		v.draw_sequence = a.mb.last_draw
		if sc.s.phase == .Live && a.win != nil && !a.mb.closed {
			v.gpu = win.gpu_snapshot(a.win)
			v.gpu_valid = true
		}
	}
	return v
}

@(private = "file")
emit :: proc(sc: ^Scope, origin: Origin, stage: Stage, disp: Disposition, ev: Event = {}) {
	if sc.cfg.observe == nil {
		return
	}
	e := ev
	e.view = view_of(sc)
	e.origin = origin
	e.stage = stage
	e.disposition = disp
	if a := sc.attempt; a != nil {
		e.init_calls = a.mb.init_calls
		e.accepted_inits = a.mb.init_accepted
		e.draw_calls = a.mb.draws
		e.close_calls = a.mb.close_calls
	}
	sc.cfg.observe(e, sc.cfg.user)
}

@(private = "package")
feed :: proc(sc: ^Scope, in_: pol.Input) -> pol.Effects {
	e: pol.Effects
	sc.s, e = pol.step(sc.s, in_)
	return e
}

@(private = "file")
disp :: proc(ok: bool) -> Disposition {
	if ok {
		return .Accepted
	}
	return .Failed
}

@(private = "file")
fault_if :: proc(bad: bool) -> pol.Fault {
	if bad {
		return .Terminal
	}
	return .None
}

@(private = "file")
fault_error :: proc(f: pol.Fault) -> Error {
	switch f {
	case .Exhausted:
		return .Exhaustion
	case .Protocol, .Terminal, .Input, .Publish, .Attempt:
		return .Protocol
	case .Cleanup:
		return .Cleanup
	case .None:
		return .None
	}
	return .Protocol
}

// ---- effects -------------------------------------------------------------------------

@(private = "file")
host_failure :: proc(sc: ^Scope, stage: Stage, rep: th.Report) -> Failure {
	return Failure{code = .Host, stage = stage, attempt = sc.s.serial, revision = sc.s.accepted, status = rep.si_result, host = rep}
}

@(private = "package")
drain_hooks :: proc(sc: ^Scope) {
	a := sc.attempt
	if a == nil || sc.s.outstanding != a.serial {
		return
	}
	drain_group(a)
	mb := &a.mb
	fault := mb.fault && !mb.fault_reported
	quit := mb.quit && !mb.quit_reported
	changed := mb.changed
	if !fault && !quit && !changed {
		return
	}
	mb.fault_reported = mb.fault_reported || fault
	mb.quit_reported = mb.quit_reported || quit
	mb.changed = false
	if fault {
		fail(sc, Failure{code = mb.fault_code, stage = mb.fault_stage, attempt = a.serial, scene = mb.fault_scene, reject = mb.fault_reject, paint = mb.fault_paint}, false)
	}
	in_ := pol.Input{op = .Hook, attempt = a.serial, quit = quit, changed = changed}
	if fault {
		in_.fault = .Attempt
	}
	e := feed(sc, in_)
	emit(sc, .Hook, .Input, .Observed)
	if e.display && a.win != nil {
		win.request_display(a.win)
	}
}

@(private = "file")
do_update :: proc(sc: ^Scope, snap: ^Snapshot, toggle: bool, built: ^ds.Source_Data, has_built: bool) {
	in_ := system_tray_input(sc, snap, toggle)
	rep := th.update(sc.host, &in_)
	before := sc.s.terminal
	e := feed(sc, pol.Input {
		op        = .Update,
		host      = host_class(rep),
		committed = rep.model_accepted,
		toggle    = toggle,
		behind    = rep.phase == .Behind,
	})
	if rep.model_accepted {
		sc.system.submitted = in_.system
		sc.accepted = snap^
		sc.have_accepted = true
		// The accepted revision changed: any earlier retained source is stale.
		drop_admitted_source(sc)
		if has_built {
			sc.admitted_source = built^
			sc.has_admitted_source = true
			sc.admitted_revision = snap.revision
			built^ = {}
		}
		inc(sc, &sc.report.accepted_updates)
		emit(sc, .Source, .Update, .Accepted, Event{has_host = true, host = rep})
	} else {
		// A refused offer never disturbs the accepted revision's retained source.
		if has_built {
			ds.source_destroy(built)
		}
		inc(sc, &sc.report.rejected_updates)
		emit(sc, .Source, .Update, .Rejected, Event{has_host = true, host = rep})
	}
	if e.fault != .None {
		fail(sc, host_failure(sc, .Update, rep), became_terminal(sc, before))
	}
}

@(private = "package")
do_correct :: proc(sc: ^Scope, toggle: bool, depth: int) {
	in_ := system_tray_input(sc, &sc.accepted, toggle)
	rep := th.update(sc.host, &in_)
	if rep.model_accepted { sc.system.submitted = in_.system }
	before := sc.s.terminal
	e := feed(sc, pol.Input {
		op        = .Correct,
		host      = host_class(rep),
		committed = rep.model_accepted,
		toggle    = toggle,
		behind    = rep.phase == .Behind,
	})
	emit(sc, .Native_Host, .Correct, disp(rep.model_accepted), Event{has_host = true, host = rep})
	if e.fault != .None {
		fail(sc, host_failure(sc, .Correct, rep), became_terminal(sc, before))
	}
	handle(sc, e, depth + 1)
}

@(private = "file")
do_resync :: proc(sc: ^Scope, depth: int) {
	rep := th.resync(sc.host)
	before := sc.s.terminal
	e := feed(sc, pol.Input{op = .Resync, ok = rep.outcome == .Ok, behind = rep.phase == .Behind})
	emit(sc, .Native_Host, .Resync, disp(rep.outcome == .Ok), Event{has_host = true, host = rep})
	if e.fault != .None {
		fail(sc, host_failure(sc, .Resync, rep), became_terminal(sc, before))
	}
	handle(sc, e, depth + 1)
}

@(private = "file")
do_apply :: proc(sc: ^Scope, depth: int) {
	a := sc.attempt
	if a == nil {
		return
	}
	err := apply_content(a, &sc.accepted, sc.allocator)
	e := feed(sc, pol.Input{op = .Applied, ok = err == .None, changed = true})
	emit(sc, .Internal, .Apply, disp(err == .None))
	if err != .None {
		fail(sc, Failure{code = .Scene, stage = .Apply, attempt = a.serial, revision = sc.accepted.revision, scene = err}, false)
		if a.win != nil {
			win.request_close(a.win)
		}
	}
	if e.display && a.win != nil {
		win.request_display(a.win)
	}
	// Applied owns the correction or resync that follows the live outcome. A failed
	// application has already forced the desired toggle to false.
	handle(sc, e, depth + 1)
}

@(private = "package")
do_prepare :: proc(sc: ^Scope, depth: int) {
	r := prepare_attempt(sc, sc.s.serial + 1)
	e := feed(sc, pol.Input{op = .Prepared, ok = r.ok})
	if !r.ok {
		// handle() owns the single rollback count for e.rollback.
		fail(sc, Failure{code = r.code, stage = .Prepare, attempt = sc.s.serial + 1, revision = sc.accepted.revision, scene = r.scene, paint = r.paint}, false)
		emit(sc, .Internal, .Prepare, .Failed)
	} else {
		emit(sc, .Internal, .Prepare, .Accepted)
	}
	handle(sc, e, depth + 1)
}

// Executes the authorized effects in the fixed order: rollback, prepare, apply,
// authoritative correction, then resync.
@(private = "package")
handle :: proc(sc: ^Scope, e: pol.Effects, depth: int) {
	if depth > MAX_EFFECT_DEPTH {
		fail(sc, Failure{code = .Protocol, stage = .Protocol}, true)
		return
	}
	if e.rollback {
		release_attempt(sc)
		inc(sc, &sc.report.rollbacks)
	}
	if e.prepare {
		do_prepare(sc, depth)
	}
	if e.apply {
		do_apply(sc, depth)
	}
	if e.correct {
		do_correct(sc, e.toggle, depth)
	}
	if e.resync {
		do_resync(sc, depth)
	}
	if e.coalesced {
		emit(sc, .Source, .Issue, .Coalesced)
	}
	if e.canceled {
		emit(sc, .Source, .Issue, .Canceled)
	}
	if e.fault == .Exhausted || e.fault == .Protocol {
		fail(sc, Failure{code = fault_error(e.fault), stage = .Protocol, attempt = sc.s.serial}, true)
	}
}

@(private = "package")
do_poll :: proc(sc: ^Scope) {
	do_poll_report(sc, th.poll_one(sc.host))
}

@(private = "package")
do_poll_report :: proc(sc: ^Scope, rep: th.Report) {
	inc(sc, &sc.report.polls)
	if rep.overflow_observed && rep.overflow {
		inc(sc, &sc.report.overflows)
	}
	before := sc.s.terminal
	e := feed(sc, pol.Input {
		op        = .Poll,
		host      = host_class(rep),
		consumed  = rep.event_consumed,
		committed = rep.model_accepted,
		behind    = rep.phase == .Behind,
		intent    = policy_intent(rep.intent),
	})
	if rep.event_consumed && rep.outcome != .Ok {
		inc(sc, &sc.report.drops)
	}
	emit(sc, .Native_Host, .Poll, .Observed, Event{has_host = true, host = rep, intent = rep.intent})
	if e.fault != .None {
		fail(sc, host_failure(sc, .Poll, rep), became_terminal(sc, before))
	}
	if e.notify {
		inc(sc, &sc.report.intents)
		// Open is coalesced by policy for an already live attempt, and Settings
		// opens on it. Front only that window, never a closing or newly queued replacement.
		// OpenSettings leaves the request untouched (Wait on an ordinary Live
		// turn), so it fronts the window unless a close or quit is pending.
		wants_front := (e.intent.kind == .OpenDashboard && sc.s.request == .Open) ||
		               (e.intent.kind == .OpenSettings && sc.s.request != .Close && sc.s.request != .Quit)
		if wants_front && sc.s.phase == .Live &&
		   !sc.s.quitting && sc.attempt != nil && !sc.attempt.mb.closed && !sc.attempt.mb.fault {
			_ = win.request_focus(sc.attempt.win)
			activate_front(sc.attempt.win)
		}
		if external_intent(e.intent.kind) && sc.cfg.action != nil {
			sc.cfg.action(tray_intent(e.intent), sc.cfg.user)
			emit(sc, .Internal, .Action, .Accepted, Event{intent = tray_intent(e.intent)})
		}
	}
}

@(private = "package")
offer :: proc(sc: ^Scope, snap: ^Snapshot) {
	built, has_built, err := admit_source(snap, admission_grouping(sc, snap), sc.allocator)
	e := feed(sc, pol.Input{op = .Offer, revision = snap.revision if snap != nil else 0, ok = err == .None})
	if e.canceled || e.rejected || !e.update {
		// Nothing adopts this candidate.
		if has_built {
			ds.source_destroy(&built)
		}
	}
	if e.canceled {
		// Quitting: the offer is dropped without being judged.
		emit(sc, .Source, .Validate, .Canceled)
		return
	}
	if e.rejected {
		inc(sc, &sc.report.rejected_updates)
		f := Failure {
			code     = err if err != Error.None else Error.Revision,
			stage    = .Validate,
			attempt  = sc.s.serial,
			revision = snap.revision if snap != nil else 0,
		}
		fail(sc, f, false)
		emit(sc, .Source, .Validate, .Rejected, Event{failure = f})
		return
	}
	if e.update {
		do_update(sc, snap, e.toggle, &built, has_built)
	}
}

@(private = "package")
drain_panel_keys :: proc(sc: ^Scope, v: ^View) {
	// Drain the attempt mailbox exactly once, on the ordinary next turn.
	a := sc.attempt
	if a == nil { return }
	_ = settings_submitted(a)
 drain_settings_ax(a)
	mb := &a.mb
	if sc.s.phase == .Live && !sc.s.quitting && !mb.closed && !mb.fault && panel_active_now(a) {
		for key in mb.panel_keys[:mb.panel_key_count] {
            if key.attempt == a.serial && key.geometry == a.settings_geometry && key.epoch == a.panel.interaction_epoch && key.usage_open == a.panel.usage_open {
                v.panel_keys[v.panel_key_count] = key
                v.panel_key_count += 1
            }
        }
		v.panel_overflow = mb.panel_overflow
	}
	if sc.s.phase == .Live && !sc.s.quitting && !mb.closed && !mb.fault && !panel_active_now(a) {
		drain_group(a)
		v.toolbar = mb.toolbar
		v.period_days = mb.period_days
	}
	mb.toolbar = .None
	mb.period_days = 0
	mb.panel_keys = {}
	mb.panel_key_count = 0
	mb.panel_overflow = false
}

@(private = "package")
panel_changed :: proc(a_in, b_in: Settings_Panel) -> bool {
	a, b := a_in, b_in
	if a.system_mask != b.system_mask || a.interaction_epoch != b.interaction_epoch || a.usage_focus != b.usage_focus ||
	   a.usage != b.usage || a.usage_open != b.usage_open || a.active != b.active || a.focus != b.focus || a.configured_mask != b.configured_mask ||
	   a.budget_blank != b.budget_blank ||
	   a.show_cost != b.show_cost || a.sources_available != b.sources_available || a.refresh_secs != b.refresh_secs || a.login != b.login ||
	   a.refresh_default != b.refresh_default || a.refresh_min != b.refresh_min || a.refresh_max != b.refresh_max ||
	   a.cycle_weekly != b.cycle_weekly || a.custom_cycle_hours != b.custom_cycle_hours || a.enabled_mask != b.enabled_mask ||
	   a.fetch_disabled_mask != b.fetch_disabled_mask || a.scan_controls_hidden != b.scan_controls_hidden ||
	   a.in_flight != b.in_flight {
		return true
	}
	if panel_text(a.budget_text[:], a.budget_len) != panel_text(b.budget_text[:], b.budget_len) ||
	   panel_text(a.interval_text[:], a.interval_len) != panel_text(b.interval_text[:], b.interval_len) ||
	   panel_text(a.error[:], a.error_len) != panel_text(b.error[:], b.error_len) ||
	   panel_text(a.feedback[:], a.feedback_len) != panel_text(b.feedback[:], b.feedback_len) { return true }
	return false
}

// True when the panels differ in anything besides the in_flight flag.
@(private = "file")
panel_changed_except_flight :: proc(a, b: Settings_Panel) -> bool {
	x := b
	x.in_flight = a.in_flight
	return panel_changed(a, x)
}

@(private = "package")
do_next :: proc(sc: ^Scope) {
	if sc.cfg.next == nil {
		return
	}
	v := view_of(sc)
	drain_panel_keys(sc, &v)
	sc.closed_attempt = 0
	in_ := sc.cfg.next(v, sc.cfg.user)
	system_take_input(sc, &in_)
	sc.next_idle_timeout_ms = 0
	if (sc.s.phase == .Idle || sc.s.phase == .Live) && in_.command == .None && in_.replacement == nil {
		settings_pending := sc.attempt != nil && sc.attempt.settings_candidate.sequence != 0
		if !settings_pending {
			sc.next_idle_timeout_ms = in_.idle_timeout_ms
		}
	}
	if in_.panel_present {
		changed := !sc.have_panel || panel_changed(sc.panel_cur, in_.panel)
		sc.panel_cur = in_.panel
		sc.have_panel = true
		if a := sc.attempt; a != nil {
			// An in_flight flip alone is invisible while Settings is inactive.
			was := panel_changed(a.panel, in_.panel) || !a.panel_present
			quiet := was && a.panel_present && !a.panel.active && !in_.panel.active && !panel_changed_except_flight(a.panel, in_.panel)
			if was && !quiet { a.settings_dirty = true }
			if was && !quiet {
                invalidate_settings_ax(a)
				a.usage_pressed = 0
				a.tool_pressed = .None
				a.settings_pressed = .None
				a.settings_visible = false
				a.settings_candidate = {}
				a.mb.panel_keys = {}
				a.mb.panel_key_count = 0
				a.mb.panel_overflow = false
			}
			a.panel = in_.panel
			a.panel_present = true
			// Finding 4: request display on settings changes only in the
			// gated live state.
			if (changed || was) && !quiet && sc.s.phase == .Live && a.win != nil && !a.mb.closed && !sc.s.quitting {
				win.request_display(a.win)
			}
		}
	}
	switch in_.command {
	case .None:
	case .Open:
		if e := feed(sc, pol.Input{op = .Source, command = .Open, attempt = in_.attempt}); e.rejected {
			emit(sc, .Source, .Issue, .Rejected)
		}
	case .Close:
		if e := feed(sc, pol.Input{op = .Source, command = .Close, attempt = in_.attempt}); e.rejected {
			emit(sc, .Source, .Close, .Rejected)
		}
	case .Quit:
		feed(sc, pol.Input{op = .Source, command = .Quit})
	}
	if in_.replacement != nil {
		offer(sc, in_.replacement)
	}
}

@(private = "package")
answer :: proc(sc: ^Scope) -> win.Resident_Request {
	e := feed(sc, pol.Input{op = .Reply})
	if e.rollback {
		release_attempt(sc)
		inc(sc, &sc.report.rollbacks)
	}
	switch e.reply {
	case .Open:
		a := sc.attempt
		inc(sc, &sc.report.opens)
		emit(sc, .Internal, .Issue, .Accepted)
		return win.Resident_Request {
			action = .Open,
			config = win.Config{title = WINDOW_TITLE, width = WINDOW_WIDTH, height = WINDOW_HEIGHT, activate = true, key_mode = .Normal, appearance = dashboard_request()},
			hooks = attempt_hooks(),
			user = &a.host,
		}
	case .Close:
		emit(sc, .Internal, .Close, .Accepted)
		return win.Resident_Request{action = .Close}
	case .Quit:
		return win.Resident_Request{action = .Quit}
	case .Wait:
	}
	return win.Resident_Request{action = .Wait}
}

@(private = "file")
classify :: proc(r: win.Result) -> pol.Fault {
	switch r.failure {
	case .None:
		return .None
	case .Bad_Config, .Not_Main_Thread, .Nested_Run:
		return .Terminal
	case .Allocation, .Renderer, .Block, .Class, .Window, .View, .Delegate, .Tracking, .Timer, .Wake, .Init_Rejected, .Front, .Metrics, .Draw_Rejected, .Frame_Contract, .Command_Buffer, .Submission, .Gpu, .Drain_Timeout, .Loop_Exited, .Stalled:
		return .Attempt
	}
	return .Attempt
}

@(private = "package")
handle_ended :: proc(sc: ^Scope, ev: win.Resident_Event) {
	// Earlier startup, draw and close facts precede the classification of Ended.
	drain_hooks(sc)
	r := ev.result
	fault := classify(r)
	e := feed(sc, pol.Input{op = .Ended, attempt = ev.attempt, fault = fault})
	if !e.retire {
		// An impossible Ended is a protocol fault, never a retirement: it must not
		// overwrite the retained last Ended or count as one.
		emit(sc, .Driver, .Ended, .Failed, Event{has_result = true, result = r})
		handle(sc, e, 0)
		return
	}
	sc.report.last_ended = r
	sc.report.has_ended = true
	inc(sc, &sc.report.ended)
	if r.failure != .None {
		fail(sc, Failure{code = .Window, stage = .Ended, attempt = ev.attempt, window = r}, fault == .Terminal)
	}
	emit(sc, .Driver, .Ended, .Observed, Event{has_result = true, result = r})
	handle(sc, e, 0)
}

@(private = "package")
begin_idle :: proc(sc: ^Scope, attempt: u64) {
	e := feed(sc, pol.Input{op = .Idle, attempt = attempt})
	if e.release {
		release_attempt(sc)
		inc(sc, &sc.report.releases)
		emit(sc, .Internal, .Release, .Accepted)
		feed(sc, pol.Input{op = .Released, attempt = e.serial})
		// The saved Idle boundary is applied once after the release acknowledgment.
		feed(sc, pol.Input{op = .Idle, attempt = attempt})
	}
	handle(sc, e, 0)
}

@(private = "file")
dashboard_spinner_active :: proc(sc: ^Scope) -> bool {
	if sc == nil || sc.s.phase != .Live || sc.attempt == nil || !sc.attempt.scene_ready || panel_active_now(sc.attempt) {
		return false
	}
	if sc.have_accepted && sc.accepted.tray.refreshing {
		return true
	}
	if sc.refresh_feedback_until._nsec != 0 {
		if time.tick_diff(time.tick_now(), sc.refresh_feedback_until) > 0 {
			return true
		}
		sc.refresh_feedback_until = {}
	}
	return false
}

@(private = "file")
sync_dashboard_spinner :: proc(sc: ^Scope) {
	if sc == nil || sc.s.phase != .Live || sc.attempt == nil || !sc.attempt.scene_ready || sc.attempt.mb.closed || sc.attempt.mb.fault || panel_active_now(sc.attempt) {
		return
	}
	active := dashboard_spinner_active(sc)
	if active {
		now := time.tick_now()
		if sc.spin_last._nsec == 0 || time.tick_since(sc.spin_last) >= 80 * time.Millisecond {
			sc.spin_step = (sc.spin_step + 1) % 8
			sc.spin_last = now
		}
	} else {
		sc.spin_last = {}
	}
	if ds.set_refreshing(&sc.attempt.sc, active, sc.spin_step) && sc.attempt.win != nil {
		win.request_display(sc.attempt.win)
	}
}

@(private = "package")
ordinary_turn :: proc(sc: ^Scope) -> win.Resident_Request {
	// Flush earlier startup, draw and close records before any latched stop is acted on.
	drain_hooks(sc)
	if !sc.s.quitting {
		idle_ms := u32(0) if dashboard_spinner_active(sc) else sc.next_idle_timeout_ms
		status, res := si.pump_once(int(pump_timeout(sc.s.phase, idle_ms)))
		inc(sc, &sc.report.pumps)
		// Hook facts from the pump are delivered in order before the pump result.
		drain_hooks(sc)
		e := feed(sc, pol.Input{op = .Pump, ok = res == .Ok, fault = fault_if(res != .Ok)})
		emit(sc, .Native_Host, .Pump, Disposition.Observed if res == .Ok else Disposition.Failed, Event{has_pump = true, pump = status, status = res})
		if res != .Ok {
			fail(sc, Failure{code = .Accessory, stage = .Pump, attempt = sc.s.serial, status = res}, true)
		}
		if e.poll {
			do_poll(sc)
		}
	}
	if !sc.s.quitting {
		if a := sc.attempt; a != nil { _ = settings_submitted(a) }
		do_next(sc)
	}
	e := feed(sc, pol.Input{op = .Decide})
	handle(sc, e, 0)
	if !sc.s.quitting {
		sync_dashboard_spinner(sc)
		sync_system(sc)
	}
	return answer(sc)
}

@(private = "file")
turn :: proc(ev: win.Resident_Event, user: rawptr) -> win.Resident_Request {
	sc := (^Scope)(user)
	inc(sc, &sc.report.turns)
	switch ev.phase {
	case .Ended:
		handle_ended(sc, ev)
		return answer(sc)
	case .Idle:
		begin_idle(sc, ev.attempt)
	case .Live:
		was_live := sc.s.phase == .Live
		handle(sc, feed(sc, pol.Input{op = .Live, attempt = ev.attempt}), 0)
		if !was_live && sc.s.phase == .Live && !sc.s.quitting && sc.attempt != nil && !sc.attempt.mb.closed && !sc.attempt.mb.fault {
			activate_front(sc.attempt.win)
		}
	case .Draining:
		handle(sc, feed(sc, pol.Input{op = .Draining, attempt = ev.attempt}), 0)
	}
	return ordinary_turn(sc)
}

// ---- run -----------------------------------------------------------------------------

@(private = "package")
finalize :: proc(sc: ^Scope) -> Report {
	r := sc.report
	r.serial = sc.s.serial
	r.released = sc.s.released
	r.quit_source = sc.s.quit_source
	if sc.s.terminal != .None && r.first_terminal.code == .None {
		r.first_terminal = Failure{code = fault_error(sc.s.terminal), stage = .Protocol}
	}
	if sc.s.first != .None && r.first_error.code == .None {
		r.first_error = Failure{code = fault_error(sc.s.first), stage = .Protocol}
	}
	r.cleanup_complete = sc.s.phase == .Done && sc.s.clean
	switch {
	case !r.cleanup_complete:
		r.severity = .Incomplete
	case sc.s.terminal != .None:
		r.severity = .Fatal
	case sc.s.first != .None || r.first_error.code != .None:
		r.severity = .Recovered
	case:
		r.severity = .Clean
	}
	return r
}

@(private = "package")
close_scope :: proc(sc: ^Scope, r: win.Result, driver_ran: bool) -> Report {
	ok := !driver_ran || r.failure == .None || (sc.report.has_ended && r.failure == sc.report.last_ended.failure)
	in_ := pol.Input{op = .Return, ok = ok}
	if !ok {
		in_.fault = .Terminal
		fail(sc, Failure{code = .Window, stage = .Return, window = r}, true)
	}
	e := feed(sc, in_)
	for _ in 0 ..< 8 {
		if sc.s.phase == .Done {
			break
		}
		if e.release {
			release_attempt(sc)
			inc(sc, &sc.report.releases)
			e = feed(sc, pol.Input{op = .Released, attempt = e.serial})
			continue
		}
		if e.rollback {
			release_attempt(sc)
			inc(sc, &sc.report.rollbacks)
		}
		if e.invalidate {
			rep := th.invalidate(sc.host)
			sc.report.cleanup = rep
			sc.report.cleanup_attempted = true
			if rep.detach_attempted {
				inc(sc, &sc.report.detach_attempts)
			}
			good := rep.cleanup_complete && rep.phase == .Zero && !rep.has_installed
			e = feed(sc, pol.Input{op = .Invalidated, ok = good, detached = rep.detach_attempted && rep.si_result == .Ok})
			// The policy decides cleanliness: a still-attached host without a real
			// successful detach is unclean even when the host report looks complete.
			if !sc.s.clean {
				sc.report.cleanup_error = host_failure(sc, .Invalidate, rep)
				fail(sc, sc.report.cleanup_error, true)
			}
			emit(sc, .Internal, .Invalidate, disp(sc.s.clean), Event{has_host = true, host = rep})
			continue
		}
		break
	}
	drop_admitted_source(sc)
	rep := finalize(sc)
	if sc.s.phase == .Done && rep.cleanup_complete {
		if sc.host != nil {
			free(sc.host, sc.allocator)
			sc.host = nil
		}
	}
	return rep
}

// Starts the shared accessory application once, ahead of run, for hosts that
// must present native dialogs first. Pass accessory_begun in Config afterwards.
begin_accessory :: proc() -> si.Result {
	return si.begin_accessory()
}

run :: proc(cfg: Config) -> (rep: Report) {
	if _, ok := sync.atomic_compare_exchange_strong(&g_active, 0, 1); !ok {
		rep.severity = .Fatal
		rep.first_error = Failure{code = .Reentry, stage = .Guard}
		rep.first_terminal = rep.first_error
		return
	}
	defer sync.atomic_store(&g_active, 0)

	bad_config := cfg.instance == 0 || cfg.allocator.procedure == nil || cfg.initial == nil || cfg.action == nil
	if bad_config {
		rep.severity = .Fatal
		rep.first_error = Failure{code = .Config, stage = .Guard}
		rep.first_terminal = rep.first_error
		return
	}
	initial_built, has_initial, ierr := admit_source(cfg.initial, cfg.initial.source.grouping, cfg.allocator)
	defer if has_initial {ds.source_destroy(&initial_built)}
	if e := ierr; e != .None {
		rep.severity = .Fatal
		rep.first_error = Failure{code = e, stage = .Validate, revision = cfg.initial.revision}
		rep.first_terminal = rep.first_error
		return
	}
	sc, aerr := new(Scope, cfg.allocator)
	if aerr != nil || sc == nil {
		rep.severity = .Fatal
		rep.first_error = Failure{code = .Allocation, stage = .Allocate}
		rep.first_terminal = rep.first_error
		return
	}
	defer free(sc, cfg.allocator)
	when ODIN_TEST {
		test_scope = sc
	}
	defer {
		when ODIN_TEST {
			test_scope = nil
		}
	}
	sc.cfg = cfg
	if po.valid(cfg.initial_order) {sc.panel_order = cfg.initial_order}
	if cfg.initial_filter.valid {sc.filter_state = cfg.initial_filter}
	if cfg.initial_view.valid {sc.view_state = cfg.initial_view}
	sc.allocator = cfg.allocator
	host, herr := new(th.Host, cfg.allocator)
	if herr != nil || host == nil {
		rep.severity = .Fatal
		rep.first_error = Failure{code = .Allocation, stage = .Allocate}
		rep.first_terminal = rep.first_error
		return
	}
	sc.host = host

	// Startup: host init, detached initial update, accessory, attach. A failure at any
	// prefix stops startup; only claimed resources are unwound.
	irep := th.init(host, cfg.instance)
	if irep.outcome == .Ok {th.set_defer_display(host, cfg.defer_display)}
	if irep.outcome != .Ok {
		code := Error.Wrong_Thread if irep.outcome == .Wrong_Thread else Error.Host
		f := Failure{code = code, stage = .Init, host = irep}
		fail(sc, f, true)
		feed(sc, pol.Input{op = .Init, ok = false, fault = .Terminal})
		// Uninitialized storage needs no invalidation; the policy goes straight to Done.
		out := close_scope(sc, {}, false)
		if sc.host != nil {
			free(sc.host, sc.allocator)
			sc.host = nil
		}
		out.severity = .Fatal
		out.cleanup_complete = true
		return out
	}
	feed(sc, pol.Input{op = .Init, ok = true})
	driver_ran := false
	result: win.Result
	startup_ok := false
	if e := feed(sc, pol.Input{op = .Offer, revision = cfg.initial.revision, ok = true}); e.update {
		do_update(sc, cfg.initial, false, &initial_built, has_initial)
		has_initial = false
		startup_ok = sc.s.accepted == cfg.initial.revision && !sc.s.quitting
		if !startup_ok {
			fail(sc, Failure{code = .Invalid_Snapshot, stage = .Update, revision = cfg.initial.revision}, true)
			feed(sc, pol.Input{op = .Fail, fault = .Input})
		}
	}
	if startup_ok && !cfg.accessory_begun {
		if res := si.begin_accessory(); res != .Ok {
			code := Error.Wrong_Thread if res == .Wrong_Thread else Error.Accessory
			fail(sc, Failure{code = code, stage = .Launch, status = res}, true)
			feed(sc, pol.Input{op = .Fail, fault = .Terminal})
			startup_ok = false
		}
	}
	if startup_ok {
		arep := th.attach(host)
		feed(sc, pol.Input{op = .Attach, ok = arep.outcome == .Ok, fault = fault_if(arep.outcome != .Ok)})
		if arep.outcome != .Ok {
			fail(sc, host_failure(sc, .Attach, arep), true)
			startup_ok = false
		} else {
			inc(sc, &sc.report.attaches)
			emit(sc, .Native_Host, .Attach, .Accepted, Event{has_host = true, host = arep})
		}
	}
	if startup_ok {
		result = win.run_resident(turn, sc)
		driver_ran = true
		sc.report.driver = result
		sc.report.has_driver = true
		if result.failure != .None && !sc.report.has_ended {
			fail(sc, Failure{code = .Window, stage = .Return, window = result}, true)
		}
		emit(sc, .Driver, .Return, .Observed, Event{has_result = true, result = result})
	}
	return close_scope(sc, result, driver_ran)
}
