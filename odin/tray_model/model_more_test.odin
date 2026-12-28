#+test
package tray_model

import "core:mem"
import "core:testing"
import uw "../usage_windows"

// Synthetic data only. Expected values come from the frozen design and from
// hand-derived vectors, never from production output.

@(private = "file")
Fix :: struct {
	m:       ^Model,
	scratch: []u8,
}

@(private = "file")
mk_fixture :: proc(instance: u64) -> Fix {
	scratch, alloc_err := mem.make_aligned([]u8, SCRATCH_BYTES + 64, SCRATCH_ALIGN)
	if alloc_err != nil {panic("scratch allocation failed")}
	f := Fix{m = new(Model), scratch = scratch}
	init(f.m, instance)
	return f
}

@(private = "file")
free_fixture :: proc(f: Fix) {
	free(f.m)
	delete(f.scratch)
}

// The usable scratch slice (exactly SCRATCH_BYTES).
@(private = "file")
scr :: proc(f: Fix) -> []u8 {
	return f.scratch[:SCRATCH_BYTES]
}

@(private = "file")
mk_input :: proc() -> Input {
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

@(private = "file")
entry_by_id :: proc(v: View, id: string) -> (Entry, bool) {
	for e in v.entries {
		if e.id == id {
			return e, true
		}
	}
	return Entry{}, false
}

@(private = "file")
expect_invalid :: proc(t: ^testing.T, f: Fix, inp: ^Input, what: string) {
	before, _ := view(f.m)
	err, ch := update(f.m, inp, scr(f))
	testing.expectf(t, err == .InvalidInput, "%s: got %v", what, err)
	testing.expectf(t, ch == Changes{}, "%s: changes %v", what, ch)
	after, _ := view(f.m)
	testing.expectf(t, after.generation == before.generation, "%s: generation moved", what)
}

// ------------------------------------------------------------ numerics

@(test)
signed_decimal_title_and_summary_vectors :: proc(t: ^testing.T) {
	Case :: struct {
		d:       uw.Decimal,
		title_q: u128,
		title_n: bool,
		summary: string,
	}
	cases := [?]Case {
		{uw.Decimal{mag = 9995, scale = 3}, 10, false, "$9.99"},
		{uw.Decimal{mag = 999, scale = 3}, 1, false, "$0.99"},
		{uw.Decimal{mag = 1259, scale = 3, neg = true}, 1, true, "$-1.25"},
		{uw.Decimal{mag = 1, scale = 3, neg = true}, 0, false, "$0.00"},
		{uw.Decimal{mag = 125, scale = 2, neg = true}, 1, true, "$-1.25"},
		{uw.Decimal{mag = 4, scale = 1, neg = true}, 0, false, "$-0.40"},
		{uw.Decimal{mag = 12, scale = 1}, 1, false, "$1.20"},
		{uw.Decimal{mag = 5, scale = 1}, 0, false, "$0.50"}, // tie to even 0
		{uw.Decimal{mag = 15, scale = 1}, 2, false, "$1.50"}, // tie to even 2
		{uw.Decimal{mag = 25, scale = 1}, 2, false, "$2.50"}, // tie to even 2
		{uw.Decimal{mag = 35, scale = 1}, 4, false, "$3.50"}, // tie to even 4
		{uw.Decimal{}, 0, false, "$0.00"},
	}
	for c in cases {
		testing.expect(t, uw.decimal_valid(c.d))
		q, neg := title_amount(c.d)
		testing.expectf(t, q == c.title_q && neg == c.title_n, "title %v: got %v %v", c.d, q, neg)
		buf: [64]u8
		p := Pool{buf = buf[:], ok = true}
		put_money(&p, c.d)
		testing.expectf(t, string(buf[:p.n]) == c.summary, "summary %v: got %s", c.d, string(buf[:p.n]))
	}
}

@(test)
decimal_extremes :: proc(t: ^testing.T) {
	big := uw.Decimal{mag = 79228162514264337593543950335}
	testing.expect(t, uw.decimal_valid(big))
	q, neg := title_amount(big)
	testing.expect(t, q == big.mag && !neg)
	cents, _ := cents_of(big)
	testing.expect(t, cents == big.mag * 100)
	tiny := uw.Decimal{mag = 1, scale = 28}
	testing.expect(t, uw.decimal_valid(tiny))
	q, neg = title_amount(tiny)
	testing.expect(t, q == 0 && !neg)
	cents, _ = cents_of(tiny)
	testing.expect(t, cents == 0)
	// Largest scale-28 value with 96-bit magnitude.
	wide := uw.Decimal{mag = 79228162514264337593543950335, scale = 28}
	testing.expect(t, uw.decimal_valid(wide))
	q, _ = title_amount(wide)
	testing.expect(t, q == 8) // 7.9228... rounds to 8
}

@(test)
f64_integer_text_vectors :: proc(t: ^testing.T) {
	Case :: struct {
		x:    f64,
		want: string,
	}
	sign_bit := u64(1) << 63
	neg_zero := transmute(f64)sign_bit
	cases := [?]Case {
		{0.0, "0"},
		{neg_zero, "-0"},
		{-0.1, "-0"},
		{0.5, "0"},
		{1.5, "2"},
		{2.5, "2"},
		{99.5, "100"},
		{0.4999, "0"},
		{1e15, "1000000000000000"},
		{5e-324, "0"},
		{-12.0, "-12"},
	}
	for c in cases {
		buf: [320]u8
		n := put_f64_round0(buf[:], 0, c.x)
		testing.expectf(t, n >= 0 && string(buf[:n]) == c.want, "%v: got %s", c.x, string(buf[:max(n, 0)]))
	}
	buf: [320]u8
	testing.expect_value(t, put_f64_round0(buf[:], 0, 1e308), 309)
	testing.expect_value(t, put_f64_round0(buf[:], 0, -1e308), 310)
	testing.expect_value(t, put_f64_round0(buf[:10], 0, 1e308), -1)
}

@(test)
percent_rounding_and_saturation :: proc(t: ^testing.T) {
	testing.expect_value(t, ratio_percent(0.125), i64(13)) // 12.5 -> away
	testing.expect_value(t, ratio_percent(0.0), i64(0))
	testing.expect_value(t, ratio_percent(-0.125), i64(-13))
	testing.expect_value(t, ratio_percent(1e300), max(i64))
	testing.expect_value(t, ratio_percent(-1e300), min(i64))
	testing.expect_value(t, round_away_i64(9223372036854775807.0), max(i64))
}

@(test)
countdown_partition_boundaries :: proc(t: ^testing.T) {
	Case :: struct {
		secs:         i128,
		kind:         Countdown_Kind,
		major, minor: u64,
	}
	cases := [?]Case {
		{-5, .Now, 0, 0},
		{0, .Now, 0, 0},
		{1, .LessThanMinute, 0, 0},
		{59, .LessThanMinute, 0, 0},
		{60, .Minutes, 1, 0},
		{3599, .Minutes, 59, 0},
		{3600, .Hours, 1, 0},
		{86399, .Hours, 23, 59},
		{86400, .Days, 1, 0},
		{86400 + 3600 * 5, .Days, 1, 5},
	}
	for c in cases {
		k, a, b := countdown_parts(c.secs)
		testing.expectf(t, k == c.kind && a == c.major && b == c.minor, "%v: got %v %v %v", c.secs, k, a, b)
	}
}

@(test)
utc_borrow_is_floor_of_nanosecond_difference :: proc(t: ^testing.T) {
	now := uw.Instant{100, 500_000_000}
	testing.expect_value(t, seconds_until(uw.Instant{101, 499_999_999}, now), i128(0)) // +0.999999999
	testing.expect_value(t, seconds_until(uw.Instant{101, 500_000_000}, now), i128(1))
	testing.expect_value(t, seconds_until(uw.Instant{102, 0}, now), i128(1)) // +1.5
	testing.expect_value(t, seconds_until(now, now), i128(0))
	testing.expect_value(t, seconds_until(uw.Instant{99, 0}, now), i128(0))
}

@(test)
local_time_midnight_leap_day_and_offsets :: proc(t: ^testing.T) {
	leap := uw.Instant{1_709_164_800, 0} // 2024-02-29T00:00:00Z
	day, sod, ok := local_split(leap, 0)
	testing.expect(t, ok && sod == 0)
	mo, dom := month_day(day)
	testing.expect(t, mo == 2 && dom == 29)
	day2, sod2, ok2 := local_split(leap, -1)
	testing.expect(t, ok2 && sod2 == 86399 && day2 == day - 1)
	mo, dom = month_day(day2)
	testing.expect(t, mo == 2 && dom == 28)
	_, sod3, ok3 := local_split(leap, MAX_OFFSET)
	testing.expect(t, ok3 && sod3 == u32(MAX_OFFSET))
	// Calendar domain edges are rejected.
	_, _, edge := local_split(uw.Instant{secs = min(i64)}, 0)
	testing.expect(t, !edge)
}

@(test)
reset_text_same_day_next_day_and_dst_offsets :: proc(t: ^testing.T) {
	now := uw.Instant{secs = 1_700_000_000} // 2023-11-14T22:13:20Z
	Case :: struct {
		reset: Stamp,
		want:  string,
	}
	cases := [?]Case {
		{Stamp{}, "Reset: -"},
		{Stamp{true, uw.Instant{secs = 1_700_000_000 + 5400}, 0}, "Reset: 23:43 (1h 30m)"},
		{Stamp{true, uw.Instant{secs = 1_700_000_000 + 172800 + 10800}, 0}, "Reset: 11/17 01:13 (2d 3h)"},
		// A different UTC offset for the reset moves it to the next local date.
		{Stamp{true, uw.Instant{secs = 1_700_000_000 + 3600}, 7200}, "Reset: 11/15 01:13 (1h)"},
		{Stamp{true, uw.Instant{secs = 1_700_000_000 - 10}, 0}, "Reset: 22:13 (now)"},
		{Stamp{true, uw.Instant{secs = 1_700_000_000 + 30}, 0}, "Reset: 22:13 (<1m)"},
	}
	for c in cases {
		buf: [96]u8
		p := Pool{buf = buf[:], ok = true}
		put_reset(&p, c.reset, now, 0)
		testing.expectf(t, string(buf[:p.n]) == c.want, "got %s want %s", string(buf[:p.n]), c.want)
	}
}

// ------------------------------------------------------------- lifecycle

@(test)
nil_span_with_positive_length_is_rejected :: proc(t: ^testing.T) {
	_, ok := span_of(nil, 1)
	testing.expect(t, !ok)
	_, ok = span_of(nil, 0)
	testing.expect(t, ok)
	_, ok = span_of(nil, -1)
	testing.expect(t, !ok)
	f := mk_fixture(2)
	defer free_fixture(f)
	inp := mk_input()
	inp.providers = mem.slice_ptr((^Provider)(nil), 1)
	inp.response_present = true
	err, ch := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.InvalidInput)
	testing.expect_value(t, ch, Changes{})
	err, _, _ = activate(f.m, 2, 1, "refresh", scr(f))
	testing.expect_value(t, err, Error.Unpublished)
}

