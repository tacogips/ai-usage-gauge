package consumer

import "core:fmt"
import "core:mem"
import "core:os"
import si "gekko:status_item"
import th ".."
import tm "../../tray_model"
import uw "../../usage_windows"

// Short-lived real macOS consumer: fresh accessory application, host attach,
// bounded pumps, changed update, detach, reattach, detach, invalidate. Opens no
// menus, synthesizes no clicks, touches no other application and never runs a
// resident loop. Exits nonzero on any mismatch, leak or bad free.

fixture :: proc(dashboard_open: bool) -> tm.Input {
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
		dashboard_open = dashboard_open,
	}
}

step :: proc(name: string, r: th.Report, want: th.Outcome) -> bool {
	if r.publication_committed && (!r.snapshot_valid || !r.has_installed || r.installed.revision == 0) {
		fmt.eprintfln("FAIL %s: committed but snapshot=%v installed=%v revision=%v", name, r.snapshot_valid, r.has_installed, r.installed.revision)
		return false
	}
	if r.outcome != want {
		fmt.eprintfln("FAIL %s: outcome %v stage %v native %v tm %v", name, r.outcome, r.stage, r.si_result, r.tm_error)
		return false
	}
	fmt.printfln("MILESTONE %s", name)
	return true
}

pump :: proc(name: string) -> bool {
	_, res := si.pump_once(10)
	if res != .Ok {
		fmt.eprintfln("FAIL pump %s: %v", name, res)
		return false
	}
	fmt.printfln("MILESTONE pump_%s", name)
	return true
}

run_body :: proc(h: ^th.Host, initialized: ^bool) -> int {
	if !step("init", th.init(h, 1), .Ok) {return 1}
	initialized^ = true
	a := fixture(false)
	b := fixture(true)
	if !step("update_a", th.update(h, &a), .Ok) {return 1}
	ra := th.attach(h)
	if !step("attach", ra, .Ok) || !ra.publication_committed || ra.installed.revision == 0 {
		return 1
	}
	if ra.installed.revision != ra.installed.lifetime {
		fmt.eprintln("FAIL attach: revision must start at the lifetime")
		return 1
	}
	if !pump("after_attach") {return 1}
	if r := th.poll_one(h); !step("poll_empty", r, .Empty) {return 1}
	// Unchanged input: no native work.
	if r := th.update(h, &a); !step("update_same", r, .Ok) || r.si_attempted || r.publication_attempted {
		fmt.eprintln("FAIL unchanged update did native work")
		return 1
	}
	r := th.update(h, &b)
	if !step("update_b", r, .Ok) || !r.publication_committed {
		return 1
	}
	if r.installed.revision != ra.installed.revision + 1 || r.installed.lifetime != ra.installed.lifetime ||
	   r.installed.generation == ra.installed.generation {
		fmt.eprintfln("FAIL update_b: revision %v -> %v, generation %v -> %v", ra.installed.revision,
			r.installed.revision, ra.installed.generation, r.installed.generation)
		return 1
	}
	if !pump("after_update") {return 1}
	// Clean resync: already synced, so neither a model nor a native call.
	if rs := th.resync(h); rs.outcome != .Ok || rs.si_attempted || rs.publication_attempted || rs.tm_attempted {
		fmt.eprintfln("FAIL clean resync did work: %v", rs.outcome)
		return 1
	}
	if !step("detach", th.detach(h), .Ok) {return 1}
	r2 := th.attach(h)
	if !step("reattach", r2, .Ok) || !r2.publication_committed {
		return 1
	}
	if r2.installed.lifetime == ra.installed.lifetime {
		fmt.eprintln("FAIL reattach reused a lifetime")
		return 1
	}
	if !pump("after_reattach") {return 1}
	if !step("detach_again", th.detach(h), .Ok) {return 1}
	return 0
}

run :: proc() -> int {
	if res := si.begin_accessory(); res != .Ok {
		fmt.eprintln("FAIL begin_accessory:", res)
		return 1
	}
	fmt.println("MILESTONE begin_accessory")
	h := new(th.Host)
	defer free(h)
	initialized := false
	code := run_body(h, &initialized)
	if initialized {
		if r := th.invalidate(h); r.outcome != .Ok || !r.cleanup_complete {
			fmt.eprintln("FAIL invalidate:", r.outcome)
			code = 1
		}
	}
	return code
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	code := run()
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("FAIL leaks=%d bad_frees=%d", len(track.allocation_map), len(track.bad_free_array))
		code = 1
	}
	mem.tracking_allocator_destroy(&track)
	if code == 0 {
		fmt.println("MILESTONE complete")
	}
	os.exit(code)
}
