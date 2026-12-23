#+test
#+build darwin
package resident_app

import "base:intrinsics"
import "base:runtime"
import "core:log"
import "core:math"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import ax "gekko:accessibility"
import gp "gekko:scene_paint"
import win "gekko:window"
import ds "../dashboard_scene"
import tm "../tray_model"

GEOMETRY_LARGE :: [2]f64{960, 720}
GEOMETRY_OTHER :: [2]f64{1040, 760}
GEOMETRY_NARROW :: [2]f64{SETTINGS_MIN_WIDTH - 1, 720}
GEOMETRY_SHORT :: [2]f64{960, SETTINGS_MIN_HEIGHT - 1}
GEOMETRY_STALE_MESSAGE :: "stale input reached the host"

// A resident attempt on Gekko's fake backend, so publication and h_resize run
// only from a frame cycle as they do natively. The accessibility bridge is real
// and attached to a view that is never put in a window.
Geometry_Rig :: struct {
	fake:      win.Fake,
	window:    win.Window,
	sc:        Scope,
	a:         Attempt,
	view:      Budget_Fixture_AX_Id,
	delivered: int,
}

geometry_next :: proc(v: View, user: rawptr) -> Input {
	(^Geometry_Rig)(user).delivered += int(v.panel_key_count)
	return {}
}

geometry_draw :: proc(w: ^win.Window, user: rawptr, frame: win.Frame) -> bool {
	a := (^Attempt)((^gp.Host)(user).user)
	a.settings_candidate = Settings_Submission{sequence = frame.sequence, panel = a.panel, width = frame.metrics.width, height = frame.metrics.height, scale = frame.metrics.scale, geometry = a.settings_geometry, attempt = a.serial}
	return true
}

geometry_metrics :: proc(size: [2]f64) -> win.Metrics {
	return {width = size[0], height = size[1], scale = 1, pixel_w = int(size[0]), pixel_h = int(size[1])}
}

geometry_open :: proc(t: ^testing.T, r: ^Geometry_Rig, usage_open: bool) -> bool {
	win.fake_init(&r.fake)
	r.fake.metrics = geometry_metrics(GEOMETRY_LARGE)
	r.a = Attempt{scope = &r.sc, serial = 1, panel_present = true, win = &r.window}
	r.a.host.user = &r.a
	r.a.panel = Settings_Panel{active = true, usage_open = usage_open, focus = .Budget}
	if usage_open { r.a.panel.usage_focus = USAGE_BUDGET_PERCENT }
	_, claude, _ := usage_cell(3)
	r.a.panel.usage[1] = tm.BUDGET_BIT | claude
	r.a.panel.usage[2] = tm.BUDGET_BIT
	r.a.settings_w, r.a.settings_h, r.a.settings_scale = GEOMETRY_LARGE[0], GEOMETRY_LARGE[1], 1
	r.a.test_live_size = GEOMETRY_LARGE
	r.sc.attempt = &r.a
	r.sc.s.phase = .Live
	r.sc.s.outstanding = 1
	r.sc.cfg.next, r.sc.cfg.user = geometry_next, r
	if !testing.expect_value(t, ds.init_resident(&r.a.sc, i64(GEOMETRY_LARGE[0]), i64(GEOMETRY_LARGE[1]), 1), ds.Error.None) { return false }

	application := cast(^NS.Object)(intrinsics.objc_find_class("NSApplication"))
	intrinsics.objc_send(rawptr, application, "sharedApplication")
	r.view = intrinsics.objc_send(Budget_Fixture_AX_Id, cast(^NS.Object)(intrinsics.objc_find_class("NSView")), "new")
	probe: win.Window
	probe.native_state.view = auto_cast r.view
	if !testing.expect(t, ax.attach(&r.a.ax_bridge, &probe), "accessibility bridge must attach on the main thread") { return false }
	r.a.ax_attached = true

	config := win.Config{title = "test", width = 960, height = 720, backend = &r.fake.b}
	hooks := win.Hooks{draw = geometry_draw, resize = attempt_hooks().resize}
	if !testing.expect(t, win.window_begin(&r.window, config, hooks, &r.a.host, &r.fake.b)) { return false }
	for r.window.acquired != win.SLOTS_ALL && win.window_acquire_next(&r.window) {}
	return testing.expect(t, win.window_enter_init(&r.window))
}

