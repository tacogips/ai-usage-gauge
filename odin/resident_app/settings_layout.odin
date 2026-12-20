#+private
#+build darwin
package resident_app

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

settings_box :: proc(w: ^ui.Window,r:ui.Rect,radius:int,color:ui.Color) -> bool {
	if r.width <= 0 || r.height <= 0 {return true}
	k := min(radius,int(r.height/2),int(r.width/2))
	if r.height > 2*f32(k) && ui.add_decoration(w,{r.left,r.top+f32(k),r.width,r.height-2*f32(k)},.Overlay,color) != .None {return false}
	for i in 0..<k {
		row,ok := ui.corner_row(k,i)
		if !ok {return false}
		x := f32(row.inset)+1-row.edge
		for y in ([2]f32{r.top+f32(i),r.top+r.height-1-f32(i)}) {
			if ui.add_decoration(w,{r.left+x,y,r.width-2*x,1},.Overlay,color) != .None {return false}
		}
	}
	return true
}

FIELD :: ui.Color{0.095,0.105,0.13,1}
ACTIVE :: ui.Color{0.04,0.40,0.37,1}
QUIET :: ui.Color{0.22,0.24,0.28,1}
CARD :: ui.Color{0.185,0.195,0.22,1}
INK :: ui.Color{0.92,0.94,0.97,1}
MUTED :: ui.Color{0.69,0.72,0.78,1}

settings_chrome :: proc(a:^Attempt,width,height:f64) -> bool {
	w := &a.settings_win
	p := &a.panel
	l := settings_layout(width,height)
	if width < 300 || height < 300 {return true}
	for menu in ([2]bool{false,true}) {
		if !settings_box(w,settings_tab(width,height,menu),7,ACTIVE if p.usage_open == menu else QUIET) {return false}
	}
	if p.usage_open {
		for id in u8(2)..=u8(USAGE_NONE) {
			r := usage_bounds(id,width,height)
			if !settings_box(w,r,5,ACTIVE if usage_on(p,id) else QUIET) {return false}
		}
	} else {
		for i in 0..<2 {
			y := l.top + f32(i)*(3*l.pitch+l.gap)
			if !settings_box(w,{l.x,y,l.w,3*l.pitch},9,CARD) {return false}
			for j in 1..<3 {
				if !settings_box(w,{l.x+14,y+f32(j)*l.pitch,l.w-28,1},0,QUIET) {return false}
			}
		}
	}
	for target in Panel_Target {
		if target == .None || p.usage_open && target != .Back || target == .Cancel_Refresh && !p.in_flight {continue}
		r := panel_bounds(target,width,height)
		enabled := panel_enabled(p,target)
		if !enabled {continue}
		color := QUIET
		if target == .Budget || target == .Interval {color = FIELD}
		if target == .Apply {color = ACTIVE}
		if target >= .Claude && target <= .Agy && p.enabled_mask & (u32(1)<<uint(int(target)-int(Panel_Target.Claude))) != 0 {color = ACTIVE}
		if p.focus == panel_focus(target) && !p.usage_open {
			if !settings_box(w,{r.left-1,r.top-1,r.width+2,r.height+2},7,{0.35,0.87,0.82,1}) {return false}
		}
		if !settings_box(w,r,6,color) {return false}
	}
	return true
}
