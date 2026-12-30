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
USAGE_BUDGET_ICON :: USAGE_NONE+1
USAGE_BUDGET_PERCENT :: USAGE_NONE+2
SYSTEM_CPU_MENU  :: USAGE_NONE+3
SYSTEM_CPU_ICON  :: USAGE_NONE+4
SYSTEM_CPU_VALUE :: USAGE_NONE+5
SYSTEM_MEM_MENU  :: USAGE_NONE+6
SYSTEM_MEM_ICON  :: USAGE_NONE+7
SYSTEM_MEM_VALUE :: USAGE_NONE+8
USAGE_BACK :: USAGE_NONE+9
Usage_Masks :: [3]u32

// General page row of three buttons. These ids share the usage pointer and
// keyboard route, so they never enlarge Panel_Target or its gesture vectors.
GENERAL_COST :: USAGE_BACK+1
GENERAL_REFRESH :: USAGE_BACK+2
GENERAL_LOGIN :: USAGE_BACK+3
// Automatic sessions only: reopens source selection from Budget & sources.
// The id follows the General row in tab order but is not part of that row.
SOURCES_CHANGE :: USAGE_BACK+4
// Live CLI rate-limit polling toggles inside Data sources (Kiro & Muse).
FETCH_KIRO :: SOURCES_CHANGE+1
FETCH_MUSE :: SOURCES_CHANGE+2
CACHE_CLEAR :: FETCH_MUSE+1
CYCLE_CUSTOM :: CACHE_CLEAR+1
USAGE_SPENT_AMOUNT :: CYCLE_CUSTOM+1
USAGE_ICON_ALL :: USAGE_SPENT_AMOUNT+1
USAGE_ICON_NONE :: USAGE_ICON_ALL+1
USAGE_VALUE_ALL :: USAGE_ICON_NONE+1
USAGE_VALUE_NONE :: USAGE_VALUE_ALL+1
FETCH_KIRO_BIT :: u32(1 << 0)
FETCH_MUSE_BIT :: u32(1 << 1)
SOURCES_HINT :: "Save quits Gauge. Reopen to refresh."
// Display fallback for panels without host policy; the host test compares it
// with gauge_app. The paired fixed hint is in settings_labels.
DEFAULT_REFRESH_SECS :: 60
// Same order as gauge_app.Launch_Login.
LOGIN_OFF :: 0
LOGIN_ON :: 1
LOGIN_APPROVAL :: 2
LOGIN_UNAVAILABLE :: 3

is_system_setting :: proc(id: u8) -> bool {return id >= SYSTEM_CPU_MENU && id <= SYSTEM_MEM_VALUE}
system_cell :: proc(id: u8) -> (row, col: int, ok: bool) {
 if !is_system_setting(id) {return 0, 0, false}
 n := int(id - SYSTEM_CPU_MENU)
 return n / 3, n % 3, true
}
system_bit :: proc(id: u8) -> u8 {
 row, col, ok := system_cell(id)
 if !ok {return 0}
 return u8(1) << u32(row * 3 + col)
}

is_general :: proc(id: u8) -> bool {return id >= GENERAL_COST && id <= GENERAL_LOGIN}
is_fetch_source :: proc(id: u8) -> bool {return id == FETCH_KIRO || id == FETCH_MUSE}
is_extra_setting :: proc(id: u8) -> bool {return id == CACHE_CLEAR || id == CYCLE_CUSTOM}
is_bulk_action :: proc(id: u8) -> bool {
	return id == USAGE_ALL || id == USAGE_NONE || (id >= USAGE_ICON_ALL && id <= USAGE_VALUE_NONE)
}

@(private = "package")
refresh_default_secs :: proc(p: ^Settings_Panel) -> u32 {
	return p.refresh_default if p.refresh_default != 0 else DEFAULT_REFRESH_SECS
}

// Decimal text of `v` in `dst`, optionally with comma thousands separators.
@(private = "package")
secs_text :: proc(dst: ^[16]u8, v: u32, grouped := false) -> string {
	n, digits, rest := len(dst), 0, v
	for {
		if grouped && digits > 0 && digits % 3 == 0 {
			n -= 1
			dst[n] = ','
		}
		n -= 1
		dst[n] = '0' + u8(rest % 10)
		digits += 1
		rest /= 10
		if rest == 0 {break}
	}
	return string(dst[n:])
}

// Right end of the "Data sources" heading row, above the sources card.
sources_bounds :: proc(w,h: f64) -> ui.Rect {
	if w < SETTINGS_MIN_WIDTH || h < SETTINGS_MIN_HEIGHT {return {}}
	l := settings_layout(w,h)
	return {l.x+l.w-150,l.top+3*l.pitch+l.gap-24,150,22}
}

cache_clear_bounds :: proc(w, h: f64) -> ui.Rect {
	if w < 440 || h < SETTINGS_MIN_HEIGHT { return {} }
	l := settings_layout(w, h)
	x := l.x + l.w - 254
	return {x, l.top + 3 * l.pitch + l.gap - 24, 96, 22}
}

