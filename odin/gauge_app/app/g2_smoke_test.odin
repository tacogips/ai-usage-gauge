#+test
#+build darwin
package main

// G2 live Darwin/Gekko acceptance (design.md G2): drives the REAL
// entry callbacks (app_next/app_action/app_observe via
// resident_app.run) with generated temporary Claude opus-4 input at
// a FIXED noon UTC (worker fixed-clock seam; events at 11:00/11:30
// UTC that day). Every amount is read from live observations only:
//   - dashboard_scene totals via ra.test_scene_tokens (the real
//     scene query over the live attempt), never the offered bank;
//   - live tray host title / budget_summary menu label / tooltip
//     and strip (budget ring) pixel checksum via ra.test_tray_view;
//   - resident View barriers (draw_sequence > 0, applied ==
//     accepted revision) and Ended/Idle release before appending;
//   - zero idle draws measured (draw_sequence constant while
//     closed), rep.draws >= 2 in the final Report.
// Script: $1.50 ready -> Open -> live scene/tray -> Close -> Ended +
// Idle -> append 100k while closed -> automatic refresh to $3.00 ->
// Open -> applied 200,000 tokens / $3.00, changed ring -> Quit.
//
//   GAUGE_G2=stage     print the staging marker and return (no native work)
//   GAUGE_G2=baseline  run the live scenario (needs a window-server session)
// Any other value: return immediately (plain `odin test` stays headless).

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import gauge ".."
import ra "../../resident_app"
import tm "../../tray_model"

G2_Ctx :: struct {
	restore, paired: bool,
	c:                 ^Ctx,
	dir:               string,
	claude_path:       string,
	step:              int,
	started_at:        time.Time,
	turns:             int,
	fixed_noon:        i64,
	draws_at_close:    u64,
	draws_closed_final: u64,
	draws_idle_delta:  u64,
	saw_first_ready:   bool,
	saw_live_first:    bool,
	saw_live_reopen:   bool,
	ended_seen:        int,
	events:            int,
	failed_checks:     int,
	appended:          bool,
	ring_first:        u64,
	ring_second:       u64,
	scene_first:       u64,
	scene_reopened:    u64,
	scene_cost_first:  u128, // normalized to scale 12 ($1.50)
	scene_cost_second: u128, // normalized to scale 12 ($3.00)
}

