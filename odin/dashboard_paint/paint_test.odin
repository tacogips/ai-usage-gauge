#+test
#+build darwin
package dashboard_paint

// Real Metal capture tests. Nothing is mocked: every capture renders through
// Gekko. Expected pixels come from independent code: fills from the committed
// ui commands, label ink from text.rasterize on each committed Line.

import "core:math"
import "core:mem"
import "core:testing"
import scene "../dashboard_scene"
import dst "../dashboard_scene/state"
import uw "../usage_windows"
import gp "../../vendor/gekko/scene_paint"
import txt "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"
import win "../../vendor/gekko/window"

// ---- fixtures ------------------------------------------------------------------

Fixture :: struct {
	days:     []uw.DayBoundary,
	offsets:  []uw.OffsetSegment,
	sessions: []uw.SessionRecord,
}

fixture_make :: proc(japanese: bool, populated: bool) -> Fixture {
	f: Fixture
	f.days = make([]uw.DayBoundary, 30)
	for i in 0 ..< 30 {
		d := uw.Date{2026, 3, u8(2 + i)}
		start := uw.date_ordinal(d) * 86400
		f.days[i] = uw.DayBoundary{d, uw.Instant{secs = start}, uw.Instant{secs = start + 86400}}
	}
	f.offsets = make([]uw.OffsetSegment, 1)
	f.offsets[0] = uw.OffsetSegment{f.days[0].start, f.days[29].end, 0}
	if populated {
		f.sessions = make([]uw.SessionRecord, 6)
		names := [2]string{"日本語プロバイダ" if japanese else "codex", "claude"}
		for i in 0 ..< 6 {
			cost, _ := uw.decimal_parse("2.50")
			ord := uw.date_ordinal(uw.Date{2026, 3, u8(13 + 3 * i)})
			f.sessions[i] = uw.SessionRecord {
				timestamp = uw.Instant{secs = ord * 86400 + 7200},
				agent = names[i % 2],
				model = "モデル" if japanese else "model-x",
				cost = cost,
				input_tokens = 1000 * u64(i + 1),
				output_tokens = 300,
				quality = .Timestamped,
				machine = "local",
			}
		}
	}
	return f
}

fixture_destroy :: proc(f: ^Fixture) {
	delete(f.days)
	delete(f.offsets)
	delete(f.sessions)
	f^ = {}
}

input_of :: proc(f: Fixture) -> scene.Source_Input {
	return scene.Source_Input{table = uw.DayTable{days = f.days}, offsets = f.offsets, sessions = f.sessions, end = f.days[29].end}
}

View_Kind :: enum {
	Loading,
	Error,
	Empty,
	Normal,
	Japanese,
}

// Builds a live scene in the requested state. Fixture memory is released by the caller
// after the scene is destroyed; the scene keeps no borrowed text.
make_scene :: proc(t: ^testing.T, s: ^scene.Scene, w, h, scale: i64, kind: View_Kind) -> (fx: Fixture, ok: bool) {
	if !testing.expect_value(t, scene.init(s, w, h, scale), scene.Error.None) {
		return {}, false
	}
	switch kind {
	case .Loading:
	case .Error:
		testing.expect_value(t, scene.set_status(s, .Error, "取得に失敗しました"), scene.Error.None)
	case .Empty:
		fx = fixture_make(false, false)
		testing.expect_value(t, scene.replace_source(s, input_of(fx)), scene.Error.None)
	case .Normal:
		fx = fixture_make(false, true)
		testing.expect_value(t, scene.replace_source(s, input_of(fx)), scene.Error.None)
	case .Japanese:
		fx = fixture_make(true, true)
		testing.expect_value(t, scene.replace_source(s, input_of(fx)), scene.Error.None)
	}
	return fx, true
}

// ---- independent pixel oracle ----------------------------------------------------

Image :: struct {
	w, h: int,
	bgra: []byte, // premultiplied, top-down, stride = w * 4
}

image_alloc :: proc(w, h: int) -> Image {
	return Image{w = w, h = h, bgra = make([]byte, w * h * 4)}
}

image_free :: proc(i: ^Image) {
	delete(i.bgra)
	i^ = {}
}

round_byte :: proc(x: f64) -> u8 {
	return u8(clamp(math.floor(x * 255 + 0.5), 0, 255))
}

// Fills in command order with half-open pixel centers, straight source-over colors.
expected_fills :: proc(vp: dst.Viewport, cmds: []ui.Command, clear: [4]f32) -> Image {
	s := int(vp.scale)
	img := image_alloc(int(vp.w) * s, int(vp.h) * s)
	base := [4]u8{
		round_byte(f64(clear[2] * clear[3])),
		round_byte(f64(clear[1] * clear[3])),
		round_byte(f64(clear[0] * clear[3])),
		round_byte(f64(clear[3])),
	}
	filled := copy(img.bgra, base[:])
	for filled < len(img.bgra) {
		filled += copy(img.bgra[filled:], img.bgra[:filled])
	}
	for c in cmds {
		if c.clip.empty || c.color[3] == 0 {
			continue
		}
		rb, rok := ui.rect_bounds(c.rect)
		if !rok {
			continue
		}
		x0 := max(f32(0), rb.x0, c.clip.b.x0)
		y0 := max(f32(0), rb.y0, c.clip.b.y0)
		x1 := min(rb.x1, c.clip.b.x1)
		y1 := min(rb.y1, c.clip.b.y1)
		if !(x1 > x0 && y1 > y0) {
			continue
		}
		a := f64(c.color[3])
		// Every row uses the same columns whose centers fall inside the clip.
		first_col, end_col := img.w, 0
		for px in 0 ..< img.w {
			cx := (f64(px) + 0.5) / f64(s)
			if cx >= f64(x0) && cx < f64(x1) {
				first_col = min(first_col, px)
				end_col = px + 1
			}
		}
		if first_col >= end_col {continue}

		src := [4]f64{f64(c.color[2]) * a, f64(c.color[1]) * a, f64(c.color[0]) * a, a}
		// For this command, each channel's blend depends only on the byte below it.
		over: [4][256]u8
		for ch in 0 ..< 4 {
			for below in 0 ..< 256 {
				d := f64(below) / 255
				over[ch][below] = round_byte(src[ch] + d * (1 - a))
			}
		}
		for py in 0 ..< img.h {
			cy := (f64(py) + 0.5) / f64(s)
			if !(cy >= f64(y0) && cy < f64(y1)) {continue}
			for px in first_col ..< end_col {
				o := 4 * (py * img.w + px)
				for ch in 0 ..< 4 {
					img.bgra[o + ch] = over[ch][img.bgra[o + ch]]
				}
			}
		}
	}
	return img
}

