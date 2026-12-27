#+build darwin
package main

// Runnable menu-bar + dashboard app: parses explicit sources, holds the
// state-directory lock, drives resident_app with gauge_app's coordinator
// and one worker thread, and cleans up in order on every exit path.
//
//   gauge --state-dir D --claude F.jsonl [--codex F] [--agy CONV F]
//         [--rate-limits FILE] [--budget 10] [--refresh 60] [--ui dashboard|settings|menu-settings]
//
// Exit codes: 0 clean quit, 1 terminal runtime/cleanup failure,
// 2 syntax/config, 3 duplicate launch (lock busy).

import "core:mem"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import gauge ".."
import ds "../../dashboard_scene"
import po "../../dashboard_scene/panel_order"
import smd "../../sys_metrics/darwin"
import ra "../../resident_app"
import tm "../../tray_model"
import ob "../onboarding"

Day_Slice :: ra.Day_Slice
Session_Slice :: ra.Session_Slice
Offset_Slice :: ra.Offset_Slice

#assert(gauge.MAX_CELLS == ra.MAX_SESSIONS)
#assert(gauge.IDENTITY_MACHINE_BYTES == ra.MAX_FIELD_BYTES)
#assert(gauge.IDENTITY_MODEL_BYTES == ra.MAX_FIELD_BYTES)

Bank :: struct {
	codex_observed: i64,
	snap:     ra.Snapshot,
	providers: [5]tm.Provider,
	reason:   [gauge.MAX_REASON_BYTES]u8,
	tz_buf:   [16]u8,
	days:     Day_Slice,
	sessions: Session_Slice,
	offsets:  Offset_Slice,
	// Borrowed by snap.source: owned color rules and the remote notice.
	colors:      ds.Series_Colors,
	status_note: [ds.STATUS_NOTE_BYTES]u8,
}

bank_free :: proc(b: ^Bank, a: mem.Allocator) {
	if b.days != nil { delete(b.days, a); b.days = nil }
	if b.sessions != nil { delete(b.sessions, a); b.sessions = nil }
	if b.offsets != nil { delete(b.offsets, a); b.offsets = nil }
	colors_destroy(&b.colors, a)
	b.snap = {}
}

Ctx :: struct {
 system: System_State,
	history_days: i64,
	cfg:             gauge.Config,
	configured_mask: u32,
	state:           gauge.State,
	worker:          gauge.Worker,
	panel:           gauge.Panel_State,
	banks:           [2]Bank,
	accepted_idx:    int,
	offered_idx:     int,
	offered_rev:     u64,
	pending:         [4]tm.Intent,
	pending_n:       int,
	start_sent:      bool,
	quit_sent:       bool,
	want_quit:       bool,
	open_requested:  bool,
	publish_pending: bool,
	lock_fd:         posix.FD,
	owns_lock:       bool, // this Ctx opened lock_fd/state_fd; automatic sessions only borrow state_fd
	session:         ^ob.Session, // automatic launch: holds the lease, closed last by run_session
	automatic:       bool,
	sources_request: bool, // Change Sources was activated; handled once in app_next
	stopping:        bool, // sources were replaced: no old-config work until quit
	fixture_step:    int,
	synth_pending:   bool, // a refused dispatch awaiting its error completion
	synth_id:        u64,
	synth_epoch:     u64,
	state_fd:        posix.FD,
	usage_open: bool,
	usage_focus: u8,
 interaction_epoch: u64,
	last_order:      po.Order,
	last_filter:     ra.Filter_State,
	last_view:       ra.View_State,
	fetch_disabled_mask: u32, // bit 0 = Kiro disabled, bit 1 = Muse disabled
	custom_cycle_hours:  u32, // 0 = Daily/Weekly, >0 = rolling N-hour cycle
	has_lock:        bool,
	allocator:       mem.Allocator,
	panel_attempt:   u64,
	feedback:        [gauge.MAX_REASON_BYTES]u8,
	feedback_len:    u8,
	launch:          gauge.Launch_Adapter, // injected; zero = Unavailable
	// Last committed preferences, distinct from state.settings (the live view
	// that also carries explicit command-line overrides). Seeded lazily from
	// live settings when a caller never restored from disk (tests).
	saved:           gauge.Settings,
	saved_ready:     bool,
	overrides:       gauge.Overrides,
	usage_blocked:   bool, // unreadable record: never blindly overwritten
	prefs_blocked:   bool,
	edit_ok:         bool, // outcome of the latest Edit_* do_step
	// Off-UI limits reader and its main-thread cache. The cache keeps raw
	// per-provider observations; every publication reprojects them against
	// the live clock (W3-LIMITS-PUBLICATION-CLOCK).
	limits_worker:       Limits_Worker,
	dir_cache:           Dir_Cache,
	remote:              Remote_Worker,
	remote_reports:      Remote_Reports,
	colors:              ds.Series_Colors, // last good chart-colors-v1.json
	colors_stamp:        Override_Stamp,
	last_unauthorized_mask: u32, // mask applied to the latest snapshot
	cached_limits:       Limits_Result,
	limits_minute:       i64,
	last_limits_stat:    Limits_Stat,
	last_refreshing:     bool,
	dispatched_history_days: i64, // history_days of the currently running worker job
	// Committed Codex log quota (and the binding it was scanned under).
	cached_codex_quota:   gauge.Codex_Quota,
	cached_codex_binding: u64,
	seen_attempt:        u64,
	zone:                gauge.Limits_Host, // zone rules; zero = system zone
	fatal:              string, // static reason for an internal fatal stop
}

