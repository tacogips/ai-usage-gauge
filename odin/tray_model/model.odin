package tray_model

import "core:mem"
import "core:unicode/utf8"
import uw "../usage_windows"

SCRATCH_BYTES :: 65536
SCRATCH_ALIGN :: 16

Lifecycle :: enum u8 {
	Zero, // zeroed storage, not initialized
	Init, // initialized, nothing published
	Published,
	Closed, // quit accepted; the final generation stays readable
}

// Caller-owned. About 2 MiB: allocate it on the heap, not the stack, and
// pass zeroed storage to `init`. Banks and slots hold offsets and lengths
// only; borrowed strings and slices are formed by `view` at the Model's
// current address, so a moved Model is valid again after the next `view`.
Model :: struct {
	defer_display: bool,
	instance:   u64,
	generation: u64,
	state:      Lifecycle,
	bank:       u8, // active canonical bank
	slot:       u8, // active projection slot
	banks:      [2]Bank,
	slots:      [2]Slot,
}

init :: proc(m: ^Model, instance: u64) -> Error {
	if m == nil {
		return .Uninitialized
	}
	if instance == 0 {
		return .InvalidInstance
	}
	if m.state != .Zero || m.instance != 0 {
		return .AlreadyInitialized
	}
	system_art_init()
	m.instance = instance
	m.state = .Init
	return .None
}

// Idempotent. Ends every borrow, clears all storage, emits nothing.
invalidate :: proc(m: ^Model) {
	if m == nil {
		return
	}
	mem.zero(m, size_of(Model))
}

view :: proc(m: ^Model) -> (View, Error) {
	if m == nil {
		return View{}, .Uninitialized
	}
	switch m.state {
	case .Zero:
		return View{}, .Uninitialized
	case .Init:
		return View{}, .Unpublished
	case .Published, .Closed:
		return view_of(&m.slots[m.slot], m.instance, m.generation), .None
	}
	return View{}, .Uninitialized
}

// ---------------------------------------------------------------- ranges

@(private)
Span :: struct {
	lo, hi: uintptr,
}

@(private)
span_of :: proc(p: rawptr, n: int) -> (s: Span, ok: bool) {
	if n < 0 {
		return {}, false
	}
	if n == 0 {
		return {}, true
	}
	if p == nil {
		return {}, false
	}
	lo := uintptr(p)
	hi := lo + uintptr(n)
	if hi < lo {
		return {}, false
	}
	return Span{lo, hi}, true
}

@(private)
span_overlap :: proc(a, b: Span) -> bool {
	if a.lo == a.hi || b.lo == b.hi {
		return false
	}
	return a.lo < b.hi && b.lo < a.hi
}

// All live byte ranges an input refers to.
@(private)
MAX_SPANS :: 2 + 1 + 1 + 1 + 5 * 3 + 5
@(private)
input_spans :: proc(inp: ^Input, out: ^[MAX_SPANS]Span) -> (n: int, ok: bool) {
	add :: proc(acc: ^[MAX_SPANS]Span, cnt: ^int, p: rawptr, len_: int) -> bool {
		s, good := span_of(p, len_)
		if !good {
			return false
		}
		acc[cnt^] = s
		cnt^ += 1
		return true
	}
	add(out, &n, inp, size_of(Input)) or_return
	add(out, &n, raw_data(inp.providers), len(inp.providers) * size_of(Provider)) or_return
	add(out, &n, raw_data(inp.commands), len(inp.commands) * size_of(CommandReport)) or_return
	if inp.error.present {
		add(out, &n, raw_data(inp.error.value), len(inp.error.value)) or_return
	}
	if len(inp.commands) <= 5 {
		for c in inp.commands {
			add(out, &n, raw_data(c.label), len(c.label)) or_return
			add(out, &n, raw_data(c.default_command), len(c.default_command)) or_return
			if c.configured_path.present {
				add(out, &n, raw_data(c.configured_path.value), len(c.configured_path.value)) or_return
			}
		}
	}
	return n, true
}

