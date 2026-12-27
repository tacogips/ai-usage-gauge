#+build darwin
package main

// Concurrent multi-vendor directory walking (Claude / Codex / Antigravity in
// parallel) and parallel changed-file streaming/pricing with deterministic
// single-threaded merge into Dir_Cache.

import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import gauge ".."
import S "../../usage_sources"
import snap "../../usage_snapshot"
import SW "../../usage_snapshot/windows"

PARSE_MAX_WORKERS :: 4

// Thread-safe allocator wrapper so parallel worker threads remain safe even
// when `dc.allocator` is a non-synchronized testing Tracking_Allocator.
@(private = "package")
Locked_Alloc_State :: struct {
	backing: mem.Allocator,
	mu:      sync.Mutex,
}

@(private = "file")
locked_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	s := (^Locked_Alloc_State)(allocator_data)
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, location)
}

@(private = "file")
make_locked_allocator :: proc(s: ^Locked_Alloc_State, backing: mem.Allocator) -> mem.Allocator {
	s.backing = backing
	return mem.Allocator{procedure = locked_alloc_proc, data = s}
}

// ---- Phase 1: Parallel 3-vendor directory walk ------------------------------

@(private = "file")
Vendor_Walk_Task :: struct {
	vendor:     int, // 0=Claude, 1=Codex, 2=Antigravity
	home:       string,
	min_mtime:  i64,
	hot_cutoff: i64,
	stop:       ^u32,
	tree:       ^map[string]Cached_Dir,
	tree_alloc: mem.Allocator,
	arena:      mem.Dynamic_Arena,
	out:        [dynamic]Walk_File,
	complete:   bool,
}

@(private = "file")
vendor_walk_run :: proc(t: ^Vendor_Walk_Task) {
	scratch := mem.dynamic_arena_allocator(&t.arena)
	t.out.allocator = scratch
	switch t.vendor {
	case 0:
		if root, err := strings.concatenate({t.home, "/.claude/projects"}, scratch); err == nil {
			t.complete = walk_jsonl_dir_cached(t.tree, t.tree_alloc, root, .Claude, 4, t.min_mtime, t.hot_cutoff, t.stop, &t.out, scratch)
		}
	case 1:
		if root, err := strings.concatenate({t.home, "/.codex/sessions"}, scratch); err == nil {
			t.complete = walk_jsonl_dir_cached(t.tree, t.tree_alloc, root, .Codex, 4, t.min_mtime, t.hot_cutoff, t.stop, &t.out, scratch)
		}
	case 2:
		t.complete = walk_agy_dirs_cached(t.tree, t.tree_alloc, t.home, t.min_mtime, t.hot_cutoff, t.stop, &t.out, scratch)
	}
}

// Walks enabled local vendors (Claude, Codex, Antigravity) concurrently on
// separate threads (running the last enabled vendor on the calling thread) and
// merges their discovered files in deterministic vendor order.
@(private = "package")
walk_local_vendors_parallel :: proc(
	dc: ^Dir_Cache,
	enabled_mask: u32,
	min_mtime, hot_cutoff: i64,
	stop: ^u32,
	out: ^[dynamic]Walk_File,
	scratch: mem.Allocator,
) -> bool {
	bits := [3]u32{gauge.SRC_CLAUDE_BIT, gauge.SRC_CODEX_BIT, gauge.SRC_AGY_BIT}
	active_count := 0
	last_active := -1
	for i in 0 ..< 3 {
		if enabled_mask & bits[i] != 0 {
			active_count += 1
			last_active = i
		}
	}
	if active_count == 0 { return true }

	locked := make_locked_allocator(&dc.alloc_lock, dc.allocator)

	tasks: [3]Vendor_Walk_Task
	threads: [3]^thread.Thread
	for i in 0 ..< 3 {
		if enabled_mask & bits[i] == 0 { continue }
		dc.dir_trees[i].allocator = locked
		for _, &cd in dc.dir_trees[i] {
			cd.subdirs.allocator = locked
			cd.files.allocator = locked
		}
		tasks[i] = Vendor_Walk_Task{
			vendor     = i,
			home       = dc.home,
			min_mtime  = min_mtime,
			hot_cutoff = hot_cutoff,
			stop       = stop,
			tree       = &dc.dir_trees[i],
			tree_alloc = locked,
			complete   = true,
		}
		mem.dynamic_arena_init(&tasks[i].arena, locked, locked)
		if i != last_active {
			// lifetime: tasks remains in this frame until the thread.destroy join loop below.
			threads[i] = thread.create_and_start_with_poly_data(&tasks[i], vendor_walk_run, nil, .Normal, false, "gauge-walk")
			if threads[i] == nil {
				vendor_walk_run(&tasks[i])
			}
		}
	}
	// Run the last enabled vendor on the current thread to avoid an extra spawn.
	vendor_walk_run(&tasks[last_active])

	complete := true
	for i in 0 ..< 3 {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
		if enabled_mask & bits[i] == 0 { continue }
		// Restore dc.allocator before stack-local `lock_state` goes out of scope.
		dc.dir_trees[i].allocator = dc.allocator
		for _, &cd in dc.dir_trees[i] {
			cd.subdirs.allocator = dc.allocator
			cd.files.allocator = dc.allocator
		}
		if !tasks[i].complete { complete = false }
		for wf in tasks[i].out {
			if cloned, err := strings.clone(wf.path, scratch); err == nil {
				copy_wf := wf
				copy_wf.path = cloned
				append(out, copy_wf)
			}
		}
		mem.dynamic_arena_destroy(&tasks[i].arena)
	}
	return complete
}

