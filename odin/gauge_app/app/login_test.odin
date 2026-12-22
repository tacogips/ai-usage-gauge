#+test
#+build darwin
package main

// Fake-only launch-at-login tests: no SMAppService call is ever made. The
// production binding is exercised only through its ineligible (test
// executable) read path.

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import gauge ".."
import tm "../../tray_model"

LOGIN_TRACE :: #config(LOGIN_TRACE, "")

// Keeps the posix import used when LOGIN_TRACE is empty.
@(private = "file")
Trace_Mode :: posix.mode_t

LL :: gauge.Launch_Login

// Scripted native. `status` is consumed one entry per status call (the
// last repeats). `log` records the call order: E eligible, S status, M mutate.
Fake_Native :: struct {
	eligible:       bool,
	eligible_flip:  int, // eligible becomes false from this check number (1-based); 0 = never
	status:         [8]int,
	status_n:       int,
	status_calls:   int,
	mutate_ok:      bool,
	mutate_calls:   int,
	mutate_on:      bool,
	eligible_calls: int,
	log:            [32]u8,
	log_n:          int,
}

fn_note :: proc(f: ^Fake_Native, c: u8) {
	if f.log_n < len(f.log) { f.log[f.log_n] = c; f.log_n += 1 }
}
fn_log :: proc(f: ^Fake_Native) -> string { return string(f.log[:f.log_n]) }

fn_eligible :: proc(ctx: rawptr) -> bool {
	f := (^Fake_Native)(ctx)
	fn_note(f, 'E')
	f.eligible_calls += 1
	if f.eligible_flip > 0 && f.eligible_calls >= f.eligible_flip { return false }
	return f.eligible
}
fn_status :: proc(ctx: rawptr) -> int {
	f := (^Fake_Native)(ctx)
	fn_note(f, 'S')
	i := min(f.status_calls, f.status_n - 1)
	f.status_calls += 1
	return f.status[i]
}
fn_mutate :: proc(ctx: rawptr, on: bool) -> bool {
	f := (^Fake_Native)(ctx)
	fn_note(f, 'M')
	f.mutate_calls += 1
	f.mutate_on = on
	return f.mutate_ok
}

fake_native :: proc(f: ^Fake_Native) -> Login_Native {
	return Login_Native{ctx = f, eligible = fn_eligible, status = fn_status, mutate = fn_mutate}
}
script :: proc(f: ^Fake_Native, vals: ..int) {
	f.status_n = len(vals)
	for v, i in vals { f.status[i] = v }
}

// Adapter built over a fake native, the same shape launch_get/launch_set have.
na_get :: proc(ctx: rawptr) -> LL { return login_native_get(fake_native((^Fake_Native)(ctx))) }
na_set :: proc(ctx: rawptr, on: bool) -> LL { return login_native_set(fake_native((^Fake_Native)(ctx)), on) }
native_adapter :: proc(f: ^Fake_Native) -> gauge.Launch_Adapter {
	return gauge.Launch_Adapter{get = na_get, set = na_set, ctx = f}
}

@(test)
login_status_mapping_matches_header :: proc(t: ^testing.T) {
	testing.expect_value(t, login_map_status(0), LL.Off)
	testing.expect_value(t, login_map_status(1), LL.On)
	testing.expect_value(t, login_map_status(2), LL.Requires_Approval)
	testing.expect_value(t, login_map_status(3), LL.Unavailable) // NotFound
	testing.expect_value(t, login_map_status(4), LL.Unavailable)
	testing.expect_value(t, login_map_status(-1), LL.Unavailable)
	testing.expect_value(t, login_map_status(1 << 40), LL.Unavailable)
}

@(test)
login_ineligible_never_reads_status_or_writes :: proc(t: ^testing.T) {
	f := Fake_Native{eligible = false, mutate_ok = true}
	script(&f, 0)
	n := fake_native(&f)
	testing.expect_value(t, login_native_get(n), LL.Unavailable)
	testing.expect_value(t, login_native_set(n, true), LL.Unavailable)
	testing.expect_value(t, f.mutate_calls, 0)
	testing.expect_value(t, f.status_calls, 0)
	// Missing procs fail closed.
	testing.expect_value(t, login_native_get(Login_Native{}), LL.Unavailable)
	testing.expect_value(t, login_native_set(Login_Native{}, true), LL.Unavailable)
}

