#+test
#+build darwin
package resident_app

// Time-bounded native smoke, one scenario per fresh process. Drives the real tray and
// dashboard together through the production run path. Commands, the snapshot
// replacement and the single on_init refusal are INJECTED (labelled so in the evidence);
// status publication, pump/poll outcomes, driver phases, adapter calls and GPU results
// are observed from their real sources. This does not claim a native menu click, a
// native red-button close or physical visibility.
//
//   RESIDENT_SMOKE=stage      print the staging marker and return (no native work)
//   RESIDENT_SMOKE=baseline   open, draw, close, idle update, reopen, draw, quit
//   RESIDENT_SMOKE=recovery   refused first attempt, then a successful second attempt

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import tm "../tray_model"
import uw "../usage_windows"
import ds "../dashboard_scene"

DEADLINE_SECONDS :: 20.0

Fixture :: struct {
	days:     []uw.DayBoundary,
	offsets:  []uw.OffsetSegment,
	sessions: []uw.SessionRecord,
}

fixture_row :: proc(day: int, hour: i64, agent, cost: string, tokens: u64) -> uw.SessionRecord {
	d, _ := uw.decimal_parse(cost)
	ord := uw.date_ordinal(uw.Date{2026, 3, u8(day)})
	return uw.SessionRecord {
		timestamp = uw.Instant{secs = ord * 86400 + hour * 3600},
		agent = agent,
		model = "m1",
		cost = d,
		input_tokens = tokens,
		output_tokens = tokens / 2,
		quality = .Timestamped,
		machine = "local",
	}
}

fixture_make :: proc(scale: u64) -> Fixture {
	f: Fixture
	f.days = make([]uw.DayBoundary, 30)
	for i in 0 ..< 30 {
		d := uw.Date{2026, 3, u8(2 + i)}
		start := uw.date_ordinal(d) * 86400
		f.days[i] = uw.DayBoundary{d, uw.Instant{secs = start}, uw.Instant{secs = start + 86400}}
	}
	f.offsets = make([]uw.OffsetSegment, 1)
	f.offsets[0] = uw.OffsetSegment{f.days[0].start, f.days[29].end, 0}
	f.sessions = make([]uw.SessionRecord, 3)
	f.sessions[0] = fixture_row(5, 3, "A", "1.25", 10 * scale)
	f.sessions[1] = fixture_row(20, 4, "A", "0.5", 7 * scale)
	f.sessions[2] = fixture_row(31, 5, "B", "2.0", 100 * scale)
	return f
}

fixture_destroy :: proc(f: ^Fixture) {
	delete(f.days)
	delete(f.offsets)
	delete(f.sessions)
	f^ = {}
}

snapshot_for :: proc(f: Fixture, revision: u64, spend_mag: u64) -> Snapshot {
	return Snapshot {
		revision = revision,
		tray = tm.Input {
			sample = tm.Sample{present = true, spend = uw.Decimal{mag = u128(spend_mag), scale = 1}},
			budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
			cycle = uw.Cycle{kind = .Daily},
			pie_mask = tm.BUDGET_BIT,
			ratio_mask = tm.BUDGET_BIT,
			menu_mask = tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT,
			show_cost = true,
			default_refresh = 60,
			now = uw.Instant{secs = 2_000},
		},
		content = .Ready,
		source = ds.Source_Input{table = uw.DayTable{days = f.days}, offsets = f.offsets, sessions = f.sessions, end = f.days[29].end},
	}
}

Smoke :: struct {
	scenario:    string,
	start:       time.Tick,
	stage:       int,
	idle_turns:  int,
	b_injected:  bool,
	timed_out:   bool,
	ended_seen:  int,
	live_frames: [3]bool,
	a, b:        Snapshot,
	quit_sent:   bool,
}

elapsed :: proc(s: ^Smoke) -> f64 {
	return time.duration_seconds(time.tick_diff(s.start, time.tick_now()))
}

frame_done :: proc(v: View) -> bool {
	return v.draw_sequence > 0 && v.gpu_valid && v.gpu.settled && v.gpu.completed > 0 && v.gpu.submitted == v.gpu.finished && v.gpu.failed == 0
}

evidence_view :: proc(tag: string, v: View) {
	fmt.printfln(
		"EVIDENCE %s phase=%v attempt=%d accepted=%d applied=%d draw_seq=%d gpu_valid=%v settled=%v submitted=%d finished=%d completed=%d failed=%d",
		tag, v.phase, v.attempt, v.accepted_revision, v.applied_revision, v.draw_sequence, v.gpu_valid,
		v.gpu.settled, v.gpu.submitted, v.gpu.finished, v.gpu.completed, v.gpu.failed,
	)
}

