#+test
#+build darwin
package main

import "core:mem"
import "core:testing"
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
	gauge.destroy_worker(&c.worker)
	free(c, context.allocator)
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
	_ = app_next(ra.View{phase = .Closing, attempt = 7}, c)
	testing.expect(t, !c.panel.active) // close discards it
	// Reopen on a new attempt; advancing the attempt discards again.
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	_ = app_next(ra.View{phase = .Live, attempt = 9}, c)
	testing.expect(t, c.panel.active)
	_ = app_next(ra.View{phase = .Live, attempt = 10}, c)
	testing.expect(t, !c.panel.active)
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
	proj: gauge.Projection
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