geometry_close :: proc(r: ^Geometry_Rig) {
	win.window_request_close(&r.window)
	win.window_unwind_begin(&r.window)
	_ = win.window_cleanup(&r.window)
	if r.a.ax_attached {
		_ = ax.detach(&r.a.ax_bridge)
		r.a.ax_attached = false
	}
	if r.view != nil { intrinsics.objc_send(rawptr, r.view, "release") }
	ds.destroy(&r.a.sc)
	win.fake_destroy(&r.fake)
}

// The view bounds change and Gekko is notified, but no frame cycle has run.
geometry_resize :: proc(r: ^Geometry_Rig, size: [2]f64) {
	r.a.test_live_size = size
	r.fake.metrics = geometry_metrics(size)
	win.window_geometry_changed(&r.window)
}

// One frame cycle, its completion and the promotion of the submitted frame.
geometry_present :: proc(t: ^testing.T, r: ^Geometry_Rig) -> bool {
	win.request_display(&r.window)
	testing.expect_value(t, win.window_frame_cycle(&r.window), win.Frame_Outcome.Submitted)
	win.fake_complete(&r.window, true)
	return settings_submitted(&r.a)
}

geometry_drain :: proc(r: ^Geometry_Rig) -> int {
	before := r.delivered
	do_next(&r.sc)
	return r.delivered - before
}

// Control center in the last published frame.
geometry_point :: proc(r: ^Geometry_Rig) -> (x, y: f64) {
	b := usage_bounds(USAGE_BUDGET_PERCENT, r.a.settings_w, r.a.settings_h)
	return f64(b.left + b.width / 2), f64(b.top + b.height / 2)
}

geometry_pointer :: proc(r: ^Geometry_Rig, kind: win.Pointer_Kind) {
	x, y := geometry_point(r)
	attempt_hooks().pointer(&r.window, &r.a.host, {kind = kind, x = x, y = y})
}

geometry_tap :: proc(r: ^Geometry_Rig) {
	geometry_pointer(r, .Down)
	geometry_pointer(r, .Up)
}

geometry_first_mouse :: proc(r: ^Geometry_Rig) -> bool {
	x, y := geometry_point(r)
	return attempt_hooks().first_mouse(&r.window, &r.a.host, x, y)
}

geometry_key :: proc(r: ^Geometry_Rig, code: u16) -> bool {
	return attempt_hooks().key(&r.window, &r.a.host, {kind = .Down, key_code = code})
}

geometry_ax_press :: proc(r: ^Geometry_Rig) -> bool {
	seen: [256]Budget_Fixture_AX_Id
	used := 0
	return budget_fixture_ax_press(budget_fixture_ax_find(r.view, "Budget percentage", &seen, &used))
}

@(test)
settings_geometry_revokes_queued_input :: proc(t: ^testing.T) {
	Source :: enum { Accessibility, Pointer, Keyboard }
	for size in ([3][2]f64{GEOMETRY_NARROW, GEOMETRY_SHORT, GEOMETRY_OTHER}) {
		for source in Source {
			r := new(Geometry_Rig)
			defer free(r)
			defer geometry_close(r)
			if !geometry_open(t, r, true) { return }
			testing.expect(t, geometry_present(t, r))
			switch source {
			case .Accessibility: testing.expect(t, geometry_ax_press(r))
			case .Pointer: geometry_tap(r)
			case .Keyboard: _ = geometry_key(r, VK_SPACE)
			}
			geometry_resize(r, size)
			testing.expect_value(t, r.a.settings_w, GEOMETRY_LARGE[0])
			testing.expect(t, geometry_drain(r) == 0, GEOMETRY_STALE_MESSAGE)
			testing.expect(t, !r.a.settings_visible && !r.a.ax_visible && r.a.mb.panel_key_count == 0)
			testing.expect(t, !geometry_ax_press(r), "revoked element must refuse a press")
			// The frame at the new size is published and submitted.
			testing.expect(t, geometry_present(t, r))
			testing.expect_value(t, r.a.settings_submitted_w, size[0])
			testing.expect_value(t, r.a.settings_submitted_h, size[1])
			if size != GEOMETRY_OTHER {
				testing.expect(t, !geometry_ax_press(r), "undersized frame must expose no control")
				geometry_tap(r)
				_ = geometry_key(r, VK_SPACE)
				testing.expect(t, geometry_drain(r) == 0, "undersized frame delivered input")
			}
			geometry_resize(r, GEOMETRY_LARGE)
			testing.expect(t, geometry_drain(r) == 0, GEOMETRY_STALE_MESSAGE)
			testing.expect(t, geometry_present(t, r))
			testing.expect(t, geometry_drain(r) == 0, GEOMETRY_STALE_MESSAGE)
			testing.expect(t, geometry_ax_press(r))
			testing.expect_value(t, geometry_drain(r), 1)
			geometry_tap(r)
			testing.expect_value(t, geometry_drain(r), 1)
			_ = geometry_key(r, VK_SPACE)
			testing.expect_value(t, geometry_drain(r), 1)
		}
	}
}