Ink :: struct {
	labels_with_ink: int,
	ink_pixels:      int, // pixels where independent coverage is nonzero
	japanese_pixels: int,
	clipped_pixels:  int, // bitmap ink pixels the label's clip excludes
	mask:           []bool, // per-pixel nonzero coverage
	blends:          []u8, // labels blending into each pixel
}

// Composites every committed label's independently rasterized Line over `img` in order,
// returning the coverage record. Placement: floor(pen * s + 0.5) + bitmap left/top.
expected_ink :: proc(t: ^testing.T, img: ^Image, v: scene.View, scale: int) -> Ink {
	ink := Ink {
		mask   = make([]bool, img.w * img.h),
		blends = make([]u8, img.w * img.h),
	}
	for l in v.labels {
		bm: txt.Bitmap
		if !testing.expect_value(t, txt.rasterize(&bm, l.line, l.color, {f64(scale), f64(scale)}), txt.Error.None) {
			continue
		}
		defer txt.bitmap_destroy(&bm)
		ox := int(math.floor(l.pen[0] * f64(scale) + 0.5)) + bm.left
		oy := int(math.floor(l.pen[1] * f64(scale) + 0.5)) + bm.top
		any_ink := false
		jp := false
		for r in l.text {
			if r >= 0x3000 {jp = true}
		}
		for by in 0 ..< bm.height {
			py := oy + by
			if py < 0 || py >= img.h {continue}
			cy := (f64(py) + 0.5) / f64(scale)
			row_in := cy >= f64(l.clip.y) && cy < f64(l.clip.y + l.clip.h)
			for bx in 0 ..< bm.width {
				px := ox + bx
				if px < 0 || px >= img.w {continue}
				cx := (f64(px) + 0.5) / f64(scale)
				col_in := cx >= f64(l.clip.x) && cx < f64(l.clip.x + l.clip.w)
				s := bm.pixels[by * bm.stride + 4 * bx:][:4]
				sa := int(s[3])
				if sa == 0 {continue}
				if !(row_in && col_in) {
					ink.clipped_pixels += 1
					continue
				}
				o := 4 * (py * img.w + px)
				for ch in 0 ..< 4 {
					d := int(img.bgra[o + ch])
					img.bgra[o + ch] = u8(min(255, int(s[ch]) + (d * (255 - sa) + 127) / 255))
				}
				i := py * img.w + px
				ink.mask[i] = true
				ink.blends[i] += 1
				ink.ink_pixels += 1
				if jp {ink.japanese_pixels += 1}
				any_ink = true
			}
		}
		if any_ink {ink.labels_with_ink += 1}
	}
	return ink
}

ink_destroy :: proc(i: ^Ink) {
	delete(i.mask)
	delete(i.blends)
	i^ = {}
}

Diff :: struct {
	worst:      int,
	over_tol:   int,
	first_x:    int,
	first_y:    int,
	differing:  int,
}

// Compares premultiplied BGRA. Pixels in `skip` (when non-nil) are ignored; `tol` is
// per-channel, plus `per_blend` for each blend recorded in `blends`.
compare :: proc(a: []byte, b: []byte, w, h: int, tol: int, blends: []u8 = nil, per_blend: int = 0, only: []bool = nil, invert_only := false) -> Diff {
	d := Diff{first_x = -1, first_y = -1}
	for y in 0 ..< h {
		row := 4 * y * w
		// Equal bytes contribute no differences with a nonnegative tolerance.
		if tol >= 0 && (blends == nil || per_blend >= 0) &&
		   string(a[row:][:4 * w]) == string(b[row:][:4 * w]) {continue}
		for x in 0 ..< w {
			i := y * w + x
			if only != nil && (only[i] == invert_only) {continue}
			allowed := tol
			if blends != nil {allowed += int(blends[i]) * per_blend}
			for ch in 0 ..< 4 {
				delta := abs(int(a[4 * i + ch]) - int(b[4 * i + ch]))
				if delta > 0 {d.differing += 1}
				d.worst = max(d.worst, delta)
				if delta > allowed {
					d.over_tol += 1
					if d.first_x < 0 {d.first_x, d.first_y = x, y}
				}
			}
		}
	}
	return d
}

// Fills-only reference from a second real gp.Painter: same committed window, nil labels.
capture_fills_only :: proc(t: ^testing.T, s: ^scene.Scene) -> (px: gp.Pixels, ok: bool) {
	b: gp.Painter
	if !testing.expect_value(t, gp.init(&b, gp.Config{max_quads = 8192, max_labels = 0}), gp.Error.None) {
		return {}, false
	}
	defer gp.destroy(&b)
	vp := scene.observe(s).state.vp
	req := gp.Scene {
		scene      = &s.win,
		generation = 1,
		width      = f64(vp.w),
		height     = f64(vp.h),
		scale      = f64(vp.scale),
		clear      = CLEAR,
	}
	out, err := gp.capture(&b, req)
	if !testing.expect_value(t, err, gp.Error.None) {
		return {}, false
	}
	return out, true
}

