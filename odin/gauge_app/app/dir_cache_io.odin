#+build darwin
package main

// Directory display name overrides, binary cache persistence, and recursive log walking.

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"
import p "core:sys/posix"
import gauge ".."
import ds "../../dashboard_scene"
import S "../../usage_sources"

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

@(private = "package")
dir_label_ok :: proc(name: string) -> bool {
	return len(name) <= int(gauge.IDENTITY_DIR_BYTES) && ds.single_line_ok(name) &&
		utf8.rune_count_in_string(name) <= DIR_LABEL_MAX_CHARS && name != "(unknown)"
}

// Adds one scope's names to `out`. Keys that shorten to the same text with
// different names are all dropped, in every order.
@(private = "package")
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

@(private = "package")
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

@(private = "package")
buf_put :: proc(dst: ^[dynamic]u8, val: $T) {
	v := val
	bytes := mem.ptr_to_bytes(&v)
	append(dst, ..bytes)
}

@(private = "package")
buf_get :: proc(src: []u8, pos: ^int, $T: typeid) -> (val: T, ok: bool) {
	if pos^ + size_of(T) > len(src) { return {}, false }
	mem.copy(&val, raw_data(src[pos^:]), size_of(T))
	pos^ += size_of(T)
	return val, true
}

@(private = "package")
buf_string :: proc(src: []u8, pos: ^int) -> (string, bool) {
	slen, ok := buf_get(src, pos, u16)
	if !ok || pos^ + int(slen) > len(src) { return "", false }
	out := string(src[pos^ : pos^ + int(slen)])
	pos^ += int(slen)
	return out, true
}

// Stored ids are positions, so names are appended verbatim: re-interning could
// collapse two names and shift every later id.
@(private = "package")
append_stored :: proc(dc: ^Dir_Cache, list: ^[dynamic]string, index: ^map[string]u16, name: string) -> bool {
	cloned, err := strings.clone(name, dc.allocator)
	if err != nil { return false }
	id := u16(len(list^))
	append(list, cloned)
	if cloned not_in index^ { index^[cloned] = id }
	return true
}

@(private = "package")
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
@(private = "package")
dir_cache_load :: proc(dc: ^Dir_Cache) {
	if dc.loaded || len(dc.cache_path) == 0 { return }
	dc.loaded = true
	data, err := os.read_entire_file(dc.cache_path, dc.allocator)
	if err != nil { return }
	defer delete(data, dc.allocator)
	if !dir_cache_parse(dc, data) { dir_cache_reset_entries(dc) }
}

@(private = "package")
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
	// Derived cache: atomic temp-file write + rename is crash-safe without
	// blocking the worker thread on an APFS fsync every refresh.
	ok := write_full(fd, buf[:])
	closed := p.close(fd) == .OK
	if ok && closed && p.rename(ctmp, cdst) == 0 {
		dc.dirty = false
	} else {
		_ = p.unlink(ctmp)
	}
}

// ---- Fast POSIX Recursive Directory Walk + In-Memory Dir Tree Cache ---------

@(private = "package")
Walk_File :: struct {
	path:    string,
	machine: u16, // index into the scan's machine arrays; 0 = local
	source:  S.Source,
	key:     File_Key,
}

@(private = "package")
cached_dir_destroy :: proc(cd: ^Cached_Dir, a: mem.Allocator) {
	for s in cd.subdirs { delete(s, a) }
	delete(cd.subdirs)
	for f in cd.files { delete(f.path, a) }
	delete(cd.files)
	cd^ = {}
}

@(private = "package")
dir_tree_clear :: proc(dc: ^Dir_Cache) {
	a := dc.allocator
	for i in 0 ..< len(dc.dir_trees) {
		for _, &cd in dc.dir_trees[i] {
			key := cd.dir_key
			cached_dir_destroy(&cd, a)
			if len(key) > 0 { delete(key, a) }
		}
		clear(&dc.dir_trees[i])
	}
}

