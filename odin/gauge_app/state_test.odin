#+test
package gauge_app

import "core:testing"

test_settings :: proc() -> Settings {
	return Settings{cycle = .Daily, refresh_secs = 60, pie_mask = BUDGET_BIT, ratio_mask = BUDGET_BIT, show_cost = true, enabled_mask = SRC_CLAUDE_BIT}
}

// Shared static slots standing in for the worker's heap Projection slots.
test_slots: [SLOT_COUNT]Projection

ok_result :: proc(id, epoch: u64, slot: i8 = 0) -> Result {
	return Result{id = id, epoch = epoch, outcome = .Ok, projection = &test_slots[slot], projection_slot = slot}
}

err_result :: proc(id, epoch: u64) -> Result {
	d: Diagnostic
	d.stage = .Scan
	set_reason(&d, "test error")
	return Result{id = id, epoch = epoch, outcome = .Err, diagnostic = d, projection_slot = 0}
}

@(test)
g6_vector_cancel_and_requeue :: proc(t: ^testing.T) {
	s := init_state(test_settings())
	e: Effects
	// Start -> dispatch job 1.
	s, e = step(s, Event{kind = .Start, binding_key = 7})
	testing.expect_value(t, e.dispatch, true)
	testing.expect_value(t, e.dispatch_job.id, u64(1))
	// Refresh burst while busy coalesces to one pending bit.
	s, _ = step(s, Event{kind = .Refresh})
	s, _ = step(s, Event{kind = .Refresh})
	s, _ = step(s, Event{kind = .Refresh})
	testing.expect_value(t, s.pending, true)
	// Cancel clears the preexisting trailing work.
	s, e = step(s, Event{kind = .Cancel})
	testing.expect_value(t, s.pending, false)
	testing.expect_value(t, s.canceled, true)
	testing.expect_value(t, e.publish, Publish_Kind.Canceled)
	// A subsequent Refresh can queue again.
	s, _ = step(s, Event{kind = .Refresh})
	testing.expect_value(t, s.pending, true)
	// Late success for the canceled job frees the slot but cannot publish;
	// the queued refresh dispatches exactly one follow-up (job 2).
	s, e = step(s, Event{kind = .Complete, result = ok_result(1, 1), binding_key = 7})
	testing.expect_value(t, e.retire_result, true)
	testing.expect_value(t, e.publish, Publish_Kind.None)
	testing.expect_value(t, s.status, Display_Status.Canceled)
	testing.expect_value(t, e.dispatch, true)
	testing.expect_value(t, e.dispatch_job.id, u64(2))
	testing.expect_value(t, s.accepted_data_job, u64(0))
	// Duplicate consumption of job 1 is inert.
	s2, edup := step(s, Event{kind = .Complete, result = ok_result(1, 1)})
	testing.expect_value(t, s2.issued_job, s.issued_job)
	testing.expect_value(t, edup.dispatch, false)
	testing.expect_value(t, edup.publish, Publish_Kind.None)
}

@(test)
g6_vector_edit_epoch_fencing :: proc(t: ^testing.T) {
	s := init_state(test_settings())
	e: Effects
	s, _ = step(s, Event{kind = .Start, binding_key = 1})
	// Query edit while busy: epoch bumps, old work signaled, one pending.
	patch := Patch{budget_set = true, budget_cents = 1000}
	s, e = step(s, Event{kind = .Edit_Query, patch = patch, configured = SRC_CLAUDE_BIT, binding_key = 1})
	testing.expect_value(t, s.settings_epoch, u64(2))
	testing.expect_value(t, e.signal_stop, true)
	testing.expect_value(t, e.publish, Publish_Kind.Loading)
	// Late success at the old epoch is fenced: no data, no Ready publish.
	s, e = step(s, Event{kind = .Complete, result = ok_result(1, 1), binding_key = 1})
	testing.expect_value(t, e.publish, Publish_Kind.None)
	testing.expect_value(t, s.accepted_data_job, u64(0))
	testing.expect_value(t, s.status, Display_Status.Loading)
	// The pending follow-up runs at the new epoch and can publish.
	testing.expect_value(t, e.dispatch, true)
	testing.expect_value(t, e.dispatch_job.epoch, u64(2))
	s, e = step(s, Event{kind = .Complete, result = ok_result(2, 2)})
	testing.expect_value(t, e.publish, Publish_Kind.Ready)
	testing.expect_value(t, s.accepted_data_job, u64(2))
	// Stale error at old epoch cannot overwrite Ready status.
	s3, estale := step(s, Event{kind = .Complete, result = err_result(1, 1)})
	testing.expect_value(t, s3.status, Display_Status.Ready)
	testing.expect_value(t, estale.publish, Publish_Kind.None)
}

