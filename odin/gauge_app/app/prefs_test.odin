#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:sync"
import "core:strings"
import "core:testing"
import p "core:sys/posix"
import gauge ".."
import ra "../../resident_app"

// Committed preferences against a private fixture directory (never HOME).

Prefs_Fixture :: struct {
	fd:  p.FD,
	dir: string,
}

prefs_fixture :: proc(t: ^testing.T, f: ^Prefs_Fixture) -> bool {
	parent :: #config(USAGE_STATE_DIR, "")
	dir, err := os.make_directory_temp(parent, "gauge-prefs-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return false}
	f.dir = dir
	f.fd = p.open(strings.clone_to_cstring(dir, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
	return testing.expect(t, f.fd >= 0)
}

prefs_ctx :: proc(t: ^testing.T, fd: p.FD, o: gauge.Overrides) -> ^Ctx {
	c := make_ctx(t)
	c.overrides = o
	c.saved = gauge.default_settings(c.configured_mask)
	_ = read_usage(fd, &c.saved)
	_ = read_prefs(fd, &c.saved)
	c.saved_ready = true
	c.state = gauge.init_state(gauge.live_from_saved(c.saved, c.configured_mask, o))
	c.state_fd, c.has_lock = fd, true
	return c
}

prefs_bytes :: proc(fd: p.FD) -> (buf: [gauge.PREFS_LEN]u8, st: Load_Status) {
	st = read_record(fd, SETTINGS_FILE, buf[:])
	return
}

type_budget_and_interval :: proc(c: ^Ctx, cents: u64, secs: u32) {
	gauge.write_cents_text(c.panel.budget_text[:], &c.panel.budget_len, cents)
	c.panel.budget_blank, c.panel.budget_edited = false, true
	gauge.write_u32_text(c.panel.interval_text[:], &c.panel.interval_len, secs)
	c.panel.interval_edited = true
}

@(test)
prefs_missing_records_default_without_writing :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	s := gauge.default_settings(gauge.SRC_CLAUDE_BIT)
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Missing)
	testing.expect_value(t, read_usage(f.fd, &s), Load_Status.Missing)
	testing.expect_value(t, s, gauge.default_settings(gauge.SRC_CLAUDE_BIT))
	_, st := prefs_bytes(f.fd)
	testing.expect_value(t, st, Load_Status.Missing)
}

@(test)
prefs_apply_commits_exact_bytes_and_survives_relaunch :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	c := prefs_ctx(t, f.fd, {})
	defer free_ctx(c)
	apply_intent(c, {kind = .OpenSettings})
	type_budget_and_interval(c, 1250, 90)
	c.panel.cycle_weekly, c.panel.cycle_edited = true, true
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	testing.expect(t, c.edit_ok)
	testing.expect_value(t, string(c.panel.feedback[:c.panel.feedback_len]), "Saved")
	testing.expect(t, !c.panel.budget_edited && !c.panel.interval_edited && !c.panel.cycle_edited)
	buf, st := prefs_bytes(f.fd)
	testing.expect_value(t, st, Load_Status.Loaded)
	testing.expect_value(t, buf, [gauge.PREFS_LEN]u8{1, 1, 1, 3, 90, 0, 0xe2, 0x04, 0, 0})
	// Relaunch against the same directory: the first state is the committed one.
	r := prefs_ctx(t, f.fd, {})
	defer free_ctx(r)
	testing.expect_value(t, r.state.settings.refresh_secs, u32(90))
	testing.expect_value(t, r.state.settings.budget_cents, u64(1250))
	testing.expect_value(t, r.state.settings.cycle, gauge.Cycle_Kind.Weekly)
	// The menu-usage record is independent and was not rewritten.
	u := make([]u8, 7, context.temp_allocator)
	testing.expect_value(t, read_record(f.fd, USAGE_FILE, u), Load_Status.Missing)
}

