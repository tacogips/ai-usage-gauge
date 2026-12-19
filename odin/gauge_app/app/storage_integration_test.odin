#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import gauge ".."
import ra "../../resident_app"
import tm "../../tray_model"

st_ts :: proc(secs: i64) -> string {
	days := gauge.floor_div(secs, 86400)
	tod := secs - days * 86400
	y, mo, d := gauge.ordinal_date(days)
	return fmt.tprintf("%04d-%02d-%02dT%02d:%02d:%02dZ", y, mo, d, tod / 3600, (tod % 3600) / 60, tod % 60)
}

st_row :: proc(sess, req, cwd: string, secs: i64, input: u64) -> string {
	return fmt.tprintf(`{{"type":"assistant","timestamp":"%s","sessionId":"%s","requestId":"%s","cwd":"%s","message":{{"role":"assistant","id":"m-%s","model":"claude-sonnet-4","usage":{{"input_tokens":%d,"output_tokens":10}}}}}}` + "\n",
		st_ts(secs), sess, req, cwd, req, input)
}

st_write :: proc(t: ^testing.T, path, data: string, append_mode := false) {
	flags: os.File_Flags = {.Write, .Create}
	if append_mode { flags += {.Append} } else { flags += {.Trunc} }
	f, err := os.open(path, flags)
	testing.expect(t, err == nil && f != nil)
	_, werr := os.write(f, transmute([]u8)data)
	testing.expect(t, werr == nil)
	testing.expect(t, os.close(f) == nil)
}

st_drive_ready :: proc(t: ^testing.T, c: ^Ctx) {
	for _ in 0 ..< 3000 {
		if c.state.status == .Ready { return }
		v: ra.View
		v.phase = .Live
		v.attempt = 7
		v.accepted_revision = c.offered_rev if c.offered_rev != 0 else c.state.accepted_revision
		_ = app_next(v, c)
		time.sleep(2 * time.Millisecond)
	}
	testing.expect(t, c.state.status == .Ready)
}

st_shutdown :: proc(c: ^Ctx) {
	shutdown_ctx(c)
	free(c, context.allocator)
}

st_cells_input :: proc(c: ^Ctx) -> u64 {
	total: u64
	for i in 0 ..< c.state.last_projection.cell_count {
		total += c.state.last_projection.cells[i].input
	}
	return total
}

