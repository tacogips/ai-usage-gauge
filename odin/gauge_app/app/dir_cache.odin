#+build darwin
package main

// Full-directory streaming usage scanner with persistent on-disk per-file
// incremental cache (`usage-cache-v2.bin`).
// Scans ALL Claude (~/.claude/projects), Codex (~/.codex/sessions), and
// Antigravity (~/.gemini/antigravity-cli) JSONL logs within the active
// lookback window (no 128-file cap, no 64 MiB skip), caching per-file
// 15-minute buckets by (dev, ino, size, mtime) so subsequent refreshes only
// parse newly created or appended files.
// Known limit: the custom-hours cycle works on those 15-minute buckets, so the
// oldest partial bucket is excluded from the rolling spend.

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import p "core:sys/posix"
import gauge ".."
import S "../../usage_sources"
import snap "../../usage_snapshot"
import SW "../../usage_snapshot/windows"

CACHE_MAGIC   :: u32(0x47554332) // "GUC2"
CACHE_VERSION :: u32(2)
CACHE_FILE    :: "usage-cache-v2.bin"
// Lookback window for directory walking: 37 days + 2 days buffer.
CACHE_LOOKBACK_SECS :: i64(39 * 86400)

// Fold sentinels. Real model ids stop at 65534 and machine ids at 16, so
// neither can collide. The names are never interned (they would be cached).
FOLD_MODEL_OTHER   :: max(u16)
FOLD_MACHINE_ALL   :: max(u16)
FOLD_MODEL_NAME    :: "other"
FOLD_MACHINE_NAME  :: "(all machines)"
FOLD_LEVELS        :: 5
FOLD_TOP_DIRS      :: 12
FOLD_TOP_MODELS    :: 8

DIR_NAMES_FILE        :: "directory-names-v1.json"
DIR_LABEL_MAX_ENTRIES :: 512
DIR_LABEL_MAX_CHARS   :: 200

File_Key :: struct {
	dev:        u64,
	ino:        u64,
	size:       i64,
	mtime_sec:  i64,
	mtime_nsec: i64,
}

Cached_Bucket :: struct {
	bucket_15m: i64,  // UTC 15-minute slot start (seconds)
	source:     u8,   // 0=Claude, 1=Codex, 2=Antigravity
	model_id:   u16,  // index into Dir_Cache.models
	dir_id:     u16,  // index into Dir_Cache.dirs (0 = absent)
	effort_id:  u16,  // index into Dir_Cache.efforts (0 = absent)
	input:      u64,
	output:     u64,
	creation:   u64,
	read:       u64,
	cost_pico:  u128, // exact cost in 1e-12 USD
}

File_Entry :: struct {
	key:       File_Key,
	source:    u8,
	has_quota: bool,
	quota:     S.Codex_Quota,
	buckets:   [dynamic]Cached_Bucket,
	resume:    S.Codex_Resume,
}

Cached_Dir_File :: struct {
	path:    string,
	key:     File_Key,
	source:  S.Source,
	machine: u16,
}

Cached_Dir :: struct {
	dir_key:    string,
	mtime_sec:  i64,
	mtime_nsec: i64,
	subdirs:    [dynamic]string,
	files:      [dynamic]Cached_Dir_File,
}

Dir_Label_Key :: struct {
	machine: string, // "" = every machine
	dir:     string, // shortened directory text
}

Dir_Labels :: struct {
	stamp:  Override_Stamp,
	ready:  bool,                     // arena is initialized
	arena:  mem.Dynamic_Arena,        // owns every string
	by_key: map[Dir_Label_Key]string, // backed by Dir_Cache.allocator, never the arena
}

