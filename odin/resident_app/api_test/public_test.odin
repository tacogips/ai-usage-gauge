#+test
#+build darwin
package api_test

// External API tests through the public package surface only. Everything here is refused
// before any native work (before th.init), so these run without a display.

import "base:runtime"
import "core:testing"
import ra ".."
import tm "../../tray_model"
import uw "../../usage_windows"

noop_action :: proc(intent: tm.Intent, user: rawptr) {}

good_snapshot :: proc() -> ra.Snapshot {
	return ra.Snapshot{revision = 1, content = .Loading, tray = tm.Input{default_refresh = 60, cycle = uw.Cycle{kind = .Daily}}}
}

config_for :: proc(s: ^ra.Snapshot) -> ra.Config {
	return ra.Config{instance = 1, initial = s, action = noop_action, allocator = context.allocator}
}

expect_refused :: proc(t: ^testing.T, cfg: ra.Config, code: ra.Error, stage: ra.Stage) {
	rep := ra.run(cfg)
	testing.expect_value(t, rep.severity, ra.Severity.Fatal)
	testing.expect_value(t, rep.first_error.code, code)
	testing.expect_value(t, rep.first_error.stage, stage)
	testing.expect_value(t, rep.pumps, u64(0))
	testing.expect_value(t, rep.opens, u64(0))
	testing.expect_value(t, rep.attaches, u64(0))
}

@(test)
config_is_validated :: proc(t: ^testing.T) {
	s := good_snapshot()
	c := config_for(&s)
	c.instance = 0
	expect_refused(t, c, .Config, .Guard)
	c = config_for(&s)
	c.initial = nil
	expect_refused(t, c, .Config, .Guard)
	c = config_for(&s)
	c.action = nil
	expect_refused(t, c, .Config, .Guard)
	c = config_for(&s)
	c.allocator = {}
	expect_refused(t, c, .Config, .Guard)
}

@(test)
initial_snapshot_is_admitted :: proc(t: ^testing.T) {
	s := good_snapshot()
	s.revision = 0
	expect_refused(t, config_for(&s), .Revision, .Validate)

	s = good_snapshot()
	s.reason = string(make([]u8, 161, context.temp_allocator))
	expect_refused(t, config_for(&s), .Invalid_Snapshot, .Validate)

	s = good_snapshot()
	s.content = ra.Content(7)
	expect_refused(t, config_for(&s), .Invalid_Snapshot, .Validate)

	s = good_snapshot()
	raw := runtime.Raw_Slice{data = nil, len = 1}
	s.tray.providers = transmute([]tm.Provider)raw
	expect_refused(t, config_for(&s), .Invalid_Snapshot, .Validate)

	s = good_snapshot()
	too_many := make([]tm.Provider, ra.MAX_PROVIDERS + 1, context.temp_allocator)
	s.tray.providers = too_many
	expect_refused(t, config_for(&s), .Invalid_Snapshot, .Validate)

	s = good_snapshot()
	s.content = .Ready // empty calendar: not exactly 30 days
	expect_refused(t, config_for(&s), .Invalid_Snapshot, .Validate)
}

@(test)
admit_accepts_bounds :: proc(t: ^testing.T) {
	s := good_snapshot()
	s.reason = string(make([]u8, 160, context.temp_allocator))
	// 160 bytes of NUL is not valid single-line text, but admission only bounds it:
	// the scene substitutes its default message.
	testing.expect_value(t, ra.admit(&s, context.allocator), ra.Error.None)
	providers := make([]tm.Provider, ra.MAX_PROVIDERS, context.temp_allocator)
	s.tray.providers = providers
	testing.expect_value(t, ra.admit(&s, context.allocator), ra.Error.None)
}
