#+test
#+build darwin
package main

import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import gauge ".."
import ra "../../resident_app"
import tm "../../tray_model"

// G3 (headless part): tray intents route through the production
// app_action/apply_intent path into gauge_app.step. The worker thread
// is not started here; dispatch only stores the single request slot,
// which is enough to observe coordinator-visible effects.

make_ctx :: proc(t: ^testing.T) -> ^Ctx {
	c := new(Ctx, context.allocator)
	testing.expect(t, c != nil)
	c.allocator = context.allocator
	c.offered_idx = -1
	c.configured_mask = gauge.SRC_CLAUDE_BIT | gauge.SRC_CODEX_BIT
	c.state = gauge.init_state(gauge.default_settings(c.configured_mask))
	testing.expect(t, gauge.init_worker(&c.worker, &c.cfg, context.allocator))
	return c
}

free_ctx :: proc(c: ^Ctx) {
	limits_worker_stop(&c.limits_worker)
	gauge.destroy_worker(&c.worker)
	free(c, context.allocator)
}

// Reversible fake launch-at-login adapter (B2/B5): `set` returns
// set_value and (when apply_on_set) makes get_value follow, so a
// mismatch fake can return one value while readback shows another.
Fake_Launch :: struct {
	get_value:    gauge.Launch_Login,
	set_value:    gauge.Launch_Login,
	apply_on_set: bool,
	set_calls:    int,
}

fake_launch_get :: proc(ctx: rawptr) -> gauge.Launch_Login {
	return (^Fake_Launch)(ctx).get_value
}

fake_launch_set :: proc(ctx: rawptr, on: bool) -> gauge.Launch_Login {
	f := (^Fake_Launch)(ctx)
	f.set_calls += 1
	_ = on
	if f.apply_on_set { f.get_value = f.set_value }
	return f.set_value
}

make_fake_launch_ctx :: proc(t: ^testing.T, fake: ^Fake_Launch) -> ^Ctx {
	c := make_ctx(t)
	c.launch = gauge.Launch_Adapter{get = fake_launch_get, set = fake_launch_set, ctx = fake}
	return c
}

@(test)
intent_display_edits_are_atomic_and_epoch_stable :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	epoch0 := c.state.settings_epoch
	apply_intent(c, tm.Intent{kind = .SetShowCost, flag = false})
	testing.expect(t, !c.state.settings.show_cost)
	apply_intent(c, tm.Intent{kind = .SetPieMask, mask = 0})
	testing.expect_value(t, c.state.settings.pie_mask, u32(gauge.BUDGET_BIT))
	testing.expect_value(t, c.state.settings_epoch, epoch0)
	testing.expect(t, !c.state.busy) // display edits never dispatch
}

@(test)
intent_launch_unavailable_keeps_checkbox_with_visible_feedback :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.Unavailable)
	testing.expect(t, c.feedback_len > 0)
	testing.expect(t, c.panel.feedback_len > 0)
}

@(test)
intent_open_settings_and_refresh :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	testing.expect(t, c.panel.active && c.open_requested)
	apply_intent(c, tm.Intent{kind = .Refresh})
	testing.expect(t, c.state.busy)
}

// B3: closing the dashboard window discards the settings draft (and an
// attempt advance does too), so reopening shows the dashboard, not a
// stale draft. Driven through the production app_next turns.
@(test)
intent_panel_draft_discarded_on_close_and_attempt_advance :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	testing.expect(t, c.panel.active)
	_ = app_next(ra.View{phase = .Live, attempt = 7}, c)
	testing.expect(t, c.panel.active)
	gauge.panel_set_feedback(&c.panel, "draft-marker")
	_ = app_next(ra.View{phase = .Live, attempt = 7}, c)
	testing.expect(t, c.panel.active) // same live attempt keeps the draft
	_ = app_next(ra.View{phase = .Closing, attempt = 7, closed_attempt = 7}, c)
	testing.expect(t, !c.panel.active) // the owning close discards it
	// Reopen on a new attempt; advancing the attempt discards again.
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	_ = app_next(ra.View{phase = .Live, attempt = 9}, c)
	testing.expect(t, c.panel.active)
	_ = app_next(ra.View{phase = .Live, attempt = 10}, c)
	testing.expect(t, !c.panel.active)
}