@(private = "file")
join_cpath :: proc(buf: []u8, a, b: string) -> (cstring, string, bool) {
	if len(a) + 1 + len(b) + 1 > len(buf) { return nil, "", false }
	copy(buf[0:len(a)], a)
	buf[len(a)] = '/'
	copy(buf[len(a) + 1 : len(a) + 1 + len(b)], b)
	buf[len(a) + 1 + len(b)] = 0
	return cstring(raw_data(buf)), string(buf[:len(a) + 1 + len(b)]), true
}

@(private = "file")
stat_regular_key :: proc(cpath: cstring) -> (File_Key, bool) {
	st: p.stat_t
	if p.lstat(cpath, &st) != .OK || !p.S_ISREG(st.st_mode) || st.st_size <= 0 {
		return {}, false
	}
	return File_Key{
		dev        = u64(st.st_dev),
		ino        = u64(st.st_ino),
		size       = i64(st.st_size),
		mtime_sec  = i64(st.st_mtim.tv_sec),
		mtime_nsec = i64(st.st_mtim.tv_nsec),
	}, true
}

@(private = "file")
emit_cached_dir_files :: proc(
	cd: ^Cached_Dir,
	min_mtime, hot_cutoff: i64,
	machine: u16,
	out: ^[dynamic]Walk_File,
	scratch: mem.Allocator,
) {
	pbuf: [4096]u8
	for &cf in cd.files {
		if cf.key.mtime_sec < min_mtime { continue }
		if cf.key.mtime_sec >= hot_cutoff && len(cf.path) + 1 <= len(pbuf) {
			copy(pbuf[:len(cf.path)], cf.path)
			pbuf[len(cf.path)] = 0
			if fresh, ok := stat_regular_key(cstring(raw_data(pbuf[:]))); ok {
				cf.key = fresh
			} else {
				continue
			}
		}
		if cloned, err := strings.clone(cf.path, scratch); err == nil {
			append(out, Walk_File{path = cloned, machine = machine, source = cf.source, key = cf.key})
		}
	}
}

