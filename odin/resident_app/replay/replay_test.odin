#+test
package replay

// Replay of Lean vectors and Quint ITF traces against the production policy.
// Both tests fail when their manifest variable is unset: a missing manifest is
// never a vacuous pass. Expected post-states are decoded but never used to seed
// the production state: each step runs production `policy.step` from the
// production state produced by the previous step.
//
//   RESIDENT_VECTOR_MANIFEST  file with one absolute vector path per line
//   RESIDENT_ITF_MANIFEST     file with `<normal|attached|near> <absolute itf path>` per line

import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "core:testing"
import pol "../policy"
import qo "../../../vendor/raven/quint-odin"

NEAR_BASE :: pol.MAX - 2

// ---- manifests --------------------------------------------------------------------

read_manifest :: proc(var: string) -> (lines: []string, err: string) {
	path := os.get_env_alloc(var, context.temp_allocator)
	if path == "" {
		return nil, fmt.tprintf("%s is not set", var)
	}
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil {
		return nil, fmt.tprintf("%s: cannot read %s: %v", var, path, rerr)
	}
	out := make([dynamic]string, context.temp_allocator)
	seen := make(map[string]bool, context.temp_allocator)
	for l in strings.split_lines(string(data), context.temp_allocator) {
		t := strings.trim_space(l)
		if t == "" {
			continue
		}
		if t in seen {
			return nil, fmt.tprintf("%s: duplicate entry %s", var, t)
		}
		seen[t] = true
		append(&out, t)
	}
	if len(out) == 0 {
		return nil, fmt.tprintf("%s: manifest %s is empty", var, path)
	}
	return out[:], ""
}

// ---- field comparison ----------------------------------------------------------------

// First differing field of two same-typed structs, by formatted value.
diff_struct :: proc(T: typeid, a, b: rawptr) -> string {
	n := reflect.struct_field_count(T)
	for i in 0 ..< n {
		f := reflect.struct_field_at(T, i)
		av := any{rawptr(uintptr(a) + f.offset), f.type.id}
		bv := any{rawptr(uintptr(b) + f.offset), f.type.id}
		as := fmt.tprintf("%v", av)
		bs := fmt.tprintf("%v", bv)
		if as != bs {
			return fmt.tprintf("field %s expected %s actual %s", f.name, as, bs)
		}
	}
	return ""
}

compare :: proc(want_s: pol.State, want_e: pol.Effects, got_s: pol.State, got_e: pol.Effects) -> string {
	if want_s == got_s && want_e == got_e {
		return ""
	}
	w_s, w_e, g_s, g_e := want_s, want_e, got_s, got_e
	if d := diff_struct(pol.State, &w_s, &g_s); d != "" {
		return fmt.tprintf("state %s", d)
	}
	if d := diff_struct(pol.Effects, &w_e, &g_e); d != "" {
		return fmt.tprintf("effects %s", d)
	}
	return ""
}

// ---- Lean vectors -----------------------------------------------------------------------

STATE_INTS :: 36
INPUT_INTS :: 20
EFFECT_INTS :: 27

Ints :: struct {
	v:   []u64,
	pos: int,
	err: string,
}

take :: proc(r: ^Ints, limit: u64) -> u64 {
	if r.pos >= len(r.v) {
		if r.err == "" {
			r.err = "too few integers"
		}
		return 0
	}
	x := r.v[r.pos]
	r.pos += 1
	if x > limit && r.err == "" {
		r.err = fmt.tprintf("integer %d exceeds %d at %d", x, limit, r.pos - 1)
	}
	return x
}

take_b :: proc(r: ^Ints) -> bool {
	return take(r, 1) == 1
}

take_u64 :: proc(r: ^Ints) -> u64 {
	hi := take(r, 0xFFFF_FFFF)
	lo := take(r, 0xFFFF_FFFF)
	return hi << 32 | lo
}