// B5: SetRatioMask and the coupled SetBudgetDisplay are atomic
// display edits (epoch stable, never dispatch); ClearRefreshOverride
// rearms the deadline and refreshes.
@(test)
intent_ratio_budget_display_and_clear_override :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	epoch0 := c.state.settings_epoch
	apply_intent(c, tm.Intent{kind = .SetRatioMask, mask = (1 << 0) | (1 << 3) | (1 << 6)})
	// Legacy bits 3|6 stripped by normalization; bit 0 kept.
	testing.expect_value(t, c.state.settings.ratio_mask, u32(1))
	testing.expect_value(t, c.state.settings_epoch, epoch0)
	testing.expect(t, !c.state.busy)
	ratio0 := c.state.settings.ratio_mask
	apply_intent(c, tm.Intent{kind = .SetBudgetDisplay, mask = (1 << 1), flag = true})
	testing.expect_value(t, c.state.settings.ratio_mask, u32(1 << 1))
	testing.expect(t, c.state.settings.ratio_mask != ratio0)
	testing.expect(t, c.state.settings.cost_only)
	testing.expect_value(t, c.state.settings_epoch, epoch0)
	c.state.deadline_secs = 1
	apply_intent(c, tm.Intent{kind = .ClearRefreshOverride})
	testing.expect(t, c.state.deadline_secs > 1) // rearmed from monotonic now
	testing.expect(t, c.state.busy) // and a refresh was dispatched
}

// B2: the injected fake adapter drives On -> Off -> Requires_Approval
// reversibly through readback; a set/readback mismatch keeps the old
// setting and shows feedback.
@(test)
intent_fake_launch_adapter_reversible_and_mismatch :: proc(t: ^testing.T) {
	fake := Fake_Launch{get_value = .Off, set_value = .On, apply_on_set = true}
	c := make_fake_launch_ctx(t, &fake)
	defer free_ctx(c)
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.On)
	testing.expect_value(t, c.feedback_len, u8(0))
	fake.set_value = .Off
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = false})
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.Off)
	fake.set_value = .Requires_Approval
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.Requires_Approval)
	// Mismatch: set claims On, readback still Off -> unchanged + feedback.
	fake.apply_on_set = false
	fake.get_value = .Off
	fake.set_value = .On
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.Requires_Approval)
	testing.expect(t, c.feedback_len > 0)
	testing.expect(t, strings.contains(ctx_feedback(c), "could not be confirmed"))
}

// B2: unavailable-launch feedback survives into Ready (with spend
// kept) and Loading snapshots via tray.error, and is not wiped.
@(test)
intent_ready_and_loading_keep_feedback_with_spend :: proc(t: ^testing.T) {
	c := make_ctx(t) // zero adapter => Unavailable
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	proj := new(gauge.Projection)
	defer free(proj)
	proj.has_spend = true
	proj.spend.mag = 150
	proj.spend.scale = 2
	c.state.last_projection = proj
	c.state.has_projection = true
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect(t, c.feedback_len > 0)
	// Ready: sample present AND tray.error carries the feedback.
	c.state.status = .Ready
	testing.expect(t, build_snapshot(c, 0, 2))
	testing.expect(t, c.banks[0].snap.tray.sample.present)
	testing.expect(t, c.banks[0].snap.tray.error.present)
	testing.expect(t, strings.contains(c.banks[0].snap.tray.error.value, "unavailable"))
	testing.expect(t, c.feedback_len > 0) // not wiped by the Ready build
	bank_free(&c.banks[0], c.allocator)
	// Loading: tray.error carries it, sample absent.
	c.state.status = .Loading
	testing.expect(t, build_snapshot(c, 0, 3))
	testing.expect(t, !c.banks[0].snap.tray.sample.present)
	testing.expect(t, c.banks[0].snap.tray.error.present)
	testing.expect(t, strings.contains(c.banks[0].snap.reason, "unavailable"))
}

