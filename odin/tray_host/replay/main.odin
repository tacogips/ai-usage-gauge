package main

// ITF replay of odin/tray_host/model/host.qnt against the real portable
// transitions (begin_publication, commit_attach, commit_replace,
// finish_detach, route, activate, refresh_desired).
//
//   replay <trace.itf.json>...
//
// Only the decoded action inputs (`op`, `arg`, and `evRev` for events) drive
// production code. Every other model variable is compared, never applied.
// Abstract generation g is the real generation minus the generation observed
// after the first successful publication of the model (the base).
// Exit status: 0 only when every state of every trace matched.

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import p "../portable"
import tm "../../tray_model"
import uw "../../usage_windows"

// tray_model keeps its chart table private; this is the Claude 5h chart's pie
// mask bit (tray_model/project.odin CHARTS[1]). `update` toggles it.
CLAUDE_5H_BIT :: u32(1 << 1)

Row :: json.Object

Want :: struct {
	gen, brev, bgen, delivered, ev_rev, ev_gen: i64,
	closed, attached, arg, granted:             bool,
	op:                                         string,
}

Drv :: struct {
	c:         ^p.Core,
	base:      u64,
	delivered: i64,
	granted:   bool,
	ev_gen:    i64,
	pie:       u32, // the replay's own record of the last pie mask it supplied
	dash:      bool, // dashboard opened by a granted `open_dashboard` event
}

Stats :: struct {
	states, granted, rejected, ops: int,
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
	return strconv.parse_i64(s, 10)
}

boolean :: proc(v: json.Value) -> (bool, bool) {
	b, ok := v.(json.Boolean)
	return bool(b), ok
}

decode :: proc(row: Row) -> (w: Want, ok: bool) {
	w.gen = integer(row["gen"]) or_return
	w.brev = integer(row["brev"]) or_return
	w.bgen = integer(row["bgen"]) or_return
	w.delivered = integer(row["delivered"]) or_return
	w.ev_rev = integer(row["evRev"]) or_return
	w.ev_gen = integer(row["evGen"]) or_return
	w.closed = boolean(row["closed"]) or_return
	w.attached = boolean(row["attached"]) or_return
	w.arg = boolean(row["arg"]) or_return
	w.granted = boolean(row["granted"]) or_return
	w.op = row["op"].(string) or_return
	return w, true
}

base_input :: proc(pie: u32, dash := false) -> tm.Input {
	return tm.Input {
		sample = tm.Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
		budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = pie,
		ratio_mask = tm.BUDGET_BIT,
		menu_mask = tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT,
		show_cost = true,
		default_refresh = 60,
		now = uw.Instant{secs = 2_000},
		dashboard_open = dash,
	}
}

find_id :: proc(c: ^p.Core, name: string) -> (u64, bool) {
	v, e := tm.view(&c.model)
	if e != .None {
		return 0, false
	}
	for en, i in v.entries {
		if en.id == name {
			return p.numeric_id(i), true
		}
	}
	return 0, false
}

setup :: proc(d: ^Drv) -> bool {
	c := d.c
	tm.invalidate(&c.model)
	mem.zero(c, size_of(p.Core))
	if tm.init(&c.model, 7) != .None {
		return false
	}
	c.marker = p.MARKER
	inp := base_input(tm.BUDGET_BIT)
	if e, _ := tm.update(&c.model, &inp, c.scratch[:]); e != .None {
		return false
	}
	rep: p.Report
	if !p.refresh_desired(c, &rep) {
		return false
	}
	d.base = c.desired.generation
	d.pie = tm.BUDGET_BIT
	d.dash = false
	d.delivered, d.granted, d.ev_gen = 0, false, 0
	return true
}

