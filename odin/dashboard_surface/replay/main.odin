package main

// Directed checks, decision-table printout, and ITF trace replay for
// odin/dashboard_surface/model.qnt through the production
// dashboard_surface.decide. Expected observables are decoded from the
// trace's recorded op inputs and recomputed by production code from the
// runner's own state; any divergence exits nonzero.
//   (no args)   directed production checks
//   --table     differential table (compared by check.py against an
//               independent Python oracle)
//   <itf...>    replay Quint ITF traces; any divergence exits 1.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import S ".."

checks: int
trace_checks: int

expect :: proc(cond: bool, msg: string) {
	checks += 1
	if !cond {
		fmt.eprintln("replay: FAIL", msg)
		os.exit(1)
	}
}

texpect :: proc(cond: bool, path, what: string, idx: int) {
	trace_checks += 1
	if !cond {
		fmt.eprintfln("replay-trace: FAIL %s state %d: %s", path, idx, what)
		os.exit(1)
	}
}

sample_of :: proc(name: string) -> (S.Sample, bool) {
	switch name {
	case "Invalid":
		return .Invalid, true
	case "Blur":
		return .Blur, true
	case "Reduced":
		return .Reduced, true
	case "Unsupported":
		return .Unsupported, true
	}
	return .Invalid, false
}

page_of :: proc(name: string) -> (S.Page, bool) {
	switch name {
	case "Dashboard":
		return .Dashboard, true
	case "Settings":
		return .Settings, true
	}
	return .Dashboard, false
}

sample_name :: proc(s: S.Sample) -> string {
	switch s {
	case .Invalid:
		return "Invalid"
	case .Blur:
		return "Blur"
	case .Reduced:
		return "Reduced"
	case .Unsupported:
		return "Unsupported"
	}
	return "?"
}

directed_checks :: proc() {
	st := S.State{}
	p := S.decide(st, .Blur, .Dashboard)
	expect(p.ok && p.alpha_pct == 44 && p.next.last == .Blur, "first blur")
	p = S.decide(p.next, .Reduced, .Settings)
	expect(p.ok && p.alpha_pct == 100 && p.next.last == .Reduced, "downgrade")
	p2 := S.decide(p.next, .Blur, .Dashboard)
	expect(!p2.ok && p2.alpha_pct == 0 && p2.next.last == .Reduced, "latched reduced")
	expect(S.straight(p) == [4]f32{0.07, 0.08, 0.10, 1}, "solid settings straight")
	expect(S.straight(S.decide(S.State{}, .Blur, .Settings)) == [4]f32{0.07, 0.08, 0.10, 0.88}, "blur settings straight")
	expect(S.straight(p2) == [4]f32{}, "rejected straight is zero")
	// Idle exclusion: a Step while closed is a no-op record, never a draw.
	ia, ifault, ialpha, ilast, inext, iopen := step_expected(S.State{.Blur}, false, "Step", "Blur", "Dashboard", "directed", 0)
	expect(!ia && !ifault && ialpha == 0 && ilast == .Blur && inext.last == .Blur && !iopen, "closed step is idle")
	_, _, _, _, _, ropen := step_expected(S.State{.Reduced}, false, "Reopen", "Blur", "Dashboard", "directed", 0)
	expect(ropen, "accepted reopen reopens")
	_, _, _, _, _, xopen := step_expected(S.State{.Blur}, false, "Reopen", "Invalid", "Dashboard", "directed", 0)
	expect(!xopen, "rejected reopen stays closed")
	fmt.printfln("replay: ok checks=%d", checks)
}

print_table :: proc() {
	samples := [4]S.Sample{.Invalid, .Blur, .Reduced, .Unsupported}
	pages := [2]S.Page{.Dashboard, .Settings}
	for prev in samples {
		for s in samples {
			for pg in pages {
				plan := S.decide(S.State{prev}, s, pg)
				fmt.printfln(
					"decide.%s.%s.%v=%v,%d,%s",
					sample_name(prev), sample_name(s), pg, plan.ok, plan.alpha_pct, sample_name(plan.next.last),
				)
			}
		}
	}
}

TState :: struct {
	last, prior, op, sample, page: string,
	accepted, fault, open, was_open: bool,
	alpha:                        i64,
}

tint :: proc(v: json.Value) -> (i64, bool) {
	if n, ok := v.(i64); ok {
		return n, true
	}
	obj, valid := v.(json.Object)
	if !valid || len(obj) != 1 {
		return 0, false
	}
	s, ok := obj["#bigint"].(string)
	if !ok || len(s) == 0 {
		return 0, false
	}
	n, parsed := strconv.parse_i64(s, 10)
	return n, parsed
}

