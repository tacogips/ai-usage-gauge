#+build darwin
package resident_app

// One dashboard attempt: scene, painter, Gekko host and the hook mailbox. The
// attempt record is heap allocated with the scope allocator and keeps one stable
// address from preparation until the matching Ended callback has returned and the
// scope releases it. Hooks only record facts and request a stop; they never run a
// driver, publish the tray or free owners.

import "base:intrinsics"
import ax "gekko:accessibility"
import "core:mem"
import "core:math"
import tray_data "../tray_model"
import ds "../dashboard_scene"
import po "../dashboard_scene/panel_order"
import dst "../dashboard_scene/state"
import dp "../dashboard_paint"
import dsurf "../dashboard_surface"
import gp "gekko:scene_paint"
import ui "gekko:ui"
import win "gekko:window"

when ODIN_TEST {
	// Test seam: refuse Host.on_init for this attempt serial after real binding.
	@(private = "package")
	test_refuse_init_serial: u64

	// Test observation seam: the scope of the running `run`, valid only between its
	// start and return and only on the main thread inside callbacks.
	@(private = "package")
	test_scope: ^Scope

	test_drag_subscription :: proc(paired: bool) -> bool {
		if test_scope == nil || test_scope.attempt == nil {return false}
		a := test_scope.attempt
		// Route through NSWindow. Do not manufacture focus or call the view directly.
		x,y := f64(450), f64(67) // gutter above the first panel
		if paired {x,y = 800,200}
		// NSWindow routes drags and releases even beyond the content rect.
		// Tracking-area enter/leave callbacks are delivered separately by AppKit.
		before := ds.observe(&a.sc).state.order
		for release_outside in ([2]bool{true,false}) {
			if !win.send_synthetic_mouse(a.win,.Down,450,350,through_window=true) {return false}
			if !win.send_synthetic_mouse(a.win,.Drag,x,y,through_window=true) {return false}
			h_pointer(a.win,&a.host,{kind=.Leave,x=980,y=90})
			if !win.send_synthetic_mouse(a.win,.Drag,1080,90,through_window=true) {return false}
			grab := ds.observe(&a.sc).state.drag
			if !grab.dragged || grab.source != .Subscription || grab.over != .None {return false}
			if release_outside {
				if !win.send_synthetic_mouse(a.win,.Up,1080,90,through_window=true) {return false}
				st := ds.observe(&a.sc).state
				if st.order != before || st.drag.source != .None {return false}
			}
		}
		h_pointer(a.win,&a.host,{kind=.Enter,x=951,y=90})
		if !win.send_synthetic_mouse(a.win, .Drag, x, y, through_window = true) {return false}
		if !win.send_synthetic_mouse(a.win, .Up, x, y, through_window = true) {return false}
		return !a.mb.fault && test_subscription_layout(paired)
	}

	test_subscription_layout :: proc(paired: bool) -> bool {
		if test_scope == nil || test_scope.attempt == nil {return false}
		heading, ring, overview := false,false,false
		for l in ds.view(&test_scope.attempt.sc).labels {
			if l.text == "Subscription Usage" && l.cell.y == 82 && (l.cell.x > 610) == paired {heading = true}
			if l.text == "61%" && l.cell.h == 24 && l.cell.y < 200 && (l.cell.x > 610) == paired {ring = true}
			if l.text == "Overview" && (l.cell.y == 84 if paired else l.cell.y > 450) {overview = true}
		}
		return heading && ring && overview
	}

	// Probe the submitted ring geometry as well as its percentage. A bar
	// label alone must not pass the live dashboard regression.
	test_scene_ring :: proc(text: string) -> bool {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {return false}
		v := ds.view(&sc.attempt.sc)
		for l in v.labels {
			if l.text != text || l.cell.h != 24 {continue}
			x, y := f32(l.cell.x+22), f32(l.cell.y+12)
			if x < 24 || y < 24 || x+24 > WINDOW_WIDTH || y+24 > WINDOW_HEIGHT {continue}
			mask := 0
			for cmd in v.commands {
				r := cmd.rect
				if r.height <= 0 || r.height > 1 || r.width <= 0 || cmd.color[3] <= 0 {continue}
				dx, dy := r.left+r.width/2-x, r.top+r.height/2-y
				if dx*dx+dy*dy < 19*19 || dx*dx+dy*dy > 24*24 {continue}
				mask |= (1 if dx < 0 else 2) if dy < 0 else (4 if dx < 0 else 8)
			}
			if mask == 15 {return true}
		}
		return false
	}

	// Public-in-test read-only scene aggregate for integrators'
	// live acceptance (gauge_app G2): same real query as below.
	test_scene_tokens :: proc() -> (tokens: u64, present, ok: bool) {
		return test_scene_total()
	}

	// Same live query plus the 30-day total cost as scalar decimal
	// fields (Pass-3 B3: G2 must read $1.50/$3.00 from the scene,
	// not only tokens).
	test_scene_cost :: proc() -> (tokens: u64, cost_mag: u128, cost_scale: u8, cost_neg: bool, present, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return
		}
		v, vok := ds.query_view(&sc.attempt.sc, .Days30, 0)
		if !vok || v == nil {
			return
		}
		return v.total.tokens, v.total.t.cost.mag, v.total.t.cost.scale, v.total.t.cost.neg, v.total.present, true
	}

	// Read-only aggregate of the live scene (30-day, all providers) from the real
	// dashboard_scene query, used to prove which snapshot a live attempt rendered.
	@(private = "package")
	test_scene_total :: proc() -> (tokens: u64, present, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return
		}
		v, vok := ds.query_view(&sc.attempt.sc, .Days30, 0)
		if !vok || v == nil {
			return
		}
		return v.total.tokens, v.total.present, true
	}

	// Test-only scalar copies at the submit boundary: the actual clear and
	// frame sequence submitted for the live attempt, recorded by the
	// production draw path itself. Never reconstructed from an oracle.
	@(private = "package")
	test_last_clear :: proc() -> (clear: [4]f32, sequence: u64, count: u64, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil {
			return
		}
		return sc.attempt.test_last_clear, sc.attempt.test_last_sequence, sc.attempt.test_clears, true
	}

	@(private = "package")
	test_live_appearance :: proc() -> (win.Appearance, bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || sc.attempt.win == nil {
			return {}, false
		}
		return win.current_appearance(sc.attempt.win), true
	}

	@(private = "package")
	test_live_window :: proc() -> ^win.Window {
		sc := test_scope
		if sc == nil || sc.attempt == nil {
			return nil
		}
		return sc.attempt.win
	}

	@(private = "package")
	test_scene_stats :: proc() -> (labels, commands: int, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return
		}
		v := ds.view(&sc.attempt.sc)
		return len(v.labels), len(v.commands), true
	}

	@(private = "package")
	test_scene_target_point :: proc(t: dst.Target) -> (x, y: f64, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return
		}
		return ds.find_target_point(&sc.attempt.sc, t)
	}

	// Deliver at a deterministic plot location without moving the user's cursor.
	@(private = "package")
	test_chart_scroll :: proc(x, y, dy: f64) {
		if test_scope == nil || test_scope.attempt == nil {return}
		a := test_scope.attempt
		h_scroll(a.win, &a.host, {x=x, y=y, dy=dy, precise=true})
	}

	@(private = "package")
	test_scene_observe :: proc() -> (ds.Observation, bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return {}, false
		}
		return ds.observe(&sc.attempt.sc), true
	}

	@(private = "package")
	test_settings_clears :: proc() -> (count: u64, last: [4]f32, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil {
			return
		}
		return sc.attempt.test_settings_clears, sc.attempt.test_last_settings_clear, true
	}

	// Resolve one logical point through the production dashboard_scene
	// pick path on the live attempt scene.
	@(private = "package")
	test_scene_pick :: proc(x, y: f64) -> (ds.Pick_Result, ds.Error, bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return {}, .Closed, false
		}
		r, e := ds.pick(&sc.attempt.sc, x, y)
		return r, e, true
	}

	// The final appearance h_close copied before unbinding, readable
	// during the matching Ended callback while the attempt still exists.
	@(private = "package")
	test_close_appearance :: proc() -> (win.Appearance, bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || sc.attempt.mb.close_calls == 0 {
			return {}, false
		}
		return sc.attempt.mb.close_appearance, true
	}

	// Delivers one key event through the installed attempt key hook (the
	// same proc pointer Gekko calls for real key events). Gekko publishes
	// no synthetic-key sender and AppKit event construction is outside the
	// package boundary, so this is the typed-event path available here.
	@(private = "package")
	test_send_key :: proc(key_code: u16, shift: bool) -> bool {
		sc := test_scope
		if sc == nil || sc.attempt == nil || sc.attempt.win == nil {
			return false
		}
		mods: win.Modifiers
		if shift {
			mods += {.Shift}
		}
		hooks := attempt_hooks()
		if hooks.key == nil {
			return false
		}
		return hooks.key(sc.attempt.win, &sc.attempt.host, win.Key{kind = .Down, key_code = key_code, modifiers = mods})
	}

	// Delivers one activation change through the installed attempt focus
	// hook (the same proc pointer Gekko calls for real focus events), so
	// the live test can exercise production h_focus -> ds.on_active.
	@(private = "package")
	test_send_focus :: proc(active: bool) -> bool {
		sc := test_scope
		if sc == nil || sc.attempt == nil || sc.attempt.win == nil {
			return false
		}
		hooks := attempt_hooks()
		if hooks.focus == nil {
			return false
		}
		hooks.focus(sc.attempt.win, &sc.attempt.host, active)
		return !sc.attempt.mb.fault
	}
}

