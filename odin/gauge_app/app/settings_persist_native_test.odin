#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:testing"
import p "core:sys/posix"
import win "gekko:window"
import ds "../../dashboard_scene"
import ra "../../resident_app"
import gauge ".."

// Production Settings window driven by native mouse events. Every action is a
// Gekko window.send_synthetic_mouse Down and Up with through_window = true at
// the center of a control in the last submitted frame, delivered to this test's
// own NSWindow only. The existing budget_fixture_click hook test stays as is.
//
// The coordinator is the production one: parsed configuration, the state
// directory lease, restore_and_seed (two banks, initial revision 1 admitted by
// the resident application), a started worker and the unmodified app_next.
// Snapshot offers reach resident admission and are acknowledged from the
// resident's accepted revision. Nothing is withheld from the host.

// Zero marks the negative-control block; every other entry is a control tap.
PERSIST_PLAN := [?]u8{ra.USAGE_TAB, 2, 3, 4, ra.USAGE_BUDGET_PERCENT, ra.USAGE_TAB, ra.GENERAL_COST, 0, ra.GENERAL_COST}
PERSIST_NEGATIVES :: 7

Persist_Fixture :: struct {
	c:            ^Ctx,
	session:      ^ra.Budget_Fixture_Session,
	t:            ^testing.T,
	fd:           p.FD,
	step:         int,
	waiting:      bool,
	done:         bool,
	submitted:    u32,
	before:       gauge.Settings,
	turns:        int,
	last_command: ra.Command,
	offers:       int,
	at:           string,
	calls:        int,
	fail:         string,
	key:          bool,
	retries:      int,
}

persist_host_next :: proc(v: ra.View, user: rawptr) -> ra.Input {
	f := (^Persist_Fixture)(user)
	f.turns += 1
	out := app_next(v, f.c)
	// Recorded for the failure message and asserted at the end. Never altered.
	if out.command != .None {f.last_command = out.command}
	if out.replacement != nil {f.offers += 1}
	return out
}

// What disk holds, read through the production loaders.
persist_disk :: proc(fd: p.FD, configured: u32) -> (s: gauge.Settings, u, pr: Load_Status) {
	s = gauge.default_settings(configured)
	u = read_usage(fd, &s)
	pr = read_prefs(fd, &s)
	return
}

// The seven menu-usage-v1 bytes as stored.
usage_bytes :: proc(fd: p.FD) -> (buf: [7]u8, st: Load_Status) {
	st = read_record(fd, USAGE_FILE, buf[:])
	return
}

// Driver callbacks run outside the test runner's logger, so a failed
// testing.expect there is silent. Record the first failure on the fixture and
// report it from the test body.
pexp :: proc(f: ^Persist_Fixture, ok: bool, msg: string) -> bool {
	if !ok && len(f.fail) == 0 {f.fail = msg}
	return ok
}

// The resident application has admitted exactly what the coordinator
// acknowledged, and that view carries the live menu choices.
persist_admitted :: proc(f: ^Persist_Fixture) -> bool {
	c := f.c
	accepted, _, snap, ok := ra.budget_fixture_admitted(f.session)
	live := c.state.settings
	return ok && accepted != 0 && accepted == c.state.accepted_revision && c.state.outstanding_offer == 0 && c.offered_rev == 0 &&
		snap.tray.menu_mask == live.menu_mask && snap.tray.pie_mask == live.pie_mask && snap.tray.ratio_mask == live.ratio_mask &&
		snap.tray.cost_only == live.cost_only && snap.tray.show_cost == live.show_cost
}

