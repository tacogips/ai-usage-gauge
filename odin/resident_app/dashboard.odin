#+build darwin
package resident_app

// One dashboard attempt: scene, painter, Gekko host and the hook mailbox. The
// attempt record is heap allocated with the scope allocator and keeps one stable
// address from preparation until the matching Ended callback has returned and the
// scope releases it. Hooks only record facts and request a stop; they never run a
// driver, publish the tray or free owners.

import "core:mem"
import ds "../dashboard_scene"
import dst "../dashboard_scene/state"
import dp "../dashboard_paint"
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
	panel_keys:       [PANEL_MAX_KEYS]Panel_Key,
	panel_key_count:  u8,
	panel_overflow:   bool,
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
	settings_committed_w, settings_committed_h: f64,
	host:                                    gp.Host,
	sc:                                      ds.Scene,
	win:                                     ^win.Window,
	scene_ready, painter_ready:              bool,
	mb:                                      Mailbox,
	panel:                                   Settings_Panel,
	panel_present:                           bool,
	settings_w, settings_h, settings_scale:  f64,
	panel_label_text:                        [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8,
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
	a.win = w
	a.mb.init_accepted += 1
	return true
}

@(private = "file")
h_close :: proc(host: ^gp.Host, w: ^win.Window, reason: win.Reason) {
	a := attempt_of(host, w)
	if a == nil || a.win != w {
		return
	}
	a.mb.close_calls += 1
	a.mb.closed = true
	a.mb.close_reason = reason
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

// commit_settings_scene (re)commits the dedicated settings ui.Window
// with a full-viewport dark background fill at the given logical size.
// Near-white settings labels are painted over this dark scene only --
// never over the light-themed dashboard scene (B4).
@(private = "package")
commit_settings_scene :: proc(a: ^Attempt, width: f64, height: f64) -> bool {
	if !a.settings_win_ready { return false }
	vp := ui.Rect{left = 0, top = 0, width = f32(width), height = f32(height)}
	if ui.begin_frame(&a.settings_win, vp) != .None { return false }
	if ui.add_decoration(&a.settings_win, vp, .Ordinary, ui.Color{0.07, 0.08, 0.1, 1}) != .None {
		ui.abort_frame(&a.settings_win)
		return false
	}
	_, err := ui.commit_frame(&a.settings_win)
	if err != .None { return false }
	a.settings_committed_w, a.settings_committed_h = width, height
	return true
}

@(private = "package")
draw_settings_page :: proc(a: ^Attempt, frame: win.Frame) -> gp.Error {
	if a.settings_gen == max(u64) { return .Capacity }
	if !a.settings_win_ready { return .Bad_Input }
	// Recommit when the viewport moved (resize while panel active).
	if frame.metrics.width != a.settings_committed_w || frame.metrics.height != a.settings_committed_h {
		if !commit_settings_scene(a, frame.metrics.width, frame.metrics.height) { return .Bad_Input }
	}
	labels, n := settings_labels(&a.panel, frame.metrics.width, frame.metrics.height, &a.panel_label_text)
	a.settings_gen += 1
	return gp.draw(&a.settings_painter, frame, gp.Scene{
		scene = &a.settings_win,
		generation = a.settings_gen,
		width = frame.metrics.width,
		height = frame.metrics.height,
		scale = frame.metrics.scale,
		clear = {0.07, 0.08, 0.1, 1},
		labels = labels[:n],
	})
}

@(private = "file")
h_draw :: proc(host: ^gp.Host, w: ^win.Window, frame: win.Frame) -> bool {
	a := attempt_of(host, w)
	if a == nil || a.mb.fault || a.win != w {
		return false
	}
	if panel_active_now(a) {
		if !a.settings_ready {
			a.mb.fault_paint = .Bad_Input
			a.mb.fault = true
			a.mb.fault_code = .Paint
			a.mb.fault_stage = .Draw
			return false
		}
		if e := draw_settings_page(a, frame); e != .None {
			a.mb.fault_paint = e
			a.mb.fault = true
			a.mb.fault_code = .Paint
			a.mb.fault_stage = .Draw
			return false
		}
		a.mb.draws += 1
		a.mb.last_draw = u64(frame.sequence)
		return true
	}
	if e := dp.draw(&a.painter, &a.sc, frame); e != .None {
		a.mb.fault_paint = e
		a.mb.fault = true
		a.mb.fault_code = .Paint
		a.mb.fault_stage = .Draw
		return false
	}
	a.mb.draws += 1
	a.mb.last_draw = u64(frame.sequence)
	return true
}

@(private = "file")
h_resize :: proc(w: ^win.Window, user: rawptr, m: win.Metrics) {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault {
		return
	}
	a.mb.resizes += 1
	// Finding 2: always forward to the dashboard scene, even while the
	// settings page suppresses dashboard inputs, so returning via Back does
	// not fail metrics_match in dp.draw. The settings viewport tracks the
	// same metrics alongside it.
	a.settings_w, a.settings_h, a.settings_scale = m.width, m.height, m.scale
	prior := a.mb.changed
	out, err := ds.on_resize(&a.sc, m.width, m.height, m.scale, m.pixel_w, m.pixel_h)
	hook_outcome(a, out, err, .Resize, true)
	// Never request display from resize: Gekko owns geometry invalidation.
	a.mb.changed = prior
}

@(private = "file")
h_pointer :: proc(w: ^win.Window, user: rawptr, e: win.Pointer) {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault || panel_active_now(a) {
		return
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
	out, err := ds.on_pointer(&a.sc, k, e.x, e.y)
	hook_outcome(a, out, err, .Input)
}

@(private = "file")
h_scroll :: proc(w: ^win.Window, user: rawptr, e: win.Scroll) {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault || panel_active_now(a) {
		return
	}
	out, err := ds.on_wheel(&a.sc, e.x, e.y, e.dx, e.dy, e.precise)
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
		a.mb.inputs += 1
		_ = panel_enqueue_key(&a.mb, key)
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
	out, err := ds.on_key(&a.sc, e.key_code, mods, e.is_repeat)
	return hook_outcome(a, out, err, .Input) && out.reject == .None
}

@(private = "file")
h_focus :: proc(w: ^win.Window, user: rawptr, active: bool) {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault || panel_active_now(a) {
		return
	}
	out, err := ds.on_active(&a.sc, active)
	hook_outcome(a, out, err, .Input)
}

// The adapter's init/draw/close trio plus the empty-slot auxiliary hooks.
@(private = "package")
attempt_hooks :: proc() -> win.Hooks {
	h := gp.hooks()
	h.resize = h_resize
	h.pointer = h_pointer
	h.scroll = h_scroll
	h.key = h_key
	h.focus = h_focus
	return h
}

// ---- content ----------------------------------------------------------------------

// Applies the accepted snapshot to the attempt's one scene.
@(private = "package")
apply_content :: proc(a: ^Attempt, s: ^Snapshot, allocator: mem.Allocator) -> ds.Error {
	switch s.content {
	case .Ready:
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena, allocator, allocator)
		defer mem.dynamic_arena_destroy(&arena)
		return ds.replace_source(&a.sc, s.source, mem.dynamic_arena_allocator(&arena))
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
	if e := ds.init(&a.sc, WINDOW_WIDTH, WINDOW_HEIGHT, 1, sc.allocator); e != .None {
		r = Prepare_Result{code = .Scene, scene = e}
		unwind(sc, a)
		return
	}
	a.scene_ready = true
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
	if e := gp.init(&a.settings_painter, gp.Config{max_quads = MAX_QUADS, max_labels = PANEL_MAX_LABELS}, sc.allocator); e != .None {
		r = Prepare_Result{code = .Paint, paint = e}
		unwind(sc, a)
		return
	}
	a.settings_ready = true
	ui.window_init(&a.settings_win, sc.allocator)
	a.settings_win_ready = true
	a.settings_w, a.settings_h, a.settings_scale = WINDOW_WIDTH, WINDOW_HEIGHT, 1
	if !commit_settings_scene(a, WINDOW_WIDTH, WINDOW_HEIGHT) {
		r = Prepare_Result{code = .Paint, paint = .Bad_Input}
		unwind(sc, a)
		return
	}
	if sc.have_panel {
		a.panel = sc.panel_cur
		a.panel_present = true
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
