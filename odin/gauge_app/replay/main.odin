package main

// Directed checks, decision-table printout, and ITF trace replay for
// odin/gauge_app/model.qnt through the production `gauge_app.step`.
// Expected observables are decoded from the trace's model post-state
// but never used to seed production state: each step runs production
// step from the state produced by the previous step.
//   (no args)   directed production checks
//   --table     differential table (compared by check.py against an
//               independent Python oracle and Lean Verified.lean)
//   <itf...>    replay Quint ITF traces; any divergence exits 1.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import G ".."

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

replay_settings :: proc() -> G.Settings {
	return G.Settings{
		cycle = .Daily, refresh_secs = 60, pie_mask = G.BUDGET_BIT,
		ratio_mask = G.BUDGET_BIT, show_cost = true, enabled_mask = G.SRC_CLAUDE_BIT,
	}
}

status_name :: proc(s: G.Display_Status) -> string {
	switch s {
	case .Loading: return "Loading"
	case .Ready: return "Ready"
	case .Error: return "Error"
	case .Canceled: return "Canceled"
	}
	return "?"
}

publish_name :: proc(p: G.Publish_Kind) -> string {
	switch p {
	case .None: return "None"
	case .Loading: return "Loading"
	case .Ready: return "Ready"
	case .Error: return "Error"
	case .Canceled: return "Canceled"
	}
	return "?"
}

// Static stand-ins for the worker's heap projection slots.
replay_slots: [G.SLOT_COUNT]G.Projection

ok_result :: proc(id, epoch: u64) -> G.Result {
	return G.Result{id = id, epoch = epoch, outcome = .Ok, projection = &replay_slots[0], projection_slot = 0}
}

err_result :: proc(id, epoch: u64) -> G.Result {
	d: G.Diagnostic
	d.stage = .Scan
	G.set_reason(&d, "test error")
	return G.Result{id = id, epoch = epoch, outcome = .Err, diagnostic = d}
}

canceled_result :: proc(id, epoch: u64) -> G.Result {
	return G.Result{id = id, epoch = epoch, outcome = .Canceled}
}

// Drive one modelled event through production step.
drive :: proc(s: G.State, op: string, oid, oepoch, orev: u64, outcome: string) -> (G.State, G.Effects) {
	ev: G.Event
	ev.binding_key = 7
	switch op {
	case "Start": ev.kind = .Start
	case "Due": ev.kind = .Due
	case "Refresh": ev.kind = .Refresh
	case "Cancel": ev.kind = .Cancel
	case "Quit": ev.kind = .Quit
	case "Offer": ev.kind = .Offer
	case "EditQuery":
		ev.kind = .Edit_Query
		ev.patch = G.Patch{budget_set = true, budget_cents = 1000}
		ev.configured = G.SRC_CLAUDE_BIT
	case "EditDisplay":
		ev.kind = .Edit_Display
		ev.patch = G.Patch{show_cost_set = true, show_cost = false}
		ev.configured = G.SRC_CLAUDE_BIT
	case "Complete":
		ev.kind = .Complete
		r := canceled_result(oid, oepoch)
		if outcome == "Ok" { r = ok_result(oid, oepoch) }
		if outcome == "Err" { r = err_result(oid, oepoch) }
		ev.result = r
	case "Ack":
		ev.kind = .Ack
		ev.revision = orev
	case "Reject":
		ev.kind = .Reject
		ev.revision = orev
	case:
		fmt.eprintln("replay: unknown op", op)
		os.exit(1)
	}
	return G.step(s, ev)
}

