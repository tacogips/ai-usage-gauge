#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import gauge ".."

// More cells than a projection holds: folding must keep every token.
@(test)
dir_cache_fold_conserves_totals :: proc(t: ^testing.T) {
	tmp_home, err1 := os.make_directory_temp("", "gauge-fold-home-*", context.temp_allocator)
	if !testing.expect(t, err1 == nil) { return }
	defer _ = os.remove_all(tmp_home)
	tmp_state, err2 := os.make_directory_temp("", "gauge-fold-state-*", context.temp_allocator)
	if !testing.expect(t, err2 == nil) { return }
	defer _ = os.remove_all(tmp_state)
	claude_dir := fmt.tprintf("%s/.claude/projects/demo", tmp_home)
	if !testing.expect(t, os.make_directory_all(claude_dir) == nil) { return }

	DAYS_USED :: 19
	MODELS :: 60
	text: strings.Builder
	strings.builder_init(&text, context.temp_allocator)
	for day in 1 ..= DAYS_USED {
		for model in 0 ..< MODELS {
			fmt.sbprintf(&text, `{{"type":"assistant","timestamp":"2026-12-%02dT00:00:00Z","sessionId":"s","requestId":"r%d-%d","message":{{"role":"assistant","id":"m%d-%d","model":"model-%d","usage":{{"input_tokens":10,"output_tokens":1}}}}}}`, day, day, model, day, model, model)
			strings.write_byte(&text, '\n')
		}
	}
	fpath := fmt.tprintf("%s/session.jsonl", claude_dir)
	if !testing.expect(t, os.write_entire_file(fpath, text.buf[:]) == nil) { return }

	dc: Dir_Cache
	dir_cache_init(&dc, tmp_home, tmp_state, context.allocator)
	defer dir_cache_destroy(&dc)
	proj := new(gauge.Projection)
	defer free(proj)
	job := gauge.Job{id = 1, enabled_mask = gauge.SRC_ALL_BITS, cycle = .Daily}
	ok, handled := dir_cache_worker_scan(&dc, job, i64(1798070400), 0, 0, nil, proj)
	if !testing.expect(t, ok && handled) { return }
	testing.expect(t, proj.cell_count > 0 && proj.cell_count <= gauge.MAX_CELLS)
	input: u64
	for i in 0 ..< proj.cell_count { input += proj.cells[i].input }
	testing.expect_value(t, input, u64(DAYS_USED * MODELS * 10))
}

@(test)
dir_cache_scan_and_persist_roundtrip :: proc(t: ^testing.T) {
	tmp_home, err1 := os.make_directory_temp("", "gauge-dircache-home-*", context.temp_allocator)
	if !testing.expect(t, err1 == nil) { return }
	defer _ = os.remove_all(tmp_home)

	tmp_state, err2 := os.make_directory_temp("", "gauge-dircache-state-*", context.temp_allocator)
	if !testing.expect(t, err2 == nil) { return }
	defer _ = os.remove_all(tmp_state)

	claude_dir := fmt.tprintf("%s/.claude/projects/demo", tmp_home)
	if !testing.expect(t, os.make_directory_all(claude_dir) == nil) { return }

	now_secs := i64(1798070400) // 2026-12-24T00:00:00Z
	iso := "2026-12-24T00:00:00Z"
	line := fmt.tprintf(`{{"type":"assistant","timestamp":"%s","sessionId":"s1","requestId":"r1","message":{{"role":"assistant","id":"m1","model":"claude-sonnet-4-5-20250929","usage":{{"input_tokens":10000,"output_tokens":2000,"cache_creation_input_tokens":0,"cache_read_input_tokens":5000}}}}}}` + "\n", iso)
	fpath := fmt.tprintf("%s/session1.jsonl", claude_dir)
	if !testing.expect(t, os.write_entire_file(fpath, transmute([]u8)line) == nil) { return }

	dc: Dir_Cache
	dir_cache_init(&dc, tmp_home, tmp_state, context.allocator)
	defer dir_cache_destroy(&dc)

	proj := new(gauge.Projection)
	defer free(proj)
	job := gauge.Job{id = 1, enabled_mask = gauge.SRC_ALL_BITS, cycle = .Daily}
	ok, handled := dir_cache_worker_scan(&dc, job, now_secs, 0, 0, nil, proj)
	testing.expect(t, ok && handled)
	testing.expect(t, proj.cell_count == 1)
	testing.expect(t, proj.subday_count == 1)
	testing.expect(t, proj.cells[0].input == 10000)
	testing.expect(t, proj.cells[0].output == 2000)
	testing.expect(t, proj.cells[0].read == 5000)
	testing.expect(t, proj.spend.mag > 0)

	// Reload from disk cache in a fresh Dir_Cache instance -> exact same totals.
	dc2: Dir_Cache
	dir_cache_init(&dc2, tmp_home, tmp_state, context.allocator)
	defer dir_cache_destroy(&dc2)

	proj2 := new(gauge.Projection)
	defer free(proj2)
	ok2, handled2 := dir_cache_worker_scan(&dc2, job, now_secs, 0, 0, nil, proj2)
	testing.expect(t, ok2 && handled2)
	testing.expect_value(t, proj2.cell_count, proj.cell_count)
	testing.expect_value(t, proj2.spend, proj.spend)
	testing.expect(t, !dc2.dirty) // 100% cache hit from disk!
}