@(private)
check_scratch :: proc(m: ^Model, scratch: []u8) -> Error {
	if len(scratch) < SCRATCH_BYTES || raw_data(scratch) == nil || uintptr(raw_data(scratch)) % SCRATCH_ALIGN != 0 {
		return .InvalidScratch
	}
	ss, ok := span_of(raw_data(scratch), len(scratch))
	if !ok {
		return .InvalidScratch
	}
	ms, mok := span_of(m, size_of(Model))
	if !mok || span_overlap(ss, ms) {
		return .InvalidScratch
	}
	return .None
}

@(private)
check_input_ranges :: proc(m: ^Model, inp: ^Input, scratch: []u8) -> Error {
	if len(inp.providers) > 5 || len(inp.commands) > 5 {
		return .InvalidInput
	}
	spans: [MAX_SPANS]Span
	n, ok := input_spans(inp, &spans)
	if !ok {
		return .InvalidInput
	}
	ss, _ := span_of(raw_data(scratch), len(scratch))
	ms, _ := span_of(m, size_of(Model))
	for i in 0 ..< n {
		if span_overlap(spans[i], ss) {
			return .InvalidScratch
		}
		if span_overlap(spans[i], ms) {
			return .InvalidInput
		}
	}
	return .None
}

// ------------------------------------------------------------- validation

@(private)
valid_text :: proc(s: string, max_len: int, nonempty: bool) -> bool {
	if len(s) > max_len || (nonempty && len(s) == 0) {
		return false
	}
	if !utf8.valid_string(s) {
		return false
	}
	for c in transmute([]u8)s {
		if c == 0 {
			return false
		}
	}
	return true
}

@(private)
valid_window :: proc(w: Window) -> bool {
	return !w.present || stamp_valid(w.reset)
}

@(private)
valid_input :: proc(inp: ^Input) -> bool {
	if !system_input_valid(inp.system) {return false}
	if inp.sample.present && !uw.decimal_valid(inp.sample.spend) {
		return false
	}
	if inp.budget.present {
		b := inp.budget.value
		if !uw.decimal_valid(b) || (b.neg && b.mag != 0) {
			return false
		}
	}
	switch inp.cycle.kind {
	case .CustomHours:
		if inp.cycle.hours == 0 {
			return false
		}
	case .Hourly, .Daily, .Weekly, .Monthly:
		if inp.cycle.hours != 0 {
			return false
		}
	case:
		return false
	}
	if !inp.response_present && len(inp.providers) != 0 {
		return false
	}
	seen: [5]bool
	for p in inp.providers {
		if int(p.key) > int(ProviderKey.Muse) || int(p.status) > int(Status.Unavailable) {
			return false
		}
		if seen[int(p.key)] {
			return false
		}
		seen[int(p.key)] = true
		if !valid_window(p.five_hour) || !valid_window(p.weekly) {
			return false
		}
		if p.credits.present && !stamp_valid(p.credits.reset) {
			return false
		}
	}
	if inp.error.present && !valid_text(inp.error.value, 4096, false) {
		return false
	}
	seen_cmd: [5]bool
	for c in inp.commands {
		if int(c.id) > int(CommandId.Other) || seen_cmd[int(c.id)] {
			return false
		}
		seen_cmd[int(c.id)] = true
		if !valid_text(c.label, 256, true) || !valid_text(c.default_command, 256, true) {
			return false
		}
		if c.configured_path.present && !valid_text(c.configured_path.value, 2048, true) {
			return false
		}
	}
	if !uw.instant_valid(inp.now) || inp.now_offset < -MAX_OFFSET || inp.now_offset > MAX_OFFSET || !local_day_ok(inp.now, inp.now_offset) {
		return false
	}
	if (inp.pie_mask | inp.ratio_mask | inp.menu_mask) &~ CHART_VALID_MASK != 0 {
		return false
	}
	if inp.override_refresh.present && inp.override_refresh.value == 0 {
		return false
	}
	if inp.login_enabled && inp.approval_required {
		return false
	}
	return true
}

// ------------------------------------------------------------------ banks

