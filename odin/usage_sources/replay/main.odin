package main

// Directed replay of odin/usage_sources/model.qnt against the real Odin
// value-level decisions exported by usage_sources: checkpoint_decision,
// frame_byte, codex_session_meta, codex_turn, winner_replaced and
// uncached_input. Expected outcomes below are written from the model/spec
// independently of the production bodies; any mismatch exits nonzero.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import us ".."

checks: int

expect :: proc(cond: bool, msg: string) {
	checks += 1
	if !cond {
		fmt.eprintln("replay: FAIL", msg)
		os.exit(1)
	}
}

directed_checks :: proc() {
	// Checkpoint decision: reuse / resume / rescan boundaries.
	cd := us.checkpoint_decision
	expect(cd({true, true, true, true, 5, 8, 8, true}) == .Reuse, "reuse")
	expect(cd({true, true, true, true, 5, 8, 9, true}) == .Verify_Growth, "growth")
	expect(cd({true, true, true, true, 5, 8, 8, false}) == .Rescan, "stamp change rescans")
	expect(cd({true, true, true, true, 5, 8, 7, true}) == .Rescan, "shrink rescans")
	expect(cd({false, true, true, true, 0, 0, 0, true}) == .Rescan, "missing rescans")
	expect(cd({true, false, true, true, 5, 8, 8, true}) == .Rescan, "binding rescans")
	expect(cd({true, true, false, true, 5, 8, 8, true}) == .Rescan, "unreliable rescans")
	expect(cd({true, true, true, true, 9, 8, 8, true}) == .Rescan, "invalid bounds rescan")

	// H4 post-read recheck: equal size needs matching stamps, replacement and
	// shrink always reject, growth rejects unless the file is append-only.
	rd := us.recheck_decision
	expect(rd({true, 8, 8, true, false}) == .Accept, "equal size, same stamps accepts")
	expect(rd({true, 8, 8, false, true}) == .Changed, "equal size, new stamps rejects")
	expect(rd({false, 8, 8, true, true}) == .Changed, "replacement rejects")
	expect(rd({true, 8, 7, true, true}) == .Changed, "shrink rejects")
	expect(rd({true, 8, 9, true, false}) == .Changed, "unqualified growth rejects")
	expect(rd({true, 8, 9, false, true}) == .Verify_Tail, "eligible growth verifies tail")
	expect(rd({false, 8, 9, true, true}) == .Changed, "growth of a replaced file rejects")

	// Framing: LF completes, CR counts against the limit, oversized discards
	// through LF and the next row starts clean.
	fs: us.FrameState
	expect(us.frame_byte(&fs, 'a', 2) == .Append, "append a")
	expect(us.frame_byte(&fs, '\r', 2) == .Append, "append CR")
	expect(us.frame_byte(&fs, '\n', 2) == .Complete, "complete at limit")
	fs2: us.FrameState
	expect(us.frame_byte(&fs2, 'a', 1) == .Append, "append 1")
	expect(us.frame_byte(&fs2, 'b', 1) == .Discard, "discard past limit")
	expect(us.frame_byte(&fs2, '\n', 1) == .Oversized, "oversized at LF")
	expect(us.frame_byte(&fs2, 'z', 1) == .Append, "next row appends")
	expect(us.frame_byte(&fs2, '\n', 1) == .Complete, "next row completes")

	// Codex session/turn transitions.
	ctx := us.CodexContext{session = "stem"}
	us.codex_session_meta(&ctx, "", "/a")
	expect(ctx.session == "stem" && ctx.directory == "/a", "empty id retains session")
	us.codex_turn(&ctx, "m1", "high")
	expect(ctx.model == "m1" && ctx.effort == "high", "turn applies")
	us.codex_session_meta(&ctx, "stem", "/b")
	expect(ctx.model == "m1" && ctx.directory == "/b", "same id retains turn")
	us.codex_session_meta(&ctx, "other", "")
	expect(ctx.session == "other" && ctx.model == "" && ctx.effort == "" && ctx.directory == "", "changed id clears turn and directory")
	us.codex_turn(&ctx, "", "low")
	expect(ctx.model == "", "empty model turn is a no-op")

	// Winner selection and uncached input.
	expect(us.uncached_input(10, 3) == 7, "uncached 10-3")
	expect(us.uncached_input(3, 10) == 0, "uncached floors at zero")
	expect(us.uncached_input(max(u64), max(u64)) == 0, "uncached max")
	expect(us.winner_replaced(.Claude, {5, 0}, {4, 999}) == false, "claude older loses")
	expect(us.winner_replaced(.Claude, {5, 1}, {5, 1}) == true, "claude tie later wins")
	expect(us.winner_replaced(.Codex, {99, 0}, {0, 0}) == true, "codex backdated wins")
	expect(us.winner_replaced(.Antigravity, {99, 0}, {0, 0}) == true, "antigravity backdated wins")

	fmt.printfln("replay: ok checks=%d", checks)
}

