#+build darwin
package resident_app

// Settings-page integration: AppKit-free key decoding from win.Key.key_code
// and win.Key.modifiers only (no native event handle, no platform UI kit), the
// bounded attempt key mailbox, and label construction for the separate
// attempt-owned settings painter. See gauge_app/design.md.

import ds "../dashboard_scene"
import gp "gekko:scene_paint"
import win "gekko:window"
import ui "gekko:ui"

// Standard macOS virtual key codes.
@(private = "package")
VK_TAB :: u16(48)
@(private = "package")
VK_RETURN :: u16(36)
@(private = "package")
VK_KEYPAD_ENTER :: u16(76)
@(private = "package")
VK_ESCAPE :: u16(53)
@(private = "package")
VK_SPACE :: u16(49)
@(private = "package")
VK_BACKSPACE :: u16(51)
@(private = "package")
VK_PERIOD :: u16(47)
@(private = "package")
VK_KEYPAD_DECIMAL :: u16(65)

@(private = "package")
decode_panel_key :: proc(key_code: u16, modifiers: win.Modifiers, kind: win.Key_Kind) -> (Panel_Key, bool) {
	if kind != .Down { return {}, false }
	shift := .Shift in modifiers
	switch key_code {
	case VK_TAB:
		if shift { return Panel_Key{kind = .Back_Tab, shift = true}, true }
		return Panel_Key{kind = .Tab}, true
	case VK_ESCAPE:
		return Panel_Key{kind = .Escape}, true
	case VK_SPACE:
		return Panel_Key{kind = .Space}, true
	case VK_RETURN, VK_KEYPAD_ENTER:
		return Panel_Key{kind = .Return}, true
	case VK_BACKSPACE:
		return Panel_Key{kind = .Backspace}, true
	case VK_PERIOD, VK_KEYPAD_DECIMAL:
		return Panel_Key{kind = .Dot}, true
	}
	digit_row := [10]u16{18, 19, 20, 21, 23, 22, 26, 28, 25, 29} // 1..9,0
	digit_pad := [10]u16{83, 84, 85, 86, 87, 88, 89, 91, 92, 82}
	for d in 0 ..< 10 {
		if key_code == digit_row[d] || key_code == digit_pad[d] {
			digits := "1234567890"
			return Panel_Key{kind = .Digit, digit = digits[d]}, true
		}
	}
	return {}, false
}

@(private = "package")
panel_enqueue_key :: proc(mb: ^Mailbox, key: Panel_Key) -> bool {
	if int(mb.panel_key_count) >= PANEL_MAX_KEYS {
		mb.panel_overflow = true
		return false
	}
	mb.panel_keys[mb.panel_key_count] = key
	mb.panel_key_count += 1
	mb.changed = true
	return true
}

@(private = "package")
panel_active_now :: proc(a: ^Attempt) -> bool {
	return a != nil && a.panel_present && a.panel.active
}

@(private = "package")
panel_text :: proc(buf: []u8, n: u8) -> string {
	return string(buf[:min(int(n), len(buf))])
}

@(private = "package")
copy_label_text :: proc(dst: ^[PANEL_MAX_TEXT]u8, parts: []string) -> string {
	n := 0
	for s in parts {
		for i in 0 ..< len(s) {
			if n >= PANEL_MAX_TEXT { break }
			dst[n] = s[i]
			n += 1
		}
	}
	return string(dst[:n])
}

@(private = "package")
panel_enabled :: proc(p: ^Settings_Panel, target: Panel_Target) -> bool {
	if target == .Cancel_Refresh {return p.in_flight}
	if target >= .Claude && target <= .Agy {
		return p.configured_mask & (u32(1) << uint(int(target)-int(Panel_Target.Claude))) != 0
	}
	return target != .None
}

@(private = "package")
panel_target :: proc(p: ^Settings_Panel, w, h, x, y: f64) -> Panel_Target {
	if !p.active || !(x >= 0 && x < w && y >= 0 && y < h) { return .None }
	for target in Panel_Target {
		if !panel_enabled(p, target) || p.usage_open && target != .Back { continue }
		r := panel_bounds(target, w, h)
		if r.height < 18 || r.width <= 0 { continue }
		if x >= f64(r.left) && x < f64(r.left)+f64(r.width) &&
		   y >= f64(r.top) && y < f64(r.top)+f64(r.height) { return target }
	}
	return .None
}

@(private = "package")
panel_gesture :: proc(held: ^Panel_Target, kind: win.Pointer_Kind, hit: Panel_Target) -> Panel_Target {
	switch kind {
	case .Down: held^ = hit
	case .Leave: held^ = .None
	case .Drag, .Move, .Enter:
		if held^ != hit { held^ = .None }
	case .Up:
		pressed := held^
		held^ = .None
		if pressed == hit { return hit }
	}
	return .None
}