@(test)
login_native_write_only_for_valid_transitions :: proc(t: ^testing.T) {
	for raw in 0 ..= 4 {
		for on in ([2]bool{false, true}) {
			f := Fake_Native{eligible = true, mutate_ok = true}
			script(&f, raw, on ? 1 : 0)
			got := login_native_set(fake_native(&f), on)
			valid := (raw == 0 && on) || (raw == 1 && !on)
			testing.expect_value(t, f.mutate_calls, 1 if valid else 0)
			if valid {
				testing.expect_value(t, fn_log(&f), "ESMS")
				testing.expect_value(t, got, LL.On if on else LL.Off)
				testing.expect_value(t, f.mutate_on, on)
			} else {
				testing.expect_value(t, fn_log(&f), "ES")
				testing.expect_value(t, got, LL.Unavailable)
			}
		}
	}
}

@(test)
login_mutation_false_is_failure_even_with_matching_readback :: proc(t: ^testing.T) {
	// False return (with or without an NSError the binding folds both to
	// false) while status afterwards already equals the request.
	f := Fake_Native{eligible = true, mutate_ok = false}
	script(&f, 0, 1)
	testing.expect_value(t, login_native_set(fake_native(&f), true), LL.Unavailable)
	testing.expect_value(t, fn_log(&f), "ESMS") // status still read after the attempt
	// Through the adapter: unavailable, never confirmed.
	g := Fake_Native{eligible = true, mutate_ok = false}
	script(&g, 0, 0, 1, 1)
	out := login_request(native_adapter(&g), false, true)
	testing.expect_value(t, out.kind, Login_Outcome_Kind.Unavailable)
	testing.expect_value(t, g.mutate_calls, 1)
}

@(test)
login_status_changed_before_mutation_stops_write :: proc(t: ^testing.T) {
	// get sees Off; by the time set rechecks, an external change made it On.
	f := Fake_Native{eligible = true, mutate_ok = true}
	script(&f, 0, 1, 1)
	out := login_request(native_adapter(&f), false, true)
	testing.expect_value(t, out.kind, Login_Outcome_Kind.Unavailable)
	testing.expect_value(t, f.mutate_calls, 0)
	// Eligibility lost between read and write.
	g := Fake_Native{eligible = true, eligible_flip = 2, mutate_ok = true}
	script(&g, 0)
	out = login_request(native_adapter(&g), false, true)
	testing.expect_value(t, out.kind, Login_Outcome_Kind.Unavailable)
	testing.expect_value(t, g.mutate_calls, 0)
}

@(test)
login_readback_changes_and_opposite_results :: proc(t: ^testing.T) {
	// Registered, then an external change makes the readback Off.
	f := Fake_Native{eligible = true, mutate_ok = true}
	script(&f, 0, 0, 1, 0) // get, recheck, post-mutate, independent readback
	testing.expect_value(t, login_request(native_adapter(&f), false, true).kind, Login_Outcome_Kind.Unconfirmed)
	// Write reports On but the machine settles on Requires_Approval after opt-in: pending.
	g := Fake_Native{eligible = true, mutate_ok = true}
	script(&g, 0, 0, 2, 2)
	out := login_request(native_adapter(&g), false, true)
	testing.expect_value(t, out.kind, Login_Outcome_Kind.Pending)
	testing.expect_value(t, out.login, LL.Requires_Approval)
	// Opt-out that lands on Requires_Approval is never Pending/success.
	h := Fake_Native{eligible = true, mutate_ok = true}
	script(&h, 1, 1, 2, 2)
	testing.expect_value(t, login_request(native_adapter(&h), false, false).kind, Login_Outcome_Kind.Unconfirmed)
	// Opposite result: opt-in, OS ends Off.
	k := Fake_Native{eligible = true, mutate_ok = true}
	script(&k, 0, 0, 0, 0)
	testing.expect_value(t, login_request(native_adapter(&k), false, true).kind, Login_Outcome_Kind.Unconfirmed)
}

Counting :: struct {
	get_val:   LL,
	set_val:   LL,
	rb_val:    LL, // value get returns once sets > gate (a write was made)
	gate:      int,
	gets:      int,
	sets:      int,
	set_first: bool, // set was called before a get
}
c_get :: proc(ctx: rawptr) -> LL {
	c := (^Counting)(ctx)
	c.gets += 1
	if c.sets > c.gate { return c.rb_val }
	return c.get_val
}
c_set :: proc(ctx: rawptr, on: bool) -> LL {
	c := (^Counting)(ctx)
	if c.gets == 0 { c.set_first = true }
	c.sets += 1
	return c.set_val
}
c_adapter :: proc(c: ^Counting) -> gauge.Launch_Adapter {
	return gauge.Launch_Adapter{get = c_get, set = c_set, ctx = c}
}