@(test)
absent_payloads_are_never_retained :: proc(t: ^testing.T) {
	f := mk_fixture(2)
	defer free_fixture(f)
	secret := [?]u8{'s', 'e', 'c', 'r', 'e', 't'}
	inp := mk_input()
	inp.error = uw.OptString{false, string(secret[:])}
	cmds := [1]CommandReport{{id = .Agy, label = "Gemini", executable = true, default_command = "agy", configured_path = uw.OptString{false, string(secret[:])}}}
	inp.commands = cmds[:]
	provs := [1]Provider{{key = .Claude, weekly = Window{present = false, used = OptF64{true, 5}, reset = Stamp{false, uw.Instant{secs = 9}, 3}}}}
	inp.providers = provs[:]
	inp.response_present = true
	err, _ := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	b := &f.m.banks[f.m.bank]
	testing.expect_value(t, len(b.inp.error.value), 0)
	testing.expect_value(t, len(b.commands[0].configured_path.value), 0)
	testing.expect(t, b.providers[0].weekly == Window{})
	// Activating copies the bank; the copy is clean as well.
	v, _ := view(f.m)
	err2, _, _ := activate(f.m, 2, v.generation, "show_cost", scr(f))
	testing.expect_value(t, err2, Error.None)
	b2 := &f.m.banks[f.m.bank]
	testing.expect_value(t, len(b2.inp.error.value), 0)
	testing.expect_value(t, len(b2.commands[0].configured_path.value), 0)
}

@(test)
disjoint_instances_do_not_share_state :: proc(t: ^testing.T) {
	a := mk_fixture(10)
	b := mk_fixture(11)
	defer free_fixture(a)
	defer free_fixture(b)
	inp := mk_input()
	update(a.m, &inp, scr(a))
	_, e := view(b.m)
	testing.expect_value(t, e, Error.Unpublished)
	va, _ := view(a.m)
	err, _, _ := activate(b.m, 10, va.generation, "refresh", scr(b))
	testing.expect_value(t, err, Error.Unpublished)
	update(b.m, &inp, scr(b))
	err, _, _ = activate(b.m, 10, 1, "refresh", scr(b))
	testing.expect_value(t, err, Error.ForeignInstance)
}

@(test)
invalidate_is_idempotent_and_resets :: proc(t: ^testing.T) {
	f := mk_fixture(4)
	defer free_fixture(f)
	inp := mk_input()
	update(f.m, &inp, scr(f))
	f.m.generation = max(u64)
	invalidate(f.m)
	invalidate(f.m)
	_, e := view(f.m)
	testing.expect_value(t, e, Error.Uninitialized)
	err, _ := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.Uninitialized)
	err2, _, _ := activate(f.m, 4, 1, "refresh", scr(f))
	testing.expect_value(t, err2, Error.Uninitialized)
	// A fresh instance may be initialized again.
	testing.expect_value(t, init(f.m, 5), Error.None)
}

@(test)
poisoned_input_after_return_does_not_change_view :: proc(t: ^testing.T) {
	f := mk_fixture(2)
	defer free_fixture(f)
	buf := [?]u8{'a', 'b', 'c'}
	inp := mk_input()
	inp.error = uw.OptString{true, string(buf[:])}
	update(f.m, &inp, scr(f))
	buf = {'X', 'X', 'X'}
	v, _ := view(f.m)
	testing.expect_value(t, v.tooltip, "Warning: abc")
	testing.expect_value(t, v.title, "$2 !")
}

@(test)
scratch_misalignment_and_aliasing_are_rejected :: proc(t: ^testing.T) {
	f := mk_fixture(2)
	defer free_fixture(f)
	inp := mk_input()
	update(f.m, &inp, scr(f))
	v, _ := view(f.m)
	err, ch := update(f.m, &inp, f.scratch[1:1 + SCRATCH_BYTES])
	testing.expect_value(t, err, Error.InvalidScratch)
	testing.expect_value(t, ch, Changes{})
	err, ch = update(f.m, &inp, nil)
	testing.expect_value(t, err, Error.InvalidScratch)
	// An input range inside the scratch.
	bad := mk_input()
	bad.error = uw.OptString{true, string(f.scratch[:4])}
	err, _ = update(f.m, &bad, scr(f))
	testing.expect_value(t, err, Error.InvalidScratch)
	// An activation id inside the scratch.
	err2, _, _ := activate(f.m, 2, v.generation, string(f.scratch[:7]), scr(f))
	testing.expect_value(t, err2, Error.InvalidScratch)
	// Scratch that overlaps the model.
	overlap := mem.slice_ptr((^u8)(f.m), SCRATCH_BYTES)
	err, _ = update(f.m, &inp, overlap)
	testing.expect_value(t, err, Error.InvalidScratch)
	v2, _ := view(f.m)
	testing.expect_value(t, v2.generation, v.generation)
}