persist_check :: proc(f: ^Persist_Fixture, panel: ^ra.Settings_Panel) -> bool {
	c := f.c
	disk, u, pr := persist_disk(f.fd, c.configured_mask)
	live := c.state.settings
	switch f.step {
	case 0: // Menu bar page: nothing is written by navigation.
		return pexp(f, panel.usage_open && c.usage_open && u == .Missing && pr == .Missing, "tab must open Menu bar without writing")
	case 1: // expanded menu visibility
		return pexp(f, live.menu_mask != f.before.menu_mask && disk.menu_mask == live.menu_mask && panel.usage[0] == live.menu_mask, "menu toggle must commit") &&
		       pexp(f, persist_admitted(f), "menu toggle must be admitted by the resident application")
	case 2: // pie
		return pexp(f, live.pie_mask != f.before.pie_mask && disk.pie_mask == live.pie_mask && panel.usage[1] == live.pie_mask,
			fmt.tprintf("pie toggle must commit before=%x live=%x disk=%x panel=%x u=%v pr=%v", f.before.pie_mask, live.pie_mask, disk.pie_mask, panel.usage[1], u, pr)) &&
		       pexp(f, persist_admitted(f), "pie toggle must be admitted by the resident application")
	case 3: // ratio
		return pexp(f, live.ratio_mask != f.before.ratio_mask && disk.ratio_mask == live.ratio_mask && panel.usage[2] == live.ratio_mask, "ratio toggle must commit") &&
		       pexp(f, persist_admitted(f), "ratio toggle must be admitted by the resident application")
	case 4: // credit (Budget percentage)
		return pexp(f, (live.ratio_mask != f.before.ratio_mask || live.cost_only != f.before.cost_only) && disk.ratio_mask == live.ratio_mask && disk.cost_only == live.cost_only, "credit toggle must commit") &&
		       pexp(f, persist_admitted(f), "credit toggle must be admitted by the resident application")
	case 5: // back to Budget & sources
		return pexp(f, !panel.usage_open && !c.usage_open, "tab must return to Budget & sources")
	case 6: // General Show cost: prefs record only
		buf, st := prefs_bytes(f.fd)
		return pexp(f, st == .Loaded && buf[1] == 0 && !live.show_cost && !disk.show_cost && !panel.show_cost, "show cost must commit to settings-v1") &&
		       pexp(f, disk.menu_mask == live.menu_mask && disk.ratio_mask == live.ratio_mask, "General edit must not disturb menu-usage-v1") &&
		       pexp(f, persist_admitted(f), "show cost must be admitted by the resident application")
	case 8: // the same control works again after the rejected save
		buf, st := prefs_bytes(f.fd)
		return pexp(f, st == .Loaded && buf[1] == 1 && live.show_cost && disk.show_cost && panel.show_cost, "show cost must commit again after a rejected save") &&
		       pexp(f, disk.menu_mask == live.menu_mask && disk.ratio_mask == live.ratio_mask && live.menu_mask == f.before.menu_mask, "retry must not disturb menu-usage-v1") &&
		       pexp(f, persist_admitted(f), "retry must be admitted by the resident application")
	}
	return false
}

// Negative controls on the Budget & sources page, all against the real window.
persist_negatives :: proc(f: ^Persist_Fixture) {
	c := f.c
	f.at = "negatives"
	before := c.state.settings
	disk0, _, _ := persist_disk(f.fd, c.configured_mask)
	bytes0, _ := prefs_bytes(f.fd)
	usage0, _ := usage_bytes(f.fd)
	unchanged := proc(f: ^Persist_Fixture, before: gauge.Settings, disk0: gauge.Settings, bytes0: [gauge.PREFS_LEN]u8, usage0: [7]u8, what: string) {
		c := f.c
		disk, _, _ := persist_disk(f.fd, c.configured_mask)
		bytes, _ := prefs_bytes(f.fd)
		usage, _ := usage_bytes(f.fd)
		pexp(f, c.state.settings == before, fmt.tprintf("%s must not change live settings", what))
		pexp(f, disk == disk0 && bytes == bytes0 && usage == usage0, fmt.tprintf("%s must not write", what))
	}
	// A page-stale action: menu cells do not exist here, so no point is produced.
	pexp(f, !ra.budget_fixture_mouse(.Down, 3) && ra.budget_fixture_pending_keys() == 0, "stale page action must not be deliverable")
	// Crossed press and release on different enabled targets.
	pexp(f, ra.budget_fixture_drag_between(ra.GENERAL_COST, ra.GENERAL_REFRESH), "crossed events must still reach the window")
	pexp(f, ra.budget_fixture_pending_keys() == 0, "crossed press and release must not queue an action")
	_ = ra.budget_fixture_next()
	unchanged(f, before, disk0, bytes0, usage0, "crossed gesture")
	// Disabled targets: Refresh is at its default and login is unavailable here.
	// Whether or not the window routes the tap, nothing may change or be written.
	for id in ([2]u8{ra.GENERAL_REFRESH, ra.GENERAL_LOGIN}) {
		_ = ra.budget_fixture_tap(id)
		_ = ra.budget_fixture_next()
		unchanged(f, before, disk0, bytes0, usage0, "disabled target")
	}
	// Failed frame: a save through an invalid descriptor changes nothing visible.
	c.state_fd = -1
	if pexp(f, ra.budget_fixture_tap(ra.GENERAL_COST), "failed-save tap must be delivered") {_ = ra.budget_fixture_next()}
	c.state_fd = f.fd
	pexp(f, c.panel.feedback_len > 0, "failed save must be visible")
	unchanged(f, before, disk0, bytes0, usage0, "failed save")
}

