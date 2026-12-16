#+test
package policy

// Verification-matrix policy tables: quit in every phase, loan quarantine, unissued
// rollback, cleanup failures and turn conflicts. Inputs are scalar facts fed to the one
// production `step`; they are not native completions.

import "core:testing"

// A state in each phase, reached only through production transitions.
phase_state :: proc(p: Phase) -> State {
	s := started()
	switch p {
	case .Idle:
	case .Preparing:
		drive(&s, Input{op = .Idle, attempt = 0})
		drive(&s, Input{op = .Source, command = .Open, attempt = 0})
		drive(&s, Input{op = .Decide})
	case .Issued:
		open_attempt(&s)
	case .Live:
		open_attempt(&s)
		drive(&s, Input{op = .Live, attempt = 1})
	case .Closing:
		open_attempt(&s)
		drive(&s, Input{op = .Live, attempt = 1})
		drive(&s, Input{op = .Source, command = .Close, attempt = 1})
		drive(&s, Input{op = .Decide})
	case .Draining:
		open_attempt(&s)
		drive(&s, Input{op = .Live, attempt = 1})
		drive(&s, Input{op = .Draining, attempt = 1})
	case .Retired:
		open_attempt(&s)
		drive(&s, Input{op = .Ended, attempt = 1})
	case .Returned:
		drive(&s, Input{op = .Return, ok = true})
	case .Done:
		drive(&s, Input{op = .Return, ok = true})
		drive(&s, Input{op = .Invalidated, ok = true, detached = true})
	}
	return s
}

@(test)
phase_states_reach_their_phase :: proc(t: ^testing.T) {
	for p in Phase {
		testing.expect_value(t, phase_state(p).phase, p)
	}
}

@(test)
quit_in_every_phase_never_schedules_work :: proc(t: ^testing.T) {
	for p in Phase {
		if p == .Done {
			continue
		}
		s := phase_state(p)
		s.pending_open = true // a queued open never survives a quit
		quit(&s, .Tray)
		testing.expectf(t, s.quitting && !s.pending_open && s.quit_source == .Tray, "phase %v", p)
		e := drive(&s, Input{op = .Decide})
		testing.expectf(t, !e.prepare && !e.update && !e.correct && !e.resync && !e.apply && !e.display, "phase %v: Decide after Quit scheduled work", p)
		e = drive(&s, Input{op = .Offer, revision = s.accepted + 1, ok = true})
		testing.expectf(t, e.canceled && !e.update, "phase %v: Offer after Quit", p)
		e = drive(&s, Input{op = .Reply})
		testing.expectf(t, e.reply == .Quit, "phase %v: Reply %v", p, e.reply)
		testing.expectf(t, e.rollback == (p == .Preparing), "phase %v: rollback %v", p, e.rollback)
		if p == .Preparing {
			testing.expect_value(t, s.phase, Phase.Idle)
		} else {
			testing.expect_value(t, s.phase, p)
		}
	}
	// Source Quit in every ordinary phase records the Source origin once.
	for p in ([]Phase{.Idle, .Issued, .Live, .Closing, .Draining}) {
		s := phase_state(p)
		drive(&s, Input{op = .Source, command = .Quit})
		testing.expect_value(t, s.quit_source, Quit_Source.Source)
		e := drive(&s, Input{op = .Source, command = .Quit})
		testing.expect(t, e.canceled)
		testing.expect_value(t, s.quit_source, Quit_Source.Source)
	}
}

@(test)
return_with_outstanding_loan_quarantines :: proc(t: ^testing.T) {
	for p in ([]Phase{.Issued, .Live, .Closing, .Draining}) {
		s := phase_state(p)
		testing.expect(t, s.outstanding == 1)
		e := drive(&s, Input{op = .Return, ok = true})
		testing.expectf(t, e.fault == .Protocol, "phase %v", p)
		testing.expect_value(t, s.phase, Phase.Returned)
		testing.expect(t, !e.release && s.released == 0 && !s.release_claimed)
		testing.expect(t, e.invalidate && s.invalidate_claimed)
		testing.expect_value(t, s.terminal, Fault.Protocol)
		testing.expect_value(t, s.outstanding, u64(1)) // a premature return never retires the loan
		// A later Released can never release a quarantined loan.
		drive(&s, Input{op = .Released, attempt = 1})
		testing.expect_value(t, s.released, u64(0))
	}
}

