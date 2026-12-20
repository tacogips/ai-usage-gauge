#+build darwin
package resident_app

// Snapshot admission. Rejects before any side effect. Lengths are checked for
// bounds and for nonzero length with nil data before any element is read. Valid
// readable storage remains a caller obligation.

import "core:mem"
import ds "../dashboard_scene"
import uw "../usage_windows"

@(private = "file")
slice_ok :: proc(length: int, data: rawptr, max_len: int) -> bool {
	if length < 0 || length > max_len {
		return false
	}
	return length == 0 || data != nil
}

@(private = "file")
string_ok :: proc(s: string, max_len: int) -> bool {
	return slice_ok(len(s), raw_data(s), max_len)
}

@(private = "file")
opt_string_ok :: proc(o: uw.OptString, max_len: int) -> bool {
	return !o.present || string_ok(o.value, max_len)
}

// Admission result with the stage that refused. Nil error means admitted.
@(private = "package")
admit :: proc(s: ^Snapshot, allocator: mem.Allocator) -> Error {
	if s == nil || s.revision == 0 {
		return .Revision
	}
	t := &s.tray
	if !slice_ok(len(t.providers), raw_data(t.providers), MAX_PROVIDERS) {
		return .Invalid_Snapshot
	}
	if !slice_ok(len(t.commands), raw_data(t.commands), MAX_COMMANDS) {
		return .Invalid_Snapshot
	}
	if t.error.present && !string_ok(t.error.value, MAX_ERROR_BYTES) {
		return .Invalid_Snapshot
	}
	for c in t.commands {
		if !string_ok(c.label, MAX_LABEL_BYTES) || !string_ok(c.default_command, MAX_LABEL_BYTES) {
			return .Invalid_Snapshot
		}
		if !opt_string_ok(c.configured_path, MAX_PATH_BYTES) {
			return .Invalid_Snapshot
		}
	}
	switch s.content {
	case .Loading, .Error:
		if !string_ok(s.reason, ds.MAX_REASON_BYTES) {
			return .Invalid_Snapshot
		}
	case .Ready:
		src := &s.source
		if len(src.table.days) != REQUIRED_DAYS || raw_data(src.table.days) == nil {
			return .Invalid_Snapshot
		}
		if !slice_ok(len(src.offsets), raw_data(src.offsets), MAX_OFFSETS) {
			return .Invalid_Snapshot
		}
		if !slice_ok(len(src.sessions), raw_data(src.sessions), MAX_SESSIONS) {
			return .Invalid_Snapshot
		}
		for r in src.sessions {
			if !string_ok(r.agent, MAX_FIELD_BYTES) || !string_ok(r.model, MAX_FIELD_BYTES) || !string_ok(r.machine, MAX_FIELD_BYTES) {
				return .Invalid_Snapshot
			}
			if !opt_string_ok(r.directory, MAX_FIELD_BYTES) || !opt_string_ok(r.effort, MAX_FIELD_BYTES) {
				return .Invalid_Snapshot
			}
		}
		// Full semantic validation by building and destroying the source with a fresh
		// scratch arena released after the call, success or failure.
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena, allocator, allocator)
		defer mem.dynamic_arena_destroy(&arena)
		built, err := ds.source_build(ready_projection(s, src.grouping), allocator, mem.dynamic_arena_allocator(&arena))
		if err == .Alloc {
			return .Allocation
		}
		if err != .None {
			return .Invalid_Snapshot
		}
		ds.source_destroy(&built)
	case:
		return .Invalid_Snapshot
	}
	return .None
}
