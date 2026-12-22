package gauge_app

// Synchronous execution of one offline query. The host owns the lease and
// the process; this file owns descriptors, the worker, scratch and quota
// merging, stages one bounded response and releases everything before
// returning. Nothing here consults HOME, caches, providers, UI or network.

import "core:mem"
import "core:strings"
import "core:sys/posix"
import S "../usage_sources"

Query_Output :: struct {
	code: int, // 0 success, 1 partial or hard failure
	diag: string, // "" or a fixed stderr word; never input-derived text
	out:  Out_Buf,
}

Query_Env :: struct {
	fixed_now: bool, // tests: fixed UTC clock
	now_secs:  i64,
	stop:      S.Stop,
}

// Flags any failed allocation so a malformed-looking parse caused by memory
// pressure becomes a hard failure instead of a partial document verdict.
@(private)
Flag_Alloc :: struct {
	backing: mem.Allocator,
	failed:  bool,
}

@(private)
flag_alloc_proc :: proc(
	data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
	old_ptr: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := (^Flag_Alloc)(data)
	b, err := f.backing.procedure(f.backing.data, mode, size, alignment, old_ptr, old_size, loc)
	if err != nil && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		f.failed = true
	}
	return b, err
}

@(private)
open_regular :: proc(path: string, allocator: mem.Allocator) -> (fd: posix.FD, size: i64, ok: bool) {
	name := strings.clone_to_cstring(path, allocator)
	if name == nil { return -1, 0, false }
	defer delete(name, allocator)
	fd = posix.open(name, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 { return -1, 0, false }
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) {
		_ = posix.close(fd)
		return -1, 0, false
	}
	return fd, i64(st.st_size), true
}

// Bounded exact read of an explicit limits document (1..65536 bytes).
@(private)
read_limits_file :: proc(path: string, allocator: mem.Allocator) -> (data: []u8, ok: bool) {
	fd, size, opened := open_regular(path, allocator)
	if !opened { return nil, false }
	defer posix.close(fd)
	if size <= 0 || size > QUERY_LIMITS_MAX { return nil, false }
	buf, aerr := make([]u8, int(size), allocator)
	if aerr != nil { return nil, false }
	n := 0
	for n < len(buf) {
		count := posix.read(fd, raw_data(buf[n:]), uint(len(buf)) - uint(n))
		if count <= 0 {
			delete(buf, allocator)
			return nil, false
		}
		n += int(count)
	}
	return buf, true
}

@(private)
check_config_handles :: proc(cfg: ^Config, allocator: mem.Allocator) -> bool {
	for f in cfg.files {
		fd, _, ok := open_regular(f.path, allocator)
		if !ok { return false }
		_ = posix.close(fd)
	}
	if cfg.limits_explicit {
		fd, _, ok := open_regular(cfg.rate_limits, allocator)
		if !ok { return false }
		_ = posix.close(fd)
	}
	return true
}

// query_run executes one parsed request. On every failure path the output
// stays empty; the caller prints only res.diag.
query_run :: proc(req: ^Query_Request, backing: mem.Allocator, env: Query_Env) -> (res: Query_Output) {
	res.code = 1
	res.diag = "unavailable"
	flag := Flag_Alloc{backing = backing}
	allocator := mem.Allocator{procedure = flag_alloc_proc, data = &flag}

	if req.verb == .Config {
		if !check_config_handles(&req.cfg, allocator) { return }
		snap := Query_Snapshot{verb = .Config}
		if !render_query(&snap, req.json, &res.out) || flag.failed { res.out = {}; return }
		res.code = 0
		res.diag = ""
		return
	}

	w: Worker
	if !init_worker(&w, &req.cfg, allocator) {
		destroy_worker(&w)
		return
	}
	defer destroy_worker(&w)
	if env.fixed_now {
		w.fixed_now = true
		w.fixed_secs = env.now_secs
	} else {
		// One sample serves both the scan and quota expiry.
		w.fixed_secs, w.fixed_nanos = now_utc(&w)
		w.fixed_now = true
	}
	job := Job{
		id = 1, epoch = 1,
		enabled_mask = configured_mask(&req.cfg),
		cycle = .Daily,
		binding_key = binding_key_for(&req.cfg, configured_mask(&req.cfg)),
	}
	r := refresh(&w, job, env.stop, mem.dynamic_arena_allocator(&w.scratch_arena))
	switch r.outcome {
	case .Canceled: return
	case .Err: if r.diagnostic.stage != .Quality { return }
	case .Ok:
	}
	if flag.failed { return }

	now, _ := now_utc(&w)
	quota: Query_Quota
	cache_at: i64
	limits_ok := true
	if req.cfg.limits_explicit {
		data, read_ok := read_limits_file(req.cfg.rate_limits, allocator)
		if flag.failed { return }
		if read_ok {
			limits_ok = decode_query_limits(data, now, &quota, &cache_at, allocator)
			delete(data, allocator)
		} else {
			limits_ok = false
		}
		if flag.failed { return }
		if !limits_ok { quota = {} }
	}
	if w.evidence.scanned { merge_query_log(&quota, cache_at, w.evidence.quota, now) }

	snap := query_decide(req.verb, &w.evidence, r.outcome == .Ok, req.cfg.limits_explicit, limits_ok, quota)
	if !render_query(&snap, req.json, &res.out) {
		res.out = {}
		return
	}
	res.code = 0 if snap.status == .Ok else 1
	res.diag = ""
	return
}
