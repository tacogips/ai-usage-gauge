package main

// Differential oracle: runs the production portable decisions over a fixed
// corpus and prints one line per case:
//
//   CASE <index> <tag> <integer inputs> = <result>
//
// check.py feeds the inputs (without the result) to proofs/Eval.lean, which
// evaluates the independent Lean definitions, and requires identical results.
// Result encodings: "n" for none, otherwise a number; geometry 0/1; route is
// the verdict code ok0 stale_handle1 stale_revision2 foreign3 stale_gen4
// closed5 unknown6 disabled7 busy8. The closed verdict is not exercised here (the
// model cannot be closed without a quit activation); Lean proves it separately.

import "core:fmt"
import "core:mem"
import "core:os"
import p "../portable"
import tm "../../tray_model"
import uw "../../usage_windows"

Oracle :: struct {
	c:   ^p.Core,
	n:   int,
	bad: bool,
}

emit :: proc(o: ^Oracle, tag: string, inputs: string, result: string) {
	fmt.printfln("CASE %d %s %s = %s", o.n, tag, inputs, result)
	o.n += 1
}

opt_str :: proc(i: int, ok: bool) -> string {
	if !ok {
		return "n"
	}
	return fmt.tprintf("%d", i)
}

base_input :: proc() -> tm.Input {
	return tm.Input {
		sample = tm.Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
		budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = tm.BUDGET_BIT,
		ratio_mask = tm.BUDGET_BIT,
		menu_mask = tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT,
		show_cost = true,
		default_refresh = 60,
		now = uw.Instant{secs = 2_000},
	}
}

setup :: proc(c: ^p.Core) -> bool {
	if tm.init(&c.model, 7) != .None {
		return false
	}
	c.marker = p.MARKER
	inp := base_input()
	if e, _ := tm.update(&c.model, &inp, c.scratch[:]); e != .None {
		return false
	}
	rep: p.Report
	if !p.refresh_desired(c, &rep) {
		return false
	}
	v, ok := p.begin_publication(c, &rep, false)
	if !ok {
		return false
	}
	return p.commit_attach(c, v, 0, 5)
}

lookup_cases :: proc(o: ^Oracle) {
	ids := [?]u64{0, 1, 2, 3, 10, 63, 64, 65, 70, max(u64)}
	counts := [?]int{0, 1, 2, 10, 64, 66, 67, 68}
	for id in ids {
		for n in counts {
			i, ok := p.index_of(id, n)
			// Round trip through the numbering for accepted positions.
			if ok && p.numeric_id(i) != id {
				o.bad = true
			}
			emit(o, "lookup", fmt.tprintf("%d %d", id, n), opt_str(i, ok))
		}
	}
}

geometry :: proc(role: p.Image_Role, w1, h1, w2, h2: u32) -> bool {
	s1 := 4 * u64(w1)
	s2 := 4 * u64(w2)
	px1 := make([]u8, int(s1 * u64(h1)))
	px2 := make([]u8, int(s2 * u64(h2)))
	defer delete(px1)
	defer delete(px2)
	im := tm.Image {
		w1 = w1,
		h1 = h1,
		w2 = w2,
		h2 = h2,
		stride1 = u32(s1),
		stride2 = u32(s2),
		px1 = px1,
		px2 = px2,
		template = role == .Strip,
	}
	return p.image_ok(im, role)
}

geometry_cases :: proc(o: ^Oracle, role: p.Image_Role, tag: string) {
	widths := [?]u32{0, 1, 2, 109, 110, 111, 1840, 1841, 1842, 1944, 1945, 1946}
	heights := [?]u32{17, 18, 19}
	for w1 in widths {
		for h1 in heights {
			for dw in -1 ..= 1 {
				for dh in -1 ..= 1 {
					w2i := 2 * int(w1) + dw
					h2i := 2 * int(h1) + dh
					if w2i < 0 || h2i < 0 {
						continue
					}
					ok := geometry(role, w1, h1, u32(w2i), u32(h2i))
					emit(o, tag, fmt.tprintf("%d %d %d %d", w1, h1, w2i, h2i), ok ? "1" : "0")
				}
			}
		}
	}
}