@(test)
login_request_all_transitions_and_guards :: proc(t: ^testing.T) {
	for pre in LL {
		for on in ([2]bool{false, true}) {
			c := Counting{get_val = pre, set_val = LL.On if on else LL.Off}
			c.rb_val = c.set_val
			out := login_request(c_adapter(&c), false, on)
			writes := (pre == .Off && on) || (pre == .On && !on)
			testing.expect_value(t, c.sets, 1 if writes else 0)
			testing.expect_value(t, out.writes, c.sets)
			testing.expect(t, !c.set_first)
			switch {
			case writes:
				testing.expect_value(t, out.kind, Login_Outcome_Kind.Confirmed)
			case pre == .Requires_Approval:
				testing.expect_value(t, out.kind, Login_Outcome_Kind.Pending)
			case pre == .Unavailable:
				testing.expect_value(t, out.kind, Login_Outcome_Kind.Unavailable)
			case:
				testing.expect_value(t, out.kind, Login_Outcome_Kind.Confirmed) // already there
				testing.expect_value(t, out.login, pre)
			}
		}
	}
	// Guards: missing callbacks and a stopping state never touch the OS.
	c := Counting{get_val = .Off, set_val = .On, rb_val = .On}
	a := c_adapter(&c)
	testing.expect_value(t, login_request(a, true, true).kind, Login_Outcome_Kind.Unavailable)
	testing.expect_value(t, c.gets + c.sets, 0)
	a.set = nil
	testing.expect_value(t, login_request(a, false, true).kind, Login_Outcome_Kind.Unavailable)
	a = c_adapter(&c)
	a.get = nil
	testing.expect_value(t, login_request(a, false, true).kind, Login_Outcome_Kind.Unavailable)
	testing.expect_value(t, c.gets + c.sets, 0)
	testing.expect_value(t, login_observe_adapter(a), LL.Unavailable)
}

@(test)
login_observation_never_writes :: proc(t: ^testing.T) {
	for v in LL {
		c := Counting{get_val = v}
		testing.expect_value(t, login_observe_adapter(c_adapter(&c)), v)
		testing.expect_value(t, c.sets, 0)
	}
}

@(test)
login_production_read_is_unavailable_in_test_executable :: proc(t: ^testing.T) {
	// The test binary is neither the bundled app nor its executable, so
	// the production gate fails closed before any service is resolved.
	testing.expect_value(t, launch_get(nil), LL.Unavailable)
}

@(test)
login_open_settings_seeds_from_adapter_without_writes :: proc(t: ^testing.T) {
	cnt := Counting{get_val = .On}
	c := make_ctx(t)
	c.launch = c_adapter(&cnt)
	defer free_ctx(c)
	c.state.settings.show_cost = false // an unrelated setting must survive
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	testing.expect_value(t, c.state.settings.login, LL.On)
	testing.expect(t, !c.state.settings.show_cost)
	testing.expect_value(t, cnt.sets, 0)
	// External change while Settings was closed is observed on reopen.
	cnt.get_val = .Requires_Approval
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	testing.expect_value(t, c.state.settings.login, LL.Requires_Approval)
	cnt.get_val = .Off
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	testing.expect_value(t, c.state.settings.login, LL.Off)
	testing.expect_value(t, cnt.sets, 0)
	// Missing getter: honestly unavailable, still no write.
	c.launch = {}
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	testing.expect_value(t, c.state.settings.login, LL.Unavailable)
}

@(test)
login_intent_stale_display_resolves_to_fresh_status :: proc(t: ^testing.T) {
	// Display says Off but the OS is already On: opt-in is an observation.
	cnt := Counting{get_val = .On, set_val = .On, rb_val = .On}
	c := make_ctx(t)
	c.launch = c_adapter(&cnt)
	defer free_ctx(c)
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, c.state.settings.login, LL.On)
	testing.expect_value(t, cnt.sets, 0)
	// Repeated request stays a no-op.
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, cnt.sets, 0)
}

@(test)
login_intent_approval_is_pending_and_blocks_writes :: proc(t: ^testing.T) {
	cnt := Counting{get_val = .Off, set_val = .Requires_Approval, rb_val = .Requires_Approval}
	c := make_ctx(t)
	c.launch = c_adapter(&cnt)
	defer free_ctx(c)
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, c.state.settings.login, LL.Requires_Approval)
	testing.expect(t, strings.contains(ctx_feedback(c), "approval"))
	testing.expect_value(t, cnt.sets, 1)
	// While pending, further requests in either direction do not write.
	cnt.get_val = .Requires_Approval
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = false})
	testing.expect_value(t, cnt.sets, 1)
	// Approval granted externally: reopen observes On, opt-out writes once.
	cnt.gate = cnt.sets
	cnt.get_val = .On
	cnt.rb_val = .Off
	cnt.set_val = .Off
	apply_intent(c, tm.Intent{kind = .OpenSettings})
	testing.expect_value(t, c.state.settings.login, LL.On)
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = false})
	testing.expect_value(t, c.state.settings.login, LL.Off)
	testing.expect_value(t, cnt.sets, 2)
}

