package dashboard_scene

// Text shaping, width fitting with ellipsis, and per-scene shaped-line cache.

import "core:mem"
import "core:strings"
import dst "state"
import gtext "../../vendor/gekko/text"

FONT_FAMILY :: ""
ELLIPSIS :: "…"

Align :: enum u8 {
	Left,
	Center,
	Right,
}

// One visible text run. `text` is exactly what `line` shaped. The host
// rasterizes `line` at the target scale and draws it with the pen origin on
// the baseline, clipped to `clip` (screen-space logical points).
Label :: struct {
	text:  string, // borrowed from the scene's shaped-line cache
	line:  ^gtext.Line, // borrowed from the cache, stable address
	cell:  dst.Rect_I,
	clip:  dst.Rect_I, // cell intersected with every enclosing clip and the viewport
	pen:   [2]f64, // baseline pen origin
	color: [4]f32,
	size:  f64,
}

// Labels borrow their text and shaped line from the scene cache, so only
// the list itself is owned.
label_destroy :: proc(l: ^Label, a: mem.Allocator) {
	l^ = {}
}

labels_destroy :: proc(ls: ^[dynamic]Label, a: mem.Allocator) {
	delete(ls^)
	ls^ = nil
}

@(private)
map_text :: proc(e: gtext.Error) -> Error {
	#partial switch e {
	case .None:
		return .None
	case .Allocation:
		return .Alloc
	}
	return .Text
}

// One shaped, width-fitted run. Owned by the scene cache; labels borrow it.
Shaped :: struct {
	text:  string, // owned
	line:  ^gtext.Line, // owned
	epoch: u64,
}

@(private)
shaped_destroy :: proc(sh: ^Shaped, a: mem.Allocator) {
	if sh.line != nil {
		gtext.line_destroy(sh.line)
		free(sh.line, a)
	}
	if len(sh.text) > 0 {
		delete(sh.text, a)
	}
	free(sh, a)
}

// Advance of "…" at `size`, measured once per scene and size.
@(private)
ellipsis_advance :: proc(s: ^Scene, size: f64) -> (adv: f64, err: Error) {
	for e in s.ell {
		if e.size == size {
			return e.adv, .None
		}
	}
	ell: gtext.Line
	if e := gtext.line_init(&ell, ELLIPSIS, FONT_FAMILY, size, s.allocator); e != .None {
		return 0, map_text(e)
	}
	adv = ell.metrics.advance
	gtext.line_destroy(&ell)
	if _, aerr := append(&s.ell, Ellipsis_Entry{size, adv}); aerr != nil {
		return 0, .Alloc
	}
	return adv, .None
}

@(private)
shape_key :: proc(s: ^Scene, raw: string, size: f64, width: i64) -> (key: string, ok: bool) {
	clear(&s.key_buf)
	if _, e := append_elems(&s.key_buf, ..transmute([]u8)raw); e != nil {return "", false}
	sz := transmute([8]u8)size
	wd := transmute([8]u8)width
	if _, e := append_elems(&s.key_buf, 0); e != nil {return "", false}
	if _, e := append_elems(&s.key_buf, ..sz[:]); e != nil {return "", false}
	if _, e := append_elems(&s.key_buf, ..wd[:]); e != nil {return "", false}
	return string(s.key_buf[:]), true
}

