#+test
#+build darwin
package resident_app

import "core:testing"
import "core:fmt"
import "core:strings"
import win "gekko:window"
import tm "../tray_model"
import ds "../dashboard_scene"
import ui "gekko:ui"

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
settings_input_caret_follows_editing_focus :: proc(t: ^testing.T) {
	p := Settings_Panel{active = true, budget_blank = true, interval_len = 2}
	copy(p.interval_text[:], "60")
	buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
	for step in 0..<5 {
		expected := ""
		field := Panel_Target.Budget
		switch step {
		case 0:
			expected = "|"
		case 1:
			p.budget_blank = false
			p.budget_len = 5
			copy(p.budget_text[:], "12.50")
			expected = "12.50|"
		case 2:
			p.focus = .Interval
			field, expected = .Interval, "60|"
		case 3:
			p.usage_focus = USAGE_TAB
		case 4:
			p.usage_focus = 0
			p.active = false
		}
		labels, count := settings_labels(&p, 960, 720, &buf)
		carets := 0
		for label in labels[:count] {
			if !strings.has_suffix(label.text, "|") {continue}
			carets += 1
			testing.expect_value(t, label.text, expected)
			testing.expect_value(t, label.clip, panel_bounds(field, 960, 720))
		}
		testing.expect_value(t, carets, 1 if expected != "" else 0)
	}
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
	p.in_flight = true
	copy(p.error[:], "err")
	p.error_len = 3
	copy(p.feedback[:], "fb")
	p.feedback_len = 2
	labels2, n2 := settings_labels(&p, 960, 720, &buf)
	for a,i in labels2[:n2] {
		for b in labels2[:i] {
			if a.clip.left < b.clip.left+b.clip.width && b.clip.left < a.clip.left+a.clip.width {
				testing.expectf(t,abs(a.baseline[1]-b.baseline[1]) >= 14,"%s overlaps %s",a.text,b.text)
			}
		}
	}
	apply, discard := panel_bounds(.Apply,960,720),panel_bounds(.Cancel_Edit,960,720)
	testing.expect(t,apply.top == discard.top && discard.left+discard.width < apply.left)
}

@(test)
settings_controls_use_visible_half_open_bounds :: proc(t: ^testing.T) {
	p := Settings_Panel{active = true, configured_mask = 7}
	for h in ([3]f64{720, 450, 340}) {
		p.in_flight = true
		for target in Panel_Target {
			if target == .None { continue }
			r := panel_bounds(target, 480, h)
			x, y := f64(r.left), f64(r.top)
			testing.expect(t, y >= 0 && y+f64(r.height) <= h && r.height >= 18)
			testing.expect_value(t, panel_target(&p, 480, h, x, y), target)
			testing.expect_value(t, panel_target(&p, 480, h, x+f64(r.width), y), Panel_Target.None)
			testing.expect_value(t, panel_target(&p, 480, h, x, y+f64(r.height)), Panel_Target.None)
			for other in Panel_Target {
				if other == .None || other >= target {continue}
				b := panel_bounds(other,480,h)
				testing.expect(t,r.left >= b.left+b.width || b.left >= r.left+r.width || r.top >= b.top+b.height || b.top >= r.top+r.height)
			}
		}
	}
	p.configured_mask = 1
	r := panel_bounds(.Codex, 480, 720)
	testing.expect(t, panel_target(&p, 480, 720, f64(r.left)+2, f64(r.top)+2) == .None)
	testing.expect(t, panel_target(&p, 480, 78, 32, 79) == .None)
}

@(test)
settings_release_requires_continuous_press :: proc(t: ^testing.T) {
	held: Panel_Target
	for kind in ([3]win.Pointer_Kind{.Drag, .Leave, .Move}) {
		testing.expect(t, panel_gesture(&held, .Down, .Cycle) == .None)
		testing.expect(t, panel_gesture(&held, kind, .Apply) == .None)
		testing.expect(t, panel_gesture(&held, .Up, .Cycle) == .None)
	}
	_ = panel_gesture(&held, .Down, .Apply)
	testing.expect(t, panel_gesture(&held, .Up, .Back) == .None)
	_ = panel_gesture(&held, .Down, .Cycle)
	testing.expect(t, panel_gesture(&held, .Up, .Cycle) == .Cycle)
	testing.expect(t, panel_gesture(&held, .Up, .Cycle) == .None)
}

