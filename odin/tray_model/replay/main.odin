package main

// ITF replay of odin/tray_model/model/tray_model.qnt against the real Odin
// transitions `init`, `update` and `activate`.
//
//   replay <trace.itf.json>...
//
// Contract with the model:
//   * Only the decoded action inputs (`last.tag`, a, b, c, s, u) are applied to
//     production code. The expected `res`, `chg`, `it`, `obs`, `life`, `gen`,
//     `pie` and `instance` are never used to compute actual results; they are
//     only compared.
//   * Abstract generation g corresponds to real generation (max(u64) - MAX_GEN) + g,
//     so the model's bound MAX_GEN is exactly the real exhaustion point. The
//     driver installs that base once, right after a successful `init`, while
//     the model is still unpublished.
//   * Abstract chart ids 0..11 map independently to the public chart bits.
//   * An empty requested pie set means "no bits", which Odin normalizes to Budget.
//   * Every modelled observable is read back through the public `view` after
//     each step: entry count, enabled and checked flags, title, header, gauge and
//     reset text decisions, closed state. Dirty bits and the value intent come
//     from the actual return values of the step.
// Exit status: 0 only when every state of every trace matched and at least one
// observable was compared. A mismatch, unreadable trace, decode failure, leak
// or bad free exits nonzero.

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import tm ".."
import uw "../../usage_windows"

MAX_GEN :: u64(5)
BASE :: max(u64) - MAX_GEN
NOW_BASE :: i64(1_700_000_000)
g_instance: u64
g_compares: int
CHART_IDS :: 12
MENU_CHART_COUNT :: 10
MENU_CHART_MASK :: u32((1 << MENU_CHART_COUNT) - 1)
CREDIT_CHART_A :: 7
CREDIT_CHART_B :: 10
CREDIT_CHART_C :: 11

// Independent oracle table of vendor rows, in published order.
Vendor_Row :: struct {
	gauge_id:  string,
	reset_id:  string,
	chart:     int,
	is_credit: bool,
}
VENDOR_ROWS := [11]Vendor_Row {
	{"vendor_gauge_claude_weekly", "vendor_reset_claude_weekly", 2, false},
	{"vendor_gauge_claude_5h", "vendor_reset_claude_5h", 1, false},
	{"vendor_gauge_claude_credit", "", 10, true},
	{"vendor_gauge_codex_weekly", "vendor_reset_codex_weekly", 4, false},
	{"vendor_gauge_codex_5h", "vendor_reset_codex_5h", 3, false},
	{"vendor_gauge_codex_credit", "", 11, true},
	{"vendor_gauge_gemini_weekly", "vendor_reset_gemini_weekly", 6, false},
	{"vendor_gauge_gemini_5h", "vendor_reset_gemini_5h", 5, false},
	{"vendor_gauge_muse_weekly", "vendor_reset_muse_weekly", 9, false},
	{"vendor_gauge_muse_5h", "vendor_reset_muse_5h", 8, false},
	{"vendor_gauge_kiro_credit", "vendor_reset_kiro_credit", 7, true},
}

Row :: json.Object

Inp :: struct {
	ratio:            u32,
	co, sc, dash:     bool,
	cu, lg, sm, pv, tk: i64,
	er:               bool,
	menu:             u32,
	used:             [CHART_IDS]i64,
}

Obs :: struct {
	pen, rck:                           u32,
	cck, sc, ud, ude, lck, len, ap, dash: bool,
	n, title:                           i64,
	tip:                                bool,
	h, rem, rs:                         i64,
	closed:                             bool,
}

IntentRec :: struct {
	k:    string,
	flag: bool,
	mask: u32,
}

Rec :: struct {
	life, instance, gen: i64,
	pie:                 u32, // bit per abstract chart id
	obs:                 Obs,
	tag:                 string,
	a, b, c:             i64,
	sel:                 u32,
	u:                   Inp,
	res:                 string,
	chg:                 u32,
	it:                  IntentRec,
}

integer :: proc(v: json.Value) -> (i64, bool) {
	if n, ok := v.(i64); ok {
		return n, true
	}
	obj, valid := v.(Row)
	if !valid || len(obj) != 1 {
		return 0, false
	}
	s, ok := obj["#bigint"].(string)
	if !ok || len(s) == 0 {
		return 0, false
	}
	n, parsed := strconv.parse_i64(s, 10)
	return n, parsed
}

