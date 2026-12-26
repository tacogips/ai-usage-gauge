#+build darwin
package main

// Pure response parsers for Claude, Codex, Gemini/AGY, Kiro, and Muse rate-limit payloads.

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import gauge ".."

// ---- Time / formatting helpers ---------------------------------------------

@(private = "package")
format_rfc3339_utc :: proc(secs: i64, buf: []u8) -> string {
	t := posix.time_t(secs)
	tm: posix.tm
	if posix.gmtime_r(&t, &tm) == nil { return "1970-01-01T00:00:00Z" }
	return fmt.bprintf(
		buf,
		"%04d-%02d-%02dT%02d:%02d:%02dZ",
		int(tm.tm_year) + 1900, int(tm.tm_mon) + 1, int(tm.tm_mday),
		int(tm.tm_hour), int(tm.tm_min), int(tm.tm_sec),
	)
}

@(private = "package")
parse_rfc3339_secs :: proc(v: json.Value) -> (i64, bool) {
	inst, ok := gauge.limit_instant(v)
	if !ok { return 0, false }
	return inst.secs, true
}

@(private = "package")
json_is_null :: proc(v: json.Value) -> bool {
	if v == nil { return true }
	_, is_null := v.(json.Null)
	return is_null
}

@(private = "package")
json_f64 :: proc(v: json.Value) -> (f64, bool) {
	#partial switch val in v {
	case f64:
		if math.is_nan(val) || math.is_inf(val) { return 0, false }
		return val, true
	case i64:
		return f64(val), true
	}
	return 0, false
}

@(private = "package")
make_fetch_window :: proc(seconds: u64, used: f64, has_reset: bool, reset_secs: i64) -> (Fetch_Window, bool) {
	if math.is_nan(used) || math.is_inf(used) || used < 0 || used > 1000 { return {}, false }
	kind: string
	if seconds == 18_000 { kind = "fiveHour" }
	else if seconds == 604_800 { kind = "weekly" }
	else if seconds <= 21_600 { kind = "fiveHour" }
	else { kind = "weekly" }
	rem := clamp(100.0 - used, 0.0, 100.0)
	return Fetch_Window{
		kind = kind,
		window_seconds = seconds,
		used_percent = used,
		remaining_percent = rem,
		has_reset = has_reset,
		reset_secs = reset_secs,
	}, true
}

// ---- Pure provider response parsers (unit-tested) --------------------------

parse_claude_usage :: proc(body: []u8, plan_type: string, now_secs: i64, a: mem.Allocator) -> (out: Fetch_Observation, ok: bool) {
	val, perr := json.parse(body, .JSON, false, a)
	if perr != .None { return {}, false }
	defer json.destroy_value(val, a)
	root, is_obj := val.(json.Object)
	if !is_obj { return {}, false }

	out.observed_secs = now_secs
	if len(plan_type) > 0 {
		out.plan_type, _ = strings.clone(plan_type, a)
	}
	specs := [2]struct{key: string, secs: u64}{{"five_hour", 18_000}, {"seven_day", 604_800}}
	for sp in specs {
		wv, exists := root[sp.key]
		if !exists || json_is_null(wv) { continue }
		wobj, w_ok := wv.(json.Object)
		if !w_ok { fetch_observation_destroy(&out, a); return {}, false }
		uv, u_exists := wobj["utilization"]
		if !u_exists || json_is_null(uv) { continue }
		used, u_ok := json_f64(uv)
		if !u_ok { fetch_observation_destroy(&out, a); return {}, false }
		rsecs, has_r := parse_rfc3339_secs(wobj["resets_at"])
		if fw, fw_ok := make_fetch_window(sp.secs, used, has_r, rsecs); fw_ok && out.window_count < 2 {
			out.windows[out.window_count] = fw
			out.window_count += 1
		}
	}
	if ev, has_extra := root["extra_usage"]; has_extra {
		if eobj, e_ok := ev.(json.Object); e_ok {
			if enabled, en_ok := eobj["is_enabled"].(bool); en_ok {
				c := Fetch_Credits{present = true, unit = "usd", enabled = enabled}
				if u, uok := json_f64(eobj["used_credits"]); uok { c.has_used = true; c.used = u / 100.0 }
				if l, lok := json_f64(eobj["monthly_limit"]); lok { c.has_limit = true; c.limit = l / 100.0 }
				if p, pok := json_f64(eobj["utilization"]); pok {
					c.has_pct = true; c.used_pct = p
				} else if c.has_used && c.has_limit && c.limit > 0 {
					c.has_pct = true; c.used_pct = (c.used / c.limit) * 100.0
				}
				out.credits = c
			}
		}
	}
	out.valid = true
	return out, true
}

