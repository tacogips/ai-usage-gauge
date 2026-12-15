#+test
package policy

import "core:testing"

drive :: proc(s: ^State, i: Input) -> Effects {
	e: Effects
	s^, e = step(s^, i)
	return e
}

started :: proc() -> State {
	s: State
	drive(&s, Input{op = .Init, ok = true})
	drive(&s, Input{op = .Attach, ok = true})
	drive(&s, Input{op = .Offer, revision = 1, ok = true})
	drive(&s, Input{op = .Update, committed = true})
	return s
}

open_attempt :: proc(s: ^State) {
	drive(s, Input{op = .Idle, attempt = s.serial})
	drive(s, Input{op = .Source, command = .Open, attempt = s.serial})
	drive(s, Input{op = .Decide})
	drive(s, Input{op = .Prepared, ok = true})
	drive(s, Input{op = .Correct, committed = true, toggle = true})
	drive(s, Input{op = .Reply})
}

@(test)
open_close_release_cycle :: proc(t: ^testing.T) {
	s := started()
	open_attempt(&s)
	testing.expect_value(t, s.phase, Phase.Issued)
	testing.expect_value(t, s.serial, u64(1))
	testing.expect_value(t, s.outstanding, u64(1))
	drive(&s, Input{op = .Live, attempt = 1})
	testing.expect_value(t, s.phase, Phase.Live)
	e := drive(&s, Input{op = .Ended, attempt = 1})
	testing.expect(t, e.retire)
	testing.expect_value(t, s.phase, Phase.Retired)
	testing.expect_value(t, s.ended, u64(1))
	e = drive(&s, Input{op = .Idle, attempt = 1})
	testing.expect(t, e.release)
	// Released before the claim does nothing; after it, one release.
	testing.expect_value(t, s.released, u64(0))
	drive(&s, Input{op = .Released, attempt = 1})
	testing.expect_value(t, s.released, u64(1))
	testing.expect_value(t, s.phase, Phase.Idle)
}

@(test)
release_requires_claim_and_ended :: proc(t: ^testing.T) {
	s := started()
	open_attempt(&s)
	drive(&s, Input{op = .Released, attempt = 1})
	testing.expect_value(t, s.released, u64(0))
	drive(&s, Input{op = .Live, attempt = 1})
	// An Idle boundary during a live loan is impossible: a protocol fault, no release.
	e := drive(&s, Input{op = .Idle, attempt = 1})
	testing.expect(t, !s.release_claimed && !e.release)
	testing.expect_value(t, e.fault, Fault.Protocol)
	testing.expect_value(t, s.released, u64(0))
}

@(test)
impossible_driver_boundaries_are_protocol_faults :: proc(t: ^testing.T) {
	// Stale or future stamps never act on another loan and are never silent.
	for op in ([]Op{.Live, .Draining, .Ended}) {
		s := started()
		open_attempt(&s)
		drive(&s, Input{op = .Live, attempt = 1})
		pre := s
		e := drive(&s, Input{op = op, attempt = 2})
		testing.expect_value(t, e.fault, Fault.Protocol)
		testing.expect(t, !e.retire && s.quitting && s.terminal == .Protocol)
		testing.expect_value(t, s.phase, pre.phase)
		testing.expect_value(t, s.outstanding, pre.outstanding)
		testing.expect_value(t, s.ended, pre.ended)
	}
	// A duplicate Ended finds no outstanding loan and cannot release anything.
	s := started()
	open_attempt(&s)
	drive(&s, Input{op = .Ended, attempt = 1})
	e := drive(&s, Input{op = .Ended, attempt = 1})
	testing.expect(t, !e.retire && !e.release)
	testing.expect_value(t, e.fault, Fault.Protocol)
	testing.expect_value(t, s.released, u64(0))
	// Idle with the wrong last serial is refused, with an outstanding loan too.
	s = started()
	e = drive(&s, Input{op = .Idle, attempt = 5})
	testing.expect_value(t, e.fault, Fault.Protocol)
	s = started()
	open_attempt(&s)
	e = drive(&s, Input{op = .Idle, attempt = 1})
	testing.expect_value(t, e.fault, Fault.Protocol)
}

@(test)
queued_reopen_stays_closed_labeled_until_admitted :: proc(t: ^testing.T) {
	s := started()
	open_attempt(&s)
	drive(&s, Input{op = .Live, attempt = 1})
	testing.expect(t, desired(s))
	drive(&s, Input{op = .Draining, attempt = 1})
	drive(&s, Input{op = .Source, command = .Open, attempt = 1})
	e := drive(&s, Input{op = .Decide})
	testing.expect(t, s.pending_open)
	// The queued reopen is labeled Open (toggle false) while draining.
	testing.expect(t, !desired(s))
	testing.expect(t, e.correct && !e.toggle)
	drive(&s, Input{op = .Correct, committed = true, toggle = false})
	drive(&s, Input{op = .Ended, attempt = 1})
	testing.expect(t, !desired(s))
	e = drive(&s, Input{op = .Idle, attempt = 1})
	testing.expect(t, e.release)
	drive(&s, Input{op = .Released, attempt = 1})
	drive(&s, Input{op = .Idle, attempt = 1})
	// Only the admission itself makes the desired toggle true.
	testing.expect(t, desired(s))
	e = drive(&s, Input{op = .Decide})
	testing.expect(t, e.prepare)
	testing.expect(t, desired(s))
}

