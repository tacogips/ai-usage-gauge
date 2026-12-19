#+build darwin
package main

// Runnable menu-bar + dashboard app: parses explicit sources, holds the
// state-directory lock, drives resident_app with gauge_app's coordinator
// and one worker thread, and cleans up in order on every exit path.
//
//   gauge --state-dir D --claude F.jsonl [--codex F] [--agy CONV F]
//         [--budget 10] [--refresh 60]
//
// Exit codes: 0 clean quit, 1 terminal runtime/cleanup failure,
// 2 syntax/config, 3 duplicate launch (lock busy).

import "core:mem"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import gauge ".."
import ra "../../resident_app"
import tm "../../tray_model"
import storage "../../usage_storage"

Day_Slice :: ra.Day_Slice
Session_Slice :: ra.Session_Slice
Offset_Slice :: ra.Offset_Slice

Bank :: struct {
	snap:     ra.Snapshot,
	reason:   [gauge.MAX_REASON_BYTES]u8,
	agents:   [gauge.MAX_CELLS][24]u8,
	days:     Day_Slice,
	sessions: Session_Slice,
	offsets:  Offset_Slice,
}

bank_free :: proc(b: ^Bank, a: mem.Allocator) {
	if b.days != nil { delete(b.days, a); b.days = nil }
	if b.sessions != nil { delete(b.sessions, a); b.sessions = nil }
	if b.offsets != nil { delete(b.offsets, a); b.offsets = nil }
	b.snap = {}
}

Ctx :: struct {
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
	has_lock:        bool,
	allocator:       mem.Allocator,
	panel_attempt:   u64,
	feedback:        [gauge.MAX_REASON_BYTES]u8,
	feedback_len:    u8,
	launch:          gauge.Launch_Adapter, // injected; zero = Unavailable
	// Storage state (nil-store tests construct Ctx manually and skip
	// persistence; production startup populates all of these).
	store:           storage.Store,
	has_store:       bool,
	prefs:           storage.Preferences,
	prefs_rev:       storage.Revision,
	names:           []storage.Name_Pair,
	dir_filter:      []string,
}

