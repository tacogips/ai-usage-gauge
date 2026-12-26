#+build darwin
package main

// Automatic discovery of standard macOS usage log directories for Claude Code,
// Codex, Antigravity (AGY), and optional rate-limits.json. Used on no-argument
// production launches when no explicit sources-v1 record exists yet, so users
// never have to pick individual JSONL files one by one.

import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import p "core:sys/posix"
import gauge ".."
import ob "../onboarding"
import ra "../../resident_app"
import tm "../../tray_model"

// Keep total discovered files strictly below gauge.MAX_FILES (128):
// 3 providers * 40 = 120 <= 128. Skip runaway single files (> 64 MiB) that
// would exceed Scanner's memory/entry caps and block the whole dashboard.
DISCOVER_MAX_PER_PROVIDER :: 40
DISCOVER_MAX_FILE_BYTES   :: i64(64 * 1024 * 1024)

// Chart bitmasks per provider (matching tray_model.CHARTS).
CLAUDE_ICON_BITS :: u32(1 << 1 | 1 << 2)
CLAUDE_MENU_BITS :: u32(1 << 1 | 1 << 2 | 1 << 12)
CODEX_ICON_BITS  :: u32(1 << 4 | 1 << 5)
CODEX_MENU_BITS  :: u32(1 << 4 | 1 << 5 | 1 << 13)
AGY_ICON_BITS    :: u32(1 << 7 | 1 << 8)
AGY_MENU_BITS    :: u32(1 << 7 | 1 << 8)
KIRO_MENU_BITS   :: u32(1 << 9)
MUSE_MENU_BITS   :: u32(1 << 10 | 1 << 11)
KIRO_BITS        :: u32(1 << 9)
MUSE_BITS        :: u32(1 << 10 | 1 << 11)

Discovered_File :: struct {
	path:     string,
	provider: ob.Provider,
	mtime:    i64,
}

user_home_dir :: proc(a: mem.Allocator) -> (string, bool) {
	pw := p.getpwuid(p.geteuid())
	if pw == nil || pw.pw_dir == nil { return "", false }
	s, err := strings.clone(string(pw.pw_dir), a)
	if err != nil { return "", false }
	return s, true
}

@(private = "file")
stat_regular_nofollow :: proc(path: string, anchor: ^ob.Anchor, a: mem.Allocator) -> (mtime: i64, ok: bool) {
	if len(path) == 0 || len(path) > gauge.MAX_PATH_BYTES { return 0, false }
	if _, ferr := ob.check_regular_file(path, anchor); ferr != .None { return 0, false }
	cpath, cerr := strings.clone_to_cstring(path, a)
	if cerr != nil { return 0, false }
	defer delete(cpath, a)
	st: p.stat_t
	if p.lstat(cpath, &st) != .OK || !p.S_ISREG(st.st_mode) { return 0, false }
	if i64(st.st_size) > DISCOVER_MAX_FILE_BYTES { return 0, false }
	return i64(st.st_mtim.tv_sec), true
}

@(private = "file")
collect_jsonl_recursive :: proc(dir: string, provider: ob.Provider, depth: int, anchor: ^ob.Anchor, out: ^[dynamic]Discovered_File, a: mem.Allocator) {
	if depth <= 0 || len(out) >= 16384 { return }
	entries, rerr := os.read_all_directory_by_path(dir, a)
	if rerr != nil { return }
	defer os.file_info_slice_delete(entries, a)
	for fi in entries {
		if len(fi.name) == 0 || fi.name[0] == '.' { continue }
		full, jerr := strings.concatenate({dir, "/", fi.name}, a)
		if jerr != nil { continue }
		if fi.type == .Directory {
			collect_jsonl_recursive(full, provider, depth - 1, anchor, out, a)
			delete(full, a)
			continue
		}
		if fi.type == .Regular && strings.has_suffix(fi.name, ".jsonl") {
			if mtime, ok := stat_regular_nofollow(full, anchor, a); ok {
				if _, aerr := append(out, Discovered_File{path = full, provider = provider, mtime = mtime}); aerr == nil {
					continue
				}
			}
		}
		delete(full, a)
	}
}

@(private = "file")
collect_agy_brain :: proc(brain_dir: string, anchor: ^ob.Anchor, out: ^[dynamic]Discovered_File, a: mem.Allocator) {
	entries, rerr := os.read_all_directory_by_path(brain_dir, a)
	if rerr != nil { return }
	defer os.file_info_slice_delete(entries, a)
	for fi in entries {
		if fi.type != .Directory || len(fi.name) != 36 { continue }
		for fname in ([2]string{"transcript.jsonl", "transcript_full.jsonl"}) {
			full, jerr := strings.concatenate({brain_dir, "/", fi.name, "/.system_generated/logs/", fname}, a)
			if jerr != nil { continue }
			conv, cok := ob.conversation_of(full, a)
			if cok { delete(conv, a) }
			if cok {
				if mtime, ok := stat_regular_nofollow(full, anchor, a); ok {
					if _, aerr := append(out, Discovered_File{path = full, provider = .Antigravity, mtime = mtime}); aerr == nil {
						break
					}
				}
			}
			delete(full, a)
		}
	}
}

