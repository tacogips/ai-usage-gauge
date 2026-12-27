#+test
#+build darwin
package resident_app

import "core:testing"
import win "gekko:window"
import ds "../dashboard_scene"
import pol "policy"
import tm "../tray_model"
import th "../tray_host"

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
 a.settings_w, a.settings_h, a.settings_scale = 300, 320, 1
 a.settings_submitted_w, a.settings_submitted_h = 300, 320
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
	a.settings_w, a.settings_h, a.settings_scale = 300, 320, 1
	a.settings_submitted_w, a.settings_submitted_h = 300, 320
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
	for _ in 0..<8 { _ = h.key(&w, &a.host, {kind = .Down, key_code = VK_TAB}) }
	for id, i in ([8]u8{USAGE_BUDGET_PERCENT, USAGE_ALL, USAGE_NONE, SYSTEM_CPU_MENU, SYSTEM_CPU_ICON, SYSTEM_CPU_VALUE, USAGE_BACK, USAGE_TAB}) {
		testing.expect_value(t, a.mb.panel_keys[i].usage_id, id)
	}
}

@(test)
budget_submitted_pointer_and_keyboard :: proc(t: ^testing.T) {
	for size in ([2][2]f64{{300, 320}, {960, 720}}) {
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
			testing.expect_value(t, a.mb.panel_keys[0].usage_id, u8(SYSTEM_CPU_MENU))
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
	a.settings_w, a.settings_h, a.settings_scale = 300, 320, 1
	window.appearance = surface_policy_blur_appearance()
	testing.expect(t, seed_surface(&a, window.appearance))
	testing.expect(t, !h_draw(&a.host, &window, win.Frame{}))
	testing.expect_value(t, a.settings_candidate.sequence, 0)
	testing.expect(t, !settings_submitted(&a))
	h := attempt_hooks()
	for id in ([3]u8{USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT, 3}) {
		r := usage_bounds(id, 300, 320)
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
	a.settings_w, a.settings_h, a.settings_scale = 300, 320, 1
	a.settings_candidate = Settings_Submission{sequence = 1, panel = a.panel, width = 300, height = 320, scale = 1, attempt = a.serial}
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
	fake.metrics = win.Metrics{width = 300, height = 320, scale = 1, pixel_w = 300, pixel_h = 320}
	window: win.Window
	sc: Scope
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &window}
	if !testing.expect_value(t, ds.init_resident(&a.sc, 300, 320, 1), ds.Error.None) { return }
	defer ds.destroy(&a.sc)
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	a.panel = Settings_Panel{active = true, usage_open = true}
	a.settings_w, a.settings_h, a.settings_scale = 300, 320, 1
	config := win.Config{title = "test", width = 300, height = 320, backend = &fake.b}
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
		r := usage_bounds(id, 300, 320)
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
	r := usage_bounds(3, 300, 320)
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
 a.settings_w, a.settings_h, a.settings_scale = 300, 320, 1
 a.settings_submitted_w, a.settings_submitted_h = 300, 320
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

@(test)
focus_loss_clears_presses_and_always_reaches_the_scene :: proc(t: ^testing.T) {
	sc: Scope
	w: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	if !testing.expect_value(t, ds.init_resident(&a.sc, 960, 720, 1), ds.Error.None) {return}
	defer ds.destroy(&a.sc)
	a.scene_ready = true
	a.panel = Settings_Panel{active = true}
	a.usage_pressed, a.settings_pressed, a.tool_pressed = 3, .Apply, .Settings
	h := attempt_hooks()
	h.focus(&w, &a.host, false)
	testing.expect_value(t, a.usage_pressed, u8(0))
	testing.expect_value(t, a.settings_pressed, Panel_Target.None)
	testing.expect_value(t, a.tool_pressed, ds.Toolbar.None)
	testing.expect(t, !a.mb.fault)
	// Activation reached the scene while Settings was active.
	testing.expect(t, !ds.observe(&a.sc).state.active)
	h.focus(&w, &a.host, true)
	testing.expect(t, ds.observe(&a.sc).state.active)
	testing.expect(t, !a.mb.fault)
}

@(test)
first_mouse_hits_change_sources_when_available :: proc(t: ^testing.T) {
	sc: Scope
	w: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	a.panel = Settings_Panel{active = true, sources_available = true}
	a.settings_w, a.settings_h, a.settings_scale = 960, 720, 1
	a.settings_submitted_w, a.settings_submitted_h = 960, 720
	a.settings_submitted_panel = a.panel
	a.settings_visible = true
	r := general_bounds(SOURCES_CHANGE, 960, 720)
	if !testing.expect(t, r.width > 0) {return}
	h := attempt_hooks()
	testing.expect(t, h.first_mouse(&w, &a.host, f64(r.left + r.width / 2), f64(r.top + r.height / 2)))
	a.settings_submitted_panel.sources_available = false
	a.panel.sources_available = false
	testing.expect_value(t, usage_hit(false, 960, 720, f64(r.left + r.width / 2), f64(r.top + r.height / 2), false), u8(0))
}

@(test)
settings_minimum_height_and_text_key_queueing :: proc(t: ^testing.T) {
	for h in ([2]f64{299, 305}) {
		testing.expect_value(t, panel_bounds(.Apply, 300, h).width, f32(0))
		p: Settings_Panel
		buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
		labels, n := settings_labels(&p, 300, h, &buf)
		testing.expect_value(t, n, 1)
		testing.expect_value(t, labels[0].text, "Enlarge window for settings")
	}
	testing.expect(t, panel_bounds(.Apply, 300, 320).width > 0)

	sc: Scope
	w: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	a.panel = Settings_Panel{active = true, focus = .Budget}
	a.settings_w, a.settings_h = 960, 720
	h := attempt_hooks()
	// No frame has been submitted yet: text edits are queued, not dropped.
	testing.expect(t, h.key(&w, &a.host, {kind = .Down, key_code = VK_BACKSPACE}))
	testing.expect_value(t, a.mb.panel_key_count, u8(1))
	testing.expect_value(t, a.mb.panel_keys[0].kind, Panel_Key_Kind.Backspace)
}

@(private = "file")
open_settings_report :: proc() -> th.Report {
	rep: th.Report
	rep.outcome = .Ok
	rep.event_consumed = true
	rep.model_accepted = true
	rep.intent = tm.Intent{kind = .OpenSettings}
	return rep
}

@(test)
open_settings_fronts_a_live_window_unless_closing :: proc(t: ^testing.T) {
	fake: win.Fake
	win.fake_init(&fake)
	defer win.fake_destroy(&fake)
	fake.metrics = win.Metrics{width = 300, height = 320, scale = 1, pixel_w = 300, pixel_h = 320}
	window: win.Window
	sc: Scope
	a := Attempt{scope = &sc, serial = 1, win = &window}
	a.host.user = &a
	sc.attempt = &a
	config := win.Config{title = "test", width = 300, height = 320, backend = &fake.b}
	if !testing.expect(t, win.window_begin(&window, config, win.Hooks{draw = usage_journey_draw}, &a, &fake.b)) { return }
	for window.acquired != win.SLOTS_ALL && win.window_acquire_next(&window) {}
	if !testing.expect(t, win.window_enter_init(&window)) { return }
	defer {
		win.window_request_close(&window)
		win.window_unwind_begin(&window)
		_ = win.window_cleanup(&window)
	}
	arm :: proc(sc: ^Scope, phase: Phase, request: pol.Action) {
		sc.s.phase = phase
		sc.s.outstanding = 1
		sc.s.serial = 1
		sc.s.route_due = true
		sc.s.request = request
	}
	base := fake.counts[.Front]
	arm(&sc, .Live, .Wait)
	do_poll_report(&sc, open_settings_report())
	testing.expect_value(t, fake.counts[.Front], base + 1)
	arm(&sc, .Live, .Open)
	do_poll_report(&sc, open_settings_report())
	testing.expect_value(t, fake.counts[.Front], base + 2)
	arm(&sc, .Live, .Close)
	do_poll_report(&sc, open_settings_report())
	testing.expect_value(t, fake.counts[.Front], base + 2)
	arm(&sc, .Closing, .Wait)
	do_poll_report(&sc, open_settings_report())
	testing.expect_value(t, fake.counts[.Front], base + 2)
	arm(&sc, .Live, .Wait)
	a.mb.closed = true
	do_poll_report(&sc, open_settings_report())
	testing.expect_value(t, fake.counts[.Front], base + 2)
}

@(test)
hidden_general_buttons_ignore_space_and_return :: proc(t: ^testing.T) {
	sc: Scope
	w: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	a.panel = Settings_Panel{active = true, usage_focus = GENERAL_COST}
	a.settings_w, a.settings_h, a.settings_scale = 300, 320, 1
	a.settings_submitted_w, a.settings_submitted_h = 300, 320
	a.settings_submitted_panel = a.panel
	a.settings_visible = true
	testing.expect_value(t, general_bounds(GENERAL_COST, 300, 320).width, f32(0))
	h := attempt_hooks()
	for code in ([2]u16{VK_SPACE, VK_RETURN}) {
		testing.expect(t, h.key(&w, &a.host, {kind = .Down, key_code = code}))
		testing.expect_value(t, a.mb.panel_key_count, u8(0))
	}
	// Tall enough to show the row: the same key is queued.
	a.settings_w, a.settings_h = 960, 720
	a.settings_submitted_w, a.settings_submitted_h = 960, 720
	testing.expect(t, general_bounds(GENERAL_COST, 960, 720).width > 0)
	testing.expect(t, h.key(&w, &a.host, {kind = .Down, key_code = VK_SPACE}))
	testing.expect_value(t, a.mb.panel_key_count, u8(1))
	// At the minimum viewport Apply clears the last source row.
	agy, apply := panel_bounds(.Agy, 300, 320), panel_bounds(.Apply, 300, 320)
	testing.expect(t, agy.width > 0 && apply.width > 0)
	testing.expect(t, agy.top + agy.height <= apply.top)
}

@(private = "file")
g_next: Input

@(private = "file")
next_stub :: proc(v: View, user: rawptr) -> Input {
	return g_next
}

@(test)
do_next_tracks_idle_timeout_and_quiet_in_flight :: proc(t: ^testing.T) {
	fake: win.Fake
	win.fake_init(&fake)
	defer win.fake_destroy(&fake)
	fake.metrics = win.Metrics{width = 300, height = 320, scale = 1, pixel_w = 300, pixel_h = 320}
	window: win.Window
	sc: Scope
	sc.cfg.next = next_stub
	a := Attempt{scope = &sc, serial = 1, win = &window}
	a.host.user = &a
	sc.attempt = &a
	config := win.Config{title = "test", width = 300, height = 320, backend = &fake.b}
	if !testing.expect(t, win.window_begin(&window, config, win.Hooks{draw = usage_journey_draw}, &a, &fake.b)) { return }
	for window.acquired != win.SLOTS_ALL && win.window_acquire_next(&window) {}
	if !testing.expect(t, win.window_enter_init(&window)) { return }
	defer {
		win.window_request_close(&window)
		win.window_unwind_begin(&window)
		_ = win.window_cleanup(&window)
	}
	// Idle timeout is kept for Idle and Live drivers with no command and no
	// pending Settings GPU submission, and cleared while Closing or commanding.
	g_next = Input{idle_timeout_ms = 500}
	sc.s.phase = .Idle
	do_next(&sc)
	testing.expect_value(t, sc.next_idle_timeout_ms, u32(500))
	sc.s.phase = .Live
	sc.s.outstanding = 1
	do_next(&sc)
	testing.expect_value(t, sc.next_idle_timeout_ms, u32(500))
	a.settings_candidate.sequence = 1
	do_next(&sc)
	testing.expect_value(t, sc.next_idle_timeout_ms, u32(0))
	a.settings_candidate = {}
	sc.s.phase = .Closing
	do_next(&sc)
	testing.expect_value(t, sc.next_idle_timeout_ms, u32(0))
	sc.s.phase = .Idle
	g_next = Input{idle_timeout_ms = 500, command = .Open}
	do_next(&sc)
	testing.expect_value(t, sc.next_idle_timeout_ms, u32(0))

	// An in_flight flip while Settings is inactive neither dirties nor repaints.
	sc.s.phase = .Live
	sc.s.outstanding = 1
	p := Settings_Panel{refresh_secs = 60}
	a.panel, a.panel_present = p, true
	sc.panel_cur, sc.have_panel = p, true
	p.in_flight = true
	g_next = Input{panel_present = true, panel = p}
	display := fake.counts[.Display]
	do_next(&sc)
	testing.expect(t, !a.settings_dirty)
	testing.expect_value(t, fake.counts[.Display], display)
	testing.expect(t, a.panel.in_flight)
	// A real change dirties, repaints and clears stale key bookkeeping.
	a.mb.panel_overflow = true
	a.mb.panel_keys[0] = Panel_Key{kind = .Tab}
	a.mb.panel_key_count = 1
	p.cycle_weekly = true
	g_next = Input{panel_present = true, panel = p}
	do_next(&sc)
	testing.expect(t, a.settings_dirty)
	testing.expect(t, !a.mb.panel_overflow && a.mb.panel_key_count == 0)
	testing.expect_value(t, a.mb.panel_keys[0].kind, Panel_Key_Kind.None)
	testing.expect(t, fake.counts[.Display] > display)
}

@(test)
attempt_lifetime_budget_and_detach :: proc(t: ^testing.T) {
	sc := Scope{allocator = context.allocator, accepted = loading_snapshot()}
	a := content_attempt(t, &sc)
	if a == nil {return}
	testing.expect_value(t, a.sc.quad_budget, MAX_QUADS)
	// Released without h_close while still attached: release_attempt owns the
	// detach and must finish cleanly (an unbound bridge refuses, it never faults).
	a.ax_attached = true
	release_attempt(&sc)
	testing.expect(t, sc.attempt == nil)
}

@(test)
unfocused_settings_back_returns_a_live_dashboard :: proc(t: ^testing.T) {
	sc: Scope
	w: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	if !testing.expect_value(t, ds.init_resident(&a.sc, 960, 720, 1), ds.Error.None) {return}
	defer ds.destroy(&a.sc)
	a.scene_ready = true
	h := attempt_hooks()
	// Unfocused dashboard, then Settings opens and the window gains focus.
	h.focus(&w, &a.host, false)
	testing.expect(t, !ds.observe(&a.sc).state.active)
	a.panel = Settings_Panel{active = true}
	h.focus(&w, &a.host, true)
	testing.expect(t, ds.observe(&a.sc).state.active)
	// Back: the dashboard handles keys immediately.
	a.panel.active = false
	testing.expect(t, !panel_active_now(&a))
	_ = h.key(&w, &a.host, {kind = .Down, key_code = VK_SPACE})
	testing.expect(t, !a.mb.fault)
	testing.expect(t, a.mb.inputs > 0)
}
