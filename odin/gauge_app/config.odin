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

// Presence-aware resident options (storage startup): every flag is
// optional except exactly one --state-dir; explicitly-present fields
// override stored preferences, absent fields never overwrite them
// (notably the refresh default of 60). Owned by destroy_options.
Name_Raw :: struct {
	directory: string, // owned clone, exact bytes (opaque key)
	label:     string, // owned clone, raw (validated/trimmed at merge)
}

Options :: struct {
	state_dir:       string, // owned clone, absolute cleaned
	clear_cache:     bool,
	files:           []File_Spec, // owned
	has_files:       bool,
	has_budget:      bool,
	budget_cents:    u64,
	has_refresh:     bool,
	refresh_secs:    u32, // 60 default; meaningful only with has_refresh
	has_cycle:       bool,
	cycle:           Cycle_Kind,
	names:           []Name_Raw, // owned
	has_names:       bool,
	directories:     []string, // owned, --directory values
	has_directories: bool,
	all_directories: bool,
	device_inodes:   [MAX_FILES][2]u64,
	ident_count:     int,
	allocator:       mem.Allocator,
}

destroy_options :: proc(o: ^Options) {
	if o == nil { return }
	a := o.allocator
	if a.procedure == nil { a = context.allocator }
	if o.state_dir != "" { delete(o.state_dir, a) }
	for f in o.files {
		if f.path != "" { delete(f.path, a) }
		if f.conversation != "" { delete(f.conversation, a) }
	}
	if o.files != nil { delete(o.files, a) }
	for n in o.names {
		if n.directory != "" { delete(n.directory, a) }
		if n.label != "" { delete(n.label, a) }
	}
	if o.names != nil { delete(o.names, a) }
	for d in o.directories { if d != "" { delete(d, a) } }
	if o.directories != nil { delete(o.directories, a) }
	o^ = {}
}

