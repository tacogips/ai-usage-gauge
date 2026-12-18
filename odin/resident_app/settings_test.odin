#+test
#+build darwin
package resident_app

import "core:testing"
import win "gekko:window"

@(test)
settings_key_decoding_is_appkit_free :: proc(t: ^testing.T) {
	// Tab and Shift-Tab from key_code 48 + modifiers.
	k, ok := decode_panel_key(48, {}, .Down)
	testing.expect(t, ok && k.kind == .Tab)
	k, ok = decode_panel_key(48, {.Shift}, .Down)
	testing.expect(t, ok && k.kind == .Back_Tab && k.shift)
	// Digits main row and keypad.
	k, ok = decode_panel_key(18, {}, .Down)
	testing.expect(t, ok && k.kind == .Digit && k.digit == '1')
	k, ok = decode_panel_key(82, {}, .Down)
	testing.expect(t, ok && k.digit == '0')
	k, ok = decode_panel_key(92, {}, .Down)
	testing.expect(t, ok && k.digit == '9')
	// Decimal point main + keypad.
	k, ok = decode_panel_key(47, {}, .Down)
	testing.expect(t, ok && k.kind == .Dot)
	k, ok = decode_panel_key(65, {}, .Down)
	testing.expect(t, ok && k.kind == .Dot)
	// Editing/navigation keys.
	k, ok = decode_panel_key(51, {}, .Down)
	testing.expect(t, ok && k.kind == .Backspace)
	k, ok = decode_panel_key(49, {}, .Down)
	testing.expect(t, ok && k.kind == .Space)
	k, ok = decode_panel_key(36, {}, .Down)
	testing.expect(t, ok && k.kind == .Return)
	k, ok = decode_panel_key(76, {}, .Down)
	testing.expect(t, ok && k.kind == .Return)
	k, ok = decode_panel_key(53, {}, .Down)
	testing.expect(t, ok && k.kind == .Escape)
	// Key-up and unknown codes are not captured.
	_, ok = decode_panel_key(48, {}, .Up)
	testing.expect(t, !ok)
	// 9999 % 65536 == 9999 is not a captured virtual key code.
	_, ok = decode_panel_key(9999, {}, .Down)
	testing.expect(t, !ok)
	_ = win.Modifiers{}
}

@(test)
settings_mailbox_overflow_is_visible :: proc(t: ^testing.T) {
	mb: Mailbox
	for _ in 0 ..< PANEL_MAX_KEYS {
		testing.expect(t, panel_enqueue_key(&mb, Panel_Key{kind = .Digit, digit = '1'}))
	}
	testing.expect(t, !panel_enqueue_key(&mb, Panel_Key{kind = .Digit, digit = '2'}))
	testing.expect(t, mb.panel_overflow)
	testing.expect_value(t, int(mb.panel_key_count), PANEL_MAX_KEYS)
}

@(test)
settings_labels_are_bounded :: proc(t: ^testing.T) {
	p: Settings_Panel
	p.active = true
	p.focus = .Budget
	copy(p.budget_text[:], "12.50")
	p.budget_len = 5
	copy(p.interval_text[:], "60")
	p.interval_len = 2
	p.enabled_mask = 1 | 2
	buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
	labels, n := settings_labels(&p, 960, 720, &buf)
	testing.expect(t, n > 0 && n <= PANEL_MAX_LABELS)
	testing.expect_value(t, labels[0].text, "Settings")
	for i in 0 ..< n {
		testing.expect(t, len(labels[i].text) <= PANEL_MAX_TEXT)
	}
	// N4 regression: with every optional row present, no two label
	// baselines may be closer than 20pt (rows must not touch).
	p.in_flight = true
	copy(p.error[:], "err")
	p.error_len = 3
	copy(p.feedback[:], "fb")
	p.feedback_len = 2
	labels2, n2 := settings_labels(&p, 960, 720, &buf)
	prev := -1.0
	for i in 0 ..< n2 {
		y := labels2[i].baseline[1]
		if prev >= 0 {
			testing.expect(t, y - prev >= 20)
		}
		prev = y
	}
}