// ----------------------------------------------------------- validation

@(test)
every_validation_domain_is_rejected_without_effect :: proc(t: ^testing.T) {
	f := mk_fixture(3)
	defer free_fixture(f)
	ok_input := mk_input()
	update(f.m, &ok_input, scr(f))

	inp := mk_input()
	inp.sample.spend = uw.Decimal{mag = 10, scale = 1} // non canonical
	expect_invalid(t, f, &inp, "noncanonical spend")
	inp = mk_input()
	inp.budget.value = uw.Decimal{mag = 1, neg = true}
	expect_invalid(t, f, &inp, "negative budget")
	inp = mk_input()
	inp.cycle = uw.Cycle{kind = .CustomHours, hours = 0}
	expect_invalid(t, f, &inp, "custom hours zero")
	inp = mk_input()
	inp.cycle = uw.Cycle{kind = .Daily, hours = 3}
	expect_invalid(t, f, &inp, "daily with hours")
	inp = mk_input()
	inp.cycle = uw.Cycle{kind = uw.CycleKind(200)}
	expect_invalid(t, f, &inp, "bad cycle tag")
	inp = mk_input()
	provs := [2]Provider{{key = .Claude}, {key = .Claude}}
	inp.providers = provs[:]
	inp.response_present = true
	expect_invalid(t, f, &inp, "duplicate providers")
	inp = mk_input()
	inp.providers = provs[:1]
	expect_invalid(t, f, &inp, "providers without response")
	inp = mk_input()
	bad_key := [1]Provider{{key = ProviderKey(9)}}
	inp.providers = bad_key[:]
	inp.response_present = true
	expect_invalid(t, f, &inp, "provider key tag")
	inp = mk_input()
	bad_status := [1]Provider{{key = .Codex, status = Status(9)}}
	inp.providers = bad_status[:]
	inp.response_present = true
	expect_invalid(t, f, &inp, "status tag")
	inp = mk_input()
	bad_reset := [1]Provider{{key = .Codex, five_hour = Window{present = true, reset = Stamp{true, uw.Instant{0, 1_000_000_000}, 0}}}}
	inp.providers = bad_reset[:]
	inp.response_present = true
	expect_invalid(t, f, &inp, "reset nanos")
	inp = mk_input()
	bad_off := [1]Provider{{key = .Codex, weekly = Window{present = true, reset = Stamp{true, uw.Instant{}, 86400}}}}
	inp.providers = bad_off[:]
	inp.response_present = true
	expect_invalid(t, f, &inp, "reset offset")
	inp = mk_input()
	bad_credit := [1]Provider{{key = .Kiro, credits = Credits{present = true, reset = Stamp{true, uw.Instant{secs = max(i64)}, 0}}}}
	inp.providers = bad_credit[:]
	inp.response_present = true
	expect_invalid(t, f, &inp, "credit reset outside calendar")
	inp = mk_input()
	inp.error = uw.OptString{true, "a\x00b"}
	expect_invalid(t, f, &inp, "NUL in error")
	inp = mk_input()
	inp.error = uw.OptString{true, "\xff"}
	expect_invalid(t, f, &inp, "bad utf-8")
	long := make([]u8, 4097)
	defer delete(long)
	for &c in long {
		c = 'a'
	}
	inp = mk_input()
	inp.error = uw.OptString{true, string(long)}
	expect_invalid(t, f, &inp, "error too long")
	cmd := [1]CommandReport{{id = .Agy, label = "", default_command = "agy"}}
	inp = mk_input()
	inp.commands = cmd[:]
	expect_invalid(t, f, &inp, "empty label")
	cmd = {{id = .Agy, label = "L", default_command = ""}}
	expect_invalid(t, f, &inp, "empty default command")
	cmd = {{id = .Agy, label = "L", default_command = "c", configured_path = uw.OptString{true, ""}}}
	expect_invalid(t, f, &inp, "empty configured path")
	cmd = {{id = CommandId(9), label = "L", default_command = "c"}}
	expect_invalid(t, f, &inp, "command id tag")
	dup := [2]CommandReport{{id = .Agy, label = "L", default_command = "c"}, {id = .Agy, label = "M", default_command = "d"}}
	inp.commands = dup[:]
	expect_invalid(t, f, &inp, "duplicate command")
	label257 := make([]u8, 257)
	defer delete(label257)
	for &c in label257 {
		c = 'l'
	}
	cmd = {{id = .Agy, label = string(label257), default_command = "c"}}
	inp.commands = cmd[:]
	expect_invalid(t, f, &inp, "label 257 bytes")
	inp = mk_input()
	inp.now = uw.Instant{0, 1_000_000_000}
	expect_invalid(t, f, &inp, "now nanos")
	inp = mk_input()
	inp.now_offset = 86400
	expect_invalid(t, f, &inp, "now offset")
	inp = mk_input()
	inp.now_offset = -86400
	expect_invalid(t, f, &inp, "now offset negative")
	inp = mk_input()
	inp.pie_mask = 1 << 14
	expect_invalid(t, f, &inp, "pie bit 14")
	inp = mk_input()
	inp.ratio_mask = 1 << 14
	expect_invalid(t, f, &inp, "ratio bit 14")
	inp = mk_input()
	inp.menu_mask = 1 << 31
	expect_invalid(t, f, &inp, "menu bit 31")
	inp = mk_input()
	inp.override_refresh = OptU32{true, 0}
	expect_invalid(t, f, &inp, "override zero")
	inp = mk_input()
	inp.login_enabled = true
	inp.approval_required = true
	expect_invalid(t, f, &inp, "both login flags")
	// An absent option's payload is ignored.
	inp = mk_input()
	inp.override_refresh = OptU32{false, 0}
	inp.budget = OptDecimal{false, uw.Decimal{mag = 1, neg = true}}
	err, _ := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
}

@(test)
capacity_boundaries_with_multibyte_strings :: proc(t: ^testing.T) {
	f := mk_fixture(3)
	defer free_fixture(f)
	// 2048 two-byte characters fill the 4096 byte error exactly.
	err_buf := make([]u8, 4096)
	defer delete(err_buf)
	for i := 0; i < 4096; i += 2 {
		err_buf[i], err_buf[i + 1] = 0xC3, 0xA9
	}
	label := make([]u8, 256)
	defer delete(label)
	for i := 0; i < 256; i += 2 {
		label[i], label[i + 1] = 0xC3, 0xA9
	}
	path := make([]u8, 2048)
	defer delete(path)
	for &c in path {
		c = 'p'
	}
	cmds: [5]CommandReport
	for i in 0 ..< 5 {
		cmds[i] = CommandReport {
			id              = CommandId(i),
			label           = string(label),
			default_command = string(label),
			configured_path = uw.OptString{true, string(path)},
		}
	}
	inp := mk_input()
	inp.error = uw.OptString{true, string(err_buf)}
	inp.commands = cmds[:]
	err, _ := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	v, _ := view(f.m)
	testing.expect_value(t, len(v.tooltip), 4105 + 5 * (1 + 9 + 256 + 2 + 16 + 2048 + 2))
	testing.expect(t, f.m.banks[f.m.bank].used == BANK_STR_BYTES) // exact fit
	cmds[4].label = string(label[:254]) // shorter is fine
	err, _ = update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	// The scratch is exactly SCRATCH_BYTES; one short is rejected.
	err, _ = update(f.m, &inp, f.scratch[:SCRATCH_BYTES - 1])
	testing.expect_value(t, err, Error.InvalidScratch)
}

// ---------------------------------------------------- selections and menu