@(test)
dir_cache_warm_codex_tail_append_matches_cold_scan :: proc(t: ^testing.T) {
	tmp_home, err1 := os.make_directory_temp("", "gauge-codex-tail-home-*", context.temp_allocator)
	if !testing.expect(t, err1 == nil) { return }
	defer _ = os.remove_all(tmp_home)

	tmp_state, err2 := os.make_directory_temp("", "gauge-codex-tail-state-*", context.temp_allocator)
	if !testing.expect(t, err2 == nil) { return }
	defer _ = os.remove_all(tmp_state)

	codex_dir := fmt.tprintf("%s/.codex/sessions/2026/12/25", tmp_home)
	if !testing.expect(t, os.make_directory_all(codex_dir) == nil) { return }

	now_secs := i64(1798156800) // 2026-12-25T00:00:00Z
	part1 := `{"timestamp":"2026-12-25T00:01:00Z","type":"turn_context","payload":{"model":"gpt-5","cwd":"/Users/me/repo","effort":"high"}}` + "\n" +
		`{"timestamp":"2026-12-25T00:01:05Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":300,"reasoning_output_tokens":0},"total_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":300,"reasoning_output_tokens":0,"total_tokens":1300}}}}` + "\n"
	part2 := `{"timestamp":"2026-12-25T00:02:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1500,"cached_input_tokens":300,"output_tokens":400,"reasoning_output_tokens":0},"total_token_usage":{"input_tokens":2500,"cached_input_tokens":500,"output_tokens":700,"reasoning_output_tokens":0,"total_tokens":3200}}}}` + "\n"

	fpath := fmt.tprintf("%s/rollout-1.jsonl", codex_dir)
	if !testing.expect(t, os.write_entire_file(fpath, transmute([]u8)part1) == nil) { return }

	dc: Dir_Cache
	dir_cache_init(&dc, tmp_home, tmp_state, context.allocator)
	defer dir_cache_destroy(&dc)

	proj := new(gauge.Projection)
	defer free(proj)
	job := gauge.Job{id = 1, enabled_mask = gauge.SRC_CODEX_BIT, cycle = .Daily}
	ok1, h1 := dir_cache_worker_scan(&dc, job, now_secs, 0, 0, nil, proj)
	testing.expect(t, ok1 && h1 && proj.cell_count == 1)
	testing.expect_value(t, proj.cells[0].input, u64(800))
	testing.expect_value(t, proj.cells[0].read, u64(200))
	testing.expect_value(t, proj.cells[0].output, u64(300))

	// Append part2 to the same file and run a warm incremental scan.
	full := fmt.tprintf("%s%s", part1, part2)
	if !testing.expect(t, os.write_entire_file(fpath, transmute([]u8)full) == nil) { return }

	ok2, h2 := dir_cache_worker_scan(&dc, job, now_secs, 0, 0, nil, proj)
	testing.expect(t, ok2 && h2 && proj.cell_count == 1)
	testing.expect_value(t, proj.cells[0].input, u64(2000))
	testing.expect_value(t, proj.cells[0].read, u64(500))
	testing.expect_value(t, proj.cells[0].output, u64(700))

	// Compare against a brand-new cold scan.
	tmp_state2, err3 := os.make_directory_temp("", "gauge-codex-cold-state-*", context.temp_allocator)
	if !testing.expect(t, err3 == nil) { return }
	defer _ = os.remove_all(tmp_state2)
	dc_cold: Dir_Cache
	dir_cache_init(&dc_cold, tmp_home, tmp_state2, context.allocator)
	defer dir_cache_destroy(&dc_cold)
	proj_cold := new(gauge.Projection)
	defer free(proj_cold)
	ok3, h3 := dir_cache_worker_scan(&dc_cold, job, now_secs, 0, 0, nil, proj_cold)
	testing.expect(t, ok3 && h3)
	testing.expect_value(t, proj.spend, proj_cold.spend)
	testing.expect_value(t, proj.cells[0].input, proj_cold.cells[0].input)
	testing.expect_value(t, proj.cells[0].output, proj_cold.cells[0].output)
	testing.expect_value(t, proj.cells[0].read, proj_cold.cells[0].read)
}