persist_driver :: proc(event: ra.Budget_Fixture_Event, window: ^win.Window, panel: ^ra.Settings_Panel, user: rawptr) -> bool {
	f := (^Persist_Fixture)(user)
	c := f.c
	f.calls += 1
	f.at = "enter"
	if event == .Timeout {
		pexp(f, false, "native settings fixture timed out")
		return false
	}
	if !ra.budget_fixture_has_submission() {f.at = "no-submission"; return true}
	if f.waiting {
		f.at = "waiting"
		if win.gpu_snapshot(window).submitted <= f.submitted {return true}
		// A repaint of the previous gesture can land first. Live, disk and the
		// resident's admission advance on host turns; give them a bounded number
		// of frames.
		if !persist_check(f, panel) {
			f.retries += 1
			if f.retries < 30 {f.fail = ""; return true}
			return false
		}
		f.retries = 0
		f.waiting = false
		f.step += 1
		return true
	}
	if f.step == 0 && !pexp(f, ra.budget_fixture_set_next(persist_host_next, f), "set_next must install the host turn") {return false}
	if f.step == PERSIST_NEGATIVES {
		persist_negatives(f)
		f.step += 1
		return len(f.fail) == 0
	}
	if f.step < len(PERSIST_PLAN) {
		f.at = "tap"
		f.before = c.state.settings
		f.submitted = win.gpu_snapshot(window).submitted
		id := PERSIST_PLAN[f.step]
		f.key = ra.budget_fixture_make_key()
		if !pexp(f, ra.budget_fixture_tap(id), "native Down/Up must be delivered for the control") {f.at = "tap-undelivered"; return false}
		if !pexp(f, ra.budget_fixture_pending_keys() > 0, "the window must route the tap into the resident mailbox") {f.at = "tap-unrouted"; return false}
		if !pexp(f, ra.budget_fixture_next(), "host must drain the tap") {return false}
		f.waiting = true
		f.at = "tapped"
		return true
	}
	// Relaunch against the same fixture directory restores the committed state
	// and builds the same first snapshot a production start would offer.
	f.at = "relaunch"
	live := c.state.settings
	r := make_ctx(f.t)
	defer free_ctx(r)
	r.state_fd = f.fd
	r.configured_mask = c.configured_mask
	r.saved = gauge.default_settings(r.configured_mask)
	defer free_banks(r)
	if pexp(f, restore_and_seed(r), "relaunch must build its first snapshot") {
		s := r.state.settings
		pexp(f, s.menu_mask == live.menu_mask && s.pie_mask == live.pie_mask && s.ratio_mask == live.ratio_mask &&
			s.cost_only == live.cost_only && s.show_cost == live.show_cost && s.show_cost, "relaunch must restore every committed preference")
		tray := &r.banks[0].snap.tray
		pexp(f, r.banks[0].snap.revision == 1 && tray.menu_mask == live.menu_mask && tray.pie_mask == live.pie_mask &&
			tray.ratio_mask == live.ratio_mask && tray.show_cost == live.show_cost, "relaunch snapshot must carry the committed choices")
	}
	// Real admission happened and was never withheld or ended the application.
	pexp(f, f.offers > 0, "snapshot offers must reach resident admission")
	pexp(f, f.last_command == .None && !c.stopping && !c.state.stopping, fmt.tprintf("the host must not have been asked to open or quit (%v)", f.last_command))
	f.done = len(f.fail) == 0
	return false
}