@(test)
all_1024_pie_masks_and_toggles :: proc(t: ^testing.T) {
	f := mk_fixture(9)
	defer free_fixture(f)
	for s in 0 ..< 1024 {
		mask: u32
		for i in 0 ..< CHART_COUNT {
			if s & (1 << u32(i)) != 0 {
				mask |= CHARTS[i].bit
			}
		}
		inp := mk_input()
		inp.menu_mask = 0 // no gauges: keeps 2000 renders cheap
		inp.pie_mask = mask | (CHART_LEGACY_MASK if s & 1 == 1 else 0)
		inp.ratio_mask = mask
		err, _ := update(f.m, &inp, scr(f))
		testing.expectf(t, err == .None, "mask %x: %v", mask, err)
		want := mask if mask != 0 else BUDGET_BIT
		count := 0
		for i in 0 ..< CHART_COUNT {
			if want & CHARTS[i].bit != 0 {
				count += 1
			}
		}
		v, _ := view(f.m)
		for i in 0 ..< 10 {
			e, found := entry_by_id(v, CHARTS[i].pie)
			on := want & CHARTS[i].bit != 0
			testing.expectf(t, found && e.checked == on && e.enabled == !(on && count == 1), "mask %x pie %d", mask, i)
			r, rfound := entry_by_id(v, CHARTS[i].ratio)
			rwant := mask & CHARTS[i].bit != 0
			testing.expectf(t, rfound && r.checked == rwant && r.enabled, "mask %x ratio %d", mask, i)
		}
		// Toggling the first enabled pie yields the symmetric difference.
		for i in 0 ..< 10 {
			if i % 3 != s % 3 {
				continue
			}
			e, _ := entry_by_id(v, CHARTS[i].pie)
			if !e.enabled {
				continue
			}
			err2, _, intent := activate(f.m, 9, v.generation, CHARTS[i].pie, scr(f))
			testing.expect_value(t, err2, Error.None)
			testing.expect_value(t, intent.kind, Intent_Kind.SetPieMask)
			testing.expect_value(t, intent.mask, want ~ CHARTS[i].bit)
			v2, _ := view(f.m)
			e2, _ := entry_by_id(v2, CHARTS[i].pie)
			testing.expect(t, e2.checked == !e.checked)
			break
		}
	}
}

@(test)
ordered_entries_and_unique_ids :: proc(t: ^testing.T) {
	f := mk_fixture(9)
	defer free_fixture(f)
	inp := mk_input()
	inp.response_present = true
	inp.approval_required = true
	err, _ := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	v, _ := view(f.m)
	head := [?]string{"open_dashboard", "refresh", "open_settings", "sep_top", "budget_summary", "sep_claude", "vendor_hdr_claude"}
	for id, i in head {
		testing.expectf(t, v.entries[i].id == id, "entry %d is %s", i, v.entries[i].id)
	}
	n := len(v.entries)
	testing.expect_value(t, v.entries[n - 1].id, "quit")
	testing.expect_value(t, v.entries[n - 2].id, "sep_bottom")
	testing.expect_value(t, v.entries[n - 3].id, "ratio_muse_weekly")
	for a in 0 ..< n {
		for b in a + 1 ..< n {
			testing.expectf(t, v.entries[a].id != v.entries[b].id, "duplicate id %s", v.entries[a].id)
		}
		e := v.entries[a]
		if e.kind == .Separator {
			testing.expect(t, e.label == "" && !e.enabled && !e.checked)
		}
		if e.kind == .Gauge {
			testing.expect_value(t, len(e.image.px2), BAR2_BYTES)
			testing.expect_value(t, len(e.image.px1), BAR1_BYTES)
		}
	}
	lg, _ := entry_by_id(v, "launch_at_login")
	ap, found := entry_by_id(v, "launch_approval")
	testing.expect(t, found && !ap.enabled && !lg.enabled)
	err2, _, _ := activate(f.m, 9, v.generation, "launch_at_login", scr(f))
	testing.expect_value(t, err2, Error.DisabledAction)
	err2, _, _ = activate(f.m, 9, v.generation, "launch_approval", scr(f))
	testing.expect_value(t, err2, Error.DisabledAction)
	// Not required: the row disappears and the toggle requests the opposite.
	inp.approval_required = false
	update(f.m, &inp, scr(f))
	v, _ = view(f.m)
	_, found = entry_by_id(v, "launch_approval")
	testing.expect(t, !found)
	err3, ch, intent := activate(f.m, 9, v.generation, "launch_at_login", scr(f))
	testing.expect_value(t, err3, Error.None)
	testing.expect_value(t, ch, Changes{})
	testing.expect_value(t, intent, Intent{kind = .SetLaunchAtLogin, flag = true})
	v2, _ := view(f.m)
	testing.expect_value(t, v2.generation, v.generation)
}

@(test)
coupled_budget_controls_for_every_imported_pair :: proc(t: ^testing.T) {
	for ratio_budget in 0 ..< 2 {
		for cost_only in 0 ..< 2 {
			for control in ([2]string{"cost_only", "ratio_budget"}) {
				f := mk_fixture(6)
				inp := mk_input()
				inp.ratio_mask = BUDGET_BIT if ratio_budget == 1 else 0
				inp.cost_only = cost_only == 1
				inp.pie_mask = 1 << 1 // keep Budget out of the pies
				update(f.m, &inp, scr(f))
				v, _ := view(f.m)
				bon := ratio_budget == 1 && cost_only == 0
				co, _ := entry_by_id(v, "cost_only")
				rb, _ := entry_by_id(v, "ratio_budget")
				testing.expect_value(t, co.checked, !bon)
				testing.expect_value(t, rb.checked, bon)
				err, _, intent := activate(f.m, 6, v.generation, control, scr(f))
				testing.expect_value(t, err, Error.None)
				testing.expect_value(t, intent.kind, Intent_Kind.SetBudgetDisplay)
				testing.expect_value(t, intent.flag, bon)
				want_mask := (inp.ratio_mask &~ BUDGET_BIT) if bon else (inp.ratio_mask | BUDGET_BIT)
				testing.expect_value(t, intent.mask, want_mask)
				v2, _ := view(f.m)
				co2, _ := entry_by_id(v2, "cost_only")
				rb2, _ := entry_by_id(v2, "ratio_budget")
				testing.expect_value(t, rb2.checked, !bon)
				testing.expect_value(t, co2.checked, bon)
				testing.expect_value(t, v2.generation, v.generation + 1)
				sc, _ := entry_by_id(v2, "show_cost")
				testing.expect(t, sc.checked) // show_cost is untouched
				free_fixture(f)
			}
		}
	}
}

@(test)
dashboard_reopen_keeps_old_tokens_dead :: proc(t: ^testing.T) {
	f := mk_fixture(6)
	defer free_fixture(f)
	inp := mk_input()
	update(f.m, &inp, scr(f))
	v0, _ := view(f.m)
	d0, _ := entry_by_id(v0, "open_dashboard")
	testing.expect_value(t, d0.label, "Dashboard")
	err, changes, intent := activate(f.m, 6, v0.generation, "open_dashboard", scr(f))
	testing.expect_value(t, err, Error.None)
	testing.expect(t, changes == Changes{.Controls})
	testing.expect_value(t, intent.kind, Intent_Kind.OpenDashboard)
	v1, _ := view(f.m)
	d1, _ := entry_by_id(v1, "open_dashboard")
	testing.expect_value(t, d1.label, "Dashboard")
	err, changes, intent = activate(f.m, 6, v1.generation, "open_dashboard", scr(f))
	testing.expect_value(t, err, Error.None)
	testing.expect(t, changes == Changes{.Controls})
	testing.expect_value(t, intent.kind, Intent_Kind.OpenDashboard)
	v2, _ := view(f.m)
	testing.expect(t, v2.generation == v0.generation + 2)
	err, _, _ = activate(f.m, 6, v0.generation, "open_dashboard", scr(f))
	testing.expect_value(t, err, Error.StaleGeneration)
}