@(private = "package")
parse_epoch_or_rel :: proc(obj: json.Object, abs_key, rel_key: string, now_secs: i64) -> (i64, bool) {
	if av, exists := obj[abs_key]; exists && !json_is_null(av) {
		if n, ok := json_f64(av); ok && math.abs(n) < 1e15 {
			secs := i64(n / 1000.0) if math.abs(n) >= 1e12 else i64(n)
			return secs, true
		}
		if s, ok := parse_rfc3339_secs(av); ok { return s, true }
	}
	if rv, exists := obj[rel_key]; exists && !json_is_null(rv) {
		if n, ok := json_f64(rv); ok && n > 0 && n < 1e12 {
			return now_secs + i64(n), true
		}
	}
	return 0, false
}

parse_codex_live_usage :: proc(body: []u8, now_secs: i64, a: mem.Allocator) -> (out: Fetch_Observation, ok: bool) {
	val, perr := json.parse(body, .JSON, false, a)
	if perr != .None { return {}, false }
	defer json.destroy_value(val, a)
	root, is_obj := val.(json.Object)
	if !is_obj { return {}, false }

	out.observed_secs = now_secs
	if pt, pt_ok := root["plan_type"].(string); pt_ok && len(pt) > 0 {
		out.plan_type, _ = strings.clone(pt, a)
	}
	if rl, rl_ok := root["rate_limit"].(json.Object); rl_ok {
		for key in ([2]string{"primary_window", "secondary_window"}) {
			wv, exists := rl[key]
			if !exists || json_is_null(wv) { continue }
			wobj, w_ok := wv.(json.Object)
			if !w_ok { continue }
			used, u_ok := json_f64(wobj["used_percent"])
			secs_f, s_ok := json_f64(wobj["limit_window_seconds"])
			if !u_ok || !s_ok || secs_f <= 0 { continue }
			rsecs, has_r := parse_epoch_or_rel(wobj, "reset_at", "reset_after_seconds", now_secs)
			if fw, fw_ok := make_fetch_window(u64(secs_f), used, has_r, rsecs); fw_ok && out.window_count < 2 {
				out.windows[out.window_count] = fw
				out.window_count += 1
			}
		}
	}
	if cv, c_ok := root["credits"].(json.Object); c_ok {
		en, has_en := cv["has_credits"].(bool)
		unlim, has_unlim := cv["unlimited"].(bool)
		if has_en || has_unlim {
			c := Fetch_Credits{
				present = true,
				unit = "credits",
				enabled = en if has_en else unlim,
				unlimited = unlim if has_unlim else false,
			}
			if bv, b_exists := cv["balance"]; b_exists && !json_is_null(bv) {
				if bf, bf_ok := json_f64(bv); bf_ok {
					c.has_balance = true; c.balance = bf
				} else if bs, bs_ok := bv.(string); bs_ok {
					if parsed, pok := strconv.parse_f64(bs); pok && !math.is_nan(parsed) && !math.is_inf(parsed) {
						c.has_balance = true; c.balance = parsed
					}
				}
			}
			out.credits = c
		}
	}
	out.valid = true
	return out, true
}

GEMINI_WINDOWS :: [2]struct{key: string, secs: u64}{{"gemini-5h", 18_000}, {"gemini-weekly", 604_800}}

@(private = "file")
gemini_fetch_window :: proc(bucket: json.Object, seconds: u64, now_secs: i64) -> (Fetch_Window, bool) {
	if disabled, ok := bucket["disabled"].(bool); ok && disabled { return {}, false }
	remaining, ok := json_f64(bucket["remaining_fraction"])
	if !ok || remaining < 0 || remaining > 1 { return {}, false }
	reset, has_reset := parse_epoch_or_rel(bucket, "reset_time", "reset_in_seconds", now_secs)
	return make_fetch_window(seconds, (1 - remaining) * 100, has_reset, reset)
}