now_mono_secs :: proc() -> i64 {
	ts: posix.timespec
	_ = posix.clock_gettime(.MONOTONIC, &ts)
	return i64(ts.tv_sec)
}

set_bank_reason :: proc(b: ^Bank, text: string) -> string {
	n := min(len(text), len(b.reason))
	copy(b.reason[:], text[:n])
	return string(b.reason[:n])
}

set_ctx_feedback :: proc(c: ^Ctx, text: string) {
	n := min(len(text), len(c.feedback))
	copy(c.feedback[:], text[:n])
	c.feedback_len = u8(n)
}

ctx_feedback :: proc(c: ^Ctx) -> string { return string(c.feedback[:c.feedback_len]) }

// Transient launch feedback ends at the next lifecycle progress
// (Refresh/Edit_Query/Cancel step, a publishing Complete, or panel
// close) -- never inside build_snapshot, and never permanently in
// the CLI build where the adapter cannot confirm a change (B2).
clear_ctx_feedback :: proc(c: ^Ctx) {
	c.feedback_len = 0
	gauge.panel_set_feedback(&c.panel, "")
}

// Read-only OS observation; Unavailable unless this is the bundled app.
launch_get :: proc(ctx: rawptr) -> gauge.Launch_Login {
	_ = ctx
	return launch_get_native()
}

// One guarded OS write; only reached from the explicit Settings intent.
launch_set :: proc(ctx: rawptr, on: bool) -> gauge.Launch_Login {
	_ = ctx
	return launch_set_native(on)
}

binding_key_now :: proc(c: ^Ctx) -> u64 {
	return gauge.binding_key_for(&c.cfg, c.state.settings.enabled_mask)
}

// A rolling cycle needs the directory scanner; without it (explicit sources,
// fixtures) the saved value is kept but not applied.
effective_custom_hours :: proc(c: ^Ctx) -> u32 {
	return c.custom_cycle_hours if c.worker.dir_scan != nil else 0
}

execute_effects :: proc(c: ^Ctx, eff: gauge.Effects) {
	// Slot ownership first: promote the accepted slot, release the old one,
	// strictly before any queued redispatch can lend a slot.
	gauge.worker_settle(&c.worker, eff)
	if eff.signal_stop {
		gauge.signal_stop(&c.worker)
	}
	if eff.dispatch {
		gauge.clear_stop(&c.worker)
		job := eff.dispatch_job
		job.history_days = c.history_days
		c.dispatched_history_days = c.history_days
		job.custom_cycle_hours = effective_custom_hours(c)
		// Automatic sessions re-verify the enabled selected files before any
		// content is consumed; that recheck runs on the worker thread
		// (c.worker.recheck), never here.
		if !gauge.dispatch(&c.worker, job) {
			// Slot busy is a coordinator bug; fail closed via quit.
			c.fatal = "refresh worker slot unavailable"
			c.want_quit = true
		}
	}
	if eff.publish != gauge.Publish_Kind.None {
		c.publish_pending = true
	}
	if eff.stop {
		c.want_quit = true
	}
}