@(test)
settings_geometry_rejects_stale_hooks :: proc(t: ^testing.T) {
	Stale :: enum { Pointer_Up, Pointer_Tap, First_Mouse, Space }
	for size in ([2][2]f64{GEOMETRY_NARROW, GEOMETRY_SHORT}) {
		for stale in Stale {
			r := new(Geometry_Rig)
			defer free(r)
			defer geometry_close(r)
			if !geometry_open(t, r, true) { return }
			testing.expect(t, geometry_present(t, r))
			testing.expect(t, geometry_first_mouse(r))
			if stale == .Pointer_Up { geometry_pointer(r, .Down) }
			geometry_resize(r, size)
			// Each input is the first observation of the mismatch.
			switch stale {
			case .Pointer_Up: geometry_pointer(r, .Up)
			case .Pointer_Tap: geometry_tap(r)
			case .First_Mouse: testing.expect(t, !geometry_first_mouse(r), GEOMETRY_STALE_MESSAGE)
			case .Space: testing.expect(t, geometry_key(r, VK_SPACE), "captured keys stay consumed")
			}
			testing.expect(t, r.a.mb.panel_key_count == 0, GEOMETRY_STALE_MESSAGE)
			testing.expect(t, stale == .First_Mouse || !r.a.settings_visible, GEOMETRY_STALE_MESSAGE)
			testing.expect_value(t, geometry_drain(r), 0)
			geometry_resize(r, GEOMETRY_LARGE)
			testing.expect(t, geometry_present(t, r))
			testing.expect(t, geometry_first_mouse(r))
			geometry_tap(r)
			testing.expect_value(t, geometry_drain(r), 1)
		}
	}
}

@(test)
settings_geometry_revokes_unsubmitted_drafts :: proc(t: ^testing.T) {
	for size in ([3][2]f64{GEOMETRY_NARROW, GEOMETRY_SHORT, GEOMETRY_OTHER}) {
		r := new(Geometry_Rig)
		defer free(r)
		defer geometry_close(r)
		if !geometry_open(t, r, false) { return }
		// No frame is submitted yet, so the edit is queued against the panel.
		testing.expect(t, geometry_key(r, VK_BACKSPACE))
		testing.expect_value(t, r.a.mb.panel_key_count, u8(1))
		geometry_resize(r, size)
		testing.expect(t, geometry_drain(r) == 0, GEOMETRY_STALE_MESSAGE)
		testing.expect(t, geometry_key(r, VK_BACKSPACE))
		testing.expect(t, r.a.mb.panel_key_count == 0, GEOMETRY_STALE_MESSAGE)
		geometry_resize(r, GEOMETRY_LARGE)
		testing.expect(t, geometry_present(t, r))
		testing.expect_value(t, geometry_drain(r), 0)
		testing.expect(t, geometry_key(r, VK_BACKSPACE))
		testing.expect_value(t, geometry_drain(r), 1)
	}
}

@(test)
settings_geometry_keeps_input_without_a_size_change :: proc(t: ^testing.T) {
	r := new(Geometry_Rig)
	defer free(r)
	defer geometry_close(r)
	if !geometry_open(t, r, true) { return }
	testing.expect(t, geometry_present(t, r))
	// A notification with the same size revokes nothing.
	testing.expect(t, geometry_ax_press(r))
	geometry_tap(r)
	geometry_resize(r, GEOMETRY_LARGE)
	testing.expect_value(t, geometry_drain(r), 2)
	// An identical repaint keeps the accepted native press.
	testing.expect(t, geometry_ax_press(r))
	testing.expect(t, geometry_present(t, r))
	testing.expect_value(t, geometry_drain(r), 1)
	// Away and back with nothing observed leaves the submitted frame correct.
	testing.expect(t, geometry_ax_press(r))
	geometry_resize(r, GEOMETRY_NARROW)
	geometry_resize(r, GEOMETRY_LARGE)
	testing.expect_value(t, geometry_drain(r), 1)
}

