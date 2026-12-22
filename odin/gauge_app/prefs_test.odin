#+test
package gauge_app

import "core:testing"

prefs_sample :: proc() -> Settings {
	s := default_settings(SRC_CLAUDE_BIT | SRC_CODEX_BIT)
	s.show_cost, s.cycle, s.refresh_secs = false, .Weekly, 3600
	s.has_budget, s.budget_cents = true, 99_999_999
	return s
}

@(test)
prefs_roundtrip_and_exact_bytes :: proc(t: ^testing.T) {
	buf, err := encode_prefs(prefs_sample())
	testing.expect_value(t, err, Prefs_Error.None)
	testing.expect_value(t, buf, [PREFS_LEN]u8{1, 0, 1, 3, 0x10, 0x0e, 0xff, 0xe0, 0xf5, 0x05})
	s := default_settings(SRC_AGY_BIT)
	testing.expect_value(t, decode_prefs(buf[:], &s), Prefs_Error.None)
	want := prefs_sample()
	testing.expect_value(t, s.show_cost, want.show_cost)
	testing.expect_value(t, s.cycle, want.cycle)
	testing.expect_value(t, s.enabled_mask, want.enabled_mask)
	testing.expect_value(t, s.refresh_secs, want.refresh_secs)
	testing.expect_value(t, s.budget_cents, want.budget_cents)
	testing.expect(t, s.has_budget)
}

@(test)
prefs_reject_malformed_as_a_unit :: proc(t: ^testing.T) {
	good, _ := encode_prefs(prefs_sample())
	bad := [?]struct{at: int, v: u8, e: Prefs_Error}{
		{0, 2, .Version}, {1, 2, .Show_Cost}, {2, 2, .Cycle}, {3, 0, .Sources}, {3, 8, .Sources},
		{4, 0xff, .Refresh}, {5, 0x0f, .Refresh}, {9, 0x06, .Budget},
	}
	for b in bad {
		rec := good
		rec[b.at] = b.v // 4 and 5 give 3839 and 3856 seconds; 9 exceeds the cap
		before := default_settings(SRC_CLAUDE_BIT)
		s := before
		testing.expect_value(t, decode_prefs(rec[:], &s), b.e)
		testing.expect_value(t, s, before) // no partial commit
	}
	s := default_settings(SRC_CLAUDE_BIT)
	testing.expect_value(t, decode_prefs(good[:9], &s), Prefs_Error.Length)
	testing.expect_value(t, decode_prefs(nil, &s), Prefs_Error.Length)
	zero := good
	zero[4], zero[5] = 0, 0
	testing.expect_value(t, decode_prefs(zero[:], &s), Prefs_Error.Refresh)
	over := good
	over[6], over[7], over[8], over[9] = 0x00, 0xe1, 0xf5, 0x05 // 100_000_000
	testing.expect_value(t, decode_prefs(over[:], &s), Prefs_Error.Budget)
	absent := prefs_sample()
	absent.has_budget, absent.budget_cents = false, 0
	rec, e := encode_prefs(absent)
	testing.expect_value(t, e, Prefs_Error.None)
	testing.expect_value(t, [4]u8{rec[6], rec[7], rec[8], rec[9]}, [4]u8{})
}

@(test)
prefs_encode_rejects_invalid_settings :: proc(t: ^testing.T) {
	s := prefs_sample()
	s.refresh_secs = 0
	_, e := encode_prefs(s)
	testing.expect_value(t, e, Prefs_Error.Refresh)
	s = prefs_sample()
	s.enabled_mask = 0
	_, e = encode_prefs(s)
	testing.expect_value(t, e, Prefs_Error.Sources)
	s = prefs_sample()
	s.budget_cents = 100_000_000
	_, e = encode_prefs(s)
	testing.expect_value(t, e, Prefs_Error.Budget)
	s = prefs_sample()
	s.has_budget, s.budget_cents = false, 5
	_, e = encode_prefs(s)
	testing.expect_value(t, e, Prefs_Error.Budget)
}

