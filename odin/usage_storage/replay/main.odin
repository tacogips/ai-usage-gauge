package main

// Directed checks, decision-table printout, and ITF trace replay for
// odin/usage_storage/model.qnt through the production decide procs
// (usage_storage.decide_prefs_save / decide_index_install).
//   (no args)   directed production checks
//   --table     differential table (check.py Python oracle compares)
//   <itf...>    replay Quint ITF traces; any divergence exits 1.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import ST ".."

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

token_for :: proc(serial: u64) -> [32]u8 {
	d: [32]u8
	v := serial ~ (serial >> 8) ~ (serial >> 16) ~ (serial >> 24)
	d[0] = u8(v + 3)
	d[1] = u8(serial >> 32)
	return d
}

Abs :: struct {
	locked: bool,
	prefs_present: bool,
	prefs_serial: u64,
	frozen: bool,
	index_present: bool,
	index_serial: u64,
	stage_exists: bool,
	stage_ticket: u64,
	stage_epoch: u64,
	stage_base_present: bool,
	stage_base_serial: u64,
	live_ticket: u64,
	live_epoch: u64,
	canceled: bool,
	stopping: bool,
}

Eff :: struct {
	ok: bool,
	commit: string,
	err: string,
}

drive :: proc(s: ^Abs, op: string, a, b, c: i64, flag: bool) -> Eff {
	eff := Eff{ok = false, commit = "None", err = "None"}
	switch op {
	case "Acquire":
		if s.locked { eff.err = "Busy" } else { s.locked = true; eff.ok = true }
	case "LoadPrefs":
		errs := [5]string{"None", "Missing", "Corrupt", "Unsupported", "Unsafe"}
		idx := int(a)
		if idx < 0 || idx > 4 { idx = 4 }
		eff.err = errs[idx]
		eff.ok = a == 0
	case "SavePrefs", "SavePrefsUnsynced":
		current := ST.Revision{present = s.prefs_present, serial = s.prefs_serial}
		if s.prefs_present { current.digest = token_for(s.prefs_serial) }
		expected := ST.Revision{present = flag, serial = u64(a)}
		ed := token_for(u64(a))
		if b != 1 { ed[0] ~= 0xff }
		expected.digest = ed
		switch ST.decide_prefs_save(expected, current, s.frozen) {
		case .Replace:
			s.prefs_present = true
			s.prefs_serial += 1
			eff.ok = true
			if op == "SavePrefsUnsynced" {
				s.frozen = true
				eff.commit = "Replaced_Unsynced"
			} else {
				eff.commit = "Replaced"
			}
		case .Conflict: eff.err = "Conflict"
		case .Frozen: eff.err = "Frozen"
		case .Exhausted: eff.err = "Exhausted"
		case .None: eff.err = "None"
		}
	case "StageIndex":
		s.stage_exists = true
		s.stage_ticket = u64(a)
		s.stage_epoch = u64(b)
		s.stage_base_present = flag
		s.stage_base_serial = u64(c)
		eff.ok = true
	case "InstallIndex", "InstallIndexUnsynced":
		if !s.stage_exists {
			eff.err = "NoStage"
		} else if !ST.decide_index_install(s.stage_ticket, u64(a), s.stage_epoch, u64(b),
			s.canceled, s.stopping, s.stage_base_present, s.stage_base_serial,
			s.index_present, s.index_serial, s.frozen) {
			eff.err = "Conflict"
		} else if s.index_serial >= max(u64) {
			eff.err = "Exhausted"
		} else {
			s.index_present = true
			s.index_serial += 1
			s.stage_exists = false
			eff.ok = true
			if op == "InstallIndexUnsynced" {
				s.frozen = true
				eff.commit = "Replaced_Unsynced"
			} else {
				eff.commit = "Replaced"
			}
		}
	case "FailStage":
		s.stage_exists = false
		eff.err = "IO"
	case "ClearIndex":
		if s.frozen {
			eff.err = "Frozen"
		} else {
			s.index_present = false
			s.index_serial = 0
			eff.ok = true
			eff.commit = "Replaced"
		}
	case "CrashReopen":
		s.stage_exists = false
		s.locked = false
		s.frozen = false
		s.canceled = false
		eff.ok = true
	case "Cancel":
		s.canceled = true
		eff.ok = true
	case "Quit":
		s.stopping = true
		eff.ok = true
	case "NewJob":
		s.live_ticket = u64(a)
		s.live_epoch = u64(b)
		s.canceled = false
		eff.ok = true
	case "EditEpoch":
		if s.live_epoch >= max(u64) { s.stopping = true } else { s.live_epoch += 1 }
		eff.ok = true
	case:
		fmt.eprintln("replay: unknown op", op)
		os.exit(1)
	}
	return eff
}

