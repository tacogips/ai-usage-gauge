#+test
package usage_windows

import "core:mem"
import "core:testing"

// Ownership tests. `odin test` runs each test under a tracking allocator, so
// any leaked or double-freed allocation fails the test. Fail_Alloc makes the
// Nth allocation request report Out_Of_Memory; every operation must then fail
// with AllocationFailure, leave its inputs unchanged and release everything.

@(test)
test_alloc_failure_selected_period :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 11, 10}, 21, utc_zone)
	defer delete(days)
	table := DayTable{days}
	raw := []PricedEvent {
		ev(at(2026, 11, 20, 1), dec(t, "1"), directory = some_string("a"), tokens = 5),
		ev(at(2026, 11, 20, 2), dec(t, "3"), directory = some_string("b"), tokens = 5),
		ev(at(2026, 11, 21, 2), dec(t, "2"), agent = "other"),
	}
	dailies := []DailyRecord{daily(Date{2026, 11, 20}, dec(t, "8"), tokens = 10)}
	sessions := []SessionRecord{sess(at(2026, 11, 21, 1), dec(t, "9")), sess(at(2026, 11, 20, 1), dec(t, "4"), machine = "box")}
	inputs := RollingInputs {
		local_raw_events  = raw,
		daily_metrics     = dailies,
		session_metrics   = sessions,
		legacy_local_days = []Date{{2026, 11, 20}},
		today             = Date{2026, 11, 25},
		retention_floor   = Date{2026, 11, 1},
	}
	dirs := []string{"b", "a", "b"}
	start := at(2026, 11, 20)
	end := at(2026, 11, 22)
	baseline, berr := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, dirs)
	testing.expect_value(t, berr, Error.None)
	// Nov 20 is a complete legacy partition: 8 allocated as 2 and 6, both
	// directories selected. Nov 21 rows and the remote session have no
	// directory, so the filter rejects them.
	testing.expect_value(t, baseline, dec(t, "8"))

	raw_before := make([]PricedEvent, len(raw))
	defer delete(raw_before)
	copy(raw_before, raw)

	reached := false
	for limit in 0 ..< 64 {
		f := Fail_Alloc {
			backing = context.allocator,
			limit   = limit,
		}
		got, err := selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, dirs, fail_allocator(&f))
		if err == .None {
			testing.expect_value(t, got, baseline)
			reached = true
			break
		}
		testing.expectf(t, err == .AllocationFailure, "limit %d: got %v", limit, err)
		testing.expect_value(t, got, Decimal{})
	}
	testing.expect(t, reached, "some allocation budget lets the query succeed")
	for i in 0 ..< len(raw) {
		testing.expect(t, raw[i] == raw_before[i], "inputs unchanged")
	}
}