@(test)
settings_persist_native_window :: proc(t: ^testing.T) {
	when !#config(GAUGE_SETTINGS_FIXTURE, false) { return }
	parent :: #config(USAGE_STATE_DIR, "")
	dir, err := os.make_directory_temp(parent, "gauge-native-persist-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	claude_path := fmt.tprintf("%s/claude.jsonl", dir)
	codex_path := fmt.tprintf("%s/codex.jsonl", dir)
	for path in ([2]string{claude_path, codex_path}) {
		fh, ferr := os.open(path, {.Write, .Create, .Excl})
		if !testing.expect(t, ferr == nil) {return}
		_ = os.close(fh)
	}

	// Production configuration through the production parser; no overrides.
	cfg, cerr := gauge.parse([]string{"--state-dir", state_dir, "--claude", claude_path, "--codex", codex_path}, context.allocator)
	if !testing.expect_value(t, cerr, gauge.Config_Error.None) {return}
	defer gauge.destroy_config(&cfg)

	c := new(Ctx, context.allocator)
	if !testing.expect(t, c != nil) {return}
	defer free(c, context.allocator)
	c.allocator = context.allocator
	c.offered_idx = -1
	c.cfg = cfg
	c.configured_mask = gauge.configured_mask(&c.cfg)
	c.overrides = {has_refresh = cfg.has_refresh, refresh_secs = cfg.refresh_secs, has_budget = cfg.has_budget, budget_cents = cfg.budget_cents}
	c.saved = gauge.default_settings(c.configured_mask)
	c.state = gauge.init_state(gauge.live_from_saved(c.saved, c.configured_mask, c.overrides))
	if !testing.expect(t, gauge.init_worker(&c.worker, &c.cfg, context.allocator)) {return}
	defer gauge.destroy_worker(&c.worker)

	busy, locked := acquire_lock(cfg.state_dir, c)
	if !testing.expect(t, locked && !busy, "the isolated state directory lease must be acquired") {return}
	defer release_lock(c)
	defer free_banks(c)
	if !testing.expect(t, restore_and_seed(c), "the initial snapshot must be built as in production") {return}
	testing.expect(t, c.accepted_idx == 0 && c.banks[0].snap.revision == 1 && c.state.accepted_revision == 1 && c.state.issued_revision == 1)

	// Settings was opened from the menu. The fixture window below is that
	// window, so the open request is already satisfied.
	apply_intent(c, {kind = .OpenSettings})
	c.open_requested = false
	c.usage_open = false

	if !testing.expect(t, gauge.start_worker(&c.worker), "the synthetic worker must start") {return}
	defer {
		gauge.signal_stop(&c.worker)
		gauge.stop_worker(&c.worker)
		_, _ = gauge.take_completion(&c.worker)
	}

	panel := panel_to_resident(&c.panel, c.state.busy, c.configured_mask)
	panel.interaction_epoch = c.interaction_epoch
	panel.usage_open = false
	panel.usage = usage_masks(c.state.settings)
	panel.show_cost = c.state.settings.show_cost
	panel.refresh_secs = c.state.settings.refresh_secs
	panel.login = u8(c.state.settings.login)
	session: ra.Budget_Fixture_Session
	defer ra.budget_fixture_session_release(&session)
	// The fixture session release does not drop the source the resident scope
	// admitted for the accepted snapshot (resident_app is frozen for this plan);
	// release it here so the memory-checked run reports only this test's leaks.
	defer if session.initialized && session.state.scope.has_admitted_source {
		ds.source_destroy(&session.state.scope.admitted_source)
		session.state.scope.admitted_source, session.state.scope.has_admitted_source = {}, false
	}
// The first snapshot is admitted by the resident application itself, as ra.run does.
	if !testing.expect(t, ra.budget_fixture_session_init(&session, panel, 1, false, &c.banks[0].snap), "native fixture preparation failed") {return}
	f := Persist_Fixture{c = c, session = &session, t = t, fd = c.state_fd}
	result := ra.budget_fixture_attempt(&session, persist_driver, &f)
	testing.expect(t, result.submitted && !result.timed_out, fmt.tprintf("native settings fixture must submit without timeout: %v", win.result_diag(&result.window)))
	testing.expect(t, f.done && f.step == len(PERSIST_PLAN), fmt.tprintf("native journey stopped at step %d waiting=%v ticks=%d ready=%d phase=%d quitting=%v terminal=%d quit_source=%d visible=%v fault=%v reason=%v failure=%v want_quit=%v turns=%d command=%v offers=%d at=%s calls=%d key=%v fail=%s", f.step, f.waiting, result.ticks, result.ready_ticks, result.phase, result.quitting, result.terminal, result.quit_source, result.visible, result.fault, result.window.reason, result.window.failure, c.want_quit, f.turns, f.last_command, f.offers, f.at, f.calls, f.key, f.fail))
}
