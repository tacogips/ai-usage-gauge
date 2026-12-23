#+test
#+build darwin
package dashboard_paint

// State transitions, borrowed text, failed replacement, failed capture after a resize and
// growth sweeps. Real Metal captures against the independent oracle in paint_test.odin.

import "core:mem"
import "core:strings"
import "core:testing"
import scene "../dashboard_scene"
import dst "../dashboard_scene/state"
import gp "../../vendor/gekko/scene_paint"

has_text :: proc(v: scene.View, needle: string) -> bool {
	for l in v.labels {
		if strings.contains(l.text, needle) {return true}
	}
	return false
}

@(test)
test_loading_after_data_and_error_reasons :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 640, 400, 1, .Japanese)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)
	p: Painter
	if !new_capture_painter(t, &p) {return}
	defer destroy(&p)

	check_view(t, &p, &s, true, true)
	testing.expect(t, has_text(scene.view(&s), "日本語"), "populated view must show the Japanese provider")
	// Loading after data: no stale provider text survives, and the view still paints with ink.
	testing.expect_value(t, scene.set_status(&s, .Loading), scene.Error.None)
	testing.expect_value(t, scene.observe(&s).mode, dst.Mode.Loading)
	check_view(t, &p, &s, true)
	testing.expect(t, !has_text(scene.view(&s), "日本語") && !has_text(scene.view(&s), "claude"), "stale provider text after Loading")
	// Invalid reasons fall back to the fixed message; each view is independently verified.
	long, _ := strings.repeat("x", 161)
	defer delete(long)
	invalid := [?]string{"", "two\nlines", "\xff\xfe", long}
	for r, i in invalid {
		testing.expect_value(t, scene.set_status(&s, .Error, r), scene.Error.None)
		testing.expect_value(t, scene.observe(&s).mode, dst.Mode.Error)
		testing.expectf(t, has_text(scene.view(&s), scene.DEFAULT_REASON), "invalid reason %d must show the default", i)
		check_view(t, &p, &s, true)
	}
	// A valid Japanese reason is shown verbatim with Japanese ink.
	testing.expect_value(t, scene.set_status(&s, .Error, "取得に失敗しました"), scene.Error.None)
	testing.expect(t, has_text(scene.view(&s), "取得に失敗しました"), "valid reason shown")
	check_view(t, &p, &s, true, true)
	// Data again: the error text is gone.
	testing.expect_value(t, scene.replace_source(&s, input_of(fx)), scene.Error.None)
	testing.expect(t, !has_text(scene.view(&s), "取得に失敗しました"), "stale reason after data")
	check_view(t, &p, &s, true, true)
}

// No borrowed string may survive scene publication: mutating or freeing the caller's text after
// the call must not change a single captured byte.
@(test)
test_caller_buffers_are_not_retained :: proc(t: ^testing.T) {
	s: scene.Scene
	if !testing.expect_value(t, scene.init(&s, 640, 400, 2), scene.Error.None) {return}
	defer scene.destroy(&s)
	p: Painter
	if !new_capture_painter(t, &p) {return}
	defer destroy(&p)

	reason := make([]byte, len("取得に失敗しました"))
	copy(reason, "取得に失敗しました")
	testing.expect_value(t, scene.set_status(&s, .Error, string(reason)), scene.Error.None)
	ref, e0 := capture(&p, &s)
	defer gp.release(&ref)
	testing.expect_value(t, e0, gp.Error.None)
	for &b in reason {b = 'Z'}
	delete(reason)
	again, e1 := capture(&p, &s)
	testing.expect_value(t, e1, gp.Error.None)
	testing.expect(t, string(again.data) == string(ref.data), "reason bytes retained by reference")
	// The owned pixels are independent of the painter: scribbling on them changes nothing later.
	for i in 0 ..< min(64, len(again.data)) {again.data[i] = 0xAA}
	third, e2 := capture(&p, &s)
	testing.expect_value(t, e2, gp.Error.None)
	testing.expect(t, string(third.data) == string(ref.data), "capture depends on a prior output buffer")
	gp.release(&again)
	gp.release(&third)

	// Source text: heap clones that the caller poisons and frees right after replace_source.
	fx := fixture_make(true, true)
	defer fixture_destroy(&fx)
	clones := make([dynamic][]byte)
	defer delete(clones)
	for &sess in fx.sessions {
		a := make([]byte, len(sess.agent))
		copy(a, sess.agent)
		m := make([]byte, len(sess.model))
		copy(m, sess.model)
		append(&clones, a, m)
		sess.agent = string(a)
		sess.model = string(m)
	}
	testing.expect_value(t, scene.replace_source(&s, input_of(fx)), scene.Error.None)
	ref2, e3 := capture(&p, &s)
	defer gp.release(&ref2)
	testing.expect_value(t, e3, gp.Error.None)
	testing.expect(t, string(ref2.data) != string(ref.data), "source must change the pixels")
	for c in clones {
		mem.set(raw_data(c), 'Q', len(c))
	}
	again2, e4 := capture(&p, &s)
	testing.expect_value(t, e4, gp.Error.None)
	testing.expect(t, string(again2.data) == string(ref2.data), "source text retained by reference")
	gp.release(&again2)
	for c in clones {delete(c)}
	again3, e5 := capture(&p, &s)
	testing.expect_value(t, e5, gp.Error.None)
	testing.expect(t, string(again3.data) == string(ref2.data), "freed source text still referenced")
	gp.release(&again3)
}

