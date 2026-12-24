package tray_model

import "core:math"
import uw "../usage_windows"

// Projection: canonical input bank -> one coherent slot (strip, entries,
// text). Everything is written into caller-owned fixed storage.

@(private)
SLOT_ENTRIES :: 64
@(private)
POOL_BYTES :: 32768
@(private)
BANK_STR_BYTES :: 16896
@(private)
BAR_COUNT :: CHART_COUNT - 1
@(private)
BAR1_BYTES :: BAR_W / 2 * BAR_H / 2 * 4
@(private)
BAR2_BYTES :: BAR_W * BAR_H * 4

@(private)
Comp :: enum u8 {
	None,
	Summary,
	Vendor,
	Controls,
}

@(private)
Act :: enum u8 {
	None,
	Dashboard,
	Refresh,
	Settings,
	ClearOverride,
	Login,
	ShowCost,
	CostOnly,
	Pie,
	Ratio,
	Quit,
}

// Per-entry data that is not part of the public `Entry`.
@(private)
Meta :: struct {
	comp:        Comp,
	act:         Act,
	arg:         u8, // chart index for Pie and Ratio
	intent:      Intent,
	rem_present: bool,
	rem_bits:    u64,
}

// A string held in caller storage: static text (`lit`) or a byte range of the
// owning bank/slot buffer. No self-referential slice is ever stored.
@(private)
Text :: struct {
	lit: string,
	off: u32,
	n:   u32,
}

@(private)
CmdText :: struct {
	label, def, path: Text,
}

// Canonical copy of an accepted input. `inp.providers`, `inp.commands` and
// every string are nil here: strings are offsets into `str`; the borrowed form
// is built by `bank_live` at the bank's stable address while a call reads it.
@(private)
Bank :: struct {
	inp:       Input,
	providers: [5]Provider,
	commands:  [5]CommandReport,
	nprov:     int,
	ncmd:      int,
	err:       Text,
	cmd_text:  [5]CmdText,
	str:       [BANK_STR_BYTES]u8,
	used:      int,
	closed:    bool,
}

// Transient borrowed form of a bank.
@(private)
Live :: struct {
	inp:  Input,
	cmds: [5]CommandReport,
}

@(private)
bank_text :: proc(b: ^Bank, t: Text) -> string {
	return string(b.str[t.off:t.off + t.n])
}

@(private)
bank_live :: proc(b: ^Bank, l: ^Live) {
	l^ = {}
	l.inp = b.inp
	l.inp.providers = b.providers[:b.nprov]
	if b.inp.error.present {
		l.inp.error.value = bank_text(b, b.err)
	}
	for i in 0 ..< b.ncmd {
		c := b.commands[i]
		c.label = bank_text(b, b.cmd_text[i].label)
		c.default_command = bank_text(b, b.cmd_text[i].def)
		if c.configured_path.present {
			c.configured_path.value = bank_text(b, b.cmd_text[i].path)
		}
		l.cmds[i] = c
	}
	l.inp.commands = l.cmds[:b.ncmd]
}

@(private)
SEntry :: struct {
	id, label: Text,
	kind:      EntryKind,
	enabled:   bool,
	checked:   bool,
	bar:       i8, // bar plane index, -1 when none
}

@(private)
Slot :: struct {
	key:         StripKey,
	strip_w:     int,
	strip2:      [STRIP_MAX_W * STRIP_H * 4]u8,
	strip1:      [STRIP_MAX_W * STRIP_H]u8,
	bar2:        [BAR_COUNT][BAR2_BYTES]u8,
	bar1:        [BAR_COUNT][BAR1_BYTES]u8,
	pool:        [POOL_BYTES]u8,
	title:       Text,
	tooltip:     Text,
	diag:        Text,
	entries:     [SLOT_ENTRIES]SEntry,
	mat:         [SLOT_ENTRIES]Entry, // rebuilt by view_of at the stable address
	meta:        [SLOT_ENTRIES]Meta,
	n:           int,
	pie_mask:    u32,
	has_error:   bool,
	has_custom:  bool,
	approval:    bool,
	closed:      bool,
}

