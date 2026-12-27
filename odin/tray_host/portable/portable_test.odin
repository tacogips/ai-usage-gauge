#+test
package portable

import "core:strings"
import "core:fmt"
import "core:testing"
import tm "../../tray_model"
import uw "../../usage_windows"


// Independent expectations for public menu actions, including reserved bits.
expected_chart_bit :: proc(name: string) -> u32 {
	switch name {
	case "pie_budget", "ratio_budget": return 1 << 0
	case "pie_claude_5h", "ratio_claude_5h": return 1 << 1
	case "pie_claude_weekly", "ratio_claude_weekly": return 1 << 2
	case "pie_codex_5h", "ratio_codex_5h": return 1 << 4
	case "pie_codex_weekly", "ratio_codex_weekly": return 1 << 5
	case "pie_gemini_5h", "ratio_gemini_5h": return 1 << 7
	case "pie_gemini_weekly", "ratio_gemini_weekly": return 1 << 8
	case "pie_kiro_credit", "ratio_kiro_credit": return 1 << 9
	case "pie_muse_5h", "ratio_muse_5h": return 1 << 10
	case "pie_muse_weekly", "ratio_muse_weekly": return 1 << 11
	}
	return 0
}

fixture :: proc(dashboard_open: bool) -> tm.Input {
	return tm.Input {
		sample = tm.Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
		budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = tm.BUDGET_BIT,
		ratio_mask = tm.BUDGET_BIT,
		menu_mask = tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT,
		show_cost = true,
		default_refresh = 60,
		now = uw.Instant{secs = 2_000},
		dashboard_open = dashboard_open,
	}
}

// Returns a published, attached-at-(slot 0, lifetime 5) core.
setup :: proc(c: ^Core, inp: ^tm.Input) -> bool {
	if tm.init(&c.model, 7) != .None {
		return false
	}
	c.marker = MARKER
	if e, _ := tm.update(&c.model, inp, c.scratch[:]); e != .None {
		return false
	}
	rep: Report
	if !refresh_desired(c, &rep) {
		return false
	}
	v, ok := begin_publication(c, &rep, false)
	if !ok {
		return false
	}
	return commit_attach(c, v, 0, 5)
}

find_id :: proc(c: ^Core, name: string) -> (u64, bool) {
	v, _ := tm.view(&c.model)
	for e, i in v.entries {
		if e.id == name {
			return numeric_id(i), true
		}
	}
	return 0, false
}

@(test)
numbering_roundtrip :: proc(t: ^testing.T) {
	for i in 0 ..< MAX_ROWS {
		id := numeric_id(i)
		testing.expect(t, id == u64(i) + 1)
		j, ok := index_of(id, MAX_ROWS)
		testing.expect(t, ok && j == i)
	}
	_, ok0 := index_of(0, 10)
	_, okn := index_of(11, 10)
	_, okneg := index_of(1, -1)
	testing.expect(t, !ok0 && !okn && !okneg)
}

@(test)
text_bounds :: proc(t: ^testing.T) {
	testing.expect(t, valid_text("", 4, false))
	testing.expect(t, !valid_text("", 4, true))
	testing.expect(t, valid_text("abcd", 4, true))
	testing.expect(t, !valid_text("abcde", 4, true))
	testing.expect(t, !valid_text("a\x00b", 4, true))
	testing.expect(t, !valid_text("\xff", 4, true))
	testing.expect(t, valid_text("é", 4, true))
}

@(test)
image_geometry :: proc(t: ^testing.T) {
	px1 := make([]u8, 110 * 18 * 4)
	px2 := make([]u8, 220 * 36 * 4)
	defer delete(px1)
	defer delete(px2)
	g := tm.Image{w1 = 110, h1 = 18, w2 = 220, h2 = 36, stride1 = 440, stride2 = 880, px1 = px1, px2 = px2}
	testing.expect(t, image_ok(g, .Gauge))
	testing.expect(t, !image_ok(g, .None))
	testing.expect(t, !image_ok(g, .Strip)) // not a template
	bad := g
	bad.h2 = 35
	testing.expect(t, !image_ok(bad, .Gauge))
	bad = g
	bad.px2 = px2[:len(px2) - 1]
	testing.expect(t, !image_ok(bad, .Gauge))
	bad = g
	bad.px1 = nil
	testing.expect(t, !image_ok(bad, .Gauge))
	bad = g
	bad.template = true
	testing.expect(t, !image_ok(bad, .Gauge))
	testing.expect(t, image_ok({}, .Strip))
	testing.expect(t, !image_ok({}, .Gauge))
	only_template := tm.Image{template = true}
	testing.expect(t, !image_absent(only_template))
	testing.expect(t, cost_of(g) == 110 * 18 * 4 + 220 * 36 * 4)
}

