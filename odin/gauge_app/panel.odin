package gauge_app

// Settings-page draft. Resident captures raw key-down events and hands them
// here through the app; this pure logic owns focus, text editing and the
// all-or-none Apply. Close/Cancel discards the draft; Back restores the
// latest applied content by simply deactivating the panel.

Panel_Focus :: enum u8 { Budget, Interval, Cycle, Sources, Apply, Cancel_Edit, Cancel_Refresh, Back }

panel_focus_order := [8]Panel_Focus{.Budget, .Interval, .Cycle, .Sources, .Apply, .Cancel_Edit, .Cancel_Refresh, .Back}

Panel_Key_Kind :: enum u8 { None, Tab, Back_Tab, Digit, Dot, Backspace, Space, Return, Escape }

Panel_Key :: struct {
	kind:  Panel_Key_Kind,
	digit: u8, // Digit only: b'0'..b'9'
	shift: bool,
}

Panel_State :: struct {
	active:        bool,
	focus:         Panel_Focus,
	budget_text:   [16]u8,
	budget_len:    u8,
	budget_blank:  bool, // empty text = no budget
	interval_text: [8]u8,
	interval_len:  u8,
	cycle_weekly:  bool,
	enabled_mask:  u32,
	error:         [MAX_REASON_BYTES]u8,
	error_len:     u8,
	feedback:      [MAX_REASON_BYTES]u8,
	feedback_len:  u8,
	in_flight:     bool,
	// Edited-field tracking: Apply patches only what the user touched.
	budget_edited:   bool,
	interval_edited: bool,
	cycle_edited:    bool,
	sources_edited:  bool,
}

Panel_Effect :: enum u8 { None, Apply, Cancel_Refresh, Close }

panel_open :: proc(p: ^Panel_State, s: Settings) {
	p^ = {}
	p.active = true
	p.focus = .Budget
	p.cycle_weekly = s.cycle == .Weekly
	p.enabled_mask = s.enabled_mask
	if s.has_budget {
		write_cents_text(p.budget_text[:], &p.budget_len, s.budget_cents)
		p.budget_blank = false
	} else {
		p.budget_blank = true
	}
	write_u32_text(p.interval_text[:], &p.interval_len, s.refresh_secs)
}

// panel_open_or_refresh opens a fresh draft when inactive. When Settings is
// already active it is live-only: unapplied draft edits are preserved and
// the caller refreshes live status (login, feedback) itself. Returns true
// when a fresh draft was created.
panel_open_or_refresh :: proc(p: ^Panel_State, s: Settings) -> bool {
	if p.active { return false }
	panel_open(p, s)
	return true
}

write_cents_text :: proc(buf: []u8, len_out: ^u8, cents: u64) {
	whole := cents / 100
	frac := cents % 100
	n := 0
	// whole digits reversed
	tmp: [20]u8
	tn := 0
	w := whole
	if w == 0 { tmp[tn] = '0'; tn += 1 }
	for w > 0 { tmp[tn] = u8('0' + w % 10); tn += 1; w /= 10 }
	for i := tn - 1; i >= 0; i -= 1 { if n < len(buf) { buf[n] = tmp[i]; n += 1 } }
	if n < len(buf) { buf[n] = '.'; n += 1 }
	if n < len(buf) { buf[n] = u8('0' + frac / 10); n += 1 }
	if n < len(buf) { buf[n] = u8('0' + frac % 10); n += 1 }
	len_out^ = u8(n)
}

write_u32_text :: proc(buf: []u8, len_out: ^u8, v: u32) {
	tmp: [10]u8
	tn := 0
	x := u64(v)
	if x == 0 { tmp[tn] = '0'; tn += 1 }
	for x > 0 { tmp[tn] = u8('0' + x % 10); tn += 1; x /= 10 }
	n := 0
	for i := tn - 1; i >= 0; i -= 1 { if n < len(buf) { buf[n] = tmp[i]; n += 1 } }
	len_out^ = u8(n)
}

panel_budget_text :: proc(p: ^Panel_State) -> string { return string(p.budget_text[:p.budget_len]) }
panel_interval_text :: proc(p: ^Panel_State) -> string { return string(p.interval_text[:p.interval_len]) }

panel_set_error :: proc(p: ^Panel_State, text: string) {
	n := min(len(text), MAX_REASON_BYTES)
	copy(p.error[:], text[:n])
	p.error_len = u8(n)
}

// "Refresh interval must be MIN-MAX seconds", built in the owned error bytes.
@(private)
panel_set_refresh_error :: proc(p: ^Panel_State) {
	n := copy(p.error[:], "Refresh interval must be ")
	digits: u8
	write_u32_text(p.error[n:], &digits, MIN_REFRESH_SECS)
	n += int(digits)
	n += copy(p.error[n:], "-")
	write_u32_text(p.error[n:], &digits, MAX_REFRESH_SECS)
	n += int(digits)
	n += copy(p.error[n:], " seconds")
	p.error_len = u8(n)
}

panel_set_feedback :: proc(p: ^Panel_State, text: string) {
	n := min(len(text), MAX_REASON_BYTES)
	copy(p.feedback[:], text[:n])
	p.feedback_len = u8(n)
}

@(private)
panel_focus_next :: proc(p: ^Panel_State, backwards: bool) {
	idx := 0
	for f, i in panel_focus_order { if f == p.focus { idx = i } }
	step := -1 if backwards else 1
	idx = (idx + step + len(panel_focus_order)) % len(panel_focus_order)
	p.focus = panel_focus_order[idx]
}

