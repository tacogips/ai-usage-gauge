#+private
#+build darwin
package resident_app

import ds "../dashboard_scene"
import ui "gekko:ui"

// Layout and hit testing share logical point rectangles at every scale.
Settings_Layout :: struct {
	x,w,pitch,top,gap,foot: f32,
	gen: f32, // top of the General button row below the second card
}

settings_layout :: proc(width,height:f64) -> Settings_Layout {
	w := min(f32(width)-32,672)
	h := f32(height)
	gap := f32(44) if h >= 440 else 26
	top := f32(134) if h >= 440 else 108
	// 40 points are reserved for the General row (34 high plus margin).
	rows := f32(7) if h >= 420 else f32(6)
	pitch := clamp((h-78-top-gap-40)/rows,22,54)
	gen := top+rows*pitch+gap+6
	return {x=(f32(width)-w)/2,w=w,pitch=pitch,top=top,gap=gap,foot=min(h-46,gen+34+52),gen=gen}
}

// The title and feedback share the space to the left of the Back button.
settings_title_bounds :: proc(width, height: f64) -> ui.Rect {
	l := settings_layout(width, height)
	back := panel_bounds(.Back, width, height)
	return {l.x, 8, back.left - l.x - 6, 34}
}

settings_tab :: proc(w,h:f64,menu:bool) -> ui.Rect {
	l := settings_layout(w,h)
	width := l.w/2-4
	return {l.x+(width+8 if menu else 0),44,width,25}
}

