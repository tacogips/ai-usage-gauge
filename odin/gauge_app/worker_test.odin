#+test
package gauge_app

import "core:fmt"
import "core:mem"
import "core:os"
import "core:sync"
import "core:testing"
import "core:time"
import snap "../usage_snapshot"
import S "../usage_sources"
import SW "../usage_snapshot/windows"

@(private)
g1_dir :: proc(t: ^testing.T, name: string) -> string {
	td, err := os.temp_dir(context.temp_allocator)
	testing.expect(t, err == nil)
	dir := fmt.tprintf("%s/gauge-app-g1-%s", td, name)
	os.remove_all(dir)
	testing.expect(t, os.make_directory_all(dir) == nil)
	return dir
}

@(private)
g1_write :: proc(t: ^testing.T, path, data: string, append_mode := false) {
	flags: os.File_Flags = {.Write, .Create}
	if append_mode { flags += {.Append} } else { flags += {.Trunc} }
	f, err := os.open(path, flags)
	testing.expect(t, err == nil && f != nil)
	_, werr := os.write(f, transmute([]u8)data)
	testing.expect(t, werr == nil)
	testing.expect(t, os.close(f) == nil)
}

// 2024-01-01T12:00:00Z as Unix seconds.
G1_NOON :: i64(1704110400)

// Two independently priced models from the real scanner must remain distinct.
@(test)
g1_same_agent_day_distinct_models :: proc(t: ^testing.T) {
	dir := g1_dir(t, "distinct-models")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	g1_write(t, cp, claude_line("r1", 100_000))
	g1_write(t, cp, "{\"type\":\"assistant\",\"timestamp\":\"2024-01-01T12:00:00Z\",\"sessionId\":\"s2\",\"requestId\":\"r2\",\"message\":{\"role\":\"assistant\",\"id\":\"r2\",\"model\":\"claude-opus-4-5\",\"usage\":{\"input_tokens\":200000,\"output_tokens\":0}}}\n", true)
	cfg, err := parse([]string{"--state-dir", state_dir, "--claude", cp}, context.allocator)
	testing.expect_value(t, err, Config_Error.None)
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	w.fixed_now = true
	w.fixed_secs = G1_NOON + 3600
	job := Job{id = 1, epoch = 1, enabled_mask = SRC_CLAUDE_BIT, cycle = .Daily, binding_key = binding_key_for(&cfg, SRC_CLAUDE_BIT)}
	res := refresh(&w, job, worker_stop(&w), mem.dynamic_arena_allocator(&w.scratch_arena))
	testing.expect_value(t, res.outcome, Outcome.Ok)
	testing.expect_value(t, res.projection.cell_count, 2)
}

@(private)
claude_line :: proc(id: string, input: u64) -> string {
	head := "{\"type\":\"assistant\",\"timestamp\":\"2024-01-01T12:00:00Z\",\"sessionId\":\"s1\",\"requestId\":\""
	mid := "\",\"cwd\":\"/work\",\"message\":{\"role\":\"assistant\",\"id\":\""
	tail := "\",\"model\":\"claude-opus-4\",\"usage\":{\"input_tokens\":"
	end := ",\"output_tokens\":0}}}\n"
	nums := fmt.tprintf("%d", input)
	return fmt.tprintf("%s%s%s%s%s%s%s", head, id, mid, id, tail, nums, end)
}

@(test)
g1_cold_incremental_and_rollback :: proc(t: ^testing.T) {
	dir := g1_dir(t, "main")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	g1_write(t, cp, claude_line("r1", 100_000))

	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "10"}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None)
	defer destroy_config(&cfg)

	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	w.fixed_now = true
	w.fixed_secs = G1_NOON + 3600

	job := Job{id = 1, epoch = 1, enabled_mask = SRC_CLAUDE_BIT, cycle = .Daily, has_budget = true, budget_cents = 1000, binding_key = binding_key_for(&cfg, SRC_CLAUDE_BIT)}
	scratch := mem.dynamic_arena_allocator(&w.scratch_arena)
	res := refresh(&w, job, worker_stop(&w), scratch)
	testing.expect_value(t, res.outcome, Outcome.Ok)
	if res.outcome != .Ok {
		testing.expect(t, false)
		return
	}
	// 100000 input tokens at $15/M = $1.50 exactly (150% of $10? no: 15%).
	d150, derr := SW.decimal_make(150 * 10_000_000_000, 12, false)
	testing.expect(t, derr == .None)
	testing.expect_value(t, SW.decimal_cmp(res.projection.spend, d150), 0)
	testing.expect_value(t, res.projection.cell_count, 1)
	testing.expect_value(t, res.projection.cells[0].input, u64(100_000))

	// Append a distinct event while idle; same binding reuses the scanner.
	g1_write(t, cp, claude_line("r2", 100_000), true)
	mem.dynamic_arena_free_all(&w.scratch_arena)
	job.id = 2
	res2 := refresh(&w, job, worker_stop(&w), mem.dynamic_arena_allocator(&w.scratch_arena))
	testing.expect_value(t, res2.outcome, Outcome.Ok)
	d300, _ := SW.decimal_make(300 * 10_000_000_000, 12, false)
	testing.expect_value(t, SW.decimal_cmp(res2.projection.spend, d300), 0)
	testing.expect_value(t, res2.projection.cells[0].input, u64(200_000))

	// Clock rollback within the same binding epoch fails at Clock stage.
	w.fixed_secs = G1_NOON - 3600
	job.id = 3
	res3 := refresh(&w, job, worker_stop(&w), mem.dynamic_arena_allocator(&w.scratch_arena))
	testing.expect_value(t, res3.outcome, Outcome.Err)
	testing.expect_value(t, res3.diagnostic.stage, Stage.Clock)
}

