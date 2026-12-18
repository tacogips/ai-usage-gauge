package main

// Runnable macOS window example for the dashboard scene's public API. check.py
// only compiles and links it; it is never started automatically. Run it by hand:
//   odin run odin/dashboard_scene/example
//
// Interactive: hover and click bars, Tab/arrow keys, scroll, resize. Cmd+Q
// closes. Fills come from scene.project (bridge.project); labels are the
// scene's shaped lines, rasterized and uploaded through the public text API and
// composited behind one text.encode_composite call per frame. Sprites that a
// submitted frame may still read are retired only after the window reports all
// submissions settled (see retire.odin). Identical bitmaps reuse one sprite
// (see sprites.odin). No raw native handles are used.

import "core:fmt"
import "core:math"
import "core:os"
import scene ".."
import dst "../state"
import uw "../../usage_windows"
import gpu "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

MAX_QUADS :: 8192

App :: struct {
	w:       ^win.Window,
	scene:   scene.Scene,
	quads:   [MAX_QUADS]gpu.Quad,
	painter: text.Painter,
	retire:  Retire,
	cache:   Cache,
	draws:   [dynamic]text.Draw,
	painted: bool, // painter initialized
	ready:   bool,
	failed:  bool,
	active:  bool, // last activation delivered by the window
	rev:     u64, // last synchronized metrics revision
	data:    Sample,
}

app: App

// Light canvas, matching the scene's C_BG.
CLEAR :: gpu.Clear_Color{0.965, 0.969, 0.976, 1}

// ---- synthetic data (the example never reads user files) ------------------

Sample :: struct {
	days:     []uw.DayBoundary,
	offsets:  []uw.OffsetSegment,
	sessions: []uw.SessionRecord,
}

sample_row :: proc(day: int, hour: i64, agent, cost: string, i, o, c, r: u64) -> uw.SessionRecord {
	d, _ := uw.decimal_parse(cost)
	ord := uw.date_ordinal(uw.Date{2026, 3, u8(day)})
	return uw.SessionRecord {
		timestamp = uw.Instant{secs = ord * 86400 + hour * 3600},
		agent = agent,
		model = "sample",
		cost = d,
		input_tokens = i,
		output_tokens = o,
		cache_creation_tokens = c,
		cache_read_tokens = r,
		quality = .Timestamped,
		machine = "local",
	}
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
	rows := [?]uw.SessionRecord {
		sample_row(2, 9, "claude", "1.25", 1200, 300, 400, 900),
		sample_row(9, 10, "codex", "0.80", 800, 200, 0, 0),
		sample_row(16, 11, "claude", "2.5", 2400, 700, 800, 1800),
		sample_row(23, 12, "gemini", "0.4", 500, 100, 50, 25),
		sample_row(27, 8, "claude", "3.1", 3000, 900, 1200, 2400),
		sample_row(29, 14, "codex", "1.75", 1700, 450, 0, 0),
		sample_row(30, 9, "claude", "0.6", 600, 150, 100, 300),
		sample_row(31, 17, "codex", "2.05", 2100, 520, 0, 0),
		sample_row(31, 18, "gemini", "0.95", 900, 300, 200, 100),
	}
	s.sessions = make([]uw.SessionRecord, len(rows))
	copy(s.sessions, rows[:])
	return s, true
}

sample_destroy :: proc(s: ^Sample) {
	delete(s.days)
	delete(s.offsets)
	delete(s.sessions)
	s^ = {}
}

input :: proc(s: Sample) -> scene.Source_Input {
	return scene.Source_Input{table = uw.DayTable{days = s.days}, offsets = s.offsets, sessions = s.sessions, end = s.days[29].end}
}

// ---- hooks ----------------------------------------------------------------

// Metrics the scene accepts: finite, integral logical extents, scale exactly 1
// or 2 and drawable pixels equal to logical extent times scale in 1...16384.
metrics_valid :: proc(m: win.Metrics) -> bool {
	if math.is_nan(m.width) || math.is_inf(m.width) || math.is_nan(m.height) || math.is_inf(m.height) {
		return false
	}
	if m.scale != 1 && m.scale != 2 {
		return false
	}
	if m.width != math.floor(m.width) || m.height != math.floor(m.height) {
		return false
	}
	if m.width < 1 || m.height < 1 || m.width * m.scale > 16384 || m.height * m.scale > 16384 {
		return false
	}
	return f64(m.pixel_w) == m.width * m.scale && f64(m.pixel_h) == m.height * m.scale
}