@(private = "file")
append_top_recent :: proc(cands: ^[dynamic]Discovered_File, limit: int, dst: ^[dynamic]ob.Entry, a: mem.Allocator) {
	if len(cands) == 0 { return }
	slice.sort_by(cands[:], proc(x, y: Discovered_File) -> bool {
		if x.mtime != y.mtime { return x.mtime > y.mtime }
		return x.path < y.path
	})
	kept := min(len(cands), limit)
	for i in 0 ..< kept {
		cloned, cerr := strings.clone(cands[i].path, a)
		if cerr != nil { break }
		if _, aerr := append(dst, ob.Entry{provider = cands[i].provider, path = cloned}); aerr != nil {
			delete(cloned, a)
			break
		}
	}
}

@(private = "file")
free_discovered :: proc(cands: ^[dynamic]Discovered_File, a: mem.Allocator) {
	for c in cands { delete(c.path, a) }
	delete(cands^)
}

// Discover standard macOS usage logs and optional rate-limits.json under `home`.
// An empty home starts with directory scanning and live quotas only.
discover_local_config :: proc(home: string, state_dir: string, anchor: ^ob.Anchor, a: mem.Allocator) -> (cfg: gauge.Config, ok: bool) {
	entries := make([dynamic]ob.Entry, 0, DISCOVER_MAX_PER_PROVIDER * 3, a)
	defer {
		for e in entries { delete(e.path, a) }
		delete(entries)
	}

	// 1. Claude Code: ~/.claude/projects/<project>/*.jsonl
	{
		cands := make([dynamic]Discovered_File, 0, 64, a)
		defer free_discovered(&cands, a)
		if root, err := strings.concatenate({home, "/.claude/projects"}, a); err == nil {
			defer delete(root, a)
			collect_jsonl_recursive(root, .Claude, 3, anchor, &cands, a)
		}
		append_top_recent(&cands, DISCOVER_MAX_PER_PROVIDER, &entries, a)
	}

	// 2. Codex: ~/.codex/sessions/YYYY/MM/DD/*.jsonl
	{
		cands := make([dynamic]Discovered_File, 0, 64, a)
		defer free_discovered(&cands, a)
		if root, err := strings.concatenate({home, "/.codex/sessions"}, a); err == nil {
			defer delete(root, a)
			collect_jsonl_recursive(root, .Codex, 4, anchor, &cands, a)
		}
		append_top_recent(&cands, DISCOVER_MAX_PER_PROVIDER, &entries, a)
	}

	// 3. Antigravity (AGY): ~/.gemini/antigravity-cli/brain and ~/.gemini/antigravity/brain
	{
		cands := make([dynamic]Discovered_File, 0, 64, a)
		defer free_discovered(&cands, a)
		for rel in ([2]string{"/.gemini/antigravity-cli/brain", "/.gemini/antigravity/brain"}) {
			if root, err := strings.concatenate({home, rel}, a); err == nil {
				defer delete(root, a)
				collect_agy_brain(root, anchor, &cands, a)
			}
		}
		append_top_recent(&cands, DISCOVER_MAX_PER_PROVIDER, &entries, a)
	}

	if len(entries) == 0 {
		// No selected files to validate. The session already owns the state
		// directory. Keep a separate copy for destroy_config.
		owned_state, err := strings.clone(state_dir, a)
		if err != nil { return {}, false }
		return gauge.Config{
			state_dir = owned_state,
			refresh_secs = gauge.DEFAULT_REFRESH_SECS,
			allocator = a,
		}, true
	}

	// Optional rate-limits.json in standard locations.
	limits := ""
	defer if limits != "" { delete(limits, a) }
	for rel in ([2]string{"/.local/ai-usage-gauge/rate-limits.json", "/Library/Application Support/ai-usage-gauge/rate-limits.json"}) {
		if cand, err := strings.concatenate({home, rel}, a); err == nil {
			if _, lok := stat_regular_nofollow(cand, anchor, a); lok {
				limits = cand
				break
			}
			delete(cand, a)
		}
	}

	sel := ob.Selection{entries = entries[:], limits = limits}
	if ob.validate_selection(sel, anchor, a) != .None {
		// Retry without limits in case rate-limits.json was excluded or invalid.
		sel.limits = ""
		if ob.validate_selection(sel, anchor, a) != .None { return {}, false }
	}
	built, berr, _ := ob.build_config(sel, state_dir, a)
	if berr != .None { return {}, false }
	return built, true
}

session_source_mask :: proc(cfg: ^gauge.Config, automatic: bool) -> u32 {
	// Watch the standard roots so the first log can appear after launch.
	if automatic && len(cfg.files) == 0 { return gauge.SRC_ALL_BITS }
	return gauge.configured_mask(cfg)
}

