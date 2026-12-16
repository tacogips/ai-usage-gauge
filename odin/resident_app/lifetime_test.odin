#+test
#+build darwin
package resident_app

// Lifetime, memory and hook-guard tests that need no native pump: allocator refusal at
// every owned allocation with reverse rollback, reentry refusal, and the attempt hook
// guards driven through the real hook table on a really prepared attempt. Nothing here
// invents a native completion.

import "core:mem"
import "core:sync"
import "core:testing"
import gp "gekko:scene_paint"
import win "gekko:window"
import dst "../dashboard_scene/state"
import tm "../tray_model"
import uw "../usage_windows"

Refusing :: struct {
	inner:   mem.Allocator,
	count:   int,
	fail_at: int,
	refused: int,
}

refusing_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	r := (^Refusing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		r.count += 1
		if r.count == r.fail_at {
			r.refused += 1
			return nil, .Out_Of_Memory
		}
	}
	return r.inner.procedure(r.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
reentry_calls: int

loading_snapshot :: proc() -> Snapshot {
	return Snapshot{revision = 1, content = .Loading, tray = tm.Input{default_refresh = 60, cycle = uw.Cycle{kind = .Daily}}}
}

@(test)
prepare_rolls_back_at_every_refused_allocation :: proc(t: ^testing.T) {
	succeeded := false
	for n in 1 ..= 600 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ref := Refusing {
			inner   = mem.tracking_allocator(&track),
			fail_at = n,
		}
		sc := Scope {
			allocator = mem.Allocator{procedure = refusing_proc, data = &ref},
			accepted  = loading_snapshot(),
		}
		r := prepare_attempt(&sc, 1)
		if ref.refused == 0 {
			// The sweep ran past the last allocation: preparation succeeds and
			// releases cleanly.
			testing.expect(t, r.ok, "unrefused preparation must succeed")
			release_attempt(&sc)
			succeeded = true
		} else {
			testing.expectf(t, !r.ok, "allocation %d was refused but preparation reported success", n)
			testing.expect(t, sc.attempt == nil, "a failed preparation leaves nothing in the scope")
		}
		testing.expectf(t, len(track.allocation_map) == 0, "allocation %d: %d leaked blocks after rollback", n, len(track.allocation_map))
		testing.expectf(t, len(track.bad_free_array) == 0, "allocation %d: bad frees during rollback", n)
		mem.tracking_allocator_destroy(&track)
		if ref.refused == 0 {
			break
		}
	}
	testing.expect(t, succeeded, "sweep never reached an unrefused preparation")
}

@(test)
reentry_is_refused_without_callbacks :: proc(t: ^testing.T) {
	reentry_calls = 0
	snap := loading_snapshot()
	cfg := Config {
		instance  = 1,
		initial   = &snap,
		action    = proc(intent: tm.Intent, user: rawptr) {reentry_calls += 1},
		observe   = proc(e: Event, user: rawptr) {reentry_calls += 1},
		next      = proc(v: View, user: rawptr) -> Input {
			reentry_calls += 1
			return {}
		},
		allocator = context.allocator,
	}
	calls := &reentry_calls
	sync.atomic_store(&g_active, 1)
	rep := run(cfg)
	testing.expect_value(t, sync.atomic_load(&g_active), u32(1)) // the loser never releases the winner's claim
	sync.atomic_store(&g_active, 0)
	testing.expect_value(t, rep.severity, Severity.Fatal)
	testing.expect_value(t, rep.first_error.code, Error.Reentry)
	testing.expect_value(t, calls^, 0)
	testing.expect_value(t, rep.pumps, u64(0))
	testing.expect_value(t, rep.attaches, u64(0))
}

// A prepared attempt with the scope driven to a chosen policy state.
@(private = "file")
issued_attempt :: proc(t: ^testing.T, sc: ^Scope) -> ^Attempt {
	r := prepare_attempt(sc, 1)
	testing.expect(t, r.ok, "preparation")
	if !r.ok {
		return nil
	}
	sc.s.serial = 1
	sc.s.outstanding = 1
	sc.s.phase = .Live
	return sc.attempt
}

