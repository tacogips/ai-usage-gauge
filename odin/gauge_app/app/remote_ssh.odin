#+build darwin
package main

// Optional remote SSH machine registry and background log sync.
// Reads `<state_dir>/machines-v1.json` (or `~/.local/ai-usage-gauge/machines.json`)
// and syncs enabled remote Claude/Codex JSONL logs into `<state_dir>/remote-cache/<id>/`
// using non-interactive SSH (`BatchMode=yes`, `ConnectTimeout=8`).
// Transfers run on their own thread; the usage scan only reads the local copy.
// Zero overhead when no machines file is present.

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:unicode/utf8"
import p "core:sys/posix"
import "core:time"
import gauge ".."
import ds "../../dashboard_scene"

REMOTE_SYNC_INTERVAL_SECS :: i64(300) // 5 minutes between remote SSH syncs
REMOTE_TRANSFER_TIMEOUT_MS :: i64(120_000) // per directory
REMOTE_MAX_MACHINES       :: 16
REMOTE_NAME_BYTES         :: 64
REMOTE_NOTE_BYTES         :: 160
RSYNC_PATH                :: "/usr/bin/rsync"
RSYNC_MISSING_SOURCE      :: 23

Remote_Machine :: struct {
	id:         string, // sanitized filesystem-safe identifier
	name:       string, // display name in Dashboard Machines grouping
	host:       string, // user@host or ssh config alias
	port:       int,    // 0 = default SSH port
	enabled:    bool,
	claude_dir: string, // default "~/.claude/projects"
	codex_dir:  string, // default "~/.codex/sessions"
}

remote_machine_destroy :: proc(m: ^Remote_Machine, a: mem.Allocator) {
	if len(m.id) > 0 { delete(m.id, a) }
	if len(m.name) > 0 { delete(m.name, a) }
	if len(m.host) > 0 { delete(m.host, a) }
	if len(m.claude_dir) > 0 { delete(m.claude_dir, a) }
	if len(m.codex_dir) > 0 { delete(m.codex_dir, a) }
	m^ = {}
}

safe_machine_token :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 64 { return false }
	for ch in transmute([]u8)s {
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
		      (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.'
		if !ok { return false }
	}
	return s != "." && s != ".." && s != "local"
}

@(private = "file")
safe_ssh_host :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 128 || s[0] == '-' { return false }
	for ch in transmute([]u8)s {
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
		      (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.' || ch == '@' || ch == ':'
		if !ok { return false }
	}
	return true
}

// Allow list: a remote shell may interpret anything else. `~` only leads.
@(private = "file")
safe_remote_dir :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 256 || s[0] == '-' { return false }
	for ch, i in transmute([]u8)s {
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
		      ch == '/' || ch == '.' || ch == '_' || ch == '-' || ch == '+' || ch == '@' || (ch == '~' && i == 0)
		if !ok { return false }
	}
	return true
}

@(private = "file")
machine_name_ok :: proc(s: string) -> bool {
	return len(s) <= REMOTE_NAME_BYTES && ds.single_line_ok(s) && s != gauge.MACHINE
}

// Rust `machines.json` settings that plain ssh + rsync cannot honor.
@(private = "file")
unsupported_settings :: proc(obj: json.Object) -> bool {
	for field in ([2]string{"claudeConfigDirs", "codexSessionDirs"}) {
		if list, ok := obj[field].(json.Array); ok && len(list) > 0 { return true }
	}
	for field in ([2]string{"includeDefaultClaudeDir", "includeDefaultCodexDir"}) {
		if on, ok := obj[field].(bool); ok && !on { return true }
	}
	ssh, has_ssh := obj["ssh"].(json.Object)
	if !has_ssh { return false }
	if _, has := ssh["identityFile"]; has { return true }
	if list, ok := ssh["extraOptions"].(json.Array); ok && len(list) > 0 { return true }
	if proxy, has := ssh["proxy"].(json.Object); has {
		kind, _ := proxy["kind"].(string)
		if kind != "direct" { return true }
	}
	return false
}

