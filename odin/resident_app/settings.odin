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
focus_marker :: proc(focused: bool) -> string {
	return "> " if focused else "  "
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

// Builds at most PANEL_MAX_LABELS labels; every label text is copied into
// the caller-owned buf slots (each <=160 bytes) and stays there until the
// caller redraws. width/height are the frame logical size for clips.
@(private = "package")
settings_labels :: proc(p: ^Settings_Panel, width, height: f64, buf: ^[PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8) -> ([PANEL_MAX_LABELS]gp.Label, int) {
	labels: [PANEL_MAX_LABELS]gp.Label
	n := 0
	tint := ui.Color{0.92, 0.94, 0.97, 1}
	clip := ui.Rect{left = 0, top = 0, width = f32(width), height = f32(height)}
	push :: proc(labels: ^[PANEL_MAX_LABELS]gp.Label, n: ^int, text: string, x, y: f64, size: f64, tint: ui.Color, clip: ui.Rect) {
		if n^ >= PANEL_MAX_LABELS { return }
		labels[n^] = gp.Label{text = text, size_pt = size, tint = tint, baseline = [2]f64{x, y}, clip = clip}
		n^ += 1
	}
	push(&labels, &n, "Settings", 24, 40, 20, tint, clip)
	push(&labels, &n, "Tab/Shift-Tab move. Digits and . edit. Space toggles. Return applies.", 24, 64, 12, tint, clip)
	budget := panel_text(p.budget_text[:], p.budget_len)
	if p.budget_blank || p.budget_len == 0 { budget = "(no budget)" }
	push(&labels, &n, copy_label_text(&buf[n], {focus_marker(p.focus == .Budget), "Budget USD: ", budget}), 24, 96, 14, tint, clip)
	push(&labels, &n, copy_label_text(&buf[n], {focus_marker(p.focus == .Interval), "Refresh seconds: ", panel_text(p.interval_text[:], p.interval_len)}), 24, 124, 14, tint, clip)
	cycle := "Weekly" if p.cycle_weekly else "Daily"
	push(&labels, &n, copy_label_text(&buf[n], {focus_marker(p.focus == .Cycle), "Cycle: ", cycle, " (Space)"}), 24, 152, 14, tint, clip)
	scratch: [96]u8
	push(&labels, &n, copy_label_text(&buf[n], {focus_marker(p.focus == .Sources), "Sources (1/2/3): ", sources_line(p, scratch[:])}), 24, 180, 14, tint, clip)
	push(&labels, &n, copy_label_text(&buf[n], {focus_marker(p.focus == .Apply), "Apply (Return)"}), 24, 216, 14, tint, clip)
	// 28pt row pitch at 14pt font (N4): rows never overlap/touch.
	push(&labels, &n, copy_label_text(&buf[n], {focus_marker(p.focus == .Cancel_Edit), "Cancel edit"}), 24, 244, 14, tint, clip)
	push(&labels, &n, copy_label_text(&buf[n], {focus_marker(p.focus == .Cancel_Refresh), "Cancel refresh"}), 24, 272, 14, tint, clip)
	push(&labels, &n, copy_label_text(&buf[n], {focus_marker(p.focus == .Back), "Back (Escape)"}), 24, 300, 14, tint, clip)
	if p.in_flight {
		push(&labels, &n, copy_label_text(&buf[n], {"Refreshing..."}), 24, 328, 12, tint, clip)
	}
	if p.error_len > 0 {
		push(&labels, &n, copy_label_text(&buf[n], {panel_text(p.error[:], p.error_len)}), 24, 356, 12, tint, clip)
	}
	if p.feedback_len > 0 {
		push(&labels, &n, copy_label_text(&buf[n], {panel_text(p.feedback[:], p.feedback_len)}), 24, 380, 12, tint, clip)
	}
	return labels, n
}

@(private = "package")
sources_line :: proc(p: ^Settings_Panel, dst: []u8) -> string {
	// Writes directly into the caller-owned buffer (never a global), and
	// distinguishes unconfigured kinds from configured-but-disabled.
	append_text :: proc(dst: []u8, n: ^int, text: string) {
		for i in 0 ..< len(text) {
			if n^ >= len(dst) { break }
			dst[n^] = text[i]
			n^ += 1
		}
	}
	kind :: proc(dst: []u8, n: ^int, p: ^Settings_Panel, bit: u32, num: string, name: string, first: bool) {
		if !first { append_text(dst, n, " ") }
		append_text(dst, n, num)
		append_text(dst, n, ":")
		append_text(dst, n, name)
		append_text(dst, n, "[")
		if p.configured_mask & bit == 0 { append_text(dst, n, "unconfigured") } else if p.enabled_mask & bit != 0 { append_text(dst, n, "on") } else { append_text(dst, n, "off") }
		append_text(dst, n, "]")
	}
	n := 0
	kind(dst, &n, p, 1, "1", "Claude", true)
	kind(dst, &n, p, 2, "2", "Codex", false)
	kind(dst, &n, p, 4, "3", "Agy", false)
	return string(dst[:n])
}
