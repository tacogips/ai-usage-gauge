package gauge_app

import "core:mem"
import "core:slice"
import "core:strings"
import storage "../usage_storage"
import S "../usage_sources"
import SW "../usage_snapshot/windows"

// Mapping between storage.Preferences (disk) and gauge Config/Settings
// (live), startup merge precedence, directory label resolution and
// the pure checked projection query. gauge_app/state.odin stays pure
// and untouched: directory filters and names travel through worker
// request/completion slots, never through the value-copied Job (N3).

tag_of_source :: proc(src: S.Source) -> u8 {
	switch src {
	case .Claude: return storage.SRC_TAG_CLAUDE
	case .Codex: return storage.SRC_TAG_CODEX
	case .Antigravity: return storage.SRC_TAG_ANTIGRAVITY
	}
	return 0
}

source_of_tag :: proc(tag: u8) -> (S.Source, bool) {
	switch tag {
	case storage.SRC_TAG_CLAUDE: return .Claude, true
	case storage.SRC_TAG_CODEX: return .Codex, true
	case storage.SRC_TAG_ANTIGRAVITY: return .Antigravity, true
	}
	return .Claude, false
}

clone_str_a :: proc(s: string, a: mem.Allocator) -> (string, bool) {
	if s == "" { return "", true }
	out, err := strings.clone(s, a)
	return out, err == nil
}

// config_from_file_specs validates a final file list exactly like
// fresh argv input (paths cleaned, duplicates/identities/reserved
// aliases rejected, missing files admitted for scan-time failure).
config_from_file_specs :: proc(specs_in: []File_Spec, state_dir: string, has_budget: bool, budget_cents: u64, refresh_secs: u32, allocator: mem.Allocator) -> (Config, Config_Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	if len(specs_in) == 0 || len(specs_in) > MAX_FILES { return {}, .Files }
	clean_state, cok := clean_abs_path(state_dir, a)
	if !cok { return {}, .State_Dir }
	owned_state := false
	defer if !owned_state { delete(clean_state, a) }
	specs := make([dynamic]File_Spec, 0, len(specs_in), a)
	defer {
		if !owned_state {
			for f in specs {
				if f.path != "" { delete(f.path, a) }
				if f.conversation != "" { delete(f.conversation, a) }
			}
		}
		if specs != nil { delete(specs) }
	}
	for f in specs_in {
		if e := push_file(&specs, f.path, f.source, f.conversation, a); e != .None { return {}, e }
	}
	lock_alias, alias_err := strings.concatenate({clean_state, "gauge.lock" if clean_state == "/" else "/gauge.lock"}, a)
	if alias_err != nil { return {}, .Allocation }
	defer delete(lock_alias, a)
	reserved := [3]string{PREFS_BASENAME, INDEX_BASENAME, "gauge.lock"}
	idents: [MAX_FILES][2]u64
	ident_count := 0
	for idx in 0 ..< len(specs) {
		for j in idx + 1 ..< len(specs) {
			if specs[idx].path == specs[j].path { return {}, .Path }
		}
		if specs[idx].path == lock_alias { return {}, .Path }
		// Reserved-name aliases under the state dir (incl. case variants).
		for rn in reserved {
			if path_parent_eq(specs[idx].path, clean_state) && basename_eq_ci(basename_of_path(specs[idx].path), rn) {
				return {}, .Path
			}
			stem := stage_stem(rn)
			if path_parent_eq(specs[idx].path, clean_state) && strings.has_prefix(basename_of_path(specs[idx].path), stem) {
				return {}, .Path
			}
		}
		dev, ino, typ, exists, alloc_failed := path_identity(specs[idx].path, a)
		if alloc_failed { return {}, .Allocation }
		if exists {
			if typ != .Regular { return {}, .Path }
			idents[idx] = {dev, ino}
			if dev != 0 || ino != 0 {
				for k in 0 ..< idx {
					if idents[k][0] == dev && idents[k][1] == ino && dev != 0 { return {}, .Path }
				}
			}
			ident_count = idx + 1
		}
	}
	files, ferr := make([]File_Spec, len(specs), a)
	if ferr != nil { return {}, .Allocation }
	copy(files, specs[:])
	owned_state = true
	cfg := Config{
		state_dir = clean_state,
		files = files,
		has_budget = has_budget,
		budget_cents = budget_cents,
		refresh_secs = refresh_secs,
		allocator = a,
		ident_count = ident_count,
	}
	copy(cfg.device_inodes[:], idents[:])
	return cfg, .None
}

