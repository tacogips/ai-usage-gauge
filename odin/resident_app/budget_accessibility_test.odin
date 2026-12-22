#+test
#+build darwin
package resident_app

import "core:testing"
import tm "../tray_model"

@(test)
budget_accessibility_submitted_controls :: proc(t: ^testing.T) {
	p := Settings_Panel{usage_open = true}
	p.usage[1] = tm.BUDGET_BIT
	p.usage[2] = tm.BUDGET_BIT
	controls, count := budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 2)
	testing.expect_value(t, controls[0].id, u8(USAGE_BUDGET_ICON))
	testing.expect_value(t, controls[0].name, "Budget icon")
	testing.expect(t, controls[0].checked && !controls[0].enabled)
	testing.expect_value(t, controls[1].id, u8(USAGE_BUDGET_PERCENT))
	testing.expect_value(t, controls[1].name, "Budget percentage")
	testing.expect(t, controls[1].checked && controls[1].enabled)
	_, count = budget_accessibility_controls(&p, 200, 200)
	testing.expect_value(t, count, 0)
	p.usage_open = false
	_, count = budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 0)
}

@(test)
budget_accessibility_tracks_submitted_values :: proc(t: ^testing.T) {
	_, count := budget_accessibility_controls(nil, 800, 720)
	testing.expect_value(t, count, 0)
	p := Settings_Panel{usage_open = true}
	controls, n := budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, n, 2)
	testing.expect(t, !controls[0].checked && !controls[1].checked)
	p.usage[1] = tm.BUDGET_BIT
	p.usage[2] = tm.BUDGET_BIT
	controls, n = budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, n, 2)
	testing.expect(t, controls[0].checked && controls[1].checked)
}

@(test)
budget_accessibility_uses_visible_target_bounds :: proc(t: ^testing.T) {
	p := Settings_Panel{usage_open = true}
	controls, count := budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 2)
	for control in controls[:count] {
		r := usage_bounds(control.id, 800, 720)
		testing.expect_value(t, control.bounds, r)
		testing.expect_value(t, usage_hit(true, 800, 720, f64(r.left + r.width / 2), f64(r.top + r.height / 2)), control.id)
	}
}

@(test)
budget_accessibility_icon_availability_tracks_other_icons :: proc(t: ^testing.T) {
	p := Settings_Panel{usage_open = true}
	p.usage[1] = tm.BUDGET_BIT
	controls, count := budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 2)
	testing.expect(t, controls[0].checked && !controls[0].enabled)
	p.usage[1] |= u32(1) << tm.CHART_BITS[USAGE_ROWS[0]]
	controls, count = budget_accessibility_controls(&p, 800, 720)
	testing.expect_value(t, count, 2)
	testing.expect(t, controls[0].checked && controls[0].enabled)
}

@(test)
budget_accessibility_repaint_identity :: proc(t: ^testing.T) {
    a := Settings_Panel{usage_open = true}
    a.usage[1] = tm.BUDGET_BIT
    b := a
    testing.expect(t, budget_accessibility_same(&a, 800, 720, &b, 800, 720))
    testing.expect(t, !budget_accessibility_same(&a, 800, 720, &b, 800, 600))
    b.usage[2] = tm.BUDGET_BIT
    testing.expect(t, !budget_accessibility_same(&a, 800, 720, &b, 800, 720))
}

@(test)
budget_accessibility_identity_tracks_enabled_and_visibility :: proc(t: ^testing.T) {
	a := Settings_Panel{usage_open = true}
	a.usage[1] = tm.BUDGET_BIT
	b := a
	// A vendor icon changes the Budget control from disabled to enabled.
	b.usage[1] |= u32(1) << tm.CHART_BITS[USAGE_ROWS[0]]
	testing.expect(t, !budget_accessibility_same(&a, 800, 720, &b, 800, 720))
	b = a
	b.usage[0] = u32(1) << tm.CHART_BITS[USAGE_ROWS[0]]
	testing.expect(t, budget_accessibility_same(&a, 800, 720, &b, 800, 720))
	b.usage_open = false
	testing.expect(t, !budget_accessibility_same(&a, 800, 720, &b, 800, 720))
}

@(test)
budget_targets_have_half_open_hit_boundaries :: proc(t: ^testing.T) {
	for size in ([2][2]f64{{300, 320}, {800, 720}}) {
		for id in ([2]u8{USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT}) {
			r := usage_bounds(id, size[0], size[1])
			x, y := f64(r.left), f64(r.top)
			testing.expect_value(t, usage_hit(true, size[0], size[1], x, y), id)
			testing.expect(t, usage_hit(true, size[0], size[1], f64(r.left)+f64(r.width), y) != id)
			testing.expect(t, usage_hit(true, size[0], size[1], x, f64(r.top)+f64(r.height)) != id)
			testing.expect(t, usage_hit(false, size[0], size[1], x, y) != id)
		}
	}
}