@(private = "package")
Mailbox :: struct {
	init_calls, init_accepted, draws, close_calls, resizes, inputs: u64,
	last_draw:                                                      u64,
	fault:                                                          bool,
	fault_code:                                                     Error,
	fault_stage:                                                    Stage,
	fault_scene:                                                    ds.Error,
	fault_reject:                                                   dst.Reject,
	fault_paint:                                                    gp.Error,
	quit, changed, closed, fault_reported, quit_reported:           bool,
	close_reason:                                                   win.Reason,
	close_appearance:                                               win.Appearance,
	toolbar: ds.Toolbar,
	period_days: i64,
	panel_keys:       [PANEL_MAX_KEYS]Panel_Key,
	panel_key_count:  u8,
	panel_overflow:   bool,
}

@(private = "package")
Settings_Submission :: struct {
 sequence: u32,
 panel: Settings_Panel,
 width, height, scale: f64,
 geometry: u64,
 attempt: u64,
}

@(private = "package")
Attempt :: struct {
	scope:                                   ^Scope,
	serial:                                  u64,
	painter:                                 dp.Painter,
	settings_painter:                        gp.Painter,
	settings_ready:                          bool,
	settings_gen:                            u64,
	settings_win:                            ui.Window,
	settings_win_ready:                      bool,
	settings_committed_w, settings_committed_h, settings_committed_scale: f64,
	settings_dirty: bool,
	settings_pressed: Panel_Target,
	usage_pressed: u8,
	tool_pressed: ds.Toolbar,
	grouping: ds.Grouping,
	granularity: ds.Granularity,
	filter_applied: bool,
	view_applied: bool, // the saved provider was applied (at most once per window)
	user_grouping: ds.Grouping, // chosen grouping; `grouping` may be a fallback
	tool_generation: u64,
	settings_candidate: Settings_Submission,
	settings_submitted_panel: Settings_Panel,
	settings_geometry: u64,
	settings_submitted_w, settings_submitted_h: f64,
	settings_visible: bool,
 ax_bridge: ax.Bridge,
 ax_attached: bool,
 ax_generation: u64,
 ax_visible: bool,
	host:                                    gp.Host,
	sc:                                      ds.Scene,
	win:                                     ^win.Window,
	scene_ready, painter_ready:              bool,
	mb:                                      Mailbox,
	panel:                                   Settings_Panel,
	panel_present:                           bool,
	settings_w, settings_h, settings_scale:  f64,
	panel_label_text:                        [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8,
	surface_state:                           dsurf.State,
	// Written only under ODIN_TEST at the submit boundary (see h_draw);
	// zero-cost scalars on the package-private Attempt record.
	test_last_clear:                         [4]f32,
	test_last_sequence:                      u64,
	test_clears:                             u64,
	test_settings_clears:                    u64,
	test_last_settings_clear:                [4]f32,
	// Read only under ODIN_TEST by settings_live_size.
	test_live_size:                          Maybe([2]f64),
}

// The resident dashboard's one backdrop request: behind-window blur with a
// standard AppKit title bar, installed and verified by Gekko's public window API.
@(private = "package")
dashboard_request :: proc() -> win.Backdrop_Request {
	return win.Backdrop_Request{surface = .Blurred, transparent_titlebar = false}
}

// Whitelist decoder specific to dashboard_request: named fields only, exactly
// the three verified rows Gekko can publish for this request. Every other
// tuple (unverified zero, Transparent, wrong titlebar, fallback mismatch)
// decodes to Invalid and is rejected by dashboard_surface.decide.
@(private = "package")
decode_surface :: proc(a: win.Appearance) -> dsurf.Sample {
	if !a.valid {
		return .Invalid
	}
	if a.surface == .Blurred && !a.transparent_titlebar && a.fallback == .None {
		return .Blur
	}
	if a.surface == .Opaque && !a.transparent_titlebar && a.fallback == .Reduced_Transparency {
		return .Reduced
	}
	if a.surface == .Opaque && !a.transparent_titlebar && a.fallback == .Unsupported_Material {
		return .Unsupported
	}
	return .Invalid
}

// Seed an attempt's surface state from its first verified sample (the
// production h_init decision, with the sampled appearance supplied by the
// caller). An invalid sample rejects the seed and leaves the state zero.
@(private = "package")
seed_surface :: proc(a: ^Attempt, app: win.Appearance) -> bool {
	plan := dsurf.decide(dsurf.State{}, decode_surface(app), .Dashboard)
	if !plan.ok {
		return false
	}
	a.surface_state = plan.next
	return true
}

// The production h_draw decision for one sampled appearance: decide from
// the attempt's live surface state without mutating it. h_draw fails
// rejected plans as .Paint/.Draw/.Bad_Input before any submission.
@(private = "package")
draw_plan :: proc(a: ^Attempt, app: win.Appearance, page: dsurf.Page) -> dsurf.Plan {
	return dsurf.decide(a.surface_state, decode_surface(app), page)
}

// ---- hooks -----------------------------------------------------------------------

@(private = "file")
attempt_of :: proc(user: rawptr, w: ^win.Window) -> ^Attempt {
	h := (^gp.Host)(user)
	if h == nil || h.user == nil {
		return nil
	}
	a := (^Attempt)(h.user)
	if a.scope == nil || a.scope.attempt != a || &a.host != h {
		return nil
	}
	if a.win != nil && a.win != w {
		return nil
	}
	// Only the issued, still outstanding attempt may be called back.
	switch a.scope.s.phase {
	case .Issued, .Live, .Closing, .Draining:
	case .Idle, .Preparing, .Retired, .Returned, .Done:
		return nil
	}
	if a.scope.s.outstanding != a.serial {
		return nil
	}
	return a
}

@(private = "file")
hook_fault :: proc(a: ^Attempt, code: Error, stage: Stage) {
	if !a.mb.fault {
		a.mb.fault = true
		a.mb.fault_code = code
		a.mb.fault_stage = stage
	}
	if a.win != nil {
		win.request_close(a.win)
	}
}

@(private = "file")
hook_outcome :: proc(a: ^Attempt, out: ds.Outcome, err: ds.Error, stage: Stage, reject_is_fault := false) -> bool {
	a.mb.inputs += 1
	if err != .None {
		if !a.mb.fault {
			a.mb.fault_scene = err
		}
		hook_fault(a, .Scene, stage)
		return false
	}
	if out.reject != .None {
		// An ordinary ignored input leaves the mailbox untouched; only a refused
		// resize is an attempt fault, and only the first fault records detail.
		if reject_is_fault {
			if !a.mb.fault {
				a.mb.fault_reject = out.reject
				a.mb.fault_scene = .Rejected
			}
			hook_fault(a, .Scene, stage)
		}
		return false
	}
	if out.changed {
		a.mb.changed = true
	}
	if out.quit {
		a.mb.quit = true
		if a.win != nil {
			win.request_close(a.win)
		}
	}
	return true
}

@(private = "file")
h_init :: proc(host: ^gp.Host, w: ^win.Window) -> bool {
	a := attempt_of(host, w)
	if a == nil || w == nil {
		return false
	}
	a.mb.init_calls += 1
	when ODIN_TEST {
		if test_refuse_init_serial != 0 && test_refuse_init_serial == a.serial {
			return false
		}
	}
	// Seed the surface state from this attempt's first verified sample.
	// An invalid sample rejects the init before it is accepted.
	if !seed_surface(a, win.current_appearance(w)) {
		return false
	}
	if !ax.attach(&a.ax_bridge, w) { return false }
 a.ax_attached = true
	a.win = w
	a.mb.init_accepted += 1
	return true
}

@(private = "file", objc_class = "NSApplication")
NSApp_Ref :: struct { using _: intrinsics.objc_object }

// Bring an accessory app's newly opened or re-focused window in front of other
// apps on macOS 14+ (where cooperative NSApplication.activate() alone is
// ignored after the status menu closes and returns focus to the prior app).
@(private = "package")
activate_front :: proc(w: ^win.Window) {
	if w == nil { return }
	ns_win := win.native_window(w)
	if ns_win == nil { return }
	app := intrinsics.objc_send(^NSApp_Ref, NSApp_Ref, "sharedApplication")
	if app != nil {
		intrinsics.objc_send(nil, app, "activateIgnoringOtherApps:", bool(true))
	}
	intrinsics.objc_send(nil, ns_win, "makeKeyAndOrderFront:", rawptr(nil))
}

@(private = "package")
h_close :: proc(host: ^gp.Host, w: ^win.Window, reason: win.Reason) {
	a := attempt_of(host, w)
	if a == nil || w == nil || a.win != w {
		return
	}
	if a.ax_attached {
  _ = ax.detach(&a.ax_bridge)
  a.ax_attached = false
 }
	a.scope.closed_attempt = a.serial
	a.mb.panel_keys = {}
	a.mb.panel_key_count = 0
	a.mb.panel_overflow = false
	a.mb.close_calls += 1
	a.mb.closed = true
	a.mb.close_reason = reason
	// Final live snapshot, copied before unbinding; never dereferenced after.
	a.mb.close_appearance = win.current_appearance(w)
	// Finding 1: destroy the separate attempt-owned settings painter here,
	// after GPU drain and while the window renderer is still alive (gp.Host
	// host_close runs this before releasing its metal.Renderer, then destroys
	// the dashboard painter). gp.destroy is idempotent, and release_attempt
	// calls it again to cover unissued / init-rejected rollbacks.
	if a.settings_ready {
		gp.destroy(&a.settings_painter)
		a.settings_ready = false
	}
	if a.settings_win_ready {
		ui.window_close(&a.settings_win)
		a.settings_win_ready = false
	}
	a.win = nil
}

// The settings painter owns the control backgrounds and text.
@(private = "package")
commit_settings_scene :: proc(a: ^Attempt, width: f64, height: f64, scale: f64 = 1) -> bool {
	if !a.settings_win_ready { return false }
	vp := ui.Rect{left = 0, top = 0, width = f32(width), height = f32(height)}
	if ui.begin_frame(&a.settings_win, vp) != .None { return false }
	if !settings_chrome(a,width,height,int(clamp(scale,1,2))) {
		ui.abort_frame(&a.settings_win)
		return false
	}
	_, err := ui.commit_frame(&a.settings_win)
	if err != .None { return false }
	a.settings_dirty = false
	a.settings_committed_w, a.settings_committed_h, a.settings_committed_scale = width, height, scale
	return true
}

@(private = "package")
draw_settings_page :: proc(a: ^Attempt, frame: win.Frame, clear: [4]f32) -> gp.Error {
	if a.settings_gen == max(u64) { return .Capacity }
	if !a.settings_win_ready { return .Bad_Input }
	// Recommit when the viewport moved (resize while panel active).
	if a.settings_dirty || frame.metrics.width != a.settings_committed_w || frame.metrics.height != a.settings_committed_h || frame.metrics.scale != a.settings_committed_scale {
		if !commit_settings_scene(a, frame.metrics.width, frame.metrics.height, frame.metrics.scale) { return .Bad_Input }
	}
	labels, n := settings_labels(&a.panel, frame.metrics.width, frame.metrics.height, &a.panel_label_text)
	a.settings_gen += 1
	return gp.draw(&a.settings_painter, frame, gp.Scene{
		scene = &a.settings_win,
		generation = a.settings_gen,
		width = frame.metrics.width,
		height = frame.metrics.height,
		scale = frame.metrics.scale,
		clear = clear,
		labels = labels[:n],
	})
}

@(private = "package")
h_draw :: proc(host: ^gp.Host, w: ^win.Window, frame: win.Frame) -> bool {
	a := attempt_of(host, w)
	if a == nil || w == nil || a.mb.fault || a.win != w {
		return false
	}
	// One verified sample governs one draw: resample and decide afresh for
	// the page being painted. An invalid decision fails the draw before
	// any submission and never resets the live state.
	page := dsurf.Page.Settings if panel_active_now(a) else dsurf.Page.Dashboard
	plan := draw_plan(a, win.current_appearance(w), page)
	if !plan.ok {
		a.mb.fault_paint = .Bad_Input
		a.mb.fault = true
		a.mb.fault_code = .Paint
		a.mb.fault_stage = .Draw
		return false
	}
	clear := dsurf.straight(plan)
	if page == .Settings {
		// Resolve the previous candidate before a retry can reuse its sequence.
		_ = settings_submitted(a)
		if !a.settings_ready {
			a.mb.fault_paint = .Bad_Input
			a.mb.fault = true
			a.mb.fault_code = .Paint
			a.mb.fault_stage = .Draw
			return false
		}
		if e := draw_settings_page(a, frame, clear); e != .None {
			a.mb.fault_paint = e
			a.mb.fault = true
			a.mb.fault_code = .Paint
			a.mb.fault_stage = .Draw
			return false
		}
		a.settings_candidate = Settings_Submission{sequence = frame.sequence, panel = a.panel, width = a.settings_committed_w, height = a.settings_committed_h, scale = a.settings_committed_scale, geometry = a.settings_geometry, attempt = a.serial}
	} else if e := dp.draw_with_clear(&a.painter, &a.sc, frame, clear); e != .None {
		a.mb.fault_paint = e
		a.mb.fault = true
		a.mb.fault_code = .Paint
		a.mb.fault_stage = .Draw
		return false
	}
	// Publish the next surface state, draw count and last draw only after
	// the submission succeeded.
	a.surface_state = plan.next
	a.mb.draws += 1
	a.mb.last_draw = u64(frame.sequence)
	when ODIN_TEST {
		a.test_last_clear = clear
		a.test_last_sequence = u64(frame.sequence)
		a.test_clears += 1
		if page == .Settings {
			a.test_settings_clears += 1
			a.test_last_settings_clear = clear
		}
	}
	return true
}

// Fractional macOS bounds are floored to whole logical points for the scene:
// it only admits integral viewports, and a refused resize would close the window.
// Never applied to a frame handed to a painter: the pixel extent must stay the
// real drawable's.
@(private = "package")
floor_metrics :: proc(m: win.Metrics) -> win.Metrics {
	r := m
	r.width, r.height = math.floor(m.width), math.floor(m.height)
	if r.width != m.width || r.height != m.height {
		r.pixel_w, r.pixel_h = int(r.width * m.scale), int(r.height * m.scale)
	}
	return r
}

@(private = "file")
h_resize :: proc(w: ^win.Window, user: rawptr, m: win.Metrics) {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault {
		return
	}
	revoke_settings_input(a)
	a.mb.resizes += 1
	// Finding 2: always forward to the dashboard scene, even while the
	// settings page suppresses dashboard inputs, so returning via Back does
	// not fail metrics_match in dp.draw. The settings viewport tracks the
	// same metrics alongside it.
	fm := floor_metrics(m)
	// The settings page paints at the real drawable metrics; only the
	// dashboard scene needs whole points.
	a.settings_w, a.settings_h, a.settings_scale = m.width, m.height, m.scale
	prior := a.mb.changed
	out, err := ds.on_resize(&a.sc, fm.width, fm.height, fm.scale, fm.pixel_w, fm.pixel_h)
	hook_outcome(a, out, err, .Resize, true)
	// Never request display from resize: Gekko owns geometry invalidation.
	a.mb.changed = prior
}

@(private = "package")
invalidate_settings_ax :: proc(a: ^Attempt) {
 if a.ax_attached && a.ax_visible { _ = ax.invalidate(&a.ax_bridge); a.ax_visible = false }
}

enqueue_submitted_key :: proc(a: ^Attempt, input: Panel_Key) -> bool {
 key := input
 key.attempt = a.serial
 key.epoch = a.settings_submitted_panel.interaction_epoch
 key.geometry = a.settings_geometry
 key.usage_open = a.settings_submitted_panel.usage_open
 key.submitted_focus = a.settings_submitted_panel.usage_focus
 key.submitted_draft_focus = a.settings_submitted_panel.focus
 return panel_enqueue_key(&a.mb, key)
}

drain_settings_ax :: proc(a: ^Attempt) {
 if !a.ax_attached { return }
 for {
  press, ok := ax.next_press(&a.ax_bridge)
  if !ok { break }
  if settings_submitted(a) && a.ax_visible && press.generation == a.ax_generation && (press.id == u64(USAGE_BUDGET_ICON) || press.id == u64(USAGE_BUDGET_PERCENT)) && usage_enabled(&a.settings_submitted_panel, u8(press.id)) {
   _ = enqueue_submitted_key(a, {kind = .Pointer, usage_id = u8(press.id)})
  }
 }
}

publish_settings_ax :: proc(a: ^Attempt) {
 if !a.ax_attached { return }
 invalidate_settings_ax(a)
 if !a.settings_submitted_panel.usage_open || a.ax_generation == max(u64) { return }
 controls, count := budget_accessibility_controls(&a.settings_submitted_panel, a.settings_submitted_w, a.settings_submitted_h)
 if count != 2 { return }
 boxes: [2]ax.Checkbox
 for control, i in controls[:count] {
  r := control.bounds
  boxes[i] = {id = u64(control.id), name = control.name, x = f64(r.left), y = f64(r.top), width = f64(r.width), height = f64(r.height), checked = control.checked, enabled = control.enabled}
 }
 a.ax_generation += 1
 if ax.publish(&a.ax_bridge, a.ax_generation, boxes[:]) { a.ax_visible = true } else { _ = ax.invalidate(&a.ax_bridge) }
}

settings_submitted :: proc(a: ^Attempt) -> bool {
	if a.win == nil || a.mb.closed || a.mb.fault || !panel_active_now(a) { return false }
	if !settings_size_current(a) {
		if settings_input_pending(a) { revoke_settings_input(a) }
		return false
	}
	if a.settings_candidate.sequence != 0 && win.gpu_snapshot(a.win).submitted >= a.settings_candidate.sequence {
		if a.settings_candidate.attempt == a.serial && a.settings_candidate.geometry == a.settings_geometry && !panel_changed(a.settings_candidate.panel, a.panel) && a.settings_candidate.width == a.settings_w && a.settings_candidate.height == a.settings_h && a.settings_candidate.scale == a.settings_scale {
            same_ax := a.settings_visible && a.ax_visible && budget_accessibility_same(
                &a.settings_submitted_panel, a.settings_submitted_w, a.settings_submitted_h,
                &a.settings_candidate.panel, a.settings_candidate.width, a.settings_candidate.height,
            )
			a.settings_submitted_panel = a.settings_candidate.panel
			a.settings_submitted_w, a.settings_submitted_h = a.settings_candidate.width, a.settings_candidate.height
			a.settings_visible = true
            if !same_ax { publish_settings_ax(a) }
		}
		a.settings_candidate = {}
	}
	return a.settings_visible && a.scope.s.phase == .Live && !a.scope.s.quitting
}

@(private = "file")
h_first_mouse :: proc(w: ^win.Window, user: rawptr, x,y: f64) -> bool {
	a := attempt_of(user,w)
	if a == nil || a.mb.fault {return false}
	if panel_active_now(a) {
		// A click on a submitted Settings control acts on the first press even
		// when this window is not key; a click elsewhere is still swallowed.
		if !settings_submitted(a) || a.settings_submitted_w < SETTINGS_MIN_WIDTH || a.settings_submitted_h < SETTINGS_MIN_HEIGHT {return false}
		if usage_hit(a.settings_submitted_panel.usage_open,a.settings_submitted_w,a.settings_submitted_h,x,y,a.settings_submitted_panel.sources_available,a.settings_submitted_panel.scan_controls_hidden) != 0 {return true}
		return panel_target(&a.settings_submitted_panel,a.settings_submitted_w,a.settings_submitted_h,x,y) != .None
	}
	return ds.panel_header_at(&a.sc,x,y)
}

@(private = "file")
h_pointer :: proc(w: ^win.Window, user: rawptr, e: win.Pointer) {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault { return }
	if panel_active_now(a) {
		if !settings_submitted(a) || a.settings_submitted_w < SETTINGS_MIN_WIDTH || a.settings_submitted_h < SETTINGS_MIN_HEIGHT {
			a.usage_pressed = 0
			a.settings_pressed = .None
			return
		}
		id := usage_hit(a.settings_submitted_panel.usage_open,a.settings_submitted_w,a.settings_submitted_h,e.x,e.y,a.settings_submitted_panel.sources_available,a.settings_submitted_panel.scan_controls_hidden)
		if id != 0 || a.usage_pressed != 0 {
			a.settings_pressed = .None
			switch e.kind {
			case .Down: a.usage_pressed = id if usage_enabled(&a.settings_submitted_panel, id) else 0
			case .Leave: a.usage_pressed = 0
			case .Up:
				if id != 0 && id == a.usage_pressed && usage_enabled(&a.settings_submitted_panel,id) {
					a.mb.inputs += 1
					_ = enqueue_submitted_key(a,{kind=.Pointer,usage_id=id})
				}
				a.usage_pressed = 0
			case .Move,.Drag,.Enter:
				if id != a.usage_pressed {a.usage_pressed = 0}
			}
			return
		}
		hit := panel_target(&a.settings_submitted_panel, a.settings_submitted_w, a.settings_submitted_h, e.x, e.y)
		if target := panel_gesture(&a.settings_pressed, e.kind, hit); target != .None {
			a.mb.inputs += 1
			_ = enqueue_submitted_key(a, Panel_Key{kind = .Pointer, target = target})
		}
		return
	}
	hit := ds.toolbar_hit(&a.sc, e.x, e.y)
	if !ds.observe(&a.sc).state.chart.held && (hit != .None || a.tool_pressed != .None) {
		generation := ds.observe(&a.sc).state.generation
		switch e.kind {
		case .Down:
			a.tool_pressed, a.tool_generation = hit, generation
			return
		case .Move, .Drag, .Enter, .Leave:
			if a.tool_pressed != .None {
				if hit != a.tool_pressed || e.kind == .Leave { a.tool_pressed = .None }
				return
			}
		case .Up:
			if a.tool_pressed != .None {
				if a.tool_pressed == hit && a.tool_generation == generation && a.mb.toolbar == .None {
					switch hit {
					case .Previous,.Next:
						days := dst.days(ds.observe(&a.sc).state)
						a.mb.period_days = -days if hit == .Previous else days
					case .Yesterday:
						_ = ds.select_range(&a.sc, .Today)
						a.mb.toolbar = .Yesterday
					case .Sidebar_Toggle:
						if ds.toggle_sidebar(&a.sc) == .None { a.mb.changed = true }
					case .Collapse_Overview,.Collapse_Subscription,.Collapse_Charts,.Collapse_Detail:
						toggle_collapsed(a, ds.collapse_panel(hit))
					case .None,.Settings,.Refresh,.Group,.Group_Prev,.Latest,.Gran_15m,.Gran_1h,.Gran_6h,.Gran_Day:
						a.mb.toolbar = hit
					}
					a.mb.inputs += 1
				}
				a.tool_pressed = .None
				return
			}
		}
	}
	k: dst.Pointer_Kind
	switch e.kind {
	case .Enter:
		k = .Enter
	case .Leave:
		k = .Leave
	case .Move:
		k = .Move
	case .Down:
		k = .Down
	case .Drag:
		k = .Drag
	case .Up:
		k = .Up
	}
	pre := ds.observe(&a.sc).state
	before := pre.range
	// A release that completes a click on All, judged before dispatch.
	all_click := false
	if k == .Up && pre.press.valid && pre.press.target.kind == .Provider && pre.press.target.index == 0 &&
	   pre.press.generation == pre.generation {
		if p, perr := ds.pick(&a.sc, e.x, e.y); perr == .None {
			all_click = p.target.kind == .Provider && p.target.index == 0
		}
	}
	out, err := ds.on_pointer(&a.sc, k, e.x, e.y)
	if err == .None && out.reject == .None {
		remember_provider(a, pre.provider, all_click)
		st := ds.observe(&a.sc).state
		if out.period != 0 {a.mb.period_days = out.period*dst.days(st)}
		if a.sc.src.history_days > 0 && (st.range != before || (k == .Up && st.range == .Today && st.focus == {.Range, 0})) {
			a.mb.toolbar = .Latest
		}
	}
	if k == .Up && err == .None && out.reject == .None {
		a.scope.panel_order = ds.observe(&a.sc).state.order
	}
	hook_outcome(a, out, err, .Input)
}

@(private = "file")
h_scroll :: proc(w: ^win.Window, user: rawptr, e: win.Scroll) {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault || panel_active_now(a) {
		return
	}
	out, err := ds.on_wheel(&a.sc, e.x, e.y, e.dx, e.dy, e.precise, .Shift in e.modifiers)
	hook_outcome(a, out, err, .Input)
}

@(private = "file")
h_key :: proc(w: ^win.Window, user: rawptr, e: win.Key) -> bool {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault || e.kind != .Down {
		return false
	}
	if panel_active_now(a) {
		// Finding 3: decode from key_code/modifiers only; never e.event.
		key, captured := decode_panel_key(e.key_code, e.modifiers, e.kind)
		if !captured { return false }
		if !settings_submitted(a) {
			// Text edits typed before the first frame is submitted (or while a new
			// one is in flight) are queued against the current panel, not lost.
			if (key.kind == .Digit || key.kind == .Dot || key.kind == .Backspace) && a.panel_present &&
			   !a.panel.usage_open && a.settings_w >= SETTINGS_MIN_WIDTH && a.settings_h >= SETTINGS_MIN_HEIGHT && settings_size_current(a) {
				k := key
				k.attempt, k.epoch, k.geometry = a.serial, a.panel.interaction_epoch, a.settings_geometry
				k.usage_open, k.submitted_focus, k.submitted_draft_focus = false, a.panel.usage_focus, a.panel.focus
				a.mb.inputs += 1
				_ = panel_enqueue_key(&a.mb, k)
			}
			return true
		}
		// The enlarge-only frame contains no editable or activatable controls.
		// Consume captured keys without sending them to the host's retained draft.
		if a.settings_submitted_w < SETTINGS_MIN_WIDTH || a.settings_submitted_h < SETTINGS_MIN_HEIGHT { return true }
		if a.settings_submitted_panel.usage_open {
			p := &a.settings_submitted_panel
			// Earlier navigation in this mailbox has not reached the host yet.
			focus := p.usage_focus
			for i in 0 ..< int(a.mb.panel_key_count) {
				queued := a.mb.panel_keys[i]
				if (queued.kind == .Tab || queued.kind == .Back_Tab) && queued.usage_id != 0 {
					focus = queued.usage_id
				}
			}
			if key.kind == .Tab || key.kind == .Back_Tab {
				id := int(focus)
				// Map control IDs to painted order.
				if id == USAGE_BUDGET_ICON { id = USAGE_ALL }
				else if id == USAGE_BUDGET_PERCENT { id = USAGE_NONE }
				else if id == USAGE_ALL { id = USAGE_BUDGET_ICON }
				else if id == USAGE_NONE { id = USAGE_BUDGET_PERCENT }
				step := 1 if key.kind == .Tab else -1
				if id == 0 && step < 0 { id = 1 }
				for _ in 0 ..< USAGE_BACK {
					id = (id - 1 + step + USAGE_BACK) % USAGE_BACK + 1
					target := id
					if id == USAGE_ALL { target = USAGE_BUDGET_ICON }
					else if id == USAGE_NONE { target = USAGE_BUDGET_PERCENT }
					else if id == USAGE_BUDGET_ICON { target = USAGE_ALL }
					else if id == USAGE_BUDGET_PERCENT { target = USAGE_NONE }
					r := usage_bounds(u8(target),a.settings_submitted_w,a.settings_submitted_h)
					if r.width > 0 && r.height > 0 && usage_enabled(p,u8(target)) {key.usage_id = u8(target); break}
				}
			} else if key.kind == .Space || key.kind == .Return {
				// Navigation queued since the submitted frame has not been painted.
				// Do not activate either the old or the proposed focus in that batch.
				if focus != p.usage_focus {return true}
				if !usage_enabled(p, focus) {return true}
				// A hidden (zero-bounds) control is never activated from the keyboard.
				if r := usage_bounds(focus,a.settings_submitted_w,a.settings_submitted_h); r.width <= 0 || r.height <= 0 {return true}
				key.usage_id = focus
			}
		}
		if !a.settings_submitted_panel.usage_open && (key.kind == .Space || key.kind == .Return) {
			// Budget & sources page: a focused General button that is hidden
			// (zero bounds) or disabled is never activated from the keyboard.
			if focus := a.settings_submitted_panel.usage_focus; is_general(focus) || focus == SOURCES_CHANGE {
				r := general_bounds(focus, a.settings_submitted_w, a.settings_submitted_h)
				if r.width <= 0 || r.height <= 0 || !usage_enabled(&a.settings_submitted_panel, focus) {return true}
			}
		}
		a.mb.inputs += 1
		_ = enqueue_submitted_key(a, key)
		return true
	}
	mods: dst.Mods
	if .Shift in e.modifiers {
		mods += {.Shift}
	}
	if .Control in e.modifiers {
		mods += {.Control}
	}
	if .Option in e.modifiers {
		mods += {.Option}
	}
	if .Command in e.modifiers {
		mods += {.Command}
	}
	pre := ds.observe(&a.sc).state
	before := pre.range
	all_key := pre.focus.kind == .Provider && pre.focus.index == 0 && dst.key_action(e.key_code, mods, e.is_repeat) == .Activate
	out, err := ds.on_key(&a.sc, e.key_code, mods, e.is_repeat)
	if err == .None && out.reject == .None { remember_provider(a, pre.provider, all_key) }
	if err == .None && out.reject == .Ignored && mods == {} && (e.key_code == 123 || e.key_code == 124) {
		// Left/Right arrow with no chart bar or filter control focused cycles Agents/Models/Machines.
		if a.mb.toolbar == .None {
			a.mb.toolbar = .Group_Prev if e.key_code == 123 else .Group
			a.tool_generation = ds.observe(&a.sc).state.generation
			a.mb.inputs += 1
			return true
		}
	}
	if err == .None && out.reject == .None && ds.observe(&a.sc).state.range != before && a.sc.src.history_days > 0 { a.mb.toolbar = .Latest }
	return hook_outcome(a, out, err, .Input) && out.reject == .None
}

@(private = "file")
h_focus :: proc(w: ^win.Window, user: rawptr, active: bool) {
	a := attempt_of(user, w)
	if a != nil && !active {
		// Focus loss ends every in-progress press, on either page.
		a.tool_pressed = .None
		a.usage_pressed = 0
		a.settings_pressed = .None
	}
	if a == nil || a.mb.fault {
		return
	}
	// Always forward activation: a window focused while Settings is active must
	// not return to the dashboard believing it is still inactive.
	out, err := ds.on_active(&a.sc, active)
	hook_outcome(a, out, err, .Input)
}

// The adapter's init/draw/close trio plus the empty-slot auxiliary hooks.
@(private = "package")
attempt_hooks :: proc() -> win.Hooks {
	h := gp.hooks()
	h.resize = h_resize
	h.first_mouse = h_first_mouse
	h.pointer = h_pointer
	h.scroll = h_scroll
	h.key = h_key
	h.focus = h_focus
	return h
}

// ---- content ----------------------------------------------------------------------

// Applies the accepted snapshot to the attempt's one scene.
@(private = "package")
drain_group :: proc(a: ^Attempt) {
	act := a.mb.toolbar
	if act != .Group && act != .Group_Prev && act != .Gran_15m && act != .Gran_1h && act != .Gran_6h && act != .Gran_Day { return }
	a.mb.toolbar = .None
	sc := a.scope
	if sc.s.phase != .Live || sc.s.quitting || a.mb.fault || a.mb.closed || a.mb.quit ||
	   panel_active_now(a) || !sc.have_accepted || sc.accepted.content != .Ready ||
	   a.tool_generation != ds.observe(&a.sc).state.generation { return }
	prev_group := a.grouping
	prev_gran := a.granularity
	#partial switch act {
	case .Group:      a.grouping = ds.Grouping((int(prev_group) + 1) % len(ds.Grouping))
	case .Group_Prev: a.grouping = ds.Grouping((int(prev_group) + len(ds.Grouping) - 1) % len(ds.Grouping))
	case .Gran_15m:   a.granularity = .Min15
	case .Gran_1h:    a.granularity = .Hourly
	case .Gran_6h:    a.granularity = .SixHour
	case .Gran_Day:   a.granularity = .Daily
	}
	if a.grouping == prev_group && a.granularity == prev_gran { return }
	requested := a.grouping
	// A regroup chosen by the user drops the saved provider, not reapplies it.
	was_applied := a.view_applied
	if requested != prev_group { a.view_applied = true }
	if apply_content(a,&sc.accepted,sc.allocator) != .None {
		a.grouping = prev_group
		a.granularity = prev_gran
		a.view_applied = was_applied
		return
	}
	if requested != prev_group {
		a.user_grouping = requested
		set_view_key(&sc.view_state, requested, "")
	}
	a.mb.changed = true
}