PREFS_BASENAME :: "preferences.bin"
INDEX_BASENAME :: "sessions.bin"

basename_of_path :: proc(p: string) -> string {
	start := 0
	for i in 0 ..< len(p) { if p[i] == '/' { start = i + 1 } }
	return p[start:]
}

path_parent_eq :: proc(path, dir: string) -> bool {
	base := basename_of_path(path)
	if len(path) < len(base) { return false }
	parent := path[:len(path) - len(base) - 1] if len(path) > len(base) else ""
	if parent == "" && len(path) > len(base) { parent = "/" }
	return parent == dir
}

basename_eq_ci :: proc(a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		ca, cb := a[i], b[i]
		if ca >= 'A' && ca <= 'Z' { ca += 32 }
		if cb >= 'A' && cb <= 'Z' { cb += 32 }
		if ca != cb { return false }
	}
	return true
}

stage_stem :: proc(rn: string) -> string {
	switch rn {
	case PREFS_BASENAME: return storage.Stage_Prefix_Prefs
	case INDEX_BASENAME: return storage.Stage_Prefix_Index
	case "gauge.lock": return ".gauge-stage-"
	}
	return ".gauge-stage-"
}

config_from_preferences :: proc(p: ^storage.Preferences, state_dir: string, allocator: mem.Allocator) -> (Config, Config_Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	specs := make([dynamic]File_Spec, 0, len(p.files), a)
	defer delete(specs)
	for f in p.files {
		src, ok := source_of_tag(f.source_tag)
		if !ok { return {}, .Files }
		if append(&specs, File_Spec{path = f.path, source = src, conversation = f.conversation}) == 0 {
			return {}, .Allocation
		}
	}
	return config_from_file_specs(specs[:], state_dir, p.has_budget, p.budget_cents, p.refresh_secs, a)
}

settings_from_preferences :: proc(p: ^storage.Preferences, configured: u32) -> Settings {
	s := default_settings(configured)
	s.has_budget = p.has_budget
	s.budget_cents = p.budget_cents
	s.cycle = .Weekly if p.cycle_tag == storage.CYCLE_TAG_WEEKLY else .Daily
	s.refresh_secs = p.refresh_secs
	s.pie_mask = normalize_pie_mask(p.pie_mask)
	s.ratio_mask = normalize_ratio_mask(p.ratio_mask)
	s.show_cost = p.show_cost
	s.cost_only = p.cost_only
	s.enabled_mask = p.enabled_mask & configured & SRC_ALL_BITS
	s.login = .Unavailable // never persisted, never set from storage
	return s
}