h_init :: proc(w: ^win.Window, user: rawptr, native: win.Native, renderer: ^gpu.Renderer) -> bool {
	a := (^App)(user)
	a.w = w
	a.active = true
	m, ok := win.current_metrics(w)
	if !ok || !metrics_valid(m) {
		fmt.eprintln("dashboard example: unusable initial metrics")
		return false
	}
	if text.painter_init(&a.painter, renderer) != .None {
		fmt.eprintln("dashboard example: painter init failed:", text.painter_detail(&a.painter))
		return false
	}
	a.painted = true
	retire_init(&a.retire)
	// Checked above: finite, integral, scale 1 or 2, pixels equal extent times scale.
	if scene.init(&a.scene, i64(m.width), i64(m.height), i64(m.scale)) != .None {
		return unwind(a, false, false)
	}
	a.rev = m.revision
	s, sok := sample_make()
	if !sok {
		return unwind(a, true, false)
	}
	a.data = s
	if scene.replace_source(&a.scene, input(a.data)) != .None {
		return unwind(a, true, true)
	}
	a.ready = true
	return true
}

// Reverse-order release of a partially initialized app. Returns false.
unwind :: proc(a: ^App, scene_up, data_up: bool) -> bool {
	if scene_up {
		scene.destroy(&a.scene)
	}
	if data_up {
		sample_destroy(&a.data)
	}
	retire_close(&a.retire)
	text.painter_destroy(&a.painter)
	a.painted = false
	return false
}

// The window drains before close, so every retained sprite is unreferenced.
h_close :: proc(w: ^win.Window, user: rawptr, native: win.Native, reason: win.Reason) {
	a := (^App)(user)
	if a.ready {
		scene.destroy(&a.scene)
		sample_destroy(&a.data)
		a.ready = false
	}
	retire_close(&a.retire)
	cache_close(&a.cache)
	delete(a.draws)
	a.draws = nil
	if a.painted {
		text.painter_destroy(&a.painter)
		a.painted = false
	}
	a.w = nil
}

// Stop the host after a failure so a dropped release cannot activate later.
fail :: proc(a: ^App, why: string) {
	fmt.eprintln("dashboard example:", why)
	a.failed = true
	if a.w != nil {
		win.request_close(a.w)
	}
}

settle :: proc(a: ^App, out: scene.Outcome, err: scene.Error) {
	if err != .None && err != .Rejected {
		fail(a, "scene error")
		return
	}
	if out.quit {
		win.request_close(a.w)
		return
	}
	if out.changed {
		win.request_display(a.w)
	}
}

usable :: proc(a: ^App) -> bool {
	return a.ready && !a.failed
}

// Make the committed scene agree with the window's actual metrics and
// activation before any event is delivered or drawn.
sync :: proc(a: ^App, m: win.Metrics) -> bool {
	if !usable(a) {
		return false
	}
	if !metrics_valid(m) {
		fail(a, "invalid window metrics")
		return false
	}
	ob := scene.observe(&a.scene)
	if f64(ob.state.vp.w) != m.width || f64(ob.state.vp.h) != m.height || f64(ob.state.vp.scale) != m.scale {
		out, err := scene.on_resize(&a.scene, m.width, m.height, m.scale, m.pixel_w, m.pixel_h)
		settle(a, out, err)
		if !usable(a) {
			return false
		}
		ob = scene.observe(&a.scene)
	}
	a.rev = m.revision
	if ob.state.active != a.active {
		out, err := scene.on_active(&a.scene, a.active)
		settle(a, out, err)
	}
	return usable(a)
}

// Resynchronize with the window's actual metrics; false when the event must be
// dropped.
gate :: proc(a: ^App) -> bool {
	if !usable(a) {
		return false
	}
	m, ok := win.current_metrics(a.w)
	if !ok {
		return false
	}
	return sync(a, m)
}

h_resize :: proc(w: ^win.Window, user: rawptr, m: win.Metrics) {
	a := (^App)(user)
	if !usable(a) {return}
	if m.revision < a.rev {
		return // stale delivery
	}
	sync(a, m)
}

h_pointer :: proc(w: ^win.Window, user: rawptr, e: win.Pointer) {
	a := (^App)(user)
	if !gate(a) {return}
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
	if !gate(a) {return}
	out, err := scene.on_wheel(&a.scene, e.x, e.y, e.dx, e.dy, e.precise)
	settle(a, out, err)
}