@(private = "package")
ready_projection :: proc(s: ^Snapshot, grouping: type_of(s.source.grouping), granularity: ds.Granularity = .Daily) -> type_of(s.source) {
	input := s.source
	input.grouping = grouping
	input.granularity = granularity
	input.budget = {configured = s.tray.budget.present, measured = s.tray.sample.present,
	                weekly = s.tray.cycle.kind == .Weekly, spend = s.tray.sample.spend, limit = s.tray.budget.value}
	if s.tray.cycle.kind == .CustomHours {input.budget.custom_hours = u32(s.tray.cycle.hours)}
	if s.tray.response_present {
		input.subscriptions.count = 0
		for provider in s.tray.providers {
			if input.subscriptions.count >= len(input.subscriptions.items) { break }
			percent :: proc(w: tray_data.Window) -> i16 {
				if !w.present || !w.remaining.present || math.is_nan(w.remaining.value) || math.is_inf(w.remaining.value) { return -1 }
				return i16(math.round(clamp(w.remaining.value,0,100)))
			}
			i := input.subscriptions.count
			item := ds.Subscription{u8(provider.key),-1,-1,provider.status != .Ok}
			if provider.status == .Ok || provider.status == .Stale {
				if provider.key == .Kiro {
					c := provider.credits
					if c.present && c.enabled && c.used.present && c.used.value >= 0 && !math.is_nan(c.used.value) {
						// Overage (> 100% used) shows 0% remaining, never a negative.
						item.weekly_or_credit = i16(math.round(100-min(c.used.value,100)))
					}
				} else {
					item.weekly_or_credit, item.five_hour = percent(provider.weekly), percent(provider.five_hour)
				}
			}
			input.subscriptions.items[i] = item
			input.subscriptions.count += 1
		}
	}
	return input
}

