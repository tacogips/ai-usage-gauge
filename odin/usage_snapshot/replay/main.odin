package main

// Directed checks plus ITF trace replay for odin/usage_snapshot/model.qnt.
// Transition explanations use only the recorded op_* inputs and the
// production helpers ticket_may_publish / mark_accepts from usage_snapshot;
// any unexplained transition exits nonzero. `--table` prints the pure
// decision table compared against an independent oracle by check.py.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import snap ".."
import S "../../usage_sources"
import W "../windows"

checks: int
trace_checks: int

expect :: proc(cond: bool, msg: string) {
	checks += 1
	if !cond {
		fmt.eprintln("replay: FAIL", msg)
		os.exit(1)
	}
}

directed_checks :: proc() {
	// ticket_may_publish mirrors model may_publish.
	expect(snap.ticket_may_publish(true, 2, 2), "match publishes")
	expect(!snap.ticket_may_publish(true, 2, 1), "stale cannot publish")
	expect(!snap.ticket_may_publish(false, 2, 2), "no pending cannot publish")
	expect(!snap.ticket_may_publish(true, 0, 0), "zero serial never publishes")

	// mark_accepts mirrors model mark_ok (equal_same_bounds encoded via obs).
	expect(snap.mark_accepts(false, 0, 0, 0, 1, 5, 0, true, true), "first mark accepts")
	expect(!snap.mark_accepts(true, 2, 9, 0, 1, 10, 0, true, true), "regression rejected")
	expect(snap.mark_accepts(true, 2, 9, 0, 2, 9, 0, true, true), "equal gen same bounds")
	expect(!snap.mark_accepts(true, 2, 9, 0, 2, 10, 0, true, false), "equal gen diff bounds")
	expect(snap.mark_accepts(true, 1, 9, 0, 2, 9, 0, true, true), "increase same cutoff fresh")
	expect(!snap.mark_accepts(true, 1, 10, 0, 2, 9, 0, true, true), "increase regressing cutoff fresh")
	expect(snap.mark_accepts(true, 1, 10, 0, 2, 9, 0, false, true), "increase regressing cutoff stale ok")
	expect(!snap.mark_accepts(false, 0, 0, 0, 0, 0, 0, true, true), "zero gen rejected")

	// Rounding and ratio canonicalization (shared with pricing/budget).
	q0, _ := snap.round_half_even_100(50)
	q1, _ := snap.round_half_even_100(150)
	q2, _ := snap.round_half_even_100(250)
	expect(q0 == 0 && q1 == 2 && q2 == 2, "half-even ties")
	n1, d1 := snap.ratio_reduce(300, 2)
	n2, d2 := snap.ratio_reduce(0, 7)
	n3, d3 := snap.ratio_reduce(100, 3)
	expect(n1 == 150 && d1 == 1, "ratio 300/2 -> 150/1")
	expect(n2 == 0 && d2 == 1, "ratio zero -> 0/1")
	expect(n3 == 100 && d3 == 3, "ratio thirds unchanged")
	_ = W.decimal_valid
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

print_table :: proc() {
	tk :: proc(id: string, has_pending: bool, pending, ticket: u64) {
		fmt.printfln("ticket.%s=%v", id, snap.ticket_may_publish(has_pending, pending, ticket))
	}
	tk("t0", true, 2, 2)
	tk("t1", true, 2, 1)
	tk("t2", false, 2, 2)
	tk("t3", true, 0, 0)
	tk("t4", true, 1, 2)
	tk("t5", false, 0, 0)
	mk_case :: proc(
		id: string, has_mark: bool, mark_gen: u64, mark_obs: i64,
		new_gen: u64, new_obs: i64, fresh: bool, equal_same: bool,
	) {
		r := snap.mark_accepts(has_mark, mark_gen, mark_obs, 0, new_gen, new_obs, 0, fresh, equal_same)
		fmt.printfln("mark.%s=%v", id, r)
	}
	mk_case("m0", false, 0, 0, 1, 5, true, true)
	mk_case("m1", true, 2, 9, 1, 10, true, true)
	mk_case("m2", true, 2, 9, 2, 9, true, true)
	mk_case("m3", true, 2, 9, 2, 10, true, false)
	mk_case("m4", true, 1, 9, 2, 9, true, true)
	mk_case("m5", true, 1, 10, 2, 9, true, true)
	mk_case("m6", true, 1, 10, 2, 9, false, true)
	mk_case("m7", false, 0, 0, 0, 0, true, true)
	rnd :: proc(id: string, h: u128) {
		q, _ := snap.round_half_even_100(h)
		fmt.printfln("round.%s=%v", id, q)
	}
	rnd("r0", 0)
	rnd("r1", 49)
	rnd("r2", 50)
	rnd("r3", 51)
	rnd("r4", 150)
	rnd("r5", 250)
	rnd("r6", 350)
	rnd("r7", 199)
	rat :: proc(id: string, num, den: u128) {
		n, d := snap.ratio_reduce(num, den)
		fmt.printfln("ratio.%s=%v/%v", id, n, d)
	}
	rat("a0", 300, 2)
	rat("a1", 0, 7)
	rat("a2", 100, 3)
	rat("a3", 6, 4)
	rat("a4", 5, 5)
	rat("a5", 0, 1)
	tier :: proc(id: string, n, threshold, base, upper: u64) {
		v, _ := snap.tier_cost_pico(n, threshold, base, upper)
		fmt.printfln("tier.%s=%v", id, v)
	}
	tier("t0", 100, 200, 3, 5)
	tier("t1", 200, 200, 3, 5)
	tier("t2", 250, 200, 3, 5)
	tier("t3", 250, 200, 4, 4)
	pent := make([]snap.RateEntry, 1, context.temp_allocator)
	pent[0] = snap.RateEntry{
		model = "m", input = 1_000_000, output = 2_000_000,
		has_read = true, read = 500_000, has_5m = true, five = 3_000_000,
		has_1h = true, oneh = 4_000_000, has_upper_input = true, upper_input = 2_000_000,
	}
	pbook := snap.RateBook{revision = 1, entries = pent}
	prc :: proc(id: string, book: snap.RateBook, inp, out, creat, read, c5, c1: u64) {
		pr, _ := snap.price_event(.Claude, "m", 0, inp, out, creat, read, c5, c1, book, context.temp_allocator)
		if pr.invalid_split {
			fmt.printfln("price.%s=none", id)
			return
		}
		pico, _ := snap.decimal_to_pico(pr.cost)
		fmt.printfln("price.%s=%v", id, pico)
	}
	prc("p0", pbook, 250_000, 0, 100, 40, 20, 30)
	prc("p1", pbook, 0, 0, 100, 40, 0, 30)
	prc("p2", pbook, 0, 0, 10, 0, 8, 8)
	bud :: proc(id: string, spent, cap: u128) {
		rem := cap - spent if cap >= spent else u128(0)
		ov := spent - cap if spent >= cap else u128(0)
		pn, pd := snap.ratio_reduce(100 * spent, cap)
		vn, vd := snap.ratio_reduce(min(spent, cap), cap)
		fmt.printfln("budget.%s=%v/%v/%v/%v/%v/%v", id, rem, ov, pn, pd, vn, vd)
	}
	bud("b0", 0, 4)
	bud("b1", 3, 2)
	bud("b2", 1, 3)
	bud("b3", 2, 2)
	fin :: proc(id: string, initialized, has_pending: bool, pending, ticket: u64) {
		res := "invalidState"
		if initialized {
			res = "ok" if snap.ticket_may_publish(has_pending, pending, ticket) else "staleTicket"
		}
		fmt.printfln("finish.%s=%s", id, res)
	}
	fin("f0", true, true, 2, 2)
	fin("f1", true, true, 2, 1)
	fin("f2", false, false, 0, 1)
	fin("f3", true, false, 0, 1)
	print_hw_cases()
	print_owner_cases()
}

// N4 sequences through the production Mark_HW rules (hw_accepts/hw_update).
// Each step is (fresh, gen, obs, same_bounds); output is the accept bits then
// the final Fresh-only cutoff ("-" when none).
HW_Step :: struct { fresh: bool, gen: u64, obs: i64, same: bool }

print_hw_cases :: proc() {
	run :: proc(id: string, steps: []HW_Step) {
		m: snap.Mark_HW
		bits: [16]u8
		n := 0
		for s in steps {
			obs := W.Instant{secs = s.obs}
			// First accepted input creates the mark (no mark_accepts call in
			// finish when no mark exists).
			ok := true
			if m.has_mark {
				ok = snap.hw_accepts(m, s.fresh, s.gen, obs, s.same)
			} else {
				ok = s.gen > 0
			}
			bits[n] = '1' if ok else '0'
			n += 1
			if ok {
				m = snap.hw_update(m, s.fresh, s.gen, obs)
			}
		}
		fo := "-"
		if m.has_fresh {
			fo = fmt.tprintf("%d", m.fresh_obs.secs)
		}
		fmt.printfln("n4.%s=%s/%s/%d", id, string(bits[:n]), fo, m.obs.secs)
	}
	run("s0", []HW_Step{{true, 5, 100, true}, {false, 6, 50, true}, {true, 7, 60, true}})
	run("s1", []HW_Step{{true, 5, 100, true}, {false, 6, 50, true}, {true, 7, 100, true}})
	run("s2", []HW_Step{{true, 5, 100, true}, {false, 6, 50, true}, {true, 6, 50, true}, {true, 7, 60, true}})
	run("s3", []HW_Step{{true, 5, 100, true}, {false, 5, 90, false}, {false, 5, 100, true}})
	run("s4", []HW_Step{{false, 3, 40, true}, {true, 4, 30, true}, {true, 5, 29, true}})
}

Own_Op :: struct { finish: bool, a, b: int } // begin(rev=a, book=b) | finish(ticket idx = a)

print_owner_cases :: proc() {
	replay_tables()
	book_entries := [2][]snap.RateEntry{
		nil,
		[]snap.RateEntry{{model = "m", input = 5}},
	}
	run :: proc(id: string, ops: []Own_Op, start_serial: u64, book_entries: [2][]snap.RateEntry) {
		o: snap.Owner
		if snap.init(&o, snap.default_limits(), context.allocator) != .None {
			fmt.printfln("own.%s=init-failed", id)
			return
		}
		defer snap.destroy(&o)
		if start_serial != 0 {
			o.next_serial = start_serial
		}
		tickets: [8]u64
		nt := 0
		out: [dynamic]string
		out.allocator = context.temp_allocator
		for op in ops {
			if !op.finish {
				req := make_req(i64(op.a), "Current")
				req.rates.entries = book_entries[op.b]
				tk, e := snap.begin(&o, req)
				tickets[nt] = tk.serial
				nt += 1
				append(&out, "ok" if e == .None else "rejected")
			} else {
				inputs := []snap.Input{supply_input("a", "Fresh", 1), supply_input("b", "Fresh", 1)}
				e := snap.finish(&o, snap.Ticket{serial = tickets[op.a]}, inputs, {}, context.temp_allocator)
				res := "ok"
				#partial switch e {
				case .None: res = "ok"
				case .StaleTicket: res = "staleTicket"
				case .InvalidInput: res = "invalidInput"
				case .InvalidRate: res = "invalidRate"
				case: res = "other"
				}
				append(&out, res)
			}
		}
		pub: u64 = 0
		if v, verr := snap.view(&o); verr == .None {
			pub = v.serial
		}
		fmt.printfln("own.%s=%s|pub=%d", id, strings.join(out[:], ",", context.temp_allocator), pub)
	}
	// Live-ticket supersession by a LOWER revision; stale finish leaves the
	// replacement; the lower-rev finish rejects and preserves published.
	run("s0", []Own_Op{{false, 5, 0}, {true, 0, 0}, {false, 6, 0}, {false, 4, 0}, {true, 1, 0}, {true, 2, 0}}, 0, book_entries)
	// Equal revision, changed book: InvalidRate, published preserved.
	run("s1", []Own_Op{{false, 5, 0}, {true, 0, 0}, {false, 5, 1}, {true, 1, 0}}, 0, book_entries)
	// Equal revision, identical book: publishes.
	run("s2", []Own_Op{{false, 5, 0}, {true, 0, 0}, {false, 5, 0}, {true, 1, 0}}, 0, book_entries)
	// Superseded ticket cannot publish; replacement can.
	run("s3", []Own_Op{{false, 1, 0}, {false, 1, 0}, {true, 0, 0}, {true, 1, 0}}, 0, book_entries)
	// u64 serial exhaustion: the last serial is issued once, then refused.
	run("s4", []Own_Op{{false, 1, 0}, {false, 1, 0}}, max(u64), book_entries)
}

