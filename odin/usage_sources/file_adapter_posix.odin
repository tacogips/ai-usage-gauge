#+build darwin, linux, freebsd, netbsd, openbsd
package usage_sources

import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

// Private POSIX file adapter: a by-path stat gives the real (st_dev,
// st_ino, st_size, st_mtim, st_ctim) tuple, unlike core:os File_Info whose
// fullpath is cloned from the open call and whose creation_time is btime.
@(private)
path_snapshot :: proc(path: string, allocator: mem.Allocator) -> (stat_snapshot, Error) {
	cpath, err := strings.clone_to_cstring(path, allocator)
	if err != nil { return {}, .AllocationFailure }
	defer delete(cpath, allocator)
	st: posix.stat_t
	if posix.stat(cpath, &st) != .OK { return {}, .IO }
	if st.st_size < 0 { return {}, .IO }
	ts :: proc(t: posix.timespec) -> time.Time {
		return time.Time{_nsec = timespec_nanos(i64(t.tv_sec), i64(t.tv_nsec))}
	}
	return stat_snapshot{
		device = normalize_device(u64(st.st_dev)), size = u64(st.st_size), inode = u128(st.st_ino),
		mtime = ts(st.st_mtim), ctime = ts(st.st_ctim),
		is_regular = posix.S_ISREG(st.st_mode),
		reliable = st.st_ino != 0 && st.st_dev != 0,
	}, .None
}

// tv_sec * 1e9 + tv_nsec in i128, saturated to the i64 nanosecond range so a
// hostile far-future/past stamp can neither trap nor wrap into a plausible one.
@(private)
timespec_nanos :: proc(sec, nsec: i64) -> i64 {
	v := i128(sec) * 1_000_000_000 + i128(nsec)
	if v > i128(max(i64)) { return max(i64) }
	if v < i128(min(i64)) { return min(i64) }
	return i64(v)
}

// POSIX fd snapshot with the same saturated timestamps and normalized device
// as path_snapshot (core:os.fstat wraps tv_sec*1e9 in i64, which would make a
// far-future file look changed against its own path stamp).
@(private)
fd_snapshot_posix :: proc(fh: ^os.File) -> (stat_snapshot, Error) {
	if fh == nil { return {}, .IO }
	st: posix.stat_t
	if posix.fstat(posix.FD(os.fd(fh)), &st) != .OK { return {}, .IO }
	if st.st_size < 0 { return {}, .InvalidInput }
	return stat_snapshot{
		device = normalize_device(u64(st.st_dev)), size = u64(st.st_size), inode = u128(st.st_ino),
		mtime = time.Time{_nsec = timespec_nanos(i64(st.st_mtim.tv_sec), i64(st.st_mtim.tv_nsec))},
		ctime = time.Time{_nsec = timespec_nanos(i64(st.st_ctim.tv_sec), i64(st.st_ctim.tv_nsec))},
		is_regular = posix.S_ISREG(st.st_mode),
		reliable = st.st_ino != 0 && st.st_dev != 0,
	}, .None
}