@(private = "file")
restore_attempt_filters :: proc(a: ^Attempt) {
	if a.scope == nil { return }
	if !a.filter_applied && a.scope.filter_state.valid {
		a.filter_applied = true
		f := a.scope.filter_state
		if f.range <= u8(dst.Range.Days30) {
			_ = ds.select_range(&a.sc, dst.Range(f.range))
		}
		if f.sidebar_folded {
			_ = ds.toggle_sidebar(&a.sc)
		}
	}
	// After the range, and never against a fallback grouping's catalog. A
	// missing key stays saved for a later window.
	v := &a.scope.view_state
	if !a.view_applied && v.valid && v.grouping == a.grouping {
		a.view_applied = true
		if v.key_len > 0 {
			_, _ = ds.select_provider(&a.sc, view_key(v))
		}
	}
}

// Record the provider after a user action. `all_activated` records All even
// when it was already selected (the saved key was missing from the catalog).
@(private = "file")
remember_provider :: proc(a: ^Attempt, before: i64, all_activated: bool) {
	if a.scope == nil { return }
	st := ds.observe(&a.sc).state
	if st.status != .Ready || a.grouping != a.user_grouping { return }
	if st.provider == before && !all_activated { return }
	key := ""
	cat := ds.catalog(&a.sc)
	if st.provider > 0 && st.provider <= i64(len(cat)) {
		key = cat[st.provider - 1]
	}
	set_view_key(&a.scope.view_state, a.grouping, key)
}

