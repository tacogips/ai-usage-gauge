package policy

// Allocation-free resident policy. No imports: host reports, window results and
// tray intents are translated to scalar facts by the adapter. `step` is the one
// production transition used by the executor, the vector comparison and the
// Quint replay. See ../design.md "Transitions and lifetime".
//
// Environment assumptions (executor discipline): every effect is executed once
// and its real outcome fed back before the next independent observation; no
// fabricated completion is ever supplied; one Source per ordinary turn.

MAX :: max(u64)

Phase :: enum u8 {Idle, Preparing, Issued, Live, Closing, Draining, Retired, Returned, Done}
Quit_Source :: enum u8 {None, Tray, Source, Hook, Fatal}
Action :: enum u8 {Wait, Open, Close, Quit}
Kind :: enum u8 {
	None, OpenDashboard, Refresh, OpenSettings, ClearRefreshOverride,
	SetLaunchAtLogin, SetShowCost, SetBudgetDisplay, SetPieMask, SetRatioMask, Quit,
}
Intent :: struct {
	deferred_display: bool,
	origin_mask: u32,
	origin_cost_only: bool,
	chart_bit: u32,
	kind: Kind,
	flag: bool,
	mask: u32,
}
Fault :: enum u8 {None, Input, Publish, Attempt, Exhausted, Protocol, Terminal, Cleanup}
Host_Result :: enum u8 {Ok, Drop, Invalid_Input, Replace_Failed, Lost, Fatal}
Op :: enum u8 {
	Init, Attach, Idle, Live, Draining, Ended, Pump, Hook, Poll, Source,
	Offer, Update, Decide, Prepared, Correct, Resync, Applied, Reply,
	Released, Fail, Return, Invalidated,
}

State :: struct {
	phase:                                                                          Phase,
	serial, outstanding, accepted, applied, ended, released:                        u64,
	pending_open, quitting, initialized, attached, invalidate_claimed, clean:       bool,
	model_toggle, model_prefs_dirty, tray_model_closed, host_behind, resync_used:   bool,
	quit_source:                                                                    Quit_Source,
	first, terminal:                                                                Fault,
	request:                                                                        Action,
	candidate:                                                                      u64,
	prepared, close_due, poll_due, route_due, release_claimed, returning:           bool,
}

Input :: struct {
	op:                                                                       Op,
	attempt, revision:                                                        u64,
	command:                                                                  Action,
	intent:                                                                   Intent,
	host:                                                                     Host_Result,
	fault:                                                                    Fault,
	consumed, committed, behind, toggle, quit, changed, ok, detached:         bool,
}

Effects :: struct {
	poll, notify, update, correct, resync, prepare, rollback, apply, display: bool,
	retire, release, invalidate, respond, rejected, coalesced, canceled, toggle: bool,
	intent:                                                                   Intent,
	reply:                                                                    Action,
	serial, revision:                                                         u64,
	fault:                                                                    Fault,
}