@(test)
settings_gesture_vectors :: proc(t: ^testing.T) {
	count := 0
	for before in Panel_Target {
		for event in win.Pointer_Kind {
			for hit in Panel_Target {
				held := before
				result := panel_gesture(&held, event, hit)
				if #config(GAUGE_GESTURE_VECTORS, false) {
					fmt.printfln("gesture %d %d %d %d %d", int(before), int(event), int(hit), int(held), int(result))
				}
				testing.expect(t, (result != .None) == (event == .Up && before == hit && hit != .None))
				count += 1
			}
		}
	}
	testing.expect(t, count == 726)
}

@(test)
usage_grid :: proc(t: ^testing.T) {
	p := Settings_Panel{active=true,usage_open=true}
	for width in ([3]f64{320,480,960}) {
		for id in u8(1)..=u8(USAGE_BUDGET_PERCENT) {
			r := usage_bounds(id,width,340)
			if id == USAGE_TAB {
				testing.expect_value(t,usage_hit(false,width,340,f64(r.left+2),f64(r.top+2)),id)
				r = settings_tab(width,340,false)
			}
			testing.expect(t,r.width > 0 && r.height >= 14)
			testing.expect_value(t,usage_hit(true,width,340,f64(r.left+2),f64(r.top+2)),id)
			testing.expect_value(t,usage_hit(true,width,340,f64(r.left)+f64(r.width),f64(r.top+2)),u8(0))
		}
	}
	buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
	labels,n := settings_labels(&p,960,720,&buf)
	testing.expect(t,n == 72 && labels[0].text == "Settings")
}

@(test)
usage_bulk_button_geometry_and_hits :: proc(t: ^testing.T) {
	sizes := [4][2]f64{{300, 320}, {569, 320}, {570, 320}, {960, 720}}
	ids := [?]u8{USAGE_ALL, USAGE_NONE, USAGE_ICON_ALL, USAGE_ICON_NONE, USAGE_VALUE_ALL, USAGE_VALUE_NONE}
	for size in sizes {
		w, h := size[0], size[1]
		previous_right: f64
		for id in ids {
			r := usage_bounds(id, w, h)
			left, top := f64(r.left), f64(r.top)
			right, bottom := left + f64(r.width), top + f64(r.height)
			testing.expect(t, r.width > 0 && r.height > 0)
			testing.expect(t, left >= 0 && top >= 0 && right <= w && bottom <= h)
			testing.expect(t, left >= previous_right)
			testing.expect_value(t, usage_hit(true, w, h, (left + right)/2, (top + bottom)/2), id)
			previous_right = right
		}
	}
}

@(test)
usage_budget_targets_and_last_icon :: proc(t: ^testing.T) {
	p: Settings_Panel
	for h in ([3]f64{320,340,720}) {
		for id in ([2]u8{USAGE_BUDGET_ICON,USAGE_BUDGET_PERCENT}) {
			r := usage_bounds(id,300,h)
			testing.expect(t,r.width > 0 && r.height >= 14)
			testing.expect_value(t,usage_hit(true,300,h,f64(r.left+r.width/2),f64(r.top+r.height/2)),id)
		}
	}
	p.usage[1] = tm.BUDGET_BIT
	testing.expect(t,!usage_enabled(&p,USAGE_BUDGET_ICON))
	testing.expect(t,usage_enabled(&p,USAGE_BUDGET_PERCENT))
	_,vendor,_ := usage_cell(3)
	p.usage[1] |= vendor
	testing.expect(t,usage_enabled(&p,USAGE_BUDGET_ICON))
	p.usage[1] = vendor | (u32(1) << 31)
	testing.expect(t,!usage_enabled(&p,3))
	testing.expect(t,usage_enabled(&p,USAGE_BUDGET_ICON))
	// Every vendor can become the only selected icon after Budget is removed.
	for row in 0..<len(USAGE_ROWS) {
		id := u8(3+3*row)
		_,bit,ok := usage_cell(id)
		testing.expect(t,ok)
		p.usage[1] = bit
		testing.expect(t,!usage_enabled(&p,id))
		testing.expect(t,usage_enabled(&p,USAGE_BUDGET_ICON))
	}
}