@(private = "file")
toggle_collapsed :: proc(a: ^Attempt, panel: po.Panel) {
	if ds.toggle_panel(&a.sc, panel) != .None { return }
	a.mb.changed = true
	if a.scope == nil { return }
	v := &a.scope.view_state
	if !v.valid {
		set_view_key(v, a.user_grouping, "")
	}
	v.collapsed = ds.observe(&a.sc).state.collapsed
}

@(private = "package")
apply_content :: proc(a: ^Attempt, s: ^Snapshot, allocator: mem.Allocator) -> ds.Error {
	switch s.content {
	case .Ready:
		if sc := a.scope; sc != nil && sc.has_admitted_source {
			// The admitted source is valid only for the accepted revision and the
			// grouping it was built for; anything else is stale.
			if sc.admitted_revision == sc.accepted.revision && sc.admitted_revision == s.revision && sc.admitted_source.grouping == a.grouping && sc.admitted_source.granularity == a.granularity {
				// Transfer is single-use: replace_source_data consumes it either way.
				err := ds.replace_source_data(&a.sc, &sc.admitted_source)
				sc.admitted_source = {}
				sc.has_admitted_source = false
				sc.admitted_revision = 0
				if err == .None { restore_attempt_filters(a) }
				return err
			}
			drop_admitted_source(sc)
		}
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena, allocator, allocator)
		defer mem.dynamic_arena_destroy(&arena)
		scratch := mem.dynamic_arena_allocator(&arena)
		for {
			input, ok := sanitized_projection(s, a.grouping, scratch, a.granularity)
			if !ok {
				return .Alloc
			}
			err := ds.replace_source(&a.sc, input, scratch)
			// An unadmitted key in a non-default grouping falls back to Agents
			// rather than failing the application and closing the window.
			if err == .None || a.grouping == .Agents || err == .Alloc || err == .Closed || err == .Busy {
				if err == .None { restore_attempt_filters(a) }
				return err
			}
			a.grouping = .Agents
		}
	case .Loading:
		return ds.set_status(&a.sc, .Loading, s.reason)
	case .Error:
		return ds.set_status(&a.sc, .Error, s.reason)
	}
	return .Rejected
}

