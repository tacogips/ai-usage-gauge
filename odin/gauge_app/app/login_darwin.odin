#+build darwin
package main

// Launch at login for the running, bundled Gauge app.
//
// The OS owns the login status. This file only observes it (startup and
// every Settings open) and, after an explicit Settings opt-in or opt-out,
// performs at most one synchronous write through ServiceManagement's
// SMAppService.mainAppService (macOS 13+). The decision logic below is
// independent of the native calls so tests drive it with a fake
// Login_Native and never touch a real login item.

import "base:intrinsics"
import "core:strings"
import "core:sys/posix"
import gauge ".."

// ---- Decision logic (pure; mirrored by tests/login/Login.lean and login.qnt)

// SMAppServiceStatus from SMAppService.h: NotRegistered 0, Enabled 1,
// RequiresApproval 2, NotFound 3. Anything else (and a failed read, -1)
// is unavailable.
login_map_status :: proc(raw: int) -> gauge.Launch_Login {
	switch raw {
	case 0: return .Off
	case 1: return .On
	case 2: return .Requires_Approval
	}
	return .Unavailable
}

Login_Plan :: enum u8 { Reject, Observe, Write }

// Only Off -> On and On -> Off may write. A matching target is a
// read-only observation. Requires_Approval and Unavailable never write.
login_plan :: proc(pre: gauge.Launch_Login, want_on: bool) -> Login_Plan {
	switch pre {
	case .Off:
		if want_on { return .Write }
		return .Observe
	case .On:
		if want_on { return .Observe }
		return .Write
	case .Requires_Approval, .Unavailable:
		return .Reject
	}
	return .Reject
}

Login_Outcome_Kind :: enum u8 {
	Unavailable, // no usable capability or rejected transition: keep prior setting
	Unconfirmed, // write result and readback disagree or are not the request
	Confirmed,   // independent readback equals the requested On/Off
	Pending,     // opted in, OS reports Requires_Approval: never success
}

Login_Outcome :: struct {
	kind:   Login_Outcome_Kind,
	login:  gauge.Launch_Login, // value to display; meaningful for Confirmed/Pending
	writes: int,                // OS write attempts made (0 or 1)
}

login_verdict :: proc(want_on: bool, set_result, readback: gauge.Launch_Login) -> Login_Outcome_Kind {
	if set_result == .Unavailable { return .Unavailable }
	if set_result != readback { return .Unconfirmed }
	want := gauge.Launch_Login.On if want_on else .Off
	if readback == want { return .Confirmed }
	if want_on && readback == .Requires_Approval { return .Pending }
	return .Unconfirmed
}

// The typed SetLaunchAtLogin decision. Both callbacks are required and a
// stopping state never writes. The prior status is read fresh, never
// taken from cached display.
login_request :: proc(a: gauge.Launch_Adapter, stopping, want_on: bool) -> Login_Outcome {
	if a.get == nil || a.set == nil || stopping { return {kind = .Unavailable} }
	pre := a.get(a.ctx)
	switch login_plan(pre, want_on) {
	case .Reject:
		if pre == .Requires_Approval { return {kind = .Pending, login = .Requires_Approval} }
		return {kind = .Unavailable}
	case .Observe:
		return {kind = .Confirmed, login = pre}
	case .Write:
		got := a.set(a.ctx, want_on)
		rb := a.get(a.ctx)
		kind := login_verdict(want_on, got, rb)
		return {kind = kind, login = rb, writes = 1}
	}
	return {kind = .Unavailable}
}

// Startup / Settings-open observation. A missing getter is Unavailable.
// Never calls set.
login_observe_adapter :: proc(a: gauge.Launch_Adapter) -> gauge.Launch_Login {
	if a.get == nil { return .Unavailable }
	return a.get(a.ctx)
}

// ---- Fakeable native boundary

Login_Native :: struct {
	ctx:      rawptr,
	eligible: proc(ctx: rawptr) -> bool,         // gate: macOS 13+, bundled interactive Gauge app
	status:   proc(ctx: rawptr) -> int,          // raw SMAppServiceStatus, -1 on failure
	mutate:   proc(ctx: rawptr, on: bool) -> bool, // true only for a YES return with no NSError
}

login_native_get :: proc(n: Login_Native) -> gauge.Launch_Login {
	if n.eligible == nil || n.status == nil || !n.eligible(n.ctx) { return .Unavailable }
	return login_map_status(n.status(n.ctx))
}

// One guarded write. Eligibility and status are rechecked immediately
// before mutation. Status is read after an attempt even on failure, but a
// failed attempt always yields Unavailable so a coincident external change
// can never turn it into success.
login_native_set :: proc(n: Login_Native, on: bool) -> gauge.Launch_Login {
	if n.eligible == nil || n.status == nil || n.mutate == nil { return .Unavailable }
	if !n.eligible(n.ctx) { return .Unavailable }
	if login_plan(login_map_status(n.status(n.ctx)), on) != .Write { return .Unavailable }
	ok := n.mutate(n.ctx, on)
	post := login_map_status(n.status(n.ctx))
	if !ok { return .Unavailable }
	return post
}