stamps_still_match :: proc(stamps: [gauge.MAX_FILES]gauge.File_Stamp, n: int) -> bool {
	for i in 0 ..< n {
		st := stamps[i]
		info, err := os.lstat(st.path, context.temp_allocator)
		if err != nil { return false }
		if u64(info.device) != st.dev || u64(info.inode) != st.ino ||
			u64(info.size) != st.size ||
			time.time_to_unix_nano(info.modification_time) != st.mtime_nano {
			return false
		}
	}
	return true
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

launch_get :: proc(ctx: rawptr) -> gauge.Launch_Login {
	_ = ctx
	return .Unavailable // unbundled CLI: no login-item registration
}

launch_set :: proc(ctx: rawptr, on: bool) -> gauge.Launch_Login {
	_ = ctx
	_ = on
	return .Unavailable
}

binding_key_now :: proc(c: ^Ctx) -> u64 {
	return gauge.binding_key_for(&c.cfg, c.state.settings.enabled_mask)
}

execute_effects :: proc(c: ^Ctx, eff: gauge.Effects) {
	if eff.signal_stop {
		gauge.signal_stop(&c.worker)
	}
	if eff.dispatch {
		gauge.clear_stop(&c.worker)
		gauge.set_request_dirs(&c.worker, c.dir_filter)
		if !gauge.dispatch(&c.worker, eff.dispatch_job) {
			// Slot busy is a coordinator bug; fail closed via quit.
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

// try_persist_edit previews a durable edit through the production
// pure step and saves preferences BEFORE the edit is assigned,
// executed or acknowledged. Precommit failure keeps the previous
// committed record, live settings and panel draft untouched.
try_persist_edit :: proc(c: ^Ctx, ev: gauge.Event) -> bool {
	preview, _ := gauge.step(c.state, ev)
	if !gauge.settings_durable_differs(c.state.settings, preview.settings) {
		return true // display-only (e.g. login) or invalid/inert edit
	}
	cand, ok := gauge.build_preferences_owned(&c.cfg, preview.settings, c.names, c.dir_filter, c.allocator)
	if !ok {
		gauge.panel_set_feedback(&c.panel, "Settings could not be saved; your draft is kept")
		set_ctx_feedback(c, "Settings could not be saved; retry")
		c.publish_pending = true
		return false
	}
	rev, _, serr := storage.save_preferences(&c.store, c.prefs_rev, &cand)
	if serr != .None {
		storage.destroy_preferences(&cand, c.allocator)
		gauge.panel_set_feedback(&c.panel, "Settings could not be saved; your draft is kept")
		set_ctx_feedback(c, "Settings could not be saved; retry")
		c.publish_pending = true
		return false
	}
	storage.destroy_preferences(&c.prefs, c.allocator)
	c.prefs = cand
	c.prefs_rev = rev
	return true
}

do_step :: proc(c: ^Ctx, ev_in: gauge.Event) -> gauge.Effects {
	ev := ev_in
	ev.binding_key = binding_key_now(c)
	if c.has_store && (ev.kind == .Edit_Display || ev.kind == .Edit_Query) {
		if !try_persist_edit(c, ev) { return {} }
	}
	// Explicit user-driven lifecycle progress clears transient
	// launch feedback before the transition (B2).
	if ev.kind == .Refresh || ev.kind == .Edit_Query || ev.kind == .Cancel {
		clear_ctx_feedback(c)
	}
	st, eff := gauge.step(c.state, ev)
	c.state = st
	execute_effects(c, eff)
	// A completion that actually publishes (Ready/Error) is also
	// lifecycle progress: the transient warning must not wedge the
	// tray across later refreshes (B2).
	if ev.kind == .Complete && eff.publish != gauge.Publish_Kind.None {
		clear_ctx_feedback(c)
	}
	return eff
}

// build_snapshot fills bank `idx` (never the accepted or outstanding bank)
// from coordinator state at `revision`.
build_snapshot :: proc(c: ^Ctx, idx: int, revision: u64) -> bool {
	b := &c.banks[idx]
	bank_free(b, c.allocator)
	s := &c.state
	b.snap.revision = revision
	// Tray fields are filled through inferred resident/tray types so this
	// entry never names usage_windows (its snapshot twin shares the
	// package name); gauge values convert field by field below.
	tray := &b.snap.tray
	tray.cycle.kind = .Daily if s.settings.cycle == .Daily else .Weekly
	tray.pie_mask = s.settings.pie_mask
	tray.ratio_mask = s.settings.ratio_mask
	tray.menu_mask = tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT
	tray.show_cost = s.settings.show_cost
	tray.cost_only = s.settings.cost_only
	tray.default_refresh = s.settings.refresh_secs
	tray.login_enabled = s.settings.login == .On
	tray.approval_required = s.settings.login == .Requires_Approval
	if s.settings.has_budget {
		tray.budget.present = true
		bd := gauge.budget_decimal(s.settings.budget_cents)
		set_decimal(&tray.budget.value, bd.mag, bd.scale, bd.neg)
	}

	switch s.status {
	case .Loading:
		b.snap.content = .Loading
		// Surface stored feedback (e.g. launch-at-login unavailable)
		// via tray.error even while Loading (B2); sample stays absent.
		reason_l := "Loading usage"
		if c.feedback_len > 0 { reason_l = ctx_feedback(c) }
		b.snap.reason = set_bank_reason(b, reason_l)
		if c.feedback_len > 0 {
			tray.error.present = true
			tray.error.value = b.snap.reason
		}
		tray.now.secs = 0
	case .Canceled:
		// Absent tray sample on error/canceled: never leak stale spend
		// from a prior success into tray.sample (B5). Real canceled
		// text outranks transient launch feedback (B2).
		b.snap.content = .Error
		b.snap.reason = set_bank_reason(b, "Refresh canceled; choose Refresh to retry")
		tray.error.present = true
		tray.error.value = b.snap.reason
	case .Error:
		b.snap.content = .Error
		// Real diagnostics (missing/malformed/unpriced/clock) outrank
		// transient launch feedback; feedback is only the fallback
		// when no real error is stored (B2).
		reason := "Usage unavailable; retry shortly"
		if s.has_error {
			reason = gauge.reason_string(&s.last_error)
		} else if c.feedback_len > 0 {
			reason = ctx_feedback(c)
		}
		b.snap.reason = set_bank_reason(b, reason)
		tray.error.present = true
		tray.error.value = b.snap.reason
	case .Ready:
		if !s.has_projection {
			b.snap.content = .Loading
			b.snap.reason = set_bank_reason(b, "Loading usage")
			break
		}
		b.snap.content = .Ready
		// Keep Ready spend (fill_ready below) AND surface stored
		// feedback via tray.error (B2): never wipe feedback_len here,
		// or an unavailable launch would vanish silently in Ready.
		// Feedback clears only on a confirmed launch change.
		b.snap.reason = set_bank_reason(b, ctx_feedback(c) if c.feedback_len > 0 else "")
		if c.feedback_len > 0 {
			tray.error.present = true
			tray.error.value = b.snap.reason
		}
		if !fill_ready(c, b, &s.last_projection) { return false }
	}
	return true
}

// set_decimal copies mag/scale/neg field by field into either nominal
// Decimal type without naming usage_windows in this entry.
set_decimal :: proc(dst: ^$T, mag: u128, scale: u8, neg: bool) {
	dst.mag = mag
	dst.scale = scale
	dst.neg = neg
}

fill_ready :: proc(c: ^Ctx, b: ^Bank, proj: ^gauge.Projection) -> bool {
	tray := &b.snap.tray
	tray.now.secs = proj.now_secs
	tray.now.nanos = proj.now_nanos
	tray.now_offset = 0
	if proj.has_spend {
		tray.sample.present = true
		set_decimal(&tray.sample.spend, proj.spend.mag, proj.spend.scale, proj.spend.neg)
	}
	// 30-day UTC table [sel_start, sel_end).
	days, derr := make(Day_Slice, 30, c.allocator)
	if derr != nil || days == nil { return false }
	offs, oerr := make(Offset_Slice, 1, c.allocator)
	if oerr != nil || offs == nil { delete(days, c.allocator); return false }
	first_ord := gauge.floor_div(proj.sel_start.secs, 86400)
	for i in 0 ..< 30 {
		ord := first_ord + i64(i)
		y, mo, d := gauge.ordinal_date(ord)
		day := &days[i]
		day.date.year = y
		day.date.month = mo
		day.date.day = d
		day.start.secs = ord * 86400
		day.start.nanos = 0
		day.end.secs = (ord + 1) * 86400
		day.end.nanos = 0
	}
	offs[0].start.secs = proj.sel_start.secs
	offs[0].end.secs = proj.sel_end.secs
	offs[0].offset_seconds = 0
	b.days = days
	b.offsets = offs
	b.snap.source.table.days = days
	b.snap.source.offsets = offs
	b.snap.source.end.secs = proj.sel_end.secs
	b.snap.source.end.nanos = proj.sel_end.nanos
	// Folded cells -> session records (day-start timestamps, model All).
	sessions, serr := make(Session_Slice, proj.cell_count, c.allocator)
	if serr != nil || (proj.cell_count > 0 && sessions == nil) {
		delete(days, c.allocator)
		delete(offs, c.allocator)
		b.days, b.offsets = nil, nil
		b.snap.source.table.days = nil
		b.snap.source.offsets = nil
		return false
	}
	for ci in 0 ..< proj.cell_count {
		cell := proj.cells[ci]
		copy(b.agents[ci][:], cell.agent[:cell.agent_len])
		r := &sessions[ci]
		r.timestamp.secs = cell.date_ordinal * 86400
		r.timestamp.nanos = 0
		r.agent = string(b.agents[ci][:cell.agent_len])
		r.model = "All"
		set_decimal(&r.cost, cell.cost.mag, cell.cost.scale, cell.cost.neg)
		r.input_tokens = cell.input
		r.output_tokens = cell.output
		r.cache_creation_tokens = cell.creation
		r.cache_read_tokens = cell.read
		r.total_tokens = cell.total_tokens
		r.quality = .SessionEstimated if cell.estimated else .Timestamped
		r.machine = "local"
	}
	b.sessions = sessions
	b.snap.source.sessions = sessions
	return true
}

panel_to_resident :: proc(p: ^gauge.Panel_State, in_flight: bool, configured_mask: u32) -> ra.Settings_Panel {
	out: ra.Settings_Panel
	out.active = p.active
	out.focus = .Budget
	switch p.focus {
	case .Budget: out.focus = .Budget
	case .Interval: out.focus = .Interval
	case .Cycle: out.focus = .Cycle
	case .Sources: out.focus = .Sources
	case .Apply: out.focus = .Apply
	case .Cancel_Edit: out.focus = .Cancel_Edit
	case .Cancel_Refresh: out.focus = .Cancel_Refresh
	case .Back: out.focus = .Back
	}
	copy(out.budget_text[:], p.budget_text[:p.budget_len])
	out.budget_len = p.budget_len
	out.budget_blank = p.budget_blank
	copy(out.interval_text[:], p.interval_text[:p.interval_len])
	out.interval_len = p.interval_len
	out.cycle_weekly = p.cycle_weekly
	out.enabled_mask = p.enabled_mask
	out.configured_mask = configured_mask
	out.in_flight = in_flight
	copy(out.error[:], p.error[:p.error_len])
	out.error_len = p.error_len
	copy(out.feedback[:], p.feedback[:p.feedback_len])
	out.feedback_len = p.feedback_len
	return out
}

apply_intent :: proc(c: ^Ctx, intent: tm.Intent) {
	s := &c.state
	switch intent.kind {
	case .Refresh:
		_ = do_step(c, gauge.Event{kind = .Refresh})
	case .ClearRefreshOverride:
		gauge.rearm_deadline(s, now_mono_secs())
		_ = do_step(c, gauge.Event{kind = .Refresh})
	case .OpenSettings:
		gauge.panel_open(&c.panel, s.settings)
		if c.feedback_len > 0 { gauge.panel_set_feedback(&c.panel, ctx_feedback(c)) }
		// Selected-directory summary fills feedback only when no real
		// transient feedback is present (N7, UTF-8-boundary clipped).
		if c.panel.feedback_len == 0 && len(c.dir_filter) > 0 {
			summary := gauge.selected_directory_summary(c.names, c.dir_filter, c.allocator)
			if summary != "" {
				gauge.panel_set_feedback(&c.panel, summary)
				delete(summary, c.allocator)
			}
		}
		c.open_requested = true
	case .SetLaunchAtLogin:
		// Injected adapter (B2): production injects launch_get/set in
		// run_app; tests inject a reversible fake. A zero adapter is
		// honestly Unavailable, never a hardcoded dead path.
		adapter := c.launch
		got := gauge.Launch_Login.Unavailable
		if adapter.set != nil { got = adapter.set(adapter.ctx, intent.flag) }
		if got == .Unavailable {
			gauge.panel_set_feedback(&c.panel, "Launch at login unavailable in this build; setting unchanged")
			// Visible even while the dashboard/panel is closed: the
			// next snapshot carries it as tray error + reason in
			// Loading, Ready, Error and Canceled alike (B2/B5).
			// Prior checkbox kept: settings.login untouched.
			set_ctx_feedback(c, "Launch at login unavailable in this build; setting unchanged")
			c.publish_pending = true
		} else if adapter.get != nil && adapter.get(adapter.ctx) == got {
			// Read back before showing success; confirmed change
			// clears any earlier feedback.
			patch := gauge.Patch{login_set = true, login = got}
			_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = patch, configured = c.configured_mask})
			c.feedback_len = 0
			gauge.panel_set_feedback(&c.panel, "")
			c.publish_pending = true
		} else {
			gauge.panel_set_feedback(&c.panel, "Launch at login could not be confirmed")
			set_ctx_feedback(c, "Launch at login could not be confirmed")
			c.publish_pending = true
		}
	case .SetShowCost:
		_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{show_cost_set = true, show_cost = intent.flag}, configured = c.configured_mask})
	case .SetPieMask:
		_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{pie_set = true, pie_mask = intent.mask}, configured = c.configured_mask})
	case .SetRatioMask:
		_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{ratio_set = true, ratio_mask = intent.mask}, configured = c.configured_mask})
	case .SetBudgetDisplay:
		_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = gauge.Patch{ratio_set = true, ratio_mask = intent.mask, cost_only_set = true, cost_only = intent.flag}, configured = c.configured_mask})
	case .None, .OpenDashboard, .CloseDashboard, .Quit:
		// Internal to resident_app; nothing to forward.
	}
}