step :: proc(s: State, i: Input) -> (n: State, e: Effects) {
	n = s
	if s.phase == .Done {
		return
	}
	switch i.op {
	case .Init:
		if s.initialized || s.phase != .Idle {
			return
		}
		if i.ok {
			n.initialized = true
		} else {
			fatal(&n, &e, nonzero(i.fault, .Terminal))
		}
	case .Attach:
		if !s.initialized || s.attached || s.phase != .Idle {
			return
		}
		if i.ok {
			n.attached = true
		} else {
			fatal(&n, &e, nonzero(i.fault, .Terminal))
		}
	case .Idle:
		// Driver boundaries cannot disagree with the executor's own loan accounting:
		// an impossible one is a protocol fault, never a silent no-op.
		if i.attempt != s.serial {
			fatal(&n, &e, .Protocol)
			return
		}
		switch s.phase {
		case .Idle:
			if s.outstanding != 0 || s.release_claimed {
				fatal(&n, &e, .Protocol)
				return
			}
			begin_turn(&n)
		case .Retired:
			// Ended was consumed; retire the loan before any other work.
			if !s.release_claimed {
				n.release_claimed = true
				e.release = true
				e.serial = s.serial
			}
		case .Preparing, .Issued, .Live, .Closing, .Draining, .Returned, .Done:
			fatal(&n, &e, .Protocol)
		}
	case .Live:
		if i.attempt != s.serial || s.outstanding != s.serial {
			fatal(&n, &e, .Protocol)
			return
		}
		switch s.phase {
		case .Issued:
			n.phase = .Live
			begin_turn(&n)
		case .Live, .Closing:
			begin_turn(&n)
		case .Idle, .Preparing, .Draining, .Retired, .Returned, .Done:
			fatal(&n, &e, .Protocol)
		}
	case .Draining:
		if i.attempt != s.serial || s.outstanding != s.serial {
			fatal(&n, &e, .Protocol)
			return
		}
		switch s.phase {
		case .Issued, .Live, .Closing, .Draining:
			n.phase = .Draining
			begin_turn(&n)
		case .Idle, .Preparing, .Retired, .Returned, .Done:
			fatal(&n, &e, .Protocol)
		}
	case .Ended:
		if i.attempt != s.serial || s.outstanding != s.serial {
			fatal(&n, &e, .Protocol)
			return
		}
		switch s.phase {
		case .Issued, .Live, .Closing, .Draining:
			n.phase = .Retired
			n.ended = s.serial
			n.outstanding = 0
			n.resync_used = false
			n.poll_due = false
			n.route_due = false
			n.close_due = false
			n.request = .Wait
			e.retire = true
			e.serial = s.serial
			if i.fault != .None {
				record(&n, i.fault)
				e.fault = i.fault
				if is_fatal(i.fault) {
					fatal(&n, &e, i.fault)
				}
			}
			reconcile(&n, &e)
		case .Idle, .Preparing, .Retired, .Returned, .Done:
			fatal(&n, &e, .Protocol)
		}
	case .Pump:
		if !ordinary(s.phase) || !s.poll_due {
			return
		}
		n.poll_due = false
		if !i.ok {
			fatal(&n, &e, nonzero(i.fault, .Terminal))
			return
		}
		if s.attached && !s.host_behind && !s.quitting {
			e.poll = true
			n.route_due = true
		}
	case .Hook:
		if i.attempt != s.serial || s.outstanding != s.serial {
			return
		}
		switch s.phase {
		case .Issued, .Live, .Closing, .Draining:
		case .Idle, .Preparing, .Retired, .Returned, .Done:
			return
		}
		failed := i.fault != .None
		if failed {
			record(&n, i.fault)
			e.fault = i.fault
			if s.phase == .Live {
				n.phase = .Closing
				n.close_due = true
			}
		}
		if i.quit {
			n.quitting = true
			if n.quit_source == .None {
				n.quit_source = .Hook
			}
			n.pending_open = false
			n.request = .Quit
		}
		if i.changed && s.phase == .Live && !failed && !n.quitting {
			e.display = true
		}
	case .Poll:
		if !s.route_due {
			return
		}
		n.route_due = false
		switch i.host {
		case .Ok, .Drop:
			n.host_behind = i.behind
		case .Replace_Failed:
			n.host_behind = true
			record(&n, .Publish)
			e.fault = .Publish
		case .Lost:
			n.attached = false
			fatal(&n, &e, .Protocol)
		case .Invalid_Input:
			fatal(&n, &e, .Input)
		case .Fatal:
			fatal(&n, &e, .Terminal)
		}
		if (i.host == .Ok || i.host == .Replace_Failed) && i.consumed && i.committed && i.intent.kind != .None {
			e.notify = true
			e.intent = i.intent
			route(&n, i.intent)
		}
	case .Source:
		if s.quitting || !live_scope(s.phase) {
			e.canceled = s.quitting
			return
		}
		switch i.command {
		case .Wait:
		case .Quit:
			quit(&n, .Source)
		case .Open, .Close:
			if i.attempt != s.serial {
				e.rejected = true
				return
			}
			n.request = merge(s.request, i.command)
		}
	case .Offer:
		if s.quitting {
			e.canceled = true
			return
		}
		if !i.ok || i.revision == 0 || i.revision <= s.accepted {
			e.rejected = true
			return
		}
		n.candidate = i.revision
		e.update = true
		e.revision = i.revision
		e.toggle = desired(s)
	case .Update:
		if s.candidate == 0 {
			return
		}
		n.candidate = 0
		if i.committed {
			n.accepted = s.candidate
			n.model_toggle = i.toggle
			n.model_prefs_dirty = false
			n.host_behind = i.behind || i.host == .Replace_Failed
			if i.host == .Replace_Failed {
				record(&n, .Publish)
				e.fault = .Publish
			}
		} else {
			e.rejected = true
			if i.host == .Invalid_Input {
				record(&n, .Input)
				e.fault = .Input
			}
		}
		host_fatal(&n, &e, i.host)
	case .Decide:
		decide(&n, &e)
	case .Prepared:
		if s.phase != .Preparing {
			return
		}
		if i.ok && !s.quitting && s.request != .Close {
			n.prepared = true
			reconcile(&n, &e)
		} else {
			n.prepared = false
			n.phase = .Idle
			n.request = .Wait
			n.pending_open = false
			e.rollback = true
			if !i.ok {
				record(&n, .Attempt)
				e.fault = .Attempt
			} else {
				e.canceled = true
			}
			reconcile(&n, &e)
		}
	case .Correct:
		if i.committed {
			n.model_toggle = i.toggle
			n.model_prefs_dirty = false
			n.host_behind = i.behind || i.host == .Replace_Failed
			if i.host == .Replace_Failed {
				record(&n, .Publish)
				e.fault = .Publish
			}
		} else {
			fatal(&n, &e, .Input)
		}
		host_fatal(&n, &e, i.host)
		if n.host_behind && !n.quitting && n.phase != .Done {
			want_resync(&n, &e)
		}
	case .Resync:
		n.resync_used = true
		if !i.ok {
			fatal(&n, &e, .Terminal)
		} else if i.behind {
			n.host_behind = true
			fatal(&n, &e, .Protocol)
		} else {
			n.host_behind = false
		}
	case .Applied:
		if s.phase != .Live || s.quitting {
			return
		}
		if i.ok {
			if s.applied < s.accepted {
				n.applied = s.accepted
				e.display = i.changed
			}
		} else {
			// A scene failure keeps the accepted data and closes the attempt.
			record(&n, .Attempt)
			e.fault = .Attempt
			n.phase = .Closing
			n.close_due = true
		}
		reconcile(&n, &e)
	case .Reply:
		e.respond = true
		reply(&n, &e)
	case .Released:
		if s.phase != .Retired || !s.release_claimed || i.attempt != s.serial {
			return
		}
		n.released = s.serial
		n.release_claimed = false
		n.applied = 0
		n.prepared = false
		n.phase = .Idle
		if s.returning {
			n.phase = .Returned
			closeout(&n, &e)
		}
	case .Fail:
		record(&n, i.fault)
		e.fault = i.fault
		if is_fatal(i.fault) {
			fatal(&n, &e, i.fault)
		}
	case .Return:
		n.returning = true
		n.poll_due = false
		n.route_due = false
		if i.fault != .None {
			record(&n, i.fault)
			e.fault = i.fault
			if is_fatal(i.fault) {
				n.terminal = first_of(n.terminal, i.fault)
			}
		}
		if !i.ok && i.fault == .None {
			record(&n, .Terminal)
			n.terminal = first_of(n.terminal, .Terminal)
		}
		switch {
		case s.outstanding != 0:
			// Premature driver return with a live loan: quarantine, never release.
			record(&n, .Protocol)
			n.terminal = first_of(n.terminal, .Protocol)
			e.fault = .Protocol
			n.phase = .Returned
			closeout(&n, &e)
		case s.phase == .Retired:
			if !s.release_claimed {
				n.release_claimed = true
				e.release = true
				e.serial = s.serial
			}
		case:
			if s.phase == .Preparing {
				e.rollback = true
				n.prepared = false
			}
			n.phase = .Returned
			closeout(&n, &e)
		}
	case .Invalidated:
		if s.phase != .Returned || !s.invalidate_claimed {
			return
		}
		good := i.ok && (i.detached || !s.attached)
		n.attached = false
		n.clean = good
		if !good {
			record(&n, .Cleanup)
			n.terminal = first_of(n.terminal, .Cleanup)
			e.fault = .Cleanup
		}
		n.phase = .Done
	}
	return
}

