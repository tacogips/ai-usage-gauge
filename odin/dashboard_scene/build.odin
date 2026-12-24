package dashboard_scene

// Private frame construction. Everything fallible (shaping, formatting, ID
// registry additions, command descriptions) is staged here into owned lists
// before any ui.begin_frame, so a failure publishes nothing. All geometry is
// integral logical points from the state package.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import po "panel_order"
import dst "state"
import uw "../usage_windows"
import gtext "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

FONT_FAMILY :: ""
SIZE_TITLE :: 20.0
SIZE_VALUE :: 18.0
SIZE_BODY :: 13.0
SIZE_SMALL :: 11.0
ELLIPSIS :: "…"
BADGE_W :: 36
BADGE_GAP :: 4

Color :: ui.Color

C_BG :: Color{0.965, 0.969, 0.976, 1}
C_CARD :: Color{1, 1, 1, 1}
C_TEXT :: Color{0.12, 0.14, 0.19, 1}
C_MUTED :: Color{0.36, 0.40, 0.45, 1}
C_WHITE :: Color{1, 1, 1, 1}
C_TEAL :: Color{0.06, 0.62, 0.60, 1}
C_INDIGO :: Color{0.31, 0.27, 0.90, 1}
C_BTN :: Color{0.88, 0.90, 0.94, 1}
C_BTN_ON :: Color{0.11, 0.29, 0.35, 1}
C_PLOT :: Color{0.92, 0.94, 0.97, 1}
C_GRID :: Color{0.70, 0.74, 0.80, 1}
C_PIN :: Color{0.07, 0.09, 0.15, 1}
C_FOCUS :: Color{0.15, 0.39, 0.92, 1}

SWATCHES := [6]Color {
	{0.06, 0.62, 0.60, 1},
	{0.31, 0.27, 0.90, 1},
	{0.85, 0.35, 0.20, 1},
	{0.55, 0.65, 0.10, 1},
	{0.70, 0.20, 0.55, 1},
	{0.25, 0.45, 0.75, 1},
}

// Bright ink is composited over dark panels, never over a bare blur.
RESIDENT_MUTED :: DIM
RESIDENT_TEAL :: MINT
RESIDENT_HOVER :: Color{1,0.72,0.24,1}
RESIDENT_SWATCHES := [6]Color{MINT,LILAC,{1,0.58,0.37,1},{0.72,0.88,0.33,1},{1,0.57,0.84,1},{0.38,0.77,1,1}}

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

// ------------------------------------------------------------- ID registry

Reg_Kind :: enum u8 {
	Range,
	Provider,
	Day,
}

// One semantic identity. IDs are nonzero, monotonic and never recycled.
Reg_Entry :: struct {
	kind:   Reg_Kind,
	metric: dst.Metric,
	ord:    i64, // range index, provider (-1 for All) or UTC date ordinal
	name:   string, // owned full provider key
	id:     ui.ID,
}

// ------------------------------------------------------------------ builder

Op_Kind :: enum u8 {
	Fill,
	Target,
	Push,
	Pop,
}

Op :: struct {
	kind:  Op_Kind,
	rect:  ui.Rect,
	color: Color,
	id:    ui.ID,
}

Builder :: struct {
	s:        ^Scene,
	a:        mem.Allocator,
	st:       dst.State,
	src:      ^Source_Data,
	mode:     dst.Mode,
	l:        dst.Layout,
	sy:       i64,
	vp:       dst.Rect_I,
	ops:      [dynamic]Op,
	labels:   [dynamic]Label,
	temps:    [dynamic]string,
	err:      Error,
	resident:   bool,
	quads:      int, // Fill and Target ops emitted so far (one quad each)
	has_multi:  bool,
	multi_view: View_Data,
}

// True once the frame has used most of the scene's quad budget. Decorative
// shapes then fall back to cheaper forms so projection still fits.
@(private)
b_tight :: proc(b: ^Builder) -> bool {
	budget := b.s.quad_budget
	return budget > 0 && b.quads * 4 >= budget * 3
}

@(private)
b_muted :: proc(b: ^Builder) -> Color {
	return DIM if b.resident else C_MUTED
}

@(private)
b_teal :: proc(b: ^Builder) -> Color {
	return MINT if b.resident else C_TEAL
}

@(private)
b_swatch :: proc(b: ^Builder, j: int) -> Color {
	if j >= 0 && j < len(b.src.catalog_colors) && b.src.catalog_colors[j][3] != 0 {
		return b.src.catalog_colors[j]
	}
	if b.resident {
		return RESIDENT_SWATCHES[j % len(RESIDENT_SWATCHES)]
	}
	return SWATCHES[j % len(SWATCHES)]
}

@(private)
b_fail :: proc(b: ^Builder, e: Error) {
	if b.err == .None {
		b.err = e
	}
}

@(private)
rect_intersect :: proc(a, c: dst.Rect_I) -> (r: dst.Rect_I, ok: bool) {
	x0 := max(a.x, c.x)
	y0 := max(a.y, c.y)
	x1 := min(a.x + a.w, c.x + c.w)
	y1 := min(a.y + a.h, c.y + c.h)
	if x1 <= x0 || y1 <= y0 {
		return {}, false
	}
	return dst.Rect_I{x0, y0, x1 - x0, y1 - y0}, true
}

@(private)
to_ui :: proc(r: dst.Rect_I) -> ui.Rect {
	return ui.Rect{f32(r.x), f32(r.y), f32(r.w), f32(r.h)}
}

@(private)
fmts :: proc(b: ^Builder, format: string, args: ..any) -> string {
	if b.err != .None {
		return ""
	}
	// Format on the stack, then clone with the scene allocator so an
	// allocation failure is always detected.
	buf: [512]u8
	formatted := fmt.bprintf(buf[:], format, ..args)
	s, cerr := strings.clone(formatted, b.a)
	if cerr != nil || len(s) == 0 {
		b_fail(b, .Alloc)
		return ""
	}
	if _, aerr := append(&b.temps, s); aerr != nil {
		delete(s, b.a)
		b_fail(b, .Alloc)
		return ""
	}
	return s
}

@(private)
join_temp :: proc(b: ^Builder, prefix, value: string) -> string {
	if b.err != .None { return "" }
	// The prefix must not make an otherwise admissible provider exceed the
	// text API limit. Keep the catalog key intact and cut only this display
	// input, at a UTF-8 boundary; normal fitting supplies the ellipsis.
	limit := gtext.MAX_TEXT_BYTES - len(prefix)
	display_value := value
	if len(value) > limit {
		for limit > 0 && (value[limit] & 0xc0) == 0x80 { limit -= 1 }
		display_value = value[:limit]
	}
	s, err := strings.concatenate({prefix, display_value}, b.a)
	if err != nil { b_fail(b, .Alloc); return "" }
	if _, aerr := append(&b.temps, s); aerr != nil {
		delete(s, b.a)
		b_fail(b, .Alloc)
		return ""
	}
	return s
}

@(private)
usd_exact :: proc(b: ^Builder, d: uw.Decimal) -> string {
	if b.err != .None {
		return ""
	}
	s, e := uw.decimal_to_string(d, b.a)
	if e != .None {
		b_fail(b, .Alloc)
		return ""
	}
	if _, aerr := append(&b.temps, s); aerr != nil {
		delete(s, b.a)
		b_fail(b, .Alloc)
		return ""
	}
	return fmts(b, "$%s", s)
}