@(test)
g6_vector_offer_reject_and_recovery :: proc(t: ^testing.T) {
	s := init_state(test_settings())
	e: Effects
	// Initial revision 1 is accepted by definition; offering with an
	// outstanding offer is inert.
	s, e = step(s, Event{kind = .Offer})
	testing.expect_value(t, e.offer_rev, u64(2))
	s, e = step(s, Event{kind = .Offer})
	testing.expect_value(t, e.offer_rev, u64(0))
	// First rejection: one bounded error replacement, still admitting.
	s, e = step(s, Event{kind = .Reject, revision = 2})
	testing.expect_value(t, s.outstanding_offer, u64(0))
	testing.expect_value(t, e.publish, Publish_Kind.Error)
	testing.expect_value(t, s.stopping, false)
	// Replacement offer strictly increases and can be acked.
	s, e = step(s, Event{kind = .Offer})
	testing.expect_value(t, e.offer_rev, u64(3))
	s, _ = step(s, Event{kind = .Ack, revision = 3})
	testing.expect_value(t, s.accepted_revision, u64(3))
}

@(test)
g6_vector_double_reject_stops :: proc(t: ^testing.T) {
	s := init_state(test_settings())
	e: Effects
	s, _ = step(s, Event{kind = .Offer}) // rev 2
	s, _ = step(s, Event{kind = .Reject, revision = 2})
	s, _ = step(s, Event{kind = .Offer}) // rev 3
	s, e = step(s, Event{kind = .Reject, revision = 3})
	testing.expect_value(t, s.stopping, true)
	testing.expect_value(t, e.stop, true)
}

@(test)
quit_is_absorbing :: proc(t: ^testing.T) {
	s := init_state(test_settings())
	e: Effects
	s, _ = step(s, Event{kind = .Start, binding_key = 1})
	s, e = step(s, Event{kind = .Quit})
	testing.expect_value(t, e.stop, true)
	testing.expect_value(t, e.signal_stop, true)
	// Nothing dispatches or publishes after quit.
	s, e = step(s, Event{kind = .Refresh, binding_key = 1})
	testing.expect_value(t, e.dispatch, false)
	s, e = step(s, Event{kind = .Complete, result = ok_result(1, 1), binding_key = 1})
	testing.expect_value(t, e.publish, Publish_Kind.None)
	testing.expect_value(t, e.dispatch, false)
}

@(test)
display_edit_never_advances_data :: proc(t: ^testing.T) {
	s := init_state(test_settings())
	e: Effects
	s, _ = step(s, Event{kind = .Start, binding_key = 1})
	s, _ = step(s, Event{kind = .Complete, result = ok_result(1, 1)})
	testing.expect_value(t, s.accepted_data_job, u64(1))
	patch := Patch{pie_set = true, pie_mask = 0}
	s, e = step(s, Event{kind = .Edit_Display, patch = patch, configured = SRC_CLAUDE_BIT})
	testing.expect_value(t, s.accepted_data_job, u64(1))
	testing.expect_value(t, s.settings_epoch, u64(1))
	testing.expect_value(t, s.settings.pie_mask, BUDGET_BIT) // empty pie normalized
	testing.expect_value(t, e.publish, Publish_Kind.Ready)
	testing.expect_value(t, e.dispatch, false)
}