@(test)
prefs_cli_override_is_transient_and_not_captured :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	// Explicit --refresh 30 and --budget 2.00, then an unrelated edit.
	o := gauge.Overrides{has_refresh = true, refresh_secs = 30, has_budget = true, budget_cents = 200}
	c := prefs_ctx(t, f.fd, o)
	defer free_ctx(c)
	testing.expect_value(t, c.state.settings.refresh_secs, u32(30))
	apply_intent(c, {kind = .SetShowCost, flag = false})
	buf, st := prefs_bytes(f.fd)
	testing.expect_value(t, st, Load_Status.Loaded)
	testing.expect_value(t, buf, [gauge.PREFS_LEN]u8{1, 0, 0, 3, 60, 0, 0, 0, 0, 0}) // defaults, not 30 or 200
	testing.expect_value(t, c.state.settings.refresh_secs, u32(30)) // live keeps the override
	// A later user edit outranks the launch flag, even when equal to it.
	apply_intent(c, {kind = .OpenSettings})
	c.state.settings.refresh_secs = 30
	gauge.write_u32_text(c.panel.interval_text[:], &c.panel.interval_len, 30)
	c.panel.interval_edited = true
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	buf, _ = prefs_bytes(f.fd)
	testing.expect_value(t, buf[4], u8(30))
	// An explicit --refresh 60 beats a saved 30 for this launch only.
	r := prefs_ctx(t, f.fd, {has_refresh = true, refresh_secs = 60})
	defer free_ctx(r)
	testing.expect_value(t, r.state.settings.refresh_secs, u32(60))
	buf, _ = prefs_bytes(f.fd)
	testing.expect_value(t, buf[4], u8(30))
}

@(test)
prefs_failed_save_keeps_disk_live_draft_and_retries :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	c := prefs_ctx(t, f.fd, {})
	defer free_ctx(c)
	apply_intent(c, {kind = .OpenSettings})
	type_budget_and_interval(c, 500, 45)
	before, epoch, deadline := c.state.settings, c.state.settings_epoch, c.state.deadline_secs
	c.state_fd = -1
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	c.state_fd = f.fd
	testing.expect(t, !c.edit_ok)
	testing.expect_value(t, c.state.settings, before)
	testing.expect_value(t, c.state.settings_epoch, epoch)
	testing.expect_value(t, c.state.deadline_secs, deadline)
	testing.expect(t, c.panel.budget_edited && c.panel.interval_edited, "draft must stay retryable")
	testing.expect_value(t, string(c.panel.feedback[:c.panel.feedback_len]), "Save failed; draft kept")
	_, st := prefs_bytes(f.fd)
	testing.expect_value(t, st, Load_Status.Missing)
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	testing.expect(t, c.edit_ok)
	buf, _ := prefs_bytes(f.fd)
	testing.expect_value(t, buf, [gauge.PREFS_LEN]u8{1, 1, 0, 3, 45, 0, 0xf4, 0x01, 0, 0})
	testing.expect_value(t, c.state.settings.refresh_secs, u32(45))
	// A committed field never replays: a later Apply with no edits changes nothing.
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	again, _ := prefs_bytes(f.fd)
	testing.expect_value(t, again, buf)
}

@(test)
prefs_discard_and_invalid_apply_are_inert :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	c := prefs_ctx(t, f.fd, {})
	defer free_ctx(c)
	apply_intent(c, {kind = .OpenSettings})
	type_budget_and_interval(c, 500, 45)
	apply_panel_key(c, {kind = .Pointer, target = .Cancel_Edit})
	_, st := prefs_bytes(f.fd)
	testing.expect_value(t, st, Load_Status.Missing)
	testing.expect_value(t, c.state.settings, gauge.default_settings(c.configured_mask))
	// Reopening starts from the live values, not the discarded draft.
	apply_intent(c, {kind = .OpenSettings})
	testing.expect_value(t, gauge.panel_interval_text(&c.panel), "60")
	// An out-of-range interval is rejected before any I/O.
	gauge.write_u32_text(c.panel.interval_text[:], &c.panel.interval_len, 7200)
	c.panel.interval_edited = true
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	_, st = prefs_bytes(f.fd)
	testing.expect_value(t, st, Load_Status.Missing)
}

@(test)
prefs_general_controls_persist_independently :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	c := prefs_ctx(t, f.fd, {})
	defer free_ctx(c)
	apply_intent(c, {kind = .OpenSettings})
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_COST})
	buf, _ := prefs_bytes(f.fd)
	testing.expect_value(t, buf[1], u8(0))
	c.state.settings.refresh_secs, c.saved.refresh_secs = 300, 300
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_REFRESH})
	buf, _ = prefs_bytes(f.fd)
	testing.expect_value(t, buf[4], u8(60))
	// Login is never written by any preference record.
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.GENERAL_LOGIN})
	again, _ := prefs_bytes(f.fd)
	testing.expect_value(t, again, buf)
}

