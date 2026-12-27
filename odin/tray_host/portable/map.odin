package portable

import "core:unicode/utf8"
import tm "../../tray_model"

// Checked projection-to-menu mapping predicate ("Gauge geometry"). Portable: no
// native types, no allocation. A row's numeric ID is its zero-based position
// plus one, meaningful only inside the revision that published it.

MAX_ROWS :: 67
MAX_LABEL :: 1024
MAX_TOOLTIP :: 16384
MAX_GAUGES :: 11
STRIP_MAX_W :: 1945
STRIP_H :: 18
GAUGE_W :: 110
GAUGE_H :: 18

Map_Error :: enum u8 {
	None,
	Entries, // count outside 1..MAX_ROWS or bad span
	Separator, // malformed, leading, trailing or adjacent
	Id, // empty or duplicate model id
	Kind, // unknown kind
	Flags, // enabled informational row
	Text, // invalid UTF-8, NUL, oversize or empty label
	Image, // role, pairing or geometry violation
}

// Signed length and pointer checks that precede any indexing or conversion.
span_ok :: proc(p: rawptr, n: int) -> bool {
	if n < 0 {
		return false
	}
	if n == 0 {
		return true
	}
	if p == nil {
		return false
	}
	return uintptr(p) + uintptr(n) >= uintptr(p)
}

valid_text :: proc(s: string, max_len: int, nonempty: bool) -> bool {
	n := len(s)
	if n < 0 || n > max_len {
		return false
	}
	if n == 0 {
		return !nonempty
	}
	if !span_ok(raw_data(s), n) {
		return false
	}
	for i in 0 ..< n {
		if s[i] == 0 {
			return false
		}
	}
	return utf8.valid_string(s)
}

image_absent :: proc(im: tm.Image) -> bool {
	return(
		im.w1 == 0 &&
		im.h1 == 0 &&
		im.w2 == 0 &&
		im.h2 == 0 &&
		im.stride1 == 0 &&
		im.stride2 == 0 &&
		!im.template &&
		len(im.px1) == 0 &&
		len(im.px2) == 0 &&
		raw_data(im.px1) == nil &&
		raw_data(im.px2) == nil \
	)
}

Image_Role :: enum u8 {
	None,
	Strip,
	Gauge,
}

// Exact doubled geometry, packed strides and lengths, backed buffers. The
// first dimensions are bounded before any widened arithmetic.
image_ok :: proc(im: tm.Image, role: Image_Role) -> bool {
	if role == .None {
		return image_absent(im)
	}
	if image_absent(im) {
		return role == .Strip
	}
	switch role {
	case .None:
		return false
	case .Strip:
		if !im.template || im.w1 < 1 || im.w1 > STRIP_MAX_W || im.h1 != STRIP_H {
			return false
		}
	case .Gauge:
		if im.template || im.w1 != GAUGE_W || im.h1 != GAUGE_H {
			return false
		}
	}
	if u64(im.w2) != 2 * u64(im.w1) || u64(im.h2) != 2 * u64(im.h1) {
		return false
	}
	s1 := 4 * u64(im.w1)
	s2 := 4 * u64(im.w2)
	if u64(im.stride1) != s1 || u64(im.stride2) != s2 {
		return false
	}
	n1 := len(im.px1)
	n2 := len(im.px2)
	if n1 < 0 || n2 < 0 {
		return false
	}
	if u64(n1) != s1 * u64(im.h1) || u64(n2) != s2 * u64(im.h2) {
		return false
	}
	return span_ok(raw_data(im.px1), n1) && span_ok(raw_data(im.px2), n2)
}

// Packed byte cost of both representations. Zero for an absent image.
image_cost :: proc(im: tm.Image) -> u64 {
	return u64(len(im.px1)) + u64(len(im.px2))
}

view_cost :: proc(v: tm.View) -> u64 {
	total := image_cost(v.strip)
	for e in v.entries {
		total += image_cost(e.image)
	}
	return total
}

// Validates a projection before any native mutation. Never truncates.
check_view :: proc(v: tm.View) -> Map_Error {
	if !valid_text(v.title, MAX_LABEL, false) || !valid_text(v.tooltip, MAX_TOOLTIP, false) {
		return .Text
	}
	n := len(v.entries)
	if n < 1 || n > MAX_ROWS {
		return .Entries
	}
	// n is already bounded by MAX_ROWS, so the byte length cannot overflow.
	if !span_ok(raw_data(v.entries), n * size_of(tm.Entry)) {
		return .Entries
	}
	if !image_ok(v.strip, .Strip) {
		return .Image
	}
	gauges := 0
	for i in 0 ..< n {
		e := v.entries[i]
		if !valid_text(e.id, MAX_LABEL, true) {
			return .Id
		}
		for j in 0 ..< i {
			if v.entries[j].id == e.id {
				return .Id
			}
		}
		switch e.kind {
		case .Separator:
			if i == 0 || i == n - 1 || v.entries[i - 1].kind == .Separator {
				return .Separator
			}
			if len(e.label) != 0 || e.enabled || e.checked || !image_absent(e.image) {
				return .Separator
			}
		case .Text, .Gauge, .Command, .Check:
			if !valid_text(e.label, MAX_LABEL, true) {
				return .Text
			}
			if (e.kind == .Text || e.kind == .Gauge) && e.enabled {
				return .Flags
			}
			if e.kind == .Gauge {
				gauges += 1
				if gauges > MAX_GAUGES || !image_ok(e.image, .Gauge) {
					return .Image
				}
			} else if !image_ok(e.image, .None) {
				return .Image
			}
		case:
			return .Kind
		}
	}
	return .None
}

// Entries that reach the native menu. Preferences, interval and approval text
// live in Settings. Admission uses the same predicate, so a forged id for a
// hidden entry is rejected rather than merely not displayed.
published :: proc(id: string) -> bool {
	switch id {
	case "open_dashboard", "refresh", "open_settings", "budget_summary", "quit", "system_cpu", "system_mem":
		return true
	}
	return has_prefix(id, "vendor_hdr_") || has_prefix(id, "vendor_gauge_") || has_prefix(id, "vendor_reset_")
}

@(private = "file")
has_prefix :: proc(s, prefix: string) -> bool {
	return len(s) > len(prefix) && s[:len(prefix)] == prefix
}

// Numbering: position -> id (nonzero), id -> position. Zero and out-of-range
// ids have no position; the check precedes any narrowing.
numeric_id :: proc(index: int) -> u64 {
	return u64(index) + 1
}

index_of :: proc(id: u64, count: int) -> (int, bool) {
	if id == 0 || count < 0 || id > u64(count) {
		return 0, false
	}
	return int(id - 1), true
}
