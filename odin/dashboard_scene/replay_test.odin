#+test
package dashboard_scene

// Scene-level ITF replay. check.py passes comma-separated Quint trace paths
// via -define:DASHBOARD_TRACES=... . Every model event is applied through the
// public scene API (pointer coordinates found from committed Target commands,
// keys as macOS codes), then the scene's state and independent observations
// are compared with the model, and every committed target must pick itself.
// The embedded partial-control witness always runs; check.py also audits the
// scene replay by requiring the printed coverage line.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import dec "replay/decode"
import dst "state"
import qo "../../vendor/gekko/vendor/raven/quint-odin"
import ui "../../vendor/gekko/ui"

TRACES :: #config(DASHBOARD_TRACES, "")
PARTIAL_TRACE :: #load("partial_control.itf.json", string)

// The replay fixture has two providers. Classify invalid operands independently
// of the rendered command list, so missing controls cannot become raw events.
@(private = "file")
replay_malformed :: proc(t: dst.Target) -> bool {
	switch t.kind {
	case .None: return t.index != 0 || t.metric != .Cost
	case .Range: return t.index < 0 || t.index >= 3 || t.metric != .Cost
	case .Provider: return t.index < 0 || t.index > 2 || t.metric != .Cost
	case .Day: return t.index < 0 || t.index >= 30
	}
	return true
}

@(private = "file")
key_code :: proc(a: dst.Key_Action) -> (code: u16, mods: dst.Mods) {
	switch a {
	case .None:
		return 200, {}
	case .Tab:
		return dst.KEY_TAB, {}
	case .Shift_Tab:
		return dst.KEY_TAB, {.Shift}
	case .Left:
		return dst.KEY_LEFT, {}
	case .Right:
		return dst.KEY_RIGHT, {}
	case .Home:
		return dst.KEY_HOME, {}
	case .End:
		return dst.KEY_END, {}
	case .Page_Up:
		return dst.KEY_PAGE_UP, {}
	case .Page_Down:
		return dst.KEY_PAGE_DOWN, {}
	case .Activate:
		return dst.KEY_RETURN, {}
	case .Escape:
		return dst.KEY_ESCAPE, {}
	case .Quit:
		return dst.KEY_Q, {.Command}
	}
	return 200, {}
}

@(private = "file")
apply_step :: proc(s: ^Scene, f: Fixture, st: dec.Step) -> (out: Outcome, err: Error, handled_reject: bool) {
	switch st.op {
	case "resize":
		w, h, _ := dec.preset_size(st.vp)
		sc := f64(st.sc)
		out, err = on_resize(s, f64(w), f64(h), sc, int(f64(w) * sc), int(f64(h) * sc))
	case "active":
		out, err = on_active(s, st.flag)
	case "status":
		status, _ := dec.status_of(st.status)
		if status == .Ready {
			// not a status the scene can show: must be a clean rejection
			e := set_status(s, .Ready)
			if e == .Rejected { return Outcome{reject = s.last_reject}, e, true }
			return {}, e, true
		}
		err = set_status(s, status, "Usage unavailable")
		out = Outcome{changed = err == .None}
	case "source":
		err = replace_source(s, fixture_input(f))
		out = Outcome{changed = err == .None}
	case "pointer":
		ev, _ := dec.event_of(st)
		x, y, _ := replay_point(s, st.target)
		if replay_malformed(st.target) {
			out, err = dispatch(s, ev)
		} else if st.pk == "Leave" || st.target.kind == .None {
			pk, _ := dec.pointer_kind(st.pk)
			out, err = on_pointer(s, pk, -1, -1)
		} else {
			pk, _ := dec.pointer_kind(st.pk)
			out, err = on_pointer(s, pk, x, y)
		}
	case "wheel":
		x, y := -1.0, -1.0
		if st.doc {
			x, y = 1, 1
			if st.plot {
				if l, ok := dst.layout_compute(s.st.vp.w, s.st.vp.h, i64(len(s.src.catalog))); ok {
					x = f64(l.plot[0].x + l.plot[0].w / 2)
					y = f64(l.plot[0].y - s.st.sy + l.plot[0].h / 2)
				}
			}
		}
		out, err = on_wheel(s, x, y, f64(st.qx) / 256.0, f64(st.qy) / 256.0, true)
	case "key":
		a, _ := dec.key_action(st.key)
		code, mods := key_code(a)
		out, err = on_key(s, code, mods, false)
	}
	return
}

