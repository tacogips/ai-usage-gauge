#+build darwin
package resident_app

// Settings-page integration: AppKit-free key decoding from win.Key.key_code
// and win.Key.modifiers only (no native event handle, no platform UI kit), the
// bounded attempt key mailbox, and label construction for the separate
// attempt-owned settings painter. See gauge_app/design.md.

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
	return string(buf[:n])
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

// A target and its label share one half-open rectangle in logical points.
// The source shortcuts keep the keyboard's single Sources tab stop.
@(private = "package")
panel_bounds :: proc(target: Panel_Target, width, height: f64) -> ui.Rect {
	if target == .None || !(width > 40 && height > 0) { return {} }
	i := int(target) - 1
	pitch := clamp((height - 168) / 10, 24, 40)
	top := 76 + f64(i)*pitch + (8.0 if i >= 3 else 0.0) + (8.0 if i >= 6 else 0.0)
	return {left = 20, top = f32(top), width = f32(min(width-40, 520)),
		height = f32(max(0.0, min(height-top, pitch-4)))}
}

@(private = "package")
panel_enabled :: proc(p: ^Settings_Panel, target: Panel_Target) -> bool {
	if target >= .Claude && target <= .Agy {
		return p.configured_mask & (u32(1) << uint(int(target)-int(Panel_Target.Claude))) != 0
	}
	return target != .None
}

@(private = "package")
panel_target :: proc(p: ^Settings_Panel, w, h, x, y: f64) -> Panel_Target {
	if !p.active || !(x >= 0 && x < w && y >= 0 && y < h) { return .None }
	for target in Panel_Target {
		if !panel_enabled(p, target) { continue }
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

@(private = "package")
settings_labels :: proc(p: ^Settings_Panel, width, height: f64, buf: ^[PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8) -> ([PANEL_MAX_LABELS]gp.Label, int) {
	if p.usage_open {return usage_labels(p,width,height)}
	labels: [PANEL_MAX_LABELS]gp.Label
	n := 0
	tint := ui.Color{0.92, 0.94, 0.97, 1}
	clip := ui.Rect{width = f32(width), height = f32(height)}
	labels[n] = {text = "Settings", baseline = {20, 36}, size_pt = 20, tint = tint, clip = clip}
	n += 1
	labels[n] = {text = "Click or Tab to select. Use digits to edit and Space to toggle.", baseline = {20, 60}, size_pt = 12, tint = tint, clip = clip}
	n += 1
	if r := usage_bounds(USAGE_TAB,width,height); r.width > 0 {
		labels[n] = {text="Menu bar usage", baseline={f64(r.left)+8,30},size_pt=13,tint=tint,clip=r}
		n += 1
	}
	bottom := 60.0
	for target in Panel_Target {
		if target == .None { continue }
		r := panel_bounds(target, width, height)
		if r.height < 18 || r.width <= 0 { continue }
		title, value := "", ""
		switch target {
		case .None: continue
		case .Budget:
			title = "Budget (USD)    "
			value = "No budget" if p.budget_blank || p.budget_len == 0 else panel_text(p.budget_text[:], p.budget_len)
		case .Interval:
			title = "Refresh interval (seconds)    "
			value = panel_text(p.interval_text[:], p.interval_len)
		case .Cycle:
			title = "Budget cycle    "
			value = "Weekly" if p.cycle_weekly else "Daily"
		case .Claude, .Codex, .Agy:
			names := [3]string{"1   Claude", "2   Codex", "3   Antigravity"}
			index := int(target)-int(Panel_Target.Claude)
			title = names[index]
			value = "    On" if p.enabled_mask & (u32(1) << uint(index)) != 0 else "    Off"
			if !panel_enabled(p, target) { value = "    Not configured" }
		case .Apply: title = "Apply changes"
		case .Cancel_Edit: title = "Cancel edit"
		case .Cancel_Refresh: title = "Cancel refresh"
		case .Back: title = "Back to dashboard    Esc"
		}
		y := f64(r.top) + f64(r.height)/2 + 5
		label := copy_label_text(&buf[n], {title, value})
		color := tint if panel_enabled(p, target) else ui.Color{0.63, 0.68, 0.76, 1}
		labels[n] = {text = label, baseline = {f64(r.left)+14, y}, size_pt = 14, tint = color, clip = r}
		n += 1
		bottom = y
	}
	for message in ([3]string{ "Refreshing..." if p.in_flight else "", panel_text(p.error[:], p.error_len), panel_text(p.feedback[:], p.feedback_len) }) {
		if len(message) == 0 { continue }
		bottom += 26
		labels[n] = {text = copy_label_text(&buf[n], {message}), baseline = {20, bottom}, size_pt = 12, tint = tint, clip = clip}
		n += 1
	}
	return labels, n
}