// build_preferences_owned deep-clones cfg+settings+names+dirs into a
// storage.Preferences owned by `allocator` (destroy_preferences).
// names/dirs are borrowed inputs and must already be sorted unique.
build_preferences_owned :: proc(cfg: ^Config, settings: Settings, names: []storage.Name_Pair, dirs: []string, allocator: mem.Allocator) -> (storage.Preferences, bool) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	p: storage.Preferences
	fail := true
	defer if fail { storage.destroy_preferences(&p, a) }
	p.files, _ = make([]storage.File_Tuple, len(cfg.files), a)
	if len(cfg.files) > 0 && p.files == nil { return {}, false }
	for f, i in cfg.files {
		p.files[i].source_tag = tag_of_source(f.source)
		path_ok, pok := clone_str_a(f.path, a)
		conv_ok, cok := clone_str_a(f.conversation, a)
		p.files[i].path = path_ok
		p.files[i].conversation = conv_ok
		if !pok || !cok { return {}, false }
	}
	p.enabled_mask = settings.enabled_mask
	p.has_budget = settings.has_budget
	p.budget_cents = settings.budget_cents if settings.has_budget else 0
	p.cycle_tag = storage.CYCLE_TAG_WEEKLY if settings.cycle == .Weekly else storage.CYCLE_TAG_DAILY
	p.refresh_secs = settings.refresh_secs
	p.pie_mask = settings.pie_mask
	p.ratio_mask = settings.ratio_mask
	p.show_cost = settings.show_cost
	p.cost_only = settings.cost_only
	if len(names) > 0 {
		p.names, _ = make([]storage.Name_Pair, len(names), a)
		if p.names == nil { return {}, false }
		for n, i in names {
			d, dok := clone_str_a(n.directory, a)
			l, lok := clone_str_a(n.label, a)
			p.names[i] = storage.Name_Pair{directory = d, label = l}
			if !dok || !lok { return {}, false }
		}
	}
	if len(dirs) > 0 {
		p.directories, _ = make([]string, len(dirs), a)
		if p.directories == nil { return {}, false }
		for d, i in dirs {
			s, sok := clone_str_a(d, a)
			p.directories[i] = s
			if !sok { return {}, false }
		}
	}
	fail = false
	return p, true
}

// clone_names_dirs deep-clones a stored names/dirs pair for app ownership.
clone_names_dirs :: proc(names: []storage.Name_Pair, dirs: []string, allocator: mem.Allocator) -> ([]storage.Name_Pair, []string, bool) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	out_names: []storage.Name_Pair
	out_dirs: []string
	fail := true
	defer if fail {
		for n in out_names {
			if n.directory != "" { delete(n.directory, a) }
			if n.label != "" { delete(n.label, a) }
		}
		if out_names != nil { delete(out_names, a) }
		for d in out_dirs { if d != "" { delete(d, a) } }
		if out_dirs != nil { delete(out_dirs, a) }
	}
	if len(names) > 0 {
		out_names, _ = make([]storage.Name_Pair, len(names), a)
		if out_names == nil { return nil, nil, false }
		for n, i in names {
			d, dok := clone_str_a(n.directory, a)
			l, lok := clone_str_a(n.label, a)
			out_names[i] = storage.Name_Pair{directory = d, label = l}
			if !dok || !lok { return nil, nil, false }
		}
	}
	if len(dirs) > 0 {
		out_dirs, _ = make([]string, len(dirs), a)
		if out_dirs == nil { return nil, nil, false }
		for d, i in dirs {
			s, sok := clone_str_a(d, a)
			out_dirs[i] = s
			if !sok { return nil, nil, false }
		}
	}
	fail = false
	return out_names, out_dirs, true
}

free_names_dirs :: proc(names: []storage.Name_Pair, dirs: []string, allocator: mem.Allocator) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	for n in names {
		if n.directory != "" { delete(n.directory, a) }
		if n.label != "" { delete(n.label, a) }
	}
	if names != nil { delete(names, a) }
	for d in dirs { if d != "" { delete(d, a) } }
	if dirs != nil { delete(dirs, a) }
}

// --- startup merge ------------------------------------------------------------

tuple_less :: proc(a, b: storage.File_Tuple) -> bool {
	if a.source_tag != b.source_tag { return a.source_tag < b.source_tag }
	if a.path != b.path { return a.path < b.path }
	return a.conversation < b.conversation
}

tuples_equal_sorted :: proc(a, b: []storage.File_Tuple) -> bool {
	if len(a) != len(b) { return false }
	ac := make([]storage.File_Tuple, len(a), context.temp_allocator)
	bc := make([]storage.File_Tuple, len(b), context.temp_allocator)
	copy(ac, a)
	copy(bc, b)
	slice.sort_by(ac, proc(x, y: storage.File_Tuple) -> bool { return tuple_less(x, y) })
	slice.sort_by(bc, proc(x, y: storage.File_Tuple) -> bool { return tuple_less(x, y) })
	for i in 0 ..< len(ac) {
		if ac[i] != bc[i] { return false }
	}
	return true
}

names_equal :: proc(a, b: []storage.Name_Pair) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		if a[i] != b[i] { return false }
	}
	return true
}