@(test)
custom_refresh_and_clear_override :: proc(t: ^testing.T) {
	f := mk_fixture(6)
	defer free_fixture(f)
	inp := mk_input()
	inp.override_refresh = OptU32{true, 60} // equal to the default stays custom
	update(f.m, &inp, scr(f))
	v, _ := view(f.m)
	u, _ := entry_by_id(v, "use_default_refresh")
	testing.expect(t, u.enabled && !u.checked)
	r, _ := entry_by_id(v, "refresh_interval")
	testing.expect_value(t, r.label, "Every 60 seconds")
	err, ch, intent := activate(f.m, 6, v.generation, "use_default_refresh", scr(f))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, intent.kind, Intent_Kind.ClearRefreshOverride)
	testing.expect(t, .Controls in ch && .Structure in ch)
	v2, _ := view(f.m)
	u2, _ := entry_by_id(v2, "use_default_refresh")
	testing.expect(t, !u2.enabled && u2.checked)
	err, _, _ = activate(f.m, 6, v2.generation, "use_default_refresh", scr(f))
	testing.expect_value(t, err, Error.DisabledAction)
	// A default of zero is floored at one second.
	inp = mk_input()
	inp.default_refresh = 0
	update(f.m, &inp, scr(f))
	v3, _ := view(f.m)
	r3, _ := entry_by_id(v3, "refresh_interval")
	testing.expect_value(t, r3.label, "Every 1 seconds")
}

@(test)
zero_delta_actions_keep_generation_and_emit_intents :: proc(t: ^testing.T) {
	f := mk_fixture(6)
	defer free_fixture(f)
	inp := mk_input()
	update(f.m, &inp, scr(f))
	v, _ := view(f.m)
	for id in ([2]string{"refresh", "open_settings"}) {
		err, ch, intent := activate(f.m, 6, v.generation, id, scr(f))
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, ch, Changes{})
		testing.expect(t, intent.kind != .None)
	}
	v2, _ := view(f.m)
	testing.expect_value(t, v2.generation, v.generation)
	// Non-actionable visible rows are disabled, absent ones unknown.
	err, _, _ := activate(f.m, 6, v.generation, "budget_summary", scr(f))
	testing.expect_value(t, err, Error.DisabledAction)
	err, _, _ = activate(f.m, 6, v.generation, "refresh_interval", scr(f))
	testing.expect_value(t, err, Error.DisabledAction)
	err, _, _ = activate(f.m, 6, v.generation, "Refresh", scr(f))
	testing.expect_value(t, err, Error.UnknownAction) // case sensitive
	err, _, _ = activate(f.m, 6, v.generation, "", scr(f))
	testing.expect_value(t, err, Error.UnknownAction)
}

@(test)
late_failure_rolls_back_and_hidden_input_is_revealed_later :: proc(t: ^testing.T) {
	f := mk_fixture(6)
	defer free_fixture(f)
	inp := mk_input()
	update(f.m, &inp, scr(f))
	f.m.generation = max(u64)
	changed := mk_input()
	changed.cycle = uw.Cycle{kind = .Weekly}
	err, ch := update(f.m, &changed, scr(f))
	testing.expect_value(t, err, Error.GenerationExhausted)
	testing.expect_value(t, ch, Changes{})
	v, _ := view(f.m)
	testing.expect_value(t, v.generation, max(u64))
	s, _ := entry_by_id(v, "budget_summary")
	testing.expect_value(t, s.label, "Daily spent $2.50 / $10.00")
	// The unchanged replacement is still accepted.
	err, ch = update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ch, Changes{})
	// Hidden-input rollback after a late failure lives in model_edge_test.odin.
}

@(test)
hidden_changes_preserve_the_token :: proc(t: ^testing.T) {
	f := mk_fixture(6)
	defer free_fixture(f)
	inp := mk_input()
	inp.menu_mask = 0
	provs := [1]Provider{{key = .Claude, weekly = Window{present = true, used = OptF64{true, 10}, remaining = OptF64{true, 90}}}}
	inp.providers = provs[:]
	inp.response_present = true
	update(f.m, &inp, scr(f))
	v, _ := view(f.m)
	// remaining and used change, but nothing visible depends on them.
	provs[0].weekly.remaining = OptF64{true, 20}
	provs[0].weekly.used = OptF64{true, 80}
	err, ch := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ch, Changes{.Diagnostics})
	// Diagnostics are visible, so only that bit moves. Without them nothing does.
	provs[0].weekly.used = OptF64{false, 0}
	update(f.m, &inp, scr(f))
	v1, _ := view(f.m)
	provs[0].weekly.remaining = OptF64{true, 21}
	err, ch = update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ch, Changes{})
	v2, _ := view(f.m)
	testing.expect_value(t, v2.generation, v1.generation)
	_ = v
	// The hidden value is revealed by a later menu_mask change.
	inp.menu_mask = CHARTS[2].bit
	err, ch = update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	testing.expect(t, ch != Changes{})
	v3, _ := view(f.m)
	g, found := entry_by_id(v3, "vendor_gauge_claude_weekly")
	testing.expect(t, found)
	testing.expect_value(t, g.label, " 21% /W")
}

@(test)
dirty_bits_individually :: proc(t: ^testing.T) {
	// Each case starts from the same base and changes one thing.
	Mut :: enum {
		Title,
		Summary,
		Controls,
		StripKeyOnly,
		Diagnostics,
		VendorRows,
		Tooltip,
	}
	for mut in Mut {
		f := mk_fixture(8)
		base := mk_input()
		base.sample.spend = uw.Decimal{mag = 24, scale = 1}
		provs := [1]Provider{{key = .Claude, weekly = Window{present = true, used = OptF64{true, 10}, remaining = OptF64{true, 90}}}}
		base.providers = provs[:]
		base.response_present = true
		err, _ := update(f.m, &base, scr(f))
		testing.expect_value(t, err, Error.None)
		next := base
		want: Changes
		switch mut {
		case .Title:
			next.show_cost = false
			want = {.Title, .Controls}
		case .Summary:
			next.cycle = uw.Cycle{kind = .Weekly}
			want = {.BudgetSummary}
		case .Controls:
			next.default_refresh = 61
			want = {.Controls}
		case .StripKeyOnly:
			next.sample.spend = uw.Decimal{mag = 2401, scale = 3}
			want = {.StripKey}
		case .Diagnostics:
			provs[0].weekly.used = OptF64{true, 11}
			want = {.Diagnostics}
		case .VendorRows:
			provs[0].weekly.remaining = OptF64{true, 80}
			want = {.VendorRows}
		case .Tooltip:
			next.error = uw.OptString{true, "x"}
			want = {.Title, .Tooltip, .StripKey, .Structure}
		}
		next_err, ch := update(f.m, &next, scr(f))
		testing.expect_value(t, next_err, Error.None)
		testing.expectf(t, ch == want, "%v: got %v want %v", mut, ch, want)
		free_fixture(f)
	}
}

