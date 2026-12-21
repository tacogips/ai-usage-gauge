#+test
#+build darwin
package resident_app

// Headless tray_host/portable.Core routing through the resident translation and policy.
// Every report is built from a real heap-backed portable.Core driven through the same
// prepare/route/activate/commit procedures tray_host uses, with the native facade
// outcome SYNTHESIZED by the test (commit, refuse or skip). These are synthetic stamped
// rows, never native polls; real native evidence lives in native_smoke_test.odin.

import "core:strings"
import "core:testing"
import pol "policy"
import th "../tray_host"
import pc "../tray_host/portable"
import tm "../tray_model"
import uw "../usage_windows"

@(private = "file")
Publish_Mode :: enum {Commit, Refuse, Skip}

@(private = "file")
synthetic_input :: proc(dashboard_open: bool) -> tm.Input {
	return tm.Input {
		sample = tm.Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
		budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = tm.BUDGET_BIT | (1 << 1),
		ratio_mask = tm.BUDGET_BIT,
		menu_mask = tm.CHART_ELIGIBLE_MASK,
		show_cost = true,
		default_refresh = 60,
		override_refresh = tm.OptU32{present = true, value = 30},
		now = uw.Instant{secs = 2_000},
		dashboard_open = dashboard_open,
	}
}

// A core attached at slot 0 with lifetime and revision 5.
@(private = "file")
synthetic_core :: proc(inp: ^tm.Input) -> ^pc.Core {
	c := new(pc.Core)
	if tm.init(&c.model, 7) != .None {
		free(c)
		return nil
	}
	c.marker = pc.MARKER
	rep: pc.Report
	if e, _ := tm.update(&c.model, inp, c.scratch[:]); e != .None || !pc.refresh_desired(c, &rep) {
		tm.invalidate(&c.model)
		free(c)
		return nil
	}
	v, ok := pc.begin_publication(c, &rep, false)
	if !ok || !pc.commit_attach(c, v, 0, 5) {
		tm.invalidate(&c.model)
		free(c)
		return nil
	}
	return c
}

@(private = "file")
free_core :: proc(c: ^pc.Core) {
	tm.invalidate(&c.model)
	free(c)
}

@(private = "file")
row_number :: proc(c: ^pc.Core, name: string) -> (u64, bool) {
	v, _ := tm.view(&c.model)
	for e, i in v.entries {
		if e.id == name {
			return pc.numeric_id(i), true
		}
	}
	return 0, false
}

// One delivery, shaped like tray_host.poll_one after a consumed event.
@(private = "file")
deliver :: proc(c: ^pc.Core, ev: pc.Event_In, mode: Publish_Mode) -> th.Report {
	rep: pc.Report
	rep.event_consumed = true
	id, routed := pc.route(c, ev, &rep)
	if routed && pc.activate(c, id, &rep) && pc.needs_publication(c) {
		finish_publication(c, &rep, mode)
	}
	pc.snapshot(c, &rep)
	return th.Report{base = rep}
}

// Logical-layer delivery for entries the native menu no longer publishes:
// activates the model entry directly, bypassing installed-row admission.
@(private = "file")
deliver_logical :: proc(c: ^pc.Core, id: string, mode: Publish_Mode) -> th.Report {
	rep: pc.Report
	rep.event_consumed = true
	if pc.activate(c, id, &rep) && pc.needs_publication(c) {
		finish_publication(c, &rep, mode)
	}
	pc.snapshot(c, &rep)
	return th.Report{base = rep}
}

@(private = "file")
finish_publication :: proc(c: ^pc.Core, rep: ^pc.Report, mode: Publish_Mode) {
	pub: pc.Report
	switch mode {
	case .Commit:
		if v, ok := pc.begin_publication(c, &pub, true); ok {
			pc.commit_replace(c, v)
		}
	case .Refuse:
		if _, ok := pc.begin_publication(c, &pub, true); ok {
			pc.abandon_pending(c)
			pc.fail(rep, .Native_Error, .Replace)
		}
	case .Skip:
	}
}

@(private = "file")
routing_state :: proc() -> pol.State {
	return pol.State{phase = .Idle, initialized = true, attached = true, route_due = true}
}