@(test)
settings_validation_and_masks :: proc(t: ^testing.T) {
	testing.expect_value(t, normalize_pie_mask(0), BUDGET_BIT)
	testing.expect_value(t, normalize_pie_mask(CHART_LEGACY_MASK), BUDGET_BIT)
	testing.expect_value(t, normalize_ratio_mask(0), u32(0))
	testing.expect_value(t, normalize_ratio_mask(1 << 3 | 1 << 6 | 2), u32(2))

	c, ok := parse_budget_cents("10.00")
	testing.expect(t, ok && c == 1000)
	_, ok = parse_budget_cents("10")
	testing.expect(t, ok)
	_, ok = parse_budget_cents("0.01")
	testing.expect(t, ok)
	_, ok = parse_budget_cents("0")
	testing.expect(t, !ok)
	_, ok = parse_budget_cents("1.234")
	testing.expect(t, !ok)
	_, ok = parse_budget_cents("1e3")
	testing.expect(t, !ok)
	_, ok = parse_budget_cents("1000000.00")
	testing.expect(t, !ok)
	_, ok = parse_budget_cents("999999.99")
	testing.expect(t, ok)

	// All-disabled edit rejected atomically.
	s := test_settings()
	before := s
	_, applied := apply_patch(&s, Patch{enabled_set = true, enabled_mask = 0}, SRC_CLAUDE_BIT)
	testing.expect(t, !applied)
	testing.expect_value(t, s.enabled_mask, before.enabled_mask)
	// Bad interval rejected.
	_, applied = apply_patch(&s, Patch{refresh_set = true, refresh_secs = 0}, SRC_CLAUDE_BIT)
	testing.expect(t, !applied)
	_, applied = apply_patch(&s, Patch{refresh_set = true, refresh_secs = 3600}, SRC_CLAUDE_BIT)
	testing.expect(t, applied && s.refresh_secs == 3600)
}

@(test)
panel_keys_and_apply :: proc(t: ^testing.T) {
	s := test_settings()
	p: Panel_State
	panel_open(&p, s)
	testing.expect(t, p.active)
	// Type a budget into the focused field.
	for ch in "12.5" {
		k := Panel_Key{kind = .Dot} if ch == '.' else Panel_Key{kind = .Digit, digit = u8(ch)}
		_, _ = panel_key(&p, k, SRC_CLAUDE_BIT)
	}
	testing.expect_value(t, panel_budget_text(&p), "12.5")
	// Backspace removes the fraction digit.
	_, _ = panel_key(&p, Panel_Key{kind = .Backspace}, SRC_CLAUDE_BIT)
	testing.expect_value(t, panel_budget_text(&p), "12.")
	_, _ = panel_key(&p, Panel_Key{kind = .Digit, digit = '0'}, SRC_CLAUDE_BIT)
	testing.expect_value(t, panel_budget_text(&p), "12.0")
	// Tab to Interval, clear it, type 30.
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	testing.expect_value(t, p.focus, Panel_Focus.Interval)
	for _ in 0 ..< 4 { _, _ = panel_key(&p, Panel_Key{kind = .Backspace}, SRC_CLAUDE_BIT) }
	_, _ = panel_key(&p, Panel_Key{kind = .Digit, digit = '3'}, SRC_CLAUDE_BIT)
	_, _ = panel_key(&p, Panel_Key{kind = .Digit, digit = '0'}, SRC_CLAUDE_BIT)
	// Tab to Cycle, Space toggles weekly.
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	_, _ = panel_key(&p, Panel_Key{kind = .Space}, SRC_CLAUDE_BIT)
	testing.expect(t, p.cycle_weekly)
	// Advance to Apply and Return.
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT) // Sources
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT) // Apply
	testing.expect_value(t, p.focus, Panel_Focus.Apply)
	patch, eff := panel_key(&p, Panel_Key{kind = .Return}, SRC_CLAUDE_BIT)
	testing.expect_value(t, eff, Panel_Effect.Apply)
	testing.expect(t, patch.budget_set && patch.budget_cents == 1200)
	testing.expect(t, patch.refresh_set && patch.refresh_secs == 30)
	testing.expect_value(t, patch.cycle, Cycle_Kind.Weekly)
	// Escape closes and discards.
	_, eff = panel_key(&p, Panel_Key{kind = .Escape}, SRC_CLAUDE_BIT)
	testing.expect_value(t, eff, Panel_Effect.Close)
	testing.expect(t, !p.active)
}

@(test)
panel_invalid_apply_keeps_draft :: proc(t: ^testing.T) {
	p: Panel_State
	panel_open(&p, test_settings())
	// Focus Interval, clear to empty, jump to Apply via Return focus advance.
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	for _ in 0 ..< 4 { _, _ = panel_key(&p, Panel_Key{kind = .Backspace}, SRC_CLAUDE_BIT) }
	testing.expect_value(t, panel_interval_text(&p), "")
	// Move to Apply: Cycle, Sources, Apply.
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	_, eff := panel_key(&p, Panel_Key{kind = .Return}, SRC_CLAUDE_BIT)
	testing.expect_value(t, eff, Panel_Effect.None)
	testing.expect(t, p.error_len > 0)
	testing.expect(t, p.active)
}