main :: proc() {
	args := os.args
	if len(args) > 1 && args[1] == "--table" {
		print_table()
		return
	}
	directed_checks()
	for i in 1 ..< len(args) {
		expect(replay_trace(args[i]), "trace replay")
	}
	if len(args) > 1 {
		fmt.printfln("replay-trace: ok files=%d checks=%d", len(args) - 1, trace_checks)
	}
}

// --- Differential decision table (compared by check.py against the Lean
// theorem functions and an independent Python oracle). One `id=value` per line.

print_table :: proc() {
	ck :: proc(id: string, present, binding, reliable, identity, stamps: bool, complete, observed, size: u64) {
		d := us.checkpoint_decision({present, binding, reliable, identity, complete, observed, size, stamps})
		name := "Rescan"
		switch d {
		case .Reuse:     name = "Reuse"
		case .Rescan:    name = "Rescan"
		case .Verify_Growth: name = "Growth"
		}
		fmt.printfln("ckpt.%s=%s", id, name)
	}
	rc :: proc(id: string, same: bool, old_size, new_size: u64, stamps, eligible: bool) {
		d := us.recheck_decision({same, old_size, new_size, stamps, eligible})
		name := "Changed"
		switch d {
		case .Accept:      name = "Accept"
		case .Changed:     name = "Changed"
		case .Verify_Tail: name = "Verify_Tail"
		}
		fmt.printfln("recheck.%s=%s", id, name)
	}
	rc("r0", true, 8, 8, true, false)
	rc("r1", true, 8, 8, false, true)
	rc("r2", false, 8, 8, true, true)
	rc("r3", true, 8, 7, true, true)
	rc("r4", true, 8, 9, true, false)
	rc("r5", true, 8, 9, false, true)
	rc("r6", false, 8, 9, true, true)
	ck("c0", false, true, true, true, true, 0, 0, 0)
	ck("c1", true, true, true, true, true, 0, 0, 0)
	ck("c2", true, true, true, true, false, 0, 0, 0)
	ck("c3", true, true, true, true, true, 5, 8, 8)
	ck("c4", true, true, true, true, false, 5, 8, 8)
	ck("c5", true, true, true, true, true, 5, 8, 7)
	ck("c6", true, true, true, true, true, 5, 8, 9)
	ck("c7", true, true, true, true, true, 9, 8, 8)
	ck("c8", true, true, true, true, true, 8, 8, 8)
	ck("c9", true, true, true, true, true, 0, 0, 1)
	ck("c10", true, true, true, true, true, max(u64), max(u64), max(u64))
	ck("c11", true, false, true, true, true, 5, 8, 8)

	fr :: proc(id: string, limit: u64, bytes: []u8) {
		fs: us.FrameState
		comp, over: u64
		for b in bytes {
			switch us.frame_byte(&fs, b, limit) {
			case .Complete:  comp += 1
			case .Oversized: over += 1
			case .Append, .Discard:
			}
		}
		fmt.printfln("frame.%s=%v,%v,%v,%v", id, fs.discarding, fs.length, comp, over)
	}
	fr("f0", 4, {})
	fr("f1", 4, {'a', '\n'})
	fr("f2", 4, {'a', 'b', 'c', 'd', '\n'})
	fr("f3", 4, {'a', 'b', 'c', 'd', 'e', '\n', 'z', '\n'})
	fr("f4", 2, {'a', '\r', '\n'})
	fr("f5", 2, {'a', '\r', 'x', '\n'})
	fr("f6", 0, {'\n'})
	fr("f7", 0, {'a', '\n'})
	fr("f8", 4, {'a', 'b'})
	fr("f9", 2, {'a', 'b', 'x'})

	up :: proc(id: string, input, cached: u64) {
		fmt.printfln("uncached.%s=%v", id, us.uncached_input(input, cached))
	}
	up("u0", 0, 0)
	up("u1", 10, 3)
	up("u2", 3, 10)
	up("u3", 5, 5)
	up("u4", max(u64), 0)
	up("u5", 0, max(u64))
	up("u6", max(u64), max(u64))
	up("u7", 1, 0)

	wn :: proc(id: string, src: us.Source, os_, on, ns, nn: i64) {
		fmt.printfln("winner.%s=%v", id, us.winner_replaced(src, {os_, u32(on)}, {ns, u32(nn)}))
	}
	wn("w0", .Claude, 5, 0, 4, 999)
	wn("w1", .Claude, 5, 1, 5, 1)
	wn("w2", .Claude, 5, 1, 5, 0)
	wn("w3", .Claude, 5, 0, 6, 0)
	wn("w4", .Claude, -3, 0, -4, 0)
	wn("w5", .Codex, 99, 0, 0, 0)
	wn("w6", .Antigravity, 99, 0, 0, 0)
	wn("w7", .Codex, 0, 0, 0, 0)

	kx :: proc(id: string, ctx: us.CodexContext) {
		fmt.printfln("codex.%s=%s|%s|%s|%s", id, ctx.session, ctx.model, ctx.effort, ctx.directory)
	}
	{
		c := us.CodexContext{session = "stem"}
		us.codex_turn(&c, "m", "high")
		us.codex_session_meta(&c, "s2", "/work")
		kx("k0", c)
	}
	{
		c := us.CodexContext{session = "stem"}
		us.codex_turn(&c, "m", "high")
		us.codex_session_meta(&c, "", "/a")
		kx("k1", c)
	}
	{
		c := us.CodexContext{session = "stem"}
		us.codex_turn(&c, "m", "high")
		us.codex_session_meta(&c, "stem", "/b")
		kx("k2", c)
	}
	{
		c := us.CodexContext{session = "stem"}
		us.codex_turn(&c, "m", "high")
		us.codex_turn(&c, "", "low")
		kx("k3", c)
	}
	{
		c := us.CodexContext{session = "stem"}
		us.codex_turn(&c, "m2", "")
		kx("k4", c)
	}
	{
		c := us.CodexContext{session = "stem"}
		us.codex_turn(&c, "m", "high")
		us.codex_session_meta(&c, "s3", "")
		kx("k5", c)
	}
}

