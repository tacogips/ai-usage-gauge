#+build darwin
package resident_app

import ui "gekko:ui"
import tm "../tray_model"

// One switch between settings pages, then three columns per vendor window.
// The final two controls change menu visibility only.
USAGE_TAB :: 1
USAGE_ROWS := [tm.CHART_COUNT-1]u8{1,2,10,3,4,11,5,6,8,9,7}
USAGE_ALL :: 2+3*len(USAGE_ROWS)
USAGE_NONE :: USAGE_ALL+1
Usage_Masks :: [3]u32

usage_cell :: proc(id: u8) -> (column: int, bit: u32, ok: bool) {
	if id < 2 || id >= USAGE_ALL {return 0,0,false}
	return int(id-2)%3,u32(1)<<tm.CHART_BITS[USAGE_ROWS[(id-2)/3]],true
}

usage_bounds :: proc(id: u8,w,h: f64) -> ui.Rect {
	if w < 300 || h < 300 {return {}}
	if id == USAGE_TAB {return settings_tab(w,h,true)}
	l := settings_layout(w,h)
	pw := f64(l.w)
	start := f64(130) if h >= 390 else 108
	pitch := clamp((h-start-4)/12,16,42)
	cw := (pw-124)/3
	row,col := int(id-2)/3,int(id-2)%3
	if id >= USAGE_ALL {row,col=len(USAGE_ROWS),int(id-USAGE_ALL)}
	y := start+f64(row)*pitch
	if y+pitch-2 > h {return {}}
	gap := f32(8) if pitch >= 34 else 2
	return {left=l.x+f32(124+f64(col)*cw), top=f32(y),width=f32(cw)-gap,height=f32(pitch)-gap}
}

usage_hit :: proc(open: bool,w,h,x,y: f64) -> u8 {
	if w < 300 || h < 300 {return 0}
	for id in u8(1)..=u8(USAGE_NONE) {
		if !open && id != USAGE_TAB {break}
		r := usage_bounds(id,w,h)
		if open && id == USAGE_TAB {r = settings_tab(w,h,false)}
		if x >= f64(r.left) && x < f64(r.left+r.width) && y >= f64(r.top) && y < f64(r.top+r.height) {return id}
	}
	return 0
}

usage_on :: proc(p: ^Settings_Panel,id: u8) -> bool {
	col,bit,ok := usage_cell(id)
	return ok && p.usage[col]&bit != 0
}
