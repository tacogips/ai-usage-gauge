#+test
package tray_model

import "core:math"
import "core:mem"
import "core:testing"
import uw "../usage_windows"

// Synthetic data only. Expected strings and change sets are derived by hand
// from design.md, never from production output.

@(private = "file")
EFix :: struct {
	m:       ^Model,
	scratch: []u8,
}

@(private = "file")
efix_make :: proc(instance: u64) -> EFix {
	scratch, alloc_err := mem.make_aligned([]u8, SCRATCH_BYTES + 64, SCRATCH_ALIGN)
	if alloc_err != nil {panic("scratch allocation failed")}
	f := EFix{m = new(Model), scratch = scratch}
	init(f.m, instance)
	return f
}

@(private = "file")
efix_free :: proc(f: EFix) {
	free(f.m)
	delete(f.scratch)
}

@(private = "file")
es :: proc(f: EFix) -> []u8 {
	return f.scratch[:SCRATCH_BYTES]
}

@(private = "file")
NOW :: i64(1_700_000_000) // 22:13:20 UTC

@(private = "file")
einput :: proc() -> Input {
	return Input {
		sample = Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
		budget = OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = BUDGET_BIT,
		ratio_mask = BUDGET_BIT,
		menu_mask = CHART_ELIGIBLE_MASK &~ BUDGET_BIT,
		show_cost = true,
		default_refresh = 60,
		now = uw.Instant{secs = NOW},
	}
}

@(private = "file")
eentry :: proc(v: View, id: string) -> (Entry, bool) {
	for e in v.entries {
		if e.id == id {
			return e, true
		}
	}
	return Entry{}, false
}

@(private = "file")
elabel :: proc(t: ^testing.T, f: EFix, id: string) -> string {
	v, _ := view(f.m)
	e, ok := eentry(v, id)
	testing.expectf(t, ok, "entry %s missing", id)
	return e.label
}

@(private = "file")
update_ok :: proc(t: ^testing.T, f: EFix, inp: ^Input) -> Changes {
	err, ch := update(f.m, inp, es(f))
	testing.expect_value(t, err, Error.None)
	return ch
}

@(private = "file")
MISSING_PCT ::" ‒‒%"

// -------------------------------------------------- provider and credit edges

@(test)
kiro_credit_balance_disabled_and_nonfinite_used :: proc(t: ^testing.T) {
	f := efix_make(21)
	defer efix_free(f)
	inp := einput()
	inp.response_present = true
	provs := [1]Provider{{key = .Kiro, credits = Credits{present = true, enabled = true, balance = OptF64{true, 42}}}}
	inp.providers = provs[:]
	update_ok(t, f, &inp)
	testing.expect_value(t, elabel(t, f, "vendor_gauge_kiro_credit"), "42 Credit")
	testing.expect_value(t, elabel(t, f, "vendor_reset_kiro_credit"), "Reset: -")
	// Balance-only draws the neutral track.
	v, _ := view(f.m)
	g, _ := eentry(v, "vendor_gauge_kiro_credit")
	neutral2 := make([]u8, BAR2_BYTES)
	defer delete(neutral2)
	neutral1 := make([]u8, BAR1_BYTES)
	defer delete(neutral1)
	render_usage_bar(false, 0, neutral2, neutral1)
	testing.expect(t, mem.compare(g.image.px2, neutral2) == 0)
	testing.expect(t, mem.compare(g.image.px1, neutral1) == 0)

	// A nonfinite used percentage falls back to the balance.
	for bad in ([3]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}) {
		provs[0].credits.used = OptF64{true, bad}
		update_ok(t, f, &inp)
		testing.expect_value(t, elabel(t, f, "vendor_gauge_kiro_credit"), "42 Credit")
	}

	// Disabled credit is unknown with no reset, even when a reset exists.
	provs[0].credits = Credits {
		present = true,
		enabled = false,
		used    = OptF64{true, 10},
		balance = OptF64{true, 42},
		reset   = Stamp{true, uw.Instant{secs = NOW + 3600}, 0},
	}
	update_ok(t, f, &inp)
	testing.expect_value(t, elabel(t, f, "vendor_gauge_kiro_credit"), MISSING_PCT + " Credit")
	testing.expect_value(t, elabel(t, f, "vendor_reset_kiro_credit"), "Reset: -")
}