apply_panel_key :: proc(c: ^Ctx, key: ra.Panel_Key) {
	gp: gauge.Panel_Key
	gp.digit = key.digit
	gp.shift = key.shift
	switch key.kind {
	case .None: gp.kind = .None
	case .Tab: gp.kind = .Tab
	case .Back_Tab: gp.kind = .Back_Tab
	case .Digit: gp.kind = .Digit
	case .Dot: gp.kind = .Dot
	case .Backspace: gp.kind = .Backspace
	case .Space: gp.kind = .Space
	case .Return: gp.kind = .Return
	case .Escape: gp.kind = .Escape
	}
	patch, eff := gauge.panel_key(&c.panel, gp, c.configured_mask)
	switch eff {
	case .Apply:
		if gauge.patch_changes_query(c.state.settings, patch) {
			_ = do_step(c, gauge.Event{kind = .Edit_Query, patch = patch, configured = c.configured_mask})
		} else {
			_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = patch, configured = c.configured_mask})
		}
		// Apply patches all fields including refresh interval; interval-only
		// changes are display-level above but must still rearm the deadline.
		if patch.refresh_set {
			gauge.rearm_deadline(&c.state, now_mono_secs())
		}
	case .Cancel_Refresh:
		_ = do_step(c, gauge.Event{kind = .Cancel})
	case .Close:
		clear_ctx_feedback(c) // panel close ends transient feedback (B2)
	case .None:
	}
}

