#+build darwin
package main

// Main resident turn loop (`app_next`), settings panel key routing, and Codex quota adoption.

import "core:fmt"
import "core:mem"
import "core:sync"
import gauge ".."
import ob "../onboarding"
import smd "../../sys_metrics/darwin"
import ra "../../resident_app"
import tm "../../tray_model"

apply_panel_key :: proc(c: ^Ctx, key: ra.Panel_Key) {
 defer if !c.panel.active { c.usage_open = false; c.usage_focus = 0; c.panel_attempt = 0 }
 if !c.usage_open {
  if key.kind == .Pointer { c.usage_focus = 0 }
  if key.kind == .Tab && c.panel.focus == .Back && c.usage_focus == 0 { c.usage_focus = ra.USAGE_TAB; return }
  if key.kind == .Back_Tab && c.panel.focus == .Budget && c.usage_focus == 0 { c.usage_focus = ra.USAGE_TAB; return }
  // General buttons sit between the source toggles and Apply in tab order.
  if key.kind == .Tab && c.panel.focus == .Sources && c.usage_focus == 0 { c.usage_focus = ra.GENERAL_COST; return }
  // An automatic session adds Change Sources after the General row.
  last_general := u8(ra.SOURCES_CHANGE) if c.automatic else u8(ra.GENERAL_LOGIN)
  if key.kind == .Back_Tab && c.panel.focus == .Apply && c.usage_focus == 0 { c.usage_focus = last_general; return }
  if (ra.is_general(c.usage_focus) || c.automatic && c.usage_focus == ra.SOURCES_CHANGE) && key.kind != .Escape {
   #partial switch key.kind {
   case .Space, .Return:
    if key.submitted_focus == c.usage_focus { toggle_usage(c, c.usage_focus) }
   case .Tab:
    if c.usage_focus == last_general { c.usage_focus = 0; c.panel.focus = .Apply } else { c.usage_focus += 1 }
   case .Back_Tab:
    if c.usage_focus == ra.GENERAL_COST { c.usage_focus = 0; c.panel.focus = .Sources } else { c.usage_focus -= 1 }
   }
   return
  }
  if c.usage_focus == ra.USAGE_TAB && key.kind != .Escape {
   if (key.kind == .Space || key.kind == .Return) && key.submitted_focus == ra.USAGE_TAB { toggle_usage(c, ra.USAGE_TAB); return }
   if key.kind == .Tab { c.usage_focus = 0; c.panel.focus = .Budget; return }
   if key.kind == .Back_Tab { c.usage_focus = 0; c.panel.focus = .Back; return }
   return
  }
 }
	if key.kind == .Pointer && key.usage_id != 0 {
		if c.panel.active {toggle_usage(c,key.usage_id)}
		return
	}
	if c.usage_open {
		if key.kind == .Tab || key.kind == .Back_Tab {c.usage_focus = key.usage_id; return}
		if (key.kind == .Space || key.kind == .Return) && key.usage_id != 0 && key.usage_id == c.usage_focus && key.submitted_focus == c.usage_focus {
			if key.usage_id == ra.USAGE_BACK {c.panel.active = false; c.usage_open = false; clear_ctx_feedback(c)} else {toggle_usage(c,key.usage_id)}
			return
		}
		if key.kind == .Escape {c.usage_open = false}
		if key.kind == .Pointer && key.target == .Back {c.panel.active = false; c.usage_open = false; clear_ctx_feedback(c)}
		return
	}
	if (key.kind == .Space || key.kind == .Return) && (key.submitted_focus != 0 || u8(key.submitted_draft_focus) != u8(c.panel.focus)) { return }
	gp: gauge.Panel_Key
	gp.digit = key.digit
	gp.shift = key.shift
	switch key.kind {
	case .Pointer:
		if !c.panel.active || key.target == .None { return }
		switch key.target {
		case .None: return
		case .Budget: c.panel.focus = .Budget; return
		case .Interval: c.panel.focus = .Interval; return
		case .Cycle: c.panel.focus = .Cycle
		case .Claude, .Codex, .Agy:
			index := int(key.target)-int(ra.Panel_Target.Claude)
			if c.configured_mask & (u32(1) << uint(index)) == 0 { return }
			c.panel.focus = .Sources
			gp.kind = .Digit
			gp.digit = '1' + u8(index)
		case .Apply: c.panel.focus = .Apply
		case .Cancel_Edit: c.panel.focus = .Cancel_Edit
		case .Cancel_Refresh: c.panel.focus = .Cancel_Refresh
		case .Back: c.panel.focus = .Back
		}
		if gp.kind != .Digit { gp.kind = .Space }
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
		if !c.edit_ok {
			// Prior disk, controls and worker stay; the draft is retryable.
			gauge.panel_set_feedback(&c.panel,"Save failed; draft kept")
		} else {
			// Committed fields cannot replay on a later Apply.
			c.panel.budget_edited,c.panel.interval_edited = false,false
			c.panel.cycle_edited,c.panel.sources_edited = false,false
			gauge.panel_set_feedback(&c.panel,"Saved")
			// Interval-only changes are display-level but rearm the deadline.
			if patch.refresh_set {
				gauge.rearm_deadline(&c.state, now_mono_secs())
			}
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
	sync_order(c,v.panel_order)
	sync_filter(c,v.filter_state)
	sync_view(c,v.view_state)

	if v.quitting && !c.quit_sent {
		c.quit_sent = true
		remote_worker_signal(&c.remote)
		gauge.signal_stop(&c.worker)
		_ = do_step(c, gauge.Event{kind = .Quit})
	}

	// Sources were replaced: the old configuration must not tick, scan,
	// accept input or publish again before shutdown.
	if c.stopping { return stopping_turn(c, v) }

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
			c.fatal = "window revision protocol fault"
			_ = do_step(c, gauge.Event{kind = .Quit})
		}
	}

	// Close discards the draft: once a live window that owned the panel
	// leaves .Live (Closing/Draining/Idle) or the attempt advances, the
	// draft is dropped so reopening shows the dashboard, not stale
	// settings (B3). A fresh OpenSettings in this same turn (open_requested
	// after intents below reopens) is preserved by re-recording attempt.
	if c.panel.active && c.panel_attempt != 0 {
		owner_closed := v.closed_attempt != 0 && v.closed_attempt == c.panel_attempt
		if owner_closed || v.phase == .Idle || (v.phase == .Live && v.attempt != 0 && v.attempt != c.panel_attempt) {
			c.panel = {}
			c.usage_open = false
			c.usage_focus = 0
			c.panel_attempt = 0
			c.open_requested = false
			c.interaction_epoch += 1
			c.feedback_len = 0 // window close is lifecycle progress (B2)
		}
	}

	// Pending tray intents (recorded by action on this same thread).
	panel_page_before_intents := c.usage_open
	panel_active_before_intents := c.panel.active
	masks_before_intents := usage_masks(c.state.settings)
	cost_only_before_intents := c.state.settings.cost_only
	general_before_intents := general_sig(c.state.settings)
	for i in 0 ..< c.pending_n {
        if c.pending[i].kind == .SetPieMask || c.pending[i].kind == .SetRatioMask || c.pending[i].kind == .SetBudgetDisplay { c.interaction_epoch += 1 }
		apply_intent(c, c.pending[i], v)
	}
	c.pending_n = 0
	fixture_step(c)

	// A fresh window starts at the latest day.
	if v.phase == .Live && v.attempt != 0 && v.attempt != c.seen_attempt {
		c.seen_attempt = v.attempt
		if c.history_days != 0 && !c.want_quit && !v.quitting {
			c.history_days = 0
			if c.state.busy { gauge.signal_stop(&c.worker) }
			_ = do_step(c,gauge.Event{kind=.Refresh})
		}
	}

	if !c.panel.active && !c.want_quit && !v.quitting {
		lag := c.history_days
		if v.toolbar == .Latest { lag = 0 }
		if v.toolbar == .Yesterday { lag = 1 }
		if v.period_days >= -30 && v.period_days <= 30 {
			lag = max(0,lag-v.period_days)
		}
		if lag != c.history_days && lag <= gauge.MAX_HISTORY {
			c.history_days = lag
			if c.state.status == .Ready && c.state.has_projection && c.state.last_projection != nil &&
			   c.state.last_projection.history_days == 0 && (lag == 0 || lag == 1) {
				c.publish_pending = true
			}
			// The running scan is superseded: stop it quietly; its canceled
			// completion never changes the display.
			if c.state.busy { gauge.signal_stop(&c.worker) }
			_ = do_step(c,gauge.Event{kind=.Refresh})
		}
		switch v.toolbar {
		case .None, .Group, .Group_Prev, .Previous, .Next, .Latest, .Yesterday, .Gran_15m, .Gran_1h, .Gran_6h, .Gran_Day, .Sidebar_Toggle,
		     .Collapse_Overview, .Collapse_Subscription, .Collapse_Charts, .Collapse_Detail:
		case .Settings: apply_intent(c, tm.Intent{kind = .OpenSettings}, v)
		case .Refresh: apply_intent(c, tm.Intent{kind = .Refresh}, v)
		}
	}

	// Settings keys drained from the resident mailbox.
	if c.panel.active && panel_active_before_intents &&
	   c.usage_open == panel_page_before_intents &&
	   usage_masks(c.state.settings) == masks_before_intents &&
	   c.state.settings.cost_only == cost_only_before_intents &&
	   general_sig(c.state.settings) == general_before_intents {
		for i in 0 ..< int(v.panel_key_count) {
			// Remaining keys were captured before this page transition was
			// presented. They must not act on the newly selected page.
			page_before := c.usage_open
			masks_before := usage_masks(c.state.settings)
			cost_only_before := c.state.settings.cost_only
			general_before := general_sig(c.state.settings)
			key := v.panel_keys[i]
            if key.attempt != v.attempt || key.epoch != c.interaction_epoch || key.usage_open != c.usage_open { continue }
            apply_panel_key(c, key)
			// A committed edit requires a new submitted frame before another
			// queued key can act on the displayed Usage state.
			if !c.panel.active || c.usage_open != page_before ||
			   usage_masks(c.state.settings) != masks_before ||
			   c.state.settings.cost_only != cost_only_before ||
			   general_sig(c.state.settings) != general_before {
                c.interaction_epoch += 1
                break
            }
		}
		if v.panel_overflow {
			gauge.panel_set_feedback(&c.panel, "Keyboard input too fast; some keys dropped")
		}
	}

	// A refresh refused by the pre-scan check completes as an error here, one
	// turn after it was requested, so the coordinator never re-enters itself.
	if c.synth_pending {
		c.synth_pending = false
		res: gauge.Result
		res.id, res.epoch, res.outcome = c.synth_id, c.synth_epoch, .Err
		gauge.set_reason(&res.diagnostic, "A selected file changed or moved. Quit and reopen Gauge to review sources.")
		_ = do_step(c, gauge.Event{kind = .Complete, result = res, now_mono = now_mono_secs()})
	}

	// Worker completion: poll only, never wait.
	if gauge.completion_ready(&c.worker) {
		if res, got := gauge.take_completion(&c.worker); got {
			was_ready := c.state.status == .Ready && c.state.has_projection
			user_canceled := c.state.canceled
			had_feedback := c.feedback_len > 0
			codex_changed := adopt_codex_quota(c, res)
			// Any Ok or Err completion whose job history_days no longer matches
			// the current requested period is stale, whether or not `pending` is set.
			res_history := res.projection.history_days if (res.outcome == .Ok && res.projection != nil) else c.dispatched_history_days
			stale_period := (res.outcome == .Ok || res.outcome == .Err) && res_history != c.history_days
			if stale_period {
				res.outcome = .Canceled
			}
			// Fast-path reuse in an already-Ready state with no feedback to
			// clear and no quota change produces an identical snapshot; skip
			// redundant bank rebuild, admit_source and redraw.
			skip_publish := was_ready && res.outcome == .Ok && res.reused && !had_feedback && !codex_changed && !c.publish_pending
			eff := do_step(c, gauge.Event{kind = .Complete, result = res, now_mono = now_mono_secs()})
			need_period_sync := !user_canceled && res.outcome == .Canceled &&
				(!c.state.has_projection || c.state.last_projection == nil ||
				 c.state.last_projection.history_days != c.history_days)
			if !user_canceled && (stale_period || need_period_sync) && !c.state.busy && !c.state.stopping && !v.quitting {
				_ = do_step(c, gauge.Event{kind = .Refresh})
			}
			if skip_publish && eff.publish == .Ready {
				c.publish_pending = false
			}
		}
	}

	// Off-UI limits reads: adopt a finished result; republish on change and on
	// every minute boundary (countdowns and staleness follow the live clock).
	if lres, got := limits_worker_take(&c.limits_worker); got {
		if lres != c.cached_limits { c.publish_pending = true }
		c.cached_limits = lres
	}
	if has_limits_file(c) && !limits_worker_in_flight(&c.limits_worker) && limits_file_changed(c) {
		limits_worker_request(&c.limits_worker)
	}
	if now := ctx_now_secs(c); now / 60 != c.limits_minute {
		if c.limits_minute != 0 {
			limits_worker_request(&c.limits_worker)
			if c.cached_limits.valid || c.cached_codex_quota.weekly.present || c.cached_codex_quota.five_hour.present { c.publish_pending = true }
			if remote_note_ages(&c.remote_reports) { c.publish_pending = true }
		}
		c.limits_minute = now / 60
	}
	// A sign-in failure can change without any new observation.
	if sync.atomic_load(&c.limits_worker.unauthorized_mask) != c.last_unauthorized_mask {
		c.last_unauthorized_mask = sync.atomic_load(&c.limits_worker.unauthorized_mask)
		c.publish_pending = true
	}

	if !v.quitting {
		if c.has_lock && c.cfg.state_dir != "" && colors_refresh(c.cfg.state_dir, &c.colors_stamp, &c.colors, c.allocator) {
			c.publish_pending = true
		}
		changed, synced := remote_worker_take(&c.remote, &c.remote_reports)
		if changed { c.publish_pending = true }
		if synced { _ = do_step(c, gauge.Event{kind = .Refresh}) }
	}

	// A source replacement changes the session the limits reader rechecks;
	// wait for that read to be adopted before opening the dialogs.
	if c.sources_request && !limits_worker_in_flight(&c.limits_worker) {
		c.sources_request = false
		handle_sources_request(c, v)
		if c.stopping { return stopping_turn(c, v) }
	}

	if !c.start_sent && !v.quitting {
		// The first attached poll consumes the optional launch route. Keep a
		// committed menu action or pending native open ahead of startup.
		if !c.want_quit && !c.open_requested && !v.pending_open && v.phase == .Idle {
			switch c.cfg.launch_mode {
			case .Menu_Only:
			case .Dashboard: c.open_requested = true
			case .Settings: apply_intent(c, tm.Intent{kind = .OpenSettings}, v)
			case .Menu_Settings: apply_intent(c, tm.Intent{kind = .OpenSettings}, v); c.usage_open = true
			}
		}
		c.start_sent = true
		limits_worker_request(&c.limits_worker)
		_ = do_step(c, gauge.Event{kind = .Start, now_mono = now_mono_secs()})
	} else if gauge.due_now(c.state, now_mono_secs()) && !v.quitting {
		if c.limits_worker.started && !limits_worker_in_flight(&c.limits_worker) {
			limits_worker_request(&c.limits_worker)
		}
		_ = do_step(c, gauge.Event{kind = .Due, now_mono = now_mono_secs()})
	}

	// Compute refreshing state AFTER all worker/limits requests this turn so
	// `c.last_refreshing` and the published `tray.refreshing` never desync.
	refreshing_now := c.state.busy || limits_worker_in_flight(&c.limits_worker)
	if refreshing_now != c.last_refreshing {
		c.last_refreshing = refreshing_now
		c.publish_pending = true
	}

	if c.want_quit && !v.quitting {
		out.command = .Quit
		c.want_quit = false
	} else if c.open_requested && !v.quitting {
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
					c.fatal = "snapshot offer was refused"
					c.want_quit = true
				}
			} else {
				bank_free(&c.banks[idx], c.allocator)
				c.fatal = "snapshot could not be built"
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

 now, clock_ok := smd.monotonic_ns()
 sampled, bound_demand := system_host_turn(&c.system, system_demand(c.system.mask, v), clock_ok, now, real_sample, &c.system)
 if sampled { out.system = &c.system.frame }
 out.system_mask = c.system.mask

	if c.panel.active && v.phase == .Live && v.attempt != 0 {
		c.panel_attempt = v.attempt
	}
	c.panel.in_flight = c.state.busy
	out.panel_present = true
	out.panel = panel_to_resident(&c.panel, c.state.busy, c.configured_mask)
	out.panel.system_mask = c.system.mask
	out.panel.interaction_epoch = c.interaction_epoch
	out.panel.usage_open = c.panel.active && c.usage_open
	out.panel.usage_focus = c.usage_focus
	out.panel.show_cost = c.state.settings.show_cost
	out.panel.sources_available = c.automatic
	out.panel.fetch_disabled_mask = c.fetch_disabled_mask
	out.panel.custom_cycle_hours = effective_custom_hours(c)
	out.panel.scan_controls_hidden = c.worker.dir_scan == nil
	out.panel.refresh_secs = c.state.settings.refresh_secs
	out.panel.login = u8(c.state.settings.login)
	out.panel.usage = usage_masks(c.state.settings)
	if c.state.settings.cost_only {out.panel.usage[2] &~= tm.BUDGET_BIT}
	out.idle_timeout_ms = system_idle_bound(&c.system, bound_demand, now, idle_timeout_ms(c, v))
	return out
}

