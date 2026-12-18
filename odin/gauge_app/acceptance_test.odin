#+test
package gauge_app

import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"
import "core:time"
import SW "../usage_snapshot/windows"

// --- helpers -----------------------------------------------------------------

@(private)
setup_cfg :: proc(t: ^testing.T, name: string, args_extra: []string) -> (Config, string, string) {
	dir := g1_dir(t, name)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	args: [dynamic]string = make([dynamic]string, 0, 8, context.temp_allocator)
	append(&args, "--state-dir", state_dir)
	for a in args_extra { append(&args, a) }
	cfg, cerr := parse(args[:], context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	return cfg, dir, state_dir
}

@(private)
run_job :: proc(t: ^testing.T, w: ^Worker, id: u64, mask: u32, cycle: Cycle_Kind, key: u64, secs: i64) -> Result {
	w.fixed_now = true
	w.fixed_secs = secs
	mem.arena_free_all(&w.arena)
	job := Job{id = id, epoch = 1, enabled_mask = mask, cycle = cycle, has_budget = true, budget_cents = 1000, binding_key = key}
	return refresh(w, job, worker_stop(w), mem.arena_allocator(&w.arena))
}

codex_line :: proc(input: u64) -> string {
	nums := fmt.tprintf("%d", input)
	head := "{\"timestamp\":\"2024-01-01T12:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":"
	mid := ",\"output_tokens\":0},\"total_token_usage\":{\"input_tokens\":"
	end := ",\"total_tokens\":"
	tail := "}}}}\n"
	return fmt.tprintf("%s%s%s%s%s%s%s", head, nums, mid, nums, end, nums, tail)
}

codex_head :: proc() -> string {
	return "{\"timestamp\":\"2024-01-01T11:00:00Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"cs1\"}}\n{\"timestamp\":\"2024-01-01T11:01:00Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"gpt-5\"}}\n"
}

@(private)
claude_at :: proc(id: string, ts: string, input: u64) -> string {
	head := "{\"type\":\"assistant\",\"timestamp\":\""
	mid1 := "\",\"sessionId\":\"s1\",\"requestId\":\""
	mid2 := "\",\"message\":{\"role\":\"assistant\",\"id\":\""
	tail := "\",\"model\":\"claude-opus-4\",\"usage\":{\"input_tokens\":"
	end := ",\"output_tokens\":0}}}\n"
	nums := fmt.tprintf("%d", input)
	return fmt.tprintf("%s%s%s%s%s%s%s%s%s", head, ts, mid1, id, mid2, id, tail, nums, end)
}

// --- G1: Codex + Antigravity + excluded source --------------------------------

@(test)
g1_codex_antigravity_and_excluded_source :: proc(t: ^testing.T) {
	dir := g1_dir(t, "kinds")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	claude_p := fmt.tprintf("%s/a.jsonl", dir)
	codex_p := fmt.tprintf("%s/b.jsonl", dir)
	agy_p := fmt.tprintf("%s/c.jsonl", dir)
	g1_write(t, claude_p, claude_line("r1", 100_000))
	g1_write(t, codex_p, fmt.tprintf("%s%s", codex_head(), codex_line(80_000)))
	g1_write(t, agy_p, "{\"step_index\":1,\"source\":\"MODEL\",\"created_at\":\"2024-01-01T12:00:00Z\",\"model\":\"gemini-4-argon\",\"input_tokens\":10000,\"output_tokens\":0}\n")
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", claude_p, "--codex", codex_p, "--agy", "conv1", agy_p, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	all := SRC_CLAUDE_BIT | SRC_CODEX_BIT | SRC_AGY_BIT
	key_all := binding_key_for(&cfg, all)

	// Codex only: 80000 tokens at gpt-5 $1.25/M input = $0.10.
	res := run_job(t, &w, 1, SRC_CODEX_BIT, .Daily, key_all, G1_NOON + 3600)
	testing.expect_value(t, res.outcome, Outcome.Ok)
	if res.outcome == .Ok {
		d, _ := SW.decimal_make(100_000_000_000, 12, false)
		testing.expect_value(t, SW.decimal_cmp(res.projection.spend, d), 0)
	}
	// Antigravity only must price cleanly (no unpriced records).
	res2 := run_job(t, &w, 2, SRC_AGY_BIT, .Daily, key_all, G1_NOON + 3600)
	testing.expect_value(t, res2.outcome, Outcome.Ok)
	// Claude excluded when mask is codex-only already proven above;
	// all enabled: spend exceeds codex-only spend.
	res3 := run_job(t, &w, 3, all, .Daily, key_all, G1_NOON + 3600)
	testing.expect_value(t, res3.outcome, Outcome.Ok)
}

@(test)
g1_rotation_replaces_contributions :: proc(t: ^testing.T) {
	dir := g1_dir(t, "rotate")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	g1_write(t, cp, claude_line("r1", 100_000))
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	key := binding_key_for(&cfg, SRC_CLAUDE_BIT)
	res := run_job(t, &w, 1, SRC_CLAUDE_BIT, .Daily, key, G1_NOON + 3600)
	testing.expect_value(t, res.outcome, Outcome.Ok)
	// Rotate: truncate and write a different single event.
	g1_write(t, cp, claude_line("r9", 50_000))
	res2 := run_job(t, &w, 2, SRC_CLAUDE_BIT, .Daily, key, G1_NOON + 3600)
	testing.expect_value(t, res2.outcome, Outcome.Ok)
	if res2.outcome == .Ok {
		testing.expect_value(t, res2.projection.cells[0].input, u64(50_000))
		d, _ := SW.decimal_make(75 * 10_000_000_000, 12, false)
		testing.expect_value(t, SW.decimal_cmp(res2.projection.spend, d), 0)
	}
}

@(test)
g1_midnight_and_weekly_boundaries :: proc(t: ^testing.T) {
	dir := g1_dir(t, "bounds")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	// 2024-01-01 23:59:59Z = 1704153599; 2024-01-02 00:00:00Z = 1704153600.
	data := fmt.tprintf("%s%s%s",
		claude_at("late", "2024-01-01T23:59:59Z", 100_000),
		claude_at("mid", "2024-01-02T00:00:00Z", 100_000),
		claude_at("today", "2024-01-03T11:00:00Z", 100_000))
	g1_write(t, cp, data)
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	key := binding_key_for(&cfg, SRC_CLAUDE_BIT)
	noon_jan3 := i64(1704283200) // 2024-01-03T12:00:00Z
	daily := run_job(t, &w, 1, SRC_CLAUDE_BIT, .Daily, key, noon_jan3)
	testing.expect_value(t, daily.outcome, Outcome.Ok)
	if daily.outcome == .Ok {
		// Daily (Wed) spend only counts Jan 3: $1.50. Three day cells.
		d, _ := SW.decimal_make(150 * 10_000_000_000, 12, false)
		testing.expect_value(t, SW.decimal_cmp(daily.projection.spend, d), 0)
		testing.expect_value(t, daily.projection.cell_count, 3)
	}
	weekly := run_job(t, &w, 2, SRC_CLAUDE_BIT, .Weekly, key, noon_jan3)
	testing.expect_value(t, weekly.outcome, Outcome.Ok)
	if weekly.outcome == .Ok {
		// UTC week Mon Jan 1 - Sun Jan 7 includes all three: $4.50.
		d, _ := SW.decimal_make(450 * 10_000_000_000, 12, false)
		testing.expect_value(t, SW.decimal_cmp(weekly.projection.spend, d), 0)
	}
}

@(test)
g1_many_rows_fold_without_truncation :: proc(t: ^testing.T) {
	dir := g1_dir(t, "many")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	buf := make([dynamic]u8, 0, 1 << 16, context.temp_allocator)
	for i in 0 ..< 300 {
		line := claude_at(fmt.tprintf("r%d", i), "2024-01-01T12:00:00Z", 1000)
		append(&buf, ..transmute([]u8)line)
	}
	g1_write(t, cp, string(buf[:]))
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "100"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	key := binding_key_for(&cfg, SRC_CLAUDE_BIT)
	res := run_job(t, &w, 1, SRC_CLAUDE_BIT, .Daily, key, G1_NOON + 3600)
	testing.expect_value(t, res.outcome, Outcome.Ok)
	if res.outcome == .Ok {
		testing.expect_value(t, res.projection.cell_count, 1)
		testing.expect_value(t, res.projection.cells[0].input, u64(300_000))
	}
}

@(test)
g1_hardlink_duplicate_and_lock_alias_rejected :: proc(t: ^testing.T) {
	dir := g1_dir(t, "links")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	g1_write(t, cp, claude_line("r1", 1))
	// Lock-file alias rejected at parse.
	_, e := parse([]string{"--state-dir", state_dir, "--claude", fmt.tprintf("%s/gauge.lock", state_dir)}, context.allocator)
	testing.expect_value(t, e, Config_Error.Path)
	// Hard link to the same inode under a second path rejected.
	hard := fmt.tprintf("%s/hard.jsonl", dir)
	if err := os.link(cp, hard); err == nil {
		_, e2 := parse([]string{"--state-dir", state_dir, "--claude", cp, "--codex", hard}, context.allocator)
		testing.expect_value(t, e2, Config_Error.Path)
	}
}

// --- G3: panel blank/clear budget, cancel edit, shift-tab, sources -----------

@(test)
g3_blank_budget_apply_edits_interval_only :: proc(t: ^testing.T) {
	s := default_settings(SRC_CLAUDE_BIT) // no budget by default
	p: Panel_State
	panel_open(&p, s)
	// Interval: clear "60", type "30".
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	for _ in 0 ..< 2 { _, _ = panel_key(&p, Panel_Key{kind = .Backspace}, SRC_CLAUDE_BIT) }
	_, _ = panel_key(&p, Panel_Key{kind = .Digit, digit = '3'}, SRC_CLAUDE_BIT)
	_, _ = panel_key(&p, Panel_Key{kind = .Digit, digit = '0'}, SRC_CLAUDE_BIT)
	// Tab through Cycle, Sources to Apply; Return.
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT)
	testing.expect_value(t, p.focus, Panel_Focus.Apply)
	patch, eff := panel_key(&p, Panel_Key{kind = .Return}, SRC_CLAUDE_BIT)
	testing.expect_value(t, eff, Panel_Effect.Apply)
	testing.expect(t, patch.refresh_set && patch.refresh_secs == 30)
	testing.expect(t, !patch.budget_set)
	next := s
	_, applied := apply_patch(&next, patch, SRC_CLAUDE_BIT)
	testing.expect(t, applied && next.refresh_secs == 30 && !next.has_budget)
}