// Applies one action's input. Returns an error text, or "" on success.
apply :: proc(d: ^Drv, w: Want, st: ^Stats) -> string {
	c := d.c
	rep: p.Report
	switch w.op {
	case "update":
		mask := d.pie
		if w.arg {
			mask ~= CLAUDE_5H_BIT
		}
		inp := base_input(mask, d.dash)
		if e, _ := tm.update(&c.model, &inp, c.scratch[:]); e != .None {
			return fmt.tprintf("tm.update failed: %v", e)
		}
		d.pie = mask
		if !p.refresh_desired(c, &rep) {
			return "refresh_desired failed"
		}
		d.granted = false
	case "attach":
		v, ok := p.begin_publication(c, &rep, false)
		if !ok {
			return fmt.tprintf("begin_publication(attach) rejected: %v", rep.outcome)
		}
		if !p.commit_attach(c, v, 0, 1) {
			return "commit_attach refused"
		}
		d.granted = false
	case "publish_fail":
		// A publication was attempted and the native side refused it: nothing
		// is committed. Only the preparation runs.
		if _, ok := p.begin_publication(c, &rep, true); !ok {
			return fmt.tprintf("begin_publication(fail) rejected: %v", rep.outcome)
		}
		if !p.abandon_pending(c) {
			return "abandon_pending: nothing pending"
		}
		d.granted = false
	case "resync":
		v, ok := p.begin_publication(c, &rep, true)
		if !ok {
			return fmt.tprintf("begin_publication(resync) rejected: %v", rep.outcome)
		}
		if !p.commit_replace(c, v) {
			return "commit_replace refused"
		}
		d.granted = false
	case "detach":
		if !p.prepare_detach(c, &rep) {
			return fmt.tprintf("prepare_detach rejected: %v", rep.outcome)
		}
		if !p.finish_detach(c) {
			return "finish_detach refused"
		}
		d.granted = false
	case "event":
		d.ev_gen = c.attached ? i64(c.installed.generation - d.base) : 0
		name := "refresh"
		if w.arg {
			name = "open_dashboard" // the one published mutating row
		}
		nid, found := find_id(c, name)
		if !found {
			return fmt.tprintf("row %q not in the view", name)
		}
		ev := p.Event_In{0, 1, u64(w.ev_rev), nid}
		id, routed := p.route(c, ev, &rep)
		d.granted = false
		if routed {
			if !p.activate(c, id, &rep) {
				return fmt.tprintf("activate failed: %v", rep.outcome)
			}
			if !rep.model_accepted {
				return "activation was not accepted"
			}
			d.granted = true
			d.delivered += 1
			if w.arg {
				d.dash = true // the activation opened the dashboard in the model
			}
			st.granted += 1
		} else {
			if rep.tm_attempted || rep.intent.kind != .None {
				return "a rejected event reached the model"
			}
			st.rejected += 1
		}
	case:
		return fmt.tprintf("unknown op %q", w.op)
	}
	st.ops += 1
	return ""
}

compare :: proc(d: ^Drv, w: Want) -> string {
	c := d.c
	gen := i64(c.desired.generation - d.base)
	brev := i64(c.installed.revision)
	bgen: i64
	if c.attached {
		bgen = i64(c.installed.generation - d.base)
	}
	switch {
	case gen != w.gen:
		return fmt.tprintf("gen got %d, model %d", gen, w.gen)
	case c.desired.closed != w.closed:
		return fmt.tprintf("closed got %v, model %v", c.desired.closed, w.closed)
	case c.attached != w.attached:
		return fmt.tprintf("attached got %v, model %v", c.attached, w.attached)
	case brev != w.brev:
		return fmt.tprintf("brev got %d, model %d", brev, w.brev)
	case bgen != w.bgen:
		return fmt.tprintf("bgen got %d, model %d", bgen, w.bgen)
	case d.delivered != w.delivered:
		return fmt.tprintf("delivered got %d, model %d", d.delivered, w.delivered)
	case d.granted != w.granted:
		return fmt.tprintf("granted got %v, model %v", d.granted, w.granted)
	}
	if w.op == "event" && d.ev_gen != w.ev_gen {
		return fmt.tprintf("evGen got %d, model %d", d.ev_gen, w.ev_gen)
	}
	return ""
}

replay_file :: proc(path: string, d: ^Drv, st: ^Stats) -> bool {
	bytes, err := os.read_entire_file(path, context.allocator)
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
	if !setup(d) {
		fmt.eprintln(path, "cannot set up the real model")
		return false
	}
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
			if want.op != "init" {
				fmt.eprintln(path, "state 0 is not the init state")
				return false
			}
		} else if msg := apply(d, want, st); msg != "" {
			fmt.eprintfln("%s step %d action %s kind APPLY: %s", path, idx, want.op, msg)
			return false
		}
		if msg := compare(d, want); msg != "" {
			fmt.eprintfln("%s step %d action %s kind MISMATCH: %s", path, idx, want.op, msg)
			return false
		}
		st.states += 1
	}
	return true
}

run :: proc() -> int {
	if len(os.args) < 2 {
		fmt.eprintln("usage: replay <trace.itf.json>...")
		return 2
	}
	c := new(p.Core)
	defer {
		tm.invalidate(&c.model)
		free(c)
	}
	d := Drv {
		c = c,
	}
	st: Stats
	traces := 0
	for path in os.args[1:] {
		// Unbuffered progress so a hang is attributable to one trace in the log.
		fmt.eprintln("replaying", path)
		if !replay_file(path, &d, &st) {
			return 1
		}
		traces += 1
	}
	fmt.printfln(
		"replay ok: %d traces %d states %d ops %d events-granted %d events-rejected",
		traces, st.states, st.ops, st.granted, st.rejected,
	)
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