@(private)
ChartSpec :: struct {
	pie, ratio, label: string,
	bit:               u32,
}

@(private)
CHARTS := [CHART_COUNT]ChartSpec {
	{"pie_budget", "ratio_budget", "Budget", 1 << 0},
	{"pie_claude_5h", "ratio_claude_5h", "Claude 5h", 1 << 1},
	{"pie_claude_weekly", "ratio_claude_weekly", "Claude Weekly", 1 << 2},
	{"pie_codex_5h", "ratio_codex_5h", "Codex 5h", 1 << 4},
	{"pie_codex_weekly", "ratio_codex_weekly", "Codex Weekly", 1 << 5},
	{"pie_gemini_5h", "ratio_gemini_5h", "Gemini 5h", 1 << 7},
	{"pie_gemini_weekly", "ratio_gemini_weekly", "Gemini Weekly", 1 << 8},
	{"pie_kiro_credit", "ratio_kiro_credit", "Kiro Credit", 1 << 9},
	{"pie_muse_5h", "ratio_muse_5h", "Muse 5h", 1 << 10},
	{"pie_muse_weekly", "ratio_muse_weekly", "Muse Weekly", 1 << 11},
	{"pie_claude_credit", "ratio_claude_credit", "Claude Credit", 1 << 12},
	{"pie_codex_credit", "ratio_codex_credit", "Codex Credit", 1 << 13},
}

@(private)
RowSpec :: struct {
	period, label: string,
	chart:         u8,
	kind:          u8, // 0 weekly, 1 five hour, 2 credit
}

@(private)
VendorSpec :: struct {
	key, header: string,
	provider:    ProviderKey,
	nrows:       int,
	rows:        [3]RowSpec,
}

@(private)
VENDORS := [5]VendorSpec {
	{"claude", "Claude Code", .Claude, 3, {{"weekly", "/W", 2, 0}, {"5h", "/5h", 1, 1}, {"credit","Credit",10,2}}},
	{"codex", "Codex", .Codex, 3, {{"weekly", "/W", 4, 0}, {"5h", "/5h", 3, 1}, {"credit","Credit",11,2}}},
	{"gemini", "Gemini", .Gemini, 2, {{"weekly", "/W", 6, 0}, {"5h", "/5h", 5, 1}, {}}},
	{"muse", "Muse", .Muse, 2, {{"weekly", "/W", 9, 0}, {"5h", "/5h", 8, 1}, {}}},
	{"kiro", "Kiro", .Kiro, 1, {{"credit", "Credit", 7, 2}, {}, {}}},
}

// ---------------------------------------------------------------- pool

@(private)
Pool :: struct {
	buf: []u8,
	n:   int,
	ok:  bool,
}

@(private)
pool_bytes :: proc(p: ^Pool, s: string) {
	if !p.ok {
		return
	}
	if p.n + len(s) > len(p.buf) {
		p.ok = false
		return
	}
	copy(p.buf[p.n:], s)
	p.n += len(s)
}

@(private)
pool_u128 :: proc(p: ^Pool, v: u128) {
	if !p.ok {
		return
	}
	r := put_u128(p.buf, p.n, v)
	if r < 0 {
		p.ok = false
		return
	}
	p.n = r
}

@(private)
pool_i64 :: proc(p: ^Pool, v: i64) {
	if v < 0 {
		pool_bytes(p, "-")
		pool_u128(p, u128(-i128(v)))
	} else {
		pool_u128(p, u128(v))
	}
}

@(private)
put_balance :: proc(p: ^Pool, value: f64) {
	if value < 0 || value >= 1e15 {pool_f64(p,value); return}
	cents := u64(value*100+0.5)
	pool_u128(p,u128(cents/100))
	if cents%100 != 0 {
		pool_bytes(p,".")
		if cents%100 < 10 {pool_bytes(p,"0")}
		pool_u128(p,u128(cents%100))
	}
}

