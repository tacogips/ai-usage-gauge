#+test
#+build darwin
package resident_app

import "core:testing"
import tm "../tray_model"
import ds "../dashboard_scene"

// The dashboard cards of the quota states: suppressed states show no number
// even when poisoned with fields, zero stays a number, a balance alone does not.
@(test)
limits_dashboard_states :: proc(t: ^testing.T) {
	poisoned := tm.Window{present = true, remaining = {true, 50}, used = {true, 50}}
	providers := [5]tm.Provider{
		{key = .Claude, status = .Unavailable, weekly = poisoned, five_hour = poisoned},
		{key = .Codex, status = .Unauthorized, weekly = poisoned},
		{key = .Gemini, status = .Ok, credits = {present = true, enabled = true, balance = {true, 12.75}}},
		{key = .Kiro, status = .Ok, credits = {present = true, enabled = true, used = {true, 28}}},
		{key = .Muse, status = .Stale, weekly = {present = true, remaining = {true, 0}, used = {true, 100}}},
	}
	s: Snapshot
	s.tray.response_present = true
	s.tray.providers = providers[:]
	out := ready_projection(&s, s.source.grouping)
	testing.expect_value(t, out.subscriptions.count, 5)
	want := [5]ds.Subscription{{0, -1, -1, true}, {1, -1, -1, true}, {2, -1, -1, false}, {3, 72, -1, false}, {4, 0, -1, true}}
	for item, i in want {testing.expect_value(t, out.subscriptions.items[i], item)}
}