@(private)
bank_str :: proc(b: ^Bank, s: string) -> (Text, bool) {
	if b.used + len(s) > BANK_STR_BYTES {
		return Text{}, false
	}
	start := b.used
	copy(b.str[start:], s)
	b.used += len(s)
	return Text{off = u32(start), n = u32(len(s))}, true
}

// Deep copy of a validated input with normalized masks. Never aliases `src`;
// the bank keeps offsets and lengths only (no slice or string pointer).
@(private)
bank_store :: proc(b: ^Bank, src: ^Input) -> bool {
	mem.zero(b, size_of(Bank))
	b.inp = src^
	// Absent options carry no payload and no caller pointer.
	b.inp.providers = nil
	b.inp.commands = nil
	b.inp.error = uw.OptString{present = src.error.present}
	n := copy(b.providers[:], src.providers)
	b.nprov = n
	for i in 0 ..< n {
		p := &b.providers[i]
		if !p.five_hour.present {
			p.five_hour = Window{}
		}
		if !p.weekly.present {
			p.weekly = Window{}
		}
		if !p.credits.present {
			p.credits = Credits{}
		}
		if !p.five_hour.reset.present {
			p.five_hour.reset = Stamp{}
		}
		if !p.weekly.reset.present {
			p.weekly.reset = Stamp{}
		}
		if !p.credits.reset.present {
			p.credits.reset = Stamp{}
		}
	}
	nc := copy(b.commands[:], src.commands)
	b.ncmd = nc
	ok: bool
	if src.error.present {
		b.err, ok = bank_str(b, src.error.value)
		if !ok {
			return false
		}
	}
	for i in 0 ..< nc {
		c := &b.commands[i]
		ct := &b.cmd_text[i]
		ct.label, ok = bank_str(b, c.label)
		if !ok {
			return false
		}
		ct.def, ok = bank_str(b, c.default_command)
		if !ok {
			return false
		}
		if c.configured_path.present {
			ct.path, ok = bank_str(b, c.configured_path.value)
			if !ok {
				return false
			}
		}
		c.label = ""
		c.default_command = ""
		c.configured_path = uw.OptString{present = c.configured_path.present}
	}
	// Normalize: strip legacy bits; an empty pie becomes Budget.
	pie := src.pie_mask &~ CHART_LEGACY_MASK
	if pie == 0 {
		pie = BUDGET_BIT
	}
	b.inp.pie_mask = pie
	b.inp.ratio_mask = src.ratio_mask &~ CHART_LEGACY_MASK
	b.inp.menu_mask = src.menu_mask &~ (CHART_LEGACY_MASK | BUDGET_BIT)
	// Absent options carry no payload.
	if !b.inp.budget.present {
		b.inp.budget = OptDecimal{}
	}
	if !b.inp.sample.present {
		b.inp.sample = Sample{}
	}
	if !b.inp.override_refresh.present {
		b.inp.override_refresh = OptU32{}
	}
	return true
}

// ------------------------------------------------------------------- diff

@(private)
meta_equal :: proc(a, b: ^Slot, i, j: int) -> bool {
	ea, eb := a.entries[i], b.entries[j]
	if slot_text(a, ea.id) != slot_text(b, eb.id) || ea.kind != eb.kind || slot_text(a, ea.label) != slot_text(b, eb.label) || ea.enabled != eb.enabled || ea.checked != eb.checked {
		return false
	}
	ma, mb := a.meta[i], b.meta[j]
	return ma.intent == mb.intent && ma.rem_present == mb.rem_present && ma.rem_bits == mb.rem_bits
}

@(private)
comp_equal :: proc(a, b: ^Slot, c: Comp) -> bool {
	i, j := 0, 0
	for {
		for i < a.n && a.meta[i].comp != c {
			i += 1
		}
		for j < b.n && b.meta[j].comp != c {
			j += 1
		}
		if i >= a.n || j >= b.n {
			return i >= a.n && j >= b.n
		}
		if !meta_equal(a, b, i, j) {
			return false
		}
		i += 1
		j += 1
	}
}