@(private)
pool_f64 :: proc(p: ^Pool, x: f64) {
	if !p.ok {
		return
	}
	r := put_f64_round0(p.buf, p.n, x)
	if r < 0 {
		p.ok = false
		return
	}
	p.n = r
}

@(private)
pool_pad2 :: proc(p: ^Pool, v: u64) {
	pool_u128(p, u128(v / 10 % 10))
	pool_u128(p, u128(v % 10))
}

@(private)
pool_str :: proc(p: ^Pool, mark: int) -> Text {
	return Text{off = u32(mark), n = u32(p.n - mark)}
}

@(private)
text_of_lit :: proc(s: string) -> Text {
	return Text{lit = s}
}

@(private)
text_of_text :: proc(t: Text) -> Text {
	return t
}

// Static strings and pool ranges are both accepted by `add_entry`.
@(private)
to_text :: proc {
	text_of_lit,
	text_of_text,
}

@(private)
slot_text :: proc(s: ^Slot, t: Text) -> string {
	if len(t.lit) != 0 {
		return t.lit
	}
	return string(s.pool[t.off:t.off + t.n])
}

// ------------------------------------------------------------- formatting

// Percent label of the vendor rows: clamp to 0..100, round half away, pad the
// digits to three places with U+2007. Missing prints U+2007 U+2012 U+2012.
@(private)
put_aligned_percent :: proc(p: ^Pool, o: OptF64) {
	if !o.present {
		pool_bytes(p, " ‒‒%")
		return
	}
	r := u64(math.round(clamp_f64(o.value, 0, 100)))
	digits := 1
	if r >= 100 {
		digits = 3
	} else if r >= 10 {
		digits = 2
	}
	for _ in digits ..< 3 {
		pool_bytes(p, " ")
	}
	pool_u128(p, u128(r))
	pool_bytes(p, "%")
}

@(private)
put_countdown :: proc(p: ^Pool, secs: i128) {
	kind, major, minor := countdown_parts(secs)
	switch kind {
	case .Now:
		pool_bytes(p, "now")
	case .LessThanMinute:
		pool_bytes(p, "<1m")
	case .Minutes:
		pool_u128(p, u128(major))
		pool_bytes(p, "m")
	case .Hours:
		pool_u128(p, u128(major))
		pool_bytes(p, "h")
		if minor != 0 {
			pool_bytes(p, " ")
			pool_u128(p, u128(minor))
			pool_bytes(p, "m")
		}
	case .Days:
		pool_u128(p, u128(major))
		pool_bytes(p, "d")
		if minor != 0 {
			pool_bytes(p, " ")
			pool_u128(p, u128(minor))
			pool_bytes(p, "h")
		}
	}
}

@(private)
put_reset :: proc(p: ^Pool, s: Stamp, now: uw.Instant, now_off: i32) {
	if !s.present {
		pool_bytes(p, "Reset: -")
		return
	}
	rd, rsod, _ := local_split(s.at, s.offset)
	nd, _, _ := local_split(now, now_off)
	pool_bytes(p, "Reset: ")
	if rd != nd {
		mo, dom := month_day(rd)
		pool_pad2(p, u64(mo))
		pool_bytes(p, "/")
		pool_pad2(p, u64(dom))
		pool_bytes(p, " ")
	}
	pool_pad2(p, u64(rsod / 3600))
	pool_bytes(p, ":")
	pool_pad2(p, u64(rsod % 3600 / 60))
	pool_bytes(p, " (")
	put_countdown(p, seconds_until(s.at, now))
	pool_bytes(p, ")")
}

// "$" then the minus (not on zero) then q.cc from floor cents.
@(private)
put_money :: proc(p: ^Pool, d: uw.Decimal) {
	cents, neg := cents_of(d)
	pool_bytes(p, "$")
	if neg {
		pool_bytes(p, "-")
	}
	pool_u128(p, cents / 100)
	pool_bytes(p, ".")
	pool_pad2(p, u64(cents % 100))
}

