package onboarding

// Selection validation. Only selected paths are inspected, only for
// metadata, and never by following a symlink. A selected file is never
// opened: closing any descriptor of gauge.lock would drop the process-wide
// fcntl lock, so candidates are examined with fstatat on an anchored parent.

import "core:mem"
import "core:strings"
import p "core:sys/posix"
import gauge ".."

Identity :: struct {
	dev: u64,
	ino: u64,
}

// Identities that selected files must never alias.
Anchor :: struct {
	state: Identity, // the private state directory
	lock:  Identity, // gauge.lock
}

File_Error :: enum u8 {
	None,
	Syntax, // not canonical, relative, traversal, bad UTF-8, too long
	Missing,
	Unsafe, // symlink component, special file, not a regular file
	Excluded, // inside the state directory or aliasing a managed file
	Duplicate, // repeated path, file identity or conversation
	Conversation, // Antigravity path without a verifiable conversation id
	Count,
	IO,
	Allocation,
}

stat_identity :: proc(st: p.stat_t) -> Identity {
	return Identity{dev = u64(st.st_dev), ino = u64(st.st_ino)}
}

// Copy a path component into a caller-owned stack buffer as a C string, so
// repeated checks never grow context.temp_allocator. False when it cannot fit
// (longer than NAME_MAX).
name_cstring :: proc(buf: []u8, s: string) -> (cstring, bool) {
	if len(s) >= len(buf) { return nil, false }
	copy(buf, s)
	buf[len(s)] = 0
	return cstring(raw_data(buf)), true
}

// Walk the canonical absolute path component by component. Directories are
// opened with NOFOLLOW; the final component is examined with fstatat and
// AT_SYMLINK_NOFOLLOW and is not opened.
check_regular_file :: proc(path: string, anchor: ^Anchor) -> (id: Identity, err: File_Error) {
	cur := p.open("/", {.DIRECTORY, .CLOEXEC})
	if cur < 0 { return {}, .IO }
	rest := path[1:]
	for {
		comp: string
		last := false
		if i := strings.index_byte(rest, '/'); i >= 0 {
			comp = rest[:i]
			rest = rest[i + 1:]
		} else {
			comp = rest
			last = true
		}
		if len(comp) == 0 {
			_ = p.close(cur)
			return {}, .Syntax
		}
		name_buf: [256]u8
		name, nok := name_cstring(name_buf[:], comp)
		if !nok {
			_ = p.close(cur)
			return {}, .Syntax
		}
		if last {
			st: p.stat_t
			rc := p.fstatat(cur, name, &st, {.SYMLINK_NOFOLLOW})
			e := p.get_errno()
			_ = p.close(cur)
			if rc != .OK {
				if e == .ENOENT { return {}, .Missing }
				return {}, .Unsafe
			}
			if !p.S_ISREG(st.st_mode) { return {}, .Unsafe }
			return stat_identity(st), .None
		}
		fd := p.openat(cur, name, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
		e := p.get_errno()
		_ = p.close(cur)
		if fd < 0 {
			if e == .ENOENT { return {}, .Missing }
			return {}, .Unsafe
		}
		st: p.stat_t
		if p.fstat(fd, &st) != .OK {
			_ = p.close(fd)
			return {}, .IO
		}
		if stat_identity(st) == anchor.state {
			_ = p.close(fd)
			return {}, .Excluded
		}
		cur = fd
	}
}

// brain/<uuid>/.system_generated/logs/transcript.jsonl (or transcript_full.jsonl)
// Returns the lowercase hyphenated UUID, owned by a.
conversation_of :: proc(path: string, a: mem.Allocator) -> (id: string, ok: bool) {
	parts: [5]string
	rest := path
	for i := 4; i >= 0; i -= 1 {
		j := strings.last_index_byte(rest, '/')
		if j < 0 { return "", false }
		parts[i] = rest[j + 1:]
		rest = rest[:j]
	}
	if parts[0] != "brain" || parts[2] != ".system_generated" || parts[3] != "logs" { return "", false }
	if parts[4] != "transcript.jsonl" && parts[4] != "transcript_full.jsonl" { return "", false }
	u := parts[1]
	if len(u) != 36 { return "", false }
	for i in 0 ..< 36 {
		c := u[i]
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if c != '-' { return "", false }
		} else if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return "", false
		}
	}
	lowered, err := strings.to_lower(u, a)
	if err != nil { return "", false }
	return lowered, true
}

// Validate a whole selection: counts, canonical paths, uniqueness by path,
// device/inode and conversation, regular files without symlink components,
// and exclusion of the state directory and gauge.lock.
validate_selection :: proc(sel: Selection, anchor: ^Anchor, a: mem.Allocator) -> File_Error {
	n := len(sel.entries)
	if n < 1 || n > gauge.MAX_FILES { return .Count }
	ids: [gauge.MAX_FILES + 1]Identity
	convs: [gauge.MAX_FILES]string
	defer for c in convs {
		if c != "" { delete(c, a) }
	}
	total := 0

	check_one :: proc(path: string, anchor: ^Anchor, ids: []Identity, used: int, a: mem.Allocator) -> (Identity, File_Error) {
		switch path_canonical(path, a) {
		case .Ok:
		case .Syntax: return {}, .Syntax
		case .Allocation: return {}, .Allocation
		}
		id, err := check_regular_file(path, anchor)
		if err != .None { return {}, err }
		if id == anchor.lock || id == anchor.state { return {}, .Excluded }
		for k in 0 ..< used {
			if ids[k] == id { return {}, .Duplicate }
		}
		return id, .None
	}

	for e, i in sel.entries {
		if !provider_valid(e.provider) { return .Syntax }
		for j in 0 ..< i {
			if sel.entries[j].path == e.path { return .Duplicate }
		}
		id, err := check_one(e.path, anchor, ids[:], i, a)
		if err != .None { return err }
		ids[i] = id
		total = i + 1
		if e.provider == .Antigravity {
			conv, ok := conversation_of(e.path, a)
			if !ok { return .Conversation }
			for k in 0 ..< i {
				if convs[k] == conv {
					delete(conv, a)
					return .Duplicate
				}
			}
			convs[i] = conv
		}
	}
	if sel.limits != "" {
		for e in sel.entries {
			if e.path == sel.limits { return .Duplicate }
		}
		_, err := check_one(sel.limits, anchor, ids[:], total, a)
		if err != .None { return err }
	}
	return .None
}