@(test)
live_apply_reconciles_only_after_the_outcome :: proc(t: ^testing.T) {
	for ok in ([]bool{true, false}) {
		s := started()
		open_attempt(&s)
		drive(&s, Input{op = .Live, attempt = 1})
		// A newer accepted revision with an optimistic preference edit pending.
		drive(&s, Input{op = .Offer, revision = 2, ok = true})
		drive(&s, Input{op = .Update, committed = true, toggle = true})
		s.model_prefs_dirty = true
		e := drive(&s, Input{op = .Decide})
		testing.expect(t, e.apply)
		testing.expect(t, !e.correct && !e.resync)
		e = drive(&s, Input{op = .Applied, ok = ok, changed = true})
		testing.expect(t, e.correct)
		// A failed application forces the label false before the correction.
		testing.expect_value(t, e.toggle, ok)
		testing.expect_value(t, s.phase, Phase.Live if ok else Phase.Closing)
		testing.expect_value(t, e.display, ok)
	}
}

@(test)
prepared_and_ended_reconcile_dirty_and_behind :: proc(t: ^testing.T) {
	// Prepared success with a dirty preference edit, toggle already true.
	s := started()
	drive(&s, Input{op = .Idle, attempt = 0})
	drive(&s, Input{op = .Source, command = .Open, attempt = 0})
	drive(&s, Input{op = .Decide})
	s.model_toggle = true
	s.model_prefs_dirty = true
	e := drive(&s, Input{op = .Prepared, ok = true})
	testing.expect(t, e.correct && e.toggle)

	// Prepared failure with host behind and the label already false: resync.
	s = started()
	drive(&s, Input{op = .Idle, attempt = 0})
	drive(&s, Input{op = .Source, command = .Open, attempt = 0})
	drive(&s, Input{op = .Decide})
	s.host_behind = true
	e = drive(&s, Input{op = .Prepared, ok = false})
	testing.expect(t, e.rollback && e.resync && !e.correct)

	// Failed preparation after a dirty edit corrects once, to false.
	s = started()
	drive(&s, Input{op = .Idle, attempt = 0})
	drive(&s, Input{op = .Source, command = .Open, attempt = 0})
	drive(&s, Input{op = .Decide})
	s.model_prefs_dirty = true
	e = drive(&s, Input{op = .Prepared, ok = false})
	testing.expect(t, e.rollback && e.correct && !e.toggle)

	// Ended with behind host resyncs; with a dirty edit corrects first; never quitting.
	s = started()
	open_attempt(&s)
	s.model_toggle = false
	s.host_behind = true
	e = drive(&s, Input{op = .Ended, attempt = 1})
	testing.expect(t, e.retire && !e.correct)
	testing.expect(t, e.resync)

	s = started()
	open_attempt(&s)
	s.model_prefs_dirty = true
	e = drive(&s, Input{op = .Ended, attempt = 1})
	testing.expect(t, e.retire && e.correct && !e.toggle && !e.resync)

	s = started()
	open_attempt(&s)
	s.model_prefs_dirty = true
	s.host_behind = true
	drive(&s, Input{op = .Source, command = .Quit})
	e = drive(&s, Input{op = .Ended, attempt = 1})
	testing.expect(t, e.retire && !e.correct && !e.resync)
}

@(test)
quit_cancels_pending_during_drain :: proc(t: ^testing.T) {
	s := started()
	open_attempt(&s)
	drive(&s, Input{op = .Live, attempt = 1})
	drive(&s, Input{op = .Draining, attempt = 1})
	drive(&s, Input{op = .Source, command = .Open, attempt = 1})
	drive(&s, Input{op = .Decide})
	testing.expect(t, s.pending_open)
	drive(&s, Input{op = .Source, command = .Quit})
	testing.expect(t, s.quitting && !s.pending_open)
	e := drive(&s, Input{op = .Decide})
	testing.expect(t, !e.prepare && !e.correct && !e.resync && !e.update)
	e = drive(&s, Input{op = .Reply})
	testing.expect_value(t, e.reply, Action.Quit)
	// Quit still consumes the final Ended and never corrects or resyncs there.
	e = drive(&s, Input{op = .Ended, attempt = 1})
	testing.expect(t, e.retire && !e.correct && !e.resync)
}