// agy usage --json includes separate quota groups. Read only the Gemini
// buckets, identified by ID independently of the localized display names.
parse_gemini_usage :: proc(body: []u8, now_secs: i64, a: mem.Allocator) -> (out: Fetch_Observation, ok: bool) {
	val, err := json.parse(body, .JSON, false, a)
	if err != .None { return {}, false }
	defer json.destroy_value(val, a)
	root, _ := val.(json.Object)
	status, _ := root["status"].(string)
	command, _ := root["command"].(json.Object)
	name, _ := command["name"].(string)
	if status != "SUCCESS" || name != "usage" { return {}, false }
	data, _ := command["data"].(json.Object)
	groups, _ := data["groups"].(json.Array)
	found: [2]bool
	for group in groups {
		obj, _ := group.(json.Object)
		buckets, _ := obj["buckets"].(json.Array)
		for bucket in buckets {
			b, _ := bucket.(json.Object)
			id, _ := b["id"].(string)
			for spec, i in GEMINI_WINDOWS {
				if id != spec.key || found[i] { continue }
				if window, present := gemini_fetch_window(b, spec.secs, now_secs); present {
					out.windows[out.window_count] = window
					out.window_count += 1
					found[i] = true
				}
			}
		}
	}
	out.observed_secs = now_secs
	out.valid = out.window_count > 0
	return out, out.valid
}

parse_gemini_status :: proc(body: []u8, now_secs: i64, a: mem.Allocator) -> (out: Fetch_Observation, ok: bool) {
	val, perr := json.parse(body, .JSON, false, a)
	if perr != .None { return {}, false }
	defer json.destroy_value(val, a)
	root, is_obj := val.(json.Object)
	if !is_obj { return {}, false }
	if prod, p_ok := root["product"].(string); !p_ok || prod != "antigravity" { return {}, false }
	quota, q_ok := root["quota"].(json.Object)
	if !q_ok { return {}, false }

	out.observed_secs = now_secs
	if pt, pt_ok := root["plan_tier"].(string); pt_ok && len(pt) > 0 {
		out.plan_type, _ = strings.clone(pt, a)
	}
	for sp in GEMINI_WINDOWS {
		qobj, exists := quota[sp.key].(json.Object)
		if !exists { continue }
		if fw, fw_ok := gemini_fetch_window(qobj, sp.secs, now_secs); fw_ok {
			out.windows[out.window_count] = fw
			out.window_count += 1
		}
	}
	if out.window_count == 0 {
		fetch_observation_destroy(&out, a)
		return {}, false
	}
	out.valid = true
	return out, true
}

@(private = "package")
strip_ansi :: proc(input: string, a: mem.Allocator) -> string {
	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, len(input), a)
	bytes := transmute([]u8)input
	i := 0
	for i < len(bytes) {
		if bytes[i] == 0x1b && i + 1 < len(bytes) {
			kind := bytes[i + 1]
			i += 2
			if kind == '[' {
				for i < len(bytes) {
					ch := bytes[i]; i += 1
					if ch >= 0x40 && ch <= 0x7e { break }
				}
			} else if kind == ']' {
				for i < len(bytes) {
					if bytes[i] == 7 { i += 1; break }
					if bytes[i] == 0x1b && i + 1 < len(bytes) && bytes[i + 1] == '\\' { i += 2; break }
					i += 1
				}
			}
		} else if bytes[i] == '\r' {
			strings.write_byte(&b, '\n')
			i += 1
			if i < len(bytes) && bytes[i] == '\n' { i += 1 }
		} else {
			strings.write_byte(&b, bytes[i])
			i += 1
		}
	}
	return strings.to_string(b)
}

@(private = "package")
parse_clean_num :: proc(s: string) -> (f64, bool) {
	buf: [64]u8
	n := 0
	for ch in transmute([]u8)strings.trim_space(s) {
		if ch == ',' { continue }
		if n >= len(buf) { return 0, false }
		buf[n] = ch; n += 1
	}
	v, ok := strconv.parse_f64(string(buf[:n]))
	if !ok || math.is_nan(v) || math.is_inf(v) || v < 0 { return 0, false }
	return v, true
}

