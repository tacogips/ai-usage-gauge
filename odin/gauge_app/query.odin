package gauge_app

// Offline queries (docs/migration/gauge-headless-usage.md): config-check,
// usage-snapshot and rate-limits. Explicit inputs only. One bounded value
// snapshot is decided here from scalar worker evidence and independently
// validated quota observations; text and JSON are two views of it. No UI,
// resident, platform or verification code is imported.

import "core:encoding/json"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:time"
import S "../usage_sources"
import SW "../usage_snapshot/windows"

QUERY_OUT_MAX :: 2048
QUERY_LIMITS_MAX :: 65536
QUERY_STALE_AFTER :: i64(300)

Query_Verb :: enum u8 { Config, Usage, Limits }

Query_Status :: enum u8 { Ok, Partial }

// Scalars copied from the worker pass before scanner and view memory expire,
// including when a quality gate withholds the resident Result.
Query_Evidence :: struct {
	scanned, viewed:  bool,
	has_totals:       bool, // selected and active totals both present
	exact:            bool, // token and cost qualities exact in both intervals
	active_has_cost:  bool,
	sel_has_cost:     bool,
	malformed:        u64,
	unpriced:         u64, // max(selected, active): intervals overlap
	active_events:    u64,
	sel_tokens:       u64,
	sel_cost:         SW.Decimal,
	quota:            S.Codex_Quota,
}

Query_Window :: struct {
	present:   bool,
	remaining: f64,
	stale:     bool,
}

// Providers claude, codex, gemini, kiro, muse; kinds fiveHour, weekly.
Query_Quota :: [5][2]Query_Window

QUERY_PROVIDER_NAMES :: [5]string{"claude", "codex", "gemini", "kiro", "muse"}
QUERY_KIND_NAMES :: [2]string{"fiveHour", "weekly"}

Query_Snapshot :: struct {
	verb:       Query_Verb,
	status:     Query_Status,
	has_counts: bool,
	malformed:  u64,
	unpriced:   u64,
	has_totals: bool,
	days:       u32,
	tokens:     u64,
	usd:        [48]u8,
	usd_len:    int,
	windows:    Query_Quota,
}

Query_Request :: struct {
	verb: Query_Verb,
	json: bool,
	cfg:  Config,
}

query_verb_of :: proc(args: []string) -> (Query_Verb, bool) {
	if len(args) == 0 { return .Config, false }
	switch args[0] {
	case "config-check": return .Config, true
	case "usage-snapshot": return .Usage, true
	case "rate-limits": return .Limits, true
	}
	return .Config, false
}

// parse_query accepts only a leading verb, one immediate --json for the two
// data verbs, then the existing explicit-input grammar. UI, budget and
// refresh options are rejected. The caller owns req.cfg on success.
parse_query :: proc(args: []string, allocator: mem.Allocator) -> (req: Query_Request, err: Config_Error) {
	verb, ok := query_verb_of(args)
	if !ok { return {}, .Usage }
	req.verb = verb
	rest := args[1:]
	if verb != .Config && len(rest) > 0 && rest[0] == "--json" {
		req.json = true
		rest = rest[1:]
	}
	total := len(args[0]) + 1
	for a in rest {
		total += len(a) + 1
		if total > MAX_ARGS_BYTES { return {}, .Usage }
	}
	cfg, perr := parse(rest, allocator)
	if perr != .None { return {}, perr }
	if cfg.launch_mode != .Menu_Only || cfg.has_budget || cfg.has_refresh {
		destroy_config(&cfg)
		return {}, .Usage
	}
	if cfg.limits_explicit {
		if lerr := check_explicit_limits(&cfg); lerr != .None {
			destroy_config(&cfg)
			return {}, lerr
		}
	}
	req.cfg = cfg
	return req, .None
}