@(test)
nonfinite_window_fields_are_independent :: proc(t: ^testing.T) {
	f := efix_make(22)
	defer efix_free(f)
	inp := einput()
	inp.response_present = true
	reset := Stamp{true, uw.Instant{secs = NOW + 1830}, 0}
	provs := [1]Provider{{key = .Claude, weekly = Window{present = true, used = OptF64{true, math.nan_f64()}, remaining = OptF64{true, 40}, reset = reset}}}
	inp.providers = provs[:]
	update_ok(t, f, &inp)
	// Used is dropped, remaining and reset survive.
	testing.expect_value(t, elabel(t, f, "vendor_gauge_claude_weekly"), " 40% /W")
	testing.expect_value(t, elabel(t, f, "vendor_reset_claude_weekly"), "Reset: 22:43 (30m)")
	v, _ := view(f.m)
	testing.expect_value(t, v.diagnostics, "")
	// Remaining is dropped, used and reset survive.
	for bad in ([3]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)} ) {
		provs[0].weekly.used = OptF64{true, 10}
		provs[0].weekly.remaining = OptF64{true, bad}
		update_ok(t, f, &inp)
		testing.expect_value(t, elabel(t, f, "vendor_gauge_claude_weekly"), MISSING_PCT + " /W")
		testing.expect_value(t, elabel(t, f, "vendor_reset_claude_weekly"), "Reset: 22:43 (30m)")
		v, _ = view(f.m)
		testing.expect_value(t, v.diagnostics, "Claude Code weekly: 10%")
	}
}

@(test)
other_command_is_tooltip_only :: proc(t: ^testing.T) {
	f := efix_make(23)
	defer efix_free(f)
	inp := einput()
	cmds := [1]CommandReport{{id = .Other, label = "Misc", default_command = "misc"}}
	inp.commands = cmds[:]
	update_ok(t, f, &inp)
	v, _ := view(f.m)
	testing.expect_value(t, v.tooltip, "Warning: Misc ('misc' not found in $PATH)")
	testing.expect_value(t, f.m.slots[f.m.slot].key.ncmd, u8(0))
}

@(test)
ratio_only_budget_and_vendor_icon_rules :: proc(t: ^testing.T) {
	f := efix_make(24)
	defer efix_free(f)
	label_of :: proc(it: ^StripItem) -> string {
		return string(it.label[:it.label_len])
	}
	// Budget only in ratios: text without an icon.
	inp := einput()
	inp.pie_mask = CHARTS[1].bit
	inp.ratio_mask = BUDGET_BIT
	update_ok(t, f, &inp)
	key := &f.m.slots[f.m.slot].key
	testing.expect_value(t, key.n, u8(2))
	testing.expect_value(t, key.items[0].chart, u8(0))
	testing.expect(t, !key.items[0].show_icon)
	testing.expect(t, key.items[0].has_label)
	testing.expect_value(t, label_of(&key.items[0]), "25%")
	testing.expect(t, key.items[1].show_icon) // the selected pie

	// A ratio-only vendor shows an icon and text.
	inp = einput()
	inp.response_present = true
	provs := [1]Provider{{key = .Claude, weekly = Window{present = true, used = OptF64{true, 50}, remaining = OptF64{true, 50}}}}
	inp.providers = provs[:]
	inp.pie_mask = BUDGET_BIT
	inp.ratio_mask = CHARTS[2].bit
	update_ok(t, f, &inp)
	key = &f.m.slots[f.m.slot].key
	testing.expect_value(t, key.n, u8(2))
	testing.expect_value(t, key.items[0].chart, u8(0))
	testing.expect(t, key.items[0].show_icon)
	testing.expect(t, !key.items[0].has_label)
	testing.expect_value(t, key.items[1].chart, u8(2))
	testing.expect(t, key.items[1].show_icon)
	testing.expect(t, key.items[1].has_label)
	testing.expect_value(t, label_of(&key.items[1]), "50%")
}

