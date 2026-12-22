package gauge_app

import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:unicode/utf8"
import S "../usage_sources"

MAX_ARGS_BYTES :: 512 * 1024

single_line_utf8 :: proc(s: string) -> bool {
	if len(s) == 0 || !utf8.valid_string(s) { return false }
	for r in s {
		if r < 0x20 || r == 0x7f { return false }
	}
	return true
}

clean_abs_path :: proc(p: string, allocator: mem.Allocator) -> (string, bool) {
	if len(p) == 0 || len(p) > MAX_PATH_BYTES { return "", false }
	if !single_line_utf8(p) { return "", false }
	if !os.is_absolute_path(p) { return "", false }
	cleaned, cerr := filepath.clean(p, allocator)
	if cerr != nil { return "", false }
	if !os.is_absolute_path(cleaned) || len(cleaned) == 0 || len(cleaned) > MAX_PATH_BYTES {
		delete(cleaned, allocator)
		return "", false
	}
	return cleaned, true
}

// Names owned by the gauge in state_dir. Inputs and limits must never resolve
// to any of them (including the disposable derived cache and its stages).
STATE_RESERVED_NAMES := [?]string{
	"gauge.lock",
	"selection-v1",
	"settings-v1",
	"menu-usage-v1",
	"dashboard-panels-v1",
	"derived-usage-v1",
}

// aliases_state_name reports whether a cleaned absolute path names a reserved
// state file, or a staging name (".<name>" prefix) directly inside the cleaned
// state directory. Purely lexical; filesystem aliases are checked via
// device/inode identities and host preflight.
aliases_state_name :: proc(path: string, clean_state: string) -> bool {
	prefix := clean_state if clean_state == "/" else strings.concatenate({clean_state, "/"}, context.temp_allocator)
	if !strings.has_prefix(path, prefix) { return false }
	rest := path[len(prefix):]
	if len(rest) == 0 || strings.contains_rune(rest, '/') { return false }
	for name in STATE_RESERVED_NAMES {
		if rest == name { return true }
		if len(rest) > len(name) + 1 && rest[0] == '.' && strings.has_prefix(rest[1:], name) { return true }
	}
	return false
}

@(private)
path_identity :: proc(p: string, allocator: mem.Allocator) -> (dev: u64, ino: u64, typ: os.File_Type, exists: bool, alloc_failed: bool) {
	fi, err := os.lstat(p, allocator)
	if err != nil {
		// An allocator failure must never masquerade as "missing file":
		// that would admit symlinks/special files unchecked (B6).
		if _, is_alloc := err.(mem.Allocator_Error); is_alloc { return 0, 0, .Undetermined, false, true }
		if aerr, is_alloc := err.(mem.Allocator_Error); is_alloc && aerr != nil { return 0, 0, .Undetermined, false, true }
		return 0, 0, .Undetermined, false, false
	}
	defer os.file_info_delete(fi, allocator)
	return u64(fi.device), u64(fi.inode), fi.type, true, false
}

@(private)
push_file :: proc(specs: ^[dynamic]File_Spec, raw_path: string, src: S.Source, conv: string, allocator: mem.Allocator) -> Config_Error {
	if len(specs) >= MAX_FILES { return .Files }
	cleaned, ok := clean_abs_path(raw_path, allocator)
	if !ok { return .Path }
	replace_err := false
	defer if replace_err { delete(cleaned, allocator) }
	owned_conv := ""
	if src == .Antigravity {
		c, cerr := strings.clone(conv, allocator)
		if cerr != nil { replace_err = true; return .Allocation }
		owned_conv = c
	}
	spec := File_Spec{path = cleaned, source = src, conversation = owned_conv}
	if append(specs, spec) == 0 {
		if owned_conv != "" { delete(owned_conv, allocator) }
		replace_err = true
		return .Allocation
	}
	return .None
}

