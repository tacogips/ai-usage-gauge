package dashboard_scene

// Daily/sub-day chart composition, stacked segments, detail/breakdown panels,
// and semi-transparent hover breakdown tooltips.

import "core:math"
import dst "state"
import uw "../usage_windows"

@(private)
compose_chart :: proc(b: ^Builder, ci: int) {
	v := current_view(b)
	metric := dst.Metric.Cost if ci == 0 else dst.Metric.Tokens
	color := b_teal(b) if ci == 0 else (LILAC if b.resident else C_INDIGO)
	n := dst.days_in_range(b.st.range)
	plot_doc := b.l.plot[ci]
	plot := abs_to_screen(b, plot_doc)
	title := dst.Rect_I{plot_doc.x-dst.GUTTER, b.l.chart_top[ci], plot_doc.w+dst.GUTTER, dst.CHART_TITLE_H}
	// The first chart's title stops short of the chart nav icons (‹ › ») and collapse button.
	if b.l.sidebar && ci == 0 {
		title.w -= 156
		if csec := b.l.sections[.Charts]; csec.w > 0 {
			icons := [3]string{"‹", "›", "»"}
			for action, j in ([3]Toolbar{.Previous, .Next, .Latest}) {
				slot := chart_nav_slot(csec, action)
				if slot.w <= 0 { continue }
				enabled := j == 0 || b.src.history_days > 0
				rounded(b, abs_to_screen(b, slot), BUTTON_RADIUS, BUTTON)
				panel_text(b, icons[j], slot, 17, INK if enabled else Color{0.48, 0.50, 0.54, 1}, .Center)
			}
		}
	}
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