cost_of :: proc(im: tm.Image) -> u64 {
	return image_cost(im)
}

@(test)
real_view_maps :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))
	v, e := tm.view(&c.model)
	testing.expect(t, e == .None)
	testing.expect_value(t, check_view(v), Map_Error.None)
	bad := v
	bad.entries = v.entries[:0]
	testing.expect_value(t, check_view(bad), Map_Error.Entries)
	bad = v
	bad.tooltip = "x\x00y"
	testing.expect_value(t, check_view(bad), Map_Error.Text)
}

// Rejection boundaries of the view check, each against a private copy of a real
// view. Nothing is truncated: every violation is refused.
@(test)
check_view_rejections :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))
	v, _ := tm.view(&c.model)
	n := len(v.entries)
	ents := make([]tm.Entry, n + MAX_ROWS)
	defer delete(ents)
	copy(ents, v.entries)
	good := v
	good.entries = ents[:n]
	testing.expect_value(t, check_view(good), Map_Error.None)

	first_action, first_text := -1, -1
	for e, i in v.entries {
		if e.kind == .Command && first_action < 0 {
			first_action = i
		}
		if e.kind == .Text && first_text < 0 {
			first_text = i
		}
	}
	testing.expect(t, first_action >= 0 && first_text >= 0)

	// Text bounds.
	long_tip := strings.repeat("a", MAX_TOOLTIP + 1)
	defer delete(long_tip)
	bad := good
	bad.tooltip = long_tip
	testing.expect_value(t, check_view(bad), Map_Error.Text)
	ok_tip := strings.repeat("é", MAX_TOOLTIP / 2) // exactly MAX_TOOLTIP bytes
	defer delete(ok_tip)
	bad.tooltip = ok_tip
	testing.expect_value(t, check_view(bad), Map_Error.None)
	long_title := strings.repeat("a", MAX_LABEL + 1)
	defer delete(long_title)
	bad = good
	bad.title = long_title
	testing.expect_value(t, check_view(bad), Map_Error.Text)

	// Entry fields.
	mut := proc(t: ^testing.T, good: tm.View, ents: []tm.Entry, i: int, f: proc(e: ^tm.Entry), want: Map_Error) {
		saved := ents[i]
		f(&ents[i])
		bad := good
		testing.expect_value(t, check_view(bad), want)
		ents[i] = saved
	}
	mut(t, good, ents, first_action, proc(e: ^tm.Entry) {e.label = ""}, .Text)
	mut(t, good, ents, first_action, proc(e: ^tm.Entry) {e.id = ""}, .Id)
	mut(t, good, ents, first_action, proc(e: ^tm.Entry) {e.kind = tm.EntryKind(99)}, .Kind)
	mut(t, good, ents, first_action, proc(e: ^tm.Entry) {e.image = tm.Image{template = true}}, .Image)
	mut(t, good, ents, first_text, proc(e: ^tm.Entry) {e.enabled = true}, .Flags)
	mut(t, good, ents, 0, proc(e: ^tm.Entry) {e.kind = .Separator; e.label = ""}, .Separator)
	if first_action + 1 < n {
		dup := ents[first_action].id
		saved := ents[first_action + 1].id
		ents[first_action + 1].id = dup
		testing.expect_value(t, check_view(good), Map_Error.Id)
		ents[first_action + 1].id = saved
	}
	testing.expect_value(t, check_view(good), Map_Error.None)

	// Count bounds: empty, and one past the row cap.
	bad = good
	bad.entries = ents[:0]
	testing.expect_value(t, check_view(bad), Map_Error.Entries)
	big := make([]tm.Entry, MAX_ROWS + 1)
	defer delete(big)
	for i in 0 ..< len(big) {
		big[i] = ents[first_action]
	}
	bad.entries = big
	testing.expect_value(t, check_view(bad), Map_Error.Entries)
	// Nil-backed positive length is refused before any read.
	bad.entries = ([^]tm.Entry)(nil)[:1]
	testing.expect_value(t, check_view(bad), Map_Error.Entries)
}