// System correction is safe only while the policy is ready (design §8.3).
system_correct_allowed :: proc(s: State) -> bool {
	return s.initialized && s.attached &&
		s.accepted > 0 && s.candidate == 0 &&
		!s.quitting && !s.tray_model_closed &&
		!s.host_behind && !s.model_prefs_dirty &&
		s.terminal == .None && s.phase != .Done
}

// ---- helpers ------------------------------------------------------------------

@(private)
begin_turn :: proc(n: ^State) {
	n.request = .Wait
	n.close_due = n.close_due && n.phase == .Closing
	n.resync_used = false
	n.poll_due = true
	n.route_due = false
}

@(private)
ordinary :: proc(p: Phase) -> bool {
	switch p {
	case .Idle, .Issued, .Live, .Closing, .Draining:
		return true
	case .Preparing, .Retired, .Returned, .Done:
		return false
	}
	return false
}

@(private)
live_scope :: proc(p: Phase) -> bool {
	return ordinary(p)
}

@(private)
nonzero :: proc(f, d: Fault) -> Fault {
	return d if f == .None else f
}

is_fatal :: proc(f: Fault) -> bool {
	switch f {
	case .Input, .Exhausted, .Protocol, .Terminal, .Cleanup:
		return true
	case .None, .Publish, .Attempt:
		return false
	}
	return false
}