boolean :: proc(v: json.Value) -> (bool, bool) {
	b, ok := v.(bool)
	return b, ok
}

set_mask :: proc(v: json.Value, limit: i64) -> (m: u32, ok: bool) {
	obj, valid := v.(Row)
	if !valid {
		return 0, false
	}
	arr, is_arr := obj["#set"].(json.Array)
	if !is_arr {
		return 0, false
	}
	for e in arr {
		n, good := integer(e)
		if !good || n < 0 || n >= limit {
			return 0, false
		}
		m |= 1 << u32(n)
	}
	return m, true
}

decode_inp :: proc(v: json.Value) -> (r: Inp, ok: bool) {
	row, is_row := v.(Row)
	if !is_row {
		return {}, false
	}
	r.ratio = set_mask(row["ratio"], CHART_IDS) or_return
	r.co = boolean(row["co"]) or_return
	r.sc = boolean(row["sc"]) or_return
	r.dash = boolean(row["dash"]) or_return
	r.cu = integer(row["cu"]) or_return
	r.lg = integer(row["lg"]) or_return
	r.sm = integer(row["sm"]) or_return
	r.pv = integer(row["pv"]) or_return
	r.tk = integer(row["tk"]) or_return
	r.er = boolean(row["er"]) or_return
	// Older traces predate these fields.
	r.menu = 0xFFE
	for i in 0 ..< CHART_IDS { r.used[i] = i64(i + 1) }
	if menu_value, exists := row["menu"]; exists { r.menu = set_mask(menu_value, CHART_IDS) or_return }
	if used_value, exists := row["used"]; exists {
		values, valid := used_value.(json.Array)
		if !valid || len(values) != CHART_IDS { return {}, false }
		for value, i in values { r.used[i] = integer(value) or_return }
	}
	return r, true
}

decode_obs :: proc(v: json.Value) -> (r: Obs, ok: bool) {
	row, is_row := v.(Row)
	if !is_row {
		return {}, false
	}
	r.pen = set_mask(row["pen"], CHART_IDS) or_return
	r.rck = set_mask(row["rck"], CHART_IDS) or_return
	r.cck = boolean(row["cck"]) or_return
	r.sc = boolean(row["sc"]) or_return
	r.ud = boolean(row["ud"]) or_return
	r.ude = boolean(row["ude"]) or_return
	r.lck = boolean(row["lck"]) or_return
	r.len = boolean(row["len"]) or_return
	r.ap = boolean(row["ap"]) or_return
	r.dash = boolean(row["dash"]) or_return
	r.n = integer(row["n"]) or_return
	r.title = integer(row["title"]) or_return
	r.tip = boolean(row["tip"]) or_return
	r.h = integer(row["h"]) or_return
	r.rem = integer(row["rem"]) or_return
	r.rs = integer(row["rs"]) or_return
	r.closed = boolean(row["closed"]) or_return
	return r, true
}

decode :: proc(row: Row) -> (r: Rec, ok: bool) {
	r.life = integer(row["life"]) or_return
	r.instance = integer(row["instance"]) or_return
	r.gen = integer(row["gen"]) or_return
	r.pie = set_mask(row["pie"], CHART_IDS) or_return
	r.obs = decode_obs(row["obs"]) or_return
	last, is_rec := row["last"].(Row)
	if !is_rec {
		return {}, false
	}
	tag, tok := last["tag"].(string)
	res, rok := last["res"].(string)
	if !tok || !rok {
		return {}, false
	}
	r.tag, r.res = tag, res
	r.a = integer(last["a"]) or_return
	r.b = integer(last["b"]) or_return
	r.c = integer(last["c"]) or_return
	r.sel = set_mask(last["s"], CHART_IDS) or_return
	r.u = decode_inp(last["u"]) or_return
	r.chg = set_mask(last["chg"], 8) or_return
	it, iok := last["it"].(Row)
	if !iok {
		return {}, false
	}
	k, kok := it["k"].(string)
	if !kok {
		return {}, false
	}
	r.it.k = k
	r.it.flag = boolean(it["flag"]) or_return
	r.it.mask = set_mask(it["mask"], CHART_IDS) or_return
	return r, true
}

