#+test
package gauge_app

import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"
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
	res := refresh(&w, job, worker_stop(&w), mem.arena_allocator(&w.arena))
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
	scratch := mem.arena_allocator(&w.arena)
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
	mem.arena_free_all(&w.arena)
	job.id = 2
	res2 := refresh(&w, job, worker_stop(&w), mem.arena_allocator(&w.arena))
	testing.expect_value(t, res2.outcome, Outcome.Ok)
	d300, _ := SW.decimal_make(300 * 10_000_000_000, 12, false)
	testing.expect_value(t, SW.decimal_cmp(res2.projection.spend, d300), 0)
	testing.expect_value(t, res2.projection.cells[0].input, u64(200_000))

	// Clock rollback within the same binding epoch fails at Clock stage.
	w.fixed_secs = G1_NOON - 3600
	job.id = 3
	res3 := refresh(&w, job, worker_stop(&w), mem.arena_allocator(&w.arena))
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
	res := refresh(&w, job, worker_stop(&w), mem.arena_allocator(&w.arena))
	testing.expect_value(t, res.outcome, Outcome.Err)
	testing.expect_value(t, res.diagnostic.stage, Stage.Scan)
	// Repair and retry succeeds (clean empty input shows zero).
	g1_write(t, cp, "")
	mem.arena_free_all(&w.arena)
	job.id = 2
	res2 := refresh(&w, job, worker_stop(&w), mem.arena_allocator(&w.arena))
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
	p: Projection
	model: [256]u8
	for &ch in model { ch = 'x' }
	for i in 0 ..< MAX_CELLS {
		model[0] = u8('A' + i / 26)
		model[1] = u8('a' + i % 26)
		idx, err := group_index(&p, 1, {"local", "Claude", string(model[:])})
		testing.expect(t, idx == i && err == 0)
	}
	testing.expect(t, valid_projection(&p) && p.used == 65_547)
	idx, duplicate := group_index(&p, 1, {"local", "Claude", string(model[:])})
	testing.expect(t, idx == MAX_CELLS-1 && duplicate == 0)
	_, overflow := group_index(&p, 2, {"local", "Claude", "new"})
	_, reversed := group_index(&p, 1, {"local", "Claude", "A"})
	_, oversized := group_index(&p, 2, {"local", string(model[:]), "new"})
	testing.expect(t, overflow == 2 && reversed == 6 && oversized == 1)
	testing.expect(t, p.cell_count == MAX_CELLS && p.used == 65_547)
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
		mem.arena_free_all(&w.arena)
		job.id,job.history_days = u64(i+1),lag
		res := refresh(&w,job,worker_stop(&w),mem.arena_allocator(&w.arena))
		if !testing.expectf(t,res.outcome == .Ok,"lag %v error %v",lag,res.diagnostic) {return}
		p := &res.projection
		if !testing.expect_value(t,p.cell_count,1) {return}
		testing.expect_value(t,p.cells[0].input,u64(3000 if lag==30 else 100000))
		testing.expect_value(t,p.cells[0].date_ordinal,p.today_ordinal-lag)
		testing.expect_value(t,p.sel_end.secs-p.sel_start.secs,i64(30*86400))
		want,_ := SW.decimal_make(150 * 10_000_000_000,12,false)
		testing.expect(t,p.has_spend && SW.decimal_cmp(p.spend,want)==0)
	}
}
