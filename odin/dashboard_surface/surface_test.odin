#+test
package dashboard_surface

import "core:testing"

samples := [4]Sample{.Invalid, .Blur, .Reduced, .Unsupported}
pages := [2]Page{.Dashboard, .Settings}

// Independent oracle for the transition table (design.md / Verified.lean).
oracle_allowed :: proc(prev, s: Sample) -> bool {
	switch prev {
	case .Invalid:
		return s != .Invalid
	case .Blur:
		return s == .Blur || s == .Reduced
	case .Reduced:
		return s == .Reduced
	case .Unsupported:
		return s == .Unsupported
	}
	return false
}

oracle_alpha :: proc(s: Sample, p: Page) -> u8 {
	if s == .Blur {
		return 44
	}
	if s == .Reduced || s == .Unsupported {
		return 100
	}
	return 0
}

@(test)
decide_exhaustive_table :: proc(t: ^testing.T) {
	for prev in samples {
		for s in samples {
			for p in pages {
				plan := decide(State{prev}, s, p)
				want_ok := oracle_allowed(prev, s)
				testing.expectf(t, plan.ok == want_ok, "prev=%v s=%v p=%v ok=%v want=%v", prev, s, p, plan.ok, want_ok)
				testing.expect_value(t, plan.page, p)
				if want_ok {
					testing.expect_value(t, plan.next.last, s)
					testing.expect_value(t, plan.alpha_pct, oracle_alpha(s, p))
				} else {
					testing.expect_value(t, plan.next.last, prev)
					testing.expect_value(t, plan.alpha_pct, u8(0))
				}
			}
		}
	}
}

@(test)
decide_rejects_out_of_range_enums :: proc(t: ^testing.T) {
	bad_page := Page(9)
	plan := decide(State{.Blur}, .Blur, bad_page)
	testing.expect(t, !plan.ok && plan.alpha_pct == 0 && plan.next.last == .Blur, "bad page rejects unchanged")
	plan = decide(State{Sample(9)}, .Blur, .Dashboard)
	testing.expect(t, !plan.ok && plan.alpha_pct == 0, "bad previous rejects")
	plan = decide(State{.Invalid}, Sample(9), .Dashboard)
	testing.expect(t, !plan.ok && plan.alpha_pct == 0 && plan.next.last == .Invalid, "bad sample rejects")
}

@(test)
straight_guards_and_values :: proc(t: ^testing.T) {
	blur_dash := decide(State{.Invalid}, .Blur, .Dashboard)
	testing.expect_value(t, straight(blur_dash), [4]f32{0.12, 0.13, 0.16, 0.44})
	blur_set := decide(State{.Blur}, .Blur, .Settings)
	testing.expect_value(t, straight(blur_set), [4]f32{0.12, 0.13, 0.16, 0.44})
	solid := decide(State{.Blur}, .Reduced, .Dashboard)
	testing.expect_value(t, straight(solid), [4]f32{0.12, 0.13, 0.16, 1})
	rejected := decide(State{.Reduced}, .Blur, .Dashboard)
	testing.expect_value(t, straight(rejected), [4]f32{})
	testing.expect_value(t, straight(Plan{ok = true, page = .Dashboard, alpha_pct = 200}), [4]f32{})
	testing.expect_value(t, straight(Plan{ok = true, page = Page(7), alpha_pct = 100}), [4]f32{})
	// Forged accepted plans with a zero (transparent) or inconsistent alpha.
	testing.expect_value(t, straight(Plan{ok = true, next = State{.Blur}, page = .Dashboard, alpha_pct = 0}), [4]f32{})
	testing.expect_value(t, straight(Plan{ok = true, next = State{.Invalid}, page = .Dashboard, alpha_pct = 0}), [4]f32{})
	testing.expect_value(t, straight(Plan{ok = true, next = State{.Blur}, page = .Dashboard, alpha_pct = 100}), [4]f32{})
	testing.expect_value(t, straight(Plan{ok = true, next = State{Sample(9)}, page = .Dashboard, alpha_pct = 44}), [4]f32{})
}

@(test)
sticky_solid_and_fresh_reset :: proc(t: ^testing.T) {
	// Downgrade latches: Reduced stays Reduced on every later sample.
	st := State{.Invalid}
	st = decide(st, .Blur, .Dashboard).next
	plan := decide(st, .Reduced, .Settings)
	testing.expect(t, plan.ok && plan.alpha_pct == 100, "blur downgrades to reduced")
	st = plan.next
	for s in samples {
		p := decide(st, s, .Dashboard)
		if s == .Reduced {
			testing.expect(t, p.ok && p.next.last == .Reduced, "reduced repeats")
		} else {
			testing.expect(t, !p.ok && p.next.last == .Reduced, "reduced never leaves its cause")
		}
	}
	// Fresh open reset permits Blur again, and repetition is idempotent.
	fresh := decide(State{}, .Blur, .Settings)
	testing.expect(t, fresh.ok && fresh.alpha_pct == 44, "fresh attempt accepts blur")
	again := decide(fresh.next, .Blur, .Dashboard)
	testing.expect(t, again.ok && again.next == fresh.next && again.alpha_pct == 44, "blur repetition idempotent")
}
