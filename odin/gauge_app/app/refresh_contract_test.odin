#+test
#+build darwin
package main

import "core:os"
import "core:testing"
import p "core:sys/posix"
import gauge ".."
import ra "../../resident_app"

// Refresh interval contract at the host. Expected values are literals.

@(test)
refresh_contract_host_projects_policy :: proc(t: ^testing.T) {
	draft: gauge.Panel_State
	gauge.panel_open(&draft, gauge.default_settings(gauge.SRC_CLAUDE_BIT))
	gauge.write_u32_text(draft.interval_text[:], &draft.interval_len, 45)
	out := panel_to_resident(&draft, false, gauge.SRC_CLAUDE_BIT)
	testing.expect_value(t, out.refresh_default, u32(60))
	testing.expect_value(t, out.refresh_min, u32(1))
	testing.expect_value(t, out.refresh_max, u32(3600))
	testing.expect_value(t, string(out.interval_text[:out.interval_len]), "45")
}

@(test)
refresh_contract_host_reset_and_relaunch :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	// Missing record starts at 60 and writes nothing.
	first := prefs_ctx(t, f.fd, {})
	defer free_ctx(first)
	testing.expect_value(t, first.state.settings.refresh_secs, u32(60))
	_, st := prefs_bytes(f.fd)
	testing.expect_value(t, st, Load_Status.Missing)
	apply_intent(first, {kind = .OpenSettings})
	type_budget_and_interval(first, 500, 30)
	apply_panel_key(first, {kind = .Pointer, target = .Apply})
	testing.expect(t, first.edit_ok)

	// Saved 30 wins on omission.
	omitted := prefs_ctx(t, f.fd, {})
	defer free_ctx(omitted)
	testing.expect_value(t, omitted.state.settings.refresh_secs, u32(30))

	// Explicit 60 wins live only, and reset still commits it over saved 30.
	c := prefs_ctx(t, f.fd, {has_refresh = true, refresh_secs = 60})
	defer free_ctx(c)
	testing.expect_value(t, c.state.settings.refresh_secs, u32(60))
	apply_intent(c, {kind = .OpenSettings})
	buf, _ := prefs_bytes(f.fd)
	testing.expect_value(t, buf[4], u8(30))
	apply_general(c, ra.GENERAL_REFRESH)
	buf, _ = prefs_bytes(f.fd)
	testing.expect_value(t, buf[4], u8(60))
	testing.expect_value(t, gauge.panel_interval_text(&c.panel), "60")
	epoch := c.state.settings_epoch
	apply_general(c, ra.GENERAL_REFRESH)
	testing.expect_value(t, c.state.settings_epoch, epoch)

	relaunched := prefs_ctx(t, f.fd, {})
	defer free_ctx(relaunched)
	testing.expect_value(t, relaunched.state.settings.refresh_secs, u32(60))
}

@(test)
refresh_interval_edit_immediately_rearms_deadline :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	c := prefs_ctx(t, f.fd, {})
	defer free_ctx(c)
	c.state.deadline_secs = now_mono_secs() + 3600
	apply_intent(c, {kind = .OpenSettings})
	type_budget_and_interval(c, 500, 15)
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	testing.expect(t, c.edit_ok)
	testing.expect_value(t, c.state.settings.refresh_secs, u32(15))
	now := now_mono_secs()
	testing.expect(t, c.state.deadline_secs >= now && c.state.deadline_secs <= now + 16)
}
