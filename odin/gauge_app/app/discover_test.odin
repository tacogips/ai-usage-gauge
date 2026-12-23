#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:testing"
import gauge ".."
import ob "../onboarding"
import tm "../../tray_model"

@(test)
discover_finds_existing_vendors_and_sets_default_masks :: proc(t: ^testing.T) {
	td, terr := os.temp_dir(context.temp_allocator)
	if !testing.expect(t, terr == nil) { return }
	raw_root := fmt.tprintf("%s/gauge-discover-%d", td, os.get_pid())
	_ = os.remove_all(raw_root)
	if !testing.expect(t, os.make_directory_all(raw_root) == nil) { return }
	defer os.remove_all(raw_root)
	fi, serr := os.stat(raw_root, context.temp_allocator)
	if !testing.expect(t, serr == nil) { return }
	root := fi.fullpath

	state_dir := fmt.tprintf("%s/state", root)
	claude_dir := fmt.tprintf("%s/.claude/projects/demo", root)
	codex_dir := fmt.tprintf("%s/.codex/sessions/2026/12/23", root)
	agy_dir := fmt.tprintf("%s/.gemini/antigravity-cli/brain/12345678-1234-1234-1234-1234567890ab/.system_generated/logs", root)
	limits_dir := fmt.tprintf("%s/.local/ai-usage-gauge", root)
	for d in ([5]string{state_dir, claude_dir, codex_dir, agy_dir, limits_dir}) {
		if !testing.expect(t, os.make_directory_all(d) == nil) { return }
	}

	claude_file := fmt.tprintf("%s/session.jsonl", claude_dir)
	codex_file := fmt.tprintf("%s/rollout-1.jsonl", codex_dir)
	agy_file := fmt.tprintf("%s/transcript.jsonl", agy_dir)
	limits_file := fmt.tprintf("%s/rate-limits.json", limits_dir)
	_ = os.write_entire_file(claude_file, transmute([]u8)string("{}\n"))
	_ = os.write_entire_file(codex_file, transmute([]u8)string("{}\n"))
	_ = os.write_entire_file(agy_file, transmute([]u8)string("{}\n"))
	_ = os.write_entire_file(limits_file, transmute([]u8)string(`{"claude":{"observedAt":"2026-12-23T00:00:00Z","windows":[{"kind":"weekly","usedPercent":10}]}}`))

	anchor: ob.Anchor
	cfg, ok := discover_local_config(root, state_dir, &anchor, context.allocator)
	if !testing.expect(t, ok) { return }
	defer gauge.destroy_config(&cfg)

	mask := gauge.configured_mask(&cfg)
	testing.expect_value(t, mask, gauge.SRC_ALL_BITS)
	testing.expect(t, cfg.limits_explicit && cfg.rate_limits == limits_file)

	menu, pie, ratio := detected_default_masks(mask, &cfg, context.allocator)
	testing.expect(t, menu & CLAUDE_MENU_BITS == CLAUDE_MENU_BITS)
	testing.expect(t, menu & CODEX_MENU_BITS == CODEX_MENU_BITS)
	testing.expect(t, menu & AGY_MENU_BITS == AGY_MENU_BITS)
	testing.expect(t, menu & KIRO_BITS == 0)
	testing.expect(t, menu & MUSE_BITS == 0)
	testing.expect(t, pie & (tm.BUDGET_BIT | CLAUDE_ICON_BITS | CODEX_ICON_BITS | AGY_ICON_BITS) == (tm.BUDGET_BIT | CLAUDE_ICON_BITS | CODEX_ICON_BITS | AGY_ICON_BITS))
	testing.expect(t, ratio & (tm.BUDGET_BIT | CLAUDE_ICON_BITS | CODEX_ICON_BITS | AGY_ICON_BITS) == (tm.BUDGET_BIT | CLAUDE_ICON_BITS | CODEX_ICON_BITS | AGY_ICON_BITS))
}

@(test)
disabled_source_toggle_hides_vendor_icon_and_menu_bits :: proc(t: ^testing.T) {
	all := gauge.SRC_ALL_BITS
	// Disabling Antigravity hides only AGY bits.
	hidden := disabled_source_chart_bits(all, gauge.SRC_CLAUDE_BIT | gauge.SRC_CODEX_BIT)
	testing.expect_value(t, hidden, AGY_MENU_BITS)
	// Disabling Claude + Codex hides Claude and Codex bits, keeping AGY.
	hidden2 := disabled_source_chart_bits(all, gauge.SRC_AGY_BIT)
	testing.expect_value(t, hidden2, CLAUDE_MENU_BITS | CODEX_MENU_BITS)
	// All enabled hides nothing.
	testing.expect_value(t, disabled_source_chart_bits(all, all), u32(0))
}