// ---- Phase 2: Parallel changed-file streaming & pricing ---------------------

@(private = "file")
Raw_Bucket_Key :: struct {
	bucket_15m: i64,
	source:     u8,
	model:      string,
	dir:        string,
	effort:     string,
}

@(private = "file")
Raw_Bucket :: struct {
	key:       Raw_Bucket_Key,
	input:     u64,
	output:    u64,
	creation:  u64,
	read:      u64,
	cost_pico: u128,
}

@(private = "package")
Parse_Job :: struct {
	wf:         Walk_File,
	fid:        u128,
	can_resume: bool,
	resume:     S.Codex_Resume,
	has_quota:  bool,
	quota:      S.Codex_Quota,
	// Output owned by `arena` (populated by worker thread).
	arena_ready: bool,
	arena:       mem.Dynamic_Arena,
	ok:          bool,
	raw_out:     [dynamic]Raw_Bucket,
}

@(private = "file")
Raw_Emit_Ctx :: struct {
	buckets: ^map[Raw_Bucket_Key]Raw_Bucket,
	scratch: mem.Allocator,
}

@(private = "file")
on_stream_event_raw :: proc(raw: rawptr, ev: S.Stream_Event) {
	ec := (^Raw_Emit_Ctx)(raw)
	if len(ev.model) == 0 { return }
	dir_short := shorten_directory(ev.directory)
	effort_trim := strings.trim_space(ev.effort)
	if len(effort_trim) > int(gauge.IDENTITY_EFFORT_BYTES) { effort_trim = "" }
	priced, perr := snap.price_event(
		ev.source, ev.model, ev.timestamp_secs,
		ev.input, ev.output, ev.cache_creation, ev.cache_read, ev.cache_5m, ev.cache_1h,
		snap.RateBook{}, ec.scratch,
	)
	cost_pico := decimal_to_pico(priced.cost) if (perr == .None && !priced.unpriced) else 0
	b15 := SW.floor_div_i64(ev.timestamp_secs, 900) * 900
	probe := Raw_Bucket_Key{bucket_15m = b15, source = u8(ev.source), model = ev.model, dir = dir_short, effort = effort_trim}
	if cur, exists := &ec.buckets^[probe]; exists {
		cur.input += ev.input
		cur.output += ev.output
		cur.creation += ev.cache_creation
		cur.read += ev.cache_read
		cur.cost_pico += cost_pico
	} else {
		cm, merr := strings.clone(ev.model, ec.scratch)
		if merr != nil { return }
		cd := ""
		if len(dir_short) > 0 {
			if s, derr := strings.clone(dir_short, ec.scratch); derr == nil { cd = s }
		}
		ce := ""
		if len(effort_trim) > 0 {
			if s, eerr := strings.clone(effort_trim, ec.scratch); eerr == nil { ce = s }
		}
		k := Raw_Bucket_Key{bucket_15m = b15, source = u8(ev.source), model = cm, dir = cd, effort = ce}
		ec.buckets^[k] = Raw_Bucket{
			key       = k,
			input     = ev.input,
			output    = ev.output,
			creation  = ev.cache_creation,
			read      = ev.cache_read,
			cost_pico = cost_pico,
		}
	}
}

@(private = "file")
Parse_Pool :: struct {
	jobs:     []Parse_Job,
	next_idx: u32,
	stop:     ^u32,
	locked:   mem.Allocator,
}

