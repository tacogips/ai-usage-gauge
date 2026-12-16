#+build darwin
package resident_app

// Translation between tray_host reports and the scalar policy facts. Only tray_host owns
// the installation and the tray model; this file never touches either directly.

import pol "policy"
import th "../tray_host"
import tm "../tray_model"

#assert(len(tm.Intent_Kind) == len(pol.Kind))

@(private = "package")
tray_input :: proc(s: ^Snapshot, open: bool) -> tm.Input {
	in_ := s.tray
	in_.dashboard_open = open
	return in_
}

// Classification of a host report. Unexpected outcomes are fatal.
@(private = "package")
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

@(private = "file")
policy_kind :: proc(k: tm.Intent_Kind) -> pol.Kind {
	switch k {
	case .None:
		return .None
	case .OpenDashboard:
		return .OpenDashboard
	case .CloseDashboard:
		return .CloseDashboard
	case .Refresh:
		return .Refresh
	case .OpenSettings:
		return .OpenSettings
	case .ClearRefreshOverride:
		return .ClearRefreshOverride
	case .SetLaunchAtLogin:
		return .SetLaunchAtLogin
	case .SetShowCost:
		return .SetShowCost
	case .SetBudgetDisplay:
		return .SetBudgetDisplay
	case .SetPieMask:
		return .SetPieMask
	case .SetRatioMask:
		return .SetRatioMask
	case .Quit:
		return .Quit
	}
	return .None
}

@(private = "file")
tray_kind :: proc(k: pol.Kind) -> tm.Intent_Kind {
	switch k {
	case .None:
		return .None
	case .OpenDashboard:
		return .OpenDashboard
	case .CloseDashboard:
		return .CloseDashboard
	case .Refresh:
		return .Refresh
	case .OpenSettings:
		return .OpenSettings
	case .ClearRefreshOverride:
		return .ClearRefreshOverride
	case .SetLaunchAtLogin:
		return .SetLaunchAtLogin
	case .SetShowCost:
		return .SetShowCost
	case .SetBudgetDisplay:
		return .SetBudgetDisplay
	case .SetPieMask:
		return .SetPieMask
	case .SetRatioMask:
		return .SetRatioMask
	case .Quit:
		return .Quit
	}
	return .None
}

// Exhaustive by-name mapping: ordinals are never reinterpreted.
@(private = "package")
policy_intent :: proc(i: tm.Intent) -> pol.Intent {
	return pol.Intent{kind = policy_kind(i.kind), flag = i.flag, mask = i.mask}
}

@(private = "package")
tray_intent :: proc(i: pol.Intent) -> tm.Intent {
	return tm.Intent{kind = tray_kind(i.kind), flag = i.flag, mask = i.mask}
}

// Intents the application hands to the caller. Dashboard open/close and Quit are
// internal.
@(private = "package")
external_intent :: proc(k: pol.Kind) -> bool {
	switch k {
	case .Refresh, .OpenSettings, .ClearRefreshOverride, .SetLaunchAtLogin, .SetShowCost, .SetBudgetDisplay, .SetPieMask, .SetRatioMask:
		return true
	case .None, .OpenDashboard, .CloseDashboard, .Quit:
		return false
	}
	return false
}
