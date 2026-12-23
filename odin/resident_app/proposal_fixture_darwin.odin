#+test

#+build darwin
package resident_app

import pol "policy"
import th "../tray_host"
import si "gekko:status_item"
import tm "../tray_model"
import uw "../usage_windows"
import "core:testing"

when ODIN_TEST {
	@(private = "file") fixture_accessory_started: bool
	@(private = "file") Fixture_Action :: struct { action: proc(tm.Intent, rawptr), user: rawptr, next: proc(View, rawptr) -> Input, count: int, intent: tm.Intent }
	@(private = "file") fixture_action :: proc(intent: tm.Intent, user: rawptr) {
		f := (^Fixture_Action)(user)
		f.count += 1
		f.intent = intent
		f.action(intent, f.user)
	}
	@(private = "file") fixture_next :: proc(view: View, user: rawptr) -> Input {
		f := (^Fixture_Action)(user)
		return f.next(view, f.user)
	}
	@(private = "file") fixture_same_state :: proc(a, b: ^th.Fixture_Installed_State) -> bool {
		return a.installed == b.installed && a.pie_budget_checked == b.pie_budget_checked && a.strip1_len == b.strip1_len && a.strip2_len == b.strip2_len && a.strip1 == b.strip1 && a.strip2 == b.strip2
	}
	// Drives the installed native menu through resident polling and policy routing.
	proposal_fixture :: proc(action: proc(tm.Intent, rawptr), user: rawptr, next: proc(View, rawptr) -> Input = nil, accepted_revision: u64 = 0) -> bool {
		if action == nil {return false}
		h := new(th.Host)
		defer free(h)
		if th.init(h, 7).outcome != .Ok {return false}
		defer _ = th.invalidate(h)
		th.set_defer_display(h, true)
		inp := tm.Input{
			sample = tm.Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
			budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
			cycle = uw.Cycle{kind = .Daily},
			pie_mask = tm.BUDGET_BIT | (1 << 1), ratio_mask = tm.BUDGET_BIT,
			menu_mask = tm.CHART_ELIGIBLE_MASK, show_cost = true, default_refresh = 60,
			now = uw.Instant{secs = 2_000},
		}
		if th.update(h, &inp).outcome != .Ok {return false}
		if !fixture_accessory_started {
			if si.begin_accessory() != .Ok {return false}
			fixture_accessory_started = true
		}
		if th.attach(h).outcome != .Ok {return false}
		prior := new(th.Fixture_Installed_State)
		defer free(prior)
		if !th.fixture_installed_state(h, prior) {return false}
		updates_before, count_ok := th.fixture_update_count(h)
		if !count_ok {return false}
		inp.show_cost = false
		r := th.update(h, &inp)
		if r.outcome != .Ok || !r.publication_committed {return false}
		updates_after, observed := th.fixture_update_count(h)
		if !observed || updates_after != updates_before + 1 {return false}
		// Lifetime increases on each attachment; advance the real publication if it
		// happens to match this revision, so token fields cannot be confused.
		if r.installed.lifetime == r.installed.revision {
			inp.show_cost = true
			r = th.update(h, &inp)
			if r.outcome != .Ok || !r.publication_committed || r.installed.lifetime == r.installed.revision {return false}
		}
		before := new(th.Fixture_Installed_State)
		defer free(before)
		if !th.fixture_installed_state(h, before) || fixture_same_state(prior, before) {return false}
		// Installed evidence: the exact published rows, then the live status item.
		pub := new(th.Published_Spec)
		defer free(pub)
		if !th.fixture_published(pub) || !fixture_menu_shape_ok(pub, true) {return false}
		settings_id := th.fixture_published_id("Settings…")
		if settings_id == 0 {return false}
		// Hidden, unknown and non-command ids must fail without any state change.
		for entry in ([?]string{"pie_budget", "ratio_budget", "show_cost", "launch_at_login", "use_default_refresh", "cost_only", "refresh_interval", "sep_top", "budget_summary"}) {
			forged := th.fixture_hidden_id(h, entry)
			if forged == 0 || forged == settings_id {return false}
			if th.fixture_perform_id(h, forged) {return false}
		}
		if th.fixture_perform_id(h, 0) || th.fixture_perform_id(h, 9999) {return false}
		after_reject := new(th.Fixture_Installed_State)
		defer free(after_reject)
		if !th.fixture_installed_state(h, after_reject) || !fixture_same_state(before, after_reject) {return false}
		if !th.fixture_perform_id(h, settings_id) {return false}
		sc := new(Scope)
		defer free(sc)
		f := Fixture_Action{action = action, user = user, next = next}
		sc.host = h
		sc.cfg.action = fixture_action
		sc.cfg.user = &f
		sc.s = pol.State{phase = .Idle, initialized = true, attached = true, route_due = true}
		do_poll(sc)
		ok := sc.report.polls == 1 && sc.report.intents == 1 && f.count == 1 && f.intent.kind == .OpenSettings && !f.intent.deferred_display
		if ok && next != nil {
			sc.cfg.next = fixture_next
			sc.accepted = Snapshot{revision = accepted_revision, tray = inp}
			sc.have_accepted = true
			sc.s.accepted = accepted_revision
			do_next(sc)
			// Whatever the app republished, the menu keeps the same four commands.
			if !th.fixture_published(pub) || !fixture_menu_shape_ok(pub, true) {return false}
		}
		return ok
	}

	// The projected menu: Dashboard, Refresh, Settings…, one budget line,
	// vendor readings, Quit. Exactly four enabled commands, no checks, no
	// edge or adjacent separators, ids unique and nonzero.
	@(private = "file")
	fixture_menu_shape_ok :: proc(s: ^th.Published_Spec, budget_line: bool) -> bool {
		shape_fail = 1
		if s.sections != 1 || s.count < 7 || s.strip1 == 0 || s.strip2 == 0 {return false}
		want := [4]string{"Dashboard", "Refresh", "Settings…", "Quit"}
		seen := 0
		for i in 0 ..< s.count {
			r := &s.rows[i]
			if r.separator {
				shape_fail = 2
				if i == 0 || i == s.count - 1 || s.rows[i - 1].separator || r.id != 0 || r.title_len != 0 || r.enabled {return false}
				continue
			}
			shape_fail = 3
			if r.id == 0 || r.checked || r.title_len == 0 {return false}
			shape_fail = 4
			for j in 0 ..< i {
				if !s.rows[j].separator && s.rows[j].id == r.id {return false}
			}
			if r.enabled {
				shape_fail = 5
				if seen >= len(want) || string(r.title[:r.title_len]) != want[seen] {return false}
				seen += 1
			}
		}
		shape_fail = 6
		first, last := &s.rows[0], &s.rows[s.count - 1]
		return seen == len(want) && string(first.title[:first.title_len]) == "Dashboard" && string(last.title[:last.title_len]) == "Quit" && (!budget_line || s.count >= 7)
	}

	// Which sub-check of fixture_menu_shape_ok rejected the last spec (0 = none).
	@(private = "file")
	shape_fail: int

	@(private = "file")
	fixture_provider :: proc(key: tm.ProviderKey, status: tm.Status) -> tm.Provider {
		return tm.Provider{
			key = key,
			status = status,
			five_hour = {present = true, used = {true, 40}, remaining = {true, 60}},
			weekly = {present = true, used = {true, 20}, remaining = {true, 80}},
			credits = {present = true, enabled = true, used = {true, 25}, balance = {true, 12}},
		}
	}

	// Real attach and republish over several contents. The recorded spec is
	// exactly what Gekko accepted; no installed-menu readback exists upstream.
	menu_publication_fixture :: proc() -> int {
		h := new(th.Host)
		defer free(h)
		if th.init(h, 11).outcome != .Ok {return stp(4)}
		defer _ = th.invalidate(h)
		inp := tm.Input{
			sample = tm.Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
			budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
			cycle = uw.Cycle{kind = .Daily},
			pie_mask = tm.BUDGET_BIT, ratio_mask = tm.BUDGET_BIT,
			show_cost = true, default_refresh = 60, login_enabled = true, approval_required = false,
			override_refresh = tm.OptU32{present = true, value = 30},
			now = uw.Instant{secs = 2_000},
		}
		if th.update(h, &inp).outcome != .Ok {return stp(5)}
		if !fixture_accessory_started {
			if si.begin_accessory() != .Ok {return stp(6)}
			fixture_accessory_started = true
		}
		if th.attach(h).outcome != .Ok {return stp(7)}
		pub := new(th.Published_Spec)
		defer free(pub)
		// No vendors: command group, budget line and Quit only.
		if !th.fixture_published(pub) {return stp(1)}
		if !fixture_menu_shape_ok(pub, true) {return stp(2000 + shape_fail)}
		if pub.count != 7 {return stp(100 + pub.count)}
		vendor_rows :: proc(s: ^th.Published_Spec) -> int {
			n := 0
			for i in 0 ..< s.count {
				if !s.rows[i].separator && !s.rows[i].enabled && s.rows[i].image2 > 0 {n += 1}
			}
			return n
		}
		if vendor_rows(pub) != 0 {return stp(3)}
		provs := [?]tm.Provider{fixture_provider(.Claude, .Ok), fixture_provider(.Codex, .Stale), fixture_provider(.Kiro, .Ok), fixture_provider(.Gemini, .Unavailable)}
		cases := [?]struct{mask: u32, providers: []tm.Provider, response: bool}{
			{tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT, provs[:], true}, // mixed periods and credits
			{u32(1 << 9), provs[:], true}, // credit row only
			{tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT, nil, true}, // unavailable data
			{0, provs[:], true}, // vendors hidden again
		}
		for c, i in cases {
			inp.menu_mask = c.mask
			inp.providers = c.providers
			inp.response_present = c.response
			inp.show_cost = i % 2 == 0 // preference changes alone must not alter the menu
			r := th.update(h, &inp)
			if r.outcome != .Ok {return stp(10 + i)}
			if !r.publication_committed {return stp(20 + i)}
			if !th.fixture_published(pub) {return stp(30 + i)}
			if !fixture_menu_shape_ok(pub, true) {return stp(4000 + 100 * shape_fail + i)}
			// Any vendor mask adds a separator, header and gauge rows; image
			// presence is not a reliable marker when data is unavailable.
			if (c.mask == 0) != (pub.count == 7) {return stp(50 + i)}
		}
		return 0
	}

	@(private = "file")
	stp :: proc(n: int) -> int {return n}

	@(test)
	installed_menu_publication_is_projected :: proc(t: ^testing.T) {
		testing.expect_value(t, menu_publication_fixture(), 0)
	}

	@(test)
	installed_state_detects_real_update :: proc(t: ^testing.T) {
		testing.expect(t, proposal_fixture(proc(intent: tm.Intent, user: rawptr) {}, nil))
	}

}