// The size returns before any frame cycle, so h_resize never runs. Only the
// mismatch revocation stands between the held press and the host.
@(test)
settings_geometry_drops_held_presses_across_recovery :: proc(t: ^testing.T) {
	for usage_open in ([2]bool{true, false}) {
		r := new(Geometry_Rig)
		defer free(r)
		defer geometry_close(r)
		if !geometry_open(t, r, usage_open) { return }
		testing.expect(t, geometry_present(t, r))
		x, y := geometry_point(r)
		if !usage_open {
			b := panel_bounds(.Back, r.a.settings_w, r.a.settings_h)
			x, y = f64(b.left + b.width / 2), f64(b.top + b.height / 2)
		}
		pointer := attempt_hooks().pointer
		// The target delivers on usable geometry.
		pointer(&r.window, &r.a.host, {kind = .Down, x = x, y = y})
		pointer(&r.window, &r.a.host, {kind = .Up, x = x, y = y})
		testing.expect_value(t, geometry_drain(r), 1)

		pointer(&r.window, &r.a.host, {kind = .Down, x = x, y = y})
		geometry_resize(r, GEOMETRY_NARROW)
		testing.expect_value(t, geometry_drain(r), 0)
		geometry_resize(r, GEOMETRY_LARGE)
		testing.expect(t, geometry_present(t, r))
		pointer(&r.window, &r.a.host, {kind = .Up, x = x, y = y})
		testing.expect(t, geometry_drain(r) == 0, GEOMETRY_STALE_MESSAGE)

		pointer(&r.window, &r.a.host, {kind = .Down, x = x, y = y})
		pointer(&r.window, &r.a.host, {kind = .Up, x = x, y = y})
		testing.expect_value(t, geometry_drain(r), 1)
	}
}

@(test)
settings_geometry_drops_unobserved_candidates :: proc(t: ^testing.T) {
	r := new(Geometry_Rig)
	defer free(r)
	defer geometry_close(r)
	if !geometry_open(t, r, true) { return }
	// The frame reaches the GPU but nothing promotes it before the resize.
	win.request_display(&r.window)
	testing.expect_value(t, win.window_frame_cycle(&r.window), win.Frame_Outcome.Submitted)
	win.fake_complete(&r.window, true)
	if !testing.expect(t, r.a.settings_candidate.sequence != 0 && !r.a.settings_visible) { return }
	geometry_resize(r, GEOMETRY_NARROW)
	testing.expect_value(t, geometry_drain(r), 0)
	geometry_resize(r, GEOMETRY_LARGE)
	testing.expect(t, !settings_submitted(&r.a), GEOMETRY_STALE_MESSAGE)
	geometry_tap(r)
	testing.expect(t, geometry_drain(r) == 0, GEOMETRY_STALE_MESSAGE)

	testing.expect(t, geometry_present(t, r))
	testing.expect(t, geometry_ax_press(r))
	testing.expect_value(t, geometry_drain(r), 1)
}

@(test)
settings_geometry_requires_finite_equal_sizes :: proc(t: ^testing.T) {
	testing.expect(t, settings_size_matches(GEOMETRY_LARGE, GEOMETRY_LARGE))
	testing.expect(t, !settings_size_matches(GEOMETRY_LARGE, GEOMETRY_NARROW))
	testing.expect(t, !settings_size_matches(GEOMETRY_LARGE, GEOMETRY_SHORT))
	for extent in ([3]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}) {
		testing.expect(t, !settings_size_matches({extent, 720}, {extent, 720}))
		testing.expect(t, !settings_size_matches({960, extent}, {960, extent}))
	}
}

geometry_log_count :: proc(data: rawptr, level: runtime.Logger_Level, text: string, options: runtime.Logger_Options, location := #caller_location) {
	(^int)(data)^ += 1
}

geometry_logging_driver :: proc(event: Budget_Fixture_Event, window: ^win.Window, panel: ^Settings_Panel, user: rawptr) -> bool {
	log.error("fixture driver probe")
	return true
}

@(test)
budget_fixture_driver_keeps_the_logger :: proc(t: ^testing.T) {
	count := 0
	logger := runtime.Logger{procedure = geometry_log_count, data = &count, lowest_level = .Debug}
	ran: bool
	{
		// The context Gekko's tick trampoline provides.
		context = runtime.default_context()
		ran = budget_fixture_drive(geometry_logging_driver, logger, .Submitted, nil, nil, nil)
	}
	testing.expect(t, ran)
	testing.expect_value(t, count, 1)
}

