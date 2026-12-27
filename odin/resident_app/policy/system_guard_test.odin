#+test
package policy

import "core:testing"

@(test)
system_guard_truth_table :: proc(t: ^testing.T) {
	base := State{initialized = true, attached = true, accepted = 1}
	testing.expect(t, system_correct_allowed(base))
	bad := [11]State{base, base, base, base, base, base, base, base, base, base, base}
	bad[0].initialized = false
	bad[1].attached = false
	bad[2].accepted = 0
	bad[3].candidate = 1
	bad[4].quitting = true
	bad[5].tray_model_closed = true
	bad[6].host_behind = true
	bad[7].model_prefs_dirty = true
	bad[8].terminal = .Publish
	bad[9].phase = .Done
	bad[10].candidate = MAX
	for s in bad {
		testing.expect(t, !system_correct_allowed(s))
	}
	for phase in ([8]Phase{.Idle, .Preparing, .Issued, .Live, .Closing, .Draining, .Retired, .Returned}) {
		s := base
		s.phase = phase
		testing.expect(t, system_correct_allowed(s))
	}
	base.first = .Publish
	testing.expect(t, system_correct_allowed(base))
}