directed_checks :: proc() {
	s: Abs
	e := drive(&s, "Acquire", 0, 0, 0, false)
	expect(e.ok && s.locked, "acquire")
	e = drive(&s, "Acquire", 0, 0, 0, false)
	expect(!e.ok && e.err == "Busy", "second acquire busy")
	e = drive(&s, "SavePrefs", 0, 0, 0, false)
	expect(e.ok && e.commit == "Replaced" && s.prefs_serial == 1, "save from missing")
	e = drive(&s, "SavePrefs", 0, 0, 0, false)
	expect(!e.ok && e.err == "Conflict" && s.prefs_serial == 1, "stale save conflict")
	e = drive(&s, "StageIndex", 7, 2, 0, false)
	expect(e.ok && s.stage_exists, "stage")
	e = drive(&s, "InstallIndex", 7, 3, 0, false)
	expect(!e.ok && e.err == "Conflict" && !s.index_present, "stale epoch install refused")
	e = drive(&s, "CrashReopen", 0, 0, 0, false)
	expect(e.ok && !s.stage_exists && !s.locked, "crash reopen drops orphan")
	e = drive(&s, "InstallIndex", 7, 2, 0, false)
	expect(!e.ok && e.err == "NoStage", "orphan never promotes")
	e = drive(&s, "StageIndex", 7, 3, 0, false)
	e = drive(&s, "InstallIndex", 7, 3, 0, false)
	expect(e.ok && s.index_present && s.index_serial == 1, "install")
	e = drive(&s, "InstallIndex", 7, 3, 0, false)
	expect(!e.ok && e.err == "NoStage", "duplicate install one-shot")
	e = drive(&s, "ClearIndex", 0, 0, 0, false)
	expect(e.ok && s.prefs_present && !s.index_present, "clear independent of prefs")
	s2: Abs
	e = drive(&s2, "SavePrefsUnsynced", 0, 0, 0, false)
	expect(e.ok && e.commit == "Replaced_Unsynced" && s2.frozen && s2.prefs_serial == 1, "unsynced visible+frozen")
	e = drive(&s2, "SavePrefs", 1, 1, 0, true)
	expect(!e.ok && e.err == "Frozen", "frozen blocks writes")
	fmt.printfln("replay: ok checks=%d", checks)
}

save_case :: proc(id: string, exp_present: bool, exp_serial: u64, digest_match: bool, cur_present: bool, cur_serial: u64, frozen: bool) {
	current := ST.Revision{present = cur_present, serial = cur_serial}
	if cur_present { current.digest = token_for(cur_serial) }
	expected := ST.Revision{present = exp_present, serial = exp_serial}
	ed := token_for(exp_serial)
	if !digest_match { ed[0] ~= 0xff }
	expected.digest = ed
	dec := ST.decide_prefs_save(expected, current, frozen)
	name := "None"
	switch dec {
	case .Replace: name = "Replace"
	case .Conflict: name = "Conflict"
	case .Frozen: name = "Frozen"
	case .Exhausted: name = "Exhausted"
	case .None: name = "None"
	}
	after := cur_serial + 1 if dec == .Replace else cur_serial
	fmt.printfln("save.%s=%s/%d", id, name, after)
}

install_case :: proc(id: string, st_ticket, st_epoch, lv_ticket, lv_epoch: u64, canceled, stopping, base_present: bool, base_serial: u64, cur_present: bool, cur_serial: u64, frozen: bool) {
	ok := ST.decide_index_install(st_ticket, lv_ticket, st_epoch, lv_epoch, canceled, stopping, base_present, base_serial, cur_present, cur_serial, frozen)
	fmt.printfln("install.%s=%v", id, ok)
}

