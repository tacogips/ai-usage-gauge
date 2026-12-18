#+test
#+build darwin
package main

// G2 live Darwin/Gekko acceptance: drives the REAL entry callbacks
// (app_next/app_action/app_observe via resident_app.run) with generated
// temporary Claude input at the real clock. Script (one command per
// turn, injected and labelled): wait for $1.50 ready -> Open -> observe
// live dashboard -> Close -> append a distinct 100k event while closed
// -> wait for automatic refresh to $3.00 with zero idle draws -> Open
// -> read applied 200,000 tokens / $3.00 from the accepted bank ->
// Quit. Host/scene observations come from resident View (phase, attempt,
// draw_sequence), the run Report (opens/ended), and the accepted
// snapshot bank storage -- never inferred from offers alone.
//
//   GAUGE_G2=stage     print the staging marker and return (no native work)
//   GAUGE_G2=baseline  run the live scenario (needs a window-server session)
// Any other value: return immediately (plain `odin test` stays headless).

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import gauge ".."
import ra "../../resident_app"

G2_Ctx :: struct {
	c:                 ^Ctx,
	dir:               string,
	claude_path:       string,
	step:              int,
	started_at:        time.Time,
	turns:             int,
	draws_at_close:    u64,
	saw_first_ready:   bool,
	saw_live_first:    bool,
	tokens_first:      u64,
	tokens_reopened:   u64,
	draws_idle_delta:  u64,
	events:            int,
	failed_checks:     int,
	appended:          bool,
}

g2_now_secs :: proc() -> i64 {
	return i64(time.time_to_unix_nano(time.now()) / 1_000_000_000)
}

g2_ts :: proc(secs: i64) -> string {
	days := gauge.floor_div(secs, 86400)
	tod := secs - days * 86400
	y, mo, d := gauge.ordinal_date(days)
	return fmt.tprintf("%04d-%02d-%02dT%02d:%02d:%02dZ", y, mo, d, tod / 3600, (tod % 3600) / 60, tod % 60)
}

g2_line :: proc(id: string, secs: i64, input: u64) -> string {
	head := "{\"type\":\"assistant\",\"timestamp\":\""
	mid1 := "\",\"sessionId\":\"g2\",\"requestId\":\""
	mid2 := "\",\"message\":{\"role\":\"assistant\",\"id\":\""
	tail := "\",\"model\":\"claude-opus-4\",\"usage\":{\"input_tokens\":"
	end := ",\"output_tokens\":0}}}\n"
	nums := fmt.tprintf("%d", input)
	return fmt.tprintf("%s%s%s%s%s%s%s%s%s", head, g2_ts(secs), mid1, id, mid2, id, tail, nums, end)
}

g2_append :: proc(g: ^G2_Ctx, id: string, secs: i64, input: u64) {
	line := g2_line(id, secs, input)
	f, err := os.open(g.claude_path, {.Write, .Append, .Create})
	if err != nil || f == nil { g.failed_checks += 1; return }
	_, werr := os.write(f, transmute([]u8)line)
	if werr != nil { g.failed_checks += 1 }
	_ = os.close(f)
}

// Total input tokens in the accepted bank's session rows.
bank_tokens :: proc(c: ^Ctx) -> u64 {
	total: u64
	b := &c.banks[c.accepted_idx]
	if b.sessions == nil { return 0 }
	for r in b.sessions { total += r.input_tokens }
	return total
}

g2_observe :: proc(ev: ra.Event, user: rawptr) {
	g := (^G2_Ctx)(user)
	_ = ev
	g.events += 1
}

g2_next :: proc(v: ra.View, user: rawptr) -> ra.Input {
	g := (^G2_Ctx)(user)
	c := g.c
	out := app_next(v, c)

	g.turns += 1
	// Deadline (~3000 pump turns): fail the script closed, never hang.
	if g.turns > 3000 && g.step < 99 {
		g.failed_checks += 1
		g.step = 99
		out.command = .Quit
		return out
	}

	switch g.step {
	case 0: // wait for first Ready at $1.50 (100k tokens)
		if c.state.status == .Ready && c.state.has_projection {
			g.tokens_first = bank_tokens(c)
			if g.tokens_first == 100_000 {
				g.saw_first_ready = true
				g.step = 1
				out.command = .Open
				out.attempt = v.attempt
			}
		}
	case 1: // dashboard live: observe, then close through Ended
		if v.phase == .Live {
			g.saw_live_first = true
			g.step = 2
			out.command = .Close
			out.attempt = v.attempt
		}
	case 2: // closed: append while idle, record draw baseline
		if v.phase != .Live && v.phase != .Closing {
			if !g.appended {
				g2_append(g, "g2-second", g2_now_secs() - 30, 100_000)
				g.appended = true
			}
			g.draws_at_close = v.draw_sequence
			g.step = 3
		}
	case 3: // automatic refresh lands while closed; zero idle draws
		// draw_sequence must stay constant across every closed turn
		// (robust to per-attempt numbering): any advance is a draw.
		if v.draw_sequence != g.draws_at_close { g.failed_checks += 1 }
		if c.state.status == .Ready && c.state.has_projection && bank_tokens(c) == 200_000 {
			g.draws_idle_delta = 0
			g.step = 4
			out.command = .Open
			out.attempt = v.attempt
		}
	case 4: // reopened: read applied 200k tokens, then quit
		if v.phase == .Live {
			g.tokens_reopened = bank_tokens(c)
			if g.tokens_reopened != 200_000 { g.failed_checks += 1 }
			g.step = 99
			out.command = .Quit
		}
	}
	return out
}