// An explicit limits file obeys the same rules as sources: regular file when
// present, distinct path and (device, inode) identity.
@(private)
check_explicit_limits :: proc(cfg: ^Config) -> Config_Error {
	for f in cfg.files {
		if f.path == cfg.rate_limits { return .Path }
	}
	dev, ino, typ, exists, alloc_failed := path_identity(cfg.rate_limits, cfg.allocator)
	if alloc_failed { return .Allocation }
	if !exists { return .None }
	if typ != .Regular { return .Path }
	if dev != 0 {
		for k in 0 ..< cfg.ident_count {
			if cfg.device_inodes[k][0] == dev && cfg.device_inodes[k][1] == ino { return .Path }
		}
	}
	return .None
}

// ---- quota ------------------------------------------------------------------

query_stamp :: proc(v: json.Value, found: bool) -> (i64, bool) {
	if !found { return 0, false }
	stamp, ok := v.(string)
	if !ok || len(stamp) < 20 || len(stamp) > 40 { return 0, false }
	buf: [40]u8
	if stamp[19] == '.' {
		i := 20
		for i < len(stamp) && stamp[i] >= '0' && stamp[i] <= '9' { i += 1 }
		if i == 20 || i > 29 || i == len(stamp) { return 0, false }
		copy(buf[:19], stamp[:19])
		n := copy(buf[19:], stamp[i:])
		stamp = string(buf[:19 + n])
	}
	t, consumed := time.rfc3339_to_time_utc(stamp)
	if consumed != len(stamp) { return 0, false }
	return time.time_to_unix(t), true
}

@(private)
query_percent :: proc(obj: json.Object, key: string) -> (value: f64, present: bool, valid: bool) {
	v, found := obj[key]
	if !found { return 0, false, true }
	n, isnum := v.(f64)
	if !isnum || math.is_nan(n) || math.is_inf(n) || n < 0 || n > 100 { return 0, true, false }
	return n, true, true
}

// decode_query_limits validates a whole explicit observation document. Any
// malformed element discards the document: no field is skipped or inferred.
// Absent providers and windows stay absent. Unknown root keys are ignored.
decode_query_limits :: proc(data: []u8, now: i64, out: ^Query_Quota, codex_at: ^i64, allocator: mem.Allocator) -> bool {
	out^ = {}
	doc, perr := json.parse(data, .JSON, allocator = allocator)
	if perr != nil { return false }
	defer json.destroy_value(doc, allocator = allocator)
	root, isobj := doc.(json.Object)
	if !isobj { return false }
	for name, pi in QUERY_PROVIDER_NAMES {
		pv, found := root[name]
		if !found { continue }
		obj, pobj := pv.(json.Object)
		if !pobj { return false }
		ov, ofound := obj["observedAt"]
		at, valid := query_stamp(ov, ofound)
		if !valid || quota_pick(now, true, at, false, 0) != .Cache { return false }
		stale := i128(now) - i128(at) > i128(QUERY_STALE_AFTER)
		slots: [2]Query_Window
		if wv, has := obj["windows"]; has {
			arr, isarr := wv.(json.Array)
			if !isarr { return false }
			for entry in arr {
				w, wobj := entry.(json.Object)
				if !wobj { return false }
				kind, _ := w["kind"].(string)
				idx: int
				switch kind {
				case "fiveHour": idx = 0
				case "weekly": idx = 1
				case: return false
				}
				if slots[idx].present { return false }
				rem, rem_p, rem_ok := query_percent(w, "remainingPercent")
				used, used_p, used_ok := query_percent(w, "usedPercent")
				if !rem_ok || !used_ok || (!rem_p && !used_p) { return false }
				if rem_p && used_p && math.abs(rem + used - 100) > 1e-9 { return false }
				remaining := rem if rem_p else 100 - used
				if remaining == 0 { remaining = 0 } // normalize negative zero
				if rv, rfound := w["resetsAt"]; rfound {
					reset, rvalid := query_stamp(rv, true)
					if !rvalid { return false }
					if reset <= now { stale = true }
				}
				slots[idx] = {present = true, remaining = remaining}
			}
		}
		for k in 0 ..< 2 {
			if slots[k].present { out[pi][k] = {present = true, remaining = slots[k].remaining, stale = stale} }
		}
		if pi == 1 && (slots[0].present || slots[1].present) && codex_at != nil { codex_at^ = at }
	}
	return true
}

