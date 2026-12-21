#+build darwin
package main

// Native host side of the no-argument launch: Gekko dialogs for the
// onboarding callbacks, the Application Support location, and the opt-in
// test fixtures. Everything fixture-related is selected by build-time
// defines that are empty in production builds, so the production binary has
// no runtime knob: no environment variable, flag or file changes where Gauge
// stores its state or what its prompts answer.

import "core:fmt"
import "core:mem"
import "core:strings"
import p "core:sys/posix"
import dlg "gekko:dialogs"
import ob "../onboarding"

FIXTURE_DIR :: #config(GAUGE_FIXTURE_DIR, "")

// Gekko rejects messages above 4096 bytes. Stay below it and cut on a UTF-8
// boundary.
PAGE_BYTES :: 4000

Host_Dialogs :: struct {
	allocator: mem.Allocator,
	picked:    string, // owned: the last open_file result, freed at the next callback
}

host_release_pick :: proc(h: ^Host_Dialogs) {
	if h.picked != "" { delete(h.picked, h.allocator) }
	h.picked = ""
}

host_dialogs :: proc(h: ^Host_Dialogs) -> ob.Dialogs {
	return ob.Dialogs{ctx = h, choose = host_choose, open_file = host_open_file}
}

// Largest cut of s at or below limit that starts a UTF-8 sequence, preferring
// the last line break in the second half of the window.
page_cut :: proc(s: string, limit: int) -> int {
	if len(s) <= limit { return len(s) }
	cut := limit
	for cut > 0 && (s[cut] & 0xC0) == 0x80 { cut -= 1 }
	for i := cut - 1; i > cut / 2; i -= 1 {
		if s[i] == '\n' { return i + 1 }
	}
	return cut
}

host_choose :: proc(ctx: rawptr, title, body: string, options: []string) -> (int, bool) {
	h := (^Host_Dialogs)(ctx)
	host_release_pick(h)
	when FIXTURE_DIR != "" {
		return fixture_choose(h, title, body, options)
	} else {
		return native_choose(title, body, options)
	}
}

host_open_file :: proc(ctx: rawptr, title: string) -> (string, ob.Pick_Status) {
	h := (^Host_Dialogs)(ctx)
	host_release_pick(h)
	when FIXTURE_DIR != "" {
		return fixture_open(h, title)
	} else {
		path, res := dlg.open_file(title, "Choose", h.allocator)
		#partial switch res {
		case .Accepted:
			h.picked = path
			return path, .Picked
		case .Cancelled:
			return "", .Dismissed
		}
		return "", .Failed
	}
}

// Cancel is always the last option; the dialog reports it as Cancelled.
native_choose :: proc(title, body: string, options: []string) -> (int, bool) {
	rest := body
	page := 1
	for len(rest) > PAGE_BYTES {
		cut := page_cut(rest, PAGE_BYTES)
		if cut <= 0 { return 0, false }
		_, res := dlg.choose(fmt.tprintf("%s (page %d)", title, page), rest[:cut], {"Next", "Cancel"})
		#partial switch res {
		case .Accepted:
		case .Cancelled: return len(options) - 1, true
		case: return 0, false
		}
		rest = rest[cut:]
		page += 1
	}
	idx, res := dlg.choose(title, rest, options)
	#partial switch res {
	case .Accepted: return idx, true
	case .Cancelled: return len(options) - 1, true
	}
	return 0, false
}

// One-way message. Failure to show it is not an error of the caller.
host_notice :: proc(title, body: string) {
	log_fixture("notice", title)
	if FIXTURE_DIR == "" {
		_, _ = dlg.choose(title, body, {"OK", "Close"})
	}
}

host_env :: proc() -> ob.Env {
	when FIXTURE_DIR != "" {
		return ob.Env{app_support = proc(ctx: rawptr, a: mem.Allocator) -> (string, bool) {
			s, err := strings.clone(FIXTURE_DIR + "/support", a)
			return s, err == nil
		}}
	} else {
		return ob.system_env()
	}
}

// ---- fixture ------------------------------------------------------------------
// Test builds fix one directory at compile time. The harness rewrites its
// `script`, `actions` and `log` files between runs; the support root is its
// `support` child. Nothing here can be redirected at run time.

// Whole small file, "" when absent or unreadable. Fixture only, so the
// default allocator is used and never reported as a leak.
fixture_read :: proc(name: string) -> string {
	if FIXTURE_DIR == "" { return "" }
	path := strings.clone_to_cstring(fmt.tprintf("%s/%s", FIXTURE_DIR, name), context.temp_allocator)
	fd := p.open(path, {.NOFOLLOW, .CLOEXEC})
	if fd < 0 { return "" }
	defer p.close(fd)
	buf := make([]u8, 65536, context.allocator)
	n := p.read(fd, raw_data(buf), len(buf))
	if n <= 0 { return "" }
	return strings.trim_space(string(buf[:n]))
}

log_fixture :: proc(kind, text: string) {
	if FIXTURE_DIR == "" { return }
	path := strings.clone_to_cstring(fmt.tprintf("%s/log", FIXTURE_DIR), context.temp_allocator)
	fd := p.open(path, {.WRONLY, .CREAT, .APPEND, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 { return }
	defer p.close(fd)
	line := fmt.tprintf("%s %s\n", kind, text)
	_ = p.write(fd, raw_data(line), len(line))
}

g_script: []string
g_script_loaded: bool
g_script_pos: int

// Script grammar, one token per prompt, separated by '|':
//   c<N> choose option N      x choose the last option (Cancel)
//   f<path> pick a file       d dismiss the picker      e callback failure
// The cursor is process-wide so startup and Change Sources continue one
// script. An exhausted script fails closed.
fixture_next :: proc() -> (token: string, ok: bool) {
	if !g_script_loaded {
		g_script_loaded = true
		g_script = strings.split(fixture_read("script"), "|", context.allocator)
	}
	if g_script_pos >= len(g_script) { return "", false }
	token = g_script[g_script_pos]
	g_script_pos += 1
	return token, token != ""
}

fixture_choose :: proc(h: ^Host_Dialogs, title, body: string, options: []string) -> (int, bool) {
	_, _ = h, body
	tok, ok := fixture_next()
	log_fixture("choose", title)
	if !ok || tok == "e" { return 0, false }
	if tok == "x" { return len(options) - 1, true }
	if tok[0] != 'c' { return 0, false }
	n := 0
	for ch in tok[1:] {
		if ch < '0' || ch > '9' { return 0, false }
		n = n * 10 + int(ch - '0')
	}
	return n, true
}

fixture_open :: proc(h: ^Host_Dialogs, title: string) -> (string, ob.Pick_Status) {
	tok, ok := fixture_next()
	log_fixture("open", title)
	if !ok || tok == "e" { return "", .Failed }
	if tok == "d" { return "", .Dismissed }
	if tok[0] != 'f' { return "", .Failed }
	owned, err := strings.clone(tok[1:], h.allocator)
	if err != nil { return "", .Failed }
	h.picked = owned
	return owned, .Picked
}