@(test)
unissued_rollback_on_close_and_quit_during_preparing :: proc(t: ^testing.T) {
	// A close request that arrives before the prepared attempt is issued cancels it.
	s := phase_state(.Preparing)
	s.request = .Close
	e := drive(&s, Input{op = .Prepared, ok = true})
	testing.expect(t, e.rollback && e.canceled && e.fault == .None)
	testing.expect_value(t, s.phase, Phase.Idle)
	testing.expect_value(t, s.serial, u64(0))
	testing.expect(t, !s.prepared && !s.pending_open)

	// Quit before Prepared: it rolls back and never issues.
	s = phase_state(.Preparing)
	quit(&s, .Tray)
	e = drive(&s, Input{op = .Prepared, ok = true})
	testing.expect(t, e.rollback && e.canceled)
	testing.expect_value(t, s.serial, u64(0))
	testing.expect_value(t, s.phase, Phase.Idle)

	// Quit after Prepared success but before the reply: Reply rolls back exactly once.
	s = phase_state(.Preparing)
	drive(&s, Input{op = .Prepared, ok = true})
	testing.expect(t, s.prepared)
	quit(&s, .Source)
	e = drive(&s, Input{op = .Reply})
	testing.expect(t, e.rollback && e.reply == .Quit)
	testing.expect_value(t, s.serial, u64(0))
	e = drive(&s, Input{op = .Reply})
	testing.expect(t, !e.rollback)

	// An unprepared Reply waits and never rolls back.
	s = phase_state(.Preparing)
	e = drive(&s, Input{op = .Reply})
	testing.expect(t, !e.rollback && e.reply == .Wait)

	// A driver return while preparing rolls the unissued attempt back exactly once.
	s = phase_state(.Preparing)
	e = drive(&s, Input{op = .Return, ok = true})
	testing.expect(t, e.rollback && e.invalidate && !e.release)
	testing.expect_value(t, s.phase, Phase.Returned)
	testing.expect_value(t, s.terminal, Fault.None)
}

@(test)
invalidated_cleanup_failures :: proc(t: ^testing.T) {
	// Still attached without a real successful detach: unclean even if the host says ok.
	s := phase_state(.Returned)
	testing.expect(t, s.attached)
	e := drive(&s, Input{op = .Invalidated, ok = true, detached = false})
	testing.expect_value(t, e.fault, Fault.Cleanup)
	testing.expect(t, !s.clean && !s.attached)
	testing.expect_value(t, s.phase, Phase.Done)
	testing.expect_value(t, s.terminal, Fault.Cleanup)

	// The host reports incomplete cleanup.
	s = phase_state(.Returned)
	e = drive(&s, Input{op = .Invalidated, ok = false, detached = true})
	testing.expect_value(t, e.fault, Fault.Cleanup)
	testing.expect(t, !s.clean)
	testing.expect_value(t, s.phase, Phase.Done)

	// Complete cleanup with a real detach is clean.
	s = phase_state(.Returned)
	e = drive(&s, Input{op = .Invalidated, ok = true, detached = true})
	testing.expect_value(t, e.fault, Fault.None)
	testing.expect(t, s.clean && s.phase == .Done && s.terminal == .None)

	// Never attached: no detach is required.
	s = State{}
	drive(&s, Input{op = .Init, ok = true})
	drive(&s, Input{op = .Return, ok = true})
	e = drive(&s, Input{op = .Invalidated, ok = true})
	testing.expect(t, s.clean && e.fault == .None)

	// Invalidated is only meaningful after the claim.
	s = phase_state(.Idle)
	pre := s
	drive(&s, Input{op = .Invalidated, ok = false})
	testing.expect(t, s == pre)
}

// Routes one committed intent from an Idle turn through Pump and Poll.
poll_intent :: proc(t: ^testing.T, s: ^State, kind: Kind) -> Effects {
	drive(s, Input{op = .Idle, attempt = s.serial})
	e := drive(s, Input{op = .Pump, ok = true})
	testing.expect(t, e.poll)
	return drive(s, Input{op = .Poll, host = .Ok, consumed = true, committed = true, intent = Intent{kind = kind}})
}

@(test)
optimistic_preference_edits_write_once :: proc(t: ^testing.T) {
	Reply_Mode :: enum {Confirming, Rejected, Absent}
	for k in ([]Kind{.ClearRefreshOverride, .SetShowCost, .SetBudgetDisplay, .SetPieMask, .SetRatioMask}) {
		for mode in Reply_Mode {
			s := started()
			e := poll_intent(t, &s, k)
			testing.expectf(t, e.notify && e.intent.kind == k && s.model_prefs_dirty, "%v %v: edit recorded", k, mode)
			switch mode {
			case .Confirming:
				// The replacement carries the edit: acceptance clears the dirty flag.
				e = drive(&s, Input{op = .Offer, revision = 2, ok = true})
				testing.expect(t, e.update)
				drive(&s, Input{op = .Update, committed = true, toggle = e.toggle})
				testing.expect(t, !s.model_prefs_dirty)
			case .Rejected:
				e = drive(&s, Input{op = .Offer, revision = 2, ok = true})
				testing.expect(t, e.update)
				e = drive(&s, Input{op = .Update, committed = false, host = .Drop})
				testing.expect(t, e.rejected)
				testing.expect(t, s.model_prefs_dirty) // the rejection wrote nothing
				testing.expect_value(t, s.accepted, u64(1))
			case .Absent:
			}
			writes := 0
			for _ in 0 ..< 3 {
				e = drive(&s, Input{op = .Decide})
				testing.expect(t, !e.resync)
				if e.correct {
					writes += 1
					testing.expect(t, !e.toggle)
					drive(&s, Input{op = .Correct, committed = true, toggle = e.toggle})
				}
			}
			want := 0 if mode == .Confirming else 1
			testing.expectf(t, writes == want, "%v %v: %d authoritative writes, want %d", k, mode, writes, want)
			testing.expect(t, !s.model_prefs_dirty)
		}
	}
}