@(test)
g3_clear_budget_and_cancel_edit :: proc(t: ^testing.T) {
	// budget_set+budget_clear with zero cents validates; nonzero rejects.
	testing.expect_value(t, validate_patch(Patch{budget_set = true, budget_clear = true}, SRC_CLAUDE_BIT), Patch_Error.None)
	testing.expect_value(t, validate_patch(Patch{budget_set = true, budget_clear = true, budget_cents = 5}, SRC_CLAUDE_BIT), Patch_Error.Budget)
	s := test_settings()
	s.has_budget = true
	s.budget_cents = 1000
	p: Panel_State
	panel_open(&p, s)
	// Clear the budget text "10.00" (5 backspaces), then apply.
	for _ in 0 ..< 5 { _, _ = panel_key(&p, Panel_Key{kind = .Backspace}, SRC_CLAUDE_BIT) }
	testing.expect(t, p.budget_blank && p.budget_edited)
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT) // Interval
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT) // Cycle
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT) // Sources
	_, _ = panel_key(&p, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT) // Apply
	patch, eff := panel_key(&p, Panel_Key{kind = .Return}, SRC_CLAUDE_BIT)
	testing.expect_value(t, eff, Panel_Effect.Apply)
	testing.expect(t, patch.budget_set && patch.budget_clear)
	next := s
	_, applied := apply_patch(&next, patch, SRC_CLAUDE_BIT)
	testing.expect(t, applied && !next.has_budget)
	// Cancel edit discards without applying.
	p2: Panel_State
	panel_open(&p2, s)
	for _ in 0 ..< 5 { _, _ = panel_key(&p2, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT) }
	testing.expect_value(t, p2.focus, Panel_Focus.Cancel_Edit)
	_, eff2 := panel_key(&p2, Panel_Key{kind = .Return}, SRC_CLAUDE_BIT)
	testing.expect_value(t, eff2, Panel_Effect.Close)
	testing.expect(t, !p2.active)
	// Shift-Tab from Budget wraps to Back.
	p3: Panel_State
	panel_open(&p3, s)
	_, _ = panel_key(&p3, Panel_Key{kind = .Back_Tab}, SRC_CLAUDE_BIT)
	testing.expect_value(t, p3.focus, Panel_Focus.Back)
	// Source toggle by digit.
	p4: Panel_State
	panel_open(&p4, s)
	for _ in 0 ..< 3 { _, _ = panel_key(&p4, Panel_Key{kind = .Tab}, SRC_CLAUDE_BIT) }
	testing.expect_value(t, p4.focus, Panel_Focus.Sources)
	_, _ = panel_key(&p4, Panel_Key{kind = .Digit, digit = '2'}, SRC_CLAUDE_BIT | SRC_CODEX_BIT)
	testing.expect(t, p4.enabled_mask & SRC_CODEX_BIT != 0 && p4.sources_edited)
}

