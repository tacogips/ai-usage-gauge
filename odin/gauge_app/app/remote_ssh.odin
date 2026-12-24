#+build darwin
package main

// Optional remote SSH machine registry and bounded log sync.
// Reads `<state_dir>/machines-v1.json` (or `~/.local/ai-usage-gauge/machines.json`)
// and syncs enabled remote Claude/Codex JSONL logs into `<state_dir>/remote-cache/<id>/`
// using non-interactive SSH (`BatchMode=yes`, `ConnectTimeout=8`).
// Zero overhead when no machines file is present.

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import p "core:sys/posix"
import "core:time"

REMOTE_SYNC_INTERVAL_SECS :: i64(300) // 5 minutes between remote SSH syncs
REMOTE_MAX_MACHINES       :: 16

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

@(private = "file")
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

@(private = "file")
safe_remote_dir :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 256 || s[0] == '-' { return false }
	for ch in transmute([]u8)s {
		if ch <= 0x20 || ch == ';' || ch == '&' || ch == '|' || ch == '`' || ch == '$' || ch == '\'' || ch == '"' || ch == '\\' {
			return false
		}
	}
	return true
}

// Parse machines JSON supporting both compact `machines-v1.json` and Rust `machines.json`.
parse_remote_machines :: proc(data: []u8, a: mem.Allocator) -> (out: [dynamic]Remote_Machine) {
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
		if len(name_raw) == 0 { name_raw, _ = obj["label"].(string) }
		if len(name_raw) == 0 { name_raw = id_raw }

		host_raw, _ := obj["host"].(string)
		port := 0
		if pv, okp := obj["port"].(f64); okp && pv >= 1 && pv <= 65535 { port = int(pv) }
		if len(host_raw) == 0 {
			if ssh_obj, oks := obj["ssh"].(json.Object); oks {
				h, _ := ssh_obj["host"].(string)
				u, _ := ssh_obj["user"].(string)
				if pv, okp := ssh_obj["port"].(f64); okp && pv >= 1 && pv <= 65535 { port = int(pv) }
				if len(u) > 0 && len(h) > 0 && !strings.contains_rune(h, '@') {
					host_raw = fmt.aprintf("%s@%s", u, h, allocator = context.temp_allocator)
				} else {
					host_raw = h
				}
			}
		}

		if !safe_machine_token(id_raw) || !safe_ssh_host(host_raw) { continue }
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

load_remote_machines :: proc(home, state_dir: string, a: mem.Allocator) -> [dynamic]Remote_Machine {
	candidates := [2]string{
		fmt.aprintf("%s/machines-v1.json", state_dir, allocator = a),
		fmt.aprintf("%s/.local/ai-usage-gauge/machines.json", home, allocator = a),
	}
	defer for c in candidates { delete(c, a) }
	for path in candidates {
		data, err := os.read_entire_file(path, a)
		if err != nil { continue }
		defer delete(data, a)
		list := parse_remote_machines(data, a)
		if len(list) > 0 { return list }
		delete(list)
	}
	return {}
}

@(private = "file")
ensure_dir_exists :: proc(path: string, a: mem.Allocator) {
	cpath, err := strings.clone_to_cstring(path, a)
	if err != nil { return }
	defer delete(cpath, a)
	_ = p.mkdir(cpath, {.IRUSR, .IWUSR, .IXUSR})
}

@(private = "file")
sync_remote_subdir :: proc(m: Remote_Machine, remote_dir, local_dir: string, stop: ^u32, a: mem.Allocator) {
	if stop != nil && sync.atomic_load(stop) != 0 { return }
	ensure_dir_exists(local_dir, a)
	ssh_cmd := fmt.aprintf(
		"ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new%s",
		fmt.aprintf(" -p %d", m.port, allocator = a) if m.port > 0 else "",
		allocator = a,
	)
	defer delete(ssh_cmd, a)
	src := fmt.aprintf("%s:%s/", m.host, remote_dir, allocator = a)
	defer delete(src, a)
	dst := fmt.aprintf("%s/", local_dir, allocator = a)
	defer delete(dst, a)

	argv := []string{
		"/usr/bin/rsync", "-az", "--timeout=8",
		"-e", ssh_cmd,
		"--include=*/", "--include=*.jsonl", "--exclude=*",
		src, dst,
	}
	dummy_shutdown := false
	dummy_mutex: sync.Mutex
	out, _, _ := run_cmd_bounded(argv, nil, 15_000, &dummy_shutdown, &dummy_mutex, a)
	if out != nil { delete(out, a) }
}

// Syncs all enabled remote machines into `<state_dir>/remote-cache/<id>/{claude,codex}`
// if REMOTE_SYNC_INTERVAL_SECS has elapsed since `last_sync_secs`.
sync_remote_machines_if_due :: proc(
	machines: []Remote_Machine,
	state_dir: string,
	last_sync_secs: ^i64,
	stop: ^u32,
	a: mem.Allocator,
) {
	if len(machines) == 0 || len(state_dir) == 0 { return }
	now := time.time_to_unix(time.now())
	if last_sync_secs^ != 0 && (now - last_sync_secs^) < REMOTE_SYNC_INTERVAL_SECS { return }
	last_sync_secs^ = now

	root := fmt.aprintf("%s/remote-cache", state_dir, allocator = a)
	defer delete(root, a)
	ensure_dir_exists(root, a)

	for m in machines {
		if stop != nil && sync.atomic_load(stop) != 0 { return }
		mdir := fmt.aprintf("%s/%s", root, m.id, allocator = a)
		ensure_dir_exists(mdir, a)
		cdir := fmt.aprintf("%s/claude", mdir, allocator = a)
		xdir := fmt.aprintf("%s/codex", mdir, allocator = a)
		sync_remote_subdir(m, m.claude_dir, cdir, stop, a)
		sync_remote_subdir(m, m.codex_dir, xdir, stop, a)
		delete(xdir, a)
		delete(cdir, a)
		delete(mdir, a)
	}
}