new_capture_painter :: proc(t: ^testing.T, p: ^Painter) -> bool {
	return testing.expect_value(t, init(p, .Capture, gp.Config{max_quads = 8192, max_labels = 8192}), gp.Error.None)
}

// Full independent check of one capture at the scene's current state.
check_view :: proc(t: ^testing.T, p: ^Painter, s: ^scene.Scene, expect_ink: bool, expect_japanese := false, clipped: ^int = nil) -> (digest: u64) {
	vp := scene.observe(s).state.vp
	sc := int(vp.scale)
	a, err := capture(p, s)
	defer gp.release(&a)
	if !testing.expect_value(t, err, gp.Error.None) {
		return 0
	}
	testing.expect_value(t, a.format, gp.Format.BGRA8_Unorm)
	testing.expect_value(t, a.width, int(vp.w) * sc)
	testing.expect_value(t, a.height, int(vp.h) * sc)
	testing.expect_value(t, a.stride, a.width * 4)
	testing.expect_value(t, len(a.data), a.stride * a.height)
	// Never index any image whose extent differs from the committed viewport: every
	// comparison below assumes the same width, height and stride for all buffers.
	if a.width != int(vp.w) * sc || a.height != int(vp.h) * sc || a.stride != a.width * 4 || len(a.data) != a.stride * a.height {
		return 0
	}

	b, bok := capture_fills_only(t, s)
	defer gp.release(&b)
	if !bok {
		return 0
	}
	if b.width != a.width || b.height != a.height || len(b.data) != len(a.data) {
		testing.expectf(t, false, "fills-only extent %dx%d differs from capture %dx%d", b.width, b.height, a.width, a.height)
		return 0
	}
	v := scene.view(s)
	fills := expected_fills(vp, v.commands, CLEAR)
	defer image_free(&fills)
	// Fills-only reference matches independent fill coverage within one byte.
	fd := compare(b.data, fills.bgra, a.width, a.height, 1)
	testing.expectf(t, fd.over_tol == 0, "fills differ from independent raster: worst=%d at (%d,%d)", fd.worst, fd.first_x, fd.first_y)

	exp := image_alloc(a.width, a.height)
	defer image_free(&exp)
	copy(exp.bgra, fills.bgra)
	ink := expected_ink(t, &exp, v, sc)
	defer ink_destroy(&ink)
	if clipped != nil { clipped^ = ink.clipped_pixels }

	// Outside any independent label coverage the composite equals the fills-only image.
	outside := compare(a.data, b.data, a.width, a.height, 0, nil, 0, ink.mask, true)
	testing.expectf(t, outside.differing == 0, "pixels changed outside label coverage: %d first (%d,%d)", outside.differing, outside.first_x, outside.first_y)
	// Inside coverage the capture matches the independent composite within one byte per blend.
	inside := compare(a.data, exp.bgra, a.width, a.height, 1, ink.blends, 1, ink.mask, false)
	testing.expectf(t, inside.over_tol == 0, "label ink mismatch: worst=%d over=%d first (%d,%d)", inside.worst, inside.over_tol, inside.first_x, inside.first_y)
	if expect_ink {
		testing.expect(t, ink.labels_with_ink > 0, "fixture must have visible ink")
		// The fills-only control must FAIL the same ink comparison.
		ctrl := compare(b.data, exp.bgra, a.width, a.height, 1, ink.blends, 1, ink.mask, false)
		testing.expectf(t, ctrl.over_tol > 0, "fills-only control passed the ink check (ink pixels=%d)", ink.ink_pixels)
	}
	if expect_japanese {
		testing.expectf(t, ink.japanese_pixels > 0, "no independent Japanese ink (labels with ink=%d)", ink.labels_with_ink)
	}
	for by in a.data {
		digest = digest * 1099511628211 + u64(by) + 1
	}
	return digest
}

// ---- visual states -----------------------------------------------------------------

@(test)
test_states_1x_and_2x :: proc(t: ^testing.T) {
	for kind in View_Kind {
		for sc in 1 ..= 2 {
			s: scene.Scene
			fx, ok := make_scene(t, &s, 1024, 760, i64(sc), kind)
			if !ok {continue}
			p: Painter
			if new_capture_painter(t, &p) {
				// Error shows a Japanese reason; Japanese shows Japanese provider and model text.
				check_view(t, &p, &s, true, kind == .Japanese || kind == .Error)
				want_mode := [View_Kind]dst.Mode {
					.Loading  = .Loading,
					.Error    = .Error,
					.Empty    = .Empty,
					.Normal   = .Normal,
					.Japanese = .Normal,
				}
				testing.expect_value(t, scene.observe(&s).mode, want_mode[kind])
			}
			destroy(&p)
			scene.destroy(&s)
			fixture_destroy(&fx)
		}
	}
}

