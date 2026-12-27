#+test
package dashboard_scene

import "core:testing"
import sm "../sys_metrics"
import dst "state"
import po "panel_order"

@(test)
test_system_frame_guards_and_copy :: proc(t: ^testing.T) {
	frame := sm.Frame{seq = 37}
	_, closed := set_system(nil, &frame)
	testing.expect_value(t, closed, Error.Closed)
	s: Scene
	testing.expect_value(t, init(&s, 800, 600, 1), Error.None)
	defer destroy(&s)
	s.busy = true
	_, busy := set_system(&s, &frame)
	testing.expect_value(t, busy, Error.Busy)
	s.busy = false
	changed, err := set_system(&s, &frame)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !changed && s.sys_have && s.sys_frame.seq == 37)
	frame.seq = 42
	testing.expect_value(t, s.sys_frame.seq, u64(37))
}

@(test)
test_system_collapse_pointer_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	if !testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None) { return }
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	l, ok := layout_cached(&s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), true, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	if !testing.expect(t, ok) { return }
	_, s.st.sy = dst.max_offsets(s.st, source_info(&s.src))
	slot := dst.collapse_slot(l.sections[.System])
	x, y := f64(slot.x+2), f64(slot.y+2-s.st.sy)
	hit, _ := dst.panel_hit(l, slot.x+2, slot.y+2, true, .None)
	testing.expect_value(t, hit, po.Panel.None)
	_, e := on_pointer(&s, .Down, x, y)
	testing.expect_value(t, e, Error.None)
	testing.expect(t, s.st.drag.source == .None && !s.st.press.valid)
	out, e2 := on_pointer(&s, .Up, x, y)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, out.changed && .System in s.st.collapsed)
	testing.expect_value(t, system_toggle_count(&s), u64(1))
	l, ok = layout_cached(&s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), true, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	if !testing.expect(t, ok) { return }
	testing.expect_value(t, l.sections[.System].h, i64(dst.COLLAPSED_H-16))
	slot = dst.collapse_slot(l.sections[.System])
	x, y = f64(slot.x+2), f64(slot.y+2-s.st.sy)
	_, e = on_pointer(&s, .Down, x, y)
	testing.expect_value(t, e, Error.None)
	out, e2 = on_pointer(&s, .Up, x, y)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, out.changed && .System not_in s.st.collapsed)
	testing.expect_value(t, system_toggle_count(&s), u64(2))
}