h_key :: proc(w: ^win.Window, user: rawptr, e: win.Key) -> bool {
	a := (^App)(user)
	if e.kind != .Down || !gate(a) {
		return false
	}
	mods: dst.Mods
	if .Shift in e.modifiers {mods += {.Shift}}
	if .Control in e.modifiers {mods += {.Control}}
	if .Option in e.modifiers {mods += {.Option}}
	if .Command in e.modifiers {mods += {.Command}}
	if .Help in e.modifiers {
		// Help is not an accepted modifier: leave the key unhandled.
		return false
	}
	out, err := scene.on_key(&a.scene, e.key_code, mods, e.is_repeat)
	settle(a, out, err)
	return out.reject == .None
}

h_focus :: proc(w: ^win.Window, user: rawptr, active: bool) {
	a := (^App)(user)
	if !usable(a) {return}
	a.active = active
	m, ok := win.current_metrics(a.w)
	if !ok {return}
	sync(a, m)
}

// One frame: quads from the committed window, one cached sprite per distinct
// label bitmap, a single composite encode. Every path that returns true either
// encodes a pass or calls defer_frame first (before any encoding).
h_draw :: proc(w: ^win.Window, user: rawptr, f: win.Frame) -> bool {
	a := (^App)(user)
	if !usable(a) {
		return false
	}
	m := f.metrics
	if !metrics_valid(m) {
		fail(a, "invalid frame metrics")
		return false
	}

	// Reclaim before encoding anything new. A snapshot taken now cannot cover
	// the frame being encoded.
	retire_reclaim(&a.retire, win.gpu_snapshot(w).settled)

	ob := scene.observe(&a.scene)
	if m.revision != a.rev || f64(ob.state.vp.w) != m.width || f64(ob.state.vp.h) != m.height || f64(ob.state.vp.scale) != m.scale || ob.state.active != a.active {
		// Committed state and actual metrics or activation disagree: skip this
		// frame, resynchronize, and draw again on the requested redisplay.
		if !win.defer_frame(w) {
			fail(a, "cannot defer frame")
			return false
		}
		sync(a, m)
		win.request_display(w)
		return usable(a)
	}
	size := gpu.target_size(gpu.color_target(f.pass))
	if size.x != m.pixel_w || size.y != m.pixel_h {
		fail(a, "attachment differs from metrics")
		return false
	}
	scale, sok := text.scale_for_target(m.width, m.height, size.x, size.y)
	if !sok {
		fail(a, "attachment scale mismatch")
		return false
	}

	v := scene.view(&a.scene)
	if !retire_reserve(&a.retire, len(a.cache.items) + len(v.labels)) {
		// Retirement pressure: skip until the GPU settles and sprites reclaim.
		if !win.defer_frame(w) {
			fail(a, "cannot defer frame")
			return false
		}
		return true
	}
	n, perr := scene.project(&a.scene, a.quads[:])
	if perr != .None {
		fail(a, "project failed")
		return false
	}

	clear(&a.draws)
	if reserve(&a.draws, len(v.labels)) != nil {
		fail(a, "out of memory")
		return false
	}
	cache_begin(&a.cache)
	ok := true
	for l in v.labels {
		if l.line == nil || l.clip.w <= 0 || l.clip.h <= 0 {
			continue
		}
		bm: text.Bitmap
		if text.rasterize(&bm, l.line, l.color, scale) != .None {
			ok = false
			break
		}
		sp, got := cache_get(&a.cache, &a.painter, &bm)
		text.bitmap_destroy(&bm)
		if !got {
			ok = false
			break
		}
		append(&a.draws, text.Draw{sprite = sp, baseline = l.pen, clip = gpu.Rect{f64(l.clip.x), f64(l.clip.y), f64(l.clip.w), f64(l.clip.h)}})
	}
	if ok {
		if err := text.encode_composite(&a.painter, f.command_buffer, f.pass, {m.width, m.height}, a.quads[:n], a.draws[:], CLEAR); err != .None {
			fmt.eprintln("dashboard example: composite rejected:", err)
			ok = false
		}
	}
	if !ok {
		// Never submitted: destroy this frame's uploads directly.
		cache_abort(&a.cache)
		a.failed = true
		return false
	}
	// Capacity was reserved above, so retirement cannot fail.
	cache_commit(&a.cache, &a.retire)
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