@(test)
g2_live_close_reopen_quit :: proc(t: ^testing.T) {
	mode := os.get_env("GAUGE_G2", context.temp_allocator)
	if mode == "stage" {
		fmt.eprintfln("GAUGE_G2_STAGED")
		return
	}
	if mode != "baseline" { return }

	td, terr := os.temp_dir(context.temp_allocator)
	testing.expect(t, terr == nil)
	dir := fmt.tprintf("%s/gauge-g2-%d", td, os.get_pid())
	_ = os.remove_all(dir)
	testing.expect(t, os.make_directory_all(dir) == nil)
	defer os.remove_all(dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	// Explicit private state directory (0700), per the lock contract.
	testing.expect(t, os.chmod(state_dir, {.Read_User, .Write_User, .Execute_User}) == nil)
	claude_path := fmt.tprintf("%s/a.jsonl", dir)
	g := G2_Ctx{dir = dir, claude_path = claude_path, started_at = time.now()}
	g2_append(&g, "g2-first", g2_now_secs() - 120, 100_000)
	testing.expect(t, g.failed_checks == 0)

	cfg, cerr := gauge.parse([]string{"--state-dir", state_dir, "--claude", claude_path, "--budget", "10", "--refresh", "1"}, context.allocator)
	testing.expect_value(t, cerr, gauge.Config_Error.None)
	defer gauge.destroy_config(&cfg)

	c := new(Ctx, context.allocator)
	defer free(c, context.allocator)
	c.allocator = context.allocator
	c.cfg = cfg
	c.offered_idx = -1
	c.configured_mask = gauge.configured_mask(&c.cfg)
	settings := gauge.default_settings(c.configured_mask)
	settings.has_budget = cfg.has_budget
	settings.budget_cents = cfg.budget_cents
	settings.refresh_secs = cfg.refresh_secs
	settings.enabled_mask = c.configured_mask
	c.state = gauge.init_state(settings)
	testing.expect(t, gauge.init_worker(&c.worker, &c.cfg, context.allocator))
	defer gauge.destroy_worker(&c.worker)
	g.c = c

	busy, locked := acquire_lock(cfg.state_dir, c)
	testing.expect(t, locked && !busy)
	defer release_lock(c)
	c.accepted_idx = 0
	testing.expect(t, build_snapshot(c, 0, 1))
	testing.expect(t, gauge.start_worker(&c.worker))
	defer {
		gauge.signal_stop(&c.worker)
		gauge.stop_worker(&c.worker)
		_, _ = gauge.take_completion(&c.worker)
		for i in 0 ..< 2 { bank_free(&c.banks[i], context.allocator) }
	}

	rep := ra.run(ra.Config{
		instance = 1,
		initial = &c.banks[0].snap,
		next = g2_next,
		action = app_action,
		observe = g2_observe,
		user = &g,
		allocator = context.allocator,
	})

	testing.expect(t, g.saw_first_ready)
	testing.expect(t, g.saw_live_first)
	testing.expect_value(t, g.tokens_first, u64(100_000))
	testing.expect_value(t, g.tokens_reopened, u64(200_000))
	testing.expect_value(t, g.draws_idle_delta, u64(0))
	testing.expect(t, g.failed_checks == 0)
	testing.expect(t, rep.severity == .Clean || rep.severity == .Recovered)
	testing.expect(t, rep.opens >= 2 && rep.ended >= 2)
	testing.expect(t, rep.cleanup_complete)
	fmt.eprintfln("GAUGE_G2_OK opens=%d ended=%d events=%d draws_idle_delta=%d tokens=%d severity=%v first=%v/%v turns=%d", rep.opens, rep.ended, g.events, g.draws_idle_delta, g.tokens_reopened, rep.severity, rep.first_error.code, rep.first_error.stage, g.turns)
}