@(test)
failed_preparation_needs_a_fresh_open :: proc(t: ^testing.T) {
	s := started()
	drive(&s, Input{op = .Idle})
	drive(&s, Input{op = .Source, command = .Open, attempt = 0})
	e := drive(&s, Input{op = .Decide})
	testing.expect(t, e.prepare)
	e = drive(&s, Input{op = .Prepared, ok = false})
	testing.expect(t, e.rollback)
	testing.expect_value(t, s.phase, Phase.Idle)
	testing.expect_value(t, s.serial, u64(0))
	testing.expect_value(t, s.first, Fault.Attempt)
	testing.expect_value(t, s.terminal, Fault.None)
	e = drive(&s, Input{op = .Reply})
	testing.expect_value(t, e.reply, Action.Wait)
	// No automatic retry.
	drive(&s, Input{op = .Idle})
	e = drive(&s, Input{op = .Decide})
	testing.expect(t, !e.prepare)
}

@(test)
exhausted_serial_quits :: proc(t: ^testing.T) {
	s := started()
	s.serial, s.ended, s.released = MAX, MAX, MAX
	drive(&s, Input{op = .Idle, attempt = MAX})
	drive(&s, Input{op = .Source, command = .Open, attempt = MAX})
	e := drive(&s, Input{op = .Decide})
	testing.expect(t, !e.prepare)
	testing.expect_value(t, e.fault, Fault.Exhausted)
	testing.expect(t, s.quitting)
	e = drive(&s, Input{op = .Reply})
	testing.expect_value(t, e.reply, Action.Quit)
	testing.expect_value(t, s.serial, MAX)
}

@(test)
hook_failure_closes_without_apply :: proc(t: ^testing.T) {
	s := started()
	open_attempt(&s)
	drive(&s, Input{op = .Live, attempt = 1})
	e := drive(&s, Input{op = .Hook, attempt = 1, fault = .Attempt, changed = true})
	testing.expect(t, !e.display)
	testing.expect_value(t, s.phase, Phase.Closing)
	drive(&s, Input{op = .Source, command = .Open, attempt = 1})
	e = drive(&s, Input{op = .Decide})
	testing.expect(t, !e.apply)
	e = drive(&s, Input{op = .Reply})
	testing.expect_value(t, e.reply, Action.Close)
}

@(test)
done_is_absorbing :: proc(t: ^testing.T) {
	s := State{phase = .Done}
	for op in Op {
		n, e := step(s, Input{op = op, ok = true, committed = true, attempt = 1})
		testing.expect(t, n == s && e == Effects{})
	}
}

// Deterministic random walk: structural invariants hold at every step.
@(test)
random_walk_invariants :: proc(t: ^testing.T) {
	x := u64(0x9E37_79B9_7F4A_7C15)
	next :: proc(x: ^u64) -> u64 {
		x^ ~= x^ << 13
		x^ ~= x^ >> 7
		x^ ~= x^ << 17
		return x^
	}
	for run in 0 ..< 200 {
		s := started()
		for _ in 0 ..< 60 {
			r := next(&x)
			i := Input {
				op        = Op(r % u64(len(Op))),
				attempt   = s.serial if (r >> 8) & 3 != 0 else s.serial + 1,
				revision  = s.accepted + (r >> 12) & 3,
				command   = Action((r >> 16) & 3),
				host      = Host_Result((r >> 20) % 3),
				intent    = Intent{kind = Kind((r >> 24) % u64(len(Kind)))},
				fault     = Fault((r >> 30) % 3),
				consumed  = (r >> 33) & 1 == 1,
				committed = (r >> 34) & 1 == 1,
				behind    = (r >> 35) & 3 == 3,
				toggle    = (r >> 36) & 1 == 1,
				quit      = (r >> 37) & 7 == 7,
				changed   = (r >> 38) & 1 == 1,
				ok        = (r >> 39) & 3 != 0,
				detached  = (r >> 40) & 1 == 1,
			}
			pre := s
			e := drive(&s, i)
			ok := s.released <= s.ended && s.ended <= s.serial && s.serial <= s.released + 1
			testing.expectf(t, ok, "run %d: counters R=%d E=%d I=%d after %v", run, s.released, s.ended, s.serial, i.op)
			if pre.phase == .Done {
				testing.expect(t, s == pre)
			}
			if pre.quitting {
				testing.expect(t, s.quitting && !e.update && !e.prepare && !e.resync && !e.apply)
			}
			if e.reply == .Open {
				testing.expect(t, i.op == .Reply && pre.phase == .Preparing && pre.prepared && !pre.quitting)
			}
			if pre.first != .None {
				testing.expect_value(t, s.first, pre.first)
			}
			if s.released != pre.released {
				testing.expect(t, i.op == .Released && pre.release_claimed && pre.phase == .Retired)
			}
		}
	}
}