// parse_options validates argv (without program name) presence-aware.
// Bounds: <=128 exact files, <=2048 bytes per resolved path, <=256 per
// conversation, <=512 KiB total argument bytes, no unknown/repeated
// scalars, no duplicate paths/file identities/directory keys, no
// symlinks or special files among existing inputs. A missing input
// file is admitted and fails recoverably at scan time instead.
// Zero files is allowed here (stored selection may be restored);
// the strict `parse` wrapper below still requires 1..128 files.
parse_options :: proc(args: []string, allocator: mem.Allocator) -> (opts: Options, err: Config_Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	opts.allocator = a
	opts.refresh_secs = 60

	state_dir: string
	seen_state := false
	seen_budget := false
	seen_refresh := false
	seen_cycle := false
	seen_clear := false
	seen_all_dirs := false
	has_budget := false
	budget_cents: u64
	refresh_secs: u32 = 60
	cycle := Cycle_Kind.Daily
	total := 0
	names := make([dynamic]Name_Raw, 0, 4, a)
	dirs := make([dynamic]string, 0, 4, a)

	specs := make([dynamic]File_Spec, 0, 8, a)
	defer {
		if err != .None {
			for f in specs {
				if f.path != "" { delete(f.path, a) }
				if f.conversation != "" { delete(f.conversation, a) }
			}
			for n in names {
				if n.directory != "" { delete(n.directory, a) }
				if n.label != "" { delete(n.label, a) }
			}
			for d in dirs { if d != "" { delete(d, a) } }
		}
		if specs != nil { delete(specs) }
		if names != nil { delete(names) }
		if dirs != nil { delete(dirs) }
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
		case "--state-dir":
			if seen_state { err = .Usage; return {}, err }
			seen_state = true
			i += 1
			if i >= len(args) { err = .Usage; return {}, err }
			if !add_bytes(&total, args[i]) { err = .Usage; return {}, err }
			state_dir = args[i]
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
			if !ok || v < 1 || v > 3600 { err = .Refresh; return {}, err }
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
		case "--cycle":
			if seen_cycle { err = .Usage; return {}, err }
			seen_cycle = true
			i += 1
			if i >= len(args) { err = .Usage; return {}, err }
			if !add_bytes(&total, args[i]) { err = .Usage; return {}, err }
			switch args[i] {
			case "daily": cycle = .Daily
			case "weekly": cycle = .Weekly
			case: err = .Usage; return {}, err
			}
		case "--clear-cache":
			if seen_clear { err = .Usage; return {}, err }
			seen_clear = true
		case "--all-directories":
			if seen_all_dirs { err = .Usage; return {}, err }
			seen_all_dirs = true
			if len(dirs) > 0 { err = .Usage; return {}, err }
		case "--directory":
			if seen_all_dirs { err = .Usage; return {}, err }
			i += 1
			if i >= len(args) { err = .Usage; return {}, err }
			if !add_bytes(&total, args[i]) { err = .Usage; return {}, err }
			dval := args[i]
			if len(dval) == 0 || len(dval) > 4096 || !utf8.valid_string(dval) { err = .Usage; return {}, err }
			for r in dval { if r < 0x20 || (r >= 0x7f && r < 0xa0) { err = .Usage; return {}, err } }
			for d in dirs { if d == dval { err = .Usage; return {}, err } }
			if len(dirs) >= 128 { err = .Usage; return {}, err }
			owned_d, derr := strings.clone(dval, a)
			if derr != nil { err = .Allocation; return {}, err }
			if append(&dirs, owned_d) == 0 { delete(owned_d, a); err = .Allocation; return {}, err }
		case "--name":
			i += 1
			if i + 1 >= len(args) { err = .Usage; return {}, err }
			ndir := args[i]
			nlab := args[i + 1]
			if !add_bytes(&total, ndir) || !add_bytes(&total, nlab) { err = .Usage; return {}, err }
			if len(ndir) == 0 || len(ndir) > 4096 || !utf8.valid_string(ndir) { err = .Usage; return {}, err }
			for r in ndir { if r < 0x20 || (r >= 0x7f && r < 0xa0) { err = .Usage; return {}, err } }
			for n in names { if n.directory == ndir { err = .Usage; return {}, err } }
			if len(names) >= 256 { err = .Usage; return {}, err }
			// Raw label control/length validation (N5 order lives in
			// the merge via storage.prepare_directory_label; here we
			// only bound the raw bytes so trim/delete can apply).
			if len(nlab) > 4096 || !utf8.valid_string(nlab) { err = .Usage; return {}, err }
			owned_dir, derr1 := strings.clone(ndir, a)
			if derr1 != nil { err = .Allocation; return {}, err }
			owned_lab, derr2 := strings.clone(nlab, a)
			if derr2 != nil { delete(owned_dir, a); err = .Allocation; return {}, err }
			if append(&names, Name_Raw{directory = owned_dir, label = owned_lab}) == 0 {
				delete(owned_dir, a); delete(owned_lab, a); err = .Allocation; return {}, err
			}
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
	if len(specs) > MAX_FILES { err = .Files; return {}, err }

	idents: [MAX_FILES][2]u64
	ident_count := 0
	// Root "/" edge case (N3): alias is "/gauge.lock", not "//gauge.lock".
	lock_alias, alias_err := strings.concatenate({clean_state, "gauge.lock" if clean_state == "/" else "/gauge.lock"}, a)
	if alias_err != nil { err = .Allocation; return {}, err }
	defer delete(lock_alias, a)
	for idx in 0 ..< len(specs) {
		for j in idx + 1 ..< len(specs) {
			if specs[idx].path == specs[j].path { err = .Path; return {}, err }
		}
		if specs[idx].path == lock_alias { err = .Path; return {}, err }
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

	files, ferr := make([]File_Spec, len(specs), a)
	if ferr != nil && len(specs) > 0 { err = .Allocation; return {}, err }
	copy(files, specs[:])
	name_list, nerr := make([]Name_Raw, len(names), a)
	if nerr != nil && len(names) > 0 { err = .Allocation; return {}, err }
	copy(name_list, names[:])
	dir_list, derr := make([]string, len(dirs), a)
	if derr != nil && len(dirs) > 0 { err = .Allocation; return {}, err }
	copy(dir_list, dirs[:])
	opts.state_dir = clean_state
	opts.clear_cache = seen_clear
	opts.files = files
	opts.has_files = len(specs) > 0
	opts.has_budget = has_budget
	opts.budget_cents = budget_cents
	opts.has_refresh = seen_refresh
	opts.refresh_secs = refresh_secs
	opts.has_cycle = seen_cycle
	opts.cycle = cycle
	opts.names = name_list
	opts.has_names = len(names) > 0
	opts.directories = dir_list
	opts.has_directories = len(dirs) > 0
	opts.all_directories = seen_all_dirs
	opts.ident_count = ident_count
	copy(opts.device_inodes[:], idents[:])
	// Ownership of clean_state and file/name/dir strings transfers to opts.
	return opts, .None
}

// parse is the strict historical wrapper: 1..128 files required and
// the storage-only flags (--cycle/--name/--directory/--all-directories/
// --clear-cache) are rejected as usage errors.
parse :: proc(args: []string, allocator: mem.Allocator) -> (cfg: Config, err: Config_Error) {
	opts, oe := parse_options(args, allocator)
	if oe != .None { return {}, oe }
	if opts.clear_cache || opts.has_cycle || opts.has_names || opts.has_directories || opts.all_directories {
		destroy_options(&opts)
		return {}, .Usage
	}
	if !opts.has_files {
		destroy_options(&opts)
		return {}, .Files
	}
	cfg = Config{
		state_dir = opts.state_dir,
		files = opts.files,
		has_budget = opts.has_budget,
		budget_cents = opts.budget_cents,
		refresh_secs = opts.refresh_secs,
		allocator = opts.allocator,
		ident_count = opts.ident_count,
	}
	copy(cfg.device_inodes[:], opts.device_inodes[:])
	// Ownership transfers to cfg; remaining option slices are empty here.
	opts.state_dir = ""
	opts.files = nil
	opts.names = nil
	opts.directories = nil
	destroy_options(&opts)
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
