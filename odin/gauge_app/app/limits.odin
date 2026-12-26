#+build darwin
package main

// The off-UI limits reader and the presentation of the headless gauge_app
// quota results, plus the two host capabilities they need: read approval and
// the local time zone.

import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import p "core:sys/posix"
import gauge ".."
import tm "../../tray_model"
import ob "../onboarding"

// The reader's mailbox value: a raw parse, reprojected at every publication.
Limits_Result :: gauge.Limit_Observation

parse_limits :: proc(data: []u8, out: ^Limits_Result) -> bool {
	return gauge.parse_limit_cache(data, out, context.allocator)
}

// Local UTC offset in effect at one instant (DST aware).
system_offset :: proc(ctx: rawptr, secs: i64) -> (i32, bool) {
	_ = ctx
	t := p.time_t(secs)
	res: p.tm
	if p.localtime_r(&t, &res) == nil {return 0, false}
	off := i64(res.tm_gmtoff)
	if off < -i64(gauge.LIMIT_OFFSET_MAX) || off > i64(gauge.LIMIT_OFFSET_MAX) {return 0, false}
	return i32(off), true
}

// Zone rules for publication; a zero host means the system zone.
zone_host :: proc(zone: gauge.Limits_Host) -> gauge.Limits_Host {
	if zone.offset == nil {return {offset = system_offset}}
	return zone
}

// The offset at one instant under the given rules; 0 when unavailable.
local_offset :: proc(secs: i64, zone: gauge.Limits_Host = {}) -> i32 {
	host := zone_host(zone)
	off, ok := host.offset(host.ctx, secs)
	return off if ok else 0
}

// Local timezone abbreviation (e.g. "JST", "PST", "UTC") from the system clock.
local_tz_label :: proc(secs: i64, buf: []u8) -> string {
	t := p.time_t(secs)
	res: p.tm
	if p.localtime_r(&t, &res) == nil || res.tm_zone == nil { return "UTC" }
	z := string(cstring(res.tm_zone))
	if len(z) == 0 { return "UTC" }
	n := min(len(z), len(buf))
	copy(buf[:n], z[:n])
	return string(buf[:n])
}

// suppress_unknown clears every retained value of a provider whose effective
// state carries no measurement. tray_model renders whatever it is given, so
// the gauge_app boundary guarantees it never sees fields on such a provider.
suppress_unknown :: proc(item: ^tm.Provider) {
	if item.status == .Unavailable || item.status == .Unauthorized {
		item^ = {key = item.key, status = item.status}
	}
}

limit_reset :: proc(r: gauge.Limit_Reset) -> (out: tm.Stamp) {
	if !r.present || r.omit {return}
	out.present = true
	out.at.secs = r.at.secs
	out.at.nanos = r.at.nanos
	out.offset = r.offset
	return
}

limit_window :: proc(w: gauge.Limit_Window) -> (out: tm.Window) {
	if !w.present {return}
	out.present = true
	out.used = {true, w.used}
	out.remaining = {true, w.remaining}
	out.reset = limit_reset(w.reset)
	return
}

// limit_provider is the only path from an observation to tray_model.
limit_provider :: proc(key: tm.ProviderKey, v: gauge.Limit_Provider) -> (item: tm.Provider) {
	item.key = key
	switch v.status {
	case .Ok: item.status = .Ok
	case .Stale: item.status = .Stale
	case .Unauthorized: item.status = .Unauthorized
	case .Unavailable: item.status = .Unavailable
	}
	item.five_hour = limit_window(v.five_hour)
	item.weekly = limit_window(v.weekly)
	if c := v.credits; c.present {
		item.credits.present = true
		item.credits.enabled = true
		item.credits.used = {c.has_used, c.used}
		item.credits.balance = {c.has_balance, c.balance}
		item.credits.reset = limit_reset(c.reset)
	}
	suppress_unknown(&item)
	return
}

// Pure live-clock reprojection of a cached parse. Every provider is judged
// against `now`: eligibility (future-dated or invalid observations are
// unavailable), age staleness, window and credit reset expiry, and the local
// offset of each reset instant.
project_limits :: proc(cache: ^Limits_Result, now: i64, out: ^[5]tm.Provider, codex_at: ^i64 = nil, zone: gauge.Limits_Host = {}) {
	lim: gauge.Limits
	gauge.project_limit_cache(cache, {secs = now}, &lim)
	gauge.localize_limits(&lim, zone_host(zone), {secs = now})
	for v, i in lim.providers {out[i] = limit_provider(tm.ProviderKey(i), v)}
	if codex_at != nil && lim.providers[1].status != .Unavailable {codex_at^ = lim.codex_at}
}