// --- ITF trace replay: every Quint state transition is re-derived with the
// production procedures above; an unexplained transition exits nonzero.

trace_checks: int

texpect :: proc(cond: bool, path, what: string, idx: int) {
	trace_checks += 1
	if !cond {
		fmt.eprintfln("replay-trace: FAIL %s state %d: %s", path, idx, what)
		os.exit(1)
	}
}

TState :: struct {
	complete, observed, line_len, line_phys, winner_secs, winner_nanos, gen: i64,
	committed_complete, committed_observed, committed_winner_secs, committed_winner_nanos, committed_gen: i64,
	committed_line_len, committed_line_phys: i64,
	op_secs, op_nanos, op_size, op_complete, op_observed: i64,
	discarding, has_winner, committed_has_winner, committed_discarding: bool,
	session, model, effort, directory: string,
	c_session, c_model, c_effort, c_directory: string,
	res, op_byte, op_id, op_dir, op_model, op_effort, op_source: string,
}

tint :: proc(v: json.Value) -> (i64, bool) {
	if n, ok := v.(i64); ok { return n, true }
	obj, valid := v.(json.Object)
	if !valid || len(obj) != 1 { return 0, false }
	s, ok := obj["#bigint"].(string)
	if !ok || len(s) == 0 { return 0, false }
	n, parsed := strconv.parse_i64(s, 10)
	return n, parsed
}

