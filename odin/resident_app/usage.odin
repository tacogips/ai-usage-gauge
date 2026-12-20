#+build darwin
package resident_app

import ui "gekko:ui"
import gp "gekko:scene_paint"
import tm "../tray_model"

// One switch between settings pages, then three columns per vendor window.
// The final two controls change menu visibility only.
USAGE_TAB :: 1
USAGE_ALL :: 29
USAGE_NONE :: 30
Usage_Masks :: [3]u32

usage_cell :: proc(id: u8) -> (column: int, bit: u32, ok: bool) {
	if id < 2 || id >= USAGE_ALL {return 0,0,false}
	return int(id-2)%3,u32(1)<<tm.CHART_BITS[1+(id-2)/3],true
}

usage_bounds :: proc(id: u8,w,h: f64) -> ui.Rect {
	if w < 300 || h < 60 {return {}}
	if id == USAGE_TAB {return {left=f32(w-156),top=10,width=136,height=30}}
	pw := min(w-40,620)
	pitch := clamp((h-110)/10,20,42)
	cw := (pw-124)/3
	row,col := int(id-2)/3,int(id-2)%3
	if id >= USAGE_ALL {row,col=9,int(id-USAGE_ALL)}
	y := 88+f64(row)*pitch
	if y+pitch-2 > h {return {}}
	return {left=f32(144+f64(col)*cw), top=f32(y),width=f32(cw-4),height=f32(pitch-2)}
}

usage_hit :: proc(open: bool,w,h,x,y: f64) -> u8 {
	for id in u8(1)..=u8(USAGE_NONE) {
		if !open && id != USAGE_TAB {break}
		r := usage_bounds(id,w,h)
		if x >= f64(r.left) && x < f64(r.left+r.width) && y >= f64(r.top) && y < f64(r.top+r.height) {return id}
	}
	return 0
}

usage_on :: proc(p: ^Settings_Panel,id: u8) -> bool {
	col,bit,ok := usage_cell(id)
	return ok && p.usage[col]&bit != 0
}

usage_labels :: proc(p: ^Settings_Panel,w,h: f64) -> ([PANEL_MAX_LABELS]gp.Label,int) {
	labels: [PANEL_MAX_LABELS]gp.Label
	n := 0
	tint := ui.Color{0.94,0.96,1,1}
	clip := ui.Rect{width=f32(w),height=f32(h)}
	labels[n] = {text="Menu bar",baseline={20,34},size_pt=19,tint=tint,clip=clip}
	n += 1
	for title,i in ([3]string{"Menu","Icon","Ratio %"}) {
		r := usage_bounds(u8(i+2),w,h)
		labels[n] = {text=title,baseline={f64(r.left)+6,76},size_pt=12,tint=tint,clip=clip}
		n += 1
	}
	names := [9]string{"Claude 5h","Claude weekly","Codex 5h","Codex weekly","Gemini 5h","Gemini weekly","Kiro credit","Muse 5h","Muse weekly"}
	for id in u8(1)..=u8(USAGE_NONE) {
		r := usage_bounds(id,w,h)
		if r.width <= 0 {continue}
		y := f64(r.top+r.height/2)+4
		label := "On" if usage_on(p,id) else "Off"
		if id == USAGE_TAB {label = "General settings"}
		else if id == USAGE_ALL {label = "All"}
		else if id == USAGE_NONE {label = "None"}
		if id >= 2 && (id-2)%3 == 0 {
			name := "Menu usage" if id == USAGE_ALL else names[(id-2)/3]
			labels[n] = {text=name,baseline={20,y},size_pt=13,tint=tint,clip=clip}
			n += 1
		}
		labels[n] = {text=label,baseline={f64(r.left)+8,y},size_pt=12,tint=tint,clip=r}
		n += 1
	}
	return labels,n
}
