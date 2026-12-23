package onboarding

// Versioned selection record.
//
//   "GAUGESRC" | version u8 (=1) | revision u32 BE | count u16 BE
//   count x ( tag u8 | length u16 BE | path bytes )
//   limits u8 (0 or 1) | if 1: length u16 BE | path bytes
//
// There is nothing else in v1: no argv, preferences, credentials or log
// contents. Every length is checked against the remaining bytes before an
// allocation, and the whole record is decoded before any of it is used.

import "core:mem"
import "core:strings"
import gauge ".."

Decode_Status :: enum u8 {
	Ok,
	Unrecognized, // not our marker/version: preserve the bytes, never overwrite
	Damaged, // intact v1 header with a bad payload: recoverable with approval
	Allocation,
}

Path_Status :: enum u8 { Ok, Syntax, Allocation }

has_header :: proc(data: []u8) -> bool {
	if len(data) < HEADER_BYTES { return false }
	marker := MARKER
	for i in 0 ..< len(marker) {
		if data[i] != marker[i] { return false }
	}
	return data[len(MARKER)] == VERSION
}

// Revision recorded in a v1 header, or 0 when it cannot be read.
header_revision :: proc(data: []u8) -> u32 {
	if !has_header(data) || len(data) < HEADER_BYTES + 4 { return 0 }
	return get_u32(data[HEADER_BYTES:])
}

@(private)
get_u32 :: proc(b: []u8) -> u32 {
	return u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3])
}

@(private)
get_u16 :: proc(b: []u8) -> int {
	return int(b[0]) << 8 | int(b[1])
}

// A stored or selected path must already be canonical: absolute, valid
// single-line UTF-8, within the parser bound and unchanged by gauge's own
// cleaning. This also rejects traversal and doubled separators.
path_canonical :: proc(s: string, a: mem.Allocator) -> Path_Status {
	if len(s) == 0 || len(s) > gauge.MAX_PATH_BYTES || !gauge.single_line_utf8(s) || s[0] != '/' {
		return .Syntax
	}
	cleaned, ok := gauge.clean_abs_path(s, a)
	// The syntax checks above already passed, so the only way left for the
	// parser's own cleaner to fail is the allocator.
	if !ok { return .Allocation }
	defer delete(cleaned, a)
	if cleaned != s { return .Syntax }
	return .Ok
}

encode :: proc(sel: Selection, a: mem.Allocator) -> (out: []u8, ok: bool) {
	if len(sel.entries) < 1 || len(sel.entries) > gauge.MAX_FILES { return nil, false }
	size := HEADER_BYTES + 4 + 2 + 1
	for e in sel.entries {
		if !provider_valid(e.provider) || len(e.path) < 1 || len(e.path) > gauge.MAX_PATH_BYTES { return nil, false }
		size += 3 + len(e.path)
	}
	if sel.limits != "" {
		if len(sel.limits) > gauge.MAX_PATH_BYTES { return nil, false }
		size += 2 + len(sel.limits)
	}
	if size > MAX_RECORD_BYTES { return nil, false }
	buf, err := make([]u8, size, a)
	if err != nil { return nil, false }
	n := 0
	marker := MARKER
	for i in 0 ..< len(marker) {
		buf[n] = marker[i]
		n += 1
	}
	buf[n] = VERSION
	n += 1
	buf[n], buf[n + 1], buf[n + 2], buf[n + 3] = u8(sel.revision >> 24), u8(sel.revision >> 16), u8(sel.revision >> 8), u8(sel.revision)
	n += 4
	buf[n], buf[n + 1] = u8(len(sel.entries) >> 8), u8(len(sel.entries))
	n += 2
	for e in sel.entries {
		buf[n] = u8(e.provider)
		buf[n + 1], buf[n + 2] = u8(len(e.path) >> 8), u8(len(e.path))
		n += 3
		copy(buf[n:], e.path)
		n += len(e.path)
	}
	if sel.limits == "" {
		buf[n] = 0
		n += 1
	} else {
		buf[n] = 1
		buf[n + 1], buf[n + 2] = u8(len(sel.limits) >> 8), u8(len(sel.limits))
		n += 3
		copy(buf[n:], sel.limits)
		n += len(sel.limits)
	}
	if n != size {
		delete(buf, a)
		return nil, false
	}
	return buf, true
}

decode :: proc(data: []u8, a: mem.Allocator) -> (sel: Selection, st: Decode_Status) {
	if !has_header(data) { return {}, .Unrecognized }
	if len(data) > MAX_RECORD_BYTES { return {}, .Damaged }
	pos := HEADER_BYTES
	if len(data) - pos < 4 + 2 + 1 { return {}, .Damaged }
	revision := get_u32(data[pos:])
	pos += 4
	count := get_u16(data[pos:])
	pos += 2
	// Each entry needs at least tag, length and one path byte.
	if count < 1 || count > gauge.MAX_FILES || (len(data) - pos) < count * 4 { return {}, .Damaged }
	entries, merr := make([]Entry, count, a)
	if merr != nil { return {}, .Allocation }
	filled := 0
	limits := ""
	defer if st != .Ok {
		for i in 0 ..< filled { delete(entries[i].path, a) }
		delete(entries, a)
		if limits != "" { delete(limits, a) }
	}
	take_path :: proc(data: []u8, pos: ^int, a: mem.Allocator) -> (path: string, st: Decode_Status) {
		if len(data) - pos^ < 2 { return "", .Damaged }
		n := get_u16(data[pos^:])
		pos^ += 2
		if n < 1 || n > gauge.MAX_PATH_BYTES || len(data) - pos^ < n { return "", .Damaged }
		raw := string(data[pos^:pos^ + n])
		switch path_canonical(raw, a) {
		case .Ok:
		case .Syntax: return "", .Damaged
		case .Allocation: return "", .Allocation
		}
		owned, err := strings.clone(raw, a)
		if err != nil { return "", .Allocation }
		pos^ += n
		return owned, .Ok
	}
	for filled < count {
		if len(data) - pos < 1 { return {}, .Damaged }
		tag := Provider(data[pos])
		if !provider_valid(tag) { return {}, .Damaged }
		pos += 1
		path, pst := take_path(data, &pos, a)
		if pst != .Ok { return {}, pst }
		for j in 0 ..< filled {
			if entries[j].path == path {
				delete(path, a)
				return {}, .Damaged
			}
		}
		entries[filled] = Entry{provider = tag, path = path}
		filled += 1
	}
	if len(data) - pos < 1 { return {}, .Damaged }
	flag := data[pos]
	pos += 1
	switch flag {
	case 0:
	case 1:
		lim, lst := take_path(data, &pos, a)
		if lst != .Ok { return {}, lst }
		for e in entries {
			if e.path == lim {
				delete(lim, a)
				return {}, .Damaged
			}
		}
		limits = lim
	case:
		return {}, .Damaged
	}
	if pos != len(data) { return {}, .Damaged }
	return Selection{revision = revision, entries = entries, limits = limits}, .Ok
}
