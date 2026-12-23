#+test
package tray_model

import "core:mem"
import "core:testing"
import uw "../usage_windows"

// Synthetic data only. Wider coverage lives in model_more_test.odin.

@(private = "file")
Fixture :: struct {
	m:       ^Model,
	scratch: []u8,
}

@(private = "file")
fixture_make :: proc(instance: u64) -> Fixture {
	scratch, alloc_err := mem.make_aligned([]u8, SCRATCH_BYTES, SCRATCH_ALIGN)
	if alloc_err != nil {panic("scratch allocation failed")}
	f := Fixture{m = new(Model), scratch = scratch}
	init(f.m, instance)
	return f
}

@(private = "file")
fixture_free :: proc(f: Fixture) {
	free(f.m)
	delete(f.scratch)
}

@(private = "file")
base_input :: proc() -> Input {
	return Input {
		sample = Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
		budget = OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = BUDGET_BIT,
		ratio_mask = BUDGET_BIT,
		menu_mask = CHART_ELIGIBLE_MASK &~ BUDGET_BIT,
		show_cost = true,
		default_refresh = 60,
		now = uw.Instant{secs = 1_700_000_000},
	}
}

@(test)
lifecycle_errors :: proc(t: ^testing.T) {
	f := fixture_make(7)
	defer fixture_free(f)
	_, e := view(f.m)
	testing.expect_value(t, e, Error.Unpublished)
	inp := base_input()
	err, changes := update(f.m, &inp, f.scratch)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, changes, ALL_CHANGES)
	v, ve := view(f.m)
	testing.expect_value(t, ve, Error.None)
	testing.expect_value(t, v.generation, u64(1))
	testing.expect_value(t, v.title, "$2")
	testing.expect_value(t, len(v.entries), 63) // approval row absent
	// Equal projection keeps the generation.
	err, changes = update(f.m, &inp, f.scratch)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, changes, Changes{})
	v, _ = view(f.m)
	testing.expect_value(t, v.generation, u64(1))
	testing.expect_value(t, init(f.m, 9), Error.AlreadyInitialized)
	z := new(Model)
	defer free(z)
	testing.expect_value(t, init(z, 0), Error.InvalidInstance)
}

@(test)
summary_and_title :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_free(f)
	inp := base_input()
	update(f.m, &inp, f.scratch)
	v, _ := view(f.m)
	i := find_entry(&f.m.slots[f.m.slot], "budget_summary")
	testing.expect(t, i >= 0)
	testing.expect_value(t, v.entries[i].label, "Daily spent $2.50 / $10.00")
}

@(test)
stale_foreign_and_disabled_clicks :: proc(t: ^testing.T) {
	f := fixture_make(5)
	defer fixture_free(f)
	inp := base_input()
	update(f.m, &inp, f.scratch)
	v, _ := view(f.m)
	err, _, intent := activate(f.m, 6, v.generation, "refresh", f.scratch)
	testing.expect_value(t, err, Error.ForeignInstance)
	testing.expect_value(t, intent, Intent{})
	err, _, intent = activate(f.m, 5, v.generation + 1, "refresh", f.scratch)
	testing.expect_value(t, err, Error.StaleGeneration)
	err, _, _ = activate(f.m, 5, v.generation, "nope", f.scratch)
	testing.expect_value(t, err, Error.UnknownAction)
	err, _, _ = activate(f.m, 5, v.generation, "sep_top", f.scratch)
	testing.expect_value(t, err, Error.DisabledAction) // visible but not actionable
	// The sole checked pie cannot be removed.
	err, _, _ = activate(f.m, 5, v.generation, "pie_budget", f.scratch)
	testing.expect_value(t, err, Error.DisabledAction)
	v2, _ := view(f.m)
	testing.expect_value(t, v2.generation, v.generation)
}

@(test)
toggle_pie_advances_and_reversal_keeps_token_dead :: proc(t: ^testing.T) {
	f := fixture_make(5)
	defer fixture_free(f)
	inp := base_input()
	update(f.m, &inp, f.scratch)
	v, _ := view(f.m)
	g1 := v.generation
	err, ch, intent := activate(f.m, 5, g1, "pie_claude_5h", f.scratch)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, intent.kind, Intent_Kind.SetPieMask)
	testing.expect_value(t, intent.mask, BUDGET_BIT | 2)
	testing.expect(t, .Controls in ch)
	err, _, _ = activate(f.m, 5, g1, "pie_claude_5h", f.scratch)
	testing.expect_value(t, err, Error.StaleGeneration)
	v, _ = view(f.m)
	err, _, _ = activate(f.m, 5, v.generation, "pie_claude_5h", f.scratch)
	testing.expect_value(t, err, Error.None)
	v, _ = view(f.m)
	testing.expect_value(t, v.generation, g1 + 2)
	err, _, _ = activate(f.m, 5, g1, "pie_claude_5h", f.scratch)
	testing.expect_value(t, err, Error.StaleGeneration)
}