@(private)
first_of :: proc(old, f: Fault) -> Fault {
	return f if old == .None else old
}

@(private)
record :: proc(n: ^State, f: Fault) {
	if n.first == .None {
		n.first = f
	}
}

@(private)
quit :: proc(n: ^State, src: Quit_Source) {
	n.quitting = true
	if n.quit_source == .None {
		n.quit_source = src
	}
	n.pending_open = false
	n.request = .Quit
	n.candidate = 0
}

@(private)
fatal :: proc(n: ^State, e: ^Effects, f: Fault) {
	record(n, f)
	n.terminal = first_of(n.terminal, f)
	e.fault = f
	quit(n, .Fatal)
}

@(private)
host_fatal :: proc(n: ^State, e: ^Effects, h: Host_Result) {
	switch h {
	case .Lost:
		n.attached = false
		fatal(n, e, .Protocol)
	case .Fatal:
		fatal(n, e, .Terminal)
	case .Ok, .Drop, .Invalid_Input, .Replace_Failed:
	}
}

@(private)
want_resync :: proc(n: ^State, e: ^Effects) {
	if n.quitting {
		return
	}
	if n.resync_used {
		fatal(n, e, .Protocol)
	} else {
		e.resync = true
	}
}

// Closeout after the driver returned: invalidate the host exactly once.
@(private)
closeout :: proc(n: ^State, e: ^Effects) {
	if !n.initialized {
		n.phase = .Done
		return
	}
	if !n.invalidate_claimed {
		n.invalidate_claimed = true
		e.invalidate = true
	}
}