@(private = "file")
parse_pool_worker :: proc(pool: ^Parse_Pool) {
	for {
		if pool.stop != nil && sync.atomic_load(pool.stop) != 0 { return }
		idx := int(sync.atomic_add(&pool.next_idx, 1))
		if idx >= len(pool.jobs) { return }
		j := &pool.jobs[idx]
		mem.dynamic_arena_init(&j.arena, pool.locked, pool.locked)
		j.arena_ready = true
		scratch := mem.dynamic_arena_allocator(&j.arena)
		bmap: map[Raw_Bucket_Key]Raw_Bucket
		bmap.allocator = scratch
		ec := Raw_Emit_Ctx{buckets = &bmap, scratch = scratch}
		resume_ptr := &j.resume if j.wf.source == .Codex else nil
		j.ok = S.stream_scan_file(j.wf.path, j.wf.source, pool.stop, &ec, on_stream_event_raw, &j.quota, scratch, resume_ptr)
		if j.ok && len(bmap) > 0 {
			j.raw_out.allocator = scratch
			reserve(&j.raw_out, len(bmap))
			for _, rb in bmap {
				append(&j.raw_out, rb)
			}
		}
	}
}

// Parses changed files in parallel across up to PARSE_MAX_WORKERS threads, then
// merges results deterministically into `dc.files` on the calling thread.
// Returns false only if stopped early.
@(private = "package")
parse_and_merge_changed_files :: proc(
	dc: ^Dir_Cache,
	jobs: []Parse_Job,
	stop: ^u32,
	scratch: mem.Allocator,
) -> bool {
	if len(jobs) == 0 { return true }

	locked := make_locked_allocator(&dc.alloc_lock, dc.allocator)

	pool := Parse_Pool{jobs = jobs, stop = stop, locked = locked}
	worker_count := min(len(jobs), PARSE_MAX_WORKERS)
	threads: [PARSE_MAX_WORKERS]^thread.Thread
	for i in 0 ..< worker_count - 1 {
		// lifetime: pool remains in this frame until the thread.destroy join loop below.
		threads[i] = thread.create_and_start_with_poly_data(&pool, parse_pool_worker, nil, .Normal, false, "gauge-parse")
	}
	parse_pool_worker(&pool)
	for i in 0 ..< worker_count - 1 {
		if threads[i] != nil {
			thread.join(threads[i])
			thread.destroy(threads[i])
		}
	}

	stopped := stop != nil && sync.atomic_load(stop) != 0
	bmap: map[Bucket_Key]Cached_Bucket
	bmap.allocator = scratch

	for &j in jobs {
		defer if j.arena_ready { mem.dynamic_arena_destroy(&j.arena) }
		if stopped || !j.ok { continue }
		clear(&bmap)
		if j.can_resume {
			if existing, found := &dc.files[j.fid]; found {
				for b in existing.buckets {
					bmap[Bucket_Key{b.bucket_15m, b.source, b.model_id, b.dir_id, b.effort_id}] = b
				}
			}
		}
		for rb in j.raw_out {
			mid, mok := intern_model(dc, rb.key.model)
			if !mok { continue }
			did := intern_dir(dc, rb.key.dir)
			eid := intern_effort(dc, rb.key.effort)
			k := Bucket_Key{rb.key.bucket_15m, rb.key.source, mid, did, eid}
			if cur, exists := &bmap[k]; exists {
				cur.input += rb.input
				cur.output += rb.output
				cur.creation += rb.creation
				cur.read += rb.read
				cur.cost_pico += rb.cost_pico
			} else {
				bmap[k] = Cached_Bucket{
					bucket_15m = rb.key.bucket_15m,
					source     = rb.key.source,
					model_id   = mid,
					dir_id     = did,
					effort_id  = eid,
					input      = rb.input,
					output     = rb.output,
					creation   = rb.creation,
					read       = rb.read,
					cost_pico  = rb.cost_pico,
				}
			}
		}
		fe := File_Entry{
			key       = j.wf.key,
			source    = u8(j.wf.source),
			has_quota = j.quota.weekly.present || j.quota.five_hour.present,
			quota     = j.quota,
			resume    = j.resume,
		}
		fe.buckets.allocator = dc.allocator
		if len(bmap) > 0 {
			reserve(&fe.buckets, len(bmap))
			for _, b in bmap {
				append(&fe.buckets, b)
			}
		}
		if old, exists := &dc.files[j.fid]; exists {
			delete(old.buckets)
		}
		dc.files[j.fid] = fe
		dc.dirty = true
	}
	return !stopped
}