tbool :: proc(v: json.Value) -> (bool, bool) {
	b, ok := v.(bool)
	return b, ok
}

tstr :: proc(v: json.Value) -> (string, bool) {
	s, ok := v.(string)
	return s, ok
}

decode_state :: proc(row: json.Object, path: string, idx: int) -> TState {
	stobj, is_st := row["st"].(json.Object)
	texpect(is_st, path, "state has st record", idx)
	st: TState
	good := true
	// Every numeric field must decode; a missing field is a hard failure,
	// never a silent zero.
	getn := proc(obj: json.Object, key: string) -> (i64, bool) { return tint(obj[key]) }
	v: i64
	b: bool
	v, b = getn(stobj, "complete"); st.complete = v; good = good && b
	v, b = getn(stobj, "observed"); st.observed = v; good = good && b
	v, b = getn(stobj, "line_len"); st.line_len = v; good = good && b
	v, b = getn(stobj, "line_phys"); st.line_phys = v; good = good && b
	v, b = getn(stobj, "winner_secs"); st.winner_secs = v; good = good && b
	v, b = getn(stobj, "winner_nanos"); st.winner_nanos = v; good = good && b
	v, b = getn(stobj, "gen"); st.gen = v; good = good && b
	v, b = getn(stobj, "committed_complete"); st.committed_complete = v; good = good && b
	v, b = getn(stobj, "committed_observed"); st.committed_observed = v; good = good && b
	v, b = getn(stobj, "committed_winner_secs"); st.committed_winner_secs = v; good = good && b
	v, b = getn(stobj, "committed_winner_nanos"); st.committed_winner_nanos = v; good = good && b
	v, b = getn(stobj, "committed_gen"); st.committed_gen = v; good = good && b
	v, b = getn(stobj, "committed_line_len"); st.committed_line_len = v; good = good && b
	v, b = getn(stobj, "committed_line_phys"); st.committed_line_phys = v; good = good && b
	v, b = getn(stobj, "op_secs"); st.op_secs = v; good = good && b
	v, b = getn(stobj, "op_nanos"); st.op_nanos = v; good = good && b
	v, b = getn(stobj, "op_size"); st.op_size = v; good = good && b
	v, b = getn(stobj, "op_complete"); st.op_complete = v; good = good && b
	v, b = getn(stobj, "op_observed"); st.op_observed = v; good = good && b
	st.discarding, b = tbool(stobj["discarding"]); good = good && b
	st.has_winner, b = tbool(stobj["has_winner"]); good = good && b
	st.committed_has_winner, b = tbool(stobj["committed_has_winner"]); good = good && b
	st.committed_discarding, b = tbool(stobj["committed_discarding"]); good = good && b
	ctx, is_ctx := stobj["ctx"].(json.Object)
	cctx, is_cctx := stobj["committed_ctx"].(json.Object)
	good = good && is_ctx && is_cctx
	if is_ctx {
		st.session, b = tstr(ctx["session"]); good = good && b
		st.model, b = tstr(ctx["model"]); good = good && b
		st.effort, b = tstr(ctx["effort"]); good = good && b
		st.directory, b = tstr(ctx["directory"]); good = good && b
	}
	if is_cctx {
		st.c_session, b = tstr(cctx["session"]); good = good && b
		st.c_model, b = tstr(cctx["model"]); good = good && b
		st.c_effort, b = tstr(cctx["effort"]); good = good && b
		st.c_directory, b = tstr(cctx["directory"]); good = good && b
	}
	st.res, b = tstr(stobj["res"]); good = good && b
	st.op_byte, b = tstr(stobj["op_byte"]); good = good && b
	st.op_id, b = tstr(stobj["op_id"]); good = good && b
	st.op_dir, b = tstr(stobj["op_dir"]); good = good && b
	st.op_model, b = tstr(stobj["op_model"]); good = good && b
	st.op_effort, b = tstr(stobj["op_effort"]); good = good && b
	st.op_source, b = tstr(stobj["op_source"]); good = good && b
	texpect(good, path, "decode st record", idx)
	return st
}

