#+build darwin
package resident_app

// Snapshot admission. Rejects before any side effect. Lengths are checked for
// bounds and for nonzero length with nil data before any element is read. Valid
// readable storage remains a caller obligation.

import "core:mem"
import "core:unicode/utf8"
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

// True when an identity key needs no sanitizing.
@(private = "file")
key_clean :: proc(k: string) -> bool {
	if !utf8.valid_string(k) {
		return false
	}
	for r in k {
		if r < 0x20 || (r >= 0x7f && r <= 0x9f) || r == 0x2028 || r == 0x2029 {
			return false
		}
	}
	return true
}

// Single-line copy of an identity key in `scratch`: controls become spaces and
// invalid UTF-8 becomes '?'. Unchanged keys are returned as is.
@(private = "file")
clean_key :: proc(k: string, scratch: mem.Allocator) -> (out: string, ok: bool) {
	if key_clean(k) {
		return k, true
	}
	// Every replacement is no wider than the byte(s) it replaces.
	buf, err := make([]u8, len(k), scratch)
	if err != nil {
		return "", false
	}
	n := 0
	rest := k
	for len(rest) > 0 {
		r, w := utf8.decode_rune_in_string(rest)
		switch {
		case r == utf8.RUNE_ERROR && w <= 1:
			buf[n] = '?'
			n += 1
		case r < 0x20 || (r >= 0x7f && r <= 0x9f) || r == 0x2028 || r == 0x2029:
			buf[n] = ' '
			n += 1
		case:
			copy(buf[n:], rest[:w])
			n += w
		}
		rest = rest[w:]
	}
	return string(buf[:n]), true
}

@(private = "file")
opt_clean :: proc(o: uw.OptString) -> bool {
	return !o.present || key_clean(o.value)
}

// `input` unchanged when every non-agent key is clean, else a cleaned copy.
@(private = "file")
clean_rows :: proc(input: []uw.SessionRecord, scratch: mem.Allocator) -> (out: []uw.SessionRecord, ok: bool) {
	dirty := false
	for r in input {
		if !key_clean(r.model) || !key_clean(r.machine) || !opt_clean(r.directory) || !opt_clean(r.effort) {
			dirty = true
			break
		}
	}
	if !dirty {
		return input, true
	}
	rows, err := make([]uw.SessionRecord, len(input), scratch)
	if err != nil {
		return input, false
	}
	copy(rows, input)
	for &r in rows {
		cok: bool
		if r.model, cok = clean_key(r.model, scratch); !cok {
			return input, false
		}
		if r.machine, cok = clean_key(r.machine, scratch); !cok {
			return input, false
		}
		if r.directory.present {
			if r.directory.value, cok = clean_key(r.directory.value, scratch); !cok {
				return input, false
			}
		}
		if r.effort.present {
			if r.effort.value, cok = clean_key(r.effort.value, scratch); !cok {
				return input, false
			}
		}
	}
	return rows, true
}

// Ready source input for `grouping` whose model, machine, directory and effort
// keys are sanitized into `scratch`. The caller-borrowed snapshot is never
// mutated; agent keys stay strict (a control character in an agent key is an
// invalid snapshot).
@(private = "package")
sanitized_projection :: proc(s: ^Snapshot, grouping: ds.Grouping, scratch: mem.Allocator, granularity: ds.Granularity = .Daily) -> (input: ds.Source_Input, ok: bool) {
	input = ready_projection(s, grouping, granularity)
	if input.sessions, ok = clean_rows(input.sessions, scratch); !ok {
		return input, false
	}
	if input.subday_sessions, ok = clean_rows(input.subday_sessions, scratch); !ok {
		return input, false
	}
	return input, true
}

// Bounds for one borrowed session row, checked before any element is read.
@(private = "file")
row_ok :: proc(r: uw.SessionRecord) -> bool {
	return string_ok(r.agent, MAX_FIELD_BYTES) && string_ok(r.model, MAX_FIELD_BYTES) &&
		string_ok(r.machine, MAX_FIELD_BYTES) && opt_string_ok(r.directory, MAX_FIELD_BYTES) &&
		opt_string_ok(r.effort, MAX_FIELD_BYTES)
}