print_table :: proc() {
	save_case("s0", false, 0, false, false, 0, false)
	save_case("s1", true, 1, true, true, 1, false)
	save_case("s2", true, 1, true, true, 2, false)
	save_case("s3", false, 0, false, true, 0, false)
	save_case("s4", true, 1, false, true, 1, false)
	save_case("s5", true, 1, true, true, 1, true)
	save_case("s6", true, max(u64), true, true, max(u64), false)
	save_case("s7", false, 0, false, false, 0, true)
	install_case("i0", 7, 3, 7, 3, false, false, false, 0, false, 0, false)
	install_case("i1", 7, 3, 7, 4, false, false, false, 0, false, 0, false)
	install_case("i2", 7, 3, 8, 3, false, false, false, 0, false, 0, false)
	install_case("i3", 7, 3, 7, 3, true, false, false, 0, false, 0, false)
	install_case("i4", 7, 3, 7, 3, false, false, true, 1, true, 2, false)
	install_case("i5", 7, 3, 7, 3, false, false, true, 2, true, 2, false)
	install_case("i6", 7, 3, 7, 3, false, false, false, 0, false, 0, true)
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
	locked, prefs_present, frozen, index_present, stage_exists: bool,
	stage_base_present, canceled, stopping, op_flag, eff_ok: bool,
	prefs_serial, index_serial, stage_ticket, stage_epoch: i64,
	stage_base_serial, live_ticket, live_epoch: i64,
	op: string,
	op_a, op_b, op_c: i64,
	eff_commit, eff_error: string,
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
	good = gn(stobj, "prefs_serial", &st.prefs_serial) && good
	good = gn(stobj, "index_serial", &st.index_serial) && good
	good = gn(stobj, "stage_ticket", &st.stage_ticket) && good
	good = gn(stobj, "stage_epoch", &st.stage_epoch) && good
	good = gn(stobj, "stage_base_serial", &st.stage_base_serial) && good
	good = gn(stobj, "live_ticket", &st.live_ticket) && good
	good = gn(stobj, "live_epoch", &st.live_epoch) && good
	good = gn(stobj, "op_a", &st.op_a) && good
	good = gn(stobj, "op_b", &st.op_b) && good
	good = gn(stobj, "op_c", &st.op_c) && good
	good = gb(stobj, "locked", &st.locked) && good
	good = gb(stobj, "prefs_present", &st.prefs_present) && good
	good = gb(stobj, "frozen", &st.frozen) && good
	good = gb(stobj, "index_present", &st.index_present) && good
	good = gb(stobj, "stage_exists", &st.stage_exists) && good
	good = gb(stobj, "stage_base_present", &st.stage_base_present) && good
	good = gb(stobj, "canceled", &st.canceled) && good
	good = gb(stobj, "stopping", &st.stopping) && good
	good = gb(stobj, "op_flag", &st.op_flag) && good
	good = gb(stobj, "eff_ok", &st.eff_ok) && good
	good = gs(stobj, "op", &st.op) && good
	good = gs(stobj, "eff_commit", &st.eff_commit) && good
	good = gs(stobj, "eff_error", &st.eff_error) && good
	texpect(good, path, "decode st record", idx)
	return st
}

compare_state :: proc(s: Abs, cur: TState, path: string, idx: int) {
	eq :: proc(path, what: string, idx: int, ok: bool) { texpect(ok, path, what, idx) }
	eq(path, "locked", idx, s.locked == cur.locked)
	eq(path, "prefs_present", idx, s.prefs_present == cur.prefs_present)
	eq(path, "prefs_serial", idx, i64(s.prefs_serial) == cur.prefs_serial)
	eq(path, "frozen", idx, s.frozen == cur.frozen)
	eq(path, "index_present", idx, s.index_present == cur.index_present)
	eq(path, "index_serial", idx, i64(s.index_serial) == cur.index_serial)
	eq(path, "stage_exists", idx, s.stage_exists == cur.stage_exists)
	eq(path, "stage_ticket", idx, i64(s.stage_ticket) == cur.stage_ticket)
	eq(path, "stage_epoch", idx, i64(s.stage_epoch) == cur.stage_epoch)
	eq(path, "stage_base_present", idx, s.stage_base_present == cur.stage_base_present)
	eq(path, "stage_base_serial", idx, i64(s.stage_base_serial) == cur.stage_base_serial)
	eq(path, "live_ticket", idx, i64(s.live_ticket) == cur.live_ticket)
	eq(path, "live_epoch", idx, i64(s.live_epoch) == cur.live_epoch)
	eq(path, "canceled", idx, s.canceled == cur.canceled)
	eq(path, "stopping", idx, s.stopping == cur.stopping)
}

compare_eff :: proc(e: Eff, cur: TState, path: string, idx: int) {
	eq :: proc(path, what: string, idx: int, ok: bool) { texpect(ok, path, what, idx) }
	eq(path, "eff_ok", idx, e.ok == cur.eff_ok)
	eq(path, "eff_commit", idx, e.commit == cur.eff_commit)
	eq(path, "eff_error", idx, e.err == cur.eff_error)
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
	s: Abs
	prev := decode_state(states[0].(json.Object), path, 0)
	texpect(prev.op == "init", path, "first state is init", 0)
	compare_state(s, prev, path, 0)
	for idx in 1 ..< len(states) {
		cur := decode_state(states[idx].(json.Object), path, idx)
		texpect(cur.op != "init", path, "init only first", idx)
		e := drive(&s, cur.op, cur.op_a, cur.op_b, cur.op_c, cur.op_flag)
		compare_state(s, cur, path, idx)
		compare_eff(e, cur, path, idx)
	}
	return true
}