directed_checks :: proc() {
	// cancel-and-requeue (G6 vector) through production step.
	s := G.init_state(replay_settings())
	e: G.Effects
	s, e = drive(s, "Start", 0, 0, 0, "")
	expect(e.dispatch && e.dispatch_job.id == 1, "start dispatch")
	s, _ = drive(s, "Refresh", 0, 0, 0, "")
	s, e = drive(s, "Cancel", 0, 0, 0, "")
	expect(!s.pending && s.canceled && e.publish == .Canceled, "cancel clears pending")
	s, _ = drive(s, "Refresh", 0, 0, 0, "")
	s, e = drive(s, "Complete", 1, 1, 0, "Ok")
	expect(e.retire_result && e.publish == .None && s.accepted_data_job == 0, "canceled completion fenced")
	expect(e.dispatch && e.dispatch_job.id == 2, "follow-up dispatch")
	s2, e2 := drive(s, "Complete", 1, 1, 0, "Ok")
	expect(s2.issued_job == s.issued_job && !e2.dispatch, "duplicate inert")
	// offer reject/recovery + double reject stops.
	s = G.init_state(replay_settings())
	s, e = drive(s, "Offer", 0, 0, 0, "")
	expect(e.offer_rev == 2, "offer rev 2")
	s, e = drive(s, "Reject", 0, 0, 2, "")
	expect(e.publish == .Error && !s.stopping, "first reject")
	s, e = drive(s, "Offer", 0, 0, 0, "")
	expect(e.offer_rev == 3, "offer rev 3")
	s, e = drive(s, "Reject", 0, 0, 3, "")
	expect(s.stopping && e.stop, "double reject stops")
	// quit absorbing.
	s = G.init_state(replay_settings())
	s, _ = drive(s, "Start", 0, 0, 0, "")
	s, e = drive(s, "Quit", 0, 0, 0, "")
	expect(e.stop && e.signal_stop, "quit stops")
	s, e = drive(s, "Complete", 1, 1, 0, "Ok")
	expect(e.publish == .None && s.accepted_data_job == 0, "post-quit complete publishes nothing")
	// ack protocol fault.
	s = G.init_state(replay_settings())
	s, _ = drive(s, "Offer", 0, 0, 0, "")
	s, e = drive(s, "Ack", 0, 0, 3, "")
	expect(s.stopping && e.stop, "ack fault stops")
	fmt.printfln("replay: ok checks=%d", checks)
}

// --- differential table -------------------------------------------------------
// Fixed traces (also encoded in check.py's Python oracle and in the Lean
// differential program generated from proofs/Verified.lean). Final line per
// trace: accepted/stopping/busy/pending/status/epoch/issued/accepted_rev/
// outstanding/error_retry/has_success/last_publish

Ev :: struct {
	op:      string,
	id:      u64,
	epoch:   u64,
	rev:     u64,
	outcome: string,
}

run_trace :: proc(id: string, events: []Ev) {
	s := G.init_state(replay_settings())
	last_pub := "None"
	for ev in events {
		e: G.Effects
		s, e = drive(s, ev.op, ev.id, ev.epoch, ev.rev, ev.outcome)
		last_pub = publish_name(e.publish)
	}
	fmt.printfln("trace.%s=%d/%v/%v/%v/%s/%d/%d/%d/%d/%v/%v/%s", id,
		s.accepted_data_job, s.stopping, s.busy, s.pending, status_name(s.status),
		s.settings_epoch, s.issued_job, s.accepted_revision, s.outstanding_offer,
		s.error_retry_used, s.has_success, last_pub)
}