@(test)
checked_counter_exhaustion_stops :: proc(t: ^testing.T) {
	// Job-id exhaustion: Start dispatch must stop, not wrap.
	s := init_state(test_settings())
	s.issued_job = max(u64)
	s2, e := step(s, Event{kind = .Start, binding_key = 1})
	testing.expect(t, s2.stopping && e.stop && !e.dispatch)
	// Epoch exhaustion: a valid query edit must stop instead of wrapping.
	s = init_state(test_settings())
	s.settings_epoch = max(u64)
	patch := Patch{budget_set = true, budget_cents = 1000}
	s2, e = step(s, Event{kind = .Edit_Query, patch = patch, configured = SRC_CLAUDE_BIT})
	testing.expect(t, s2.stopping && e.stop && !e.dispatch)
	// Revision exhaustion: Offer must stop instead of wrapping.
	s = init_state(test_settings())
	s.issued_revision = max(u64)
	s2, e = step(s, Event{kind = .Offer})
	testing.expect(t, s2.stopping && e.stop && e.offer_rev == 0)
}

@(test)
trace_replay_observables :: proc(t: ^testing.T) {
	// Replay a full G2-shaped trace through real step and assert every
	// observable effect in order (G6 replay oracle).
	s := init_state(test_settings())
	e1, e2, e3, e4, e5: Effects
	events := [][3]Event_Kind{{.Start, .Complete, .Offer}, {.Ack, .Refresh, .Complete}, {.Offer, .Ack, .Quit}}
	_ = events
	s, e1 = step(s, Event{kind = .Start, binding_key = 9})
	testing.expect(t, e1.dispatch && e1.dispatch_job.id == 1)
	s, e2 = step(s, Event{kind = .Complete, result = ok_result(1, 1), now_mono = 100})
	testing.expect_value(t, e2.publish, Publish_Kind.Ready)
	testing.expect_value(t, s.deadline_secs, i64(160))
	s, e3 = step(s, Event{kind = .Offer})
	testing.expect_value(t, e3.offer_rev, u64(2))
	s, _ = step(s, Event{kind = .Ack, revision = 2})
	testing.expect_value(t, s.accepted_revision, u64(2))
	testing.expect(t, due_now(s, 160))
	s, e4 = step(s, Event{kind = .Due, now_mono = 160, binding_key = 9})
	testing.expect(t, e4.dispatch && e4.dispatch_job.id == 2)
	s, _ = step(s, Event{kind = .Complete, result = ok_result(2, 1), now_mono = 170})
	testing.expect_value(t, s.accepted_data_job, u64(2))
	s, e5 = step(s, Event{kind = .Quit})
	testing.expect(t, e5.stop)
}

typed_result :: proc(id, epoch: u64, outcome: Outcome, slot: i8) -> Result {
	r := Result{id = id, epoch = epoch, outcome = outcome, projection_slot = slot}
	if outcome == .Ok { r.projection = &test_slots[slot] }
	return r
}

// Retain A in slot 0 by completing job 1, then start job 2 (slot 1) and
// queue a third via Refresh.
@(private)
retained_a_running_b_queued_c :: proc() -> (State, Effects) {
	s := init_state(test_settings())
	e: Effects
	s, _ = step(s, Event{kind = .Start, binding_key = 7})
	s, e = step(s, Event{kind = .Complete, result = ok_result(1, 1, 0), binding_key = 7})
	s, _ = step(s, Event{kind = .Refresh, binding_key = 7}) // B dispatches
	s, e = step(s, Event{kind = .Refresh, binding_key = 7}) // C queues
	return s, e
}

@(test)
slot_accepted_ok_retains_new_and_releases_old :: proc(t: ^testing.T) {
	s := init_state(test_settings())
	e: Effects
	s, _ = step(s, Event{kind = .Start, binding_key = 7})
	testing.expect_value(t, s.retained_slot, SLOT_NONE)
	s, e = step(s, Event{kind = .Complete, result = ok_result(1, 1, 0), binding_key = 7})
	testing.expect(t, e.retire_result && e.retain_slot == 0 && e.release_slot == SLOT_NONE)
	testing.expect(t, s.has_projection && s.retained_slot == 0 && s.last_projection == &test_slots[0])
	s, _ = step(s, Event{kind = .Refresh, binding_key = 7})
	s, e = step(s, Event{kind = .Complete, result = ok_result(2, 1, 1), binding_key = 7})
	testing.expect(t, e.retain_slot == 1 && e.release_slot == 0)
	testing.expect(t, s.retained_slot == 1 && s.last_projection == &test_slots[1])
}

