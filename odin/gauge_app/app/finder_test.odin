#+test
#+build darwin
package main

import "core:os"
import "core:strings"
import "core:testing"
import p "core:sys/posix"
import gauge ".."
import ra "../../resident_app"
import ob "../onboarding"

@(test)
finder_page_cut_stays_on_utf8_boundaries :: proc(t: ^testing.T) {
	// "é" is two bytes. A limit that lands inside it must cut before it.
	s := strings.concatenate({strings.repeat("a", 9, context.temp_allocator), "é", "tail"}, context.temp_allocator)
	cut := page_cut(s, 10)
	testing.expect_value(t, cut, 9)
	testing.expect_value(t, page_cut("short", 10), 5)
	long := strings.repeat("x", 3 * PAGE_BYTES, context.temp_allocator)
	total := 0
	rest := long
	for len(rest) > 0 {
		n := page_cut(rest, PAGE_BYTES)
		testing.expect(t, n > 0 && n <= PAGE_BYTES)
		total += n
		rest = rest[n:]
	}
	testing.expect_value(t, total, len(long))
	// A line break in the second half of the window is preferred.
	lined := strings.concatenate({strings.repeat("a", 7, context.temp_allocator), "\n", "bbbbbbbb"}, context.temp_allocator)
	testing.expect_value(t, page_cut(lined, 12), 8)
}

// The no-argument launch must stay distinguishable from every nonempty argv
// that the production parser rejects, and must itself be the only parse that
// reports a missing state directory for an empty list.
@(test)
finder_parser_preserves_explicit_errors :: proc(t: ^testing.T) {
	cases := []struct{ args: []string, want: gauge.Config_Error }{
		{{}, .State_Dir},
		{{"--refresh", "60"}, .State_Dir},
		{{"--claude", "/x/y.jsonl"}, .State_Dir},
		{{"--unknown"}, .Usage},
		{{"--state-dir", "/x/state"}, .Files},
		{{"--state-dir", "relative", "--claude", "/x/y.jsonl"}, .State_Dir},
	}
	for tc in cases {
		cfg, err := gauge.parse(tc.args, context.allocator)
		testing.expect_value(t, err, tc.want)
		if err == .None { gauge.destroy_config(&cfg) }
	}
}