// --- ITF trace replay through a real snap.Owner ---
//
// Every trace action is driven through the production lifecycle
// (init/begin/finish/cancel/view/destroy) with inputs reconstructed
// from the recorded op_* fields, and every observable (returned
// Error, next_serial, pending ticket, published serial, per-machine
// statuses, generation marks, accepted rate revision) is compared
// against the model post-state after init and after each step. The
// pure helpers ticket_may_publish/mark_accepts are exercised inside
// the real finish/cancel paths, not compared against themselves.

texpect :: proc(cond: bool, path, what: string, idx: int) {
	trace_checks += 1
	if !cond {
		fmt.eprintfln("replay-trace: FAIL %s state %d: %s", path, idx, what)
		os.exit(1)
	}
}

TState :: struct {
	next_serial, pending, published, gen_a, gen_b, op_serial, op_gen: i64,
	rate_rev, pending_rate, op_kind: i64,
	destroyed: bool,
	res, op_machine, status_a, status_b, disp, pending_disp, op_status: string,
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
	getn := proc(obj: json.Object, key: string) -> (i64, bool) { return tint(obj[key]) }
	v: i64
	b: bool
	v, b = getn(stobj, "next_serial"); st.next_serial = v; good = good && b
	v, b = getn(stobj, "pending"); st.pending = v; good = good && b
	v, b = getn(stobj, "published"); st.published = v; good = good && b
	v, b = getn(stobj, "gen_a"); st.gen_a = v; good = good && b
	v, b = getn(stobj, "gen_b"); st.gen_b = v; good = good && b
	v, b = getn(stobj, "op_serial"); st.op_serial = v; good = good && b
	v, b = getn(stobj, "op_gen"); st.op_gen = v; good = good && b
	v, b = getn(stobj, "rate_rev"); st.rate_rev = v; good = good && b
	v, b = getn(stobj, "pending_rate"); st.pending_rate = v; good = good && b
	v, b = getn(stobj, "op_kind"); st.op_kind = v; good = good && b
	st.destroyed, b = tbool(stobj["destroyed"]); good = good && b
	st.res, b = tstr(stobj["res"]); good = good && b
	st.op_machine, b = tstr(stobj["op_machine"]); good = good && b
	st.status_a, b = tstr(stobj["status_a"]); good = good && b
	st.status_b, b = tstr(stobj["status_b"]); good = good && b
	st.disp, b = tstr(stobj["disp"]); good = good && b
	st.pending_disp, b = tstr(stobj["pending_disp"]); good = good && b
	st.op_status, b = tstr(stobj["op_status"]); good = good && b
	texpect(good, path, "decode st record", idx)
	return st
}