// The replay sees only the public contract: the frozen chart bit and the
// public entry IDs of each abstract chart.
CHART_BIT := [CHART_IDS]u32{1 << 0, 1 << 1, 1 << 2, 1 << 4, 1 << 5, 1 << 7, 1 << 8, 1 << 9, 1 << 10, 1 << 11, 1 << 12, 1 << 13}
PIE_ID := [CHART_IDS]string{"pie_budget", "pie_claude_5h", "pie_claude_weekly", "pie_codex_5h", "pie_codex_weekly", "pie_gemini_5h", "pie_gemini_weekly", "pie_kiro_credit", "pie_muse_5h", "pie_muse_weekly", "pie_claude_credit", "pie_codex_credit"}
RATIO_ID := [CHART_IDS]string{"ratio_budget", "ratio_claude_5h", "ratio_claude_weekly", "ratio_codex_5h", "ratio_codex_weekly", "ratio_gemini_5h", "ratio_gemini_weekly", "ratio_kiro_credit", "ratio_muse_5h", "ratio_muse_weekly", "ratio_claude_credit", "ratio_codex_credit"}
// Click rows of the model, by number.
CLICK_ID := [13]string {
	"open_dashboard",
	"use_default_refresh",
	"launch_at_login",
	"show_cost",
	"cost_only",
	"ratio_budget",
	"ratio_claude_5h",
	"ratio_claude_weekly",
	"ratio_codex_5h",
	"open_settings",
	"refresh_interval",
	"launch_approval",
	"no_such_row",
}

// Odin mask of an abstract set.
real_mask :: proc(abs: u32) -> u32 {
	out: u32
	for i in 0 ..< CHART_IDS {
		if abs & (1 << u32(i)) != 0 {
			out |= CHART_BIT[i]
		}
	}
	return out
}

// Abstract set of an Odin mask; bits of other charts make the value unequal to
// every model value.
abstract_mask :: proc(real: u32) -> u32 {
	out: u32
	known: u32
	for i in 0 ..< CHART_IDS {
		known |= CHART_BIT[i]
		if real & CHART_BIT[i] != 0 {
			out |= 1 << u32(i)
		}
	}
	if real &~ known != 0 {
		return 0xFFFF_FFFF
	}
	return out
}

build_input :: proc(sel: u32, u: Inp, provs: ^[5]tm.Provider) -> tm.Input {
	inp := tm.Input {
		sample = tm.Sample{present = u.sm != 0, spend = uw.Decimal{mag = 2}},
		budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = real_mask(sel),
		ratio_mask = real_mask(u.ratio),
		menu_mask = real_mask(u.menu),
		show_cost = u.sc,
		cost_only = u.co,
		dashboard_open = u.dash,
		default_refresh = 60,
		login_enabled = u.lg == 1,
		approval_required = u.lg == 2,
	}
	if u.sm == 2 {
		inp.sample.spend = uw.Decimal{mag = 2001, scale = 3} // same title and summary, different fraction bits
	}
	switch u.cu {
	case 1:
		inp.override_refresh = tm.OptU32{true, 30}
	case 2:
		inp.override_refresh = tm.OptU32{true, 45}
	case 3:
		inp.cycle = uw.Cycle{kind = .CustomHours, hours = 0}
	}
	ticks := [3]i64{0, 1, 1801}
	inp.now = uw.Instant{secs = NOW_BASE + ticks[u.tk % 3]}
	if u.er {
		inp.error = uw.OptString{true, "boom"}
	}
	// Populated provider rows require a response, including the pv=0 fixture.
	inp.response_present = true
	keys := [5]tm.ProviderKey{.Claude, .Codex, .Gemini, .Kiro, .Muse}
	for key, i in keys {
		provs[i].key = key
		if u.pv != 0 && (i != 0 || u.pv == 3) { provs[i].status = .Unavailable }
	}
	provider_index := [CHART_IDS]int{0, 0, 0, 1, 1, 2, 2, 3, 4, 4, 0, 1}
	for chart in 1 ..< CHART_IDS {
		if chart == 2 { continue }
		value := u.used[chart]
		if value == 0 { continue }
		p := &provs[provider_index[chart]]
		used := tm.OptF64{true, f64(value)}
		switch chart {
		case CREDIT_CHART_A, CREDIT_CHART_B, CREDIT_CHART_C: p.credits = tm.Credits{present = true, enabled = true, used = used}
		case 1, 3, 5, 8: p.five_hour = tm.Window{present = true, used = used, remaining = tm.OptF64{true, f64(100 - value)}}
		case: p.weekly = tm.Window{present = true, used = used, remaining = tm.OptF64{true, f64(100 - value)}}
		}
	}
	if u.pv == 1 || u.pv == 2 {
		used, remaining := 40.0, 60.0
		if u.pv == 2 { used, remaining = 40.2, 59.8 }
		provs[0].weekly = tm.Window{present = true, used = tm.OptF64{true, used}, remaining = tm.OptF64{true, remaining}, reset = tm.Stamp{true, uw.Instant{secs = NOW_BASE + 1830}, 0}}
	}
	inp.providers = provs[:]

	return inp
}