// A failed replacement (uncovered calendar, injected allocation failure at every ordinal) leaves
// the published view and the exact captured bytes unchanged, and a retry succeeds.
@(test)
test_failed_replace_source_preserves_bytes :: proc(t: ^testing.T) {
	empty := fixture_make(false, false)
	defer fixture_destroy(&empty)
	empty_ref: []byte
	{
		s: scene.Scene
		if !testing.expect_value(t, scene.init(&s, 640, 400, 1), scene.Error.None) {return}
		defer scene.destroy(&s)
		testing.expect_value(t, scene.replace_source(&s, input_of(empty)), scene.Error.None)
		p: Painter
		if !new_capture_painter(t, &p) {return}
		defer destroy(&p)
		px, err := capture(&p, &s)
		defer gp.release(&px)
		if !testing.expect_value(t, err, gp.Error.None) {return}
		empty_ref = make([]byte, len(px.data))
		copy(empty_ref, px.data)
	}
	defer delete(empty_ref)

	faults, bad_calendar := 0, 0
	for k in 1 ..= 64 {
		c := Counting {
			backing = context.allocator,
		}
		alloc := mem.Allocator {
			procedure = counting_proc,
			data      = &c,
		}
		s: scene.Scene
		if !testing.expect_value(t, scene.init(&s, 640, 400, 1, alloc), scene.Error.None) {return}
		fxn := fixture_make(false, true)
		testing.expect_value(t, scene.replace_source(&s, input_of(fxn)), scene.Error.None)
		p: Painter
		if !new_capture_painter(t, &p) {
			scene.destroy(&s)
			fixture_destroy(&fxn)
			return
		}
		ref, e0 := capture(&p, &s)
		testing.expect_value(t, e0, gp.Error.None)
		gen := scene.observe(&s).state.generation
		labels := len(scene.view(&s).labels)

		if k == 1 {
			// Sessions with no offsets covering the calendar.
			bad := fixture_make(false, true)
			delete(bad.offsets)
			bad.offsets = nil
			err := scene.replace_source(&s, input_of(bad))
			testing.expect(t, err != .None, "an uncovered calendar must be rejected")
			bad_calendar += 1
			again, e := capture(&p, &s)
			testing.expect_value(t, e, gp.Error.None)
			testing.expect(t, string(again.data) == string(ref.data), "bytes changed after a rejected source")
			testing.expect_value(t, scene.observe(&s).state.generation, gen)
			testing.expect_value(t, len(scene.view(&s).labels), labels)
			gp.release(&again)
			fixture_destroy(&bad)
		}

		c.fail_at = c.count + k
		err := scene.replace_source(&s, input_of(empty))
		injected := c.failed
		if injected {
			faults += 1
			testing.expect(t, err != .None, "an allocation failure must be reported")
			testing.expect_value(t, scene.observe(&s).state.generation, gen)
			testing.expect_value(t, len(scene.view(&s).labels), labels)
			again, e := capture(&p, &s)
			testing.expect_value(t, e, gp.Error.None)
			testing.expect(t, string(again.data) == string(ref.data), "bytes changed after an allocation-failed source")
			gp.release(&again)
			c.fail_at = 0
			testing.expect_value(t, scene.replace_source(&s, input_of(empty)), scene.Error.None)
		} else {
			testing.expect_value(t, err, scene.Error.None)
		}
		after, e := capture(&p, &s)
		testing.expect_value(t, e, gp.Error.None)
		testing.expect(t, string(after.data) == string(empty_ref), "retry must reach the empty view bytes")
		gp.release(&after)
		gp.release(&ref)
		destroy(&p)
		scene.destroy(&s)
		fixture_destroy(&fxn)
		if !injected {break}
	}
	testing.expect(t, faults > 0, "the sweep must hit at least one allocation failure")
	testing.expect_value(t, bad_calendar, 1)
}

