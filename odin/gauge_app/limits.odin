package gauge_app

// Headless quota observations: cache normalization, log selection,
// suppression, freshness and calendar offsets. The clock, the zone rules and
// the read approval are explicit inputs. Results are copied scalars only, so
// nothing borrows JSON, scanner scratch, a path or a session.

import "core:encoding/json"
import "core:math"
import "core:mem"
import "core:strings"
import "core:time"
import p "core:sys/posix"
import S "../usage_sources"

LIMIT_FILE_MAX :: 65536
LIMIT_PARSE_BYTES :: 8 * 1024 * 1024
LIMIT_STALE_SECS :: 300
// Largest UTC offset a calendar may report, and the seconds of the years
// 0001 through 9999 that a local reset date may fall in.
LIMIT_OFFSET_MAX :: i32(86399)
LIMIT_DATE_MIN :: i64(-62135596800)
LIMIT_DATE_MAX :: i64(253402300799)

// Unavailable is the zero value: nothing is claimed until it is observed.
Limit_Status :: enum u8 { Unavailable, Ok, Stale, Unauthorized }

Limit_Reset :: struct {
	present: bool,
	omit:    bool, // no local calendar conversion: show no label
	at:      S.Instant,
	offset:  i32,
}

Limit_Window :: struct {
	present:   bool,
	used:      f64,
	remaining: f64,
	reset:     Limit_Reset,
}

Limit_Credits :: struct {
	present:     bool, // only enabled credit with a value is an observation
	has_used:    bool,
	used:        f64,
	has_balance: bool,
	balance:     f64,
	reset:       Limit_Reset,
}

Limit_Provider :: struct {
	status:    Limit_Status,
	five_hour: Limit_Window,
	weekly:    Limit_Window,
	credits:   Limit_Credits,
}

// Slots follow the wire order claude, codex, gemini, kiro, muse.
Limits :: struct {
	present:    bool, // a cache response or a log observation exists
	now_offset: i32,
	codex_at:   i64, // cache observation time of the codex slot
	providers:  [5]Limit_Provider,
}

// Host capabilities used on the worker pass. A nil `approve` accepts the
// explicitly configured file; a nil `offset` means no calendar is available.
Limits_Host :: struct {
	ctx:     rawptr,
	approve: proc(ctx: rawptr, path: string, allocator: mem.Allocator) -> bool,
	offset:  proc(ctx: rawptr, secs: i64) -> (i32, bool),
}

// A complete RFC3339 instant with up to nine fractional digits.
limit_instant :: proc(v: json.Value) -> (S.Instant, bool) {
	stamp, ok := v.(string)
	if !ok || len(stamp) < 20 || len(stamp) > 40 {return {}, false}
	// The pinned core parser accepts exactly two fractional digits, so the
	// fraction is read here and removed before parsing.
	buf: [40]u8
	nanos: u32
	if stamp[19] == '.' {
		i := 20
		scale := u32(100_000_000)
		for i < len(stamp) && stamp[i] >= '0' && stamp[i] <= '9' {
			nanos += u32(stamp[i]-'0') * scale
			scale /= 10
			i += 1
		}
		if i == 20 || i > 29 || i == len(stamp) {return {}, false}
		copy(buf[:19], stamp[:19])
		n := copy(buf[19:], stamp[i:])
		stamp = string(buf[:19+n])
	}
	t, consumed := time.rfc3339_to_time_utc(stamp)
	if consumed != len(stamp) {return {}, false}
	return S.Instant{secs = time.time_to_unix(t), nanos = nanos}, true
}

@(private)
limit_value :: proc(v: json.Value) -> (f64, bool) {
	n, ok := v.(f64)
	if !ok || math.is_nan(n) || math.is_inf(n) || n < 0 {return 0, false}
	return n, true
}

// A reset at or before the refresh instant, compared to the nanosecond.
limit_expired :: proc(reset, now: S.Instant) -> bool {
	return reset.secs < now.secs || reset.secs == now.secs && reset.nanos <= now.nanos
}

// An observation older than 300 whole seconds; exactly 300 is current.
limit_aged :: proc(observed, now: i64) -> bool {
	return i128(now)-i128(observed) > LIMIT_STALE_SECS
}

// Raw normalization of one cache document: per-provider presence and
// observation time plus windows, credits and reset instants. It reads no
// clock, so one parse can be projected again at every publication.
Limit_Observation :: struct {
	valid:            bool,
	observed_present: [5]bool,
	observed_at:      [5]i64,
	providers:        [5]Limit_Provider, // unprojected: status Unavailable
}