@(test)
g1_parse_rejections :: proc(t: ^testing.T) {
	dir := g1_dir(t, "parse")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	testing.expect(t, os.make_directory_all(fmt.tprintf("%s/state", dir)) == nil)
	g1_write(t, cp, claude_line("r1", 1))
	state_dir := fmt.tprintf("%s/state", dir)

	_, e := parse([]string{"--state-dir", state_dir, "--claude", cp, "--bogus"}, context.allocator)
	testing.expect_value(t, e, Config_Error.Usage)
	_, e = parse([]string{"--state-dir", state_dir, "--claude", cp, "--claude", cp}, context.allocator)
	testing.expect_value(t, e, Config_Error.Path)
	_, e = parse([]string{"--state-dir", state_dir, "--claude", cp, "--budget", "1.234"}, context.allocator)
	testing.expect_value(t, e, Config_Error.Budget)
	_, e = parse([]string{"--state-dir", state_dir, "--claude", cp, "--refresh", "0"}, context.allocator)
	testing.expect_value(t, e, Config_Error.Refresh)
	_, e = parse([]string{"--claude", cp}, context.allocator)
	testing.expect_value(t, e, Config_Error.State_Dir)
	_, e = parse([]string{"--state-dir", state_dir}, context.allocator)
	testing.expect_value(t, e, Config_Error.Files)
	_, e = parse([]string{"--state-dir", state_dir, "--claude", "relative.jsonl"}, context.allocator)
	testing.expect_value(t, e, Config_Error.Path)
	// Symlink input rejected before reads.
	sym := fmt.tprintf("%s/sym.jsonl", dir)
	if err := os.symlink(cp, sym); err == nil {
		_, e2 := parse([]string{"--state-dir", state_dir, "--claude", sym}, context.allocator)
		testing.expect_value(t, e2, Config_Error.Path)
	}
}

// Every state-owned name (including absent leaves, the disposable derived
// cache and staging names) is denied as input or limits path, and denial
// creates nothing in the state directory.
@(test)
g1_parse_denies_state_file_aliases :: proc(t: ^testing.T) {
	dir := g1_dir(t, "alias")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	g1_write(t, cp, claude_line("r1", 1))
	names := []string{
		"gauge.lock", "selection-v1", "settings-v1", "menu-usage-v1",
		"dashboard-panels-v1", "derived-usage-v1",
		".settings-v1.123.4", ".derived-usage-v1-77", ".menu-usage-v1.9",
	}
	for n in names {
		p := fmt.tprintf("%s/%s", state_dir, n)
		_, e := parse([]string{"--state-dir", state_dir, "--claude", p}, context.allocator)
		testing.expect_value(t, e, Config_Error.Path)
		// Non-normalized spelling is cleaned before comparison.
		alt := fmt.tprintf("%s/./x/../%s", state_dir, n)
		_, e = parse([]string{"--state-dir", state_dir, "--claude", alt}, context.allocator)
		testing.expect_value(t, e, Config_Error.Path)
		_, e = parse([]string{"--state-dir", state_dir, "--claude", cp, "--rate-limits", p}, context.allocator)
		testing.expect_value(t, e, Config_Error.Path)
		_, e = parse([]string{"--state-dir", state_dir, "--agy", "c", p}, context.allocator)
		testing.expect_value(t, e, Config_Error.Path)
	}
	h, herr := os.read_directory_by_path(state_dir, -1, context.allocator)
	testing.expect(t, herr == nil)
	testing.expect_value(t, len(h), 0)
	if herr == nil { os.file_info_slice_delete(h, context.allocator) }

	// Controls: unrelated names beside the state dir remain admitted.
	for n in ([]string{"settings-v1.jsonl", "rate-limits.json", "notes"}) {
		p := fmt.tprintf("%s/%s", state_dir, n)
		cfg, e := parse([]string{"--state-dir", state_dir, "--claude", p}, context.allocator)
		testing.expect_value(t, e, Config_Error.None)
		if e == .None { destroy_config(&cfg) }
	}
	other := fmt.tprintf("%s/settings-v1", dir) // outside state_dir
	cfg2, e2 := parse([]string{"--state-dir", state_dir, "--claude", other}, context.allocator)
	testing.expect_value(t, e2, Config_Error.None)
	if e2 == .None { destroy_config(&cfg2) }
}

// A symlink outside state_dir that targets a state-owned file is denied by the
// lstat type check (never followed), and the target is left untouched.
@(test)
g1_parse_denies_symlink_to_state_file :: proc(t: ^testing.T) {
	dir := g1_dir(t, "alias-symlink")
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	target := fmt.tprintf("%s/settings-v1", state_dir)
	g1_write(t, target, "keep")
	link := fmt.tprintf("%s/link.jsonl", dir)
	if os.symlink(target, link) != nil { return } // platform without symlinks
	_, e := parse([]string{"--state-dir", state_dir, "--claude", link}, context.allocator)
	testing.expect_value(t, e, Config_Error.Path)
	data, rerr := os.read_entire_file(target, context.temp_allocator)
	testing.expect(t, rerr == nil)
	testing.expect_value(t, string(data), "keep")
}

@(test)
g1_missing_file_is_recoverable_scan_error :: proc(t: ^testing.T) {
	dir := g1_dir(t, "missing")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/nope.jsonl", dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	cfg, cerr := parse([]string{"--state-dir", state_dir, "--claude", cp}, context.allocator)
	testing.expect_value(t, cerr, Config_Error.None) // admitted; fails at scan
	defer destroy_config(&cfg)
	w: Worker
	testing.expect(t, init_worker(&w, &cfg, context.allocator))
	defer destroy_worker(&w)
	w.fixed_now = true
	w.fixed_secs = G1_NOON + 3600
	job := Job{id = 1, epoch = 1, enabled_mask = SRC_CLAUDE_BIT, cycle = .Daily, binding_key = binding_key_for(&cfg, SRC_CLAUDE_BIT)}
	res := refresh(&w, job, worker_stop(&w), mem.dynamic_arena_allocator(&w.scratch_arena))
	testing.expect_value(t, res.outcome, Outcome.Err)
	testing.expect_value(t, res.diagnostic.stage, Stage.Scan)
	// Repair and retry succeeds (clean empty input shows zero).
	g1_write(t, cp, "")
	mem.dynamic_arena_free_all(&w.scratch_arena)
	job.id = 2
	res2 := refresh(&w, job, worker_stop(&w), mem.dynamic_arena_allocator(&w.scratch_arena))
	testing.expect_value(t, res2.outcome, Outcome.Ok)
	testing.expect_value(t, res2.projection.cell_count, 0)
}