// parse validates argv (without program name). Bounds: 1..128 exact files,
// <=2048 bytes per resolved path, <=256 per conversation, <=512 KiB total
// argument bytes, no unknown/repeated scalars, no duplicate paths or file
// identities, no symlinks or special files among existing inputs. A missing
// input file is admitted here and fails recoverably at scan time instead.
parse :: proc(args: []string, allocator: mem.Allocator) -> (cfg: Config, err: Config_Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }

	state_dir, limits: string
	seen_state := false
	launch_mode: Launch_Mode
	seen_budget := false
	seen_refresh := false
	has_budget := false
	budget_cents: u64
	refresh_secs: u32 = DEFAULT_REFRESH_SECS
	total := 0

	specs := make([dynamic]File_Spec, 0, 8, a)
	defer {
		if err != .None {
			for f in specs {
				if f.path != "" { delete(f.path, a) }
				if f.conversation != "" { delete(f.conversation, a) }
			}
		}
		if specs != nil { delete(specs) }
	}

	add_bytes :: proc(total: ^int, s: string) -> bool {
		total^ += len(s) + 1
		return total^ <= MAX_ARGS_BYTES
	}

	i := 0
	for i < len(args) {
		arg := args[i]
		if !add_bytes(&total, arg) { err = .Usage; return {}, err }
		switch arg {
		case "--ui":
			i += 1
			if launch_mode != .Menu_Only || i >= len(args) || !add_bytes(&total, args[i]) {
				err = .Usage
				return {}, err
			}
			switch args[i] {
			case "dashboard": launch_mode = .Dashboard
			case "settings": launch_mode = .Settings
			case "menu-settings": launch_mode = .Menu_Settings
			case: err = .Usage; return {}, err
			}
		case "--state-dir":
			if seen_state { err = .Usage; return {}, err }
			seen_state = true
			i += 1
			if i >= len(args) { err = .Usage; return {}, err }
			if !add_bytes(&total, args[i]) { err = .Usage; return {}, err }
			state_dir = args[i]
		case "--rate-limits":
			i += 1
			if limits != "" || i >= len(args) || !add_bytes(&total, args[i]) || args[i] == "" { err = .Usage; return {}, err }
			limits = args[i]
		case "--budget":
			if seen_budget { err = .Usage; return {}, err }
			seen_budget = true
			i += 1
			if i >= len(args) { err = .Budget; return {}, err }
			if !add_bytes(&total, args[i]) { err = .Usage; return {}, err }
			c, ok := parse_budget_cents(args[i])
			if !ok { err = .Budget; return {}, err }
			has_budget = true
			budget_cents = c
		case "--refresh":
			if seen_refresh { err = .Usage; return {}, err }
			seen_refresh = true
			i += 1
			if i >= len(args) { err = .Refresh; return {}, err }
			if !add_bytes(&total, args[i]) { err = .Usage; return {}, err }
			v, ok := parse_u32(args[i])
			if !ok || !valid_refresh_secs(v) { err = .Refresh; return {}, err }
			refresh_secs = v
		case "--claude", "--codex":
			i += 1
			if i >= len(args) { err = .Usage; return {}, err }
			if !add_bytes(&total, args[i]) { err = .Usage; return {}, err }
			src := S.Source.Claude if arg == "--claude" else S.Source.Codex
			if e := push_file(&specs, args[i], src, "", a); e != .None { err = e; return {}, err }
		case "--agy":
			i += 1
			if i + 1 >= len(args) { err = .Usage; return {}, err }
			conv := args[i]
			if !single_line_utf8(conv) || len(conv) > MAX_CONVERSATION_BYTES { err = .Files; return {}, err }
			if !add_bytes(&total, conv) || !add_bytes(&total, args[i + 1]) { err = .Usage; return {}, err }
			if e := push_file(&specs, args[i + 1], .Antigravity, conv, a); e != .None { err = e; return {}, err }
			i += 1
		case:
			err = .Usage; return {}, err
		}
		i += 1
	}

	if !seen_state { err = .State_Dir; return {}, err }
	clean_state, ok := clean_abs_path(state_dir, a)
	if !ok { err = .State_Dir; return {}, err }
	defer if err != .None { delete(clean_state, a) }
	if len(specs) == 0 || len(specs) > MAX_FILES { err = .Files; return {}, err }

	idents: [MAX_FILES][2]u64
	ident_count := 0
	// Root "/" edge case (N3): alias is "/gauge.lock", not "//gauge.lock".
	lock_alias, alias_err := strings.concatenate({clean_state, "gauge.lock" if clean_state == "/" else "/gauge.lock"}, a)
	if alias_err != nil { err = .Allocation; return {}, err }
	defer delete(lock_alias, a)
	panel_alias, panel_err := strings.concatenate({clean_state, "dashboard-panels-v1" if clean_state == "/" else "/dashboard-panels-v1"}, a)
	if panel_err != nil { err = .Allocation; return {}, err }
	defer delete(panel_alias, a)
	for idx in 0 ..< len(specs) {
		for j in idx + 1 ..< len(specs) {
			if specs[idx].path == specs[j].path { err = .Path; return {}, err }
		}
		if specs[idx].path == lock_alias || specs[idx].path == panel_alias { err = .Path; return {}, err }
		if aliases_state_name(specs[idx].path, clean_state) { err = .Path; return {}, err }
		dev, ino, typ, exists, alloc_failed := path_identity(specs[idx].path, a)
		if alloc_failed { err = .Allocation; return {}, err }
		if exists {
			if typ != .Regular { err = .Path; return {}, err }
			idents[idx] = {dev, ino}
			if dev != 0 || ino != 0 {
				for k in 0 ..< idx {
					if idents[k][0] == dev && idents[k][1] == ino && dev != 0 { err = .Path; return {}, err }
				}
			}
			ident_count = idx + 1
		}
	}

	limits_path: string
	if limits != "" {
		limits_path, ok = clean_abs_path(limits, a)
		if !ok { err = .Path; return {}, err }
	} else {
		suffix := "rate-limits.json" if clean_state == "/" else "/rate-limits.json"
		default_path, alloc_err := strings.concatenate({clean_state, suffix}, a)
		if alloc_err != nil { err = .Allocation; return {}, err }
		limits_path = default_path
	}
	defer if err != .None && limits_path != "" { delete(limits_path, a) }
	if limits_path == lock_alias || limits_path == panel_alias {err = .Path; return {},err}
	if aliases_state_name(limits_path, clean_state) { err = .Path; return {}, err }
	files, ferr := make([]File_Spec, len(specs), a)
	if ferr != nil { err = .Allocation; return {}, err }
	copy(files, specs[:])
	cfg = Config{
		launch_mode = launch_mode,
		state_dir = clean_state,
		rate_limits = limits_path,
		limits_explicit = limits != "",
		files = files,
		has_budget = has_budget,
		budget_cents = budget_cents,
		refresh_secs = refresh_secs,
		has_refresh = seen_refresh,
		allocator = a,
		ident_count = ident_count,
	}
	copy(cfg.device_inodes[:], idents[:])
	// Ownership of clean_state and file strings transfers to cfg.
	return cfg, .None
}