// Parse machines JSON supporting both compact `machines-v1.json` and Rust `machines.json`.
// `skipped` counts enabled entries dropped for settings that cannot be honored.
parse_remote_machines :: proc(data: []u8, a: mem.Allocator, skipped: ^int = nil) -> (out: [dynamic]Remote_Machine) {
	out.allocator = a
	if len(data) == 0 || len(data) > 256 * 1024 { return }
	val, perr := json.parse(data, .JSON, false, a)
	if perr != .None { return }
	defer json.destroy_value(val, a)

	arr: json.Array
	has_arr := false
	if root, ok := val.(json.Object); ok {
		if mv, exists := root["machines"].(json.Array); exists {
			arr, has_arr = mv, true
		}
	} else if direct, ok2 := val.(json.Array); ok2 {
		arr, has_arr = direct, true
	}
	if !has_arr { return }

	for item in arr {
		if len(out) >= REMOTE_MAX_MACHINES { break }
		obj, ok := item.(json.Object)
		if !ok { continue }

		enabled := true
		if ev, has_e := obj["enabled"].(bool); has_e { enabled = ev }
		if !enabled { continue }

		// Skip explicit local machine entries from Rust's machines.json.
		if kind, has_k := obj["kind"].(string); has_k && kind == "local" { continue }

		id_raw, _ := obj["id"].(string)
		if len(id_raw) == 0 { id_raw, _ = obj["alias"].(string) }
		name_raw, _ := obj["name"].(string)
		if len(name_raw) == 0 { name_raw, _ = obj["displayName"].(string) }
		if len(name_raw) == 0 { name_raw, _ = obj["label"].(string) }

		host_raw, _ := obj["host"].(string)
		joined := ""
		defer if len(joined) > 0 { delete(joined, a) }
		port := 0
		if pv, okp := obj["port"].(f64); okp && pv >= 1 && pv <= 65535 { port = int(pv) }
		if len(host_raw) == 0 {
			if ssh_obj, oks := obj["ssh"].(json.Object); oks {
				h, _ := ssh_obj["host"].(string)
				u, _ := ssh_obj["user"].(string)
				if pv, okp := ssh_obj["port"].(f64); okp && pv >= 1 && pv <= 65535 { port = int(pv) }
				if len(u) > 0 && len(h) > 0 && !strings.contains_rune(h, '@') {
					joined = fmt.aprintf("%s@%s", u, h, allocator = a)
					host_raw = joined
				} else {
					host_raw = h
				}
			}
		}

		if !safe_machine_token(id_raw) || !safe_ssh_host(host_raw) { continue }
		duplicate := false
		for known in out {
			if known.id == id_raw { duplicate = true; break }
		}
		if duplicate { continue }
		if unsupported_settings(obj) {
			if skipped != nil { skipped^ += 1 }
			continue
		}
		if !machine_name_ok(name_raw) { name_raw = id_raw }
		claude_raw, _ := obj["claude_dir"].(string)
		if len(claude_raw) == 0 { claude_raw = "~/.claude/projects" }
		codex_raw, _ := obj["codex_dir"].(string)
		if len(codex_raw) == 0 { codex_raw = "~/.codex/sessions" }
		if !safe_remote_dir(claude_raw) || !safe_remote_dir(codex_raw) { continue }

		append(&out, Remote_Machine{
			id         = strings.clone(id_raw, a),
			name       = strings.clone(name_raw, a),
			host       = strings.clone(host_raw, a),
			port       = port,
			enabled    = true,
			claude_dir = strings.clone(claude_raw, a),
			codex_dir  = strings.clone(codex_raw, a),
		})
	}
	return out
}

load_remote_machines :: proc(home, state_dir: string, a: mem.Allocator, skipped: ^int = nil) -> [dynamic]Remote_Machine {
	candidates := [2]string{
		fmt.aprintf("%s/machines-v1.json", state_dir, allocator = a),
		fmt.aprintf("%s/.local/ai-usage-gauge/machines.json", home, allocator = a),
	}
	defer for c in candidates { delete(c, a) }
	for path in candidates {
		data, err := os.read_entire_file(path, a)
		if err != nil { continue }
		defer delete(data, a)
		dropped := 0
		list := parse_remote_machines(data, a, &dropped)
		if skipped != nil { skipped^ = dropped }
		if len(list) > 0 { return list }
		delete(list)
	}
	return {}
}

