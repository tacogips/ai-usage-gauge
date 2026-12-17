#+build darwin, linux, freebsd, netbsd, openbsd
package usage_sources

import "core:mem"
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
		return time.Time{_nsec = i64(t.tv_sec) * 1_000_000_000 + i64(t.tv_nsec)}
	}
	return stat_snapshot{
		device = u64(st.st_dev), size = u64(st.st_size), inode = u128(st.st_ino),
		mtime = ts(st.st_mtim), ctime = ts(st.st_ctim),
		is_regular = posix.S_ISREG(st.st_mode),
		reliable = st.st_ino != 0 && st.st_dev != 0,
	}, .None
}
