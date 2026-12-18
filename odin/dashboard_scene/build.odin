package dashboard_scene

// Private frame construction. Everything fallible (shaping, formatting, ID
// registry additions, command descriptions) is staged here into owned lists
// before any ui.begin_frame, so a failure publishes nothing. All geometry is
// integral logical points from the state package.

import "core:fmt"
import "core:mem"
import "core:strings"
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
BADGE_GAP :: 8

// Measured advance of one text run at `size`, rounded up to whole points.
@(private)
measure_w :: proc(raw: string, size: f64, a: mem.Allocator) -> (w: i64, e: Error) {
	ln: gtext.Line
	if te := gtext.line_init(&ln, raw, FONT_FAMILY, size, a); te != .None {
		return 0, map_text(te)
	}
	adv := ln.metrics.advance
	gtext.line_destroy(&ln)
	return i64(adv) + 1 if adv > f64(i64(adv)) else i64(adv), .None
}

// Width of the widest "[n]" badge of the catalog, measured with the badge font.
// The widest candidates are the largest index and the widest-digit string of the
// same length. The badge never truncates: the name takes what remains.
@(private)
badge_w :: proc(b: ^Builder) -> i64 {
	if b.bw > 0 {
		return b.bw
	}
	count := len(b.src.catalog)
	digits := 1
	for n := count; n >= 10; n /= 10 {
		digits += 1
	}
	widest, rerr := strings.repeat("8", digits, b.a)
	if rerr != nil {
		b_fail(b, .Alloc)
		return 1
	}
	defer delete(widest, b.a)
	cands := [2]string{fmt.tprintf("[%d]", max(count, 1)), fmt.tprintf("[%s]", widest)}
	w: i64 = 1
	for c in cands {
		cw, e := measure_w(c, SIZE_BODY, b.a)
		if e != .None {
			b_fail(b, e)
			return 1
		}
		w = max(w, cw)
	}
	b.bw = w
	return w
}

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
C_HOVER :: Color{0.96, 0.62, 0.04, 1}
C_FOCUS :: Color{0.15, 0.39, 0.92, 1}

SWATCHES := [6]Color {
	{0.06, 0.62, 0.60, 1},
	{0.31, 0.27, 0.90, 1},
	{0.85, 0.35, 0.20, 1},
	{0.55, 0.65, 0.10, 1},
	{0.70, 0.20, 0.55, 1},
	{0.25, 0.45, 0.75, 1},
}

Align :: enum u8 {
	Left,
	Center,
	Right,
}

// One visible text run. `text` is exactly what `line` shaped. The host
// rasterizes `line` at the target scale and draws it with the pen origin on
// the baseline, clipped to `clip` (screen-space logical points).
Label :: struct {
	text:  string, // owned
	line:  ^gtext.Line, // owned, stable address
	cell:  dst.Rect_I,
	clip:  dst.Rect_I, // cell intersected with every enclosing clip and the viewport
	pen:   [2]f64, // baseline pen origin
	color: [4]f32,
	size:  f64,
}

@(private)
label_destroy :: proc(l: ^Label, a: mem.Allocator) {
	if l.line != nil {
		gtext.line_destroy(l.line)
		free(l.line, a)
	}
	if len(l.text) > 0 {
		delete(l.text, a)
	}
	l^ = {}
}