// ---- Sync results -----------------------------------------------------------

Sync_End :: enum u8 { Exited, Timed_Out, Stopped, Not_Started }

Sync_Exit :: struct {
	end:  Sync_End,
	code: int, // only for .Exited; -1 = killed by a signal
}

Remote_State :: enum u8 { Never, Ok, Partial, Failed, Unreachable }

Remote_Report :: struct {
	id:       [REMOTE_NAME_BYTES]u8, // identity across reloads
	id_len:   u8,
	name:     [REMOTE_NAME_BYTES]u8, // display only
	name_len: u8,
	state:    Remote_State,
	last_ok:  i64, // 0 = never (since launch)
	failures: u32, // consecutive, saturating
}

Remote_Reports :: struct {
	items: [REMOTE_MAX_MACHINES]Remote_Report,
	count: int,
}

// Never called with .Stopped.
classify_sync :: proc(claude, codex: Sync_Exit) -> Remote_State {
	succeeded :: proc(e: Sync_Exit) -> bool { return e.end == .Exited && e.code == 0 }
	missing :: proc(e: Sync_Exit) -> bool { return e.end == .Exited && e.code == RSYNC_MISSING_SOURCE }
	no_route :: proc(e: Sync_Exit) -> bool { return e.end == .Timed_Out || (e.end == .Exited && e.code == 255) }

	a, b := succeeded(claude), succeeded(codex)
	if (a && b) || (a && missing(codex)) || (b && missing(claude)) { return .Ok }
	if a || b { return .Partial }
	if no_route(claude) || no_route(codex) { return .Unreachable }
	return .Failed
}

// ---- Worker -----------------------------------------------------------------

Remote_Worker :: struct {
	mutex:      sync.Mutex,
	cond:       sync.Cond,
	thread:     ^thread.Thread,
	started:    bool,
	pending:    bool,
	running:    bool,
	shutdown:   bool,
	last_start: i64, // wall seconds of the last accepted request; 0 = none
	reports:    [REMOTE_MAX_MACHINES]Remote_Report,
	count:      int,
	changed:    bool, // reports differ from the last take: publish
	synced:     bool, // a sync finished: request one Refresh
	home:       string, // owned
	state_dir:  string, // owned
	rsync_path: string, // borrowed; "" = the system rsync
	allocator:  mem.Allocator,
}

remote_worker_init :: proc(rw: ^Remote_Worker, home, state_dir: string, a: mem.Allocator) {
	rw.allocator = a
	rw.home = strings.clone(home, a)
	rw.state_dir = strings.clone(state_dir, a)
}

@(private = "file")
report_id :: proc(r: ^Remote_Report) -> string { return string(r.id[:r.id_len]) }

// Keep history by id across renames and reorders; forget removed machines.
remote_reports_merge :: proc(rw: ^Remote_Worker, machines: []Remote_Machine) {
	sync.lock(&rw.mutex)
	defer sync.unlock(&rw.mutex)
	next: [REMOTE_MAX_MACHINES]Remote_Report
	n := 0
	for m in machines {
		if n >= REMOTE_MAX_MACHINES { break }
		r: Remote_Report
		for i in 0 ..< rw.count {
			if report_id(&rw.reports[i]) == m.id {
				r = rw.reports[i]
				break
			}
		}
		r.id = {}
		r.id_len = u8(copy(r.id[:], m.id))
		r.name = {}
		r.name_len = u8(copy(r.name[:], m.name))
		next[n] = r
		n += 1
	}
	if n != rw.count || next != rw.reports {
		rw.reports = next
		rw.count = n
		rw.changed = true
	}
}

remote_worker_request :: proc(rw: ^Remote_Worker) -> bool {
	sync.lock(&rw.mutex)
	defer sync.unlock(&rw.mutex)
	if rw.shutdown { return false }
	now := time.time_to_unix(time.now())
	if rw.last_start != 0 && now - rw.last_start < REMOTE_SYNC_INTERVAL_SECS { return false }
	if !rw.started {
		rw.thread = thread.create_and_start_with_data(rw, remote_worker_loop, nil, .Normal, false, "gauge-remote")
		if rw.thread == nil { return false }
		rw.started = true
	}
	rw.last_start = now
	rw.pending = true
	sync.cond_broadcast(&rw.cond)
	return true
}

