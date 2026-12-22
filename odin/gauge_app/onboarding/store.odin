package onboarding

// Single-writer persistence. Every operation is anchored to one verified
// private directory descriptor; the gauge.lock protocol of the app is reused
// unchanged (owner-only regular single-link file, nonblocking fcntl write
// lock) and a process-wide registry stops a second launch in the same
// process from opening another lock descriptor, because closing any
// descriptor of a file releases that process's fcntl locks on it.

import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import p "core:sys/posix"

foreign import libc "system:c"

@(default_calling_convention = "c")
foreign libc {
	// Fails with EEXIST instead of replacing: used for first publication.
	@(link_name = "linkat")
	link_at :: proc(fd1: c.int, path1: cstring, fd2: c.int, path2: cstring, flag: c.int) -> c.int ---
}

// Steps at which tests may inject a failure.
Step :: enum u8 { Create_Temp, Write, Sync_File, Publish, Sync_Dir, Unlink, Unlink_Temp }

// Injected environment: where Application Support lives and, for tests
// only, failure points. There is deliberately no flag or environment
// override of the location.
Env :: struct {
	ctx:         rawptr,
	app_support: proc(ctx: rawptr, a: mem.Allocator) -> (string, bool),
	fault:       proc(ctx: rawptr, step: Step) -> bool, // true makes the step fail
}

Session :: struct {
	dir_fd:    p.FD,
	lock_fd:   p.FD,
	state_dir: string, // owned
	anchor:    Anchor,
	snap:      Snapshot, // last state this session read or wrote
	env:       Env,
	allocator: mem.Allocator,
	claim:     Identity,
}

Snapshot :: struct {
	present: bool,
	id:      Identity,
	data:    []u8, // owned
}

snapshot_free :: proc(s: ^Snapshot, a: mem.Allocator) {
	if s.data != nil { delete(s.data, a) }
	s^ = {}
}

snapshot_equal :: proc(x, y: Snapshot) -> bool {
	if x.present != y.present { return false }
	if !x.present { return true }
	return x.id == y.id && len(x.data) == len(y.data) && mem.compare(x.data, y.data) == 0
}

// ---- same-process lease guard -----------------------------------------------------

@(private)
registry_mutex: sync.Mutex
@(private)
registry: [64]Identity
@(private)
registry_used: [64]bool
@(private)
temp_counter: u32

@(private)
registry_claim :: proc(id: Identity) -> bool {
	sync.mutex_lock(&registry_mutex)
	defer sync.mutex_unlock(&registry_mutex)
	free_slot := -1
	for i in 0 ..< len(registry) {
		if registry_used[i] {
			if registry[i] == id { return false }
		} else if free_slot < 0 {
			free_slot = i
		}
	}
	if free_slot < 0 { return false }
	registry[free_slot] = id
	registry_used[free_slot] = true
	return true
}

@(private)
registry_release :: proc(id: Identity) {
	sync.mutex_lock(&registry_mutex)
	defer sync.mutex_unlock(&registry_mutex)
	for i in 0 ..< len(registry) {
		if registry_used[i] && registry[i] == id { registry_used[i] = false }
	}
}

// ---- open ------------------------------------------------------------------------------

Open_Status :: enum u8 { Ok, Busy, IO, Allocation }

