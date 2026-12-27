#+build darwin
package main

// Live rate-limit fetchers matching the Rust RateLimitUsageService behavior
// (claude, codex, gemini/agy, kiro-cli, muse). Runs only in automatic resident
// mode on the Limits_Worker thread, updates a configured file or keeps
// observations in memory, and passes secrets over stdin pipes.

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import gauge ".."


FETCH_INTERVAL_SECS     :: i64(240)
FETCH_MIN_MANUAL_SECS   :: i64(60)
FETCH_MAX_BACKOFF_SECS  :: i64(1800)
FETCH_MAX_OUT_BYTES     :: 128 * 1024
FETCH_MAX_RETRIES       :: 2
LIMIT_PROVIDER_KEYS     :: [5]string{"claude", "codex", "gemini", "kiro", "muse"}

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

// ---- Individual provider live fetchers -------------------------------------

@(private = "package")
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

@(private = "package")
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

@(private = "package")
fetch_gemini_live :: proc(state_dir: string, now_secs: i64, shutdown: ^bool, mutex: ^sync.Mutex, a: mem.Allocator) -> (obs: Fetch_Observation, ok: bool) {
	bin, found := find_executable_with_override(state_dir, "agy", a)
	if !found { return {}, false }
	defer delete(bin, a)
	usage, exit_code, ran := run_cmd_bounded({bin, "usage", "--json"}, nil, 20_000, shutdown, mutex, a)
	defer delete(usage, a)
	if !ran { return {}, false }
	if exit_code == 0 {
		if parsed, pok := parse_gemini_usage(usage, now_secs, a); pok {
			return parsed, true
		}
		trimmed := strings.trim_left_space(string(usage))
		if len(trimmed) > 0 && trimmed[0] == '{' { return {}, false }
	}
	// Older CLI versions do not expose the usage subcommand or emit non-JSON help.
	data, rok := run_agy_pty(bin, 20_000, shutdown, mutex, a)
	if !rok { return {}, false }
	defer delete(data, a)
	return parse_gemini_status(data, now_secs, a)
}

@(private = "package")
fetch_kiro_live :: proc(state_dir: string, now_secs: i64, shutdown: ^bool, mutex: ^sync.Mutex, a: mem.Allocator) -> (obs: Fetch_Observation, ok: bool) {
	bin, found := find_executable_with_override(state_dir, "kiro-cli", a)
	if !found { return {}, false }
	defer delete(bin, a)
	for try_v2 in ([2]bool{true, false}) {
		argv := []string{bin, "chat", "--v2", "--no-interactive", "/usage"} if try_v2 else []string{bin, "chat", "--no-interactive", "/usage"}
		out, rc, rok := run_cmd_bounded(argv, nil, 30_000, shutdown, mutex, a)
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

@(private = "package")
fetch_muse_live :: proc(state_dir: string, now_secs: i64, shutdown: ^bool, mutex: ^sync.Mutex, a: mem.Allocator) -> (obs: Fetch_Observation, ok: bool) {
	bin, found := find_executable_with_override(state_dir, "muse", a)
	if !found { return {}, false }
	defer delete(bin, a)
	out, rc, rok := run_cmd_bounded([]string{bin, "usage", "--json"}, nil, 20_000, shutdown, mutex, a)
	if out == nil { return {}, false }
	defer delete(out, a)
	if !rok || rc != 0 { return {}, false }
	return parse_muse_usage(string(out), now_secs, a)
}

@(private = "package")
split_curl_status :: proc(resp: []u8) -> (body: []u8, status: int) {
	s := string(resp)
	idx := strings.last_index_byte(s, '\n')
	if idx < 0 { return resp, 0 }
	code, ok := strconv.parse_int(strings.trim_space(s[idx + 1:]))
	if !ok { return resp, 0 }
	return resp[:idx], code
}

// ---- JSON serialization & atomic upsert into rate-limits.json --------------

@(private = "package")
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

@(private = "package")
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
				for k, i in LIMIT_PROVIDER_KEYS {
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
	for k, i in LIMIT_PROVIDER_KEYS {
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

// Normalize live observations through the same parser as configured files.
// Providers without an update keep their previous observation and timestamp.
merge_live_limits :: proc(cache: ^Limits_Result, updates: ^[5]Fetch_Observation, a: mem.Allocator) -> bool {
	b: strings.Builder
	if _, err := strings.builder_init_len_cap(&b, 0, 2048, a); err != nil { return false }
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '{')
	first := true
	for key, i in LIMIT_PROVIDER_KEYS {
		if !updates[i].valid { continue }
		if !first { strings.write_byte(&b, ',') }
		first = false
		write_json_escaped(&b, key)
		strings.write_byte(&b, ':')
		serialize_observation(&b, &updates[i])
	}
	strings.write_byte(&b, '}')
	fresh: Limits_Result
	if !gauge.parse_limit_cache(transmute([]u8)strings.to_string(b), &fresh, a) { return false }
	merged := false
	for present, i in fresh.observed_present {
		if !present { continue }
		cache.observed_present[i] = true
		cache.observed_at[i] = fresh.observed_at[i]
		cache.providers[i] = fresh.providers[i]
		merged = true
	}
	cache.valid ||= merged
	return merged
}

// Publish refreshed observations immediately to the UI mailbox.
@(private = "package")
publish_fetched_now :: proc(lw: ^Limits_Worker) {
	fresh := limits_read_cached(lw)
	sync.lock(&lw.mutex)
	if !lw.shutdown {
		lw.result = fresh
		lw.has_result = true
	}
	sync.unlock(&lw.mutex)
}

@(private = "package")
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

@(private = "package")
fetch_task_proc :: proc(t: ^Fetch_Task) {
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
	if c == nil || !c.automatic { return false }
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
				// lifetime: tasks remains in this frame until the thread.destroy join loop below.
				th := thread.create_and_start_with_poly_data(&tasks[i], fetch_task_proc, nil, .Normal, false, "gauge-fetch")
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
		updated := false
		if has_limits_file(c) {
			updated = upsert_rate_limits_file(c.cfg.rate_limits, &updates, c.allocator)
		} else {
			updated = merge_live_limits(&lw.live_obs, &updates, c.allocator)
		}
		if updated {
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
