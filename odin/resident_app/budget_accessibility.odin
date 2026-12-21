#+build darwin
package resident_app

import ui "gekko:ui"

// The accessibility tree must describe the promoted frame, not the draft panel.
Budget_Accessibility_Control :: struct {
	id:      u8,
	name:    string,
	bounds:  ui.Rect,
	enabled: bool,
	checked: bool,
}

budget_accessibility_controls :: proc(p: ^Settings_Panel, width, height: f64) -> (controls: [2]Budget_Accessibility_Control, count: int) {
	if p == nil || !p.usage_open { return }
	for id in ([2]u8{USAGE_BUDGET_ICON, USAGE_BUDGET_PERCENT}) {
		bounds := usage_bounds(id, width, height)
		if bounds.width <= 0 || bounds.height <= 0 { continue }
		name := "Budget icon" if id == USAGE_BUDGET_ICON else "Budget percentage"
		controls[count] = {id, name, bounds, usage_enabled(p, id), usage_on(p, id)}
		count += 1
	}
	return
}

// Preserve accepted native presses across repaints only when the entire
// exposed tree is identical. Geometry and enabled-state changes invalidate it.
budget_accessibility_same :: proc(a: ^Settings_Panel, aw, ah: f64, b: ^Settings_Panel, bw, bh: f64) -> bool {
    if aw != bw || ah != bh { return false }
    ac, an := budget_accessibility_controls(a, aw, ah)
    bc, bn := budget_accessibility_controls(b, bw, bh)
    if an != 2 || bn != an { return false }
    for i in 0..<an {
        x, y := ac[i], bc[i]
        if x.id != y.id || x.name != y.name || x.bounds != y.bounds || x.enabled != y.enabled || x.checked != y.checked { return false }
    }
    return true
}