@(test)
budget_accessibility_submitted_controls :: proc(t: ^testing.T) {
	p := Settings_Panel{usage_open = true}
	p.usage[1] = tm.BUDGET_BIT
	p.usage[2] = tm.BUDGET_BIT
	controls, count := budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 2)
	testing.expect_value(t, controls[0].id, u8(USAGE_BUDGET_ICON))
	testing.expect_value(t, controls[0].name, "Budget icon")
	testing.expect(t, controls[0].checked && !controls[0].enabled)
	testing.expect_value(t, controls[1].id, u8(USAGE_BUDGET_PERCENT))
	testing.expect_value(t, controls[1].name, "Budget percentage")
	testing.expect(t, controls[1].checked && controls[1].enabled)
	_, count = budget_accessibility_controls(&p, 200, 200)
	testing.expect_value(t, count, 0)
	p.usage_open = false
	_, count = budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 0)
}

@(test)
budget_accessibility_tracks_submitted_values :: proc(t: ^testing.T) {
	_, count := budget_accessibility_controls(nil, 800, 720)
	testing.expect_value(t, count, 0)
	p := Settings_Panel{usage_open = true}
	controls, n := budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, n, 2)
	testing.expect(t, !controls[0].checked && !controls[1].checked)
	p.usage[1] = tm.BUDGET_BIT
	p.usage[2] = tm.BUDGET_BIT
	controls, n = budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, n, 2)
	testing.expect(t, controls[0].checked && controls[1].checked)
}

@(test)
budget_accessibility_uses_visible_target_bounds :: proc(t: ^testing.T) {
	p := Settings_Panel{usage_open = true}
	controls, count := budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 2)
	for control in controls[:count] {
		r := usage_bounds(control.id, 800, 720)
		testing.expect_value(t, control.bounds, r)
		testing.expect_value(t, usage_hit(true, 800, 720, f64(r.left + r.width / 2), f64(r.top + r.height / 2)), control.id)
	}
}

@(test)
budget_accessibility_icon_availability_tracks_other_icons :: proc(t: ^testing.T) {
	p := Settings_Panel{usage_open = true}
	p.usage[1] = tm.BUDGET_BIT
	controls, count := budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 2)
	testing.expect(t, controls[0].checked && !controls[0].enabled)
	p.usage[1] |= u32(1) << tm.CHART_BITS[USAGE_ROWS[0]]
	controls, count = budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 2)
	testing.expect(t, controls[0].checked && controls[0].enabled)
}

@(test)
budget_accessibility_repaint_identity :: proc(t: ^testing.T) {
    a := Settings_Panel{usage_open = true}
    a.usage[1] = tm.BUDGET_BIT
    b := a
    testing.expect(t, budget_accessibility_same(&a, 800, 720, &b, 800, 720))
    testing.expect(t, !budget_accessibility_same(&a, 800, 720, &b, 800, 600))
    b.usage[2] = tm.BUDGET_BIT
    testing.expect(t, !budget_accessibility_same(&a, 800, 720, &b, 800, 720))
}

@(test)
budget_accessibility_identity_tracks_enabled_and_visibility :: proc(t: ^testing.T) {
	a := Settings_Panel{usage_open = true}
	a.usage[1] = tm.BUDGET_BIT
	b := a
	// A vendor icon changes the Budget control from disabled to enabled.
	b.usage[1] |= u32(1) << tm.CHART_BITS[USAGE_ROWS[0]]
	testing.expect(t, !budget_accessibility_same(&a, 800, 720, &b, 800, 720))
	b = a
	b.usage[0] = u32(1) << tm.CHART_BITS[USAGE_ROWS[0]]
	testing.expect(t, budget_accessibility_same(&a, 800, 720, &b, 800, 720))
	b.usage_open = false
	testing.expect(t, !budget_accessibility_same(&a, 800, 720, &b, 800, 720))
}

@(test)
budget_targets_have_half_open_hit_boundaries :: proc(t: ^testing.T) {
	for size in ([2][2]f64{{300, 320}, {800, 720}}) {
		for id in ([2]u8{USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT}) {
			r := usage_bounds(id, size[0], size[1])
			x, y := f64(r.left), f64(r.top)
			testing.expect_value(t, usage_hit(true, size[0], size[1], x, y), id)
			testing.expect(t, usage_hit(true, size[0], size[1], f64(r.left)+f64(r.width), y) != id)
			testing.expect(t, usage_hit(true, size[0], size[1], x, f64(r.top)+f64(r.height)) != id)
			testing.expect(t, usage_hit(false, size[0], size[1], x, y) != id)
		}
	}
}
