package dashboard_state

import po "../panel_order"

// Font-independent document layout in logical points (document coordinates,
// before vertical scroll). Control slots, plot origins, row heights and the
// document extent depend only on the viewport width and provider count, never
// on text, so the Quint model can freeze the same literals.

MIN_W :: 320
MIN_H :: 200

MARGIN :: 20
GAP :: 12
BTN_H :: 28
BTN_GAP :: 8
RANGE_W :: 88
PROV_W :: 128
TITLE_H :: 28
SPAN_H :: 20
CARD_H :: 64
PLOT_H :: 120
CHART_TITLE_H :: 22
CHART_TICK_H :: 22
CHART_H :: CHART_TITLE_H + PLOT_H + CHART_TICK_H
DETAIL_H :: 84
SYSTEM_H_WIDE :: 266
SYSTEM_H_NARROW :: 474
GUTTER :: 56
BREAK_HEAD_H :: 28
ROW_H_WIDE :: 36
ROW_H_NARROW :: 56
WIDE_W :: 480
CARDS4_W :: 760
RANGES :: 3
CARDS :: 4

Rect_I :: struct {
	x, y, w, h: i64,
}

Layout :: struct {
	sections, rows: [po.Panel]Rect_I,
	neighbour: [po.Panel]po.Panel,
	sub_cols, sub_width: i64,
	sidebar: bool,
	left: i64,
	w, h:           i64,
	providers:      i64,
	cw:             i64, // content width
	per_row_range:  i64,
	per_row_prov:   i64,
	cols:           i64, // metric card columns
	card_w:         i64,
	row_h:          i64, // breakdown row height
	title:          Rect_I,
	span:           Rect_I,
	range_top:      i64,
	prov_top:       i64,
	cards_top:      i64,
	chart_top:      [2]i64, // title top of the cost and token charts
	plot:           [2]Rect_I, // plot viewports (document coordinates)
	detail:         Rect_I,
	system:         Rect_I,
	break_top:      i64,
	rows_top:       i64,
	content_h:      i64,
}

size_ok :: proc(w, h: i64) -> bool {
	return w >= MIN_W && h >= MIN_H
}

@(private)
ceil_div :: proc(a, b: i64) -> i64 {
	return (a + b - 1) / b
}

// Panels reduced to their header strip. Only the sidebar layout collapses.
Panel_Set :: bit_set[po.Panel; u8]

// Height of a collapsed panel including the gap below it.
COLLAPSED_H :: 58

// The collapse/expand button in a panel's header (document coordinates).
collapse_slot :: proc(section: Rect_I) -> Rect_I {
	return {section.x+section.w-64, section.y+8, 26, 26}
}