decode_state :: proc(row: json.Object, path: string, idx: int) -> TState {
	stobj, is_st := row["st"].(json.Object)
	texpect(is_st, path, "state has st record", idx)
	// Strict decoding: exactly the ten model fields, each present with
	// its exact type. A missing or wrong-typed field rejects the trace.
	texpect(len(stobj) == 10, path, "st has exactly 10 fields", idx)
	st: TState
	gs :: proc(obj: json.Object, key, path: string, idx: int) -> string {
		v, present := obj[key]
		s, typed := v.(string)
		texpect(present && typed, path, "string field present and typed", idx)
		return s
	}
	gb :: proc(obj: json.Object, key, path: string, idx: int) -> bool {
		v, present := obj[key]
		b, typed := v.(bool)
		texpect(present && typed, path, "bool field present and typed", idx)
		return b
	}
	st.last = gs(stobj, "last", path, idx)
	st.prior = gs(stobj, "prior", path, idx)
	st.op = gs(stobj, "op", path, idx)
	st.sample = gs(stobj, "sample", path, idx)
	st.page = gs(stobj, "page", path, idx)
	st.accepted = gb(stobj, "accepted", path, idx)
	st.fault = gb(stobj, "fault", path, idx)
	st.was_open = gb(stobj, "wasOpen", path, idx)
	st.open = gb(stobj, "open", path, idx)
	av, aok := tint(stobj["alpha"])
	texpect(aok, path, "alpha is int", idx)
	st.alpha = av
	return st
}

// One production step from the runner state. Returns the plan observables,
// the runner's next state and the next open phase. Close records no
// decision and clears the phase; while closed every op except Reopen is a
// no-op idle record; Reopen decides from a fresh Invalid state and only
// an accepted Reopen re-enters the open phase. Any unknown op rejects.
step_expected :: proc(
	cur: S.State, cur_open: bool, op, sample_name_, page_name_: string, path: string, idx: int,
) -> (accepted, fault: bool, alpha: int, last: S.Sample, next: S.State, open_after: bool) {
	known_op := op == "Step" || op == "Resize" || op == "Panel" || op == "Close" || op == "Reopen"
	texpect(!cur_open || op != "Reopen", path, "reopen requires close", idx)
	texpect(known_op, path, "known op", idx)
	if op == "Close" {
		texpect(sample_name_ == "Invalid" && page_name_ == "Dashboard", path, "close inputs", idx)
		return false, false, 0, cur.last, cur, false
	}
	sample, sok := sample_of(sample_name_)
	page, pok := page_of(page_name_)
	texpect(sok && pok, path, "known sample/page", idx)
	if !cur_open && op != "Reopen" {
		if op == "Panel" {
			texpect(page == .Settings, path, "panel page", idx)
		}
		return false, false, 0, cur.last, cur, false
	}
	prev := S.State{} if op == "Reopen" else cur
	if op == "Panel" {
		texpect(page == .Settings, path, "panel page", idx)
	}
	plan := S.decide(prev, sample, page)
	open_after = plan.ok if op == "Reopen" else true
	return plan.ok, !plan.ok, int(plan.alpha_pct), plan.next.last, plan.next, open_after
}

replay_trace :: proc(path: string, fixture: bool) -> bool {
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
	if !is_arr || len(states) < 2 {
		fmt.eprintln("replay-trace:", path, "missing transition")
		return false
	}
	if !fixture {
		texpect(len(states) == 61, path, "expected 60 transitions", 0)
	}
	cur := S.State{}
	cur_open := true
	for idx in 0 ..< len(states) {
		rowobj, is_obj := states[idx].(json.Object)
		texpect(is_obj, path, "state row is object", idx)
		row := decode_state(rowobj, path, idx)
		texpect(row.was_open == cur_open, path, "previous phase", idx)
		if idx == 0 {
			texpect(row.op == "Init" && row.last == "Invalid" && row.prior == "Invalid" && row.sample == "Invalid" && row.page == "Dashboard" && row.alpha == 0 && !row.accepted && !row.fault && row.open, path, "first state is init", idx)
			continue
		}
		texpect(row.op != "Init", path, "init only first", idx)
		accepted, fault, alpha, last, next, open_after := step_expected(cur, cur_open, row.op, row.sample, row.page, path, idx)
		texpect(row.accepted == accepted, path, "accepted", idx)
		texpect(row.fault == fault, path, "fault", idx)
		texpect(row.alpha == i64(alpha), path, "alpha", idx)
		texpect(row.last == sample_name(last), path, "last", idx)
		// Exact prior: Reopen alone decides from Invalid; every other op
		// (including Close and closed-idle) records the runner's last.
		want_prior := "Invalid" if row.op == "Reopen" else sample_name(cur.last)
		texpect(row.prior == want_prior, path, "prior", idx)
		texpect(row.open == open_after, path, "open phase", idx)
		cur = next
		cur_open = open_after
	}
	return true
}

main :: proc() {
	args := os.args
	if len(args) > 1 && args[1] == "--table" {
		print_table()
		return
	}
	directed_checks()
	fixture := len(args) == 3 && args[1] == "--fixture"
	start := 2 if fixture else 1
	for i in start ..< len(args) {
		expect(replay_trace(args[i], fixture), "trace replay")
	}
	if len(args) > 1 {
		fmt.printfln("replay-trace: ok files=%d checks=%d", len(args) - start, trace_checks)
	}
}