@(private)
usd :: proc(b: ^Builder, d: uw.Decimal) -> string {
	if b.err != .None {
		return ""
	}
	if b.resident {
		return usd_short(b, d, false)
	}
	return usd_exact(b, d)
}

// Dollar amount rounded half up to cents, with K or M for large values so
// narrow gutters and cards never truncate the figure that matters.
@(private)
usd_short :: proc(b: ^Builder, d: uw.Decimal, compact: bool) -> string {
	if b.err != .None {
		return ""
	}
	if !uw.decimal_valid(d) || d.scale > 28 {
		b_fail(b, .Malformed)
		return ""
	}
	cents := d.mag
	if d.scale > 2 {
		div := u128(1)
		for _ in 0 ..< d.scale - 2 {div *= 10}
		q, rem := cents / div, cents % div
		if rem * 2 >= div {q += 1}
		cents = q
	} else {
		for _ in 0 ..< 2 - d.scale {cents *= 10}
	}
	sign := "-" if d.neg && cents != 0 else ""
	whole, frac := cents / 100, cents % 100
	if compact && whole >= 1_000_000 {
		return fmts(b, "%s$%d.%02dM", sign, whole / 1_000_000, (whole % 1_000_000) / 10_000)
	}
	if compact && whole >= 10_000 {
		return fmts(b, "%s$%d.%02dK", sign, whole / 1000, (whole % 1000) / 10)
	}
	return fmts(b, "%s$%d.%02d", sign, whole, frac)
}

@(private)
op :: proc(b: ^Builder, o: Op) {
	if b.err != .None {
		return
	}
	if _, aerr := append(&b.ops, o); aerr != nil {
		b_fail(b, .Alloc)
	}
	if o.kind == .Fill || o.kind == .Target {
		b.quads += 1
	}
}

@(private)
b_fill :: proc(b: ^Builder, r: dst.Rect_I, c: Color) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	op(b, Op{kind = .Fill, rect = to_ui(r), color = c})
}

@(private)
b_target :: proc(b: ^Builder, r: dst.Rect_I, id: ui.ID, c: Color) {
	op(b, Op{kind = .Target, rect = to_ui(r), color = c, id = id})
}

@(private)
b_push :: proc(b: ^Builder, r: dst.Rect_I) {
	op(b, Op{kind = .Push, rect = to_ui(r)})
}

@(private)
b_pop :: proc(b: ^Builder) {
	op(b, Op{kind = .Pop})
}

@(private)
b_ring :: proc(b: ^Builder, r: dst.Rect_I, t: i64, c: Color) {
	b_fill(b, dst.Rect_I{r.x, r.y, r.w, t}, c)
	b_fill(b, dst.Rect_I{r.x, r.y + r.h - t, r.w, t}, c)
	b_fill(b, dst.Rect_I{r.x, r.y + t, t, r.h - 2 * t}, c)
	b_fill(b, dst.Rect_I{r.x + r.w - t, r.y + t, t, r.h - 2 * t}, c)
}

@(private)
b_label :: proc(b: ^Builder, raw: string, cell, clip: dst.Rect_I, size: f64, color: Color, align: Align) {
	color := INK if b.resident && color == C_TEXT else color
	if b.err != .None || len(raw) == 0 || cell.w <= 0 || cell.h <= 0 {
		return
	}
	vis, ok := rect_intersect(cell, clip)
	if ok {
		vis, ok = rect_intersect(vis, b.vp)
	}
	if !ok {
		return
	}
	sh, e := fit_line(b.s, raw, size, cell.w)
	if e != .None {
		b_fail(b, e)
		return
	}
	m := gtext.line_metrics(sh.line)
	pen_x: f64
	switch align {
	case .Left:
		pen_x = f64(cell.x)
	case .Center:
		pen_x = gtext.centered_pen_x(m, f64(cell.x) + f64(cell.w) / 2)
	case .Right:
		pen_x = f64(cell.x + cell.w) - m.advance
	}
	lab := Label {
		text  = sh.text,
		line  = sh.line,
		cell  = cell,
		clip  = vis,
		pen   = {pen_x, gtext.baseline_y(m, f64(cell.y), f64(cell.h))},
		color = {color[0], color[1], color[2], color[3]},
		size  = size,
	}
	if _, aerr := append(&b.labels, lab); aerr != nil {
		b_fail(b, .Alloc)
	}
}

@(private)
reg_int_key :: proc(kind: Reg_Kind, metric: dst.Metric, ord: i64) -> i64 {
	return (ord * 2 + i64(metric)) * 4 + i64(kind)
}

// Named providers are keyed by name alone: their catalog position is not
// part of the identity because target_of_id resolves them by name.
@(private)
reg_named :: proc(e: Reg_Entry) -> bool {
	return e.kind == .Provider && e.ord >= 0
}

@(private)
reg_unmap :: proc(s: ^Scene, e: Reg_Entry) {
	delete_key(&s.reg_idx, e.id)
	if reg_named(e) {
		delete_key(&s.reg_name, e.name)
	} else {
		delete_key(&s.reg_int, reg_int_key(e.kind, e.metric, e.ord))
	}
}

// Find or add the semantic ID in O(1). Additions are rolled back by the
// scene on failure.
@(private)
reg_id :: proc(b: ^Builder, kind: Reg_Kind, metric: dst.Metric, ord: i64, name: string) -> ui.ID {
	if b.err != .None {
		return ui.NO_ID
	}
	s := b.s
	probe := Reg_Entry{kind = kind, metric = metric, ord = ord, name = name}
	if reg_named(probe) {
		if id, ok := s.reg_name[name]; ok {
			return id
		}
	} else if id, ok := s.reg_int[reg_int_key(kind, metric, ord)]; ok {
		return id
	}
	if s.next_id == max(u64) {
		b_fail(b, .Ids)
		return ui.NO_ID
	}
	cname, ok := uw.clone_string(name, s.allocator)
	if !ok {
		b_fail(b, .Alloc)
		return ui.NO_ID
	}
	id := ui.ID(s.next_id)
	entry := Reg_Entry{kind, metric, ord, cname, id}
	if _, aerr := append(&s.reg, entry); aerr != nil {
		uw.delete_string(cname, s.allocator)
		b_fail(b, .Alloc)
		return ui.NO_ID
	}
	_, ierr := map_insert(&s.reg_idx, id, len(s.reg) - 1)
	kerr: mem.Allocator_Error
	if ierr == nil {
		if reg_named(entry) {
			_, kerr = map_insert(&s.reg_name, cname, id)
		} else {
			_, kerr = map_insert(&s.reg_int, reg_int_key(kind, metric, ord), id)
		}
	}
	if ierr != nil || kerr != nil {
		delete_key(&s.reg_idx, id)
		pop(&s.reg)
		uw.delete_string(cname, s.allocator)
		b_fail(b, .Alloc)
		return ui.NO_ID
	}
	s.next_id += 1
	return id
}

@(private)
abs_to_screen :: proc(b: ^Builder, r: dst.Rect_I) -> dst.Rect_I {
	return dst.Rect_I{r.x, r.y - b.sy, r.w, r.h}
}

