#+build darwin
package resident_app

// Translation between tray_host reports and the scalar policy facts. Only tray_host owns
// the installation and the tray model; this file never touches either directly.

import pol "policy"
import th "../tray_host"
import tm "../tray_model"

#assert(len(tm.Intent_Kind) == len(pol.Kind))

tray_input :: proc(s: ^Snapshot, open: bool) -> tm.Input {
	in_ := s.tray
	in_.dashboard_open = open
	return in_
}

// Classification of a host report. Unexpected outcomes are fatal.
host_class :: proc(r: th.Report) -> pol.Host_Result {
	#partial switch r.outcome {
	case .Ok, .Empty:
		return .Ok
	case .Stale_Handle, .Stale_Revision, .Foreign_Instance, .Stale_Generation, .Unknown, .Disabled:
		return .Drop
	case .Lost_Ownership:
		return .Lost
	case .Native_Error:
		if r.stage == .Replace && r.phase == .Behind && r.snapshot_valid {
			return .Replace_Failed
		}
		return .Fatal
	case .Model_Error:
		if r.stage == .Update && (r.tm_error == .InvalidInput || r.tm_error == .CapacityExceeded) {
			return .Invalid_Input
		}
		return .Fatal
	case:
		return .Fatal
	}
}

policy_intent :: proc(i: tm.Intent) -> pol.Intent {
	return pol.Intent{kind = pol.Kind(u8(i.kind)), flag = i.flag, mask = i.mask}
}

tray_intent :: proc(i: pol.Intent) -> tm.Intent {
	return tm.Intent{kind = tm.Intent_Kind(u8(i.kind)), flag = i.flag, mask = i.mask}
}

// Intents the application hands to the caller. Dashboard open/close and Quit are
// internal.
external_intent :: proc(k: pol.Kind) -> bool {
	switch k {
	case .Refresh, .OpenSettings, .ClearRefreshOverride, .SetLaunchAtLogin, .SetShowCost, .SetBudgetDisplay, .SetPieMask, .SetRatioMask:
		return true
	case .None, .OpenDashboard, .CloseDashboard, .Quit:
		return false
	}
	return false
}