@(test)
dir_cache_parallel_three_vendors_walk_and_parse :: proc(t: ^testing.T) {
	tmp_home, err1 := os.make_directory_temp("", "gauge-par3-home-*", context.temp_allocator)
	if !testing.expect(t, err1 == nil) { return }
	defer _ = os.remove_all(tmp_home)

	tmp_state, err2 := os.make_directory_temp("", "gauge-par3-state-*", context.temp_allocator)
	if !testing.expect(t, err2 == nil) { return }
	defer _ = os.remove_all(tmp_state)

	claude_dir := fmt.tprintf("%s/.claude/projects/demo", tmp_home)
	codex_dir := fmt.tprintf("%s/.codex/sessions/2026/12/25", tmp_home)
	agy_dir := fmt.tprintf("%s/.gemini/antigravity-cli/brain/11111111-2222-3333-4444-555555555555/.system_generated/logs", tmp_home)
	if !testing.expect(t, os.make_directory_all(claude_dir) == nil) { return }
	if !testing.expect(t, os.make_directory_all(codex_dir) == nil) { return }
	if !testing.expect(t, os.make_directory_all(agy_dir) == nil) { return }

	now_secs := i64(1798156800) // 2026-12-25T00:00:00Z
	claude_line := `{"type":"assistant","timestamp":"2026-12-25T00:01:00Z","sessionId":"s1","requestId":"r1","message":{"role":"assistant","id":"m1","model":"claude-sonnet-4-5-20250929","usage":{"input_tokens":1000,"output_tokens":200,"cache_creation_input_tokens":0,"cache_read_input_tokens":300}}}` + "\n"
	codex_line := `{"timestamp":"2026-12-25T00:01:00Z","type":"turn_context","payload":{"model":"gpt-5","cwd":"/Users/me/repo","effort":"high"}}` + "\n" +
		`{"timestamp":"2026-12-25T00:01:05Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":50,"reasoning_output_tokens":0},"total_token_usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":50,"reasoning_output_tokens":0,"total_tokens":550}}}}` + "\n"
	agy_line := `{"step_index":1,"source":"MODEL","created_at":"2026-12-25T00:02:00Z","model":"gemini-2.5-pro","input_tokens":600,"output_tokens":100,"cache_read_tokens":0,"cache_creation_tokens":0}` + "\n"

	testing.expect(t, os.write_entire_file(fmt.tprintf("%s/c1.jsonl", claude_dir), transmute([]u8)claude_line) == nil)
	testing.expect(t, os.write_entire_file(fmt.tprintf("%s/x1.jsonl", codex_dir), transmute([]u8)codex_line) == nil)
	testing.expect(t, os.write_entire_file(fmt.tprintf("%s/transcript.jsonl", agy_dir), transmute([]u8)agy_line) == nil)

	dc: Dir_Cache
	dir_cache_init(&dc, tmp_home, tmp_state, context.allocator)
	defer dir_cache_destroy(&dc)

	proj := new(gauge.Projection)
	defer free(proj)
	job := gauge.Job{id = 1, enabled_mask = gauge.SRC_ALL_BITS, cycle = .Daily}
	ok, handled := dir_cache_worker_scan(&dc, job, now_secs, 0, 0, nil, proj)
	testing.expect(t, ok && handled)
	// Claude (1000 in, 200 out, 300 read) + Codex (400 in, 50 out, 100 read) + AGY (600 in, 100 out)
	total_in, total_out, total_read: u64
	for i in 0 ..< int(proj.cell_count) {
		total_in += proj.cells[i].input
		total_out += proj.cells[i].output
		total_read += proj.cells[i].read
	}
	testing.expect_value(t, total_in, u64(2000))
	testing.expect_value(t, total_out, u64(350))
	testing.expect_value(t, total_read, u64(400))
	testing.expect(t, proj.spend.mag > 0)

	// Second warm scan hits all 3 vendor dir_trees cleanly with identical totals.
	dc.dirty = false
	ok2, handled2 := dir_cache_worker_scan(&dc, job, now_secs, 0, 0, nil, proj)
	testing.expect(t, ok2 && handled2 && !dc.dirty)
}

