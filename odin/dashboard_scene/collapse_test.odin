#+test
package dashboard_scene

import "core:testing"
import po "panel_order"
import dst "state"

@(test)
collapsed_panels_shrink_to_a_strip :: proc(t: ^testing.T) {
	open, ok := dst.layout_compute(960, 720, 2, true, 1)
	testing.expect(t, ok)
	shut, sok := dst.layout_compute(960, 720, 2, true, 1, {}, false, false, {po.Panel.Overview, po.Panel.Subscription, po.Panel.Charts, po.Panel.Detail, po.Panel.System})
	testing.expect(t, sok)
	for id in po.DEFAULT {
		testing.expect_value(t, shut.sections[id].h, i64(dst.COLLAPSED_H - 16))
	}
	testing.expect(t, shut.content_h < open.content_h)
	testing.expect_value(t, shut.plot[0].h, i64(0))
	testing.expect_value(t, shut.plot[0].w, open.plot[0].w)
}

@(test)
collapse_button_is_not_a_drag_handle :: proc(t: ^testing.T) {
	l, ok := dst.layout_compute(960, 720, 2, true, 1)
	testing.expect(t, ok)
	section := l.sections[.Overview]
	slot := dst.collapse_slot(section)
	hit, _ := dst.panel_hit(l, slot.x + 1, slot.y + 1, true, .None)
	testing.expect_value(t, hit, po.Panel.None)
	header, _ := dst.panel_hit(l, section.x + 4, section.y + 4, true, .None)
	testing.expect_value(t, header, po.Panel.Overview)
}

@(test)
collapse_toggles_and_survives_a_refresh :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	l, ok := dst.layout_compute(960, 720, i64(len(s.src.catalog)), true, 0)
	testing.expect(t, ok)
	slot := dst.collapse_slot(l.sections[.Overview])
	testing.expect_value(t, toolbar_hit(&s, f64(slot.x + 2), f64(slot.y + 2)), Toolbar.Collapse_Overview)
	testing.expect_value(t, toggle_panel(&s, .Overview), Error.None)
	testing.expect(t, po.Panel.Overview in s.st.collapsed)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)
	testing.expect(t, po.Panel.Overview in s.st.collapsed)
	testing.expect_value(t, toggle_panel(&s, .Overview), Error.None)
	testing.expect(t, po.Panel.Overview not_in s.st.collapsed)
}

@(test)
chart_header_nav_icons_hit_previous_next_latest :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	inp := fixture_input(f)
	inp.history_days = 7
	testing.expect_value(t, replace_source(&s, inp), Error.None)
	testing.expect_value(t, toggle_sidebar(&s), Error.None)

	l, ok := layout_cached(&s, s.st.vp.w, s.st.vp.h, i64(len(s.src.catalog)), true, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	if !testing.expect(t, ok) { return }
	csec := l.sections[.Charts]
	for action in ([3]Toolbar{.Previous, .Next, .Latest}) {
		r := chart_nav_slot(csec, action)
		testing.expect(t, r.w > 0)
		cx := f64(r.x + r.w / 2)
		cy := f64(r.y - s.st.sy + r.h / 2)
		testing.expect_value(t, toolbar_hit(&s, cx, cy), action)
	}
}

@(test)
refresh_spinner_replaces_glyph_and_restores_without_losing_state :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None)

	has_reload_glyph :: proc(sc: ^Scene) -> bool {
		for lab in sc.labels {
			if lab.text == "↻" { return true }
		}
		return false
	}

	testing.expect(t, has_reload_glyph(&s))
	testing.expect(t, !set_refreshing(&s, false, 0))
	testing.expect(t, set_refreshing(&s, true, 0))
	testing.expect(t, !has_reload_glyph(&s))
	testing.expect(t, !set_refreshing(&s, true, 0))
	testing.expect(t, set_refreshing(&s, true, 1))
	testing.expect(t, !has_reload_glyph(&s))
	testing.expect(t, set_refreshing(&s, false, 0))
	testing.expect(t, has_reload_glyph(&s))
}

@(test)
system_layout_contract :: proc(t: ^testing.T) {
 wide, ok := dst.layout_compute(960,720,2,true,1)
 testing.expect(t, ok)
 testing.expect_value(t, wide.sections[.System].h, i64(dst.SYSTEM_H_WIDE-16))
 narrow, nok := dst.layout_compute(320,720,2,true,1)
 testing.expect(t, nok)
 testing.expect_value(t, narrow.sections[.System].h, i64(dst.SYSTEM_H_NARROW-16))
 shut, sok := dst.layout_compute(960,720,2,true,1,{},false,false,{po.Panel.System})
 testing.expect(t, sok)
 testing.expect_value(t, shut.sections[.System].h, i64(dst.COLLAPSED_H-16))
 testing.expect_value(t, shut.system.h, i64(0))
 empty, eok := dst.layout_compute(960,720,2,true,1,{},true)
 testing.expect(t, eok && empty.sections[.System].w == 0)
 normal, vok := dst.layout_compute(960,720,2)
 testing.expect(t, vok && normal.sections[.System].w == 0)
}