@(test)
route_current_activates_once :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))
	id, ok := find_id(c, "refresh")
	testing.expect(t, ok)
	rep: Report
	name, routed := route(c, Event_In{0, 5, 5, id}, &rep)
	testing.expect(t, routed && rep.outcome == .Ok)
	testing.expect(t, activate(c, name, &rep))
	testing.expect_value(t, rep.intent.kind, tm.Intent_Kind.Refresh)
	testing.expect(t, rep.model_accepted && rep.tm_attempted)
	testing.expect(t, !needs_publication(c)) // refresh does not change generation
}

@(test)
route_rejections :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))
	id, _ := find_id(c, "refresh")
	check :: proc(t: ^testing.T, c: ^Core, ev: Event_In, want: Outcome) {
		rep: Report
		_, ok := route(c, ev, &rep)
		testing.expect(t, !ok)
		testing.expect_value(t, rep.outcome, want)
		testing.expect(t, !rep.tm_attempted)
		testing.expect(t, rep.intent.kind == .None)
	}
	check(t, c, Event_In{1, 5, 5, id}, .Stale_Handle)
	check(t, c, Event_In{0, 4, 5, id}, .Stale_Handle)
	check(t, c, Event_In{0, 0, 5, id}, .Stale_Handle)
	check(t, c, Event_In{0, 5, 4, id}, .Stale_Revision)
	check(t, c, Event_In{0, 5, 0, id}, .Stale_Revision)
	check(t, c, Event_In{0, 5, 5, 0}, .Unknown)
	check(t, c, Event_In{0, 5, 5, 1000}, .Unknown)
	// Text/Gauge rows are informational: the first row is not actionable text.
	v, _ := tm.view(&c.model)
	for e, i in v.entries {
		switch e.kind {
		case .Separator:
			check(t, c, Event_In{0, 5, 5, numeric_id(i)}, .Unknown)
		case .Text, .Gauge:
			// Unpublished ids are rejected as Unknown before the kind test.
			check(t, c, Event_In{0, 5, 5, numeric_id(i)}, .Disabled if published(e.id) else .Unknown)
		case .Command, .Check:
			if !e.enabled {
				check(t, c, Event_In{0, 5, 5, numeric_id(i)}, .Disabled if published(e.id) else .Unknown)
			}
		}
	}
	// Foreign instance and stale generation against the bound token.
	c.installed.instance += 1
	check(t, c, Event_In{0, 5, 5, id}, .Foreign_Instance)
	c.installed.instance -= 1
	c.installed.generation += 1
	check(t, c, Event_In{0, 5, 5, id}, .Stale_Generation)
	c.installed.generation -= 1
}

@(test)
mutating_action_advances_generation :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))
	id, _ := find_id(c, "open_dashboard")
	rep: Report
	name, ok := route(c, Event_In{0, 5, 5, id}, &rep)
	testing.expect(t, ok)
	testing.expect(t, activate(c, name, &rep))
	testing.expect_value(t, rep.intent.kind, tm.Intent_Kind.OpenDashboard)
	testing.expect(t, needs_publication(c))
	testing.expect_value(t, phase_of(c), Phase.Behind)
	// A failed publication leaves B alone: the old event is now stale.
	rep2: Report
	_, ok2 := route(c, Event_In{0, 5, 5, id}, &rep2)
	testing.expect(t, !ok2)
	testing.expect_value(t, rep2.outcome, Outcome.Stale_Generation)
	// Successful replacement installs revision 6; the old revision stays stale.
	v, _ := begin_publication(c, &rep, true)
	commit_replace(c, v)
	testing.expect_value(t, c.installed.revision, u64(6))
	testing.expect(t, synced(c))
	rep3: Report
	_, ok3 := route(c, Event_In{0, 5, 5, id}, &rep3)
	testing.expect(t, !ok3 && rep3.outcome == .Stale_Revision)
}

@(test)
revision_exhaustion_blocks_replacement :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))
	c.installed.revision = max(u64)
	rep: Report
	_, ok := begin_publication(c, &rep, true)
	testing.expect(t, !ok)
	testing.expect_value(t, rep.outcome, Outcome.Revision_Exhausted)
	testing.expect_value(t, rep.stage, Stage.Revision)
	testing.expect_value(t, c.installed.revision, max(u64))
}