@(test)
usage_hidden_targets_reject_hits :: proc(t: ^testing.T) {
	// Coordinates that hit the tabs at the minimum size must stop working
	// when either dimension falls below that size.
	for open in ([2]bool{false, true}) {
		r := settings_tab(300,320,!open)
		x, y := f64(r.left+r.width/2), f64(r.top+r.height/2)
		testing.expect_value(t,usage_hit(open,300,320,x,y),u8(USAGE_TAB))
		testing.expect_value(t,usage_hit(open,299,320,x,y),u8(0))
		testing.expect_value(t,usage_hit(open,300,319,x,y),u8(0))
	}
}

@(test)
usage_controls_do_not_overlap :: proc(t: ^testing.T) {
	for size in ([3][2]f64{{300,320},{320,340},{960,720}}) {
		for a in u8(2)..=u8(USAGE_BUDGET_PERCENT) {
			ra := usage_bounds(a,size[0],size[1])
			testing.expect(t,ra.left >= 0 && ra.top >= 0 && f64(ra.left+ra.width) <= size[0] && f64(ra.top+ra.height) <= size[1])
			if a == u8(USAGE_BUDGET_PERCENT) {continue}
			for b in a+1..=u8(USAGE_BUDGET_PERCENT) {
				rb := usage_bounds(b,size[0],size[1])
				testing.expect(t,ra.left+ra.width <= rb.left || rb.left+rb.width <= ra.left || ra.top+ra.height <= rb.top || rb.top+rb.height <= ra.top)
			}
		}
	}
}

@(test)
budget_labels_follow_the_checked_state :: proc(t: ^testing.T) {
	buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
	for size in ([2][2]f64{{300, 320}, {960, 720}}) {
		w, h := size[0], size[1]
		for on in ([2]bool{false, true}) {
			p := Settings_Panel{active = true, usage_open = true}
			if on {p.usage = {0, tm.BUDGET_BIT | 1 << tm.CHART_BITS[USAGE_ROWS[0]], tm.BUDGET_BIT}}
			labels, n := settings_labels(&p, w, h, &buf)
			icon, percent := "", ""
			for l in labels[:n] {
				if l.clip == usage_bounds(USAGE_BUDGET_ICON, w, h) {icon = l.text}
				if l.clip == usage_bounds(USAGE_BUDGET_PERCENT, w, h) {percent = l.text}
			}
			testing.expect_value(t, icon, "✓  On" if on else "Off")
			testing.expect_value(t, percent, "✓  %" if on else "% Off")
		}
	}
}

@(test)
label_text_never_touches_a_saturated_slot :: proc(t: ^testing.T) {
	buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
	copy(buf[PANEL_MAX_LABELS - 1][:], "keep")
	testing.expect_value(t, label_text(&buf, PANEL_MAX_LABELS, {"overwrite"}), "")
	testing.expect_value(t, string(buf[PANEL_MAX_LABELS - 1][:4]), "keep")
	testing.expect_value(t, label_text(&buf, 0, {"ab", "c"}), "abc")
}

@(test)
selected_button_border_is_a_ring_only :: proc(t: ^testing.T) {
	win: ui.Window
	ui.window_init(&win, context.allocator)
	defer ui.window_close(&win)
	if !testing.expect(t, ui.begin_frame(&win, ui.Rect{0, 0, 300, 100}) == .None) {return}
	r := ui.Rect{20, 20, 120, 34}
	testing.expect(t, settings_button(&win, r, true, 1))
	_, err := ui.commit_frame(&win)
	testing.expect(t, err == .None)
	rim, fill := 0, 0
	for cmd in ui.window_commands(&win) {
		if cmd.color == ds.SELECT_BORDER {
			rim += 1
			// The interior is occluded by the inner fill: never a wide, tall rim box.
			testing.expect(t, !(cmd.rect.width > 1 && cmd.rect.height > 1))
		}
		if cmd.color == ds.SELECT_FILL {fill += 1}
	}
	testing.expect(t, rim > 0 && fill > 0)
}
