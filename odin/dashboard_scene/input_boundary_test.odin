#+test
package dashboard_scene

import "core:testing"
import dst "state"

// At 2x the final half point is visible, but neither far edge belongs to the viewport.
@(test)
test_wheel_half_open_viewport :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	f := ready_scene(t, &s, 320, 200, 2)
	defer fixture_destroy(&f)
	defer destroy(&s)
	for pt in ([4][2]f64{{320, 10}, {10, 200}, {-0.5, 10}, {10, -0.5}}) {
		_, err := on_wheel(&s, pt[0], pt[1], 0, -50, true)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, observe(&s).state.sy, 0)
	}
	_, err := on_wheel(&s, 319.5, 199.5, 0, -50, true)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, observe(&s).state.sy, 50)
}

// Activating the same day twice must clear its pin without requiring Escape.
@(test)
test_repeat_day_activation_unpins :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	f := ready_scene(t, &s, 1024, 760, 1)
	defer fixture_destroy(&f)
	defer destroy(&s)
	x, y, ok := find_target_point(&s, dst.Target{.Day, 5, .Cost})
	if !testing.expect(t, ok) {
		return
	}
	for want in ([3]i64{5, -1, 5}) {
		_, down_err := on_pointer(&s, .Down, x, y)
		_, up_err := on_pointer(&s, .Up, x, y)
		testing.expect_value(t, down_err, Error.None)
		testing.expect_value(t, up_err, Error.None)
		testing.expect_value(t, observe(&s).state.pin, want)
	}
}