// ---- lifetime ---------------------------------------------------------------------

@(private = "package")
Prepare_Result :: struct {
	ok:    bool,
	code:  Error,
	scene: ds.Error,
	paint: gp.Error,
}

// Prepares an unissued attempt. On failure every acquired resource is released in
// reverse order and nothing remains in the scope.
@(private = "package")
prepare_attempt :: proc(sc: ^Scope, serial: u64) -> (r: Prepare_Result) {
	a, aerr := new(Attempt, sc.allocator)
	if aerr != nil || a == nil {
		return Prepare_Result{code = .Allocation}
	}
	a.scope = sc
	a.serial = serial
	unwind :: proc(sc: ^Scope, a: ^Attempt) {
		if a.settings_ready {
			gp.destroy(&a.settings_painter)
			a.settings_ready = false
		}
		if a.settings_win_ready {
			ui.window_close(&a.settings_win)
			a.settings_win_ready = false
		}
		if a.painter_ready {
			dp.destroy(&a.painter)
		}
		if a.scene_ready {
			ds.destroy(&a.sc)
		}
		free(a, sc.allocator)
	}
	if e := ds.init_resident(&a.sc, WINDOW_WIDTH, WINDOW_HEIGHT, 1, sc.allocator); e != .None {
		r = Prepare_Result{code = .Scene, scene = e}
		unwind(sc, a)
		return
	}
	a.scene_ready = true
	a.sc.quad_budget = MAX_QUADS
	a.sc.st.order = sc.panel_order
	if sc.filter_state.valid {
		a.grouping = sc.filter_state.grouping
		a.granularity = sc.filter_state.granularity
	}
	a.user_grouping = a.grouping
	a.sc.st.collapsed = sc.view_state.collapsed
	if e := apply_content(a, &sc.accepted, sc.allocator); e != .None {
		r = Prepare_Result{code = .Scene, scene = e}
		unwind(sc, a)
		return
	}
	if e := dp.init(&a.painter, .Window, gp.Config{max_quads = MAX_QUADS, max_labels = MAX_LABELS}, sc.allocator); e != .None {
		r = Prepare_Result{code = .Paint, paint = e}
		unwind(sc, a)
		return
	}
	a.painter_ready = true
	// Separate attempt-owned settings painter: its own generation stream,
	// never disturbing dashboard_paint's. CPU reservation only; binds at
	// first settings draw. Destroyed in h_close and idempotently here.
	if e := gp.init(&a.settings_painter, gp.Config{max_quads = SETTINGS_MAX_QUADS, max_labels = PANEL_MAX_LABELS}, sc.allocator); e != .None {
		r = Prepare_Result{code = .Paint, paint = e}
		unwind(sc, a)
		return
	}
	a.settings_ready = true
	ui.window_init(&a.settings_win, sc.allocator)
	a.settings_win_ready = true
	a.settings_w, a.settings_h, a.settings_scale = WINDOW_WIDTH, WINDOW_HEIGHT, 1
	if sc.have_panel {
		a.panel = sc.panel_cur
		a.panel_present = true
	}
	if !commit_settings_scene(a, WINDOW_WIDTH, WINDOW_HEIGHT) {
		r = Prepare_Result{code = .Paint, paint = .Bad_Input}
		unwind(sc, a)
		return
	}
	a.host = gp.Host {
		user     = a,
		on_init  = h_init,
		on_close = h_close,
		draw     = h_draw,
	}
	if e := dp.attach(&a.painter, &a.host); e != .None {
		r = Prepare_Result{code = .Paint, paint = e}
		unwind(sc, a)
		return
	}
	sc.attempt = a
	return Prepare_Result{ok = true}
}

// Releases a retired or unissued attempt. Only after its Ended callback returned (or
// never issued). Destroys the painter while Host and scene remain valid.
@(private = "package")
release_attempt :: proc(sc: ^Scope) {
	a := sc.attempt
	if a == nil {
		return
	}
	sc.attempt = nil
	if a.mb.draws > max(u64) - sc.report.draws {
		sc.report.draws = max(u64)
		sc.report.counter_overflow = true
	} else {
		sc.report.draws += a.mb.draws
	}
	// Finding 1 (second half): idempotent settings-painter destroy covers
	// unissued / init-rejected rollbacks where h_close never ran.
	if a.ax_attached {
		_ = ax.detach(&a.ax_bridge)
		a.ax_attached = false
	}
	gp.destroy(&a.settings_painter)
	a.settings_ready = false
	if a.settings_win_ready {
		ui.window_close(&a.settings_win)
		a.settings_win_ready = false
	}
	if a.painter_ready {
		dp.destroy(&a.painter)
	}
	if a.scene_ready {
		ds.destroy(&a.sc)
	}
	free(a, sc.allocator)
}