@(test)
filtered_empty_vendor_sections_have_no_separator_or_header :: proc(t: ^testing.T) {
	f := efix_make(25)
	defer efix_free(f)
	seps := [5]string{"sep_claude", "sep_codex", "sep_gemini", "sep_muse", "sep_kiro"}
	hdrs := [5]string{"vendor_hdr_claude", "vendor_hdr_codex", "vendor_hdr_gemini", "vendor_hdr_muse", "vendor_hdr_kiro"}
	inp := einput()
	inp.menu_mask = CHARTS[1].bit | CHARTS[2].bit // Claude only
	update_ok(t, f, &inp)
	v, _ := view(f.m)
	for i in 0 ..< 5 {
		_, has_sep := eentry(v, seps[i])
		_, has_hdr := eentry(v, hdrs[i])
		testing.expectf(t, has_sep == (i == 0) && has_hdr == (i == 0), "%s sep=%v hdr=%v", seps[i], has_sep, has_hdr)
	}
	inp.menu_mask = 0
	update_ok(t, f, &inp)
	v, _ = view(f.m)
	for i in 0 ..< 5 {
		_, has_sep := eentry(v, seps[i])
		_, has_hdr := eentry(v, hdrs[i])
		testing.expectf(t, !has_sep && !has_hdr, "%s still present", seps[i])
	}
}

@(test)
status_headers_for_present_and_absent_providers :: proc(t: ^testing.T) {
	f := efix_make(26)
	defer efix_free(f)
	inp := einput()
	inp.response_present = true
	provs := [3]Provider{{key = .Claude, status = .Unauthorized}, {key = .Codex, status = .Unavailable}, {key = .Gemini, status = .Stale}}
	inp.providers = provs[:]
	update_ok(t, f, &inp)
	testing.expect_value(t, elabel(t, f, "vendor_hdr_claude"), "Claude Code — Unauthorized")
	testing.expect_value(t, elabel(t, f, "vendor_hdr_codex"), "Codex — Unavailable")
	testing.expect_value(t, elabel(t, f, "vendor_hdr_gemini"), "Gemini — Stale")
	testing.expect_value(t, elabel(t, f, "vendor_hdr_muse"), "Muse — Unavailable")
	testing.expect_value(t, elabel(t, f, "vendor_hdr_kiro"), "Kiro — Unavailable")
	// No response: plain headers.
	none := einput()
	update_ok(t, f, &none)
	testing.expect_value(t, elabel(t, f, "vendor_hdr_claude"), "Claude Code")
	testing.expect_value(t, elabel(t, f, "vendor_hdr_kiro"), "Kiro")
}

// -------------------------------------------------------- dirty-bit edges

@(private = "file")
claude_weekly_base :: proc(provs: ^[1]Provider) -> Input {
	inp := einput()
	inp.response_present = true
	provs[0] = Provider{key = .Claude, weekly = Window{present = true, used = OptF64{true, 10}, remaining = OptF64{true, 75.1}, reset = Stamp{true, uw.Instant{secs = NOW + 1830}, 0}}}
	inp.providers = provs[:]
	return inp
}

@(test)
tooltip_only_and_combined_dirty_bits :: proc(t: ^testing.T) {
	f := efix_make(31)
	defer efix_free(f)
	provs: [1]Provider
	inp := claude_weekly_base(&provs)
	update_ok(t, f, &inp)
	// A failing unmapped command changes the tooltip and nothing else.
	cmds := [1]CommandReport{{id = .Other, label = "Misc", default_command = "misc"}}
	next := inp
	next.commands = cmds[:]
	testing.expect_value(t, update_ok(t, f, &next), Changes{.Tooltip})
	// Two independent causes: summary and controls.
	combo := next
	combo.cycle = uw.Cycle{kind = .Weekly}
	combo.default_refresh = 61
	testing.expect_value(t, update_ok(t, f, &combo), Changes{.BudgetSummary, .Controls})
	// Diagnostics and vendor rows together.
	both := combo
	provs[0].weekly.used = OptF64{true, 11}
	provs[0].weekly.remaining = OptF64{true, 60}
	testing.expect_value(t, update_ok(t, f, &both), Changes{.Diagnostics, .VendorRows})
}

@(test)
changed_remaining_bits_with_identical_percentage :: proc(t: ^testing.T) {
	f := efix_make(32)
	defer efix_free(f)
	provs: [1]Provider
	inp := claude_weekly_base(&provs)
	update_ok(t, f, &inp)
	testing.expect_value(t, elabel(t, f, "vendor_gauge_claude_weekly"), " 75% /W")
	gen_before := f.m.generation
	provs[0].weekly.remaining = OptF64{true, 75.2}
	testing.expect_value(t, update_ok(t, f, &inp), Changes{.VendorRows})
	testing.expect_value(t, elabel(t, f, "vendor_gauge_claude_weekly"), " 75% /W")
	testing.expect_value(t, f.m.generation, gen_before + 1)
}

