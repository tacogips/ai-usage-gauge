#+build darwin
package main

// Bounded subprocess, PTY execution, and CLI executable discovery for live rate-limit fetchers.

import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"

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

// ---- Bounded subprocess & PTY execution ------------------------------------

COMMAND_PATHS_FILE :: "command-paths-v1"

// Lookup an optional user-configured CLI binary path override in
// `<state_dir>/command-paths-v1` (JSON object mapping binary name -> absolute path).
@(private = "package")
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

@(private = "package")
find_executable_with_override :: proc(state_dir, name: string, a: mem.Allocator) -> (string, bool) {
	if custom, ok := lookup_custom_cli_path(state_dir, name, a); ok {
		return custom, true
	}
	return find_executable(name, a)
}

@(private = "package")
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

@(private = "package")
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
@(private = "package")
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
	out, alloc_err := make([]u8, len(buf), a)
	if alloc_err != nil {
		delete(buf)
		return nil, {end = .Not_Started, code = -1}
	}
	copy(out, buf[:])
	delete(buf)
	return out, {end = .Exited, code = code}
}

@(private = "package")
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

