#+build darwin
package dashboard_paint

// Paints one committed dashboard_scene.Scene through Gekko's scene painter.
// The same private submit routine builds the request for a window frame (draw)
// and for offscreen capture, so both render the identical committed fills and
// labels. This package never touches GPU or native objects.
//
//     p: dp.Painter
//     dp.init(&p, .Capture, {max_quads = 8192, max_labels = 8192})
//     defer dp.destroy(&p)
//     px, err := dp.capture(&p, &scene)
//     defer gp.release(&px)
//
// Window mode: init with .Window, attach to a gp.Host whose draw callback calls
// dp.draw once with the borrowed frame. See design.md for lifetime rules.

import "base:runtime"
import scene "../dashboard_scene"
import gp "../../vendor/gekko/scene_paint"
import win "../../vendor/gekko/window"

Mode :: enum {
	Capture,
	Window,
}

// Opaque, zero-initialized owner record. Never copy a live Painter.
Painter :: struct {
	state: rawptr,
}

// Straight RGBA clear, the dashboard's backdrop.
CLEAR :: [4]f32{0.07, 0.08, 0.1, 1}

@(private)
State :: struct {
	allocator:  runtime.Allocator,
	mode:       Mode,
	renderer:   gp.Painter,
	max_quads:  int,
	max_labels: int,
	scratch:    []gp.Label, // reserved descriptors, all zero between calls
	host:       ^gp.Host, // attached window host or nil
	has_bound:  bool,
	bound:      rawptr, // address of the one scene this stream paints
	sequence:   u64, // last accepted submission, 0 before the first
	w, h, scale: i64, // last accepted viewport
}

// ---- init and destroy -----------------------------------------------------------

init :: proc(p: ^Painter, mode: Mode, cfg: gp.Config, allocator := context.allocator) -> gp.Error {
	f: Init_Facts
	f.p_nil = p == nil
	if g, e := init_decide(f); g != 0 {
		return e
	}
	f.live = p.state != nil
	if g, e := init_decide(f); g != 0 {
		return e
	}
	f.bad_config = (mode != .Capture && mode != .Window) || cfg.max_quads < 0 || cfg.max_labels < 0 || allocator.procedure == nil
	if g, e := init_decide(f); g != 0 {
		return e
	}
	f.count_over = !count_fits(cfg.max_labels, size_of(gp.Label))
	if g, e := init_decide(f); g != 0 {
		return e
	}

	st, aerr := new(State, allocator)
	if aerr != nil || st == nil {
		return .Allocation
	}
	st.allocator = allocator
	st.mode = mode
	st.max_quads = cfg.max_quads
	st.max_labels = cfg.max_labels
	if e := gp.init(&st.renderer, cfg, allocator); e != .None {
		free(st, allocator)
		return e
	}
	if cfg.max_labels > 0 {
		sc, serr := make([]gp.Label, cfg.max_labels, allocator)
		if serr != nil {
			gp.destroy(&st.renderer)
			free(st, allocator)
			return .Allocation
		}
		st.scratch = sc
	}
	p.state = st
	return .None
}

// Safe on nil, zero and repeated calls. Never call during win.run or from the
// Host's on_close: Gekko destroys the embedded painter there itself.
destroy :: proc(p: ^Painter) {
	if p == nil || p.state == nil {
		return
	}
	st := (^State)(p.state)
	allocator := st.allocator
	if st.host != nil {
		if st.host.painter == &st.renderer {
			st.host.painter = nil
		}
		st.host = nil
	}
	if st.scratch != nil {
		delete(st.scratch, allocator)
	}
	gp.destroy(&st.renderer)
	free(st, allocator)
	p^ = {}
}

// ---- attach -----------------------------------------------------------------------

@(private)
host_scene_unused :: proc(h: ^gp.Host) -> bool {
	s := &h.scene
	// Positive equalities only, so NaN in any float field is rejected. A slice
	// with a backing pointer is rejected even at length zero.
	zero_geometry := s.generation == 0 && s.width == 0 && s.height == 0 && s.scale == 0
	zero_clear := s.clear[0] == 0 && s.clear[1] == 0 && s.clear[2] == 0 && s.clear[3] == 0
	zero_labels := len(s.labels) == 0 && raw_data(s.labels) == nil
	return s.scene == nil && zero_geometry && zero_clear && zero_labels
}

// Associates a zeroed-scene Host with a Window-mode painter. The Host and the
// Painter must stay at stable addresses through dp.destroy.
attach :: proc(p: ^Painter, h: ^gp.Host) -> gp.Error {
	f: Attach_Facts
	f.nil_arg = p == nil || h == nil
	if g, e := attach_decide(f); g != 0 {
		return e
	}
	st: ^State
	if p.state != nil {
		st = (^State)(p.state)
	}
	f.not_ready = st == nil || st.mode != .Window
	if g, e := attach_decide(f); g != 0 {
		return e
	}
	f.occupied = st.host != nil || h.painter != nil
	if g, e := attach_decide(f); g != 0 {
		return e
	}
	f.bad_host = h.draw == nil || !host_scene_unused(h)
	if g, e := attach_decide(f); g != 0 {
		return e
	}
	h.painter = &st.renderer
	st.host = h
	return .None
}

// ---- paint ------------------------------------------------------------------------

// Paints into the borrowed frame, from inside the attached Host's draw callback.
draw :: proc(p: ^Painter, s: ^scene.Scene, f: win.Frame) -> gp.Error {
	_, e := submit(p, s, f, true, .Window, CLEAR, false)
	return e
}

// Paints into the borrowed frame with an explicit straight-alpha clear,
// threaded through the same private submit into gp.Scene.clear.
draw_with_clear :: proc(p: ^Painter, s: ^scene.Scene, f: win.Frame, clear: [4]f32) -> gp.Error {
	_, e := submit(p, s, f, true, .Window, clear, false)
	return e
}