@(test)
test_undersized_and_resize :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 1024, 760, 1, .Japanese)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)
	p: Painter
	if !new_capture_painter(t, &p) {return}
	defer destroy(&p)

	first := check_view(t, &p, &s, true, true)
	Step :: struct {
		w, h, sc: f64,
		mode:     dst.Mode,
	}
	// Includes the exact 320x200 threshold and the one-point-short undersized prompt.
	steps := [?]Step {
		{640, 400, 1, .Normal},
		{320, 200, 1, .Normal},
		{319, 200, 1, .Undersized},
		{320, 199, 1, .Undersized},
		{319, 199, 1, .Undersized},
		{319, 199, 2, .Undersized},
		{320, 200, 2, .Normal},
		{1024, 760, 2, .Normal},
		{1024, 760, 1, .Normal},
	}
	undersized_seen, fills_only_controls := 0, 0
	for z in steps {
		out, err := scene.on_resize(&s, z.w, z.h, z.sc, int(z.w * z.sc), int(z.h * z.sc))
		testing.expect_value(t, err, scene.Error.None)
		testing.expect_value(t, out.reject, dst.Reject.None)
		testing.expect_value(t, scene.observe(&s).mode, z.mode)
		// Ink and the fills-only negative control are required at every step, including undersized.
		check_view(t, &p, &s, true, z.mode == .Normal && z.w >= 1024)
		testing.expect_value(t, observe_vp(&p), scene.observe(&s).state.vp)
		fills_only_controls += 1
		if z.mode == .Undersized {undersized_seen += 1}
	}
	testing.expect_value(t, undersized_seen, 4)
	testing.expect_value(t, fills_only_controls, len(steps))
	// Returning to the initial state reproduces the first bytes exactly.
	testing.expect_value(t, check_view(t, &p, &s, true, true), first)
	// Rejected metrics (fractional, stale pixel extent, oversized, unsupported scale, NaN, zero)
	// leave the old committed viewport paintable with identical bytes.
	Bad :: struct {
		w, h, sc: f64,
		pw, ph:   int,
	}
	nan := math.nan_f64()
	bads := [?]Bad {
		{100.5, 100, 1, 100, 100},
		{1024, 760, 2, 1024, 760}, // stale pixel extent for scale 2
		{1024, 760, 1, 2048, 1520}, // pixel extent of the other scale
		{1024, 760, 3, 3072, 2280}, // unsupported scale
		{1e9, 760, 1, 0, 760}, // oversized
		{nan, 760, 1, 1024, 760},
		{0, 760, 1, 0, 760},
	}
	vp0 := scene.observe(&s).state.vp
	for b in bads {
		out, err := scene.on_resize(&s, b.w, b.h, b.sc, b.pw, b.ph)
		testing.expect_value(t, err, scene.Error.None)
		testing.expect_value(t, out.reject, dst.Reject.Invalid)
		testing.expect_value(t, scene.observe(&s).state.vp, vp0)
	}
	testing.expect_value(t, check_view(t, &p, &s, true, true), first)
}

observe_vp :: proc(p: ^Painter) -> dst.Viewport {
	st := (^State)(p.state)
	return dst.Viewport{st.w, st.h, st.scale}
}

@(test)
test_hover_and_wheel :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 1024, 760, 2, .Normal)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)
	p: Painter
	if !new_capture_painter(t, &p) {return}
	defer destroy(&p)

	base := check_view(t, &p, &s, true)
	gen_before := scene.observe(&s).state.generation
	detail_before := scene.observe(&s).detail_day
	day := dst.Target{kind = .Day, index = 3, metric = .Cost}
	x, y, found := scene.find_target_point(&s, day)
	if testing.expect(t, found, "day target must be visible") {
		pick_before, e0 := scene.pick(&s, x, y)
		testing.expect_value(t, e0, scene.Error.None)
		testing.expect_value(t, pick_before.target, day)
		_, err := scene.on_pointer(&s, .Move, x, y)
		testing.expect_value(t, err, scene.Error.None)
		hover := check_view(t, &p, &s, true)
		testing.expect(t, hover != base, "hover must change pixels")
		testing.expect_value(t, scene.observe(&s).state.generation, gen_before)
		testing.expect_value(t, scene.observe(&s).state.hover, day)
		// The detail date follows the hovered day, and painting never alters the pick.
		testing.expect(t, scene.observe(&s).detail_day != detail_before || detail_before == day.index, "detail day must follow hover")
		testing.expect_value(t, scene.observe(&s).detail_day, day.index)
		pick_after, e1 := scene.pick(&s, x, y)
		testing.expect_value(t, e1, scene.Error.None)
		testing.expect_value(t, pick_after, pick_before)
		// Leaving clears the hover and restores the base bytes.
		_, err = scene.on_pointer(&s, .Leave, -1, -1)
		testing.expect_value(t, err, scene.Error.None)
		testing.expect_value(t, check_view(t, &p, &s, true), base)
	}
	// Press and release on the 30 day control change the committed range and the pixels.
	rx, ry, rfound := scene.find_target_point(&s, dst.Target{.Range, 2, .Cost})
	if testing.expect(t, rfound, "range control must be visible") {
		before := check_view(t, &p, &s, true)
		_, e1 := scene.on_pointer(&s, .Down, rx, ry)
		testing.expect_value(t, e1, scene.Error.None)
		testing.expect_value(t, scene.observe(&s).state.press.valid, true)
		pressed := check_view(t, &p, &s, true)
		_, e2 := scene.on_pointer(&s, .Up, rx, ry)
		testing.expect_value(t, e2, scene.Error.None)
		testing.expect_value(t, scene.observe(&s).state.press.valid, false)
		testing.expect_value(t, scene.observe(&s).state.range, dst.Range.Days30)
		released := check_view(t, &p, &s, true)
		// The reducer state `press` is not rendered, so only the release (range change) is
		// required to move pixels; the pressed view is still fully oracle-checked above.
		_ = pressed
		testing.expect(t, released != before, "releasing on the 30 day control must change pixels")
	}
	// Keys: Tab, Shift+Tab, arrows, then focus loss clears and activation restores a paintable view.
	focus_digests: [4]u64
	_, kerr := scene.on_key(&s, dst.KEY_TAB, {}, false)
	testing.expect_value(t, kerr, scene.Error.None)
	testing.expect(t, scene.observe(&s).state.focus.kind != .None, "Tab must focus a control")
	focus_digests[0] = check_view(t, &p, &s, true)
	_, kerr = scene.on_key(&s, dst.KEY_RIGHT, {}, false)
	testing.expect_value(t, kerr, scene.Error.None)
	focus_digests[1] = check_view(t, &p, &s, true)
	_, kerr = scene.on_key(&s, dst.KEY_TAB, {.Shift}, false)
	testing.expect_value(t, kerr, scene.Error.None)
	focus_digests[2] = check_view(t, &p, &s, true)
	_, kerr = scene.on_key(&s, dst.KEY_LEFT, {}, false)
	testing.expect_value(t, kerr, scene.Error.None)
	focus_digests[3] = check_view(t, &p, &s, true)
	_, aerr := scene.on_active(&s, false)
	testing.expect_value(t, aerr, scene.Error.None)
	testing.expect_value(t, scene.observe(&s).state.focus.kind, dst.Focus_Kind.None)
	lost := check_view(t, &p, &s, true)
	testing.expect(t, lost != focus_digests[0], "focus loss must remove the focus ring pixels")
	_, aerr = scene.on_active(&s, true)
	testing.expect_value(t, aerr, scene.Error.None)
	check_view(t, &p, &s, true)

	// Wheel: pixels change exactly when the committed scroll offsets change.
	for d in ([?][2]f64{{120, 0}, {0, 80}, {-400, 0}, {0, -400}}) {
		sx0, sy0 := scene.observe(&s).state.sx, scene.observe(&s).state.sy
		pre := check_view(t, &p, &s, true)
		_, werr := scene.on_wheel(&s, 512, 400, d[0], d[1], true)
		testing.expect_value(t, werr, scene.Error.None)
		moved := scene.observe(&s).state.sx != sx0 || scene.observe(&s).state.sy != sy0
		post := check_view(t, &p, &s, true)
		testing.expectf(t, (post != pre) == moved, "wheel %v: moved=%v but pixels changed=%v", d, moved, post != pre)
	}
}