@(private = "file")
poll_step :: proc(s: pol.State, r: th.Report) -> (pol.State, pol.Effects) {
	return pol.step(s, pol.Input{
		op        = .Poll,
		host      = host_class(r),
		consumed  = r.event_consumed,
		committed = r.model_accepted,
		behind    = r.phase == .Behind,
		intent    = policy_intent(r.intent),
	})
}

// Independent of production external_intent.
@(private = "file")
handed_to_caller :: proc(k: tm.Intent_Kind) -> bool {
	#partial switch k {
	case .Refresh, .OpenSettings, .ClearRefreshOverride, .SetLaunchAtLogin, .SetShowCost, .SetBudgetDisplay, .SetPieMask, .SetRatioMask:
		return true
	}
	return false
}

@(test)
deferred_tray_proposal_survives_resident_routing :: proc(t: ^testing.T) {
	inp := synthetic_input(false)
	c := synthetic_core(&inp)
	if !testing.expect(t, c != nil) {return}
	defer free_core(c)
	tm.set_defer_display(&c.model, true)
	num, found := row_number(c, "pie_budget")
	if !testing.expect(t, found) {return}
	// The native menu no longer installs this row: a forged current id is
	// rejected at admission with no model effect and no intent.
	forged := deliver(c, pc.Event_In{0, 5, 5, num}, .Skip)
	testing.expect(t, forged.outcome == .Unknown && !forged.model_accepted && forged.intent.kind == .None)
	// Deferred proposals remain a logical-layer capability.
	rep := deliver_logical(c, "pie_budget", .Commit)
	if !testing.expect(t, rep.outcome == .Ok && rep.model_accepted && rep.intent.deferred_display) {return}
	_, effects := poll_step(routing_state(), rep)
	if !testing.expect(t, effects.notify) {return}
	routed := tray_intent(effects.intent)
	testing.expect_value(t, routed, rep.intent)
	testing.expect_value(t, routed.origin_mask, inp.pie_mask)
	testing.expect_value(t, routed.chart_bit, tm.BUDGET_BIT)
}

@(test)
portable_core_routes_every_action_into_policy :: proc(t: ^testing.T) {
	covered := 0
	kinds: [len(tm.Intent_Kind)]bool
	for open in 0 ..< 2 {
		base := synthetic_input(open == 1)
		base.login_enabled = open == 1
		base.show_cost = open == 0
		base.cost_only = open == 1
		probe_in := base
		probe := synthetic_core(&probe_in)
		testing.expect(t, probe != nil)
		if probe == nil {
			return
		}
		pv, _ := tm.view(&probe.model)
		ids := make([dynamic]string, context.temp_allocator)
		for e in pv.entries {
			if (e.kind == .Command || e.kind == .Check) && e.enabled {
				append(&ids, strings.clone(e.id, context.temp_allocator))
			}
		}
		free_core(probe)
		for name in ids {
			inp := base
			c := synthetic_core(&inp)
			testing.expect(t, c != nil)
			if c == nil {
				return
			}
			defer free_core(c)
			num, found := row_number(c, name)
			testing.expect(t, found)
			ev := pc.Event_In{0, 5, 5, num}
			rep: th.Report
			if pc.published(name) {
				rep = deliver(c, ev, .Commit)
			} else {
				// Hidden preference rows are rejected as installed ids; their
				// logical activation stays covered through the model.
				forged := deliver(c, ev, .Skip)
				testing.expectf(t, forged.outcome == .Unknown && !forged.model_accepted && forged.intent.kind == .None, "%s: hidden id admitted", name)
				rep = deliver_logical(c, name, .Commit)
			}
			testing.expectf(t, rep.outcome == .Ok && rep.event_consumed && rep.model_accepted, "%s: outcome %v", name, rep.outcome)
			k := rep.intent.kind
			testing.expect(t, k != .None, name)
			covered += 1
			kinds[int(k)] = true
			testing.expect_value(t, host_class(rep), pol.Host_Result.Ok)

			s, e := poll_step(routing_state(), rep)
			testing.expectf(t, e.notify && e.fault == .None, "%s: routed intent must notify once", name)
			testing.expect_value(t, tray_intent(e.intent), rep.intent)
			testing.expect_value(t, external_intent(e.intent.kind), handed_to_caller(k))
			switch k {
			case .OpenDashboard:
				testing.expect(t, s.request == .Open && s.model_toggle, name)
			case .ClearRefreshOverride, .SetShowCost, .SetBudgetDisplay, .SetPieMask, .SetRatioMask:
				testing.expect(t, s.model_prefs_dirty && s.request == .Wait && !s.quitting, name)
			case .Quit:
				testing.expect(t, s.quitting && s.tray_model_closed && s.quit_source == .Tray, name)
			case .None, .Refresh, .OpenSettings, .SetLaunchAtLogin:
				testing.expect(t, !s.model_prefs_dirty && s.request == .Wait && !s.quitting, name)
			}
			// The same observation is never notified twice.
			_, again := poll_step(s, rep)
			testing.expectf(t, !again.notify, "%s: repeated notification", name)

			// A mutating action advanced the installed revision: a duplicate delivery of
			// the same stamped event is stale and dropped without any intent.
			if c.installed.revision != 5 {
				dup := deliver(c, ev, .Skip)
				testing.expectf(t, dup.outcome == .Stale_Revision && dup.intent.kind == .None && !dup.model_accepted, "%s: duplicate %v", name, dup.outcome)
				testing.expect_value(t, host_class(dup), pol.Host_Result.Drop)
				dup_state, dup_effects := poll_step(routing_state(), dup)
				testing.expect(t, !dup_effects.notify && dup_effects.fault == .None && !dup_state.quitting)
			}
		}
	}
	testing.expect(t, covered >= 20, "too few actions routed")
	for k in tm.Intent_Kind {
		if k != .None {
			testing.expectf(t, kinds[int(k)], "intent kind %v never routed", k)
		}
	}
}