name_of :: proc(e: tm.Error) -> string {
	if e == .None {return "Ok"}
	return fmt.tprintf("%v", e)
}

Outcome :: struct {
	res:     string,
	changes: tm.Changes,
	intent:  tm.Intent,
}

// Applies one decoded action to the real model.
apply :: proc(m: ^tm.Model, scratch: []u8, r: Rec) -> (out: Outcome, ok: bool) {
	switch r.tag {
	case "Init":
		e := tm.init(m, u64(r.a))
		if e == .None {
			g_instance = u64(r.a)
			m.generation = BASE // test hook: unpublished, nothing derives from it yet
			out.res = "Ok"
			return out, true
		}
		out.res = name_of(e)
		return out, true
	case "Update":
		provs: [5]tm.Provider
		inp := build_input(r.sel, r.u, &provs)
		e, ch := tm.update(m, &inp, scratch)
		out.changes = ch
		if e != .None {
			out.res = name_of(e)
			return out, true
		}
		out.res = "NoChange" if ch == {} else "Ok"
		return out, true
	case "Toggle":
		id := "pie_unknown"
		if idx, found := toggle_chart_index(r.c); found {
			id = PIE_ID[idx]
		}
		e, ch, in_ := tm.activate(m, u64(r.a), BASE + u64(r.b), id, scratch)
		return Outcome{name_of(e), ch, in_}, true
	case "Quit":
		e, ch, in_ := tm.activate(m, u64(r.a), BASE + u64(r.b), "quit", scratch)
		return Outcome{name_of(e), ch, in_}, true
	case "Refresh":
		e, ch, in_ := tm.activate(m, u64(r.a), BASE + u64(r.b), "refresh", scratch)
		return Outcome{name_of(e), ch, in_}, true
	case "Click":
		id := "no_such_row"
		if r.c >= 0 && r.c < len(CLICK_ID) {
			id = CLICK_ID[r.c]
		} else if idx, found := click_ratio_index(r.c); found {
			id = RATIO_ID[idx]
		}
		e, ch, in_ := tm.activate(m, u64(r.a), BASE + u64(r.b), id, scratch)
		return Outcome{name_of(e), ch, in_}, true
	case "End":
		out.res = r.res // a marker: nothing is applied
		return out, true
	}
	return {}, false
}

// Observable state of the real model, in the model's encoding.
// Everything is read through the public `view`; the instance of an
// unpublished model is the one the driver passed to the last accepted init.
observe :: proc(m: ^tm.Model) -> (life, instance, gen: i64, pie: u32, pie_ok: bool) {
	v, e := tm.view(m)
	pie_ok = true
	switch e {
	case .Uninitialized:
		return 0, 0, 0, 1, true
	case .Unpublished:
		return 1, i64(g_instance), 0, 1, true // the model's placeholder before publication
	case .None:
		life = 3 if v.closed else 2
		instance = i64(v.instance)
		gen = i64(v.generation - BASE)
	case .InvalidInstance, .AlreadyInitialized, .Closed, .InvalidScratch, .InvalidInput, .CapacityExceeded, .GenerationExhausted, .ForeignInstance, .StaleGeneration, .UnknownAction, .DisabledAction:
		return 0, 0, 0, 0, false
	}
	{
		shown: u32
		for en in v.entries {
			for i in 0 ..< CHART_IDS {
				if en.id == PIE_ID[i] && en.checked {
					shown |= 1 << u32(i)
				}
			}
		}
		pie = abstract_mask(v.pie_mask)
		pie_ok = shown == (pie & MENU_CHART_MASK)
	}
	return
}

