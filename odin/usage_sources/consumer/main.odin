package main

// Runnable external consumer for usage_sources. Its only input is a synthetic
// fixture directory supplied by the test harness:
//
//   consumer <dir>
//
// <dir> must contain claude.jsonl, sess.jsonl and transcript.jsonl fixtures.
// The consumer exercises init/defer destroy/refresh/view over real files from
// all three sources in one selection, asserts exact field values and reports,
// then appends one Codex correction row to its fixture copy and asserts the
// replacement. It emits a deterministic summary without paths or payloads and
// exits nonzero on any discrepancy.

import "core:fmt"
import "core:os"
import us ".."

fail :: proc(msg: string) {
	fmt.eprintln("consumer: FAIL", msg)
	os.exit(1)
}

expect :: proc(cond: bool, msg: string) {
	if !cond { fail(msg) }
}

main :: proc() {
	args := os.args
	if len(args) != 2 { fail("usage: consumer <fixture-dir>") }
	dir := args[1]
	if !os.is_absolute_path(dir) {
		wd, werr := os.getwd(context.temp_allocator)
		expect(werr == nil, "getwd")
		dir = fmt.tprintf("%s/%s", wd, dir)
	}
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	ap := fmt.tprintf("%s/transcript.jsonl", dir)

	lim := us.default_limits()
	lim.chunk_bytes = 7
	s: us.Scanner
	expect(us.init(&s, lim, context.allocator) == .None, "init")
	defer us.destroy(&s)

	_, verr := us.view(&s)
	expect(verr == .NoSnapshot, "view before first refresh")

	locs := []us.Location{
		{path = cp, source = .Claude},
		{path = xp, source = .Codex},
		{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/ag", has_workspace = true},
	}
	cov := us.Coverage{zone_id = "UTC"}
	expect(us.refresh(&s, locs, cov, {}) == .None, "cold refresh")
	v, verr2 := us.view(&s)
	expect(verr2 == .None && v.generation == 1, "generation 1")
	expect(len(v.events) == 3, "three events")
	expect(len(v.reports) == 3, "three reports")
	if len(v.events) == 3 {
		c, x, g := v.events[0], v.events[1], v.events[2]
		expect(c.source == .Claude && c.session_id == "cs" && c.request_id == "r1" && c.message_id == "m1", "claude identity")
		expect(c.model == "claude-x" && c.input_tokens == 4 && c.output_tokens == 2, "claude counters")
		expect(c.cache_creation_tokens == 5 && c.cache_creation_5m_tokens == 2 && c.cache_creation_1h_tokens == 3, "claude creation")
		expect(c.cache_read_tokens == 1 && c.timestamp.secs == 1704067200 && c.timestamp.nanos == 0, "claude read/time")
		expect(x.source == .Codex && x.session_id == "s" && x.request_id == "10:3:2:1:12" && x.message_id == "", "codex identity")
		expect(x.model == "m" && x.input_tokens == 7 && x.cache_read_tokens == 3 && x.output_tokens == 2, "codex counters")
		expect(x.has_directory && x.directory == "/work" && x.has_effort && x.effort == "high", "codex context")
		expect(g.source == .Antigravity && g.session_id == "conv1" && g.request_id == "7" && g.message_id == "7", "antigravity identity")
		expect(g.model == "gemini" && g.has_effort && g.effort == "xhigh" && g.input_tokens == 4, "antigravity fields")
		expect(g.has_directory && g.directory == "/work/ag", "antigravity workspace")
		total := c.input_tokens + c.output_tokens + c.cache_creation_tokens + c.cache_read_tokens +
			x.input_tokens + x.output_tokens + x.cache_read_tokens + g.input_tokens
		expect(total == 28, "primary total 28")
	}
	for r in v.reports {
		expect(r.counts.candidate >= 1, "candidate counted")
		expect(r.local_unique >= 1, "local winner counted")
		expect(r.step == .Rescan, "cold step is Rescan")
		expect(r.tail_state == .Empty, "cold tail is Empty")
	}

	// Unchanged poll reuses checkpoints with zero payload reads.
	expect(us.refresh(&s, locs, cov, {}) == .None, "reuse refresh")
	v2, _ := us.view(&s)
	expect(v2.generation == 2 && len(v2.events) == 3, "reuse generation/events")
	for r in v2.reports {
		expect(r.payload_bytes_read == 0, "reuse reads no payload")
		expect(r.step == .Reuse, "unchanged step is Reuse")
	}

	// Append a Codex correction repeating the total vector with smaller last
	// counters: the whole row is replaced.
	f, ferr := os.open(xp, {.Write, .Append})
	expect(ferr == nil && f != nil, "append open")
	repeat := "{\"timestamp\":\"2024-01-01T00:01:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":6,\"cached_input_tokens\":2,\"output_tokens\":1,\"reasoning_output_tokens\":0},\"total_token_usage\":{\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1,\"total_tokens\":12}}}}\n"
	_, werr := os.write(f, transmute([]u8)repeat)
	expect(werr == nil, "append write")
	expect(os.close(f) == nil, "append close")

	expect(us.refresh(&s, locs, cov, {}) == .None, "resume refresh")
	v3, _ := us.view(&s)
	expect(v3.generation == 3 && len(v3.events) == 3, "resume generation/events")
	{
		found := false
		for e in v3.events {
			if e.source == .Codex {
				found = true
				expect(e.input_tokens == 4 && e.cache_read_tokens == 2 && e.output_tokens == 1, "codex correction replaced")
			}
		}
		expect(found, "codex event present after correction")
	}
	// Reports are in canonical path order: claude, sess (codex), transcript.
	if len(v3.reports) == 3 {
		expect(v3.reports[0].step == .Reuse, "claude reused on append poll")
		expect(v3.reports[1].step == .Resume, "codex resumed on append poll")
		expect(v3.reports[2].step == .Reuse, "antigravity reused on append poll")
		for r in v3.reports { expect(r.tail_state == .Empty, "tails empty after complete rows") }
	}

	fmt.printfln("events=%d generation=%d", len(v3.events), v3.generation)
	for e in v3.events {
		dir_s := e.directory if e.has_directory else "-"
		eff_s := e.effort if e.has_effort else "-"
		fmt.printfln("event source=%v secs=%d nanos=%d session=%s request=%s message=%s model=%s dir=%s effort=%s in=%d out=%d creation=%d read=%d c5=%d c1=%d",
			e.source, e.timestamp.secs, e.timestamp.nanos, e.session_id, e.request_id, e.message_id,
			e.model, dir_s, eff_s, e.input_tokens, e.output_tokens, e.cache_creation_tokens,
			e.cache_read_tokens, e.cache_creation_5m_tokens, e.cache_creation_1h_tokens)
	}
	for r in v3.reports {
		fmt.printfln("report source=%v step=%v tail=%v old=%d new=%d observed=%d boundary=%d payload=%d blank=%d unrelated=%d malformed=%d oversized=%d context=%d missing_context=%d before_since=%d candidate=%d local=%d",
			r.source, r.step, r.tail_state, r.old_complete_offset, r.new_complete_offset, r.observed_size,
			r.boundary_bytes_read, r.payload_bytes_read, r.counts.blank, r.counts.unrelated,
			r.counts.malformed, r.counts.oversized, r.counts.context_rows, r.counts.missing_context,
			r.counts.before_since, r.counts.candidate, r.local_unique)
	}
	fmt.println("consumer: ok")
}
