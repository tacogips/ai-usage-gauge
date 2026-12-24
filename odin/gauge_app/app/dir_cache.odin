#+build darwin
package main

// Full-directory streaming usage scanner with persistent on-disk per-file
// incremental cache (`usage-cache-v1.bin`).
// Scans ALL Claude (~/.claude/projects), Codex (~/.codex/sessions), and
// Antigravity (~/.gemini/antigravity-cli) JSONL logs within the active
// lookback window (no 128-file cap, no 64 MiB skip), caching per-file
// 15-minute buckets by (dev, ino, size, mtime) so subsequent refreshes only
// parse newly created or appended files.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import p "core:sys/posix"
import gauge ".."
import S "../../usage_sources"
import snap "../../usage_snapshot"
import SW "../../usage_snapshot/windows"

CACHE_MAGIC   :: u32(0x47554331) // "GUC1"
CACHE_VERSION :: u32(1)
CACHE_FILE    :: "usage-cache-v1.bin"
// Lookback window for directory walking: 37 days + 2 days buffer.
CACHE_LOOKBACK_SECS :: i64(39 * 86400)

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

Dir_Cache :: struct {
	allocator:  mem.Allocator,
	home:       string,
	cache_path: string,
	loaded:     bool,
	dirty:      bool,
	models:     [dynamic]string,
	model_idx:  map[string]u16,
	files:      map[u128]File_Entry, // keyed by (dev << 64) | ino
}

