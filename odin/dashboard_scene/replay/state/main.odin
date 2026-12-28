package main

// Replays traces from odin/dashboard_scene/model/dashboard_scene.qnt.

// State-only ITF replay: applies every decoded model event to the real
// production reducer (dst.dispatch) and compares result and full state at each
// step. Usage: replay_state <trace.itf.json>... Prints one coverage line per
// trace and "replay-state ok" on success; any divergence exits 1.

import "core:fmt"
import "core:os"
import dec "../decode"
import dst "../../state"
import qo "../../../../vendor/gekko/vendor/raven/quint-odin"

fail :: proc(path: string, step: int, msg: string) -> ! {
	fmt.eprintfln("replay-state FAIL %s step %d: %s", path, step, msg)
	os.exit(1)
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: replay_state <trace.itf.json>...")
		os.exit(2)
	}
	total := 0
	for path in os.args[1:] {
		tr: qo.Trace
		derr, oerr := qo.read_trace(&tr, path, context.allocator)
		if oerr != nil {
			fail(path, -1, fmt.tprintf("read: %v", oerr))
		}
		if derr != nil {
			fail(path, -1, fmt.tprintf("decode: %v", derr))
		}
		if len(tr.states) == 0 {
			fail(path, -1, "empty trace")
		}
		src := dec.fixture_source()
		cur: dst.State
		have := false
		rejected, quits, applied := 0, 0, 0
		for sv, i in tr.states {
			sr, er, or_, lr, perr := dec.parts_of(sv)
			if perr != "" {
				fail(path, i, perr)
			}
			if e := dec.check_layout(lr); e != "" {
				fail(path, i, e)
			}
			st, serr := dec.step_of(sr, er, or_)
			if serr != "" {
				fail(path, i, serr)
			}
			if st.op == "init" {
				w, h, ok := dec.preset_size(st.vp)
				if !ok {
					fail(path, i, "init preset")
				}
				s, iok := dst.init(dst.Viewport{w, h, st.sc})
				if !iok {
					fail(path, i, "production init rejected the model's viewport")
				}
				cur = s
				have = true
			} else {
				if !have {
					fail(path, i, "trace does not start with init")
				}
				ev, eerr := dec.event_of(st)
				if eerr != "" {
					fail(path, i, eerr)
				}
				r := dst.dispatch(&cur, src, ev)
				if got := dec.reject_name(r.reject); got != st.reject {
					fail(path, i, fmt.tprintf("reject got %q want %q", got, st.reject))
				}
				if (r.reject == .None) != st.ok {
					fail(path, i, "accepted flag mismatch")
				}
				if r.quit != st.quit {
					fail(path, i, fmt.tprintf("quit got %v want %v", r.quit, st.quit))
				}
				if r.reject != .None {
					rejected += 1
				}
				if r.quit {
					quits += 1
				}
				applied += 1
			}
			if d := dec.diff_state(cur, st.state); d != "" {
				fail(path, i, d)
			}
			// independent observations
			if m := dec.mode_name(dst.mode_of(cur, src)); m != st.mode {
				fail(path, i, fmt.tprintf("mode got %s want %s", m, st.mode))
			}
			if d := dst.detail_day(cur); d != st.detail {
				fail(path, i, fmt.tprintf("detail got %d want %d", d, st.detail))
			}
			mx, my := dst.max_offsets(cur, src)
			if mx != st.max_sx || my != st.max_sy {
				fail(path, i, fmt.tprintf("max offsets got (%d,%d) want (%d,%d)", mx, my, st.max_sx, st.max_sy))
			}
		}
		fmt.printfln("trace %s states=%d applied=%d rejected=%d quits=%d", path, len(tr.states), applied, rejected, quits)
		total += len(tr.states)
		qo.destroy_trace(&tr)
	}
	fmt.printfln("replay-state ok states=%d", total)
}