do_step :: proc(c: ^Ctx, ev_in: gauge.Event) -> gauge.Effects {
	ev := ev_in
	// The binding hash is only needed by events that can dispatch.
	#partial switch ev.kind {
	case .Start, .Due, .Refresh, .Edit_Query: ev.binding_key = binding_key_now(c)
	case .Complete: if c.state.pending { ev.binding_key = binding_key_now(c) }
	}
	// Explicit user-driven lifecycle progress clears transient
	// launch feedback before the transition (B2).
	if ev.kind == .Refresh || ev.kind == .Edit_Query || ev.kind == .Cancel {
		clear_ctx_feedback(c)
	}
	is_edit := ev.kind == .Edit_Query || ev.kind == .Edit_Display
	saved_next: gauge.Settings
	if is_edit {
		c.edit_ok = false
		if !c.saved_ready {c.saved,c.saved_ready = c.state.settings,true}
		// Reject invalid or stopped edits before any I/O.
		if c.state.stopping || gauge.validate_patch(ev.patch,ev.configured) != .None {return {}}
		saved_next = c.saved
		// Menu-bar fields have no command-line override, so live is their
		// committed view; this also covers hosts that restore from disk.
		saved_next.menu_mask,saved_next.pie_mask = c.state.settings.menu_mask,c.state.settings.pie_mask
		saved_next.ratio_mask,saved_next.cost_only = c.state.settings.ratio_mask,c.state.settings.cost_only
		_,_ = gauge.apply_patch(&saved_next,ev.patch,ev.configured)
		if ev.patch.enabled_set {
			ev.binding_key = gauge.binding_key_for(&c.cfg,ev.patch.enabled_mask & ev.configured & gauge.SRC_ALL_BITS)
		}
	}
	if !is_edit {
		eff := gauge.step_ptr(&c.state, &ev)
		finish_step(c, ev, eff)
		return eff
	}
	// Edits step a local candidate: c.state stays intact until the record is
	// committed (commit-before-apply).
	st := c.state
	eff := gauge.step_ptr(&st, &ev)
	{
		if st.stopping && !c.state.stopping {
			c.state = st
			execute_effects(c, eff)
			return eff
		}
		// The record is the commit point: persist before installing the
		// candidate state or running any effect.
		if c.has_lock && !persist_candidate(c,saved_next) {
			gauge.panel_set_feedback(&c.panel,"Save failed; nothing changed")
			fmt.eprintln("gauge: could not save settings")
			return {}
		}
		c.saved = saved_next
		c.edit_ok = true
	}
	old_mask := c.state.settings.enabled_mask
	old_refresh := c.state.settings.refresh_secs
	c.state = st
	if st.settings.refresh_secs != old_refresh {
		gauge.rearm_deadline(&c.state, now_mono_secs())
	}
	if st.settings.enabled_mask != old_mask {
		// The committed log quota belongs to the old source selection.
		c.cached_codex_quota = {}
		c.cached_codex_binding = 0
		sync_fetch_skip_mask(c)
	}
	finish_step(c, ev, eff)
	// A display edit may rewrite the limits file: reread off the UI thread.
	if has_limits_file(c) {
		limits_worker_request(&c.limits_worker)
	}
	return eff
}

finish_step :: proc(c: ^Ctx, ev: gauge.Event, eff: gauge.Effects) {
	execute_effects(c, eff)
	// A completion that actually publishes (Ready/Error) is also
	// lifecycle progress: the transient warning must not wedge the
	// tray across later refreshes (B2).
	if ev.kind == .Complete && eff.publish != gauge.Publish_Kind.None {
		clear_ctx_feedback(c)
	}
}