// Fast POSIX opendir/readdir walk with in-memory directory mtime caching.
// Unchanged directories skip readdir completely and only re-stat hot files
// modified within [hot_cutoff, now].
@(private = "package")
walk_jsonl_dir_cached :: proc(
	tree: ^map[string]Cached_Dir,
	tree_alloc: mem.Allocator,
	dir: string,
	src: S.Source,
	depth: int,
	min_mtime, hot_cutoff: i64,
	stop: ^u32,
	out: ^[dynamic]Walk_File,
	scratch: mem.Allocator,
	machine: u16 = 0,
) -> bool {
	if depth < 0 { return true }
	if stop != nil && sync.atomic_load(stop) != 0 { return false }

	dbuf: [4096]u8
	if len(dir) == 0 || len(dir) + 1 > len(dbuf) { return true }
	copy(dbuf[:len(dir)], dir)
	dbuf[len(dir)] = 0
	cdir := cstring(raw_data(dbuf[:]))

	dst_stat: p.stat_t
	if p.lstat(cdir, &dst_stat) != .OK {
		if p.get_errno() == .ENOENT {
			if old, exists := &tree^[dir]; exists {
				key := old.dir_key
				cached_dir_destroy(old, tree_alloc)
				delete_key(tree, dir)
				if len(key) > 0 { delete(key, tree_alloc) }
			}
			return true
		}
		return false
	}
	if !p.S_ISDIR(dst_stat.st_mode) { return true }
	dm_sec := i64(dst_stat.st_mtim.tv_sec)
	dm_nsec := i64(dst_stat.st_mtim.tv_nsec)

	if cd, found := &tree^[dir]; found && cd.mtime_sec == dm_sec && cd.mtime_nsec == dm_nsec {
		emit_cached_dir_files(cd, min_mtime, hot_cutoff, machine, out, scratch)
		complete := true
		if depth > 0 && len(cd.subdirs) > 0 {
			// Copy subdirs into scratch before recursing: child insertions can
			// resize `tree^` and invalidate the `cd` map-bucket pointer.
			subs, serr := slice.clone(cd.subdirs[:], scratch)
			if serr == nil {
				for sub in subs {
					if !walk_jsonl_dir_cached(tree, tree_alloc, sub, src, depth - 1, min_mtime, hot_cutoff, stop, out, scratch, machine) {
						complete = false
					}
				}
			}
		}
		return complete
	}

	// Cache miss or directory mtime changed: read entries via POSIX opendir/readdir.
	dp := p.opendir(cdir)
	if dp == nil { return p.get_errno() == .ENOENT }

	a := tree_alloc
	fresh := Cached_Dir{mtime_sec = dm_sec, mtime_nsec = dm_nsec}
	fresh.subdirs.allocator = a
	fresh.files.allocator = a
	pbuf: [4096]u8
	complete := true

	for {
		if stop != nil && sync.atomic_load(stop) != 0 {
			_ = p.closedir(dp)
			cached_dir_destroy(&fresh, a)
			return false
		}
		ent := p.readdir(dp)
		if ent == nil { break }
		nlen := int(ent.d_namelen)
		if nlen == 0 || nlen > len(ent.d_name) { continue }
		name := string(ent.d_name[:nlen])
		if name[0] == '.' { continue }

		dtype := ent.d_type
		if dtype == .DIR {
			if depth > 0 {
				if _, full, ok := join_cpath(pbuf[:], dir, name); ok {
					if cloned, err := strings.clone(full, a); err == nil {
						append(&fresh.subdirs, cloned)
					}
				}
			}
			continue
		}
		if dtype != .REG && dtype != .UNKNOWN { continue }
		if !strings.has_suffix(name, ".jsonl") { continue }
		cpath, full, ok := join_cpath(pbuf[:], dir, name)
		if !ok { continue }
		st: p.stat_t
		if p.lstat(cpath, &st) != .OK { continue }
		if p.S_ISDIR(st.st_mode) {
			if depth > 0 {
				if cloned, err := strings.clone(full, a); err == nil {
					append(&fresh.subdirs, cloned)
				}
			}
			continue
		}
		if !p.S_ISREG(st.st_mode) || st.st_size <= 0 { continue }
		fk := File_Key{
			dev        = u64(st.st_dev),
			ino        = u64(st.st_ino),
			size       = i64(st.st_size),
			mtime_sec  = i64(st.st_mtim.tv_sec),
			mtime_nsec = i64(st.st_mtim.tv_nsec),
		}
		if cloned, err := strings.clone(full, a); err == nil {
			append(&fresh.files, Cached_Dir_File{path = cloned, key = fk, source = src, machine = machine})
		}
	}
	_ = p.closedir(dp)

	if old, exists := &tree^[dir]; exists {
		fresh.dir_key = old.dir_key
		cached_dir_destroy(old, a)
		old^ = fresh
	} else {
		if kclone, kerr := strings.clone(dir, a); kerr == nil {
			fresh.dir_key = kclone
			tree^[kclone] = fresh
		} else {
			cached_dir_destroy(&fresh, a)
			return false
		}
	}

	cd := &tree^[dir]
	for cf in cd.files {
		if cf.key.mtime_sec < min_mtime { continue }
		if cloned, err := strings.clone(cf.path, scratch); err == nil {
			append(out, Walk_File{path = cloned, machine = machine, source = src, key = cf.key})
		}
	}
	if depth > 0 && len(cd.subdirs) > 0 {
		// Copy subdirs into scratch before recursing: child insertions can
		// resize `tree^` and invalidate `cd`.
		subs, serr := slice.clone(cd.subdirs[:], scratch)
		if serr == nil {
			for sub in subs {
				if !walk_jsonl_dir_cached(tree, tree_alloc, sub, src, depth - 1, min_mtime, hot_cutoff, stop, out, scratch, machine) {
					complete = false
				}
			}
		}
	}
	return complete
}