@(test)
behind_with_queued_open_corrects_before_resync :: proc(t: ^testing.T) {
	// Correction succeeds and the host is no longer behind: no resync at all.
	s := phase_state(.Draining)
	drive(&s, Input{op = .Source, command = .Open, attempt = 1})
	s.host_behind = true
	e := drive(&s, Input{op = .Decide})
	testing.expect(t, s.pending_open)
	testing.expect(t, e.correct && !e.toggle && !e.resync)
	e = drive(&s, Input{op = .Correct, committed = true, toggle = false, behind = false})
	testing.expect(t, !e.resync && !s.host_behind)
	e = drive(&s, Input{op = .Decide})
	testing.expect(t, !e.correct && !e.resync)

	// Correction leaves the host behind: exactly one resync, then it is spent.
	s = phase_state(.Draining)
	drive(&s, Input{op = .Source, command = .Open, attempt = 1})
	s.host_behind = true
	drive(&s, Input{op = .Decide})
	e = drive(&s, Input{op = .Correct, committed = true, toggle = false, behind = true})
	testing.expect(t, e.resync && !e.correct)
	e = drive(&s, Input{op = .Resync, ok = true, behind = false})
	testing.expect(t, !s.host_behind && e.fault == .None)
	e = drive(&s, Input{op = .Decide})
	testing.expect(t, !e.resync && !e.correct && s.pending_open)

	// A resync that leaves the host behind is a protocol fault, never a loop.
	s = phase_state(.Draining)
	drive(&s, Input{op = .Source, command = .Open, attempt = 1})
	s.host_behind = true
	drive(&s, Input{op = .Decide})
	drive(&s, Input{op = .Correct, committed = true, toggle = false, behind = true})
	drive(&s, Input{op = .Resync, ok = true, behind = true})
	testing.expect_value(t, s.terminal, Fault.Protocol)
}

@(test)
tray_quit_suppresses_host_writes_through_ended :: proc(t: ^testing.T) {
	s := phase_state(.Live)
	e := drive(&s, Input{op = .Pump, ok = true})
	testing.expect(t, e.poll)
	e = drive(&s, Input{op = .Poll, host = .Ok, consumed = true, committed = true, intent = Intent{kind = .Quit}})
	testing.expect(t, e.notify && e.intent.kind == .Quit)
	testing.expect(t, s.quitting && s.tray_model_closed && s.quit_source == .Tray)
	// Even with every reconciliation flag raised, nothing may be written afterwards.
	s.model_toggle = true
	s.model_prefs_dirty = true
	s.host_behind = true
	quiet :: proc(t: ^testing.T, w: Effects, where_: string) {
		testing.expectf(t, !w.update && !w.correct && !w.resync && !w.prepare && !w.apply, "%s wrote to the host or scene", where_)
	}
	for in_ in ([]Input{
		{op = .Decide},
		{op = .Offer, revision = 5, ok = true},
		{op = .Applied, ok = true, changed = true},
		{op = .Reply},
	}) {
		quiet(t, drive(&s, in_), "before Ended")
	}
	w := drive(&s, Input{op = .Ended, attempt = 1})
	testing.expect(t, w.retire)
	quiet(t, w, "Ended")
	w = drive(&s, Input{op = .Idle, attempt = 1})
	testing.expect(t, w.release)
	quiet(t, w, "Idle after Ended")
	drive(&s, Input{op = .Released, attempt = 1})
	quiet(t, drive(&s, Input{op = .Decide}), "after release")
	testing.expect(t, !desired(s))
}

@(test)
live_hook_failure_with_same_turn_open_defers_the_reopen :: proc(t: ^testing.T) {
	s := phase_state(.Live)
	e := drive(&s, Input{op = .Hook, attempt = 1, fault = .Attempt, changed = true})
	testing.expect(t, e.fault == .Attempt && !e.display)
	drive(&s, Input{op = .Source, command = .Open, attempt = 1})
	e = drive(&s, Input{op = .Decide})
	testing.expect(t, !e.apply && !e.prepare)
	testing.expect(t, s.pending_open)
	testing.expect_value(t, s.phase, Phase.Closing)
	testing.expect(t, !desired(s)) // labeled Open until admitted
	e = drive(&s, Input{op = .Reply})
	testing.expect_value(t, e.reply, Action.Close)
	testing.expect_value(t, s.serial, u64(1)) // no automatic retry while the loan is outstanding
}