Dir_Cache :: struct {
	allocator:  mem.Allocator,
	home:       string,
	state_dir:  string,
	cache_path: string,
	loaded:     bool,
	dirty:      bool,
	clear_req:  u32, // atomic flag set by UI thread to clear cache on next worker scan
	models:     [dynamic]string,
	model_idx:  map[string]u16,
	dirs:       [dynamic]string, // index 0 = ""
	dir_idx:    map[string]u16,
	efforts:    [dynamic]string, // index 0 = ""
	effort_idx: map[string]u16,
	files:      map[u128]File_Entry, // keyed by (dev << 64) | ino
	dir_trees:  [4]map[string]Cached_Dir, // 0=Claude, 1=Codex, 2=Antigravity, 3=Remote
	alloc_lock: Locked_Alloc_State,
	labels:     Dir_Labels,          // worker thread only
	remote:     ^Remote_Worker,      // borrowed; nil = no remote sync
}

dir_cache_init :: proc(dc: ^Dir_Cache, home, state_dir: string, a: mem.Allocator) {
	dc.allocator = a
	dc.home, _ = strings.clone(home, a)
	dc.state_dir, _ = strings.clone(state_dir, a)
	dc.cache_path = fmt.aprintf("%s/%s", state_dir, CACHE_FILE, allocator = a)
	dc.models.allocator = a
	dc.model_idx.allocator = a
	dc.dirs.allocator = a
	dc.dir_idx.allocator = a
	dc.efforts.allocator = a
	dc.effort_idx.allocator = a
	dc.files.allocator = a
	for i in 0 ..< len(dc.dir_trees) {
		dc.dir_trees[i].allocator = a
	}
	append(&dc.dirs, "")
	dc.dir_idx[""] = 0
	append(&dc.efforts, "")
	dc.effort_idx[""] = 0
}

dir_cache_request_clear :: proc(dc: ^Dir_Cache) {
	if dc == nil { return }
	sync.atomic_store(&dc.clear_req, 1)
}

@(private = "package")
dir_cache_reset_entries :: proc(dc: ^Dir_Cache) {
	a := dc.allocator
	for _, &fe in dc.files {
		delete(fe.buckets)
	}
	clear(&dc.files)
	dir_tree_clear(dc)
	for m in dc.models { delete(m, a) }
	clear(&dc.models)
	clear(&dc.model_idx)
	for d, i in dc.dirs { if i > 0 { delete(d, a) } }
	clear(&dc.dirs)
	clear(&dc.dir_idx)
	append(&dc.dirs, "")
	dc.dir_idx[""] = 0
	for e, i in dc.efforts { if i > 0 { delete(e, a) } }
	clear(&dc.efforts)
	clear(&dc.effort_idx)
	append(&dc.efforts, "")
	dc.effort_idx[""] = 0
	dc.loaded = true
	dc.dirty = true
	if len(dc.cache_path) > 0 {
		if cpath, err := strings.clone_to_cstring(dc.cache_path, a); err == nil {
			_ = p.unlink(cpath)
			delete(cpath, a)
		}
	}
}

dir_cache_destroy :: proc(dc: ^Dir_Cache) {
	a := dc.allocator
	if a.procedure == nil { return }
	for _, &fe in dc.files {
		delete(fe.buckets)
	}
	delete(dc.files)
	dir_tree_clear(dc)
	for i in 0 ..< len(dc.dir_trees) {
		delete(dc.dir_trees[i])
	}
	for m in dc.models {
		delete(m, a)
	}
	delete(dc.models)
	delete(dc.model_idx)
	for d, i in dc.dirs { if i > 0 { delete(d, a) } }
	delete(dc.dirs)
	delete(dc.dir_idx)
	for e, i in dc.efforts { if i > 0 { delete(e, a) } }
	delete(dc.efforts)
	delete(dc.effort_idx)
	dir_labels_destroy(&dc.labels, a)
	if len(dc.home) > 0 { delete(dc.home, a) }
	if len(dc.state_dir) > 0 { delete(dc.state_dir, a) }
	if len(dc.cache_path) > 0 { delete(dc.cache_path, a) }
	dc^ = {}
}

@(private = "package")
file_id_of :: proc(dev, ino: u64) -> u128 {
	return (u128(dev) << 64) | u128(ino)
}

