package main

// Executable oracle consumer. Reads the machine-readable vectors that the
// proved Lean definitions printed (`lean --run`) and recomputes every case
// with the production state-package decisions. Cases are matched by id; the
// Lean file is the only source of inputs and expectations. Exits nonzero on
// any mismatch, malformed line, missing family, count disagreement, leak or
// bad free.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import dst "../state"
import ui "../../../vendor/gekko/ui"

FAMILIES :: [5]string{"bar", "col", "scr", "met", "pix"}

Tally :: struct {
	seen:     [5]int, // cases compared per family
	declared: [5]int, // Lean's own count lines
	ids:      map[i64]bool, // case ids already seen
	mismatch: int,
	bad:      int,
}

family_index :: proc(name: string) -> int {
	fams := FAMILIES
	for f, i in fams {
		if f == name {
			return i
		}
	}
	return -1
}

u128_of :: proc(s: string) -> (v: u128, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	for c in transmute([]u8)s {
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u128(c - '0')
		if v > (max(u128) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

i64_of :: proc(s: string) -> (v: i64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	neg := s[0] == '-'
	body := s[1:] if neg else s
	m, mok := u128_of(body)
	if !mok || m > u128(max(i64)) {
		return 0, false
	}
	return -i64(m) if neg else i64(m), true
}

fail :: proc(t: ^Tally, line: string, why: string) {
	t.mismatch += 1
	if t.mismatch <= 10 {
		fmt.eprintfln("MISMATCH %s: %s", why, line)
	}
}

malformed :: proc(t: ^Tally, line: string) {
	t.bad += 1
	if t.bad <= 10 {
		fmt.eprintfln("MALFORMED: %s", line)
	}
}

check_line :: proc(t: ^Tally, line: string) {
	f := strings.split(line, "|", context.temp_allocator)
	if len(f) < 3 {
		malformed(t, line)
		return
	}
	family := f[0]
	if family == "count" {
		n, ok := i64_of(f[2])
		idx := family_index(f[1])
		if !ok || idx < 0 {
			malformed(t, line)
			return
		}
		t.declared[idx] = int(n)
		return
	}
	id, idok := i64_of(f[1])
	fam := family_index(family)
	if !idok || fam < 0 || id in t.ids {
		malformed(t, line)
		return
	}
	t.ids[id] = true
	t.seen[fam] += 1
	switch family {
	case "bar":
		if len(f) != 8 {
			malformed(t, line)
			return
		}
		h, ok1 := i64_of(f[2])
		a, ok2 := u128_of(f[3])
		sa, ok3 := i64_of(f[4])
		b, ok4 := u128_of(f[5])
		sb, ok5 := i64_of(f[6])
		if !(ok1 && ok2 && ok3 && ok4 && ok5) || sa < 0 || sa > 255 || sb < 0 || sb > 255 {
			malformed(t, line)
			return
		}
		got, ok := dst.bar_len(h, a, u8(sa), b, u8(sb))
		want: string
		if ok {
			want = fmt.tprintf("%d", got)
		} else {
			want = "R"
		}
		if want != f[7] {
			fail(t, line, fmt.tprintf("production %s", want))
		}
	case "col":
		i, ok1 := i64_of(f[2])
		n, ok2 := i64_of(f[3])
		w, ok3 := i64_of(f[4])
		if !(ok1 && ok2 && ok3) {
			malformed(t, line)
			return
		}
		x0, x1, ok := dst.column_span(i, n, w)
		if len(f) == 6 && f[5] == "R" {
			if ok {
				fail(t, line, "production accepted an invalid column")
			}
			return
		}
		if len(f) != 8 {
			malformed(t, line)
			return
		}
		e0, ok4 := i64_of(f[5])
		e1, ok5 := i64_of(f[6])
		eok, ok6 := i64_of(f[7])
		if !(ok4 && ok5 && ok6) {
			malformed(t, line)
			return
		}
		if ok != (eok == 1) {
			fail(t, line, "column presence differs")
		} else if ok && (x0 != e0 || x1 != e1) {
			fail(t, line, fmt.tprintf("production %d..%d", x0, x1))
		}
	case "scr":
		if len(f) != 8 {
			malformed(t, line)
			return
		}
		off, ok1 := i64_of(f[2])
		rem, ok2 := i64_of(f[3])
		q, ok3 := i64_of(f[4])
		mx, ok4 := i64_of(f[5])
		eo, ok5 := i64_of(f[6])
		er, ok6 := i64_of(f[7])
		if !(ok1 && ok2 && ok3 && ok4 && ok5 && ok6) {
			malformed(t, line)
			return
		}
		go, gr := dst.scroll_axis(off, rem, q, mx)
		if go != eo || gr != er {
			fail(t, line, fmt.tprintf("production %d,%d", go, gr))
		}
	case "met":
		if len(f) != 6 {
			malformed(t, line)
			return
		}
		w, ok1 := i64_of(f[2])
		h, ok2 := i64_of(f[3])
		s, ok3 := i64_of(f[4])
		want, ok4 := i64_of(f[5])
		if !(ok1 && ok2 && ok3 && ok4) {
			malformed(t, line)
			return
		}
		if dst.metrics_valid(w, h, s) != (want == 1) {
			fail(t, line, "metrics validity differs")
		}
	case "pix":
		if len(f) != 7 {
			malformed(t, line)
			return
		}
		s, ok1 := i64_of(f[2])
		px, ok2 := i64_of(f[3])
		l, ok3 := i64_of(f[4])
		wd, ok4 := i64_of(f[5])
		want, ok5 := i64_of(f[6])
		if !(ok1 && ok2 && ok3 && ok4 && ok5) || s < 1 {
			malformed(t, line)
			return
		}
		// The physical pixel center maps to ((px + 0.5) / s) in logical points.
		x := f32((f64(px) + 0.5) / f64(s))
		inside := ui.rect_contains(ui.Rect{f32(l), 0, f32(wd), 1}, ui.Point{x, 0.5})
		if inside != (want == 1) {
			fail(t, line, "pixel-center containment differs")
		}
	case:
		malformed(t, line)
	}
}

run :: proc(path: string) -> int {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintln("cannot read vectors:", path)
		return 2
	}
	defer delete(data)
	t: Tally
	defer delete(t.ids)
	text := string(data)
	for text != "" {
		line: string
		if i := strings.index_byte(text, '\n'); i >= 0 {
			line = text[:i]
			text = text[i + 1:]
		} else {
			line = text
			text = ""
		}
		line = strings.trim_right(line, "\r")
		if len(line) > 0 {
			check_line(&t, line)
		}
		free_all(context.temp_allocator)
	}
	fams := FAMILIES
	problems := 0
	for fam, i in fams {
		if t.seen[i] == 0 {
			fmt.eprintfln("family %s has no cases", fam)
			problems += 1
		}
		if t.declared[i] != t.seen[i] {
			fmt.eprintfln("family %s: Lean declared %d, compared %d", fam, t.declared[i], t.seen[i])
			problems += 1
		}
	}
	if t.mismatch > 0 || t.bad > 0 || problems > 0 {
		fmt.eprintfln("oracle FAILED: %d mismatches, %d malformed, %d coverage problems", t.mismatch, t.bad, problems)
		return 1
	}
	fmt.printfln(
		"oracle ok bar=%d col=%d scr=%d met=%d pix=%d",
		t.seen[0],
		t.seen[1],
		t.seen[2],
		t.seen[3],
		t.seen[4],
	)
	return 0
}

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: oracle VECTORS")
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	code := run(os.args[1])
	bad := false
	if len(track.allocation_map) > 0 {
		fmt.eprintln("leaks:", len(track.allocation_map))
		bad = true
	}
	if len(track.bad_free_array) > 0 {
		fmt.eprintln("bad frees:", len(track.bad_free_array))
		bad = true
	}
	mem.tracking_allocator_destroy(&track)
	if code != 0 || bad {
		os.exit(1 if code == 0 else code)
	}
}
