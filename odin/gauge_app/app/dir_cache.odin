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

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import p "core:sys/posix"
import "core:unicode/utf8"
import gauge ".."
import ds "../../dashboard_scene"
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
	append(&dc.dirs, "")
	dc.dir_idx[""] = 0
	append(&dc.efforts, "")
	dc.effort_idx[""] = 0
}

dir_cache_request_clear :: proc(dc: ^Dir_Cache) {
	if dc == nil { return }
	sync.atomic_store(&dc.clear_req, 1)
}

@(private = "file")
dir_cache_reset_entries :: proc(dc: ^Dir_Cache) {
	a := dc.allocator
	for _, &fe in dc.files {
		delete(fe.buckets)
	}
	clear(&dc.files)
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

@(private = "file")
file_id_of :: proc(dev, ino: u64) -> u128 {
	return (u128(dev) << 64) | u128(ino)
}

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

// ---- Directory display names (`directory-names-v1.json`) --------------------

dir_labels_destroy :: proc(l: ^Dir_Labels, a: mem.Allocator) {
	delete(l.by_key)
	if l.ready { mem.dynamic_arena_destroy(&l.arena) }
	l^ = {}
}

// Label of one interned directory on one machine; "" for the absent id 0.
dir_label :: proc(dc: ^Dir_Cache, machine_id: string, dir_id: u16) -> string {
	if dir_id == 0 || int(dir_id) >= len(dc.dirs) { return "" }
	raw := dc.dirs[dir_id]
	if name, ok := dc.labels.by_key[Dir_Label_Key{machine_id, raw}]; ok { return name }
	if name, ok := dc.labels.by_key[Dir_Label_Key{"", raw}]; ok { return name }
	return raw
}

@(private = "file")
dir_label_ok :: proc(name: string) -> bool {
	return len(name) <= int(gauge.IDENTITY_DIR_BYTES) && ds.single_line_ok(name) &&
		utf8.rune_count_in_string(name) <= DIR_LABEL_MAX_CHARS && name != "(unknown)"
}

// Adds one scope's names to `out`. Keys that shorten to the same text with
// different names are all dropped, in every order.
@(private = "file")
dir_labels_scope :: proc(out: ^Dir_Labels, scope: string, obj: json.Object, total: ^int, scratch: mem.Allocator) -> bool {
	table: map[string]string
	table.allocator = scratch
	ambiguous: map[string]bool
	ambiguous.allocator = scratch
	for raw_key, v in obj {
		text, is_text := v.(string)
		if !is_text { return false }
		total^ += 1
		if total^ > DIR_LABEL_MAX_ENTRIES { return false }
		short := shorten_directory(raw_key)
		if len(short) == 0 { return false }
		name := strings.trim_space(text)
		if len(name) == 0 { continue }
		if !dir_label_ok(name) { return false }
		if short in ambiguous { continue }
		if prior, seen := table[short]; seen {
			if prior != name {
				delete_key(&table, short)
				ambiguous[short] = true
			}
			continue
		}
		table[short] = name
	}
	arena := mem.dynamic_arena_allocator(&out.arena)
	for short, name in table {
		machine, merr := strings.clone(scope, arena)
		dir, derr := strings.clone(short, arena)
		label, lerr := strings.clone(name, arena)
		if merr != nil || derr != nil || lerr != nil { return false }
		out.by_key[Dir_Label_Key{machine, dir}] = label
	}
	return true
}

@(private = "file")
dir_labels_fill :: proc(out: ^Dir_Labels, data: []u8, scratch: mem.Allocator) -> bool {
	val, perr := json.parse(data, .JSON, false, scratch)
	if perr != .None { return false }
	root, is_object := val.(json.Object)
	if !is_object { return false }
	total := 0
	for key, value in root {
		switch key {
		case "names":
			obj, ok := value.(json.Object)
			if !ok || !dir_labels_scope(out, "", obj, &total, scratch) { return false }
		case "machines":
			scopes, ok := value.(json.Object)
			if !ok { return false }
			for scope, names in scopes {
				if scope != gauge.MACHINE && !safe_machine_token(scope) { return false }
				obj, is_names := names.(json.Object)
				if !is_names || !dir_labels_scope(out, scope, obj, &total, scratch) { return false }
			}
		}
	}
	return true
}

// Build a fresh table, or nothing at all.
dir_labels_parse :: proc(data: []u8, a: mem.Allocator) -> (out: Dir_Labels, ok: bool) {
	temp: mem.Dynamic_Arena
	mem.dynamic_arena_init(&temp, a, a)
	defer mem.dynamic_arena_destroy(&temp)
	res: Dir_Labels
	mem.dynamic_arena_init(&res.arena, a, a)
	res.ready = true
	res.by_key = make(map[Dir_Label_Key]string, 16, a)
	if !dir_labels_fill(&res, data, mem.dynamic_arena_allocator(&temp)) {
		dir_labels_destroy(&res, a)
		return {}, false
	}
	return res, true
}

// Pick up an edited names file. A missing file empties the table; an invalid
// one keeps the last good table and is reported once per file stamp.
dir_labels_refresh :: proc(dc: ^Dir_Cache) {
	a := dc.allocator
	stamp := dc.labels.stamp
	data, status := read_override(dc.state_dir, DIR_NAMES_FILE, &stamp, a)
	switch status {
	case .Unchanged:
	case .Missing:
		dir_labels_destroy(&dc.labels, a)
	case .Invalid:
		dc.labels.stamp = stamp
		fmt.eprintln("gauge: directory-names-v1.json was rejected; keeping the previous names")
	case .Loaded:
		defer delete(data, a)
		fresh, ok := dir_labels_parse(data, a)
		if !ok {
			dc.labels.stamp = stamp
			fmt.eprintln("gauge: directory-names-v1.json was rejected; keeping the previous names")
			return
		}
		fresh.stamp = stamp
		dir_labels_destroy(&dc.labels, a)
		dc.labels = fresh
	}
}

// ---- Binary Cache Persistence (`usage-cache-v2.bin`) ------------------------

@(private = "file")
buf_put :: proc(dst: ^[dynamic]u8, val: $T) {
	v := val
	bytes := mem.ptr_to_bytes(&v)
	append(dst, ..bytes)
}

@(private = "file")
buf_get :: proc(src: []u8, pos: ^int, $T: typeid) -> (val: T, ok: bool) {
	if pos^ + size_of(T) > len(src) { return {}, false }
	mem.copy(&val, raw_data(src[pos^:]), size_of(T))
	pos^ += size_of(T)
	return val, true
}

@(private = "file")
buf_string :: proc(src: []u8, pos: ^int) -> (string, bool) {
	slen, ok := buf_get(src, pos, u16)
	if !ok || pos^ + int(slen) > len(src) { return "", false }
	out := string(src[pos^ : pos^ + int(slen)])
	pos^ += int(slen)
	return out, true
}

// Stored ids are positions, so names are appended verbatim: re-interning could
// collapse two names and shift every later id.
@(private = "file")
append_stored :: proc(dc: ^Dir_Cache, list: ^[dynamic]string, index: ^map[string]u16, name: string) -> bool {
	cloned, err := strings.clone(name, dc.allocator)
	if err != nil { return false }
	id := u16(len(list^))
	append(list, cloned)
	if cloned not_in index^ { index^[cloned] = id }
	return true
}

@(private = "file")
dir_cache_parse :: proc(dc: ^Dir_Cache, data: []u8) -> bool {
	pos := 0
	magic, ok1 := buf_get(data, &pos, u32)
	ver, ok2 := buf_get(data, &pos, u32)
	m_count, ok3 := buf_get(data, &pos, u32)
	d_count, okd := buf_get(data, &pos, u32)
	e_count, oke := buf_get(data, &pos, u32)
	f_count, ok4 := buf_get(data, &pos, u32)
	if !ok1 || !ok2 || !ok3 || !okd || !oke || !ok4 || magic != CACHE_MAGIC || ver != CACHE_VERSION { return false }
	if m_count > 65535 || d_count == 0 || d_count > 65535 || e_count == 0 || e_count > 65535 || f_count > 500_000 { return false }

	for _ in 0 ..< m_count {
		name, ok := buf_string(data, &pos)
		if !ok || !append_stored(dc, &dc.models, &dc.model_idx, name) { return false }
	}
	for i in 0 ..< d_count {
		name, ok := buf_string(data, &pos)
		if !ok { return false }
		if i == 0 {
			if len(name) != 0 { return false }
			continue
		}
		if !append_stored(dc, &dc.dirs, &dc.dir_idx, name) { return false }
	}
	for i in 0 ..< e_count {
		name, ok := buf_string(data, &pos)
		if !ok { return false }
		if i == 0 {
			if len(name) != 0 { return false }
			continue
		}
		if !append_stored(dc, &dc.efforts, &dc.effort_idx, name) { return false }
	}

	for _ in 0 ..< f_count {
		fk, okk := buf_get(data, &pos, File_Key)
		src, oks := buf_get(data, &pos, u8)
		hq, okq := buf_get(data, &pos, u8)
		bcnt, okb := buf_get(data, &pos, u32)
		if !okk || !oks || !okq || !okb || bcnt > 100_000 || src >= 3 { return false }
		quota: S.Codex_Quota
		if hq != 0 {
			q, okqv := buf_get(data, &pos, S.Codex_Quota)
			if !okqv { return false }
			quota = q
		}
		fe := File_Entry{key = fk, source = src, has_quota = hq != 0, quota = quota}
		fe.buckets.allocator = dc.allocator
		if bcnt > 0 {
			reserve(&fe.buckets, int(bcnt))
			for _ in 0 ..< bcnt {
				b, okbi := buf_get(data, &pos, Cached_Bucket)
				if !okbi || b.source >= 3 || u32(b.model_id) >= m_count || u32(b.dir_id) >= d_count ||
				   u32(b.effort_id) >= e_count || b.bucket_15m % 900 != 0 {
					delete(fe.buckets)
					return false
				}
				append(&fe.buckets, b)
			}
		}
		fid := file_id_of(fk.dev, fk.ino)
		if old, exists := &dc.files[fid]; exists {
			delete(old.buckets)
		}
		dc.files[fid] = fe
	}
	return true
}

// A rejected file leaves nothing behind, so the next scan starts cold instead
// of using a partial load.
@(private = "file")
dir_cache_load :: proc(dc: ^Dir_Cache) {
	if dc.loaded || len(dc.cache_path) == 0 { return }
	dc.loaded = true
	data, err := os.read_entire_file(dc.cache_path, dc.allocator)
	if err != nil { return }
	defer delete(data, dc.allocator)
	if !dir_cache_parse(dc, data) { dir_cache_reset_entries(dc) }
}

@(private = "file")
dir_cache_save :: proc(dc: ^Dir_Cache) {
	if !dc.dirty || len(dc.cache_path) == 0 { return }
	buf: [dynamic]u8
	buf.allocator = dc.allocator
	defer delete(buf)

	buf_put(&buf, CACHE_MAGIC)
	buf_put(&buf, CACHE_VERSION)
	buf_put(&buf, u32(len(dc.models)))
	buf_put(&buf, u32(len(dc.dirs)))
	buf_put(&buf, u32(len(dc.efforts)))
	buf_put(&buf, u32(len(dc.files)))
	for m in dc.models {
		slen := u16(min(len(m), int(max(u16))))
		buf_put(&buf, slen)
		append(&buf, ..transmute([]u8)m[:slen])
	}
	for d in dc.dirs {
		slen := u16(min(len(d), int(max(u16))))
		buf_put(&buf, slen)
		append(&buf, ..transmute([]u8)d[:slen])
	}
	for e in dc.efforts {
		slen := u16(min(len(e), int(max(u16))))
		buf_put(&buf, slen)
		append(&buf, ..transmute([]u8)e[:slen])
	}
	for _, &fe in dc.files {
		buf_put(&buf, fe.key)
		buf_put(&buf, fe.source)
		buf_put(&buf, u8(1 if fe.has_quota else 0))
		buf_put(&buf, u32(len(fe.buckets)))
		if fe.has_quota {
			buf_put(&buf, fe.quota)
		}
		for b in fe.buckets {
			buf_put(&buf, b)
		}
	}

	tmp_path := fmt.aprintf("%s.tmp", dc.cache_path, allocator = dc.allocator)
	defer delete(tmp_path, dc.allocator)
	ctmp, terr := strings.clone_to_cstring(tmp_path, dc.allocator)
	cdst, derr := strings.clone_to_cstring(dc.cache_path, dc.allocator)
	if terr != nil || derr != nil {
		if terr == nil { delete(ctmp, dc.allocator) }
		if derr == nil { delete(cdst, dc.allocator) }
		return
	}
	defer delete(ctmp, dc.allocator)
	defer delete(cdst, dc.allocator)

	_ = p.unlink(ctmp)
	fd := p.open(ctmp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 { return }
	ok := write_full(fd, buf[:]) && p.fsync(fd) == .OK
	closed := p.close(fd) == .OK
	if ok && closed && p.rename(ctmp, cdst) == 0 {
		dc.dirty = false
	} else {
		_ = p.unlink(ctmp)
	}
}

// ---- Recursive Directory Walk -----------------------------------------------

@(private = "file")
Walk_File :: struct {
	path:    string,
	machine: u16, // index into the scan's machine arrays; 0 = local
	source:  S.Source,
	key:     File_Key,
}

// Returns false when the walk is incomplete: stopped, or a directory could not
// be read for a reason other than not existing.
@(private = "file")
walk_jsonl_dir :: proc(
	dir: string,
	src: S.Source,
	depth: int,
	min_mtime: i64,
	stop: ^u32,
	out: ^[dynamic]Walk_File,
	a: mem.Allocator,
	machine: u16 = 0,
) -> bool {
	if depth < 0 { return true }
	if stop != nil && sync.atomic_load(stop) != 0 { return false }
	entries, err := os.read_all_directory_by_path(dir, a)
	if err != nil { return err == .Not_Exist }
	defer os.file_info_slice_delete(entries, a)

	complete := true
	for fi in entries {
		if stop != nil && sync.atomic_load(stop) != 0 { return false }
		if len(fi.name) == 0 || (fi.name[0] == '.' && !(src == .Antigravity && fi.name == ".system_generated")) { continue }
		if fi.type == .Directory {
			if depth > 0 {
				if !walk_jsonl_dir(fi.fullpath, src, depth - 1, min_mtime, stop, out, a, machine) { complete = false }
			}
			continue
		}
		if fi.type != .Regular { continue }
		if src == .Antigravity {
			if fi.name != "transcript.jsonl" && fi.name != "transcript_full.jsonl" { continue }
		} else {
			if !strings.has_suffix(fi.name, ".jsonl") { continue }
		}
		cpath, cerr := strings.clone_to_cstring(fi.fullpath, a)
		if cerr != nil { complete = false; continue }
		st: p.stat_t
		ok := p.lstat(cpath, &st) == .OK && p.S_ISREG(st.st_mode)
		delete(cpath, a)
		if !ok || st.st_size <= 0 { continue }
		if i64(st.st_mtim.tv_sec) < min_mtime { continue }
		cloned, perr := strings.clone(fi.fullpath, a)
		if perr != nil { complete = false; continue }
		append(out, Walk_File{
			path    = cloned,
			machine = machine,
			source  = src,
			key     = File_Key{
				dev        = u64(st.st_dev),
				ino        = u64(st.st_ino),
				size       = i64(st.st_size),
				mtime_sec  = i64(st.st_mtim.tv_sec),
				mtime_nsec = i64(st.st_mtim.tv_nsec),
			},
		})
	}
	return complete
}

@(private = "file")
walk_agy_dirs :: proc(home: string, min_mtime: i64, stop: ^u32, out: ^[dynamic]Walk_File, a: mem.Allocator) -> bool {
	bases := [?]string{
		"/.gemini/antigravity-cli/brain",
		"/.gemini/antigravity/brain",
		"/.antigravity/brain",
	}
	complete := true
	for rel in bases {
		root, err := strings.concatenate({home, rel}, a)
		if err != nil { complete = false; continue }
		// brain/<conv>/.system_generated/logs/transcript*.jsonl -> depth 3
		if !walk_jsonl_dir(root, .Antigravity, 3, min_mtime, stop, out, a) { complete = false }
		delete(root, a)
	}
	return complete
}

// ---- Per-file Streaming Parse -> 15m Buckets --------------------------------

@(private = "file")
Bucket_Key :: struct {
	bucket_15m: i64,
	source:     u8,
	model_id:   u16,
	dir_id:     u16,
	effort_id:  u16,
}

@(private = "file")
Emit_Ctx :: struct {
	dc:      ^Dir_Cache,
	buckets: ^map[Bucket_Key]Cached_Bucket,
	scratch: mem.Allocator,
}

@(private = "file")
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

@(private = "file")
source_agent_name :: proc(src: u8) -> string {
	switch S.Source(src) {
	case .Claude: return "claude"
	case .Codex: return "codex"
	case .Antigravity: return "antigravity"
	}
	return "unknown"
}

// ---- Shared fold plan -------------------------------------------------------

@(private = "file")
Agg_Key :: struct {
	slot:       i64, // date_ordinal (daily) or local_bucket_15m (subday)
	machine_id: u16, // index into machine_names (0 = "local")
	source:     u8,
	model_id:   u16,
	dir_id:     u16,
	effort_id:  u16,
}

@(private = "file")
Agg_Val :: struct {
	input:     u64,
	output:    u64,
	creation:  u64,
	read:      u64,
	cost_pico: u128,
}

@(private = "file")
Cell_Sort_Item :: struct {
	key: Agg_Key,
	val: Agg_Val,
}

@(private = "file")
Rank :: struct {
	id:   u16,
	cost: u128,
}

@(private = "file")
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
@(private = "file")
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
@(private = "file")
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
@(private = "file")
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
@(private = "file")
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
@(private = "file")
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
@(private = "file")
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

	// Walk all enabled vendor roots for files modified within lookback window.
	min_mtime := (first_ord - 2) * SW.SECONDS_PER_DAY
	files: [dynamic]Walk_File
	files.allocator = scratch
	complete := true

	if job.enabled_mask & gauge.SRC_CLAUDE_BIT != 0 {
		if root, err := strings.concatenate({dc.home, "/.claude/projects"}, scratch); err == nil {
			if !walk_jsonl_dir(root, .Claude, 4, min_mtime, stop, &files, scratch) { complete = false }
		}
	}
	if job.enabled_mask & gauge.SRC_CODEX_BIT != 0 {
		if root, err := strings.concatenate({dc.home, "/.codex/sessions"}, scratch); err == nil {
			if !walk_jsonl_dir(root, .Codex, 4, min_mtime, stop, &files, scratch) { complete = false }
		}
	}
	if job.enabled_mask & gauge.SRC_AGY_BIT != 0 {
		if !walk_agy_dirs(dc.home, min_mtime, stop, &files, scratch) { complete = false }
	}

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
			if !walk_jsonl_dir(croot, .Claude, 4, min_mtime, stop, &files, scratch, index) { complete = false }
		}
		if job.enabled_mask & gauge.SRC_CODEX_BIT != 0 {
			xroot := fmt.aprintf("%s/remote-cache/%s/codex", dc.state_dir, rm.id, allocator = scratch)
			if !walk_jsonl_dir(xroot, .Codex, 4, min_mtime, stop, &files, scratch, index) { complete = false }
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

	// Update cache for any new or modified file.
	bmap: map[Bucket_Key]Cached_Bucket
	bmap.allocator = scratch
	for wf in files {
		if stop != nil && sync.atomic_load(stop) != 0 { return false, true }
		fid := file_id_of(wf.key.dev, wf.key.ino)
		if existing, found := &dc.files[fid]; found && existing.key == wf.key {
			continue
		}
		clear(&bmap)
		ec := Emit_Ctx{dc = dc, buckets = &bmap, scratch = scratch}
		quota: S.Codex_Quota
		if !S.stream_scan_file(wf.path, wf.source, stop, &ec, on_stream_event, &quota, scratch) {
			if stop != nil && sync.atomic_load(stop) != 0 { return false, true }
			continue
		}
		fe := File_Entry{
			key       = wf.key,
			source    = u8(wf.source),
			has_quota = quota.weekly.present || quota.five_hour.present,
			quota     = quota,
		}
		fe.buckets.allocator = dc.allocator
		if len(bmap) > 0 {
			reserve(&fe.buckets, len(bmap))
			for _, b in bmap {
				append(&fe.buckets, b)
			}
		}
		if old, exists := &dc.files[fid]; exists {
			delete(old.buckets)
		}
		dc.files[fid] = fe
		dc.dirty = true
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