@(private)
decide :: proc(n: ^State, e: ^Effects) {
	if n.quitting {
		return
	}
	switch n.phase {
	case .Idle:
		if n.request == .Close {
			if n.pending_open {
				e.canceled = true
			}
			n.pending_open = false
		}
		if (n.request == .Open || n.pending_open) && n.request != .Close {
			if n.serial == MAX {
				fatal(n, e, .Exhausted)
				return
			}
			n.phase = .Preparing
			n.pending_open = false
			n.prepared = false
			e.prepare = true
			e.revision = n.accepted
			return
		}
	case .Issued, .Live:
		switch n.request {
		case .Open:
			e.coalesced = true
		case .Close:
			n.phase = .Closing
			n.close_due = true
		case .Wait, .Quit:
			if n.phase == .Live && n.applied < n.accepted {
				// Applied reconciles once the live publication outcome is known.
				e.apply = true
				e.revision = n.accepted
				return
			}
		}
	case .Closing, .Draining, .Retired:
		switch n.request {
		case .Open:
			if n.pending_open {
				e.coalesced = true
			}
			n.pending_open = true
		case .Close:
			if n.pending_open {
				e.canceled = true
			}
			n.pending_open = false
		case .Wait, .Quit:
		}
	case .Preparing, .Returned, .Done:
		return
	}
	reconcile(n, e)
}

// One authoritative correction (toggle or optimistic preferences) takes precedence
// over one resync. Never runs for a quitting scope or a quit-closed model.
@(private)
reconcile :: proc(n: ^State, e: ^Effects) {
	if n.quitting {
		return
	}
	want := desired(n^)
	if (n.model_toggle != want || n.model_prefs_dirty) && !n.tray_model_closed {
		e.correct = true
		e.toggle = want
	} else if n.host_behind {
		want_resync(n, e)
	}
}

@(private)
reply :: proc(n: ^State, e: ^Effects) {
	if n.quitting {
		if n.phase == .Preparing {
			n.phase = .Idle
			n.prepared = false
			e.rollback = true
		}
		e.reply = .Quit
		return
	}
	switch n.phase {
	case .Preparing:
		if !n.prepared {
			e.reply = .Wait
			return
		}
		if n.host_behind {
			n.phase = .Idle
			n.prepared = false
			e.rollback = true
			fatal(n, e, .Protocol)
			e.reply = .Quit
			return
		}
		n.serial += 1
		n.outstanding = n.serial
		n.applied = n.accepted
		n.prepared = false
		n.phase = .Issued
		n.request = .Wait
		e.serial = n.serial
		e.revision = n.accepted
		e.reply = .Open
	case .Closing:
		if n.close_due {
			n.close_due = false
			e.reply = .Close
		}
	case .Idle, .Issued, .Live, .Draining, .Retired, .Returned, .Done:
	}
}

// ---- routing --------------------------------------------------------------------

merge :: proc(a, b: Action) -> Action {
	rank :: proc(x: Action) -> int {
		switch x {
		case .Wait:
			return 0
		case .Open:
			return 1
		case .Close:
			return 2
		case .Quit:
			return 3
		}
		return 0
	}
	return a if rank(a) >= rank(b) else b
}

// The tray toggle (dashboard_open) the model should show for state s.
desired :: proc(s: State) -> bool {
	if s.quitting || s.tray_model_closed {
		return false
	}
	switch s.phase {
	case .Idle:
		return (s.request == .Open || s.pending_open) && s.request != .Close
	case .Closing, .Draining, .Retired:
		// A queued reopen stays labeled Open (toggle false) until it is admitted.
		return false
	case .Preparing, .Issued, .Live:
		return s.request != .Close
	case .Returned, .Done:
		return false
	}
	return false
}

// Apply a committed external intent to the optimistic bookkeeping.
@(private)
route :: proc(n: ^State, in_: Intent) {
	switch in_.kind {
	case .None, .Refresh, .OpenSettings, .SetLaunchAtLogin:
	case .OpenDashboard:
		n.request = merge(n.request, .Open)
		n.model_toggle = true
	case .ClearRefreshOverride, .SetShowCost, .SetBudgetDisplay, .SetPieMask, .SetRatioMask:
		if !in_.deferred_display {n.model_prefs_dirty = true}
	case .Quit:
		n.tray_model_closed = true
		quit(n, .Tray)
	}
}