@(test)
custom_to_custom_refresh_dirties_controls_only :: proc(t: ^testing.T) {
	f := efix_make(33)
	defer efix_free(f)
	inp := einput()
	inp.override_refresh = OptU32{true, 30}
	update_ok(t, f, &inp)
	testing.expect_value(t, elabel(t, f, "refresh_interval"), "Every 30 seconds")
	inp.override_refresh = OptU32{true, 45}
	testing.expect_value(t, update_ok(t, f, &inp), Changes{.Controls})
	testing.expect_value(t, elabel(t, f, "refresh_interval"), "Every 45 seconds")
}

@(test)
unchanged_tick_and_subcent_changes_keep_the_token :: proc(t: ^testing.T) {
	f := efix_make(34)
	defer efix_free(f)
	provs: [1]Provider
	inp := claude_weekly_base(&provs)
	update_ok(t, f, &inp)
	gen := f.m.generation
	// 1830 s and 1829 s both print 30m.
	inp.now = uw.Instant{secs = NOW + 1}
	testing.expect_value(t, update_ok(t, f, &inp), Changes{})
	testing.expect_value(t, f.m.generation, gen)
	// Unset budget: sub-cent spend moves neither title nor summary.
	g := efix_make(35)
	defer efix_free(g)
	u := einput()
	u.budget = OptDecimal{}
	u.sample.spend = uw.Decimal{mag = 2401, scale = 3}
	update_ok(t, g, &u)
	testing.expect_value(t, elabel(t, g, "budget_summary"), "Daily spent $2.40 (no budget set)")
	gen = g.m.generation
	u.sample.spend = uw.Decimal{mag = 2402, scale = 3}
	testing.expect_value(t, update_ok(t, g, &u), Changes{})
	testing.expect_value(t, g.m.generation, gen)
}

// ------------------------------------------------- aliasing and rollback

@(test)
input_overlapping_model_is_invalid_input :: proc(t: ^testing.T) {
	f := efix_make(41)
	defer efix_free(f)
	base := einput()
	update_ok(t, f, &base)
	before := f.m.generation
	// An error string borrowed from model storage.
	inp := einput()
	inp.error = uw.OptString{true, string(f.m.slots[0].pool[:4])}
	err, ch := update(f.m, &inp, es(f))
	testing.expect_value(t, err, Error.InvalidInput)
	testing.expect_value(t, ch, Changes{})
	// A nested command label borrowed from model storage.
	cmds := [1]CommandReport{{id = .Agy, label = string(f.m.banks[0].str[:4]), default_command = "agy"}}
	inp = einput()
	inp.commands = cmds[:]
	err, ch = update(f.m, &inp, es(f))
	testing.expect_value(t, err, Error.InvalidInput)
	testing.expect_value(t, ch, Changes{})
	testing.expect_value(t, f.m.generation, before)
}

@(test)
activate_id_may_borrow_the_current_view :: proc(t: ^testing.T) {
	f := efix_make(42)
	defer efix_free(f)
	inp := einput()
	update_ok(t, f, &inp)
	v, _ := view(f.m)
	e, found := eentry(v, "pie_claude_5h")
	testing.expect(t, found)
	err, ch, intent := activate(f.m, 42, v.generation, e.id, es(f))
	testing.expect_value(t, err, Error.None)
	testing.expect(t, ch != Changes{})
	testing.expect_value(t, intent.kind, Intent_Kind.SetPieMask)
	testing.expect_value(t, intent.mask, BUDGET_BIT | CHARTS[1].bit)
	// A zero-delta action as well.
	v, _ = view(f.m)
	e, _ = eentry(v, "refresh")
	err, _, intent = activate(f.m, 42, v.generation, e.id, es(f))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, intent.kind, Intent_Kind.Refresh)
}