parse_kiro_usage :: proc(raw: string, now_secs: i64, a: mem.Allocator) -> (out: Fetch_Observation, ok: bool) {
	stripped := strip_ansi(raw, a)
	defer delete(stripped, a)

	out.observed_secs = now_secs
	has_reset := false
	reset_secs: i64
	has_credits := false
	used_v, limit_v: f64

	it := stripped
	for line_raw in strings.split_lines_iterator(&it) {
		line := strings.trim_space(line_raw)
		if len(line) == 0 { continue }
		lower := strings.to_lower(line, a)
		defer delete(lower, a)
		if strings.contains(lower, "estimated usage") {
			parts := strings.split(line, "|", a)
			defer delete(parts, a)
			if len(parts) >= 3 {
				plan := strings.trim_space(parts[2])
				if len(plan) > 0 && len(out.plan_type) == 0 {
					out.plan_type, _ = strings.clone(plan, a)
				}
			}
			if idx := strings.index(lower, "resets on "); idx >= 0 {
				rest := strings.trim_left_space(line[idx + len("resets on "):])
				if len(rest) >= 10 {
					iso_buf: [32]u8
					iso := fmt.bprintf(iso_buf[:], "%sT00:00:00Z", rest[:10])
					if t, consumed := time.rfc3339_to_time_utc(iso); consumed == len(iso) {
						has_reset = true
						reset_secs = time.time_to_unix(t)
					}
				}
			}
		}
		if strings.has_prefix(lower, "credits (") && strings.contains(lower, " covered in plan)") {
			end := strings.index(lower, " covered in plan)")
			inside := line[len("credits ("):end]
			if sep := strings.index(inside, " of "); sep >= 0 {
				u, uok := parse_clean_num(inside[:sep])
				l, lok := parse_clean_num(inside[sep + len(" of "):])
				if uok && lok && l > 0 {
					used_v, limit_v, has_credits = u, l, true
				}
			}
		}
	}
	if !has_credits {
		fetch_observation_destroy(&out, a)
		return {}, false
	}
	out.credits = Fetch_Credits{
		present = true,
		unit = "credits",
		enabled = true,
		unlimited = false,
		has_used = true,
		used = used_v,
		has_limit = true,
		limit = limit_v,
		has_balance = true,
		balance = max(0.0, limit_v - used_v),
		has_pct = true,
		used_pct = (used_v / limit_v) * 100.0,
		has_reset = has_reset,
		reset_secs = reset_secs,
	}
	out.valid = true
	return out, true
}

parse_muse_usage :: proc(raw: string, now_secs: i64, a: mem.Allocator) -> (out: Fetch_Observation, ok: bool) {
	trimmed := strings.trim_space(raw)
	if len(trimmed) == 0 { return {}, false }
	val, perr := json.parse(transmute([]u8)trimmed, .JSON, false, a)
	if perr != .None { return {}, false }
	defer json.destroy_value(val, a)
	root, is_obj := val.(json.Object)
	if !is_obj { return {}, false }

	out.observed_secs = now_secs
	allowance, has_allow := root["allowance"].(json.Object)
	if !has_allow {
		if reason, r_ok := root["reason"].(string); r_ok {
			lower := strings.to_lower(reason, a)
			defer delete(lower, a)
			if lower == "server_sent_no_usage" {
				out.windows[0] = Fetch_Window{kind = "fiveHour", window_seconds = 18_000, used_percent = 0, remaining_percent = 100}
				out.windows[1] = Fetch_Window{kind = "weekly", window_seconds = 604_800, used_percent = 0, remaining_percent = 100}
				out.window_count = 2
				out.valid = true
				return out, true
			}
		}
		return {}, false
	}
	if tier, t_ok := allowance["tier"].(string); t_ok && len(tier) > 0 {
		out.plan_type, _ = strings.clone(tier, a)
	}
	specs := [2]struct{k1, k2: string, secs: u64}{
		{"fiveHour", "five_hour", 18_000},
		{"weekly", "seven_day", 604_800},
	}
	for sp in specs {
		wobj, w_ok := allowance[sp.k1].(json.Object)
		if !w_ok { wobj, w_ok = allowance[sp.k2].(json.Object) }
		if !w_ok { continue }
		used, u_ok := json_f64(wobj["usedPercent"])
		if !u_ok { used, u_ok = json_f64(wobj["used_percent"]) }
		if !u_ok { continue }
		secs := sp.secs
		if mins, mok := json_f64(wobj["windowDurationMins"]); mok && mins > 0 { secs = u64(mins) * 60 }
		else if mins2, mok2 := json_f64(wobj["window_duration_mins"]); mok2 && mins2 > 0 { secs = u64(mins2) * 60 }
		rsecs, has_r := parse_epoch_or_rel(wobj, "resetsAtMs", "", now_secs)
		if !has_r { rsecs, has_r = parse_epoch_or_rel(wobj, "resets_at_ms", "", now_secs) }
		if !has_r { rsecs, has_r = parse_epoch_or_rel(wobj, "resetsAt", "", now_secs) }
		if !has_r { rsecs, has_r = parse_epoch_or_rel(wobj, "resets_at", "", now_secs) }
		if fw, fw_ok := make_fetch_window(secs, used, has_r, rsecs); fw_ok && out.window_count < 2 {
			out.windows[out.window_count] = fw
			out.window_count += 1
		}
	}
	if out.window_count == 0 {
		fetch_observation_destroy(&out, a)
		return {}, false
	}
	out.valid = true
	return out, true
}