dir_cache_init :: proc(dc: ^Dir_Cache, home, state_dir: string, a: mem.Allocator) {
	dc.allocator = a
	dc.home, _ = strings.clone(home, a)
	dc.cache_path = fmt.aprintf("%s/%s", state_dir, CACHE_FILE, allocator = a)
	dc.models.allocator = a
	dc.model_idx.allocator = a
	dc.files.allocator = a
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
	if len(dc.home) > 0 { delete(dc.home, a) }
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

// ---- Binary Cache Persistence (`usage-cache-v1.bin`) ------------------------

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
dir_cache_load :: proc(dc: ^Dir_Cache) {
	if dc.loaded || len(dc.cache_path) == 0 { return }
	dc.loaded = true
	data, err := os.read_entire_file(dc.cache_path, dc.allocator)
	if err != nil || len(data) < 16 { return }
	defer delete(data, dc.allocator)

	pos := 0
	magic, ok1 := buf_get(data, &pos, u32)
	ver, ok2 := buf_get(data, &pos, u32)
	m_count, ok3 := buf_get(data, &pos, u32)
	f_count, ok4 := buf_get(data, &pos, u32)
	if !ok1 || !ok2 || !ok3 || !ok4 || magic != CACHE_MAGIC || ver != CACHE_VERSION { return }
	if m_count > 65535 || f_count > 500_000 { return }

	for _ in 0 ..< m_count {
		slen, ok := buf_get(data, &pos, u16)
		if !ok || pos + int(slen) > len(data) { return }
		name := string(data[pos : pos + int(slen)])
		pos += int(slen)
		if _, iok := intern_model(dc, name); !iok { return }
	}

	for _ in 0 ..< f_count {
		fk, okk := buf_get(data, &pos, File_Key)
		src, oks := buf_get(data, &pos, u8)
		hq, okq := buf_get(data, &pos, u8)
		bcnt, okb := buf_get(data, &pos, u32)
		if !okk || !oks || !okq || !okb || bcnt > 100_000 { return }
		quota: S.Codex_Quota
		if hq != 0 {
			q, okqv := buf_get(data, &pos, S.Codex_Quota)
			if !okqv { return }
			quota = q
		}
		fe := File_Entry{key = fk, source = src, has_quota = hq != 0, quota = quota}
		fe.buckets.allocator = dc.allocator
		if bcnt > 0 {
			reserve(&fe.buckets, int(bcnt))
			for _ in 0 ..< bcnt {
				b, okbi := buf_get(data, &pos, Cached_Bucket)
				if !okbi { delete(fe.buckets); return }
				append(&fe.buckets, b)
			}
		}
		fid := file_id_of(fk.dev, fk.ino)
		if old, exists := &dc.files[fid]; exists {
			delete(old.buckets)
		}
		dc.files[fid] = fe
	}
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
	buf_put(&buf, u32(len(dc.files)))
	for m in dc.models {
		slen := u16(min(len(m), int(max(u16))))
		buf_put(&buf, slen)
		append(&buf, ..transmute([]u8)m[:slen])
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
	path:   string,
	source: S.Source,
	key:    File_Key,
}

@(private = "file")
walk_jsonl_dir :: proc(
	dir: string,
	src: S.Source,
	depth: int,
	min_mtime: i64,
	stop: ^u32,
	out: ^[dynamic]Walk_File,
	a: mem.Allocator,
) {
	if depth < 0 || (stop != nil && sync.atomic_load(stop) != 0) { return }
	entries, err := os.read_all_directory_by_path(dir, a)
	if err != nil { return }
	defer os.file_info_slice_delete(entries, a)

	for fi in entries {
		if stop != nil && sync.atomic_load(stop) != 0 { return }
		if len(fi.name) == 0 || (fi.name[0] == '.' && !(src == .Antigravity && fi.name == ".system_generated")) { continue }
		if fi.type == .Directory {
			if depth > 0 {
				walk_jsonl_dir(fi.fullpath, src, depth - 1, min_mtime, stop, out, a)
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
		if cerr != nil { continue }
		st: p.stat_t
		ok := p.lstat(cpath, &st) == .OK && p.S_ISREG(st.st_mode)
		delete(cpath, a)
		if !ok || st.st_size <= 0 { continue }
		if i64(st.st_mtim.tv_sec) < min_mtime { continue }
		cloned, perr := strings.clone(fi.fullpath, a)
		if perr != nil { continue }
		append(out, Walk_File{
			path   = cloned,
			source = src,
			key    = File_Key{
				dev        = u64(st.st_dev),
				ino        = u64(st.st_ino),
				size       = i64(st.st_size),
				mtime_sec  = i64(st.st_mtim.tv_sec),
				mtime_nsec = i64(st.st_mtim.tv_nsec),
			},
		})
	}
}

@(private = "file")
walk_agy_dirs :: proc(home: string, min_mtime: i64, stop: ^u32, out: ^[dynamic]Walk_File, a: mem.Allocator) {
	bases := [?]string{
		"/.gemini/antigravity-cli/brain",
		"/.gemini/antigravity/brain",
		"/.antigravity/brain",
	}
	for rel in bases {
		root, err := strings.concatenate({home, rel}, a)
		if err != nil { continue }
		defer delete(root, a)
		// brain/<conv>/.system_generated/logs/transcript*.jsonl -> depth 3
		walk_jsonl_dir(root, .Antigravity, 3, min_mtime, stop, out, a)
	}
}

// ---- Per-file Streaming Parse -> 15m Buckets --------------------------------

@(private = "file")
Emit_Ctx :: struct {
	dc:      ^Dir_Cache,
	buckets: ^map[u128]Cached_Bucket, // keyed by (bucket_15m << 24) | (source << 16) | model_id
	scratch: mem.Allocator,
}

@(private = "file")
on_stream_event :: proc(raw: rawptr, ev: S.Stream_Event) {
	ec := (^Emit_Ctx)(raw)
	mid, ok := intern_model(ec.dc, ev.model)
	if !ok { return }
	priced, perr := snap.price_event(
		ev.source, ev.model, ev.timestamp_secs,
		ev.input, ev.output, ev.cache_creation, ev.cache_read, ev.cache_5m, ev.cache_1h,
		snap.RateBook{}, ec.scratch,
	)
	cost_pico := decimal_to_pico(priced.cost) if (perr == .None && !priced.unpriced) else 0
	b15 := SW.floor_div_i64(ev.timestamp_secs, 900) * 900
	k := (u128(u64(b15)) << 24) | (u128(u8(ev.source)) << 16) | u128(mid)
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

@(private = "file")
Agg_Key :: struct {
	slot:     i64, // date_ordinal (daily) or local_bucket_15m (subday)
	source:   u8,
	model_id: u16,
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

	dir_cache_load(dc)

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

	// Walk all enabled vendor roots for files modified within lookback window.
	min_mtime := (first_ord - 2) * SW.SECONDS_PER_DAY
	files: [dynamic]Walk_File
	files.allocator = scratch

	if job.enabled_mask & gauge.SRC_CLAUDE_BIT != 0 {
		if root, err := strings.concatenate({dc.home, "/.claude/projects"}, scratch); err == nil {
			walk_jsonl_dir(root, .Claude, 4, min_mtime, stop, &files, scratch)
		}
	}
	if job.enabled_mask & gauge.SRC_CODEX_BIT != 0 {
		if root, err := strings.concatenate({dc.home, "/.codex/sessions"}, scratch); err == nil {
			walk_jsonl_dir(root, .Codex, 4, min_mtime, stop, &files, scratch)
		}
	}
	if job.enabled_mask & gauge.SRC_AGY_BIT != 0 {
		walk_agy_dirs(dc.home, min_mtime, stop, &files, scratch)
	}
	if stop != nil && sync.atomic_load(stop) != 0 { return false, true }

	// Update cache for any new or modified file.
	bmap: map[u128]Cached_Bucket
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

	if dc.dirty {
		dir_cache_save(dc)
	}

	// Fold all active files into daily cells, subday cells, active spend, and codex quota.
	daily_map: map[Agg_Key]Agg_Val
	daily_map.allocator = scratch
	subday_map: map[Agg_Key]Agg_Val
	subday_map.allocator = scratch

	// Active cycle bounds in local ordinals (Daily = today_ord; Weekly = Monday..Sunday of today_ord).
	dow := SW.floor_div_i64(today_ord + 3, 7) // 1970-01-01 was Thursday (+3 -> Monday=0)
	_ = dow
	week_start_ord := today_ord - (((today_ord + 3) % 7 + 7) % 7)
	active_start_ord := today_ord if job.cycle == .Daily else week_start_ord
	active_end_ord := today_ord if job.cycle == .Daily else (week_start_ord + 6)
	active_cost_pico: u128
	active_has_events := false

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
			if ord >= active_start_ord && ord <= active_end_ord {
				active_cost_pico += b.cost_pico
				active_has_events = true
			}
			if ord >= first_ord && ord <= last_ord {
				dk := Agg_Key{slot = ord, source = b.source, model_id = b.model_id}
				if cur, okd := &daily_map[dk]; okd {
					cur.input += b.input
					cur.output += b.output
					cur.creation += b.creation
					cur.read += b.read
					cur.cost_pico += b.cost_pico
				} else {
					daily_map[dk] = Agg_Val{b.input, b.output, b.creation, b.read, b.cost_pico}
				}
			}
			if ord >= subday_first_ord && ord <= last_ord {
				sk := Agg_Key{slot = local_secs, source = b.source, model_id = b.model_id}
				if cur, oks := &subday_map[sk]; oks {
					cur.input += b.input
					cur.output += b.output
					cur.creation += b.creation
					cur.read += b.read
					cur.cost_pico += b.cost_pico
				} else {
					subday_map[sk] = Agg_Val{b.input, b.output, b.creation, b.read, b.cost_pico}
				}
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
	_ = active_has_events

	// Sort daily cells by (ordinal, source, model_id) and pack into proj.cells.
	daily_list: [dynamic]Cell_Sort_Item
	daily_list.allocator = scratch
	reserve(&daily_list, len(daily_map))
	for k, v in daily_map { append(&daily_list, Cell_Sort_Item{k, v}) }
	slice.sort_by(daily_list[:], proc(a, b: Cell_Sort_Item) -> bool {
		if a.key.slot != b.key.slot { return a.key.slot < b.key.slot }
		if a.key.source != b.key.source { return a.key.source < b.key.source }
		return a.key.model_id < b.key.model_id
	})

	for item in daily_list {
		if proj.cell_count >= gauge.MAX_CELLS { break }
		mname := dc.models[item.key.model_id] if int(item.key.model_id) < len(dc.models) else "unknown"
		key_spans, okk := gauge.pack_identity(proj, gauge.MACHINE, source_agent_name(item.key.source), mname)
		if !okk { break }
		tot := item.val.input + item.val.output + item.val.creation + item.val.read
		proj.cells[proj.cell_count] = gauge.Cell{
			date_ordinal = item.key.slot,
			key          = key_spans,
			cost         = pico_to_decimal(item.val.cost_pico),
			input        = item.val.input,
			output       = item.val.output,
			creation     = item.val.creation,
			read         = item.val.read,
			total_tokens = tot,
		}
		proj.cell_count += 1
	}

	// Sort subday cells by (local_bucket_15m, source, model_id) and pack into proj.subday_cells.
	sub_list: [dynamic]Cell_Sort_Item
	sub_list.allocator = scratch
	reserve(&sub_list, len(subday_map))
	for k, v in subday_map { append(&sub_list, Cell_Sort_Item{k, v}) }
	slice.sort_by(sub_list[:], proc(a, b: Cell_Sort_Item) -> bool {
		if a.key.slot != b.key.slot { return a.key.slot < b.key.slot }
		if a.key.source != b.key.source { return a.key.source < b.key.source }
		return a.key.model_id < b.key.model_id
	})

	for item in sub_list {
		if proj.subday_count >= gauge.MAX_SUBDAY_CELLS { break }
		mname := dc.models[item.key.model_id] if int(item.key.model_id) < len(dc.models) else "unknown"
		key_spans, okk := gauge.pack_identity(proj, gauge.MACHINE, source_agent_name(item.key.source), mname)
		if !okk { break }
		tot := item.val.input + item.val.output + item.val.creation + item.val.read
		proj.subday_cells[proj.subday_count] = gauge.Cell{
			date_ordinal = item.key.slot,
			key          = key_spans,
			cost         = pico_to_decimal(item.val.cost_pico),
			input        = item.val.input,
			output       = item.val.output,
			creation     = item.val.creation,
			read         = item.val.read,
			total_tokens = tot,
		}
		proj.subday_count += 1
	}

	return true, true
}