RJAN1 :: i64(1704067200)
RNOW :: RJAN1 + 90000 // Jan 2 01:00 UTC, inside the 3-day table

r_days: []W.DayBoundary
r_offs: []W.OffsetSegment
r_bindings: []snap.Binding

replay_tables :: proc() {
	if r_days != nil { return }
	r_days = make([]W.DayBoundary, 3, context.temp_allocator)
	for i in 0 ..< 3 {
		r_days[i] = W.DayBoundary{
			date = W.date_from_ordinal(19723 + i64(i)),
			start = W.Instant{secs = RJAN1 + i64(i) * 86400},
			end = W.Instant{secs = RJAN1 + i64(i + 1) * 86400},
		}
	}
	r_offs = make([]W.OffsetSegment, 1, context.temp_allocator)
	r_offs[0] = W.OffsetSegment{start = r_days[0].start, end = r_days[2].end}
	r_bindings = make([]snap.Binding, 2, context.temp_allocator)
	r_bindings[0] = snap.Binding{machine = "a", epoch = 1, sources_mask = snap.SRC_ALL,
		coverage = S.Coverage{zone_id = "UTC"}}
	r_bindings[1] = snap.Binding{machine = "b", epoch = 1, sources_mask = snap.SRC_ALL,
		coverage = S.Coverage{zone_id = "UTC"}}
}