remote_worker_take :: proc(rw: ^Remote_Worker, out: ^Remote_Reports) -> (changed, synced: bool) {
	sync.lock(&rw.mutex)
	defer sync.unlock(&rw.mutex)
	out.items = rw.reports
	out.count = rw.count
	changed, synced = rw.changed, rw.synced
	rw.changed, rw.synced = false, false
	return
}

// Stop accepting work and interrupt a running transfer. Does not join.
remote_worker_signal :: proc(rw: ^Remote_Worker) {
	sync.lock(&rw.mutex)
	defer sync.unlock(&rw.mutex)
	rw.shutdown = true
	rw.pending = false
	sync.cond_broadcast(&rw.cond)
}

// Signal, join and free. Idempotent.
remote_worker_destroy :: proc(rw: ^Remote_Worker) {
	remote_worker_signal(rw)
	if rw.thread != nil {
		thread.join(rw.thread)
		thread.destroy(rw.thread)
		rw.thread = nil
	}
	if len(rw.home) > 0 { delete(rw.home, rw.allocator) }
	if len(rw.state_dir) > 0 { delete(rw.state_dir, rw.allocator) }
	rw.home, rw.state_dir = "", ""
}

@(private = "file")
remote_worker_stopping :: proc(rw: ^Remote_Worker) -> bool {
	sync.lock(&rw.mutex)
	defer sync.unlock(&rw.mutex)
	return rw.shutdown
}

@(private = "file")
ensure_dir_exists :: proc(path: string, a: mem.Allocator) {
	cpath, err := strings.clone_to_cstring(path, a)
	if err != nil { return }
	defer delete(cpath, a)
	_ = p.mkdir(cpath, {.IRUSR, .IWUSR, .IXUSR})
}

@(private = "file")
sync_remote_subdir :: proc(rw: ^Remote_Worker, m: Remote_Machine, remote_dir, local_dir: string, a: mem.Allocator) -> Sync_Exit {
	if remote_worker_stopping(rw) { return {end = .Stopped} }
	ensure_dir_exists(local_dir, a)
	port_arg := ""
	if m.port > 0 { port_arg = fmt.aprintf(" -p %d", m.port, allocator = a) }
	defer if len(port_arg) > 0 { delete(port_arg, a) }
	ssh_cmd := fmt.aprintf(
		"ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new%s",
		port_arg,
		allocator = a,
	)
	defer delete(ssh_cmd, a)
	src := fmt.aprintf("%s:%s/", m.host, remote_dir, allocator = a)
	defer delete(src, a)
	dst := fmt.aprintf("%s/", local_dir, allocator = a)
	defer delete(dst, a)

	argv := []string{
		rw.rsync_path if len(rw.rsync_path) > 0 else RSYNC_PATH, "-az", "--timeout=8",
		"-e", ssh_cmd,
		"--include=*/", "--include=*.jsonl", "--exclude=*",
		src, dst,
	}
	out, exit := run_cmd_exit(argv, nil, REMOTE_TRANSFER_TIMEOUT_MS, &rw.shutdown, &rw.mutex, a)
	delete(out, a)
	return exit
}

@(private = "file")
remote_worker_record :: proc(rw: ^Remote_Worker, id: string, state: Remote_State) {
	sync.lock(&rw.mutex)
	defer sync.unlock(&rw.mutex)
	for i in 0 ..< rw.count {
		r := &rw.reports[i]
		if report_id(r) != id { continue }
		r.state = state
		if state == .Ok {
			r.last_ok = time.time_to_unix(time.now())
			r.failures = 0
		} else if r.failures < max(u32) {
			r.failures += 1
		}
		rw.changed = true
	}
}

