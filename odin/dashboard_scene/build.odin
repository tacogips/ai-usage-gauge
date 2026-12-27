package dashboard_scene

// Private frame construction. Everything fallible (shaping, formatting, ID
// registry additions, command descriptions) is staged here into owned lists
// before any ui.begin_frame, so a failure publishes nothing. All geometry is
// integral logical points from the state package.

import "core:fmt"
import "core:mem"
import "core:strings"
import po "panel_order"
import dst "state"
import uw "../usage_windows"
import gtext "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

SIZE_TITLE :: 20.0
SIZE_VALUE :: 18.0
SIZE_BODY :: 13.0
SIZE_SMALL :: 11.0
BADGE_W :: 36
BADGE_GAP :: 4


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
			if b.resident { compose_system_panel(&b) }
			compose_collapse_buttons(&b)
			if b.resident && !b_collapsed(&b, .Charts) {
				compose_hover_tooltip(&b)
			}
			if b.resident && !b_collapsed(&b, .System) { compose_system_tooltip(&b) }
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

