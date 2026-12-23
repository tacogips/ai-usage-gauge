#+test
#+build darwin
package resident_app

import "core:testing"
import gp "gekko:scene_paint"

// Change Sources lives only on Budget & sources, only for automatic sessions.

@(test)
sources_control_geometry_hit_and_gating :: proc(t: ^testing.T) {
	for size in ([2][2]f64{{960,720},{480,450}}) {
		w,h := size[0],size[1]
		r := sources_bounds(w,h)
		if !testing.expect(t,r.width > 0 && r.height >= 18 && r.left >= 0 && r.top >= 0 && f64(r.left+r.width) <= w && f64(r.top+r.height) <= h) {continue}
		x,y := f64(r.left),f64(r.top)
		testing.expect_value(t,usage_hit(false,w,h,x,y,true),u8(SOURCES_CHANGE))
		// Half-open bounds, and an explicit session exposes nothing.
		testing.expect_value(t,usage_hit(false,w,h,x+f64(r.width),y,true),u8(0))
		testing.expect_value(t,usage_hit(false,w,h,x,y+f64(r.height),true),u8(0))
		testing.expect_value(t,usage_hit(false,w,h,x,y),u8(0))
		// The Menu bar page never exposes it.
		// (Usage-grid controls may occupy that spot there; only Change Sources must be absent.)
		testing.expect(t,usage_hit(true,w,h,x,y,true) != u8(SOURCES_CHANGE))
		for target in Panel_Target {
			if target == .None {continue}
			b := panel_bounds(target,w,h)
			testing.expectf(t,r.left >= b.left+b.width || b.left >= r.left+r.width || r.top >= b.top+b.height || b.top >= r.top+r.height,"sources overlaps %v at %vx%v",target,w,h)
		}
		for id in u8(GENERAL_COST)..=u8(GENERAL_LOGIN) {
			b := general_bounds(id,w,h)
			testing.expect(t,b.width <= 0 || r.left >= b.left+b.width || b.left >= r.left+r.width || r.top >= b.top+b.height || b.top >= r.top+r.height)
		}
	}
	testing.expect_value(t,sources_bounds(299,720).width,f32(0))
	p := Settings_Panel{active=true}
	testing.expect(t,!usage_enabled(&p,SOURCES_CHANGE))
	p.sources_available = true
	testing.expect(t,usage_enabled(&p,SOURCES_CHANGE))
}

@(test)
sources_control_label_and_hint_are_present_only_when_available :: proc(t: ^testing.T) {
	has :: proc(labels: [PANEL_MAX_LABELS]gp.Label, n: int, text: string) -> bool {
		for i in 0..<n {if labels[i].text == text {return true}}
		return false
	}
	buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
	p := Settings_Panel{active=true}
	labels,n := settings_labels(&p,960,720,&buf)
	testing.expect(t,!has(labels,n,"Change Sources…") && !has(labels,n,SOURCES_HINT))
	p.sources_available = true
	labels,n = settings_labels(&p,960,720,&buf)
	testing.expect(t,has(labels,n,"Change Sources…"))
	testing.expect(t,has(labels,n,SOURCES_HINT))
	// The Menu bar page shows neither.
	p.usage_open = true
	labels,n = settings_labels(&p,960,720,&buf)
	testing.expect(t,!has(labels,n,"Change Sources…") && !has(labels,n,SOURCES_HINT))
}