make_req :: proc(rate_rev: i64, disp: string) -> snap.Request {
	return snap.Request{
		now = W.Instant{secs = RNOW},
		cycle = W.Cycle{kind = .Daily},
		sel_start = r_days[0].start,
		sel_end = r_days[len(r_days) - 1].end,
		zone_id = "UTC",
		days = r_days,
		offsets = r_offs,
		rates = snap.RateBook{revision = u64(rate_rev)},
		disposition = .Historical if disp == "Historical" else .Current,
		bindings = r_bindings,
	}
}

parse_status :: proc(s: string) -> snap.InputStatus {
	switch s {
	case "Stale": return .Stale
	case "Missing": return .Missing
	}
	return .Fresh
}

supply_input :: proc(machine: string, status: string, gen: i64, obs_back_secs: i64 = 0) -> snap.Input {
	if status == "Missing" {
		return snap.Input{machine = machine, epoch = 1, status = .Missing}
	}
	return snap.Input{
		machine = machine, epoch = 1, status = parse_status(status),
		observed_through = S.Instant{secs = RNOW - obs_back_secs}, has_observed = true,
		view = S.View{generation = u64(gen)},
	}
}

owner_mark :: proc(owner: ^snap.Owner, machine: string) -> (u64, bool) {
	for m in owner.marks {
		if m.machine == machine {
			return m.generation, true
		}
	}
	return 0, false
}