// Fit `raw` into `width` points, through the per-scene cache keyed by
// (text, size, width). The returned entry is borrowed from the cache and
// stays valid until the next successful publication that does not use it.
@(private)
fit_line :: proc(s: ^Scene, raw: string, size: f64, width: i64) -> (sh: ^Shaped, err: Error) {
	cur := s.shape_epoch + 1
	key, kok := shape_key(s, raw, size, width)
	if !kok {
		return nil, .Alloc
	}
	if found, ok := s.shapes[key]; ok {
		found.epoch = cur
		return found, .None
	}
	text, line, e := shape_fit(s, raw, size, f64(width))
	if e != .None {
		return nil, e
	}
	a := s.allocator
	entry, nerr := new(Shaped, a)
	if nerr != nil {
		delete(text, a)
		gtext.line_destroy(line)
		free(line, a)
		return nil, .Alloc
	}
	entry^ = Shaped{text, line, cur}
	owned_key, kerr := strings.clone(key, a)
	if kerr != nil {
		shaped_destroy(entry, a)
		return nil, .Alloc
	}
	if _, merr := map_insert(&s.shapes, owned_key, entry); merr != nil {
		delete(owned_key, a)
		shaped_destroy(entry, a)
		return nil, .Alloc
	}
	return entry, .None
}

// Drop every cached run the just-published frame did not use.
@(private)
shapes_evict :: proc(s: ^Scene) {
	cur := s.shape_epoch + 1
	s.shape_epoch = cur
	clear(&s.evict)
	for k, v in s.shapes {
		if v.epoch != cur {
			// stage_and_commit reserved room for every cached entry.
			if _, e := append(&s.evict, k); e != nil {break}
		}
	}
	for k in s.evict {
		old_key, v := delete_key(&s.shapes, k)
		delete(old_key, s.allocator)
		shaped_destroy(v, s.allocator)
	}
}

@(private)
shapes_destroy :: proc(s: ^Scene) {
	for k, v in s.shapes {
		delete(k, s.allocator)
		shaped_destroy(v, s.allocator)
	}
	delete(s.shapes)
	delete(s.ell)
	delete(s.key_buf)
	delete(s.evict)
}

// Shape and fit one run. Over-wide text is cut at the last safe caret stop
// that leaves room for an ellipsis, then remeasured. Returns an owned final
// string and its owned shaped line.
@(private)
shape_fit :: proc(sc: ^Scene, raw: string, size, max_w: f64) -> (final: string, line: ^gtext.Line, err: Error) {
	a := sc.allocator
	ln, aerr := new(gtext.Line, a)
	if aerr != nil {
		return "", nil, .Alloc
	}
	if e := gtext.line_init(ln, raw, FONT_FAMILY, size, a); e != .None {
		free(ln, a)
		return "", nil, map_text(e)
	}
	if ln.metrics.advance <= max_w {
		c, cerr := strings.clone(raw, a)
		if cerr != nil {
			gtext.line_destroy(ln)
			free(ln, a)
			return "", nil, .Alloc
		}
		return c, ln, .None
	}
	ell_adv, eerr := ellipsis_advance(sc, size)
	if eerr != .None {
		gtext.line_destroy(ln)
		free(ln, a)
		return "", nil, eerr
	}
	stops := gtext.line_stops(ln)
	best: string
	var_line: ^gtext.Line
	next := len(stops) - 1
	for next >= -1 {
		k := next
		next -= 1
		b := 0 if k < 0 else stops[k].byte_offset
		if k >= 0 && stops[k].primary + ell_adv > max_w {
			continue
		}
		cand, cerr := strings.concatenate({raw[:b], ELLIPSIS}, a)
		if cerr != nil {
			gtext.line_destroy(ln)
			free(ln, a)
			return "", nil, .Alloc
		}
		cl, nerr := new(gtext.Line, a)
		if nerr != nil {
			delete(cand, a)
			gtext.line_destroy(ln)
			free(ln, a)
			return "", nil, .Alloc
		}
		if e := gtext.line_init(cl, cand, FONT_FAMILY, size, a); e != .None {
			free(cl, a)
			delete(cand, a)
			gtext.line_destroy(ln)
			free(ln, a)
			return "", nil, map_text(e)
		}
		if cl.metrics.advance <= max_w || k < 0 {
			best = cand
			var_line = cl
			break
		}
		gtext.line_destroy(cl)
		free(cl, a)
		delete(cand, a)
	}
	gtext.line_destroy(ln)
	free(ln, a)
	return best, var_line, .None
}