// Committed Codex log quota handoff: any live, uncanceled, current-epoch
// completion under the current binding replaces the cache, present or empty,
// whatever the spend outcome. Failed, canceled, stale or foreign-binding
// completions leave the cache untouched. Returns true when the cache changed.
adopt_codex_quota :: proc(c: ^Ctx, res: gauge.Result) -> bool {
	st := &c.state
	live := st.busy && !st.canceled && !st.stopping && res.id == st.issued_job &&
		res.epoch == st.running_epoch && res.epoch == st.settings_epoch
	if live && res.codex_quota_committed && res.codex_binding_key == binding_key_now(c) {
		changed := c.cached_codex_quota != res.codex_quota || c.cached_codex_binding != res.codex_binding_key
		c.cached_codex_quota = res.codex_quota
		c.cached_codex_binding = res.codex_binding_key
		if changed { c.publish_pending = true }
		return changed
	}
	return false
}

// Longest sleep the next pump may take. Zero (the 16 ms floor) whenever any
// work is active, queued, or closing/draining; an idle app (menu-only or with
// an open idle window) sleeps until the next refresh or minute boundary,
// clamped to [16, 1000] ms. AppKit events still wake nextEventMatchingMask
// immediately.
idle_timeout_ms :: proc(c: ^Ctx, v: ra.View) -> u32 {
	if (v.phase != .Idle && v.phase != .Live) || c.state.busy || limits_worker_in_flight(&c.limits_worker) { return 0 }
	if c.publish_pending || c.open_requested || c.want_quit || c.pending_n != 0 || c.sources_request || c.synth_pending { return 0 }
	ms := i64(1000)
	if c.state.deadline_secs != 0 {
		ms = min(ms, (c.state.deadline_secs - now_mono_secs()) * 1000)
	}
	if has_limits_file(c) || c.cached_limits.valid || c.cached_codex_quota.weekly.present || c.cached_codex_quota.five_hour.present {
		now := ctx_now_secs(c)
		ms = min(ms, (60 - now % 60) * 1000)
	}
	return u32(clamp(ms, 16, 1000))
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

// Lightweight quit hook: cancel an in-flight scan as soon as the app is
// quitting instead of waiting for the next ordinary turn.
app_observe :: proc(ev: ra.Event, user: rawptr) {
	c := (^Ctx)(user)
	if ev.view.quitting {
		remote_worker_signal(&c.remote)
		gauge.signal_stop(&c.worker)
	}
	if ev.stage == .Ended && ev.has_result && ev.result.failure != .None {
		res := ev.result
		fmt.eprintfln("gauge: window ended with %v (%v): %s",
			res.failure, res.reason, string(res.diag[:res.diag_len]))
	}
}

// Worker-side config recheck for automatic sessions (off the UI thread).
worker_recheck :: proc(ctx: rawptr, enabled_mask: u32, scratch: mem.Allocator) -> bool {
	c := (^Ctx)(ctx)
	return ob.recheck_config(c.session, &c.cfg, enabled_mask, scratch) == .None
}