// Every stable action string reachable through the routing path yields exactly
// one intent of the right kind, and a second delivery of the same event is stale.
@(test)
all_actions_route_once :: proc(t: ^testing.T) {
	want := [?]string{"refresh", "open_dashboard", "open_settings", "use_default_refresh",
		"launch_at_login", "show_cost", "cost_only", "ratio_budget", "quit",
		"pie_budget", "pie_claude_5h", "pie_claude_weekly", "pie_codex_5h", "pie_codex_weekly",
		"pie_gemini_5h", "pie_gemini_weekly", "pie_kiro_credit", "pie_muse_5h", "pie_muse_weekly",
		"ratio_claude_5h", "ratio_claude_weekly", "ratio_codex_5h", "ratio_codex_weekly",
		"ratio_gemini_5h", "ratio_gemini_weekly", "ratio_kiro_credit", "ratio_muse_5h", "ratio_muse_weekly"}
	seen: [len(want)]bool
	for open in 0 ..< 2 {
		base := fixture(open == 1)
		base.override_refresh = tm.OptU32{present = true, value = 30}
		// Two pies so that no pie row is the disabled "last pie"; every
		// chart row is offered by the menu.
		base.pie_mask = tm.BUDGET_BIT | (1 << 1)
		base.menu_mask = tm.CHART_ELIGIBLE_MASK
		base.login_enabled = open == 1
		// Opposite directions in the two fixtures for every toggle.
		base.show_cost = open == 0
		base.cost_only = open == 1
		budget_on := base.ratio_mask & tm.BUDGET_BIT != 0 && !base.cost_only
		coupled_mask := u32(0)
		coupled_set := false
		probe := new(Core)
		pinp := base
		testing.expect(t, setup(probe, &pinp))
		pv, _ := tm.view(&probe.model)
		ids := make([dynamic]string, context.temp_allocator)
		for e in pv.entries {
			if (e.kind == .Command || e.kind == .Check) && e.enabled {
				append(&ids, strings.clone(e.id, context.temp_allocator))
			}
		}
		tm.invalidate(&probe.model)
		free(probe)
		for name in ids {
			c := new(Core)
			inp := base
			testing.expect(t, setup(c, &inp))
			num, found := find_id(c, name)
			testing.expect(t, found)
			rep: Report
			routed_id, routed := route(c, Event_In{0, 5, 5, num}, &rep)
			testing.expect_value(t, routed, published(name))
			if !routed {
				// Hidden preference rows are rejected as installed ids without
				// effect; the logical activation below stays covered.
				testing.expect_value(t, rep.outcome, Outcome.Unknown)
				testing.expect(t, !rep.model_accepted && rep.intent.kind == .None)
				rep = {}
				routed_id = name
			}
			testing.expect(t, activate(c, routed_id, &rep))
			k := rep.intent.kind
			testing.expect(t, k != .None, name)
			switch {
			case name == "refresh":
				testing.expect_value(t, k, tm.Intent_Kind.Refresh)
			case name == "open_dashboard":
				testing.expect_value(t, k, tm.Intent_Kind.OpenDashboard)
			case name == "open_settings":
				testing.expect_value(t, k, tm.Intent_Kind.OpenSettings)
			case name == "use_default_refresh":
				testing.expect_value(t, k, tm.Intent_Kind.ClearRefreshOverride)
			case name == "launch_at_login":
				testing.expect_value(t, k, tm.Intent_Kind.SetLaunchAtLogin)
				testing.expect_value(t, rep.intent.flag, !inp.login_enabled)
			case name == "show_cost":
				testing.expect_value(t, k, tm.Intent_Kind.SetShowCost)
				testing.expect_value(t, rep.intent.flag, !inp.show_cost)
			case name == "cost_only" || name == "ratio_budget":
				// Both rows project the same coupled intent: the ratio mask
				// and cost_only change together.
				testing.expect_value(t, k, tm.Intent_Kind.SetBudgetDisplay)
				testing.expect_value(t, rep.intent.flag, budget_on)
				if coupled_set {
					testing.expect_value(t, rep.intent.mask, coupled_mask)
				}
				if name == "cost_only" || name == "ratio_budget" {
					// Expected value, not only agreement between the two rows.
					want_mask := base.ratio_mask &~ tm.BUDGET_BIT if budget_on else base.ratio_mask | tm.BUDGET_BIT
					testing.expect_value(t, rep.intent.mask, want_mask)
				}
				coupled_mask = rep.intent.mask
				coupled_set = true
			case name == "quit":
				testing.expect_value(t, k, tm.Intent_Kind.Quit)
			case strings.has_prefix(name, "pie_"):
				testing.expect_value(t, k, tm.Intent_Kind.SetPieMask)
				bit := expected_chart_bit(name)
				testing.expect(t, bit != 0)
				testing.expect_value(t, rep.intent.mask, inp.pie_mask ~ bit)
			case strings.has_prefix(name, "ratio_"):
				testing.expect_value(t, k, tm.Intent_Kind.SetRatioMask)
				bit := expected_chart_bit(name)
				testing.expect(t, bit != 0)
				testing.expect_value(t, rep.intent.mask, inp.ratio_mask ~ bit)
			}
			for w, i in want {
				if w == name {
					seen[i] = true
				}
			}
			// The same event again: either the revision is stale (the action
			// changed the model) or, for pure intents, it is accepted by the
			// still-current binding. It never yields a second intent for the
			// same delivery because poll consumes the event exactly once.
			if needs_publication(c) {
				rep2: Report
				_, again := route(c, Event_In{0, 5, 5, num}, &rep2)
				testing.expect(t, !again && rep2.outcome == .Stale_Generation, name)
			}
			tm.invalidate(&c.model)
			free(c)
		}
	}
	for w, i in want {
		// Every stable action must have been exercised in the two fixtures.
		testing.expect(t, seen[i], w)
	}
}