// ------------------------------------------------------------- composition

Frame :: struct {
	ops:    [dynamic]Op,
	labels: [dynamic]Label,
}

// The frame's lists are scene-owned reusable buffers: return them.
frame_release :: proc(s: ^Scene, f: ^Frame) {
	clear(&f.ops)
	s.ops_buf = f.ops
	f.ops = nil
	clear(&f.labels)
	s.labels_spare = f.labels
	f.labels = nil
}

// Compose the complete frame for (state, source). The registry may grow; the
// caller rolls it back when this or the publication fails.
build_frame :: proc(s: ^Scene, st: dst.State, src: ^Source_Data, reason: string) -> (f: Frame, err: Error) {
	a := s.allocator
	b := Builder {
		s        = s,
		a        = a,
		st       = st,
		src      = src,
		vp       = dst.Rect_I{0, 0, st.vp.w, st.vp.h},
		resident = s.resident,
	}
	alloc_err: mem.Allocator_Error
	// Reuse the scene's buffers across frames; they are returned by
	// frame_release or on the error path below.
	b.ops, s.ops_buf = s.ops_buf, nil
	b.labels, s.labels_spare = s.labels_spare, nil
	clear(&b.ops)
	clear(&b.labels)
	if b.ops.allocator.procedure == nil {
		b.ops, alloc_err = make([dynamic]Op, 0, 64, a)
		if alloc_err != nil {
			return {}, .Alloc
		}
	}
	if b.labels.allocator.procedure == nil {
		b.labels, alloc_err = make([dynamic]Label, 0, 32, a)
		if alloc_err != nil {
			s.ops_buf = b.ops
			return {}, .Alloc
		}
	}
	b.temps, alloc_err = make([dynamic]string, 0, 32, a)
	if alloc_err != nil {
		s.ops_buf, s.labels_spare = b.ops, b.labels
		return {}, .Alloc
	}
	b.mode = dst.mode_of(st, source_info(src))
	defer {
		for t in b.temps {
			delete(t, a)
		}
		delete(b.temps)
		if b.multi_view.rows != nil {
			delete(b.multi_view.rows, a)
		}
		if b.multi_view.subday_buckets != nil {
			delete(b.multi_view.subday_buckets, a)
		}
	}
	if b.mode == .Normal && src != nil && has_multi_select(s) {
		P := len(src.catalog)
		all_v := &src.views[view_index(P, st.range, 0)]
		mv: View_Data
		mv.row_base = 0
		mv.subday_start_secs = all_v.subday_start_secs
		mv.subday_step_secs = all_v.subday_step_secs
		if P > 0 {
			rows, rerr := make([]Summary, P, a)
			if rerr != nil {
				s.ops_buf, s.labels_spare = b.ops, b.labels
				return {}, .Alloc
			}
			mv.rows = rows
		}
		if len(all_v.subday_buckets) > 0 {
			sb, serr := make([]Summary, len(all_v.subday_buckets), a)
			if serr != nil {
				if mv.rows != nil { delete(mv.rows, a) }
				s.ops_buf, s.labels_spare = b.ops, b.labels
				return {}, .Alloc
			}
			mv.subday_buckets = sb
		}
		for j in 0 ..< min(P, 64) {
			if !is_provider_selected(s, st, j) { continue }
			sv := &src.views[view_index(P, st.range, i64(j) + 1)]
			_ = summary_merge(&mv.total, sv.total)
			for d in 0 ..< DAYS {
				_ = summary_merge(&mv.days[d], sv.days[d])
			}
			if len(sv.rows) > 0 && j < len(mv.rows) {
				mv.rows[j] = sv.rows[0]
			}
			for bi in 0 ..< min(len(sv.subday_buckets), len(mv.subday_buckets)) {
				_ = summary_merge(&mv.subday_buckets[bi], sv.subday_buckets[bi])
			}
		}
		mv.empty = !mv.total.present
		b.multi_view = mv
		b.has_multi = true
	}
	if !b.resident {
		b_fill(&b, b.vp, C_BG)
	}
	switch b.mode {
	case .Undersized:
		compose_undersized(&b)
	case .Loading:
		if b.resident { glass_panel(&b, {8,8,b.vp.w-16,128}) }
		compose_header(&b, false)
		compose_message(&b, "Loading usage…", b_muted(&b))
	case .Error:
		if b.resident { glass_panel(&b, {8,8,b.vp.w-16,128}) }
		compose_header(&b, false)
		compose_message(&b, reason, C_TEXT)
	case .Empty, .Normal:
		l, _ := dst.layout_compute(st.vp.w, st.vp.h, dst.visible_provider_count(st, source_info(src)), b.resident, st.subscriptions, st.order, b.mode == .Empty, st.sidebar_folded, st.collapsed)
		b.l = l
		b.sy = st.sy
		if l.sidebar {
			compose_sidebar(&b)
		} else {
			if b.resident { glass_panel(&b, {8,8,b.vp.w-16,l.content_h-16}) }
			compose_header(&b, true)
			compose_controls(&b)
		}
		if b.mode == .Empty {
			if l.sidebar && !b_collapsed(&b, .Overview) {overview(&b)}
			compose_empty(&b)
			compose_collapse_buttons(&b)
		} else {
			if !b_collapsed(&b, .Overview) {compose_cards(&b)}
			if !b_collapsed(&b, .Charts) {
				compose_chart(&b, 0)
				compose_chart(&b, 1)
			}
			if !b_collapsed(&b, .Detail) {
				compose_detail(&b)
				compose_breakdown(&b)
			}
			compose_collapse_buttons(&b)
			if b.resident && !b_collapsed(&b, .Charts) {
				compose_hover_tooltip(&b)
			}
		}
	}
	if b.err != .None {
		clear(&b.ops)
		clear(&b.labels)
		s.ops_buf, s.labels_spare = b.ops, b.labels
		return {}, b.err
	}
	return Frame{ops = b.ops, labels = b.labels}, .None
}

@(private)
b_collapsed :: proc(b: ^Builder, p: po.Panel) -> bool {
	return b.l.sidebar && p in b.st.collapsed
}

// Drawn after every panel body so no body covers its own button.
@(private)
compose_collapse_buttons :: proc(b: ^Builder) {
	if !b.l.sidebar {return}
	for id in po.DEFAULT {
		section := b.l.sections[id]
		if section.w == 0 || b.mode == .Empty && (id == .Charts || id == .Detail) {continue}
		slot := dst.collapse_slot(section)
		rounded(b, abs_to_screen(b, slot), BUTTON_RADIUS, BUTTON)
		panel_text(b, "+" if id in b.st.collapsed else "−", slot, 15, INK, .Center)
	}
}

@(private)
compose_undersized :: proc(b: ^Builder) {
	cell := dst.Rect_I{8, 8, b.vp.w - 16, b.vp.h - 16}
	if cell.w <= 0 || cell.h <= 0 {
		cell = b.vp
	}
	if b.resident { glass_panel(b, cell) }
	b_label(b, "Resize to 320 × 200", cell, b.vp, SIZE_BODY, C_TEXT, .Left)
}