// Observations are a cache, never estimates derived from token cost. Keep
// the five slots stable even when a provider has no current observation.
decode_limits :: proc(data: []u8, now: i64, out: ^[5]tm.Provider, codex_at: ^i64 = nil) -> bool {
	cache: Limits_Result
	if !parse_limits(data, &cache) {return false}
	project_limits(&cache, now, out, codex_at)
	return true
}

// The automatic session's check, repeated on the reader right before opening.
approve_limits :: proc(ctx: rawptr, path: string, allocator: mem.Allocator) -> bool {
	c := (^Ctx)(ctx)
	return !c.automatic || ob.recheck_limits(c.session, path, allocator) == .None
}

// True when an explicit read-only rate-limits file is configured.
has_limits_file :: proc(c: ^Ctx) -> bool {
	return c != nil && c.cfg.limits_explicit && c.cfg.rate_limits != ""
}

needs_limits_worker :: proc(c: ^Ctx) -> bool {
	return has_limits_file(c) || (c.automatic && FIXTURE_DIR == "")
}

Limits_Stat :: struct {
	valid:      bool,
	dev:        p.dev_t,
	ino:        p.ino_t,
	size:       p.off_t,
	mtime_sec:  int,
	mtime_nsec: int,
	ctime_sec:  int,
	ctime_nsec: int,
}

// Production read sequence, run on the Limits_Worker thread (tests may call
// it directly). Only an explicitly supplied or approved file may be read; the
// check happens before any recheck, open, fstat or read.
limits_read :: proc(c: ^Ctx) -> (res: Limits_Result) {
	gauge.read_limit_observation(&c.cfg, {ctx = c, approve = approve_limits}, &res, c.allocator)
	return
}

// Fast, zero-allocation stat check used on the main pump tick (~1s idle) so
// external updates or removals of rate-limits.json are detected immediately.
limits_file_changed :: proc(c: ^Ctx) -> bool {
	if !has_limits_file(c) { return false }
	path := c.cfg.rate_limits
	if len(path) == 0 || len(path) > gauge.MAX_PATH_BYTES { return false }
	buf: [gauge.MAX_PATH_BYTES + 1]u8
	copy(buf[:len(path)], path)
	buf[len(path)] = 0
	st: p.stat_t
	if p.lstat(cstring(&buf[0]), &st) != .OK || !p.S_ISREG(st.st_mode) {
		if c.last_limits_stat.valid {
			c.last_limits_stat = {}
			return true
		}
		return false
	}
	cur := Limits_Stat{
		valid      = true,
		dev        = st.st_dev,
		ino        = st.st_ino,
		size       = st.st_size,
		mtime_sec  = int(st.st_mtim.tv_sec),
		mtime_nsec = int(st.st_mtim.tv_nsec),
		ctime_sec  = int(st.st_ctim.tv_sec),
		ctime_nsec = int(st.st_ctim.tv_nsec),
	}
	if c.last_limits_stat.valid && c.last_limits_stat == cur { return false }
	c.last_limits_stat = cur
	return true
}