// B2: launch feedback never masks a real Error (with unpriced/
// malformed counts) or the Canceled text, and lifecycle progress
// (Refresh, then a publishing Complete) clears the transient warning.
@(test)
intent_launch_feedback_never_masks_real_error_and_clears :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect(t, c.feedback_len > 0)
	// Real Error diagnostic outranks feedback.
	c.state.status = .Error
	c.state.has_error = true
	c.state.last_error = gauge.Diagnostic{stage = .Quality, code = 3, unpriced = 7, malformed = 2}
	{
		text := "Some usage has no price; totals withheld [unpriced=7 malformed=2]"
		copy(c.state.last_error.reason[:], text)
		c.state.last_error.reason_len = u8(len(text))
	}
	testing.expect(t, build_snapshot(c, 0, 2))
	testing.expect(t, strings.contains(c.banks[0].snap.reason, "[unpriced=7 malformed=2]"))
	testing.expect(t, !strings.contains(c.banks[0].snap.reason, "unavailable"))
	testing.expect(t, c.banks[0].snap.tray.error.present)
	bank_free(&c.banks[0], c.allocator)
	// Canceled text outranks feedback.
	c.state.status = .Canceled
	testing.expect(t, build_snapshot(c, 0, 3))
	testing.expect_value(t, c.banks[0].snap.reason, "Refresh canceled; choose Refresh to retry")
	bank_free(&c.banks[0], c.allocator)
	// Refresh is lifecycle progress: feedback cleared immediately.
	apply_intent(c, tm.Intent{kind = .Refresh})
	testing.expect_value(t, c.feedback_len, u8(0))
	testing.expect(t, c.state.busy)
	// A publishing Complete also clears feedback set after dispatch.
	set_ctx_feedback(c, "Launch at login unavailable in this build; setting unchanged")
	res: gauge.Result
	res.id = c.state.issued_job
	res.epoch = c.state.running_epoch
	res.outcome = .Ok
	done := new(gauge.Projection)
	defer free(done)
	done.has_spend = true
	done.spend.mag = 150
	done.spend.scale = 2
	res.projection = done
	_ = do_step(c, gauge.Event{kind = .Complete, result = res, now_mono = 100})
	testing.expect_value(t, c.feedback_len, u8(0))
	testing.expect_value(t, c.state.status, gauge.Display_Status.Ready)
	// Ready snapshot after clearing carries no tray warning.
	testing.expect(t, build_snapshot(c, 0, 4))
	testing.expect(t, c.banks[0].snap.tray.sample.present)
	testing.expect(t, !c.banks[0].snap.tray.error.present)
}

// B4: reopen during close shows a FRESH settings panel, never the
// discarded draft.
@(test)
intent_reopen_during_close_shows_fresh_panel :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	_ = app_next(ra.View{phase = .Live, attempt = 7}, c)
	testing.expect(t, c.panel.active)
	gauge.panel_set_feedback(&c.panel, "draft-marker")
	_ = app_next(ra.View{phase = .Closing, attempt = 7, closed_attempt = 7}, c)
	testing.expect(t, !c.panel.active) // close discarded the draft
	// Reopen requested while still Closing.
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	testing.expect(t, c.panel.active && c.open_requested)
	out := app_next(ra.View{phase = .Closing, attempt = 7}, c)
	testing.expect_value(t, out.command, ra.Command.Open)
	// The reopened Live attempt keeps the fresh panel, not the draft.
	_ = app_next(ra.View{phase = .Live, attempt = 7}, c)
	testing.expect(t, c.panel.active)
	testing.expect(t, !strings.contains(string(c.panel.feedback[:c.panel.feedback_len]), "draft-marker"))
}

// N5: at issued_revision == max(u64), app_next still steps Offer into
// the exhaustion stop instead of silently skipping publication.
@(test)
intent_offer_at_revision_max_steps_into_stop :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	c.state.issued_revision = max(u64)
	c.publish_pending = true
	_ = app_next(ra.View{}, c)
	testing.expect(t, c.state.stopping)
	testing.expect_value(t, c.state.outstanding_offer, u64(0))
}

