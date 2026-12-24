#+build darwin
package main

// User-edited override files in the state directory: a bounded, stamp-cached
// reader shared by `chart-colors-v1.json` and `directory-names-v1.json`, and
// the chart color table itself.

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"
import p "core:sys/posix"
import ds "../../dashboard_scene"

OVERRIDE_MAX_BYTES :: 64 * 1024
CHART_COLORS_FILE  :: "chart-colors-v1.json"
COLOR_MAX_ENTRIES  :: 256
COLOR_KEY_BYTES    :: 256

Override_Stamp :: struct {
	dev, ino:                    u64,
	size, mtime_sec, mtime_nsec: i64,
}

Override_Status :: enum u8 { Missing, Unchanged, Loaded, Invalid }

@(private = "file")
override_stamp :: proc(st: p.stat_t) -> Override_Stamp {
	return {
		dev        = u64(st.st_dev),
		ino        = u64(st.st_ino),
		size       = i64(st.st_size),
		mtime_sec  = i64(st.st_mtim.tv_sec),
		mtime_nsec = i64(st.st_mtim.tv_nsec),
	}
}

// Reads `state_dir/file` only when its stamp differs from `last`. Users edit
// these files, so mode 0644 is fine. The caller owns `data`, which is non-nil
// only for .Loaded.
read_override :: proc(state_dir, file: string, last: ^Override_Stamp, a: mem.Allocator) -> (data: []u8, st: Override_Status) {
	path: [4096]u8
	if len(state_dir) == 0 || len(state_dir) + len(file) + 2 > len(path) { return nil, .Missing }
	_ = fmt.bprintf(path[:len(path) - 1], "%s/%s", state_dir, file)
	name := cstring(raw_data(path[:]))

	fd := p.open(name, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 {
		if p.get_errno() == .ENOENT {
			last^ = {}
			return nil, .Missing
		}
		// Present but not openable (for example a symlink).
		info: p.stat_t
		if p.lstat(name, &info) != .OK {
			last^ = {}
			return nil, .Missing
		}
		stamp := override_stamp(info)
		if stamp == last^ { return nil, .Unchanged }
		last^ = stamp
		return nil, .Invalid
	}
	defer p.close(fd)
	info: p.stat_t
	if p.fstat(fd, &info) != .OK { return nil, .Unchanged }
	stamp := override_stamp(info)
	if stamp == last^ { return nil, .Unchanged }
	if !p.S_ISREG(info.st_mode) || info.st_uid != p.geteuid() ||
	   info.st_size <= 0 || i64(info.st_size) > i64(OVERRIDE_MAX_BYTES) {
		last^ = stamp
		return nil, .Invalid
	}
	buf, err := make([]u8, int(info.st_size), a)
	if err != nil { return nil, .Unchanged } // keep the old table and retry
	if !read_full(fd, buf) {
		delete(buf, a)
		return nil, .Unchanged
	}
	last^ = stamp
	return buf, .Loaded
}

// ---- Chart colors -----------------------------------------------------------

@(private = "file")
rules_destroy :: proc(rules: []ds.Color_Rule, a: mem.Allocator) {
	for r in rules { delete(r.key, a) }
	delete(rules, a)
}

@(private = "file")
rules_clone :: proc(src: []ds.Color_Rule, a: mem.Allocator) -> (out: []ds.Color_Rule, ok: bool) {
	if len(src) == 0 { return nil, true }
	list, err := make([]ds.Color_Rule, len(src), a)
	if err != nil { return nil, false }
	for r, i in src {
		key, kerr := strings.clone(r.key, a)
		if kerr != nil {
			rules_destroy(list, a)
			return nil, false
		}
		list[i] = {key, r.color}
	}
	return list, true
}

// Deep copy, including every key string. On failure nothing is retained.
colors_clone :: proc(src: ds.Series_Colors, a: mem.Allocator) -> (dst: ds.Series_Colors, ok: bool) {
	models, models_ok := rules_clone(src.models, a)
	if !models_ok { return {}, false }
	machines, machines_ok := rules_clone(src.machines, a)
	if !machines_ok {
		rules_destroy(models, a)
		return {}, false
	}
	return {models = models, machines = machines}, true
}

// Idempotent; zeroes `c`.
colors_destroy :: proc(c: ^ds.Series_Colors, a: mem.Allocator) {
	rules_destroy(c.models, a)
	rules_destroy(c.machines, a)
	c^ = {}
}

@(private = "file")
hex_digit :: proc(c: u8) -> (int, bool) {
	switch c {
	case '0' ..= '9': return int(c - '0'), true
	case 'a' ..= 'f': return int(c - 'a') + 10, true
	case 'A' ..= 'F': return int(c - 'A') + 10, true
	}
	return 0, false
}

@(private = "file")
parse_hex_color :: proc(text: string) -> (color: ds.Color, ok: bool) {
	if len(text) != 7 || text[0] != '#' { return {}, false }
	for i in 0 ..< 3 {
		hi, hok := hex_digit(text[1 + 2 * i])
		lo, lok := hex_digit(text[2 + 2 * i])
		if !hok || !lok { return {}, false }
		color[i] = f32(hi * 16 + lo) / 255
	}
	color[3] = 1
	return color, true
}

@(private = "file")
color_key_ok :: proc(key: string) -> bool {
	if len(key) == 0 || len(key) > COLOR_KEY_BYTES { return false }
	for i in 0 ..< len(key) {
		if key[i] < 0x20 || key[i] == 0x7f { return false }
	}
	return true
}

// Validates `obj[field]` (absent means empty) and builds its rules in `a`.
@(private = "file")
color_map :: proc(obj: json.Object, field: string, a: mem.Allocator) -> (out: []ds.Color_Rule, ok: bool) {
	value, present := obj[field]
	if !present { return nil, true }
	entries, is_object := value.(json.Object)
	if !is_object || len(entries) > COLOR_MAX_ENTRIES { return nil, false }
	list, err := make([]ds.Color_Rule, len(entries), a)
	if err != nil { return nil, false }
	n := 0
	for key, v in entries {
		text, is_text := v.(string)
		if !is_text || !color_key_ok(key) { return nil, false }
		color, cok := parse_hex_color(text)
		if !cok { return nil, false }
		list[n] = {key, color}
		n += 1
	}
	return list, true
}

@(private = "file")
color_theme :: proc(obj: json.Object, a: mem.Allocator) -> (out: ds.Series_Colors, ok: bool) {
	models, models_ok := color_map(obj, "models", a)
	machines, machines_ok := color_map(obj, "machines", a)
	if !models_ok || !machines_ok { return {}, false }
	return {models = models, machines = machines}, true
}

// Rust `chartColors` shape. The dashboard is dark only: with a `light` or
// `dark` theme present, `dark` is used (and `light` still validated).
chart_colors_parse :: proc(data: []u8, a: mem.Allocator) -> (out: ds.Series_Colors, ok: bool) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, a, a)
	defer mem.dynamic_arena_destroy(&arena)
	scratch := mem.dynamic_arena_allocator(&arena)

	val, perr := json.parse(data, .JSON, false, scratch)
	if perr != .None { return {}, false }
	root, is_object := val.(json.Object)
	if !is_object { return {}, false }
	light, has_light := root["light"]
	dark, has_dark := root["dark"]
	chosen: ds.Series_Colors
	if has_light || has_dark {
		if has_light {
			obj, is_obj := light.(json.Object)
			if !is_obj { return {}, false }
			if _, tok := color_theme(obj, scratch); !tok { return {}, false }
		}
		if has_dark {
			obj, is_obj := dark.(json.Object)
			if !is_obj { return {}, false }
			theme, tok := color_theme(obj, scratch)
			if !tok { return {}, false }
			chosen = theme
		}
	} else {
		theme, tok := color_theme(root, scratch)
		if !tok { return {}, false }
		chosen = theme
	}
	return colors_clone(chosen, a)
}

// Swap in an edited color file. Returns true when the table changed. A missing
// file empties it; an invalid one keeps the last good table.
colors_refresh :: proc(state_dir: string, stamp: ^Override_Stamp, colors: ^ds.Series_Colors, a: mem.Allocator) -> bool {
	seen := stamp^
	data, status := read_override(state_dir, CHART_COLORS_FILE, &seen, a)
	switch status {
	case .Unchanged:
	case .Missing:
		stamp^ = {}
		if len(colors.models) == 0 && len(colors.machines) == 0 { return false }
		colors_destroy(colors, a)
		return true
	case .Invalid:
		stamp^ = seen
		fmt.eprintln("gauge: chart-colors-v1.json was rejected; keeping the previous colors")
	case .Loaded:
		defer delete(data, a)
		fresh, ok := chart_colors_parse(data, a)
		if !ok {
			stamp^ = seen
			fmt.eprintln("gauge: chart-colors-v1.json was rejected; keeping the previous colors")
			return false
		}
		stamp^ = seen
		colors_destroy(colors, a)
		colors^ = fresh
		return true
	}
	return false
}