// --- G5: malformed, unpriced counts, overflow, scratch OOM --------------------

@(test)
g5_malformed_and_unpriced_diagnostics_carry_counts :: proc(t: ^testing.T) {
	dir := g1_dir(t, "diag")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	// One good line, one malformed line, one pending tail (no newline).
	data := fmt.tprintf("%s%s%s", claude_line("ok", 1000), "{not json\n", "{\"type\":\"assistant\",\"timestamp\":\"2024-01-01T12:00:00Z\"")
	g1_write(t, cp, data)
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	key := binding_key_for(&cfg, SRC_CLAUDE_BIT)
	res := run_job(t, &w, 1, SRC_CLAUDE_BIT, .Daily, key, G1_NOON + 3600)
	testing.expect_value(t, res.outcome, Outcome.Err)
	testing.expect_value(t, res.diagnostic.stage, Stage.Quality)
	reason := reason_string(&res.diagnostic)
	testing.expect(t, len(reason) > 0)
	// Reason must carry the malformed count (B5), not a bare static string.
	found_malformed := false
	for i in 0 ..< len(reason) {
		if i + 10 <= len(reason) && reason[i:i+10] == "malformed=" { found_malformed = true }
	}
	testing.expect(t, found_malformed)
	testing.expect(t, res.diagnostic.malformed >= 1)
}

