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
import gp "gekko:scene_paint"
import ui "gekko:ui"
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

// h_draw itself (not only draw_plan): an invalid live sample fails the
// draw as .Paint/.Draw/.Bad_Input before submission, records the first
// fault, and never publishes state or a draw count. A zeroed gekko
// window publishes the invalid appearance, so no native window is needed.
@(test)
surface_h_draw_invalid_faults_without_publishing :: proc(t: ^testing.T) {
	sc: Scope
	a: Attempt
	a.scope = &sc
	sc.attempt = &a
	a.host.user = &a
	sc.s.phase = .Live
	sc.s.outstanding = a.serial
	testing.expect(t, seed_surface(&a, surface_policy_blur_appearance()))
	before := a.surface_state
	w: win.Window
	a.win = &w
	testing.expect(t, !h_draw(&a.host, &w, win.Frame{}))
	testing.expect(t, a.mb.fault && a.mb.fault_code == .Paint && a.mb.fault_stage == .Draw)
	testing.expect_value(t, a.mb.fault_paint, gp.Error.Bad_Input)
	testing.expect_value(t, a.surface_state, before)
	testing.expect_value(t, a.mb.draws, u64(0))
	// First error preserved against a distinct second fault: with a
	// valid Blur sample and an active ready settings page whose
	// generation is exhausted, an ungated draw would fault .Capacity
	// via draw_settings_page; the fault gate must refuse it at once so
	// the recorded .Bad_Input survives unchanged.
	w.appearance = surface_policy_blur_appearance()
	a.panel_present = true
	a.panel.active = true
	a.settings_ready = true
	a.settings_win_ready = true
	a.settings_gen = max(u64)
	testing.expect(t, !h_draw(&a.host, &w, win.Frame{}))
	testing.expect(t, a.mb.fault_code == .Paint && a.mb.fault_stage == .Draw)
	testing.expect_value(t, a.mb.fault_paint, gp.Error.Bad_Input)
	a.panel_present = false
	a.panel.active = false
	a.settings_ready = false
	a.settings_win_ready = false
	a.settings_gen = 0
	// Stray nil-window callbacks are refused before any dereference.
	testing.expect(t, !h_draw(&a.host, nil, win.Frame{}))
	h_close(&a.host, nil, .Requested)
	testing.expect_value(t, a.mb.close_calls, u64(0))
}

// Settings page failure in h_draw: an active panel without a ready
// settings painter fails .Paint/.Draw/.Bad_Input with no publication.
@(test)
surface_h_draw_settings_not_ready_faults :: proc(t: ^testing.T) {
	sc: Scope
	a: Attempt
	a.scope = &sc
	sc.attempt = &a
	a.host.user = &a
	sc.s.phase = .Live
	sc.s.outstanding = a.serial
	testing.expect(t, seed_surface(&a, surface_policy_blur_appearance()))
	before := a.surface_state
	w: win.Window
	w.appearance = surface_policy_blur_appearance()
	a.win = &w
	a.panel_present = true
	a.panel.active = true
	a.settings_ready = false
	testing.expect(t, !h_draw(&a.host, &w, win.Frame{}))
	testing.expect(t, a.mb.fault && a.mb.fault_code == .Paint && a.mb.fault_stage == .Draw)
	testing.expect_value(t, a.mb.fault_paint, gp.Error.Bad_Input)
	testing.expect_value(t, a.surface_state, before)
	testing.expect_value(t, a.mb.draws, u64(0))
}

// draw_settings_page generation exhaustion and recommit failure.
@(test)
surface_settings_page_exhaustion_and_recommit :: proc(t: ^testing.T) {
	a: Attempt
	frame := win.Frame{metrics = win.Metrics{width = 960, height = 720, scale = 1, pixel_w = 960, pixel_h = 720}}
	clear := dsurf.straight(dsurf.decide(dsurf.State{}, .Blur, .Settings))
	// Exhausted generation: refused before readiness or recommit.
	a.settings_gen = max(u64)
	testing.expect_value(t, draw_settings_page(&a, frame, clear), gp.Error.Capacity)
	// Not ready: bad input.
	a.settings_gen = 0
	testing.expect_value(t, draw_settings_page(&a, frame, clear), gp.Error.Bad_Input)
	// Ready flag set but the settings window is closed: the recommit at
	// the new metrics fails as bad input, generation not consumed.
	ui.window_init(&a.settings_win, context.allocator)
	ui.window_close(&a.settings_win)
	a.settings_win_ready = true
	testing.expect_value(t, draw_settings_page(&a, frame, clear), gp.Error.Bad_Input)
	testing.expect_value(t, a.settings_gen, u64(0))
}