app_next :: proc(v: ra.View, user: rawptr) -> ra.Input {
	c := (^Ctx)(user)
	out: ra.Input

	if v.quitting && !c.quit_sent {
		c.quit_sent = true
		_ = do_step(c, gauge.Event{kind = .Quit})
	}

	// Resolve the prior offer first, on this ordinary View.
	if c.offered_rev != 0 {
		if v.accepted_revision == c.offered_rev {
			c.accepted_idx = c.offered_idx
			rev := c.offered_rev
			c.offered_rev = 0
			c.offered_idx = -1
			_ = do_step(c, gauge.Event{kind = .Ack, revision = rev})
		} else if v.accepted_revision == c.state.accepted_revision {
			// Unchanged after a synchronous offer means rejected.
			rev := c.offered_rev
			c.offered_rev = 0
			c.offered_idx = -1
			_ = do_step(c, gauge.Event{kind = .Reject, revision = rev})
		} else {
			// Any other accepted revision is a protocol fault (B6).
			_ = do_step(c, gauge.Event{kind = .Quit})
		}
	}

	// Close discards the draft: once a live window that owned the panel
	// leaves .Live (Closing/Draining/Idle) or the attempt advances, the
	// draft is dropped so reopening shows the dashboard, not stale
	// settings (B3). A fresh OpenSettings in this same turn (open_requested
	// after intents below reopens) is preserved by re-recording attempt.
	if c.panel.active && c.panel_attempt != 0 {
		if v.phase != .Live || (v.attempt != 0 && v.attempt != c.panel_attempt) {
			c.panel = {}
			c.panel_attempt = 0
			c.feedback_len = 0 // window close is lifecycle progress (B2)
		}
	}

	// Pending tray intents (recorded by action on this same thread).
	for i in 0 ..< c.pending_n {
		apply_intent(c, c.pending[i])
	}
	c.pending_n = 0

	// Settings keys drained from the resident mailbox.
	if c.panel.active {
		for i in 0 ..< int(v.panel_key_count) {
			apply_panel_key(c, v.panel_keys[i])
			if !c.panel.active { break }
		}
		if v.panel_overflow {
			gauge.panel_set_feedback(&c.panel, "Keyboard input too fast; some keys dropped")
		}
	}

	// Worker completion: poll only, never wait. The paired stage is
	// fenced against PRE-completion state (job, epoch, cancel,
	// stopping, base) and source stamps are revalidated before any
	// install; a changed source delivers a recoverable Changed
	// failure for the matching job plus a coalesced refresh.
	if gauge.completion_ready(&c.worker) {
		res, stage, has_stage, stamps, stamp_n, got := gauge.take_completion_stage(&c.worker)
		if got {
			changed := false
			if has_stage {
				installable := c.has_store &&
					res.id != 0 && res.id == stage.binding.ticket &&
					res.epoch == stage.binding.epoch &&
					(res.outcome == .Ok || (res.outcome == .Err && res.diagnostic.stage == gauge.Stage.Quality))
				if installable && !stamps_still_match(stamps, stamp_n) {
					changed = true
					storage.discard(&stage)
					cres := res
					cres.outcome = .Err
					cres.projection = {}
					cres.uncached = true
					d: gauge.Diagnostic
					d.stage = .Scan
					d.code = 77
					gauge.set_reason(&d, "Sources changed during refresh; retrying with fresh data")
					cres.diagnostic = d
					_ = do_step(c, gauge.Event{kind = .Complete, result = cres, now_mono = now_mono_secs()})
					_ = do_step(c, gauge.Event{kind = .Refresh})
				} else if installable {
					_, ierr := storage.install(&c.store, &stage, c.state.issued_job, c.state.settings_epoch, c.state.canceled, c.state.stopping)
					if ierr != .None {
						set_ctx_feedback(c, "Derived cache update failed; showing live result")
						c.publish_pending = true
					}
				} else {
					storage.discard(&stage)
				}
			}
			if !changed {
				_ = do_step(c, gauge.Event{kind = .Complete, result = res, now_mono = now_mono_secs()})
			}
		}
	}

	if !c.start_sent && !v.quitting {
		c.start_sent = true
		_ = do_step(c, gauge.Event{kind = .Start, now_mono = now_mono_secs()})
	} else if gauge.due_now(c.state, now_mono_secs()) && !v.quitting {
		_ = do_step(c, gauge.Event{kind = .Due, now_mono = now_mono_secs()})
	}

	if c.want_quit && !v.quitting {
		out.command = .Quit
		c.want_quit = false
	} else if c.open_requested {
		c.open_requested = false
		out.command = .Open
		out.attempt = v.attempt
	}

	// Publish at most one offer per turn, strictly increasing revision.
	// Build into the free bank BEFORE stepping Offer with the peeked
	// next revision: if allocation fails no offer is outstanding.
	if c.publish_pending && c.state.outstanding_offer == 0 && !v.quitting {
		c.publish_pending = false
		if c.state.issued_revision == max(u64) {
			// Exhaustion stop (N5): still step Offer so the
			// coordinator's checked_succ failure latches stopping
			// (eff.stop -> want_quit) instead of silently skipping.
			_ = do_step(c, gauge.Event{kind = .Offer})
		} else {
			peek_rev := c.state.issued_revision + 1
			idx := 1 - c.accepted_idx
			if build_snapshot(c, idx, peek_rev) {
				eff := do_step(c, gauge.Event{kind = .Offer})
				if eff.offer_rev == peek_rev {
					c.offered_idx = idx
					c.offered_rev = eff.offer_rev
					out.replacement = &c.banks[idx].snap
				} else {
					bank_free(&c.banks[idx], c.allocator)
					c.want_quit = true
				}
			} else {
				bank_free(&c.banks[idx], c.allocator)
				c.want_quit = true
			}
		}
	}

	// Publication above may have latched want_quit (revision
	// exhaustion / bank OOM / failed Offer); emit Quit this turn,
	// not one turn late (N1).
	if c.want_quit && !v.quitting {
		out.command = .Quit
		c.want_quit = false
	}

	if c.panel.active && v.phase == .Live && v.attempt != 0 {
		c.panel_attempt = v.attempt
	}
	c.panel.in_flight = c.state.busy
	out.panel_present = true
	out.panel = panel_to_resident(&c.panel, c.state.busy, c.configured_mask)
	return out
}