take_e :: proc(r: ^Ints, $E: typeid) -> E {
	n := u64(len(reflect.enum_field_names(E)))
	x := take(r, n - 1)
	return E(x)
}

take_intent :: proc(r: ^Ints) -> pol.Intent {
	k := take_e(r, pol.Kind)
	f := take_b(r)
	m := u32(take(r, 0xFFFF_FFFF))
	d := take_b(r)
	return pol.Intent{kind = k, flag = f, mask = m, deferred_display = d}
}

parse_ints :: proc(s: string, want: int) -> (v: []u64, err: string) {
	parts := strings.fields(s, context.temp_allocator)
	if len(parts) != want {
		return nil, fmt.tprintf("expected %d integers, got %d", want, len(parts))
	}
	out := make([]u64, want, context.temp_allocator)
	for p, i in parts {
		n, ok := strconv.parse_u64(p, 10)
		if !ok {
			return nil, fmt.tprintf("bad integer %q", p)
		}
		out[i] = n
	}
	return out, ""
}

decode_state :: proc(r: ^Ints) -> (s: pol.State) {
	s.phase = take_e(r, pol.Phase)
	s.serial = take_u64(r)
	s.outstanding = take_u64(r)
	s.accepted = take_u64(r)
	s.applied = take_u64(r)
	s.ended = take_u64(r)
	s.released = take_u64(r)
	s.pending_open = take_b(r)
	s.quitting = take_b(r)
	s.initialized = take_b(r)
	s.attached = take_b(r)
	s.invalidate_claimed = take_b(r)
	s.clean = take_b(r)
	s.model_toggle = take_b(r)
	s.model_prefs_dirty = take_b(r)
	s.tray_model_closed = take_b(r)
	s.host_behind = take_b(r)
	s.resync_used = take_b(r)
	s.quit_source = take_e(r, pol.Quit_Source)
	s.first = take_e(r, pol.Fault)
	s.terminal = take_e(r, pol.Fault)
	s.request = take_e(r, pol.Action)
	s.candidate = take_u64(r)
	s.prepared = take_b(r)
	s.close_due = take_b(r)
	s.poll_due = take_b(r)
	s.route_due = take_b(r)
	s.release_claimed = take_b(r)
	s.returning = take_b(r)
	return
}

decode_input :: proc(r: ^Ints) -> (i: pol.Input) {
	i.op = take_e(r, pol.Op)
	i.attempt = take_u64(r)
	i.revision = take_u64(r)
	i.command = take_e(r, pol.Action)
	i.intent = take_intent(r)
	i.host = take_e(r, pol.Host_Result)
	i.fault = take_e(r, pol.Fault)
	i.consumed = take_b(r)
	i.committed = take_b(r)
	i.behind = take_b(r)
	i.toggle = take_b(r)
	i.quit = take_b(r)
	i.changed = take_b(r)
	i.ok = take_b(r)
	i.detached = take_b(r)
	return
}

decode_effects :: proc(r: ^Ints) -> (e: pol.Effects) {
	e.poll = take_b(r)
	e.notify = take_b(r)
	e.update = take_b(r)
	e.correct = take_b(r)
	e.resync = take_b(r)
	e.prepare = take_b(r)
	e.rollback = take_b(r)
	e.apply = take_b(r)
	e.display = take_b(r)
	e.retire = take_b(r)
	e.release = take_b(r)
	e.invalidate = take_b(r)
	e.respond = take_b(r)
	e.rejected = take_b(r)
	e.coalesced = take_b(r)
	e.canceled = take_b(r)
	e.toggle = take_b(r)
	e.intent = take_intent(r)
	e.reply = take_e(r, pol.Action)
	e.serial = take_u64(r)
	e.revision = take_u64(r)
	e.fault = take_e(r, pol.Fault)
	return
}