@(test)
quit_is_terminal :: proc(t: ^testing.T) {
	f := fixture_make(3)
	defer fixture_free(f)
	inp := base_input()
	update(f.m, &inp, f.scratch)
	before, _ := view(f.m)
	err, _, intent := activate(f.m, 3, before.generation, "quit", f.scratch)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, intent.kind, Intent_Kind.Quit)
	v, ve := view(f.m)
	testing.expect_value(t, ve, Error.None)
	testing.expect(t, v.closed)
	for e in v.entries {
		testing.expect(t, !e.enabled)
	}
	err, _, _ = activate(f.m, 3, v.generation, "quit", f.scratch)
	testing.expect_value(t, err, Error.Closed)
	err2, _ := update(f.m, &inp, f.scratch)
	testing.expect_value(t, err2, Error.Closed)
}

@(test)
generation_exhaustion_rejects_plus_one :: proc(t: ^testing.T) {
	f := fixture_make(3)
	defer fixture_free(f)
	inp := base_input()
	update(f.m, &inp, f.scratch)
	f.m.generation = max(u64)
	err, _, intent := activate(f.m, 3, max(u64), "quit", f.scratch)
	testing.expect_value(t, err, Error.GenerationExhausted)
	testing.expect_value(t, intent, Intent{})
	err, _, intent = activate(f.m, 3, max(u64), "refresh", f.scratch)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, intent.kind, Intent_Kind.Refresh)
}

@(test)
invalid_inputs_are_rejected_without_effect :: proc(t: ^testing.T) {
	f := fixture_make(3)
	defer fixture_free(f)
	inp := base_input()
	update(f.m, &inp, f.scratch)
	bad := base_input()
	bad.login_enabled = true
	bad.approval_required = true
	err, ch := update(f.m, &bad, f.scratch)
	testing.expect_value(t, err, Error.InvalidInput)
	testing.expect_value(t, ch, Changes{})
	bad = base_input()
	bad.pie_mask = 1 << 14
	err, _ = update(f.m, &bad, f.scratch)
	testing.expect_value(t, err, Error.InvalidInput)
	bad = base_input()
	bad.override_refresh = OptU32{true, 0}
	err, _ = update(f.m, &bad, f.scratch)
	testing.expect_value(t, err, Error.InvalidInput)
	short := f.scratch[:SCRATCH_BYTES - 1]
	err, _ = update(f.m, &inp, short)
	testing.expect_value(t, err, Error.InvalidScratch)
	v, _ := view(f.m)
	testing.expect_value(t, v.generation, u64(1))
}

@(test)
icon_pixels_both_scales :: proc(t: ^testing.T) {
	f := fixture_make(3)
	defer fixture_free(f)
	inp := base_input()
	inp.pie_mask = 1 << 1 | BUDGET_BIT
	update(f.m, &inp, f.scratch)
	v, _ := view(f.m)
	testing.expect(t, v.strip.w2 > 0)
	testing.expect_value(t, v.strip.w1 * 2, v.strip.w2)
	testing.expect_value(t, v.strip.h2, u32(36))
	testing.expect_value(t, len(v.strip.px2), int(v.strip.w2 * v.strip.h2 * 4))
	testing.expect_value(t, len(v.strip.px1), int(v.strip.w1 * v.strip.h1 * 4))
}

@(test)
downsample_blocks :: proc(t: ^testing.T) {
	// alpha sums 0 and 1020, and a mixed block.
	zero := reduce_block({1, 2, 3, 0}, {4, 5, 6, 0}, {7, 8, 9, 0}, {1, 1, 1, 0})
	testing.expect_value(t, zero, [4]u8{})
	full := reduce_block({10, 20, 30, 255}, {10, 20, 30, 255}, {10, 20, 30, 255}, {10, 20, 30, 255})
	testing.expect_value(t, full, [4]u8{10, 20, 30, 255})
	one := reduce_block({200, 0, 0, 1}, {0, 0, 0, 0}, {0, 0, 0, 0}, {0, 0, 0, 0})
	testing.expect_value(t, one, [4]u8{}) // A = (1+2)/4 = 0 -> transparent black
}