@(private)
compose_header :: proc(b: ^Builder, with_span: bool) {
	w := b.vp.w
	cw := max(1, w - 2 * dst.MARGIN)
	title := dst.Rect_I{dst.MARGIN, dst.MARGIN, cw, dst.TITLE_H}
	b_label(b, "Usage overview", abs_to_screen(b, title), b.vp, SIZE_TITLE, C_TEXT, .Left)
	if with_span && b.src != nil {
		n := dst.days_in_range(b.st.range)
		first := b.src.dates[DAYS - int(n)]
		last := b.src.dates[DAYS - 1]
		span := fmts(
			b,
			"%04d-%02d-%02d – %04d-%02d-%02d UTC",
			first.year,
			first.month,
			first.day,
			last.year,
			last.month,
			last.day,
		)
		cell := dst.Rect_I{dst.MARGIN, dst.MARGIN + dst.TITLE_H, cw, dst.SPAN_H}
		b_label(b, span, abs_to_screen(b, cell), b.vp, SIZE_BODY, b_muted(b), .Left)
	}
}

@(private)
compose_message :: proc(b: ^Builder, msg: string, c: Color) {
	cw := max(1, b.vp.w - 2 * dst.MARGIN)
	cell := dst.Rect_I{dst.MARGIN, 96, cw, 24}
	b_label(b, msg, cell, b.vp, SIZE_BODY, c, .Left)
}

@(private)
compose_empty :: proc(b: ^Builder) {
	cell := dst.Rect_I{b.l.left, b.l.cards_top, b.l.cw, 24}
	if b.l.sidebar {r := b.l.sections[.Overview]; cell = {r.x+124,r.y+14,r.w-196,24}}
	msg := "No usage for these filters"
	if b.src.status_note_len > 0 {msg = join_temp(b, "No usage for these filters  ·  ", string(b.src.status_note[:b.src.status_note_len]))}
	b_label(b, msg, abs_to_screen(b, cell), b.vp, SIZE_BODY, b_muted(b), .Left)
}

@(private)
control :: proc(b: ^Builder, slot: dst.Rect_I, id: ui.ID, selected: bool, focused: bool, badge: string, name: string) {
	r := abs_to_screen(b, slot)
	b_target(b, r, id, C_BTN_ON if selected else (BUTTON if b.resident else C_BTN))
	fg := C_WHITE if selected else C_TEXT
	if len(badge) > 0 {
		b_label(b, badge, dst.Rect_I{r.x + 6, r.y + 4, BADGE_W, r.h - 8}, r, SIZE_BODY, fg, .Left)
		nx := r.x + 6 + BADGE_W + BADGE_GAP
		b_label(b, name, dst.Rect_I{nx, r.y + 4, r.x + r.w - 6 - nx, r.h - 8}, r, SIZE_BODY, fg, .Left)
	} else {
		b_label(b, name, dst.Rect_I{r.x + 6, r.y + 4, r.w - 12, r.h - 8}, r, SIZE_BODY, fg, .Center)
	}
	if focused {
		b_ring(b, r, 2, C_FOCUS)
		if b.resident && selected {
			// C_FOCUS on the dark selected fill is only 1.88:1; add a light
			// inner stroke (C_WHITE on C_BTN_ON is 9.66:1) inside the ring.
			b_ring(b, dst.Rect_I{r.x + 2, r.y + 2, r.w - 4, r.h - 4}, 2, C_WHITE)
		}
	}
}

@(private)
compose_controls :: proc(b: ^Builder) {
	names := [3]string{"Today", "7 days", "30 days"}
	for i in i64(0) ..< dst.RANGES {
		id := reg_id(b, .Range, .Cost, i, "")
		control(b, dst.range_slot(b.l, i), id, i64(b.st.range) == i, b.st.focus == dst.Focus{.Range, i}, "", names[i])
	}
	all_id := reg_id(b, .Provider, .Cost, -1, "")
	control(b, dst.provider_slot(b.l, 0), all_id, b.st.provider == 0, b.st.focus == dst.Focus{.Provider, 0}, "", "All providers")
	for j in 0 ..< len(b.src.catalog) {
		key := b.src.catalog[j]
		id := reg_id(b, .Provider, .Cost, i64(j), key)
		badge := fmts(b, "[%d]", j + 1)
		i := i64(j) + 1
		control(b, dst.provider_slot(b.l, i), id, b.st.provider == i, b.st.focus == dst.Focus{.Provider, i}, badge, key)
	}
}

@(private)
current_view :: proc(b: ^Builder) -> ^View_Data {
	if b.has_multi {
		return &b.multi_view
	}
	P := len(b.src.catalog)
	return &b.src.views[view_index(P, b.st.range, b.st.provider)]
}

// Only overview labels are rounded. Preserve exact values for detail and breakdown.
@(private)
token_label :: proc(b: ^Builder, value: u64) -> string {
	n := dst.compact_tokens(value)
	if n.suffix == "" {
		return fmts(b, "%d", n.whole)
	}
	return fmts(b, "%d.%d%s", n.whole, n.fraction, n.suffix)
}

@(private)
compose_cards :: proc(b: ^Builder) {
	if b.l.sidebar { overview(b); return }
	v := current_view(b)
	titles := [4]string{"Cost", "Total tokens", "Input / output", "Cache read / creation"}
	for i in i64(0) ..< dst.CARDS {
		r := abs_to_screen(b, dst.card_slot(b.l, i))
		card_fill(b, r)
		value: string
		switch i {
		case 0:
			value = usd(b, v.total.t.cost)
		case 1:
			value = token_label(b, v.total.tokens)
		case 2:
			value = fmts(b, "%s / %s", token_label(b, v.total.t.input), token_label(b, v.total.t.output))
		case:
			value = fmts(b, "%s / %s", token_label(b, v.total.t.read), token_label(b, v.total.t.creation))
		}
		b_label(b, titles[i], dst.Rect_I{r.x + 10, r.y + 8, r.w - 20, 16}, r, SIZE_SMALL, b_muted(b), .Left)
		b_label(b, value, dst.Rect_I{r.x + 10, r.y + 28, r.w - 20, 28}, r, SIZE_VALUE, C_TEXT, .Left)
	}
}

