package usage_sources

import "core:unicode"

// Input is a canonical path. The returned stem borrows the input. A leading
// dot by itself is not an extension, matching Rust Path::file_stem.
@(private)
filename_stem :: proc(path: string) -> string {
	start := 0
	for i in 0..<len(path) {
		if path[i] == '/' { start = i + 1 }
	}
	name := path[start:]
	if name == ".." { return name }
	last_dot := -1
	for i in 0..<len(name) {
		if name[i] == '.' { last_dot = i }
	}
	if last_dot > 0 { return name[:last_dot] }
	return name
}

// JSON lines use only JSON whitespace after the framer removes one final CR.
@(private)
json_blank_line :: proc(s: string) -> bool {
	for b in transmute([]u8)s {
		if b != ' ' && b != '\t' && b != '\r' { return false }
	}
	return true
}

// Cwd values have already passed UTF-8 validation in the JSON decoder.
@(private)
cwd_blank :: proc(s: string) -> bool {
	for r in s {
		if !unicode.is_space(r) { return false }
	}
	return true
}
