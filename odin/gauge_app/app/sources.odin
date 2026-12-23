#+build darwin
package main

// Settings -> Budget & sources -> Change Sources... for automatic sessions.
// The dialog runs synchronously from app_next while the worker is idle, on
// the held session, so no refresh can start until it returns. A saved change
// quits Gauge: the old configuration never runs again and a reopen reloads
// the record and scans only the new selection.

import "core:fmt"
import "core:strings"
import p "core:sys/posix"
import gauge ".."
import ra "../../resident_app"
import tm "../../tray_model"
import ob "../onboarding"

SOURCES_BUSY :: "Wait for refresh or cancel it, then try again."
SOURCES_SAVED :: "Sources saved. Gauge will quit now. Reopen it to refresh with the new sources."
SOURCES_SAVED_UNSURE :: "Sources saved, but Gauge could not confirm they reached the disk. Gauge will quit now. Reopen it to check."

// Everything after a successful save: only the Quit command, once.
stopping_turn :: proc(c: ^Ctx, v: ra.View) -> ra.Input {
	out: ra.Input
	if c.want_quit && !v.quitting {
		out.command = .Quit
		c.want_quit = false
	}
	return out
}

// enable_new_sources persists the auto-enabled source kinds. An unreadable
// settings record is never overwritten; the caller then reports the result
// as unconfirmed.
enable_new_sources :: proc(c: ^Ctx, new_configured: u32) -> bool {
	next := gauge.enable_newly_configured(c.saved, c.configured_mask, new_configured)
	if !prefs_differ(c.saved, next) { return true }
	if c.prefs_blocked || !save_prefs(c.state_fd, next) { return false }
	c.saved = next
	return true
}

handle_sources_request :: proc(c: ^Ctx, v: ra.View) {
	// Validate the page and session again at dispatch.
	if !c.automatic || c.session == nil || c.stopping || v.quitting || c.want_quit { return }
	if !c.panel.active || c.usage_open { return }
	if c.state.busy || c.state.pending {
		gauge.panel_set_feedback(&c.panel, SOURCES_BUSY)
		return
	}
	h := Host_Dialogs{allocator = c.allocator}
	res := ob.change_sources(c.session, c.allocator, host_dialogs(&h))
	host_release_pick(&h)
	// change_sources never hands back the shared session, so destroy_result
	// releases only what the result owns.
	defer ob.destroy_result(&res)
	switch res.status {
	case .Ready:
		// Newly configured source kinds start enabled; previously configured,
		// disabled kinds stay off. The 10-byte settings-v1 record is unchanged.
		uncertain := res.durability_uncertain
		if !enable_new_sources(c, gauge.configured_mask(&res.config)) { uncertain = true }
		// The session is shared, not replaced; the active configuration stays
		// until shutdown and the unused replacement is released by the defer.
		c.stopping = true
		c.want_quit = true
		text := SOURCES_SAVED_UNSURE if uncertain else SOURCES_SAVED
		gauge.panel_set_feedback(&c.panel, text)
		host_notice("Gauge sources saved", text)
	case .Cancelled:
		gauge.panel_set_feedback(&c.panel, "Source change cancelled. Nothing was changed.")
	case .Stale:
		gauge.panel_set_feedback(&c.panel, "Saved sources changed elsewhere. Quit and reopen Gauge to recover.")
	case .Invalid:
		#partial switch res.reason {
		case .Unsafe_State, .Unrecognized_State, .Damaged_State, .Absent:
			gauge.panel_set_feedback(&c.panel, "Saved sources need recovery. Quit and reopen Gauge to fix them.")
		case .Selection, .Parse:
			gauge.panel_set_feedback(&c.panel, "A chosen file cannot be used. Nothing was changed.")
		case:
			gauge.panel_set_feedback(&c.panel, "Source change failed. Nothing was changed.")
		}
	case .IO, .Allocation, .Busy, .Reset:
		gauge.panel_set_feedback(&c.panel, "Could not save sources. Nothing was changed.")
	}
}

g_actions: []string
g_actions_loaded: bool
g_hold_logged: bool

// Test-only scripted resident actions, one per app_next turn, read from the
// build-time fixture directory. Production builds define none.
fixture_step :: proc(c: ^Ctx) {
	if FIXTURE_DIR == "" { return }
	if !g_actions_loaded {
		g_actions_loaded = true
		g_actions = strings.split(fixture_read("actions"), ",", context.allocator)
	}
	steps := g_actions
	if c.fixture_step >= len(steps) || !c.start_sent { return }
	switch steps[c.fixture_step] {
	case "settings": apply_intent(c, tm.Intent{kind = .OpenSettings})
	case "live": if c.panel_attempt == 0 { return }
	case "idle": if c.state.busy || c.state.status == .Loading { return }
	case "refresh": apply_intent(c, tm.Intent{kind = .Refresh})
	case "page": apply_panel_key(c, ra.Panel_Key{kind = .Pointer, usage_id = ra.USAGE_TAB})
	case "pointer": apply_panel_key(c, ra.Panel_Key{kind = .Pointer, usage_id = ra.SOURCES_CHANGE})
	case "key":
		c.panel.focus = .Sources
		for _ in 0 ..< 4 { apply_panel_key(c, ra.Panel_Key{kind = .Tab}) }
		apply_panel_key(c, ra.Panel_Key{kind = .Space, submitted_focus = c.usage_focus, submitted_draft_focus = ra.Panel_Focus(c.panel.focus)})
	case "hold":
		// Lets the harness probe the lease from another process, then
		// continue once its `release` file appears.
		if !g_hold_logged {
			g_hold_logged = true
			log_fixture("hold", "waiting")
		}
		if p.access(strings.clone_to_cstring(fmt.tprintf("%s/release", FIXTURE_DIR), context.temp_allocator), {}) != .OK { return }
	case "quit": c.want_quit = true
	}
	c.fixture_step += 1
}