@(test)
prefs_live_overlays_only_supplied_overrides :: proc(t: ^testing.T) {
	saved := prefs_sample()
	saved.enabled_mask = SRC_CODEX_BIT | SRC_AGY_BIT
	configured := SRC_CLAUDE_BIT | SRC_CODEX_BIT
	none := live_from_saved(saved, configured, {})
	testing.expect_value(t, none.refresh_secs, u32(3600))
	testing.expect_value(t, none.budget_cents, u64(99_999_999))
	testing.expect_value(t, none.enabled_mask, SRC_CODEX_BIT) // intersection
	testing.expect_value(t, saved.enabled_mask, SRC_CODEX_BIT | SRC_AGY_BIT) // saved intact
	// An explicit --refresh 60 is an override even though it equals the default.
	r := live_from_saved(saved, configured, {has_refresh = true, refresh_secs = 60})
	testing.expect_value(t, r.refresh_secs, u32(60))
	testing.expect_value(t, r.budget_cents, u64(99_999_999))
	b := live_from_saved(saved, configured, {has_budget = true, budget_cents = 1})
	testing.expect_value(t, b.refresh_secs, u32(3600))
	testing.expect_value(t, b.budget_cents, u64(1))
	both := live_from_saved(saved, configured, {true, 5, true, 7})
	testing.expect(t, both.refresh_secs == 5 && both.budget_cents == 7)
	// Empty intersection falls back to every configured source.
	saved.enabled_mask = SRC_AGY_BIT
	testing.expect_value(t, live_from_saved(saved, configured, {}).enabled_mask, configured)
}

// ---- executable replay with mutation controls -------------------------------

Op :: enum u8 { Edit_Refresh, Edit_Budget, Apply, Apply_Fail, Discard, Restart }
Mutation :: enum u8 { None, Leak_Override, Publish_Failed, Restore_Discarded }

// Observations compared after every step.
Obs :: struct {
	disk: [PREFS_LEN]u8,
	live_refresh: u32,
	live_budget: u64,
	touch_refresh, touch_budget: bool,
}

// Production-backed run: saved/live via live_from_saved, apply_patch and the
// record codec. `mut` perturbs the driver to prove the oracle rejects it.
replay_production :: proc(ops: []Op, mut: Mutation, out: []Obs) {
	configured := SRC_CLAUDE_BIT | SRC_CODEX_BIT
	override := Overrides{has_refresh = true, refresh_secs = 30}
	saved := default_settings(configured)
	live := live_from_saved(saved, configured, override)
	draft: Patch
	for op, i in ops {
		switch op {
		case .Edit_Refresh: draft.refresh_set, draft.refresh_secs = true, 120
		case .Edit_Budget: draft.budget_set, draft.budget_cents = true, 500
		case .Apply:
			next := saved
			_, ok := apply_patch(&next, draft, configured)
			if ok {
				if mut == .Leak_Override { next.refresh_secs = live.refresh_secs }
				saved = next
				_, _ = apply_patch(&live, draft, configured)
				draft = {}
			}
		case .Apply_Fail:
			if mut == .Publish_Failed { _, _ = apply_patch(&live, draft, configured) }
		case .Discard:
			if mut != .Restore_Discarded { draft = {} }
		case .Restart:
			live = live_from_saved(saved, configured, override)
			draft = {}
		}
		rec, _ := encode_prefs(saved)
		out[i] = {rec, live.refresh_secs, live.budget_cents, draft.refresh_set, draft.budget_set}
	}
}

// Independent oracle in plain integers; does not call production helpers.
replay_oracle :: proc(ops: []Op, out: []Obs) {
	disk_r, disk_b, live_r, live_b := u32(60), u64(0), u32(30), u64(0)
	tr, tb := false, false
	for op, i in ops {
		switch op {
		case .Edit_Refresh: tr = true
		case .Edit_Budget: tb = true
		case .Apply:
			if tr { disk_r, live_r = 120, 120 }
			if tb { disk_b, live_b = 500, 500 }
			tr, tb = false, false
		case .Apply_Fail:
		case .Discard: tr, tb = false, false
		case .Restart: live_r, live_b, tr, tb = 30, disk_b, false, false
		}
		rec := [PREFS_LEN]u8{1, 1, 0, 3, u8(disk_r), u8(disk_r >> 8), u8(disk_b), u8(disk_b >> 8), 0, 0}
		out[i] = {rec, live_r, live_b, tr, tb}
	}
}