@(private = "file")
color_rules_ok :: proc(rules: []ds.Color_Rule) -> bool {
	if !slice_ok(len(rules), raw_data(rules), MAX_COLOR_RULES) {
		return false
	}
	for rule in rules {
		if len(rule.key) == 0 || !string_ok(rule.key, MAX_FIELD_BYTES) {
			return false
		}
		for component in rule.color {
			// Written so that NaN fails.
			if !(component >= 0 && component <= 1) {
				return false
			}
		}
	}
	return true
}

// Admission result with the stage that refused. Nil error means admitted. The
// built source is discarded; use admit_source to keep it.
@(private = "package")
admit :: proc(s: ^Snapshot, allocator: mem.Allocator) -> Error {
	grouping := ds.Grouping.Agents
	if s != nil {
		grouping = s.source.grouping
	}
	built, has_built, err := admit_source(s, grouping, allocator)
	if has_built {
		ds.source_destroy(&built)
	}
	return err
}

// Admission that also returns the Ready source built for `grouping` (owned by
// `allocator`, release with ds.source_destroy). When the requested grouping
// cannot be built but Agents can, the Agents source is returned instead.
@(private = "package")
admit_source :: proc(s: ^Snapshot, grouping: ds.Grouping, allocator: mem.Allocator) -> (built: ds.Source_Data, has_built: bool, err: Error) {
	if s == nil || s.revision == 0 {
		return {}, false, .Revision
	}
	t := &s.tray
	if !slice_ok(len(t.providers), raw_data(t.providers), MAX_PROVIDERS) {
		return {}, false, .Invalid_Snapshot
	}
	if !slice_ok(len(t.commands), raw_data(t.commands), MAX_COMMANDS) {
		return {}, false, .Invalid_Snapshot
	}
	if t.error.present && !string_ok(t.error.value, MAX_ERROR_BYTES) {
		return {}, false, .Invalid_Snapshot
	}
	for c in t.commands {
		if !string_ok(c.label, MAX_LABEL_BYTES) || !string_ok(c.default_command, MAX_LABEL_BYTES) {
			return {}, false, .Invalid_Snapshot
		}
		if !opt_string_ok(c.configured_path, MAX_PATH_BYTES) {
			return {}, false, .Invalid_Snapshot
		}
	}
	switch s.content {
	case .Loading, .Error:
		if !string_ok(s.reason, ds.MAX_REASON_BYTES) {
			return {}, false, .Invalid_Snapshot
		}
	case .Ready:
		src := &s.source
		if len(src.table.days) != REQUIRED_DAYS || raw_data(src.table.days) == nil {
			return {}, false, .Invalid_Snapshot
		}
		if !slice_ok(len(src.offsets), raw_data(src.offsets), MAX_OFFSETS) {
			return {}, false, .Invalid_Snapshot
		}
		if !slice_ok(len(src.sessions), raw_data(src.sessions), MAX_SESSIONS) {
			return {}, false, .Invalid_Snapshot
		}
		if !slice_ok(len(src.subday_sessions), raw_data(src.subday_sessions), MAX_SUBDAY_SESSIONS) {
			return {}, false, .Invalid_Snapshot
		}
		for r in src.sessions {
			if !row_ok(r) {
				return {}, false, .Invalid_Snapshot
			}
		}
		for r in src.subday_sessions {
			if !row_ok(r) {
				return {}, false, .Invalid_Snapshot
			}
		}
		if !color_rules_ok(src.colors.models) || !color_rules_ok(src.colors.machines) {
			return {}, false, .Invalid_Snapshot
		}
		if !string_ok(src.status_note, ds.STATUS_NOTE_BYTES) || !ds.single_line_ok(src.status_note, true) {
			return {}, false, .Invalid_Snapshot
		}
		// Full semantic validation by building the source with a fresh scratch arena
		// released after the call, success or failure. The built source is handed
		// to the caller so the scene need not build it a second time.
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena, allocator, allocator)
		defer mem.dynamic_arena_destroy(&arena)
		scratch := mem.dynamic_arena_allocator(&arena)
		try := grouping
		for {
			input, pok := sanitized_projection(s, try, scratch)
			if !pok {
				return {}, false, .Allocation
			}
			b, berr := ds.source_build(input, allocator, scratch)
			if berr == .Alloc {
				return {}, false, .Allocation
			}
			if berr == .None {
				return b, true, .None
			}
			if try == .Agents {
				return {}, false, .Invalid_Snapshot
			}
			try = .Agents
		}
	case:
		return {}, false, .Invalid_Snapshot
	}
	return {}, false, .None
}
