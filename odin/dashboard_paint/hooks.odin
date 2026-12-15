#+build darwin
package dashboard_paint

// Test-only observation. Everything here exists only when
// -define:DASHBOARD_PAINT_TEST_HOOKS=true (together with
// -define:SCENE_PAINT_TEST_HOOKS=true for observe_gp). Ordinary builds, the
// consumer and the smoke executables have no such declarations.


@(private)
DASHBOARD_PAINT_TEST_HOOKS :: #config(DASHBOARD_PAINT_TEST_HOOKS, false)

// Mirrors the define Gekko itself reads; gp.observe exists only when it is true.
@(private)
GEKKO_HOOKS :: #config(SCENE_PAINT_TEST_HOOKS, false)

when DASHBOARD_PAINT_TEST_HOOKS {
	Observation :: struct {
		live, attached, bound, matches, scratch_zero: bool,
		mode:                                         Mode,
		max_quads, max_labels:                        int,
		sequence:                                     u64,
		width, height, scale:                         i64,
	}
}
