#+test
package tray_model

import "core:mem"
import "core:strings"
import "core:testing"
import uw "../usage_windows"

// Differential test of production decisions against the output of the proved
// Lean definitions (proofs/OracleDriver.lean). `check.py` builds the case file
// and passes it with `-define:LEAN_ORACLE=<absolute path>`; a plain
// `odin test` uses the small hand-derived seed next to this file. Each line is
// `<kind> <inputs> => <decision> [| <binary64 bits>]`. Chart sets are in table
// index space and are mapped to the sparse hardware bits here.

LEAN_ORACLE :: #config(LEAN_ORACLE, "oracle_lean_seed.txt")
LEAN_ORACLE_MIN :: #config(LEAN_ORACLE_MIN, 1)
LEAN_ORACLE_TEXT :: #load(LEAN_ORACLE, string)

@(private = "file")
LLine :: struct {
	f:     [40]string,
	n:     int,
	arrow: int,
	bar:   int,
}

@(private = "file")
split_line :: proc(s: string, l: ^LLine) -> bool {
	l.n = 0
	l.arrow = -1
	l.bar = -1
	rest := s
	for len(rest) > 0 {
		i := 0
		for i < len(rest) && (rest[i] == ' ' || rest[i] == '\r') {
			i += 1
		}
		rest = rest[i:]
		if len(rest) == 0 {
			break
		}
		j := 0
		for j < len(rest) && rest[j] != ' ' && rest[j] != '\r' {
			j += 1
		}
		if l.n >= len(l.f) {
			return false
		}
		l.f[l.n] = rest[:j]
		if rest[:j] == "=>" {
			l.arrow = l.n
		}
		if rest[:j] == "|" {
			l.bar = l.n
		}
		l.n += 1
		rest = rest[j:]
	}
	return l.arrow > 0 && l.arrow + 1 < l.n
}

@(private = "file")
num_u :: proc(t: ^testing.T, s: string) -> u128 {
	v: u128
	if len(s) == 0 {
		testing.expect(t, false, "empty number")
		return 0
	}
	for c in transmute([]u8)s {
		if c < '0' || c > '9' {
			testing.expectf(t, false, "bad number %s", s)
			return 0
		}
		v = v * 10 + u128(c - '0')
	}
	return v
}

@(private = "file")
num_i :: proc(t: ^testing.T, s: string) -> i128 {
	if len(s) > 0 && s[0] == '-' {
		return -i128(num_u(t, s[1:]))
	}
	return i128(num_u(t, s))
}

@(private = "file")
num_hex :: proc(t: ^testing.T, s: string) -> u64 {
	v: u64
	if len(s) < 3 || s[0] != '0' || s[1] != 'x' {
		testing.expectf(t, false, "bad hex %s", s)
		return 0
	}
	for c in transmute([]u8)s[2:] {
		d: u64
		switch {
		case c >= '0' && c <= '9':
			d = u64(c - '0')
		case c >= 'a' && c <= 'f':
			d = u64(c - 'a') + 10
		case c >= 'A' && c <= 'F':
			d = u64(c - 'A') + 10
		case:
			testing.expectf(t, false, "bad hex %s", s)
			return 0
		}
		v = v << 4 | d
	}
	return v
}

@(private = "file")
num_u192 :: proc(t: ^testing.T, s: string) -> U192 {
	acc: U192
	for c in transmute([]u8)s {
		if c < '0' || c > '9' {
			testing.expectf(t, false, "bad number %s", s)
			return acc
		}
		carry := u128(c - '0')
		for k in 0 ..< 3 {
			x := u128(acc[k]) * 10 + carry
			acc[k] = u64(x)
			carry = x >> 64
		}
	}
	return acc
}

// Walks the oracle lines of one kind; returns the number of cases.
@(private = "file")
next_case :: proc(t: ^testing.T, text: ^string, kind: string, raw: ^string, l: ^LLine) -> bool {
	for line in strings.split_lines_iterator(text) {
		if len(strings.trim_space(line)) == 0 {
			continue
		}
		if !split_line(line, l) {
			testing.expectf(t, false, "malformed oracle line: %s", line)
			continue
		}
		if l.f[0] == kind {
			raw^ = line
			return true
		}
	}
	return false
}

@(private = "file")
expect_cases :: proc(t: ^testing.T, kind: string, n: int) {
	testing.expectf(t, n >= LEAN_ORACLE_MIN, "%s: %d cases, need %d", kind, n, LEAN_ORACLE_MIN)
}