@(test)
storage_startup_restart_clear_and_edit_persistence :: proc(t: ^testing.T) {
	a := context.allocator
	td, terr := os.temp_dir(context.temp_allocator)
	testing.expect(t, terr == nil)
	root := fmt.tprintf("%s/gauge-storage-itest", td)
	os.remove_all(root)
	testing.expect(t, os.make_directory_all(root) == nil)
	defer os.remove_all(root)
	state_dir := fmt.tprintf("%s/state", root)
	a_path := fmt.tprintf("%s/a.jsonl", root)
	b_path := fmt.tprintf("%s/b.jsonl", root)
	now_s := i64(time.time_to_unix_nano(time.now()) / 1_000_000_000)
	noon := gauge.floor_div(now_s, 86400) * 86400 + 43200
	st_write(t, a_path, st_row("sa", "ra", "/work/alpha", noon - 3600, 100000))
	st_write(t, b_path, st_row("sb", "rb", "/work/beta", noon - 3500, 200000))

	launch := gauge.Launch_Adapter{get = launch_get, set = launch_set}
	ctx, code := startup([]string{
		"--state-dir", state_dir,
		"--claude", a_path, "--claude", b_path,
		"--budget", "25", "--cycle", "weekly", "--refresh", "120",
		"--name", "/work/alpha", " Alpha Name ",
	}, a, launch)
	testing.expect_value(t, code, 0)
	testing.expect(t, ctx != nil)
	if ctx == nil { return }
	ctx.worker.fixed_now = true
	ctx.worker.fixed_secs = noon
	st_drive_ready(t, ctx)
	testing.expect_value(t, st_cells_input(ctx), u64(300000))
	testing.expect_value(t, ctx.state.settings.cycle, gauge.Cycle_Kind.Weekly)
	testing.expect_value(t, ctx.state.settings.budget_cents, u64(2500))
	testing.expect_value(t, ctx.state.settings.refresh_secs, u32(120))
	testing.expect_value(t, len(ctx.names), 1)
	testing.expect_value(t, ctx.names[0].label, "Alpha Name") // trimmed at merge (N5)
	testing.expect(t, ctx.store.index_present) // derived generation installed
	// Durable display edit persists before acknowledgement.
	apply_intent(ctx, tm.Intent{kind = .SetShowCost, flag = false})
	testing.expect(t, !ctx.state.settings.show_cost)
	st_shutdown(ctx)

	// Restart with state-dir alone: selection + settings restored.
	ctx2, code2 := startup([]string{"--state-dir", state_dir}, a, launch)
	testing.expect_value(t, code2, 0)
	if ctx2 == nil { return }
	ctx2.worker.fixed_now = true
	ctx2.worker.fixed_secs = noon
	testing.expect_value(t, ctx2.state.settings.cycle, gauge.Cycle_Kind.Weekly)
	testing.expect_value(t, ctx2.state.settings.refresh_secs, u32(120))
	testing.expect(t, !ctx2.state.settings.show_cost)
	st_drive_ready(t, ctx2)
	testing.expect_value(t, st_cells_input(ctx2), u64(300000))
	// Warm hit: worker recorded zero decoder calls for the prefix.
	testing.expect_value(t, ctx2.worker.last_index_stats.decoder_calls, u64(0))
	testing.expect(t, ctx2.worker.last_index_stats.index_unchanged)
	st_shutdown(ctx2)

	// Directory-filtered restart: only /work/alpha totals count.
	ctx3, code3 := startup([]string{"--state-dir", state_dir, "--directory", "/work/alpha"}, a, launch)
	testing.expect_value(t, code3, 0)
	if ctx3 == nil { return }
	ctx3.worker.fixed_now = true
	ctx3.worker.fixed_secs = noon
	st_drive_ready(t, ctx3)
	testing.expect_value(t, st_cells_input(ctx3), u64(100000))
	st_shutdown(ctx3)

	// Panel summary uses the resolved label (N7) when no real feedback.
	ctx4, code4 := startup([]string{"--state-dir", state_dir}, a, launch)
	testing.expect_value(t, code4, 0)
	if ctx4 == nil { return }
	apply_intent(ctx4, tm.Intent{kind = .OpenSettings})
	testing.expect(t, strings.contains(string(ctx4.panel.feedback[:ctx4.panel.feedback_len]), "Alpha Name"))
	st_shutdown(ctx4)

	// --clear-cache: derived gone, preferences byte-identical.
	prefs_path := fmt.tprintf("%s/preferences.bin", state_dir)
	before, _ := os.read_entire_file(prefs_path, context.temp_allocator)
	_, clear_code := startup([]string{"--state-dir", state_dir, "--clear-cache"}, a, launch)
	testing.expect_value(t, clear_code, 0)
	after, _ := os.read_entire_file(prefs_path, context.temp_allocator)
	testing.expect_value(t, len(after), len(before))
	testing.expect(t, string(after) == string(before))
	_, stat_err := os.lstat(fmt.tprintf("%s/sessions.bin", state_dir), context.temp_allocator)
	testing.expect(t, stat_err != nil)
	// Manual eviction + reopen: cold rebuild matches (S2/S4).
	ctx5, code5 := startup([]string{"--state-dir", state_dir, "--all-directories"}, a, launch)
	testing.expect_value(t, code5, 0)
	if ctx5 == nil { return }
	ctx5.worker.fixed_now = true
	ctx5.worker.fixed_secs = noon
	st_drive_ready(t, ctx5)
	testing.expect_value(t, st_cells_input(ctx5), u64(300000))
	st_shutdown(ctx5)

	// Corrupt preferences: exit 1, bytes preserved, flags cannot clobber.
	bad := make([]u8, len(before), a)
	copy(bad, before)
	bad[40] ~= 0xff
	testing.expect(t, os.write_entire_file(prefs_path, bad) == nil)
	corrupt_bytes, _ := os.read_entire_file(prefs_path, context.temp_allocator)
	ctx6, code6 := startup([]string{"--state-dir", state_dir, "--budget", "99"}, a, launch)
	testing.expect_value(t, code6, 1)
	testing.expect(t, ctx6 == nil)
	kept, _ := os.read_entire_file(prefs_path, context.temp_allocator)
	testing.expect_value(t, len(kept), len(corrupt_bytes))
	testing.expect(t, string(kept) == string(corrupt_bytes))
	delete(bad, a)
}