@(private)
compose_chart :: proc(b: ^Builder, ci: int) {
	v := current_view(b)
	metric := dst.Metric.Cost if ci == 0 else dst.Metric.Tokens
	color := b_teal(b) if ci == 0 else (LILAC if b.resident else C_INDIGO)
	n := dst.days_in_range(b.st.range)
	plot_doc := b.l.plot[ci]
	plot := abs_to_screen(b, plot_doc)
	title := dst.Rect_I{plot_doc.x-dst.GUTTER, b.l.chart_top[ci], plot_doc.w+dst.GUTTER, dst.CHART_TITLE_H}
	// The first chart's title stops short of the panel's collapse button.
	if b.l.sidebar && ci == 0 {title.w -= 56}
	// Sub-day granularity (15m / 1h / 6h) rendering when active.
	if b.src.granularity != .Daily && len(v.subday_buckets) > 0 {
		compose_subday_chart(b, ci, v, color, plot_doc, plot, title)
		return
	}
	heading := "Daily cost (USD)" if ci == 0 else "Daily tokens"
	if b.resident && b.st.hover.kind == .Day && b.st.hover.metric == metric {
		i := int(b.st.hover.index)
		date := b.src.dates[DAYS-int(n)+i]
		value := usd(b,v.days[i].t.cost) if ci == 0 else token_label(b,v.days[i].tokens)
		heading = fmts(b,"%02d/%02d  ·  %s",date.month,date.day,value)
	}
	b_label(b,heading,abs_to_screen(b,title),b.vp,SIZE_BODY,C_TEXT,.Left)
	b_fill(b, plot, PLOT_DARK if b.resident else C_PLOT)
	b_fill(b, dst.Rect_I{plot.x, plot.y + plot.h, plot.w, 1}, C_GRID)

	// Per-chart peak over the displayed days.
	peak_cost: uw.Decimal
	peak_tok: u64
	for i in 0 ..< int(n) {
		if uw.decimal_cmp(v.days[i].t.cost, peak_cost) > 0 {
			peak_cost = v.days[i].t.cost
		}
		peak_tok = max(peak_tok, v.days[i].tokens)
	}
	gutter := dst.Rect_I{plot.x-dst.GUTTER, plot.y, dst.GUTTER - 6, 16}
	peak_label := usd_short(b, peak_cost, true) if ci == 0 else token_label(b, peak_tok)
	axis_ink := Color{0.82, 0.85, 0.90, 1} if b.resident else b_muted(b)
	if b.resident {
		grid := Color{1, 1, 1, 0.08}
		b_fill(b, dst.Rect_I{plot.x, plot.y, plot.w, 1}, grid)
		b_fill(b, dst.Rect_I{plot.x, plot.y + plot.h / 2, plot.w, 1}, grid)
		mid_cost := mid_cost_of(peak_cost)
		mid_label := usd_short(b, mid_cost, true) if ci == 0 else token_label(b, peak_tok / 2)
		mid_rect := dst.Rect_I{plot.x - dst.GUTTER, plot.y + plot.h / 2 - 8, dst.GUTTER - 6, 16}
		b_label(b, mid_label, mid_rect, mid_rect, SIZE_SMALL, axis_ink, .Right)
	}
	b_label(b, peak_label, gutter, gutter, SIZE_SMALL, axis_ink, .Right)
	zero := dst.Rect_I{plot.x-dst.GUTTER, plot.y + plot.h - 16, dst.GUTTER - 6, 16}
	b_label(b, "$0" if (b.resident && ci == 0) else "0", zero, zero, SIZE_SMALL, axis_ink, .Right)

	hw := dst.history_width(plot_doc.w, n, b.resident)
	step := max(i64(1), (56 + (hw / n) - 1) / (hw / n))
	tick_clip := dst.Rect_I{plot.x, plot.y + plot.h, plot.w, dst.CHART_TICK_H}
	P := len(b.src.catalog)
	b_push(b, plot)
	for i in i64(0) ..< n {
		x0, x1, ok := dst.column_span(i, n, hw)
		if !ok {
			continue
		}
		sx := plot.x - b.st.sx
		col := dst.Rect_I{sx + x0, plot.y, x1 - x0, plot.h}
		if b.resident && b.st.hover.kind == .Day && b.st.hover.metric == metric && b.st.hover.index == i {
			b_fill(b, col, Color{1, 1, 1, 0.07})
		}
		var_len: i64
		bok: bool
		d := v.days[i]
		if ci == 0 {
			var_len, bok = dst.bar_len(dst.PLOT_H, d.t.cost.mag, d.t.cost.scale, peak_cost.mag, peak_cost.scale)
		} else {
			var_len, bok = dst.bar_len(dst.PLOT_H, u128(d.tokens), 0, u128(peak_tok), 0)
		}
		if !bok {
			b_fail(b, .Inconsistent)
			break
		}
		if var_len > 0 {
			ordinal := b.src.first_ordinal + (DAYS - n) + i
			id := reg_id(b, .Day, metric, ordinal, "")
			bar := dst.Rect_I{col.x, plot.y + plot.h - var_len, col.w, var_len}
			if b.resident && bar.w > 48 {
				bar.x += (bar.w-48)/2
				bar.w = 48
			}
			if b.resident && P > 0 {
				if b.st.provider > 0 {
					b_target(b, bar, id, b_swatch(b, int(b.st.provider) - 1))
				} else {
					b_target(b, bar, id, color)
					draw_stacked_segments(b, bar, ci, int(i), false, P, peak_cost, peak_tok)
				}
			} else {
				b_target(b, bar, id, color)
			}
			if b.resident && col.w >= 44 {
				val_lbl := usd_short(b, d.t.cost, true) if ci == 0 else token_label(b, d.tokens)
				ly := bar.y - 16
				if ly < plot.y + 2 { ly = bar.y + 2 }
				lrect := dst.Rect_I{col.x, ly, col.w, 14}
				b_label(b, val_lbl, lrect, plot, 10, INK, .Center)
			}
		}
		if b.st.pin == i {
			b_ring(b, col, 2, Color{0.99, 0.82, 0.45, 1} if b.resident else C_PIN)
		}
		if b.st.focus.kind == .Day && b.st.cursor == i {
			b_ring(b, dst.Rect_I{col.x + 2, col.y + 2, col.w - 4, col.h - 4}, 2, C_FOCUS)
		}
	}
	b_pop(b)
	for i in i64(0) ..< n {
		if (n - 1 - i) % step != 0 {
			continue
		}
		a := dst.col_edge(i, n, hw)
		c := dst.col_edge(i + 1, n, hw)
		date := b.src.dates[DAYS - int(n) + int(i)]
		tick := fmts(b, "%02d-%02d", date.month, date.day)
		if b.resident && c-a < 44 {
			tick = fmts(b, "%02d", date.day)
			a -= 10
			c += 10
		}
		cell := dst.Rect_I{plot.x - b.st.sx + a, plot.y + plot.h + 2, c - a, 18}
		if b.resident && (cell.x+cell.w/2 < plot.x+8 || cell.x+cell.w/2 > plot.x+plot.w-8) { continue }
		b_label(b, tick, cell, tick_clip, SIZE_SMALL, b_muted(b), .Center)
	}
}

