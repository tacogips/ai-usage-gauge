#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:testing"
import gauge ".."
import ob "../onboarding"
import q "../../../vendor/gekko/vendor/raven/quint-odin"

@(test)
first_run_empty_home :: proc(t: ^testing.T) {
	raw_home, err := os.make_directory_temp("", "gauge-first-run-*", context.temp_allocator)
	if !testing.expect(t, err == nil) { return }
	defer os.remove_all(raw_home)
	info, stat_err := os.stat(raw_home, context.temp_allocator)
	if !testing.expect(t, stat_err == nil) { return }
	home := info.fullpath
	state := fmt.tprintf("%s/state", home)
	session, status := ob.open_session(state, {}, context.allocator)
	if !testing.expect(t, status == .Ok) { return }
	defer ob.session_close(session)
	cfg, found := discover_local_config(home, state, &session.anchor, context.allocator)
	if !testing.expect(t, found) { return }
	defer gauge.destroy_config(&cfg)
	testing.expect(t, len(cfg.files) == 0 && cfg.rate_limits == "" && !cfg.limits_explicit)
	mask := session_source_mask(&cfg, true)
	testing.expect_value(t, mask, gauge.SRC_ALL_BITS)
	c := new(Ctx)
	defer free(c)
	c.cfg = cfg
	c.allocator = context.allocator
	c.automatic = true
	c.state_fd = session.dir_fd
	c.configured_mask = mask
	c.saved = gauge.default_settings(mask)
	defer free_banks(c)
	if !testing.expect(t, restore_and_seed(c)) { return }
	testing.expect_value(t, c.state.settings.enabled_mask, mask)
	testing.expect_value(t, c.banks[0].snap.tray.pie_mask, DEFAULT_WEEKLY_ICON_MASK)
	testing.expect_value(t, needs_limits_worker(c), FIXTURE_DIR == "")
	dc: Dir_Cache
	dir_cache_init(&dc, home, state, context.allocator)
	defer dir_cache_destroy(&dc)
	proj := new(gauge.Projection)
	defer free(proj)
	job := gauge.Job{id = 1, enabled_mask = mask, cycle = .Daily}
	ok, handled := dir_cache_worker_scan(&dc, job, 1798070400, 0, 0, nil, proj)
	testing.expect(t, ok && handled && proj.cell_count == 0)

	dir := fmt.tprintf("%s/.claude/projects/demo", home)
	if !testing.expect(t, os.make_directory_all(dir) == nil) { return }
	row := `{"type":"assistant","timestamp":"2026-12-20T00:00:00Z","sessionId":"s","requestId":"r","message":{"role":"assistant","id":"m","model":"model","usage":{"input_tokens":10,"output_tokens":1}}}` + "\n"
	file := fmt.tprintf("%s/session.jsonl", dir)
	if !testing.expect(t, os.write_entire_file(file, transmute([]u8)row) == nil) { return }
	ok, handled = dir_cache_worker_scan(&dc, job, 1798070401, 0, 0, nil, proj)
	testing.expect(t, ok && handled && proj.cell_count > 0)
}

@(test)
first_run_replay :: proc(t: ^testing.T) {
	path := os.get_env_alloc("FIRST_RUN_ITF", context.temp_allocator)
	if path == "" { return }
	trace: q.Trace
	err, io_err := q.read_trace(&trace, path, context.allocator)
	if !testing.expect(t, err == nil && io_err == nil) { return }
	defer q.destroy_trace(&trace)
	c := make_ctx(t)
	defer free_ctx(c)
	c.automatic = true
	lw := &c.limits_worker
	lw.ctx = c
	testing.expect(t, len(trace.states) > 0)
	for value, step in trace.states {
		row, valid := value.(q.Record)
		if !testing.expect(t, valid) { return }
		op, op_err := q.expect_string(q.require_field(row, "op") or_else nil)
		if !testing.expect(t, op_err == nil && (op == "init") == (step == 0)) { return }
		switch op {
		case "init", "miss":
		case "agy", "codex":
			updates: [5]Fetch_Observation
			index := 2 if op == "agy" else 1
			updates[index] = {valid = true, observed_secs = 1766500000, window_count = 1,
				windows = {0 = {"weekly", 604800, 25, 75, false, 0}}}
			testing.expect(t, merge_live_limits(&lw.live_obs, &updates, c.allocator))
		case: testing.fail(t); return
		}
		publish_fetched_now(lw)
		result, got := limits_worker_take(lw)
		testing.expect(t, got)
		actual := [3]bool{needs_limits_worker(c), result.observed_present[1], result.observed_present[2]}
		for key, i in ([3]string{"running", "codex", "agy"}) {
			expected, decode_err := q.expect_bool(q.require_field(row, key) or_else nil)
			testing.expectf(t, decode_err == nil && expected == actual[i], "step %d: %s", step, key)
		}
	}
}