@(private)
structure_equal :: proc(a, b: ^Slot) -> bool {
	if a.n != b.n || a.pie_mask != b.pie_mask || a.has_error != b.has_error || a.has_custom != b.has_custom || a.approval != b.approval {
		return false
	}
	for i in 0 ..< a.n {
		if slot_text(a, a.entries[i].id) != slot_text(b, b.entries[i].id) || a.entries[i].kind != b.entries[i].kind {
			return false
		}
	}
	return true
}

@(private)
slot_diff :: proc(a, b: ^Slot) -> Changes {
	c: Changes
	if slot_text(a, a.title) != slot_text(b, b.title) {
		c += {.Title}
	}
	if slot_text(a, a.tooltip) != slot_text(b, b.tooltip) {
		c += {.Tooltip}
	}
	if a.key != b.key {
		c += {.StripKey}
	}
	if !comp_equal(a, b, .Summary) {
		c += {.BudgetSummary}
	}
	if !comp_equal(a, b, .Vendor) {
		c += {.VendorRows}
	}
	if !comp_equal(a, b, .Controls) || a.closed != b.closed {
		c += {.Controls}
	}
	if slot_text(a, a.diag) != slot_text(b, b.diag) {
		c += {.Diagnostics}
	}
	if !structure_equal(a, b) {
		c += {.Structure}
	}
	return c
}

@(private)
ALL_CHANGES :: Changes{.Title, .Tooltip, .StripKey, .BudgetSummary, .VendorRows, .Controls, .Diagnostics, .Structure}

// ---------------------------------------------------------------- commit

// Renders bank `ib` into the inactive slot and publishes it when anything
// changed or a dashboard focus was requested. On failure publication is untouched.
@(private)
commit :: proc(m: ^Model, ib: u8, scratch: []u8, dashboard_focus: bool) -> (Error, Changes) {
	first := m.state == .Init
	is := u8(0) if first else 1 - m.slot
	prev: ^Slot = nil if first else &m.slots[m.slot]
	if e := render(&m.banks[ib], &m.slots[is], prev, scratch[:PLANES_BYTES]); e != .None {
		return e, {}
	}
	changes := ALL_CHANGES if first else slot_diff(&m.slots[m.slot], &m.slots[is])
	if !first && (dashboard_focus || m.banks[m.bank].inp.dashboard_open != m.banks[ib].inp.dashboard_open) {
		changes += {.Controls}
	}
	if changes == {} {
		m.bank = ib // hidden inputs may differ; the projection did not
		return .None, {}
	}
	if m.generation == max(u64) {
		return .GenerationExhausted, {}
	}
	m.generation += 1
	m.slot = is
	m.bank = ib
	m.state = .Closed if m.banks[ib].closed else .Published
	return .None, changes
}

update :: proc(m: ^Model, inp: ^Input, scratch: []u8) -> (Error, Changes) {
	if m == nil {
		return .Uninitialized, {}
	}
	switch m.state {
	case .Zero:
		return .Uninitialized, {}
	case .Closed:
		return .Closed, {}
	case .Init, .Published:
	}
	if e := check_scratch(m, scratch); e != .None {
		return e, {}
	}
	if inp == nil {
		return .InvalidInput, {}
	}
	if e := check_input_ranges(m, inp, scratch); e != .None {
		return e, {}
	}
	if !valid_input(inp) {
		return .InvalidInput, {}
	}
	ib := u8(0) if m.state == .Init else 1 - m.bank
	if !bank_store(&m.banks[ib], inp) {
		return .CapacityExceeded, {}
	}
	return commit(m, ib, scratch, false)
}

@(private)
find_entry :: proc(s: ^Slot, id: string) -> int {
	for i in 0 ..< s.n {
		if slot_text(s, s.entries[i].id) == id {
			return i
		}
	}
	return -1
}