@(private)
compose_subday_chart :: proc(b: ^Builder, ci: int, v: ^View_Data, color: Color, plot_doc, plot, title: dst.Rect_I) {
	gran_label := "15m" if b.src.granularity == .Min15 else ("1h" if b.src.granularity == .Hourly else "6h")
	heading := fmts(b, "%s cost (USD)", gran_label) if ci == 0 else fmts(b, "%s tokens", gran_label)
	b_label(b, heading, abs_to_screen(b, title), b.vp, SIZE_BODY, C_TEXT, .Left)
	b_fill(b, plot, PLOT_DARK if b.resident else C_PLOT)
	b_fill(b, dst.Rect_I{plot.x, plot.y + plot.h, plot.w, 1}, C_GRID)

	nb := i64(len(v.subday_buckets))
	peak_cost: uw.Decimal
	peak_tok: u64
	for i in 0 ..< int(nb) {
		if uw.decimal_cmp(v.subday_buckets[i].t.cost, peak_cost) > 0 {
			peak_cost = v.subday_buckets[i].t.cost
		}
		peak_tok = max(peak_tok, v.subday_buckets[i].tokens)
	}
	gutter := dst.Rect_I{plot.x - dst.GUTTER, plot.y, dst.GUTTER - 6, 16}
	peak_label := usd_short(b, peak_cost, true) if ci == 0 else token_label(b, peak_tok)
	axis_ink := Color{0.82, 0.85, 0.90, 1} if b.resident else b_muted(b)
	if b.resident {
		grid := Color{1, 1, 1, 0.08}
		b_fill(b, dst.Rect_I{plot.x, plot.y, plot.w, 1}, grid)
		b_fill(b, dst.Rect_I{plot.x, plot.y + plot.h / 2, plot.w, 1}, grid)
		mid_cost := mid_cost_of(peak_cost)
		mid_label := usd_short(b, mid_cost, true) if ci == 0 else token_label(b, peak_tok / 2)
		mid_rect := dst.Rect_I{plot.x - dst.GUTTER, plot.y + plot.h / 2 - 8, dst.GUTTER - 6, 16}
		b_label(b, mid_label, mid_rect, mid_rect, SIZE_SMALL, axis_ink, .Right)
	}
	b_label(b, peak_label, gutter, gutter, SIZE_SMALL, axis_ink, .Right)
	zero := dst.Rect_I{plot.x - dst.GUTTER, plot.y + plot.h - 16, dst.GUTTER - 6, 16}
	b_label(b, "$0" if (b.resident && ci == 0) else "0", zero, zero, SIZE_SMALL, axis_ink, .Right)

	pw := plot_doc.w
	P := len(b.src.catalog)
	b_push(b, plot)
	for i in i64(0) ..< nb {
		d := v.subday_buckets[i]
		x0 := (i * pw) / nb
		x1 := ((i + 1) * pw) / nb
		if b.resident && b.s.subday_hover_active && b.s.subday_hover_ci == ci && b.s.subday_hover_idx == int(i) {
			b_fill(b, dst.Rect_I{plot.x + x0, plot.y, max(i64(2), x1 - x0), plot.h}, Color{1, 1, 1, 0.08})
		}
		var_len: i64
		bok: bool
		if ci == 0 {
			var_len, bok = dst.bar_len(dst.PLOT_H, d.t.cost.mag, d.t.cost.scale, peak_cost.mag, peak_cost.scale)
		} else {
			var_len, bok = dst.bar_len(dst.PLOT_H, u128(d.tokens), 0, u128(peak_tok), 0)
		}
		if !bok {
			b_fail(b, .Inconsistent)
			break
		}
		if var_len > 0 {
			bw := max(i64(2), x1 - x0 - 1)
			bar := dst.Rect_I{plot.x + x0, plot.y + plot.h - var_len, bw, var_len}
			if b.resident && bar.w > 48 {
				bar.x += (bar.w - 48) / 2
				bar.w = 48
			}
			if b.resident && P > 0 {
				if b.st.provider > 0 {
					b_fill(b, bar, b_swatch(b, int(b.st.provider) - 1))
				} else {
					b_fill(b, bar, color)
					draw_stacked_segments(b, bar, ci, int(i), true, P, peak_cost, peak_tok)
				}
			} else {
				b_fill(b, bar, color)
			}
			if b.resident && (x1 - x0) >= 44 {
				val_lbl := usd_short(b, d.t.cost, true) if ci == 0 else token_label(b, d.tokens)
				ly := bar.y - 16
				if ly < plot.y + 2 { ly = bar.y + 2 }
				lrect := dst.Rect_I{plot.x + x0, ly, x1 - x0, 14}
				b_label(b, val_lbl, lrect, plot, 10, INK, .Center)
			}
		}
	}
	b_pop(b)

	// X-axis ticks (HH:MM UTC for 1-day, MM-DD for multi-day)
	tick_clip := dst.Rect_I{plot.x, plot.y + plot.h, plot.w, dst.CHART_TICK_H}
	span_secs := nb * v.subday_step_secs
	multi_day := span_secs > 86400
	step := max(i64(1), (nb * 64 + pw - 1) / max(i64(1), pw))
	if !multi_day && v.subday_step_secs == 900 { step = max(step, 12) } // every 3h for 15m
	if !multi_day && v.subday_step_secs == 3600 { step = max(step, 3) } // every 3h for 1h
	for i := i64(0); i < nb; i += step {
		ts := v.subday_start_secs + i * v.subday_step_secs
		day_secs := ((ts % 86400) + 86400) % 86400
		hh := day_secs / 3600
		mm := (day_secs % 3600) / 60
		tick: string
		if multi_day {
			dt := uw.date_from_ordinal(ts / 86400)
			tick = fmts(b, "%02d-%02d", dt.month, dt.day)
		} else {
			tick = fmts(b, "%02d:%02d", hh, mm)
		}
		cx := plot.x + (i * pw) / nb
		cell := dst.Rect_I{cx - 22, plot.y + plot.h + 2, 44, 18}
		align := Align.Center
		if cell.x < plot.x {
			cell.x = plot.x
			align = .Left
		} else if cell.x + cell.w > plot.x + plot.w {
			cell.x = plot.x + plot.w - cell.w
			align = .Right
		}
		b_label(b, tick, cell, tick_clip, SIZE_SMALL, b_muted(b), align)
	}
}

@(private)
mid_cost_of :: proc(d: uw.Decimal) -> uw.Decimal {
	if d.mag < 2 { return {} }
	m := d.mag / 2
	s := d.scale
	for s > 0 && m % 10 == 0 {
		m /= 10
		s -= 1
	}
	return uw.Decimal{mag = m, scale = s, neg = d.neg}
}

// Stack per-series colored segments from the bottom of `bar` upward so every
// agent/model/machine contribution is visible in its sidebar swatch color.
@(private)
draw_stacked_segments :: proc(b: ^Builder, bar: dst.Rect_I, ci, idx: int, subday: bool, P: int, peak_cost: uw.Decimal, peak_tok: u64) {
	cur_bottom := bar.y + bar.h
	for j in 0 ..< P {
		if b.has_multi && !is_provider_selected(b.s, b.st, j) { continue }
		sv := &b.src.views[view_index(P, b.st.range, i64(j) + 1)]
		s: Summary
		if subday {
			if idx >= len(sv.subday_buckets) { continue }
			s = sv.subday_buckets[idx]
		} else {
			s = sv.days[idx]
		}
		if !s.present { continue }
		seg_h: i64
		ok: bool
		if ci == 0 {
			seg_h, ok = dst.bar_len(dst.PLOT_H, s.t.cost.mag, s.t.cost.scale, peak_cost.mag, peak_cost.scale)
		} else {
			seg_h, ok = dst.bar_len(dst.PLOT_H, u128(s.tokens), 0, u128(peak_tok), 0)
		}
		if !ok || seg_h <= 0 { continue }
		top := max(bar.y, cur_bottom - seg_h)
		h := cur_bottom - top
		if h <= 0 { break }
		b_fill(b, dst.Rect_I{bar.x, top, bar.w, h}, b_swatch(b, j))
		cur_bottom = top
	}
}

