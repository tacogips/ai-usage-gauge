#+build darwin
package main

// Live rate-limit fetchers matching the Rust RateLimitUsageService behavior
// (claude, codex, gemini/agy, kiro-cli, muse). Runs only in automatic resident
// mode on the existing Limits_Worker thread, writes atomically to
// ~/.local/ai-usage-gauge/rate-limits.json, and passes secrets only over stdin
// pipes (never in argv).

import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import gauge ".."

foreign import libutil "system:util"

foreign import libc_sys "system:System"

@(private = "file")
foreign libutil {
	openpty :: proc(amaster, aslave: ^posix.FD, name: [^]u8, termp: rawptr, winp: rawptr) -> c.int ---
}

@(private = "file")
foreign libc_sys {
	ioctl :: proc(fd: posix.FD, request: c.ulong, #c_vararg args: ..any) -> c.int ---
}

@(private = "file")
TIOCSCTTY :: c.ulong(0x20007461)

FETCH_INTERVAL_SECS     :: i64(240)
FETCH_MIN_MANUAL_SECS   :: i64(60)
FETCH_MAX_BACKOFF_SECS  :: i64(1800)
FETCH_MAX_OUT_BYTES     :: 128 * 1024
FETCH_MAX_RETRIES       :: 2

Fetch_Window :: struct {
	kind:              string, // "fiveHour" or "weekly"
	window_seconds:    u64,
	used_percent:      f64,
	remaining_percent: f64,
	has_reset:         bool,
	reset_secs:        i64,
}

Fetch_Credits :: struct {
	present:     bool,
	unit:        string, // "usd" or "credits"
	enabled:     bool,
	unlimited:   bool,
	has_used:    bool,
	used:        f64,
	has_limit:   bool,
	limit:       f64,
	has_balance: bool,
	balance:     f64,
	has_pct:     bool,
	used_pct:    f64,
	has_reset:   bool,
	reset_secs:  i64,
}

Fetch_Observation :: struct {
	valid:         bool,
	plan_type:     string, // owned when non-empty
	observed_secs: i64,
	windows:       [2]Fetch_Window,
	window_count:  int,
	credits:       Fetch_Credits,
}

fetch_observation_destroy :: proc(o: ^Fetch_Observation, a: mem.Allocator) {
	if len(o.plan_type) > 0 { delete(o.plan_type, a) }
	o^ = {}
}

Fetch_Slot_State :: struct {
	last_attempt: i64,
	throttles:    u32,
	retry_at:     i64,
}

Limits_Fetch_State :: struct {
	slots: [5]Fetch_Slot_State,
}

// ---- Time / formatting helpers ---------------------------------------------

@(private = "file")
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

@(private = "file")
parse_rfc3339_secs :: proc(v: json.Value) -> (i64, bool) {
	inst, ok := gauge.limit_instant(v)
	if !ok { return 0, false }
	return inst.secs, true
}

@(private = "file")
json_is_null :: proc(v: json.Value) -> bool {
	if v == nil { return true }
	_, is_null := v.(json.Null)
	return is_null
}

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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
	specs := [2]struct{key: string, secs: u64}{{"gemini-5h", 18_000}, {"gemini-weekly", 604_800}}
	for sp in specs {
		qobj, exists := quota[sp.key].(json.Object)
		if !exists { continue }
		if dis, d_ok := qobj["disabled"].(bool); d_ok && dis { continue }
		rem, r_ok := json_f64(qobj["remaining_fraction"])
		if !r_ok || rem < 0.0 || rem > 1.0 { continue }
		rsecs, has_r := parse_epoch_or_rel(qobj, "reset_time", "reset_in_seconds", now_secs)
		used := clamp((1.0 - rem) * 100.0, 0.0, 100.0)
		if fw, fw_ok := make_fetch_window(sp.secs, used, has_r, rsecs); fw_ok && out.window_count < 2 {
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

@(private = "file")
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

@(private = "file")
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

// ---- Bounded subprocess & PTY execution ------------------------------------

COMMAND_PATHS_FILE :: "command-paths-v1"

// Lookup an optional user-configured CLI binary path override in
// `<state_dir>/command-paths-v1` (JSON object mapping binary name -> absolute path).
@(private = "file")
lookup_custom_cli_path :: proc(state_dir, name: string, a: mem.Allocator) -> (string, bool) {
	if len(state_dir) == 0 || len(name) == 0 { return "", false }
	p := fmt.aprintf("%s/%s", state_dir, COMMAND_PATHS_FILE, allocator = a)
	defer delete(p, a)
	data, err := os.read_entire_file(p, a)
	if err != nil || len(data) == 0 || len(data) > 16 * 1024 {
		if data != nil { delete(data, a) }
		return "", false
	}
	defer delete(data, a)
	val, perr := json.parse(data, .JSON, false, a)
	if perr != .None { return "", false }
	defer json.destroy_value(val, a)
	root, ok := val.(json.Object)
	if !ok { return "", false }
	raw, exists := root[name].(string)
	if !exists || len(raw) == 0 || raw[0] != '/' { return "", false }
	cs, cerr := strings.clone_to_cstring(raw, a)
	if cerr != nil { return "", false }
	exec_ok := posix.access(cs, {.X_OK}) == .OK
	delete(cs, a)
	if !exec_ok { return "", false }
	cloned, clerr := strings.clone(raw, a)
	return cloned, clerr == nil
}

@(private = "file")
find_executable_with_override :: proc(state_dir, name: string, a: mem.Allocator) -> (string, bool) {
	if custom, ok := lookup_custom_cli_path(state_dir, name, a); ok {
		return custom, true
	}
	return find_executable(name, a)
}

@(private = "file")
find_executable :: proc(name: string, a: mem.Allocator) -> (string, bool) {
	dirs: [dynamic]string
	defer delete(dirs)
	if path_env := os.get_env("PATH", a); len(path_env) > 0 {
		defer delete(path_env, a)
		it := path_env
		for part in strings.split_iterator(&it, ":") {
			if len(part) > 0 && part[0] == '/' { append(&dirs, strings.clone(part, a)) }
		}
	}
	if home := os.get_env("HOME", a); len(home) > 0 {
		defer delete(home, a)
		append(&dirs, fmt.aprintf("%s/.local/bin", home, allocator = a))
	}
	defer for d in dirs { delete(d, a) }
	fallbacks := [3]string{"/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"}
	for d in dirs {
		cand := fmt.aprintf("%s/%s", d, name, allocator = a)
		cs, cerr := strings.clone_to_cstring(cand, a)
		if cerr == nil {
			ok := posix.access(cs, {.X_OK}) == .OK
			delete(cs, a)
			if ok { return cand, true }
		}
		delete(cand, a)
	}
	for d in fallbacks {
		cand := fmt.aprintf("%s/%s", d, name, allocator = a)
		cs, cerr := strings.clone_to_cstring(cand, a)
		if cerr == nil {
			ok := posix.access(cs, {.X_OK}) == .OK
			delete(cs, a)
			if ok { return cand, true }
		}
		delete(cand, a)
	}
	return "", false
}

@(private = "file")
set_nonblock_cloexec :: proc(fd: posix.FD) {
	if fd < 0 { return }
	fl := posix.fcntl(fd, .GETFL)
	if fl >= 0 { _ = posix.fcntl(fd, .SETFL, fl | i32(posix.O_NONBLOCK)) }
	_ = posix.fcntl(fd, .SETFD, i32(posix.FD_CLOEXEC))
}

// Held from descriptor creation until the parent's fork returns, so no child
// inherits another thread's pipes or PTY. The child never touches it.
fork_mutex: sync.Mutex

// Close-on-exec only: the child's ends must stay blocking.
@(private = "file")
set_cloexec :: proc(fd: posix.FD) {
	if fd < 0 { return }
	_ = posix.fcntl(fd, .SETFD, i32(posix.FD_CLOEXEC))
}

@(private = "package")
run_cmd_bounded :: proc(
	argv: []string,
	stdin_data: []u8,
	timeout_ms: i64,
	shutdown: ^bool,
	mutex: ^sync.Mutex,
	a: mem.Allocator,
) -> (stdout_buf: []u8, exit_code: int, ok: bool) {
	out, exit := run_cmd_exit(argv, stdin_data, timeout_ms, shutdown, mutex, a)
	if exit.end != .Exited {
		delete(out, a)
		return nil, -1, false
	}
	return out, exit.code, true
}

// Like run_cmd_bounded, but says why a command did not exit by itself.
run_cmd_exit :: proc(
	argv: []string,
	stdin_data: []u8,
	timeout_ms: i64,
	shutdown: ^bool,
	mutex: ^sync.Mutex,
	a: mem.Allocator,
) -> (stdout_buf: []u8, exit: Sync_Exit) {
	not_started := Sync_Exit{end = .Not_Started, code = -1}
	if len(argv) == 0 { return nil, not_started }

	c_argv := make([]cstring, len(argv) + 1, a)
	defer {
		for s in c_argv { if s != nil { delete(s, a) } }
		delete(c_argv, a)
	}
	for arg, i in argv {
		cs, cerr := strings.clone_to_cstring(arg, a)
		if cerr != nil { return nil, not_started }
		c_argv[i] = cs
	}
	c_argv[len(argv)] = nil

	in_pipe: [2]posix.FD = {-1, -1}
	out_pipe: [2]posix.FD = {-1, -1}
	sync.lock(&fork_mutex)
	if posix.pipe(&in_pipe) != .OK {
		sync.unlock(&fork_mutex)
		return nil, not_started
	}
	if posix.pipe(&out_pipe) != .OK {
		_ = posix.close(in_pipe[0]); _ = posix.close(in_pipe[1])
		sync.unlock(&fork_mutex)
		return nil, not_started
	}
	set_cloexec(in_pipe[0]); set_cloexec(in_pipe[1])
	set_cloexec(out_pipe[0]); set_cloexec(out_pipe[1])

	pid := posix.fork()
	if pid != 0 { sync.unlock(&fork_mutex) }
	if pid < 0 {
		_ = posix.close(in_pipe[0]); _ = posix.close(in_pipe[1])
		_ = posix.close(out_pipe[0]); _ = posix.close(out_pipe[1])
		return nil, not_started
	}
	if pid == 0 {
		_ = posix.setpgid(0, 0)
		_ = posix.dup2(in_pipe[0], posix.STDIN_FILENO)
		_ = posix.dup2(out_pipe[1], posix.STDOUT_FILENO)
		devnull := posix.open("/dev/null", {.WRONLY})
		if devnull >= 0 { _ = posix.dup2(devnull, posix.STDERR_FILENO); _ = posix.close(devnull) }
		_ = posix.close(in_pipe[0]); _ = posix.close(in_pipe[1])
		_ = posix.close(out_pipe[0]); _ = posix.close(out_pipe[1])
		_ = posix.setenv("NO_COLOR", "1", true)
		_ = posix.execv(c_argv[0], raw_data(c_argv))
		posix._exit(127)
	}

	_ = posix.close(in_pipe[0])
	_ = posix.close(out_pipe[1])
	if len(stdin_data) > 0 {
		written := 0
		for written < len(stdin_data) {
			w := posix.write(in_pipe[1], raw_data(stdin_data[written:]), uint(len(stdin_data)) - uint(written))
			if w <= 0 { break }
			written += int(w)
		}
	}
	_ = posix.close(in_pipe[1])
	set_nonblock_cloexec(out_pipe[0])

	buf: [dynamic]u8
	buf.allocator = a
	tmp: [4096]u8
	eof := false
	reaped := false
	stopped := false
	status: c.int
	start := time.tick_now()

	for {
		if !reaped {
			wp := posix.waitpid(pid, &status, {.NOHANG})
			if wp == pid { reaped = true }
		}
		if reaped && eof { break }
		if shutdown != nil && mutex != nil {
			sync.lock(mutex)
			stop := shutdown^
			sync.unlock(mutex)
			if stop { stopped = true; break }
		}
		elapsed_ms := i64(time.duration_milliseconds(time.tick_since(start)))
		if elapsed_ms >= timeout_ms { break }
		if !eof {
			pfd := posix.pollfd{fd = out_pipe[0], events = {.IN}}
			wait := c.int(min(50, max(1, timeout_ms - elapsed_ms)))
			if posix.poll(&pfd, 1, wait) > 0 {
				for {
					r := posix.read(out_pipe[0], &tmp[0], len(tmp))
					if r > 0 {
						keep := min(int(r), FETCH_MAX_OUT_BYTES - len(buf))
						if keep > 0 { append(&buf, ..tmp[:keep]) }
					} else if r == 0 {
						eof = true
						break
					} else {
						break
					}
				}
			}
		} else {
			time.sleep(10 * time.Millisecond)
		}
	}

	_ = posix.close(out_pipe[0])
	if !reaped {
		_ = posix.kill(-pid, .SIGKILL)
		_ = posix.kill(pid, .SIGKILL)
		_ = posix.waitpid(pid, &status, {})
		delete(buf)
		return nil, {end = .Stopped if stopped else .Timed_Out, code = -1}
	}
	code := int((status >> 8) & 0xff) if (status & 0x7f) == 0 else -1
	return buf[:], {end = .Exited, code = code}
}

@(private = "file")
run_agy_pty :: proc(
	agy_path: string,
	timeout_ms: i64,
	shutdown: ^bool,
	mutex: ^sync.Mutex,
	a: mem.Allocator,
) -> (status_bytes: []u8, ok: bool) {
	dir_tpl := fmt.aprintf("/tmp/gauge-agy-%d", int(posix.geteuid()), allocator = a)
	defer delete(dir_tpl, a)
	c_dir, derr := strings.clone_to_cstring(dir_tpl, a)
	if derr != nil { return nil, false }
	defer delete(c_dir, a)
	// Remove any leftover directory from an earlier SIGKILL/crash before recreating.
	_ = os.remove_all(dir_tpl)
	if posix.mkdir(c_dir, {.IRUSR, .IWUSR, .IXUSR}) != .OK { return nil, false }
	defer _ = os.remove_all(dir_tpl)

	settings_arg :: `{"statusLine":{"type":"command","command":"umask 077; /bin/cat > status.tmp && /bin/mv -f status.tmp status.json"}}`
	c_bin, berr := strings.clone_to_cstring(agy_path, a)
	if berr != nil { return nil, false }
	defer delete(c_bin, a)
	c_flag := cstring("--settings")
	c_val := cstring(settings_arg)
	c_argv := [4]cstring{c_bin, c_flag, c_val, nil}

	master, slave: posix.FD = -1, -1
	sync.lock(&fork_mutex)
	if openpty(&master, &slave, nil, nil, nil) != 0 {
		sync.unlock(&fork_mutex)
		return nil, false
	}
	set_cloexec(master)
	set_cloexec(slave)

	pid := posix.fork()
	if pid != 0 { sync.unlock(&fork_mutex) }
	if pid < 0 {
		_ = posix.close(master); _ = posix.close(slave)
		return nil, false
	}
	if pid == 0 {
		_ = posix.close(master)
		_ = posix.setsid()
		_ = ioctl(slave, TIOCSCTTY, c.int(0))
		_ = posix.dup2(slave, posix.STDIN_FILENO)
		_ = posix.dup2(slave, posix.STDOUT_FILENO)
		_ = posix.dup2(slave, posix.STDERR_FILENO)
		if slave > 2 { _ = posix.close(slave) }
		_ = posix.chdir(c_dir)
		_ = posix.setenv("TERM", "xterm-256color", true)
		_ = posix.execv(c_bin, &c_argv[0])
		posix._exit(127)
	}
	_ = posix.close(slave)
	set_nonblock_cloexec(master)

	status_path := fmt.aprintf("%s/status.json", dir_tpl, allocator = a)
	defer delete(status_path, a)

	drain_buf: [4096]u8
	status: c.int
	reaped := false
	start := time.tick_now()
	found_bytes: []u8

	for {
		// Drain PTY output so child never blocks on stdout.
		for {
			r := posix.read(master, &drain_buf[0], len(drain_buf))
			if r <= 0 { break }
		}
		if data, rerr := os.read_entire_file(status_path, a); rerr == nil && len(data) > 0 {
			found_bytes = data
			break
		}
		if !reaped {
			if posix.waitpid(pid, &status, {.NOHANG}) == pid { reaped = true; break }
		}
		if shutdown != nil && mutex != nil {
			sync.lock(mutex)
			stop := shutdown^
			sync.unlock(mutex)
			if stop { break }
		}
		if i64(time.duration_milliseconds(time.tick_since(start))) >= timeout_ms { break }
		time.sleep(50 * time.Millisecond)
	}

	if !reaped {
		ctrl_d := u8(4)
		_ = posix.write(master, &ctrl_d, 1)
		end := time.tick_now()
		for i64(time.duration_milliseconds(time.tick_since(end))) < 250 {
			if posix.waitpid(pid, &status, {.NOHANG}) == pid { reaped = true; break }
			time.sleep(10 * time.Millisecond)
		}
		if !reaped {
			_ = posix.kill(-pid, .SIGKILL)
			_ = posix.kill(pid, .SIGKILL)
			_ = posix.close(master)
			master = -1
			_ = posix.waitpid(pid, &status, {})
		}
	}
	if master >= 0 { _ = posix.close(master) }
	if len(found_bytes) == 0 { return nil, false }
	return found_bytes, true
}

// ---- Individual provider live fetchers -------------------------------------

@(private = "file")
fetch_claude_live :: proc(now_secs: i64, shutdown: ^bool, mutex: ^sync.Mutex, signed_out: ^bool, a: mem.Allocator) -> (obs: Fetch_Observation, rate_limited: bool, unauthorized: bool, ok: bool) {
	cred_bytes, rc, cmd_ok := run_cmd_bounded(
		[]string{"/usr/bin/security", "find-generic-password", "-s", "Claude Code-credentials", "-w"},
		nil, 8_000, shutdown, mutex, a,
	)
	if !cmd_ok || rc != 0 || len(cred_bytes) == 0 {
		if cred_bytes != nil { delete(cred_bytes, a) }
		home := os.get_env("HOME", a)
		defer delete(home, a)
		if len(home) == 0 { return {}, false, false, false }
		p := fmt.aprintf("%s/.claude/.credentials.json", home, allocator = a)
		defer delete(p, a)
		data, rerr := os.read_entire_file(p, a)
		if rerr != nil || len(data) == 0 {
			signed_out^ = true
			return {}, false, false, false
		}
		cred_bytes = data
	}
	defer {
		mem.zero_slice(cred_bytes)
		delete(cred_bytes, a)
	}

	cval, perr := json.parse(cred_bytes, .JSON, false, a)
	if perr != .None { return {}, false, false, false }
	defer json.destroy_value(cval, a)
	croot, rok := cval.(json.Object)
	if !rok { return {}, false, false, false }
	oauth, ook := croot["claudeAiOauth"].(json.Object)
	if !ook { signed_out^ = true; return {}, false, false, false }
	token, tok_ok := oauth["accessToken"].(string)
	if !tok_ok || len(token) == 0 { signed_out^ = true; return {}, false, false, false }
	// An expired token is not an auth failure: the CLI may renew it on next use.
	if exp, eok := json_f64(oauth["expiresAt"]); eok && exp <= f64(now_secs) * 1000.0 {
		return {}, false, false, false
	}
	plan, _ := oauth["subscriptionType"].(string)

	// Pass headers over stdin via curl -K - so the token never appears in argv.
	cfg_str := fmt.aprintf(
		"url = \"https://api.anthropic.com/api/oauth/usage\"\nheader = \"authorization: Bearer %s\"\nheader = \"anthropic-beta: oauth-2025-04-20\"\nheader = \"content-type: application/json\"\n",
		token, allocator = a,
	)
	defer {
		mem.zero_slice(transmute([]u8)cfg_str)
		delete(cfg_str, a)
	}
	resp, crc, cok := run_cmd_bounded(
		[]string{"/usr/bin/curl", "-sS", "--max-time", "10", "-w", "\n%{http_code}", "-K", "-"},
		transmute([]u8)cfg_str, 12_000, shutdown, mutex, a,
	)
	if !cok || crc != 0 || len(resp) == 0 {
		if resp != nil { delete(resp, a) }
		return {}, false, false, false
	}
	defer delete(resp, a)
	body, status := split_curl_status(resp)
	if status == 429 { return {}, true, false, false }
	if status == 401 || status == 403 { return {}, false, true, false }
	if status < 200 || status >= 300 { return {}, false, false, false }
	obs, ok = parse_claude_usage(body, plan, now_secs, a)
	return obs, false, false, ok
}

@(private = "file")
fetch_codex_live :: proc(now_secs: i64, shutdown: ^bool, mutex: ^sync.Mutex, signed_out: ^bool, a: mem.Allocator) -> (obs: Fetch_Observation, rate_limited: bool, unauthorized: bool, ok: bool) {
	home := os.get_env("HOME", a)
	defer delete(home, a)
	if len(home) == 0 { return {}, false, false, false }
	p := fmt.aprintf("%s/.codex/auth.json", home, allocator = a)
	defer delete(p, a)
	data, rerr := os.read_entire_file(p, a)
	if rerr != nil || len(data) == 0 { signed_out^ = true; return {}, false, false, false }
	defer {
		mem.zero_slice(data)
		delete(data, a)
	}

	cval, perr := json.parse(data, .JSON, false, a)
	if perr != .None { return {}, false, false, false }
	defer json.destroy_value(cval, a)
	croot, rok := cval.(json.Object)
	if !rok { return {}, false, false, false }
	toks, tok_obj_ok := croot["tokens"].(json.Object)
	if !tok_obj_ok { signed_out^ = true; return {}, false, false, false }
	token, tok_ok := toks["access_token"].(string)
	account, acc_ok := toks["account_id"].(string)
	if !tok_ok || !acc_ok || len(token) == 0 || len(account) == 0 { signed_out^ = true; return {}, false, false, false }

	cfg_str := fmt.aprintf(
		"url = \"https://chatgpt.com/backend-api/wham/usage\"\nheader = \"authorization: Bearer %s\"\nheader = \"chatgpt-account-id: %s\"\n",
		token, account, allocator = a,
	)
	defer {
		mem.zero_slice(transmute([]u8)cfg_str)
		delete(cfg_str, a)
	}
	resp, crc, cok := run_cmd_bounded(
		[]string{"/usr/bin/curl", "-sS", "--max-time", "10", "-w", "\n%{http_code}", "-K", "-"},
		transmute([]u8)cfg_str, 12_000, shutdown, mutex, a,
	)
	if !cok || crc != 0 || len(resp) == 0 {
		if resp != nil { delete(resp, a) }
		return {}, false, false, false
	}
	defer delete(resp, a)
	body, status := split_curl_status(resp)
	if status == 429 { return {}, true, false, false }
	if status == 401 || status == 403 { return {}, false, true, false }
	if status < 200 || status >= 300 { return {}, false, false, false }
	obs, ok = parse_codex_live_usage(body, now_secs, a)
	return obs, false, false, ok
}

@(private = "file")
fetch_gemini_live :: proc(state_dir: string, now_secs: i64, shutdown: ^bool, mutex: ^sync.Mutex, a: mem.Allocator) -> (obs: Fetch_Observation, ok: bool) {
	bin, found := find_executable_with_override(state_dir, "agy", a)
	if !found { return {}, false }
	defer delete(bin, a)
	data, rok := run_agy_pty(bin, 12_000, shutdown, mutex, a)
	if !rok { return {}, false }
	defer delete(data, a)
	return parse_gemini_status(data, now_secs, a)
}

@(private = "file")
fetch_kiro_live :: proc(state_dir: string, now_secs: i64, shutdown: ^bool, mutex: ^sync.Mutex, a: mem.Allocator) -> (obs: Fetch_Observation, ok: bool) {
	bin, found := find_executable_with_override(state_dir, "kiro-cli", a)
	if !found { return {}, false }
	defer delete(bin, a)
	for try_v2 in ([2]bool{true, false}) {
		argv := []string{bin, "chat", "--v2", "--no-interactive", "/usage"} if try_v2 else []string{bin, "chat", "--no-interactive", "/usage"}
		out, rc, rok := run_cmd_bounded(argv, nil, 15_000, shutdown, mutex, a)
		if out != nil {
			defer delete(out, a)
			if rok && rc == 0 {
				if parsed, pok := parse_kiro_usage(string(out), now_secs, a); pok {
					return parsed, true
				}
			}
		}
	}
	return {}, false
}

@(private = "file")
fetch_muse_live :: proc(state_dir: string, now_secs: i64, shutdown: ^bool, mutex: ^sync.Mutex, a: mem.Allocator) -> (obs: Fetch_Observation, ok: bool) {
	bin, found := find_executable_with_override(state_dir, "muse", a)
	if !found { return {}, false }
	defer delete(bin, a)
	out, rc, rok := run_cmd_bounded([]string{bin, "usage", "--json"}, nil, 15_000, shutdown, mutex, a)
	if out == nil { return {}, false }
	defer delete(out, a)
	if !rok || rc != 0 { return {}, false }
	return parse_muse_usage(string(out), now_secs, a)
}

@(private = "file")
split_curl_status :: proc(resp: []u8) -> (body: []u8, status: int) {
	s := string(resp)
	idx := strings.last_index_byte(s, '\n')
	if idx < 0 { return resp, 0 }
	code, ok := strconv.parse_int(strings.trim_space(s[idx + 1:]))
	if !ok { return resp, 0 }
	return resp[:idx], code
}

// ---- JSON serialization & atomic upsert into rate-limits.json --------------

@(private = "file")
write_json_escaped :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for ch in transmute([]u8)s {
		switch ch {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case:
			if ch >= 0x20 { strings.write_byte(b, ch) }
		}
	}
	strings.write_byte(b, '"')
}

@(private = "file")
serialize_observation :: proc(b: ^strings.Builder, o: ^Fetch_Observation) {
	strings.write_byte(b, '{')
	if len(o.plan_type) > 0 {
		strings.write_string(b, `"planType":`)
		write_json_escaped(b, o.plan_type)
		strings.write_byte(b, ',')
	}
	tbuf: [32]u8
	strings.write_string(b, `"observedAt":`)
	write_json_escaped(b, format_rfc3339_utc(o.observed_secs, tbuf[:]))
	strings.write_string(b, `,"windows":[`)
	for i in 0 ..< o.window_count {
		if i > 0 { strings.write_byte(b, ',') }
		w := o.windows[i]
		strings.write_string(b, `{"kind":`)
		write_json_escaped(b, w.kind)
		fmt.sbprintf(b, `,"windowSeconds":%d,"usedPercent":%.6f,"remainingPercent":%.6f,"resetsAt":`, w.window_seconds, w.used_percent, w.remaining_percent)
		if w.has_reset {
			rbuf: [32]u8
			write_json_escaped(b, format_rfc3339_utc(w.reset_secs, rbuf[:]))
		} else {
			strings.write_string(b, "null")
		}
		strings.write_byte(b, '}')
	}
	strings.write_byte(b, ']')
	if o.credits.present {
		c := o.credits
		strings.write_string(b, `,"credits":{"unit":`)
		write_json_escaped(b, c.unit)
		fmt.sbprintf(b, `,"enabled":%s,"unlimited":%s`, "true" if c.enabled else "false", "true" if c.unlimited else "false")
		strings.write_string(b, `,"used":`)
		if c.has_used { fmt.sbprintf(b, "%.6f", c.used) } else { strings.write_string(b, "null") }
		strings.write_string(b, `,"limit":`)
		if c.has_limit { fmt.sbprintf(b, "%.6f", c.limit) } else { strings.write_string(b, "null") }
		strings.write_string(b, `,"balance":`)
		if c.has_balance { fmt.sbprintf(b, "%.6f", c.balance) } else { strings.write_string(b, "null") }
		strings.write_string(b, `,"usedPercent":`)
		if c.has_pct { fmt.sbprintf(b, "%.6f", c.used_pct) } else { strings.write_string(b, "null") }
		if c.has_reset {
			rbuf: [32]u8
			strings.write_string(b, `,"resetsAt":`)
			write_json_escaped(b, format_rfc3339_utc(c.reset_secs, rbuf[:]))
		}
		strings.write_byte(b, '}')
	}
	strings.write_byte(b, '}')
}

// Merge updated observations into the existing rate-limits.json document and
// atomically replace it (0600 temp file -> rename). Preserves untouched keys.
upsert_rate_limits_file :: proc(path: string, updates: ^[5]Fetch_Observation, a: mem.Allocator) -> bool {
	any_update := false
	for i in 0 ..< 5 {
		if updates[i].valid { any_update = true; break }
	}
	if !any_update || len(path) == 0 { return false }

	keys := [5]string{"claude", "codex", "gemini", "kiro", "muse"}

	// Ensure parent directory exists (0700).
	if slash := strings.last_index_byte(path, '/'); slash > 0 {
		dir := path[:slash]
		_ = os.make_directory_all(dir)
		if cdir, cerr := strings.clone_to_cstring(dir, a); cerr == nil {
			_ = posix.chmod(cdir, {.IRUSR, .IWUSR, .IXUSR})
			delete(cdir, a)
		}
	}

	// Read existing file to preserve any provider not updated in this pass.
	existing_raw: [5]string
	existing_has: [5]bool
	if old_bytes, rerr := os.read_entire_file(path, a); rerr == nil && len(old_bytes) > 0 && len(old_bytes) <= gauge.LIMIT_FILE_MAX {
		defer delete(old_bytes, a)
		if old_val, perr := json.parse(old_bytes, .JSON, false, a); perr == .None {
			defer json.destroy_value(old_val, a)
			if obj, is_obj := old_val.(json.Object); is_obj {
				for k, i in keys {
					if updates[i].valid { continue }
					if pv, exists := obj[k]; exists && !json_is_null(pv) {
						if enc, merr := json.marshal(pv, {}, a); merr == nil {
							existing_raw[i] = string(enc)
							existing_has[i] = true
						}
					}
				}
			}
		}
	}
	defer for i in 0 ..< 5 {
		if existing_has[i] { delete(existing_raw[i], a) }
	}

	b: strings.Builder
	strings.builder_init_len_cap(&b, 0, 2048, a)
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '{')
	first := true
	for k, i in keys {
		if updates[i].valid {
			if !first { strings.write_byte(&b, ',') }
			first = false
			write_json_escaped(&b, k)
			strings.write_byte(&b, ':')
			serialize_observation(&b, &updates[i])
		} else if existing_has[i] {
			if !first { strings.write_byte(&b, ',') }
			first = false
			write_json_escaped(&b, k)
			strings.write_byte(&b, ':')
			strings.write_string(&b, existing_raw[i])
		}
	}
	strings.write_byte(&b, '}')
	payload := strings.to_string(b)
	pbytes := transmute([]u8)payload
	if len(pbytes) == 0 || len(pbytes) > gauge.LIMIT_FILE_MAX { return false }

	// Validate with the production reader parser before touching the target file.
	check_obs: gauge.Limit_Observation
	if !gauge.parse_limit_cache(pbytes, &check_obs, a) || !check_obs.valid {
		return false
	}

	// Fixed temp name (single-process, single-writer): unlink any stale leftover
	// from an earlier SIGKILL/power-loss so temp files can never accumulate.
	tmp_path := fmt.aprintf("%s.tmp", path, allocator = a)
	defer delete(tmp_path, a)
	ctmp, terr := strings.clone_to_cstring(tmp_path, a)
	if terr != nil { return false }
	defer delete(ctmp, a)
	cdst, derr := strings.clone_to_cstring(path, a)
	if derr != nil { return false }
	defer delete(cdst, a)

	_ = posix.unlink(ctmp)
	fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 { return false }
	written := 0
	for written < len(pbytes) {
		w := posix.write(fd, raw_data(pbytes[written:]), uint(len(pbytes)) - uint(written))
		if w <= 0 {
			_ = posix.close(fd)
			_ = posix.unlink(ctmp)
			return false
		}
		written += int(w)
	}
	if posix.fsync(fd) != .OK {
		_ = posix.close(fd)
		_ = posix.unlink(ctmp)
		return false
	}
	if posix.close(fd) != .OK {
		_ = posix.unlink(ctmp)
		return false
	}

	// Read-back verification of the written temp file before atomic rename.
	readback, rberr := os.read_entire_file(tmp_path, a)
	if rberr != nil || len(readback) != len(pbytes) {
		if readback != nil { delete(readback, a) }
		_ = posix.unlink(ctmp)
		return false
	}
	defer delete(readback, a)
	rb_obs: gauge.Limit_Observation
	if !gauge.parse_limit_cache(readback, &rb_obs, a) || !rb_obs.valid {
		_ = posix.unlink(ctmp)
		return false
	}

	if posix.rename(ctmp, cdst) != 0 {
		_ = posix.unlink(ctmp)
		return false
	}
	return true
}

// ---- Periodic live refresh called from Limits_Worker -----------------------

// Publish a freshly written rate-limits.json immediately to the Limits_Worker
// mailbox so the UI updates as soon as fast HTTP providers (Claude/Codex) finish.
@(private = "file")
publish_fetched_now :: proc(lw: ^Limits_Worker) {
	fresh := limits_read_cached(lw)
	sync.lock(&lw.mutex)
	if !lw.shutdown {
		lw.result = fresh
		lw.has_result = true
	}
	sync.unlock(&lw.mutex)
}

@(private = "file")
Fetch_Task :: struct {
	provider:     int,
	state_dir:    string,
	now:          i64,
	shutdown:     ^bool,
	mutex:        ^sync.Mutex,
	allocator:    mem.Allocator,
	obs:          Fetch_Observation,
	rate_limited: bool,
	unauthorized: bool,
	signed_out:   bool, // credentials absent: any Unauthorized mark is obsolete
	ok:           bool,
}

@(private = "file")
fetch_task_proc :: proc(data: rawptr) {
	t := (^Fetch_Task)(data)
	switch t.provider {
	case 0: t.obs, t.rate_limited, t.unauthorized, t.ok = fetch_claude_live(t.now, t.shutdown, t.mutex, &t.signed_out, t.allocator)
	case 1: t.obs, t.rate_limited, t.unauthorized, t.ok = fetch_codex_live(t.now, t.shutdown, t.mutex, &t.signed_out, t.allocator)
	case 2: t.obs, t.ok = fetch_gemini_live(t.state_dir, t.now, t.shutdown, t.mutex, t.allocator)
	case 3: t.obs, t.ok = fetch_kiro_live(t.state_dir, t.now, t.shutdown, t.mutex, t.allocator)
	case 4: t.obs, t.ok = fetch_muse_live(t.state_dir, t.now, t.shutdown, t.mutex, t.allocator)
	}
}

limits_fetch_due :: proc(lw: ^Limits_Worker, manual := false) -> bool {
	c := lw.ctx
	if c == nil || !c.automatic || !has_limits_file(c) { return false }
	now := time.time_to_unix(time.now())
	min_interval := i64(5) if manual else FETCH_INTERVAL_SECS

	skip_mask := sync.atomic_load(&lw.fetch_skip_mask)
	due: [5]bool
	due_count := 0
	for i in 0 ..< 5 {
		if skip_mask & (u32(1) << uint(i)) != 0 { continue }
		sl := &lw.fetch.slots[i]
		if !manual && sl.retry_at > now { continue }
		if sl.last_attempt != 0 && (now - sl.last_attempt) < min_interval { continue }
		sl.last_attempt = now
		due[i] = true
		due_count += 1
	}
	if due_count == 0 { return false }

	for attempt in 0 ..< FETCH_MAX_RETRIES {
		sync.lock(&lw.mutex)
		stop := lw.shutdown
		sync.unlock(&lw.mutex)
		if stop { return false }

		tasks: [5]Fetch_Task
		threads: [5]^thread.Thread
		attempt_now := time.time_to_unix(time.now())
		for i in 0 ..< 5 {
			if !due[i] { continue }
			tasks[i] = Fetch_Task{
				provider = i,
				state_dir = c.cfg.state_dir,
				now = attempt_now,
				shutdown = &lw.shutdown,
				mutex = &lw.mutex,
				allocator = c.allocator,
			}
		}

		// Fetch all due providers concurrently; fall back to inline if only one or thread creation fails.
		for i in 0 ..< 5 {
			if !due[i] { continue }
			if due_count == 1 {
				fetch_task_proc(&tasks[i])
			} else {
				th := thread.create_and_start_with_data(&tasks[i], fetch_task_proc, nil, .Normal, false, "gauge-fetch")
				if th != nil {
					threads[i] = th
				} else {
					fetch_task_proc(&tasks[i])
				}
			}
		}
		for i in 0 ..< 5 {
			if threads[i] != nil {
				thread.join(threads[i])
				thread.destroy(threads[i])
				threads[i] = nil
			}
		}

		updates: [5]Fetch_Observation
		any_updated := false
		defer for i in 0 ..< 5 { fetch_observation_destroy(&updates[i], c.allocator) }

		unauth_before := sync.atomic_load(&lw.unauthorized_mask)
		unauth_after := unauth_before
		for i in 0 ..< 5 {
			if !due[i] { continue }
			sl := &lw.fetch.slots[i]
			bit := u32(1) << uint(i)
			if tasks[i].ok && tasks[i].obs.valid {
				sl.throttles = 0
				sl.retry_at = 0
				unauth_after &~= bit // invalidate cached auth error only on success
				updates[i] = tasks[i].obs
				any_updated = true
			} else {
				fetch_observation_destroy(&tasks[i].obs, c.allocator)
				if tasks[i].unauthorized {
					unauth_after |= bit
				}
				if tasks[i].signed_out {
					unauth_after &~= bit
				}
				if tasks[i].rate_limited {
					sl.throttles = min(sl.throttles + 1, 20)
					delay := min(FETCH_INTERVAL_SECS * (i64(1) << (sl.throttles - 1)), FETCH_MAX_BACKOFF_SECS)
					sl.retry_at = attempt_now + delay
					due[i] = false // never retry a 429-throttled provider immediately
				}
			}
		}
		if unauth_after != unauth_before {
			sync.atomic_store(&lw.unauthorized_mask, unauth_after)
		}

		if !any_updated {
			if unauth_after != unauth_before {
				publish_fetched_now(lw)
				return true
			}
			return false
		}
		// Single atomic file update (with read-back JSON validation) + immediate UI publish.
		if upsert_rate_limits_file(c.cfg.rate_limits, &updates, c.allocator) {
			publish_fetched_now(lw)
			return true
		}
		// Write or read-back JSON validation failed: bounded retry with brief backoff.
		if attempt + 1 < FETCH_MAX_RETRIES {
			time.sleep(500 * time.Millisecond)
		}
	}
	return false
}