// Trace chart codes reserve slot 4 for an unknown chart; codes above it are
// shifted by one relative to the model's chart ids.
UNKNOWN_CHART_CODE :: 4
// Click codes at or above this base address the ratio rows, shifted by
// RATIO_CODE_SHIFT into the model's RATIO_ID table.
RATIO_CODE_BASE :: 13
RATIO_CODE_LAST :: 20
RATIO_CODE_SHIFT :: 9

// Chart index of a Toggle code; false for the reserved slot or anything else.
toggle_chart_index :: proc(code: i64) -> (int, bool) {
	if code >= 0 && code < UNKNOWN_CHART_CODE {
		return int(code), true
	}
	if code > UNKNOWN_CHART_CODE && code <= CHART_IDS {
		return int(code) - 1, true
	}
	return 0, false
}

// RATIO_ID index of a Click code in the extended ratio range.
click_ratio_index :: proc(code: i64) -> (int, bool) {
	if code >= RATIO_CODE_BASE && code <= RATIO_CODE_LAST {
		return int(code) - RATIO_CODE_SHIFT, true
	}
	return 0, false
}

find_entry_index :: proc(v: tm.View, id: string) -> (tm.Entry, int, bool) {
	for e, i in v.entries {
		if e.id == id {
			return e, i, true
		}
	}
	return {}, -1, false
}

find_entry :: proc(v: tm.View, id: string) -> (tm.Entry, bool) {
	e, _, found := find_entry_index(v, id)
	return e, found
}

TITLES := [5]string{"", "$2", "$—", "$!", "$2 !"}
REM_LABELS := [3]string{" ‒‒% /W", " 60% /W", " 60% /W"}
RESET_LABELS := [3]string{"Reset: -", "Reset: 22:43 (30m)", "Reset: 22:43 (<1m)"}

// Compares one named observable; returns false and reports on mismatch.
Ctx :: struct {
	path: string,
	idx:  int,
	tag:  string,
}

same :: proc(c: Ctx, name: string, got, want: $T) -> bool {
	g_compares += 1
	if got != want {
		fmt.eprintfln("%s: state %d %s: observable %s: got %v, model %v", c.path, c.idx, c.tag, name, got, want)
		return false
	}
	return true
}

// Check the published buffers before inspecting any of their pixels. These
// dimensions and lengths are part of the adapter contract at both densities.
check_strip_coverage :: proc(v: tm.View, c: Ctx) -> bool {
 s := v.strip
 ok := true
 ok &= same(c, "strip width scale", s.w2, s.w1 * 2)
 ok &= same(c, "strip height scale", s.h2, s.h1 * 2)
 ok &= same(c, "strip 1x byte coverage", len(s.px1), int(s.w1 * s.h1 * 4))
 ok &= same(c, "strip 2x byte coverage", len(s.px2), int(s.w2 * s.h2 * 4))
 if s.w2 > 0 {
  ok &= same(c, "strip 2x height", s.h2, u32(ICON_2X))
  ok &= same(c, "strip 1x stride", s.stride1, s.w1 * 4)
  ok &= same(c, "strip 2x stride", s.stride2, s.w2 * 4)
 }
 return ok
}