@(test)
prefs_malformed_records_are_rejected_independently :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	valid := gauge.default_settings(gauge.SRC_CLAUDE_BIT | gauge.SRC_CODEX_BIT)
	valid.pie_mask = 1 | 2
	testing.expect(t, save_usage(f.fd, valid))
	testing.expect(t, write_setting(f.fd, SETTINGS_FILE, []u8{2, 1, 0, 3, 60, 0, 0, 0, 0, 0}))
	s := gauge.default_settings(gauge.SRC_CLAUDE_BIT | gauge.SRC_CODEX_BIT)
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Invalid)
	testing.expect_value(t, read_usage(f.fd, &s), Load_Status.Loaded)
	testing.expect_value(t, s.pie_mask, u32(3))
	testing.expect_value(t, s.refresh_secs, u32(60))
	// Wrong length is invalid, and an explicit edit may replace it.
	testing.expect(t, write_setting(f.fd, SETTINGS_FILE, []u8{1, 1, 0, 3, 60}))
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Invalid)
	testing.expect(t, save_prefs(f.fd, valid))
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Loaded)
}

@(test)
prefs_changed_sources_keep_saved_bits_until_explicit_edit :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	saved := gauge.default_settings(gauge.SRC_ALL_BITS)
	saved.enabled_mask = gauge.SRC_CODEX_BIT | gauge.SRC_AGY_BIT
	testing.expect(t, save_prefs(f.fd, saved))
	c := prefs_ctx(t, f.fd, {}) // configured: Claude and Codex only
	defer free_ctx(c)
	testing.expect_value(t, c.state.settings.enabled_mask, gauge.SRC_CODEX_BIT)
	apply_intent(c, {kind = .SetShowCost, flag = false})
	buf, _ := prefs_bytes(f.fd)
	testing.expect_value(t, buf[3], u8(6)) // Codex+Agy kept by an unrelated edit
	apply_intent(c, {kind = .OpenSettings})
	c.panel.enabled_mask, c.panel.sources_edited = gauge.SRC_CLAUDE_BIT, true
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	buf, _ = prefs_bytes(f.fd)
	testing.expect_value(t, buf[3], u8(1)) // explicit edit replaces the saved set
	testing.expect_value(t, c.state.settings.enabled_mask, gauge.SRC_CLAUDE_BIT)
}

@(test)
prefs_unreadable_record_is_protected_and_fails_visibly :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	// A symlinked record is Unreadable: never followed, never replaced.
	testing.expect_value(t, p.symlinkat("elsewhere", f.fd, SETTINGS_FILE), p.result.OK)
	s := gauge.default_settings(gauge.SRC_CLAUDE_BIT | gauge.SRC_CODEX_BIT)
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Unreadable)
	c := prefs_ctx(t, f.fd, {})
	defer free_ctx(c)
	c.prefs_blocked = true
	before := c.state.settings
	apply_intent(c, {kind = .SetShowCost, flag = false})
	testing.expect_value(t, c.state.settings, before)
	apply_intent(c, {kind = .OpenSettings})
	type_budget_and_interval(c, 500, 45)
	apply_panel_key(c, {kind = .Pointer, target = .Apply})
	testing.expect(t, !c.edit_ok)
	testing.expect_value(t, c.state.settings, before)
	testing.expect(t, c.panel.budget_edited && c.panel.interval_edited, "draft must stay retryable")
	testing.expect_value(t, string(c.panel.feedback[:c.panel.feedback_len]), "Save failed; draft kept")
	// The link is still a link and nothing was written through it.
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Unreadable)
	buf: [1]u8
	testing.expect_value(t, read_record(f.fd, "elsewhere", buf[:]), Load_Status.Missing)
}

// A planted temporary name never blocks a save: the unique counter moves on.
@(test)
prefs_write_setting_retries_past_a_planted_temporary :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	// Plant the exact names the next two attempts would use.
	next := sync.atomic_load(&setting_tmp_counter)
	for i in 0 ..< u32(2) {
		name := fmt.ctprintf(".%s-%d-%d", SETTINGS_FILE, p.getpid(), next + i)
		fd := p.openat(f.fd, name, {.WRONLY, .CREAT, .EXCL, .CLOEXEC}, p.mode_t{.IRUSR, .IWUSR})
		if !testing.expect(t, fd >= 0) {return}
		p.close(fd)
	}
	s := gauge.default_settings(gauge.SRC_CLAUDE_BIT)
	testing.expect(t, save_prefs(f.fd, s))
	buf, st := prefs_bytes(f.fd)
	testing.expect_value(t, st, Load_Status.Loaded)
	testing.expect_value(t, buf[0], u8(gauge.PREFS_VERSION))
	testing.expect_value(t, len(buf), 10)
	// Version 2 is still rejected.
	bad := buf
	bad[0] = 2
	testing.expect(t, write_setting(f.fd, SETTINGS_FILE, bad[:]))
	s2 := gauge.default_settings(gauge.SRC_CLAUDE_BIT)
	testing.expect_value(t, read_prefs(f.fd, &s2), Load_Status.Invalid)
}

