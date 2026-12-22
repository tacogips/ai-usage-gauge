#+build darwin
package main

import "core:encoding/json"
import "core:math"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import p "core:sys/posix"
import gauge ".."
import tm "../../tray_model"
import ob "../onboarding"

limit_number :: proc(v: json.Value) -> tm.OptF64 {
	n, ok := v.(f64)
	if !ok || math.is_nan(n) || math.is_inf(n) || n < 0 {return {}}
	return {true, n}
}

limit_stamp :: proc(v: json.Value) -> (i64, bool) {
	stamp, ok := v.(string)
	if !ok || len(stamp) < 20 || len(stamp) > 40 {return 0, false}
	// The pinned core parser accepts exactly two fractional digits.
	// Reset and freshness comparisons only use seconds.
	buf: [40]u8
	if stamp[19] == '.' {
		i := 20
		for i < len(stamp) && stamp[i] >= '0' && stamp[i] <= '9' {i += 1}
		if i == 20 || i > 29 || i == len(stamp) {return 0, false}
		copy(buf[:19], stamp[:19])
		n := copy(buf[19:], stamp[i:])
		stamp = string(buf[:19+n])
	}
	t, consumed := time.rfc3339_to_time_utc(stamp)
	return time.time_to_unix(t), consumed == len(stamp)
}

// Raw parsed observation of the rate-limits file. It keeps per-provider
// observation presence and time plus the unprojected windows, credits and
// reset instants; eligibility, age staleness, reset expiry and local offsets
// are recomputed against the live publication clock (project_limits).
Limits_Result :: struct {
	valid:            bool,
	observed_present: [5]bool,
	observed_at:      [5]i64,
	providers:        [5]tm.Provider,
}

LIMIT_STALE_SECS :: 300

// Raw JSON parse; reads no clock. Duplicate window kinds reject the document.
parse_limits :: proc(data: []u8, out: ^Limits_Result) -> bool {
	out^ = {}
	doc, err := json.parse(data, .JSON)
	if err != nil {return false}
	defer json.destroy_value(doc)
	root, ok := doc.(json.Object)
	if !ok {return false}
	for name, i in ([5]string{"claude","codex","gemini","kiro","muse"}) {
		item := &out.providers[i]
		item^ = {key = tm.ProviderKey(i), status = .Unavailable}
		obj, found := root[name].(json.Object)
		if !found {continue}
		at, valid := limit_stamp(obj["observedAt"])
		if !valid {continue}
		out.observed_present[i] = true
		out.observed_at[i] = at
		windows, _ := obj["windows"].(json.Array)
		for entry in windows {
			w, is_obj := entry.(json.Object)
			if !is_obj {continue}
			kind, _ := w["kind"].(string)
			if kind != "weekly" && kind != "fiveHour" {continue}
			slot := &item.weekly if kind == "weekly" else &item.five_hour
			if slot.present {return false}
			remaining := limit_number(w["remainingPercent"])
			used := limit_number(w["usedPercent"])
			if remaining.value > 100 {continue}
			if used.value > 100 {
				// Over-limit usage is clamped, never dropped.
				used = {true, 100}
				remaining = {true, 0}
			}
			if !remaining.present && used.present {remaining = {true, 100-used.value}}
			if !remaining.present {continue}
			if !used.present {used = {true, 100-remaining.value}}
			slot^ = {present = true, remaining = remaining, used = used}
			if reset, rok := limit_stamp(w["resetsAt"]); rok {
				slot.reset.present = true
				slot.reset.at.secs = reset
			}
		}
		if credits, has := obj["credits"].(json.Object); has {
			enabled, _ := credits["enabled"].(bool)
			used := limit_number(credits["usedPercent"])
			spent,cap := limit_number(credits["used"]),limit_number(credits["limit"])
			if !used.present && spent.present && cap.present && cap.value > 0 {
				used = {true,100*(spent.value/cap.value)}
			}
			if used.value > 100 {used = {}}
			item.credits = {present = true, enabled = enabled, used = used, balance = limit_number(credits["balance"])}
			if reset,parsed := limit_stamp(credits["resetsAt"]); parsed {
				item.credits.reset.present = true
				item.credits.reset.at.secs = reset
			}
		}
	}
	out.valid = true
	return true
}

// Local UTC offset in effect at one instant (DST aware); 0 when unavailable.
local_offset :: proc(secs: i64) -> i32 {
	t := p.time_t(secs)
	res: p.tm
	if p.localtime_r(&t, &res) == nil {return 0}
	off := i64(res.tm_gmtoff)
	if off < -86399 || off > 86399 {return 0}
	return i32(off)
}

// Pure live-clock reprojection of a cached parse. Every provider is judged
// against `now`: eligibility (future-dated or invalid observations are
// unavailable), age staleness, window and credit reset expiry, and the local
// offset of each reset instant.
project_limits :: proc(cache: ^Limits_Result, now: i64, out: ^[5]tm.Provider, codex_at: ^i64 = nil) {
	for i in 0..<5 {
		out[i] = {key = tm.ProviderKey(i), status = .Unavailable}
		if !cache.valid || !cache.observed_present[i] {continue}
		at := cache.observed_at[i]
		if gauge.quota_pick(now,true,at,false,0) != .Cache {continue}
		item := cache.providers[i]
		item.key = tm.ProviderKey(i)
		if item.key == .Codex && codex_at != nil {codex_at^ = at}
		stale := i128(now)-i128(at) > LIMIT_STALE_SECS
		for slot in ([2]^tm.Window{&item.weekly, &item.five_hour}) {
			if !slot.reset.present {continue}
			slot.reset.offset = local_offset(slot.reset.at.secs)
			if slot.reset.at.secs <= now {stale = true}
		}
		if item.credits.reset.present {
			item.credits.reset.offset = local_offset(item.credits.reset.at.secs)
			if item.credits.reset.at.secs <= now && item.credits.enabled {stale = true}
		}
		item.status = .Stale if stale else .Ok
		out[i] = item
	}
}