panel_bounds :: proc(target: Panel_Target, width,height:f64) -> ui.Rect {
	if target == .None || width < SETTINGS_MIN_WIDTH || height < SETTINGS_MIN_HEIGHT {return {}}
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

// Card tint: 16% so that, over the 44% blurred clear, interior alpha stays
// near 53% (at most 60%) and the backdrop still shows through.
CARD_TINT :: ui.Color{0.18,0.19,0.22,0.16}

// Match the dashboard's fractional corner coverage. Bound the most
// expensive case (all menu switches selected) even on scaled displays.
settings_box :: proc(w: ^ui.Window, r: ui.Rect, radius: int, color: ui.Color, sc: int, ring := false) -> bool {
	if r.width <= 0 || r.height <= 0 {return true}
	k := min(radius,int(r.height/2),int(r.width/2))
	if r.height > 2*f32(k) {
		mid := ui.Rect{r.left,r.top+f32(k),r.width,r.height-2*f32(k)}
		if !ring {
			if ui.add_decoration(w,mid,.Overlay,color) != .None {return false}
		} else {
			// A ring sits under an inner fill inset by one point: only the two
			// one-point side strips stay visible, so the interior is never painted.
			side := min(f32(1),mid.width/2)
			if ui.add_decoration(w,{mid.left,mid.top,side,mid.height},.Overlay,color) != .None {return false}
			if ui.add_decoration(w,{mid.left+mid.width-side,mid.top,side,mid.height},.Overlay,color) != .None {return false}
		}
	}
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

// iOS / iPhone-style pill toggle switch with circular white thumb.
TOGGLE_TRACK_ON      :: ui.Color{0.22, 0.82, 0.60, 1.0}  // Harmonized vibrant mint green
TOGGLE_TRACK_ON_DIM  :: ui.Color{0.18, 0.48, 0.37, 0.65} // Locked / disabled ON
TOGGLE_TRACK_OFF     :: ui.Color{0.31, 0.33, 0.38, 0.92} // iOS dark-mode OFF track
TOGGLE_TRACK_OFF_DIM :: ui.Color{0.22, 0.23, 0.27, 0.55} // Disabled OFF
TOGGLE_KNOB          :: ui.Color{1.0,  1.0,  1.0,  1.0}
TOGGLE_KNOB_DIM      :: ui.Color{0.78, 0.80, 0.84, 0.85}
TOGGLE_KNOB_SHADOW   :: ui.Color{0.0,  0.0,  0.0,  0.22}

settings_toggle_switch :: proc(w: ^ui.Window, r: ui.Rect, on, enabled: bool, sc: int, track_w: f32 = 44, track_h: f32 = 24, shadow := true, focused := false) -> bool {
	if r.width < track_w + 4 || r.height < track_h { return true }
	tx := r.left + r.width - track_w - 6
	ty := r.top + (r.height - track_h) / 2
	track := ui.Rect{tx, ty, track_w, track_h}
	radius := int(track_h / 2)
	if focused {
		if !settings_box(w, {tx - 2, ty - 2, track_w + 4, track_h + 4}, radius + 2, ds.FOCUS_RING, sc) { return false }
	}
	track_col := TOGGLE_TRACK_ON if on else TOGGLE_TRACK_OFF
	if !enabled {
		track_col = TOGGLE_TRACK_ON_DIM if on else TOGGLE_TRACK_OFF_DIM
	}
	if !settings_box(w, track, radius, track_col, sc) { return false }

	inset := f32(2)
	knob_d := track_h - 2 * inset
	knob_r := int(knob_d / 2)
	kx := (tx + track_w - inset - knob_d) if on else (tx + inset)
	ky := ty + inset
	if shadow {
		if !settings_box(w, {kx, ky + 0.75, knob_d, knob_d}, knob_r, TOGGLE_KNOB_SHADOW, sc) { return false }
	}
	knob_col := TOGGLE_KNOB if enabled else TOGGLE_KNOB_DIM
	return settings_box(w, {kx, ky, knob_d, knob_d}, knob_r, knob_col, sc)
}

settings_button :: proc(w: ^ui.Window, r: ui.Rect, selected: bool, sc: int) -> bool {
	if !selected {return settings_box(w,r,ds.BUTTON_RADIUS,ds.BUTTON,sc)}
	return settings_box(w,r,ds.BUTTON_RADIUS+1,ds.SELECT_BORDER,sc,true) &&
	       settings_box(w,{r.left+1,r.top+1,r.width-2,r.height-2},ds.BUTTON_RADIUS,ds.SELECT_FILL,sc)
}

settings_chrome :: proc(a:^Attempt,width,height:f64,sc:int) -> bool {
	w := &a.settings_win
	p := &a.panel
	l := settings_layout(width,height)
	if width < SETTINGS_MIN_WIDTH || height < SETTINGS_MIN_HEIGHT {return true}
	// Confine the contrast layer to the heading. Cards keep their light tint
	// and the surrounding page remains transparent.
	if !settings_box(w,settings_title_bounds(width,height),ds.BUTTON_RADIUS,ds.GLASS,sc) {return false}
	for menu in ([2]bool{false,true}) {
		if menu != p.usage_open && p.usage_focus == USAGE_TAB {
			r := settings_tab(width,height,menu)
			if !settings_box(w,r,ds.BUTTON_RADIUS+1,ds.FOCUS_RING,sc) {return false}
			r = {r.left+1,r.top+1,r.width-2,r.height-2}
			if !settings_button(w,r,false,sc) {return false}
			continue
		}
		if !settings_button(w,settings_tab(width,height,menu),p.usage_open == menu,sc) {return false}
	}
	if p.usage_open {
		// Visually group Column 0 ("Expanded menu") separately from Columns 1-2 ("Menu bar icon").
		c0 := usage_bounds(2, width, height)
		c1 := usage_bounds(3, width, height)
		c2 := usage_bounds(4, width, height)
		if c0.width > 0 && c1.width > 0 && c2.width > 0 {
			if !settings_box(w, {c0.left, 70, c0.width, 14}, 3, CARD_TINT, sc) {return false}
			bar_w := (c2.left + c2.width) - c1.left
			if !settings_box(w, {c1.left, 70, bar_w, 14}, 3, ui.Color{0.14, 0.29, 0.25, 0.45}, sc) {return false}
			last_r := usage_bounds(SYSTEM_MEM_MENU, width, height)
			if last_r.height <= 0 { last_r = usage_bounds(USAGE_ALL, width, height) }
			if last_r.height > 0 {
				div_h := (last_r.top + last_r.height) - 70
				if !settings_box(w, {c1.left - 1, 70, 1, div_h}, 0, ds.DIVIDER, sc) {return false}
			}
		}
		for id in u8(2)..=u8(USAGE_BUDGET_PERCENT) {
			r := usage_bounds(id,width,height)
			if p.usage_focus == id {
				if !settings_box(w,r,ds.BUTTON_RADIUS,ds.FOCUS_RING,sc) {return false}
				r = {r.left+1,r.top+1,r.width-2,r.height-2}
			}
			is_action := id == USAGE_ALL || id == USAGE_NONE
			is_toggle := id < USAGE_ALL || id == USAGE_BUDGET_ICON || id == USAGE_BUDGET_PERCENT
			if is_action {
				// Distinct raised action button with bright border so Show all / Hide all clearly read as buttons.
				pad := f32(3) if r.height >= 26 else f32(1)
				br := ui.Rect{r.left, r.top + pad, r.width, r.height - 2*pad}
				if !settings_box(w, br, ds.BUTTON_RADIUS+1, {0.46, 0.49, 0.55, 1}, sc, true) ||
				   !settings_box(w, {br.left+1, br.top+1, br.width-2, br.height-2}, ds.BUTTON_RADIUS, {0.26, 0.28, 0.33, 1}, sc) {return false}
			} else if is_toggle && r.width >= 96 {
				// Keep cell background neutral; the iPhone toggle switch itself shows ON/OFF.
				if !settings_box(w, r, ds.BUTTON_RADIUS, ds.BUTTON, sc) {return false}
				if !settings_toggle_switch(w, r, usage_on(p, id), usage_enabled(p, id), sc, 34, 18, false) {return false}
			} else {
				if !settings_button(w,r,usage_on(p,id),sc) {return false}
			}
		}
		for id in u8(USAGE_ICON_ALL)..=u8(USAGE_VALUE_NONE) {
			r := usage_bounds(id, width, height)
			if r.width <= 0 || r.height <= 0 {continue}
			if p.usage_focus == id {
				if !settings_box(w, r, ds.BUTTON_RADIUS, ds.FOCUS_RING, sc) {return false}
				r = {r.left + 1, r.top + 1, r.width - 2, r.height - 2}
			}
			pad := f32(3) if r.height >= 26 else f32(1)
			br := ui.Rect{r.left, r.top + pad, r.width, r.height - 2*pad}
			if !settings_box(w, br, ds.BUTTON_RADIUS+1, {0.46, 0.49, 0.55, 1}, sc, true) ||
			   !settings_box(w, {br.left+1, br.top+1, br.width-2, br.height-2}, ds.BUTTON_RADIUS, {0.26, 0.28, 0.33, 1}, sc) {return false}
		}
		if r := usage_bounds(USAGE_SPENT_AMOUNT, width, height); r.width > 0 && r.height > 0 {
			if p.usage_focus == USAGE_SPENT_AMOUNT {
				if !settings_box(w, r, ds.BUTTON_RADIUS, ds.FOCUS_RING, sc) {return false}
				r = {r.left + 1, r.top + 1, r.width - 2, r.height - 2}
			}
			if r.width >= 96 {
				if !settings_box(w, r, ds.BUTTON_RADIUS, ds.BUTTON, sc) {return false}
				if !settings_toggle_switch(w, r, p.show_cost, true, sc, 34, 18, false) {return false}
			} else {
				if !settings_button(w, r, p.show_cost, sc) {return false}
			}
		}
		for id in u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE) {
			r := usage_bounds(id,width,height)
			if r.width <= 0 || r.height <= 0 {continue}
			if p.usage_focus == id {
				if !settings_box(w,r,ds.BUTTON_RADIUS,ds.FOCUS_RING,sc) {return false}
				r = {r.left+1,r.top+1,r.width-2,r.height-2}
			}
			if r.width >= 96 {
				if !settings_box(w,r,ds.BUTTON_RADIUS,ds.BUTTON,sc) {return false}
				if !settings_toggle_switch(w,r,system_on(p,id),true,sc,34,18,false) {return false}
			} else {
				if !settings_button(w,r,system_on(p,id),sc) {return false}
			}
		}
	} else {
		has_fetch_row := fetch_source_bounds(FETCH_KIRO, width, height).width > 0
		for i in 0..<2 {
			y := l.top + f32(i)*(3*l.pitch+l.gap)
			card_rows := f32(4) if (i == 1 && has_fetch_row) else f32(3)
			if !settings_box(w,{l.x,y,l.w,card_rows*l.pitch},ds.CARD_RADIUS,CARD_TINT,sc) {return false}
			divs := 4 if (i == 1 && has_fetch_row) else 3
			for j in 1..<divs {
				if !settings_box(w,{l.x+14,y+f32(j)*l.pitch,l.w-28,1},0,ds.DIVIDER,sc) {return false}
			}
			if i == 1 && has_fetch_row {
				// Subtle vertical divider between Kiro and Muse on row 4.
				if !settings_box(w,{l.x+l.w/2,y+3*l.pitch+8,1,l.pitch-16},0,ds.DIVIDER,sc) {return false}
			}
		}
		for id in u8(GENERAL_COST)..=u8(CYCLE_CUSTOM) {
			if id == SOURCES_CHANGE && !p.sources_available {continue}
			if p.scan_controls_hidden && is_extra_setting(id) {continue}
			r := general_bounds(id, width, height)
			if r.width <= 0 {continue}
			if is_fetch_source(id) {
				tr := ui.Rect{r.left, r.top, r.width - 6, r.height}
				if !settings_toggle_switch(w, tr, general_on(p, id), true, sc, 46, 26, true, p.usage_focus == id) {return false}
				continue
			}
			if p.usage_focus == id {
				if !settings_box(w,{r.left-2,r.top-2,r.width+4,r.height+4},ds.BUTTON_RADIUS+2,ds.FOCUS_RING,sc) {return false}
			}
			is_toggle := (id == GENERAL_COST || id == GENERAL_LOGIN) && r.width >= 110
			if is_toggle {
				if !settings_box(w, r, ds.BUTTON_RADIUS, ds.BUTTON, sc) {return false}
				if !settings_toggle_switch(w, r, general_on(p, id), general_enabled(p, id), sc, 36, 20) {return false}
			} else {
				if !settings_button(w,r,general_on(p,id) && general_enabled(p,id),sc) {return false}
			}
		}
	}
	for target in Panel_Target {
		if target == .None || p.usage_open && target != .Back || !panel_enabled(p,target) {continue}
		if target == .Cancel_Refresh && !p.in_flight {continue}
		r := panel_bounds(target,width,height)
		is_source_toggle := target >= .Claude && target <= .Agy
		is_focused := p.focus == panel_focus(target) && !p.usage_open && p.usage_focus == 0 || p.usage_open && target == .Back && p.usage_focus == USAGE_BACK
		if is_focused && !is_source_toggle {
			if !settings_box(w,{r.left-2,r.top-2,r.width+4,r.height+4},ds.BUTTON_RADIUS+2,ds.FOCUS_RING,sc) {return false}
		}
		if target == .Apply {
			// Primary CTA button: standout vibrant pale-mint fill with luminous edge.
			if !settings_box(w,r,ds.BUTTON_RADIUS+1,{0.56,0.96,0.82,1},sc,true) ||
			   !settings_box(w,{r.left+1,r.top+1,r.width-2,r.height-2},ds.BUTTON_RADIUS,{0.25,0.85,0.65,1},sc) {return false}
		} else if target == .Cancel_Edit || target == .Cancel_Refresh {
			// Secondary action button: distinct raised border, clearly separate from text inputs.
			if !settings_box(w,r,ds.BUTTON_RADIUS+1,{0.46,0.49,0.55,1},sc,true) ||
			   !settings_box(w,{r.left+1,r.top+1,r.width-2,r.height-2},ds.BUTTON_RADIUS,{0.26,0.28,0.33,1},sc) {return false}
		} else if target == .Budget || target == .Interval {
			// Text input field: darker recessed well with subtle border.
			if !settings_box(w,r,ds.BUTTON_RADIUS+1,{0.30,0.33,0.38,1},sc,true) ||
			   !settings_box(w,{r.left+1,r.top+1,r.width-2,r.height-2},ds.BUTTON_RADIUS,{0.10,0.11,0.14,1},sc) {return false}
		} else if is_source_toggle {
			// iPhone-style toggle switch right-aligned inside the Data sources row.
			on := p.enabled_mask & (u32(1)<<uint(int(target)-int(Panel_Target.Claude))) != 0
			if !settings_toggle_switch(w, r, on, true, sc, 46, 26, true, is_focused) {return false}
		} else {
			if !settings_button(w,r,false,sc) {return false}
		}
	}
	return true
}