// B5: native quit during work latches stopping through app_next; a
// Behind (stale accepted_revision) ordinary view resyncs without a
// protocol fault, while a foreign accepted revision faults to Quit.
@(test)
intent_quit_during_work_and_behind_resync :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	apply_intent(c, tm.Intent{kind = .Refresh})
	testing.expect(t, c.state.busy)
	_ = app_next(ra.View{quitting = true}, c)
	testing.expect(t, c.state.stopping && c.quit_sent)

	c2 := make_ctx(t)
	defer {
		bank_free(&c2.banks[0], c2.allocator)
		bank_free(&c2.banks[1], c2.allocator)
		free_ctx(c2)
	}
	// Behind/resync (Pass-3 B4): resident accepted (3) lags the
	// coordinator's accepted (5) with NO offer outstanding. This is
	// not a fault: app_next must publish a fresh higher-revision
	// offer (rev 6) that resyncs the resident, emitting a
	// replacement snapshot this same turn.
	c2.state.accepted_revision = 5
	c2.state.issued_revision = 5
	c2.publish_pending = true
	out_behind := app_next(ra.View{accepted_revision = 3}, c2)
	testing.expect(t, !c2.state.stopping)
	testing.expect_value(t, c2.offered_rev, u64(6))
	testing.expect_value(t, c2.state.outstanding_offer, u64(6))
	testing.expect(t, out_behind.replacement != nil)
	testing.expect_value(t, out_behind.replacement.revision, u64(6))
	// Foreign accepted revision with an offer outstanding IS a fault.
	c2.offered_rev = 9
	c2.offered_idx = 1
	_ = app_next(ra.View{accepted_revision = 7}, c2)
	testing.expect(t, c2.state.stopping)
}

// B4/G5: synchronous admission rejection through app_next. Offer
// rev 2 is not accepted (resident still at rev 1) -> Reject gives
// one bounded error replacement rev 3; rev 3 is also not accepted
// -> second Reject stops and emits Quit the same turn (N1).
@(test)
intent_app_next_reject_bounded_retry_then_quit :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	c.publish_pending = true
	out1 := app_next(ra.View{accepted_revision = 1}, c)
	testing.expect_value(t, c.offered_rev, u64(2))
	testing.expect(t, out1.replacement != nil && out1.replacement.revision == 2)
	testing.expect(t, !c.state.stopping && !c.state.error_retry_used)
	// Resident never accepted rev 2: Reject -> bounded retry rev 3.
	out2 := app_next(ra.View{accepted_revision = 1}, c)
	testing.expect(t, c.state.error_retry_used)
	testing.expect_value(t, c.offered_rev, u64(3))
	testing.expect(t, out2.replacement != nil && out2.replacement.revision == 3)
	testing.expect(t, !c.state.stopping)
	// Still not accepted: second Reject stops fail-closed with Quit.
	out3 := app_next(ra.View{accepted_revision = 1}, c)
	testing.expect(t, c.state.stopping)
	testing.expect_value(t, out3.command, ra.Command.Quit)
	testing.expect_value(t, c.state.outstanding_offer, u64(0))
}