@(test)
replay_scene_traces :: proc(t: ^testing.T) {
	total, steps := 0, 0
	paths := make([dynamic]string, context.temp_allocator)
	append(&paths, "embedded partial control")
	if TRACES != "" {
		for path in strings.split(TRACES, ",", context.temp_allocator) { append(&paths, path) }
	}
	for path, trace_index in paths {
		tr: qo.Trace
		derr: qo.Decode_Error
		oerr: os.Error
		if trace_index == 0 {
			derr = qo.parse_trace(&tr, transmute([]byte)PARTIAL_TRACE, context.allocator)
		} else {
			derr, oerr = qo.read_trace(&tr, path, context.allocator)
		}
		partial_calls := 0
		testing.expectf(t, oerr == nil && derr == nil, "%s: read failed %v %v", path, oerr, derr)
		if oerr != nil || derr != nil {
			return
		}
		defer qo.destroy_trace(&tr)
		testing.expectf(t, len(tr.states) > 0, "%s: empty trace", path)

		s: Scene
		f := fixture_make()
		inited := false
		defer {
			if inited {
				destroy(&s)
			}
			fixture_destroy(&f)
		}
		for sv, i in tr.states {
			sr, er, or_, lr, perr := dec.parts_of(sv)
			if perr != "" {
				testing.expectf(t, false, "%s step %d: %s", path, i, perr)
				return
			}
			if e := dec.check_layout(lr); e != "" {
				testing.expectf(t, false, "%s step %d: %s", path, i, e)
				return
			}
			st, serr := dec.step_of(sr, er, or_)
			if serr != "" {
				testing.expectf(t, false, "%s step %d: %s", path, i, serr)
				return
			}
			if st.op == "init" {
				w, h, _ := dec.preset_size(st.vp)
				if inited || init(&s, w, h, st.sc) != .None {
					testing.expectf(t, false, "%s: scene init failed", path)
					return
				}
				inited = true
			} else {
				if !inited {
					testing.expectf(t, false, "%s step %d: no init", path, i)
					return
				}
				if st.op == "pointer" && st.pk != "Leave" && st.target.kind != .None && !replay_malformed(st.target) {
					_, _, found := replay_point(&s, st.target)
					if !found {
						testing.expectf(t, false, "%s step %d: visible target %v has no probe", path, i, st.target)
						return
					}
				}
				partial := trace_index == 0 && st.op == "pointer" && (st.pk == "Down" || st.pk == "Up") && st.target == dst.Target{.Range, 1, .Cost}
				if partial {
					found_partial := false
					for c in ui.window_commands(&s.win) {
						if c.kind != .Target || target_of_id(&s, c.id) != st.target || c.clip.empty { continue }
						b, valid := ui.rect_bounds(c.rect)
						if !valid { continue }
						x0, y0 := max(b.x0, c.clip.b.x0, 0), max(b.y0, c.clip.b.y0, 0)
						x1, y1 := min(b.x1, c.clip.b.x1, f32(s.st.vp.w)), min(b.y1, c.clip.b.y1, f32(s.st.vp.h))
						found_partial = x1 > x0 && y1 > y0 && (x1-x0)*(y1-y0) < (b.x1-b.x0)*(b.y1-b.y0)
					}
					if !found_partial || s.st.sy != 96 {
						testing.expectf(t, false, "%s step %d: Week is not partially visible at sy=96", path, i)
						return
					}
				}
				out, err, _ := apply_step(&s, f, st)
				if partial {
					if err != .None || out.reject != .None {
						testing.expectf(t, false, "%s step %d: partial pointer failed: %v %v", path, i, err, out.reject)
						return
					}
					partial_calls += 1
				}
				if st.op == "status" && st.status == "Ready" && err != .Rejected {
					testing.expectf(t, false, "%s step %d: Ready status returned %v, expected Rejected", path, i, err)
					return
				}
				rejected := out.reject != .None || err == .Rejected
				if err != .None && err != .Rejected {
					testing.expectf(t, false, "%s step %d: scene error %v", path, i, err)
					return
				}
				if rejected == st.ok {
					testing.expectf(t, false, "%s step %d (%s): accepted mismatch, scene reject=%v err=%v model reject=%q", path, i, st.op, out.reject, err, st.reject)
					return
				}
				if rejected && dec.reject_name(out.reject) != st.reject {
					testing.expectf(t, false, "%s step %d: rejection got %q want %q", path, i, dec.reject_name(out.reject), st.reject)
					return
				}
				if out.quit != st.quit {
					testing.expectf(t, false, "%s step %d: quit got %v want %v", path, i, out.quit, st.quit)
					return
				}
				if trace_index != 0 { steps += 1 }
			}
			ob := observe(&s)
			if d := dec.diff_state(ob.state, st.state); d != "" {
				testing.expectf(t, false, "%s step %d (%s): %s", path, i, st.op, d)
				return
			}
			if m := dec.mode_name(ob.mode); m != st.mode || ob.detail_day != st.detail || ob.max_sx != st.max_sx || ob.max_sy != st.max_sy {
				testing.expectf(
					t,
					false,
					"%s step %d: observation (%s,%d,%d,%d) want (%s,%d,%d,%d)",
					path, i, m, ob.detail_day, ob.max_sx, ob.max_sy, st.mode, st.detail, st.max_sx, st.max_sy,
				)
				return
			}
			// every committed target picks itself at its reported point
			for c in ui.window_commands(&s.win) {
				if c.kind != .Target {
					continue
				}
				tg := target_of_id(&s, c.id)
				if tg.kind == .None {
					testing.expectf(t, false, "%s step %d: unresolved target ID %v", path, i, c.id)
					return
				}
				if c.clip.empty { continue }
				b, valid := ui.rect_bounds(c.rect)
				if !valid { continue }
				x0, y0 := max(b.x0, c.clip.b.x0, 0), max(b.y0, c.clip.b.y0, 0)
				x1, y1 := min(b.x1, c.clip.b.x1, f32(s.st.vp.w)), min(b.y1, c.clip.b.y1, f32(s.st.vp.h))
				if !(x1 > x0 && y1 > y0) { continue }
				x, y := math.floor(f64(x0 + x1) / 2), math.floor(f64(y0 + y1) / 2)
				r, e := pick(&s, x, y)
				if e != .None || r.kind != .Target || r.id != c.id || r.target != tg {
					testing.expectf(t, false, "%s step %d: target %v does not pick itself at (%v,%v): %v", path, i, tg, x, y, r.target)
					return
				}
			}
			if trace_index != 0 { total += 1 }
		}
		if trace_index == 0 && partial_calls != 2 {
			testing.expectf(t, false, "%s: expected two partial pointer calls, got %d", path, partial_calls)
			return
		}
	}
	fmt.printfln("replay-scene ok states=%d steps=%d", total, steps)
}