// The prepare/finish contract: one pending operation at a time, matching
// completion only, consumed on success and on abandonment, no routing or
// activation in between.
@(test)
pending_operation_is_single_use :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))
	testing.expect_value(t, c.pending, Pending.None)
	rep: Report
	v, ok := begin_publication(c, &rep, true)
	testing.expect(t, ok)
	testing.expect_value(t, c.pending, Pending.Replace)

	// A second prepare, a routing step and an activation are refused while one
	// is pending, and the refusal does not consume it.
	rep2: Report
	_, ok2 := begin_publication(c, &rep2, true)
	testing.expect(t, !ok2 && rep2.outcome == .Busy)
	rep3: Report
	rid, _ := find_id(c, "refresh")
	_, ok3 := route(c, Event_In{0, 5, 5, rid}, &rep3)
	testing.expect(t, !ok3 && rep3.outcome == .Busy)
	rep4: Report
	testing.expect(t, !activate(c, "refresh", &rep4) && rep4.outcome == .Busy)
	rep5: Report
	testing.expect(t, !prepare_detach(c, &rep5) && rep5.outcome == .Busy)
	testing.expect_value(t, c.pending, Pending.Replace)

	// Completion must match: an attach finish does not consume a replacement.
	testing.expect(t, !commit_attach(c, v, 0, 9))
	testing.expect_value(t, c.pending, Pending.Replace)
	testing.expect_value(t, c.installed.revision, u64(5))
	testing.expect(t, commit_replace(c, v))
	testing.expect_value(t, c.pending, Pending.None)
	testing.expect_value(t, c.installed.revision, u64(6))
	// Consumed: a second finish is refused and changes nothing.
	testing.expect(t, !commit_replace(c, v))
	testing.expect_value(t, c.installed.revision, u64(6))

	// Abandonment consumes without advancing B.
	_, ok = begin_publication(c, &rep, true)
	testing.expect(t, ok)
	testing.expect(t, abandon_pending(c))
	testing.expect(t, !abandon_pending(c))
	testing.expect_value(t, c.installed.revision, u64(6))

	// Detach: prepare then finish drops authority and consumes.
	rep6: Report
	testing.expect(t, prepare_detach(c, &rep6))
	testing.expect_value(t, c.pending, Pending.Detach)
	testing.expect(t, finish_detach(c))
	testing.expect(t, !finish_detach(c))
	testing.expect_value(t, c.pending, Pending.None)
	testing.expect(t, !c.attached)
	rep7: Report
	testing.expect(t, !prepare_detach(c, &rep7) && rep7.outcome == .Not_Attached)
	tm.invalidate(&c.model)
}