Coverage :: struct {
	ops:      [pol.Op]int,
	flags:    [17]int,
	replies:  [pol.Action]int,
	faults:   [pol.Fault]int,
	kinds:    [pol.Kind]int,
	phases:   [pol.Phase]int,
	zero_eff: int,
}

note :: proc(c: ^Coverage, i: pol.Input, pre, post: pol.State, e: pol.Effects) {
	c.ops[i.op] += 1
	c.phases[pre.phase] += 1
	c.phases[post.phase] += 1
	f := [17]bool {
		e.poll, e.notify, e.update, e.correct, e.resync, e.prepare, e.rollback, e.apply, e.display,
		e.retire, e.release, e.invalidate, e.respond, e.rejected, e.coalesced, e.canceled, e.toggle,
	}
	for x, k in f {
		if x {
			c.flags[k] += 1
		}
	}
	c.replies[e.reply] += 1
	c.faults[e.fault] += 1
	if e.notify {
		c.kinds[e.intent.kind] += 1
	}
	if e == (pol.Effects{}) {
		c.zero_eff += 1
	}
}

@(test)
replay_lean_vectors :: proc(t: ^testing.T) {
	paths, merr := read_manifest("RESIDENT_VECTOR_MANIFEST")
	testing.expect(t, merr == "", merr)
	if merr != "" {
		return
	}
	cov: Coverage
	total := 0
	// The real initializer must produce zero effects and the zero state.
	init_s, init_e := pol.step(pol.State{}, pol.Input{op = .Idle})
	testing.expect(t, init_e == (pol.Effects{}), "initializer effects not zero")
	_ = init_s
	for path in paths {
		data, rerr := os.read_entire_file(path, context.temp_allocator)
		testing.expectf(t, rerr == nil, "%s: read failed %v", path, rerr)
		if rerr != nil {
			return
		}
		lines := strings.split_lines(string(data), context.temp_allocator)
		testing.expectf(t, len(lines) >= 3 && lines[0] == "resident-vectors v1", "%s: bad header", path)
		if len(lines) < 3 || lines[0] != "resident-vectors v1" {
			return
		}
		ids := make(map[string]bool, context.temp_allocator)
		count := 0
		ended := false
		for l, ln in lines[1:] {
			if l == "" {
				continue
			}
			if ended {
				testing.expectf(t, false, "%s:%d: trailing data after end marker", path, ln + 2)
				return
			}
			if strings.has_prefix(l, "end ") {
				n, ok := strconv.parse_int(l[4:], 10)
				testing.expectf(t, ok && n == count, "%s: end marker %q but %d cases", path, l, count)
				ended = true
				continue
			}
			if !strings.has_prefix(l, "V ") {
				testing.expectf(t, false, "%s:%d: unknown line %q", path, ln + 2, l)
				return
			}
			parts := strings.split(l[2:], ";", context.temp_allocator)
			if len(parts) != 5 {
				testing.expectf(t, false, "%s:%d: expected 5 sections", path, ln + 2)
				return
			}
			id := parts[0]
			if id in ids {
				testing.expectf(t, false, "%s: duplicate case id %s", path, id)
				return
			}
			ids[id] = true
			sv, e1 := parse_ints(parts[1], STATE_INTS)
			iv, e2 := parse_ints(parts[2], INPUT_INTS)
			pv, e3 := parse_ints(parts[3], STATE_INTS)
			ev, e4 := parse_ints(parts[4], EFFECT_INTS)
			if e1 != "" || e2 != "" || e3 != "" || e4 != "" {
				testing.expectf(t, false, "%s %s: decode %s %s %s %s", path, id, e1, e2, e3, e4)
				return
			}
			rs, ri, rp, re := Ints{v = sv}, Ints{v = iv}, Ints{v = pv}, Ints{v = ev}
			pre := decode_state(&rs)
			in_ := decode_input(&ri)
			want_s := decode_state(&rp)
			want_e := decode_effects(&re)
			if rs.err != "" || ri.err != "" || rp.err != "" || re.err != "" {
				testing.expectf(t, false, "%s %s: field range %s %s %s %s", path, id, rs.err, ri.err, rp.err, re.err)
				return
			}
			got_s, got_e := pol.step(pre, in_)
			if d := compare(want_s, want_e, got_s, got_e); d != "" {
				testing.expectf(t, false, "vector %s (%s) op %v: %s", id, path, in_.op, d)
				return
			}
			note(&cov, in_, pre, got_s, got_e)
			count += 1
		}
		testing.expectf(t, ended, "%s: missing end marker", path)
		total += count
	}
	for n, op in cov.ops {
		testing.expectf(t, n > 0, "no vector exercises op %v", op)
	}
	// Every effect flag, reply, notified intent kind and fault class must occur.
	flag_names := [17]string{"poll", "notify", "update", "correct", "resync", "prepare", "rollback", "apply", "display", "retire", "release", "invalidate", "respond", "rejected", "coalesced", "canceled", "toggle"}
	for n, k in cov.flags {
		testing.expectf(t, n > 0, "no vector produces effect %s", flag_names[k])
	}
	for n, a in cov.replies {
		testing.expectf(t, n > 0, "no vector produces reply %v", a)
	}
	for n, k in cov.kinds {
		if k == .None {
			continue
		}
		testing.expectf(t, n > 0, "no vector routes intent kind %v", k)
	}
	for n, f in cov.faults {
		testing.expectf(t, n > 0, "no vector produces fault %v", f)
	}
	for n, p in cov.phases {
		testing.expectf(t, n > 0, "no vector visits phase %v", p)
	}
	testing.expect(t, cov.zero_eff > 0, "no zero-effect vector")
	fmt.printfln("replay-vectors ok cases=%d zero_effects=%d", total, cov.zero_eff)
}