@(test)
g1_identity_span_bounds :: proc(t: ^testing.T) {
	testing.expect(t, identity_span_valid(Identity_Span{offset = 65_536, length = 256}, 65_792, 256))
	testing.expect(t, !identity_span_valid(Identity_Span{offset = 65_793, length = 0}, 65_792, 256))
	testing.expect(t, !identity_span_valid(Identity_Span{offset = 65_536, length = 257}, 65_792, 256))
	testing.expect(t, !identity_span_valid(Identity_Span{offset = 0, length = 0}, IDENTITY_POOL_BYTES + 1, 256))
}

@(test)
full_key_capacity_and_interning :: proc(t: ^testing.T) {
	p := new(Projection)
	if !testing.expect(t, p != nil) { return }
	defer free(p)
	model: [256]u8
	for &ch in model { ch = 'x' }
	for i in 0 ..< MAX_CELLS {
		model[0] = u8('A' + i / 26)
		model[1] = u8('a' + i % 26)
		idx, err := group_index(p, 1, {"local", "Claude", string(model[:])})
		testing.expect(t, idx == i && err == 0)
	}
	testing.expect(t, valid_projection(p) && p.used == 11 + MAX_CELLS * 256)
	idx, duplicate := group_index(p, 1, {"local", "Claude", string(model[:])})
	testing.expect(t, idx == MAX_CELLS-1 && duplicate == 0)
	_, overflow := group_index(p, 2, {"local", "Claude", "new"})
	_, reversed := group_index(p, 1, {"local", "Claude", "A"})
	_, oversized := group_index(p, 2, {"local", string(model[:]), "new"})
	testing.expect(t, overflow == 2 && reversed == 6 && oversized == 1)
	testing.expect(t, p.cell_count == MAX_CELLS && p.used == 11 + MAX_CELLS * 256)
}

@(test)
parse_startup_routes :: proc(t: ^testing.T) {
	dir := g1_dir(t, "routes")
	defer os.remove_all(dir)
	source := fmt.tprintf("%s/demo.jsonl", dir)
	g1_write(t, source, "")
	args := []string{"--state-dir", dir, "--claude", source, "--ui", "dashboard", "--ui", "settings"}
	for n in 4 ..= 8 {
		cfg, err := parse(args[:n], context.allocator)
		defer destroy_config(&cfg)
		if n == 4 || n == 6 {
			testing.expect(t, err == .None)
			testing.expect(t, cfg.launch_mode == (.Menu_Only if n == 4 else .Dashboard))
		} else {
			testing.expect(t, err == .Usage)
		}
	}
	args[5] = "settings"
	cfg, err := parse(args[:6], context.allocator)
	defer destroy_config(&cfg)
	testing.expect(t, err == .None && cfg.launch_mode == .Settings)
	args[5] = "Settings"
	_, invalid := parse(args[:6], context.allocator)
	testing.expect(t, invalid == .Usage)
}

@(test)
historical_chart_preserves_live_spend :: proc(t: ^testing.T) {
	dir := g1_dir(t,"historical")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/a.jsonl",dir)
	state := fmt.tprintf("%s/state",dir)
	testing.expect(t,os.make_directory_all(state) == nil)
	g1_write(t,path,claude_line("current",100_000))
	g1_write(t,path,`{"type":"assistant","timestamp":"2023-12-02T12:00:00Z","sessionId":"old","requestId":"old","message":{"role":"assistant","id":"old","model":"claude-opus-4","usage":{"input_tokens":3000,"output_tokens":0}}}`+"\n",true)
	cfg,err := parse([]string{"--state-dir",state,"--claude",path},context.allocator)
	if !testing.expect_value(t,err,Config_Error.None) {return}
	defer destroy_config(&cfg)
	w: Worker
	if !testing.expect(t,init_worker(&w,&cfg,context.allocator)) {return}
	defer destroy_worker(&w)
	w.fixed_now,w.fixed_secs = true,G1_NOON+3600
	job := Job{epoch=1,enabled_mask=SRC_CLAUDE_BIT,cycle=.Daily,binding_key=binding_key_for(&cfg,SRC_CLAUDE_BIT)}
	for lag,i in ([3]i64{0,30,0}) {
		mem.dynamic_arena_free_all(&w.scratch_arena)
		job.id,job.history_days = u64(i+1),lag
		res := refresh(&w,job,worker_stop(&w),mem.dynamic_arena_allocator(&w.scratch_arena))
		if !testing.expectf(t,res.outcome == .Ok,"lag %v error %v",lag,res.diagnostic) {return}
		p := res.projection
		if !testing.expect_value(t,p.cell_count,1) {return}
		testing.expect_value(t,p.cells[0].input,u64(3000 if lag==30 else 100000))
		testing.expect_value(t,p.cells[0].date_ordinal,p.today_ordinal-lag)
		testing.expect_value(t,p.sel_end.secs-p.sel_start.secs,i64(30*86400))
		want,_ := SW.decimal_make(150 * 10_000_000_000,12,false)
		testing.expect(t,p.has_spend && SW.decimal_cmp(p.spend,want)==0)
	}
}

// ---------------------------------------------------------------------------
// plan-gauge-app-core regressions: cutoffs, bounded retry, folding, slots.
// ---------------------------------------------------------------------------

@(private)
row_at :: proc(id, ts, model: string, input: u64) -> string {
	return fmt.tprintf(`{{"type":"assistant","timestamp":"%s","sessionId":"s-%s","requestId":"%s","cwd":"/work","message":{{"role":"assistant","id":"%s","model":"%s","usage":{{"input_tokens":%d,"output_tokens":0}}}}}}`+"\n", ts, id, id, id, model, input)
}

@(private)
core_job :: proc(w: ^Worker, cfg: ^Config, id: u64, mask: u32 = SRC_CLAUDE_BIT) -> Job {
	return Job{id = id, epoch = 1, enabled_mask = mask, cycle = .Daily, has_budget = true, budget_cents = 1000, binding_key = binding_key_for(cfg, mask)}
}

@(private)
core_run :: proc(w: ^Worker, cfg: ^Config, id: u64, secs: i64, mask: u32 = SRC_CLAUDE_BIT) -> Result {
	w.fixed_now, w.fixed_secs, w.fixed_nanos = true, secs, 0
	mem.dynamic_arena_free_all(&w.scratch_arena)
	return refresh(w, core_job(w, cfg, id, mask), worker_stop(w), mem.dynamic_arena_allocator(&w.scratch_arena))
}

