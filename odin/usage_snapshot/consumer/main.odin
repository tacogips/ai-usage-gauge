package main

// External consumer for usage_snapshot over real usage_sources scanner
// results (AG1/RF1): synthetic fixture files -> S.refresh/view ->
// snapshot begin/finish, then reuse, a Codex replacement with smaller
// counters, and a split-UTF-8-free partial line completed later. Totals are
// hand-computed from the fixture ledger; any mismatch exits nonzero.
//
//   consumer <fixture-dir>

import "core:fmt"
import "core:os"
import snap ".."
import S "../../usage_sources"
import W "../windows"

fail :: proc(msg: string) {
	fmt.eprintln("consumer: FAIL", msg)
	os.exit(1)
}

expect :: proc(cond: bool, msg: string) {
	if !cond { fail(msg) }
}

JAN1 :: i64(1704067200)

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

	// --- scanner ---
	slim := S.default_limits()
	slim.chunk_bytes = 7
	sc: S.Scanner
	expect(S.init(&sc, slim, context.allocator) == .None, "scanner init")
	defer S.destroy(&sc)
	locs := []S.Location{
		{path = cp, source = .Claude},
		{path = xp, source = .Codex},
		{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/ag", has_workspace = true},
	}
	cov := S.Coverage{zone_id = "UTC"}
	expect(S.refresh(&sc, locs, cov, {}) == .None, "cold refresh")
	sv, serr := S.view(&sc)
	expect(serr == .None && sv.generation == 1 && len(sv.events) == 3, "scanner cold view")

	// --- snapshot owner ---
	days := make([]W.DayBoundary, 3, context.temp_allocator)
	for i in 0 ..< 3 {
		days[i] = W.DayBoundary{
			date = W.date_from_ordinal(19723 + i64(i)),
			start = W.Instant{secs = JAN1 + i64(i) * 86400},
			end = W.Instant{secs = JAN1 + i64(i + 1) * 86400},
		}
	}
	offs := []W.OffsetSegment{{start = days[0].start, end = days[2].end, offset_seconds = 0}}
	now := JAN1 + 3600
	req := snap.Request{
		now = W.Instant{secs = now},
		cycle = W.Cycle{kind = .Daily},
		sel_start = W.Instant{secs = JAN1},
		sel_end = W.Instant{secs = JAN1 + 86400},
		zone_id = "UTC",
		days = days,
		offsets = offs,
		rates = snap.RateBook{revision = 1},
		disposition = .Current,
		bindings = []snap.Binding{{
			machine = "local", epoch = 1, sources_mask = snap.SRC_ALL,
			coverage = S.Coverage{zone_id = "UTC"},
		}},
	}
	owner: snap.Owner
	expect(snap.init(&owner, snap.default_limits(), context.allocator) == .None, "owner init")
	defer snap.destroy(&owner)

	finish_with :: proc(owner: ^snap.Owner, req: snap.Request, sv: S.View, obs: i64) -> snap.View {
		tk, berr := snap.begin(owner, req)
		expect(berr == .None, "begin")
		inp := []snap.Input{{
			machine = "local", epoch = 1, status = .Fresh,
			observed_through = S.Instant{secs = obs}, has_observed = true, view = sv,
		}}
		ferr := snap.finish(owner, tk, inp, {}, context.temp_allocator)
		expect(ferr == .None, "finish")
		v, verr := snap.view(owner)
		expect(verr == .None, "view")
		return v
	}

	// Cold: claude (4,2,5,1) + codex uncached (7,2,0,3) + agy (4,0,0,0).
	v1 := finish_with(&owner, req, sv, now)
	expect(v1.selected.totals.events == 3, "3 events")
	expect(v1.selected.totals.input == 15, "input 15")
	expect(v1.selected.totals.output == 4, "output 4")
	expect(v1.selected.totals.creation == 5, "creation 5")
	expect(v1.selected.totals.read == 4, "read 4")
	expect(v1.selected.totals.total_tokens == 28, "total tokens 28")
	expect(v1.selected.distinct_sessions == 3, "3 distinct sessions")
	expect(len(v1.machines) == 1 && v1.machines[0].has_latest && v1.machines[0].latest_event.secs == JAN1, "latest event")

	// Unchanged reuse: new scanner generation, identical snapshot totals.
	expect(S.refresh(&sc, locs, cov, {}) == .None, "reuse refresh")
	sv2, _ := S.view(&sc)
	expect(sv2.generation == 2, "reuse generation 2")
	v2 := finish_with(&owner, req, sv2, now)
	expect(v2.serial > v1.serial, "serial advances")
	expect(v2.selected.totals.total_tokens == 28 && v2.selected.totals.input == 15, "reuse totals unchanged")

	// Codex correction with smaller last counters replaces the winner.
	f, ferr := os.open(xp, {.Write, .Append})
	expect(ferr == nil && f != nil, "append open")
	repeat := "{\"timestamp\":\"2024-01-01T00:01:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":6,\"cached_input_tokens\":2,\"output_tokens\":1,\"reasoning_output_tokens\":0},\"total_token_usage\":{\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1,\"total_tokens\":12}}}}\n"
	_, werr := os.write(f, transmute([]u8)repeat)
	expect(werr == nil, "append correction")
	expect(os.close(f) == nil, "append close")
	expect(S.refresh(&sc, locs, cov, {}) == .None, "resume refresh")
	sv3, _ := S.view(&sc)
	expect(sv3.generation == 3 && len(sv3.events) == 3, "correction view")
	v3 := finish_with(&owner, req, sv3, now)
	// codex now uncached input 4, read 2, output 1 -> totals shrink.
	expect(v3.selected.totals.input == 12, "corrected input 12")
	expect(v3.selected.totals.output == 3, "corrected output 3")
	expect(v3.selected.totals.read == 3, "corrected read 3")
	expect(v3.selected.totals.total_tokens == 23, "corrected total 23")

	// Partial line (no LF) is invisible; completing it adds a Claude event.
	part := "{\"type\":\"assistant\",\"timestamp\":\"2024-01-01T00:00:30Z\",\"sessionId\":\"cs\",\"requestId\":\"r2\",\"cwd\":\"/work\",\"message\":{\"role\":\"assistant\",\"id\":\"m2\",\"model\":\"claude-x\",\"usage\":{\"input_tokens\":10,\"output_tokens\":1"
	f2, _ := os.open(cp, {.Write, .Append})
	expect(f2 != nil, "claude append open")
	_, _ = os.write(f2, transmute([]u8)part)
	expect(os.close(f2) == nil, "claude append close")
	expect(S.refresh(&sc, locs, cov, {}) == .None, "partial refresh")
	sv4, _ := S.view(&sc)
	v4 := finish_with(&owner, req, sv4, now)
	expect(v4.selected.totals.events == 3 && v4.selected.totals.input == 12, "partial line invisible")

	f3, _ := os.open(cp, {.Write, .Append})
	expect(f3 != nil, "claude completion open")
	tail := "}}}\n"
	_, _ = os.write(f3, transmute([]u8)tail)
	expect(os.close(f3) == nil, "completion close")
	expect(S.refresh(&sc, locs, cov, {}) == .None, "completed refresh")
	sv5, _ := S.view(&sc)
	expect(len(sv5.events) == 4, "completed row visible")
	v5 := finish_with(&owner, req, sv5, now)
	expect(v5.selected.totals.events == 4, "4 events after completion")
	expect(v5.selected.totals.input == 22, "input 22 after completion")

	// RF1 (B7): shadow-file reveal, truncate, and rotate over real files.
	// A shadow Claude file carries the same identity (cs/r1/m1) as the
	// original fixture row with different counters; while both files are
	// present the identity contributes exactly once.
	spath := fmt.tprintf("%s/shadow.jsonl", dir)
	shadow_line := "{\"type\":\"assistant\",\"timestamp\":\"2024-01-01T00:00:00Z\",\"sessionId\":\"cs\",\"requestId\":\"r1\",\"cwd\":\"/work\",\"message\":{\"role\":\"assistant\",\"id\":\"m1\",\"model\":\"claude-x\",\"usage\":{\"input_tokens\":77,\"output_tokens\":1}}}\n"
	rewrite_file(spath, shadow_line)
	locs_shadow := []S.Location{
		{path = spath, source = .Claude},
		{path = cp, source = .Claude},
		{path = xp, source = .Codex},
		{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/ag", has_workspace = true},
	}
	expect(S.refresh(&sc, locs_shadow, cov, {}) == .None, "shadow refresh")
	svs, _ := S.view(&sc)
	expect(len(svs.events) == 4, "shadow identity counted once")
	vs := finish_with(&owner, req, svs, now)
	expect(vs.selected.totals.events == 4, "shadow finish 4 events")
	// Removing (rotating away) the original file reveals the shadow row.
	expect(os.rename(cp, fmt.tprintf("%s/claude.bak", dir)) == nil, "rotate original away")
	locs_reveal := []S.Location{
		{path = spath, source = .Claude},
		{path = xp, source = .Codex},
		{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/ag", has_workspace = true},
	}
	expect(S.refresh(&sc, locs_reveal, cov, {}) == .None, "reveal refresh")
	svr, _ := S.view(&sc)
	expect(len(svr.events) == 3, "reveal drops rotated-away appended event")
	shfound := false
	for e in svr.events {
		if e.source == .Claude && e.input_tokens == 77 { shfound = true }
	}
	expect(shfound, "shadow row revealed with its counters")
	vr := finish_with(&owner, req, svr, now)
	expect(vr.selected.totals.events == 3, "reveal finish 3 events")
	// Truncate the shadow file to empty: the Claude row disappears.
	rewrite_file(spath, "")
	expect(S.refresh(&sc, locs_reveal, cov, {}) == .None, "truncate refresh")
	svt, _ := S.view(&sc)
	expect(len(svt.events) == 2, "truncate removes shadow event")
	vt := finish_with(&owner, req, svt, now)
	expect(vt.selected.totals.events == 2, "truncate finish 2 events")
	// Rotate the Codex file: replacement content (input 33, cached 3)
	// fully replaces the previous winner (input 6, cached 2).
	sess_rot := "{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"s\",\"cwd\":\"/work\"}}\n{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"m\",\"effort\":\"high\"}}\n{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":33,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1},\"total_token_usage\":{\"input_tokens\":33,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1,\"total_tokens\":36}}}}\n"
	rewrite_file(xp, sess_rot)
	expect(S.refresh(&sc, locs_reveal, cov, {}) == .None, "rotate refresh")
	svro, _ := S.view(&sc)
	expect(len(svro.events) == 2, "rotate keeps one Codex winner")
	vro := finish_with(&owner, req, svro, now)
	// Codex uncached 30 + agy 4 = 34 input; the rotated-away counters gone.
	expect(vro.selected.totals.input == 34, "rotate finish input 34")
	// RF1: destroy the scanners and poison scratch, then re-read the
	// published snapshot: bytes must be unchanged (bank is owner-owned).
	last_events := vro.selected.totals.events
	last_input := vro.selected.totals.input
	last_total := vro.selected.totals.total_tokens
	S.destroy(&sc)
	poison := make([]u8, 1 << 20, context.temp_allocator)
	for i in 0 ..< len(poison) { poison[i] = 255 }
	vafter, vaerr := snap.view(&owner)
	expect(vaerr == .None, "view after scanner destroy")
	expect(vafter.selected.totals.events == last_events && vafter.selected.totals.input == last_input &&
		vafter.selected.totals.total_tokens == last_total, "published view intact after destroy+poison")

	fmt.printfln("consumer: ok events=%d input=%d output=%d creation=%d read=%d total=%d serial=%d", v5.selected.totals.events, v5.selected.totals.input, v5.selected.totals.output, v5.selected.totals.creation, v5.selected.totals.read, v5.selected.totals.total_tokens, v5.serial)
}

rewrite_file :: proc(path: string, content: string) {
	f, ferr := os.open(path, {.Write, .Trunc, .Create})
	expect(ferr == nil && f != nil, "rewrite open")
	if len(content) > 0 {
		_, werr := os.write(f, transmute([]u8)content)
		expect(werr == nil, "rewrite write")
	}
	expect(os.close(f) == nil, "rewrite close")
}