@(test)
prefs_records_readable_by_group_or_other_are_rejected :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	s := gauge.default_settings(gauge.SRC_CLAUDE_BIT)
	testing.expect(t, save_prefs(f.fd, s))
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Loaded)
	testing.expect_value(t, p.fchmodat(f.fd, SETTINGS_FILE, p.mode_t{.IRUSR, .IWUSR, .IRGRP, .IROTH}, {}), p.result.OK)
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Invalid)
	// An explicit save replaces it with an owner-only file.
	testing.expect(t, save_prefs(f.fd, s))
	testing.expect_value(t, read_prefs(f.fd, &s), Load_Status.Loaded)
}

// Adding a source auto-enables only the newly configured kind; a previously
// configured, disabled kind stays off. The record stays 10 bytes.
@(test)
prefs_new_sources_are_enabled_without_reviving_disabled_ones :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	c := prefs_ctx(t, f.fd, {})
	defer free_ctx(c)
	c.configured_mask = gauge.SRC_CLAUDE_BIT | gauge.SRC_CODEX_BIT
	c.saved.enabled_mask = gauge.SRC_CLAUDE_BIT // Codex configured but disabled
	grown := c.configured_mask | gauge.SRC_AGY_BIT
	testing.expect(t, enable_new_sources(c, grown))
	testing.expect_value(t, c.saved.enabled_mask, gauge.SRC_CLAUDE_BIT | gauge.SRC_AGY_BIT)
	disk := gauge.default_settings(0)
	testing.expect_value(t, read_prefs(f.fd, &disk), Load_Status.Loaded)
	testing.expect_value(t, disk.enabled_mask, gauge.SRC_CLAUDE_BIT | gauge.SRC_AGY_BIT)
	testing.expect_value(t, gauge.PREFS_LEN, 10)
}

@(test)
prefs_new_sources_never_overwrite_an_unreadable_record :: proc(t: ^testing.T) {
	f: Prefs_Fixture
	if !prefs_fixture(t, &f) {return}
	defer os.remove_all(f.dir)
	defer p.close(f.fd)
	c := prefs_ctx(t, f.fd, {})
	defer free_ctx(c)
	c.saved.enabled_mask = gauge.SRC_CLAUDE_BIT
	c.prefs_blocked = true
	testing.expect(t, !enable_new_sources(c, c.configured_mask | gauge.SRC_AGY_BIT)) // unsure
	disk := gauge.default_settings(0)
	testing.expect_value(t, read_prefs(f.fd, &disk), Load_Status.Missing)
}

@(test)
host_lock_descriptors_are_close_on_exec_and_private :: proc(t: ^testing.T) {
	parent :: #config(USAGE_STATE_DIR, "")
	base, err := os.make_directory_temp(parent, "gauge-lock-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(base)
	c := make_ctx(t)
	defer free_ctx(c)
	dir := strings.concatenate({base, "/state"}, context.temp_allocator)
	busy, ok := acquire_lock(dir, c)
	if !testing.expect(t, ok && !busy) {return}
	defer release_lock(c)
	for fd in ([2]p.FD{c.lock_fd, c.state_fd}) {
		flags := p.fcntl(fd, .GETFD)
		testing.expect(t, flags >= 0 && (flags & p.FD_CLOEXEC) != 0)
	}
	st: p.stat_t
	testing.expect_value(t, p.stat(strings.clone_to_cstring(dir, context.temp_allocator), &st), p.result.OK)
	testing.expect_value(t, st.st_mode & GROUP_OTHER_BITS, p.mode_t{})
	// A symlinked state directory is refused.
	link := strings.concatenate({base, "/link"}, context.temp_allocator)
	testing.expect(t, os.symlink(dir, link) == nil)
	c3 := make_ctx(t)
	defer free_ctx(c3)
	_, ok3 := acquire_lock(link, c3)
	testing.expect(t, !ok3)
}
