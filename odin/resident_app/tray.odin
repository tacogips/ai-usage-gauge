#+build darwin
package resident_app

// Translation between tray_host reports and the scalar policy facts. Only tray_host owns
// the installation and the tray model; this file never touches either directly.

import pol "policy"
import th "../tray_host"
import thp "../tray_host/portable"
import tm "../tray_model"

// tray_host.Storage lays its private portable Core at offset 0
// (Host.storage[0] is Impl.core, asserted in tray_host/host.odin),
// so the test seam below may read the live model through the
// portable core without any edit to odin/tray_host (Pass-3 B1).
#assert(size_of(th.Host) >= size_of(thp.Core))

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
	return pol.Intent{kind = policy_kind(i.kind), flag = i.flag, mask = i.mask, deferred_display = i.deferred_display, origin_mask = i.origin_mask, origin_cost_only = i.origin_cost_only, chart_bit = i.chart_bit}
}

@(private = "package")
tray_intent :: proc(i: pol.Intent) -> tm.Intent {
	return tm.Intent{kind = tray_kind(i.kind), flag = i.flag, mask = i.mask, deferred_display = i.deferred_display, origin_mask = i.origin_mask, origin_cost_only = i.origin_cost_only, chart_bit = i.chart_bit}
}

when ODIN_TEST {
	// Public-in-test read-only observation of the LIVE tray host
	// model (gauge_app G2): title, tooltip and the budget_summary
	// menu label copied out, plus an FNV-1a checksum of the live
	// strip pixel buffers (the budget ring). Never inferred from
	// the offered snapshot; production builds lack this seam.
	Tray_Test_View :: struct {
		ok:              bool,
		summary_found:   bool,
		dashboard_found: bool,
		generation:      u64,
		title:           [64]u8,
		title_len:       int,
		title_copied:    int,
		summary:         [128]u8,
		summary_len:     int,
		summary_copied:  int,
		dashboard:       [64]u8,
		dashboard_len:   int,
		dashboard_copied: int,
		tooltip:         [512]u8,
		tooltip_len:     int,
		tooltip_copied:  int,
		strip_bytes:     int,
		strip_checksum:  u64,
	}

	test_tray_view :: proc() -> Tray_Test_View {
		out: Tray_Test_View
		sc := test_scope
		if sc == nil || sc.host == nil { return out }
		// Live portable core at Host offset 0 (see #assert above);
		// refuse unless initialized and attached, exactly the
		// guard tray_host's own operations use (Pass-3 B1).
		core := (^thp.Core)(sc.host)
		if core.marker != thp.MARKER || !core.attached { return out }
		v, verr := tm.view(&core.model)
		if verr != .None { return out }
		out.ok = true
		out.generation = v.generation
		copy_text :: proc(dst: []u8, src: string) -> int {
			n := min(len(src), len(dst))
			copy(dst[:], src[:n])
			return n
		}
		out.title_len = len(v.title)
		out.title_copied = copy_text(out.title[:], v.title)
		out.tooltip_len = len(v.tooltip)
		out.tooltip_copied = copy_text(out.tooltip[:], v.tooltip)
		for e in v.entries {
			if e.id == "budget_summary" {
				out.summary_found = true
				out.summary_len = len(e.label)
				out.summary_copied = copy_text(out.summary[:], e.label)
			}
			if e.id == "open_dashboard" {
				out.dashboard_found = true
				out.dashboard_len = len(e.label)
				out.dashboard_copied = copy_text(out.dashboard[:], e.label)
			}
		}
		h: u64 = 0xcbf29ce484222325
		mix :: proc(h: u64, px: []u8) -> u64 {
			h := h
			for b in px { h = (h ~ u64(b)) * 0x100000001b3 }
			return h
		}
		h = mix(h, v.strip.px1)
		h = mix(h, v.strip.px2)
		out.strip_bytes = len(v.strip.px1) + len(v.strip.px2)
		out.strip_checksum = h
		return out
	}
}

// Intents the application hands to the caller. Dashboard open/close and Quit are
// internal.
@(private = "package")
external_intent :: proc(k: pol.Kind) -> bool {
	switch k {
	case .Refresh, .OpenSettings, .ClearRefreshOverride, .SetLaunchAtLogin, .SetShowCost, .SetBudgetDisplay, .SetPieMask, .SetRatioMask:
		return true
	case .None, .OpenDashboard, .Quit:
		return false
	}
	return false
}