// B4/G5: bank allocation failure during publication is an
// admission rejection (want_quit), never a stranded offer or a
// crash. Swept over budgets 0..8 so every fill_ready unwind path
// (days / offsets / sessions) fails cleanly and budgets >= the
// three allocations succeed; a later build succeeds too.
@(test)
intent_bank_allocation_failure_rejects_admission :: proc(t: ^testing.T) {
	for budget in 0 ..< 8 {
		c := make_ctx(t)
		proj := new(gauge.Projection)
		defer free(proj)
		proj.has_spend = true
		proj.spend.mag = 150
		proj.spend.scale = 2
		proj.cell_count = 2
		copy(proj.pool[:], "ClCo")
		proj.used = 4
		proj.cells[0].key[1] = {0, 2}
		proj.cells[1].key[1] = {2, 2}
		c.state.last_projection = proj
		c.state.has_projection = true
		c.state.status = .Ready
		fa := Bank_Fail_State{budget = budget, backing = context.allocator}
		bad := mem.Allocator{procedure = bank_fail_alloc, data = &fa}
		good := c.allocator
		c.allocator = bad
		c.publish_pending = true
		out := app_next(ra.View{}, c)
		if budget < 3 {
			// days / offsets / sessions allocation point: fail closed.
			testing.expect(t, c.want_quit || out.command == .Quit)
			testing.expect_value(t, c.state.outstanding_offer, u64(0))
			testing.expect_value(t, c.offered_rev, u64(0))
			c.allocator = good
			c.want_quit = false
			testing.expect(t, build_snapshot(c, 1, 7))
		} else {
			testing.expect(t, !c.want_quit)
			testing.expect_value(t, c.state.outstanding_offer, u64(2))
			testing.expect(t, out.replacement != nil)
		}
		c.allocator = good
		bank_free(&c.banks[0], good)
		bank_free(&c.banks[1], good)
		free_ctx(c)
	}
}

// B5: Error/Canceled snapshots must carry an absent tray sample (no stale
// spend leak from a prior success); the Ready control keeps it present.
@(test)
intent_error_and_canceled_snapshots_have_absent_tray_sample :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	proj := new(gauge.Projection)
	defer free(proj)
	proj.has_spend = true
	proj.spend.mag = 150
	proj.spend.scale = 2
	c.state.last_projection = proj
	c.state.has_projection = true

	c.state.status = .Ready
	testing.expect(t, build_snapshot(c, 0, 2))
	testing.expect(t, c.banks[0].snap.tray.sample.present)
	bank_free(&c.banks[0], c.allocator)

	c.state.status = .Error
	c.state.has_error = true
	testing.expect(t, build_snapshot(c, 0, 3))
	testing.expect_value(t, c.banks[0].snap.content, ra.Content.Error)
	testing.expect(t, !c.banks[0].snap.tray.sample.present)
	testing.expect(t, c.banks[0].snap.tray.error.present)
	bank_free(&c.banks[0], c.allocator)

	c.state.status = .Canceled
	testing.expect(t, build_snapshot(c, 0, 4))
	testing.expect_value(t, c.banks[0].snap.content, ra.Content.Error)
	testing.expect(t, !c.banks[0].snap.tray.sample.present)
	testing.expect(t, c.banks[0].snap.tray.error.present)
}

// Counting allocator that fails allocations after `budget` successes
// (bank-allocation sweep, B5); frees delegate to the backing allocator.
Bank_Fail_State :: struct {
	budget:  int,
	backing: mem.Allocator,
}

