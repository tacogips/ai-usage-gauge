#+test
#+build darwin
package dashboard_paint

// Compares every row printed by the proved Lean definitions (check.py passes the
// vector file with -define:DASHBOARD_PAINT_VECTORS=<path>) with the production
// decision helpers. Lean is the only source of inputs and expectations. Without
// the define the test passes vacuously and says so; check.py requires the
// coverage line "dashboard_paint oracle rows=" with every family present.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import gp "../../vendor/gekko/scene_paint"

VECTORS :: #config(DASHBOARD_PAINT_VECTORS, "")

@(private = "file")
code_of :: proc(e: gp.Error) -> int {
	// Lean's numbering. Only these five errors appear in admission lists.
	#partial switch e {
	case .None:
		return 0
	case .Bad_Input:
		return 1
	case .Not_Ready:
		return 2
	case .Already_Initialized:
		return 3
	case .Stale:
		return 4
	case .Capacity:
		return 5
	}
	return -1
}

@(private = "file")
bit :: proc(m: int, k: uint) -> bool {
	return m & (1 << k) != 0
}

@(test)
test_lean_oracle_rows :: proc(t: ^testing.T) {
	if VECTORS == "" {
		fmt.println("dashboard_paint oracle rows=0 (no vectors supplied)")
		return
	} else {
		data, rerr := os.read_entire_file(VECTORS, context.allocator)
		if !testing.expect(t, rerr == nil, "vector file must be readable") {
			return
		}
		defer delete(data)
		seen: map[string]int
		declared: map[string]int
		defer delete(seen)
		defer delete(declared)
		rows := 0
		mismatches := 0
		it := string(data)
		for line in strings.split_lines_iterator(&it) {
			if len(line) == 0 {continue}
			f := strings.split(line, "|", context.temp_allocator)
			family := f[0]
			if family == "count" {
				n, _ := strconv.parse_int(f[2])
				declared[strings.clone(f[1], context.temp_allocator)] = n
				continue
			}
			ok := true
			p :: proc(s: string) -> int {
				v, _ := strconv.parse_int(s)
				return v
			}
			switch family {
			case "submit":
				m := p(f[2])
				g, e := submit_decide(
					Submit_Facts {
						p_nil = bit(m, 0),
						state_bad = bit(m, 1),
						s_nil = bit(m, 2),
						scene_bad = bit(m, 3),
						seq_exhausted = bit(m, 4),
						geometry_bad = bit(m, 5),
						labels_over = bit(m, 6),
					},
				)
				ok = g == p(f[3]) && code_of(e) == p(f[4])
			case "init":
				m := p(f[2])
				g, e := init_decide(Init_Facts{p_nil = bit(m, 0), live = bit(m, 1), bad_config = bit(m, 2), count_over = bit(m, 3)})
				ok = g == p(f[3]) && code_of(e) == p(f[4])
			case "attach":
				m := p(f[2])
				g, e := attach_decide(Attach_Facts{nil_arg = bit(m, 0), not_ready = bit(m, 1), occupied = bit(m, 2), bad_host = bit(m, 3)})
				ok = g == p(f[3]) && code_of(e) == p(f[4])
			case "fits":
				c, _ := strconv.parse_u128(f[2])
				stride := p(f[3])
				want := p(f[4]) == 1
				// A count above max(int) cannot be passed as an int; it can never fit.
				got := c <= u128(max(int)) && count_fits(int(c), stride)
				ok = got == want
			case "list":
				ok = list_fits(p(f[2]), p(f[3])) == (p(f[4]) == 1)
			case "view":
				ok = viewport_ok(i64(p(f[2])), i64(p(f[3])), i64(p(f[4]))) == (p(f[5]) == 1)
			case "seq":
				q, _ := strconv.parse_u64(f[2])
				ok = seq_exhausted(q) == (p(f[3]) == 0)
				if q < max(u64) {
					ok = ok && seq_next(q) == q + 1
				}
			case:
				ok = false
			}
			if !ok {
				mismatches += 1
				fmt.eprintfln("oracle mismatch: %s", line)
			}
			seen[strings.clone(family, context.temp_allocator)] += 1
			rows += 1
		}
		testing.expect_value(t, mismatches, 0)
		for fam in ([?]string{"submit", "init", "attach", "fits", "list", "view", "seq"}) {
			testing.expectf(t, seen[fam] > 0 && seen[fam] == declared[fam], "family %s: compared %d declared %d", fam, seen[fam], declared[fam])
		}
		fmt.printfln("dashboard_paint oracle rows=%d mismatches=%d", rows, mismatches)
	}
}
