package gauge_app

// Coordinator state machine. Pure step over (State, Event) -> (State, Effects)
// mirroring proofs/Verified.lean exactly: the main thread alone steps, IDs are
// checked u64 with zero reserved, quit is absorbing, one pending bit coalesces
// bursts, stale/duplicate completions are inert, and at most one offer is
// outstanding with strictly increasing revisions.

Display_Status :: enum u8 { Loading, Ready, Error, Canceled }
Publish_Kind :: enum u8 { None, Loading, Ready, Error, Canceled }

publish_of_status :: proc(s: Display_Status) -> Publish_Kind {
	switch s {
	case .Loading: return .Loading
	case .Ready: return .Ready
	case .Error: return .Error
	case .Canceled: return .Canceled
	}
	return .None
}

State :: struct {
	stopping:         bool,
	busy:             bool,
	pending:          bool,
	canceled:         bool,
	settings_epoch:   u64,
	issued_job:       u64,
	running_epoch:    u64,
	last_consumed:    u64,
	accepted_data_job: u64,
	issued_revision:  u64,
	accepted_revision: u64,
	outstanding_offer: u64, // revision or 0
	error_retry_used: bool,
	has_success:      bool,
	status:           Display_Status,
	settings:         Settings,
	retained_slot:    i8, // Worker heap slot holding the Retained projection, or SLOT_NONE
	last_projection:  ^Projection, // points into the Retained slot; never a copy
	has_projection:   bool,
	last_error:       Diagnostic,
	has_error:        bool,
	deadline_secs:    i64, // monotonic deadline for next Due (0 = unset)
	started:          bool,
}

init_state :: proc(settings: Settings) -> State {
	return State{
		retained_slot = SLOT_NONE,
		settings_epoch = 1,
		issued_revision = 1,
		accepted_revision = 1,
		status = .Loading,
		settings = settings,
	}
}

Event_Kind :: enum u8 {
	Start, Due, Refresh, Edit_Query, Edit_Display, Cancel, Complete, Offer, Ack, Reject, Quit,
}

Event :: struct {
	kind:        Event_Kind,
	now_mono:    i64, // Start/Due/Complete: sampled monotonic seconds outside step
	result:      Result, // Complete only
	revision:    u64, // Ack/Reject only
	patch:       Patch, // Edit_Query/Edit_Display only
	configured:  u32, // Edit_*: configured source mask for validation
	binding_key: u64, // dispatch bookkeeping supplied by the host via state
}

Effects :: struct {
	dispatch:     bool,
	dispatch_job: Job,
	signal_stop:  bool,
	retire_result: bool,
	publish:      Publish_Kind,
	offer_rev:    u64,
	stop:         bool,
	rearm:        bool, // host should recompute deadline from completion time
	// Slot ownership effects of a matched completion. The host applies
	// them (worker_settle) strictly BEFORE any queued redispatch.
	retain_slot:  i8, // accepted slot: Pending_Completion -> Retained
	release_slot: i8, // exact slot returning to Free
}

no_effects :: proc() -> Effects {
	return Effects{retain_slot = SLOT_NONE, release_slot = SLOT_NONE}
}

@(private)
checked_succ :: proc(x: u64) -> (u64, bool) {
	if x == max(u64) { return 0, false }
	return x + 1, true
}

@(private)
make_job :: proc(s: State, id: u64, binding_key: u64) -> Job {
	return Job{
		id = id,
		epoch = s.settings_epoch,
		enabled_mask = s.settings.enabled_mask,
		cycle = s.settings.cycle,
		has_budget = s.settings.has_budget,
		budget_cents = s.settings.budget_cents,
		binding_key = binding_key,
	}
}

@(private)
try_dispatch :: proc(s: State, base: Effects, binding_key: u64) -> (State, Effects) {
	next_id, ok := checked_succ(s.issued_job)
	eff := base
	if !ok {
		n := s
		n.stopping = true
		n.busy = false
		n.pending = false
		n.canceled = false
		eff.stop = true
		return n, eff
	}
	n := s
	n.busy = true
	n.pending = false
	n.canceled = false
	n.issued_job = next_id
	n.running_epoch = s.settings_epoch
	eff.dispatch = true
	eff.dispatch_job = make_job(n, next_id, binding_key)
	return n, eff
}

