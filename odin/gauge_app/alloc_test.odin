#+test
package gauge_app

import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"

// Counting allocator that fails allocations after `budget` successes.
// Delegates real allocation to the backing allocator so frees/resizes
// stay valid; failing an allocation returns Out_Of_Memory with no
// partial allocation, exactly like a real allocator under pressure.
Fail_State :: struct {
	budget:  int,
	backing: mem.Allocator,
}

fail_alloc :: proc(
	data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
	old_ptr: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	st := cast(^Fail_State)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if st.budget <= 0 { return nil, .Out_Of_Memory }
		st.budget -= 1
	}
	return st.backing.procedure(st.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

@(test)
allocation_failure_sweep_parse :: proc(t: ^testing.T) {
	td, err := os.temp_dir(context.temp_allocator)
	testing.expect(t, err == nil)
	dir := fmt.tprintf("%s/gauge-app-alloc-%d", td, os.get_pid())
	os.remove_all(dir)
	defer os.remove_all(dir)
	testing.expect(t, os.make_directory_all(dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	f, ferr := os.open(cp, {.Write, .Create, .Trunc})
	testing.expect(t, ferr == nil && f != nil)
	testing.expect(t, os.close(f) == nil)

	saw_allocation_error := false
	saw_success := false
	for budget in 0 ..< 64 {
		st := Fail_State{budget = budget, backing = context.allocator}
		a := mem.Allocator{procedure = fail_alloc, data = &st}
		cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, a)
		if cerr == .None {
			saw_success = true
			destroy_config(&cfg)
		} else if cerr == .Allocation {
			saw_allocation_error = true
		}
		// Any other error (e.g. Path from a failed filepath.clean) is a
		// clean rejection too; the sweep must never crash or leak
		// (leaks are caught by the tracking allocator in test runs).
	}
	testing.expect(t, saw_allocation_error)
	testing.expect(t, saw_success)
}

// B5: the sweep also covers worker/snapshot allocations, not only
// parse: every budget must fail cleanly (no crash, no leak — leaks
// are caught by the tracking allocator) or succeed fully.
@(test)
allocation_failure_sweep_worker :: proc(t: ^testing.T) {
	td, err := os.temp_dir(context.temp_allocator)
	testing.expect(t, err == nil)
	dir := fmt.tprintf("%s/gauge-app-alloc-worker-%d", td, os.get_pid())
	os.remove_all(dir)
	defer os.remove_all(dir)
	testing.expect(t, os.make_directory_all(dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	f, ferr := os.open(cp, {.Write, .Create, .Trunc})
	testing.expect(t, ferr == nil && f != nil)
	_, werr := os.write(f, transmute([]u8)claude_line("r1", 1000))
	testing.expect(t, werr == nil)
	testing.expect(t, os.close(f) == nil)
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)

	saw_allocation_error := false
	saw_success := false
	for budget in 0 ..< 256 {
		st := Fail_State{budget = budget, backing = context.allocator}
		a := mem.Allocator{procedure = fail_alloc, data = &st}
		w: Worker
		if !init_worker(&w, &cfg, a) {
			saw_allocation_error = true
			continue
		}
		w.fixed_now = true
		w.fixed_secs = G1_NOON + 3600
		job := Job{id = 1, epoch = 1, enabled_mask = SRC_CLAUDE_BIT, cycle = .Daily, has_budget = true, budget_cents = 1000, binding_key = binding_key_for(&cfg, SRC_CLAUDE_BIT)}
		scratch := mem.arena_allocator(&w.arena)
		res := refresh(&w, job, worker_stop(&w), scratch)
		if res.outcome == .Ok {
			saw_success = true
		} else if res.outcome == .Err && res.diagnostic.stage == .Allocation {
			saw_allocation_error = true
		}
		destroy_worker(&w)
	}
	testing.expect(t, saw_allocation_error)
	testing.expect(t, saw_success)
}