@(test)
portable_core_rejections_are_dropped_without_notification :: proc(t: ^testing.T) {
	inp := synthetic_input(false)
	c := synthetic_core(&inp)
	testing.expect(t, c != nil)
	if c == nil {
		return
	}
	defer free_core(c)
	rid, _ := row_number(c, "refresh")
	check :: proc(t: ^testing.T, c: ^pc.Core, ev: pc.Event_In, want: pc.Outcome) {
		rep := deliver(c, ev, .Skip)
		testing.expect_value(t, rep.outcome, want)
		testing.expect(t, rep.event_consumed && !rep.tm_attempted && rep.intent.kind == .None)
		testing.expect_value(t, host_class(rep), pol.Host_Result.Drop)
		s, e := poll_step(routing_state(), rep)
		testing.expect(t, !e.notify && e.fault == .None && !s.quitting && s.terminal == .None)
	}
	check(t, c, pc.Event_In{1, 5, 5, rid}, .Stale_Handle)
	check(t, c, pc.Event_In{0, 4, 5, rid}, .Stale_Handle)
	check(t, c, pc.Event_In{0, 0, 5, rid}, .Stale_Handle)
	check(t, c, pc.Event_In{0, 5, 4, rid}, .Stale_Revision)
	check(t, c, pc.Event_In{0, 5, 0, rid}, .Stale_Revision)
	check(t, c, pc.Event_In{0, 5, 5, 0}, .Unknown)
	check(t, c, pc.Event_In{0, 5, 5, 1000}, .Unknown)
	v, _ := tm.view(&c.model)
	for e, i in v.entries {
		n := pc.numeric_id(i)
		// Hidden (unpublished) entries are rejected as Unknown, not Disabled.
		if !pc.published(e.id) {
			check(t, c, pc.Event_In{0, 5, 5, n}, .Unknown)
			continue
		}
		switch e.kind {
		case .Separator:
			check(t, c, pc.Event_In{0, 5, 5, n}, .Unknown)
		case .Text, .Gauge:
			check(t, c, pc.Event_In{0, 5, 5, n}, .Disabled)
		case .Command, .Check:
			if !e.enabled {
				check(t, c, pc.Event_In{0, 5, 5, n}, .Disabled)
			}
		}
	}
	c.installed.instance += 1
	check(t, c, pc.Event_In{0, 5, 5, rid}, .Foreign_Instance)
	c.installed.instance -= 1
	c.installed.generation += 1
	check(t, c, pc.Event_In{0, 5, 5, rid}, .Stale_Generation)
	c.installed.generation -= 1
	// Back on the current binding the event routes again.
	ok := deliver(c, pc.Event_In{0, 5, 5, rid}, .Commit)
	testing.expect_value(t, ok.outcome, pc.Outcome.Ok)
}