// Renders into owned BGRA pixels. Release with gp.release. Failure returns zero.
capture :: proc(p: ^Painter, s: ^scene.Scene) -> (gp.Pixels, gp.Error) {
	return submit(p, s, {}, false, .Capture, CLEAR, false)
}

// Renders into owned BGRA pixels with an explicit straight-alpha clear.
capture_with_clear :: proc(p: ^Painter, s: ^scene.Scene, clear: [4]f32) -> (gp.Pixels, gp.Error) {
	return submit(p, s, {}, false, .Capture, clear, false)
}

// Renders into owned BGRA pixels with an explicit straight-alpha clear
// and no labels: the labels-omitted comparison capture used to locate
// real glyph coverage within clips (same scene, same clear).
capture_with_clear_no_labels :: proc(p: ^Painter, s: ^scene.Scene, clear: [4]f32) -> (gp.Pixels, gp.Error) {
	return submit(p, s, {}, false, .Capture, clear, true)
}

@(private)
submit :: proc(p: ^Painter, s: ^scene.Scene, f: win.Frame, has_frame: bool, want: Mode, clear: [4]f32, omit_labels: bool) -> (px: gp.Pixels, err: gp.Error) {
	facts: Submit_Facts
	facts.p_nil = p == nil
	if g, e := submit_decide(facts); g != 0 {
		return {}, e
	}
	st: ^State
	if p.state != nil {
		st = (^State)(p.state)
	}
	facts.state_bad = st == nil || st.mode != want || (want == .Window && st.host == nil)
	if g, e := submit_decide(facts); g != 0 {
		return {}, e
	}
	facts.s_nil = s == nil
	if g, e := submit_decide(facts); g != 0 {
		return {}, e
	}
	facts.scene_bad = !s.initialized || s.busy || !owner_admits(st.has_bound, st.bound, rawptr(s))
	if g, e := submit_decide(facts); g != 0 {
		return {}, e
	}
	facts.seq_exhausted = seq_exhausted(st.sequence)
	if g, e := submit_decide(facts); g != 0 {
		return {}, e
	}
	vp := s.st.vp
	facts.geometry_bad = !viewport_ok(vp.w, vp.h, vp.scale)
	if !facts.geometry_bad && has_frame {
		m := f.metrics
		facts.geometry_bad = !metrics_match(vp.w, vp.h, vp.scale, m.width, m.height, m.scale, m.pixel_w, m.pixel_h)
	}
	if g, e := submit_decide(facts); g != 0 {
		return {}, e
	}
	v := scene.view(s)
	n := 0 if omit_labels else len(v.labels)
	facts.labels_over = !list_fits(n, st.max_labels)
	if g, e := submit_decide(facts); g != 0 {
		return {}, e
	}

	used := st.scratch[:n]
	defer for i in 0 ..< n {
		used[i] = {}
	}
	for i in 0 ..< n {
		l := v.labels[i]
		used[i] = gp.Label {
			text     = l.text,
			family   = scene.FONT_FAMILY,
			size_pt  = l.size,
			tint     = l.color,
			baseline = l.pen,
			clip     = {f32(l.clip.x), f32(l.clip.y), f32(l.clip.w), f32(l.clip.h)},
		}
	}
	// Window mode paints the real (possibly fractional) logical extent so the
	// renderer's exact metrics comparison holds; capture uses the viewport.
	lw, lh := f64(vp.w), f64(vp.h)
	if has_frame {
		lw, lh = f.metrics.width, f.metrics.height
	}
	req := gp.Scene {
		scene      = &s.win,
		generation = seq_next(st.sequence),
		width      = lw,
		height     = lh,
		scale      = f64(vp.scale),
		clear      = clear,
		labels     = used,
	}
	e: gp.Error
	if has_frame {
		e = gp.draw(&st.renderer, f, req)
	} else {
		px, e = gp.capture(&st.renderer, req)
	}
	if e != .None {
		return {}, e
	}
	// Infallible publication of the accepted identity.
	st.sequence = req.generation
	st.has_bound = true
	st.bound = rawptr(s)
	st.w, st.h, st.scale = vp.w, vp.h, vp.scale
	return px, .None
}

when DASHBOARD_PAINT_TEST_HOOKS {
	// Read-only copies. `candidate` is compared by address, never dereferenced.
	observe :: proc(p: ^Painter, candidate: ^scene.Scene) -> Observation {
		if p == nil || p.state == nil {
			return {}
		}
		st := (^State)(p.state)
		zero := true
		for l in st.scratch {
			if l.text != "" || raw_data(l.text) != nil || l.family != "" || raw_data(l.family) != nil {
				zero = false
			}
			if l.size_pt != 0 || l.baseline != ([2]f64{0, 0}) || l.tint != ([4]f32{0, 0, 0, 0}) {
				zero = false
			}
			if l.clip.left != 0 || l.clip.top != 0 || l.clip.width != 0 || l.clip.height != 0 {
				zero = false
			}
		}
		return Observation {
			live = true,
			attached = st.host != nil,
			bound = st.has_bound,
			matches = st.has_bound && candidate != nil && st.bound == rawptr(candidate),
			scratch_zero = zero,
			mode = st.mode,
			max_quads = st.max_quads,
			max_labels = st.max_labels,
			sequence = st.sequence,
			width = st.w,
			height = st.h,
			scale = st.scale,
		}
	}

	when GEKKO_HOOKS {
		observe_gp :: proc(p: ^Painter) -> gp.Observation {
			if p == nil || p.state == nil {
				return {}
			}
			return gp.observe(&(^State)(p.state).renderer)
		}
	}
}