// One pass over a freshly loaded machine list; borrows nothing from the scan.
@(private = "file")
remote_sync_all :: proc(rw: ^Remote_Worker) {
	a := rw.allocator
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, a, a)
	defer mem.dynamic_arena_destroy(&arena)
	scratch := mem.dynamic_arena_allocator(&arena)

	machines := load_remote_machines(rw.home, rw.state_dir, scratch)
	if len(machines) == 0 { return }
	root := fmt.aprintf("%s/remote-cache", rw.state_dir, allocator = scratch)
	ensure_dir_exists(root, scratch)
	for m in machines {
		if remote_worker_stopping(rw) { return }
		mdir := fmt.aprintf("%s/%s", root, m.id, allocator = scratch)
		ensure_dir_exists(mdir, scratch)
		cdir := fmt.aprintf("%s/claude", mdir, allocator = scratch)
		xdir := fmt.aprintf("%s/codex", mdir, allocator = scratch)
		claude := sync_remote_subdir(rw, m, m.claude_dir, cdir, a)
		if claude.end == .Stopped { return }
		codex := sync_remote_subdir(rw, m, m.codex_dir, xdir, a)
		if codex.end == .Stopped { return }
		remote_worker_record(rw, m.id, classify_sync(claude, codex))
	}
}

@(private = "file")
remote_worker_loop :: proc(data: rawptr) {
	rw := (^Remote_Worker)(data)
	for {
		sync.lock(&rw.mutex)
		for !rw.pending && !rw.shutdown { sync.cond_wait(&rw.cond, &rw.mutex) }
		if rw.shutdown {
			sync.unlock(&rw.mutex)
			return
		}
		rw.pending = false
		rw.running = true
		sync.unlock(&rw.mutex)

		remote_sync_all(rw)

		sync.lock(&rw.mutex)
		rw.running = false
		if !rw.shutdown { rw.synced = true }
		sync.unlock(&rw.mutex)
	}
}

// ---- Status note ------------------------------------------------------------

@(private = "file")
state_rank :: proc(s: Remote_State) -> int {
	switch s {
	case .Unreachable: return 4
	case .Failed: return 3
	case .Partial: return 2
	case .Never: return 1
	case .Ok: return 0
	}
	return 0
}

// True when a shown relative time must advance with the clock.
remote_note_ages :: proc(reports: ^Remote_Reports) -> bool {
	for i in 0 ..< reports.count {
		r := &reports.items[i]
		if r.state != .Ok && r.last_ok > 0 { return true }
	}
	return false
}

// One line for the worst machine, written into `buf` and cut at a rune
// boundary. Empty when every machine is Ok.
remote_status_note :: proc(buf: []u8, reports: ^Remote_Reports, now: i64) -> string {
	worst := -1
	others := 0
	for i in 0 ..< reports.count {
		rank := state_rank(reports.items[i].state)
		if rank == 0 { continue }
		if worst < 0 {
			worst = i
			continue
		}
		others += 1
		if rank > state_rank(reports.items[worst].state) { worst = i }
	}
	if worst < 0 { return "" }
	r := &reports.items[worst]
	name := string(r.name[:r.name_len])

	age_buf: [48]u8
	age := ""
	if r.state == .Unreachable || r.state == .Failed {
		if r.last_ok == 0 {
			age = ", not synced since launch"
		} else {
			secs := max(i64(0), now - r.last_ok)
			switch {
			case secs < 60: age = ", last synced just now"
			case secs < 3600: age = fmt.bprintf(age_buf[:], ", last synced %dm ago", secs / 60)
			case secs < 86400: age = fmt.bprintf(age_buf[:], ", last synced %dh ago", secs / 3600)
			case: age = fmt.bprintf(age_buf[:], ", last synced %dd ago", secs / 86400)
			}
		}
	}
	what := ""
	switch r.state {
	case .Unreachable: what = "unreachable"
	case .Failed: what = "sync failed"
	case .Partial: what = "partly synced"
	case .Never: what = "not synced yet"
	case .Ok: return ""
	}
	more_buf: [24]u8
	more := ""
	if others > 0 { more = fmt.bprintf(more_buf[:], " (+%d more)", others) }

	full: [256]u8
	text := fmt.bprintf(full[:], "%s %s%s%s", name, what, age, more)
	n := min(len(text), len(buf))
	for n > 0 && n < len(text) && !utf8.rune_start(text[n]) { n -= 1 }
	copy(buf[:n], text[:n])
	return string(buf[:n])
}