apply_intent :: proc(c: ^Ctx, intent: tm.Intent, v: ra.View = {}) {
	s := &c.state
	if intent.deferred_display {
		s := c.state.settings
		#partial switch intent.kind {
		case .SetPieMask:
			bit := intent.chart_bit
			if intent.origin_mask != s.pie_mask || bit == 0 || bit & (bit - 1) != 0 || bit & tm.CHART_ELIGIBLE_MASK == 0 || intent.mask != (s.pie_mask ~ bit) || intent.mask == 0 {return}
		case .SetRatioMask:
			bit := intent.chart_bit
			if intent.origin_mask != s.ratio_mask || bit == 0 || bit == tm.BUDGET_BIT || bit & (bit - 1) != 0 || bit & tm.CHART_ELIGIBLE_MASK == 0 || intent.mask != (s.ratio_mask ~ bit) {return}
		case .SetBudgetDisplay:
			if intent.origin_mask != s.ratio_mask || intent.origin_cost_only != s.cost_only {return}
			on := s.ratio_mask & tm.BUDGET_BIT != 0 && !s.cost_only
			mask := s.ratio_mask | tm.BUDGET_BIT
			if on {mask = s.ratio_mask &~ tm.BUDGET_BIT}
			if intent.mask != mask || intent.flag != on {return}
		case: return
		}
	}
	switch intent.kind {
	case .Refresh:
		limits_worker_request(&c.limits_worker, true)
		_ = do_step(c, gauge.Event{kind = .Refresh})
	case .ClearRefreshOverride:
		gauge.rearm_deadline(s, now_mono_secs())
		limits_worker_request(&c.limits_worker, true)
		_ = do_step(c, gauge.Event{kind = .Refresh})
	case .OpenSettings:
        c.interaction_epoch += 1
		c.usage_open = false
		c.usage_focus = 0
		// Fresh read-only observation of the OS login status; other
		// settings and drafts are untouched and nothing is written.
		if seen := login_observe_adapter(c.launch); seen != s.settings.login {
			_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{login_set = true, login = seen}, configured = c.configured_mask})
		}
		// An already-active panel keeps its unapplied draft.
		_ = gauge.panel_open_or_refresh(&c.panel, s.settings)
		// Without a Live owner the panel is detached from any closing
		// attempt so windowClosed cannot wipe it; the next Live attempt
		// claims it (W3-PANEL-CLOSING-ACTIVE).
		c.panel_attempt = v.attempt if v.phase == .Live else 0
		if c.feedback_len > 0 { gauge.panel_set_feedback(&c.panel, ctx_feedback(c)) }
		c.open_requested = true
	case .SetLaunchAtLogin:
		// Injected adapter (B2): production injects launch_get/set in
		// run_app; tests inject a reversible fake. A zero adapter is
		// honestly Unavailable, never a hardcoded dead path.
		out := login_request(c.launch, c.state.stopping, intent.flag)
		if out.kind == .Unavailable {
			gauge.panel_set_feedback(&c.panel, "Launch at login unavailable in this build; setting unchanged")
			// Visible even while the dashboard/panel is closed: the
			// next snapshot carries it as tray error + reason in
			// Loading, Ready, Error and Canceled alike (B2/B5).
			// Prior checkbox kept: settings.login untouched.
			set_ctx_feedback(c, "Launch at login unavailable in this build; setting unchanged")
			c.publish_pending = true
		} else if out.kind == .Confirmed {
			// Independent readback equals the request; confirmed
			// change clears any earlier feedback.
			patch := gauge.Patch{login_set = true, login = out.login}
			_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = patch, configured = c.configured_mask})
			c.feedback_len = 0
			gauge.panel_set_feedback(&c.panel, "")
			c.publish_pending = true
		} else if out.kind == .Pending {
			// Approval pending: shown as such, never as success.
			patch := gauge.Patch{login_set = true, login = .Requires_Approval}
			_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = patch, configured = c.configured_mask})
			gauge.panel_set_feedback(&c.panel, "Launch at login awaits approval in System Settings")
			set_ctx_feedback(c, "Launch at login awaits approval in System Settings")
			c.publish_pending = true
		} else {
			gauge.panel_set_feedback(&c.panel, "Launch at login could not be confirmed")
			set_ctx_feedback(c, "Launch at login could not be confirmed")
			c.publish_pending = true
		}
	case .SetShowCost:
		_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{show_cost_set = true, show_cost = intent.flag}, configured = c.configured_mask})
	case .SetPieMask:
		if intent.mask & tm.CHART_ELIGIBLE_MASK == 0 || intent.mask &~ tm.CHART_ELIGIBLE_MASK != 0 {return}
		_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{pie_set = true, pie_mask = intent.mask}, configured = c.configured_mask})
	case .SetRatioMask:
		_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{ratio_set = true, ratio_mask = intent.mask}, configured = c.configured_mask})
	case .SetBudgetDisplay:
		_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{ratio_set = true, ratio_mask = intent.mask, cost_only_set = true, cost_only = intent.flag}, configured = c.configured_mask})
	case .None, .OpenDashboard, .Quit:
		// Internal to resident_app; nothing to forward.
	}
}

// ---- state-directory lock ---------------------------------------------------