// A clip must provably cut through label ink in a real view, otherwise clip correctness is
// unobservable. Narrow plot witness (integrated from .riela/workflows/dashboard-paint/clip.odin.in):
// a wheel-scrolled 30-day chart whose partial tick label straddles the plot edge. The view is
// fully compared against the independent oracle, and the pick is stable across painting.
@(test)
test_clip_cuts_ink :: proc(t: ^testing.T) {
	for scale in ([?]i64{1, 2}) {
		s: scene.Scene
		fx, ok := make_scene(t, &s, 320, 800, scale, .Japanese)
		if !ok {return}
		defer fixture_destroy(&fx)
		defer scene.destroy(&s)
		p: Painter
		if !new_capture_painter(t, &p) {return}
		defer destroy(&p)
		x, y, found := scene.find_target_point(&s, dst.Target{.Range, 2, .Cost})
		if !testing.expect(t, found, "30 day control missing") {return}
		_, down := scene.on_pointer(&s, .Down, x, y)
		_, up := scene.on_pointer(&s, .Up, x, y)
		testing.expect_value(t, down, scene.Error.None)
		testing.expect_value(t, up, scene.Error.None)
		before := scene.observe(&s)
		testing.expect_value(t, before.state.range, dst.Range.Days30)
		layout, valid := dst.layout_compute(320, 800, i64(before.providers))
		if !testing.expect(t, valid, "invalid chart layout") {return}
		plot := layout.plot[0]
		// At 24 pt/day the centered tick at day index 11 lands on
		// the right plot edge, with a 20 pt margin still inside the image.
		offset := dst.col_edge(11, 30, dst.history_width(plot.w, 30)) + 12 - plot.w
		_, err := scene.on_wheel(&s, f64(plot.x + 1), f64(plot.y - before.state.sy + 1), f64(before.state.sx - offset), 0, true)
		testing.expect_value(t, err, scene.Error.None)
		testing.expect_value(t, scene.observe(&s).state.sx, offset)
		day := dst.Target{.Day, 11, .Cost}
		px, py, visible := scene.find_target_point(&s, day)
		if !testing.expect(t, visible, "partial day bar missing") {return}
		first, e1 := scene.pick(&s, px, py)
		testing.expect_value(t, e1, scene.Error.None)
		testing.expect_value(t, first.target, day)
		clipped: int
		check_view(t, &p, &s, true, false, &clipped)
		last, e2 := scene.pick(&s, px, py)
		testing.expect_value(t, e2, scene.Error.None)
		testing.expect_value(t, last, first)
		testing.expectf(t, clipped > 0, "no clipped tick ink at scale %d", scale)
	}
}

// ---- repeat, identity, limits --------------------------------------------------------