// ---- Production binding (ServiceManagement via the Objective-C runtime)

foreign import objc {"system:objc", "system:ServiceManagement.framework"}
foreign import system_lib "system:System"

@(default_calling_convention = "c")
foreign objc {
	objc_autoreleasePoolPush :: proc() -> rawptr ---
	objc_autoreleasePoolPop :: proc(pool: rawptr) ---
}

@(default_calling_convention = "c")
foreign system_lib {
	_NSGetExecutablePath :: proc(buf: [^]u8, size: ^u32) -> i32 ---
}

@(objc_class = "NSObject")
Sm_Object :: struct { using _: intrinsics.objc_object }

@(objc_class = "SMAppService")
Sm_Service :: struct { using _: intrinsics.objc_object }

@(objc_class = "NSBundle")
Sm_Bundle :: struct { using _: intrinsics.objc_object }

LOGIN_BUNDLE_IDS :: [2]string{"com.tacogips.ai-usage-gauge.odin.dev", "com.tacogips.ai-usage-gauge"}

login_native_darwin :: proc() -> Login_Native {
	return Login_Native{eligible = sm_eligible, status = sm_status, mutate = sm_mutate}
}

launch_get_native :: proc() -> gauge.Launch_Login { return login_native_get(login_native_darwin()) }
launch_set_native :: proc(on: bool) -> gauge.Launch_Login { return login_native_set(login_native_darwin(), on) }

@(private = "file")
sm_cstr :: proc(s: ^Sm_Object) -> string {
	if s == nil { return "" }
	c := intrinsics.objc_send(cstring, s, "UTF8String")
	return string(c) if c != nil else ""
}

@(private = "package")
sm_real :: proc(p: string, buf: []u8) -> string {
	tmp: [posix.PATH_MAX]u8
	// A path that cannot fit with its terminator fails closed; truncating it
	// could resolve to a different file.
	if len(p) >= len(tmp) || len(buf) < posix.PATH_MAX { return "" }
	n := len(p)
	copy(tmp[:n], p[:n])
	tmp[n] = 0
	r := posix.realpath(cstring(raw_data(tmp[:])), raw_data(buf))
	if r == nil { return "" }
	return string(r)
}

// Interactive Gauge app only: the main bundle has the expected identity,
// is an .app, and the running executable is the bundle executable.
// Fails closed on any missing piece. CLI, unbundled, headless and test
// executables never match.
@(private = "file")
sm_eligible :: proc(_: rawptr) -> bool {
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	if intrinsics.objc_find_class("SMAppService") == nil { return false } // macOS < 13
	bundle := intrinsics.objc_send(^Sm_Bundle, Sm_Bundle, "mainBundle")
	if bundle == nil { return false }
	id := sm_cstr(intrinsics.objc_send(^Sm_Object, bundle, "bundleIdentifier"))
	known := false
	for want in LOGIN_BUNDLE_IDS { if id == want { known = true } }
	if !known { return false }
	if !strings.has_suffix(sm_cstr(intrinsics.objc_send(^Sm_Object, bundle, "bundlePath")), ".app") { return false }
	exe := sm_cstr(intrinsics.objc_send(^Sm_Object, bundle, "executablePath"))
	if exe == "" { return false }
	path: [4096]u8
	size := u32(len(path))
	if _NSGetExecutablePath(raw_data(path[:]), &size) != 0 { return false }
	run := string(cstring(raw_data(path[:])))
	a, b: [posix.PATH_MAX]u8
	real_run, real_exe := sm_real(run, a[:]), sm_real(exe, b[:])
	return real_run != "" && real_run == real_exe
}

// Returns the service (autoreleased; valid until the caller's pool pops) or nil.
@(private = "file")
sm_service :: proc() -> ^Sm_Service {
	if intrinsics.objc_find_class("SMAppService") == nil { return nil }
	svc := intrinsics.objc_send(^Sm_Service, Sm_Service, "mainAppService")
	if svc == nil { return nil }
	if !intrinsics.objc_send(bool, svc, "respondsToSelector:", intrinsics.objc_find_selector("status")) { return nil }
	if !intrinsics.objc_send(bool, svc, "respondsToSelector:", intrinsics.objc_find_selector("registerAndReturnError:")) { return nil }
	if !intrinsics.objc_send(bool, svc, "respondsToSelector:", intrinsics.objc_find_selector("unregisterAndReturnError:")) { return nil }
	return svc
}

@(private = "file")
sm_status :: proc(_: rawptr) -> int {
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	svc := sm_service()
	if svc == nil { return -1 }
	return intrinsics.objc_send(int, svc, "status")
}

@(private = "file")
sm_mutate :: proc(_: rawptr, on: bool) -> bool {
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)
	svc := sm_service()
	if svc == nil { return false }
	err: ^Sm_Object = nil
	ok: bool
	if on {
		ok = intrinsics.objc_send(bool, svc, "registerAndReturnError:", &err)
	} else {
		ok = intrinsics.objc_send(bool, svc, "unregisterAndReturnError:", &err)
	}
	return ok && err == nil
}