acquire_lock :: proc(state_dir: string, c: ^Ctx) -> (busy: bool, ok: bool) {
	// A missing directory is created owner-only in one step, so there is no
	// window where it exists with looser bits.
	private := os.Permissions{.Read_User, .Write_User, .Execute_User}
	if err := os.make_directory_all(state_dir, private); err != nil && err != .Exist { return false, false }
	dir_c := strings.clone_to_cstring(state_dir, context.temp_allocator)
	dir_fd := posix.open(dir_c, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
	if dir_fd < 0 { return false, false }
	keep_dir := false
	defer if !keep_dir {_ = posix.close(dir_fd)}
	// Directory must be private and writable: directory-owned, owner-only
	// (no group/other bits), owner-write. A directory this launch just
	// created is made 0700; a pre-existing loose directory fails closed.
	{
		st: posix.stat_t
		if posix.fstat(dir_fd, &st) != .OK { return false, false }
		is_dir := posix.S_ISDIR(st.st_mode)
		if !is_dir { return false, false }
		group_other: posix.mode_t = {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
		if u32(st.st_uid) != u32(posix.geteuid()) { return false, false }
			if st.st_mode & group_other != {} { return false, false }
			if .IWUSR not_in st.st_mode { return false, false }
	}
	name_c := strings.clone_to_cstring("gauge.lock", context.temp_allocator)
	fd := posix.openat(dir_fd, name_c, {.RDWR, .CREAT, .NOFOLLOW, .CLOEXEC}, posix.mode_t{.IRUSR, .IWUSR})
	if fd < 0 { return false, false }
	// Regular, owner-only, single-link, owned by the effective user.
	{
		st: posix.stat_t
		if posix.fstat(fd, &st) != .OK { _ = posix.close(fd); return false, false }
		if !posix.S_ISREG(st.st_mode) { _ = posix.close(fd); return false, false }
		if u32(st.st_uid) != u32(posix.geteuid()) { _ = posix.close(fd); return false, false }
		if u32(st.st_nlink) != 1 { _ = posix.close(fd); return false, false }
		group_other: posix.mode_t = {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
		if st.st_mode & group_other != {} {
			if posix.fchmod(fd, posix.mode_t{.IRUSR, .IWUSR}) != .OK { _ = posix.close(fd); return false, false }
			st2: posix.stat_t
			if posix.fstat(fd, &st2) != .OK || st2.st_mode & group_other != {} { _ = posix.close(fd); return false, false }
		}
	}
	var: posix.flock
	var.l_type = .WRLCK
	var.l_whence = 0 // SEEK_SET
	rc := posix.fcntl(fd, .SETLK, &var)
	if rc != 0 {
		errno_now := posix.get_errno()
		_ = posix.close(fd)
		if errno_now == .EAGAIN || errno_now == .EACCES { return true, false }
		return false, false
	}
	c.lock_fd = fd
	c.state_fd = dir_fd
	keep_dir = true
	c.last_order = read_order(dir_fd)
	c.has_lock = true
	c.owns_lock = true
	return false, true
}

free_banks :: proc(c: ^Ctx) {
	for i in 0 ..< 2 { bank_free(&c.banks[i], c.allocator) }
}

release_lock :: proc(c: ^Ctx) {
	// A borrowed descriptor (automatic session) belongs to the session, which
	// is closed last by run_session; closing it here would drop the lease.
	if c.has_lock && c.owns_lock {
		_ = posix.close(c.state_fd)
		_ = posix.close(c.lock_fd)
	}
	c.has_lock = false
	c.owns_lock = false
}

// ---- entry ------------------------------------------------------------------

// Leak tracking is a debug/test aid; production (-o:speed) runs without it.
TRACK_MEMORY :: #config(GAUGE_TRACK_MEMORY, ODIN_DEBUG || ODIN_TEST)

// Test-only prepublication barrier, compiled in by a build define and never
// reachable through a public flag. It announces itself through the file named
// by GAUGE_QUERY_BARRIER_FILE and then waits to be signalled.
QUERY_BARRIER :: #config(GAUGE_QUERY_BARRIER, false)

query_barrier :: proc() {
	path := posix.getenv("GAUGE_QUERY_BARRIER_FILE")
	if path == nil { return }
	fd := posix.open(path, {.WRONLY, .CREAT, .TRUNC}, posix.mode_t{.IRUSR, .IWUSR})
	if fd >= 0 { _ = posix.close(fd) }
	for { _ = posix.sleep(1) }
}

write_all_fd :: proc(fd: posix.FD, data: []u8) -> bool {
	n := 0
	for n < len(data) {
		// Type the length as int before converting: inside uint(...), len
		// would otherwise be inferred as uint and clash with the int offset.
		remaining: int = len(data) - n
		written := posix.write(fd, raw_data(data[n:]), uint(remaining))
		if written <= 0 || int(written) > remaining { return false }
		n += int(written)
	}
	return true
}

// query_stage parses, takes the private state lease, runs one offline query,
// destroys every owned resource and releases the lease last. It never
// prints; the caller publishes after the allocator check.
query_stage :: proc(allocator: mem.Allocator, out: ^gauge.Query_Output) -> (code: int, diag: string) {
	req, perr := gauge.parse_query(os.args[1:], allocator)
	if perr == .Allocation { return 1, "unavailable" }
	if perr != .None { return 2, "invalid arguments" }
	// The state directory must already exist: nothing is created here.
	fi, serr := os.lstat(req.cfg.state_dir, allocator)
	if serr != nil {
		gauge.destroy_config(&req.cfg)
		return 1, "unavailable"
	}
	os.file_info_delete(fi, allocator)
	ctx, alloc_err := new(Ctx, allocator)
	if alloc_err != nil || ctx == nil {
		gauge.destroy_config(&req.cfg)
		return 1, "unavailable"
	}
	ctx.allocator = allocator
	busy, locked := acquire_lock(req.cfg.state_dir, ctx)
	if busy || !locked {
		gauge.destroy_config(&req.cfg)
		free(ctx, allocator)
		if busy { return 3, "busy" }
		return 1, "unavailable"
	}
	res := gauge.query_run(&req, allocator, {})
	out^ = res
	gauge.destroy_config(&req.cfg)
	release_lock(ctx)
	free(ctx, allocator)
	return res.code, res.diag
}

run_query :: proc(allocator: mem.Allocator, track: ^mem.Tracking_Allocator) -> int {
	out: gauge.Query_Output
	code, diag := query_stage(allocator, &out)
	// Check the allocator before anything is published. Tracker locations
	// and pointers are never printed for these verbs.
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		code, diag = 1, "unavailable"
		out = {}
	}
	when QUERY_BARRIER { query_barrier() }
	if out.out.n > 0 {
		if !write_all_fd(1, out.out.b[:out.out.n]) { code, diag = 1, "unavailable" }
	}
	if diag != "" {
		line := fmt.tprintf("%s\n", diag)
		_ = write_all_fd(2, transmute([]u8)line)
	}
	return code
}

main :: proc() {
	// Offline queries run before any GUI entry, tracked in every build.
	if _, is_query := gauge.query_verb_of(os.args[1:]); is_query {
		query_track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&query_track, context.allocator)
		query_code := run_query(mem.tracking_allocator(&query_track), &query_track)
		mem.tracking_allocator_destroy(&query_track)
		os.exit(query_code)
	}
	when !TRACK_MEMORY {
		os.exit(run_app(context.allocator))
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	allocator := mem.tracking_allocator(&track)
	code := run_app(allocator)
	// Check leaks/bad frees BEFORE destroying the tracker (B3):
	// tracking_allocator_destroy clears allocation_map and
	// bad_free_array, so checking after it is a literal no-op.
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		for _, e in track.allocation_map {
			fmt.eprintfln("gauge: leak of %d bytes at %v", e.size, e.location)
		}
		for b in track.bad_free_array {
			fmt.eprintfln("gauge: bad free of %p at %v", b.memory, b.location)
		}
		code = 1
	}
	mem.tracking_allocator_destroy(&track)
	os.exit(code)
}

run_app :: proc(allocator: mem.Allocator) -> int {
	args := os.args[1:]
	if len(args) == 0 { return run_automatic(allocator) }
	// Explicit arguments: the existing parser, state-directory lock and
	// errors. No saved selection, prompt or discovery is ever consulted.
	cfg, cerr := gauge.parse(args, allocator)
	if cerr != .None {
		fmt.eprintfln("gauge: invalid arguments (%v)", cerr)
		return 2
	}
	return run_session(allocator, cfg, nil, false)
}

// Finder / Dock launch without arguments: start the accessory application
// once, let the user choose sources (or reload the saved choice) through
// native dialogs, then continue in the same accessory with the lease that
// onboarding already holds.
run_automatic :: proc(allocator: mem.Allocator) -> int {
	if res := ra.begin_accessory(); res != .Ok {
		fmt.eprintfln("gauge: cannot start the application (%v)", res)
		return 1
	}
	h := Host_Dialogs{allocator = allocator}
	r := resolve_or_discover(allocator, host_dialogs(&h), host_env())
	host_release_pick(&h)
	switch r.status {
	case .Ready:
		return run_session(allocator, r.config, r.session, true)
	case .Cancelled:
		return 0
	case .Busy:
		fmt.eprintfln("gauge: another instance holds the state directory lock")
		host_notice("Gauge is already running", "Another Gauge is already open. Look for it in the menu bar.")
		return 3
	case .Reset:
		return 1
	case .Stale, .Invalid, .IO, .Allocation:
		text := setup_failure_text(r)
		fmt.eprintfln("gauge: %s", text)
		host_notice("Gauge could not start", text)
		return 1
	}
	return 1
}

setup_failure_text :: proc(r: ob.Result) -> string {
	#partial switch r.reason {
	case .Location: return "Gauge could not find its private folder in Application Support."
	case .Lock: return "Gauge could not lock its private folder. Check its permissions and open Gauge again."
	case .Unsafe_State: return "Gauge's saved setup is not safe to use and was left untouched. Fix or remove it, then open Gauge again."
	case .Unrecognized_State: return "Gauge's saved setup was written by something else and was left untouched. Correct it, then open Gauge again."
	case .Damaged_State: return "Gauge's saved setup is damaged. Open Gauge again and choose Start Fresh."
	case .Selection: return "A chosen file could not be used. Nothing was saved. Open Gauge again to choose files."
	case .Callback, .Callback_Limit: return "The file or choice dialog failed. Nothing was saved. Open Gauge again."
	case .Revision: return "The saved setup cannot be changed any further. Nothing was saved."
	case .Publish: return "Gauge could not save your choice. Nothing was changed. Open Gauge again."
	}
	#partial switch r.status {
	case .Stale: return "Gauge's saved setup changed while you were editing. Nothing was saved. Open Gauge again."
	case .Allocation: return "Gauge ran out of memory during setup. Nothing was saved."
	}
	return "Gauge could not complete setup. Nothing was saved. Open Gauge again."
}