@(test)
test_warm_repeat_is_byte_identical :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 640, 400, 2, .Japanese)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)
	// The painter's own allocator is counted; the ambient allocator and the temp allocator
	// are counted separately while the warm repeats run, so every allocation is attributed.
	pc := Counting {
		backing = context.allocator,
	}
	p: Painter
	if !testing.expect_value(
		t,
		init(&p, .Capture, gp.Config{max_quads = 8192, max_labels = 8192}, mem.Allocator{procedure = counting_proc, data = &pc}),
		gp.Error.None,
	) {return}
	defer destroy(&p)
	ref, err := capture(&p, &s)
	defer gp.release(&ref)
	testing.expect_value(t, err, gp.Error.None)

	when GEKKO_HOOKS {
		gp.hooks_reset()
	}
	ambient := Counting {
		backing = context.allocator,
	}
	temp := Counting {
		backing = context.temp_allocator,
	}
	painter_allocs_before := pc.count
	REPEATS :: 100
	{
		context.allocator = mem.Allocator{procedure = counting_proc, data = &ambient}
		context.temp_allocator = mem.Allocator{procedure = counting_proc, data = &temp}
		for i in 0 ..< REPEATS {
			px, e := capture(&p, &s)
			if e != .None {
				testing.expectf(t, false, "repeat %d failed: %v", i, e)
				break
			}
			same := string(px.data) == string(ref.data)
			gp.release(&px)
			if !same {
				testing.expectf(t, false, "repeat %d differs", i)
				break
			}
		}
	}
	// Exactly one allocation per warm capture (the owned output); no scratch, temp or ambient allocation.
	testing.expect_value(t, pc.count - painter_allocs_before, REPEATS)
	testing.expect_value(t, temp.count, 0)
	testing.expect_value(t, ambient.count, 0)
	when GEKKO_HOOKS {
		c := gp.hooks_counts()
		testing.expect_value(t, c[.Sprite_New], 0)
		testing.expect_value(t, c[.Pipeline_New], 0)
		testing.expect_value(t, c[.Renderer_New], 0)
		testing.expect_value(t, c[.Target_New], 0)
		testing.expect_value(t, c[.Buffer_New], 0)
		testing.expect_value(t, c[.Output_New], REPEATS)
		testing.expect_value(t, c[.Hit] > 0, true)
		testing.expect_value(t, c[.Miss], 0)
		gp.hooks_reset()
	}
	o := dp_observe(&p, &s)
	testing.expect_value(t, o.sequence, u64(101))
}

dp_observe :: proc(p: ^Painter, s: ^scene.Scene) -> (o: struct {
		sequence: u64,
		bound:    bool,
		matches:   bool,
	}) {
	st := (^State)(p.state)
	return {sequence = st.sequence, bound = st.has_bound, matches = st.has_bound && st.bound == rawptr(s)}
}

@(test)
test_foreign_scene_and_failed_paint_do_not_advance :: proc(t: ^testing.T) {
	a, b: scene.Scene
	fa, oka := make_scene(t, &a, 320, 240, 1, .Normal)
	fb, okb := make_scene(t, &b, 320, 240, 1, .Normal)
	defer fixture_destroy(&fa)
	defer fixture_destroy(&fb)
	if !oka || !okb {return}
	defer scene.destroy(&a)
	defer scene.destroy(&b)
	p: Painter
	if !new_capture_painter(t, &p) {return}
	defer destroy(&p)

	px, err := capture(&p, &a)
	gp.release(&px)
	testing.expect_value(t, err, gp.Error.None)
	seq := (^State)(p.state).sequence
	// A different live scene with identical metrics is a different lifetime.
	px, err = capture(&p, &b)
	testing.expect_value(t, err, gp.Error.Not_Ready)
	testing.expect_value(t, px.data == nil, true)
	testing.expect_value(t, (^State)(p.state).sequence, seq)
	// The original scene is still paintable afterwards.
	px, err = capture(&p, &a)
	gp.release(&px)
	testing.expect_value(t, err, gp.Error.None)
	testing.expect_value(t, (^State)(p.state).sequence, seq + 1)
	// A scene that is not initialized is rejected without effect.
	dead: scene.Scene
	px, err = capture(&p, &dead)
	testing.expect_value(t, err, gp.Error.Not_Ready)
	testing.expect_value(t, (^State)(p.state).sequence, seq + 1)
}

@(test)
test_label_budget_boundaries :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 640, 400, 1, .Normal)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)
	n := len(scene.view(&s).labels)
	testing.expect(t, n > 0, "fixture must have labels")

	// Zero budget, one short: Capacity, no pixels, scratch untouched.
	for budget in ([?]int{0, n - 1}) {
		p: Painter
		testing.expect_value(t, init(&p, .Capture, gp.Config{max_quads = 8192, max_labels = budget}), gp.Error.None)
		px, err := capture(&p, &s)
		testing.expect_value(t, err, gp.Error.Capacity)
		testing.expect_value(t, px.data == nil, true)
		testing.expect_value(t, (^State)(p.state).sequence, u64(0))
		destroy(&p)
	}
	// Exact budget fits.
	p: Painter
	testing.expect_value(t, init(&p, .Capture, gp.Config{max_quads = 8192, max_labels = n}), gp.Error.None)
	px, err := capture(&p, &s)
	gp.release(&px)
	testing.expect_value(t, err, gp.Error.None)
	// Scratch is all zero after success.
	for l in (^State)(p.state).scratch {
		testing.expect(t, l.text == "" && l.size_pt == 0 && l.family == "", "scratch must be zero")
	}
	destroy(&p)

	// Fill budget one short of the surviving fills: Capacity from Gekko, then recovery.
	q: Painter
	testing.expect_value(t, init(&q, .Capture, gp.Config{max_quads = 1, max_labels = n}), gp.Error.None)
	px, err = capture(&q, &s)
	testing.expect_value(t, err, gp.Error.Capacity)
	testing.expect_value(t, px.data == nil, true)
	testing.expect_value(t, (^State)(q.state).sequence, u64(0))
	for l in (^State)(q.state).scratch {
		testing.expect(t, l.text == "" && l.size_pt == 0, "scratch must be zero after failure")
	}
	destroy(&q)
}

