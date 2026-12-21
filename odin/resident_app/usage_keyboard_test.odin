#+test
#+build darwin
package resident_app

import "core:testing"
import win "gekko:window"
import ds "../dashboard_scene"
import tm "../tray_model"

@(test)
draft_physical_tab_is_queued :: proc(t: ^testing.T) {
 sc: Scope
 w: win.Window
 a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
 a.host.user = &a
 sc.attempt = &a
 sc.s.phase = .Live
 sc.s.outstanding = 1
 a.panel = Settings_Panel{active = true, focus = .Budget}
 a.settings_w, a.settings_h, a.settings_scale = 300, 300, 1
 a.settings_submitted_w, a.settings_submitted_h = 300, 300
 a.settings_submitted_panel = a.panel
 a.settings_visible = true
 h := attempt_hooks()
 _ = h.key(&w, &a.host, {kind = .Down, key_code = VK_TAB})
 if testing.expect_value(t, a.mb.panel_key_count, u8(1)) {
  testing.expect(t, a.mb.panel_keys[0].kind == .Tab && a.mb.panel_keys[0].submitted_draft_focus == .Budget)
 }
}

@(test)
usage_keyboard_navigation :: proc(t: ^testing.T) {
	sc: Scope
	w: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
	a.host.user = &a
	a.panel.active = true
	a.panel.usage_open = true
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	h := attempt_hooks()
	// A key cannot enter the mailbox until a frame has been submitted.
	testing.expect(t, h.key(&w, &a.host, {kind = .Down, key_code = VK_TAB}))
	testing.expect_value(t, a.mb.panel_key_count, u8(0))
	a.settings_w, a.settings_h, a.settings_scale = 300, 300, 1
	a.settings_submitted_w, a.settings_submitted_h = 300, 300
	a.settings_submitted_panel = a.panel
	a.settings_visible = true
	_ = h.key(&w, &a.host, {kind = .Down, key_code = VK_TAB})
	_ = h.key(&w, &a.host, {kind = .Down, key_code = VK_TAB})
	_ = h.key(&w, &a.host, {kind = .Down, key_code = VK_SPACE})
	testing.expect_value(t, a.mb.panel_key_count, u8(2))
	testing.expect_value(t, a.mb.panel_keys[0].usage_id, u8(1))
	testing.expect_value(t, a.mb.panel_keys[1].usage_id, u8(2))
	// A queued navigation must not activate an unpainted focus.
	a.mb.panel_key_count = 0
	_ = h.key(&w, &a.host, {kind = .Down, key_code = VK_TAB})
	_ = h.key(&w, &a.host, {kind = .Down, key_code = VK_SPACE})
	testing.expect_value(t, a.mb.panel_key_count, u8(1))
	testing.expect_value(t, a.mb.panel_keys[0].usage_id, u8(1))
	// The two budget controls precede All and None in the painted grid.
	a.mb.panel_key_count = 0
	a.settings_submitted_panel.usage_focus = USAGE_BUDGET_ICON
	for _ in 0..<5 { _ = h.key(&w, &a.host, {kind = .Down, key_code = VK_TAB}) }
	for id, i in ([5]u8{USAGE_BUDGET_PERCENT, USAGE_ALL, USAGE_NONE, USAGE_BACK, USAGE_TAB}) {
		testing.expect_value(t, a.mb.panel_keys[i].usage_id, id)
	}
}