compare_after :: proc(owner: ^snap.Owner, cur: TState, path: string, idx: int) {
	if cur.destroyed {
		texpect(!owner.initialized, path, "destroyed owner is uninitialized", idx)
		texpect(owner.has_pending == false && owner.has_published == false, path, "destroyed owner holds nothing", idx)
		return
	}
	texpect(owner.initialized, path, "owner initialized", idx)
	texpect(owner.next_serial == u64(cur.next_serial) + 1, path, "next_serial matches model", idx)
	texpect(owner.has_pending == (cur.pending != 0), path, "has_pending matches model", idx)
	if cur.pending != 0 {
		texpect(owner.pending_serial == u64(cur.pending), path, "pending serial matches model", idx)
	}
	// Generation marks observable on the real owner.
	for ent in ([2]struct{machine: string, gen: i64}{{"a", cur.gen_a}, {"b", cur.gen_b}}) {
		got, found := owner_mark(owner, ent.machine)
		if ent.gen > 0 {
			texpect(found && got == u64(ent.gen), path, "generation mark matches model", idx)
		} else {
			texpect(!found, path, "no mark before first accepted supply", idx)
		}
	}
	vv, verr := snap.view(owner)
	if cur.published == 0 {
		texpect(verr == .NoSnapshot, path, "no snapshot before first publish", idx)
	} else {
		texpect(verr == .None && vv.serial == u64(cur.published), path, "published serial matches model", idx)
		texpect(owner.has_last_rate && owner.last_rate_rev == u64(cur.rate_rev), path, "accepted rate revision matches model", idx)
		texpect(len(vv.machines) == 2, path, "two machine rows", idx)
		if len(vv.machines) == 2 {
			texpect(vv.machines[0].machine == "a" && vv.machines[0].status == parse_status(cur.status_a), path, "machine a status matches model", idx)
			texpect(vv.machines[1].machine == "b" && vv.machines[1].status == parse_status(cur.status_b), path, "machine b status matches model", idx)
		}
	}
}