parse_u32 :: proc(text: string) -> (u32, bool) {
	if len(text) == 0 || len(text) > 10 { return 0, false }
	v: u64
	for i in 0 ..< len(text) {
		c := text[i]
		if c < '0' || c > '9' { return 0, false }
		v = v * 10 + u64(c - '0')
		if v > u64(max(u32)) { return 0, false }
	}
	return u32(v), true
}

destroy_config :: proc(cfg: ^Config) {
	if cfg == nil { return }
	a := cfg.allocator
	if a.procedure == nil { a = context.allocator }
	if cfg.rate_limits != "" { delete(cfg.rate_limits, a) }
	if cfg.state_dir != "" { delete(cfg.state_dir, a) }
	for f in cfg.files {
		if f.path != "" { delete(f.path, a) }
		if f.conversation != "" { delete(f.conversation, a) }
	}
	if cfg.files != nil { delete(cfg.files, a) }
	cfg^ = {}
}

// binding_key_for hashes the immutable file selection plus enabled mask so
// the worker can detect binding changes distinct from settings epochs.
binding_key_for :: proc(cfg: ^Config, enabled_mask: u32) -> u64 {
	h: u64 = 0xcbf29ce484222325
	mix_bytes :: proc(h: u64, bs: []u8) -> u64 {
		h := h
		for c in bs { h = (h ~ u64(c)) * 0x100000001b3 }
		return h
	}
	mask_bytes := transmute([4]u8)enabled_mask
	h = mix_bytes(h, mask_bytes[:])
	h = mix_bytes(h, []u8{0xff})
	for f in cfg.files {
		h = mix_bytes(h, transmute([]u8)f.path)
		srcb := u8(rune(f.source))
		h = mix_bytes(h, []u8{srcb})
		h = mix_bytes(h, transmute([]u8)f.conversation)
		h = mix_bytes(h, []u8{0xff})
	}
	return h
}