@(test)
budget_submitted_pointer_and_keyboard :: proc(t: ^testing.T) {
	for size in ([2][2]f64{{300, 300}, {960, 720}}) {
		for scale in ([2]f64{1, 2}) {
			width, height := size[0], size[1]
			sc: Scope
			window: win.Window
			a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &window}
			a.host.user = &a
			sc.attempt = &a
			sc.s.phase = .Live
			sc.s.outstanding = 1
			a.panel = Settings_Panel{active = true, usage_open = true}
			a.settings_w, a.settings_h, a.settings_scale = width, height, scale
			h := attempt_hooks()
			r0 := usage_bounds(USAGE_BUDGET_ICON, width, height)
			x0, y0 := f64(r0.left+r0.width/2), f64(r0.top+r0.height/2)
			testing.expect(t, !settings_submitted(&a))
			h.pointer(&window, &a.host, {kind = .Down, x = x0, y = y0})
			h.pointer(&window, &a.host, {kind = .Up, x = x0, y = y0})
			testing.expect_value(t, a.mb.panel_key_count, u8(0))
			// A candidate that has not reached the GPU submission counter cannot
			// make its controls interactive.
			a.settings_candidate = Settings_Submission{sequence = 1, panel = a.panel, width = width, height = height, scale = scale, geometry = a.settings_geometry, attempt = a.serial}
			testing.expect(t, !settings_submitted(&a))
			for id in ([3]u8{USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT, 3}) {
				r := usage_bounds(id, width, height)
				x, y := f64(r.left+r.width/2), f64(r.top+r.height/2)
				h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
				h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
				testing.expect_value(t, a.mb.panel_key_count, u8(0))
			}
			a.settings_candidate = {}
			a.settings_submitted_panel = a.panel
			a.settings_submitted_w, a.settings_submitted_h = width, height
			a.settings_w, a.settings_h, a.settings_scale = width, height, scale
			a.settings_visible = true
			for id in ([4]u8{USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT, 2, 3}) {
				r := usage_bounds(id, width, height)
				x, y := f64(r.left+r.width/2), f64(r.top+r.height/2)
				h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
				testing.expect_value(t, a.mb.panel_key_count, u8(0))
				h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
				testing.expect_value(t, a.mb.panel_key_count, u8(1))
				testing.expect_value(t, a.mb.panel_keys[0].usage_id, id)
				a.mb.panel_key_count = 0
			}
			r := usage_bounds(USAGE_BUDGET_ICON, width, height)
			x, y := f64(r.left+r.width/2), f64(r.top+r.height/2)
			h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
			h.pointer(&window, &a.host, {kind = .Up, x = 0, y = 0})
			testing.expect_value(t, a.mb.panel_key_count, u8(0))
			a.settings_visible = false
			h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
			h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
			testing.expect_value(t, a.mb.panel_key_count, u8(0))
			a.settings_visible = true
			a.settings_submitted_panel.usage[1] = tm.BUDGET_BIT
			h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
			h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
			testing.expect_value(t, a.mb.panel_key_count, u8(0))
			controls, n := budget_accessibility_controls(&a.settings_submitted_panel, width, height)
			testing.expect_value(t, n, 2)
			testing.expect(t, controls[0].checked && !controls[0].enabled)
			a.settings_submitted_panel.usage_focus = USAGE_BUDGET_ICON
			_ = h.key(&window, &a.host, {kind = .Down, key_code = VK_SPACE})
			testing.expect_value(t, a.mb.panel_key_count, u8(0))
			a.settings_submitted_panel.usage_focus = USAGE_NONE
			_ = h.key(&window, &a.host, {kind = .Down, key_code = VK_TAB})
			testing.expect_value(t, a.mb.panel_key_count, u8(1))
			testing.expect_value(t, a.mb.panel_keys[0].usage_id, u8(USAGE_BACK))
			a.mb.panel_key_count = 0
			_, claude, _ := usage_cell(3)
			a.settings_submitted_panel.usage[1] = claude
			r = usage_bounds(3, width, height)
			x, y = f64(r.left+r.width/2), f64(r.top+r.height/2)
			h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
			h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
			testing.expect_value(t, a.mb.panel_key_count, u8(0))
		}
		}
}

@(test)
usage_failed_settings_frame_rejects_pointer :: proc(t: ^testing.T) {
	sc: Scope
	window: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &window}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	a.panel = Settings_Panel{active = true, usage_open = true}
	a.settings_w, a.settings_h, a.settings_scale = 300, 300, 1
	window.appearance = surface_policy_blur_appearance()
	testing.expect(t, seed_surface(&a, window.appearance))
	testing.expect(t, !h_draw(&a.host, &window, win.Frame{}))
	testing.expect_value(t, a.settings_candidate.sequence, 0)
	testing.expect(t, !settings_submitted(&a))
	h := attempt_hooks()
	for id in ([3]u8{USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT, 3}) {
		r := usage_bounds(id, 300, 300)
		x, y := f64(r.left+r.width/2), f64(r.top+r.height/2)
		h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
		h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
		testing.expect_value(t, a.mb.panel_key_count, u8(0))
	}
}

@(test)
usage_resize_discards_unsubmitted_candidate :: proc(t: ^testing.T) {
	sc: Scope
	window: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &window}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	a.panel = Settings_Panel{active = true, usage_open = true}
	a.settings_w, a.settings_h, a.settings_scale = 300, 300, 1
	a.settings_candidate = Settings_Submission{sequence = 1, panel = a.panel, width = 300, height = 300, scale = 1, attempt = a.serial}
	h := attempt_hooks()
	h.resize(&window, &a.host, win.Metrics{width = 960, height = 720, scale = 1, pixel_w = 960, pixel_h = 720})
	testing.expect_value(t, a.settings_candidate.sequence, 0)
	testing.expect(t, !settings_submitted(&a))
	for id in ([3]u8{USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT, 3}) {
		r := usage_bounds(id, 960, 720)
		x, y := f64(r.left+r.width/2), f64(r.top+r.height/2)
		h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
		h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
		testing.expect_value(t, a.mb.panel_key_count, u8(0))
	}
}

usage_journey_draw :: proc(w: ^win.Window, user: rawptr, frame: win.Frame) -> bool {
	a := (^Attempt)(user)
	a.settings_candidate = Settings_Submission{sequence = frame.sequence, panel = a.panel, width = a.settings_w, height = a.settings_h, scale = a.settings_scale, geometry = a.settings_geometry, attempt = a.serial}
	return true
}