@(test)
test_init_attach_and_destroy_guards :: proc(t: ^testing.T) {
	testing.expect_value(t, init(nil, .Capture, {}), gp.Error.Bad_Input)
	p: Painter
	testing.expect_value(t, init(&p, Mode(7), {}), gp.Error.Bad_Input)
	testing.expect_value(t, init(&p, .Capture, gp.Config{max_quads = -1}), gp.Error.Bad_Input)
	testing.expect_value(t, init(&p, .Capture, gp.Config{max_labels = -1}), gp.Error.Bad_Input)
	testing.expect_value(t, init(&p, .Capture, gp.Config{max_labels = max(int)}), gp.Error.Capacity)
	testing.expect_value(t, init(&p, .Capture, {}, mem.Allocator{}), gp.Error.Bad_Input)
	testing.expect_value(t, p.state == nil, true)
	testing.expect_value(t, init(&p, .Window, gp.Config{max_quads = 4, max_labels = 4}), gp.Error.None)
	testing.expect_value(t, init(&p, .Window, {}), gp.Error.Already_Initialized)

	draw_cb :: proc(h: ^gp.Host, w: ^win.Window, f: win.Frame) -> bool {return false}

	// Missing draw, occupied slots, each nonzero Host.scene field, NaN, zero-length slice with pointer.
	h: gp.Host
	testing.expect_value(t, attach(&p, &h), gp.Error.Bad_Input)
	h.draw = draw_cb
	nan := math.nan_f64()
	backing: [1]gp.Label
	bad: [9]gp.Host
	for &x in bad {x.draw = draw_cb}
	bad[0].scene.scene = (^ui.Window)(&backing)
	bad[1].scene.generation = 1
	bad[2].scene.width = 1
	bad[3].scene.height = nan
	bad[4].scene.scale = nan
	bad[5].scene.clear = {0, 0, 0, 0.5}
	bad[6].scene.labels = backing[:0]
	bad[7].scene.clear = {f32(nan), 0, 0, 0}
	bad[8].scene.labels = backing[:1]
	for &x in bad {
		testing.expect_value(t, attach(&p, &x), gp.Error.Bad_Input)
		testing.expect_value(t, x.painter == nil, true)
	}
	// Occupied painter slot.
	occupied := gp.Host{draw = draw_cb}
	occupied.painter = (^gp.Painter)(&backing)
	testing.expect_value(t, attach(&p, &occupied), gp.Error.Already_Initialized)
	// Capture painter cannot attach.
	c: Painter
	testing.expect_value(t, init(&c, .Capture, {}), gp.Error.None)
	testing.expect_value(t, attach(&c, &h), gp.Error.Not_Ready)
	destroy(&c)
	// Dead painter.
	dead: Painter
	testing.expect_value(t, attach(&dead, &h), gp.Error.Not_Ready)
	// Success, duplicate, detach without run, repeated destroy.
	testing.expect_value(t, attach(&p, &h), gp.Error.None)
	testing.expect_value(t, h.painter != nil, true)
	h2 := gp.Host{draw = draw_cb}
	testing.expect_value(t, attach(&p, &h2), gp.Error.Already_Initialized)
	destroy(&p)
	testing.expect_value(t, h.painter == nil, true)
	testing.expect_value(t, p.state == nil, true)
	destroy(&p)
	destroy(nil)
}

@(test)
test_wrong_mode_and_unattached :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 320, 240, 1, .Loading)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)
	w: Painter
	testing.expect_value(t, init(&w, .Window, gp.Config{max_quads = 64, max_labels = 64}), gp.Error.None)
	defer destroy(&w)
	// A window painter cannot capture.
	px, err := capture(&w, &s)
	testing.expect_value(t, err, gp.Error.Not_Ready)
	testing.expect_value(t, px.data == nil, true)
	// An unattached window painter cannot draw.
	testing.expect_value(t, draw(&w, &s, {}), gp.Error.Not_Ready)
	// Nil arguments.
	testing.expect_value(t, draw(nil, &s, {}), gp.Error.Bad_Input)
	c: Painter
	testing.expect_value(t, init(&c, .Capture, {max_quads = 64, max_labels = 64}), gp.Error.None)
	defer destroy(&c)
	_, err = capture(&c, nil)
	testing.expect_value(t, err, gp.Error.Bad_Input)
	_, err = capture(nil, &s)
	testing.expect_value(t, err, gp.Error.Bad_Input)
}

// ---- scalar decisions ------------------------------------------------------------------

@(test)
test_submit_decide_first_failure_precedence :: proc(t: ^testing.T) {
	want := [7]gp.Error{.Bad_Input, .Not_Ready, .Bad_Input, .Not_Ready, .Capacity, .Bad_Input, .Capacity}
	// Every subset of the seven predicates: the first set bit decides.
	for mask in 0 ..< 128 {
		f := Submit_Facts {
			p_nil         = mask & 1 != 0,
			state_bad     = mask & 2 != 0,
			s_nil         = mask & 4 != 0,
			scene_bad     = mask & 8 != 0,
			seq_exhausted = mask & 16 != 0,
			geometry_bad  = mask & 32 != 0,
			labels_over   = mask & 64 != 0,
		}
		g, e := submit_decide(f)
		if mask == 0 {
			testing.expect_value(t, g, 0)
			testing.expect_value(t, e, gp.Error.None)
			continue
		}
		first := 0
		for first < 7 && mask & (1 << uint(first)) == 0 {first += 1}
		testing.expect_value(t, g, first + 1)
		testing.expect_value(t, e, want[first])
	}
	iwant := [4]gp.Error{.Bad_Input, .Already_Initialized, .Bad_Input, .Capacity}
	for mask in 1 ..< 16 {
		g, e := init_decide(Init_Facts{p_nil = mask & 1 != 0, live = mask & 2 != 0, bad_config = mask & 4 != 0, count_over = mask & 8 != 0})
		first := 0
		for mask & (1 << uint(first)) == 0 {first += 1}
		testing.expect_value(t, g, first + 1)
		testing.expect_value(t, e, iwant[first])
	}
	awant := [4]gp.Error{.Bad_Input, .Not_Ready, .Already_Initialized, .Bad_Input}
	for mask in 1 ..< 16 {
		g, e := attach_decide(Attach_Facts{nil_arg = mask & 1 != 0, not_ready = mask & 2 != 0, occupied = mask & 4 != 0, bad_host = mask & 8 != 0})
		first := 0
		for mask & (1 << uint(first)) == 0 {first += 1}
		testing.expect_value(t, g, first + 1)
		testing.expect_value(t, e, awant[first])
	}
}