dirs_equal :: proc(a, b: []string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		if a[i] != b[i] { return false }
	}
	return true
}

settings_durable_differs :: proc(a, b: Settings) -> bool {
	return a.has_budget != b.has_budget || a.budget_cents != b.budget_cents ||
		a.cycle != b.cycle || a.refresh_secs != b.refresh_secs ||
		a.pie_mask != b.pie_mask || a.ratio_mask != b.ratio_mask ||
		a.show_cost != b.show_cost || a.cost_only != b.cost_only ||
		a.enabled_mask != b.enabled_mask
}

// merge_startup applies Defaults < stored < explicitly-present CLI.
// `loaded` is nil exactly when preferences were Missing. On success
// cfg/settings/names/dirs are owned by the caller; `changed` reports
// whether the merged record differs semantically from storage (or
// storage was absent), i.e. whether startup must save.
merge_startup :: proc(opts: ^Options, loaded: ^storage.Preferences, allocator: mem.Allocator) -> (cfg: Config, settings: Settings, names: []storage.Name_Pair, dirs: []string, changed: bool, err: Config_Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	fail_cfg := true
	defer if fail_cfg { destroy_config(&cfg); cfg = {} }
	fail_nd := true
	defer if fail_nd { free_names_dirs(names, dirs, a); names = nil; dirs = nil }

	// --- file selection ---
	specs: [dynamic]File_Spec
	specs.allocator = context.temp_allocator
	selection_changed := false
	if opts.has_files {
		for f in opts.files { append(&specs, f) }
		if loaded != nil {
			loaded_tuples := make([dynamic]storage.File_Tuple, 0, len(loaded.files), context.temp_allocator)
			for f in loaded.files { append(&loaded_tuples, f) }
			opt_tuples := make([dynamic]storage.File_Tuple, 0, len(specs), context.temp_allocator)
			for f in specs { append(&opt_tuples, storage.File_Tuple{source_tag = tag_of_source(f.source), path = f.path, conversation = f.conversation}) }
			selection_changed = !tuples_equal_sorted(opt_tuples[:], loaded_tuples[:])
			delete(loaded_tuples)
			delete(opt_tuples)
		} else {
			selection_changed = true
		}
	} else if loaded != nil {
		for f in loaded.files {
			src, ok := source_of_tag(f.source_tag)
			if !ok { err = .Files; return }
			append(&specs, File_Spec{path = f.path, source = src, conversation = f.conversation})
		}
	} else {
		err = .Files
		return
	}

	// --- scalar fields ---
	configured: u32
	for f in specs { configured |= source_bit_of(f.source) }
	def := default_settings(configured)
	settings = def
	if loaded != nil {
		settings = settings_from_preferences(loaded, configured)
	}
	if opts.has_budget {
		settings.has_budget = true
		settings.budget_cents = opts.budget_cents
	}
	if opts.has_refresh { settings.refresh_secs = opts.refresh_secs }
	if opts.has_cycle { settings.cycle = opts.cycle }
	// Enabled mask: identical selection preserves; changed selection
	// enables all new kinds; omitted selection restores stored.
	if opts.has_files && selection_changed {
		settings.enabled_mask = configured & SRC_ALL_BITS
	} else if loaded != nil {
		settings.enabled_mask = loaded.enabled_mask & configured & SRC_ALL_BITS
	} else {
		settings.enabled_mask = configured & SRC_ALL_BITS
	}
	if settings.enabled_mask == 0 { err = .Files; return }

	c, ce := config_from_file_specs(specs[:], opts.state_dir, settings.has_budget, settings.budget_cents, settings.refresh_secs, a)
	if ce != .None { err = ce; return }
	cfg = c
	settings.refresh_secs = cfg.refresh_secs
	settings.has_budget = cfg.has_budget
	settings.budget_cents = cfg.budget_cents

	// --- names: stored, then CLI pairs (trim/delete via storage, N5) ---
	work_names := make([dynamic]storage.Name_Pair, 0, 16, a)
	work_owned := true
	defer {
		if work_owned {
			for n in work_names {
				if n.directory != "" { delete(n.directory, a) }
				if n.label != "" { delete(n.label, a) }
			}
		}
		delete(work_names)
	}
	if loaded != nil {
		for n in loaded.names {
			d, dok := clone_str_a(n.directory, a)
			l, lok := clone_str_a(n.label, a)
			if !dok || !lok { err = .Allocation; return }
			append(&work_names, storage.Name_Pair{directory = d, label = l})
		}
	}
	for raw in opts.names {
		label, is_delete, le := storage.prepare_directory_label(raw.label, a)
		if le != .None { err = .Usage; return }
		found := -1
		for n, i in work_names { if n.directory == raw.directory { found = i; break } }
		if is_delete {
			if found >= 0 {
				delete(work_names[found].directory, a)
				delete(work_names[found].label, a)
				ordered_remove(&work_names, found)
			}
			continue
		}
		owned_dir := ""
		if found >= 0 {
			delete(work_names[found].label, a)
			work_names[found].label = label
		} else {
			owned_dir, _ = clone_str_a(raw.directory, a)
			if append(&work_names, storage.Name_Pair{directory = owned_dir, label = label}) == 0 {
				delete(owned_dir, a)
				delete(label, a)
				err = .Allocation
				return
			}
		}
	}
	slice.sort_by(work_names[:], proc(x, y: storage.Name_Pair) -> bool { return x.directory < y.directory })
	if len(work_names) > 0 {
		names, _ = make([]storage.Name_Pair, len(work_names), a)
		if names == nil { err = .Allocation; return }
		copy(names, work_names[:])
		// Transfer string ownership to `names`; array copy only.
		for i in 0 ..< len(work_names) { work_names[i] = {} }
		work_owned = false
	}

	// --- directory selection ---
	if opts.all_directories {
		// empty set: clear stale filters
	} else if opts.has_directories {
		tmp := make([dynamic]string, 0, len(opts.directories), context.temp_allocator)
		for d in opts.directories { append(&tmp, d) }
		slice.sort(tmp[:])
		if len(tmp) > 0 {
			dirs, _ = make([]string, len(tmp), a)
			if dirs == nil && len(tmp) > 0 { err = .Allocation; return }
			for d, i in tmp { dirs[i], _ = clone_str_a(d, a) }
		}
		delete(tmp)
	} else if opts.has_files && selection_changed {
		// Changed selection clears stale filters unless respecified.
	} else if loaded != nil && len(loaded.directories) > 0 {
		dirs, _ = make([]string, len(loaded.directories), a)
		if dirs == nil { err = .Allocation; return }
		for d, i in loaded.directories { dirs[i], _ = clone_str_a(d, a) }
	}

	// --- changed? ---
	if loaded == nil {
		changed = true
	} else {
		ls := settings_from_preferences(loaded, configured)
		// Only compare durable fields against the loaded record's own
		// configured mask interpretation.
		changed = selection_changed ||
			ls.has_budget != settings.has_budget || ls.budget_cents != settings.budget_cents ||
			ls.cycle != settings.cycle || ls.refresh_secs != settings.refresh_secs ||
			ls.pie_mask != settings.pie_mask || ls.ratio_mask != settings.ratio_mask ||
			ls.show_cost != settings.show_cost || ls.cost_only != settings.cost_only ||
			ls.enabled_mask != settings.enabled_mask ||
			!names_equal(names, loaded.names) || !dirs_equal(dirs, loaded.directories)
	}
	fail_cfg = false
	fail_nd = false
	return cfg, settings, names, dirs, changed, .None
}

