#+test
#+build darwin
package resident_app

import "core:testing"

// Refresh labels follow host policy, with legacy text when it is omitted.
// Expected strings are literals.

@(private = "file")
refresh_has_label :: proc(p: ^Settings_Panel, width, height: f64, want: string) -> bool {
	buf: [PANEL_MAX_LABELS][PANEL_MAX_TEXT]u8
	labels, n := settings_labels(p, width, height, &buf)
	for label in labels[:n] {
		if label.text == want {return true}
	}
	return false
}

@(private = "file")
refresh_expect :: proc(t: ^testing.T, p: ^Settings_Panel, at_default: bool, narrow, wide, hint: string) {
	testing.expect_value(t, general_enabled(p, GENERAL_REFRESH), !at_default)
	testing.expect_value(t, general_on(p, GENERAL_REFRESH), at_default)
	testing.expect(t, refresh_has_label(p, 960, 720, wide), wide)
	testing.expect(t, refresh_has_label(p, 960, 720, "Refresh (sec)"))
	testing.expect(t, refresh_has_label(p, 960, 720, hint), hint)
	testing.expect(t, refresh_has_label(p, 480, 450, narrow), narrow)
}

@(test)
refresh_contract_labels :: proc(t: ^testing.T) {
	for policy in ([?][3]u32{{60, 1, 3600}, {0, 0, 0}}) {
		p := Settings_Panel{active = true, refresh_secs = 60, refresh_default = policy[0], refresh_min = policy[1], refresh_max = policy[2]}
		refresh_expect(t, &p, true, "Default 60 s", "Refresh: default 60 s", "Enter 1 to 3,600 seconds.")
		for secs in ([?]u32{1, 30, 3600, 0}) {
			p.refresh_secs = secs
			refresh_expect(t, &p, false, "Reset to 60 s", "Reset refresh to 60 s", "Enter 1 to 3,600 seconds.")
		}
	}
	empty: Settings_Panel
	testing.expect(t, refresh_has_label(&empty, 960, 720, "Enter 1 to 3,600 seconds."))

	p := Settings_Panel{active = true, refresh_secs = 45, refresh_default = 45, refresh_min = 2, refresh_max = 1200}
	refresh_expect(t, &p, true, "Default 45 s", "Refresh: default 45 s", "Enter 2 to 1,200 seconds.")
	p.refresh_secs = 60
	refresh_expect(t, &p, false, "Reset to 45 s", "Reset refresh to 45 s", "Enter 2 to 1,200 seconds.")
}

@(test)
refresh_contract_policy_redraws :: proc(t: ^testing.T) {
	a: Settings_Panel
	b := a
	b.refresh_default = 45
	testing.expect(t, panel_changed(a, b))
	b = a
	b.refresh_min = 2
	testing.expect(t, panel_changed(a, b))
	b = a
	b.refresh_max = 1200
	testing.expect(t, panel_changed(a, b))
}