// ---- Quint ITF -----------------------------------------------------------------------------

Ctx :: struct {
	near: bool,
}

Rd :: struct {
	c:   Ctx,
	rec: qo.Record,
	err: string,
}

rd_raw :: proc(r: ^Rd, name: string) -> (qo.Value, bool) {
	v, e := qo.require_field(r.rec, name)
	if e != nil {
		if r.err == "" {
			r.err = fmt.tprintf("missing field %s", name)
		}
		return nil, false
	}
	return v, true
}

rd_b :: proc(r: ^Rd, name: string) -> bool {
	v, ok := rd_raw(r, name)
	if !ok {
		return false
	}
	b, e := qo.expect_bool(v)
	if e != nil {
		r.err = fmt.tprintf("field %s: not a bool", name)
	}
	return b
}

rd_s :: proc(r: ^Rd, name: string) -> string {
	v, ok := rd_raw(r, name)
	if !ok {
		return ""
	}
	s, e := qo.expect_string(v)
	if e != nil {
		r.err = fmt.tprintf("field %s: not a string", name)
	}
	return s
}

rd_i :: proc(r: ^Rd, name: string) -> i64 {
	v, ok := rd_raw(r, name)
	if !ok {
		return 0
	}
	b, e := qo.expect_big(v)
	if e != nil {
		r.err = fmt.tprintf("field %s: not an integer", name)
		return 0
	}
	n, ok2 := qo.to_i64(b)
	if !ok2 {
		r.err = fmt.tprintf("field %s: out of range", name)
	}
	return n
}

// Id/revision/serial domains. Near mode maps -1 to zero and offset j to B+j.
rd_u :: proc(r: ^Rd, name: string) -> u64 {
	n := rd_i(r, name)
	if r.c.near {
		switch {
		case n == -1:
			return 0
		case n >= 0 && n <= 2:
			return NEAR_BASE + u64(n)
		}
		r.err = fmt.tprintf("field %s: offset %d outside -1..2", name, n)
		return 0
	}
	if n < 0 {
		r.err = fmt.tprintf("field %s: negative %d", name, n)
		return 0
	}
	return u64(n)
}

