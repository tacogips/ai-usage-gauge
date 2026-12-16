package main

// External consumer of dashboard_paint's public surface only: init, capture,
// release and the host wiring. It touches no private declaration and no test
// hook, so it also proves those are absent from ordinary builds (check.py adds
// one compile-fail probe per hidden declaration on top of this passing file).

import "core:fmt"
import "core:mem"
import "core:os"
import scene "../../dashboard_scene"
import dp ".."
import gp "../../../vendor/gekko/scene_paint"
import win "../../../vendor/gekko/window"

draw_cb :: proc(h: ^gp.Host, w: ^win.Window, f: win.Frame) -> bool {
	return false
}

run :: proc() {
	s: scene.Scene
	if scene.init(&s, 320, 240, 2) != .None {
		fmt.eprintln("consumer: scene init failed")
		os.exit(1)
	}
	defer scene.destroy(&s)

	p: dp.Painter
	if e := dp.init(&p, .Capture, gp.Config{max_quads = 8192, max_labels = 8192}); e != .None {
		fmt.eprintln("consumer: painter init failed:", e)
		os.exit(1)
	}
	defer dp.destroy(&p)

	px, err := dp.capture(&p, &s)
	defer gp.release(&px)
	if err != .None || px.width != 640 || px.height != 480 || px.stride != 640 * 4 || len(px.data) != px.stride * px.height {
		fmt.eprintln("consumer: capture failed:", err, px.width, px.height)
		os.exit(1)
	}

	// Host wiring through the typed Gekko Host, without running a window.
	w: dp.Painter
	if e := dp.init(&w, .Window, gp.Config{max_quads = 64, max_labels = 64}); e != .None {
		fmt.eprintln("consumer: window painter init failed:", e)
		os.exit(1)
	}
	h := gp.Host {
		draw = draw_cb,
	}
	if e := dp.attach(&w, &h); e != .None || h.painter == nil {
		fmt.eprintln("consumer: attach failed:", e)
		dp.destroy(&w)
		os.exit(1)
	}
	dp.destroy(&w)
	if h.painter != nil {
		fmt.eprintln("consumer: destroy left the host attached")
		os.exit(1)
	}
}

// Runs the consumer under a tracking allocator so leaks and bad frees fail the process.
// The success line is printed only after the accounting is balanced.
main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	run()
	bad := len(track.allocation_map) != 0 || len(track.bad_free_array) != 0
	for _, e in track.allocation_map {
		fmt.eprintfln("consumer: leak of %d bytes at %v", e.size, e.location)
	}
	for b in track.bad_free_array {
		fmt.eprintfln("consumer: bad free of %p at %v", b.memory, b.location)
	}
	mem.tracking_allocator_destroy(&track)
	if bad {
		os.exit(1)
	}
	fmt.println("dashboard_paint consumer ok")
}