@(test)
late_exhaustion_retains_hidden_bank :: proc(t: ^testing.T) {
	f := efix_make(43)
	defer efix_free(f)
	provs: [1]Provider
	inp := claude_weekly_base(&provs)
	inp.menu_mask = 0 // provider data is hidden
	update_ok(t, f, &inp)
	// A replacement with a hidden change and a visible one fails late:
	// rendering succeeds, the generation cannot advance.
	hidden := [1]Provider{provs[0]}
	hidden[0].weekly.remaining = OptF64{true, 60}
	hidden[0].weekly.used = OptF64{true, 60}
	changed := inp
	changed.providers = hidden[:]
	changed.cycle = uw.Cycle{kind = .Weekly}
	f.m.generation = max(u64)
	before, _ := view(f.m)
	owned := new(Slot)
	defer free(owned)
	owned^ = f.m.slots[f.m.slot]
	err, ch := update(f.m, &changed, es(f))
	testing.expect_value(t, err, Error.GenerationExhausted)
	testing.expect_value(t, ch, Changes{})
	v, _ := view(f.m)
	testing.expect_value(t, v.generation, max(u64))
	testing.expect_value(t, v.instance, before.instance)
	testing.expect_value(t, v.pie_mask, before.pie_mask)
	testing.expect_value(t, v.closed, before.closed)
	// The slot owns all published strings, entries, and both image densities.
	testing.expect(t, mem.compare(mem.slice_ptr((^u8)(owned), size_of(Slot)), mem.slice_ptr((^u8)(&f.m.slots[f.m.slot]), size_of(Slot))) == 0)
	testing.expect_value(t, elabel(t, f, "budget_summary"), "Daily spent $2.50 / $10.00")
	// The test lowers the token, the last good state must be intact.
	f.m.generation = 10
	activation_err, _, intent := activate(f.m, 43, 10, "pie_claude_weekly", es(f))
	testing.expect_value(t, activation_err, Error.None)
	testing.expect_value(t, intent.mask, BUDGET_BIT | CHARTS[2].bit)
	// Compare the public strip with an independently published safe reading.
	reference := efix_make(44)
	defer efix_free(reference)
	update_ok(t, reference, &inp)
	rv, _ := view(reference.m)
	ref_err, _, _ := activate(reference.m, 44, rv.generation, "pie_claude_weekly", es(reference))
	testing.expect_value(t, ref_err, Error.None)
	rv, _ = view(reference.m)
	v, _ = view(f.m)
	testing.expect(t, mem.compare(v.strip.px1, rv.strip.px1) == 0)
	testing.expect(t, mem.compare(v.strip.px2, rv.strip.px2) == 0)
	testing.expect_value(t, elabel(t, f, "budget_summary"), "Daily spent $2.50 / $10.00")
	// The previously rejected input applies now and its hidden value shows
	// once the menu reveals it.
	testing.expect(t, .BudgetSummary in update_ok(t, f, &changed))
	changed.menu_mask = CHARTS[2].bit
	update_ok(t, f, &changed)
	testing.expect_value(t, elabel(t, f, "vendor_gauge_claude_weekly"), " 60% /W")
}

// --------------------------------------------------------- buffer canaries

@(test)
render_outputs_stay_inside_their_buffers :: proc(t: ^testing.T) {
	CANARY :: 32
	planes := make([]u8, PLANES_BYTES)
	defer delete(planes)

	key: StripKey
	key.n = 2
	key.items[0] = StripItem{chart = 0, show_icon = true, has_frac = true, frac = transmute(u64)f64(0.5)}
	key.items[1] = StripItem{chart = 1, show_icon = true, has_label = true, label_len = 3}
	key.items[1].label[0], key.items[1].label[1], key.items[1].label[2] = '1', '2', '%'
	w := strip_width(&key)
	testing.expect(t, w > 0)
	n2, n1 := w * STRIP_H * 4, w * STRIP_H
	out2 := make([]u8, n2 + CANARY)
	defer delete(out2)
	out1 := make([]u8, n1 + CANARY)
	defer delete(out1)
	for &b in out2 {b = 0xA5}
	for &b in out1 {b = 0xA5}
	testing.expect_value(t, render_strip(&key, planes, out2[:n2], out1[:n1]), w)
	for i in n2 ..< n2 + CANARY {
		testing.expectf(t, out2[i] == 0xA5, "strip 2x canary %d", i - n2)
	}
	for i in n1 ..< n1 + CANARY {
		testing.expectf(t, out1[i] == 0xA5, "strip 1x canary %d", i - n1)
	}
	// Dirty 1x bytes are overwritten, not merged.
	again1 := make([]u8, n1)
	defer delete(again1)
	for &b in again1 {b = 0x5A}
	render_strip(&key, planes, out2[:n2], again1)
	testing.expect(t, mem.compare(again1, out1[:n1]) == 0)

	b2 := make([]u8, BAR2_BYTES + CANARY)
	defer delete(b2)
	b1 := make([]u8, BAR1_BYTES + CANARY)
	defer delete(b1)
	for &b in b2 {b = 0xA5}
	for &b in b1 {b = 0xA5}
	render_usage_bar(true, 55, b2, b1)
	for i in BAR2_BYTES ..< BAR2_BYTES + CANARY {
		testing.expectf(t, b2[i] == 0xA5, "bar 2x canary %d", i - BAR2_BYTES)
	}
	for i in BAR1_BYTES ..< BAR1_BYTES + CANARY {
		testing.expectf(t, b1[i] == 0xA5, "bar 1x canary %d", i - BAR1_BYTES)
	}
	// Reusing dirty output buffers gives identical bytes.
	c2 := make([]u8, BAR2_BYTES)
	defer delete(c2)
	c1 := make([]u8, BAR1_BYTES)
	defer delete(c1)
	for &b in c2 {b = 0x5A}
	for &b in c1 {b = 0x5A}
	render_usage_bar(true, 55, c2, c1)
	testing.expect(t, mem.compare(c2, b2[:BAR2_BYTES]) == 0)
	testing.expect(t, mem.compare(c1, b1[:BAR1_BYTES]) == 0)
}