// Weekly-only default menu bar icon/value mask (plus Budget):
// Budget (0), Claude weekly (2), Codex weekly (5), Gemini/AGY weekly (8), Muse weekly (11).
DEFAULT_WEEKLY_ICON_MASK :: tm.BUDGET_BIT | u32(1 << 2 | 1 << 5 | 1 << 8 | 1 << 11)

// Compute first-launch default icon and menu masks: all dropdown menu rows
// start ON, while menu bar icons/values default to Budget + weekly windows.
detected_default_masks :: proc(configured_mask: u32, cfg: ^gauge.Config, a: mem.Allocator) -> (menu_mask, pie_mask, ratio_mask: u32) {
	_ = configured_mask
	_ = cfg
	_ = a
	menu_mask = gauge.VENDOR_MENU_MASK
	pie_mask = gauge.normalize_pie_mask(DEFAULT_WEEKLY_ICON_MASK)
	ratio_mask = gauge.normalize_ratio_mask(DEFAULT_WEEKLY_ICON_MASK)
	return
}

// Mask out chart bits of configured sources that the user explicitly toggled
// OFF in Settings -> Data sources, so disabled harnesses are hidden from both
// menu bar icons and the dropdown menu.
disabled_source_chart_bits :: proc(configured_mask, enabled_mask: u32) -> u32 {
	disabled := configured_mask &~ enabled_mask
	bits: u32
	if disabled & gauge.SRC_CLAUDE_BIT != 0 { bits |= CLAUDE_MENU_BITS }
	if disabled & gauge.SRC_CODEX_BIT != 0  { bits |= CODEX_MENU_BITS }
	if disabled & gauge.SRC_AGY_BIT != 0    { bits |= AGY_MENU_BITS }
	return bits
}

// Mask out chart bits for Kiro / Muse when their live fetch toggle is OFF.
disabled_fetch_chart_bits :: proc(fetch_disabled_mask: u32) -> u32 {
	bits: u32
	if fetch_disabled_mask & ra.FETCH_KIRO_BIT != 0 { bits |= KIRO_MENU_BITS }
	if fetch_disabled_mask & ra.FETCH_MUSE_BIT != 0 { bits |= MUSE_MENU_BITS }
	return bits
}

// Production no-argument startup: reuse a saved sources-v1 selection if one
// exists; otherwise auto-discover standard vendor logs on disk without
// blocking modal file-picker dialogs. Falls back to ob.resolve on discovery failure
// or if a saved record is damaged/unrecognized.
resolve_or_discover :: proc(allocator: mem.Allocator, dlg: ob.Dialogs, env: ob.Env) -> ob.Result {
	when FIXTURE_DIR != "" {
		return ob.resolve(nil, allocator, dlg, env)
	}
	if env.app_support == nil {
		return ob.resolve(nil, allocator, dlg, env)
	}
	base, bok := env.app_support(env.ctx, allocator)
	if !bok { return ob.resolve(nil, allocator, dlg, env) }
	defer delete(base, allocator)
	state_dir, derr := strings.concatenate({base, "/", ob.APP_DIR}, allocator)
	if derr != nil { return ob.Result{status = .Allocation} }
	defer delete(state_dir, allocator)

	s, ost := ob.open_session(state_dir, env, allocator)
	switch ost {
	case .Ok:
	case .Busy: return ob.Result{status = .Busy, reason = .Lock}
	case .IO: return ob.Result{status = .IO, reason = .Lock}
	case .Allocation: return ob.Result{status = .Allocation}
	}

	snap, rs := ob.read_snapshot(s.dir_fd, allocator)
	if rs != .Ok {
		ob.session_close(s)
		return ob.resolve(nil, allocator, dlg, env)
	}
	ob.snapshot_free(&s.snap, allocator)
	s.snap = snap
	sel, load := ob.load_snapshot(s, snap, allocator)
	switch load {
	case .Valid:
		defer ob.selection_destroy(&sel, allocator)
		cfg, berr, perr := ob.build_config(sel, s.state_dir, allocator)
		if berr == .Allocation { ob.session_close(s); return ob.Result{status = .Allocation} }
		if berr != .None { ob.session_close(s); return ob.Result{status = .Invalid, reason = .Parse, parse_error = perr} }
		return ob.Result{status = .Ready, config = cfg, session = s, has_limits = cfg.rate_limits != "", revision = sel.revision}
	case .Absent:
		home, hok := user_home_dir(allocator)
		if hok {
			defer delete(home, allocator)
			anchor := s.anchor
			if cfg, dok := discover_local_config(home, s.state_dir, &anchor, allocator); dok {
				return ob.Result{status = .Ready, config = cfg, session = s, has_limits = cfg.rate_limits != ""}
			}
		}
		ob.session_close(s)
		return ob.resolve(nil, allocator, dlg, env)
	case .Damaged, .Unrecognized, .Unsafe, .IO, .Allocation:
		ob.session_close(s)
		return ob.resolve(nil, allocator, dlg, env)
	}
	ob.session_close(s)
	return ob.resolve(nil, allocator, dlg, env)
}