@(private)
put_cycle :: proc(p: ^Pool, c: uw.Cycle) {
	switch c.kind {
	case .Hourly:
		pool_bytes(p, "Hourly")
	case .Daily:
		pool_bytes(p, "Daily")
	case .Weekly:
		pool_bytes(p, "Weekly")
	case .Monthly:
		pool_bytes(p, "Monthly")
	case .CustomHours:
		pool_u128(p, u128(c.hours))
		pool_bytes(p, "h")
	}
}

@(private)
provider_name :: proc(k: ProviderKey) -> string {
	switch k {
	case .Claude:
		return "Claude Code"
	case .Codex:
		return "Codex"
	case .Gemini:
		return "Gemini"
	case .Kiro:
		return "Kiro"
	case .Muse:
		return "Muse"
	}
	return ""
}

@(private)
find_provider :: proc(inp: ^Input, k: ProviderKey) -> (^Provider, bool) {
	for i in 0 ..< len(inp.providers) {
		if inp.providers[i].key == k {
			return &inp.providers[i], true
		}
	}
	return nil, false
}

// Used fraction (used/100) of a provider chart, with normalized non-finite.
@(private)
chart_fraction :: proc(inp: ^Input, chart: int) -> (f: f64, ok: bool) {
	pk: ProviderKey
	which := 0 // 0 five hour, 1 weekly, 2 credit
	switch chart {
	case 1:
		pk, which = .Claude, 0
	case 2:
		pk, which = .Claude, 1
	case 3:
		pk, which = .Codex, 0
	case 4:
		pk, which = .Codex, 1
	case 5:
		pk, which = .Gemini, 0
	case 6:
		pk, which = .Gemini, 1
	case 7:
		pk, which = .Kiro, 2
	case 8:
		pk, which = .Muse, 0
	case 9:
		pk, which = .Muse, 1
	case 10: pk, which = .Claude, 2
	case 11: pk, which = .Codex, 2
	case:
		return 0, false
	}
	prov, found := find_provider(inp, pk)
	if !found {
		return 0, false
	}
	used: OptF64
	switch which {
	case 0:
		if prov.five_hour.present {
			used = norm_opt(prov.five_hour.used)
		}
	case 1:
		if prov.weekly.present {
			used = norm_opt(prov.weekly.used)
		}
	case:
		if prov.credits.present && prov.credits.enabled {
			used = norm_opt(prov.credits.used)
		}
	}
	if !used.present {
		return 0, false
	}
	return used.value / 100.0, true
}

@(private)
effective_refresh :: proc(inp: ^Input) -> u32 {
	if inp.override_refresh.present {
		return inp.override_refresh.value
	}
	return max(inp.default_refresh, 1)
}

@(private)
budget_ratio_on :: proc(inp: ^Input) -> bool {
	return inp.ratio_mask & BUDGET_BIT != 0 && !inp.cost_only
}

@(private)
provider_of_command :: proc(id: CommandId) -> (ProviderKey, bool) {
	switch id {
	case .Agy:
		return .Gemini, true
	case .Codex:
		return .Codex, true
	case .Muse:
		return .Muse, true
	case .Kiro:
		return .Kiro, true
	case .Other:
		return .Claude, false
	}
	return .Claude, false
}

@(private)
build_key :: proc(inp: ^Input) -> StripKey {
	key: StripKey
	key.unavailable = !inp.sample.present
	key.warnings = inp.error.present
	for c in inp.commands {
		if c.executable {
			continue
		}
		if pk, ok := provider_of_command(c.id); ok {
			key.cmd[key.ncmd] = u8(pk)
			key.ncmd += 1
		}
	}
	for i in 0 ..< CHART_COUNT {
		bit := CHARTS[i].bit
		pie := inp.pie_mask & bit != 0
		text := budget_ratio_on(inp) if i == 0 else inp.ratio_mask & bit != 0
		if !pie && !text {
			continue
		}
		it := StripItem{chart = u8(i), show_icon = pie || (i != 0 && text)}
		f: f64
		has := false
		if i == 0 {
			it.unset = !inp.budget.present
			it.unknown = inp.budget.present && !inp.sample.present
			if inp.sample.present && inp.budget.present {
				f, has = budget_fraction(inp.sample.spend, inp.budget.value)
			}
		} else {
			f, has = chart_fraction(inp, i)
		}
		if has {
			it.has_frac = true
			it.frac = transmute(u64)f
		}
		if text && !has && (i == 7 || i == 10 || i == 11) {
			_, provider := provider_art(u8(i))
			pr, found := find_provider(inp, ProviderKey(provider))
			if found && pr.credits.present && pr.credits.enabled && norm_opt(pr.credits.balance).present {
				p := Pool{buf = it.label[:21], ok = true}
				put_balance(&p, pr.credits.balance.value)
				if p.ok {it.has_label = true; it.label_len = u8(p.n)}
			}
		}
		if text && has {
			p := Pool{buf = it.label[:], ok = true}
			pool_i64(&p, ratio_percent(f))
			pool_bytes(&p, "%")
			if p.ok {
				it.has_label = true
				it.label_len = u8(p.n)
			}
		}
		key.items[key.n] = it
		key.n += 1
	}
	return key
}