@(test)
dir_cache_many_subdirs_survives_map_resize :: proc(t: ^testing.T) {
	tmp_home, err1 := os.make_directory_temp("", "gauge-resize-home-*", context.temp_allocator)
	if !testing.expect(t, err1 == nil) { return }
	defer _ = os.remove_all(tmp_home)

	tmp_state, err2 := os.make_directory_temp("", "gauge-resize-state-*", context.temp_allocator)
	if !testing.expect(t, err2 == nil) { return }
	defer _ = os.remove_all(tmp_state)

	// Create 48 nested project/session subdirs so `dc.dir_trees[0]` resizes
	// multiple times while `walk_jsonl_dir_cached` is recursing.
	now_secs := i64(1798156800)
	line := `{"type":"assistant","timestamp":"2026-12-25T00:01:00Z","sessionId":"s1","requestId":"r1","message":{"role":"assistant","id":"m1","model":"claude-sonnet-4-5-20250929","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}` + "\n"
	for i in 0 ..< 48 {
		sub := fmt.tprintf("%s/.claude/projects/proj-%02d/sess/subagents", tmp_home, i)
		if !testing.expect(t, os.make_directory_all(sub) == nil) { return }
		if !testing.expect(t, os.write_entire_file(fmt.tprintf("%s/a.jsonl", sub), transmute([]u8)line) == nil) { return }
	}

	dc: Dir_Cache
	dir_cache_init(&dc, tmp_home, tmp_state, context.allocator)
	defer dir_cache_destroy(&dc)

	proj := new(gauge.Projection)
	defer free(proj)
	job := gauge.Job{id = 1, enabled_mask = gauge.SRC_CLAUDE_BIT, cycle = .Daily}
	ok1, h1 := dir_cache_worker_scan(&dc, job, now_secs, 0, 0, nil, proj)
	testing.expect(t, ok1 && h1 && proj.cell_count == 1)
	testing.expect_value(t, proj.cells[0].input, u64(480))
	testing.expect_value(t, proj.cells[0].output, u64(240))

	// Second warm scan over all 48 cached subdirs.
	dc.dirty = false
	ok2, h2 := dir_cache_worker_scan(&dc, job, now_secs, 0, 0, nil, proj)
	testing.expect(t, ok2 && h2 && !dc.dirty)
	testing.expect_value(t, proj.cells[0].input, u64(480))
}