@(private)
labels_destroy :: proc(ls: ^[dynamic]Label, a: mem.Allocator) {
	for &l in ls {
		label_destroy(&l, a)
	}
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

// Fit `raw` into max_w points. Over-wide text is cut at the last safe caret
// stop that leaves room for an ellipsis, then remeasured. Returns an owned
// final string and its owned shaped line.
@(private)
fit_line :: proc(raw: string, size, max_w: f64, a: mem.Allocator) -> (final: string, line: ^gtext.Line, err: Error) {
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
	ell: gtext.Line
	if e := gtext.line_init(&ell, ELLIPSIS, FONT_FAMILY, size, a); e != .None {
		gtext.line_destroy(ln)
		free(ln, a)
		return "", nil, map_text(e)
	}
	ell_adv := ell.metrics.advance
	gtext.line_destroy(&ell)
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

@(private)
Reg_Kind :: enum u8 {
	Range,
	Provider,
	Day,
}

// One semantic identity. IDs are nonzero, monotonic and never recycled.
@(private)
Reg_Entry :: struct {
	kind:   Reg_Kind,
	metric: dst.Metric,
	ord:    i64, // range index, provider (-1 for All) or UTC date ordinal
	name:   string, // owned full provider key
	id:     ui.ID,
}

// ------------------------------------------------------------------ builder

@(private)
Op_Kind :: enum u8 {
	Fill,
	Target,
	Push,
	Pop,
}

@(private)
Op :: struct {
	kind:  Op_Kind,
	rect:  ui.Rect,
	color: Color,
	id:    ui.ID,
}

@(private)
Builder :: struct {
	s:      ^Scene,
	a:      mem.Allocator,
	st:     dst.State,
	src:    ^Source_Data,
	mode:   dst.Mode,
	l:      dst.Layout,
	sy:     i64,
	vp:     dst.Rect_I,
	bw:     i64, // measured widest badge width, 0 until measured
	ops:    [dynamic]Op,
	labels: [dynamic]Label,
	temps:  [dynamic]string,
	err:    Error,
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
usd :: proc(b: ^Builder, d: uw.Decimal) -> string {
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
op :: proc(b: ^Builder, o: Op) {
	if b.err != .None {
		return
	}
	if _, aerr := append(&b.ops, o); aerr != nil {
		b_fail(b, .Alloc)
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
	if t <= 0 || r.w <= 0 || r.h <= 0 {
		return
	}
	if r.w < 2 * t || r.h < 2 * t {
		// Too small for an outline: fill so no inverted strip is drawn.
		b_fill(b, r, c)
		return
	}
	b_fill(b, dst.Rect_I{r.x, r.y, r.w, t}, c)
	b_fill(b, dst.Rect_I{r.x, r.y + r.h - t, r.w, t}, c)
	b_fill(b, dst.Rect_I{r.x, r.y + t, t, r.h - 2 * t}, c)
	b_fill(b, dst.Rect_I{r.x + r.w - t, r.y + t, t, r.h - 2 * t}, c)
}

@(private)
b_label :: proc(b: ^Builder, raw: string, cell, clip: dst.Rect_I, size: f64, color: Color, align: Align) {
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
	final, line, e := fit_line(raw, size, f64(cell.w), b.a)
	if e != .None {
		b_fail(b, e)
		return
	}
	m := gtext.line_metrics(line)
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
		text  = final,
		line  = line,
		cell  = cell,
		clip  = vis,
		pen   = {pen_x, gtext.baseline_y(m, f64(cell.y), f64(cell.h))},
		color = {color[0], color[1], color[2], color[3]},
		size  = size,
	}
	if _, aerr := append(&b.labels, lab); aerr != nil {
		label_destroy(&lab, b.a)
		b_fail(b, .Alloc)
	}
}

// Wrap `raw` into rows of at most cell.w points and lay them out top to bottom
// from cell.y, `step` points apart. Rows break at safe caret stops, preferably
// after a space; unbroken runs (long names, digit groups) break at any stop, so
// no character is dropped. Returns the number of rows. Rows outside `clip` are
// not painted (b_label clips them).
@(private)
b_wrap :: proc(b: ^Builder, raw: string, cell, clip: dst.Rect_I, size: f64, step: i64, color: Color) -> i64 {
	if b.err != .None || len(raw) == 0 || cell.w <= 0 || step <= 0 {
		return 0
	}
	ln: gtext.Line
	if e := gtext.line_init(&ln, raw, FONT_FAMILY, size, b.a); e != .None {
		b_fail(b, map_text(e))
		return 0
	}
	defer gtext.line_destroy(&ln)
	stops := gtext.line_stops(&ln)
	rows: i64
	start_b := 0
	start_x := 0.0
	for start_b < len(raw) && b.err == .None {
		best := -1
		for k in 0 ..< len(stops) {
			if stops[k].byte_offset <= start_b {
				continue
			}
			if stops[k].primary - start_x > f64(cell.w) {
				break
			}
			best = k
		}
		if best < 0 {
			// Nothing fits: force progress with the next stop.
			for k in 0 ..< len(stops) {
				if stops[k].byte_offset > start_b {
					best = k
					break
				}
			}
		}
		end_b := len(raw)
		end_x := ln.metrics.advance
		if best >= 0 {
			end_b = stops[best].byte_offset
			end_x = stops[best].primary
			if end_b < len(raw) {
				for k := best; k >= 0; k -= 1 {
					off := stops[k].byte_offset
					if off <= start_b {
						break
					}
					if raw[off - 1] == ' ' {
						end_b = off
						end_x = stops[k].primary
						break
					}
				}
			}
		}
		row := strings.trim_right(raw[start_b:end_b], " ")
		cr := dst.Rect_I{cell.x, cell.y + rows * step, cell.w, step}
		b_label(b, row, cr, clip, size, color, .Left)
		rows += 1
		start_b = end_b
		start_x = end_x
	}
	return rows
}

// Find or add the semantic ID. Additions are rolled back by the scene on
// failure.
@(private)
reg_id :: proc(b: ^Builder, kind: Reg_Kind, metric: dst.Metric, ord: i64, name: string) -> ui.ID {
	if b.err != .None {
		return ui.NO_ID
	}
	s := b.s
	for e in s.reg {
		if e.kind == kind && e.metric == metric && e.ord == ord && e.name == name {
			return e.id
		}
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
	if _, aerr := append(&s.reg, Reg_Entry{kind, metric, ord, cname, id}); aerr != nil {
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

@(private)
Frame :: struct {
	ops:    [dynamic]Op,
	labels: [dynamic]Label,
}

@(private)
frame_destroy :: proc(f: ^Frame, a: mem.Allocator) {
	delete(f.ops)
	f.ops = nil
	labels_destroy(&f.labels, a)
}

// Compose the complete frame for (state, source). The registry may grow; the
// caller rolls it back when this or the publication fails.
@(private)
build_frame :: proc(s: ^Scene, st: dst.State, src: ^Source_Data, reason: string) -> (f: Frame, err: Error) {
	a := s.allocator
	b := Builder {
		s      = s,
		a      = a,
		st     = st,
		src    = src,
		vp     = dst.Rect_I{0, 0, st.vp.w, st.vp.h},
	}
	alloc_err: mem.Allocator_Error
	b.ops, alloc_err = make([dynamic]Op, 0, 64, a)
	if alloc_err != nil {
		return {}, .Alloc
	}
	b.labels, alloc_err = make([dynamic]Label, 0, 32, a)
	if alloc_err != nil {
		delete(b.ops)
		return {}, .Alloc
	}
	b.temps, alloc_err = make([dynamic]string, 0, 32, a)
	if alloc_err != nil {
		delete(b.labels)
		delete(b.ops)
		return {}, .Alloc
	}
	b.mode = dst.mode_of(st, source_info(src))
	defer {
		for t in b.temps {
			delete(t, a)
		}
		delete(b.temps)
	}
	b_fill(&b, b.vp, C_BG)
	switch b.mode {
	case .Undersized:
		compose_undersized(&b)
	case .Loading:
		compose_header(&b, false)
		compose_message(&b, "Loading usage…", C_MUTED)
	case .Error:
		compose_header(&b, false)
		compose_message(&b, reason, C_TEXT)
	case .Empty, .Normal:
		l, _ := dst.layout_compute(st.vp.w, st.vp.h, i64(len(src.catalog)))
		b.l = l
		b.sy = st.sy
		compose_header(&b, true)
		compose_controls(&b)
		if b.mode == .Empty {
			compose_empty(&b)
		} else {
			compose_cards(&b)
			compose_chart(&b, 0)
			compose_chart(&b, 1)
			compose_detail(&b)
			compose_breakdown(&b)
		}
	}
	if b.err != .None {
		delete(b.ops)
		labels_destroy(&b.labels, a)
		return {}, b.err
	}
	return Frame{ops = b.ops, labels = b.labels}, .None
}

@(private)
compose_undersized :: proc(b: ^Builder) {
	cell := dst.Rect_I{8, 8, b.vp.w - 16, b.vp.h - 16}
	if cell.w <= 0 || cell.h <= 0 {
		cell = b.vp
	}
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
		b_label(b, span, abs_to_screen(b, cell), b.vp, SIZE_BODY, C_MUTED, .Left)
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
	cell := dst.Rect_I{dst.MARGIN, b.l.cards_top, b.l.cw, 24}
	b_label(b, "No usage for these filters", abs_to_screen(b, cell), b.vp, SIZE_BODY, C_MUTED, .Left)
}

@(private)
control :: proc(b: ^Builder, slot: dst.Rect_I, id: ui.ID, selected, focused, pressed: bool, badge: string, name: string) {
	r := abs_to_screen(b, slot)
	b_target(b, r, id, C_BTN_ON if selected else C_BTN)
	fg := C_WHITE if selected else C_TEXT
	if len(badge) > 0 {
		bw := badge_w(b)
		b_label(b, badge, dst.Rect_I{r.x + 6, r.y + 4, bw, r.h - 8}, r, SIZE_BODY, fg, .Left)
		nx := r.x + 6 + bw + BADGE_GAP
		b_label(b, name, dst.Rect_I{nx, r.y + 4, r.x + r.w - 6 - nx, r.h - 8}, r, SIZE_BODY, fg, .Left)
	} else {
		b_label(b, name, dst.Rect_I{r.x + 6, r.y + 4, r.w - 12, r.h - 8}, r, SIZE_BODY, fg, .Center)
	}
	if pressed {
		// A pressed mark besides color: an inset dark outline.
		b_ring(b, dst.Rect_I{r.x + 3, r.y + 3, r.w - 6, r.h - 6}, 1, C_PIN)
	}
	if focused {
		b_ring(b, r, 2, C_FOCUS)
	}
}

@(private)
is_pressed :: proc(b: ^Builder, t: dst.Target) -> bool {
	return b.st.press.valid && b.st.press.target == t
}

@(private)
compose_controls :: proc(b: ^Builder) {
	names := [3]string{"Today", "7 days", "30 days"}
	for i in i64(0) ..< dst.RANGES {
		id := reg_id(b, .Range, .Cost, i, "")
		control(b, dst.range_slot(b.l, i), id, i64(b.st.range) == i, b.st.focus == dst.Focus{.Range, i}, is_pressed(b, dst.Target{.Range, i, .Cost}), "", names[i])
	}
	all_id := reg_id(b, .Provider, .Cost, -1, "")
	control(b, dst.provider_slot(b.l, 0), all_id, b.st.provider == 0, b.st.focus == dst.Focus{.Provider, 0}, is_pressed(b, dst.Target{.Provider, 0, .Cost}), "", "All providers")
	for j in 0 ..< len(b.src.catalog) {
		key := b.src.catalog[j]
		id := reg_id(b, .Provider, .Cost, i64(j), key)
		badge := fmts(b, "[%d]", j + 1)
		i := i64(j) + 1
		control(b, dst.provider_slot(b.l, i), id, b.st.provider == i, b.st.focus == dst.Focus{.Provider, i}, is_pressed(b, dst.Target{.Provider, i, .Cost}), badge, key)
	}
}

@(private)
current_view :: proc(b: ^Builder) -> ^View_Data {
	P := len(b.src.catalog)
	return &b.src.views[view_index(P, b.st.range, b.st.provider)]
}

@(private)
compose_cards :: proc(b: ^Builder) {
	v := current_view(b)
	titles := [4]string{"Cost", "Total tokens", "Input / output", "Cache read / creation"}
	for i in i64(0) ..< dst.CARDS {
		r := abs_to_screen(b, dst.card_slot(b.l, i))
		b_fill(b, r, C_CARD)
		value: string
		switch i {
		case 0:
			value = usd(b, v.total.t.cost)
		case 1:
			value = fmts(b, "%d", v.total.tokens)
		case 2:
			value = fmts(b, "%d / %d", v.total.t.input, v.total.t.output)
		case:
			value = fmts(b, "%d / %d", v.total.t.read, v.total.t.creation)
		}
		b_label(b, titles[i], dst.Rect_I{r.x + 10, r.y + 8, r.w - 20, 16}, r, SIZE_SMALL, C_MUTED, .Left)
		b_label(b, value, dst.Rect_I{r.x + 10, r.y + 28, r.w - 20, 28}, r, SIZE_VALUE, C_TEXT, .Left)
	}
}

@(private)
compose_chart :: proc(b: ^Builder, ci: int) {
	v := current_view(b)
	metric := dst.Metric.Cost if ci == 0 else dst.Metric.Tokens
	color := C_TEAL if ci == 0 else C_INDIGO
	n := dst.days_in_range(b.st.range)
	plot_doc := b.l.plot[ci]
	plot := abs_to_screen(b, plot_doc)
	title := dst.Rect_I{dst.MARGIN, b.l.chart_top[ci], b.l.cw, dst.CHART_TITLE_H}
	b_label(b, "Daily cost (USD)" if ci == 0 else "Daily tokens", abs_to_screen(b, title), b.vp, SIZE_BODY, C_TEXT, .Left)
	b_fill(b, plot, C_PLOT)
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
	gutter := dst.Rect_I{dst.MARGIN, plot.y, dst.GUTTER - 6, 16}
	peak_label := usd(b, peak_cost) if ci == 0 else fmts(b, "%d", peak_tok)
	b_label(b, peak_label, gutter, gutter, SIZE_SMALL, C_MUTED, .Right)
	zero := dst.Rect_I{dst.MARGIN, plot.y + plot.h - 16, dst.GUTTER - 6, 16}
	b_label(b, "0", zero, zero, SIZE_SMALL, C_MUTED, .Right)

	hw := dst.history_width(plot_doc.w, n)
	step := max(i64(1), (56 + (hw / n) - 1) / (hw / n))
	tick_clip := dst.Rect_I{plot.x, plot.y + plot.h, plot.w, dst.CHART_TICK_H}
	b_push(b, plot)
	for i in i64(0) ..< n {
		x0, x1, ok := dst.column_span(i, n, hw)
		if !ok {
			continue
		}
		sx := plot.x - b.st.sx
		col := dst.Rect_I{sx + x0, plot.y, x1 - x0, plot.h}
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
			b_target(b, bar, id, color)
			if is_pressed(b, dst.Target{.Day, i, metric}) {
				b_ring(b, bar, 1, C_WHITE) // pressed mark besides color
			}
		}
		if b.st.pin == i {
			b_ring(b, col, 2, C_PIN)
		}
		if b.st.hover.kind == .Day && b.st.hover.index == i {
			b_ring(b, dst.Rect_I{col.x + 1, col.y + 1, col.w - 2, col.h - 2}, 2, C_HOVER)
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
		// Ticks are sparse (every `step` columns), so a tick may use the
		// neighbouring columns' width instead of truncating inside one column.
		wd := max(c - a, min(i64(56), (c - a) * step))
		cell := dst.Rect_I{plot.x - b.st.sx + (a + c) / 2 - wd / 2, plot.y + plot.h + 2, wd, 18}
		b_label(b, tick, cell, tick_clip, SIZE_SMALL, C_MUTED, .Center)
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
	b_fill(b, r, C_CARD)
	head: string
	if d.estimated {
		head = fmts(b, "%04d-%02d-%02d · Estimated", date.year, date.month, date.day)
	} else {
		head = fmts(b, "%04d-%02d-%02d", date.year, date.month, date.day)
	}
	// Wrapped, never truncated: every digit stays in the text (rows that do not
	// fit the fixed detail box are clipped away, see implementation.md).
	y := r.y + 8
	rows := b_wrap(b, head, dst.Rect_I{r.x + 12, y, r.w - 24, 20}, r, SIZE_BODY, 20, C_TEXT)
	y += 20 * rows + 2
	line2 := fmts(b, "%s · %d tokens", usd(b, d.t.cost), d.tokens)
	rows = b_wrap(b, line2, dst.Rect_I{r.x + 12, y, r.w - 24, 20}, r, SIZE_BODY, 20, C_TEXT)
	y += 20 * rows + 2
	line3 := fmts(
		b,
		"input %d · output %d · cache creation %d · cache read %d",
		d.t.input,
		d.t.output,
		d.t.creation,
		d.t.read,
	)
	b_wrap(b, line3, dst.Rect_I{r.x + 12, y, r.w - 24, 16}, r, SIZE_SMALL, 16, C_MUTED)
}

@(private)
compose_breakdown :: proc(b: ^Builder) {
	v := current_view(b)
	head := dst.Rect_I{dst.MARGIN, b.l.break_top, b.l.cw, dst.BREAK_HEAD_H}
	b_label(b, "Providers", abs_to_screen(b, head), b.vp, SIZE_BODY, C_TEXT, .Left)
	peak: uw.Decimal
	for j in 0 ..< len(v.rows) {
		if v.rows[j].present && uw.decimal_cmp(v.rows[j].t.cost, peak) > 0 {
			peak = v.rows[j].t.cost
		}
	}
	wide := b.l.w >= dst.WIDE_W
	k: i64
	for j in 0 ..< len(v.rows) {
		row := v.rows[j]
		if !row.present {
			continue
		}
		rr := abs_to_screen(b, dst.break_row(b.l, k))
		k += 1
		b_fill(b, rr, C_CARD)
		b_fill(b, dst.Rect_I{rr.x + 4, rr.y + 8, 12, 12}, SWATCHES[j % len(SWATCHES)])
		badge := fmts(b, "[%d]", j + 1)
		bx := rr.x + 20
		bw := badge_w(b)
		name_w := rr.w / 3 if wide else rr.w - 20 - bw - BADGE_GAP
		b_label(b, badge, dst.Rect_I{bx, rr.y + 4, bw, 20}, rr, SIZE_BODY, C_MUTED, .Left)
		b_label(b, b.src.catalog[j], dst.Rect_I{bx + bw + BADGE_GAP, rr.y + 4, name_w - bw - BADGE_GAP if wide else name_w, 20}, rr, SIZE_BODY, C_TEXT, .Left)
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
		b_label(b, toks, dst.Rect_I{vx + 118, vy, 130, 20}, rr, SIZE_BODY, C_MUTED, .Left)
		bar_x := vx + 252 if wide else bx
		bar_w := rr.x + rr.w - 8 - bar_x
		bar_y := rr.y + 12 if wide else rr.y + 46
		if bar_w > 0 {
			blen, bok := dst.bar_len(bar_w, row.t.cost.mag, row.t.cost.scale, peak.mag, peak.scale)
			if !bok {
				b_fail(b, .Inconsistent)
				return
			}
			b_fill(b, dst.Rect_I{bar_x, bar_y, blen, 8}, SWATCHES[j % len(SWATCHES)])
		}
	}
}
