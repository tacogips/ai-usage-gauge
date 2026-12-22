#+test
#+build darwin
package resident_app

import "core:testing"
import txt "gekko:text"
import ui "gekko:ui"
import ds "../dashboard_scene"

// General page: Show cost, reset to the default refresh, launch at login.

@(test)
general_controls_geometry_and_hits :: proc(t: ^testing.T) {
	for size in ([2][2]f64{{960,720},{480,450}}) {
		w,h := size[0],size[1]
		for id in u8(GENERAL_COST)..=u8(GENERAL_LOGIN) {
			r := general_bounds(id,w,h)
			if !testing.expect(t,r.width > 0 && r.height >= 18 && r.left >= 0 && r.top >= 0 && f64(r.left+r.width) <= w && f64(r.top+r.height) <= h) {continue}
			x,y := f64(r.left),f64(r.top)
			testing.expect_value(t,usage_hit(false,w,h,x,y),id)
			testing.expect_value(t,usage_hit(false,w,h,x+f64(r.width),y),u8(0))
			testing.expect_value(t,usage_hit(false,w,h,x,y+f64(r.height)),u8(0))
			for target in Panel_Target {
				if target == .None {continue}
				b := panel_bounds(target,w,h)
				testing.expectf(t,r.left >= b.left+b.width || b.left >= r.left+r.width || r.top >= b.top+b.height || b.top >= r.top+r.height,"general %d overlaps %v at %vx%v",id,target,w,h)
			}
			for other in u8(GENERAL_COST)..<id {
				b := general_bounds(other,w,h)
				testing.expect(t,r.left >= b.left+b.width || b.left >= r.left+r.width)
			}
		}
	}
	// Too small to show the row: nothing is hit-testable and nothing overlaps.
	for id in u8(GENERAL_COST)..=u8(GENERAL_LOGIN) {
		testing.expect_value(t,general_bounds(id,300,319).width,f32(0))
		testing.expect_value(t,usage_hit(false,300,319,150,150),u8(0))
		// Minimum viewport: the row would overlap the footer, so it stays hidden.
		testing.expect_value(t,general_bounds(id,300,320).width,f32(0))
		testing.expect_value(t,usage_hit(false,300,320,150,150),u8(0))
	}
	// The usage page never exposes the General row.
	for id in u8(GENERAL_COST)..=u8(GENERAL_LOGIN) {
		r := general_bounds(id,960,720)
		testing.expect(t,usage_hit(true,960,720,f64(r.left)+2,f64(r.top)+2) != id)
	}
}

@(test)
general_controls_states_and_labels :: proc(t: ^testing.T) {
	p := Settings_Panel{active=true,refresh_secs=DEFAULT_REFRESH_SECS,login=LOGIN_UNAVAILABLE,show_cost=true}
	title_buf: [PANEL_MAX_TEXT]u8
	testing.expect(t,general_enabled(&p,GENERAL_COST) && general_on(&p,GENERAL_COST))
	testing.expect(t,!general_enabled(&p,GENERAL_REFRESH) && !usage_enabled(&p,GENERAL_REFRESH))
	testing.expect(t,!general_enabled(&p,GENERAL_LOGIN) && !usage_enabled(&p,GENERAL_LOGIN))
	testing.expect_value(t,general_title(&p,GENERAL_LOGIN,true,&title_buf),"Launch at login unavailable")
	p.login = LOGIN_APPROVAL
	testing.expect(t,!general_enabled(&p,GENERAL_LOGIN))
	testing.expect_value(t,general_title(&p,GENERAL_LOGIN,true,&title_buf),"Launch: approval needed")
	p.login,p.refresh_secs,p.show_cost = LOGIN_ON,30,false
	testing.expect(t,general_enabled(&p,GENERAL_LOGIN) && general_on(&p,GENERAL_LOGIN))
	testing.expect(t,general_enabled(&p,GENERAL_REFRESH) && !general_on(&p,GENERAL_REFRESH))
	testing.expect(t,!general_on(&p,GENERAL_COST))
	testing.expect_value(t,general_title(&p,GENERAL_REFRESH,true,&title_buf),"Reset refresh to 60 s")
	p.login = LOGIN_OFF
	testing.expect(t,general_enabled(&p,GENERAL_LOGIN) && !general_on(&p,GENERAL_LOGIN))

	// Every control is labelled inside its bounds on both supported widths.
	for size in ([2][2]f64{{960,720},{480,450}}) {
		w,h := size[0],size[1]
		buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
		labels,n := settings_labels(&p,w,h,&buf)
		for id in u8(GENERAL_COST)..=u8(GENERAL_LOGIN) {
			r := general_bounds(id,w,h)
			found := false
			for label in labels[:n] {
				if label.clip != r {continue}
				found = true
				testing.expect_value(t,label.tint,ds.INK if general_enabled(&p,id) else ds.DIM)
				line: txt.Line
				if !testing.expect_value(t,txt.line_init(&line,label.text,label.family,label.size_pt),txt.Error.None) {continue}
				m := txt.line_metrics(&line)
				testing.expectf(t,label.baseline[0] >= f64(r.left) && label.baseline[0]+m.advance <= f64(r.left+r.width),"horizontal clipping: %s at %v",label.text,w)
				testing.expectf(t,label.baseline[1]-m.ascent >= f64(r.top)-1 && label.baseline[1]+m.descent <= f64(r.top+r.height)+1,"vertical clipping: %s",label.text)
				txt.line_destroy(&line)
			}
			testing.expectf(t,found,"missing label for general control %d at %v",id,w)
		}
	}
}

@(test)
general_controls_focus_ring_and_drawn_buttons :: proc(t: ^testing.T) {
	a := Attempt{settings_win_ready=true, panel=surface_panel(true,.Budget)}
	ui.window_init(&a.settings_win,context.allocator)
	defer ui.window_close(&a.settings_win)
	a.panel.refresh_secs,a.panel.login = 30,LOGIN_OFF
	for id in u8(GENERAL_COST)..=u8(GENERAL_LOGIN) {
		a.panel.usage_focus = id
		if !testing.expect(t,commit_settings_scene(&a,960,720)) {return}
		r := general_bounds(id,960,720)
		ring := false
		for cmd in ui.window_commands(&a.settings_win) {
			if cmd.color == ds.FOCUS_RING && cmd.rect.left >= r.left-2 && cmd.rect.top >= r.top-2 && cmd.rect.left+cmd.rect.width <= r.left+r.width+2 && cmd.rect.top+cmd.rect.height <= r.top+r.height+2 {ring = true}
		}
		testing.expectf(t,ring,"focus ring for general control %d",id)
	}
}