REPLAY_OPS := [?]Op{.Edit_Budget, .Apply_Fail, .Discard, .Edit_Refresh, .Apply_Fail, .Apply, .Edit_Budget, .Discard, .Restart, .Edit_Budget, .Apply}

@(test)
prefs_replay_matches_independent_oracle :: proc(t: ^testing.T) {
	got, want: [len(REPLAY_OPS)]Obs
	replay_production(REPLAY_OPS[:], .None, got[:])
	replay_oracle(REPLAY_OPS[:], want[:])
	for i in 0 ..< len(REPLAY_OPS) { testing.expect_value(t, got[i], want[i]) }
	seen: [Op]bool
	for op in REPLAY_OPS { seen[op] = true }
	for covered in seen { testing.expect(t, covered, "every replay operation must be covered") }
}

@(test)
prefs_replay_rejects_mutations :: proc(t: ^testing.T) {
	want: [len(REPLAY_OPS)]Obs
	replay_oracle(REPLAY_OPS[:], want[:])
	for m in ([?]Mutation{.Leak_Override, .Publish_Failed, .Restore_Discarded}) {
		got: [len(REPLAY_OPS)]Obs
		replay_production(REPLAY_OPS[:], m, got[:])
		diverged := false
		for i in 0 ..< len(REPLAY_OPS) { if got[i] != want[i] { diverged = true } }
		testing.expectf(t, diverged, "mutation %v must be detected", m)
	}
}

@(test)
enable_newly_configured_cases :: proc(t: ^testing.T) {
	s := Settings{enabled_mask = SRC_CLAUDE_BIT, refresh_secs = 60}
	// Codex was configured but disabled and stays off; Agy is newly added.
	r := enable_newly_configured(s, SRC_CLAUDE_BIT | SRC_CODEX_BIT, SRC_CLAUDE_BIT | SRC_CODEX_BIT | SRC_AGY_BIT)
	testing.expect_value(t, r.enabled_mask, SRC_CLAUDE_BIT | SRC_AGY_BIT)
	r = enable_newly_configured(s, SRC_CLAUDE_BIT, SRC_CLAUDE_BIT | SRC_CODEX_BIT)
	testing.expect_value(t, r.enabled_mask, SRC_CLAUDE_BIT | SRC_CODEX_BIT)
	// Removing a kind changes nothing.
	r = enable_newly_configured(s, SRC_CLAUDE_BIT | SRC_CODEX_BIT, SRC_CLAUDE_BIT)
	testing.expect_value(t, r.enabled_mask, SRC_CLAUDE_BIT)
	// Other fields are preserved and the 10-byte wire format is unchanged.
	s.show_cost, s.has_budget, s.budget_cents = true, true, 4200
	r = enable_newly_configured(s, SRC_CLAUDE_BIT, SRC_ALL_BITS)
	testing.expect(t, r.show_cost && r.has_budget && r.budget_cents == 4200 && r.refresh_secs == 60)
	buf, err := encode_prefs(r)
	testing.expect(t, err == .None && len(buf) == 10 && PREFS_LEN == 10 && PREFS_VERSION == 1)
	back: Settings
	testing.expect(t, decode_prefs(buf[:], &back) == .None && back.enabled_mask == SRC_ALL_BITS)
}

@(test)
panel_reopen_preserves_unapplied_draft :: proc(t: ^testing.T) {
	p: Panel_State
	s := Settings{refresh_secs = 60, enabled_mask = SRC_CLAUDE_BIT}
	testing.expect(t, panel_open_or_refresh(&p, s))
	p.interval_len = 2
	p.interval_text[0], p.interval_text[1] = '9', '0'
	p.interval_edited = true
	testing.expect(t, !panel_open_or_refresh(&p, s))
	testing.expect(t, p.active && p.interval_edited && panel_interval_text(&p) == "90")
}