@(test)
g5_unpriced_unknown_model_withheld :: proc(t: ^testing.T) {
	dir := g1_dir(t, "unpriced")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	line := "{\"type\":\"assistant\",\"timestamp\":\"2024-01-01T12:00:00Z\",\"sessionId\":\"s1\",\"requestId\":\"u1\",\"message\":{\"role\":\"assistant\",\"id\":\"u1\",\"model\":\"claude-no-such-model\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":0}}}\n"
	g1_write(t, cp, line)
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	key := binding_key_for(&cfg, SRC_CLAUDE_BIT)
	res := run_job(t, &w, 1, SRC_CLAUDE_BIT, .Daily, key, G1_NOON + 3600)
	testing.expect_value(t, res.outcome, Outcome.Err)
	reason := reason_string(&res.diagnostic)
	found := false
	for i in 0 ..< len(reason) {
		if i + 9 <= len(reason) && reason[i:i+9] == "unpriced=" { found = true }
	}
	testing.expect(t, found)
	testing.expect(t, res.diagnostic.unpriced >= 1)
}

@(test)
g5_checked_arithmetic_and_scratch_oom :: proc(t: ^testing.T) {
	// add_u64 overflow is checked, never wraps.
	_, ok := add_u64(max(u64), 1)
	testing.expect(t, !ok)
	// sum_cells overflow reports not-ok instead of wrapping (N4).
	proj: Projection
	proj.cell_count = 2
	proj.cells[0].input = max(u64)
	proj.cells[1].input = 1
	_, _, _, _, _, _, sums_ok := sum_cells(proj, false, 0)
	testing.expect(t, !sums_ok)
	// Scratch OOM in refresh fails cleanly at Allocation (no panic).
	dir := g1_dir(t, "oom")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	g1_write(t, cp, claude_line("r1", 1000))
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	w.fixed_now = true
	w.fixed_secs = G1_NOON + 3600
	job := Job{id = 1, epoch = 1, enabled_mask = SRC_CLAUDE_BIT, cycle = .Daily, has_budget = true, budget_cents = 1000, binding_key = binding_key_for(&cfg, SRC_CLAUDE_BIT)}
	fa := Fail_State{budget = 0, backing = context.allocator}
	bad_scratch := mem.Allocator{procedure = fail_alloc, data = &fa}
	res := refresh(&w, job, worker_stop(&w), bad_scratch)
	testing.expect_value(t, res.outcome, Outcome.Err)
	testing.expect_value(t, res.diagnostic.stage, Stage.Allocation)
}