// ---------------------------------------------------------------- builder

@(private)
Builder :: struct {
	s:    ^Slot,
	prev: ^Slot, // published slot whose identical bar/strip pixels may be reused
	p:    Pool,
	ok:   bool,
}

@(private)
add_entry :: proc(b: ^Builder, id: $I, label: $L, kind: EntryKind, enabled, checked: bool, meta: Meta) -> int {
	if !b.ok || b.s.n >= SLOT_ENTRIES {
		b.ok = false
		return -1
	}
	i := b.s.n
	b.s.entries[i] = SEntry {
		id      = to_text(id),
		kind    = kind,
		label   = to_text(label),
		enabled = enabled && !b.s.closed,
		checked = checked,
		bar     = -1,
	}
	m := meta
	if !(enabled && !b.s.closed) {
		m.intent = Intent{}
	}
	b.s.meta[i] = m
	b.s.n += 1
	return i
}

// id = parts joined, stored in the pool.
@(private)
pool_id :: proc(b: ^Builder, parts: ..string) -> Text {
	mark := b.p.n
	for s in parts {
		pool_bytes(&b.p, s)
	}
	return pool_str(&b.p, mark)
}

@(private)
set_bar :: proc(b: ^Builder, idx, bar: int, has: bool, rem: f64) {
	if idx < 0 {
		return
	}
	s := b.s
	// Reuse the published slot's identical bar: the pixels are a pure function
	// of (has, rem) and `rem` is compared by exact IEEE bits.
	if p := b.prev; p != nil {
		for i in 0 ..< p.n {
			pm := p.meta[i]
			pb := int(p.entries[i].bar)
			if pb >= 0 && pm.comp == .Vendor && pm.rem_present == has && (!has || pm.rem_bits == transmute(u64)rem) {
				s.bar2[bar] = p.bar2[pb]
				s.bar1[bar] = p.bar1[pb]
				s.entries[idx].bar = i8(bar)
				return
			}
		}
	}
	render_usage_bar(has, rem, s.bar2[bar][:], s.bar1[bar][:])
	s.entries[idx].bar = i8(bar)
}