@(private = "package")
intern_model :: proc(dc: ^Dir_Cache, name: string) -> (u16, bool) {
	if id, ok := dc.model_idx[name]; ok { return id, true }
	if len(dc.models) >= int(max(u16)) { return 0, false }
	cloned, err := strings.clone(name, dc.allocator)
	if err != nil { return 0, false }
	id := u16(len(dc.models))
	append(&dc.models, cloned)
	dc.model_idx[cloned] = id
	return id, true
}

// Shorten a full filesystem path to its last two non-empty segments (e.g.,
// "/Users/me/gits/org/repo" -> "org/repo") for clean sidebar display and
// compact caching. The 120-byte cap never splits a UTF-8 character.
shorten_directory :: proc(raw: string) -> string {
	s := strings.trim_space(raw)
	for len(s) > 1 && s[len(s) - 1] == '/' { s = s[:len(s) - 1] }
	if len(s) == 0 { return "" }
	slashes := 0
	start := 0
	for i := len(s) - 1; i >= 0; i -= 1 {
		if s[i] == '/' {
			slashes += 1
			if slashes == 2 {
				start = i + 1
				break
			}
		}
	}
	out := s[start:]
	if len(out) > 120 {
		out = out[len(out) - 120:]
		for len(out) > 0 && (out[0] & 0xC0) == 0x80 { out = out[1:] }
	}
	return out
}

@(private = "package")
intern_dir :: proc(dc: ^Dir_Cache, raw: string) -> u16 {
	name := shorten_directory(raw)
	if len(name) == 0 { return 0 }
	if id, ok := dc.dir_idx[name]; ok { return id }
	if len(dc.dirs) >= int(max(u16)) { return 0 }
	cloned, err := strings.clone(name, dc.allocator)
	if err != nil { return 0 }
	id := u16(len(dc.dirs))
	append(&dc.dirs, cloned)
	dc.dir_idx[cloned] = id
	return id
}

@(private = "package")
intern_effort :: proc(dc: ^Dir_Cache, raw: string) -> u16 {
	name := strings.trim_space(raw)
	if len(name) == 0 || len(name) > int(gauge.IDENTITY_EFFORT_BYTES) { return 0 }
	if id, ok := dc.effort_idx[name]; ok { return id }
	if len(dc.efforts) >= int(max(u16)) { return 0 }
	cloned, err := strings.clone(name, dc.allocator)
	if err != nil { return 0 }
	id := u16(len(dc.efforts))
	append(&dc.efforts, cloned)
	dc.effort_idx[cloned] = id
	return id
}

@(private = "package")
decimal_to_pico :: proc(d: SW.Decimal) -> u128 {
	if d.neg || d.mag == 0 { return 0 }
	v := d.mag
	if d.scale < 12 {
		for _ in 0 ..< (12 - d.scale) { v *= 10 }
	} else if d.scale > 12 {
		for _ in 0 ..< (d.scale - 12) { v /= 10 }
	}
	return v
}

@(private = "package")
pico_to_decimal :: proc(pico: u128) -> SW.Decimal {
	if pico == 0 { return {} }
	m := pico
	s := u8(12)
	for s > 0 && m % 10 == 0 {
		m /= 10
		s -= 1
	}
	return SW.Decimal{mag = m, scale = s}
}

// ---- Per-file Streaming Parse -> 15m Buckets --------------------------------

@(private = "package")
Bucket_Key :: struct {
	bucket_15m: i64,
	source:     u8,
	model_id:   u16,
	dir_id:     u16,
	effort_id:  u16,
}

@(private = "package")
Emit_Ctx :: struct {
	dc:      ^Dir_Cache,
	buckets: ^map[Bucket_Key]Cached_Bucket,
	scratch: mem.Allocator,
}