@(private)
group_other :: proc() -> p.mode_t {
	return p.mode_t{.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
}

// Open the state directory without following any symlink component. A
// directory this call creates becomes 0700; a pre-existing one must already
// be owned by the user, private and writable.
@(private)
open_state_dir :: proc(path: string) -> (fd: p.FD, ok: bool) {
	if len(path) < 2 || path[0] != '/' { return -1, false }
	cur := p.open("/", {.DIRECTORY, .CLOEXEC})
	if cur < 0 { return -1, false }
	rest := path[1:]
	created := false
	for len(rest) > 0 {
		comp: string
		last := false
		if i := strings.index_byte(rest, '/'); i >= 0 {
			comp = rest[:i]
			rest = rest[i + 1:]
		} else {
			comp = rest
			rest = ""
			last = true
		}
		name_buf: [256]u8
		name, nok := name_cstring(name_buf[:], comp)
		if !nok || len(comp) == 0 {
			_ = p.close(cur)
			return -1, false
		}
		next := p.openat(cur, name, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
		if next < 0 && p.get_errno() == .ENOENT {
			// Created private from the start: no window with looser modes.
			mode := p.mode_t{.IRUSR, .IWUSR, .IXUSR}
			if !last { mode += p.mode_t{.IRGRP, .IXGRP, .IROTH, .IXOTH} }
			if p.mkdirat(cur, name, mode) == .OK {
				if last { created = true }
			} else if p.get_errno() != .EEXIST {
				_ = p.close(cur)
				return -1, false
			}
			next = p.openat(cur, name, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
		}
		_ = p.close(cur)
		if next < 0 { return -1, false }
		cur = next
	}
	st: p.stat_t
	if p.fstat(cur, &st) != .OK || !p.S_ISDIR(st.st_mode) || u32(st.st_uid) != u32(p.geteuid()) {
		_ = p.close(cur)
		return -1, false
	}
	if created {
		if p.fchmod(cur, p.mode_t{.IRUSR, .IWUSR, .IXUSR}) != .OK {
			_ = p.close(cur)
			return -1, false
		}
	} else if st.st_mode & group_other() != {} || .IWUSR not_in st.st_mode {
		_ = p.close(cur)
		return -1, false
	}
	return cur, true
}

// Acquire the writer lease. Busy means another launch holds it (possibly
// this very process) and nothing was created or modified beyond the empty
// private directory and lock file.
open_session :: proc(state_dir: string, env: Env, a: mem.Allocator) -> (sess: ^Session, st: Open_Status) {
	dir_fd, dok := open_state_dir(state_dir)
	if !dok { return nil, .IO }
	dst: p.stat_t
	if p.fstat(dir_fd, &dst) != .OK {
		_ = p.close(dir_fd)
		return nil, .IO
	}
	claim := stat_identity(dst)
	if !registry_claim(claim) {
		_ = p.close(dir_fd)
		return nil, .Busy
	}
	lock_fd: p.FD = -1
	done := false
	defer if !done {
		if lock_fd >= 0 { _ = p.close(lock_fd) }
		_ = p.close(dir_fd)
		registry_release(claim)
	}
	lock_fd = p.openat(dir_fd, LOCK_FILE, {.RDWR, .CREAT, .NOFOLLOW, .CLOEXEC}, p.mode_t{.IRUSR, .IWUSR})
	if lock_fd < 0 { return nil, .IO }
	lst: p.stat_t
	if p.fstat(lock_fd, &lst) != .OK || !p.S_ISREG(lst.st_mode) ||
	   u32(lst.st_uid) != u32(p.geteuid()) || u32(lst.st_nlink) != 1 {
		return nil, .IO
	}
	if lst.st_mode & group_other() != {} {
		if p.fchmod(lock_fd, p.mode_t{.IRUSR, .IWUSR}) != .OK { return nil, .IO }
	}
	var: p.flock
	var.l_type = .WRLCK
	var.l_whence = 0
	if p.fcntl(lock_fd, .SETLK, &var) != 0 {
		e := p.get_errno()
		if e == .EAGAIN || e == .EACCES { return nil, .Busy }
		return nil, .IO
	}
	s, serr := new(Session, a)
	if serr != nil { return nil, .Allocation }
	dir_copy, cerr := strings.clone(state_dir, a)
	if cerr != nil {
		free(s, a)
		return nil, .Allocation
	}
	s^ = Session{
		dir_fd    = dir_fd,
		lock_fd   = lock_fd,
		state_dir = dir_copy,
		anchor    = Anchor{state = claim, lock = stat_identity(lst)},
		env       = env,
		allocator = a,
		claim     = claim,
	}
	done = true
	return s, .Ok
}

// Releases the lease last: the host must stop its worker first.
session_close :: proc(s: ^Session) {
	if s == nil { return }
	a := s.allocator
	_ = p.close(s.lock_fd)
	_ = p.close(s.dir_fd)
	registry_release(s.claim)
	snapshot_free(&s.snap, a)
	delete(s.state_dir, a)
	free(s, a)
}

// ---- read ------------------------------------------------------------------------------

Read_Status :: enum u8 {
	Ok, // present or definitely absent
	Unsafe, // symlink, special file, foreign owner, extra link, loose mode, oversize
	IO,
	Allocation,
}

read_snapshot :: proc(dir: p.FD, a: mem.Allocator) -> (s: Snapshot, st: Read_Status) {
	fd := p.openat(dir, STATE_FILE, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 {
		e := p.get_errno()
		if e == .ENOENT { return {}, .Ok }
		if e == .ELOOP { return {}, .Unsafe }
		return {}, .IO
	}
	defer p.close(fd)
	info: p.stat_t
	if p.fstat(fd, &info) != .OK { return {}, .IO }
	if !p.S_ISREG(info.st_mode) || u32(info.st_uid) != u32(p.geteuid()) || u32(info.st_nlink) != 1 ||
	   info.st_mode & group_other() != {} || info.st_size < 0 || int(info.st_size) > MAX_RECORD_BYTES {
		return {}, .Unsafe
	}
	buf, err := make([]u8, int(info.st_size), a)
	if err != nil { return {}, .Allocation }
	n := 0
	for n < len(buf) {
		remaining: int = len(buf) - n
		count := p.read(fd, raw_data(buf[n:]), uint(remaining))
		if count <= 0 {
			delete(buf, a)
			return {}, .IO
		}
		n += int(count)
	}
	return Snapshot{present = true, id = stat_identity(info), data = buf}, .Ok
}

// ---- publish -----------------------------------------------------------------------------

Publish_Status :: enum u8 {
	Committed,
	Uncertain, // renamed but the directory sync failed: durability unknown
	Stale, // the store no longer matches what this session read
	IO,
}

@(private)
faulted :: proc(s: ^Session, step: Step) -> bool {
	return s.env.fault != nil && s.env.fault(s.env.ctx, step)
}

// Atomically publish data when the store still equals the session's
// snapshot. The rename (or no-replace link for the first selection) is the
// commit point; every earlier failure leaves the prior bytes untouched and
// removes only the temporary this call created.
publish :: proc(s: ^Session, data: []u8) -> Publish_Status {
	cur, rs := read_snapshot(s.dir_fd, s.allocator)
	defer snapshot_free(&cur, s.allocator)
	if rs != .Ok { return .IO }
	if !snapshot_equal(cur, s.snap) { return .Stale }

	name: [96]u8
	temp: cstring
	fd: p.FD = -1
	if faulted(s, .Create_Temp) { return .IO }
	for _ in 0 ..< 8 {
		counter := sync.atomic_add(&temp_counter, 1) + 1
		name = {}
		_ = fmt.bprintf(name[:95], ".%s.%d.%d", STATE_FILE, p.getpid(), counter)
		temp = cstring(raw_data(name[:]))
		fd = p.openat(s.dir_fd, temp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, p.mode_t{.IRUSR, .IWUSR})
		if fd >= 0 { break }
		if p.get_errno() != .EEXIST { return .IO }
	}
	if fd < 0 { return .IO }
	committed := false
	defer if !committed { _ = p.unlinkat(s.dir_fd, temp, {}) }

	written := 0
	for written < len(data) {
		if faulted(s, .Write) {
			_ = p.close(fd)
			return .IO
		}
		remaining: int = len(data) - written
		n := p.write(fd, raw_data(data[written:]), uint(remaining))
		if n <= 0 {
			_ = p.close(fd)
			return .IO
		}
		written += int(n)
	}
	if faulted(s, .Sync_File) || p.fsync(fd) != .OK {
		_ = p.close(fd)
		return .IO
	}
	if p.close(fd) != .OK { return .IO }

	if faulted(s, .Publish) { return .IO }
	if !cur.present {
		if link_at(c.int(s.dir_fd), temp, c.int(s.dir_fd), STATE_FILE, 0) != 0 {
			if p.get_errno() == .EEXIST { return .Stale }
			return .IO
		}
		// The temporary name is now just a second name: remove it. A record
		// left with two links is rejected by read_snapshot, so when the
		// removal keeps failing the new name is withdrawn again and the
		// publication reports failure instead of abandoning st_nlink == 2.
		unlinked := false
		for _ in 0 ..< 3 {
			if faulted(s, .Unlink_Temp) { continue }
			if p.unlinkat(s.dir_fd, temp, {}) == .OK || p.get_errno() == .ENOENT {
				unlinked = true
				break
			}
		}
		if !unlinked {
			_ = p.unlinkat(s.dir_fd, STATE_FILE, {})
			return .IO
		}
	} else {
		if p.renameat(s.dir_fd, temp, s.dir_fd, STATE_FILE) != .OK { return .IO }
	}
	committed = true

	fresh, frs := read_snapshot(s.dir_fd, s.allocator)
	if frs == .Ok {
		snapshot_free(&s.snap, s.allocator)
		s.snap = fresh
	}
	if faulted(s, .Sync_Dir) || p.fsync(s.dir_fd) != .OK { return .Uncertain }
	if frs != .Ok || len(fresh.data) != len(data) || mem.compare(fresh.data, data) != 0 { return .Uncertain }
	return .Committed
}

// Remove a recognized owned record when the store still equals the
// session's snapshot. Used by the visible Reset command.
remove_state :: proc(s: ^Session) -> Publish_Status {
	cur, rs := read_snapshot(s.dir_fd, s.allocator)
	defer snapshot_free(&cur, s.allocator)
	if rs != .Ok { return .IO }
	if !snapshot_equal(cur, s.snap) { return .Stale }
	if !cur.present { return .Committed }
	if !has_header(cur.data) { return .IO }
	if faulted(s, .Unlink) { return .IO }
	if p.unlinkat(s.dir_fd, STATE_FILE, {}) != .OK { return .IO }
	snapshot_free(&s.snap, s.allocator)
	if faulted(s, .Sync_Dir) || p.fsync(s.dir_fd) != .OK { return .Uncertain }
	return .Committed
}