// Renders the bank into `slot`. `planes` is caller scratch of PLANES_BYTES.
@(private)
render :: proc(bk: ^Bank, slot: ^Slot, prev: ^Slot, planes: []u8) -> Error {
	live: Live
	bank_live(bk, &live)
	inp := &live.inp
	slot.n = 0
	slot.closed = bk.closed
	slot.key = build_key(inp)
	b := Builder {
		s  = slot,
		prev = prev,
		p  = Pool{buf = slot.pool[:], ok = true},
		ok = true,
	}

	// Title.
	mark := b.p.n
	if inp.show_cost {
		pool_bytes(&b.p, "$")
		if !inp.sample.present {
			pool_bytes(&b.p, "!" if inp.error.present else "—")
		} else {
			q, neg := title_amount(inp.sample.spend)
			if neg {
				pool_bytes(&b.p, "-")
			}
			pool_u128(&b.p, q)
			if inp.error.present {
				pool_bytes(&b.p, " !")
			}
		}
	}
	if inp.refreshing {
		if b.p.n > mark { pool_bytes(&b.p, " ") }
		pool_bytes(&b.p, "↻")
	}
	slot.title = pool_str(&b.p, mark)

	// Tooltip.
	mark = b.p.n
	first := true
	if inp.error.present {
		pool_bytes(&b.p, "Warning: ")
		pool_bytes(&b.p, inp.error.value)
		first = false
	}
	for c in inp.commands {
		if c.executable {
			continue
		}
		if !first {
			pool_bytes(&b.p, "\n")
		}
		first = false
		pool_bytes(&b.p, "Warning: ")
		pool_bytes(&b.p, c.label)
		pool_bytes(&b.p, " (")
		if c.configured_path.present {
			pool_bytes(&b.p, "cannot execute '")
			pool_bytes(&b.p, c.configured_path.value)
			pool_bytes(&b.p, "'")
		} else {
			pool_bytes(&b.p, "'")
			pool_bytes(&b.p, c.default_command)
			pool_bytes(&b.p, "' not found in $PATH")
		}
		pool_bytes(&b.p, ")")
	}
	slot.tooltip = pool_str(&b.p, mark)

	// Diagnostics.
	mark = b.p.n
	first = true
	for pr in inp.providers {
		for w in 0 ..< 2 {
			win := pr.five_hour if w == 0 else pr.weekly
			if !win.present {
				continue
			}
			used := norm_opt(win.used)
			if !used.present {
				continue
			}
			if !first {
				pool_bytes(&b.p, "\n")
			}
			first = false
			pool_bytes(&b.p, provider_name(pr.key))
			pool_bytes(&b.p, " 5h: " if w == 0 else " weekly: ")
			pool_f64(&b.p, used.value)
			pool_bytes(&b.p, "%")
		}
	}
	slot.diag = pool_str(&b.p, mark)

	slot.pie_mask = inp.pie_mask
	slot.has_error = inp.error.present
	slot.has_custom = inp.override_refresh.present
	slot.approval = inp.approval_required

	// Command rows.
	add_entry(&b, "open_dashboard", "Dashboard", .Command, true, false, Meta{comp = .Controls, act = .Dashboard, intent = Intent{kind = Intent_Kind.OpenDashboard}})
	add_entry(&b, "refresh", "Refreshing…" if inp.refreshing else "Refresh", .Command, !inp.refreshing, false, Meta{comp = .Controls, act = .Refresh, intent = Intent{kind = .Refresh}})
	add_entry(&b, "open_settings", "Settings...", .Command, true, false, Meta{comp = .Controls, act = .Settings, intent = Intent{kind = .OpenSettings}})
	add_entry(&b, "sep_top", "", .Separator, false, false, Meta{})

	// Budget summary.
	mark = b.p.n
	put_cycle(&b.p, inp.cycle)
	if !inp.sample.present {
		pool_bytes(&b.p, " usage unavailable")
	} else {
		pool_bytes(&b.p, " spent ")
		put_money(&b.p, inp.sample.spend)
		if inp.budget.present {
			pool_bytes(&b.p, " / ")
			put_money(&b.p, inp.budget.value)
		} else {
			pool_bytes(&b.p, " (no budget set)")
		}
	}
	add_entry(&b, "budget_summary", pool_str(&b.p, mark), .Text, false, false, Meta{comp = .Summary})

	// Vendor sections.
	bar := 0
	for v in VENDORS {
		any_row := false
		for r in 0 ..< v.nrows {
			if inp.menu_mask & CHARTS[v.rows[r].chart].bit != 0 {
				any_row = true
			}
		}
		if !any_row {
			continue
		}
		prov, found := find_provider(inp, v.provider)
		add_entry(&b, pool_id(&b, "sep_", v.key), "", .Separator, false, false, Meta{})
		mark = b.p.n
		pool_bytes(&b.p, v.header)
		if inp.response_present {
			if !found {
				pool_bytes(&b.p, " — Unavailable")
			} else {
				switch prov.status {
				case .Ok:
				case .Stale:
					pool_bytes(&b.p, " — Stale")
				case .Unauthorized:
					pool_bytes(&b.p, " — Unauthorized")
				case .Unavailable:
					pool_bytes(&b.p, " — Unavailable")
				}
			}
		}
		hdr := pool_str(&b.p, mark)
		add_entry(&b, pool_id(&b, "vendor_hdr_", v.key), hdr, .Text, false, false, Meta{comp = .Vendor})
		for r in 0 ..< v.nrows {
			row := v.rows[r]
			if inp.menu_mask & CHARTS[row.chart].bit == 0 {
				continue
			}
			rem: OptF64
			reset: Stamp
			mark = b.p.n
			switch row.kind {
			case 0, 1:
				if found {
					win := prov.weekly if row.kind == 0 else prov.five_hour
					if win.present {
						rem = norm_opt(win.remaining)
						reset = win.reset
					}
				}
				put_aligned_percent(&b.p, rem)
				pool_bytes(&b.p, " ")
				pool_bytes(&b.p, row.label)
			case:
				cr := prov.credits if found else Credits{}
				if cr.present && cr.enabled {
					reset = cr.reset
					used := norm_opt(cr.used)
					bal := norm_opt(cr.balance)
					if used.present {
						rem = OptF64{true, clamp_f64(100.0 - used.value, 0, 100)}
						put_aligned_percent(&b.p, rem)
					} else if bal.present {
						put_balance(&b.p, bal.value)
					} else {
						put_aligned_percent(&b.p, OptF64{})
					}
				} else {
					put_aligned_percent(&b.p, OptF64{})
				}
				pool_bytes(&b.p, " Credit")
			}
			gl := pool_str(&b.p, mark)
			gid := pool_id(&b, "vendor_gauge_", v.key, "_", row.period)
			gi := add_entry(&b, gid, gl, .Gauge, false, false, Meta{comp = .Vendor, rem_present = rem.present, rem_bits = transmute(u64)rem.value})
			set_bar(&b, gi, bar, rem.present, rem.value)
			bar += 1
			// Extra credit rows are compact. Their controls live in Settings.
			if row.chart >= 10 {continue}
			mark = b.p.n
			put_reset(&b.p, reset, inp.now, inp.now_offset)
			rl := pool_str(&b.p, mark)
			add_entry(&b, pool_id(&b, "vendor_reset_", v.key, "_", row.period), rl, .Text, false, false, Meta{comp = .Vendor})
		}
	}

	// Options.
	add_entry(&b, "sep_options", "", .Separator, false, false, Meta{})
	mark = b.p.n
	pool_bytes(&b.p, "Every ")
	pool_u128(&b.p, u128(effective_refresh(inp)))
	pool_bytes(&b.p, " seconds")
	add_entry(&b, "refresh_interval", pool_str(&b.p, mark), .Text, false, false, Meta{comp = .Controls})
	has_ov := inp.override_refresh.present
	add_entry(&b, "use_default_refresh", "Use default refresh interval", .Check, has_ov, !has_ov, Meta{comp = .Controls, act = .ClearOverride, intent = Intent{kind = .ClearRefreshOverride}})
	add_entry(&b, "launch_at_login", "Launch at login", .Check, !inp.approval_required, inp.login_enabled, Meta{comp = .Controls, act = .Login, intent = Intent{kind = .SetLaunchAtLogin, flag = !inp.login_enabled}})
	if inp.approval_required {
		add_entry(&b, "launch_approval", "Approval required", .Text, false, false, Meta{comp = .Controls})
	}
	add_entry(&b, "show_cost", "Show cost", .Check, true, inp.show_cost, Meta{comp = .Controls, act = .ShowCost, intent = Intent{kind = .SetShowCost, flag = !inp.show_cost}})
	bon := budget_ratio_on(inp)
	coupled := Intent {
		kind = .SetBudgetDisplay,
		flag = bon,
		mask = bit_toggle_budget(inp.ratio_mask, bon),
	}
	add_entry(&b, "cost_only", "Hide budget percentage", .Check, true, !bon, Meta{comp = .Controls, act = .CostOnly, intent = coupled})
	checked_pies := 0
	for c in CHARTS {
		if inp.pie_mask & c.bit != 0 {
			checked_pies += 1
		}
	}
	for c, i in CHARTS[:10] {
		on := inp.pie_mask & c.bit != 0
		add_entry(&b, c.pie, c.label, .Check, !(on && checked_pies <= 1), on, Meta{comp = .Controls, act = .Pie, arg = u8(i), intent = Intent{kind = .SetPieMask, mask = inp.pie_mask ~ c.bit}})
	}
	for c, i in CHARTS[:10] {
		mark = b.p.n
		pool_bytes(&b.p, c.label)
		pool_bytes(&b.p, " %")
		lbl := pool_str(&b.p, mark)
		if i == 0 {
			add_entry(&b, c.ratio, lbl, .Check, true, bon, Meta{comp = .Controls, act = .Ratio, arg = 0, intent = coupled})
		} else {
			on := inp.ratio_mask & c.bit != 0
			add_entry(&b, c.ratio, lbl, .Check, true, on, Meta{comp = .Controls, act = .Ratio, arg = u8(i), intent = Intent{kind = .SetRatioMask, mask = inp.ratio_mask ~ c.bit}})
		}
	}
	add_entry(&b, "sep_bottom", "", .Separator, false, false, Meta{})
	add_entry(&b, "quit", "Quit", .Command, true, false, Meta{comp = .Controls, act = .Quit, intent = Intent{kind = .Quit}})

	if !b.p.ok || !b.ok {
		return .CapacityExceeded
	}

	// Strip.
	if prev != nil && prev.key == slot.key {
		slot.strip_w = prev.strip_w
		copy(slot.strip2[:prev.strip_w * STRIP_H * 4], prev.strip2[:prev.strip_w * STRIP_H * 4])
		copy(slot.strip1[:prev.strip_w * STRIP_H], prev.strip1[:prev.strip_w * STRIP_H])
		return .None
	}
	slot.strip_w = render_strip(&slot.key, planes, slot.strip2[:], slot.strip1[:])
	return .None
}