// parse_limit_cache rejects only a bad envelope. Errors inside a provider
// never affect its siblings.
parse_limit_cache :: proc(data: []u8, out: ^Limit_Observation, allocator: mem.Allocator) -> bool {
	out^ = {}
	doc, err := json.parse(data, .JSON, false, allocator)
	if err != nil {return false}
	defer json.destroy_value(doc, allocator)
	root, ok := doc.(json.Object)
	if !ok {return false}
	for name, i in ([5]string{"claude","codex","gemini","kiro","muse"}) {
		obj, found := root[name].(json.Object)
		if !found {continue}
		at, valid := limit_instant(obj["observedAt"])
		if !valid {continue}
		item: Limit_Provider
		seen, dup: [2]bool
		windows, _ := obj["windows"].(json.Array)
		// A repeated kind is ambiguous: drop only that kind, keep siblings.
		for entry in windows {
			w, is_obj := entry.(json.Object)
			if !is_obj {continue}
			kind, _ := w["kind"].(string)
			if kind != "weekly" && kind != "fiveHour" {continue}
			k := 0 if kind == "weekly" else 1
			if seen[k] {dup[k] = true}
			seen[k] = true
		}
		for entry in windows {
			w, is_obj := entry.(json.Object)
			if !is_obj {continue}
			kind, _ := w["kind"].(string)
			if kind != "weekly" && kind != "fiveHour" {continue}
			if dup[0 if kind == "weekly" else 1] {continue}
			remaining, has_remaining := limit_value(w["remainingPercent"])
			used, has_used := limit_value(w["usedPercent"])
			if has_remaining && remaining > 100 {continue}
			if has_used && used > 100 {
				// Over-limit usage is clamped, never dropped.
				used, remaining, has_remaining = 100, 0, true
			}
			if !has_remaining && !has_used {continue}
			if !has_remaining {remaining = 100-used}
			if !has_used {used = 100-remaining}
			slot := &item.weekly if kind == "weekly" else &item.five_hour
			slot^ = {present = true, used = used, remaining = remaining}
			if reset, rok := limit_instant(w["resetsAt"]); rok {
				slot.reset = {present = true, at = reset}
			}
		}
		if credits, has := obj["credits"].(json.Object); has {
			enabled, _ := credits["enabled"].(bool)
			used, has_used := limit_value(credits["usedPercent"])
			spent, has_spent := limit_value(credits["used"])
			cap, has_cap := limit_value(credits["limit"])
			if !has_used && has_spent && has_cap && cap > 0 {
				used, has_used = 100*(spent/cap), true
			}
			if has_used && !(used <= 100) {used, has_used = 0, false}
			balance, has_balance := limit_value(credits["balance"])
			// Disabled or valueless credit is not an observation.
			if enabled && (has_used || has_balance) {
				item.credits = {present = true, has_used = has_used, used = used, has_balance = has_balance, balance = balance}
				if reset, rok := limit_instant(credits["resetsAt"]); rok {
					item.credits.reset = {present = true, at = reset}
				}
			}
		}
		// No usable value is no observation, never a current empty card.
		if !item.five_hour.present && !item.weekly.present && !item.credits.present {continue}
		out.observed_present[i] = true
		out.observed_at[i] = at.secs
		out.providers[i] = item
	}
	out.valid = true
	return true
}

// project_limit_cache judges a parsed document against one instant:
// eligibility, age staleness and reset expiry.
project_limit_cache :: proc(obs: ^Limit_Observation, now: S.Instant, out: ^Limits) {
	out.providers = {}
	out.codex_at = 0
	if !obs.valid {return}
	for i in 0..<5 {
		if !obs.observed_present[i] {continue}
		at := obs.observed_at[i]
		if quota_pick(now.secs, true, at, false, 0) != .Cache {continue}
		item := obs.providers[i]
		stale := limit_aged(at, now.secs)
		for reset in ([3]Limit_Reset{item.five_hour.reset, item.weekly.reset, item.credits.reset}) {
			if reset.present && limit_expired(reset.at, now) {stale = true}
		}
		item.status = .Stale if stale else .Ok
		out.providers[i] = item
		if i == 1 {out.codex_at = at}
	}
}

// decode_limit_cache normalizes and projects one cache document. A false
// result leaves `out` untouched.
decode_limit_cache :: proc(data: []u8, now: S.Instant, out: ^Limits, allocator: mem.Allocator) -> bool {
	obs: Limit_Observation
	if !parse_limit_cache(data, &obs, allocator) {return false}
	project_limit_cache(&obs, now, out)
	return true
}