// Applies an enabled action to the staged bank. `ok` is false only when the
// action has no mutation (the host performs it and reports back).
@(private)
apply_action :: proc(b: ^Bank, meta: Meta) -> (delta: bool) {
	inp := &b.inp
	switch meta.act {
	case .None, .Refresh, .Settings, .Login:
		return false
	case .Dashboard:
		inp.dashboard_open = true
	case .ClearOverride:
		inp.override_refresh = OptU32{}
	case .ShowCost:
		inp.show_cost = !inp.show_cost
	case .CostOnly:
		bon := budget_ratio_on(inp)
		inp.ratio_mask = bit_toggle_budget(inp.ratio_mask, bon)
		inp.cost_only = bon
	case .Pie:
		inp.pie_mask ~= CHARTS[meta.arg].bit
	case .Ratio:
		if meta.arg == 0 {
			bon := budget_ratio_on(inp)
			inp.ratio_mask = bit_toggle_budget(inp.ratio_mask, bon)
			inp.cost_only = bon
		} else {
			inp.ratio_mask ~= CHARTS[meta.arg].bit
		}
	case .Quit:
		b.closed = true
	}
	return true
}

activate :: proc(m: ^Model, instance, generation: u64, id: string, scratch: []u8) -> (Error, Changes, Intent) {
	if m == nil {
		return .Uninitialized, {}, {}
	}
	switch m.state {
	case .Zero:
		return .Uninitialized, {}, {}
	case .Init:
		return .Unpublished, {}, {}
	case .Closed:
		return .Closed, {}, {}
	case .Published:
	}
	if e := check_scratch(m, scratch); e != .None {
		return e, {}, {}
	}
	if ids, ok := span_of(raw_data(id), len(id)); !ok {
		return .InvalidInput, {}, {}
	} else {
		ss, _ := span_of(raw_data(scratch), len(scratch))
		if span_overlap(ids, ss) {
			return .InvalidScratch, {}, {}
		}
	}
	if instance != m.instance {
		return .ForeignInstance, {}, {}
	}
	if generation != m.generation {
		return .StaleGeneration, {}, {}
	}
	s := &m.slots[m.slot]
	i := find_entry(s, id)
	if i < 0 {
		return .UnknownAction, {}, {}
	}
	if !s.entries[i].enabled || s.meta[i].act == .None {
		return .DisabledAction, {}, {}
	}
	meta := s.meta[i]
	if m.defer_display && (meta.act == .Pie || meta.act == .Ratio || meta.act == .CostOnly) {
		intent := meta.intent
		intent.deferred_display = true
		inp := &m.banks[m.bank].inp
		intent.origin_cost_only = inp.cost_only
		if meta.act == .Pie {
			intent.origin_mask = inp.pie_mask
			intent.chart_bit = CHARTS[meta.arg].bit
		} else {
			intent.origin_mask = inp.ratio_mask
			if meta.act == .Ratio {intent.chart_bit = CHARTS[meta.arg].bit}
		}
		return .None, {}, intent
	}
	// Zero-delta actions stage and publish nothing.
	switch meta.act {
	case .None, .Refresh, .Settings, .Login:
		return .None, {}, meta.intent
	case .Dashboard, .ClearOverride, .ShowCost, .CostOnly, .Pie, .Ratio, .Quit:
	}
	// Stage a copy of the active bank with the optimistic mutation.
	ib := 1 - m.bank
	if meta.act == .Dashboard || meta.act == .ClearOverride || meta.act == .ShowCost || meta.act == .CostOnly || meta.act == .Pie || meta.act == .Ratio || meta.act == .Quit {
		if m.generation == max(u64) {
			return .GenerationExhausted, {}, {}
		}
	}
	// Bank owns all payload bytes and stores offsets, so staging an accepted
	// snapshot requires no transient slices into a stack-local Live.
	m.banks[ib] = m.banks[m.bank]
	mutates := apply_action(&m.banks[ib], meta)
	if !mutates {
		return .None, {}, meta.intent
	}
	e, changes := commit(m, ib, scratch, meta.act == .Dashboard)
	if e != .None {
		return e, {}, {}
	}
	return .None, changes, meta.intent
}

set_defer_display :: proc(m: ^Model, enabled: bool) {
	if m != nil {m.defer_display = enabled}
}