@(test)
usage_promoted_icon_journey :: proc(t: ^testing.T) {
	fake: win.Fake
	win.fake_init(&fake)
	defer win.fake_destroy(&fake)
	fake.metrics = win.Metrics{width = 300, height = 300, scale = 1, pixel_w = 300, pixel_h = 300}
	window: win.Window
	sc: Scope
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &window}
	if !testing.expect_value(t, ds.init_resident(&a.sc, 300, 300, 1), ds.Error.None) { return }
	defer ds.destroy(&a.sc)
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	a.panel = Settings_Panel{active = true, usage_open = true}
	a.settings_w, a.settings_h, a.settings_scale = 300, 300, 1
	config := win.Config{title = "test", width = 300, height = 300, backend = &fake.b}
	if !testing.expect(t, win.window_begin(&window, config, win.Hooks{draw = usage_journey_draw}, &a, &fake.b)) { return }
	for window.acquired != win.SLOTS_ALL && win.window_acquire_next(&window) {}
	if !testing.expect(t, win.window_enter_init(&window)) { return }
	defer {
		win.window_request_close(&window)
		win.window_unwind_begin(&window)
		_ = win.window_cleanup(&window)
	}
	testing.expect_value(t, win.window_frame_cycle(&window), win.Frame_Outcome.Submitted)
	testing.expect(t, settings_submitted(&a))
	h := attempt_hooks()
	for id in ([3]u8{3, USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT}) {
		r := usage_bounds(id, 300, 300)
		x, y := f64(r.left+r.width/2), f64(r.top+r.height/2)
		h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
		h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
		testing.expect_value(t, a.mb.panel_key_count, u8(1))
		testing.expect_value(t, a.mb.panel_keys[0].usage_id, id)
		a.mb.panel_key_count = 0
	}
	// A newly submitted panel with only Claude's icon selected locks it.
	_, claude, _ := usage_cell(3)
	a.panel.usage[1] = claude
	win.request_display(&window)
	testing.expect_value(t, win.window_frame_cycle(&window), win.Frame_Outcome.Submitted)
	testing.expect(t, settings_submitted(&a))
	r := usage_bounds(3, 300, 300)
	x, y := f64(r.left+r.width/2), f64(r.top+r.height/2)
	h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
	h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
	testing.expect_value(t, a.mb.panel_key_count, u8(0))
	// A resize invalidates the previously submitted geometry.
	h.resize(&window, &a.host, win.Metrics{width = 960, height = 720, scale = 1, pixel_w = 960, pixel_h = 720})
	testing.expect(t, !settings_submitted(&a))
	r = usage_bounds(USAGE_BUDGET_ICON, 960, 720)
	x, y = f64(r.left+r.width/2), f64(r.top+r.height/2)
	h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
	h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
	testing.expect_value(t, a.mb.panel_key_count, u8(0))

	// Once the resized frame is submitted, its new targets become live.
	fake.metrics = win.Metrics{width = 960, height = 720, scale = 1, pixel_w = 960, pixel_h = 720}
	win.request_display(&window)
	testing.expect_value(t, win.window_frame_cycle(&window), win.Frame_Outcome.Submitted)
	testing.expect(t, settings_submitted(&a))
	h.pointer(&window, &a.host, {kind = .Down, x = x, y = y})
	h.pointer(&window, &a.host, {kind = .Up, x = x, y = y})
	testing.expect_value(t, a.mb.panel_key_count, u8(1))
	testing.expect_value(t, a.mb.panel_keys[0].usage_id, USAGE_BUDGET_ICON)
}

@(test)
usage_back_keyboard :: proc(t: ^testing.T) {
 sc: Scope
 w: win.Window
 a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
 a.host.user = &a
 sc.attempt = &a
 sc.s.phase = .Live
 sc.s.outstanding = 1
 a.panel = Settings_Panel{active = true, usage_open = true}
 a.settings_w, a.settings_h, a.settings_scale = 300, 300, 1
 a.settings_submitted_w, a.settings_submitted_h = 300, 300
 a.settings_submitted_panel = a.panel
 a.settings_submitted_panel.usage_focus = USAGE_TAB
 a.settings_visible = true
 h := attempt_hooks()
 _ = h.key(&w, &a.host, {kind = .Down, key_code = VK_TAB, modifiers = {.Shift}})
 testing.expect_value(t, a.mb.panel_keys[0].usage_id, u8(USAGE_BACK))
 _ = h.key(&w, &a.host, {kind = .Down, key_code = VK_SPACE})
 testing.expect_value(t, a.mb.panel_key_count, u8(1))
 a.mb.panel_key_count = 0
 a.settings_submitted_panel.usage_focus = USAGE_BACK
 for code in ([2]u16{VK_SPACE, VK_RETURN}) {
  _ = h.key(&w, &a.host, {kind = .Down, key_code = code})
  testing.expect_value(t, a.mb.panel_keys[0].usage_id, u8(USAGE_BACK))
  testing.expect_value(t, a.mb.panel_keys[0].submitted_focus, u8(USAGE_BACK))
  a.mb.panel_key_count = 0
 }
}