@(test)
hooks_require_the_active_attempt_and_phase :: proc(t: ^testing.T) {
	sc := Scope {
		allocator = context.allocator,
		accepted  = loading_snapshot(),
	}
	a := issued_attempt(t, &sc)
	if a == nil {
		return
	}
	defer release_attempt(&sc)
	h := attempt_hooks()
	move := win.Pointer{kind = .Move, x = 10, y = 10}

	// Live: a pointer move reaches the scene.
	h.pointer(nil, &a.host, move)
	testing.expect_value(t, a.mb.inputs, u64(1))
	testing.expect(t, !a.mb.fault)

	// Another host or a missing user is ignored.
	other: gp.Host
	h.pointer(nil, &other, move)
	h.pointer(nil, nil, move)
	testing.expect_value(t, a.mb.inputs, u64(1))

	// A stale phase (retired storage) or serial is ignored.
	sc.s.phase = .Retired
	h.pointer(nil, &a.host, move)
	testing.expect_value(t, a.mb.inputs, u64(1))
	sc.s.phase = .Live
	sc.s.outstanding = 0
	h.pointer(nil, &a.host, move)
	testing.expect_value(t, a.mb.inputs, u64(1))
	sc.s.outstanding = 1

	// The init, draw and close trio is guarded the same way.
	sc.s.phase = .Idle
	testing.expect(t, !a.host.on_init(&a.host, nil), "init outside an issued attempt is refused")
	testing.expect_value(t, a.mb.init_calls, u64(0))
	testing.expect(t, !a.host.draw(&a.host, nil, win.Frame{}), "draw outside an issued attempt is refused")
	a.host.on_close(&a.host, nil, .Requested)
	testing.expect_value(t, a.mb.close_calls, u64(0))
	sc.s.phase = .Live
}

@(test)
ordinary_ignored_input_never_taints_the_mailbox :: proc(t: ^testing.T) {
	sc := Scope {
		allocator = context.allocator,
		accepted  = loading_snapshot(),
	}
	a := issued_attempt(t, &sc)
	if a == nil {
		return
	}
	defer release_attempt(&sc)
	h := attempt_hooks()

	// An unhandled key is declined and records neither fault, quit nor reject detail.
	handled := h.key(nil, &a.host, win.Key{kind = .Down, key_code = 0xFFFF})
	testing.expect(t, !handled, "unhandled keys are declined")
	testing.expect(t, !a.mb.fault && !a.mb.quit)
	testing.expect_value(t, a.mb.fault_reject, dst.Reject.None)
	// Key up is never handled and never counted.
	before := a.mb.inputs
	testing.expect(t, !h.key(nil, &a.host, win.Key{kind = .Up, key_code = 0}))
	testing.expect_value(t, a.mb.inputs, before)

	// Wheel and focus reach the scene without faulting.
	h.scroll(nil, &a.host, win.Scroll{x = 10, y = 10, dx = 0, dy = 1, precise = true})
	h.focus(nil, &a.host, true)
	h.focus(nil, &a.host, false)
	testing.expect(t, !a.mb.fault)

	// A valid nominal resize is accepted and never requests display on its own.
	a.mb.changed = false
	h.resize(nil, &a.host, win.Metrics{width = WINDOW_WIDTH, height = WINDOW_HEIGHT, scale = 1, pixel_w = WINDOW_WIDTH, pixel_h = WINDOW_HEIGHT})
	testing.expect(t, !a.mb.fault && !a.mb.changed)
	testing.expect_value(t, a.mb.resizes, u64(1))

	// An unrepresentable resize is the attempt's first fault and later input is ignored.
	h.resize(nil, &a.host, win.Metrics{width = 0, height = 0, scale = 1, pixel_w = 0, pixel_h = 0})
	testing.expect(t, a.mb.fault)
	testing.expect_value(t, a.mb.fault_code, Error.Scene)
	testing.expect_value(t, a.mb.fault_stage, Stage.Resize)
	first_scene := a.mb.fault_scene
	inputs := a.mb.inputs
	h.pointer(nil, &a.host, win.Pointer{kind = .Move, x = 1, y = 1})
	testing.expect_value(t, a.mb.inputs, inputs)
	// A later failure never overwrites the first fault detail.
	h.resize(nil, &a.host, win.Metrics{width = 0, height = 0, scale = 1, pixel_w = 0, pixel_h = 0})
	testing.expect_value(t, a.mb.fault_scene, first_scene)
}