// Fresh full-finish totals at `secs` for parity checks.
@(private)
fresh_totals :: proc(t: ^testing.T, cfg: ^Config, secs: i64) -> (spend: SW.Decimal, input: u64, cells: int) {
	w: Worker
	if !testing.expect(t, init_worker(&w, cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r := core_run(&w, cfg, 1, secs)
	if !testing.expect_value(t, r.outcome, Outcome.Ok) { return }
	for ci in 0 ..< r.projection.cell_count { input += r.projection.cells[ci].input }
	return r.projection.spend, input, r.projection.cell_count
}

@(private)
projection_input :: proc(p: ^Projection) -> (n: u64) {
	for ci in 0 ..< p.cell_count { n += p.cells[ci].input }
	return
}

@(private)
core_cfg :: proc(t: ^testing.T, name: string, files: []string) -> (cfg: Config, dir: string, paths: [dynamic]string) {
	dir = g1_dir(t, name)
	state := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state) == nil)
	args := make([dynamic]string, 0, 8, context.temp_allocator)
	append(&args, "--state-dir", state)
	paths = make([dynamic]string, 0, 4, context.temp_allocator)
	for fname in files {
		p := fmt.tprintf("%s/%s", dir, fname)
		append(&paths, p)
		append(&args, "--claude", p)
	}
	err: Config_Error
	cfg, err = parse(args[:], context.allocator)
	testing.expect_value(t, err, Config_Error.None)
	return
}

@(test)
core_fast_path_skips_finish_and_matches_fresh :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-fast", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	g1_write(t, paths[0], row_at("r1", "2024-01-01T11:59:00Z", "claude-opus-4", 100_000))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r1 := core_run(&w, &cfg, 1, G1_NOON)
	testing.expect_value(t, r1.outcome, Outcome.Ok)
	testing.expect(t, w.finish_count == 1 && w.scanner.generation == 1 && w.has_last_ok && w.last_ok_scan_gen == 1)
	testing.expect(t, r1.codex_quota_committed)
	r2 := core_run(&w, &cfg, 2, G1_NOON + 120)
	testing.expect_value(t, r2.outcome, Outcome.Ok)
	testing.expect(t, w.finish_count == 1) // snap.finish skipped
	testing.expect(t, w.scanner.generation == 2 && w.last_ok_scan_gen == 2)
	testing.expect(t, w.last_cutoff_secs == G1_NOON + 120 && w.last_ok_cutoff_secs == G1_NOON + 120)
	testing.expect(t, r2.projection.now_secs == G1_NOON + 120)
	spend, input, cells := fresh_totals(t, &cfg, G1_NOON + 120)
	testing.expect(t, SW.decimal_cmp(r2.projection.spend, spend) == 0 && projection_input(r2.projection) == input && r2.projection.cell_count == cells)
	testing.expect_value(t, input, u64(100_000))
}

@(test)
core_cutoff_boundary_row_forces_finish :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-boundary", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	g1_write(t, paths[0], row_at("r1", "2024-01-01T11:59:00Z", "claude-opus-4", 100_000))
	g1_write(t, paths[0], row_at("r2", "2024-01-01T12:00:00Z", "claude-opus-4", 40_000), true)
	g1_write(t, paths[0], row_at("r3", "2024-01-01T12:01:00Z", "claude-opus-4", 10_000), true)
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r1 := core_run(&w, &cfg, 1, G1_NOON)
	testing.expect_value(t, r1.outcome, Outcome.Ok)
	testing.expect_value(t, projection_input(r1.projection), u64(100_000)) // 12:00 row excluded (exclusive cutoff)
	r2 := core_run(&w, &cfg, 2, G1_NOON + 120)
	testing.expect_value(t, r2.outcome, Outcome.Ok)
	testing.expect_value(t, w.finish_count, u64(2)) // events at/after the cutoff force snap.finish
	testing.expect_value(t, projection_input(r2.projection), u64(150_000))
	spend, input, _ := fresh_totals(t, &cfg, G1_NOON + 120)
	testing.expect(t, SW.decimal_cmp(r2.projection.spend, spend) == 0 && input == 150_000)
}

@(test)
core_capture_cap_exceeded_fails_closed_to_finish :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-cap", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	g1_write(t, paths[0], row_at("r1", "2024-01-01T11:59:00Z", "claude-opus-4", 100_000))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	w.test_cap_override = 1 // smaller than any capture
	testing.expect_value(t, core_run(&w, &cfg, 1, G1_NOON).outcome, Outcome.Ok)
	r2 := core_run(&w, &cfg, 2, G1_NOON + 120)
	testing.expect_value(t, r2.outcome, Outcome.Ok)
	testing.expect_value(t, w.finish_count, u64(2)) // no fast path without a bounded capture
	spend, input, _ := fresh_totals(t, &cfg, G1_NOON + 120)
	testing.expect(t, SW.decimal_cmp(r2.projection.spend, spend) == 0 && projection_input(r2.projection) == input)
	testing.expect(t, REUSE_COMPARE_MAX_BYTES == 16 * 1024 * 1024)
}

@(test)
core_quality_failure_keeps_rollback_and_reuse_state_apart :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-rollback", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	g1_write(t, paths[0], row_at("r1", "2024-01-01T11:59:00Z", "claude-opus-4", 100_000))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	testing.expect_value(t, core_run(&w, &cfg, 1, G1_NOON).outcome, Outcome.Ok)
	// 12:04: valid but unpriced billable row -> finish commits, Quality fails.
	g1_write(t, paths[0], row_at("r2", "2024-01-01T12:03:00Z", "mystery-model-x", 5_000), true)
	r2 := core_run(&w, &cfg, 2, G1_NOON + 240)
	testing.expect(t, r2.outcome == .Err && r2.diagnostic.stage == .Quality && r2.diagnostic.code == 3)
	testing.expect(t, r2.codex_quota_committed && r2.projection == nil)
	testing.expect_value(t, w.scanner.generation, u64(2))
	testing.expect(t, w.last_cutoff_secs == G1_NOON + 240) // rollback cutoff advanced at finish
	testing.expect(t, w.last_ok_scan_gen == 1 && w.last_ok_cutoff_secs == G1_NOON) // reuse state untouched
	// 12:02: behind the rollback cutoff -> Clock code 1 before any scan.
	r3 := core_run(&w, &cfg, 3, G1_NOON + 120)
	testing.expect(t, r3.outcome == .Err && r3.diagnostic.stage == .Clock && r3.diagnostic.code == 1)
	testing.expect(t, !r3.codex_quota_committed)
	testing.expect_value(t, w.scanner.generation, u64(2))
	// 12:05: pre_gen (2) != last_ok_scan_gen (1) blocks stale reuse.
	finishes := w.finish_count
	r4 := core_run(&w, &cfg, 4, G1_NOON + 300)
	testing.expect(t, r4.outcome == .Err && r4.diagnostic.stage == .Quality && r4.diagnostic.code == 3)
	testing.expect_value(t, w.finish_count, finishes + 1)
	testing.expect(t, w.last_ok_scan_gen == 1)
}