@(test)
finder_default_limits_path_never_authorizes_a_read :: proc(t: ^testing.T) {
	implicit, ierr := gauge.parse({"--state-dir", "/x/state", "--claude", "/x/y.jsonl"}, context.allocator)
	testing.expect_value(t, ierr, gauge.Config_Error.None)
	testing.expect(t, implicit.rate_limits != "" && !implicit.limits_explicit)
	gauge.destroy_config(&implicit)
	explicit, eerr := gauge.parse({"--state-dir", "/x/state", "--claude", "/x/y.jsonl", "--rate-limits", "/x/r.json"}, context.allocator)
	testing.expect_value(t, eerr, gauge.Config_Error.None)
	testing.expect(t, explicit.limits_explicit)
	gauge.destroy_config(&explicit)

	parent :: #config(USAGE_STATE_DIR, "")
	dir, dir_err := os.make_directory_temp(parent, "gauge-finder-limits-*", context.temp_allocator)
	if !testing.expect(t, dir_err == nil) {return}
	defer os.remove_all(dir)
	fd := p.open(strings.clone_to_cstring(dir, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
	if !testing.expect(t, fd >= 0) {return}
	defer p.close(fd)
	fixture := `{"claude":{"observedAt":"1970-01-01T00:00:00Z","windows":[{"kind":"fiveHour","usedPercent":60}]}}`
	if !testing.expect(t, write_setting(fd, "rate-limits.json", transmute([]u8)fixture)) {return}

	c := make_ctx(t)
	defer free_ctx(c)
	c.cfg.rate_limits = strings.concatenate({dir, "/rate-limits.json"}, context.temp_allocator)
	b: Bank
	c.worker.fixed_now, c.worker.fixed_secs = true, 0
	// Same readable file; only the explicit authorization differs. Both runs
	// go through the production Limits_Worker request/completion/publication.
	testing.expect(t, limits_roundtrip(c))
	testing.expect(t, !c.cached_limits.valid)
	publish_limits(c, &b, ctx_now_secs(c))
	testing.expect(t, !b.snap.tray.response_present)
	c.cfg.limits_explicit = true
	testing.expect(t, limits_roundtrip(c))
	testing.expect(t, c.cached_limits.valid)
	publish_limits(c, &b, ctx_now_secs(c))
	testing.expect(t, b.snap.tray.response_present)
}

automatic_ctx :: proc(t: ^testing.T) -> ^Ctx {
	c := make_ctx(t)
	c.automatic = true
	c.session = new(ob.Session) // never dereferenced by these paths
	apply_intent(c, {kind = .OpenSettings})
	return c
}

free_automatic :: proc(c: ^Ctx) {
	free(c.session)
	c.session = nil
	free_ctx(c)
}

@(test)
finder_sources_keyboard_and_pointer_routes :: proc(t: ^testing.T) {
	c := automatic_ctx(t)
	defer free_automatic(c)
	// Tab travels Sources -> Cost -> Refresh -> Login -> Change Sources -> Apply.
	c.panel.focus = .Sources
	for _ in 0 ..< 4 { apply_panel_key(c, {kind = .Tab}) }
	testing.expect_value(t, c.usage_focus, u8(ra.SOURCES_CHANGE))
	// Space on a stale submitted focus does nothing.
	apply_panel_key(c, {kind = .Space, submitted_focus = ra.GENERAL_LOGIN})
	testing.expect(t, !c.sources_request)
	apply_panel_key(c, {kind = .Return, submitted_focus = ra.SOURCES_CHANGE})
	testing.expect(t, c.sources_request)
	c.sources_request = false
	apply_panel_key(c, {kind = .Tab})
	testing.expect(t, c.panel.focus == .Apply)
	testing.expect_value(t, c.usage_focus, u8(0))
	// Shift+Tab from Apply returns to the new control.
	apply_panel_key(c, {kind = .Back_Tab})
	testing.expect_value(t, c.usage_focus, u8(ra.SOURCES_CHANGE))
	// Pointer route.
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.SOURCES_CHANGE})
	testing.expect(t, c.sources_request)
	// The Menu bar page never starts it.
	c.sources_request = false
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.USAGE_TAB})
	testing.expect(t, c.usage_open)
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.SOURCES_CHANGE})
	testing.expect(t, !c.sources_request)
}

@(test)
finder_explicit_session_has_no_source_control :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c, {kind = .OpenSettings})
	c.panel.focus = .Sources
	for _ in 0 ..< 4 { apply_panel_key(c, {kind = .Tab}) }
	testing.expect(t, c.panel.focus == .Apply)
	apply_panel_key(c, {kind = .Pointer, usage_id = ra.SOURCES_CHANGE})
	testing.expect(t, !c.sources_request)
}

@(test)
finder_sources_request_refuses_while_refreshing :: proc(t: ^testing.T) {
	c := automatic_ctx(t)
	defer free_automatic(c)
	c.state.busy = true
	handle_sources_request(c, {})
	testing.expect(t, !c.stopping && !c.want_quit)
	testing.expect_value(t, string(c.panel.feedback[:c.panel.feedback_len]), SOURCES_BUSY)
	// A closed panel or the other page ignores the request without a dialog.
	c.state.busy = false
	c.usage_open = true
	c.panel.feedback_len = 0
	handle_sources_request(c, {})
	testing.expect_value(t, c.panel.feedback_len, u8(0))
}

@(test)
finder_stopping_turn_only_quits_once :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	c.stopping, c.want_quit = true, true
	out := stopping_turn(c, {})
	testing.expect_value(t, out.command, ra.Command.Quit)
	out = stopping_turn(c, {})
	testing.expect_value(t, out.command, ra.Command.None)
	testing.expect(t, !out.panel_present && out.replacement == nil)
}

@(test)
finder_borrowed_descriptor_is_not_closed :: proc(t: ^testing.T) {
	fd := p.open(".", {.DIRECTORY, .CLOEXEC})
	if !testing.expect(t, fd >= 0) {return}
	defer p.close(fd)
	c := make_ctx(t)
	defer free_ctx(c)
	c.has_lock, c.state_fd, c.owns_lock = true, fd, false
	release_lock(c)
	st: p.stat_t
	testing.expect(t, p.fstat(fd, &st) == .OK)
	testing.expect(t, !c.has_lock)
}