app_action :: proc(intent: tm.Intent, user: rawptr) {
	c := (^Ctx)(user)
	if c.pending_n >= len(c.pending) {
		gauge.panel_set_feedback(&c.panel, "Another request is still being applied")
		// Also surface via tray feedback so overflow is not silent
		// while the settings panel is closed (N2).
		set_ctx_feedback(c, "Another request is still being applied")
		c.publish_pending = true
		return
	}
	c.pending[c.pending_n] = intent
	c.pending_n += 1
}

app_observe :: proc(ev: ra.Event, user: rawptr) {
	_ = ev
	_ = user
}

// ---- state-directory lock ---------------------------------------------------

acquire_lock :: proc(state_dir: string, c: ^Ctx) -> (busy: bool, ok: bool) {
	_, pre_err := os.lstat(state_dir, context.temp_allocator)
	existed := pre_err == nil
	if err := os.make_directory_all(state_dir); err != nil && err != .Exist { return false, false }
	dir_c := strings.clone_to_cstring(state_dir, context.temp_allocator)
	dir_fd := posix.open(dir_c, {.DIRECTORY, .NOFOLLOW})
	if dir_fd < 0 { return false, false }
	defer _ = posix.close(dir_fd)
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
		if !existed {
			if posix.fchmod(dir_fd, posix.mode_t{.IRUSR, .IWUSR, .IXUSR}) != .OK { return false, false }
		} else {
			if st.st_mode & group_other != {} { return false, false }
			if .IWUSR not_in st.st_mode { return false, false }
		}
	}
	name_c := strings.clone_to_cstring("gauge.lock", context.temp_allocator)
	fd := posix.openat(dir_fd, name_c, {.RDWR, .CREAT, .NOFOLLOW}, posix.mode_t{.IRUSR, .IWUSR})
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
	c.has_lock = true
	return false, true
}