// A failed capture after a successful resize: the scene already holds the new viewport while the
// painter keeps its last accepted extent, then the retry recovers. Swept over every allocation of
// the growth capture and the first ordinals of a warm changed capture; earlier owned Pixels
// survive all of it and the painter's teardown.
@(test)
test_failed_capture_after_resize_and_growth_sweep :: proc(t: ^testing.T) {
	s: scene.Scene
	fx, ok := make_scene(t, &s, 320, 240, 1, .Japanese)
	if !ok {return}
	defer fixture_destroy(&fx)
	defer scene.destroy(&s)

	small_vp := scene.observe(&s).state.vp
	rp: Painter
	if !new_capture_painter(t, &rp) {return}
	small_ref, e := capture(&rp, &s)
	defer gp.release(&small_ref)
	if !testing.expect_value(t, e, gp.Error.None) {
		destroy(&rp)
		return
	}
	_, rerr := scene.on_resize(&s, 640, 400, 2, 1280, 800)
	testing.expect_value(t, rerr, scene.Error.None)
	big_vp := scene.observe(&s).state.vp
	big_ref, e2 := capture(&rp, &s)
	defer gp.release(&big_ref)
	testing.expect_value(t, e2, gp.Error.None)
	destroy(&rp)

	faults := 0
	for k in 1 ..= 64 {
		_, back := scene.on_resize(&s, 320, 240, 1, 320, 240)
		testing.expect_value(t, back, scene.Error.None)
		pc := Counting {
			backing = context.allocator,
		}
		p: Painter
		if !testing.expect_value(
			t,
			init(&p, .Capture, gp.Config{max_quads = 8192, max_labels = 8192}, mem.Allocator{procedure = counting_proc, data = &pc}),
			gp.Error.None,
		) {return}
		prior, e0 := capture(&p, &s) // survives every failure below and the painter's teardown
		testing.expect_value(t, e0, gp.Error.None)
		keep := make([]byte, len(prior.data))
		copy(keep, prior.data)

		_, rerr_k := scene.on_resize(&s, 640, 400, 2, 1280, 800)
		testing.expect_value(t, rerr_k, scene.Error.None)
		pc.fail_at = pc.count + k
		px, err := capture(&p, &s)
		injected := pc.failed
		if injected {
			faults += 1
			testing.expect_value(t, err, gp.Error.Allocation)
			testing.expect_value(t, px.data == nil, true)
			// Scene identity moved on, the painter's accepted extent did not.
			testing.expect_value(t, scene.observe(&s).state.vp, big_vp)
			testing.expect_value(t, observe_vp(&p), small_vp)
			testing.expect_value(t, (^State)(p.state).sequence, u64(1))
			for l in (^State)(p.state).scratch {
				testing.expect(t, l.text == "" && l.size_pt == 0, "scratch must be zero after failure")
			}
			testing.expect(t, string(prior.data) == string(keep), "a failed capture changed earlier pixels")
			pc.fail_at = 0
			px, err = capture(&p, &s)
		}
		if testing.expect_value(t, err, gp.Error.None) {
			testing.expect(t, string(px.data) == string(big_ref.data), "recovered growth capture must equal the reference")
			testing.expect_value(t, observe_vp(&p), big_vp)
			testing.expect_value(t, (^State)(p.state).sequence, u64(2))
		}
		// Warm changed capture: hover a day, sweep the first few ordinals of the next capture.
		dx, dy, found := scene.find_target_point(&s, dst.Target{kind = .Day, index = 3, metric = .Cost})
		if found && k <= 4 {
			// Click pins day 3 (hover alone is a stable-pixel no-op since 28be0f9).
			_, perr := scene.on_pointer(&s, .Down, dx, dy)
			testing.expect_value(t, perr, scene.Error.None)
			_, perr = scene.on_pointer(&s, .Up, dx, dy)
			testing.expect_value(t, perr, scene.Error.None)
			pc.failed = false
			pc.fail_at = pc.count + k
			wpx, werr := capture(&p, &s)
			if pc.failed {
				testing.expect_value(t, werr, gp.Error.Allocation)
				testing.expect_value(t, wpx.data == nil, true)
				testing.expect_value(t, (^State)(p.state).sequence, u64(2))
				pc.fail_at = 0
				wpx, werr = capture(&p, &s)
			}
			testing.expect_value(t, werr, gp.Error.None)
			testing.expect(t, string(wpx.data) != string(big_ref.data), "pinning a day must change the warm capture")
			gp.release(&wpx)
			// Escape unpins; deactivating then reactivating drops the click's day focus.
			_, _ = scene.on_key(&s, dst.KEY_ESCAPE, {}, false)
			_, _ = scene.on_active(&s, false)
			_, _ = scene.on_active(&s, true)
			_, lerr := scene.on_pointer(&s, .Leave, -1, -1)
			testing.expect_value(t, lerr, scene.Error.None)
		}
		gp.release(&px)
		destroy(&p)
		// Earlier owned pixels outlive the painter.
		testing.expect(t, string(prior.data) == string(keep), "painter teardown changed earlier pixels")
		testing.expect(t, string(prior.data) == string(small_ref.data), "prior pixels differ from the small reference")
		gp.release(&prior)
		delete(keep)
		if !injected {break}
	}
	testing.expect(t, faults > 0, "the sweep must hit at least one fault")
}
