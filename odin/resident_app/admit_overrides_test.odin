#+test
#+build darwin
package resident_app

import "core:math"
import "core:testing"
import ds "../dashboard_scene"

@(test)
admit_rejects_bad_borrowed_fields :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)

	rules := [1]ds.Color_Rule{{key = "m", color = {1, 0, 0, 1}}}
	s.source.colors = {models = rules[:]}
	s.source.status_note = "box unreachable"
	testing.expect_value(t, admit(&s, context.allocator), Error.None)

	nan := math.nan_f64()
	rules[0].color[0] = f32(nan)
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	rules[0].color[0] = 2
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	rules[0] = {key = "", color = {0, 0, 0, 1}}
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)

	s.source.colors = {}
	s.source.status_note = "two\nlines"
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
}
