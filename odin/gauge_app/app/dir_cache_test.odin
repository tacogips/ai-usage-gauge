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