// app_action casts user to ^Ctx; G2_Ctx embeds the real Ctx, so
// wrap instead of passing &G2_Ctx straight through (Pass-3 B3
// type-confusion UB).
g2_action :: proc(intent: tm.Intent, user: rawptr) {
	app_action(intent, (^G2_Ctx)(user).c)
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

g2_quota :: proc(g: ^G2_Ctx, initial: bool) {
	path := fmt.tprintf("%s/codex.jsonl",g.dir)
	f,err := os.open(path,{.Write,.Create,.Append})
	if err != nil || f == nil {g.failed_checks += 1; return}
	defer os.close(f)
	ts := g2_ts(g.fixed_noon-10 if initial else g.fixed_noon)
	line,e := strings.concatenate({`{"type":"event_msg","timestamp":"`,ts,`","payload":{"type":"token_count","info":null,"rate_limits":{"primary":{"window_minutes":300,"used_percent":36},"secondary":{"window_minutes":10080,"used_percent":12}}}}`,"\n"},context.temp_allocator)
	if e != nil {g.failed_checks += 1; return}
	n,we := os.write(f,transmute([]u8)line)
	if we != nil || n != len(line) {g.failed_checks += 1}
}

g2_append :: proc(g: ^G2_Ctx, id: string, secs: i64, input: u64) {
	line := g2_line(id, secs, input)
	f, err := os.open(g.claude_path, {.Write, .Append, .Create})
	if err != nil || f == nil { g.failed_checks += 1; return }
	_, werr := os.write(f, transmute([]u8)line)
	if werr != nil { g.failed_checks += 1 }
	_ = os.close(f)
}

// Live tray summary text (copied out of the host model by the seam).
tray_summary :: proc(obs: ^ra.Tray_Test_View) -> string {
	return string(obs.summary[:obs.summary_copied])
}

tray_title :: proc(obs: ^ra.Tray_Test_View) -> string {
	return string(obs.title[:obs.title_copied])
}

tray_tooltip :: proc(obs: ^ra.Tray_Test_View) -> string {
	return string(obs.tooltip[:obs.tooltip_copied])
}

tray_dashboard :: proc(obs: ^ra.Tray_Test_View) -> string {
	return string(obs.dashboard[:obs.dashboard_copied])
}

// Settled GPU frame on a Live attempt (Pass-3 B3): valid snapshot,
// settled, at least one completed frame, none in flight or failed.
g2_gpu_settled :: proc(v: ra.View) -> bool {
	return v.gpu_valid && v.gpu.settled && v.gpu.completed > 0 &&
		v.gpu.completed == v.gpu.submitted && v.gpu.submitted == v.gpu.finished &&
		v.gpu.failed == 0
}

// Normalize a decimal magnitude to scale 12 (picodollars) for exact
// comparison against $1.50 / $3.00 literals; false if neg or the
// scale is finer than 12 (never expected from scene totals).
scene_cost_scale12 :: proc(mag: u128, scale: u8, neg: bool) -> (u128, bool) {
	if neg { return 0, false }
	out := mag
	if scale < 12 {
		for _ in 0 ..< (12 - scale) { out *= 10 }
	} else if scale > 12 {
		for _ in 0 ..< (scale - 12) {
			if out % 10 != 0 { return 0, false }
			out /= 10
		}
	}
	return out, true
}

// The $1.50 / 15% state from the LIVE tray host: summary label
// "Daily spent $1.50 / $10.00", title "$2" (round-half-even whole
// dollars), EMPTY tooltip (clean), dashboard menu label matching
// the expected phase, ring pixels present (Pass-3 B3).
tray_is_1_50 :: proc(obs: ^ra.Tray_Test_View, dashboard_label: string) -> bool {
	return obs.ok && obs.summary_found && obs.dashboard_found &&
		obs.title_len == obs.title_copied &&
		obs.summary_len == obs.summary_copied && obs.tooltip_len == 0 && obs.tooltip_copied == 0 &&
		obs.dashboard_len == obs.dashboard_copied && tray_dashboard(obs) == dashboard_label &&
		tray_title(obs) == "$2" && strings.contains(tray_summary(obs), "$1.50") &&
		strings.contains(tray_summary(obs), "$10.00") &&
		obs.strip_bytes > 0
}

// The $3.00 / 30% state from the LIVE tray host.
tray_is_3_00 :: proc(obs: ^ra.Tray_Test_View, dashboard_label: string) -> bool {
	return obs.ok && obs.summary_found && obs.dashboard_found &&
		obs.title_len == obs.title_copied &&
		obs.summary_len == obs.summary_copied && obs.tooltip_len == 0 && obs.tooltip_copied == 0 &&
		obs.dashboard_len == obs.dashboard_copied && tray_dashboard(obs) == dashboard_label &&
		tray_title(obs) == "$3" && strings.contains(tray_summary(obs), "$3.00") &&
		strings.contains(tray_summary(obs), "$10.00") &&
		obs.strip_bytes > 0
}

g2_observe :: proc(ev: ra.Event, user: rawptr) {
	g := (^G2_Ctx)(user)
	g.events += 1
	if ev.stage == .Ended { g.ended_seen += 1 }
}

g2_next :: proc(v: ra.View, user: rawptr) -> ra.Input {
	g := (^G2_Ctx)(user)
	c := g.c
	out := app_next(v, c)

	g.turns += 1
	if g.turns > 3000 && g.step < 99 {
		fmt.eprintfln("G2 turn limit exceeded at step %d (cached_limits.valid=%v)", g.step, c.cached_limits.valid)
		g.failed_checks += 1
		g.step = 99
		out.command = .Quit
		return out
	}

	// The limits file is read by its own worker. Usage can be drawn first.
	limits_applied := c.cached_limits.valid && !c.publish_pending && c.state.outstanding_offer == 0 &&
		v.accepted_revision == c.state.accepted_revision
	applied := v.applied_revision == v.accepted_revision && v.accepted_revision != 0 && limits_applied
	switch g.step {
	case 0: // first $1.50 ready + accepted, confirmed on the live tray
		// (applied_revision only advances for a Live attempt, so it
		// is barriered at steps 1/4, not while Idle here.)
		obs0 := ra.test_tray_view()
		if c.state.status == .Ready && c.state.has_projection &&
		   v.accepted_revision == c.state.accepted_revision &&
		   tray_is_1_50(&obs0, "Dashboard") {
			g.saw_first_ready = true
			g.step = 1
			out.command = .Open
			out.attempt = v.attempt
		}
	case 1: // live dashboard drawn; read REAL scene + tray, then close
		if v.phase == .Live && v.draw_sequence > 0 && applied && g2_gpu_settled(v) {
			tokens, mag, scale, neg, present, ok := ra.test_scene_cost()
			cost12, cok := scene_cost_scale12(mag, scale, neg)
			obs := ra.test_tray_view()
			// Wait-style barrier: a lagging tray/scene republication
			// simply retries next turn; the 3000-turn cap fails a
			// genuine never-match (Pass-3 B3 additions).
			if ok && present && tokens == 100_000 && cok && cost12 == 1_500_000_000_000 &&
			   tray_tooltip(&obs) == "" && tray_is_1_50(&obs, "Dashboard") {
				if !g2_rings("15%","83%") {
					g.failed_checks += 1
				}
				g.scene_first = tokens
				g.scene_cost_first = cost12
				g.ring_first = obs.strip_checksum
				g.saw_live_first = true
				if g.restore {
					if !ra.test_subscription_layout(g.paired) {g.failed_checks += 1}
					g.step = 2
					out.command = .Close
					out.attempt = v.attempt
					return out
				}
				if ra.test_subscription_layout(g.paired) || !ra.test_drag_subscription(g.paired) {
					fmt.println("Drag failed")
					g.failed_checks += 1
				}
				g.draws_at_close = v.draw_sequence
				g.step = 5
			}
		}
	case 5:
		if v.phase == .Live && v.draw_sequence > g.draws_at_close && applied && g2_gpu_settled(v) {
				if !ra.test_subscription_layout(g.paired) || !g2_rings("15%","83%") {g.failed_checks += 1}
				g.step = 2
				out.command = .Close
				out.attempt = v.attempt
		}
	case 2: // only after Ended + Idle release: append while closed
		if g.ended_seen >= 1 && v.phase == .Idle {
			if !g.appended {
				g2_quota(g,false)
				g2_append(g, "g2-second", g.fixed_noon - 1800, 100_000)
				g.appended = true
			}
			g.draws_at_close = v.draw_sequence
			g.step = 3
		}
	case 3: // automatic refresh to $3.00 while closed; zero idle draws
		// Strict Idle on EVERY closed turn (B3), not merely "not Live".
		if v.phase != .Idle { g.failed_checks += 1 }
		if v.draw_sequence != g.draws_at_close { g.failed_checks += 1 }
		g.draws_closed_final = v.draw_sequence
		obs := ra.test_tray_view()
		if c.state.status == .Ready && c.state.has_projection &&
		   v.accepted_revision == c.state.accepted_revision &&
		   tray_is_3_00(&obs, "Dashboard") {
			g.ring_second = obs.strip_checksum
			g.draws_idle_delta = g.draws_closed_final - g.draws_at_close
			g.step = 4
			out.command = .Open
			out.attempt = v.attempt
		}
	case 4: // reopened: applied scene reads 200k/$3.00, ring changed, quit
		if v.phase == .Live && v.draw_sequence > 0 && applied && g2_gpu_settled(v) {
			tokens, mag, scale, neg, present, ok := ra.test_scene_cost()
			cost12, cok := scene_cost_scale12(mag, scale, neg)
			obs := ra.test_tray_view()
			if ok && present && tokens == 200_000 && cok && cost12 == 3_000_000_000_000 &&
			   tray_tooltip(&obs) == "" && tray_is_3_00(&obs, "Dashboard") &&
			   g.ring_second != 0 && obs.strip_checksum == g.ring_second &&
			   g.ring_first != 0 && obs.strip_checksum != g.ring_first {
				if !g2_rings("30%","64%") {
					g.failed_checks += 1
				}
				if !ra.test_subscription_layout(g.paired) {g.failed_checks += 1}
				g.scene_reopened = tokens
				g.scene_cost_second = cost12
				g.saw_live_reopen = true
				g.step = 99
				out.command = .Quit
			}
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
	persist :: #config(PANEL_RESTART_DIR,"")
	restore := mode == "restore" || mode == "paired"
	corrupt := mode == "corrupt"
	if mode != "baseline" && !restore && !corrupt { return }
	if (restore || corrupt) && !testing.expect(t, len(persist) > 0) {return}

	td, terr := os.temp_dir(context.temp_allocator)
	testing.expect(t, terr == nil)
	dir := fmt.tprintf("%s/gauge-g2-%d", td, os.get_pid())
	_ = os.remove_all(dir)
	testing.expect(t, os.make_directory_all(dir) == nil)
	defer os.remove_all(dir)
	state_dir := persist if len(persist) > 0 else fmt.tprintf("%s/state", dir)
	if !restore && !corrupt {
		testing.expect(t, os.make_directory_all(state_dir) == nil)
		testing.expect(t, os.chmod(state_dir, {.Read_User, .Write_User, .Execute_User}) == nil)
	}
	claude_path := fmt.tprintf("%s/a.jsonl", dir)
	g := G2_Ctx{restore = restore, paired = corrupt || mode == "paired", dir = dir, claude_path = claude_path, started_at = time.now()}
	// Fixed noon UTC today (design G2), via the worker clock seam.
	now_s := g2_now_secs()
	g.fixed_noon = gauge.floor_div(now_s, 86400) * 86400 + 43200
	g2_quota(&g,true)
	g2_append(&g, "g2-first", g.fixed_noon - 3600, 100_000)
	testing.expect(t, g.failed_checks == 0)

	if !restore && !corrupt {
		limits, alloc_err := strings.concatenate({`{"claude":{"observedAt":"`,g2_ts(g.fixed_noon),`","windows":[{"kind":"weekly","remainingPercent":61}]},"codex":{"observedAt":"`,g2_ts(g.fixed_noon-5),`","windows":[{"kind":"weekly","remainingPercent":94},{"kind":"fiveHour","remainingPercent":83}]},`,
			`"gemini":{"observedAt":"`,g2_ts(g.fixed_noon),`","windows":[{"kind":"fiveHour","remainingPercent":59}]},`,
			`"kiro":{"observedAt":"`,g2_ts(g.fixed_noon),`","credits":{"enabled":true,"usedPercent":75}},`,
			`"muse":{"observedAt":"`,g2_ts(g.fixed_noon),`","windows":[{"kind":"weekly","remainingPercent":75}]}}`},context.temp_allocator)
		testing.expect(t, alloc_err == nil)
		f, ferr := os.open(fmt.tprintf("%s/rate-limits.json",state_dir),{.Write,.Create,.Excl})
		testing.expect(t, ferr == nil)
		if ferr != nil {return}
		n, werr := os.write(f,transmute([]u8)limits)
		_ = os.close(f)
		testing.expect(t, werr == nil && n == len(limits))
	}

	cfg, cerr := gauge.parse([]string{"--state-dir", state_dir, "--claude", claude_path, "--codex",fmt.tprintf("%s/codex.jsonl",dir), "--rate-limits", fmt.tprintf("%s/rate-limits.json",state_dir), "--budget", "10", "--refresh", "1"}, context.allocator)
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
	c.worker.fixed_now = true
	c.worker.fixed_secs = g.fixed_noon
	g.c = c

	busy, locked := acquire_lock(cfg.state_dir, c)
	testing.expect(t, locked && !busy)
	defer release_lock(c)
	if restore {
		testing.expect(t, (.Overview in c.last_order.left) if g.paired else c.last_order.items[0] == .Subscription)
	} else {
		testing.expect(t, c.last_order == {})
	}
	c.accepted_idx = 0
	testing.expect(t, build_snapshot(c, 0, 1))
	testing.expect(t, gauge.start_worker(&c.worker))
	testing.expect(t, limits_worker_start(c))
	defer {
		gauge.signal_stop(&c.worker)
		gauge.stop_worker(&c.worker)
		limits_worker_stop(&c.limits_worker)
		_, _ = gauge.take_completion(&c.worker)
		for i in 0 ..< 2 { bank_free(&c.banks[i], context.allocator) }
	}

	rep := ra.run(ra.Config{
		instance = 1,
		initial_order = c.last_order,
		initial = &c.banks[0].snap,
		next = g2_next,
		action = g2_action,
		observe = g2_observe,
		user = &g,
		allocator = context.allocator,
	})

	saved := read_order(c.state_fd)
	testing.expect(t,saved == c.last_order)
	if g.paired {
		testing.expect(t, saved.items[0] == .Overview && saved.items[1] == .Subscription && .Overview in saved.left)
	} else {
		testing.expect(t, saved.items[0] == .Subscription && saved.items[1] == .Overview && saved.left == {})
	}
	testing.expect(t, g.saw_first_ready)
	testing.expect(t, g.saw_live_first)
	testing.expect(t, g.saw_live_reopen)
	testing.expect_value(t, g.scene_first, u64(100_000))
	testing.expect_value(t, g.scene_reopened, u64(200_000))
	testing.expect_value(t, g.scene_cost_first, u128(1_500_000_000_000))
	testing.expect_value(t, g.scene_cost_second, u128(3_000_000_000_000))
	testing.expect_value(t, g.draws_idle_delta, u64(0))
	testing.expect(t, g.ring_first != 0 && g.ring_second != 0 && g.ring_first != g.ring_second)
	testing.expect(t, g.failed_checks == 0)
	testing.expect(t, rep.severity == .Clean || rep.severity == .Recovered)
	testing.expect(t, rep.opens >= 2 && rep.ended >= 2)
	testing.expect(t, rep.draws >= 2)
	testing.expect(t, rep.cleanup_complete)
	if t.error_count != 0 || g.failed_checks != 0 || !g.saw_live_reopen {return}
	fmt.eprintfln("GAUGE_G2_OK opens=%d ended=%d events=%d draws=%d draws_idle_delta=%d scene=%d/%d ring=%x/%x severity=%v first=%v/%v turns=%d", rep.opens, rep.ended, g.events, rep.draws, g.draws_idle_delta, g.scene_first, g.scene_reopened, g.ring_first, g.ring_second, rep.severity, rep.first_error.code, rep.first_error.stage, g.turns)
}

g2_rings :: proc(budget,codex: string) -> bool {
	for label in ([6]string{budget,"61%",codex,"59%","25%","75%"}) {
		if !ra.test_scene_ring(label) {
			fmt.println("Missing dashboard ring",label)
			return false
		}
	}
	return true
}