// merge_query_log lets one complete valid log observation replace the Codex
// windows when quota_pick prefers it. Independent of pricing.
merge_query_log :: proc(out: ^Query_Quota, cache_at: i64, q: S.Codex_Quota, now: i64) {
	cached := out[1][0].present || out[1][1].present
	wins := [2]S.Quota_Window{q.five_hour, q.weekly}
	valid: [2]bool
	logged := false
	for w, i in wins {
		valid[i] = w.present && !math.is_nan(w.used) && !math.is_inf(w.used) && w.used >= 0 && w.used <= 100
		if valid[i] { logged = true }
	}
	if quota_pick(now, cached, cache_at, logged, q.at.secs) != .Log { return }
	stale := i128(now) - i128(q.at.secs) > i128(QUERY_STALE_AFTER)
	for i in 0 ..< 2 {
		if valid[i] && wins[i].has_reset && wins[i].reset <= now { stale = true }
	}
	out[1] = {}
	for i in 0 ..< 2 {
		if !valid[i] { continue }
		remaining := 100 - wins[i].used
		if remaining == 0 { remaining = 0 }
		out[1][i] = {present = true, remaining = remaining, stale = stale}
	}
}

query_any_window :: proc(q: ^Query_Quota) -> bool {
	for p in 0 ..< 5 {
		for k in 0 ..< 2 {
			if q[p][k].present { return true }
		}
	}
	return false
}

// ---- release decision ---------------------------------------------------------

// Totals are released only when every condition holds. Conservation and
// projection are the worker's Ok outcome.
query_release :: proc(e: ^Query_Evidence, worker_ok: bool) -> bool {
	return worker_ok && e.scanned && e.viewed && e.has_totals && e.exact && e.unpriced == 0 &&
		(e.active_events == 0 || e.active_has_cost) && (e.sel_has_cost || e.sel_tokens == 0)
}

query_decide :: proc(verb: Query_Verb, e: ^Query_Evidence, worker_ok: bool, limits_supplied, limits_ok: bool, quota: Query_Quota) -> Query_Snapshot {
	s := Query_Snapshot{verb = verb, windows = quota}
	released := query_release(e, worker_ok)
	good := released && (!limits_supplied || limits_ok) && (verb != .Limits || query_any_window(&s.windows))
	if good {
		s.status = .Ok
		if verb == .Usage {
			n, ok := format_usd(e.sel_cost if e.sel_has_cost else SW.Decimal{}, s.usd[:])
			if !ok { s.status = .Partial } else {
				s.usd_len = n
				s.has_totals = true
				s.days = DAYS
				s.tokens = e.sel_tokens
			}
		}
		if s.status == .Ok {
			if verb != .Limits { s.windows = {} }
			return s
		}
	}
	s.status = .Partial
	s.has_totals = false
	s.usd_len = 0
	if e.viewed {
		s.has_counts = true
		s.malformed = e.malformed
		s.unpriced = e.unpriced
	}
	return s
}

// Exact decimal text: no exponent, no redundant fractional zeros.
format_usd :: proc(d: SW.Decimal, out: []u8) -> (int, bool) {
	if d.neg && d.mag != 0 || d.scale > 38 { return 0, false }
	digits: [48]u8
	n := 0
	m := d.mag
	for m > 0 {
		digits[n] = u8('0') + u8(m % 10)
		m /= 10
		n += 1
	}
	for n < int(d.scale) + 1 {
		digits[n] = '0'
		n += 1
	}
	frac := int(d.scale)
	for frac > 0 && digits[int(d.scale) - frac] == '0' { frac -= 1 }
	// frac is the number of significant fractional digits that remain.
	drop := int(d.scale) - frac
	used := 0
	for i := n - 1; i >= drop; i -= 1 {
		if used >= len(out) { return 0, false }
		out[used] = digits[i]
		used += 1
		if i == int(d.scale) && frac > 0 {
			if used >= len(out) { return 0, false }
			out[used] = '.'
			used += 1
		}
	}
	return used, true
}