// Restore committed records under the held lock, before the first Loading bank,
// deadline or worker request. Invalid records are reported and ignored;
// unreadable ones are never overwritten blindly. Then build the initial
// snapshot: revision 1 Loading in bank 0. Shared by production and the native
// fixtures so both start with the same banks and revision.
restore_and_seed :: proc(ctx: ^Ctx) -> bool {
	usage_st := read_usage(ctx.state_fd,&ctx.saved)
	if usage_st == .Invalid || usage_st == .Unreadable {
		fmt.eprintfln("gauge: menu-usage-v1 %v; using defaults",usage_st)
		ctx.usage_blocked = usage_st == .Unreadable
	} else if usage_st == .Missing && ctx.automatic {
		ctx.saved.menu_mask, ctx.saved.pie_mask, ctx.saved.ratio_mask =
			detected_default_masks(ctx.configured_mask, &ctx.cfg, ctx.allocator)
	}
	if st := read_prefs(ctx.state_fd,&ctx.saved); st == .Invalid || st == .Unreadable {
		fmt.eprintfln("gauge: settings-v1 %v; using defaults",st)
		ctx.prefs_blocked = st == .Unreadable
	}
	ctx.fetch_disabled_mask = read_fetch_mask(ctx.state_fd)
	ctx.custom_cycle_hours = read_custom_cycle_hours(ctx.state_fd)
	ctx.saved_ready = true
	ctx.state = gauge.init_state(gauge.live_from_saved(ctx.saved,ctx.configured_mask,ctx.overrides))
	sync_fetch_skip_mask(ctx)
	ctx.accepted_idx = 0
	if !build_snapshot(ctx, 0, 1) { return false }
	ctx.banks[0].snap.revision = 1
	return true
}