observe :: proc(e: Event, user: rawptr) {
	s := (^Smoke)(user)
	#partial switch e.stage {
	case .Ended:
		s.ended_seen += 1
		fmt.printfln(
			"EVIDENCE source=driver ended attempt=%d failure=%v reason=%v init_calls=%d accepted_inits=%d draw_calls=%d close_calls=%d submitted=%d finished=%d completed=%d failed=%d",
			e.view.attempt, e.result.failure, e.result.reason, e.init_calls, e.accepted_inits, e.draw_calls,
			e.close_calls, e.result.gpu.submitted, e.result.gpu.finished, e.result.gpu.completed, e.result.gpu.failed,
		)
	case .Pump:
		if e.view.phase == .Idle && e.has_pump && e.status == .Ok {
			fmt.printfln("EVIDENCE source=native pump phase=Idle attempt=%d status=%v", e.view.attempt, e.pump)
		}
	case .Poll:
		fmt.printfln("EVIDENCE source=native poll phase=%v outcome=%v empty=%v", e.view.phase, e.host.outcome, e.host.outcome == .Empty)
	case .Attach:
		fmt.printfln("EVIDENCE source=native attach revision=%d lifetime=%d slot=%d", e.host.installed.revision, e.host.installed.lifetime, e.host.installed.slot)
	case .Update:
		fmt.printfln(
			"EVIDENCE source=native update disposition=%v committed=%v installed_revision=%d phase=%v lifetime=%d slot=%d",
			e.disposition, e.host.publication_committed, e.host.installed.revision, e.view.phase, e.host.installed.lifetime, e.host.installed.slot,
		)
	case .Issue:
		fmt.printfln("EVIDENCE source=adapter issue disposition=%v attempt=%d", e.disposition, e.view.attempt)
	case .Release:
		fmt.printfln("EVIDENCE source=adapter release attempt=%d", e.view.attempt)
	case .Invalidate:
		fmt.printfln("EVIDENCE source=native invalidate disposition=%v detach_attempted=%v cleanup=%v", e.disposition, e.host.detach_attempted, e.host.cleanup_complete)
	}
}

quit_now :: proc(s: ^Smoke) -> Input {
	s.quit_sent = true
	return Input{command = .Quit}
}

// Scripted injection, one command per turn. Every command is injected.
next_baseline :: proc(v: View, user: rawptr) -> Input {
	s := (^Smoke)(user)
	if elapsed(s) > DEADLINE_SECONDS {
		s.timed_out = true
		return quit_now(s)
	}
	switch s.stage {
	case 0:
		if v.phase == .Idle && v.attempt == 0 {
			s.idle_turns += 1
			if s.idle_turns >= 3 {
				fmt.println("EVIDENCE source=injected command=Open attempt=0 (idle draws: none)")
				s.stage = 1
				return Input{command = .Open, attempt = 0}
			}
		}
	case 1:
		if v.phase == .Live && v.attempt == 1 && frame_done(v) {
			evidence_view("source=native live1", v)
			fmt.println("EVIDENCE source=injected command=Open attempt=1 (duplicate)")
			s.stage = 2
			return Input{command = .Open, attempt = 1}
		}
	case 2:
		fmt.println("EVIDENCE source=injected command=Close attempt=1")
		s.stage = 3
		return Input{command = .Close, attempt = 1}
	case 3:
		if v.phase == .Idle && v.attempt == 1 && s.ended_seen == 1 {
			s.idle_turns += 1
			if s.idle_turns >= 6 {
				evidence_view("source=native idle_after_close", v)
				fmt.println("EVIDENCE source=injected replacement revision=2")
				s.stage = 4
				return Input{replacement = &s.b}
			}
		}
	case 4:
		if v.accepted_revision == 2 {
			evidence_view("source=native idle_after_update", v)
			fmt.println("EVIDENCE source=injected command=Open attempt=1 (reopen)")
			s.stage = 5
			return Input{command = .Open, attempt = 1}
		}
	case 5:
		if v.phase == .Live && v.attempt == 2 && frame_done(v) {
			evidence_view("source=native live2", v)
			fmt.println("EVIDENCE source=injected command=Quit")
			s.stage = 6
			return quit_now(s)
		}
	}
	return {}
}