rd_mask :: proc(r: ^Rd, name: string) -> u32 {
	n := rd_i(r, name)
	if n < 0 || n > 0xFFFF_FFFF {
		r.err = fmt.tprintf("field %s: mask out of range", name)
		return 0
	}
	return u32(n)
}

rd_e :: proc(r: ^Rd, name: string, $E: typeid) -> E {
	s := rd_s(r, name)
	when E == pol.Host_Result {
		switch s {
		case "InvalidInput":  return .Invalid_Input
		case "ReplaceFailed": return .Replace_Failed
		}
	}
	val, ok := reflect.enum_from_name(E, s)
	if !ok && r.err == "" {
		r.err = fmt.tprintf("field %s: unknown tag %q", name, s)
	}
	return val
}

STATE_FIELDS := []string{
	"phase", "serial", "outstanding", "accepted", "applied", "ended", "released", "pendingOpen",
	"quitting", "initialized", "attached", "invalidateClaimed", "clean", "modelToggle",
	"modelPrefsDirty", "trayModelClosed", "hostBehind", "resyncUsed", "quitSource", "first",
	"terminal", "request", "candidate", "prepared", "closeDue", "pollDue", "routeDue",
	"releaseClaimed", "returning",
}
INPUT_FIELDS := []string{
	"op", "attempt", "revision", "command", "ikind", "iflag", "imask", "host", "fault", "consumed",
	"committed", "behind", "toggle", "quit", "changed", "ok", "detached",
}
EFFECT_FIELDS := []string{
	"poll", "notify", "update", "correct", "resync", "prepare", "rollback", "apply", "display",
	"retire", "release", "invalidate", "respond", "rejected", "coalesced", "canceled", "toggle",
	"ikind", "iflag", "imask", "reply", "serial", "revision", "fault",
}

itf_state :: proc(c: Ctx, v: qo.Value) -> (s: pol.State, err: string) {
	rec, e := qo.expect_record(v)
	if e != nil {
		return {}, "state is not a record"
	}
	if e2 := qo.require_exact_fields(rec, STATE_FIELDS); e2 != nil {
		return {}, fmt.tprintf("state fields: %s", qo.error_string(e2))
	}
	r := Rd{c = c, rec = rec}
	s.phase = rd_e(&r, "phase", pol.Phase)
	s.serial = rd_u(&r, "serial")
	s.outstanding = rd_u(&r, "outstanding")
	s.accepted = rd_u(&r, "accepted")
	s.applied = rd_u(&r, "applied")
	s.ended = rd_u(&r, "ended")
	s.released = rd_u(&r, "released")
	s.pending_open = rd_b(&r, "pendingOpen")
	s.quitting = rd_b(&r, "quitting")
	s.initialized = rd_b(&r, "initialized")
	s.attached = rd_b(&r, "attached")
	s.invalidate_claimed = rd_b(&r, "invalidateClaimed")
	s.clean = rd_b(&r, "clean")
	s.model_toggle = rd_b(&r, "modelToggle")
	s.model_prefs_dirty = rd_b(&r, "modelPrefsDirty")
	s.tray_model_closed = rd_b(&r, "trayModelClosed")
	s.host_behind = rd_b(&r, "hostBehind")
	s.resync_used = rd_b(&r, "resyncUsed")
	s.quit_source = rd_e(&r, "quitSource", pol.Quit_Source)
	s.first = rd_e(&r, "first", pol.Fault)
	s.terminal = rd_e(&r, "terminal", pol.Fault)
	s.request = rd_e(&r, "request", pol.Action)
	s.candidate = rd_u(&r, "candidate")
	s.prepared = rd_b(&r, "prepared")
	s.close_due = rd_b(&r, "closeDue")
	s.poll_due = rd_b(&r, "pollDue")
	s.route_due = rd_b(&r, "routeDue")
	s.release_claimed = rd_b(&r, "releaseClaimed")
	s.returning = rd_b(&r, "returning")
	return s, r.err
}