@(private = "package")
on_stream_event :: proc(raw: rawptr, ev: S.Stream_Event) {
	ec := (^Emit_Ctx)(raw)
	mid, ok := intern_model(ec.dc, ev.model)
	if !ok { return }
	did := intern_dir(ec.dc, ev.directory)
	eid := intern_effort(ec.dc, ev.effort)
	priced, perr := snap.price_event(
		ev.source, ev.model, ev.timestamp_secs,
		ev.input, ev.output, ev.cache_creation, ev.cache_read, ev.cache_5m, ev.cache_1h,
		snap.RateBook{}, ec.scratch,
	)
	cost_pico := decimal_to_pico(priced.cost) if (perr == .None && !priced.unpriced) else 0
	b15 := SW.floor_div_i64(ev.timestamp_secs, 900) * 900
	k := Bucket_Key{bucket_15m = b15, source = u8(ev.source), model_id = mid, dir_id = did, effort_id = eid}
	if cur, exists := &ec.buckets^[k]; exists {
		cur.input += ev.input
		cur.output += ev.output
		cur.creation += ev.cache_creation
		cur.read += ev.cache_read
		cur.cost_pico += cost_pico
	} else {
		ec.buckets^[k] = Cached_Bucket{
			bucket_15m = b15,
			source     = u8(ev.source),
			model_id   = mid,
			dir_id     = did,
			effort_id  = eid,
			input      = ev.input,
			output     = ev.output,
			creation   = ev.cache_creation,
			read       = ev.cache_read,
			cost_pico  = cost_pico,
		}
	}
}

@(private = "package")
source_agent_name :: proc(src: u8) -> string {
	switch S.Source(src) {
	case .Claude: return "claude"
	case .Codex: return "codex"
	case .Antigravity: return "antigravity"
	}
	return "unknown"
}

// ---- Shared fold plan -------------------------------------------------------

@(private = "package")
Agg_Key :: struct {
	slot:       i64, // date_ordinal (daily) or local_bucket_15m (subday)
	machine_id: u16, // index into machine_names (0 = "local")
	source:     u8,
	model_id:   u16,
	dir_id:     u16,
	effort_id:  u16,
}

@(private = "package")
Agg_Val :: struct {
	input:     u64,
	output:    u64,
	creation:  u64,
	read:      u64,
	cost_pico: u128,
}

@(private = "package")
Cell_Sort_Item :: struct {
	key: Agg_Key,
	val: Agg_Val,
}

@(private = "package")
Rank :: struct {
	id:   u16,
	cost: u128,
}

@(private = "package")
agg_add :: proc(m: ^map[Agg_Key]Agg_Val, k: Agg_Key, v: Agg_Val) {
	if cur, ok := &m^[k]; ok {
		cur.input += v.input
		cur.output += v.output
		cur.creation += v.creation
		cur.read += v.read
		cur.cost_pico += v.cost_pico
	} else {
		m^[k] = v
	}
}

// The `limit` costliest ids; ties break by id so the result never depends on
// map iteration order.
@(private = "package")
keep_costliest :: proc(totals: map[u16]u128, limit: int, scratch: mem.Allocator) -> (keep: map[u16]bool) {
	list: [dynamic]Rank
	list.allocator = scratch
	for id, cost in totals { append(&list, Rank{id, cost}) }
	slice.sort_by(list[:], proc(a, b: Rank) -> bool {
		if a.cost != b.cost { return a.cost > b.cost }
		return a.id < b.id
	})
	keep.allocator = scratch
	for i in 0 ..< min(len(list), limit) { keep[list[i].id] = true }
	return
}

// One level applied to one key. Levels accumulate: 1 keeps the top
// directories, 2 drops directories and efforts, 3 keeps the top models,
// 4 folds every model and machine.
@(private = "package")
fold_key :: proc(k: Agg_Key, level: int, keep_dir, keep_model: map[u16]bool) -> Agg_Key {
	nk := k
	if level >= 1 && nk.dir_id != 0 && nk.dir_id not_in keep_dir { nk.dir_id = 0 }
	if level >= 2 {
		nk.dir_id = 0
		nk.effort_id = 0
	}
	if level >= 3 && nk.model_id not_in keep_model { nk.model_id = FOLD_MODEL_OTHER }
	if level >= 4 {
		nk.model_id = FOLD_MODEL_OTHER
		nk.machine_id = FOLD_MACHINE_ALL
	}
	return nk
}