// Every observable of the published menu against the model's `obs`.
check_obs :: proc(m: ^tm.Model, c: Ctx, want: Obs, input: Inp, oracle: ^Strip_Oracle) -> bool {
	v, e := tm.view(m)
	if e != .None {
		fmt.eprintfln("%s: state %d %s: observable view: error %v", c.path, c.idx, c.tag, e)
		return false
	}
	ok := check_strip_coverage(v, c)
	ok &= check_strip_pixels(v, c, oracle)
	ok &= same(c, "n", i64(len(v.entries)), want.n)
	ok &= same(c, "closed", v.closed, want.closed)
	// Check each vendor row independently, including absent rows and their order.
	last_index := -1
	for row in VENDOR_ROWS {
		id := row.gauge_id
		visible := input.menu & (u32(1) << u32(row.chart)) != 0
		entry, index, found := find_entry_index(v, id)
		ok &= same(c, id, found, visible)
		if row.reset_id != "" {
			_, reset_found := find_entry(v, row.reset_id)
			ok &= same(c, row.reset_id, reset_found, visible)
		}
		if found {
			ok &= same(c, id, entry.kind, tm.EntryKind.Gauge)
			ok &= same(c, id, entry.enabled, false)
			ok &= same(c, id, entry.checked, false)
			ok &= same(c, "vendor order", index > last_index, true)
			last_index = index
			chart := row.chart
			if row.is_credit {
				label := " ‒‒% Credit"
				if input.used[chart] != 0 {
					remaining := clamp(100 - input.used[chart], 0, 100)
					pad := "" if remaining >= 100 else (" " if remaining >= 10 else "  ")
					label = fmt.tprintf("%s%d%% Credit", pad, remaining)
				}
				ok &= same(c, id, entry.label, label)
			}
		}
	}
	ok &= same(c, "title", v.title, TITLES[want.title % 5])
	ok &= same(c, "tip", len(v.tooltip) != 0, want.tip)
	for i in 0 ..< CHART_IDS {
		bit := u32(1) << u32(i)
		if en, found := find_entry(v, PIE_ID[i]); found {
			ok &= same(c, PIE_ID[i], en.enabled, want.pen & bit != 0)
		} else {
			ok &= same(c, PIE_ID[i], false, i < MENU_CHART_COUNT)
		}
		if en, found := find_entry(v, RATIO_ID[i]); found {
			ok &= same(c, RATIO_ID[i], en.checked, want.rck & bit != 0)
		} else {
			ok &= same(c, RATIO_ID[i], false, i < MENU_CHART_COUNT)
		}
	}
	flag :: proc(v: tm.View, id: string) -> (checked, enabled, present: bool) {
		en, found := find_entry(v, id)
		return en.checked, en.enabled, found
	}
	cck, _, _ := flag(v, "cost_only")
	ok &= same(c, "cck", cck, want.cck)
	sc, _, _ := flag(v, "show_cost")
	ok &= same(c, "sc", sc, want.sc)
	ud, ude, _ := flag(v, "use_default_refresh")
	ok &= same(c, "ud", ud, want.ud)
	ok &= same(c, "ude", ude, want.ude)
	lck, len_en, _ := flag(v, "launch_at_login")
	ok &= same(c, "lck", lck, want.lck)
	ok &= same(c, "len", len_en, want.len)
	_, _, ap := flag(v, "launch_approval")
	ok &= same(c, "ap", ap, want.ap)
	dash, _ := find_entry(v, "open_dashboard")
	ok &= same(c, "dash", dash.label, "Dashboard")
	if hc, found := find_entry(v, "vendor_hdr_claude"); found {
		ok &= same(c, "h-claude", hc.label, "Claude Code — Unavailable" if want.h == 2 else "Claude Code")
	}
	if hx, found := find_entry(v, "vendor_hdr_codex"); found {
		ok &= same(c, "h-codex", hx.label, "Codex" if want.h == 0 else "Codex — Unavailable")
	}
	if g, found := find_entry(v, "vendor_gauge_claude_weekly"); found {
		ok &= same(c, "rem", g.label, REM_LABELS[want.rem % 3])
	}
	if rs, found := find_entry(v, "vendor_reset_claude_weekly"); found {
		ok &= same(c, "rs", rs.label, RESET_LABELS[want.rs % 3])
	}
	if want.closed {
		for en in v.entries {
			if en.enabled {
				fmt.eprintfln("%s: state %d %s: observable closed-enabled: %s is enabled after quit", c.path, c.idx, c.tag, en.id)
				ok = false
			}
		}
	}
	return ok
}

// Reopening a regular trace is safe before any state has been applied.
// Keep signal retries bounded. All other read errors still fail the replay.
read_trace :: proc(path: string, read := read_trace_once) -> ([]u8, os.Error) {
	for attempt in 0 ..< 4 {
		data, err := read(path)
		when ODIN_OS == .Darwin {
			if attempt < 3 && err == os.Platform_Error.EINTR { continue }
		}
		return data, err
	}
	unreachable()
}

read_trace_once :: proc(path: string) -> ([]u8, os.Error) {
	return os.read_entire_file(path, context.allocator)
}