cycle_custom_bounds :: proc(w, h: f64) -> ui.Rect {
	if w < 570 || h < SETTINGS_MIN_HEIGHT { return {} }
	cb := panel_bounds(.Cycle, w, h)
	if cb.width <= 0 { return {} }
	return {cb.left - 104, cb.top, 96, cb.height}
}

// Row 4 of the Data sources card: two side-by-side live-fetch toggles (Kiro | Muse).
fetch_source_bounds :: proc(id: u8, w, h: f64) -> ui.Rect {
	if w < SETTINGS_MIN_WIDTH || h < 420 || !is_fetch_source(id) { return {} }
	l := settings_layout(w, h)
	top := l.top + 6 * l.pitch + l.gap
	if top + l.pitch > l.gen - 2 { return {} }
	half := l.w / 2
	x := l.x if id == FETCH_KIRO else (l.x + half)
	return {x, top, half, l.pitch}
}

general_bounds :: proc(id: u8,w,h: f64) -> ui.Rect {
	if id == SOURCES_CHANGE {return sources_bounds(w,h)}
	if id == CACHE_CLEAR {return cache_clear_bounds(w,h)}
	if id == CYCLE_CUSTOM {return cycle_custom_bounds(w,h)}
	if is_fetch_source(id) {return fetch_source_bounds(id,w,h)}
	if w < SETTINGS_MIN_WIDTH || h < SETTINGS_MIN_HEIGHT || !is_general(id) {return {}}
	l := settings_layout(w,h)
	bw := (l.w-16)/3
	r := ui.Rect{l.x+f32(id-GENERAL_COST)*(bw+8),l.gen,bw,34}
	// Hide rather than overlap the footer buttons in very short windows.
	if r.top+r.height > l.foot-2 {return {}}
	return r
}

general_enabled :: proc(p: ^Settings_Panel,id: u8) -> bool {
	switch id {
	case SOURCES_CHANGE: return p.sources_available
	case CACHE_CLEAR, CYCLE_CUSTOM: return !p.scan_controls_hidden
	case FETCH_KIRO, FETCH_MUSE: return true
	case GENERAL_COST: return true
	case GENERAL_REFRESH: return p.refresh_secs != refresh_default_secs(p)
	case GENERAL_LOGIN: return p.login == LOGIN_OFF || p.login == LOGIN_ON
	}
	return false
}

general_on :: proc(p: ^Settings_Panel,id: u8) -> bool {
	switch id {
	case FETCH_KIRO: return p.fetch_disabled_mask & FETCH_KIRO_BIT == 0
	case FETCH_MUSE: return p.fetch_disabled_mask & FETCH_MUSE_BIT == 0
	case CYCLE_CUSTOM: return p.custom_cycle_hours > 0
	case GENERAL_COST: return p.show_cost
	case GENERAL_REFRESH: return p.refresh_secs == refresh_default_secs(p)
	case GENERAL_LOGIN: return p.login == LOGIN_ON
	}
	return false
}

// Refresh titles are written into `buf`; the result lives as long as it does.
general_title :: proc(p: ^Settings_Panel,id: u8,wide: bool,buf: ^[PANEL_MAX_TEXT]u8) -> string {
	switch id {
	case GENERAL_COST:
		if wide {return "Show cost"}
		return "✓  Cost" if p.show_cost else "Cost"
	case GENERAL_REFRESH:
		def := refresh_default_secs(p)
		prefix := "Reset to " if !wide else "Reset refresh to "
		if p.refresh_secs == def {prefix = "Default " if !wide else "Refresh: default "}
		digits: [16]u8
		return copy_label_text(buf,{prefix,secs_text(&digits,def)," s"})
	case GENERAL_LOGIN:
		switch p.login {
		case LOGIN_ON: return "✓  Login" if !wide else "Launch at login"
		case LOGIN_APPROVAL: return "Login: approval" if !wide else "Launch: approval needed"
		case LOGIN_UNAVAILABLE: return "Login n/a" if !wide else "Launch at login unavailable"
		}
		return "Login" if !wide else "Launch at login"
	}
	return ""
}

usage_cell :: proc(id: u8) -> (column: int, bit: u32, ok: bool) {
	if id == USAGE_BUDGET_ICON {return 1,tm.BUDGET_BIT,true}
	if id == USAGE_BUDGET_PERCENT {return 2,tm.BUDGET_BIT,true}
	if id < 2 || id >= USAGE_ALL {return 0,0,false}
	return int(id-2)%3,u32(1)<<tm.CHART_BITS[USAGE_ROWS[(id-2)/3]],true
}

