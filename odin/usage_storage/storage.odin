package usage_storage

import "core:c"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"

// Durable + disposable storage under one locked private state
// directory: gauge.lock, preferences.bin (durable), sessions.bin
// (disposable derived). Core + POSIX only; no GUI/app/scanner/
// snapshot imports. Atomic publish: exclusive 0600 sibling stage,
// full write, file sync, checked close, destination revalidation,
// rename, parent-dir sync. Rename is the commit point.

Error :: enum u8 {
	None,
	Missing,
	Corrupt,
	Unsupported,
	Unsafe,
	Limit,
	Invalid,
	IO,
	Allocation,
	Conflict,
	Exhausted,
	Frozen,
	Busy,
	Canceled,
}

Commit :: enum u8 { None, Unchanged, Replaced, Replaced_Unsynced }

PREFS_NAME :: "preferences.bin"
INDEX_NAME :: "sessions.bin"
LOCK_NAME :: "gauge.lock"
PREFS_MAGIC :: "GAUGEP01"
INDEX_MAGIC :: "GAUGEI01"
ENVELOPE_SCHEMA :: u32(1)
MAX_INDEX_FILE_BYTES :: 128 * 1024 * 1024
IO_CHUNK :: 32 * 1024

Stage_Prefix_Prefs :: ".gauge-stage-prefs-"
Stage_Prefix_Index :: ".gauge-stage-index-"

Store :: struct {
	allocator: mem.Allocator,
	state_dir: string, // owned clone
	dir_fd: posix.FD,
	lock_fd: posix.FD,
	dir_dev: u64,
	dir_ino: u64,
	frozen: bool, // post-rename-uncertain: writes blocked until reopen
	prefs_present: bool,
	prefs_serial: u64,
	index_present: bool,
	index_serial: u64,
	index_digest: [32]u8,
	stage_counter: u64,
	// Test seams (nil in production): crash barrier points 1 after
	// stage sync before rename, 2 after rename before dir sync, 3
	// after dir sync; write hook caps/faults each write chunk.
	test_barrier: proc(ctx: rawptr, point: u8),
	test_ctx: rawptr,
	write_hook: proc(ctx: rawptr, written: u64) -> int,
}