@(test)
bar_colors_threshold_neighbors :: proc(t: ^testing.T) {
	testing.expect_value(t, bar_color(15), [3]u8{239, 68, 68})
	testing.expect_value(t, bar_color(15.000000000000002), [3]u8{234, 179, 8})
	testing.expect_value(t, bar_color(35), [3]u8{234, 179, 8})
	testing.expect_value(t, bar_color(65), [3]u8{132, 204, 22})
	testing.expect_value(t, bar_color(65.00000000000001), [3]u8{34, 197, 94})
}

@(test)
budget_fraction_exact :: proc(t: ^testing.T) {
	f, ok := budget_fraction(uw.Decimal{mag = 25, scale = 1}, uw.Decimal{mag = 10})
	testing.expect(t, ok)
	testing.expect_value(t, f, 0.25)
	_, ok = budget_fraction(uw.Decimal{mag = 1}, uw.Decimal{})
	testing.expect(t, !ok)
	f, ok = budget_fraction(uw.Decimal{mag = 1, scale = 0}, uw.Decimal{mag = 3})
	testing.expect(t, ok)
	testing.expect_value(t, f, 1.0 / 3.0)
}

@(test)
nil_model_is_rejected_everywhere :: proc(t: ^testing.T) {
	testing.expect_value(t, init(nil, 1), Error.Uninitialized)
	invalidate(nil) // no-op
	_, e := view(nil)
	testing.expect_value(t, e, Error.Uninitialized)
	inp := base_input()
	err, _ := update(nil, &inp, nil)
	testing.expect_value(t, err, Error.Uninitialized)
	aerr, _, _ := activate(nil, 1, 1, "refresh", nil)
	testing.expect_value(t, aerr, Error.Uninitialized)
}

@(test)
banks_and_slots_hold_no_internal_pointers :: proc(t: ^testing.T) {
	f := fixture_make(3)
	defer fixture_free(f)
	inp := base_input()
	cmds := [1]CommandReport{{id = .Agy, label = "Gemini", default_command = "agy"}}
	inp.commands = cmds[:]
	inp.error = uw.OptString{true, "boom"}
	err, _ := update(f.m, &inp, f.scratch)
	testing.expect_value(t, err, Error.None)
	b := &f.m.banks[f.m.bank]
	testing.expect(t, raw_data(b.inp.providers) == nil && raw_data(b.inp.commands) == nil)
	testing.expect(t, raw_data(b.inp.error.value) == nil)
	testing.expect(t, raw_data(b.commands[0].label) == nil && raw_data(b.commands[0].default_command) == nil)
	// A bytewise copy of the model reads correctly after the next view.
	copy_m := new(Model)
	defer free(copy_m)
	copy_m^ = f.m^
	v, ve := view(copy_m)
	testing.expect_value(t, ve, Error.None)
	testing.expect_value(t, v.tooltip, "Warning: boom\nWarning: Gemini ('agy' not found in $PATH)")
	base := uintptr(copy_m)
	tp := uintptr(raw_data(v.tooltip))
	testing.expect(t, tp >= base && tp < base + size_of(Model))
}

@(test)
deferred_display_keeps_installed_model :: proc(t: ^testing.T) {
 f := fixture_make(5)
 defer fixture_free(f)
 inp := base_input()
 update(f.m, &inp, f.scratch)
 set_defer_display(f.m, true)
 v, _ := view(f.m)
 generation := v.generation
 err, changes, intent := activate(f.m, 5, generation, "cost_only", f.scratch)
 testing.expect_value(t, err, Error.None)
 testing.expect_value(t, changes, Changes{})
 testing.expect(t, intent.deferred_display)
 testing.expect_value(t, intent.origin_mask, inp.ratio_mask)
 testing.expect_value(t, intent.origin_cost_only, inp.cost_only)
 after, _ := view(f.m)
 testing.expect_value(t, after.generation, generation)
 err, _, _ = activate(f.m, 5, generation + 1, "cost_only", f.scratch)
 testing.expect_value(t, err, Error.StaleGeneration)
}