usage_bounds :: proc(id: u8,w,h: f64) -> ui.Rect {
	if w < SETTINGS_MIN_WIDTH || h < SETTINGS_MIN_HEIGHT {return {}}
	if id == USAGE_TAB {return settings_tab(w,h,true)}
	if id == USAGE_BACK {return panel_bounds(.Back,w,h)}
	if is_general(id) || id == SOURCES_CHANGE || is_fetch_source(id) || is_extra_setting(id) {return general_bounds(id,w,h)}
	l := settings_layout(w,h)
	pw := f64(l.w)
	start := f64(86)
	pitch := min(f64(36),f64(int((h-16-start)/14)))
	cw := (pw-124)/3
	gap := f32(1)
	if is_bulk_action(id) {
		y := start
		if y+pitch-2 > h {return {}}
		col := 0
		is_right := false
		switch id {
		case USAGE_ALL:        col, is_right = 0, false
		case USAGE_NONE:       col, is_right = 0, true
		case USAGE_ICON_ALL:   col, is_right = 1, false
		case USAGE_ICON_NONE:  col, is_right = 1, true
		case USAGE_VALUE_ALL:  col, is_right = 2, false
		case USAGE_VALUE_NONE: col, is_right = 2, true
		}
		inner := f64(2) if w < 570 else 6
		half := (cw - 1 - inner) / 2
		// "None" needs more room than "All" in the narrow columns.
		right := max(half, min(f64(27.5), cw - 1 - inner)) if w < 570 else half
		left := cw - 1 - inner - right
		x := f64(l.x) + 124 + f64(col)*cw + (left + inner if is_right else 0)
		return {left=f32(x), top=f32(y), width=f32(right if is_right else left), height=f32(pitch)-gap}
	}
	row,col := 1 + int(id-2)/3, int(id-2)%3
	if id == USAGE_BUDGET_ICON || id == USAGE_BUDGET_PERCENT {row,col=1+len(USAGE_ROWS),int(id-USAGE_BUDGET_ICON)+1}
	if id == USAGE_SPENT_AMOUNT {row,col=2+len(USAGE_ROWS),2}
	if is_system_setting(id) {
		system_row, system_col, _ := system_cell(id)
		row, col = 3+len(USAGE_ROWS)+system_row, system_col
	}
	y := start+f64(row)*pitch
	if y+pitch-2 > h {return {}}
	return {left=l.x+f32(124+f64(col)*cw), top=f32(y),width=f32(cw)-gap,height=f32(pitch)-gap}
}

usage_hit :: proc(open: bool,w,h,x,y: f64,sources := false,scan_hidden := false) -> u8 {
	if w < SETTINGS_MIN_WIDTH || h < SETTINGS_MIN_HEIGHT {return 0}
	for id in u8(1)..=u8(USAGE_BUDGET_PERCENT) {
		if !open && id != USAGE_TAB {break}
		r := usage_bounds(id,w,h)
		if open && id == USAGE_TAB {r = settings_tab(w,h,false)}
		// Sum in f64: an f32 sum can round past the edge into the next cell.
		if x >= f64(r.left) && x < f64(r.left)+f64(r.width) && y >= f64(r.top) && y < f64(r.top)+f64(r.height) {return id}
	}
	if open {
		for id in u8(USAGE_SPENT_AMOUNT)..=u8(USAGE_VALUE_NONE) {
			r := usage_bounds(id,w,h)
			if r.width <= 0 || r.height <= 0 {continue}
			if x >= f64(r.left) && x < f64(r.left)+f64(r.width) && y >= f64(r.top) && y < f64(r.top)+f64(r.height) {return id}
		}
		for id in u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE) {
			r := usage_bounds(id,w,h)
			if r.width <= 0 || r.height <= 0 {continue}
			if x >= f64(r.left) && x < f64(r.left)+f64(r.width) && y >= f64(r.top) && y < f64(r.top)+f64(r.height) {return id}
		}
	}
	if !open {
		for id in u8(GENERAL_COST)..=u8(CYCLE_CUSTOM) {
			if id == SOURCES_CHANGE && !sources { continue }
			if scan_hidden && is_extra_setting(id) { continue }
			r := general_bounds(id, w, h)
			if r.width <= 0 || r.height <= 0 { continue }
			// Sum in f64: an f32 sum can round past the edge into the next cell.
			if x >= f64(r.left) && x < f64(r.left)+f64(r.width) && y >= f64(r.top) && y < f64(r.top)+f64(r.height) {return id}
		}
	}
	return 0
}

@(private = "package")
system_on :: proc(p: ^Settings_Panel,id: u8) -> bool {
	return p.system_mask & system_bit(id) != 0
}

usage_on :: proc(p: ^Settings_Panel,id: u8) -> bool {
	if id == USAGE_SPENT_AMOUNT {return p.show_cost}
	col,bit,ok := usage_cell(id)
	return ok && p.usage[col]&bit != 0
}

usage_enabled :: proc(p: ^Settings_Panel,id: u8) -> bool {
	if id == 0 {return false}
	if is_general(id) || id == SOURCES_CHANGE || is_fetch_source(id) || is_extra_setting(id) {return general_enabled(p,id)}
	col,bit,ok := usage_cell(id)
	return !ok || col != 1 || p.usage[1]&bit == 0 || p.usage[1] & tm.CHART_ELIGIBLE_MASK != bit
}