// Observations are a cache, never estimates derived from token cost. Keep
// the five slots stable even when a provider has no current observation.
decode_limits :: proc(data: []u8, now: i64, out: ^[5]tm.Provider, codex_at: ^i64 = nil) -> bool {
	cache: Limits_Result
	if !parse_limits(data, &cache) {return false}
	project_limits(&cache, now, out, codex_at)
	return true
}

// Production read sequence, run on the Limits_Worker thread (tests may call
// it directly). Only an explicitly supplied or approved file may be read; the
// parser's synthesized default path never authorizes a read, and the check
// happens before any recheck, open, fstat or read.
limits_read :: proc(c: ^Ctx) -> (res: Limits_Result) {
	file := c.cfg.rate_limits
	if file == "" || !c.cfg.limits_explicit {return}
	// Automatic sessions check the approved file again right before opening it.
	if c.automatic && ob.recheck_limits(c.session, file, c.allocator) != .None {return}
	name := strings.clone_to_cstring(file, c.allocator)
	defer delete(name, c.allocator)
	fd := p.open(name, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 {return}
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK || !p.S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 65536 {return}
	buf, err := make([]u8, int(st.st_size), c.allocator)
	if err != nil {return}
	defer delete(buf, c.allocator)
	n := 0
	for n < len(buf) {
		count := p.read(fd, raw_data(buf[n:]), uint(len(buf)) - uint(n))
		if count < 0 && p.get_errno() == .EINTR {continue}
		if count <= 0 {return}
		n += int(count)
	}
	if !parse_limits(buf, &res) {res = {}}
	return
}

// Coalesced off-UI reader: any number of requests while one is pending or
// running collapse into one more read. The main thread never blocks on it.
Limits_Worker :: struct {
	mutex:      sync.Mutex,
	cond:       sync.Cond,
	thread:     ^thread.Thread,
	started:    bool,
	joined:     bool,
	pending:    bool,
	running:    bool,
	shutdown:   bool,
	has_result: bool,
	result:     Limits_Result,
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

limits_worker_request :: proc(lw: ^Limits_Worker) {
	if !lw.started {return}
	sync.lock(&lw.mutex)
	lw.pending = true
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
		lw.running = true
		sync.unlock(&lw.mutex)

		res := limits_read(lw.ctx)

		sync.lock(&lw.mutex)
		lw.running = false
		if !lw.shutdown {
			lw.result = res
			lw.has_result = true
		}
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
	b.codex_observed = 0
	b.snap.tray.response_present = false
	b.snap.tray.providers = nil
	subs := &b.snap.source.subscriptions
	subs.count = len(b.providers)
	for i in 0..<subs.count {
		subs.items[i] = {u8(i),-1,-1,true}
	}
	if c.cached_limits.valid {
		project_limits(&c.cached_limits, now, &b.providers, &b.codex_observed)
		subs^ = {} // resident_app derives these from the accepted response
		b.snap.tray.providers = b.providers[:]
		b.snap.tray.response_present = true
	}
	merge_codex(b, c.cached_codex_quota, now)
	if b.snap.tray.response_present {
		// Countdowns and staleness follow the live clock, not the scan time.
		b.snap.tray.now.secs = now
		b.snap.tray.now.nanos = 0
		b.snap.tray.now_offset = local_offset(now)
	}
}

// Prefer one complete observation. Never combine windows from different
// observation times, or carry a provider over from a reused snapshot bank.
merge_codex :: proc(b: ^Bank, q: gauge.Codex_Quota, now: i64) {
	p := &b.providers[int(tm.ProviderKey.Codex)]
	cached := b.snap.tray.response_present && (p.weekly.present || p.five_hour.present)
	if gauge.quota_pick(now,cached,b.codex_observed,q.weekly.present || q.five_hour.present,q.at.secs) != .Log {return}
	cache_present := b.snap.tray.response_present && p.status != .Unavailable
	codex_cache_observed := b.codex_observed
	if !b.snap.tray.response_present {
		for &p,i in b.providers {p = {key=tm.ProviderKey(i),status=.Unavailable}}
		b.snap.source.subscriptions = {}
		b.snap.tray.providers = b.providers[:]
		b.snap.tray.response_present = true
	}
	// The log supplies subscription windows only. Preserve the independent
	// cache balance; its staleness follows the cache observation itself, not
	// the replaced windows.
	credits := p.credits
	credit_stale := cache_present && credits.enabled &&
		(i128(now)-i128(codex_cache_observed) > LIMIT_STALE_SECS || credits.reset.present && credits.reset.at.secs <= now)
	stale := i128(now)-i128(q.at.secs) > LIMIT_STALE_SECS || credit_stale
	p^ = {key=.Codex,credits=credits,status=.Stale if stale else .Ok}
	b.codex_observed = q.at.secs
	for w,i in ([2]type_of(q.weekly){q.weekly,q.five_hour}) {
		if !w.present {continue}
		slot := &p.weekly if i == 0 else &p.five_hour
		slot^ = {present=true,used={true,w.used},remaining={true,100-w.used}}
		if w.has_reset {
			slot.reset.present = true
			slot.reset.at.secs = w.reset
			slot.reset.offset = local_offset(w.reset)
			if w.reset <= now {p.status = .Stale}
		}
	}
}