replace_cases :: proc(o: ^Oracle) {
	c := o.c
	base := c.installed
	revs := [?]u64{0, 1, 5, 1 << 63, max(u64) - 1, max(u64)}
	for rev in revs {
		c.installed = base
		c.installed.revision = rev
		rep: p.Report
		v, ok := p.begin_publication(c, &rep, true)
		if ok {
			if !p.commit_replace(c, v) {
				o.bad = true
			}
			emit(o, "replace", fmt.tprintf("%d", rev), fmt.tprintf("%d", c.installed.revision))
		} else if rep.outcome == .Revision_Exhausted {
			emit(o, "replace", fmt.tprintf("%d", rev), "n")
		} else {
			o.bad = true
		}
	}
	c.installed = base
}

kind_code :: proc(k: tm.EntryKind) -> int {
	switch k {
	case .Separator:
		return 0
	case .Text:
		return 1
	case .Gauge:
		return 2
	case .Command:
		return 3
	case .Check:
		return 4
	}
	return -1
}

verdict_code :: proc(r: p.Outcome, ok: bool) -> int {
	if ok {
		return 0
	}
	#partial switch r {
	case .Stale_Handle:
		return 1
	case .Stale_Revision:
		return 2
	case .Foreign_Instance:
		return 3
	case .Stale_Generation:
		return 4
	case .Closed:
		return 5
	case .Unknown:
		return 6
	case .Disabled:
		return 7
	case .Busy:
		return 8
	}
	return -1
}

// One route decision. Inputs: bound token, event, view identity, closed (0),
// count, id, kind, enabled, pending (nonzero when an operation is pending) and
// published (the entry's id reaches the native menu).
route_one :: proc(o: ^Oracle, c: ^p.Core, v: tm.View, ev: p.Event_In, count, id: int, pending: p.Pending) {
	kind, enabled, published := 0, 0, 0
	if id >= 1 && id <= count {
		en := v.entries[id - 1]
		kind = kind_code(en.kind)
		enabled = en.enabled ? 1 : 0
		published = p.published(en.id) ? 1 : 0
	}
	c.pending = pending
	rep: p.Report
	_, ok := p.route(c, ev, &rep)
	c.pending = .None
	b := c.installed
	inputs := fmt.tprintf(
		"%d %d %d %d %d %d %d %d %d %d 0 %d %d %d %d %d %d",
		b.slot, b.lifetime, b.revision, b.instance, b.generation,
		ev.slot, ev.lifetime, ev.revision, v.instance, v.generation,
		count, id, kind, enabled, pending == .None ? 0 : 1, published,
	)
	emit(o, "route", inputs, fmt.tprintf("%d", verdict_code(rep.outcome, ok)))
}

route_cases :: proc(o: ^Oracle) {
	c := o.c
	base := c.installed
	v, e := tm.view(&c.model)
	if e != .None {
		o.bad = true
		return
	}
	count := int(base.row_count)
	for ds in 0 ..< 2 {
		for dl in 0 ..< 3 {
			for dr in 0 ..< 3 {
				for di in 0 ..< 2 {
					for dg in 0 ..< 2 {
						for id in 0 ..= count + 2 {
							c.installed = base
							c.installed.instance += u64(di)
							c.installed.generation += u64(dg)
							ev := p.Event_In {
								slot     = base.slot + u32(ds),
								lifetime = dl == 0 ? 0 : base.lifetime + u64(dl - 1),
								revision = dr == 0 ? 0 : base.revision + u64(dr - 1),
								id       = u64(id),
							}
							route_one(o, c, v, ev, count, id, .None)
						}
					}
				}
			}
		}
	}
	c.installed = base
	// Pending operation with an otherwise valid event: Busy for every id.
	for id in 0 ..= count + 2 {
		ev := p.Event_In{base.slot, base.lifetime, base.revision, u64(id)}
		route_one(o, c, v, ev, count, id, .Attach)
		route_one(o, c, v, ev, count, id, .Replace)
	}
}

run :: proc() -> int {
	c := new(p.Core)
	defer {
		tm.invalidate(&c.model)
		free(c)
	}
	if !setup(c) {
		fmt.eprintln("oracle: fixture setup failed")
		return 1
	}
	o := Oracle {
		c = c,
	}
	lookup_cases(&o)
	geometry_cases(&o, .Strip, "strip")
	geometry_cases(&o, .Gauge, "gauge")
	replace_cases(&o)
	route_cases(&o)
	free_all(context.temp_allocator)
	if o.bad {
		fmt.eprintln("oracle: internal inconsistency (numbering round trip, replace outcome)")
		return 1
	}
	fmt.printfln("oracle ok: %d cases", o.n)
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