// The ratio mask after a Budget click: membership becomes !B.
@(private)
bit_toggle_budget :: proc(mask: u32, bon: bool) -> u32 {
	if bon {
		return mask &~ BUDGET_BIT
	}
	return mask | BUDGET_BIT
}

@(private)
view_of :: proc(s: ^Slot, instance, generation: u64) -> View {
	for i in 0 ..< s.n {
		e := s.entries[i]
		out := Entry {
			id      = slot_text(s, e.id),
			kind    = e.kind,
			label   = slot_text(s, e.label),
			enabled = e.enabled,
			checked = e.checked,
		}
		if e.bar >= 0 {
			out.image = Image {
				w1      = BAR_W / 2,
				h1      = BAR_H / 2,
				w2      = BAR_W,
				h2      = BAR_H,
				stride1 = BAR_W / 2 * 4,
				stride2 = BAR_W * 4,
				px1     = s.bar1[e.bar][:],
				px2     = s.bar2[e.bar][:],
			}
		}
		s.mat[i] = out
	}
	v := View {
		instance    = instance,
		generation  = generation,
		pie_mask    = s.pie_mask,
		title       = slot_text(s, s.title),
		tooltip     = slot_text(s, s.tooltip),
		diagnostics = slot_text(s, s.diag),
		entries     = s.mat[:s.n],
		closed      = s.closed,
	}
	if s.strip_w > 0 {
		w := s.strip_w
		v.strip = Image {
			w1       = u32(w / 2),
			h1       = u32(STRIP_H / 2),
			w2       = u32(w),
			h2       = u32(STRIP_H),
			stride1  = u32(w / 2 * 4),
			stride2  = u32(w * 4),
			px1      = s.strip1[:w / 2 * (STRIP_H / 2) * 4],
			px2      = s.strip2[:w * STRIP_H * 4],
			template = true,
		}
	}
	return v
}