// Rebuild from the original map and order the result deterministically by
// (slot, source, model_id, dir_id, effort_id, machine_id).
@(private = "package")
fold_items :: proc(m: map[Agg_Key]Agg_Val, level: int, keep_dir, keep_model: map[u16]bool, scratch: mem.Allocator) -> []Cell_Sort_Item {
	folded: map[Agg_Key]Agg_Val
	folded.allocator = scratch
	for k, v in m { agg_add(&folded, fold_key(k, level, keep_dir, keep_model), v) }
	list: [dynamic]Cell_Sort_Item
	list.allocator = scratch
	reserve(&list, len(folded))
	for k, v in folded { append(&list, Cell_Sort_Item{k, v}) }
	slice.sort_by(list[:], proc(a, b: Cell_Sort_Item) -> bool {
		if a.key.slot != b.key.slot { return a.key.slot < b.key.slot }
		if a.key.source != b.key.source { return a.key.source < b.key.source }
		if a.key.model_id != b.key.model_id { return a.key.model_id < b.key.model_id }
		if a.key.dir_id != b.key.dir_id { return a.key.dir_id < b.key.dir_id }
		if a.key.effort_id != b.key.effort_id { return a.key.effort_id < b.key.effort_id }
		return a.key.machine_id < b.key.machine_id
	})
	return list[:]
}

// Pack every item or report failure; nothing is ever silently dropped.
// `count` must be proj.cell_count or proj.subday_count so that interning finds
// the strings already packed.
@(private = "package")
pack_cells :: proc(
	dc: ^Dir_Cache,
	proj: ^gauge.Projection,
	items: []Cell_Sort_Item,
	out: []gauge.Cell,
	count: ^int,
	machine_ids, machine_names: []string,
) -> bool {
	for item in items {
		if count^ >= len(out) { return false }
		mach := gauge.MACHINE
		mach_id := gauge.MACHINE
		if item.key.machine_id == FOLD_MACHINE_ALL {
			mach = FOLD_MACHINE_NAME
		} else if int(item.key.machine_id) < len(machine_names) {
			mach = machine_names[item.key.machine_id]
			mach_id = machine_ids[item.key.machine_id]
		}
		mname := "unknown"
		if item.key.model_id == FOLD_MODEL_OTHER {
			mname = FOLD_MODEL_NAME
		} else if int(item.key.model_id) < len(dc.models) {
			stored := dc.models[item.key.model_id]
			if len(stored) > 0 && len(stored) <= int(gauge.IDENTITY_MODEL_BYTES) { mname = stored }
		}
		key_spans, key_ok := gauge.pack_identity(proj, mach, source_agent_name(item.key.source), mname)
		if !key_ok { return false }
		dname := dir_label(dc, mach_id, item.key.dir_id)
		ename := dc.efforts[item.key.effort_id] if int(item.key.effort_id) < len(dc.efforts) else ""
		dspan, dir_ok := gauge.pack_optional_span(proj, dname, gauge.IDENTITY_DIR_BYTES, false)
		if !dir_ok { return false }
		espan, effort_ok := gauge.pack_optional_span(proj, ename, gauge.IDENTITY_EFFORT_BYTES, true)
		if !effort_ok { return false }
		tot := item.val.input + item.val.output + item.val.creation + item.val.read
		out[count^] = gauge.Cell{
			date_ordinal = item.key.slot,
			key          = key_spans,
			dir_span     = dspan,
			effort_span  = espan,
			cost         = pico_to_decimal(item.val.cost_pico),
			input        = item.val.input,
			output       = item.val.output,
			creation     = item.val.creation,
			read         = item.val.read,
			total_tokens = tot,
		}
		count^ += 1
	}
	return true
}