same_ctx_fields :: proc(session, model, effort, directory: string, other: TState) -> bool {
	return session == other.session && model == other.model && effort == other.effort && directory == other.directory
}

same_committed :: proc(a, b: TState) -> bool {
	return a.committed_complete == b.committed_complete && a.committed_observed == b.committed_observed &&
		a.committed_line_len == b.committed_line_len && a.committed_line_phys == b.committed_line_phys &&
		a.committed_discarding == b.committed_discarding &&
		a.committed_gen == b.committed_gen && a.committed_has_winner == b.committed_has_winner &&
		a.committed_winner_secs == b.committed_winner_secs && a.committed_winner_nanos == b.committed_winner_nanos &&
		a.c_session == b.c_session && a.c_model == b.c_model && a.c_effort == b.c_effort && a.c_directory == b.c_directory
}

replay_trace :: proc(path: string) -> bool {
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintln("replay-trace:", path, err)
		return false
	}
	defer delete(bytes)
	root, perr := json.parse(bytes, .JSON, true)
	if perr != nil {
		fmt.eprintln("replay-trace:", path, perr)
		return false
	}
	defer json.destroy_value(root)
	obj, valid := root.(json.Object)
	if !valid {
		fmt.eprintln("replay-trace:", path, "not an object")
		return false
	}
	states, is_arr := obj["states"].(json.Array)
	if !is_arr || len(states) < 1 {
		fmt.eprintln("replay-trace:", path, "no states")
		return false
	}
	prev := decode_state(states[0].(json.Object), path, 0)
	texpect(prev.res == "Init", path, "first state is Init", 0)
	for idx in 1 ..< len(states) {
		cur := decode_state(states[idx].(json.Object), path, idx)
		// I1/I3 invariants on every recorded state.
		texpect(cur.complete >= 0 && cur.complete <= cur.observed, path, "0 <= complete <= observed", idx)
		texpect(cur.committed_complete >= 0 && cur.committed_complete <= cur.committed_observed, path, "committed offsets ordered", idx)
		texpect(cur.gen >= prev.gen && cur.committed_gen <= cur.gen && cur.session != "", path, "generation/session invariants", idx)
		switch cur.res {
		case "Append", "Discard", "Complete", "Oversized":
			// Input is the recorded op_byte only.
			// ITF encodes the newline string as the two characters '\','n'.
			texpect(len(cur.op_byte) == 1 || cur.op_byte == "\\n", path, "op_byte recorded", idx)
			byte: u8 = '\n' if cur.op_byte == "\\n" else (cur.op_byte[0] if len(cur.op_byte) == 1 else 'a')
			fs := us.FrameState{length = u64(prev.line_len), discarding = prev.discarding}
			act := us.frame_byte(&fs, byte, 4)
			aname := "Append"
			switch act {
			case .Append:    aname = "Append"
			case .Discard:   aname = "Discard"
			case .Complete:  aname = "Complete"
			case .Oversized: aname = "Oversized"
			}
			texpect(aname == cur.res, path, "production frame_byte explains action", idx)
			texpect(i64(fs.length) == cur.line_len && fs.discarding == cur.discarding, path, "production framer state matches", idx)
			texpect(cur.observed == prev.observed + 1, path, "observed advances per byte", idx)
			if act == .Complete || act == .Oversized {
				texpect(cur.complete == prev.complete + prev.line_phys + 1, path, "complete advances by physical row bytes", idx)
				texpect(cur.line_phys == 0 && cur.line_len == 0 && !cur.discarding, path, "framer resets at LF", idx)
			} else {
				texpect(cur.complete == prev.complete && cur.line_phys == prev.line_phys + 1, path, "mid-line offsets held", idx)
			}
			texpect(cur.gen == prev.gen && cur.winner_secs == prev.winner_secs && cur.has_winner == prev.has_winner && same_ctx_fields(cur.session, cur.model, cur.effort, cur.directory, prev) && same_committed(cur, prev), path, "framing keeps other state", idx)
		case "Session":
			c := us.CodexContext{session = prev.session, model = prev.model, directory = prev.directory, effort = prev.effort}
			us.codex_session_meta(&c, cur.op_id, cur.op_dir)
			texpect(c.session == cur.session && c.model == cur.model && c.effort == cur.effort && c.directory == cur.directory, path, "production codex_session_meta explains context from op inputs", idx)
			texpect(cur.complete == prev.complete && cur.observed == prev.observed && cur.gen == prev.gen && same_committed(cur, prev), path, "session meta keeps other state", idx)
		case "Turn":
			c := us.CodexContext{session = prev.session, model = prev.model, directory = prev.directory, effort = prev.effort}
			us.codex_turn(&c, cur.op_model, cur.op_effort)
			texpect(c.session == cur.session && c.model == cur.model && c.effort == cur.effort && c.directory == cur.directory, path, "production codex_turn explains context from op inputs", idx)
			texpect(cur.complete == prev.complete && cur.gen == prev.gen && same_committed(cur, prev), path, "turn keeps other state", idx)
		case "Candidate":
			src: us.Source
			switch cur.op_source {
			case "claude": src = .Claude
			case "codex": src = .Codex
			case "antigravity": src = .Antigravity
			case: texpect(false, path, "op_source recorded", idx)
			}
			accepted := !prev.has_winner || us.winner_replaced(src, {prev.winner_secs, u32(prev.winner_nanos)}, {cur.op_secs, u32(cur.op_nanos)})
			texpect(accepted, path, "production winner_replaced accepts recorded candidate", idx)
			texpect(cur.has_winner && cur.winner_secs == cur.op_secs && cur.winner_nanos == cur.op_nanos, path, "winner is recorded candidate", idx)
			texpect(cur.complete == prev.complete && cur.gen == prev.gen && same_ctx_fields(cur.session, cur.model, cur.effort, cur.directory, prev) && same_committed(cur, prev), path, "candidate keeps other state", idx)
		case "CandidateIgnored":
			src: us.Source
			switch cur.op_source {
			case "claude": src = .Claude
			case "codex": src = .Codex
			case "antigravity": src = .Antigravity
			case: texpect(false, path, "op_source recorded", idx)
			}
			texpect(prev.has_winner && !us.winner_replaced(src, {prev.winner_secs, u32(prev.winner_nanos)}, {cur.op_secs, u32(cur.op_nanos)}), path, "production winner_replaced rejects recorded candidate", idx)
			texpect(cur.has_winner == prev.has_winner && cur.winner_secs == prev.winner_secs && cur.winner_nanos == prev.winner_nanos, path, "ignored candidate keeps winner", idx)
			texpect(cur.complete == prev.complete && cur.gen == prev.gen && same_committed(cur, prev), path, "ignored candidate keeps other state", idx)
		case "Reuse":
			d := us.checkpoint_decision({true, true, true, true, u64(prev.complete), u64(prev.observed), u64(cur.op_size), true})
			texpect(d == .Reuse, path, "production checkpoint_decision reuses", idx)
			texpect(cur.gen == prev.gen + 1 && cur.committed_gen == cur.gen, path, "reuse publishes generation", idx)
			texpect(cur.complete == prev.complete && cur.observed == prev.observed && cur.winner_secs == prev.winner_secs && cur.has_winner == prev.has_winner && same_ctx_fields(cur.session, cur.model, cur.effort, cur.directory, prev), path, "reuse keeps staged state", idx)
			texpect(cur.committed_complete == cur.complete && cur.committed_observed == cur.observed && cur.c_session == cur.session && cur.c_model == cur.model, path, "reuse commits staged state", idx)
			texpect(cur.committed_line_len == cur.line_len && cur.committed_line_phys == cur.line_phys && cur.committed_discarding == cur.discarding, path, "reuse commits staged tail", idx)
		case "Resume":
			d := us.checkpoint_decision({true, true, true, true, u64(prev.complete), u64(prev.observed), u64(cur.op_size), true})
			texpect(d == .Verify_Growth, path, "production checkpoint_decision verifies growth", idx)
			texpect(cur.observed == cur.op_size && cur.complete == prev.complete && cur.gen == prev.gen && same_committed(cur, prev), path, "resume advances observed only", idx)
		case "Rescan":
			d := us.checkpoint_decision({true, true, true, true, u64(prev.complete), u64(prev.observed), u64(cur.op_size), true})
			texpect(d == .Rescan, path, "production checkpoint_decision rescans", idx)
			texpect(cur.complete == 0 && cur.observed == cur.op_size && cur.line_len == 0 && cur.line_phys == 0 && !cur.discarding && !cur.has_winner, path, "rescan resets staged framing/winner", idx)
			texpect(cur.session == "stem" && cur.model == "" && cur.effort == "" && cur.directory == "", path, "rescan resets staged context", idx)
			texpect(cur.gen == prev.gen && same_committed(cur, prev), path, "rescan keeps committed state", idx)
		case "Published":
			texpect(cur.gen == prev.gen + 1 && cur.committed_gen == cur.gen, path, "publish increments generation", idx)
			texpect(cur.complete == prev.complete && cur.observed == prev.observed && cur.winner_secs == prev.winner_secs && cur.has_winner == prev.has_winner && same_ctx_fields(cur.session, cur.model, cur.effort, cur.directory, prev), path, "publish keeps staged state", idx)
			texpect(cur.committed_complete == cur.complete && cur.committed_observed == cur.observed && cur.c_session == cur.session && cur.c_model == cur.model && cur.c_effort == cur.effort && cur.c_directory == cur.directory && cur.committed_winner_secs == cur.winner_secs && cur.committed_has_winner == cur.has_winner, path, "publish commits staged state", idx)
			texpect(cur.committed_line_len == cur.line_len && cur.committed_line_phys == cur.line_phys && cur.committed_discarding == cur.discarding, path, "publish commits staged tail", idx)
		case "Rollback":
			texpect(cur.gen == prev.gen && cur.committed_gen == prev.committed_gen, path, "rollback keeps generation", idx)
			texpect(cur.complete == prev.committed_complete && cur.observed == prev.committed_observed, path, "rollback restores committed offsets", idx)
			texpect(cur.session == prev.c_session && cur.model == prev.c_model && cur.effort == prev.c_effort && cur.directory == prev.c_directory, path, "rollback restores committed context", idx)
			texpect(cur.winner_secs == prev.committed_winner_secs && cur.winner_nanos == prev.committed_winner_nanos && cur.has_winner == prev.committed_has_winner, path, "rollback restores committed winner", idx)
			texpect(cur.line_len == prev.committed_line_len && cur.line_phys == prev.committed_line_phys && cur.discarding == prev.committed_discarding && same_committed(cur, prev), path, "rollback restores committed tail, keeps committed", idx)
		case "Overflow":
			d := us.checkpoint_decision({true, true, true, true, u64(cur.op_complete), u64(cur.op_observed), u64(cur.op_size), true})
			texpect(d == .Rescan, path, "production checkpoint_decision rejects invalid bounds", idx)
			texpect(cur.complete == prev.complete && cur.observed == prev.observed && cur.gen == prev.gen && cur.winner_secs == prev.winner_secs && same_ctx_fields(cur.session, cur.model, cur.effort, cur.directory, prev) && same_committed(cur, prev), path, "overflow keeps state", idx)
		case:
			texpect(false, path, "unknown res tag", idx)
		}
		prev = cur
	}
	return true
}