// Takes ownership of cfg and, for an automatic launch, of session (the single
// lease for the whole worker lifetime). Exit order is the reverse of the
// defers below: banks, config, then the lock or session last.
run_session :: proc(allocator: mem.Allocator, cfg_in: gauge.Config, session: ^ob.Session, accessory: bool) -> int {
	cfg := cfg_in
	defer ob.session_close(session) // registered first, so it runs after everything else
	// The worker and coordinator each retain a full projection. Keep the
	// context stable across callbacks without charging it to the main stack.
	ctx, alloc_err := new(Ctx, allocator)
	if alloc_err != nil || ctx == nil {
		gauge.destroy_config(&cfg)
		return 1
	}
	defer free(ctx, allocator)
	ctx.allocator = allocator
	ctx.offered_idx = -1
	ctx.cfg = cfg
	ctx.launch = gauge.Launch_Adapter{get = launch_get, set = launch_set}
	if session != nil {
		ctx.session = session
		ctx.automatic = true
	}
	// Registered first so LIFO exit releases the lock LAST, after
	// destroy_worker (joins the thread) and destroy_config (N3).
	// release_lock is a no-op until has_lock is set.
	defer release_lock(ctx)
	defer gauge.destroy_config(&ctx.cfg)
	// Banks via defer (N3): every early return after the first
	// build_snapshot frees them; bank_free is idempotent.
	defer free_banks(ctx)
	ctx.configured_mask = session_source_mask(&ctx.cfg, ctx.automatic)

	ctx.overrides = {
		has_refresh = cfg.has_refresh, refresh_secs = cfg.refresh_secs,
		has_budget = cfg.has_budget, budget_cents = cfg.budget_cents,
	}
	ctx.saved = gauge.default_settings(ctx.configured_mask)
	ctx.saved.login = login_observe_adapter(ctx.launch) // Read only. The OS owns this setting.
	ctx.state = gauge.init_state(gauge.live_from_saved(ctx.saved,ctx.configured_mask,ctx.overrides))
	ctx.panel = {}

	if ctx.automatic {
		// The session already holds the lease and a verified private
		// descriptor. Borrow the descriptor for settings; never lock again.
		ctx.state_fd = session.dir_fd
		ctx.has_lock = true
		ctx.owns_lock = false
		ctx.last_order = read_order(ctx.state_fd)
	} else {
		busy, locked := acquire_lock(cfg.state_dir, ctx)
		if busy {
			fmt.eprintfln("gauge: another instance holds the state directory lock")
			return 3
		}
		if !locked {
			fmt.eprintfln("gauge: cannot lock the state directory")
			return 1
		}
	}

	ctx.last_order = read_order(ctx.state_fd)
	ctx.last_filter = read_filter(ctx.state_fd)
	ctx.last_view = read_view(ctx.state_fd) // raw disk value, for change detection
	if cfg.state_dir != "" { _ = colors_refresh(cfg.state_dir, &ctx.colors_stamp, &ctx.colors, allocator) }
	defer colors_destroy(&ctx.colors, allocator)
	// Initialized after the lock so no early exit above can leak it.
	if !gauge.init_worker(&ctx.worker, &ctx.cfg, allocator) {
		fmt.eprintfln("gauge: worker init failed")
		return 1
	}
	ctx.worker.limits_host = zone_host(ctx.zone)
	if ctx.automatic {
		ctx.worker.recheck = worker_recheck
		ctx.worker.recheck_ctx = ctx
	}
	// The scanner is installed before the first snapshot, which already
	// depends on whether rolling cycles are available.
	when FIXTURE_DIR == "" {
		if ctx.automatic {
			if home, hok := user_home_dir(allocator); hok {
				dir_cache_init(&ctx.dir_cache, home, cfg.state_dir, allocator)
				remote_worker_init(&ctx.remote, home, cfg.state_dir, allocator)
				ctx.dir_cache.remote = &ctx.remote
				delete(home, allocator)
				ctx.worker.dir_scan = dir_cache_worker_scan
				ctx.worker.dir_scan_ctx = &ctx.dir_cache
			}
		}
	}
	// LIFO: the scan thread is joined first, then the remote worker it
	// borrows, then the cache that holds the pointer to it.
	defer dir_cache_destroy(&ctx.dir_cache)
	defer remote_worker_destroy(&ctx.remote)
	defer gauge.destroy_worker(&ctx.worker)
	if !restore_and_seed(ctx) { return 1 }

	if !gauge.start_worker(&ctx.worker) {
		fmt.eprintfln("gauge: worker start failed")
		return 1
	}
	if needs_limits_worker(ctx) {
		if !limits_worker_start(ctx) {
			fmt.eprintfln("gauge: limits reader start failed")
			return 1
		}
	}
	// Joined before the worker, banks, config, session and lock go away.
	defer limits_worker_stop(&ctx.limits_worker)

	ctx.system.mask = read_system_mask(ctx.state_fd) if ctx.has_lock else SYSTEM_DEFAULT_MASK
 ctx.system.sampler_ok = smd.sampler_init(&ctx.system.sampler) == .None
 rep := ra.run(ra.Config{
		defer_display = true,
		accessory_begun = accessory,
		instance = 1,
		initial_order = ctx.last_order,
		initial_filter = ctx.last_filter,
		initial_view = normalize_view(ctx.last_view, ctx.last_filter.grouping),
		initial = &ctx.banks[0].snap,
		next = app_next,
		action = app_action,
		observe = app_observe,
		user = ctx,
		allocator = allocator,
	})

 smd.sampler_destroy(&ctx.system.sampler)
	// Signal, join once outside run, drain; banks are released by
	// the free_banks defer and the lock last (N3).
	remote_worker_signal(&ctx.remote)
	gauge.signal_stop(&ctx.worker)
	gauge.stop_worker(&ctx.worker)
	limits_worker_stop(&ctx.limits_worker)
	// After the scan thread, which may still request a sync.
	remote_worker_destroy(&ctx.remote)
	_, _ = gauge.take_completion(&ctx.worker)

	if ctx.fatal != "" {
		fmt.eprintfln("gauge: fatal: %s", ctx.fatal)
		return 1
	}

	clean := rep.severity == .Clean || rep.severity == .Recovered
	if !clean {
		fmt.eprintfln("gauge: resident finished with severity %v (first error %v at %v)", rep.severity, rep.first_error.code, rep.first_error.stage)
		return 1
	}
	return 0
}