@(private)
Retry_Mut :: struct {
	w:       ^Worker,
	b_dir:   string,
	b_moved: string,
	times:   int,
	moved:   bool,
}

// Hooks the two deterministic stop checks in usage_sources: after A is staged
// and before B is processed the untouched B's parent directory is moved, so B's
// stat-first path recheck yields one .Changed; the next check (before the
// retry absorbs staging) restores it so Attempt 1 sees B unchanged (.Reuse).
@(private)
retry_mut_stop :: proc(ctx: rawptr) -> bool {
	m := (^Retry_Mut)(ctx)
	sc := &m.w.scanner
	if !m.moved && m.times == 0 && len(sc.staging.files) == 1 && sc.active == nil {
		m.times += 1
		if os.rename(m.b_dir, m.b_moved) == nil { m.moved = true }
	} else if m.moved {
		if os.rename(m.b_moved, m.b_dir) == nil { m.moved = false }
	}
	return false
}

@(test)
core_single_bounded_refresh_preserves_retry_cache :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-retry", {"a/a.jsonl", "b/b.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	a_dir := fmt.tprintf("%s/a", dir)
	b_dir := fmt.tprintf("%s/b", dir)
	b_moved := fmt.tprintf("%s/b-moved", dir)
	testing.expect(t, os.make_directory_all(a_dir) == nil)
	testing.expect(t, os.make_directory_all(b_dir) == nil)
	g1_write(t, paths[0], row_at("a1", "2024-01-01T11:59:00Z", "claude-opus-4", 100_000))
	g1_write(t, paths[1], row_at("b1", "2024-01-01T11:59:00Z", "claude-opus-4", 50_000))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r1 := core_run(&w, &cfg, 1, G1_NOON)
	if !testing.expect_value(t, r1.outcome, Outcome.Ok) { return }
	testing.expect_value(t, projection_input(r1.projection), u64(150_000))
	// A is rewritten (100k -> 250k); B stays completely untouched.
	g1_write(t, paths[0], row_at("a1", "2024-01-01T11:59:00Z", "claude-opus-4", 250_000))
	m := Retry_Mut{w = &w, b_dir = b_dir, b_moved = b_moved}
	defer if m.moved { os.rename(b_moved, b_dir) }
	w.fixed_now, w.fixed_secs, w.fixed_nanos = true, G1_NOON + 120, 0
	mem.dynamic_arena_free_all(&w.scratch_arena)
	r2 := refresh(&w, core_job(&w, &cfg, 2), S.Stop{should_stop = retry_mut_stop, ctx = &m}, mem.dynamic_arena_allocator(&w.scratch_arena))
	if !testing.expect_value(t, r2.outcome, Outcome.Ok) { return }
	testing.expect_value(t, m.times, 1)
	testing.expect(t, !m.moved)
	sv, _ := S.view(&w.scanner)
	if testing.expect_value(t, len(sv.reports), 2) {
		// Both files report .Reuse with zero payload reads even though A's
		// committed content changed; equivalence must not trust .Reuse alone.
		testing.expect(t, sv.reports[0].step == .Reuse && sv.reports[0].payload_bytes_read == 0)
		testing.expect(t, sv.reports[1].step == .Reuse && sv.reports[1].payload_bytes_read == 0)
	}
	testing.expect_value(t, w.finish_count, u64(2)) // changed input -> full finish, never a skip
	testing.expect_value(t, projection_input(r2.projection), u64(300_000))
	spend, input, _ := fresh_totals(t, &cfg, G1_NOON + 120)
	testing.expect(t, SW.decimal_cmp(r2.projection.spend, spend) == 0 && input == 300_000)
	// Subsequent unchanged poll takes the fast path and preserves the totals.
	r3 := core_run(&w, &cfg, 3, G1_NOON + 240)
	testing.expect_value(t, r3.outcome, Outcome.Ok)
	testing.expect_value(t, w.finish_count, u64(2))
	testing.expect(t, SW.decimal_cmp(r3.projection.spend, spend) == 0 && projection_input(r3.projection) == 300_000)
	sv3, _ := S.view(&w.scanner)
	for rep in sv3.reports { testing.expect_value(t, rep.payload_bytes_read, u64(0)) }
}

@(test)
core_estimated_priced_ok_and_unpriced_rejected :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-quality", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	g1_write(t, paths[0], row_at("e1", "2024-01-01T11:00:00Z", "claude-opus-9-9", 1_000))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r := core_run(&w, &cfg, 1, G1_NOON)
	if testing.expect_value(t, r.outcome, Outcome.Ok) {
		testing.expect(t, r.projection.has_spend && r.projection.cell_count == 1 && r.projection.cells[0].estimated)
	}
	g1_write(t, paths[0], row_at("u1", "2024-01-01T11:30:00Z", "mystery-model-x", 1_000), true)
	r = core_run(&w, &cfg, 2, G1_NOON + 60)
	testing.expect(t, r.outcome == .Err && r.diagnostic.stage == .Quality && r.diagnostic.code == 3 && r.diagnostic.unpriced > 0)
}

@(test)
core_five_thousand_events_fit_growing_scratch :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-5000", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	sb := make([dynamic]u8, 0, 2 << 20, context.temp_allocator)
	for i in 0 ..< 5000 {
		line := row_at(fmt.tprintf("e%05d", i), "2024-01-01T11:00:00Z", "claude-opus-4", 10)
		append(&sb, ..transmute([]u8)line)
	}
	g1_write(t, paths[0], string(sb[:]))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r := core_run(&w, &cfg, 1, G1_NOON)
	if testing.expect_value(t, r.outcome, Outcome.Ok) {
		testing.expect_value(t, projection_input(r.projection), u64(50_000))
	}
}

