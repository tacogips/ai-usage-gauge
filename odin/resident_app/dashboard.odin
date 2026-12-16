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
import win "gekko:window"

when ODIN_TEST {
	// Test seam: refuse Host.on_init for this attempt serial after real binding.
	@(private = "package")
	test_refuse_init_serial: u64

	// Test observation seam: the scope of the running `run`, valid only between its
	// start and return and only on the main thread inside callbacks.
	@(private = "package")
	test_scope: ^Scope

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
}

@(private = "package")
Attempt :: struct {
	scope:                                   ^Scope,
	serial:                                  u64,
	painter:                                 dp.Painter,
	host:                                    gp.Host,
	sc:                                      ds.Scene,
	win:                                     ^win.Window,
	scene_ready, painter_ready:              bool,
	mb:                                      Mailbox,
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
	a.win = nil
}

@(private = "file")
h_draw :: proc(host: ^gp.Host, w: ^win.Window, frame: win.Frame) -> bool {
	a := attempt_of(host, w)
	if a == nil || a.mb.fault || a.win != w {
		return false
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
	prior := a.mb.changed
	out, err := ds.on_resize(&a.sc, m.width, m.height, m.scale, m.pixel_w, m.pixel_h)
	hook_outcome(a, out, err, .Resize, true)
	// Never request display from resize: Gekko owns geometry invalidation.
	a.mb.changed = prior
}

@(private = "file")
h_pointer :: proc(w: ^win.Window, user: rawptr, e: win.Pointer) {
	a := attempt_of(user, w)
	if a == nil || a.mb.fault {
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
	if a == nil || a.mb.fault {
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
	if a == nil || a.mb.fault {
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
	if a.painter_ready {
		dp.destroy(&a.painter)
	}
	if a.scene_ready {
		ds.destroy(&a.sc)
	}
	free(a, sc.allocator)
}