@(test)
slot_rejected_outcomes_release_lent_slot_before_redispatch :: proc(t: ^testing.T) {
	cases := [3]Outcome{.Canceled, .Err, .Ok}
	for outcome, ci in cases {
		s, _ := retained_a_running_b_queued_c()
		testing.expect(t, s.busy && s.pending && s.retained_slot == 0 && s.issued_job == 2)
		epoch := s.running_epoch
		if ci == 2 {
			// Stale epoch: an accepted-looking Ok after a query edit.
			s, _ = step(s, Event{kind = .Edit_Query, configured = SRC_CLAUDE_BIT, binding_key = 7, patch = Patch{cycle_set = true, cycle = .Weekly}})
			testing.expect(t, s.settings_epoch == epoch+1)
		}
		keep := s.last_projection
		e: Effects
		s, e = step(s, Event{kind = .Complete, result = typed_result(2, epoch, outcome, 1), binding_key = 7})
		testing.expect(t, e.retire_result)
		testing.expect_value(t, e.release_slot, i8(1)) // exact lent slot, never the retained one
		testing.expect_value(t, e.retain_slot, SLOT_NONE)
		testing.expect(t, e.dispatch && e.dispatch_job.id == 3) // queued C starts after the release
		testing.expect(t, s.retained_slot == 0 && s.last_projection == keep && keep == &test_slots[0])
		if ci != 2 { testing.expect(t, s.has_projection) }
	}
}

@(test)
slot_mismatched_and_duplicate_completions_are_inert :: proc(t: ^testing.T) {
	s, _ := retained_a_running_b_queued_c()
	before := s
	e: Effects
	s, e = step(s, Event{kind = .Complete, result = typed_result(9, 1, .Ok, 1)})
	testing.expect(t, !e.retire_result && e.release_slot == SLOT_NONE && e.retain_slot == SLOT_NONE && !e.dispatch)
	testing.expect(t, s.retained_slot == before.retained_slot && s.busy == before.busy)
	s, e = step(s, Event{kind = .Complete, result = typed_result(2, 1, .Ok, 1), binding_key = 7})
	testing.expect(t, e.retire_result && e.retain_slot == 1 && e.release_slot == 0)
	dup := s
	s, e = step(s, Event{kind = .Complete, result = typed_result(2, 1, .Ok, 1)})
	testing.expect(t, !e.retire_result && e.release_slot == SLOT_NONE && e.retain_slot == SLOT_NONE)
	testing.expect(t, s.retained_slot == dup.retained_slot)
}

@(test)
slot_quit_retires_matched_completion_without_dispatch :: proc(t: ^testing.T) {
	outcomes := [3]Outcome{.Ok, .Err, .Canceled}
	for outcome in outcomes {
		s, _ := retained_a_running_b_queued_c()
		e: Effects
		s, e = step(s, Event{kind = .Quit})
		testing.expect(t, s.stopping && !s.pending && e.signal_stop && e.stop)
		s, e = step(s, Event{kind = .Complete, result = typed_result(2, 1, outcome, 1)})
		testing.expect(t, e.retire_result && !e.dispatch)
		testing.expect_value(t, e.release_slot, i8(1))
		testing.expect_value(t, e.retain_slot, SLOT_NONE)
		testing.expect(t, s.retained_slot == 0 && s.last_projection == &test_slots[0] && s.has_projection)
		// Retired exactly once.
		_, e = step(s, Event{kind = .Complete, result = typed_result(2, 1, outcome, 1)})
		testing.expect(t, !e.retire_result && e.release_slot == SLOT_NONE)
	}
}

@(test)
step_ptr_matches_step :: proc(t: ^testing.T) {
	a := init_state(test_settings())
	b := a
	ev := Event{kind = .Start, binding_key = 7}
	a2, ea := step(a, ev)
	eb := step_ptr(&b, &ev)
	testing.expect(t, a2.busy == b.busy && a2.issued_job == b.issued_job && ea.dispatch == eb.dispatch)
}