@(private)
compose_detail :: proc(b: ^Builder) {
	v := current_view(b)
	n := dst.days_in_range(b.st.range)
	day := dst.detail_day(b.st)
	d := v.days[day]
	date := b.src.dates[DAYS - int(n) + int(day)]
	r := abs_to_screen(b, b.l.detail)
	card_fill(b, r)
	head: string
	if d.estimated {
		head = fmts(b, "%04d-%02d-%02d · Estimated", date.year, date.month, date.day)
	} else {
		head = fmts(b, "%04d-%02d-%02d", date.year, date.month, date.day)
	}
	b_label(b, head, dst.Rect_I{r.x + 12, r.y + 8, r.w - (100 if b.l.sidebar else 24), 20}, r, SIZE_BODY, C_TEXT, .Left)
	line2 := fmts(b, "%s · %d tokens", usd(b, d.t.cost), d.tokens)
	b_label(b, line2, dst.Rect_I{r.x + 12, r.y + 30, r.w - 24, 20}, r, SIZE_BODY, C_TEXT, .Left)
	line3 := fmts(
		b,
		"input %d · output %d · cache creation %d · cache read %d",
		d.t.input,
		d.t.output,
		d.t.creation,
		d.t.read,
	)
	b_label(b, line3, dst.Rect_I{r.x + 12, r.y + 52, r.w - 24, 20}, r, SIZE_SMALL, b_muted(b), .Left)
}

@(private)
compose_breakdown :: proc(b: ^Builder) {
	v := current_view(b)
	head := dst.Rect_I{b.l.detail.x, b.l.break_top, b.l.detail.w, dst.BREAK_HEAD_H}
	b_label(b, group_title(b) if b.resident else "Providers", abs_to_screen(b, head), b.vp, SIZE_BODY, C_TEXT, .Left)
	peak: uw.Decimal
	for j in 0 ..< len(v.rows) {
		if v.rows[j].present && uw.decimal_cmp(v.rows[j].t.cost, peak) > 0 {
			peak = v.rows[j].t.cost
		}
	}
	wide := b.l.row_h == dst.ROW_H_WIDE
	k: i64
	for ri in 0 ..< len(v.rows) {
		j := v.row_base + ri
		row := v.rows[ri]
		if !row.present {
			continue
		}
		rr := abs_to_screen(b, dst.break_row(b.l, k))
		k += 1
		card_fill(b, rr)
		b_fill(b, dst.Rect_I{rr.x + 4, rr.y + 8, 12, 12}, b_swatch(b, j))
		badge := fmts(b, "[%d]", j + 1)
		bx := rr.x + 20
		name_w := rr.w / 3 if wide else rr.w - 20 - BADGE_W - BADGE_GAP
		b_label(b, badge, dst.Rect_I{bx, rr.y + 4, BADGE_W, 20}, rr, SIZE_BODY, b_muted(b), .Left)
		b_label(b, b.src.catalog[j], dst.Rect_I{bx + BADGE_W + BADGE_GAP, rr.y + 4, name_w - BADGE_W - BADGE_GAP if wide else name_w, 20}, rr, SIZE_BODY, C_TEXT, .Left)
		cost := usd(b, row.t.cost)
		toks := fmts(b, "%d tokens", row.tokens)
		vx: i64
		vy: i64
		if wide {
			vx = bx + name_w + 8
			vy = rr.y + 4
		} else {
			vx = bx
			vy = rr.y + 24
		}
		b_label(b, cost, dst.Rect_I{vx, vy, 110, 20}, rr, SIZE_BODY, C_TEXT, .Left)
		tok_w := min(i64(130), rr.x + rr.w - 8 - (vx + 118))
		if tok_w > 0 {
			b_label(b, toks, dst.Rect_I{vx + 118, vy, tok_w, 20}, rr, SIZE_BODY, b_muted(b), .Left)
		}
		bar_x := vx + 252 if wide else bx
		bar_w := rr.x + rr.w - 8 - bar_x
		bar_y := rr.y + 12 if wide else rr.y + 46
		if bar_w > 0 {
			blen, bok := dst.bar_len(bar_w, row.t.cost.mag, row.t.cost.scale, peak.mag, peak.scale)
			if !bok {
				b_fail(b, .Inconsistent)
				return
			}
			b_fill(b, dst.Rect_I{bar_x, bar_y, blen, 8}, b_swatch(b, j))
		}
	}
}

@(private)
Tooltip_Row :: struct {
	idx:    int,
	cost:   uw.Decimal,
	tokens: u64,
}

@(private)
decimal_to_f64 :: proc(d: uw.Decimal) -> f64 {
	v := f64(d.mag)
	for _ in 0 ..< d.scale { v /= 10.0 }
	return -v if d.neg else v
}

