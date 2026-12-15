package main

// Runnable macOS window example for the dashboard scene's public API. check.py
// only compiles and links it; it is never started automatically. Run it by hand:
//   odin run odin/dashboard_scene/example -collection ... (see tests.md)
//
// Interactive: hover and click bars, Tab/arrow keys, scroll, resize. Cmd+Q or
// Escape-on-idle closes. Quads are drawn through bridge.project; label text is
// NOT drawn here (see implementation.md, upstream gap "text-to-frame"): the
// text compositor needs the frame's native target texture, which the window
// session does not expose through a safe public API. The scene's shaped labels
// and their bitmap ink are covered by the offscreen tests instead.

import "core:fmt"
import "core:os"
import scene ".."
import dst "../state"
import uw "../../usage_windows"
import gpu "../../../vendor/gekko/gpu"
import win "../../../vendor/gekko/window"

MAX_QUADS :: 8192

App :: struct {
	w:      ^win.Window,
	scene:  scene.Scene,
	quads:  [MAX_QUADS]gpu.Quad,
	ready:  bool,
	failed: bool,
	data:   Sample,
}

app: App

// ---- synthetic data (the example never reads user files) ------------------

Sample :: struct {
	days:     []uw.DayBoundary,
	offsets:  []uw.OffsetSegment,
	sessions: []uw.SessionRecord,
}

sample_make :: proc() -> (s: Sample, ok: bool) {
	s.days = make([]uw.DayBoundary, 30)
	for i in 0 ..< 30 {
		d := uw.Date{2026, 3, u8(2 + i)}
		start := uw.date_ordinal(d) * 86400
		s.days[i] = uw.DayBoundary{d, uw.Instant{secs = start}, uw.Instant{secs = start + 86400}}
	}
	s.offsets = make([]uw.OffsetSegment, 1)
	s.offsets[0] = uw.OffsetSegment{s.days[0].start, s.days[29].end, 0}
	// No sessions: the scene shows its Empty state, which is the safest
	// built-in sample. Real data comes from usage_windows aggregation callers.
	return s, true
}

sample_destroy :: proc(s: ^Sample) {
	delete(s.days)
	delete(s.offsets)
	s^ = {}
}

input :: proc(s: Sample) -> scene.Source_Input {
	return scene.Source_Input{table = uw.DayTable{days = s.days}, offsets = s.offsets, sessions = s.sessions, end = s.days[29].end}
}

// ---- hooks ----------------------------------------------------------------

h_init :: proc(w: ^win.Window, user: rawptr, native: win.Native, renderer: ^gpu.Renderer) -> bool {
	a := (^App)(user)
	a.w = w
	m, ok := win.current_metrics(w)
	if !ok {
		return false
	}
	if scene.init(&a.scene, i64(m.width), i64(m.height), i64(m.scale)) != .None {
		return false
	}
	s, sok := sample_make()
	if !sok {
		scene.destroy(&a.scene)
		return false
	}
	a.data = s
	if scene.replace_source(&a.scene, input(a.data)) != .None {
		sample_destroy(&a.data)
		scene.destroy(&a.scene)
		return false
	}
	a.ready = true
	return true
}

h_close :: proc(w: ^win.Window, user: rawptr, native: win.Native, reason: win.Reason) {
	a := (^App)(user)
	if a.ready {
		scene.destroy(&a.scene)
		sample_destroy(&a.data)
		a.ready = false
	}
	a.w = nil
}

settle :: proc(a: ^App, out: scene.Outcome, err: scene.Error) {
	if err != .None && err != .Rejected {
		fmt.eprintln("dashboard example: scene error", err)
		a.failed = true
		win.request_close(a.w)
		return
	}
	if out.quit {
		win.request_close(a.w)
		return
	}
	win.request_display(a.w)
}

h_resize :: proc(w: ^win.Window, user: rawptr, m: win.Metrics) {
	a := (^App)(user)
	if !a.ready {return}
	out, err := scene.on_resize(&a.scene, m.width, m.height, m.scale, m.pixel_w, m.pixel_h)
	settle(a, out, err)
}

h_pointer :: proc(w: ^win.Window, user: rawptr, e: win.Pointer) {
	a := (^App)(user)
	if !a.ready {return}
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
	a := (^App)(user)
	if !a.ready {return}
	out, err := scene.on_wheel(&a.scene, e.x, e.y, e.dx, e.dy, e.precise)
	settle(a, out, err)
}

h_key :: proc(w: ^win.Window, user: rawptr, e: win.Key) -> bool {
	a := (^App)(user)
	if !a.ready || e.kind != .Down {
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

h_focus :: proc(w: ^win.Window, user: rawptr, active: bool) {
	a := (^App)(user)
	if !a.ready {return}
	out, err := scene.on_active(&a.scene, active)
	settle(a, out, err)
}

h_draw :: proc(w: ^win.Window, user: rawptr, f: win.Frame) -> bool {
	a := (^App)(user)
	if !a.ready {
		return false
	}
	n, perr := scene.project(&a.scene, a.quads[:])
	if perr != .None {
		fmt.eprintln("dashboard example: project failed:", perr)
		return false
	}
	m := f.metrics
	ok, err := gpu.encode_quads(f.renderer, f.command_buffer, f.pass, m.width, m.height, a.quads[:n], gpu.Clear_Color{0.07, 0.08, 0.1, 1})
	if !ok {
		fmt.eprintln("dashboard example: frame rejected:", err)
		return false
	}
	return true
}

main :: proc() {
	if len(os.args) > 1 {
		fmt.eprintln("usage: dashboard_example (no arguments)")
		os.exit(2)
	}
	cfg := win.Config {
		title    = "Usage dashboard",
		width    = 1024,
		height   = 760,
		activate = true,
	}
	hooks := win.Hooks {
		init    = h_init,
		resize  = h_resize,
		pointer = h_pointer,
		scroll  = h_scroll,
		key     = h_key,
		focus   = h_focus,
		draw    = h_draw,
		close   = h_close,
	}
	res := win.run(cfg, hooks, &app)
	if !win.result_ok(res) || app.failed {
		fmt.eprintfln("dashboard example: run failed: %v (%s)", res.failure, win.result_diag(&res))
		os.exit(1)
	}
}