@(test)
core_many_models_fold_deterministically :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-fold", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	// 1025 distinct estimated models on one (day, machine, agent) key.
	sb := make([dynamic]u8, 0, 2 << 20, context.temp_allocator)
	for i in 0 ..< 1025 {
		line := row_at(fmt.tprintf("m%04d", i), "2024-01-01T11:00:00Z", fmt.tprintf("claude-opus-9-%d", i), u64(i + 1))
		append(&sb, ..transmute([]u8)line)
	}
	g1_write(t, paths[0], string(sb[:]))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r := core_run(&w, &cfg, 1, G1_NOON)
	if !testing.expect_value(t, r.outcome, Outcome.Ok) { return }
	p := r.projection
	testing.expect_value(t, p.cell_count, MAX_CELLS)
	testing.expect(t, valid_projection(p))
	// The two cheapest models (1 and 2 tokens) fold into the single "other".
	others := 0
	for ci in 0 ..< p.cell_count {
		if identity_text(p.pool[:], p.cells[ci].key[2]) == "other" {
			others += 1
			testing.expect_value(t, p.cells[ci].input, u64(3))
			testing.expect(t, p.cells[ci].estimated)
		}
	}
	testing.expect_value(t, others, 1)
	testing.expect_value(t, projection_input(p), u64(1025 * 1026 / 2)) // all lanes conserved
}

@(private)
synth_row :: proc(day: i64, model: string, input: u64, cost_units: u64) -> snap.DailyRow {
	cost, _ := SW.decimal_make(u128(cost_units) * 1_000_000, 12, false)
	// Distinct non-zero lanes so a dropped or swapped lane is detected.
	out, cre, rd := input * 2 + 1, input + 3, input * 5 + 2
	return snap.DailyRow{
		date = SW.date_from_ordinal(day), machine = "local", agent = "Claude", model = model,
		totals = snap.Totals{events = 1, input = input, output = out, creation = cre, read = rd, total_tokens = input + out + cre + rd, cost = cost, has_cost = true},
	}
}

@(test)
core_fold_literal_other_ranking_and_conservation :: proc(t: ^testing.T) {
	p := new(Projection)
	defer free(p)
	rows := make([dynamic]snap.DailyRow, 0, 2200, context.temp_allocator)
	day0 := i64(19_723)
	// Two days; 1100 rows total (> 1024) with ties in cost.
	for d in 0 ..< 2 {
		n := 600 if d == 0 else 500
		for i in 0 ..< n {
			name := fmt.tprintf("m%04d", i)
			append(&rows, synth_row(day0 + i64(d), name, u64(i % 7 + 1), u64(i % 13 + 1)))
		}
		if d == 1 {
			// A literal "other" with the highest cost still folds, never duplicates.
			append(&rows, synth_row(day0 + 1, "other", 77, 10_000))
			append(&rows, synth_row(day0 + 1, "zz", 5, 5_000))
		}
	}
	sel, today: snap.Totals
	sel.has_cost, today.has_cost = true, true
	for r in rows {
		sel.input += r.totals.input; sel.output += r.totals.output; sel.creation += r.totals.creation
		sel.read += r.totals.read; sel.total_tokens += r.totals.total_tokens
		sel.cost, _ = SW.decimal_add(sel.cost, r.totals.cost)
		if SW.date_ordinal(r.date) == day0 + 1 {
			today.input += r.totals.input; today.output += r.totals.output; today.creation += r.totals.creation
			today.read += r.totals.read; today.total_tokens += r.totals.total_tokens
			today.cost, _ = SW.decimal_add(today.cost, r.totals.cost)
		}
	}
	d, canceled := build_cells(p, rows[:], day0, day0 + 29, context.temp_allocator, S.Stop{})
	testing.expect(t, !canceled && d.stage == .None)
	testing.expect(t, p.cell_count <= MAX_CELLS && valid_projection(p))
	// All five lanes and the exact Decimal cost are conserved, overall and for day0 + 1.
	testing.expect_value(t, check_conservation(p, sel, day0, day0 + 29).stage, Stage.None)
	testing.expect_value(t, check_today_active(p, today, day0 + 1).stage, Stage.None)
	// The competing high-cost "zz" keeps its own row with exact lanes; the
	// literal "other" coalesces into exactly one "other" row on day0 + 1.
	zz := synth_row(day0 + 1, "zz", 5, 5_000).totals
	zz_found, other_cells := false, 0
	for ci in 0 ..< p.cell_count {
		c := &p.cells[ci]
		if c.date_ordinal != day0 + 1 { continue }
		switch identity_text(p.pool[:], c.key[2]) {
		case "zz":
			zz_found = true
			testing.expect(t, c.input == zz.input && c.output == zz.output && c.creation == zz.creation && c.read == zz.read && c.total_tokens == zz.total_tokens)
			testing.expect(t, SW.decimal_cmp(c.cost, zz.cost) == 0)
		case "other":
			other_cells += 1
			lit := synth_row(day0 + 1, "other", 77, 10_000).totals
			testing.expect(t, c.input >= lit.input && c.output >= lit.output && c.creation >= lit.creation && c.read >= lit.read)
			testing.expect(t, SW.decimal_cmp(c.cost, lit.cost) >= 0)
		}
	}
	testing.expect(t, zz_found)
	testing.expect_value(t, other_cells, 1)
	// Per day: at most one "other" row and its day-1 total includes the literal one.
	for day in 0 ..< 2 {
		cnt := 0
		for ci in 0 ..< p.cell_count {
			c := &p.cells[ci]
			if c.date_ordinal == day0 + i64(day) && identity_text(p.pool[:], c.key[2]) == "other" {
				cnt += 1
				if day == 1 { testing.expect(t, c.input >= 77) }
			}
		}
		testing.expect(t, cnt <= 1)
	}
	// Sorted canonical order is enforced by group_index; spot check strictly increasing keys.
	for ci in 1 ..< p.cell_count {
		a, b := &p.cells[ci-1], &p.cells[ci]
		testing.expect(t, a.date_ordinal < b.date_ordinal || identity_text(p.pool[:], a.key[2]) < identity_text(p.pool[:], b.key[2]))
	}
}