// Floating breakdown popup shown on mouse-over over any Daily or Sub-day chart bar.
@(private)
compose_hover_tooltip :: proc(b: ^Builder) {
	v := current_view(b)
	P := len(b.src.catalog)
	is_subday := b.src.granularity != .Daily && len(v.subday_buckets) > 0

	ci := 0
	idx := -1
	bar_x: i64
	bar_w: i64
	header_left := ""
	total: Summary

	if is_subday {
		if !b.s.subday_hover_active { return }
		ci = b.s.subday_hover_ci
		idx = b.s.subday_hover_idx
		if ci < 0 || ci > 1 || idx < 0 || idx >= len(v.subday_buckets) { return }
		plot_doc := b.l.plot[ci]
		plot := abs_to_screen(b, plot_doc)
		nb := i64(len(v.subday_buckets))
		x0 := (i64(idx) * plot_doc.w) / nb
		x1 := ((i64(idx) + 1) * plot_doc.w) / nb
		bar_x = plot.x + x0
		bar_w = max(i64(4), x1 - x0)
		total = v.subday_buckets[idx]
		ts := v.subday_start_secs + i64(idx) * v.subday_step_secs
		ts_end := ts + v.subday_step_secs
		ds0 := ((ts % 86400) + 86400) % 86400
		ds1 := ((ts_end % 86400) + 86400) % 86400
		span_secs := nb * v.subday_step_secs
		if span_secs > 86400 {
			dt := uw.date_from_ordinal(ts / 86400)
			header_left = fmts(b, "%02d/%02d %02d:%02d", dt.month, dt.day, ds0 / 3600, (ds0 % 3600) / 60)
		} else {
			header_left = fmts(b, "%02d:%02d–%02d:%02d", ds0 / 3600, (ds0 % 3600) / 60, ds1 / 3600, (ds1 % 3600) / 60)
		}
	} else {
		if b.st.hover.kind != .Day { return }
		ci = 0 if b.st.hover.metric == .Cost else 1
		n := dst.days_in_range(b.st.range)
		idx = int(b.st.hover.index)
		if idx < 0 || idx >= int(n) { return }
		plot_doc := b.l.plot[ci]
		plot := abs_to_screen(b, plot_doc)
		hw := dst.history_width(plot_doc.w, n, b.resident)
		x0, x1, ok := dst.column_span(i64(idx), n, hw)
		if !ok { return }
		bar_x = plot.x - b.st.sx + x0
		bar_w = max(i64(4), x1 - x0)
		total = v.days[idx]
		date := b.src.dates[DAYS - int(n) + idx]
		header_left = fmts(b, "%04d-%02d-%02d", date.year, date.month, date.day)
	}

	plot := abs_to_screen(b, b.l.plot[ci])
	// Only draw when the hovered chart is actually visible inside the viewport.
	if plot.y + plot.h <= 0 || plot.y >= b.vp.h { return }

	// Collect per-series breakdown rows for the hovered column.
	MAX_TOP :: 8
	rows: [MAX_TOP + 1]Tooltip_Row
	row_n := 0
	extra_n := 0

	if b.st.provider > 0 {
		j := int(b.st.provider) - 1
		if j >= 0 && j < P && total.present && (total.tokens > 0 || total.t.cost.mag > 0) {
			rows[0] = Tooltip_Row{idx = j, cost = total.t.cost, tokens = total.tokens}
			row_n = 1
		}
	} else {
		for j in 0 ..< P {
			if b.has_multi && !is_provider_selected(b.s, b.st, j) { continue }
			sv := &b.src.views[view_index(P, b.st.range, i64(j) + 1)]
			s: Summary
			if is_subday {
				if idx >= len(sv.subday_buckets) { continue }
				s = sv.subday_buckets[idx]
			} else {
				s = sv.days[idx]
			}
			if !s.present || (s.tokens == 0 && s.t.cost.mag == 0) { continue }
			cand := Tooltip_Row{idx = j, cost = s.t.cost, tokens = s.tokens}
			// Insertion sort descending by primary metric.
			pos := row_n
			for pos > 0 {
				prev := rows[pos - 1]
				greater := (uw.decimal_cmp(cand.cost, prev.cost) > 0) if ci == 0 else (cand.tokens > prev.tokens)
				if !greater { break }
				if pos < len(rows) { rows[pos] = prev }
				pos -= 1
			}
			if pos < MAX_TOP {
				rows[pos] = cand
				if row_n < MAX_TOP {
					row_n += 1
				} else {
					extra_n += 1
				}
			} else {
				extra_n += 1
			}
		}
	}

	// Layout popup dimensions.
	ROW_H :: i64(18)
	PAD :: i64(10)
	pop_w := min(i64(272), max(i64(180), b.vp.w - 24))
	body_rows := max(i64(1), i64(row_n)) + (1 if extra_n > 0 else 0)
	show_tok_split := total.tokens > 0
	pop_h := PAD + 20 + 18 + 6 + body_rows * ROW_H + (20 if show_tok_split else 0) + PAD

	// Anchor well clear of the hovered bar, flip left if overflowing viewport, then clamp.
	POP_GAP :: i64(28)
	px := bar_x + bar_w + POP_GAP
	if px + pop_w > b.vp.w - 8 {
		px = bar_x - pop_w - POP_GAP
	}
	px = clamp(px, 8, max(i64(8), b.vp.w - pop_w - 8))
	py := clamp(plot.y + 6, 8, max(i64(8), b.vp.h - pop_h - 8))
	pop := dst.Rect_I{px, py, pop_w, pop_h}

	// Gekko paints all quads before all text labels, so occlude any earlier
	// background label overlapping `pop` (such as bar $ amounts) before adding
	// the popup's own labels.
	w_idx := 0
	for i in 0 ..< len(b.labels) {
		lab := b.labels[i]
		if _, hit := rect_intersect(lab.clip, pop); hit {
			if lab.clip.x < pop.x && lab.clip.x + lab.clip.w <= pop.x + pop.w {
				lab.clip.w = pop.x - lab.clip.x
			} else if lab.clip.x >= pop.x && lab.clip.x + lab.clip.w > pop.x + pop.w {
				right := lab.clip.x + lab.clip.w
				lab.clip.x = pop.x + pop.w
				lab.clip.w = right - lab.clip.x
			} else {
				continue
			}
			if lab.clip.w <= 0 { continue }
		}
		b.labels[w_idx] = lab
		w_idx += 1
	}
	resize(&b.labels, w_idx)

	// Soft shadow + semi-transparent dark glass surface + 1px translucent border
	// (using b_ring so the border does not double-blend the interior alpha).
	b_fill(b, dst.Rect_I{pop.x + 2, pop.y + 3, pop.w, pop.h}, Color{0, 0, 0, 0.20})
	b_fill(b, dst.Rect_I{pop.x + 1, pop.y + 1, pop.w - 2, pop.h - 2}, Color{0.08, 0.09, 0.12, 0.72})
	b_ring(b, pop, 1, Color{0.52, 0.60, 0.66, 0.65})

	inner_x := pop.x + PAD
	inner_w := pop.w - 2 * PAD
	y := pop.y + PAD

	// Header row 1: date/time + primary total.
	primary_tot := usd_short(b, total.t.cost, true) if ci == 0 else fmts(b, "%s tok", token_label(b, total.tokens))
	secondary_tot := fmts(b, "%s tokens", token_label(b, total.tokens)) if ci == 0 else usd_short(b, total.t.cost, true)
	b_label(b, header_left, dst.Rect_I{inner_x, y, inner_w - 96, 18}, pop, 12, INK, .Left)
	b_label(b, primary_tot, dst.Rect_I{inner_x + inner_w - 96, y, 96, 18}, pop, 12, MINT if ci == 0 else LILAC, .Right)
	y += 18

	// Header row 2: secondary total (tokens on cost chart, USD on tokens chart).
	b_label(b, secondary_tot, dst.Rect_I{inner_x, y, inner_w, 16}, pop, 11, DIM, .Left)
	y += 18

	// Divider.
	b_fill(b, dst.Rect_I{inner_x, y, inner_w, 1}, Color{1, 1, 1, 0.12})
	y += 6

	if row_n == 0 {
		b_label(b, "No usage", dst.Rect_I{inner_x, y, inner_w, ROW_H}, pop, 11, DIM, .Left)
		y += ROW_H
	} else {
		tot_cost_f := decimal_to_f64(total.t.cost)
		for k in 0 ..< row_n {
			r := rows[k]
			// Color swatch matching stacked bar segment.
			b_fill(b, dst.Rect_I{inner_x, y + 5, 8, 8}, b_swatch(b, r.idx))
			val_s: string
			if ci == 0 {
				pct := int(math.round(decimal_to_f64(r.cost) * 100.0 / tot_cost_f)) if tot_cost_f > 0 else 0
				val_s = fmts(b, "%s (%d%%)", usd_short(b, r.cost, true), clamp(pct, 0, 100))
			} else {
				pct := int((r.tokens * 100 + total.tokens / 2) / total.tokens) if total.tokens > 0 else 0
				val_s = fmts(b, "%s (%d%%)", token_label(b, r.tokens), clamp(pct, 0, 100))
			}
			val_w := i64(104)
			name_x := inner_x + 13
			name_w := max(i64(24), inner_w - 13 - val_w - 4)
			b_label(b, b.src.catalog[r.idx], dst.Rect_I{name_x, y, name_w, ROW_H}, pop, 11, INK, .Left)
			b_label(b, val_s, dst.Rect_I{inner_x + inner_w - val_w, y, val_w, ROW_H}, pop, 11, INK, .Right)
			y += ROW_H
		}
		if extra_n > 0 {
			b_label(b, fmts(b, "+%d more", extra_n), dst.Rect_I{inner_x + 13, y, inner_w - 13, ROW_H}, pop, 10, DIM, .Left)
			y += ROW_H
		}
	}

	if show_tok_split {
		split := fmts(b, "In %s · Out %s · Cache %s/%s",
			token_label(b, total.t.input),
			token_label(b, total.t.output),
			token_label(b, total.t.read),
			token_label(b, total.t.creation))
		b_label(b, split, dst.Rect_I{inner_x, y + 2, inner_w, 16}, pop, 10, DIM, .Left)
	}
}
