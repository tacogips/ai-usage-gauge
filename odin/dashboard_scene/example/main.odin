package main

// Runnable macOS window example for the dashboard scene. Quads AND labels are
// drawn by Gekko's scene painter through odin/dashboard_paint; this file never
// touches a renderer, command buffer, encoder, render pass or native object.
//
// Interactive: hover and click bars, Tab/arrow keys, scroll, resize. Cmd+Q or
// Escape-on-idle closes.
//
// Verification builds (check.py of dashboard_paint):
//   -define:DASHBOARD_PAINT_SMOKE=true         populated Japanese sample, no
//        activation, closes itself after a bounded number of frames and prints
//        one structured marker.
//   -define:DASHBOARD_PAINT_REJECT_INIT=true   (with smoke) fails the second
//        sample allocation so the init rejection path is exercised.

import "core:fmt"
import "core:mem"
import "core:os"
import scene ".."
import dst "../state"
import uw "../../usage_windows"
import dp "../../dashboard_paint"
import gp "../../../vendor/gekko/scene_paint"
import win "../../../vendor/gekko/window"

DASHBOARD_PAINT_SMOKE :: #config(DASHBOARD_PAINT_SMOKE, false)
DASHBOARD_PAINT_REJECT_INIT :: #config(DASHBOARD_PAINT_REJECT_INIT, false)

MAX_FILLS :: 8192
MAX_LABELS :: 8192
SMOKE_CLOSE_AFTER :: 4 // close from the draw after this many encoded frames
SMOKE_MAX_DRAWS :: 12 // hard bound on draw callbacks

App :: struct {
	w:         ^win.Window,
	scene:     scene.Scene,
	painter:   dp.Painter,
	host:      gp.Host,
	ready:     bool,
	failed:    bool,
	suspended: bool, // metrics not yet (or no longer) valid for the scene
	data:      Sample,
	fault:     Fault,
	// smoke accounting
	inits:     int,
	closes:    int,
	frames:    int,
	draws:     int,
	defers:    int,
}

app: App

// Every allocation the example owns goes through this tracked allocator,
// explicitly, so the accounting does not depend on the context a host callback
// runs with. main reports leaks and bad frees and exits nonzero.
track: mem.Tracking_Allocator
tracked: mem.Allocator

// ---- synthetic data (the example never reads user files) ------------------

Sample :: struct {
	days:     []uw.DayBoundary,
	offsets:  []uw.OffsetSegment,
	sessions: []uw.SessionRecord,
}

// A wrapper that fails exactly the `fail_at`-th allocation made through it.
Fault :: struct {
	backing:  mem.Allocator,
	count:    int,
	fail_at:  int,
	consumed: int,
}

