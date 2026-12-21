#+test
#+build darwin
package main

import "core:testing"
import gauge ".."
import ra "../../resident_app"

// General Settings page: Show cost, reset refresh, launch at login. Real
// apply_panel_key routing; the login adapter is always an injected fake.

open_general :: proc(c: ^Ctx) {
	apply_intent(c, {kind = .OpenSettings})
	c.start_sent = true
}

@(test)
general_default_refresh_matches_resident_constant :: proc(t: ^testing.T) {
	testing.expect_value(t, gauge.default_settings(0).refresh_secs, u32(ra.DEFAULT_REFRESH_SECS))
	// Same numeric order as the resident LOGIN_* observation.
	testing.expect_value(t, u8(gauge.Launch_Login.Off), u8(ra.LOGIN_OFF))
	testing.expect_value(t, u8(gauge.Launch_Login.On), u8(ra.LOGIN_ON))
	testing.expect_value(t, u8(gauge.Launch_Login.Requires_Approval), u8(ra.LOGIN_APPROVAL))
	testing.expect_value(t, u8(gauge.Launch_Login.Unavailable), u8(ra.LOGIN_UNAVAILABLE))
}

@(test)
general_show_cost_is_independent_of_budget_percentage :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	open_general(c)
	before := c.state.settings
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_COST})
	testing.expect(t, c.state.settings.show_cost != before.show_cost)
	testing.expect_value(t, c.state.settings.cost_only, before.cost_only)
	testing.expect_value(t, c.state.settings.ratio_mask, before.ratio_mask)
	testing.expect_value(t, c.state.settings.pie_mask, before.pie_mask)
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_COST})
	testing.expect_value(t, c.state.settings.show_cost, before.show_cost)
	testing.expect(t, c.panel.active && !c.usage_open)
}

@(test)
general_reset_refresh_uses_default_and_preserves_draft :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	open_general(c)
	// Not at the default: reset applies it, rearms and leaves other drafts alone.
	c.state.settings.refresh_secs = 300
	c.panel.budget_edited = true
	c.panel.budget_text[0] = '7'
	c.panel.budget_len = 1
	busy_before := c.state.busy
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_REFRESH})
	testing.expect_value(t, c.state.settings.refresh_secs, gauge.default_settings(0).refresh_secs)
	testing.expect_value(t, gauge.panel_interval_text(&c.panel), "60")
	testing.expect(t, !c.panel.interval_edited)
	testing.expect(t, c.panel.budget_edited && c.panel.budget_text[0] == '7')
	testing.expect_value(t, c.state.busy, busy_before) // never starts or duplicates work
	// Already at the default: nothing changes.
	epoch := c.state.settings_epoch
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_REFRESH})
	testing.expect_value(t, c.state.settings.refresh_secs, u32(60))
	testing.expect_value(t, c.state.settings_epoch, epoch)
}

@(test)
general_login_is_honest_and_uses_only_the_adapter :: proc(t: ^testing.T) {
	// Unavailable: no adapter call, visible reason, setting unchanged.
	fake := Fake_Launch{get_value = .Off, set_value = .On, apply_on_set = true}
	c := make_fake_launch_ctx(t, &fake)
	defer free_ctx(c)
	open_general(c)
	c.state.settings.login = .Unavailable
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_LOGIN})
	testing.expect_value(t, fake.set_calls, 0)
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.Unavailable)
	testing.expect(t, c.panel.feedback_len > 0)
	// Approval blocked: same.
	c.state.settings.login = .Requires_Approval
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_LOGIN})
	testing.expect_value(t, fake.set_calls, 0)
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.Requires_Approval)
	// Supported: set, read back, then persist the observed value.
	c.state.settings.login = .Off
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_LOGIN})
	testing.expect_value(t, fake.set_calls, 1)
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.On)
	// Readback mismatch keeps the prior value with a visible failure.
	fake.set_value, fake.apply_on_set, fake.get_value = .Off, false, .On
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_LOGIN})
	testing.expect_value(t, fake.set_calls, 2)
	testing.expect_value(t, c.state.settings.login, gauge.Launch_Login.On)
	testing.expect(t, c.panel.feedback_len > 0)
}

@(test)
general_keyboard_travel_and_activation :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	open_general(c)
	c.panel.focus = .Sources
	apply_panel_key(c, {kind = .Tab})
	testing.expect_value(t, c.usage_focus, u8(ra.GENERAL_COST))
	// Activation needs the focus the user actually saw submitted.
	cost := c.state.settings.show_cost
	apply_panel_key(c, {kind = .Space, submitted_focus = ra.USAGE_TAB})
	testing.expect_value(t, c.state.settings.show_cost, cost)
	apply_panel_key(c, {kind = .Space, submitted_focus = ra.GENERAL_COST})
	testing.expect(t, c.state.settings.show_cost != cost)
	apply_panel_key(c, {kind = .Tab})
	apply_panel_key(c, {kind = .Tab})
	testing.expect_value(t, c.usage_focus, u8(ra.GENERAL_LOGIN))
	apply_panel_key(c, {kind = .Tab})
	testing.expect_value(t, c.usage_focus, u8(0))
	testing.expect_value(t, c.panel.focus, gauge.Panel_Focus.Apply)
	apply_panel_key(c, {kind = .Back_Tab})
	testing.expect_value(t, c.usage_focus, u8(ra.GENERAL_LOGIN))
	apply_panel_key(c, {kind = .Back_Tab})
	apply_panel_key(c, {kind = .Back_Tab})
	apply_panel_key(c, {kind = .Back_Tab})
	testing.expect_value(t, c.usage_focus, u8(0))
	testing.expect_value(t, c.panel.focus, gauge.Panel_Focus.Sources)
	// Escape still closes the page from a General control.
	apply_panel_key(c, {kind = .Tab})
	apply_panel_key(c, {kind = .Escape})
	testing.expect(t, !c.panel.active && c.usage_focus == 0)
}

@(test)
general_controls_ignored_on_menu_page_and_when_closed :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	open_general(c)
	before := c.state.settings
	c.usage_open = true
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_COST})
	testing.expect_value(t, c.state.settings.show_cost, before.show_cost)
	c.usage_open = false
	c.panel.active = false
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_COST})
	testing.expect_value(t, c.state.settings.show_cost, before.show_cost)
}
