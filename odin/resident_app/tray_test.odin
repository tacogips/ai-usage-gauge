#+test
#+build darwin
package resident_app

// Table tests for the host-report translation and intent routing contract. The reports
// are synthesized scalars; they are not native polls.

import "core:testing"
import pol "policy"
import th "../tray_host"
import tm "../tray_model"

@(test)
host_class_table :: proc(t: ^testing.T) {
	r: th.Report
	r.outcome = .Ok
	testing.expect_value(t, host_class(r), pol.Host_Result.Ok)
	r.outcome = .Empty
	testing.expect_value(t, host_class(r), pol.Host_Result.Ok)
	for o in ([]th.Outcome{.Stale_Handle, .Stale_Revision, .Foreign_Instance, .Stale_Generation, .Unknown, .Disabled}) {
		r.outcome = o
		testing.expect_value(t, host_class(r), pol.Host_Result.Drop)
	}
	r.outcome = .Lost_Ownership
	testing.expect_value(t, host_class(r), pol.Host_Result.Lost)

	r = {}
	r.outcome = .Native_Error
	r.stage = .Replace
	r.phase = .Behind
	r.snapshot_valid = true
	testing.expect_value(t, host_class(r), pol.Host_Result.Replace_Failed)
	r.snapshot_valid = false
	testing.expect_value(t, host_class(r), pol.Host_Result.Fatal)
	r.stage = .Detach
	r.snapshot_valid = true
	testing.expect_value(t, host_class(r), pol.Host_Result.Fatal)

	r = {}
	r.outcome = .Model_Error
	r.stage = .Update
	r.tm_error = .InvalidInput
	testing.expect_value(t, host_class(r), pol.Host_Result.Invalid_Input)
	r.tm_error = .CapacityExceeded
	testing.expect_value(t, host_class(r), pol.Host_Result.Invalid_Input)
	r.tm_error = .Closed
	testing.expect_value(t, host_class(r), pol.Host_Result.Fatal)
	r.outcome = .Busy
	testing.expect_value(t, host_class(r), pol.Host_Result.Fatal)
}

@(test)
intent_round_trip :: proc(t: ^testing.T) {
	for k in tm.Intent_Kind {
		in_ := tm.Intent{kind = k, flag = true, mask = 0xFFFF_FFFF}
		testing.expect_value(t, tray_intent(policy_intent(in_)), in_)
	}
}

@(test)
external_intents_exclude_internal_ones :: proc(t: ^testing.T) {
	for k in pol.Kind {
		internal := k == .None || k == .OpenDashboard || k == .CloseDashboard || k == .Quit
		testing.expect_value(t, external_intent(k), !internal)
	}
}