layout_compute :: proc(w, h, providers: i64, resident := false, subscriptions := 0, order := po.Order{}, empty := false, sidebar_folded := false, collapsed := Panel_Set{}) -> (l: Layout, ok: bool) {
	if !size_ok(w, h) || w > MAX_EXTENT || h > MAX_EXTENT || providers < 0 || providers > MAX_PROVIDERS {
		return {}, false
	}
	l.left = MARGIN
	l.w = w
	l.h = h
	l.providers = providers
	l.cw = w - 2 * MARGIN
	l.per_row_range = max(1, (l.cw + BTN_GAP) / (RANGE_W + BTN_GAP))
	l.per_row_prov = max(1, (l.cw + BTN_GAP) / (PROV_W + BTN_GAP))
	l.cols = 4 if w >= CARDS4_W else (2 if w >= WIDE_W else 1)
	l.card_w = (l.cw - (l.cols - 1) * GAP) / l.cols
	l.row_h = ROW_H_WIDE if w >= WIDE_W else ROW_H_NARROW
	l.title = Rect_I{MARGIN, MARGIN, l.cw, TITLE_H}
	l.span = Rect_I{MARGIN, MARGIN + TITLE_H, l.cw, SPAN_H}
	l.range_top = MARGIN + TITLE_H + SPAN_H + BTN_GAP
	rrows := ceil_div(RANGES, l.per_row_range)
	l.prov_top = l.range_top + rrows * BTN_H + (rrows - 1) * BTN_GAP + BTN_GAP
	prows := ceil_div(providers + 1, l.per_row_prov)
	prov_bottom := l.prov_top + prows * BTN_H + (prows - 1) * BTN_GAP
	l.cards_top = prov_bottom + GAP
	crows := ceil_div(CARDS, l.cols)
	cards_bottom := l.cards_top + crows * CARD_H + (crows - 1) * GAP
	l.chart_top[0] = cards_bottom + GAP
	l.chart_top[1] = l.chart_top[0] + CHART_H + GAP
	for i in 0 ..< 2 {
		l.plot[i] = Rect_I{MARGIN + GUTTER, l.chart_top[i] + CHART_TITLE_H, l.cw - GUTTER, PLOT_H}
	}
	l.detail = Rect_I{MARGIN, l.chart_top[1] + CHART_H + GAP, l.cw, DETAIL_H}
	l.break_top = l.detail.y + DETAIL_H + GAP
	l.rows_top = l.break_top + BREAK_HEAD_H
	l.content_h = l.rows_top + providers * l.row_h + MARGIN
	if resident {
		l.sidebar = true
		l.left = 32 if sidebar_folded else 282
		l.cw = w-l.left-32
		l.cols, l.card_w = 2, (l.cw-GAP)/2
		l.range_top, l.prov_top = 108, 206
		top := i64(74)
		// Keep the same panel order and hit geometry below the filters.
		if w < 740 && !sidebar_folded {
			l.left, l.cw = 32, w-64
			top = l.prov_top + providers*36 + 28
		}
		grid := po.resolve(order)
		for i := 0; i < len(grid.items); {
			id := grid.items[i]
			i += 1
			if !shown(id,subscriptions,empty) {continue}
			row := Rect_I{l.left-16,top,l.cw+32,0}
			if row.w >= 588 && id in grid.left && shown(grid.items[i],subscriptions,empty) {
				right := grid.items[i]
				i += 1
				width := (row.w-GAP)/2
				a := place(&l,id,row.x,top,width,subscriptions,collapsed)
				b := place(&l,right,row.x+width+GAP,top,row.w-width-GAP,subscriptions,collapsed)
				row.h = max(a,b)-16
				l.neighbour[id],l.neighbour[right] = right,id
				l.rows[right] = row
			} else {
				row.h = place(&l,id,row.x,top,row.w,subscriptions,collapsed)-16
			}
			l.rows[id] = row
			top += row.h+16
		}
		l.content_h = top if sidebar_folded else max(top, l.prov_top+providers*36+48)
	}
	return l, true
}

shown :: proc(id: po.Panel, subscriptions: int, empty: bool) -> bool {
	if id == .Subscription {return subscriptions > 0}
	return !empty || id == .Overview
}

// Panels that layout_compute lays out for these inputs. Gesture reducers use
// it so a drop commits exactly the row the preview showed.
visible_panels :: proc(subscriptions: int, empty: bool) -> bit_set[po.Panel] {
	v: bit_set[po.Panel]
	for id in po.DEFAULT {
		if shown(id, subscriptions, empty) {v += {id}}
	}
	return v
}

@(private)
place :: proc(l: ^Layout, id: po.Panel, x,top,width: i64, subscriptions: int, collapsed: Panel_Set) -> i64 {
	left, cw := x+16, width-32
	cols := i64(1) if cw < 512 else i64(2)
	height: i64
	switch id {
	case .Overview:
		l.cols, l.card_w = cols,(cw-(cols-1)*GAP)/cols
		l.cards_top = top+54
		height = 72 + 92*(4/cols)
	case .Subscription:
		l.sub_cols, l.sub_width = cols,(cw-(cols-1)*GAP)/cols
		height = 62 + 112*ceil_div(i64(min(5,subscriptions)),cols)
	case .Charts:
		height = 406
		l.chart_top = {top+20,top+222}
		for i in 0..<2 {
			l.plot[i] = {left+GUTTER,l.chart_top[i]+CHART_TITLE_H,cw-GUTTER,PLOT_H}
		}
	case .Detail:
		l.detail = {left,top+16,cw,DETAIL_H}
		l.break_top = top+124
		l.rows_top = l.break_top+BREAK_HEAD_H
		if cw < WIDE_W {l.row_h = ROW_H_NARROW}
		height = 124+BREAK_HEAD_H+l.providers*l.row_h+40
	case .System:
		height = SYSTEM_H_WIDE if cw >= WIDE_W else SYSTEM_H_NARROW
		l.system = {left, top+42, cw, height-58}
	case .None: return 0
	}
	if id in collapsed {
		height = COLLAPSED_H
		// Zero-height bodies cannot be hit; widths are kept for history.
		#partial switch id {
		case .Charts:
			l.chart_top = {top+20,top+20}
			for i in 0..<2 {
				l.plot[i].y = top+20+CHART_TITLE_H
				l.plot[i].h = 0
			}
		case .Detail: l.detail.h = 0
		case .System: l.system.h = 0
		}
	}
	l.sections[id] = {x,top,width,height-16}
	return height
}

