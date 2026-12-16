#+build darwin
package main

// Ordinary external consumer of resident_app's public surface. Keeps one Gauge
// status item in the menu bar until the tray Quit item is chosen. It claims no
// provider access: the data is an explicitly labelled "unavailable" snapshot.
// Requests the application leaves to its caller (Refresh, Open Settings, the
// preference edits) are printed with their values and otherwise unhandled.
//
//   consumer          run until Quit
//   consumer --once   quit after the first successful idle pump (finite public-API check)

import "core:fmt"
import "core:mem"
import "core:os"
import ra ".."
import tm "../../tray_model"
import uw "../../usage_windows"

REASON :: "Usage unavailable: no provider data source is connected"

Ctx :: struct {
	once:  bool,
	turns: int,
	snap:  ra.Snapshot,
}

unavailable :: proc(open: bool) -> ra.Snapshot {
	return ra.Snapshot {
		revision = 1,
		tray = tm.Input {
			error = uw.some_string(REASON),
			cycle = uw.Cycle{kind = .Daily},
			pie_mask = tm.BUDGET_BIT,
			ratio_mask = tm.BUDGET_BIT,
			menu_mask = tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT,
			default_refresh = 60,
			now = uw.Instant{secs = 2_000},
			dashboard_open = open,
		},
		content = .Error,
		reason = REASON,
	}
}

next :: proc(v: ra.View, user: rawptr) -> ra.Input {
	c := (^Ctx)(user)
	c.turns += 1
	if c.once && !v.quitting {
		return ra.Input{command = .Quit}
	}
	return {}
}

action :: proc(intent: tm.Intent, user: rawptr) {
	fmt.printfln("unhandled request: kind=%v flag=%v mask=%d", intent.kind, intent.flag, intent.mask)
}

run :: proc(once: bool, allocator: mem.Allocator) -> int {
	c := Ctx {
		once = once,
		snap = unavailable(false),
	}
	fmt.println("resident consumer: unavailable data, no provider access")
	rep := ra.run(
		ra.Config{instance = 1, initial = &c.snap, next = next, action = action, user = &c, allocator = allocator},
	)
	fmt.printfln(
		"resident consumer: severity=%v opens=%d ended=%d intents=%d pumps=%d cleanup_complete=%v",
		rep.severity, rep.opens, rep.ended, rep.intents, rep.pumps, rep.cleanup_complete,
	)
	if rep.severity != .Clean {
		fmt.eprintfln("resident consumer: first error %v at %v, terminal %v", rep.first_error.code, rep.first_error.stage, rep.first_terminal.code)
		return 1
	}
	return 0
}

main :: proc() {
	once := false
	for a in os.args[1:] {
		if a == "--once" {
			once = true
		} else {
			fmt.eprintfln("resident consumer: unknown argument %q", a)
			os.exit(2)
		}
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	code := run(once, mem.tracking_allocator(&track))
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		for _, e in track.allocation_map {
			fmt.eprintfln("resident consumer: leak of %d bytes at %v", e.size, e.location)
		}
		for b in track.bad_free_array {
			fmt.eprintfln("resident consumer: bad free of %p at %v", b.memory, b.location)
		}
		code = 1
	}
	mem.tracking_allocator_destroy(&track)
	if code == 0 {
		fmt.println("resident consumer ok")
	}
	os.exit(code)
}