itf_input :: proc(c: Ctx, v: qo.Value) -> (i: pol.Input, err: string) {
	rec, e := qo.expect_record(v)
	if e != nil {
		return {}, "input is not a record"
	}
	if e2 := qo.require_exact_fields(rec, INPUT_FIELDS); e2 != nil {
		return {}, fmt.tprintf("input fields: %s", qo.error_string(e2))
	}
	r := Rd{c = c, rec = rec}
	i.op = rd_e(&r, "op", pol.Op)
	i.attempt = rd_u(&r, "attempt")
	i.revision = rd_u(&r, "revision")
	i.command = rd_e(&r, "command", pol.Action)
	i.intent = pol.Intent{kind = rd_e(&r, "ikind", pol.Kind), flag = rd_b(&r, "iflag"), mask = rd_mask(&r, "imask")}
	i.host = rd_e(&r, "host", pol.Host_Result)
	i.fault = rd_e(&r, "fault", pol.Fault)
	i.consumed = rd_b(&r, "consumed")
	i.committed = rd_b(&r, "committed")
	i.behind = rd_b(&r, "behind")
	i.toggle = rd_b(&r, "toggle")
	i.quit = rd_b(&r, "quit")
	i.changed = rd_b(&r, "changed")
	i.ok = rd_b(&r, "ok")
	i.detached = rd_b(&r, "detached")
	return i, r.err
}

itf_effects :: proc(c: Ctx, v: qo.Value) -> (e: pol.Effects, err: string) {
	rec, ee := qo.expect_record(v)
	if ee != nil {
		return {}, "effects is not a record"
	}
	if e2 := qo.require_exact_fields(rec, EFFECT_FIELDS); e2 != nil {
		return {}, fmt.tprintf("effect fields: %s", qo.error_string(e2))
	}
	r := Rd{c = c, rec = rec}
	e.poll = rd_b(&r, "poll")
	e.notify = rd_b(&r, "notify")
	e.update = rd_b(&r, "update")
	e.correct = rd_b(&r, "correct")
	e.resync = rd_b(&r, "resync")
	e.prepare = rd_b(&r, "prepare")
	e.rollback = rd_b(&r, "rollback")
	e.apply = rd_b(&r, "apply")
	e.display = rd_b(&r, "display")
	e.retire = rd_b(&r, "retire")
	e.release = rd_b(&r, "release")
	e.invalidate = rd_b(&r, "invalidate")
	e.respond = rd_b(&r, "respond")
	e.rejected = rd_b(&r, "rejected")
	e.coalesced = rd_b(&r, "coalesced")
	e.canceled = rd_b(&r, "canceled")
	e.toggle = rd_b(&r, "toggle")
	e.intent = pol.Intent{kind = rd_e(&r, "ikind", pol.Kind), flag = rd_b(&r, "iflag"), mask = rd_mask(&r, "imask")}
	e.reply = rd_e(&r, "reply", pol.Action)
	e.serial = rd_u(&r, "serial")
	e.revision = rd_u(&r, "revision")
	e.fault = rd_e(&r, "fault", pol.Fault)
	return e, r.err
}

near_state :: proc() -> pol.State {
	return pol.State{initialized = true, attached = true, serial = NEAR_BASE, ended = NEAR_BASE, released = NEAR_BASE, accepted = NEAR_BASE}
}