@(test)
quit_closes_and_blocks_actions :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))
	id, ok := find_id(c, "quit")
	testing.expect(t, ok)
	rep: Report
	name, routed := route(c, Event_In{0, 5, 5, id}, &rep)
	testing.expect(t, routed)
	testing.expect(t, activate(c, name, &rep))
	testing.expect_value(t, rep.intent.kind, tm.Intent_Kind.Quit)
	testing.expect(t, c.desired.closed)
	v, _ := begin_publication(c, &rep, true)
	commit_replace(c, v)
	rep2: Report
	rid, _ := find_id(c, "refresh")
	_, ok2 := route(c, Event_In{0, 5, 6, rid}, &rep2)
	testing.expect(t, !ok2 && rep2.outcome == .Closed)
}

// Prepare/finish guards: attachment state must match the prepared kind, a
// finish must match the prepared view token, lifetime zero never commits, and
// the desired state cannot change while an operation is pending.
@(test)
prepare_finish_guards :: proc(t: ^testing.T) {
	c := new(Core)
	defer free(c)
	inp := fixture(false)
	testing.expect(t, setup(c, &inp))

	rep: Report
	_, ok := begin_publication(c, &rep, false)
	testing.expect(t, !ok && rep.outcome == .Already_Attached)
	testing.expect_value(t, c.pending, Pending.None)
	testing.expect(t, !finish_detach(c))
	testing.expect(t, c.attached)

	rep2: Report
	v, ok2 := begin_publication(c, &rep2, true)
	testing.expect(t, ok2)
	rep3: Report
	testing.expect(t, !refresh_desired(c, &rep3) && rep3.outcome == .Busy)
	v.generation += 1
	testing.expect(t, !commit_replace(c, v))
	testing.expect_value(t, c.pending, Pending.Replace)
	v.generation -= 1
	testing.expect(t, commit_replace(c, v))

	rep4: Report
	testing.expect(t, prepare_detach(c, &rep4))
	testing.expect(t, finish_detach(c))
	rep5: Report
	_, ok5 := begin_publication(c, &rep5, true)
	testing.expect(t, !ok5 && rep5.outcome == .Not_Attached)
	rep6: Report
	v6, ok6 := begin_publication(c, &rep6, false)
	testing.expect(t, ok6)
	testing.expect(t, !commit_attach(c, v6, 0, 0))
	testing.expect_value(t, c.pending, Pending.Attach)
	testing.expect(t, commit_attach(c, v6, 3, 11))
	testing.expect_value(t, c.installed.revision, u64(11))
	testing.expect_value(t, c.installed.lifetime, u64(11))
	tm.invalidate(&c.model)
}

@(test)
system_host_boundaries :: proc(t: ^testing.T) {
 testing.expect(t, published("system_cpu") && published("system_mem"))
 testing.expect(t, !published("system_x") && !published("sep_system"))
 entries: [68]tm.Entry
 for i in 0..<len(entries) {entries[i] = tm.Entry{id = fmt.tprintf("row_%d", i), label = "row", kind = .Text}}
 view := tm.View{entries = entries[:67]}
 testing.expect_value(t, check_view(view), Map_Error.None)
 view.entries = entries[:68]
 testing.expect_value(t, check_view(view), Map_Error.Entries)
 c := new(Core)
 defer free(c)
 inp := fixture(false)
 inp.system = tm.System_Input{rows = 3, cpu_present = true, cpu_pct = 23, mem_present = true, mem_used = 35, mem_total = 100}
 testing.expect(t, setup(c, &inp))
 names := [?]string{"system_cpu", "system_mem"}
 for name in names {
  id, ok := find_id(c, name)
  testing.expect(t, ok)
  rep: Report
  _, routed := route(c, Event_In{0, 5, 5, id}, &rep)
  testing.expect(t, !routed && rep.outcome == .Disabled)
 }
 widths := [?]int{1945, 1946}
 for width in widths {
  px1 := make([]u8, width * 18 * 4)
  px2 := make([]u8, width * 2 * 36 * 4)
  im := tm.Image{w1 = u32(width), h1 = 18, w2 = u32(width * 2), h2 = 36, stride1 = u32(width * 4), stride2 = u32(width * 8), px1 = px1, px2 = px2, template = true}
  testing.expect(t, image_ok(im, .Strip) == (width == 1945))
  delete(px1)
  delete(px2)
 }
}
