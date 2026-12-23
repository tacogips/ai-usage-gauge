#+test
package gauge_app

import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"
import SW "../usage_snapshot/windows"

// Counting allocator that fails allocations after `budget` successes.
// Delegates real allocation to the backing allocator so frees/resizes
// stay valid; failing an allocation returns Out_Of_Memory with no
// partial allocation, exactly like a real allocator under pressure.
Fail_State :: struct {
	budget:  int,
	backing: mem.Allocator,
	live: int,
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
	result, err := st.backing.procedure(st.backing.data, mode, size, alignment, old_ptr, old_size, loc)
	if err == nil {
		if mode == .Alloc || mode == .Alloc_Non_Zeroed { st.live += 1 }
		if mode == .Free && old_ptr != nil { st.live -= 1 }
	}
	return result, err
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
	cd := fmt.tprintf("%s/codex.jsonl", dir)
	g1_write(t, cd, fmt.tprintf("%s%s", codex_head(), codex_line(1000)))
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	f, ferr := os.open(cp, {.Write, .Create, .Trunc})
	testing.expect(t, ferr == nil && f != nil)
	_, werr := os.write(f, transmute([]u8)claude_line("r1", 1000))
	testing.expect(t, werr == nil)
	testing.expect(t, os.close(f) == nil)
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--codex", cd, "--budget", "10"}, context.allocator)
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
		sa: mem.Dynamic_Arena
		mem.dynamic_arena_init(&sa, context.allocator, context.allocator)
		defer mem.dynamic_arena_destroy(&sa)
		scratch := mem.dynamic_arena_allocator(&sa)
		res := refresh(&w, job, worker_stop(&w), scratch)
		if res.outcome == .Ok {
			saw_success = true
		} else if res.outcome == .Err && res.diagnostic.stage == .Allocation {
			saw_allocation_error = true
		}
		destroy_worker(&w)
	}
	// A partial scanner allocation must leave this same worker retryable.
	st := Fail_State{budget = 100, backing = context.allocator}
	a := mem.Allocator{procedure = fail_alloc, data = &st}
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, a))
	defer destroy_worker(&w)
	w.fixed_now = true
	w.fixed_secs = G1_NOON + 3600
	w.fixed_nanos = 10
	job := Job{id = 1, epoch = 1, enabled_mask = SRC_CLAUDE_BIT, cycle = .Daily, binding_key = binding_key_for(&cfg, SRC_CLAUDE_BIT)}
	sa: mem.Dynamic_Arena
	mem.dynamic_arena_init(&sa, context.allocator, context.allocator)
	defer mem.dynamic_arena_destroy(&sa)
	scratch := mem.dynamic_arena_allocator(&sa)
	st.budget = 1
	failed := refresh(&w, job, worker_stop(&w), scratch)
	testing.expect(t, failed.outcome == .Err && failed.diagnostic.stage == .Allocation && failed.diagnostic.code == 2)
	testing.expect(t, failed.id == job.id && failed.epoch == job.epoch && failed.projection == nil)
	testing.expect(t, !w.has_binding && !w.scanner_ready && !w.owner_ready)
	st.budget = 1000
	retried := refresh(&w, job, worker_stop(&w), scratch)
	testing.expect(t, retried.outcome == .Ok && w.binding_epoch == 1 && w.scanner_ready && w.owner_ready)
	want, _ := SW.decimal_make(15_000_000_000, 12, false)
	testing.expect(t, retried.projection.has_spend && SW.decimal_cmp(retried.projection.spend, want) == 0)
	old_key := w.binding_key
	old_cutoff := w.last_cutoff_secs
	old_live := st.live
	old_chunk := raw_data(w.scanner.chunk)
	old_generation := w.scanner.generation
	old_serial := w.owner.next_serial
	job.enabled_mask = SRC_CODEX_BIT
	job.binding_key = binding_key_for(&cfg, job.enabled_mask)
	st.budget = 1
	failed = refresh(&w, job, worker_stop(&w), scratch)
	testing.expect(t, failed.outcome == .Err && failed.diagnostic.stage == .Allocation && failed.diagnostic.code == 2)
	testing.expect(t, failed.id == job.id && failed.epoch == job.epoch && failed.projection == nil)
	testing.expect(t, w.binding_key == old_key && w.binding_epoch == 1 && w.scanner_ready && w.owner_ready && w.has_cutoff && w.last_cutoff_secs == old_cutoff)
	testing.expect(t, st.live == old_live && raw_data(w.scanner.chunk) == old_chunk && w.scanner.generation == old_generation && w.owner.next_serial == old_serial)
	st.budget = 1000
	retried = refresh(&w, job, worker_stop(&w), scratch)
	testing.expect(t, retried.outcome == .Ok && w.binding_epoch == 2 && w.binding_key == binding_key_for(&cfg, SRC_CODEX_BIT))
	job.enabled_mask = SRC_CLAUDE_BIT
	job.binding_key = binding_key_for(&cfg, job.enabled_mask)
	testing.expect(t, refresh(&w, job, worker_stop(&w), scratch).outcome == .Ok && w.binding_epoch == 3)
	old_key = w.binding_key
	job.enabled_mask = SRC_CODEX_BIT
	job.binding_key = binding_key_for(&cfg, job.enabled_mask)
	st.budget = 1
	failed = refresh(&w, job, worker_stop(&w), scratch)
	testing.expect(t, failed.outcome == .Err && failed.diagnostic.stage == .Allocation && failed.diagnostic.code == 2 && w.binding_key == old_key && w.binding_epoch == 3)
	st.budget = 1000
	job.enabled_mask = SRC_CLAUDE_BIT
	job.binding_key = binding_key_for(&cfg, job.enabled_mask)
	w.fixed_nanos -= 1
	rolled_back := refresh(&w, job, worker_stop(&w), scratch)
	testing.expect(t, rolled_back.outcome == .Err && rolled_back.diagnostic.stage == .Clock && rolled_back.diagnostic.code == 1)
	w.fixed_nanos += 1
	testing.expect(t, refresh(&w, job, worker_stop(&w), scratch).outcome == .Ok && w.binding_epoch == 3)
	w.binding_epoch = max(u64)
	job.enabled_mask = SRC_CODEX_BIT
	job.binding_key = binding_key_for(&cfg, job.enabled_mask)
	failed = refresh(&w, job, worker_stop(&w), scratch)
	testing.expect(t, failed.outcome == .Err && failed.diagnostic.stage == .Allocation && failed.diagnostic.code == 1)
	testing.expect(t, w.binding_key == old_key && w.binding_epoch == max(u64) && w.scanner_ready && w.owner_ready && w.has_cutoff && w.last_cutoff_secs == old_cutoff && w.last_cutoff_nanos == 10)
	job.enabled_mask = SRC_CLAUDE_BIT
	job.binding_key = binding_key_for(&cfg, job.enabled_mask)
	testing.expect(t, refresh(&w, job, worker_stop(&w), scratch).outcome == .Ok && w.binding_epoch == max(u64))
	w.binding_epoch = 1
	job.enabled_mask = SRC_CODEX_BIT
	job.binding_key = binding_key_for(&cfg, job.enabled_mask)
	testing.expect(t, refresh(&w, job, worker_stop(&w), scratch).outcome == .Ok && w.binding_epoch == 2)
	testing.expect(t, saw_allocation_error)
	testing.expect(t, saw_success)
}