@(test)
core_exact_1024_rows_not_folded_and_1025_keys_fail_closed :: proc(t: ^testing.T) {
	p := new(Projection)
	defer free(p)
	rows := make([dynamic]snap.DailyRow, 0, 1100, context.temp_allocator)
	for i in 0 ..< 1024 { append(&rows, synth_row(19_723, fmt.tprintf("m%04d", i), 1, 1)) }
	d, _ := build_cells(p, rows[:], 19_700, 19_730, context.temp_allocator, S.Stop{})
	testing.expect(t, d.stage == .None && p.cell_count == 1024)
	testing.expect_value(t, identity_text(p.pool[:], p.cells[1023].key[2]), "m1023")
	// 1025 distinct (day, machine, agent) keys cannot reserve one slot each.
	p2 := new(Projection)
	defer free(p2)
	clear(&rows)
	for i in 0 ..< 1025 { append(&rows, synth_row(19_000 + i64(i), "m", 1, 1)) }
	d2, _ := build_cells(p2, rows[:], 18_000, 20_500, context.temp_allocator, S.Stop{})
	testing.expect(t, d2.stage == .Projection && d2.code == 2)
}

@(test)
core_codex_quota_committed_on_spend_error_and_rotation :: proc(t: ^testing.T) {
	dir := g1_dir(t, "core-quota")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/usage.jsonl", dir)
	head :: "{\"timestamp\":\"2024-01-01T11:00:00Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"cs1\"}}\n{\"timestamp\":\"2024-01-01T11:01:00Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"mystery-codex\"}}\n"
	record :: "{\"timestamp\":\"2024-01-01T11:02:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":null,\"rate_limits\":{\"primary\":{\"window_minutes\":10080,\"used_percent\":27.5},\"secondary\":{\"window_minutes\":300,\"used_percent\":50,\"resets_in_seconds\":90}}}}\n"
	g1_write(t, path, fmt.tprintf("%s%s%s", head, codex_line(80000), record))
	cfg, err := parse([]string{"--state-dir", dir, "--codex", path}, context.allocator)
	if !testing.expect_value(t, err, Config_Error.None) { return }
	defer destroy_config(&cfg)
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r := core_run(&w, &cfg, 1, G1_NOON + 30, SRC_CODEX_BIT)
	testing.expectf(t, r.outcome == .Err && r.diagnostic.stage == .Quality, "outcome %v diag %v", r.outcome, r.diagnostic)
	testing.expect(t, r.codex_quota_committed && r.codex_quota.weekly.present && r.codex_binding_key == w.binding_key)
	// Same-path rotation to a valid quota-free priced file: committed, empty.
	g1_write(t, path, fmt.tprintf("%s%s", codex_head(), codex_line(80000)))
	r = core_run(&w, &cfg, 2, G1_NOON + 60, SRC_CODEX_BIT)
	testing.expect(t, r.outcome == .Ok && r.codex_quota_committed)
	testing.expect(t, !r.codex_quota.weekly.present && !r.codex_quota.five_hour.present)
	// A failed scan commits nothing.
	os.remove(path)
	r = core_run(&w, &cfg, 3, G1_NOON + 120, SRC_CODEX_BIT)
	testing.expect(t, r.outcome == .Err && !r.codex_quota_committed)
}

@(test)
core_mask_and_identity_helpers :: proc(t: ^testing.T) {
	testing.expect_value(t, normalize_pie_mask(u32(1 << 14) | BUDGET_BIT), BUDGET_BIT)
	testing.expect_value(t, normalize_pie_mask(u32(1 << 14)), BUDGET_BIT)
	testing.expect_value(t, normalize_ratio_mask(u32(1 << 14) | u32(1 << 12)), u32(1 << 12))
	testing.expect_value(t, normalize_ratio_mask(CHART_LEGACY_MASK | u32(1 << 13)), u32(1 << 13))
	cur := Settings{enabled_mask = SRC_CLAUDE_BIT}
	testing.expect(t, !patch_changes_query(cur, Patch{enabled_set = true, enabled_mask = SRC_CLAUDE_BIT | SRC_CODEX_BIT}, SRC_CLAUDE_BIT))
	testing.expect(t, patch_changes_query(cur, Patch{enabled_set = true, enabled_mask = SRC_CLAUDE_BIT | SRC_CODEX_BIT}, SRC_CLAUDE_BIT | SRC_CODEX_BIT))
	// Zero (dev, ino) never reads as a duplicate; equal nonzero pairs do.
	dev := [2]u64{0, 5}
	ino := [2]u64{0, 9}
	testing.expect(t, !identity_duplicate(dev[:1], ino[:1], 0, 0))
	testing.expect(t, identity_duplicate(dev[1:], ino[1:], 5, 9))
	testing.expect(t, !identity_duplicate(dev[1:], ino[1:], 5, 10))
}