@(test)
login_intent_failure_keeps_prior_setting_and_reports :: proc(t: ^testing.T) {
	// Failure despite matching readback: set says Unavailable, get says On.
	cnt := Counting{get_val = .Off, set_val = .Unavailable, rb_val = .On}
	c := make_ctx(t)
	c.launch = c_adapter(&cnt)
	defer free_ctx(c)
	c.state.settings.login = .Off
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, c.state.settings.login, LL.Off)
	testing.expect(t, c.feedback_len > 0)
	// Opposite result.
	cnt = Counting{get_val = .Off, set_val = .Off, rb_val = .Off}
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, c.state.settings.login, LL.Off)
	testing.expect(t, strings.contains(ctx_feedback(c), "could not be confirmed"))
	// Stopping state: no OS access at all.
	cnt = Counting{get_val = .Off, set_val = .On, rb_val = .On}
	c.state.stopping = true
	apply_intent(c, tm.Intent{kind = .SetLaunchAtLogin, flag = true})
	testing.expect_value(t, cnt.gets + cnt.sets, 0)
	testing.expect_value(t, c.state.settings.login, LL.Off)
}

// Every pre/flag/set/readback combination, optionally written as a trace
// the Quint model replays (tests/login/verify.py passes -define:LOGIN_TRACE).
@(test)
login_decision_trace_for_model :: proc(t: ^testing.T) {
	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	for pre in LL {
		for on in ([2]bool{false, true}) {
			for got in LL {
				for rb in LL {
					c := Counting{get_val = pre, set_val = got, rb_val = rb}
					out := login_request(c_adapter(&c), false, on)
					testing.expect_value(t, c.set_first, false)
					fmt.sbprintf(&sb, "%v %v %v %v %v %v %d\n", pre, on, got, rb, out.kind, out.login if (out.kind == .Confirmed || out.kind == .Pending) else LL.Unavailable, out.writes)
				}
			}
		}
	}
	when LOGIN_TRACE != "" {
		path := strings.clone_to_cstring(LOGIN_TRACE, context.temp_allocator)
		fd := posix.open(path, {.WRONLY, .CREAT, .TRUNC}, posix.mode_t{.IRUSR, .IWUSR})
		testing.expect(t, fd >= 0)
		if fd >= 0 {
			text := strings.to_string(sb)
			testing.expect_value(t, posix.write(fd, raw_data(text), uint(len(text))), len(text))
			posix.close(fd)
		}
	}
}

// sm_real must fail closed on a path that cannot fit PATH_MAX with its
// terminator instead of resolving a truncated prefix.
@(test)
login_real_path_rejects_paths_that_do_not_fit :: proc(t: ^testing.T) {
	out: [posix.PATH_MAX]u8
	testing.expect_value(t, sm_real("/", out[:]), "/")
	// "/" repeated resolves to "/": the (PATH_MAX-1)-byte prefix is a valid
	// path, so silent truncation of PATH_MAX bytes would wrongly succeed.
	slashes: [posix.PATH_MAX]u8
	for i in 0 ..< len(slashes) { slashes[i] = '/' }
	testing.expect_value(t, sm_real(string(slashes[:len(slashes)-1]), out[:]), "/")
	testing.expect_value(t, sm_real(string(slashes[:]), out[:]), "") // exactly PATH_MAX bytes: fail closed
	long: [posix.PATH_MAX]u8
	for i in 0 ..< len(long) { long[i] = 'a' }
	long[0] = '/'
	testing.expect_value(t, sm_real(string(long[:]), out[:]), "") // exactly PATH_MAX bytes
	testing.expect_value(t, sm_real(string(long[:len(long)-1]), out[:]), "") // fits, but does not exist
	small: [16]u8
	testing.expect_value(t, sm_real("/", small[:]), "") // output buffer too small for realpath
}

// set reports On but the independent readback is Off: unconfirmed, and the
// outcome carries the readback.
@(test)
login_adapter_readback_mismatch_is_unconfirmed_with_readback :: proc(t: ^testing.T) {
	f := Fake_Launch{get_value = .Off, set_value = .On}
	out := login_request(gauge.Launch_Adapter{get = fake_launch_get, set = fake_launch_set, ctx = &f}, false, true)
	testing.expect_value(t, out.kind, Login_Outcome_Kind.Unconfirmed)
	testing.expect_value(t, out.login, gauge.Launch_Login.Off)
	testing.expect_value(t, f.set_calls, 1)
}