panel_focus :: proc(target: Panel_Target) -> Panel_Focus {
	switch target {
	case .None, .Budget: return .Budget
	case .Interval: return .Interval
	case .Cycle: return .Cycle
	case .Claude, .Codex, .Agy: return .Sources
	case .Apply: return .Apply
	case .Cancel_Edit: return .Cancel_Edit
	case .Cancel_Refresh: return .Cancel_Refresh
	case .Back: return .Back
	}
	return .Budget
}

// Backing text for label slot `n`; empty (so the label is skipped) once the
// label array is saturated, never touching another slot's storage.
@(private = "package")
label_text :: proc(buf: ^[PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8, n: int, parts: []string) -> string {
	if n >= PANEL_MAX_LABELS {return ""}
	return copy_label_text(&buf[n], parts)
}

@(private = "package")
settings_labels :: proc(p: ^Settings_Panel, width, height: f64, buf: ^[PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8) -> ([PANEL_MAX_LABELS]gp.Label, int) {
	labels: [PANEL_MAX_LABELS]gp.Label
	n := 0
	if width < SETTINGS_MIN_WIDTH || height < SETTINGS_MIN_HEIGHT {
		labels[0] = {text="Enlarge window for settings",baseline={12,26},size_pt=12,tint=ds.INK,clip={0,0,f32(width),f32(height)}}
		return labels,1
	}
	l := settings_layout(width,height)
	add :: proc(out: []gp.Label,n:^int,text:string,r:ui.Rect,size:f64,color:ui.Color,dx:f64=8) {
		if n^ >= len(out) || r.height < 14 || r.width <= 0 || text == "" {return}
		out[n^] = {text=text, baseline={f64(r.left)+dx,f64(r.top+r.height/2)+size*0.34},size_pt=size,tint=color,clip=r}
		n^ += 1
	}
	add(labels[:],&n,label_text(buf,n,{panel_text(p.feedback[:],p.feedback_len)}) if p.usage_open && p.feedback_len > 0 else "Settings",settings_title_bounds(width,height),12 if p.usage_open && p.feedback_len > 0 else 16,ds.INK,8)
	add(labels[:],&n,"‹  Dashboard",panel_bounds(.Back,width,height),13,ds.INK,12)
	add(labels[:],&n,"Budget & sources",settings_tab(width,height,false),12,ds.DIM if p.usage_open else ds.INK,12)
	add(labels[:],&n,"Menu bar",settings_tab(width,height,true),12,ds.INK if p.usage_open else ds.DIM,12)
	if p.usage_open {
		compact := width < 570 || height < 440
		headings := [3]string{"Menu","Bar icon","Bar %"}
		if width >= 570 {headings = {"Expanded menu","Menu bar · Icon","Menu bar · % / Text"}}
		for title,i in headings {
			r := usage_bounds(u8(i+2),width,height)
			add(labels[:],&n,title,{r.left,70,r.width,14},10 if compact else 11,ds.INK if i > 0 else ds.DIM,3 if compact else 6)
		}
		names := [len(USAGE_ROWS)]string{"Claude 5h","Claude weekly","Claude credit","Codex 5h","Codex weekly","Codex credit","Gemini 5h","Gemini weekly","Muse 5h","Muse weekly","Kiro credit"}
		for id in u8(2)..=u8(USAGE_BUDGET_PERCENT) {
			r := usage_bounds(id,width,height)
			if id <= USAGE_ALL && (id-2)%3 == 0 {
				name := "Menu usage" if id == USAGE_ALL else names[(id-2)/3]
				add(labels[:],&n,name,{l.x,r.top,124,r.height},10 if compact else 13,ds.INK,0)
			}
			if id == USAGE_BUDGET_ICON {add(labels[:],&n,"Budget",{l.x,r.top,124,r.height},10 if compact else 13,ds.INK,0)}
			title := "✓  On" if usage_on(p,id) else "Off"
			if width >= 570 && id < USAGE_ALL {
				col,_,_ := usage_cell(id)
				names_on := [3]string{"In menu","Icon only","Icon + %"}
				if usage_on(p,id) {title = names_on[col]}
				if col == 1 && id != USAGE_BUDGET_ICON && usage_on(p,id+1) && !usage_on(p,id) {title = "With %"}
			}
			if id == USAGE_BUDGET_PERCENT {title = "✓  %" if usage_on(p,id) else "% Off"}
			if id == USAGE_ALL {title = "Show all" if width >= 570 else "All"}
			if id == USAGE_NONE {title = "Hide all" if width >= 570 else "None"}
			if !usage_enabled(p,id) {title = "Locked"}
			is_action := id == USAGE_ALL || id == USAGE_NONE
			lbl_col := ds.INK if (is_action || (usage_on(p,id) && usage_enabled(p,id))) else ds.DIM
			add(labels[:],&n,title,r,9 if compact else 12,lbl_col,3 if compact else 10)
		}
		for id in u8(USAGE_ICON_ALL)..=u8(USAGE_VALUE_NONE) {
			r := usage_bounds(id, width, height)
			if r.width <= 0 || r.height <= 0 {continue}
			is_all := id == USAGE_ICON_ALL || id == USAGE_VALUE_ALL
			title := ("Show all" if is_all else "Hide all") if width >= 570 else ("All" if is_all else "None")
			add(labels[:], &n, title, r, 9 if compact else 12, ds.INK, 3 if compact else 10)
		}
		if r := usage_bounds(USAGE_SPENT_AMOUNT, width, height); r.width > 0 && r.height > 0 {
			add(labels[:], &n, "Spent ($)", {l.x, r.top, 124, r.height}, 10 if compact else 13, ds.INK, 0)
			cost_title := "Spent $" if width >= 570 else ("✓  $" if p.show_cost else "$ Off")
			add(labels[:], &n, cost_title, r, 9 if compact else 12, ds.INK if p.show_cost else ds.DIM, 3 if compact else 8)
		}
		last := usage_bounds(USAGE_ALL,width,height)
		for id in u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE) {
			r := usage_bounds(id,width,height)
			if r.width <= 0 || r.height <= 0 {continue}
			row,col,_ := system_cell(id)
			if col == 0 {
				add(labels[:],&n,"CPU" if row == 0 else "Memory",{l.x,r.top,124,r.height},10 if compact else 13,ds.INK,0)
				last = r
			}
			title := "✓  On" if system_on(p,id) else "Off"
			if width >= 570 {
				names_on := [3]string{"In menu","Icon only","Icon + %"}
				if system_on(p,id) {title = names_on[col]}
				if col == 1 && system_on(p,id+1) && !system_on(p,id) {title = "With %"}
			}
			add(labels[:],&n,title,r,9 if compact else 12,ds.INK if system_on(p,id) else ds.DIM,3 if compact else 8)
		}
		if last.height > 0 && f64(last.top+last.height)+24 <= height {
			help := "Expanded menu: dropdown rows  •  Menu bar · Icon: gauge icon  •  Menu bar · % / Text: label next to icon (saves at once)."
			if width < 570 {help = "Menu: dropdown  •  Bar icon: gauge  •  Bar %: label next to icon."}
			add(labels[:],&n,help,{l.x,last.top+last.height+8,l.w,18},11 if width >= 570 else 9,ds.DIM,0)
		}
		return labels,n
	}
	add(labels[:],&n,"Budget & refresh",{l.x,l.top-24,l.w,23},14,ds.INK,0)
	heading_top := l.top + 3*l.pitch + l.gap - 22
	add(labels[:],&n,"Data sources",{l.x,heading_top,110,21},14,ds.INK,0)
	if p.sources_available && l.w >= 600 {
		add(labels[:], &n, SOURCES_HINT, {l.x+116, heading_top, l.w-378, 21}, 11, ds.DIM, 0)
	}
	for target in Panel_Target {
		if target == .None || target == .Back || target == .Cancel_Refresh && !p.in_flight {continue}
		r := panel_bounds(target,width,height)
		title,value,hint := "","",""
		switch target {
		case .None,.Back: continue
		case .Budget:
			title,hint = "Budget (USD)","Leave blank to disable the budget."
			value = "No budget" if p.budget_blank || p.budget_len == 0 else panel_text(p.budget_text[:],p.budget_len)
		case .Interval:
			title,hint = "Refresh (sec)","Enter 1 to 3,600 seconds."
			// buf[n] is the slot of the hint label, which is added first below.
			if p.refresh_min != 0 && p.refresh_max != 0 {
				low, high: [16]u8
				hint = copy_label_text(&buf[n],{"Enter ",secs_text(&low,p.refresh_min,true)," to ",secs_text(&high,p.refresh_max,true)," seconds."})
			}
			value = panel_text(p.interval_text[:],p.interval_len)
		case .Cycle:
			title,hint = "Reset cycle","Daily, Weekly, or rolling Custom hours."
			value = "Weekly   ⇄" if p.cycle_weekly else "Daily   ⇄"
		case .Claude,.Codex,.Agy:
			names := [3]string{"Claude","Codex","Antigravity"}
			hints := [3]string{
				"Scan ~/.claude/projects logs and show in menu/icon.",
				"Scan ~/.codex/sessions logs and show in menu/icon.",
				"Scan ~/.gemini/antigravity-cli logs and show in menu/icon.",
			}
			index := int(target)-int(Panel_Target.Claude)
			title = names[index]
			hint = hints[index]
			value = ""
			if !panel_enabled(p,target) {
				value = "Not configured"
				hint = "No input file supplied at launch."
			}
		case .Apply: value = "Apply"
		case .Cancel_Edit: value = "Discard"
		case .Cancel_Refresh: value = "Stop refresh"
		}
		if title != "" {
			box := ui.Rect{l.x+14,r.top,r.left-l.x-20,r.height}
			if target == .Cycle && !p.scan_controls_hidden && width >= 570 {
				box.width = cycle_custom_bounds(width, height).left - box.left - 6
			}
			if hint != "" && width >= 570 && l.pitch >= 44 {
				box.top -= 9
				add(labels[:],&n,hint,{box.left,box.top+18,box.width,box.height},11,ds.DIM,0)
			}
			add(labels[:],&n,title,box,13,ds.INK,0)
		}
		// These fields append at the end. Shape the caret with the value so
		// proportional digits and the decimal point share the same text layout.
		caret := ""
		if p.active && p.usage_focus == 0 && (target == .Budget || target == .Interval) && p.focus == panel_focus(target) {
			if target == .Budget && (p.budget_blank || p.budget_len == 0) {
				value = ""
			}
			caret = "|"
		}
		dx := f64(10)
		tint := ds.INK if panel_enabled(p,target) else ds.DIM
		if target == .Apply {
			dx = max(f64(8), (f64(r.width) - 36.0) / 2.0)
			tint = {0.05, 0.11, 0.09, 1}
		} else if target == .Cancel_Edit {
			dx = max(f64(8), (f64(r.width) - 48.0) / 2.0)
		} else if target == .Cancel_Refresh {
			dx = max(f64(8), (f64(r.width) - 76.0) / 2.0)
		}
		add(labels[:],&n,label_text(buf,n,{value,caret}),r,13,tint,dx)
	}
	for id in ([2]u8{FETCH_KIRO, FETCH_MUSE}) {
		r := fetch_source_bounds(id, width, height)
		if r.width <= 0 { continue }
		title := "Kiro" if id == FETCH_KIRO else "Muse"
		hint := "Poll kiro-cli credits." if id == FETCH_KIRO else "Poll muse quota."
		box := ui.Rect{r.left + 14, r.top, r.width - 74, r.height}
		if width >= 570 && l.pitch >= 44 {
			box.top -= 9
			add(labels[:], &n, hint, {box.left, box.top + 18, box.width, box.height}, 11, ds.DIM, 0)
		}
		add(labels[:], &n, title, box, 13, ds.INK, 0)
	}
	for id in u8(GENERAL_COST)..=u8(GENERAL_LOGIN) {
		r := general_bounds(id,width,height)
		add(labels[:],&n,general_title(p,id,width >= 570,&buf[n]),r,12 if width >= 570 else 9,ds.INK if general_enabled(p,id) else ds.DIM,6)
	}
	if p.sources_available {
		r := general_bounds(SOURCES_CHANGE,width,height)
		add(labels[:],&n,"Change Sources…",r,12,ds.INK,6)
	}
	if r := cache_clear_bounds(width, height); r.width > 0 && !p.scan_controls_hidden {
		add(labels[:], &n, "Clear cache", r, 11, ds.INK, 10)
	}
	if r := cycle_custom_bounds(width, height); r.width > 0 && !p.scan_controls_hidden {
		digits: [16]u8
		ctext := "Custom: Off"
		if p.custom_cycle_hours > 0 {
			ctext = copy_label_text(&buf[n], {"Roll: ", secs_text(&digits, p.custom_cycle_hours), "h"})
		}
		add(labels[:], &n, ctext, r, 12, ds.INK if p.custom_cycle_hours > 0 else ds.DIM, 8)
	}
	msg := "Apply saves budget, refresh, cycle, sources. Discard drops them. Toggles save at once."
	if width < 570 {msg = "Apply saves these edits together. Discard drops them."}
	if width < 510 {msg = "Apply saves edits. Discard drops them."}
	if p.feedback_len > 0 {msg = panel_text(p.feedback[:],p.feedback_len)}
	if p.error_len > 0 {msg = panel_text(p.error[:],p.error_len)}
	if l.foot-l.top-6*l.pitch-l.gap >= 26 {add(labels[:],&n,label_text(buf,n,{msg}),{l.x,l.foot-27,l.w,24},12,ui.Color{1,0.58,0.46,1} if p.error_len > 0 else ds.DIM,0)}
	return labels,n
}
