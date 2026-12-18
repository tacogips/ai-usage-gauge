#+test
#+build darwin
package resident_app

// S1 resident-host failure paths, headless: the production h_init seed
// and h_draw decision (seed_surface / draw_plan, called by h_init and
// h_draw with the live sampled appearance) must reject invalid and
// impossible transitions without mutating the attempt's surface state.
// h_draw maps exactly these rejected plans to .Paint/.Draw/.Bad_Input
// before any submission (dashboard.odin h_draw).

import "core:testing"
import dsurf "../dashboard_surface"
import win "gekko:window"

surface_policy_blur_appearance :: proc() -> win.Appearance {
	return win.Appearance{valid = true, surface = .Blurred, transparent_titlebar = true, fallback = .None}
}

@(test)
surface_init_rejects_invalid_appearance :: proc(t: ^testing.T) {
	a: Attempt
	// Unverified zero tuple: h_init must refuse the attempt.
	testing.expect(t, !seed_surface(&a, win.Appearance{}))
	testing.expect_value(t, a.surface_state, dsurf.State{})
	// Transparent surface is outside the resident whitelist.
	bad := win.Appearance{valid = true, surface = .Transparent, transparent_titlebar = true, fallback = .None}
	testing.expect(t, !seed_surface(&a, bad))
	testing.expect_value(t, a.surface_state, dsurf.State{})
	// Blurred without the transparent title bar is outside the whitelist.
	bad2 := win.Appearance{valid = true, surface = .Blurred, transparent_titlebar = false, fallback = .None}
	testing.expect(t, !seed_surface(&a, bad2))
	testing.expect_value(t, a.surface_state, dsurf.State{})
	// The real blurred row seeds the state.
	testing.expect(t, seed_surface(&a, surface_policy_blur_appearance()))
	testing.expect_value(t, a.surface_state.last, dsurf.Sample.Blur)
}

@(test)
surface_draw_rejects_invalid_without_mutating_state :: proc(t: ^testing.T) {
	a: Attempt
	testing.expect(t, seed_surface(&a, surface_policy_blur_appearance()))
	before := a.surface_state
	// Invalid sample: rejected plan (h_draw fails it .Paint/.Draw/.Bad_Input).
	plan := draw_plan(&a, win.Appearance{}, .Dashboard)
	testing.expect(t, !plan.ok && plan.alpha_pct == 0)
	testing.expect_value(t, a.surface_state, before)
	// Impossible transition (Blur latched, Unsupported sampled): rejected.
	unsup := win.Appearance{valid = true, surface = .Opaque, transparent_titlebar = false, fallback = .Unsupported_Material}
	plan2 := draw_plan(&a, unsup, .Settings)
	testing.expect(t, !plan2.ok && plan2.alpha_pct == 0)
	testing.expect_value(t, a.surface_state, before)
	// A permitted downgrade still decides and straight-alpha submits.
	reduced := win.Appearance{valid = true, surface = .Opaque, transparent_titlebar = false, fallback = .Reduced_Transparency}
	plan3 := draw_plan(&a, reduced, .Dashboard)
	testing.expect(t, plan3.ok && plan3.alpha_pct == 100)
	testing.expect_value(t, a.surface_state, before) // decide is pure; h_draw publishes only after success
}