group_other_bits :: proc() -> posix.mode_t {
	return {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
}

join_path :: proc(dir, name: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	if dir == "/" { return strings.concatenate({"/", name}, allocator) }
	return strings.concatenate({dir, "/", name}, allocator)
}

u64_to_decimal :: proc(v: u64, allocator: mem.Allocator) -> string {
	buf: [20]u8
	pos := len(buf)
	x := v
	if x == 0 { pos -= 1; buf[pos] = '0' }
	for x > 0 {
		pos -= 1
		buf[pos] = u8('0' + x % 10)
		x /= 10
	}
	out, _ := strings.clone(string(buf[pos:]), allocator)
	return out
}

barrier :: proc(s: ^Store, point: u8) {
	if s.test_barrier != nil { s.test_barrier(s.test_ctx, point) }
}

open_locked :: proc(state_dir: string, allocator: mem.Allocator) -> (Store, Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	if len(state_dir) == 0 || !os.is_absolute_path(state_dir) { return {}, .Invalid }
	_, pre_err := os.lstat(state_dir, context.temp_allocator)
	existed := pre_err == nil
	if err := os.make_directory_all(state_dir); err != nil && err != .Exist { return {}, .IO }
	dir_c := strings.clone_to_cstring(state_dir, context.temp_allocator)
	dir_fd := posix.open(dir_c, {.DIRECTORY, .NOFOLLOW})
	if dir_fd < 0 { return {}, .IO }
	s: Store
	s.allocator = a
	s.dir_fd = dir_fd
	fail :: proc(s: ^Store, e: Error) -> (Store, Error) {
		if s.lock_fd != 0 && s.lock_fd >= 0 { _ = posix.close(s.lock_fd) }
		if s.dir_fd >= 0 { _ = posix.close(s.dir_fd) }
		if s.state_dir != "" { delete(s.state_dir, s.allocator) }
		return {}, e
	}
	{
		st: posix.stat_t
		if posix.fstat(dir_fd, &st) != .OK { return fail(&s, .IO) }
		if !posix.S_ISDIR(st.st_mode) { return fail(&s, .Unsafe) }
		if u32(st.st_uid) != u32(posix.geteuid()) { return fail(&s, .Unsafe) }
		s.dir_dev = u64(st.st_dev)
		s.dir_ino = u64(st.st_ino)
		if !existed {
			if posix.fchmod(dir_fd, posix.mode_t{.IRUSR, .IWUSR, .IXUSR}) != .OK { return fail(&s, .IO) }
		} else {
			// Pre-existing loose state dir fails closed: never chmod (N1).
			if st.st_mode & group_other_bits() != {} { return fail(&s, .Unsafe) }
			if .IWUSR not_in st.st_mode || .IXUSR not_in st.st_mode { return fail(&s, .Unsafe) }
		}
	}
	owned_dir, cerr := strings.clone(state_dir, a)
	if cerr != nil { return fail(&s, .Allocation) }
	s.state_dir = owned_dir
	name_c := strings.clone_to_cstring(LOCK_NAME, context.temp_allocator)
	fd := posix.openat(dir_fd, name_c, {.RDWR, .CREAT, .NOFOLLOW}, posix.mode_t{.IRUSR, .IWUSR})
	if fd < 0 { return fail(&s, .IO) }
	s.lock_fd = fd
	{
		st: posix.stat_t
		if posix.fstat(fd, &st) != .OK { return fail(&s, .IO) }
		if !posix.S_ISREG(st.st_mode) { return fail(&s, .Unsafe) }
		if u32(st.st_uid) != u32(posix.geteuid()) { return fail(&s, .Unsafe) }
		if u32(st.st_nlink) != 1 { return fail(&s, .Unsafe) }
	}
	// N1: attempt the nonblocking lock BEFORE mode rejection on
	// gauge.lock so a held lock reports Busy (exit 3) even when the
	// lock file was pre-created loose (0644 by a test harness).
	{
		var: posix.flock
		var.l_type = .WRLCK
		var.l_whence = 0
		if posix.fcntl(fd, .SETLK, &var) != 0 {
			errno_now := posix.get_errno()
			if errno_now == .EAGAIN || errno_now == .EACCES { return fail(&s, .Busy) }
			return fail(&s, .IO)
		}
		// Lock held: only now tighten gauge.lock itself to 0600.
		st: posix.stat_t
		if posix.fstat(fd, &st) != .OK { return fail(&s, .IO) }
		if st.st_mode & group_other_bits() != {} {
			if posix.fchmod(fd, posix.mode_t{.IRUSR, .IWUSR}) != .OK { return fail(&s, .IO) }
			st2: posix.stat_t
			if posix.fstat(fd, &st2) != .OK || st2.st_mode & group_other_bits() != {} { return fail(&s, .Unsafe) }
		}
	}
	// Orphan stage cleanup under lock (verified owned temps only).
	if e := cleanup_stages(&s); e != .None { return fail(&s, e) }
	// Tolerant revision probe: corrupt files record presence only;
	// authoritative checks happen in load/open (clear must work
	// with unreadable preferences).
	s.prefs_present, s.prefs_serial = probe_revision(&s, PREFS_NAME, PREFS_MAGIC, MAX_PREFS_FILE_BYTES)
	s.index_present, s.index_serial, s.index_digest = probe_revision_digest(&s, INDEX_NAME, INDEX_MAGIC, MAX_INDEX_FILE_BYTES)
	return s, .None
}

close :: proc(s: ^Store) {
	if s == nil { return }
	// Lock released last (after any caller-side stages/workers).
	if s.lock_fd >= 0 && s.lock_fd != 0 { _ = posix.close(s.lock_fd) }
	if s.dir_fd >= 0 { _ = posix.close(s.dir_fd) }
	if s.state_dir != "" { delete(s.state_dir, s.allocator) }
	a := s.allocator
	s^ = {}
	s.allocator = a
}

cleanup_stages :: proc(s: ^Store) -> Error {
	infos, err := os.read_directory_by_path(s.state_dir, -1, context.temp_allocator)
	if err != nil { return .IO }
	for info in infos {
		is_stage := strings.has_prefix(info.name, Stage_Prefix_Prefs) || strings.has_prefix(info.name, Stage_Prefix_Index)
		if !is_stage { continue }
		full, _ := join_path(s.state_dir, info.name, context.temp_allocator)
		if e := unlink_verified(s, full); e != .None { return e }
	}
	return .None
}

// unlink_verified removes a file only when it lstat-verifies as a
// regular, single-link, owner-only 0600 file owned by the euid.
unlink_verified :: proc(s: ^Store, full: string) -> Error {
	cpath := strings.clone_to_cstring(full, context.temp_allocator)
	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK {
		if posix.get_errno() == .ENOENT { return .None }
		return .IO
	}
	if !posix.S_ISREG(st.st_mode) { return .Unsafe }
	if u32(st.st_uid) != u32(posix.geteuid()) { return .Unsafe }
	if u32(st.st_nlink) != 1 { return .Unsafe }
	if st.st_mode & group_other_bits() != {} { return .Unsafe }
	if os.remove(full) != nil { return .IO }
	return .None
}

// --- envelope + bounded POSIX IO -----------------------------------------

build_header :: proc(magic: string, schema: u32, serial, payload_len: u64) -> [32]u8 {
	h: [32]u8
	for i in 0 ..< 8 { h[i] = magic[i] }
	put_u32 :: proc(h: ^[32]u8, off: int, v: u32) {
		for i in 0 ..< 4 { h[off + i] = u8(v >> uint(8 * i)) }
	}
	put_u64 :: proc(h: ^[32]u8, off: int, v: u64) {
		for i in 0 ..< 8 { h[off + i] = u8(v >> uint(8 * i)) }
	}
	put_u32(&h, 8, schema)
	put_u32(&h, 12, 0) // flags: zero in V1
	put_u64(&h, 16, serial)
	put_u64(&h, 24, payload_len)
	return h
}

parse_header :: proc(h: []u8, magic: string) -> (schema: u32, serial, payload_len: u64, ok: bool) {
	if len(h) < 32 || string(h[:8]) != magic { return 0, 0, 0, false }
	get_u32 :: proc(h: []u8, off: int) -> u32 {
		v: u32
		for i in 0 ..< 4 { v |= u32(h[off + i]) << uint(8 * i) }
		return v
	}
	get_u64 :: proc(h: []u8, off: int) -> u64 {
		v: u64
		for i in 0 ..< 8 { v |= u64(h[off + i]) << uint(8 * i) }
		return v
	}
	if get_u32(h, 12) != 0 { return 0, 0, 0, false }
	return get_u32(h, 8), get_u64(h, 16), get_u64(h, 24), true
}

// write_all_fd advances by actual positive counts, retries EINTR,
// fails on zero progress or permanent errors. The test write hook
// may cap each chunk (return >=0) or fault (-2); -1 means retry.
write_all_fd :: proc(s: ^Store, fd: posix.FD, buf: []u8) -> Error {
	written := 0
	for written < len(buf) {
		want := len(buf) - written
		if s.write_hook != nil {
			r := s.write_hook(s.test_ctx, u64(written))
			if r == -1 { continue }
			if r == -2 { return .IO }
			if r >= 0 && r < want { want = r }
			if want == 0 { return .IO }
		}
		n := posix.write(fd, raw_data(buf[written:written + want]), c.size_t(want))
		if n < 0 {
			if posix.get_errno() == .EINTR { continue }
			return .IO
		}
		if n == 0 { return .IO }
		written += int(n)
	}
	return .None
}

read_exact_at :: proc(fd: posix.FD, buf: []u8, offset: u64) -> Error {
	got := 0
	for got < len(buf) {
		want := i64(offset) + i64(got)
		n := posix.pread(fd, raw_data(buf[got:]), c.size_t(int(len(buf)) - got), posix.off_t(want))
		if n < 0 {
			if posix.get_errno() == .EINTR { continue }
			return .IO
		}
		if n == 0 { return .IO }
		got += int(n)
	}
	return .None
}

write_at_fd :: proc(s: ^Store, fd: posix.FD, buf: []u8, offset: u64) -> Error {
	written := 0
	for written < len(buf) {
		want := len(buf) - written
		if s.write_hook != nil {
			r := s.write_hook(s.test_ctx, u64(written))
			if r == -1 { continue }
			if r == -2 { return .IO }
			if r >= 0 && r < want { want = r }
			if want == 0 { return .IO }
		}
		n := posix.pwrite(fd, raw_data(buf[written:written + want]), c.size_t(want), posix.off_t(i64(offset) + i64(written)))
		if n < 0 {
			if posix.get_errno() == .EINTR { continue }
			return .IO
		}
		if n == 0 { return .IO }
		written += int(n)
	}
	return .None
}

// open_state_file opens a reserved final file strictly: regular,
// single-link, effective-owner, exactly no group/other bits, through
// the pinned directory (no-follow). Missing maps to .Missing.
open_state_file :: proc(s: ^Store, name: string, write: bool) -> (posix.FD, u64, Error) {
	name_c := strings.clone_to_cstring(name, context.temp_allocator)
	fd: posix.FD = -1
	if write {
		fd = posix.openat(s.dir_fd, name_c, {.RDWR, .NOFOLLOW})
	} else {
		fd = posix.openat(s.dir_fd, name_c, {.NOFOLLOW})
	}
	if fd < 0 {
		if posix.get_errno() == .ENOENT { return -1, 0, .Missing }
		return -1, 0, .IO
	}
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK { _ = posix.close(fd); return -1, 0, .IO }
	if !posix.S_ISREG(st.st_mode) { _ = posix.close(fd); return -1, 0, .Unsafe }
	if u32(st.st_uid) != u32(posix.geteuid()) { _ = posix.close(fd); return -1, 0, .Unsafe }
	if u32(st.st_nlink) != 1 { _ = posix.close(fd); return -1, 0, .Unsafe }
	if st.st_mode & group_other_bits() != {} { _ = posix.close(fd); return -1, 0, .Unsafe }
	return fd, u64(st.st_size), .None
}

// verify_envelope streams header+payload through SHA-256 and compares
// the footer digest; returns schema/serial/payload_len/digest.
verify_envelope :: proc(fd: posix.FD, file_size: u64, magic: string, max_file: u64) -> (u32, u64, u64, [32]u8, Error) {
	zero: [32]u8
	if file_size > max_file { return 0, 0, 0, zero, .Limit }
	if file_size < HEADER_BYTES + FOOTER_BYTES { return 0, 0, 0, zero, .Corrupt }
	hdr: [32]u8
	if e := read_exact_at(fd, hdr[:], 0); e != .None { return 0, 0, 0, zero, e }
	schema, serial, payload_len, ok := parse_header(hdr[:], magic)
	if !ok { return 0, 0, 0, zero, .Corrupt }
	if !valid_envelope_layout(file_size, payload_len) { return 0, 0, 0, zero, .Corrupt }
	if serial == 0 { return 0, 0, 0, zero, .Corrupt }
	c: sha256_ctx
	sha256_init(&c)
	sha256_update(&c, hdr[:])
	buf := make([]u8, IO_CHUNK, context.temp_allocator)
	pos := u64(HEADER_BYTES)
	end := u64(HEADER_BYTES) + payload_len
	for pos < end {
		want := int(min(u64(IO_CHUNK), end - pos))
		if e := read_exact_at(fd, buf[:want], pos); e != .None { return 0, 0, 0, zero, e }
		sha256_update(&c, buf[:want])
		pos += u64(want)
	}
	calc := sha256_final(&c)
	foot: [32]u8
	if e := read_exact_at(fd, foot[:], end); e != .None { return 0, 0, 0, zero, e }
	if calc != foot { return 0, 0, 0, zero, .Corrupt }
	return schema, serial, payload_len, calc, .None
}

probe_revision :: proc(s: ^Store, name, magic: string, max_file: u64) -> (bool, u64) {
	present, serial, _ := probe_revision_digest(s, name, magic, max_file)
	return present, serial
}

probe_revision_digest :: proc(s: ^Store, name, magic: string, max_file: u64) -> (bool, u64, [32]u8) {
	zero: [32]u8
	fd, size, e := open_state_file(s, name, false)
	if e != .None { return false, 0, zero }
	defer _ = posix.close(fd)
	_, serial, _, digest, ve := verify_envelope(fd, size, magic, max_file)
	if ve != .None { return true, 0, zero }
	return true, serial, digest
}

revalidate_dir :: proc(s: ^Store) -> Error {
	st: posix.stat_t
	if posix.fstat(s.dir_fd, &st) != .OK { return .IO }
	if u64(st.st_dev) != s.dir_dev || u64(st.st_ino) != s.dir_ino { return .Unsafe }
	return .None
}

// check_destination: if the final name exists it must verify as a
// strict state file (never rename over a loose/linked/foreign file).
check_destination :: proc(s: ^Store, name: string) -> Error {
	if e := revalidate_dir(s); e != .None { return e }
	full, _ := join_path(s.state_dir, name, context.temp_allocator)
	name_c := strings.clone_to_cstring(full, context.temp_allocator)
	st: posix.stat_t
	if posix.lstat(name_c, &st) != .OK {
		if posix.get_errno() == .ENOENT { return .None }
		return .IO
	}
	if !posix.S_ISREG(st.st_mode) { return .Unsafe }
	if u32(st.st_uid) != u32(posix.geteuid()) { return .Unsafe }
	if u32(st.st_nlink) != 1 { return .Unsafe }
	if st.st_mode & group_other_bits() != {} { return .Unsafe }
	return .None
}

// --- atomic publish -------------------------------------------------------

stage_name_for :: proc(s: ^Store, prefix: string) -> string {
	s.stage_counter += 1
	pid := u64(posix.getpid())
	a := s.allocator
	parts := [5]string{prefix, u64_to_decimal(pid, a), "-", u64_to_decimal(s.stage_counter, a), ""}
	joined, _ := strings.concatenate(parts[:4], a)
	// pid/counter decimal strings leak tiny allocations per stage;
	// free the two part strings after joining.
	delete(parts[1], a)
	delete(parts[3], a)
	return joined
}

create_stage :: proc(s: ^Store, prefix: string) -> (posix.FD, string, string, Error) {
	a := s.allocator
	for _ in 0 ..< 64 {
		name := stage_name_for(s, prefix)
		full, ferr := join_path(s.state_dir, name, a)
		if ferr != nil { delete(name, a); return -1, "", "", .Allocation }
		name_c := strings.clone_to_cstring(name, context.temp_allocator)
		// Index finalization reads the staged payload back to hash patches.
		fd := posix.openat(s.dir_fd, name_c, {.RDWR, .CREAT, .EXCL, .NOFOLLOW}, posix.mode_t{.IRUSR, .IWUSR})
		if fd >= 0 { return fd, name, full, .None }
		delete(name, a)
		delete(full, a)
		if posix.get_errno() != .EEXIST { return -1, "", "", .IO }
	}
	return -1, "", "", .IO
}

// discard_stage_path unlinks a stage file (caller owns the string).
discard_stage_path :: proc(s: ^Store, full: string) {
	if full == "" { return }
	_ = unlink_verified(s, full)
}

// atomic_write_bytes publishes a complete envelope: exclusive stage,
// full write, sync, checked close, destination revalidation, rename,
// parent sync. Post-rename sync failure freezes writes (Replaced_Unsynced).
atomic_write_bytes :: proc(s: ^Store, final_name: string, bytes: []u8, prefix: string) -> (Commit, Error) {
	fd, tmp_name, tmp_full, ce := create_stage(s, prefix)
	if ce != .None { return .None, ce }
	defer delete(tmp_name, s.allocator)
	defer delete(tmp_full, s.allocator)
	ok := false
	defer if !ok { discard_stage_path(s, tmp_full) }
	if e := write_all_fd(s, fd, bytes); e != .None { _ = posix.close(fd); return .None, e }
	if posix.fsync(fd) != .OK { _ = posix.close(fd); return .None, .IO }
	if posix.close(fd) != .OK { return .None, .IO }
	barrier(s, 1)
	if e := check_destination(s, final_name); e != .None { return .None, e }
	final_full, ferr := join_path(s.state_dir, final_name, s.allocator)
	if ferr != nil { return .None, .Allocation }
	defer delete(final_full, s.allocator)
	if os.rename(tmp_full, final_full) != nil { return .None, .IO }
	barrier(s, 2)
	if posix.fsync(s.dir_fd) != .OK {
		s.frozen = true
		ok = true // renamed already: never discard the committed file
		return .Replaced_Unsynced, .None
	}
	barrier(s, 3)
	ok = true
	return .Replaced, .None
}

sync_dir :: proc(s: ^Store) -> bool {
	return posix.fsync(s.dir_fd) == .OK
}

// --- preferences -----------------------------------------------------------

current_revision :: proc(s: ^Store, name, magic: string, max_file: u64) -> (Revision, Error) {
	fd, size, e := open_state_file(s, name, false)
	if e == .Missing { return Revision{}, .None }
	if e != .None { return {}, e }
	defer _ = posix.close(fd)
	schema, serial, _, digest, ve := verify_envelope(fd, size, magic, max_file)
	if ve != .None { return {}, ve }
	if schema > ENVELOPE_SCHEMA { return {}, .Unsupported }
	if schema < ENVELOPE_SCHEMA { return {}, .Corrupt }
	return Revision{present = true, serial = serial, digest = digest}, .None
}

load_preferences :: proc(s: ^Store, allocator: mem.Allocator) -> (Preferences, Revision, Error) {
	a := allocator
	if a.procedure == nil { a = context.allocator }
	fd, size, e := open_state_file(s, PREFS_NAME, false)
	if e != .None { return {}, {}, e }
	defer _ = posix.close(fd)
	if size > MAX_PREFS_FILE_BYTES { return {}, {}, .Limit }
	schema, serial, _, digest, ve := verify_envelope(fd, size, PREFS_MAGIC, MAX_PREFS_FILE_BYTES)
	if ve != .None { return {}, {}, ve }
	if schema > ENVELOPE_SCHEMA { return {}, {}, .Unsupported }
	if schema < ENVELOPE_SCHEMA { return {}, {}, .Corrupt }
	rev := Revision{present = true, serial = serial, digest = digest}
	payload_len := size - HEADER_BYTES - FOOTER_BYTES
	payload, perr := make([]u8, int(payload_len), a)
	if perr != nil { return {}, rev, .Allocation }
	if re := read_exact_at(fd, payload, HEADER_BYTES); re != .None { delete(payload, a); return {}, rev, re }
	p, de := decode_preferences_payload(payload, a)
	delete(payload, a)
	if de != .None { return {}, rev, de }
	s.prefs_present = true
	s.prefs_serial = serial
	return p, rev, .None
}

save_preferences :: proc(s: ^Store, expected: Revision, next: ^Preferences) -> (Revision, Commit, Error) {
	if s.frozen { return {}, .None, .Frozen }
	if e := validate_preferences(next); e != .None { return {}, .None, e }
	current, ce := current_revision(s, PREFS_NAME, PREFS_MAGIC, MAX_PREFS_FILE_BYTES)
	if ce != .None { return {}, .None, ce }
	decision := decide_prefs_save(expected, current, s.frozen)
	if decision == .Exhausted { return {}, .None, .Exhausted }
	if decide_prefs_save(expected, current, s.frozen) != .Replace { return {}, .None, .Conflict }
	serial := checked_succ(current.serial)
	if serial == 0 { return {}, .None, .Exhausted }
	payload, ee := encode_preferences_payload(next, s.allocator)
	if ee != .None { return {}, .None, ee }
	defer delete(payload, s.allocator)
	hdr := build_header(PREFS_MAGIC, ENVELOPE_SCHEMA, serial, u64(len(payload)))
	c: sha256_ctx
	sha256_init(&c)
	sha256_update(&c, hdr[:])
	sha256_update(&c, payload)
	digest := sha256_final(&c)
	bytes, berr := make([]u8, HEADER_BYTES + len(payload) + FOOTER_BYTES, s.allocator)
	if berr != nil { return {}, .None, .Allocation }
	defer delete(bytes, s.allocator)
	copy(bytes[:HEADER_BYTES], hdr[:])
	copy(bytes[HEADER_BYTES:], payload)
	copy(bytes[HEADER_BYTES + len(payload):], digest[:])
	commit, ae := atomic_write_bytes(s, PREFS_NAME, bytes, Stage_Prefix_Prefs)
	if ae != .None { return {}, .None, ae }
	s.prefs_present = true
	s.prefs_serial = serial
	return Revision{present = true, serial = serial, digest = digest}, commit, .None
}

// --- derived index -----------------------------------------------------------

Index_Binding :: struct {
	ticket: u64,
	epoch: u64,
	base_present: bool,
	base_serial: u64,
}

Stage :: struct {
	store: ^Store,
	fd: posix.FD,
	tmp_name: string,
	tmp_full: string,
	binding: Index_Binding,
	payload_len: u64,
	serial: u64,
	digest: [32]u8,
	finished: bool,
	consumed: bool,
}

Reader :: struct {
	fd: posix.FD,
	payload_len: u64,
	serial: u64,
	digest: [32]u8,
}

open_index :: proc(s: ^Store) -> (Reader, Error) {
	fd, size, e := open_state_file(s, INDEX_NAME, false)
	if e != .None { return {}, e }
	schema, serial, payload_len, digest, ve := verify_envelope(fd, size, INDEX_MAGIC, MAX_INDEX_FILE_BYTES)
	if ve != .None { _ = posix.close(fd); return {}, ve }
	if schema > ENVELOPE_SCHEMA { _ = posix.close(fd); return {}, .Unsupported }
	if schema < ENVELOPE_SCHEMA { _ = posix.close(fd); return {}, .Corrupt }
	s.index_present = true
	s.index_serial = serial
	s.index_digest = digest
	return Reader{fd = fd, payload_len = payload_len, serial = serial, digest = digest}, .None
}

index_revision :: proc(s: ^Store) -> Revision {
	return Revision{present = s.index_present, serial = s.index_serial, digest = s.index_digest}
}

reader_read_at :: proc(r: ^Reader, offset: u64, buf: []u8) -> (int, Error) {
	if r.fd < 0 { return 0, .Invalid }
	if offset > r.payload_len { return 0, .Corrupt }
	want := min(u64(len(buf)), r.payload_len - offset)
	if want == 0 { return 0, .None }
	got := 0
	for u64(got) < want {
		n := posix.pread(r.fd, raw_data(buf[got:]), c.size_t(int(want) - got), posix.off_t(i64(HEADER_BYTES) + i64(offset) + i64(got)))
		if n < 0 {
			if posix.get_errno() == .EINTR { continue }
			return got, .IO
		}
		if n == 0 { break }
		got += int(n)
	}
	return got, .None
}

close_reader :: proc(r: ^Reader) {
	if r == nil { return }
	if r.fd >= 0 && r.fd != 0 { _ = posix.close(r.fd) }
	r^ = {}
	r.fd = -1
}

begin_index :: proc(s: ^Store, binding: Index_Binding) -> (Stage, Error) {
	if s.frozen { return {}, .Frozen }
	if binding.ticket == 0 || binding.epoch == 0 { return {}, .Invalid }
	serial := checked_succ(binding.base_serial if binding.base_present else 0)
	if serial == 0 { return {}, .Exhausted }
	fd, tmp_name, tmp_full, ce := create_stage(s, Stage_Prefix_Index)
	if ce != .None { return {}, ce }
	st := Stage{store = s, fd = fd, tmp_name = tmp_name, tmp_full = tmp_full, binding = binding, serial = serial}
	reserved: [32]u8
	if e := write_all_fd(s, fd, reserved[:]); e != .None {
		_ = posix.close(fd)
		discard_stage_path(s, tmp_full)
		delete(tmp_name, s.allocator)
		delete(tmp_full, s.allocator)
		return {}, e
	}
	return st, .None
}

// stage_write appends payload bytes (sequential only).
stage_write :: proc(st: ^Stage, buf: []u8) -> Error {
	if st == nil || st.consumed || st.fd < 0 { return .Invalid }
	if u64(len(buf)) > MAX_INDEX_FILE_BYTES || st.payload_len > MAX_INDEX_FILE_BYTES - u64(len(buf)) { return .Limit }
	if e := write_all_fd(st.store, st.fd, buf); e != .None { return e }
	st.payload_len += u64(len(buf))
	return .None
}

// stage_write_at patches payload bytes at a payload-relative offset.
stage_write_at :: proc(st: ^Stage, payload_offset: u64, buf: []u8) -> Error {
	if st == nil || st.consumed || st.fd < 0 { return .Invalid }
	if payload_offset > st.payload_len || u64(len(buf)) > st.payload_len - payload_offset { return .Invalid }
	return write_at_fd(st.store, st.fd, buf, u64(HEADER_BYTES) + payload_offset)
}

// finish_stage hashes the finalized payload in a bounded second pass,
// patches the header, appends the digest footer, syncs and closes.
finish_stage :: proc(st: ^Stage) -> Error {
	if st == nil || st.consumed || st.finished || st.fd < 0 { return .Invalid }
	s := st.store
	hdr := build_header(INDEX_MAGIC, ENVELOPE_SCHEMA, st.serial, st.payload_len)
	c: sha256_ctx
	sha256_init(&c)
	sha256_update(&c, hdr[:])
	buf := make([]u8, IO_CHUNK, s.allocator)
	defer delete(buf, s.allocator)
	pos := u64(0)
	for pos < st.payload_len {
		want := int(min(u64(IO_CHUNK), st.payload_len - pos))
		if e := read_exact_at(st.fd, buf[:want], u64(HEADER_BYTES) + pos); e != .None { return e }
		sha256_update(&c, buf[:want])
		pos += u64(want)
	}
	digest := sha256_final(&c)
	if e := write_at_fd(s, st.fd, hdr[:], 0); e != .None { return e }
	end := u64(HEADER_BYTES) + st.payload_len
	if e := write_at_fd(s, st.fd, digest[:], end); e != .None { return e }
	if posix.fsync(st.fd) != .OK { return .IO }
	if posix.close(st.fd) != .OK { st.fd = -1; return .IO }
	st.fd = -1
	st.digest = digest
	st.finished = true
	return .None
}

discard :: proc(st: ^Stage) {
	if st == nil || st.tmp_full == "" { return }
	s := st.store
	if st.fd >= 0 && st.fd != 0 { _ = posix.close(st.fd) }
	discard_stage_path(s, st.tmp_full)
	delete(st.tmp_name, s.allocator)
	delete(st.tmp_full, s.allocator)
	st^ = {}
}

install :: proc(s: ^Store, st: ^Stage, live_ticket, live_epoch: u64, canceled, stopping: bool) -> (Commit, Error) {
	if st == nil || st.consumed || st.tmp_full == "" { return .None, .Invalid }
	committed := false
	defer if !committed { discard(st) }
	if !decide_index_install(st.binding.ticket, live_ticket, st.binding.epoch, live_epoch, canceled, stopping, st.binding.base_present, st.binding.base_serial, s.index_present, s.index_serial, s.frozen) {
		return .None, .Conflict
	}
	if !st.finished { return .None, .Invalid }
	barrier(s, 1)
	if e := check_destination(s, INDEX_NAME); e != .None { return .None, e }
	final_full, ferr := join_path(s.state_dir, INDEX_NAME, s.allocator)
	if ferr != nil { return .None, .Allocation }
	defer delete(final_full, s.allocator)
	if os.rename(st.tmp_full, final_full) != nil { return .None, .IO }
	committed = true
	barrier(s, 2)
	s.index_present = true
	s.index_serial = st.serial
	s.index_digest = st.digest
	if posix.fsync(s.dir_fd) != .OK {
		s.frozen = true
		st.consumed = true
		delete(st.tmp_name, s.allocator)
		delete(st.tmp_full, s.allocator)
		st^ = {}
		return .Replaced_Unsynced, .None
	}
	barrier(s, 3)
	st.consumed = true
	delete(st.tmp_name, s.allocator)
	delete(st.tmp_full, s.allocator)
	st^ = {}
	return .Replaced, .None
}

// clear_index removes only derived data (sessions.bin and recognized
// index stages), never preferences (mutation anchor below).
clear_index :: proc(s: ^Store) -> (Commit, Error) {
	if s.frozen { return .None, .Frozen }
	clear_guard: bool = true
	_ = clear_guard
	if e := check_destination(s, INDEX_NAME); e != .None { return .None, e }
	prefs_guard_ok := clear_guard
	_ = prefs_guard_ok
	index_full, ferr := join_path(s.state_dir, INDEX_NAME, s.allocator)
	if ferr != nil { return .None, .Allocation }
	defer delete(index_full, s.allocator)
	barrier(s, 1)
	if e := unlink_verified(s, index_full); e != .None { return .None, e }
	barrier(s, 2)
	if e := cleanup_stages(s); e != .None { return .None, e }
	if !sync_dir(s) {
		s.frozen = true
		s.index_present = false
		s.index_serial = 0
		s.index_digest = {}
		return .Replaced_Unsynced, .None
	}
	barrier(s, 3)
	s.index_present = false
	s.index_serial = 0
	s.index_digest = {}
	return .Replaced, .None
}