fault_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_ptr: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.count == f.fail_at {
			f.consumed += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

sample_make :: proc(allocator: mem.Allocator) -> (s: Sample, ok: bool) {
	days, derr := make([]uw.DayBoundary, 30, allocator)
	if derr != nil {
		return {}, false
	}
	s.days = days
	for i in 0 ..< 30 {
		d := uw.Date{2026, 3, u8(2 + i)}
		start := uw.date_ordinal(d) * 86400
		s.days[i] = uw.DayBoundary{d, uw.Instant{secs = start}, uw.Instant{secs = start + 86400}}
	}
	offsets, oerr := make([]uw.OffsetSegment, 1, allocator)
	if oerr != nil {
		delete(s.days, allocator)
		return {}, false
	}
	s.offsets = offsets
	s.offsets[0] = uw.OffsetSegment{s.days[0].start, s.days[29].end, 0}
	when DASHBOARD_PAINT_SMOKE {
		// Populated, with Japanese provider and model text, so the smoke
		// frames carry real fitted labels.
		rows, rerr := make([]uw.SessionRecord, 3, allocator)
		if rerr != nil {
			delete(s.offsets, allocator)
			delete(s.days, allocator)
			return {}, false
		}
		s.sessions = rows
		names := [3]string{"日本語プロバイダ", "claude", "日本語プロバイダ"}
		for i in 0 ..< 3 {
			cost, _ := uw.decimal_parse("1.25")
			ord := uw.date_ordinal(uw.Date{2026, 3, u8(10 + i)})
			s.sessions[i] = uw.SessionRecord {
				timestamp = uw.Instant{secs = ord * 86400 + 3600},
				agent = names[i],
				model = "モデル",
				cost = cost,
				input_tokens = 1000 * u64(i + 1),
				output_tokens = 500,
				quality = .Timestamped,
				machine = "local",
			}
		}
	}
	// Interactive sample has no sessions: the scene shows its Empty state.
	return s, true
}

sample_destroy :: proc(s: ^Sample, allocator: mem.Allocator) {
	delete(s.days, allocator)
	delete(s.offsets, allocator)
	delete(s.sessions, allocator)
	s^ = {}
}

input :: proc(s: Sample) -> scene.Source_Input {
	return scene.Source_Input{table = uw.DayTable{days = s.days}, offsets = s.offsets, sessions = s.sessions, end = s.days[29].end}
}

sample_allocator :: proc(a: ^App) -> mem.Allocator {
	when DASHBOARD_PAINT_REJECT_INIT {
		a.fault = Fault {
			backing = tracked,
			fail_at = 2, // days succeeds, offsets fails
		}
		return mem.Allocator{procedure = fault_proc, data = &a.fault}
	} else {
		return tracked
	}
}

// ---- host callbacks ---------------------------------------------------------

app_of :: proc(user: rawptr) -> ^App {
	h := (^gp.Host)(user)
	return (^App)(h.user)
}

fail :: proc(a: ^App, what: string) {
	fmt.eprintln("dashboard example:", what)
	a.failed = true
	if a.w != nil {
		win.request_close(a.w)
	}
}

on_init :: proc(h: ^gp.Host, w: ^win.Window) -> bool {
	a := (^App)(h.user)
	a.inits += 1
	a.w = w
	a.suspended = true // metrics are unpublished until the first resize
	if scene.init(&a.scene, 1024, 760, 1, tracked) != .None {
		a.w = nil
		return false
	}
	alloc := sample_allocator(a)
	s, ok := sample_make(alloc)
	if !ok {
		scene.destroy(&a.scene)
		a.w = nil
		return false
	}
	a.data = s
	if scene.replace_source(&a.scene, input(a.data)) != .None {
		sample_destroy(&a.data, alloc)
		scene.destroy(&a.scene)
		a.w = nil
		return false
	}
	a.ready = true
	return true
}

on_close :: proc(h: ^gp.Host, w: ^win.Window, reason: win.Reason) {
	a := (^App)(h.user)
	a.closes += 1
	if a.ready {
		scene.destroy(&a.scene)
		sample_destroy(&a.data, sample_alloc_for_free(a))
		a.ready = false
	}
	a.w = nil
}

// Memory is always released with the allocator that produced it. The fault
// wrapper forwards frees to its backing allocator, so the wrapper is correct.
sample_alloc_for_free :: proc(a: ^App) -> mem.Allocator {
	when DASHBOARD_PAINT_REJECT_INIT {
		return mem.Allocator{procedure = fault_proc, data = &a.fault}
	} else {
		return tracked
	}
}

settle :: proc(a: ^App, out: scene.Outcome, err: scene.Error) {
	if err != .None && err != .Rejected {
		fail(a, fmt.tprint("scene error", err))
		return
	}
	if out.reject == .Exhausted {
		fail(a, "generation exhausted")
		return
	}
	if out.quit {
		win.request_close(a.w)
		return
	}
	if !a.suspended {
		win.request_display(a.w)
	}
}

h_resize :: proc(w: ^win.Window, user: rawptr, m: win.Metrics) {
	a := app_of(user)
	if !a.ready {return}
	out, err := scene.on_resize(&a.scene, m.width, m.height, m.scale, m.pixel_w, m.pixel_h)
	if err != .None {
		fail(a, fmt.tprint("resize transaction", err))
		return
	}
	if out.reject == .Invalid {
		// Metrics the scene cannot represent: keep the committed scene and
		// wait for a valid geometry.
		a.suspended = true
		return
	}
	if out.reject != .None {
		fail(a, "resize rejected")
		return
	}
	vp := scene.observe(&a.scene).state.vp
	if f64(vp.w) != m.width || f64(vp.h) != m.height || f64(vp.scale) != m.scale || vp.w * vp.scale != i64(m.pixel_w) || vp.h * vp.scale != i64(m.pixel_h) {
		fail(a, "committed viewport disagrees with window metrics")
		return
	}
	a.suspended = false
	win.request_display(a.w)
}

h_pointer :: proc(w: ^win.Window, user: rawptr, e: win.Pointer) {
	a := app_of(user)
	if !a.ready || a.suspended {return}
	kind: dst.Pointer_Kind
	switch e.kind {
	case .Enter:
		kind = .Enter
	case .Leave:
		kind = .Leave
	case .Move:
		kind = .Move
	case .Down:
		kind = .Down
	case .Drag:
		kind = .Drag
	case .Up:
		kind = .Up
	}
	out, err := scene.on_pointer(&a.scene, kind, e.x, e.y)
	settle(a, out, err)
}

h_scroll :: proc(w: ^win.Window, user: rawptr, e: win.Scroll) {
	a := app_of(user)
	if !a.ready || a.suspended {return}
	out, err := scene.on_wheel(&a.scene, e.x, e.y, e.dx, e.dy, e.precise)
	settle(a, out, err)
}

h_key :: proc(w: ^win.Window, user: rawptr, e: win.Key) -> bool {
	a := app_of(user)
	if !a.ready || a.suspended || e.kind != .Down {
		return false
	}
	mods: dst.Mods
	if .Shift in e.modifiers {mods += {.Shift}}
	if .Control in e.modifiers {mods += {.Control}}
	if .Option in e.modifiers {mods += {.Option}}
	if .Command in e.modifiers {mods += {.Command}}
	out, err := scene.on_key(&a.scene, e.key_code, mods, e.is_repeat)
	settle(a, out, err)
	return out.reject == .None
}

// Focus changes always reach the scene, even before the first resize, so focus
// loss clears interaction state. settle skips the display request while suspended.
h_focus :: proc(w: ^win.Window, user: rawptr, active: bool) {
	a := app_of(user)
	if !a.ready {return}
	out, err := scene.on_active(&a.scene, active)
	settle(a, out, err)
}

on_draw :: proc(h: ^gp.Host, w: ^win.Window, f: win.Frame) -> bool {
	a := (^App)(h.user)
	if !a.ready || a.failed {
		return false
	}
	a.draws += 1
	when DASHBOARD_PAINT_SMOKE {
		if a.draws > SMOKE_MAX_DRAWS {
			fail(a, "smoke exceeded its draw bound")
			return false
		}
	}
	if a.suspended {
		// Wait for valid geometry without a redraw loop.
		if win.defer_frame(w) {
			a.defers += 1
			return true
		}
		fail(a, "defer_frame refused")
		return false
	}
	if err := dp.draw(&a.painter, &a.scene, f); err != .None {
		fmt.eprintln("dashboard example: paint failed:", err)
		a.failed = true
		return false
	}
	a.frames += 1
	when DASHBOARD_PAINT_SMOKE {
		if a.frames >= SMOKE_CLOSE_AFTER {
			win.request_close(w)
		} else {
			win.request_display(w)
		}
	}
	return true
}

// Reports every leaked allocation and bad free of the tracked allocator.
allocations_balanced :: proc() -> bool {
	ok := len(track.allocation_map) == 0 && len(track.bad_free_array) == 0
	for _, e in track.allocation_map {
		fmt.eprintfln("dashboard example: leak of %d bytes at %v", e.size, e.location)
	}
	for b in track.bad_free_array {
		fmt.eprintfln("dashboard example: bad free of %p at %v", b.memory, b.location)
	}
	return ok
}

main :: proc() {
	if len(os.args) > 1 {
		fmt.eprintln("usage: dashboard_example (no arguments)")
		os.exit(2)
	}
	mem.tracking_allocator_init(&track, context.allocator)
	tracked = mem.tracking_allocator(&track)
	if e := dp.init(&app.painter, .Window, gp.Config{max_quads = MAX_FILLS, max_labels = MAX_LABELS}, tracked); e != .None {
		fmt.eprintln("dashboard example: painter init failed:", e)
		os.exit(1)
	}
	app.host = gp.Host {
		user     = &app,
		on_init  = on_init,
		on_close = on_close,
		draw     = on_draw,
	}
	if e := dp.attach(&app.painter, &app.host); e != .None {
		fmt.eprintln("dashboard example: attach failed:", e)
		dp.destroy(&app.painter)
		os.exit(1)
	}
	cfg := win.Config {
		title    = "Usage dashboard",
		width    = 1024,
		height   = 760,
		activate = !DASHBOARD_PAINT_SMOKE,
	}
	hooks := gp.hooks()
	hooks.resize = h_resize
	hooks.pointer = h_pointer
	hooks.scroll = h_scroll
	hooks.key = h_key
	hooks.focus = h_focus
	res := win.run(cfg, hooks, &app.host)
	// Outer cleanup precedes any process exit.
	dp.destroy(&app.painter)
	if !allocations_balanced() {
		os.exit(1)
	}

	when DASHBOARD_PAINT_REJECT_INIT {
		expected := res.failure == .Init_Rejected && app.fault.consumed == 1 && app.closes == 0 && app.frames == 0 && !app.ready && app.w == nil
		if !expected || app.host.painter != nil {
			fmt.eprintfln("dashboard example: init rejection not as expected: %v consumed=%d closes=%d frames=%d", res.failure, app.fault.consumed, app.closes, app.frames)
			os.exit(1)
		}
		fmt.println("DASHBOARD_PAINT_SMOKE expected-rejection ok consumed=1")
		return
	}
	ok := win.result_ok(res) && !app.failed
	when DASHBOARD_PAINT_SMOKE {
		ok = ok && res.reason == .Requested && res.gpu.settled && res.gpu.submitted >= 3 && app.inits == 1 && app.closes == 1
		fmt.printfln(
			"DASHBOARD_PAINT_SMOKE %s reason=%v submitted=%d finished=%d completed=%d failed=%d frames=%d draws=%d defers=%d inits=%d closes=%d",
			"ok" if ok else "FAIL",
			res.reason,
			res.gpu.submitted,
			res.gpu.finished,
			res.gpu.completed,
			res.gpu.failed,
			app.frames,
			app.draws,
			app.defers,
			app.inits,
			app.closes,
		)
	}
	if !ok {
		fmt.eprintfln("dashboard example: run failed: %v (%s)", res.failure, win.result_diag(&res))
		os.exit(1)
	}
}