ordered_remove :: proc(names: ^[dynamic]storage.Name_Pair, idx: int) {
	names[idx] = names[len(names) - 1]
	pop(names)
}

// --- labels + summary -----------------------------------------------------------

directory_label :: proc(names: []storage.Name_Pair, directory: string, allocator: mem.Allocator) -> string {
	out, err := storage.display_name(names, directory, allocator)
	if err != .None {
		cloned, _ := clone_str_a(storage.basename_of(directory), allocator)
		return cloned
	}
	return out
}

clip_utf8 :: proc(s: string, max_bytes: int) -> string {
	if len(s) <= max_bytes { return s }
	cut := max_bytes
	// Back off to a UTF-8 leading byte boundary (N7).
	for cut > 0 && (s[cut] & 0xC0) == 0x80 { cut -= 1 }
	return s[:cut]
}

// selected_directory_summary: first selected label plus remaining
// count, clipped on a UTF-8 boundary to MAX_REASON_BYTES (N7).
selected_directory_summary :: proc(names: []storage.Name_Pair, dirs: []string, allocator: mem.Allocator) -> string {
	if len(dirs) == 0 { return "" }
	a := allocator
	if a.procedure == nil { a = context.allocator }
	first := directory_label(names, dirs[0], a)
	text := first
	owns_text := true
	if len(dirs) > 1 {
		suffix, serr := strings.concatenate({first, " +", int_to_decimal_g(len(dirs) - 1), " more"}, a)
		if serr == nil {
			delete(first, a)
			text = suffix
		} else {
			text = first
		}
	}
	clipped := clip_utf8(text, MAX_REASON_BYTES)
	out, _ := strings.clone(clipped, a)
	if owns_text { delete(text, a) }
	return out
}