@(test)
test_arithmetic_boundaries :: proc(t: ^testing.T) {
	testing.expect(t, count_fits(0, 80) && count_fits(max(int) / 80, 80) && !count_fits(max(int) / 80 + 1, 80), "count_fits bound")
	testing.expect(t, !count_fits(-1, 80) && !count_fits(1, 0), "count_fits domain")
	testing.expect(t, list_fits(0, 0) && list_fits(8192, 8192) && !list_fits(8193, 8192), "list_fits inclusive")
	testing.expect(t, viewport_ok(8192, 8192, 2) && !viewport_ok(8193, 8192, 2) && viewport_ok(16384, 16384, 1) && !viewport_ok(16385, 1, 1), "viewport bounds")
	testing.expect(t, !viewport_ok(0, 5, 1) && !viewport_ok(5, 5, 3) && !viewport_ok(5, 5, 0), "viewport domain")
	testing.expect(t, metrics_match(10, 20, 2, 10, 20, 2, 20, 40), "metrics match")
	testing.expect(t, metrics_match(960, 539, 2, 960, 539.5, 2, 1920, 1079), "fractional 2x height admitted")
	testing.expect(t, !metrics_match(960, 539, 2, 960, 539.5, 2, 1920, 1078) && !metrics_match(960, 538, 2, 960, 539.5, 2, 1920, 1079) && !metrics_match(960, 539, 2, 960, 539.5, 2, 1920, 1080), "fractional mismatch")
	testing.expect(t, !metrics_match(10, 20, 1, 10.5, 20, 1, 10, 20) && !metrics_match(10, 20, 1, 10, 20, 1, 0, 20) && !metrics_match(10, 20, 1, 10, 20, 1, 10, MAX_AXIS + 1), "fractional 1x and range")
	testing.expect(t, !metrics_match(10, 20, 2, 10, 20, 2, 20, 41) && !metrics_match(10, 20, 2, 10, 20, 1, 10, 20) && !metrics_match(10, 20, 1, 10.5, 20, 1, 10, 20), "metrics mismatch")
	testing.expect(t, !seq_exhausted(max(u64) - 1) && seq_exhausted(max(u64)), "sequence exhaustion")
	testing.expect_value(t, seq_next(max(u64) - 1), max(u64))
	testing.expect(t, owner_admits(false, nil, rawptr(uintptr(1))) && owner_admits(true, rawptr(uintptr(2)), rawptr(uintptr(2))) && !owner_admits(true, rawptr(uintptr(2)), rawptr(uintptr(3))), "owner admission")
}

// ---- allocation failure and recovery ------------------------------------------------------

Counting :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int,
	failed:  bool,
}

counting_proc :: proc(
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
	c := (^Counting)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		c.count += 1
		if c.fail_at > 0 && c.count == c.fail_at {
			c.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

@(test)
test_allocation_sweep_with_recovery :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 320, 240, 2, .Japanese)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)

	// Reference from an unfaulted painter.
	rp: Painter
	if !new_capture_painter(t, &rp) {return}
	defer destroy(&rp)
	ref, rerr := capture(&rp, &s)
	defer gp.release(&ref)
	testing.expect_value(t, rerr, gp.Error.None)

	swept := 0
	for k in 1 ..= 64 {
		c := Counting {
			backing = context.allocator,
			fail_at = k,
		}
		alloc := mem.Allocator {
			procedure = counting_proc,
			data      = &c,
		}
		p: Painter
		ierr := init(&p, .Capture, gp.Config{max_quads = 8192, max_labels = 8192}, alloc)
		if ierr != .None {
			testing.expect_value(t, ierr, gp.Error.Allocation)
			testing.expect_value(t, p.state == nil, true)
			swept += 1
			continue
		}
		px, cerr := capture(&p, &s)
		if cerr != .None {
			testing.expect_value(t, cerr, gp.Error.Allocation)
			testing.expect_value(t, px.data == nil, true)
			testing.expect_value(t, (^State)(p.state).sequence, u64(0))
			c.fail_at = 0
			px, cerr = capture(&p, &s)
			swept += 1
		}
		if testing.expect_value(t, cerr, gp.Error.None) {
			testing.expect(t, string(px.data) == string(ref.data), "recovered capture must equal the reference")
		}
		gp.release(&px)
		destroy(&p)
		if !c.failed {
			break // every ordinal up to the success point has been swept
		}
	}
	testing.expect(t, swept > 0, "the sweep must hit at least one fault")
}

// Labels come from the scene's cached shaped-line view; submit adds no layout pass and
// repeated captures reuse the same label text and produce identical pixels.
@(test)
test_cached_labels_reused_across_captures :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 640, 400, 2, .Normal)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)
	p: Painter
	if !new_capture_painter(t, &p) {return}
	defer destroy(&p)
	before := scene.view(&s)
	testing.expect(t, len(before.labels) > 0, "fixture must produce labels")
	first_text := before.labels[0].text
	a, e1 := capture(&p, &s)
	defer gp.release(&a)
	testing.expect_value(t, e1, gp.Error.None)
	b, e2 := capture(&p, &s)
	defer gp.release(&b)
	testing.expect_value(t, e2, gp.Error.None)
	after := scene.view(&s)
	testing.expect_value(t, len(after.labels), len(before.labels))
	testing.expect(t, raw_data(after.labels[0].text) == raw_data(first_text), "label text must come from the cached shaped line")
	testing.expect(t, string(a.data) == string(b.data), "repeat captures must be byte identical")
}