free_banks :: proc(c: ^Ctx) {
	for i in 0 ..< 2 { bank_free(&c.banks[i], c.allocator) }
}

release_lock :: proc(c: ^Ctx) {
	if c.has_lock {
		_ = posix.close(c.lock_fd)
		c.has_lock = false
	}
}

// ---- entry ------------------------------------------------------------------

main :: proc() {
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

// shutdown_ctx stops and joins the worker, drains/discards any
// paired stage, frees banks/config/prefs, and releases the storage
// lock LAST. Safe on partially-built contexts.
shutdown_ctx :: proc(c: ^Ctx) {
	if c == nil { return }
	gauge.signal_stop(&c.worker)
	gauge.stop_worker(&c.worker)
	_, stage, has_stage, _, _, _ := gauge.take_completion_stage(&c.worker)
	if has_stage { storage.discard(&stage) }
	gauge.destroy_worker(&c.worker)
	free_banks(c)
	gauge.destroy_config(&c.cfg)
	storage.destroy_preferences(&c.prefs, c.allocator)
	gauge.free_names_dirs(c.names, c.dir_filter, c.allocator)
	c.names = nil
	c.dir_filter = nil
	if c.has_store {
		storage.close(&c.store)
		c.has_store = false
	}
	release_lock(c)
}

// startup is the shared production entry for both executable builds
// and the integration harness: parse presence-aware options, lock
// the exclusive state directory, load+merge preferences, prepare
// the Loading bank, persist merged changes BEFORE starting work,
// then start the worker. Exit codes: 2 usage, 3 lock busy, 1 state/
// IO failure. On success the caller owns the Ctx (shutdown_ctx).
startup :: proc(args: []string, allocator: mem.Allocator, launch: gauge.Launch_Adapter) -> (^Ctx, int) {
	opts, oe := gauge.parse_options(args, allocator)
	if oe != .None {
		fmt.eprintfln("gauge: invalid arguments (%v)", oe)
		return nil, 2
	}
	if opts.clear_cache {
		standalone := opts.has_files || opts.has_budget || opts.has_refresh || opts.has_cycle || opts.has_names || opts.has_directories || opts.all_directories
		if standalone {
			fmt.eprintfln("gauge: --clear-cache takes only --state-dir")
			gauge.destroy_options(&opts)
			return nil, 2
		}
		store, se := storage.open_locked(opts.state_dir, allocator)
		if se == .Busy {
			fmt.eprintfln("gauge: another instance holds the state directory lock")
			gauge.destroy_options(&opts)
			return nil, 3
		}
		if se != .None {
			fmt.eprintfln("gauge: cannot lock the state directory (%v)", se)
			gauge.destroy_options(&opts)
			return nil, 1
		}
		_, ce := storage.clear_index(&store)
		storage.close(&store)
		gauge.destroy_options(&opts)
		if ce != .None {
			fmt.eprintfln("gauge: cache clear failed (%v)", ce)
			return nil, 1
		}
		return nil, 0
	}
	ctx := new(Ctx, allocator)
	if ctx == nil {
		gauge.destroy_options(&opts)
		return nil, 1
	}
	ctx.allocator = allocator
	ctx.offered_idx = -1
	ctx.launch = launch
	fail :: proc(ctx: ^Ctx, opts: ^gauge.Options, loaded: ^storage.Preferences, has_loaded: bool, code: int) -> (^Ctx, int) {
		if has_loaded && loaded != nil { storage.destroy_preferences(loaded, ctx.allocator) }
		// shutdown_ctx is safe on partially-built contexts; avoid it
		// pre-worker-init double paths by only calling when cfg set is
		// indistinguishable: destroy_config/destroy_worker tolerate
		// zero values, so always safe here.
		shutdown_ctx(ctx)
		free(ctx, ctx.allocator)
		gauge.destroy_options(opts)
		return nil, code
	}
	store, se := storage.open_locked(opts.state_dir, allocator)
	if se == .Busy {
		fmt.eprintfln("gauge: another instance holds the state directory lock")
		gauge.destroy_options(&opts)
		free(ctx, allocator)
		return nil, 3
	}
	if se != .None {
		fmt.eprintfln("gauge: cannot lock the state directory (%v)", se)
		gauge.destroy_options(&opts)
		free(ctx, allocator)
		return nil, 1
	}
	ctx.store = store
	ctx.has_store = true
	loaded, lrev, le := storage.load_preferences(&ctx.store, allocator)
	has_loaded := le == .None
	loaded_ptr: ^storage.Preferences
	if has_loaded { loaded_ptr = &loaded }
	if le != .None && le != .Missing {
		// Protected preferences: bytes/state untouched, even with
		// explicit CLI flags. Distinct actionable diagnostic, exit 1.
		fmt.eprintfln("gauge: preferences unreadable and preserved (%v); fix or remove preferences.bin and retry", le)
		return fail(ctx, &opts, &loaded, false, 1)
	}
	if le == .Missing && !opts.has_files {
		fmt.eprintfln("gauge: first launch needs explicit source files (e.g. --claude PATH) with --state-dir")
		return fail(ctx, &opts, &loaded, false, 2)
	}
	cfg, settings, names, dirs, changed, me := gauge.merge_startup(&opts, loaded_ptr, allocator)
	if me != .None {
		fmt.eprintfln("gauge: merged configuration invalid (%v)", me)
		return fail(ctx, &opts, &loaded, has_loaded, 1)
	}
	ctx.cfg = cfg
	ctx.names = names
	ctx.dir_filter = dirs
	ctx.configured_mask = gauge.configured_mask(&ctx.cfg)
	ctx.state = gauge.init_state(settings)
	ctx.panel = {}
	if has_loaded {
		ctx.prefs = loaded
		loaded = {}
	} else {
		ctx.prefs = {}
	}
	ctx.prefs_rev = lrev
	if !gauge.init_worker(&ctx.worker, &ctx.cfg, allocator) {
		fmt.eprintfln("gauge: worker init failed")
		return fail(ctx, &opts, &loaded, false, 1)
	}
	gauge.set_worker_store(&ctx.worker, &ctx.store)
	ctx.accepted_idx = 0
	if !build_snapshot(ctx, 0, 1) {
		fmt.eprintfln("gauge: initial snapshot failed")
		return fail(ctx, &opts, &loaded, false, 1)
	}
	ctx.banks[0].snap.revision = 1
	if changed {
		cand, ok := gauge.build_preferences_owned(&ctx.cfg, ctx.state.settings, ctx.names, ctx.dir_filter, allocator)
		if !ok {
			fmt.eprintfln("gauge: cannot prepare preferences")
			return fail(ctx, &opts, &loaded, false, 1)
		}
		rev, commit, serr := storage.save_preferences(&ctx.store, ctx.prefs_rev, &cand)
		if serr != .None {
			storage.destroy_preferences(&cand, allocator)
			fmt.eprintfln("gauge: cannot save preferences (%v)", serr)
			return fail(ctx, &opts, &loaded, false, 1)
		}
		storage.destroy_preferences(&ctx.prefs, allocator)
		ctx.prefs = cand
		ctx.prefs_rev = rev
		if commit == .Replaced_Unsynced {
			fmt.eprintfln("gauge: warning: preferences saved but durability is uncertain; restart to resume writes")
		}
	}
	gauge.destroy_options(&opts)
	if !gauge.start_worker(&ctx.worker) {
		fmt.eprintfln("gauge: worker start failed")
		// opts already destroyed: shutdown without it.
		shutdown_ctx(ctx)
		free(ctx, allocator)
		return nil, 1
	}
	return ctx, 0
}

run_app :: proc(allocator: mem.Allocator) -> int {
	ctx, code := startup(os.args[1:], allocator, gauge.Launch_Adapter{get = launch_get, set = launch_set})
	if ctx == nil { return code }
	rep := ra.run(ra.Config{
		instance = 1,
		initial = &ctx.banks[0].snap,
		next = app_next,
		action = app_action,
		observe = app_observe,
		user = ctx,
		allocator = allocator,
	})
	shutdown_ctx(ctx)
	free(ctx, allocator)
	clean := rep.severity == .Clean || rep.severity == .Recovered
	if !clean {
		fmt.eprintfln("gauge: resident finished with severity %v (first error %v at %v)", rep.severity, rep.first_error.code, rep.first_error.stage)
		return 1
	}
	return 0
}
