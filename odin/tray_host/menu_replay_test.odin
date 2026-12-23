#+test
package tray_host

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import si "gekko:status_item"
import q "../../vendor/gekko/vendor/raven/quint-odin"
import tm "../tray_model"
import p "portable"

// Replays odin/gauge_app/menu.qnt ITF traces through the production
// projection (map_spec) and installed-row admission (portable route and
// activate). Every step rebuilds a synthetic core from the traced inputs, so
// only values observed from production are compared with the trace.

Menu_Replay_Row :: struct {
	op, id, outcome, effect, rows: string,
	stale, has_override: bool,
	rev: int,
}

decode_menu_row :: proc(r: q.Record) -> (m: Menu_Replay_Row, err: q.Decode_Error) {
	m.op = q.expect_string(q.require_field(r, "op") or_return) or_return
	m.id = q.expect_string(q.require_field(r, "id") or_return) or_return
	m.outcome = q.expect_string(q.require_field(r, "outcome") or_return) or_return
	m.effect = q.expect_string(q.require_field(r, "effect") or_return) or_return
	m.rows = q.expect_string(q.require_field(r, "rows") or_return) or_return
	m.stale = q.expect_bool(q.require_field(r, "staleEvent") or_return) or_return
	m.has_override = q.expect_bool(q.require_field(r, "hasOverride") or_return) or_return
	m.rev = q.expect_int(q.require_field(r, "rev") or_return, int) or_return
	switch m.op {
	case "init", "publish", "activate":
	case: return {}, q.Decode_Fault{.Type_Mismatch, "invalid operation", 0}
	}
	return
}

// A core attached at slot 0, lifetime 5, with the traced abstract revision
// mapped to installed revision rev+4. The logical menu has no vendors, as in
// the model; a refresh override only changes hidden preference state.
menu_core :: proc(has_override: bool, rev: int) -> ^p.Core {
	inp := fixture(false)
	inp.menu_mask = 0
	if has_override {
		inp.override_refresh = tm.OptU32{present = true, value = 30}
	}
	c := new(p.Core)
	if tm.init(&c.model, 7) != .None {
		free(c)
		return nil
	}
	c.marker = p.MARKER
	rep: p.Report
	if e, _ := tm.update(&c.model, &inp, c.scratch[:]); e != .None || !p.refresh_desired(c, &rep) {
		tm.invalidate(&c.model)
		free(c)
		return nil
	}
	v, ok := p.begin_publication(c, &rep, false)
	if !ok || !p.commit_attach(c, v, 0, 5) {
		tm.invalidate(&c.model)
		free(c)
		return nil
	}
	c.installed.revision = u64(rev) + 4
	return c
}

menu_free :: proc(c: ^p.Core) {
	tm.invalidate(&c.model)
	free(c)
}

// Installed row order as stable model ids, "|" for separators.
menu_rows :: proc(c: ^p.Core) -> string {
	v, _ := tm.view(&c.model)
	rows: [p.MAX_ROWS]si.Row
	secs: [1]si.Section
	spec := map_spec(v, &rows, &secs)
	b := strings.builder_make(context.temp_allocator)
	for r, i in spec.sections[0].rows {
		if i > 0 {strings.write_string(&b, ",")}
		if r.kind == .Separator {
			strings.write_string(&b, "|")
		} else {
			strings.write_string(&b, v.entries[int(r.id) - 1].id)
		}
	}
	return strings.to_string(b)
}

menu_entry_number :: proc(c: ^p.Core, name: string) -> (u64, bool) {
	v, _ := tm.view(&c.model)
	for e, i in v.entries {
		if e.id == name {return p.numeric_id(i), true}
	}
	return 0, false
}

menu_matches :: proc(row: Menu_Replay_Row, rows, outcome, effect: string) -> bool {
	return row.rows == rows && row.outcome == outcome && row.effect == effect
}

@(test)
menu_itf_admission :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir := os.get_env_alloc("MENU_ITF_DIR", context.temp_allocator)
	if dir == "" {return}
	files, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	traces, steps := 0, 0
	seen: map[string]bool
	seen = make(map[string]bool, context.temp_allocator)
	for file in files {
		if !strings.has_prefix(file.name, "menu_") || !strings.has_suffix(file.name, ".itf.json") {continue}
		traces += 1
		path := fmt.tprintf("%s/%s", dir, file.name)
		trace: q.Trace
		derr, oerr := q.read_trace(&trace, path, context.allocator)
		if !testing.expectf(t, derr == nil && oerr == nil, "cannot read %s", path) {continue}
		testing.expectf(t, len(trace.states) > 0, "empty trace %s", path)
		for value, i in trace.states {
			record, ok := value.(q.Record)
			if !testing.expectf(t, ok, "%s step %d: expected record", path, i) {break}
			row, e := decode_menu_row(record)
			if !testing.expectf(t, e == nil, "%s step %d: decode error", path, i) {break}
			testing.expect_value(t, row.op == "init", i == 0)
			c := menu_core(row.has_override, row.rev)
			if !testing.expect(t, c != nil) {break}
			outcome, effect := "published", "None"
			if row.op == "activate" {
				num, found := menu_entry_number(c, row.id)
				if !testing.expectf(t, found, "%s step %d: unknown id %s", path, i, row.id) {
					menu_free(c)
					break
				}
				ev := p.Event_In{0, 5, c.installed.revision, num}
				if row.stale {ev.revision -= 1}
				rep: p.Report
				rep.event_consumed = true
				id, routed := p.route(c, ev, &rep)
				switch {
				case routed:
					outcome = "ok"
					if p.activate(c, id, &rep) {
						effect = fmt.tprintf("%v", rep.intent.kind)
					}
				case rep.outcome == .Stale_Revision: outcome = "stale"
				case rep.outcome == .Unknown: outcome = "hidden"
				case rep.outcome == .Disabled: outcome = "disabled"
				case: outcome = fmt.tprintf("other-%v", rep.outcome)
				}
				// A rejected attempt has no model effect and no intent.
				if !routed {
					testing.expectf(t, !rep.model_accepted && rep.intent.kind == .None, "%s step %d: rejected attempt had effects", path, i)
				}
				seen[outcome] = true
			}
			rows := menu_rows(c)
			testing.expectf(t, menu_matches(row, rows, outcome, effect), "%s step %d: divergence rows=%s outcome=%s effect=%s", path, i, rows, outcome, effect)
			// Negative controls: a corrupted expected row list, outcome or
			// effect must not match what production produced.
			bad_rows, bad_outcome, bad_effect := row, row, row
			bad_rows.rows = fmt.tprintf("%s,refresh", row.rows)
			bad_outcome.outcome = "hidden" if row.outcome != "hidden" else "ok"
			bad_effect.effect = "Quit" if row.effect != "Quit" else "None"
			testing.expect(t, !menu_matches(bad_rows, rows, outcome, effect))
			testing.expect(t, !menu_matches(bad_outcome, rows, outcome, effect))
			testing.expect(t, !menu_matches(bad_effect, rows, outcome, effect))
			steps += 1
			menu_free(c)
		}
		q.destroy_trace(&trace)
	}
	testing.expectf(t, traces > 0 && steps > 0, "no menu ITF corpus in %s", dir)
	for name in ([4]string{"ok", "stale", "hidden", "disabled"}) {
		testing.expectf(t, seen[name], "corpus never exercised %s admission", name)
	}
}