@(test)
lean_oracle_title_and_cents :: proc(t: ^testing.T) {
	text := LEAN_ORACLE_TEXT
	raw: string
	l: LLine
	n := 0
	for next_case(t, &text, "title", &raw, &l) {
		d := uw.Decimal{mag = num_u(t, l.f[1]), scale = u8(num_u(t, l.f[2])), neg = l.f[3] == "1"}
		q, neg := title_amount(d)
		testing.expectf(t, q == num_u(t, l.f[l.arrow + 1]) && neg == (l.f[l.arrow + 2] == "1"), "%s: got %v %v", raw, q, neg)
		n += 1
	}
	expect_cases(t, "title", n)
	text = LEAN_ORACLE_TEXT
	n = 0
	for next_case(t, &text, "cents", &raw, &l) {
		d := uw.Decimal{mag = num_u(t, l.f[1]), scale = u8(num_u(t, l.f[2])), neg = l.f[3] == "1"}
		c, neg := cents_of(d)
		testing.expectf(t, c == num_u(t, l.f[l.arrow + 1]) && neg == (l.f[l.arrow + 2] == "1"), "%s: got %v %v", raw, c, neg)
		n += 1
	}
	expect_cases(t, "cents", n)
}

@(test)
lean_oracle_countdown_and_borrow :: proc(t: ^testing.T) {
	text := LEAN_ORACLE_TEXT
	raw: string
	l: LLine
	n := 0
	for next_case(t, &text, "count", &raw, &l) {
		kind, major, minor := countdown_parts(num_i(t, l.f[1]))
		ok := u128(u8(kind)) == num_u(t, l.f[l.arrow + 1]) && u128(major) == num_u(t, l.f[l.arrow + 2]) && u128(minor) == num_u(t, l.f[l.arrow + 3])
		testing.expectf(t, ok, "%s: got %v %v %v", raw, kind, major, minor)
		n += 1
	}
	expect_cases(t, "count", n)
	text = LEAN_ORACLE_TEXT
	n = 0
	for next_case(t, &text, "until", &raw, &l) {
		reset := uw.Instant{secs = i64(num_i(t, l.f[1])), nanos = u32(num_u(t, l.f[2]))}
		now := uw.Instant{secs = i64(num_i(t, l.f[3])), nanos = u32(num_u(t, l.f[4]))}
		got := seconds_until(reset, now)
		testing.expectf(t, got == num_i(t, l.f[l.arrow + 1]), "%s: got %v", raw, got)
		n += 1
	}
	expect_cases(t, "until", n)
}

@(test)
lean_oracle_budget_classification :: proc(t: ^testing.T) {
	text := LEAN_ORACLE_TEXT
	raw: string
	l: LLine
	n := 0
	for next_case(t, &text, "frac", &raw, &l) {
		spend := uw.Decimal{mag = num_u(t, l.f[2]), scale = u8(num_u(t, l.f[3])), neg = l.f[1] == "1"}
		budget := uw.Decimal{mag = num_u(t, l.f[4]), scale = u8(num_u(t, l.f[5]))}
		f, present := budget_fraction(spend, budget)
		bits := transmute(u64)f
		want_bits := u64(0)
		have_bits := l.bar > 0 && l.bar + 1 < l.n
		if have_bits {
			want_bits = num_hex(t, l.f[l.bar + 1])
		}
		switch l.f[l.arrow + 1] {
		case "absent":
			testing.expectf(t, !present, "%s: present", raw)
		case "zero":
			testing.expectf(t, present && bits == 0, "%s: got %v %x", raw, present, bits)
		case "one":
			testing.expectf(t, present && bits == 0x3FF0000000000000, "%s: got %v %x", raw, present, bits)
		case "ratio":
			// The exact ratio is below one, but rounding to binary64 can yield one.
			// Require the independent bit oracle even for these boundary cases.
			testing.expectf(t, have_bits && present && f > 0 && f <= 1, "%s: got %v %v", raw, present, f)
			pn, pd := ratio_parts(spend, budget)
			testing.expectf(t, pn == num_u192(t, l.f[l.arrow + 2]) && pd == num_u192(t, l.f[l.arrow + 3]), "%s: parts", raw)
			if have_bits {
				testing.expectf(t, bits == want_bits, "%s: bits %x want %x", raw, bits, want_bits)
			}
		case:
			testing.expectf(t, false, "%s: unknown class", raw)
		}
		if have_bits && l.f[l.arrow + 1] != "ratio" && l.f[l.arrow + 1] != "absent" {
			testing.expectf(t, bits == want_bits, "%s: bits %x want %x", raw, bits, want_bits)
		}
		n += 1
	}
	expect_cases(t, "frac", n)
}