next_recovery :: proc(v: View, user: rawptr) -> Input {
	s := (^Smoke)(user)
	if elapsed(s) > DEADLINE_SECONDS {
		s.timed_out = true
		return quit_now(s)
	}
	switch s.stage {
	case 0:
		if v.phase == .Idle && v.attempt == 0 {
			s.idle_turns += 1
			if s.idle_turns >= 2 {
				fmt.println("EVIDENCE source=injected command=Open attempt=0 (first, init will be refused)")
				s.stage = 1
				return Input{command = .Open, attempt = 0}
			}
		}
	case 1:
		if v.phase == .Idle && v.attempt == 1 && s.ended_seen == 1 {
			s.idle_turns += 1
			if s.idle_turns >= 4 {
				fmt.println("EVIDENCE source=injected command=Open attempt=1 (recovery)")
				s.stage = 2
				return Input{command = .Open, attempt = 1}
			}
		}
	case 2:
		if v.phase == .Live && v.attempt == 2 && frame_done(v) {
			evidence_view("source=native live_recovered", v)
			fmt.println("EVIDENCE source=injected command=Quit")
			s.stage = 3
			return quit_now(s)
		}
	}
	return {}
}

action_sink :: proc(intent: tm.Intent, user: rawptr) {
	fmt.printfln("EVIDENCE source=native unexpected_external_intent kind=%v", intent.kind)
}

smoke_run :: proc(t: ^testing.T, scenario: string) {
	mode := os.get_env_alloc("RESIDENT_SMOKE", context.temp_allocator)
	if mode == "stage" {
		fmt.println("RESIDENT_SMOKE_STAGED")
		return
	}
	testing.expectf(t, mode == scenario, "RESIDENT_SMOKE=%q, want %q (or stage)", mode, scenario)
	if mode != scenario {
		return
	}
	fa := fixture_make(1)
	fb := fixture_make(3)
	defer fixture_destroy(&fa)
	defer fixture_destroy(&fb)
	s := Smoke {
		scenario = scenario,
		start    = time.tick_now(),
		a        = snapshot_for(fa, 1, 25),
		b        = snapshot_for(fb, 2, 99),
	}
	cfg := Config {
		instance  = 1,
		initial   = &s.a,
		action    = action_sink,
		observe   = observe,
		user      = &s,
		allocator = context.allocator,
	}
	if scenario == "baseline" {
		cfg.next = next_baseline
	} else {
		cfg.next = next_recovery
		test_refuse_init_serial = 1
		fmt.println("EVIDENCE source=injected refusal host_on_init attempt=1")
	}
	fmt.printfln("SMOKE_BEGIN scenario=%s", scenario)
	rep := run(cfg)
	test_refuse_init_serial = 0
	fmt.printfln(
		"SMOKE_RESULT scenario=%s severity=%v opens=%d ended=%d releases=%d attaches=%d detach_attempts=%d cleanup_complete=%v serial=%d released=%d pumps=%d polls=%d timed_out=%v quit_sent=%v first_error=%v terminal=%v last_failure=%v last_reason=%v",
		scenario, rep.severity, rep.opens, rep.ended, rep.releases, rep.attaches, rep.detach_attempts,
		rep.cleanup_complete, rep.serial, rep.released, rep.pumps, rep.polls, s.timed_out, s.quit_sent,
		rep.first_error.code, rep.first_terminal.code, rep.last_ended.failure, rep.last_ended.reason,
	)
	testing.expect(t, !s.timed_out, "smoke deadline hit")
	testing.expect(t, rep.cleanup_complete, "cleanup not complete")
	testing.expect_value(t, rep.attaches, u64(1))
	testing.expect_value(t, rep.detach_attempts, u64(1))
	testing.expect_value(t, rep.serial, rep.released)
	testing.expect_value(t, rep.opens, u64(2))
	testing.expect_value(t, rep.ended, u64(2))
	if scenario == "baseline" {
		testing.expect_value(t, rep.severity, Severity.Clean)
		testing.expect_value(t, s.stage, 6)
	} else {
		// The refused attempt is a reported, recovered error, never a clean run.
		testing.expect_value(t, rep.severity, Severity.Recovered)
		testing.expect_value(t, s.stage, 3)
	}
	fmt.println("SMOKE_END")
}

@(test)
smoke_baseline :: proc(t: ^testing.T) {
	smoke_run(t, "baseline")
}

@(test)
smoke_recovery :: proc(t: ^testing.T) {
	smoke_run(t, "recovery")
}