@(private)
append_text_byte :: proc(buf: []u8, len_ptr: ^u8, c: u8) -> bool {
	if int(len_ptr^) >= len(buf) { return false }
	buf[len_ptr^] = c
	len_ptr^ += 1
	return true
}

// panel_key applies one captured key. Returns the effect the host must act
// on (Apply patch built from the draft, Cancel_Refresh, or Close). On Apply
// validation failure the draft is kept with a field-specific error and the
// returned patch is unusable (effect None).
panel_key :: proc(p: ^Panel_State, key: Panel_Key, configured: u32) -> (Patch, Panel_Effect) {
	empty: Patch
	if !p.active { return empty, .None }
	p.error_len = 0
	switch key.kind {
	case .Tab:
		panel_focus_next(p, false)
	case .Back_Tab:
		panel_focus_next(p, true)
	case .Escape:
		p.active = false
		return empty, .Close
	case .Digit:
		#partial switch p.focus {
		case .Budget:
			if append_text_byte(p.budget_text[:], &p.budget_len, key.digit) { p.budget_blank = false; p.budget_edited = true }
		case .Interval:
			if append_text_byte(p.interval_text[:], &p.interval_len, key.digit) { p.interval_edited = true }
		case .Sources:
			// Digits 1/2/3 toggle Claude/Codex/Agy groups.
			bit := u32(0)
			switch key.digit {
			case '1': bit = SRC_CLAUDE_BIT
			case '2': bit = SRC_CODEX_BIT
			case '3': bit = SRC_AGY_BIT
			}
			if bit != 0 && configured & bit != 0 {
				p.enabled_mask = (p.enabled_mask ~ (bit & configured)) & configured
				p.sources_edited = true
			}
		case:
		}
	case .Dot:
		if p.focus == .Budget {
			// Only one decimal point.
			has_dot := false
			for i in 0 ..< int(p.budget_len) { if p.budget_text[i] == '.' { has_dot = true } }
			if !has_dot && append_text_byte(p.budget_text[:], &p.budget_len, '.') {
				p.budget_blank = false
				p.budget_edited = true
			}
		}
	case .Backspace:
		#partial switch p.focus {
		case .Budget:
			if p.budget_len > 0 { p.budget_len -= 1; p.budget_edited = true }
			if p.budget_len == 0 { p.budget_blank = true }
		case .Interval:
			if p.interval_len > 0 { p.interval_len -= 1; p.interval_edited = true }
		case:
		}
	case .Space:
		#partial switch p.focus {
		case .Cycle:
			p.cycle_weekly = !p.cycle_weekly
			p.cycle_edited = true
		case .Sources:
			// Space cycles the first configured group toggle off/on parity:
			// toggle Claude when configured, else Codex, else Agy.
			bit := SRC_CLAUDE_BIT if configured & SRC_CLAUDE_BIT != 0 else (SRC_CODEX_BIT if configured & SRC_CODEX_BIT != 0 else SRC_AGY_BIT)
			p.enabled_mask = (p.enabled_mask ~ bit) & configured
			p.sources_edited = true
		case .Apply:
			return panel_apply(p, configured)
		case .Cancel_Edit:
			p.active = false
			return empty, .Close
		case .Cancel_Refresh:
			return empty, .Cancel_Refresh
		case .Back:
			p.active = false
			return empty, .Close
		case:
		}
	case .Return:
		#partial switch p.focus {
		case .Apply:
			return panel_apply(p, configured)
		case .Cancel_Edit:
			p.active = false
			return empty, .Close
		case .Cancel_Refresh:
			return empty, .Cancel_Refresh
		case .Back:
			p.active = false
			return empty, .Close
		case:
			panel_focus_next(p, false)
		}
	case .None:
	}
	return empty, .None
}

@(private)
panel_apply :: proc(p: ^Panel_State, configured: u32) -> (Patch, Panel_Effect) {
	patch: Patch
	// Patch only edited fields (design.md:79); unedited fields keep the
	// latest applied settings by simply not being in the patch.
	if p.cycle_edited {
		patch.cycle_set = true
		patch.cycle = .Weekly if p.cycle_weekly else .Daily
	}
	if p.sources_edited {
		patch.enabled_set = true
		patch.enabled_mask = p.enabled_mask & configured
	}
	if p.interval_edited {
		iv, iok := parse_u32(panel_interval_text(p))
		if !iok || !valid_refresh_secs(iv) {
			panel_set_refresh_error(p)
			return patch, .None
		}
		patch.refresh_set = true
		patch.refresh_secs = iv
	}
	if p.budget_edited {
		if p.budget_blank || p.budget_len == 0 {
			patch.budget_set = true
			patch.budget_clear = true
		} else {
			cents, ok := parse_budget_cents(panel_budget_text(p))
			if !ok {
				panel_set_error(p, "Budget must be 0.01-999999.99 USD")
				return patch, .None
			}
			patch.budget_set = true
			patch.budget_cents = cents
		}
	}
	if p.sources_edited && patch.enabled_mask & configured == 0 {
		panel_set_error(p, "Enable at least one source")
		return patch, .None
	}
	if e := validate_patch(patch, configured); e != .None {
		panel_set_error(p, "Settings invalid; draft kept")
		return patch, .None
	}
	p.error_len = 0
	return patch, .Apply
}