@(test)
provider_rows_titles_and_tooltips :: proc(t: ^testing.T) {
	f := mk_fixture(8)
	defer free_fixture(f)
	inp := mk_input()
	inp.response_present = true
	provs := [1]Provider {
		{
			key = .Claude,
			status = .Stale,
			weekly = Window{present = true, used = OptF64{true, 24.6}, remaining = OptF64{true, 75.4}, reset = Stamp{true, uw.Instant{secs = 1_700_000_000 + 5400}, 0}},
		},
	}
	inp.providers = provs[:]
	cmds := [2]CommandReport {
		{id = .Agy, label = "Gemini CLI", default_command = "agy", configured_path = uw.OptString{true, "/x/agy"}},
		{id = .Codex, label = "Codex", default_command = "codex"},
	}
	inp.commands = cmds[:]
	inp.error = uw.OptString{true, "boom"}
	err, _ := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	v, _ := view(f.m)
	testing.expect_value(t, v.title, "$2 !")
	testing.expect_value(t, v.tooltip, "Warning: boom\nWarning: Gemini CLI (cannot execute '/x/agy')\nWarning: Codex ('codex' not found in $PATH)")
	testing.expect_value(t, v.diagnostics, "Claude Code weekly: 25%")
	h, _ := entry_by_id(v, "vendor_hdr_claude")
	testing.expect_value(t, h.label, "Claude Code — Stale")
	g, _ := entry_by_id(v, "vendor_gauge_claude_weekly")
	testing.expect_value(t, g.label, " 75% /W")
	r, _ := entry_by_id(v, "vendor_reset_claude_weekly")
	testing.expect_value(t, r.label, "Reset: 23:43 (1h 30m)")
	gm, _ := entry_by_id(v, "vendor_gauge_claude_5h")
	testing.expect_value(t, gm.label, " ‒‒% /5h")
	hc, _ := entry_by_id(v, "vendor_hdr_codex")
	testing.expect_value(t, hc.label, "Codex — Unavailable") // missing in a present response
	// Without a response the header is plain.
	inp.response_present = false
	inp.providers = nil
	update(f.m, &inp, scr(f))
	v, _ = view(f.m)
	hc, _ = entry_by_id(v, "vendor_hdr_codex")
	testing.expect_value(t, hc.label, "Codex")
	// Title forms.
	inp.error = uw.OptString{}
	inp.sample = Sample{}
	update(f.m, &inp, scr(f))
	v, _ = view(f.m)
	testing.expect_value(t, v.title, "$—")
	inp.error = uw.OptString{true, ""}
	update(f.m, &inp, scr(f))
	v, _ = view(f.m)
	testing.expect_value(t, v.title, "$!") // a present empty error is still a warning
	inp.show_cost = false
	update(f.m, &inp, scr(f))
	v, _ = view(f.m)
	testing.expect_value(t, v.title, "")
	s, _ := entry_by_id(v, "budget_summary")
	testing.expect_value(t, s.label, "Daily usage unavailable")
}

@(test)
quit_twice_and_exhausted_quit :: proc(t: ^testing.T) {
	f := mk_fixture(6)
	defer free_fixture(f)
	inp := mk_input()
	update(f.m, &inp, scr(f))
	v, _ := view(f.m)
	err, _, _ := activate(f.m, 6, v.generation, "quit", scr(f))
	testing.expect_value(t, err, Error.None)
	v2, _ := view(f.m)
	testing.expect_value(t, v2.generation, v.generation + 1)
	next_err, ch, intent := activate(f.m, 6, v2.generation, "quit", scr(f))
	testing.expect_value(t, next_err, Error.Closed)
	testing.expect_value(t, ch, Changes{})
	testing.expect_value(t, intent, Intent{})
}

// -------------------------------------------------------------- pixels

@(private = "file")
Render :: struct {
	planes: [PLANES_BYTES]u8,
	out2:   [STRIP_MAX_W * STRIP_H * 4]u8,
	out1:   [STRIP_MAX_W * STRIP_H]u8,
}

@(private = "file")
fbits :: proc(x: f64) -> u64 {
	return transmute(u64)x
}

@(private = "file")
label_item :: proc(chart: u8, icon: bool, text: string, frac: f64, has_frac: bool) -> StripItem {
	it := StripItem {
		chart     = chart,
		show_icon = icon,
		has_frac  = has_frac,
		frac      = transmute(u64)frac,
	}
	for i in 0 ..< len(text) {
		it.label[i] = text[i]
	}
	it.label_len = u8(len(text))
	it.has_label = len(text) > 0
	return it
}

@(private = "file")
alpha_at :: proc(buf: []u8, width, x, y: int) -> u8 {
	return buf[(y * width + x) * 4 + 3]
}

// Independent 2x2 reduction written from the specification.
@(private = "file")
reduce_ref :: proc(src: []u8, w, h: int, dst: []u8) {
	for y in 0 ..< h / 2 {
		for x in 0 ..< w / 2 {
			s: u32
			c: [3]u32
			for dy in 0 ..< 2 {
				for dx in 0 ..< 2 {
					i := ((2 * y + dy) * w + 2 * x + dx) * 4
					a := u32(src[i + 3])
					s += a
					for k in 0 ..< 3 {
						c[k] += u32(src[i + k]) * a
					}
				}
			}
			o := (y * (w / 2) + x) * 4
			A := (s + 2) / 4
			if A == 0 {
				for k in 0 ..< 4 {
					dst[o + k] = 0
				}
				continue
			}
			for k in 0 ..< 3 {
				dst[o + k] = u8((c[k] + s / 2) / s)
			}
			dst[o + 3] = u8(A)
		}
	}
}

@(test)
strip_layout_dedup_and_glyph_alpha :: proc(t: ^testing.T) {
	r := new(Render)
	defer free(r)
	empty: StripKey
	testing.expect_value(t, render_strip(&empty, r.planes[:], r.out2[:], r.out1[:]), 0)
	key: StripKey
	key.n = 2
	key.items[0] = label_item(1, true, "45%", 0.45, true)
	key.items[1] = label_item(0, false, "--", 0, false)
	w := render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
	testing.expect_value(t, w, 134)
	// Items are drawn in chart order whatever the input order: Budget's "--"
	// sits at 6..30 and Claude 5h's "45%" at 98..134.
	ink_dash, ink_pct, edge_pct := false, false, false
	for y in 0 ..< STRIP_H {
		for x in 6 ..< 30 {
			a := alpha_at(r.out2[:], w, x, y)
			ink_dash ||= a == 255
		}
		for x in 98 ..< 134 {
			a := alpha_at(r.out2[:], w, x, y)
			ink_pct ||= a == 255
			edge_pct ||= x >= 122 && a > 0 && a < 255
		}
	}
	testing.expect(t, ink_dash && ink_pct && edge_pct)
	// RGB of the 2x strip is black everywhere.
	for i in 0 ..< w * STRIP_H {
		testing.expect(t, r.out2[i * 4] == 0 && r.out2[i * 4 + 1] == 0 && r.out2[i * 4 + 2] == 0)
	}
	// 1x equals the independent reduction.
	ref := make([]u8, w * STRIP_H)
	defer delete(ref)
	reduce_ref(r.out2[:w * STRIP_H * 4], w, STRIP_H, ref)
	testing.expect(t, mem.compare(ref, r.out1[:w * STRIP_H]) == 0)
}

@(test)
percentage_strip_width_and_alignment_survive_digit_changes :: proc(t: ^testing.T) {
	r, err := new(Render)
	if !testing.expect(t, err == nil) {return}
	defer free(r)
	inp := mk_input()
	inp.budget.value = uw.Decimal{mag = 100}
	inp.ratio_mask |= CHARTS[1].bit
	inp.system = System_Input{cpu_present = true, mem_present = true, mem_total = 100, strip = 10}
	providers := [1]Provider{{key = .Claude, five_hour = Window{present = true}}}
	inp.providers = providers[:]

	// Budget, Claude, CPU and memory each use 36 icon pixels, 6 gap
	// pixels and 4 tabular glyphs. Adjacent items are 14 pixels apart.
	WIDTH :: 402
	for percent in ([4]u8{9, 10, 99, 100}) {
		inp.sample.spend = uw.Decimal{mag = u128(100 - percent)}
		providers[0].five_hour.remaining = OptF64{true, f64(percent)}
		inp.system.cpu_pct = percent
		inp.system.mem_used = u64(percent)
		key := build_key(&inp)
		w := render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
		if !testing.expectf(t, w == WIDTH, "%d%% strip width: got %d, want %d", percent, w, WIDTH) {continue}
		for start in ([4]int{78, 182, 286, 390}) {
			for y in 0 ..< 18 {
				for x in 0 ..< 12 {
					testing.expect_value(t, alpha_at(r.out2[:], w, start + x, 9 + y), RATIO_ALPHA[10][y][x])
				}
			}
		}
	}
}