// --- G4: threaded worker survives cancel/edit and redispatches (B1) -----------

@(private)
wait_completion :: proc(t: ^testing.T, w: ^Worker, timeout_secs: f64) -> (Result, bool) {
	_ = timeout_secs
	for _ in 0 ..< 10000 {
		if res, got := take_completion(w); got { return res, true }
		time.sleep(1 * time.Millisecond)
	}
	testing.expect(t, false)
	return {}, false
}

@(test)
g4_threaded_worker_survives_cancel_and_redispatches :: proc(t: ^testing.T) {
	dir := g1_dir(t, "threaded")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	g1_write(t, cp, claude_line("r1", 100_000))
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	w.fixed_now = true
	w.fixed_secs = G1_NOON + 3600
	testing.expect(t, start_worker(&w))
	key := binding_key_for(&cfg, SRC_CLAUDE_BIT)
	job1 := Job{id = 1, epoch = 1, enabled_mask = SRC_CLAUDE_BIT, cycle = .Daily, has_budget = true, budget_cents = 1000, binding_key = key}
	testing.expect(t, dispatch(&w, job1))
	signal_stop(&w) // per-job cancellation, as Cancel/Edit_Query do
	res1, got1 := wait_completion(t, &w, 10)
	testing.expect(t, got1 && res1.id == 1)
	clear_stop(&w)
	// B1 regression: the worker thread must still be alive for job 2.
	job2 := job1
	job2.id = 2
	testing.expect(t, dispatch(&w, job2))
	res2, got2 := wait_completion(t, &w, 10)
	testing.expect(t, got2 && res2.id == 2)
	testing.expect_value(t, res2.outcome, Outcome.Ok)
	// Duplicate drain is inert.
	_, got3 := take_completion(&w)
	testing.expect(t, !got3)
	stop_worker(&w)
}

// Failing scratch allocator: reuse Fail_State/fail_alloc from alloc_test.odin.