@(test)
credit_chart_disabled_is_absent :: proc(t: ^testing.T) {
	providers := [1]Provider{{key = .Kiro, credits = Credits{present = true, enabled = false, used = OptF64{true, 68}}}}
	inp := Input{providers = providers[:]}
	_, present := chart_fraction(&inp, 7)
	testing.expect(t, !present)
	providers[0].credits.enabled = true
	fraction, enabled_present := chart_fraction(&inp, 7)
	testing.expect(t, enabled_present && fraction == 0.68)
}

@(test)
credit_rows_and_status_values_are_independent :: proc(t: ^testing.T) {
	f := efix_make(77)
	defer efix_free(f)
	inp := einput()
	inp.response_present = true
	provs := [2]Provider{
		{key=.Claude,credits={present=true,enabled=true,used={true,35}}},
		{key=.Codex,credits={present=true,enabled=true,balance={true,12.75}}},
	}
	inp.providers = provs[:]
	inp.approval_required = true
	update_ok(t,f,&inp)
	full,_ := view(f.m)
	testing.expect_value(t,len(full.entries),64)
	testing.expect_value(t,elabel(t,f,"vendor_gauge_codex_credit"),"12.75 Credit")
	inp.menu_mask = 1<<12
	inp.ratio_mask = 1<<13
	inp.pie_mask = 1<<13
	update_ok(t,f,&inp)
	v,_ := view(f.m)
	testing.expect_value(t, v.pie_mask, u32(1 << 13))
	_,has_codex := eentry(v,"vendor_gauge_codex_credit")
	_,has_claude := eentry(v,"vendor_gauge_claude_credit")
	testing.expect(t,has_claude && !has_codex)
	key := &f.m.slots[f.m.slot].key
	testing.expect(t,key.n == 1 && key.items[0].chart == 11 && !key.items[0].has_frac)
	testing.expect_value(t,string(key.items[0].label[:key.items[0].label_len]),"12.75")
	inp.menu_mask = 0
	update_ok(t,f,&inp)
	next,_ := view(f.m)
	testing.expect_value(t, next.pie_mask, u32(1 << 13))
	_,visible := eentry(next,"vendor_gauge_claude_credit")
	testing.expect(t,!visible && next.strip.w2 == v.strip.w2)
}

@(test)
unrenderable_negative_credit_does_not_dirty_strip :: proc(t: ^testing.T) {
	f := efix_make(91)
	defer efix_free(f)
	inp := einput()
	inp.response_present = true
	inp.ratio_mask = 1 << 9
	inp.pie_mask = 0
	inp.menu_mask = 0
	inp.show_cost = false
	provs := [1]Provider{{key = .Kiro, credits = Credits{present = true, enabled = true, balance = OptF64{true, 1e25}}}}
	inp.providers = provs[:]
	update_ok(t, f, &inp)
	gen := f.m.generation
	provs[0].credits.balance.value = -1e25
	testing.expect_value(t, update_ok(t, f, &inp), Changes{})
	testing.expect_value(t, f.m.generation, gen)
}