bank_fail_alloc :: proc(
	data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
	old_ptr: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	st := cast(^Bank_Fail_State)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if st.budget <= 0 { return nil, .Out_Of_Memory }
		st.budget -= 1
	}
	return st.backing.procedure(st.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

@(test)
ready_bank_owns_identity_after_worker_reuse :: proc(t: ^testing.T) {
	c := new(Ctx)
	defer free(c)
	c.allocator = context.allocator
	p := new(gauge.Projection)
	defer free(p)
	p.cell_count = 1
	p.used = 65_550
	copy(p.pool[65_536:], "macClaudeModel")
	p.cells[0].key = {{65_536, 3}, {65_539, 6}, {65_545, 5}}
	b := &c.banks[0]
	defer bank_free(b, c.allocator)
	if !fill_ready(c, b, p) { testing.expect(t, false); return }
	p.pool = {}
	rows := b.snap.source.sessions
	testing.expect(t, len(rows) == 1 && rows[0].machine == "mac" &&
		rows[0].agent == "Claude" && rows[0].model == "Model")
	p.used -= 1
	testing.expect(t, !fill_ready(c, &c.banks[1], p))
	testing.expect(t, c.banks[1].sessions == nil && rows[0].model == "Model")
}

@(test)
startup_route_once :: proc(t: ^testing.T) {
	for mode in gauge.Launch_Mode {
		c := make_ctx(t)
		defer free_ctx(c)
		defer free_banks(c)
		c.cfg.launch_mode = mode
		first := app_next(ra.View{phase = .Idle}, c)
		testing.expect(t, (first.command == .Open) == (mode != .Menu_Only))
		testing.expect(t, first.panel.active == (mode == .Settings || mode == .Menu_Settings))
		testing.expect(t,first.panel.usage_open == (mode == .Menu_Settings))
		next := app_next(ra.View{phase = .Idle}, c)
		testing.expect(t, next.command != .Open)
	}
}

@(test)
settings_pointer_shares_keyboard_draft :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	original := c.panel.enabled_mask
	apply_panel_key(c, {kind = .Pointer, target = .Interval})
	testing.expect(t, c.panel.focus == .Interval)
	apply_panel_key(c, {kind = .Pointer, target = .Cycle})
	testing.expect(t, c.panel.cycle_weekly)
	apply_panel_key(c, {kind = .Space, submitted_draft_focus = .Cycle})
	testing.expect(t, !c.panel.cycle_weekly)
	apply_panel_key(c, {kind = .Pointer, target = .Codex})
	testing.expect(t, c.panel.enabled_mask == (original ~ gauge.SRC_CODEX_BIT))
	apply_panel_key(c, {kind = .Digit, digit = '2'})
	testing.expect(t, c.panel.enabled_mask == original)
	apply_panel_key(c, {kind = .Pointer, target = .Agy})
	testing.expect(t, c.panel.enabled_mask == original)
	apply_panel_key(c, {kind = .Pointer, target = .Back})
	testing.expect(t, !c.panel.active)
}

@(test)
intent_close_discards_draft_and_pending_keys :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	defer free_banks(c)
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	_ = app_next(ra.View{phase = .Live, attempt = 7}, c)
	apply_panel_key(c, {kind = .Pointer, target = .Interval})
	apply_panel_key(c, {kind = .Digit, digit = '2'})
	c.open_requested = true
	c.usage_open = true
	c.usage_focus = 1
	gauge.panel_set_feedback(&c.panel, "unsaved")
	saved := c.state.settings
	v := ra.View{phase = .Live, attempt = 7, closed_attempt = 7, panel_key_count = 1}
	v.panel_keys[0] = {kind = .Return, attempt = 7, epoch = c.interaction_epoch, usage_open = true}
	out := app_next(v, c)
	testing.expect(t, !c.panel.active && !c.usage_open && c.usage_focus == 0)
	testing.expect(t, !c.open_requested && c.panel_attempt == 0 && c.feedback_len == 0)
	testing.expect(t, out.command != .Open && c.state.settings == saved)
}

// W3-PANEL-CLOSING-ACTIVE: repeated Tray > Settings while the owning window is
// Closing detaches an already-active panel (draft intact) from the closing
// attempt, so windowClosed cannot wipe it and the next Live attempt claims it.
@(test)
intent_active_settings_survives_closing_reopen_with_draft :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	apply_intent(c, tm.Intent{kind = .OpenSettings}, ra.View{phase = .Live, attempt = 7})
	_ = app_next(ra.View{phase = .Live, attempt = 7}, c)
	testing.expect_value(t, c.panel_attempt, u64(7))
	c.panel.budget_edited, c.panel.budget_text[0], c.panel.budget_len = true, '7', 1
	c.panel.budget_blank = false
	// Closing: the repeated open detaches the panel from attempt 7.
	apply_intent(c, tm.Intent{kind = .OpenSettings}, ra.View{phase = .Closing, attempt = 7})
	testing.expect(t, c.panel.active)
	testing.expect_value(t, c.panel_attempt, u64(0))
	testing.expect(t, c.panel.budget_edited && c.panel.budget_text[0] == '7') // draft preserved
	_ = app_next(ra.View{phase = .Closing, attempt = 7, closed_attempt = 7}, c)
	testing.expect(t, c.panel.active && c.panel.budget_edited && c.panel.budget_text[0] == '7')
	// The next Live attempt claims the panel with the draft intact.
	_ = app_next(ra.View{phase = .Live, attempt = 8}, c)
	testing.expect(t, c.panel.active && c.panel.budget_edited)
	testing.expect_value(t, c.panel_attempt, u64(8))
}

