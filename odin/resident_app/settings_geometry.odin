#+build darwin
package resident_app

// Settings input is only valid for the size that was last published. AppKit
// changes the view bounds before Gekko publishes new metrics, so every input
// path compares the two and revokes the submitted frame on the first mismatch.

import "core:math"
import win "gekko:window"

// Exact comparison is correct because Gekko builds metrics from these bounds.
// A non-finite live extent is always a mismatch.
settings_size_matches :: proc(published, live: [2]f64) -> bool {
	for extent, i in live {
		if math.is_nan(extent) || math.is_inf(extent) || extent != published[i] {
			return false
		}
	}
	return true
}

// The current bounds of the native view. Headless tests override them through
// the attempt, and a test window without a view keeps the published size.
settings_live_size :: proc(a: ^Attempt) -> (size: [2]f64, ok: bool) {
	when ODIN_TEST {
		if override, set := a.test_live_size.?; set {
			return override, true
		}
	}
	if a.win != nil {
		if view := win.native_view(a.win); view != nil {
			bounds := view->bounds()
			return {f64(bounds.size.width), f64(bounds.size.height)}, true
		}
	}
	when ODIN_TEST {
		return {a.settings_w, a.settings_h}, true
	} else {
		return {}, false
	}
}

settings_size_current :: proc(a: ^Attempt) -> bool {
	live, ok := settings_live_size(a)
	return ok && settings_size_matches({a.settings_w, a.settings_h}, live)
}

// Any Settings state that could still turn into host input.
settings_input_pending :: proc(a: ^Attempt) -> bool {
	return a.settings_visible || a.settings_candidate.sequence != 0 || a.ax_visible ||
	       a.mb.panel_key_count > 0 || a.usage_pressed != 0 || a.settings_pressed != .None
}

// Shared by publication (h_resize) and the live size mismatch. Recovery needs a
// newly submitted frame and nothing revoked here is replayed.
revoke_settings_input :: proc(a: ^Attempt) {
	a.tool_pressed = .None
	a.usage_pressed = 0
	a.settings_pressed = .None
	invalidate_settings_ax(a)
	a.settings_visible = false
	a.settings_candidate = {}
	a.settings_geometry += 1
	a.mb.panel_keys = {}
	a.mb.panel_key_count = 0
	a.mb.panel_overflow = false
}