@(test)
fractional_budget_label_draws_decimal_point :: proc(t: ^testing.T) {
	r := new(Render)
	defer free(r)
	key: StripKey
	key.n = 1
	key.items[0] = label_item(0, false, "12.5%", 0.125, true)
	w := render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
	testing.expect_value(t, w, 66)
	// Decimal point in the third cell, aligned with the baseline.
	testing.expect_value(t, alpha_at(r.out2[:], w, 35, 24), u8(255))
	testing.expect_value(t, alpha_at(r.out2[:], w, 34, 24), u8(255))
	testing.expect_value(t, alpha_at(r.out2[:], w, 30, 24), u8(0))
	testing.expect_value(t, alpha_at(r.out2[:], w, 36, 20), u8(0))
}

@(test)
maximum_strip_width_fits_exactly :: proc(t: ^testing.T) {
	r := new(Render)
	defer free(r)
	key: StripKey
	key.n = CHART_COUNT
	text := "123456789012345678901" // 21 characters
	testing.expect_value(t, len(text), 21)
	for i in 0 ..< CHART_COUNT {
		key.items[i] = label_item(u8(i), true, text, 0.5, true)
	}
	w := render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
	testing.expect(t, w <= STRIP_MAX_W)
	testing.expect_value(t, w, 3682)
	// Exact-size output buffers are enough.
	exact2 := make([]u8, w * STRIP_H * 4)
	defer delete(exact2)
	exact1 := make([]u8, w * STRIP_H)
	defer delete(exact1)
	testing.expect_value(t, render_strip(&key, r.planes[:], exact2, exact1), w)
	testing.expect(t, mem.compare(exact2, r.out2[:w * STRIP_H * 4]) == 0)
	for i in 0 ..< 2 {
		key.system[i] = System_Strip_Item{show_icon = true, has_data = true, pct = 100, has_label = true, label_len = 4, label = {'1', '0', '0', '%'}}
	}
	w = render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
	testing.expect_value(t, STRIP_MAX_W, 3890)
	testing.expect_value(t, w, STRIP_MAX_W)
}

@(test)
budget_variants_are_distinct_and_warnings_are_equivalent :: proc(t: ^testing.T) {
	r := new(Render)
	defer free(r)
	// The frozen six: 0.0, 0.5, 1.0, unknown, unset, warning; plus
	// unavailable == warning.
	imgs: [7][ART_N * ART_N]u8
	variants: [7]StripKey
	for i in 0 ..< 7 {
		variants[i].n = 1
	}
	variants[0].items[0] = StripItem{chart = 0, show_icon = true, has_frac = true, frac = fbits(0.0)}
	variants[1].items[0] = StripItem{chart = 0, show_icon = true, has_frac = true, frac = fbits(0.5)}
	variants[2].items[0] = StripItem{chart = 0, show_icon = true, has_frac = true, frac = fbits(1.0)}
	variants[3].items[0] = StripItem{chart = 0, show_icon = true, unknown = true}
	variants[4].items[0] = StripItem{chart = 0, show_icon = true, unset = true}
	variants[5].warnings = true
	variants[5].items[0] = StripItem{chart = 0, show_icon = true}
	variants[6].unavailable = true
	variants[6].items[0] = StripItem{chart = 0, show_icon = true}
	for i in 0 ..< 7 {
		w := render_strip(&variants[i], r.planes[:], r.out2[:], r.out1[:])
		testing.expect_value(t, w, 36)
		for k in 0 ..< ART_N * ART_N {
			imgs[i][k] = r.out2[k * 4 + 3]
		}
	}
	for a in 0 ..< 6 {
		for b in a + 1 ..< 6 {
			testing.expectf(t, imgs[a] != imgs[b], "variants %d and %d are identical", a, b)
		}
	}
	testing.expect(t, imgs[5] == imgs[6]) // warning equivalence
}

@(test)
provider_badge_alpha_probe :: proc(t: ^testing.T) {
	r := new(Render)
	defer free(r)
	normal, badged, unavailable: [ART_N * ART_N]u8
	key: StripKey
	key.n = 1
	key.items[0] = StripItem{chart = 1, show_icon = true, has_frac = true, frac = fbits(0.5)}
	render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
	for k in 0 ..< ART_N * ART_N {
		normal[k] = r.out2[k * 4 + 3]
	}
	key.ncmd = 1
	key.cmd[0] = u8(ProviderKey.Claude)
	render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
	for k in 0 ..< ART_N * ART_N {
		badged[k] = r.out2[k * 4 + 3]
	}
	testing.expect_value(t, badged[20 * ART_N + 29], u8(255))
	testing.expect_value(t, badged[31 * ART_N + 29], u8(255))
	testing.expect_value(t, badged[28 * ART_N + 29], u8(0))
	testing.expect(t, normal != badged)
	key.ncmd = 0
	key.items[0].has_frac = false
	render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
	for k in 0 ..< ART_N * ART_N {
		unavailable[k] = r.out2[k * 4 + 3]
	}
	testing.expect(t, unavailable != normal && unavailable != badged)
	// A badge for another provider leaves the icon alone.
	key.ncmd = 1
	key.cmd[0] = u8(ProviderKey.Codex)
	key.items[0].has_frac = true
	render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
	same: bool = true
	for k in 0 ..< ART_N * ART_N {
		if r.out2[k * 4 + 3] != normal[k] {
			same = false
		}
	}
	testing.expect(t, same)
}

@(test)
artwork_masks_fill_and_slash :: proc(t: ^testing.T) {
	interior, outline: [ART_N * ART_N]u8
	for kind in Art {
		solid := art_solid(kind)
		a := artwork_build(solid[:], interior[:], outline[:])
		sum_solid, sum_inner, sum_out: int
		for i in 0 ..< ART_N * ART_N {
			sum_solid += int(solid[i])
			sum_inner += int(interior[i])
			sum_out += int(outline[i])
		}
		testing.expectf(t, sum_solid > 0 && sum_inner > 0 && sum_out > 0, "%v masks", kind)
		prev := 0.0
		for v in a.cum {
			testing.expect(t, v >= prev)
			prev = v
		}
		testing.expect(t, prev > 0.999 && prev <= 1.0)
		testing.expect_value(t, fill_height_fraction(&a, 0.0), 0.0)
		testing.expect_value(t, fill_height_fraction(&a, 1.0), 1.0)
		// Alpha mass is monotonic in the fraction.
		last := -1
		for f in ([4]f64{0.0, 0.05, 0.5, 1.0}) {
			out: [ART_N * ART_N]u8
			artwork_render(&a, true, f, out[:])
			s := 0
			for v in out {
				s += int(v)
			}
			testing.expectf(t, s >= last, "%v %v", kind, f)
			last = s
		}
		// Slash (missing) differs from a zero fraction.
		zero, slash: [ART_N * ART_N]u8
		artwork_render(&a, true, 0.0, zero[:])
		artwork_render(&a, false, 0.0, slash[:])
		testing.expect(t, zero != slash)
	}
	g := artwork_build(art_solid(.Gemini)[:], interior[:], outline[:])
	testing.expect(t, fill_height_fraction(&g, 0.05) > 0.15)
}