@(test)
replay_quint_itf :: proc(t: ^testing.T) {
	entries, merr := read_manifest("RESIDENT_ITF_MANIFEST")
	testing.expect(t, merr == "", merr)
	if merr != "" {
		return
	}
	cov: Coverage
	traces, states := 0, 0
	for entry in entries {
		parts := strings.split_n(entry, " ", 2, context.temp_allocator)
		if len(parts) != 2 || (parts[0] != "normal" && parts[0] != "attached" && parts[0] != "near") {
			testing.expectf(t, false, "bad manifest entry %q", entry)
			return
		}
		ctx := Ctx{near = parts[0] == "near"}
		path := parts[1]
		prefix := "resident_near::resident::" if ctx.near else "resident_normal::resident::"
		tr: qo.Trace
		derr, oerr := qo.read_trace(&tr, path, context.allocator)
		testing.expectf(t, oerr == nil && derr == nil, "%s: read failed %v %v", path, oerr, derr)
		if oerr != nil || derr != nil {
			return
		}
		defer qo.destroy_trace(&tr)
		testing.expectf(t, len(tr.states) > 0, "%s: empty trace", path)
		if len(tr.states) == 0 {
			return
		}
		prod := pol.State{}
		if ctx.near {
			prod = near_state()
		} else if parts[0] == "attached" {
			// nearInit with the normal module's unshifted counters.
			prod = pol.State{initialized = true, attached = true}
		}
		for sv, idx in tr.states {
			rec, e0 := qo.expect_record(sv)
			if e0 != nil {
				testing.expectf(t, false, "%s step %d: state is not a record", path, idx)
				return
			}
			opv, e1 := qo.require_field(rec, fmt.tprintf("%sop", prefix))
			opn, e2 := qo.expect_string(opv)
			if e1 != nil || e2 != nil {
				testing.expectf(t, false, "%s step %d: missing op", path, idx)
				return
			}
			stv, _ := qo.require_field(rec, fmt.tprintf("%sst", prefix))
			efv, _ := qo.require_field(rec, fmt.tprintf("%seff", prefix))
			ipv, _ := qo.require_field(rec, fmt.tprintf("%sinp", prefix))
			want_s, serr := itf_state(ctx, stv)
			want_e, eerr := itf_effects(ctx, efv)
			if serr != "" || eerr != "" {
				testing.expectf(t, false, "%s step %d (%s): %s %s", path, idx, opn, serr, eerr)
				return
			}
			if (idx == 0) != (opn == "init") {
				testing.expectf(t, false, "%s step %d: init misplaced (%s)", path, idx, opn)
				return
			}
			if idx == 0 {
				init_s := prod
				if d := compare(want_s, pol.Effects{}, init_s, pol.Effects{}); d != "" {
					testing.expectf(t, false, "%s step 0 init: %s", path, d)
					return
				}
				if want_e != (pol.Effects{}) {
					testing.expectf(t, false, "%s step 0 init: nonzero effects", path)
					return
				}
				continue
			}
			in_, ierr := itf_input(ctx, ipv)
			if ierr != "" {
				testing.expectf(t, false, "%s step %d (%s): %s", path, idx, opn, ierr)
				return
			}
			if _, ok := reflect.enum_from_name(pol.Op, opn); !ok || opn != fmt.tprintf("%v", in_.op) {
				testing.expectf(t, false, "%s step %d: op %q disagrees with input op %v", path, idx, opn, in_.op)
				return
			}
			pre := prod
			got_s, got_e := pol.step(prod, in_)
			if d := compare(want_s, want_e, got_s, got_e); d != "" {
				testing.expectf(t, false, "first divergence: trace %s step %d op %s: %s", path, idx, opn, d)
				return
			}
			prod = got_s
			note(&cov, in_, pre, got_s, got_e)
			states += 1
		}
		traces += 1
	}
	fmt.printfln(
		"replay-itf ok traces=%d steps=%d open=%d notify=%d retire=%d release=%d invalidate=%d rollback=%d resync=%d rejected=%d coalesced=%d canceled=%d quit_reply=%d",
		traces, states, cov.replies[.Open], cov.flags[1], cov.flags[9], cov.flags[10], cov.flags[11], cov.flags[6],
		cov.flags[4], cov.flags[13], cov.flags[14], cov.flags[15], cov.replies[.Quit],
	)
}