step :: proc(s_in: State, ev: Event) -> (State, Effects) {
	s := s_in
	eff := no_effects()
	switch ev.kind {
	case .Quit:
		if s.stopping { return s, eff }
		s.stopping = true
		s.pending = false
		eff.signal_stop = s.busy
		eff.stop = true
		return s, eff

	case .Start:
		s.started = true
		if s.stopping { return s, eff }
		if s.busy { s.pending = true; return s, eff }
		return try_dispatch(s, eff, ev.binding_key)

	case .Due:
		if s.stopping || s.busy { return s, eff }
		return try_dispatch(s, eff, ev.binding_key)

	case .Refresh:
		if s.stopping { return s, eff }
		if s.busy { s.pending = true; return s, eff }
		return try_dispatch(s, eff, ev.binding_key)

	case .Edit_Query:
		if s.stopping { return s, eff }
		// Validate and apply the patch inside the transition so a rejected
		// edit is inert (Lean model assumes a validated editQuery).
		next_epoch, ok := checked_succ(s.settings_epoch)
		if !ok {
			s.stopping = true
			s.pending = false
			eff.signal_stop = s.busy
			eff.stop = true
			return s, eff
		}
		if _, applied := apply_patch(&s.settings, ev.patch, ev.configured); !applied {
			return s_in, eff
		}
		s.settings_epoch = next_epoch
		s.has_success = false
		s.has_projection = false
		s.has_error = false
		s.status = .Loading
		if s.busy {
			s.pending = true
			eff.signal_stop = true
			eff.publish = .Loading
			return s, eff
		}
		base := no_effects()
			base.publish = .Loading
		return try_dispatch(s, base, ev.binding_key)

	case .Edit_Display:
		if s.stopping { return s_in, eff }
		next := s
		if _, applied := apply_patch(&next.settings, ev.patch, ev.configured); !applied {
			return s_in, eff
		}
		next.settings_epoch = s.settings_epoch // display edits never bump epoch
		eff.publish = publish_of_status(next.status)
		return next, eff

	case .Cancel:
		if s.stopping { return s, eff }
		if s.busy {
			s.pending = false
			s.canceled = true
			s.status = .Canceled
			eff.signal_stop = true
			eff.publish = .Canceled
			return s, eff
		}
		s.pending = false
		return s, eff

	case .Complete:
		r := ev.result
		if !(s.busy && r.id == s.issued_job && r.epoch == s.running_epoch && s.last_consumed < r.id) {
			return s, eff // mismatched or duplicate consumption is inert
		}
		s.busy = false
		was_canceled := s.canceled
		s.canceled = false
		s.last_consumed = r.id
		eff.retire_result = true
		eff.release_slot = r.projection_slot // rejected unless accepted below
		eff.rearm = true
		if ev.now_mono != 0 {
			s.deadline_secs = ev.now_mono + i64(s.settings.refresh_secs)
		}
		if s.stopping {
			// Retire the matched completion without dispatching; the
			// Retained projection stays intact and only the lent slot frees.
			return s, eff
		}
		is_current_live := !was_canceled && r.epoch == s.settings_epoch
		pub := Publish_Kind.None
		if is_current_live && r.outcome == .Ok && s.accepted_data_job < r.id && r.projection != nil {
			eff.release_slot = s.retained_slot // old Retained slot (or SLOT_NONE)
			eff.retain_slot = r.projection_slot
			s.retained_slot = r.projection_slot
			s.accepted_data_job = r.id
			s.has_success = true
			s.has_error = false
			s.status = .Ready
			s.last_projection = r.projection
			s.has_projection = true
			pub = .Ready
		} else if is_current_live && r.outcome == .Err {
			// A canceled outcome is displayed via Cancel, never here; worker
			// errors carry their diagnostic. Stale errors never reach here.
			s.status = .Error
			s.last_error = r.diagnostic
			s.has_error = true
			pub = .Error
		} else if is_current_live && r.outcome == .Canceled {
			// Matches proofs/Verified.lean: a worker-reported Canceled
			// outcome does not change status (the Cancel event owns the
			// Canceled display); no publish.
			pub = Publish_Kind.None
		}
		eff.publish = pub
		if s.pending {
			s.pending = false
			return try_dispatch(s, eff, ev.binding_key)
		}
		return s, eff

	case .Offer:
		if s.stopping || s.outstanding_offer != 0 { return s, eff }
		next_rev, ok := checked_succ(s.issued_revision)
		if !ok {
			s.stopping = true
			s.pending = false
			eff.signal_stop = s.busy
			eff.stop = true
			return s, eff
		}
		s.issued_revision = next_rev
		s.outstanding_offer = next_rev
		eff.offer_rev = next_rev
		return s, eff

	case .Ack:
		if s.outstanding_offer == 0 { return s, eff }
		if ev.revision == s.outstanding_offer {
			s.accepted_revision = ev.revision
			s.outstanding_offer = 0
			s.error_retry_used = false
			return s, eff
		}
		if ev.revision == s.accepted_revision { return s, eff }
		// Any other revision is a protocol fault.
		s.stopping = true
		s.pending = false
		eff.signal_stop = s.busy
		eff.stop = true
		return s, eff

	case .Reject:
		if s.outstanding_offer == 0 || ev.revision != s.outstanding_offer { return s, eff }
		if s.stopping {
			s.outstanding_offer = 0
			return s, eff
		}
		if !s.error_retry_used {
			s.outstanding_offer = 0
			s.error_retry_used = true
			s.status = .Error
			eff.publish = .Error
			return s, eff
		}
		s.outstanding_offer = 0
		s.stopping = true
		s.pending = false
		eff.signal_stop = s.busy
		eff.stop = true
		return s, eff
	}
	return s, eff
}

// rearm_deadline recomputes the Due deadline from a completion monotonic time.
// step_ptr steps the coordinator in place without copying State.
step_ptr :: proc(s: ^State, ev: ^Event) -> Effects {
	ns, eff := step(s^, ev^)
	s^ = ns
	return eff
}

rearm_deadline :: proc(s: ^State, now_mono: i64) {
	s.deadline_secs = now_mono + i64(s.settings.refresh_secs)
}

due_now :: proc(s: State, now_mono: i64) -> bool {
	if s.stopping || s.busy || s.deadline_secs == 0 { return false }
	return now_mono >= s.deadline_secs
}