// Stat-cached read used by the persistent Limits_Worker thread: skips file
// reads and JSON parsing when the approved file's identity and timestamps
// match the last valid parse.
limits_read_cached :: proc(lw: ^Limits_Worker) -> (res: Limits_Result) {
	c := lw.ctx
	if !has_limits_file(c) {
		lw.cache_stat = {}
		lw.cache_obs = {}
		return lw.live_obs
	}
	if !approve_limits(c, c.cfg.rate_limits, c.allocator) {
		lw.cache_stat = {}
		lw.cache_obs = {}
		return
	}
	name, name_err := strings.clone_to_cstring(c.cfg.rate_limits, c.allocator)
	if name_err == nil {
		defer delete(name, c.allocator)
		fd := p.open(name, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
		if fd >= 0 {
			st: p.stat_t
			ok := p.fstat(fd, &st) == .OK && p.S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size <= gauge.LIMIT_FILE_MAX
			_ = p.close(fd)
			if ok {
				cur := Limits_Stat{
					valid      = true,
					dev        = st.st_dev,
					ino        = st.st_ino,
					size       = st.st_size,
					mtime_sec  = int(st.st_mtim.tv_sec),
					mtime_nsec = int(st.st_mtim.tv_nsec),
					ctime_sec  = int(st.st_ctim.tv_sec),
					ctime_nsec = int(st.st_ctim.tv_nsec),
				}
				if lw.cache_stat.valid && lw.cache_stat == cur && lw.cache_obs.valid {
					return lw.cache_obs
				}
				res = limits_read(c)
				if res.valid {
					lw.cache_stat = cur
					lw.cache_obs = res
				} else {
					lw.cache_stat = {}
					lw.cache_obs = {}
				}
				return
			}
		}
	}
	lw.cache_stat = {}
	lw.cache_obs = {}
	return limits_read(c)
}

// Coalesced off-UI reader: any number of requests while one is pending or
// running collapse into one more read. The main thread never blocks on it.
Limits_Worker :: struct {
	mutex:      sync.Mutex,
	cond:       sync.Cond,
	thread:     ^thread.Thread,
	started:    bool,
	joined:     bool,
	pending:        bool,
	manual_refresh: bool,
	running:        bool,
	shutdown:   bool,
	has_result: bool,
	result:     Limits_Result,
	// Bitmask of providers skipped by live fetching (bit 0=claude..4=muse).
	fetch_skip_mask:   u32,
	// Bitmask of providers with cached HTTP 401/403 or expired OAuth (cleared only on success).
	unauthorized_mask: u32,
	cache_stat: Limits_Stat,
	cache_obs:  Limits_Result,
	live_obs:   Limits_Result, // worker-owned observations when no file was configured
	fetch:      Limits_Fetch_State,
	ctx:        ^Ctx,
}

limits_worker_start :: proc(c: ^Ctx) -> bool {
	lw := &c.limits_worker
	if lw.started {return false}
	lw.ctx = c
	lw.thread = thread.create_and_start_with_data(lw, limits_worker_loop, nil, .Normal, false, "gauge-limits")
	if lw.thread == nil {return false}
	lw.started = true
	return true
}

limits_worker_stop :: proc(lw: ^Limits_Worker) {
	sync.lock(&lw.mutex)
	lw.shutdown = true
	lw.pending = false
	sync.cond_broadcast(&lw.cond)
	sync.unlock(&lw.mutex)
	if lw.started && !lw.joined && lw.thread != nil {
		thread.join(lw.thread)
		lw.joined = true
	}
	if lw.thread != nil {
		thread.destroy(lw.thread)
		lw.thread = nil
	}
}

limits_worker_request :: proc(lw: ^Limits_Worker, manual := false) {
	if !lw.started {return}
	sync.lock(&lw.mutex)
	lw.pending = true
	if manual { lw.manual_refresh = true }
	sync.cond_broadcast(&lw.cond)
	sync.unlock(&lw.mutex)
}

limits_worker_in_flight :: proc(lw: ^Limits_Worker) -> bool {
	sync.lock(&lw.mutex)
	defer sync.unlock(&lw.mutex)
	return lw.pending || lw.running || lw.has_result
}

limits_worker_take :: proc(lw: ^Limits_Worker) -> (res: Limits_Result, got: bool) {
	sync.lock(&lw.mutex)
	defer sync.unlock(&lw.mutex)
	if !lw.has_result {return}
	res, got = lw.result, true
	lw.has_result = false
	return
}

limits_worker_loop :: proc(data: rawptr) {
	lw := (^Limits_Worker)(data)
	for {
		sync.lock(&lw.mutex)
		for !lw.pending && !lw.shutdown {sync.cond_wait(&lw.cond, &lw.mutex)}
		if lw.shutdown {
			sync.unlock(&lw.mutex)
			return
		}
		lw.pending = false
		manual := lw.manual_refresh
		lw.manual_refresh = false
		lw.running = true
		sync.unlock(&lw.mutex)

		res := limits_read_cached(lw)

		sync.lock(&lw.mutex)
		if !lw.shutdown {
			lw.result = res
			lw.has_result = true
		}
		sync.unlock(&lw.mutex)

		if lw.ctx != nil && lw.ctx.automatic {
			_ = limits_fetch_due(lw, manual)
		}

		sync.lock(&lw.mutex)
		lw.running = false
		sync.unlock(&lw.mutex)
	}
}

// Wall-clock seconds at publication; honors the worker's fixed test clock.
ctx_now_secs :: proc(c: ^Ctx) -> i64 {
	if c.worker.fixed_now {return c.worker.fixed_secs}
	return time.time_to_unix(time.now())
}

// publish_limits fills the bank's provider quotas from the cached parse and
// the committed Codex log quota, judged against the live clock `now`. It is
// pure and in-memory: no file is read here, whatever the spend status.
publish_limits :: proc(c: ^Ctx, b: ^Bank, now: i64) {
	skip := current_fetch_skip_mask(c)
	b.codex_observed = 0
	b.snap.tray.response_present = false
	b.snap.tray.providers = nil
	// Keep enabled provider slots visible while offline without manufacturing a
	// successful tray response or presenting missing data as zero.
	subs := &b.snap.source.subscriptions
	subs.count = 0
	for i in 0..<len(b.providers) {
		if skip & (u32(1) << uint(i)) != 0 { continue }
		subs.items[subs.count] = {u8(i),-1,-1,true}
		subs.count += 1
	}
	if c.cached_limits.valid {
		project_limits(&c.cached_limits, now, &b.providers, &b.codex_observed, c.zone)
		subs^ = {} // resident_app derives these from the accepted response
		b.snap.tray.providers = b.providers[:]
		b.snap.tray.response_present = true
	}
	if skip & (u32(1) << uint(tm.ProviderKey.Codex)) == 0 {
		merge_codex(b, c.cached_codex_quota, now, c.zone)
	}
	if b.snap.tray.response_present {
		// Compact out any vendor disabled in Settings -> Data sources so it is
		// hidden from both the tray/menu and Dashboard Subscription Usage.
		if skip != 0 {
			kept := 0
			for p in b.snap.tray.providers {
				if skip & (u32(1) << uint(p.key)) != 0 { continue }
				b.providers[kept] = p
				kept += 1
			}
			b.snap.tray.providers = b.providers[:kept]
		}
		// Countdowns and staleness follow the live clock, not the scan time.
		b.snap.tray.now.secs = now
		b.snap.tray.now.nanos = 0
		b.snap.tray.now_offset = local_offset(now, c.zone)
	}
}

// Apply the cached auth-failure status where no valid observation exists,
// including the placeholder slots of ready_unavailable. It is cleared by the
// next successful fetch for that provider.
apply_unauthorized :: proc(c: ^Ctx, b: ^Bank) {
	if !b.snap.tray.response_present {return}
	unauth := sync.atomic_load(&c.limits_worker.unauthorized_mask)
	c.last_unauthorized_mask = unauth
	if unauth == 0 {return}
	for &p in b.snap.tray.providers {
		if p.status == .Unavailable && (unauth & (u32(1) << uint(p.key))) != 0 {
			p.status = .Unauthorized
			suppress_unknown(&p)
		}
	}
}

// ready_unavailable is the Ready presentation of "no observation": five
// keyed Unavailable slots with no fields. publish_limits keeps its absent
// response; only a Ready snapshot with neither cache nor log calls this.
ready_unavailable :: proc(b: ^Bank, skip: u32 = 0) {
	if b.snap.tray.response_present {return}
	kept := 0
	for i in 0..<len(b.providers) {
		if skip & (u32(1) << uint(i)) != 0 { continue }
		b.providers[kept] = {key = tm.ProviderKey(i), status = .Unavailable}
		kept += 1
	}
	b.snap.source.subscriptions = {}
	b.snap.tray.providers = b.providers[:kept]
	b.snap.tray.response_present = true
}

// merge_codex applies the headless log selection to an already filled bank.
// Windows from different observation times are never combined, and nothing
// is carried over from a reused snapshot bank.
merge_codex :: proc(b: ^Bank, q: gauge.Codex_Quota, now: i64, zone: gauge.Limits_Host = {}) {
	item := &b.providers[int(tm.ProviderKey.Codex)]
	lim: gauge.Limits
	lim.present = b.snap.tray.response_present
	lim.codex_at = b.codex_observed
	if lim.present {
		v := &lim.providers[1]
		v.weekly.present = item.weekly.present
		v.five_hour.present = item.five_hour.present
		if c := item.credits; c.present && c.enabled {
			v.credits.present = true
			v.credits.reset.present = c.reset.present
			v.credits.reset.at = {secs = c.reset.at.secs, nanos = c.reset.at.nanos}
		}
	}
	if !gauge.merge_limit_log(&lim, q, {secs = now}) {return}
	gauge.localize_limits(&lim, zone_host(zone), {secs = now})
	// The log supplies windows only; the cached credit is kept as published.
	credits := item.credits if b.snap.tray.response_present else tm.Credits{}
	ready_unavailable(b)
	item^ = limit_provider(.Codex, lim.providers[1])
	item.credits = credits
	b.codex_observed = lim.codex_at
}