// One level for both maps: the lowest at which both cell counts fit and both
// pack, so daily and sub-day views always agree on the surviving keys.
@(private = "package")
pack_folded :: proc(
	dc: ^Dir_Cache,
	proj: ^gauge.Projection,
	daily, subday: map[Agg_Key]Agg_Val,
	machine_ids, machine_names: []string,
	scratch: mem.Allocator,
) -> bool {
	dir_totals: map[u16]u128
	dir_totals.allocator = scratch
	model_totals: map[u16]u128
	model_totals.allocator = scratch
	for k, v in daily {
		if k.dir_id != 0 { dir_totals[k.dir_id] = dir_totals[k.dir_id] + v.cost_pico }
		model_totals[k.model_id] = model_totals[k.model_id] + v.cost_pico
	}
	keep_dir := keep_costliest(dir_totals, FOLD_TOP_DIRS, scratch)
	keep_model := keep_costliest(model_totals, FOLD_TOP_MODELS, scratch)

	for level in 0 ..< FOLD_LEVELS {
		day_items := fold_items(daily, level, keep_dir, keep_model, scratch)
		sub_items := fold_items(subday, level, keep_dir, keep_model, scratch)
		if len(day_items) > gauge.MAX_CELLS || len(sub_items) > gauge.MAX_SUBDAY_CELLS { continue }
		proj.used = 0
		proj.cell_count = 0
		proj.subday_count = 0
		if pack_cells(dc, proj, day_items, proj.cells[:], &proj.cell_count, machine_ids, machine_names) &&
		   pack_cells(dc, proj, sub_items, proj.subday_cells[:], &proj.subday_count, machine_ids, machine_names) {
			return true
		}
	}
	proj.used = 0
	proj.cell_count = 0
	proj.subday_count = 0
	return false
}

// Drop entries the walk proved gone and entries too old for any window that
// could still be asked for. Only after a complete walk.
@(private = "package")
dir_cache_prune :: proc(dc: ^Dir_Cache, seen: map[u128]bool, enabled_mask: u32, today_ord, min_mtime: i64, scratch: mem.Allocator) {
	floor := min(today_ord * SW.SECONDS_PER_DAY - CACHE_LOOKBACK_SECS, min_mtime)
	doomed: [dynamic]u128
	doomed.allocator = scratch
	for fid, fe in dc.files {
		if fe.key.mtime_sec < floor {
			append(&doomed, fid)
			continue
		}
		if fid in seen || fe.key.mtime_sec < min_mtime { continue }
		if gauge.source_bit_of(S.Source(fe.source)) & enabled_mask == 0 { continue }
		append(&doomed, fid)
	}
	for fid in doomed {
		if old, exists := &dc.files[fid]; exists {
			delete(old.buckets)
		}
		delete_key(&dc.files, fid)
		dc.dirty = true
	}
}