@(test)
usage_bar_threshold_area_and_downsample :: proc(t: ^testing.T) {
	out2 := make([]u8, BAR2_BYTES)
	defer delete(out2)
	out1 := make([]u8, BAR1_BYTES)
	defer delete(out1)
	ref := make([]u8, BAR1_BYTES)
	defer delete(ref)
	colored :: proc(buf: []u8) -> int {
		n := 0
		for i := 0; i < len(buf); i += 4 {
			if buf[i + 3] > 0 && (buf[i] != buf[i + 1] || buf[i + 1] != buf[i + 2]) {
				n += 1
			}
		}
		return n
	}
	render_usage_bar(false, 0, out2, out1)
	testing.expect_value(t, colored(out2), 0) // neutral track
	last := 0
	for p in ([4]f64{10, 30, 55, 85}) {
		render_usage_bar(true, p, out2, out1)
		n := colored(out2)
		testing.expectf(t, n > last, "p=%v colored %d <= %d", p, n, last)
		last = n
		reduce_ref(out2, BAR_W, BAR_H, ref)
		testing.expectf(t, mem.compare(ref, out1) == 0, "1x mismatch at %v", p)
	}
	// Zero and missing draw no fill.
	render_usage_bar(true, 0, out2, out1)
	testing.expect_value(t, colored(out2), 0)
	// The center-row colour follows the class of the threshold.
	cases := [?]struct {
		p:   f64,
		rgb: [3]u8,
	}{{1, {239, 68, 68}}, {15, {239, 68, 68}}, {30, {234, 179, 8}}, {55, {132, 204, 22}}, {100, {34, 197, 94}}}
	for c in cases {
		render_usage_bar(true, c.p, out2, out1)
		i := (18 * BAR_W + 4) * 4
		testing.expectf(t, [3]u8{out2[i], out2[i + 1], out2[i + 2]} == c.rgb && out2[i + 3] == 255, "p=%v", c.p)
	}
}

@(test)
bar_colour_threshold_neighbours_on_both_sides :: proc(t: ^testing.T) {
	for edge in ([3]f64{15, 35, 65}) {
		below := bar_color(edge)
		above := bar_color(edge + edge * 1e-15)
		testing.expectf(t, below != above, "edge %v", edge)
		testing.expectf(t, bar_color(edge - edge * 1e-15) == below, "edge %v", edge)
	}
}

@(test)
all_ratio_glyphs_have_smooth_edges :: proc(t: ^testing.T) {
	for ch in "0123456789%-." {
		pixels: [12 * STRIP_H * 4]u8
		small: [6 * (STRIP_H / 2) * 4]u8
		draw_glyph(pixels[:], 12, 0, u8(ch))
		downsample2x(pixels[:], 12, STRIP_H, small[:])
		for buf in ([2][]u8{pixels[:], small[:]}) {
			partial, solid := 0, 0
			for i := 3; i < len(buf); i += 4 {
				if buf[i] > 0 && buf[i] < 255 {partial += 1}
				if buf[i] >= 160 {solid += 1}
			}
			testing.expectf(t, partial >= 2 && solid > 0, "coverage %c at %d bytes", ch, len(buf))
		}
		if ch == '%' {
			// Counters in both bowls, and a continuous diagonal between them.
			testing.expect(t, alpha_at(pixels[:], 12, 3, 13) == 0)
			testing.expect(t, alpha_at(pixels[:], 12, 8, 22) == 0)
			for y in 13 ..= 22 {
				x := 6 - (y - 17) * 2 / 3
				testing.expect(t, alpha_at(pixels[:], 12, x, y) > 0 || alpha_at(pixels[:], 12, x-1, y) > 0)
			}
		}
	}
}

@(test)
static_artwork_tables_match_artwork_build :: proc(t: ^testing.T) {
	interior, outline: [ART_N * ART_N]u8
	for kind in Art {
		built := artwork_build(art_solid(kind)[:], interior[:], outline[:])
		st := artwork_static(kind)
		testing.expectf(t, slice_equal_u8(st.interior, interior[:]), "%v interior", kind)
		testing.expectf(t, slice_equal_u8(st.outline, outline[:]), "%v outline", kind)
		for i in 0 ..< ART_N {
			testing.expectf(t, transmute(u64)st.cum[i] == transmute(u64)built.cum[i], "%v cum[%d]", kind, i)
		}
	}
}

@(private = "file")
slice_equal_u8 :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {return false}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {return false}
	}
	return true
}

@(test)
cached_bar_and_strip_pixels_equal_fresh_render :: proc(t: ^testing.T) {
	provs := [2]Provider {
		{key = .Claude, weekly = Window{present = true, used = OptF64{true, 10}, remaining = OptF64{true, 90}}, five_hour = Window{present = true, remaining = OptF64{true, 33.5}}},
		{key = .Codex, weekly = Window{present = true, remaining = OptF64{true, 12}}},
	}
	mk := proc(provs: []Provider) -> Input {
		inp := mk_input()
		inp.menu_mask = CHART_ELIGIBLE_MASK &~ BUDGET_BIT
		inp.pie_mask = BUDGET_BIT | CHARTS[1].bit
		inp.providers = provs
		inp.response_present = true
		return inp
	}
	f := mk_fixture(9)
	defer free_fixture(f)
	inp := mk(provs[:])
	update(f.m, &inp, scr(f))
	// A visible change that keeps strip and bars: only the title text moves.
	inp.sample.spend = uw.Decimal{mag = 35, scale = 1}
	err, ch := update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	testing.expect(t, ch != Changes{})
	// Change one bar only; the others are reused from the published slot.
	provs[1].weekly.remaining = OptF64{true, 80}
	err, ch = update(f.m, &inp, scr(f))
	testing.expect_value(t, err, Error.None)
	got, _ := view(f.m)
	// A fresh model renders the same logical input without any cache.
	g := mk_fixture(10)
	defer free_fixture(g)
	update(g.m, &inp, scr(g))
	want, _ := view(g.m)
	testing.expect_value(t, len(got.entries), len(want.entries))
	for i in 0 ..< min(len(got.entries), len(want.entries)) {
		testing.expect(t, slice_equal_u8(got.entries[i].image.px2, want.entries[i].image.px2))
		testing.expect(t, slice_equal_u8(got.entries[i].image.px1, want.entries[i].image.px1))
	}
	testing.expect(t, slice_equal_u8(got.strip.px2, want.strip.px2))
	testing.expect(t, slice_equal_u8(got.strip.px1, want.strip.px1))
	testing.expect(t, got.strip.w2 > 0)
	// An identical update changes nothing and keeps the generation.
	gen := got.generation
	err, ch = update(f.m, &inp, scr(f))
	testing.expect_value(t, ch, Changes{})
	again, _ := view(f.m)
	testing.expect_value(t, again.generation, gen)
}

@(test)
system_strip_render_reduction_and_missing_data :: proc(t: ^testing.T) {
 f := mk_fixture(901)
 defer free_fixture(f)
 r := new(Render)
 defer free(r)
 inp := mk_input()
 inp.system = System_Input{strip=15, cpu_present=true, cpu_pct=23, mem_present=true, mem_used=35, mem_total=100}
 key: StripKey
 system_key(&inp, &key)
 w := render_strip(&key, r.planes[:], r.out2[:], r.out1[:])
 testing.expect_value(t, w, 194)
 ref := make([]u8, w * STRIP_H)
 defer delete(ref)
 reduce_ref(r.out2[:w * STRIP_H * 4], w, STRIP_H, ref)
 testing.expect(t, mem.compare(ref, r.out1[:w * STRIP_H]) == 0)
 for bit in ([?]u8{1, 4}) {
  inp.system.strip = bit
  inp.system.cpu_present = true
  inp.system.mem_present = true
  present: StripKey
  system_key(&inp, &present)
  pw := render_strip(&present, r.planes[:], r.out2[:], r.out1[:])
  saved := make([]u8, pw * STRIP_H * 4)
  defer delete(saved)
  copy(saved, r.out2[:len(saved)])
  inp.system.cpu_present = false
  inp.system.mem_present = false
  absent: StripKey
  system_key(&inp, &absent)
  aw := render_strip(&absent, r.planes[:], r.out2[:], r.out1[:])
  testing.expect_value(t, aw, pw)
  testing.expect(t, mem.compare(saved, r.out2[:len(saved)]) != 0)
 }
}