drive_supply :: proc(owner: ^snap.Owner, prev, cur: TState) -> snap.Error {
	// op_kind == 1: regressing/different observed_through (N4 cutoff fence).
	target := supply_input(cur.op_machine, cur.op_status, cur.op_gen, 3600 if cur.op_kind == 1 else 0)
	other_name := "b" if cur.op_machine == "a" else "a"
	other_raw := prev.status_b if other_name == "b" else prev.status_a
	other_status := "Fresh" if other_raw == "None" else other_raw
	other_mark := prev.gen_b if other_name == "b" else prev.gen_a
	other_gen: i64 = 0
	if other_status != "Missing" {
		other_gen = other_mark if other_mark > 0 else 1
	}
	other := supply_input(other_name, other_status, other_gen)
	inputs := []snap.Input{target, other}
	return snap.finish(owner, snap.Ticket{serial = u64(cur.op_serial)}, inputs, {}, context.temp_allocator)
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
	replay_tables()
	owner: snap.Owner
	defer snap.destroy(&owner)
	prev := decode_state(states[0].(json.Object), path, 0)
	texpect(prev.res == "Init", path, "first state is Init", 0)
	texpect(prev.next_serial == 0 && prev.pending == 0 && prev.published == 0 && !prev.destroyed, path, "init zeroed", 0)
	texpect(snap.init(&owner, snap.default_limits(), context.allocator) == .None, path, "real init succeeds", 0)
	compare_after(&owner, prev, path, 0)
	for idx in 1 ..< len(states) {
		cur := decode_state(states[idx].(json.Object), path, idx)
		texpect(cur.next_serial >= 0 && cur.next_serial <= 3 &&
			cur.published >= 0 && cur.published <= cur.next_serial &&
			(cur.pending == 0 || (cur.pending == cur.next_serial && cur.pending > cur.published)) &&
			cur.gen_a >= 0 && cur.gen_a <= 2 && cur.gen_b >= 0 && cur.gen_b <= 2 &&
			cur.rate_rev >= 1 && cur.rate_rev <= 2 &&
			(!cur.destroyed || (cur.pending == 0 && cur.published == 0)),
			path, "safe invariant", idx)
		switch cur.res {
		case "Init":
			snap.destroy(&owner)
			texpect(snap.init(&owner, snap.default_limits(), context.allocator) == .None, path, "real re-init succeeds", idx)
		case "Begin":
			texpect(!prev.destroyed && prev.next_serial < 3, path, "begin enabled", idx)
			tk, berr := snap.begin(&owner, make_req(cur.pending_rate, cur.pending_disp))
			texpect(berr == .None, path, "real begin succeeds", idx)
			texpect(tk.serial == u64(cur.op_serial), path, "begin serial matches model", idx)
		case "Published", "Recovered":
			if cur.op_machine != "" && cur.op_status != "" {
				ferr := drive_supply(&owner, prev, cur)
				texpect(ferr == .None, path, "real supply finish publishes", idx)
			} else {
				ga: i64 = prev.gen_a if prev.gen_a > 0 else 1
				gb: i64 = prev.gen_b if prev.gen_b > 0 else 1
				inputs := []snap.Input{supply_input("a", "Fresh", ga), supply_input("b", "Fresh", gb)}
				ferr := snap.finish(&owner, snap.Ticket{serial = u64(cur.op_serial)}, inputs, {}, context.temp_allocator)
				texpect(ferr == .None, path, "real finish-match publishes", idx)
			}
		case "NoData":
			ferr := drive_supply(&owner, prev, cur)
			texpect(ferr == .NoData, path, "real supply finish returns NoData", idx)
		case "FinishFail":
			ferr: snap.Error
			if cur.op_machine != "" && cur.op_status != "" {
				ferr = drive_supply(&owner, prev, cur)
			} else if prev.pending_rate < prev.rate_rev {
				// Rate-regression FinishFail: supply valid generations so
				// the failure is specifically the regressed rate revision.
				ga2: i64 = prev.gen_a if prev.gen_a > 0 else 1
				gb2: i64 = prev.gen_b if prev.gen_b > 0 else 1
				inputs := []snap.Input{supply_input("a", "Fresh", ga2), supply_input("b", "Fresh", gb2)}
				ferr = snap.finish(&owner, snap.Ticket{serial = u64(cur.op_serial)}, inputs, {}, context.temp_allocator)
			} else {
				gb2: i64 = prev.gen_b if prev.gen_b > 0 else 1
				inputs := []snap.Input{supply_input("a", "Fresh", 0), supply_input("b", "Fresh", gb2)}
				ferr = snap.finish(&owner, snap.Ticket{serial = u64(cur.op_serial)}, inputs, {}, context.temp_allocator)
			}
			texpect(ferr == .InvalidInput, path, "real finish failure is InvalidInput", idx)
		case "Stale":
			ferr := snap.finish(&owner, snap.Ticket{serial = u64(cur.op_serial)}, nil, {}, context.temp_allocator)
			texpect(ferr == .StaleTicket, path, "real stale finish fenced", idx)
		case "Cancelled":
			cerr := snap.cancel(&owner, snap.Ticket{serial = u64(cur.op_serial)})
			texpect(cerr == .None, path, "real cancel consumes pending", idx)
		case "CancelStale":
			cerr := snap.cancel(&owner, snap.Ticket{serial = u64(cur.op_serial)})
			texpect(cerr == .StaleTicket, path, "real stale cancel fenced", idx)
		case "SetDisp":
			// Captured by the next begin; no owner call for the setting itself.
		case "Destroy":
			snap.destroy(&owner)
		case "AfterDestroy":
			switch cur.op_kind {
			case 0:
				_, berr := snap.begin(&owner, make_req(1, "Current"))
				texpect(berr == .InvalidState, path, "post-destroy begin InvalidState", idx)
			case 1:
				ferr := snap.finish(&owner, snap.Ticket{serial = 1}, nil, {}, context.temp_allocator)
				texpect(ferr == .InvalidState, path, "post-destroy finish InvalidState", idx)
			case 2:
				cerr := snap.cancel(&owner, snap.Ticket{serial = 1})
				texpect(cerr == .InvalidState, path, "post-destroy cancel InvalidState", idx)
			case 3:
				_, verr := snap.view(&owner)
				texpect(verr == .InvalidState, path, "post-destroy view InvalidState", idx)
			case:
				texpect(false, path, "after-destroy kind in range", idx)
			}
		case:
			texpect(false, path, "unknown res tag", idx)
		}
		compare_after(&owner, cur, path, idx)
		prev = cur
	}
	return true
}
