#+private
#+build darwin
package resident_app

import ds "../dashboard_scene"
import ui "gekko:ui"

// Layout and hit testing share logical point rectangles at every scale.
Settings_Layout :: struct {
	x,w,pitch,top,gap,foot: f32,
}

settings_layout :: proc(width,height:f64) -> Settings_Layout {
	w := min(f32(width)-32,672)
	h := f32(height)
	gap := f32(44) if h >= 440 else 26
	top := f32(134) if h >= 440 else 108
	pitch := clamp((h-78-top-gap)/6,22,54)
	return {(f32(width)-w)/2,w,pitch,top,gap, min(h-46,top+6*pitch+gap+52)}
}

settings_tab :: proc(w,h:f64,menu:bool) -> ui.Rect {
	l := settings_layout(w,h)
	width := l.w/2-4
	return {l.x+(width+8 if menu else 0),52,width,32}
}

panel_bounds :: proc(target: Panel_Target, width,height:f64) -> ui.Rect {
	if target == .None || width < 300 || height < 300 {return {}}
	l := settings_layout(width,height)
	right := l.x+l.w
	button := min(f32(116),(l.w-16)/3)
	switch target {
	case .None: return {}
	case .Back: return {right-104,10,104,30}
	case .Apply: return {right-button,l.foot,button,34}
	case .Cancel_Edit: return {right-2*button-8,l.foot,button,34}
	case .Cancel_Refresh: return {l.x,l.foot,button,34}
	case .Budget,.Interval,.Cycle,.Claude,.Codex,.Agy:
		row := int(target)-1
		h := min(f32(34),l.pitch-4)
		w := min(f32(172),l.w*0.46)
		top := l.top + f32(row)*l.pitch + (l.gap if row >= 3 else 0)
		return {right-w-12,top+(l.pitch-h)/2,w,h}
	}
	return {}
}

// Match the dashboard's fractional corner coverage. Bound the most
// expensive case (all menu switches selected) even on scaled displays.
settings_box :: proc(w: ^ui.Window, r: ui.Rect, radius: int, color: ui.Color, sc: int) -> bool {
	if r.width <= 0 || r.height <= 0 {return true}
	k := min(radius,int(r.height/2),int(r.width/2))
	if r.height > 2*f32(k) && ui.add_decoration(w,{r.left,r.top+f32(k),r.width,r.height-2*f32(k)},.Overlay,color) != .None {return false}
	u := 1/f32(sc)
	for i in 0..<k*sc {
		row,ok := ui.corner_row(k*sc,i)
		if !ok {return false}
		d := f32(row.inset)*u
		edge := color
		edge[3] *= row.edge
		for y in ([2]f32{r.top+f32(i)*u,r.top+r.height-f32(i+1)*u}) {
			if r.width > 2*(d+u) && ui.add_decoration(w,{r.left+d+u,y,r.width-2*(d+u),u},.Overlay,color) != .None {return false}
			for x in ([2]f32{r.left+d,r.left+r.width-d-u}) {
				if ui.add_decoration(w,{x,y,u,u},.Overlay,edge) != .None {return false}
			}
		}
	}
	return true
}

settings_button :: proc(w: ^ui.Window, r: ui.Rect, selected: bool, sc: int) -> bool {
	if !selected {return settings_box(w,r,ds.BUTTON_RADIUS,ds.BUTTON,sc)}
	return settings_box(w,r,ds.BUTTON_RADIUS+1,ds.SELECT_BORDER,sc) &&
	       settings_box(w,{r.left+1,r.top+1,r.width-2,r.height-2},ds.BUTTON_RADIUS,ds.SELECT_FILL,sc)
}

settings_chrome :: proc(a:^Attempt,width,height:f64,sc:int) -> bool {
	w := &a.settings_win
	p := &a.panel
	l := settings_layout(width,height)
	if width < 300 || height < 300 {return true}
	bottom := l.foot+34
	if p.usage_open {
		last := usage_bounds(USAGE_NONE,width,height)
		bottom = last.top+last.height if last.height > 0 else f32(height)
	}
	if !settings_box(w,{l.x-12,2,l.w+24,min(bottom+10,f32(height)-2)},ds.PANEL_RADIUS,ds.GLASS,sc) {return false}
	for menu in ([2]bool{false,true}) {
		if !settings_button(w,settings_tab(width,height,menu),p.usage_open == menu,sc) {return false}
	}
	if p.usage_open {
		for id in u8(2)..=u8(USAGE_NONE) {
			r := usage_bounds(id,width,height)
			if !settings_button(w,r,usage_on(p,id),sc) {return false}
		}
	} else {
		for i in 0..<2 {
			y := l.top + f32(i)*(3*l.pitch+l.gap)
			if !settings_box(w,{l.x,y,l.w,3*l.pitch},ds.CARD_RADIUS,ds.TILE,sc) {return false}
			for j in 1..<3 {
				if !settings_box(w,{l.x+14,y+f32(j)*l.pitch,l.w-28,1},0,ds.DIVIDER,sc) {return false}
			}
		}
	}
	for target in Panel_Target {
		if target == .None || p.usage_open && target != .Back || !panel_enabled(p,target) {continue}
		if target == .Cancel_Refresh && !p.in_flight {continue}
		r := panel_bounds(target,width,height)
		if p.focus == panel_focus(target) && !p.usage_open {
			if !settings_box(w,{r.left-2,r.top-2,r.width+4,r.height+4},ds.BUTTON_RADIUS+2,ds.FOCUS_RING,sc) {return false}
		}
		selected := target == .Apply || target >= .Claude && target <= .Agy && p.enabled_mask & (u32(1)<<uint(int(target)-int(Panel_Target.Claude))) != 0
		if !settings_button(w,r,selected,sc) {return false}
	}
	return true
}