@(test)
portable_core_failed_replacement_resyncs_once :: proc(t: ^testing.T) {
	// A repeated Dashboard request should coalesce while the host resyncs.
	inp := synthetic_input(true)
	c := synthetic_core(&inp)
	testing.expect(t, c != nil)
	if c == nil {
		return
	}
	defer free_core(c)
	num, _ := row_number(c, "open_dashboard")
	ev := pc.Event_In{0, 5, 5, num}
	rep := deliver(c, ev, .Refuse)
	testing.expect(t, rep.outcome == .Native_Error && rep.stage == .Replace && rep.phase == .Behind && rep.snapshot_valid)
	testing.expect_value(t, host_class(rep), pol.Host_Result.Replace_Failed)
	live := routing_state()
	live.phase, live.model_toggle = .Live, true
	s, e := poll_step(live, rep)
	// The intent was committed in the model, so it is still delivered once, with a
	// recoverable publish fault and a host that is behind.
	testing.expect(t, e.notify && e.fault == .Publish && s.host_behind && s.terminal == .None)
	testing.expect_value(t, tray_intent(e.intent).kind, tm.Intent_Kind.OpenDashboard)

	// Later deliveries stamped for the old installation are stale while behind.
	stale := deliver(c, ev, .Skip)
	testing.expect_value(t, stale.outcome, pc.Outcome.Stale_Generation)
	testing.expect_value(t, host_class(stale), pol.Host_Result.Drop)
	s2, e2 := poll_step(routing_state(), stale)
	testing.expect(t, !e2.notify && s2.host_behind)

	// Resync is requested once; the synthetic replacement then succeeds.
	s, e = pol.step(s, pol.Input{op = .Decide})
	testing.expect(t, e.resync && !e.update && !e.prepare)
	pub: pc.Report
	v, ok := pc.begin_publication(c, &pub, true)
	testing.expect(t, ok)
	testing.expect(t, pc.commit_replace(c, v))
	testing.expect_value(t, pc.phase_of(c), pc.Phase.Synced)
	s, e = pol.step(s, pol.Input{op = .Resync, ok = true, behind = false})
	testing.expect(t, !s.host_behind && e.fault == .None)
	_, e = pol.step(s, pol.Input{op = .Decide})
	testing.expect(t, !e.resync)
	// The fresh stamp (revision 6) routes again.
	fresh_id, _ := row_number(c, "refresh")
	after := deliver(c, pc.Event_In{0, 5, 6, fresh_id}, .Skip)
	testing.expect_value(t, after.outcome, pc.Outcome.Ok)
}

@(test)
portable_core_closed_and_overflow_reports_are_terminal :: proc(t: ^testing.T) {
	inp := synthetic_input(false)
	c := synthetic_core(&inp)
	testing.expect(t, c != nil)
	if c == nil {
		return
	}
	defer free_core(c)
	qid, _ := row_number(c, "quit")
	q := deliver(c, pc.Event_In{0, 5, 5, qid}, .Commit)
	testing.expect_value(t, q.intent.kind, tm.Intent_Kind.Quit)
	rid, _ := row_number(c, "refresh")
	closed := deliver(c, pc.Event_In{0, 5, 6, rid}, .Skip)
	testing.expect_value(t, closed.outcome, pc.Outcome.Closed)
	testing.expect_value(t, host_class(closed), pol.Host_Result.Fatal)
	s, e := poll_step(routing_state(), closed)
	testing.expect(t, !e.notify && e.fault == .Terminal && s.terminal == .Terminal)

	// Synthetic overflow observation failure (never produced by a native poll here).
	ov := th.Report{base = pc.Report{outcome = .Native_Error, stage = .Overflow}}
	testing.expect_value(t, host_class(ov), pol.Host_Result.Fatal)
	// A sticky overflow bit on an otherwise healthy delivery is an ordinary Ok.
	sticky := th.Report{base = pc.Report{outcome = .Ok, overflow_observed = true, overflow = true, event_consumed = true}}
	testing.expect_value(t, host_class(sticky), pol.Host_Result.Ok)
}
