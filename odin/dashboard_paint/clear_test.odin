#+test
#+build darwin
package dashboard_paint

import "core:testing"
import scene "../dashboard_scene"
import gp "../../vendor/gekko/scene_paint"

@(test)
capture_with_clear_threads_the_clear :: proc(t: ^testing.T) {
	s: scene.Scene
	testing.expect_value(t, scene.init_resident(&s, 320, 200, 1, context.allocator), scene.Error.None)
	defer scene.destroy(&s)
	p: Painter
	testing.expect_value(t, init(&p, .Capture, gp.Config{max_quads = 8192, max_labels = 8192}, context.allocator), gp.Error.None)
	defer destroy(&p)
	// Distinctive opaque red clear: the uncovered gap must be exactly it,
	// proving capture_with_clear threads into gp.Scene.clear.
	px, e := capture_with_clear(&p, &s, {1, 0, 0, 1})
	testing.expect_value(t, e, gp.Error.None)
	if e == .None {
		defer gp.release(&px)
		idx := 2 * px.stride + 8
		testing.expect_value(t, px.data[idx + 2], u8(255))
		testing.expect_value(t, px.data[idx + 1], u8(0))
		testing.expect_value(t, px.data[idx], u8(0))
		testing.expect_value(t, px.data[idx + 3], u8(255))
	}
	testing.expect(t, len(scene.view(&s).labels) > 0, "scene has labels for the omission regression")
	// Labels-omitted capture shares the clear and must not index the
	// zero-length label scratch with the scene's labels (regression:
	// paint.odin bounds trap at the label copy when omit_labels).
	pxn, en := capture_with_clear_no_labels(&p, &s, {1, 0, 0, 1})
	testing.expect_value(t, en, gp.Error.None)
	if en == .None {
		defer gp.release(&pxn)
		idx := 2 * pxn.stride + 8
		testing.expect_value(t, pxn.data[idx + 2], u8(255))
		testing.expect_value(t, pxn.data[idx + 3], u8(255))
	}
	// Default capture still uses the opaque CLEAR.
	px2, e2 := capture(&p, &s)
	testing.expect_value(t, e2, gp.Error.None)
	if e2 == .None {
		defer gp.release(&px2)
		idx := 2 * px2.stride + 8
		testing.expect_value(t, px2.data[idx + 3], u8(255))
		testing.expect(t, px2.data[idx + 2] != 255, "default clear is not the custom clear")
	}
}