// merge_limit_log prefers one complete window observation. Windows from
// different times are never combined; the cache wins a whole-second tie.
// A true result means the log replaced the codex windows.
merge_limit_log :: proc(out: ^Limits, q: S.Codex_Quota, now: S.Instant) -> bool {
	item := &out.providers[1]
	cached := out.present && (item.weekly.present || item.five_hour.present)
	if quota_pick(now.secs, cached, out.codex_at, q.weekly.present || q.five_hour.present, q.at.secs) != .Log {return false}
	if !out.present {
		out.providers = {}
		out.present = true
	}
	// The log supplies subscription windows only. The independent cache
	// balance keeps its own age, not the replaced windows' staleness.
	credits := item.credits
	stale := limit_aged(q.at.secs, now.secs)
	if credits.present {
		stale = stale || limit_aged(out.codex_at, now.secs) ||
			credits.reset.present && limit_expired(credits.reset.at, now)
	}
	item^ = {credits = credits}
	for w, i in ([2]S.Quota_Window{q.weekly, q.five_hour}) {
		if !w.present {continue}
		slot := &item.weekly if i == 0 else &item.five_hour
		slot^ = {present = true, used = w.used, remaining = 100-w.used}
		if w.has_reset {
			slot.reset = {present = true, at = {secs = w.reset}}
			if limit_expired(slot.reset.at, now) {stale = true}
		}
	}
	item.status = .Stale if stale else .Ok
	out.codex_at = q.at.secs
	return true
}

@(private)
limit_local_offset :: proc(host: Limits_Host, secs: i64) -> (i32, bool) {
	if host.offset == nil || secs < LIMIT_DATE_MIN || secs > LIMIT_DATE_MAX {return 0, false}
	offset, ok := host.offset(host.ctx, secs)
	if !ok || offset < -LIMIT_OFFSET_MAX || offset > LIMIT_OFFSET_MAX {return 0, false}
	local := secs + i64(offset)
	if local < LIMIT_DATE_MIN || local > LIMIT_DATE_MAX {return 0, false}
	return offset, true
}

// localize_limits asks the zone rules at `now` and again at every reset
// instant. Expiry was already decided in UTC and is not changed here.
localize_limits :: proc(out: ^Limits, host: Limits_Host, now: S.Instant) {
	now_offset, now_ok := limit_local_offset(host, now.secs)
	out.now_offset = now_offset
	for &item in out.providers {
		for reset in ([3]^Limit_Reset{&item.five_hour.reset, &item.weekly.reset, &item.credits.reset}) {
			if !reset.present {continue}
			offset, ok := limit_local_offset(host, reset.at.secs)
			reset.offset = offset
			// Without today's offset no label can say which date it is.
			reset.omit = !ok || !now_ok
		}
	}
}

// read_limit_observation reads only the explicitly configured, approved file:
// no symlink, a regular file of 1 to 65536 bytes, read completely. Any
// refusal leaves `out` invalid.
read_limit_observation :: proc(cfg: ^Config, host: Limits_Host, out: ^Limit_Observation, allocator: mem.Allocator) {
	out^ = {}
	file := cfg.rate_limits
	// The parser's synthesized default path never authorizes a read.
	if file == "" || !cfg.limits_explicit {return}
	// Approval is asked again right before opening.
	if host.approve != nil && !host.approve(host.ctx, file, allocator) {return}
	name, name_err := strings.clone_to_cstring(file, allocator)
	if name_err != nil {return}
	defer delete(name, allocator)
	fd := p.open(name, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 {return}
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK || !p.S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > LIMIT_FILE_MAX {return}
	buf, err := make([]u8, int(st.st_size), allocator)
	if err != nil {return}
	defer delete(buf, allocator)
	n := 0
	for n < len(buf) {
		count := p.read(fd, raw_data(buf[n:]), uint(len(buf)) - uint(n))
		if count < 0 && p.get_errno() == .EINTR {continue}
		if count <= 0 {return}
		n += int(count)
	}
	// The document lives in one block reserved up front, sized proportionally
	// to the file (capped at LIMIT_PARSE_BYTES), so an allocation failure
	// rejects the whole read without allocating 8 MiB for a small cache file.
	parse_bytes := clamp(int(st.st_size) * 64, 64 * 1024, LIMIT_PARSE_BYTES)
	scratch, serr := make([]u8, parse_bytes, allocator)
	if serr != nil {return}
	defer delete(scratch, allocator)
	arena: mem.Arena
	mem.arena_init(&arena, scratch)
	if !parse_limit_cache(buf, out, mem.arena_allocator(&arena)) {out^ = {}}
}

// stage_limits is the single staging step for one refresh: approved read, log
// selection, then calendar offsets.
stage_limits :: proc(cfg: ^Config, host: Limits_Host, now: S.Instant, log: S.Codex_Quota, allocator: mem.Allocator) -> (out: Limits) {
	obs: Limit_Observation
	read_limit_observation(cfg, host, &obs, allocator)
	if obs.valid {
		project_limit_cache(&obs, now, &out)
		out.present = true
	}
	merge_limit_log(&out, log, now)
	localize_limits(&out, host, now)
	return
}

// log_limits is the staging step of the spend worker: the committed log
// quota alone, with no file access. The cache is read by the host.
log_limits :: proc(host: Limits_Host, now: S.Instant, log: S.Codex_Quota) -> (out: Limits) {
	merge_limit_log(&out, log, now)
	localize_limits(&out, host, now)
	return
}