@(test)
lean_oracle_bar_colors_and_downsample :: proc(t: ^testing.T) {
	palette := [4][3]u8{{239, 68, 68}, {234, 179, 8}, {132, 204, 22}, {34, 197, 94}}
	text := LEAN_ORACLE_TEXT
	raw: string
	l: LLine
	n := 0
	for next_case(t, &text, "bar", &raw, &l) {
		bits := u64(num_u(t, l.f[1]))
		c := int(num_u(t, l.f[l.arrow + 1]))
		testing.expectf(t, c >= 0 && c < 4, "%s: class", raw)
		if c >= 0 && c < 4 {
			got := bar_color(transmute(f64)bits)
			testing.expectf(t, got == palette[c], "%s: got %v", raw, got)
		}
		n += 1
	}
	expect_cases(t, "bar", n)
	text = LEAN_ORACLE_TEXT
	n = 0
	for next_case(t, &text, "reduce", &raw, &l) {
		if l.arrow != 17 || l.n != 22 {
			testing.expectf(t, false, "%s: shape", raw)
			continue
		}
		px: [4][4]u8
		for p in 0 ..< 4 {
			for k in 0 ..< 4 {
				px[p][k] = u8(num_u(t, l.f[1 + p * 4 + k]))
			}
		}
		want := [4]u8{u8(num_u(t, l.f[18])), u8(num_u(t, l.f[19])), u8(num_u(t, l.f[20])), u8(num_u(t, l.f[21]))}
		got := reduce_block(px[0], px[1], px[2], px[3])
		testing.expectf(t, got == want, "%s: got %v", raw, got)
		n += 1
	}
	expect_cases(t, "reduce", n)
}

// ------------------------------------------------------ chart set decisions

@(private = "file")
OFix :: struct {
	m:       ^Model,
	scratch: []u8,
}

@(private = "file")
ofix_make :: proc(instance: u64) -> OFix {
	scratch, alloc_err := mem.make_aligned([]u8, SCRATCH_BYTES, SCRATCH_ALIGN)
	if alloc_err != nil {panic("scratch allocation failed")}
	f := OFix{m = new(Model), scratch = scratch}
	init(f.m, instance)
	return f
}

@(private = "file")
ofix_free :: proc(f: OFix) {
	free(f.m)
	delete(f.scratch)
}

@(private = "file")
oinput :: proc() -> Input {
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

// Table-index set to hardware bits.
@(private = "file")
idx_mask :: proc(n: u128) -> u32 {
	m: u32
	for i in 0 ..< CHART_COUNT {
		if (n >> uint(i)) & 1 == 1 {
			m |= CHARTS[i].bit
		}
	}
	return m
}

@(private = "file")
find_view_entry :: proc(v: View, id: string) -> (Entry, bool) {
	for e in v.entries {
		if e.id == id {
			return e, true
		}
	}
	return Entry{}, false
}

@(test)
lean_oracle_normalization :: proc(t: ^testing.T) {
	f := ofix_make(91)
	defer ofix_free(f)
	text := LEAN_ORACLE_TEXT
	raw: string
	l: LLine
	n := 0
	for next_case(t, &text, "norm", &raw, &l) {
		inp := oinput()
		inp.pie_mask = idx_mask(num_u(t, l.f[1]))
		err, _ := update(f.m, &inp, f.scratch)
		testing.expectf(t, err == .None, "%s: update %v", raw, err)
		v, _ := view(f.m)
		got: u128
		for i in 0 ..< CHART_COUNT {
			e, found := find_view_entry(v, CHARTS[i].pie)
			testing.expectf(t, found, "%s: row %s", raw, CHARTS[i].pie)
			if e.checked {
				got |= u128(1) << uint(i)
			}
		}
		testing.expectf(t, got == num_u(t, l.f[l.arrow + 1]), "%s: got %v", raw, got)
		n += 1
	}
	expect_cases(t, "norm", n)
}

@(test)
lean_oracle_pie_clicks :: proc(t: ^testing.T) {
	f := ofix_make(92)
	defer ofix_free(f)
	text := LEAN_ORACLE_TEXT
	raw: string
	l: LLine
	n := 0
	for next_case(t, &text, "pie", &raw, &l) {
		set := num_u(t, l.f[1])
		i := int(num_u(t, l.f[2]))
		if set == 0 || i < 0 || i >= CHART_COUNT {
			continue // the empty set is normalized before any click can happen
		}
		inp := oinput()
		inp.pie_mask = idx_mask(set)
		err, _ := update(f.m, &inp, f.scratch)
		testing.expectf(t, err == .None, "%s: update %v", raw, err)
		v, _ := view(f.m)
		e, found := find_view_entry(v, CHARTS[i].pie)
		testing.expectf(t, found, "%s: row", raw)
		want_enabled := l.f[l.arrow + 1] == "1"
		testing.expectf(t, e.enabled == want_enabled, "%s: enabled %v", raw, e.enabled)
		aerr, ch, intent := activate(f.m, 92, v.generation, CHARTS[i].pie, f.scratch)
		if want_enabled {
			testing.expectf(t, aerr == .None && intent.kind == .SetPieMask && intent.mask == idx_mask(num_u(t, l.f[l.arrow + 2])), "%s: got %v %v", raw, aerr, intent)
			testing.expectf(t, ch != Changes{}, "%s: no dirty bits", raw)
		} else {
			testing.expectf(t, aerr == .DisabledAction && ch == Changes{} && intent == Intent{}, "%s: got %v %v", raw, aerr, intent)
		}
		n += 1
	}
	expect_cases(t, "pie", n)
}