print_table :: proc() {
	run_trace("t0", []Ev{{"Start", 0, 0, 0, ""}, {"Refresh", 0, 0, 0, ""}, {"Cancel", 0, 0, 0, ""},
		{"Refresh", 0, 0, 0, ""}, {"Complete", 1, 1, 0, "Ok"}, {"Complete", 1, 1, 0, "Ok"},
		{"Complete", 2, 1, 0, "Ok"}})
	run_trace("t1", []Ev{{"Start", 0, 0, 0, ""}, {"EditQuery", 0, 0, 0, ""},
		{"Complete", 1, 1, 0, "Err"}, {"Complete", 2, 2, 0, "Ok"}})
	run_trace("t2", []Ev{{"Offer", 0, 0, 0, ""}, {"Reject", 0, 0, 2, ""},
		{"Offer", 0, 0, 0, ""}, {"Ack", 0, 0, 3, ""}})
	run_trace("t3", []Ev{{"Offer", 0, 0, 0, ""}, {"Reject", 0, 0, 2, ""},
		{"Offer", 0, 0, 0, ""}, {"Reject", 0, 0, 3, ""}})
	run_trace("t4", []Ev{{"Start", 0, 0, 0, ""}, {"Quit", 0, 0, 0, ""},
		{"Refresh", 0, 0, 0, ""}, {"Complete", 1, 1, 0, "Ok"}})
	run_trace("t5", []Ev{{"Start", 0, 0, 0, ""}, {"Complete", 1, 1, 0, "Ok"},
		{"EditDisplay", 0, 0, 0, ""}})
	run_trace("t6", []Ev{{"Start", 0, 0, 0, ""}, {"Complete", 1, 1, 0, "Err"},
		{"Refresh", 0, 0, 0, ""}, {"Complete", 2, 1, 0, "Ok"}})
	run_trace("t7", []Ev{{"Start", 0, 0, 0, ""}, {"Refresh", 0, 0, 0, ""},
		{"Refresh", 0, 0, 0, ""}, {"Complete", 1, 1, 0, "Ok"}})
	run_trace("t8", []Ev{{"Cancel", 0, 0, 0, ""}, {"Start", 0, 0, 0, ""},
		{"Complete", 1, 1, 0, "Ok"}})
	run_trace("t9", []Ev{{"Offer", 0, 0, 0, ""}, {"Ack", 0, 0, 3, ""}})
	run_trace("t10", []Ev{{"Due", 0, 0, 0, ""}, {"Complete", 1, 1, 0, "Ok"}})
	run_trace("t11", []Ev{{"EditQuery", 0, 0, 0, ""}, {"Complete", 1, 2, 0, "Ok"}})
	run_trace("t12", []Ev{{"Start", 0, 0, 0, ""}, {"EditQuery", 0, 0, 0, ""},
		{"Complete", 1, 1, 0, "Ok"}})
	run_trace("t13", []Ev{{"Start", 0, 0, 0, ""}, {"Complete", 1, 1, 0, "Canceled"},
		{"Complete", 1, 1, 0, "Canceled"}})

	pie :: proc(id: string, m: u32) { fmt.printfln("pie.%s=%d", id, G.normalize_pie_mask(m)) }
	pie("p0", 0)
	pie("p1", G.BUDGET_BIT)
	pie("p2", 1 << 3 | 1 << 6 | 1)
	pie("p3", 2)
	pie("p4", 1 << 3 | 2)
	pie("p5", 4)
	pie("p6", 1 << 12)
	pie("p7", 1 << 13 | 1 << 3)
	pie("p8", 1 << 14 | 2)
	pie("p9", 1 << 14)

	ratio :: proc(id: string, m: u32) { fmt.printfln("ratio.%s=%d", id, G.normalize_ratio_mask(m)) }
	ratio("r0", 0)
	ratio("r1", 1 << 3 | 1 << 6)
	ratio("r2", 1 << 3 | 2)
	ratio("r3", 1 | 2 | 4)
	ratio("r4", 1 << 12 | 1 << 13)
	ratio("r5", 1 << 14 | 1 << 13)
	ratio("r6", 1 << 20 | 2)

	bud :: proc(id: string, text: string) {
		c, ok := G.parse_budget_cents(text)
		fmt.printfln("budget.%s=%d", id, c if ok else 0)
	}
	bud("b0", "0.01")
	bud("b1", "10")
	bud("b2", "10.00")
	bud("b3", "1.5")
	bud("b4", "0")
	bud("b5", "1.234")
	bud("b6", "1e3")
	bud("b7", "999999.99")
	bud("b8", "1000000.00")
	bud("b9", "12.")
	bud("b10", "")
	bud("b11", ".5")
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

// --- ITF trace replay ---------------------------------------------------------

TState :: struct {
	stopping, busy, pending, canceled, error_retry, has_success, has_error, started: bool,
	epoch, issued_job, running_epoch, last_consumed, accepted_data: i64,
	issued_rev, accepted_rev, outstanding: i64,
	status, op, op_outcome, eff_publish: string,
	op_id, op_epoch, op_rev: i64,
	eff_dispatch, eff_stop, eff_signal_stop, eff_retire: bool,
	eff_dispatch_id, eff_dispatch_epoch, eff_offer_rev: i64,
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

decode_state :: proc(row: json.Object, path: string, idx: int) -> TState {
	stobj, is_st := row["st"].(json.Object)
	texpect(is_st, path, "state has st record", idx)
	st: TState
	good := true
	gn :: proc(obj: json.Object, key: string, dst: ^i64) -> bool {
		v, b := tint(obj[key])
		dst^ = v
		return b
	}
	gb :: proc(obj: json.Object, key: string, dst: ^bool) -> bool {
		b, ok := obj[key].(bool)
		dst^ = b
		return ok
	}
	gs :: proc(obj: json.Object, key: string, dst: ^string) -> bool {
		s, ok := obj[key].(string)
		dst^ = s
		return ok
	}
	good = gn(stobj, "epoch", &st.epoch) && good
	good = gn(stobj, "issued_job", &st.issued_job) && good
	good = gn(stobj, "running_epoch", &st.running_epoch) && good
	good = gn(stobj, "last_consumed", &st.last_consumed) && good
	good = gn(stobj, "accepted_data", &st.accepted_data) && good
	good = gn(stobj, "issued_rev", &st.issued_rev) && good
	good = gn(stobj, "accepted_rev", &st.accepted_rev) && good
	good = gn(stobj, "outstanding", &st.outstanding) && good
	good = gn(stobj, "op_id", &st.op_id) && good
	good = gn(stobj, "op_epoch", &st.op_epoch) && good
	good = gn(stobj, "op_rev", &st.op_rev) && good
	good = gn(stobj, "eff_dispatch_id", &st.eff_dispatch_id) && good
	good = gn(stobj, "eff_dispatch_epoch", &st.eff_dispatch_epoch) && good
	good = gn(stobj, "eff_offer_rev", &st.eff_offer_rev) && good
	good = gb(stobj, "stopping", &st.stopping) && good
	good = gb(stobj, "busy", &st.busy) && good
	good = gb(stobj, "pending", &st.pending) && good
	good = gb(stobj, "canceled", &st.canceled) && good
	good = gb(stobj, "error_retry", &st.error_retry) && good
	good = gb(stobj, "has_success", &st.has_success) && good
	good = gb(stobj, "has_error", &st.has_error) && good
	good = gb(stobj, "started", &st.started) && good
	good = gb(stobj, "eff_dispatch", &st.eff_dispatch) && good
	good = gb(stobj, "eff_stop", &st.eff_stop) && good
	good = gb(stobj, "eff_signal_stop", &st.eff_signal_stop) && good
	good = gb(stobj, "eff_retire", &st.eff_retire) && good
	good = gs(stobj, "status", &st.status) && good
	good = gs(stobj, "op", &st.op) && good
	good = gs(stobj, "op_outcome", &st.op_outcome) && good
	good = gs(stobj, "eff_publish", &st.eff_publish) && good
	texpect(good, path, "decode st record", idx)
	return st
}

compare_state :: proc(s: G.State, e: G.Effects, cur: TState, path: string, idx: int) {
	eq :: proc(path, what: string, idx: int, ok: bool) { texpect(ok, path, what, idx) }
	eq(path, "stopping", idx, s.stopping == cur.stopping)
	eq(path, "busy", idx, s.busy == cur.busy)
	eq(path, "pending", idx, s.pending == cur.pending)
	eq(path, "canceled", idx, s.canceled == cur.canceled)
	eq(path, "epoch", idx, i64(s.settings_epoch) == cur.epoch)
	eq(path, "issued_job", idx, i64(s.issued_job) == cur.issued_job)
	eq(path, "running_epoch", idx, i64(s.running_epoch) == cur.running_epoch)
	eq(path, "last_consumed", idx, i64(s.last_consumed) == cur.last_consumed)
	eq(path, "accepted_data", idx, i64(s.accepted_data_job) == cur.accepted_data)
	eq(path, "issued_rev", idx, i64(s.issued_revision) == cur.issued_rev)
	eq(path, "accepted_rev", idx, i64(s.accepted_revision) == cur.accepted_rev)
	eq(path, "outstanding", idx, i64(s.outstanding_offer) == cur.outstanding)
	eq(path, "error_retry", idx, s.error_retry_used == cur.error_retry)
	eq(path, "has_success", idx, s.has_success == cur.has_success)
	eq(path, "has_error", idx, s.has_error == cur.has_error)
	eq(path, "started", idx, s.started == cur.started)
	eq(path, "status", idx, status_name(s.status) == cur.status)
	eq(path, "eff_dispatch", idx, e.dispatch == cur.eff_dispatch)
	if cur.eff_dispatch {
		eq(path, "eff_dispatch_id", idx, i64(e.dispatch_job.id) == cur.eff_dispatch_id)
		eq(path, "eff_dispatch_epoch", idx, i64(e.dispatch_job.epoch) == cur.eff_dispatch_epoch)
	}
	eq(path, "eff_publish", idx, publish_name(e.publish) == cur.eff_publish)
	eq(path, "eff_offer_rev", idx, i64(e.offer_rev) == cur.eff_offer_rev)
	eq(path, "eff_stop", idx, e.stop == cur.eff_stop)
	eq(path, "eff_signal_stop", idx, e.signal_stop == cur.eff_signal_stop)
	eq(path, "eff_retire", idx, e.retire_result == cur.eff_retire)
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
	s := G.init_state(replay_settings())
	eff: G.Effects
	prev := decode_state(states[0].(json.Object), path, 0)
	texpect(prev.op == "init", path, "first state is init", 0)
	compare_state(s, eff, prev, path, 0)
	for idx in 1 ..< len(states) {
		cur := decode_state(states[idx].(json.Object), path, idx)
		texpect(cur.op != "init", path, "init only first", idx)
		s, eff = drive(s, cur.op, u64(cur.op_id), u64(cur.op_epoch), u64(cur.op_rev), cur.op_outcome)
		compare_state(s, eff, cur, path, idx)
	}
	return true
}