// Drag across the gutter to insert before its row. Keep the toolbar
// and the space between panels inert on mouse-down.
panel_hit :: proc(l: Layout, x,y: i64, down: bool, source: po.Panel) -> (po.Panel,po.Side) {
	for id in po.DEFAULT {
		r := l.sections[id] if down else l.rows[id]
		if r.w == 0 || x < r.x || x >= r.x+r.w || y >= r.y+r.h {continue}
		if down {
			// The collapse button is not a drag handle.
			c := collapse_slot(r)
			if x >= c.x && x < c.x+c.w && y >= c.y && y < c.y+c.h {return .None,.Before}
		}
		if y < r.y {
			if down || source == .None || y < max(i64(60),r.y-16) {continue}
			anchor := l.neighbour[id] if id == source else id
			return anchor, .Before
		}
		if down {
			if y < r.y+42 {return id,.Before}
			continue
		}
		peer := l.neighbour[id]
		anchor := peer if id == source else id
		if anchor == .None {return .None,.Before}
		dy := y-r.y
		// A downward header-to-header drop crosses the target. Inserting
		// before the next row would silently restore the original order.
		// The gutter above still means Before. Keep body pairing unchanged.
		if source != .None && l.rows[source].y < r.y && dy < 42 {
			return anchor,.After
		}
		full := peer != .None && source != peer && source != id
		if full || r.w < 588 {return anchor, .Before if 2*dy < r.h else .After}
		if 100*dy < 22*r.h {return anchor,.Before}
		if 100*dy > 78*r.h {return anchor,.After}
		return anchor, .Left if (x-r.x)*2 < r.w else .Right
	}
	return .None,.Before
}

range_slot :: proc(l: Layout, i: i64) -> Rect_I {
	if l.sidebar {
		// Slots 0=Today, 1=Week, 2=Month leave slot x=83..130 for the Yesterday button.
		xs := [3]i64{32, 134, 185}
		ws := [3]i64{47, 47, 48}
		if i >= 0 && i < 3 { return {xs[i], 104, ws[i], 26} }
		return {32 + i * 69, 104, 47, 26}
	}
	row := i / l.per_row_range
	col := i % l.per_row_range
	return Rect_I{MARGIN + col * (RANGE_W + BTN_GAP), l.range_top + row * (BTN_H + BTN_GAP), RANGE_W, BTN_H}
}

// Provider slot 0 is All; slot k is catalog entry k (one-based).
provider_slot :: proc(l: Layout, i: i64) -> Rect_I {
	if l.sidebar {
		if i == 0 { return {187, 166, 46, 28} }
		return {32, l.prov_top+(i-1)*36, 201, 30}
	}
	row := i / l.per_row_prov
	col := i % l.per_row_prov
	return Rect_I{MARGIN + col * (PROV_W + BTN_GAP), l.prov_top + row * (BTN_H + BTN_GAP), PROV_W, BTN_H}
}

card_slot :: proc(l: Layout, i: i64) -> Rect_I {
	row := i / l.cols
	col := i % l.cols
	if l.sidebar { return {l.sections[.Overview].x+16+col*(l.card_w+GAP), l.cards_top+row*92, l.card_w, 80} }
	return Rect_I{MARGIN + col * (l.card_w + GAP), l.cards_top + row * (CARD_H + GAP), l.card_w, CARD_H}
}

// Breakdown row k (0-based) in document coordinates.
break_row :: proc(l: Layout, k: i64) -> Rect_I {
	return Rect_I{l.detail.x, l.rows_top + k * l.row_h, l.detail.w, l.row_h}
}

days_in_range :: proc(r: Range) -> i64 {
	switch r {
	case .Today:
		return 1
	case .Days7:
		return 7
	case .Days30:
		return 30
	}
	return 1
}

max_scroll_x :: proc(l: Layout, n: i64) -> i64 {
	return history_width(l.plot[0].w, n, l.sidebar) - l.plot[0].w
}

max_scroll_y :: proc(l: Layout) -> i64 {
	return max(0, l.content_h - l.h)
}
