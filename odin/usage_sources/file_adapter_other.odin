#+build windows, js, wasi
package usage_sources

import "core:mem"
import "core:os"

// Fallback adapter for non-POSIX builds (complement of file_adapter_posix):
// core:os stat by path is still a fresh lookup, so rename replacement is
// detected even where no status-change time is exposed.
@(private)
path_snapshot :: proc(path: string, allocator: mem.Allocator) -> (stat_snapshot, Error) {
	info, err := os.stat(path, allocator)
	if err != nil {
		if err == .Out_Of_Memory { return {}, .AllocationFailure }
		return {}, .IO
	}
	defer if info.fullpath != "" { delete(info.fullpath, allocator) }
	if info.size < 0 { return {}, .IO }
	return stat_snapshot{
		device = info.device, size = u64(info.size), inode = info.inode,
		mtime = info.modification_time, ctime = info.creation_time,
		is_regular = info.type == .Regular,
		reliable = info.inode != 0 && info.device != 0,
	}, .None
}