@(test)
intent_ordinary_owning_close_discards_panel_and_draft :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	apply_intent(c, tm.Intent{kind = .OpenSettings}, ra.View{phase = .Live, attempt = 7})
	_ = app_next(ra.View{phase = .Live, attempt = 7}, c)
	c.panel.budget_edited = true
	// Bare Closing is not yet the close; the owning windowClosed is.
	_ = app_next(ra.View{phase = .Closing, attempt = 7}, c)
	testing.expect(t, c.panel.active)
	_ = app_next(ra.View{phase = .Closing, attempt = 7, closed_attempt = 7}, c)
	testing.expect(t, !c.panel.active && !c.panel.budget_edited)
	testing.expect_value(t, c.panel_attempt, u64(0))
}

@(test)
intent_open_settings_while_live_keeps_draft_and_attempt :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer {
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
	v := ra.View{phase = .Live, attempt = 7}
	apply_intent(c, tm.Intent{kind = .OpenSettings}, v)
	_ = app_next(v, c)
	c.panel.budget_edited = true
	apply_intent(c, tm.Intent{kind = .OpenSettings}, v)
	testing.expect(t, c.panel.budget_edited)
	testing.expect_value(t, c.panel_attempt, u64(7))
}

@(test)
intent_panel_back_and_escape_reset_the_panel_attempt :: proc(t: ^testing.T) {
	for key in ([2]ra.Panel_Key_Kind{.Escape, .Return}) {
		c := make_ctx(t)
		v := ra.View{phase = .Live, attempt = 7}
		apply_intent(c, tm.Intent{kind = .OpenSettings}, v)
		_ = app_next(v, c)
		testing.expect_value(t, c.panel_attempt, u64(7))
		c.panel.focus = .Back
		apply_panel_key(c, ra.Panel_Key{kind = key, submitted_draft_focus = .Back})
		testing.expect(t, !c.panel.active)
		testing.expect_value(t, c.panel_attempt, u64(0))
		bank_free(&c.banks[0], c.allocator)
		bank_free(&c.banks[1], c.allocator)
		free_ctx(c)
	}
}

// Adaptive pump timeout: 0 while anything is active, in flight or closing;
// an idle app (Idle or Live with no active work) asks for a deadline-bounded
// [16, 1000] ms sleep.
@(test)
intent_idle_timeout_is_zero_when_active_and_bounded_when_idle :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	c.worker.fixed_now, c.worker.fixed_secs = true, 600 + 30 // 30 s before a minute boundary
	idle := ra.View{phase = .Idle}
	ms := idle_timeout_ms(c, idle)
	testing.expect(t, ms >= 16 && ms <= 1000)
	live_ms := idle_timeout_ms(c, ra.View{phase = .Live, attempt = 1})
	testing.expect(t, live_ms >= 16 && live_ms <= 1000)
	testing.expect_value(t, idle_timeout_ms(c, ra.View{phase = .Closing, attempt = 1}), u32(0))
	c.state.busy = true
	testing.expect_value(t, idle_timeout_ms(c, idle), u32(0))
	c.state.busy = false
	c.worker.fixed_secs = 600 + 59 // 1 s to the boundary: bounded by it
	testing.expect_value(t, idle_timeout_ms(c, idle), u32(1000))
	testing.expect(t, limits_worker_start(c))
	limits_worker_request(&c.limits_worker)
	testing.expect_value(t, idle_timeout_ms(c, idle), u32(0)) // pending, running or unread result
	for _ in 0 ..< 2000 {
		if _, got := limits_worker_take(&c.limits_worker); got {break}
		time.sleep(time.Millisecond)
	}
	for _ in 0 ..< 2000 {
		if !limits_worker_in_flight(&c.limits_worker) {break}
		time.sleep(time.Millisecond)
	}
	testing.expect(t, idle_timeout_ms(c, idle) > 0)
}