@(test)
test_alloc_failure_exact_scans_and_totals :: proc(t: ^testing.T) {
	events := []PricedEvent {
		ev(at(2026, 11, 25, 1), dec(t, "1"), directory = some_string("a")),
		ev(at(2026, 11, 25, 2), dec(t, "2"), directory = some_string("b")),
		ev(at(2026, 11, 25, 3), dec(t, "4")),
	}
	start := at(2026, 11, 25)
	end := at(2026, 11, 26)
	dirs := []string{"b", "a"}

	exact_ok := false
	for limit in 0 ..< 32 {
		f := Fail_Alloc{backing = context.allocator, limit = limit}
		got, err := exact_event_cost(events, start, end, dirs, fail_allocator(&f))
		if err == .None {
			testing.expect_value(t, got, dec(t, "3"))
			exact_ok = true
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
	}
	testing.expect(t, exact_ok, "exact scan succeeds with a finite budget")

	dir_ok := false
	for limit in 0 ..< 64 {
		f := Fail_Alloc{backing = context.allocator, limit = limit}
		rows, err := directory_totals(events, start, end, nil, fail_allocator(&f), fail_allocator(&f))
		if err == .None {
			testing.expect_value(t, len(rows), 3)
			directory_totals_destroy(rows)
			dir_ok = true
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
		testing.expect_value(t, len(rows), 0)
	}
	testing.expect(t, dir_ok, "directory totals succeed with a finite budget")

	sess_ok := false
	for limit in 0 ..< 64 {
		f := Fail_Alloc{backing = context.allocator, limit = limit}
		rows, err := session_totals(events, start, end, nil, fail_allocator(&f), fail_allocator(&f))
		if err == .None {
			testing.expect_value(t, len(rows), 1)
			session_totals_destroy(rows)
			sess_ok = true
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
	}
	testing.expect(t, sess_ok, "session totals succeed with a finite budget")
}

@(test)
test_alloc_failure_aggregate_and_blocks :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 11, 24}, 3, utc_zone)
	defer delete(days)
	table := DayTable{days}
	events := []PricedEvent {
		ev(at(2026, 11, 25, 11, 6), dec(t, "1"), model = "m1", directory = some_string("d")),
		ev(at(2026, 11, 25, 11, 7), dec(t, "2"), model = "m2"),
		ev(at(2026, 11, 25, 12, 7), dec(t, "4"), model = "m1"),
	}
	events[2].effort = some_string("high")

	agg_ok := false
	for limit in 0 ..< 200 {
		f := Fail_Alloc{backing = context.allocator, limit = limit}
		a := fail_allocator(&f)
		agg, err := aggregate_events(events, table, a, a)
		if err == .None {
			testing.expect_value(t, len(agg.daily), 2)
			testing.expect_value(t, len(agg.sessions), 3)
			aggregation_destroy(&agg)
			agg_ok = true
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
		testing.expect_value(t, len(agg.daily) + len(agg.sessions), 0)
	}
	testing.expect(t, agg_ok, "aggregation succeeds with a finite budget")

	blocks_ok := false
	for limit in 0 ..< 200 {
		f := Fail_Alloc{backing = context.allocator, limit = limit}
		a := fail_allocator(&f)
		blocks, err := build_blocks(events, at(2026, 11, 25), at(2026, 11, 26), a, a)
		if err == .None {
			testing.expect_value(t, len(blocks), 1)
			testing.expect_value(t, len(blocks[0].models), 2)
			cost_records_destroy(blocks)
			blocks_ok = true
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
		testing.expect_value(t, len(blocks), 0)
	}
	testing.expect(t, blocks_ok, "blocks succeed with a finite budget")
}

@(test)
test_alloc_failure_snapshot_and_dirset :: proc(t: ^testing.T) {
	raw := []PricedEvent{ev(at(2026, 11, 25, 1), dec(t, "2"), agent = "ag", model = "mo", directory = some_string("dir"))}
	raw[0].effort = some_string("high")
	sessions := []SessionRecord{sess(at(2026, 11, 24, 1), dec(t, "3"), machine = "box", directory = some_string("x"))}
	inputs := RollingInputs {
		local_raw_events  = raw,
		session_metrics   = sessions,
		legacy_local_days = []Date{{2026, 11, 3}},
		today             = Date{2026, 11, 25},
		retention_floor   = Date{2026, 11, 1},
	}
	ok := false
	for limit in 0 ..< 200 {
		f := Fail_Alloc{backing = context.allocator, limit = limit}
		snap, err := snapshot_clone(inputs, fail_allocator(&f))
		if err == .None {
			testing.expect_value(t, len(snap.inputs.local_raw_events), 1)
			testing.expect_value(t, snap.inputs.local_raw_events[0].agent, "ag")
			snapshot_destroy(&snap)
			ok = true
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
		testing.expect_value(t, len(snap.inputs.local_raw_events), 0)
	}
	testing.expect(t, ok, "snapshot succeeds with a finite budget")

	sel_ok := false
	for limit in 0 ..< 16 {
		f := Fail_Alloc{backing = context.allocator, limit = limit}
		set, err := dirset_build([]string{"b", "a", "b"}, fail_allocator(&f))
		if err == .None {
			testing.expect_value(t, len(set.items), 2)
			dirset_destroy(&set, fail_allocator(&f))
			sel_ok = true
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
	}
	testing.expect(t, sel_ok, "dirset builds with a finite budget")
}

// Results own their strings: free every input first, then read the results.
@(test)
test_results_survive_input_and_scratch_release :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 11, 24}, 3, utc_zone)
	defer delete(days)
	agent_s, _ := clone_string("agent-one")
	model_s, _ := clone_string("model-one")
	dir_s, _ := clone_string("/synthetic/dir")
	events := make([]PricedEvent, 2)
	events[0] = ev(at(2026, 11, 25, 11, 6), dec(t, "1"), agent = agent_s, model = model_s, directory = some_string(dir_s))
	events[1] = ev(at(2026, 11, 25, 11, 7), dec(t, "2"), agent = agent_s, model = model_s, directory = some_string(dir_s))

	scratch := mem.Allocator{}
	arena: mem.Arena
	backing := make([]byte, 64 * 1024)
	defer delete(backing)
	mem.arena_init(&arena, backing)
	scratch = mem.arena_allocator(&arena)

	agg, err := aggregate_events(events, DayTable{days}, scratch, context.allocator)
	testing.expect_value(t, err, Error.None)
	blocks, berr := build_blocks(events, at(2026, 11, 25), at(2026, 11, 26), scratch, context.allocator)
	testing.expect_value(t, berr, Error.None)
	totals, terr := directory_totals(events, at(2026, 11, 25), at(2026, 11, 26), nil, scratch, context.allocator)
	testing.expect_value(t, terr, Error.None)

	// Release the inputs and the scratch arena before inspecting results.
	delete(agent_s)
	delete(model_s)
	delete(dir_s)
	delete(events)
	free_all(scratch)

	testing.expect_value(t, agg.daily[0].agent, "agent-one")
	testing.expect_value(t, agg.sessions[0].directory.value, "/synthetic/dir")
	testing.expect_value(t, agg.sessions[0].cost, dec(t, "3"))
	testing.expect_value(t, len(blocks), 1)
	testing.expect_value(t, blocks[0].models[0], "model-one")
	testing.expect_value(t, totals[0].directory.value, "/synthetic/dir")
	aggregation_destroy(&agg)
	cost_records_destroy(blocks)
	directory_totals_destroy(totals)
}

@(test)
test_repeated_queries_are_stable_and_leak_free :: proc(t: ^testing.T) {
	days := build_days(Date{2026, 11, 10}, 21, utc_zone)
	defer delete(days)
	table := DayTable{days}
	raw := []PricedEvent{ev(at(2026, 11, 20, 1), dec(t, "1")), ev(at(2026, 11, 21, 1), dec(t, "2"), agent = "x")}
	inputs := RollingInputs{local_raw_events = raw, today = Date{2026, 11, 25}, retention_floor = Date{2026, 11, 1}}
	first, e0 := selected_period_cost(Cycle{kind = .Daily}, at(2026, 11, 20), at(2026, 11, 22), inputs, table, []string{"q"})
	testing.expect_value(t, e0, Error.None)
	for _ in 0 ..< 100 {
		got, err := selected_period_cost(Cycle{kind = .Daily}, at(2026, 11, 20), at(2026, 11, 22), inputs, table, []string{"q"})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, got, first)

		agg, aerr := aggregate_events(raw, table)
		testing.expect_value(t, aerr, Error.None)
		testing.expect_value(t, len(agg.daily), 2)
		aggregation_destroy(&agg)
	}
}