// ---- rendering ----------------------------------------------------------------

Out_Buf :: struct {
	b:    [QUERY_OUT_MAX]u8,
	n:    int,
	over: bool,
}

@(private)
put :: proc(o: ^Out_Buf, s: string) {
	if o.n + len(s) > len(o.b) { o.over = true; return }
	copy(o.b[o.n:], s)
	o.n += len(s)
}

@(private)
put_u64 :: proc(o: ^Out_Buf, v: u64) {
	tmp: [24]u8
	put(o, strconv.write_uint(tmp[:], v, 10))
}

@(private)
put_f64 :: proc(o: ^Out_Buf, v: f64) {
	tmp: [48]u8
	s := strconv.write_float(tmp[:], v, 'f', -1, 64)
	if len(s) > 0 && s[0] == '+' { s = s[1:] }
	put(o, s)
}

// render_query writes the single record followed by one LF. It reports false
// when the bounded buffer would overflow.
render_query :: proc(s: ^Query_Snapshot, as_json: bool, o: ^Out_Buf) -> bool {
	o^ = {}
	providers := QUERY_PROVIDER_NAMES
	kinds := QUERY_KIND_NAMES
	if s.verb == .Config {
		if as_json { put(o, `{"status":"ok"}`) } else { put(o, "config ok") }
		put(o, "\n")
		return !o.over
	}
	any_window := query_any_window(&s.windows)
	if as_json {
		put(o, `{"status":"`)
		put(o, "ok" if s.status == .Ok else "partial")
		put(o, `"`)
		if s.has_counts {
			put(o, `,"malformed":`); put_u64(o, s.malformed)
			put(o, `,"unpriced":`); put_u64(o, s.unpriced)
		}
		if s.has_totals {
			put(o, `,"days":`); put_u64(o, u64(s.days))
			put(o, `,"tokens":`); put_u64(o, s.tokens)
			put(o, `,"usd":"`); put(o, string(s.usd[:s.usd_len])); put(o, `"`)
		}
		if any_window {
			put(o, `,"windows":[`)
			first := true
			for p in 0 ..< 5 {
				for k in 0 ..< 2 {
					w := s.windows[p][k]
					if !w.present { continue }
					if !first { put(o, ",") }
					first = false
					put(o, `{"provider":"`); put(o, providers[p])
					put(o, `","kind":"`); put(o, kinds[k])
					put(o, `","remaining":`); put_f64(o, w.remaining)
					put(o, `,"stale":`); put(o, "true" if w.stale else "false")
					put(o, "}")
				}
			}
			put(o, "]")
		}
		put(o, "}")
	} else {
		put(o, "ok" if s.status == .Ok else "partial")
		if s.has_counts {
			put(o, " malformed="); put_u64(o, s.malformed)
			put(o, " unpriced="); put_u64(o, s.unpriced)
		}
		if s.has_totals {
			put(o, " days="); put_u64(o, u64(s.days))
			put(o, " tokens="); put_u64(o, s.tokens)
			put(o, " usd="); put(o, string(s.usd[:s.usd_len]))
		}
		for p in 0 ..< 5 {
			for k in 0 ..< 2 {
				w := s.windows[p][k]
				if !w.present { continue }
				put(o, " "); put(o, providers[p]); put(o, "."); put(o, kinds[k])
				put(o, "="); put_f64(o, w.remaining); put(o, "%")
				put(o, " stale" if w.stale else " fresh")
			}
		}
	}
	put(o, "\n")
	return !o.over
}