@(test)
core_slots_lend_release_and_shutdown_without_job :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-slots", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	g1_write(t, paths[0], row_at("r1", "2024-01-01T11:59:00Z", "claude-opus-4", 100_000))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	w.fixed_now, w.fixed_secs = true, G1_NOON
	testing.expect(t, start_worker(&w))
	wait :: proc(t: ^testing.T, w: ^Worker) -> (Result, bool) {
		for _ in 0 ..< 10000 {
			if res, ok := take_completion(w); ok { return res, true }
			time.sleep(1 * time.Millisecond)
		}
		return {}, false
	}
	job := core_job(&w, &cfg, 1)
	testing.expect(t, dispatch(&w, job))
	a, got := wait(t, &w)
	testing.expect(t, got && a.outcome == .Ok && a.projection == &w.slots[a.projection_slot] && w.slot_owner[a.projection_slot] == .Pending_Completion)
	// Promote A to Retained; the other slot serves job 2.
	worker_retain_slot(&w, a.projection_slot)
	testing.expect(t, w.slot_owner[a.projection_slot] == .Retained)
	job.id = 2
	testing.expect(t, dispatch(&w, job))
	b, got2 := wait(t, &w)
	testing.expect(t, got2 && b.projection_slot != a.projection_slot)
	// Both slots occupied (Retained + Pending): no third lend.
	job.id = 3
	testing.expect(t, !dispatch(&w, job))
	// Releasing an inert/out-of-range slot changes nothing; the exact slot frees.
	worker_release_slot(&w, SLOT_NONE)
	worker_release_slot(&w, 5)
	testing.expect(t, !dispatch(&w, job))
	worker_release_slot(&w, b.projection_slot)
	testing.expect(t, w.slot_owner[a.projection_slot] == .Retained && w.slot_owner[b.projection_slot] == .Free)
	testing.expect(t, dispatch(&w, job))
	c, got3 := wait(t, &w)
	testing.expect(t, got3 && c.outcome == .Ok && c.projection_slot == b.projection_slot)
	// Canceled/failed completions still carry the lent (non-retained) slot.
	worker_release_slot(&w, c.projection_slot)
	a_slot := a.projection_slot
	a_spend := a.projection.spend
	a_in := projection_input(a.projection)
	a_cells := a.projection.cell_count
	check_a :: proc(t: ^testing.T, w: ^Worker, slot: i8, spend: SW.Decimal, input: u64, cells: int) {
		p := &w.slots[slot]
		testing.expect(t, w.slot_owner[slot] == .Retained)
		testing.expect(t, SW.decimal_cmp(p.spend, spend) == 0 && projection_input(p) == input && p.cell_count == cells)
	}
	check_a(t, &w, a_slot, a_spend, a_in, a_cells)

	// Run an Err then a Canceled completion through worker_loop; the
	// coordinator releases the exact lent slot (worker_settle) before the
	// queued redispatch lands in it, and slot A stays intact throughout.
	st := init_state(test_settings())
	for kind in 0 ..< 2 {
		id := u64(10 + kind)
		j := core_job(&w, &cfg, id)
		if kind == 0 {
			w.fixed_secs = G1_NOON - 60 // behind the rollback cutoff -> Clock error
		} else {
			w.fixed_secs = G1_NOON + 180
			sync.atomic_store(&w.test_read_gate, 1)
		}
		testing.expect(t, dispatch(&w, j))
		if kind == 1 {
			for _ in 0 ..< 10000 {
				if sync.atomic_load(&w.test_read_hits) >= 1 { break }
				time.sleep(1 * time.Millisecond)
			}
			signal_stop(&w)
			sync.atomic_store(&w.test_read_gate, 0)
		}
		res, gotn := wait(t, &w)
		testing.expect(t, gotn && res.id == id)
		testing.expectf(t, res.outcome == (Outcome.Err if kind == 0 else Outcome.Canceled), "kind %d outcome %v diag %v", kind, res.outcome, res.diagnostic)
		testing.expect(t, res.projection == nil)
		testing.expect_value(t, res.projection_slot, b.projection_slot) // lent, never the retained slot
		testing.expect(t, w.slot_owner[res.projection_slot] == .Pending_Completion)
		if kind == 1 { clear_stop(&w) }
		// Coordinator consumption with a queued refresh.
		st.busy, st.pending, st.issued_job, st.running_epoch = true, true, res.id, res.epoch
		st.settings_epoch, st.retained_slot, st.canceled = res.epoch, a_slot, false
		ev := Event{kind = .Complete, result = res}
		eff := step_ptr(&st, &ev)
		testing.expect(t, eff.retire_result && eff.release_slot == res.projection_slot && eff.retain_slot == SLOT_NONE)
		testing.expect(t, eff.dispatch)
		testing.expect(t, !dispatch(&w, core_job(&w, &cfg, id + 100))) // slot still Pending until settled
		worker_settle(&w, eff)
		testing.expect(t, w.slot_owner[res.projection_slot] == .Free)
		w.fixed_secs = G1_NOON + 120 + i64(kind) * 120
		testing.expect(t, dispatch(&w, core_job(&w, &cfg, id + 100)))
		redo, gotr := wait(t, &w)
		testing.expect(t, gotr && redo.outcome == .Ok && redo.projection_slot == b.projection_slot)
		worker_release_slot(&w, redo.projection_slot)
		check_a(t, &w, a_slot, a_spend, a_in, a_cells)
	}
}

@(test)
core_worker_loop_does_not_start_queued_job_after_shutdown :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-shutdown", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	g1_write(t, paths[0], row_at("r1", "2024-01-01T11:59:00Z", "claude-opus-4", 100_000))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	sync.lock(&w.mutex)
	w.req_job = core_job(&w, &cfg, 1)
	w.req_slot = lend_free_slot_locked(&w)
	w.has_req = true
	sync.unlock(&w.mutex)
	sync.atomic_store(&w.shutdown_flag, 1)
	testing.expect(t, start_worker(&w))
	stop_worker(&w)
	testing.expect(t, !w.scanner_ready && !completion_ready(&w) && !w.has_req)
	testing.expect(t, w.slot_owner[0] == .Free && w.slot_owner[1] == .Free)
}

@(test)
core_oversized_non_usage_line_does_not_withhold_totals :: proc(t: ^testing.T) {
	cfg, dir, paths := core_cfg(t, "core-oversized", {"a.jsonl"})
	defer os.remove_all(dir)
	defer destroy_config(&cfg)
	good := row_at("r1", "2024-01-01T11:59:00Z", "claude-opus-4", 100_000)
	// Exceeds default 1 MiB max_line_bytes (like a base64 image or api-request-blob).
	big_len := 1024 * 1024 + 4096
	buf := make([]u8, len(good) + big_len + 64)
	defer delete(buf)
	n := copy(buf, good)
	n += copy(buf[n:], `{"type":"api-request-blob","data":"`)
	for i in 0 ..< big_len { buf[n + i] = 'x' }
	n += big_len
	n += copy(buf[n:], "\"}\n")
	g1_write(t, paths[0], string(buf[:n]))
	w: Worker
	if !testing.expect(t, init_worker(&w, &cfg, context.allocator)) { return }
	defer destroy_worker(&w)
	r := core_run(&w, &cfg, 1, G1_NOON + 30, SRC_CLAUDE_BIT)
	testing.expectf(t, r.outcome == .Ok, "expected Ok with oversized line, got %v diag=%v", r.outcome, r.diagnostic)
	testing.expect(t, r.projection != nil && r.projection.cell_count == 1 && r.projection.cells[0].input == 100_000)
}