int_to_decimal_g :: proc(n: int) -> string {
	buf: [16]u8
	pos := len(buf)
	v := n
	if v == 0 { pos -= 1; buf[pos] = '0' }
	for v > 0 {
		pos -= 1
		buf[pos] = u8('0' + v % 10)
		v /= 10
	}
	out, _ := strings.clone(string(buf[pos:]), context.temp_allocator)
	return out
}

// --- checked projection query -----------------------------------------------------

Query_Totals :: struct {
	input: u64,
	output: u64,
	creation: u64,
	read: u64,
	total_tokens: u64,
	cost: SW.Decimal,
	cells: int,
}

agent_source_bit :: proc(agent: string) -> u32 {
	if strings.has_prefix(agent, "claude") { return SRC_CLAUDE_BIT }
	if strings.has_prefix(agent, "codex") { return SRC_CODEX_BIT }
	if strings.has_prefix(agent, "agy") { return SRC_AGY_BIT }
	return 0
}

// query_projection sums accepted 90-cell projections over a half-open
// UTC ordinal range [first_ord, end_ord) with a source mask. Pure and
// checked: invalid bounds, unavailable projections and overflow
// return ok=false. Shares lane summation with worker conservation.
query_projection :: proc(proj: ^Projection, first_ord, end_ord: i64, source_mask: u32) -> (Query_Totals, bool) {
	tot: Query_Totals
	if proj == nil || proj.cell_count < 0 || proj.cell_count > MAX_CELLS { return {}, false }
	if first_ord >= end_ord { return {}, false }
	window_first := floor_div(proj.sel_start.secs, 86400)
	window_end := floor_div(proj.sel_end.secs, 86400)
	// sel_end is itself a day boundary (tomorrow midnight): exclusive.
	if first_ord < window_first || end_ord > window_end { return {}, false }
	if end_ord - first_ord > DAYS { return {}, false }
	if source_mask == 0 || source_mask & ~SRC_ALL_BITS != 0 { return {}, false }
	for ci in 0 ..< proj.cell_count {
		c := proj.cells[ci]
		if c.date_ordinal < first_ord || c.date_ordinal >= end_ord { continue }
		bit := agent_source_bit(string(c.agent[:c.agent_len]))
		if bit == 0 || source_mask & bit == 0 { continue }
		v1, ok1 := add_u64(tot.input, c.input)
		v2, ok2 := add_u64(tot.output, c.output)
		v3, ok3 := add_u64(tot.creation, c.creation)
		v4, ok4 := add_u64(tot.read, c.read)
		v5, ok5 := add_u64(tot.total_tokens, c.total_tokens)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 { return {}, false }
		tot.input, tot.output, tot.creation, tot.read, tot.total_tokens = v1, v2, v3, v4, v5
		added, aerr := SW.decimal_add(tot.cost, c.cost)
		if aerr != .None { return {}, false }
		tot.cost = added
		tot.cells += 1
	}
	return tot, true
}