replay_file :: proc(path: string, m: ^tm.Model, scratch: []u8) -> bool {
	bytes, err := read_trace(path)
	if err != nil {
		fmt.eprintln(path, err)
		return false
	}
	defer delete(bytes)
	root, perr := json.parse(bytes, .JSON, true)
	if perr != nil {
		fmt.eprintln(path, perr)
		return false
	}
	defer json.destroy_value(root)
	obj, valid := root.(Row)
	if !valid {
		fmt.eprintln(path, "not an object")
		return false
	}
	states, has := obj["states"].(json.Array)
	if !has || len(states) == 0 {
		fmt.eprintln(path, "missing states")
		return false
	}
	tm.invalidate(m)
	current_input: Inp
	oracle: Strip_Oracle
	for item, idx in states {
		defer free_all(context.temp_allocator)
		row, is_row := item.(Row)
		if !is_row {
			fmt.eprintln(path, "state", idx, "is not an object")
			return false
		}
		want, dok := decode(row)
		if !dok {
			fmt.eprintln(path, "state", idx, "cannot be decoded")
			return false
		}
		if idx == 0 {
			if want.tag != "Start" || want.life != 0 {
				fmt.eprintln(path, "state 0 is not the start state")
				return false
			}
		} else {
			got, aok := apply(m, scratch, want)
			if !aok {
				fmt.eprintln(path, "state", idx, "unknown action tag", want.tag)
				return false
			}
			strip_oracle_step(&oracle, want, got.res)
			if want.tag == "Update" && (got.res == "Ok" || got.res == "NoChange") { current_input = want.u }
			// Report result and changes together: a dropped dirty component also
			// turns an Ok update into NoChange, and both observations are evidence.
			res_bad := got.res != want.res
			chg_bad := u32(transmute(u8)got.changes) != want.chg
			if res_bad || chg_bad {
				if chg_bad {
					fmt.eprintfln("%s: state %d %s: changes got %b, model %b", path, idx, want.tag, u32(transmute(u8)got.changes), want.chg)
				}
				if res_bad {
					fmt.eprintfln("%s: state %d %s: result got %q, model %q", path, idx, want.tag, got.res, want.res)
				}
				return false
			}
			g_compares += 2
			iname := fmt.tprintf("%v", got.intent.kind)
			imask := abstract_mask(got.intent.mask)
			mask_kinds := iname == "SetPieMask" || iname == "SetRatioMask" || iname == "SetBudgetDisplay"
			if iname != want.it.k || (got.intent.flag != want.it.flag) || (mask_kinds && imask != want.it.mask) || (!mask_kinds && got.intent.mask != 0) {
				fmt.eprintfln(
					"%s: state %d %s: intent got %s flag=%v mask=%b, model %s flag=%v mask=%b",
					path, idx, want.tag, iname, got.intent.flag, imask, want.it.k, want.it.flag, want.it.mask,
				)
				return false
			}
		}
		life, instance, gen, pie, pie_ok := observe(m)
		g_compares += 1
		if life != want.life || instance != want.instance || gen != want.gen || pie != want.pie || !pie_ok {
			fmt.eprintfln(
				"%s: state %d %s: got life=%d instance=%d gen=%d pie=%b shown_ok=%v, model life=%d instance=%d gen=%d pie=%b",
				path, idx, want.tag, life, instance, gen, pie, pie_ok, want.life, want.instance, want.gen, want.pie,
			)
			return false
		}
		if want.life >= 2 {
			if !check_obs(m, Ctx{path, idx, want.tag}, want.obs, current_input, &oracle) {
				return false
			}
		}
	}
	return true
}

run :: proc() -> int {
	if len(os.args) < 2 {
		fmt.eprintln("usage: replay <trace.itf.json>...")
		return 2
	}
	m := new(tm.Model)
	defer free(m)
	scratch, aerr := mem.make_aligned([]u8, tm.SCRATCH_BYTES, tm.SCRATCH_ALIGN)
	if aerr != nil {
		return 2
	}
	defer delete(scratch)
	steps := 0
	for path in os.args[1:] {
		if !replay_file(path, m, scratch) {
			return 1
		}
		steps += 1
	}
	if g_compares == 0 {
		fmt.eprintln("no observable was compared")
		return 1
	}
	fmt.printfln("replay ok: %d traces, %d observable comparisons", steps, g_compares)
	return 0
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	code := run()
	if len(track.allocation_map) > 0 {
		fmt.eprintln("leaks:", len(track.allocation_map))
		code = 3
	}
	if len(track.bad_free_array) > 0 {
		fmt.eprintln("bad frees:", len(track.bad_free_array))
		code = 3
	}
	mem.tracking_allocator_destroy(&track)
	os.exit(code)
}