// Worker callback: scans ALL discovered files using the persistent incremental
// cache and populates `proj` directly (cells, subday_cells, active spend, codex_quota).
dir_cache_worker_scan :: proc(
	raw: rawptr,
	job: gauge.Job,
	now_secs: i64,
	now_nanos: u32,
	tz_off: i32,
	stop: ^u32,
	proj: ^gauge.Projection,
) -> (ok: bool, handled: bool) {
	dc := (^Dir_Cache)(raw)
	if dc == nil || len(dc.home) == 0 { return false, false }

	if sync.atomic_exchange(&dc.clear_req, 0) != 0 {
		dir_cache_reset_entries(dc)
	}
	dir_cache_load(dc)
	dir_labels_refresh(dc)

	a := dc.allocator
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, a, a)
	defer mem.dynamic_arena_destroy(&arena)
	scratch := mem.dynamic_arena_allocator(&arena)

	tz_secs := i64(tz_off)
	today_ord := SW.floor_div_i64(now_secs + tz_secs, SW.SECONDS_PER_DAY)
	last_ord := today_ord - job.history_days
	first_ord := last_ord - 29
	subday_first_ord := max(first_ord, last_ord - 6)

	// Optional remote SSH machines. Reports are seeded and a background sync
	// requested before anything else; the scan never waits for the network.
	remotes := load_remote_machines(dc.home, dc.state_dir, scratch)
	if dc.remote != nil {
		remote_reports_merge(dc.remote, remotes[:])
		if len(remotes) > 0 { _ = remote_worker_request(dc.remote) }
	}

	// Walk all enabled local vendor roots concurrently (Claude, Codex,
	// Antigravity in parallel), reusing unchanged directories from `dc.dir_trees`
	// and only re-statting hot files modified within the last 24 hours.
	min_mtime := (first_ord - 2) * SW.SECONDS_PER_DAY
	hot_cutoff := now_secs - 24 * 3600
	files: [dynamic]Walk_File
	files.allocator = scratch
	complete := walk_local_vendors_parallel(dc, job.enabled_mask, min_mtime, hot_cutoff, stop, &files, scratch)

	// Machines are identified by id; the display name is only packed. Index 0
	// is this computer in both arrays.
	machine_ids: [dynamic]string
	machine_ids.allocator = scratch
	machine_names: [dynamic]string
	machine_names.allocator = scratch
	append(&machine_ids, gauge.MACHINE)
	append(&machine_names, gauge.MACHINE)
	for rm in remotes {
		index := u16(len(machine_ids))
		append(&machine_ids, rm.id)
		append(&machine_names, rm.name)
		if job.enabled_mask & gauge.SRC_CLAUDE_BIT != 0 {
			croot := fmt.aprintf("%s/remote-cache/%s/claude", dc.state_dir, rm.id, allocator = scratch)
			if !walk_jsonl_dir_cached(&dc.dir_trees[3], dc.allocator, croot, .Claude, 4, min_mtime, hot_cutoff, stop, &files, scratch, index) { complete = false }
		}
		if job.enabled_mask & gauge.SRC_CODEX_BIT != 0 {
			xroot := fmt.aprintf("%s/remote-cache/%s/codex", dc.state_dir, rm.id, allocator = scratch)
			if !walk_jsonl_dir_cached(&dc.dir_trees[3], dc.allocator, xroot, .Codex, 4, min_mtime, hot_cutoff, stop, &files, scratch, index) { complete = false }
		}
	}
	if stop != nil && sync.atomic_load(stop) != 0 { return false, true }

	// A file reached twice (hard link, overlapping roots) counts once.
	seen: map[u128]bool
	seen.allocator = scratch
	kept := 0
	for wf in files {
		fid := file_id_of(wf.key.dev, wf.key.ino)
		if fid in seen { continue }
		seen[fid] = true
		files[kept] = wf
		kept += 1
	}
	resize(&files, kept)

	// Collect new or modified files, then parse them (in parallel when >= 2)
	// and merge deterministically into `dc.files`.
	parse_jobs: [dynamic]Parse_Job
	parse_jobs.allocator = scratch
	for wf in files {
		if stop != nil && sync.atomic_load(stop) != 0 { return false, true }
		fid := file_id_of(wf.key.dev, wf.key.ino)
		if existing, found := &dc.files[fid]; found && existing.key == wf.key {
			continue
		}
		pj := Parse_Job{wf = wf, fid = fid}
		if existing, found := &dc.files[fid]; found && wf.source == .Codex &&
		   wf.key.size > existing.key.size && existing.resume.valid && existing.resume.offset > 0 && existing.resume.offset <= wf.key.size {
			pj.can_resume = true
			pj.resume = existing.resume
			if existing.has_quota {
				pj.has_quota = true
				pj.quota = existing.quota
			}
		}
		append(&parse_jobs, pj)
	}
	if len(parse_jobs) == 1 {
		// Fast single-file path directly on the worker thread (zero thread spawn).
		pj := &parse_jobs[0]
		bmap: map[Bucket_Key]Cached_Bucket
		bmap.allocator = scratch
		if pj.can_resume {
			if existing, found := &dc.files[pj.fid]; found {
				for b in existing.buckets {
					bmap[Bucket_Key{b.bucket_15m, b.source, b.model_id, b.dir_id, b.effort_id}] = b
				}
			}
		}
		ec := Emit_Ctx{dc = dc, buckets = &bmap, scratch = scratch}
		resume_ptr := &pj.resume if pj.wf.source == .Codex else nil
		if S.stream_scan_file(pj.wf.path, pj.wf.source, stop, &ec, on_stream_event, &pj.quota, scratch, resume_ptr) {
			fe := File_Entry{
				key       = pj.wf.key,
				source    = u8(pj.wf.source),
				has_quota = pj.quota.weekly.present || pj.quota.five_hour.present,
				quota     = pj.quota,
				resume    = pj.resume,
			}
			fe.buckets.allocator = dc.allocator
			if len(bmap) > 0 {
				reserve(&fe.buckets, len(bmap))
				for _, b in bmap { append(&fe.buckets, b) }
			}
			if old, exists := &dc.files[pj.fid]; exists { delete(old.buckets) }
			dc.files[pj.fid] = fe
			dc.dirty = true
		} else if stop != nil && sync.atomic_load(stop) != 0 {
			return false, true
		}
	} else if len(parse_jobs) >= 2 {
		if !parse_and_merge_changed_files(dc, parse_jobs[:], stop, scratch) {
			return false, true
		}
	}

	if complete {
		dir_cache_prune(dc, seen, job.enabled_mask, today_ord, min_mtime, scratch)
	}
	if dc.dirty {
		dir_cache_save(dc)
	}

	// Fold all active files into daily cells, subday cells, active spend, and codex quota.
	daily_map: map[Agg_Key]Agg_Val
	daily_map.allocator = scratch
	subday_map: map[Agg_Key]Agg_Val
	subday_map.allocator = scratch

	// Active cycle bounds: CustomHours uses rolling [now - N*3600, now];
	// Daily = today_ord; Weekly = Monday..Sunday of today_ord.
	week_start_ord := today_ord - (((today_ord + 3) % 7 + 7) % 7)
	active_start_ord := today_ord if job.cycle == .Daily else week_start_ord
	active_end_ord := today_ord if job.cycle == .Daily else (week_start_ord + 6)
	custom_cutoff := now_secs - i64(job.custom_cycle_hours) * 3600 if job.custom_cycle_hours > 0 else 0
	active_cost_pico: u128

	best_quota: S.Codex_Quota
	for wf in files {
		fid := file_id_of(wf.key.dev, wf.key.ino)
		fe, found := &dc.files[fid]
		if !found { continue }
		if fe.has_quota && wf.source == .Codex {
			if (!best_quota.weekly.present && !best_quota.five_hour.present) || fe.quota.at.secs >= best_quota.at.secs {
				best_quota = fe.quota
			}
		}
		for b in fe.buckets {
			local_secs := b.bucket_15m + tz_secs
			ord := SW.floor_div_i64(local_secs, SW.SECONDS_PER_DAY)
			if job.custom_cycle_hours > 0 {
				if b.bucket_15m >= custom_cutoff && b.bucket_15m <= now_secs {
					active_cost_pico += b.cost_pico
				}
			} else if ord >= active_start_ord && ord <= active_end_ord {
				active_cost_pico += b.cost_pico
			}
			val := Agg_Val{b.input, b.output, b.creation, b.read, b.cost_pico}
			if ord >= first_ord && ord <= last_ord {
				agg_add(&daily_map, Agg_Key{slot = ord, machine_id = wf.machine, source = b.source, model_id = b.model_id, dir_id = b.dir_id, effort_id = b.effort_id}, val)
			}
			if ord >= subday_first_ord && ord <= last_ord {
				agg_add(&subday_map, Agg_Key{slot = local_secs, machine_id = wf.machine, source = b.source, model_id = b.model_id, dir_id = b.dir_id, effort_id = b.effort_id}, val)
			}
		}
	}

	// Populate Projection.
	gauge.reset_projection(proj)
	proj.codex_quota = best_quota
	proj.now_secs = now_secs
	proj.now_nanos = now_nanos
	proj.today_ordinal = today_ord
	proj.history_days = job.history_days
	proj.sel_start = SW.Instant{secs = first_ord * SW.SECONDS_PER_DAY}
	proj.sel_end = SW.Instant{secs = (last_ord + 1) * SW.SECONDS_PER_DAY}
	proj.has_spend = true
	proj.spend = pico_to_decimal(active_cost_pico)

	if !pack_folded(dc, proj, daily_map, subday_map, machine_ids[:], machine_names[:], scratch) {
		return false, true
	}
	return true, true
}