// Direct Antigravity brain probe: iterates top-level <conv> directories once
// and stats only <conv>/.system_generated/logs/transcript.jsonl (or
// transcript_full.jsonl), skipping scratch/artifacts/steps subdirectories.
@(private = "package")
walk_agy_dirs_cached :: proc(
	tree: ^map[string]Cached_Dir,
	tree_alloc: mem.Allocator,
	home: string,
	min_mtime, hot_cutoff: i64,
	stop: ^u32,
	out: ^[dynamic]Walk_File,
	scratch: mem.Allocator,
) -> bool {
	bases := [?]string{
		"/.gemini/antigravity-cli/brain",
		"/.gemini/antigravity/brain",
		"/.antigravity/brain",
	}
	complete := true
	dbuf: [4096]u8
	pbuf: [4096]u8
	a := tree_alloc

	for rel in bases {
		if stop != nil && sync.atomic_load(stop) != 0 { return false }
		root, err := strings.concatenate({home, rel}, scratch)
		if err != nil { complete = false; continue }
		if len(root) + 1 > len(dbuf) { continue }
		copy(dbuf[:len(root)], root)
		dbuf[len(root)] = 0
		croot := cstring(raw_data(dbuf[:]))

		rst: p.stat_t
		if p.lstat(croot, &rst) != .OK {
			if p.get_errno() != .ENOENT { complete = false }
			continue
		}
		if !p.S_ISDIR(rst.st_mode) { continue }
		rm_sec := i64(rst.st_mtim.tv_sec)
		rm_nsec := i64(rst.st_mtim.tv_nsec)

		if cd, found := &tree^[root]; found && cd.mtime_sec == rm_sec && cd.mtime_nsec == rm_nsec {
			emit_cached_dir_files(cd, min_mtime, hot_cutoff, 0, out, scratch)
			continue
		}

		dp := p.opendir(croot)
		if dp == nil {
			if p.get_errno() != .ENOENT { complete = false }
			continue
		}
		fresh := Cached_Dir{mtime_sec = rm_sec, mtime_nsec = rm_nsec}
		fresh.files.allocator = a
		for {
			if stop != nil && sync.atomic_load(stop) != 0 {
				_ = p.closedir(dp)
				cached_dir_destroy(&fresh, a)
				return false
			}
			ent := p.readdir(dp)
			if ent == nil { break }
			nlen := int(ent.d_namelen)
			if nlen == 0 || nlen > len(ent.d_name) { continue }
			name := string(ent.d_name[:nlen])
			if name[0] == '.' { continue }
			if ent.d_type != .DIR && ent.d_type != .UNKNOWN { continue }

			for suffix in ([2]string{"/.system_generated/logs/transcript.jsonl", "/.system_generated/logs/transcript_full.jsonl"}) {
				need := len(root) + 1 + len(name) + len(suffix) + 1
				if need > len(pbuf) { continue }
				pos := 0
				copy(pbuf[pos:], root); pos += len(root)
				pbuf[pos] = '/'; pos += 1
				copy(pbuf[pos:], name); pos += len(name)
				copy(pbuf[pos:], suffix); pos += len(suffix)
				pbuf[pos] = 0
				if fk, ok := stat_regular_key(cstring(raw_data(pbuf[:]))); ok {
					if cloned, cerr := strings.clone(string(pbuf[:pos]), a); cerr == nil {
						append(&fresh.files, Cached_Dir_File{path = cloned, key = fk, source = .Antigravity, machine = 0})
					}
					break
				}
			}
		}
		_ = p.closedir(dp)

		if old, exists := &tree^[root]; exists {
			fresh.dir_key = old.dir_key
			cached_dir_destroy(old, a)
			old^ = fresh
		} else if kclone, kerr := strings.clone(root, a); kerr == nil {
			fresh.dir_key = kclone
			tree^[kclone] = fresh
		} else {
			cached_dir_destroy(&fresh, a)
			complete = false
			continue
		}

		cd := &tree^[root]
		for cf in cd.files {
			if cf.key.mtime_sec < min_mtime { continue }
			if cloned, cerr := strings.clone(cf.path, scratch); cerr == nil {
				append(out, Walk_File{path = cloned, machine = 0, source = .Antigravity, key = cf.key})
			}
		}
	}
	return complete
}

