#+test
package gauge_app

import "core:fmt"
import "core:os"
import "core:testing"

// Refresh interval contract. Expected values are literals on purpose and must
// not be derived from the production policy constants.

@(test)
refresh_contract_cli :: proc(t: ^testing.T) {
	dir := g1_dir(t, "refresh-contract")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/a.jsonl", dir)
	state_dir := fmt.tprintf("%s/state", dir)
	testing.expect(t, os.make_directory_all(state_dir) == nil)
	g1_write(t, cp, claude_line("r1", 1))

	omitted, oerr := parse([]string{"--state-dir", state_dir, "--claude", cp}, context.allocator)
	testing.expect_value(t, oerr, Config_Error.None)
	testing.expect_value(t, omitted.refresh_secs, u32(60))
	testing.expect(t, !omitted.has_refresh)
	destroy_config(&omitted)

	accepted := [?]struct{text: string, secs: u32}{{"60", 60}, {"1", 1}, {"0001", 1}, {"30", 30}, {"3600", 3600}}
	for c in accepted {
		cfg, err := parse([]string{"--state-dir", state_dir, "--claude", cp, "--refresh", c.text}, context.allocator)
		testing.expectf(t, err == .None, "--refresh %q: %v", c.text, err)
		testing.expect_value(t, cfg.refresh_secs, c.secs)
		testing.expect(t, cfg.has_refresh)
		destroy_config(&cfg)
	}

	rejected := [?]string{"", "+1", "-1", " 1", "1 ", "1.5", "abc", "0", "3601", "4294967295", "4294967296", "00000000001"}
	for text in rejected {
		cfg, err := parse([]string{"--state-dir", state_dir, "--claude", cp, "--refresh", text}, context.allocator)
		testing.expectf(t, err == .Refresh, "--refresh %q: %v", text, err)
		if err == .None { destroy_config(&cfg) }
	}
	_, missing := parse([]string{"--state-dir", state_dir, "--claude", cp, "--refresh"}, context.allocator)
	testing.expect_value(t, missing, Config_Error.Refresh)
	_, twice := parse([]string{"--state-dir", state_dir, "--claude", cp, "--refresh", "1", "--refresh", "1"}, context.allocator)
	testing.expect_value(t, twice, Config_Error.Usage)
}

@(private = "file")
refresh_apply_text :: proc(t: ^testing.T, text: string) -> (Panel_State, Patch, Panel_Effect) {
	p: Panel_State
	panel_open(&p, default_settings(SRC_CLAUDE_BIT))
	testing.expect_value(t, panel_interval_text(&p), "60")
	p.focus = .Interval
	for _ in 0 ..< 8 { _, _ = panel_key(&p, Panel_Key{kind = .Backspace}, SRC_CLAUDE_BIT) }
	for i in 0 ..< len(text) {
		_, _ = panel_key(&p, Panel_Key{kind = .Digit, digit = text[i]}, SRC_CLAUDE_BIT)
	}
	p.focus = .Apply
	patch, effect := panel_key(&p, Panel_Key{kind = .Return}, SRC_CLAUDE_BIT)
	return p, patch, effect
}

@(test)
refresh_contract_panel_and_patch :: proc(t: ^testing.T) {
	accepted := [?]struct{text: string, secs: u32}{{"1", 1}, {"30", 30}, {"60", 60}, {"3600", 3600}}
	for c in accepted {
		_, patch, effect := refresh_apply_text(t, c.text)
		testing.expect_value(t, effect, Panel_Effect.Apply)
		testing.expect(t, patch.refresh_set && patch.refresh_secs == c.secs)
		testing.expect(t, !patch.budget_set && !patch.cycle_set && !patch.enabled_set)
	}
	for text in ([?]string{"", "0", "3601"}) {
		p, _, effect := refresh_apply_text(t, text)
		testing.expect_value(t, effect, Panel_Effect.None)
		testing.expect_value(t, string(p.error[:p.error_len]), "Refresh interval must be 1-3600 seconds")
	}
	for secs in ([?]u32{1, 3600}) {
		s := default_settings(SRC_CLAUDE_BIT)
		err, applied := apply_patch(&s, Patch{refresh_set = true, refresh_secs = secs}, SRC_CLAUDE_BIT)
		testing.expect(t, applied && err == .None && s.refresh_secs == secs)
	}
	for secs in ([?]u32{0, 3601, 4294967295}) {
		s := default_settings(SRC_CLAUDE_BIT)
		before := s
		err, applied := apply_patch(&s, Patch{refresh_set = true, refresh_secs = secs, cycle_set = true, cycle = .Weekly}, SRC_CLAUDE_BIT)
		testing.expect_value(t, err, Patch_Error.Interval)
		testing.expect(t, !applied)
		testing.expect_value(t, s, before)
	}
}

@(test)
refresh_contract_storage :: proc(t: ^testing.T) {
	records := [?]struct{secs: u32, bytes: [10]u8}{
		{1, {1, 1, 0, 1, 0x01, 0x00, 0, 0, 0, 0}},
		{60, {1, 1, 0, 1, 0x3c, 0x00, 0, 0, 0, 0}},
		{3600, {1, 1, 0, 1, 0x10, 0x0e, 0, 0, 0, 0}},
	}
	for r in records {
		s := default_settings(1)
		s.refresh_secs = r.secs
		buf, err := encode_prefs(s)
		testing.expect_value(t, err, Prefs_Error.None)
		testing.expect_value(t, buf, r.bytes)
		record := r.bytes
		out := default_settings(1)
		testing.expect_value(t, decode_prefs(record[:], &out), Prefs_Error.None)
		testing.expect_value(t, out.refresh_secs, r.secs)
	}
	// 65537 would narrow to 1 if the range check came after narrowing.
	for secs in ([?]u32{0, 3601, 65537}) {
		s := default_settings(1)
		s.refresh_secs = secs
		_, err := encode_prefs(s)
		testing.expect_value(t, err, Prefs_Error.Refresh)
	}
	for bytes in ([?][2]u8{{0, 0}, {0x11, 0x0e}}) {
		record := [10]u8{1, 0, 1, 1, bytes[0], bytes[1], 0, 0, 0, 0}
		out := default_settings(1)
		before := out
		testing.expect_value(t, decode_prefs(record[:], &out), Prefs_Error.Refresh)
		testing.expect_value(t, out, before)
	}
}
