#+private
package dashboard_scene

import dst "state"
import po "panel_order"
import ui "../../vendor/gekko/ui"

rounded :: proc(b: ^Builder, r: dst.Rect_I, radius: int, c: Color) {
	if r.w <= 0 || r.h <= 0 || r.y >= b.vp.h || r.y+r.h <= 0 { return }
	sc := int(b.st.vp.scale)
	k := min(radius, int(r.w/2), int(r.h/2))
	if k <= 0 || sc < 1 || sc > 4 || b_tight(b) { b_fill(b,r,c); return }
	b_fill(b, {r.x,r.y+i64(k),r.w,r.h-2*i64(k)}, c)
	x, y, w, h := f32(r.x), f32(r.y), f32(r.w), f32(r.h)
	u := 1/f32(sc)
	// Rows with identical inset and full coverage are one rectangle; only
	// the anti-aliased boundary rows need separate edge pixels.
	n := k*sc
	for j := 0; j < n; {
		row, ok := ui.corner_row(n,j)
		if !ok { b_fail(b,.Inconsistent); return }
		run := 1
		if row.edge >= 1 {
			for j+run < n {
				nx, nok := ui.corner_row(n,j+run)
				if !nok { b_fail(b,.Inconsistent); return }
				if nx.inset != row.inset || nx.edge < 1 {break}
				run += 1
			}
		}
		d := u*f32(row.inset)
		rh := u*f32(run)
		edge := c
		edge[3] *= row.edge
		for top in ([2]f32{y+f32(j)*u, y+h-f32(j+run)*u}) {
			if row.edge >= 1 {
				op(b, Op{kind=.Fill,rect={x+d,top,w-2*d,rh},color=c})
				continue
			}
			if w > 2*(d+u) {
				op(b, Op{kind=.Fill,rect={x+d+u,top,w-2*(d+u),u},color=c})
			}
			op(b, Op{kind=.Fill,rect={x+d,top,u,u},color=edge})
			op(b, Op{kind=.Fill,rect={x+w-d-u,top,u,u},color=edge})
		}
		j += run
	}
}

glass_panel :: proc(b: ^Builder, r: dst.Rect_I) {
	rounded(b, abs_to_screen(b,r), PANEL_RADIUS, GLASS)
}

card_fill :: proc(b: ^Builder, r: dst.Rect_I) {
	if b.resident { rounded(b,r,CARD_RADIUS,TILE) } else { b_fill(b,r,C_CARD) }
}

// 8-dot clockwise spinner centered inside the 28x28 Refresh toolbar button.
draw_refresh_spinner :: proc(b: ^Builder, r: dst.Rect_I, frame: u8) {
	if r.y+r.h <= 0 || r.y >= b.vp.h { return }
	offs := [8][2]f32{
		{ 0.0, -6.5},
		{ 4.6, -4.6},
		{ 6.5,  0.0},
		{ 4.6,  4.6},
		{ 0.0,  6.5},
		{-4.6,  4.6},
		{-6.5,  0.0},
		{-4.6, -4.6},
	}
	cx := f32(r.x) + f32(r.w) * 0.5
	cy := f32(r.y) + f32(r.h) * 0.5
	head := int(frame % 8)
	for i in 0 ..< 8 {
		age := (head - i + 8) % 8
		alpha := f32(1.0) - f32(age) * 0.115
		sz := f32(3.0) if age <= 1 else f32(2.4)
		col := Color{MINT[0], MINT[1], MINT[2], alpha}
		op(b, Op{
			kind  = .Fill,
			rect  = {cx + offs[i][0] - sz * 0.5, cy + offs[i][1] - sz * 0.5, sz, sz},
			color = col,
		})
	}
}

panel_text :: proc(b: ^Builder, s: string, r: dst.Rect_I, size: f64, c: Color, align := Align.Left) {
	b_label(b,s,abs_to_screen(b,r),b.vp,size,c,align)
}

sidebar_button :: proc(b: ^Builder, slot: dst.Rect_I, id: ui.ID, name: string, selected, focused: bool, swatch := -1) {
	r := abs_to_screen(b,slot)
	if r.y+r.h <= 0 || r.y >= b.vp.h { return }
	if selected {
		rounded(b,r,BUTTON_RADIUS+1,SELECT_BORDER)
		rounded(b,{r.x+1,r.y+1,r.w-2,r.h-2},BUTTON_RADIUS,SELECT_FILL)
	} else {
		rounded(b,r,BUTTON_RADIUS,BUTTON)
	}
	b_target(b,r,id,{})
	if swatch >= 0 {
		rounded(b,{r.x+10,r.y+11,8,8},4,b_swatch(b,swatch))
		b_label(b,name,{r.x+26,r.y,r.w-32,r.h},r,13,INK,.Left)
	} else {
		b_label(b,name,r,r,12,INK if selected else DIM,.Center)
	}
	if focused {
		b_ring(b,r,2,FOCUS_RING)
		b_ring(b,{r.x+2,r.y+2,r.w-4,r.h-4},2,C_WHITE)
	}
}

compose_sidebar :: proc(b: ^Builder) {
	l := b.l
	folded := b.st.sidebar_folded
	compact := l.w < 740
	names := [3]string{"Today","Week","Month"}
	names_all := [5]string{"All agents","All models","All machines","All directories","All efforts"}; filter := names_all[int(b.src.grouping)]
	if has_multi_select(b.s) {
		filter = fmts(b, "%d selected", multi_selected_count(b.s))
	} else if b.st.provider > 0 && int(b.st.provider) <= len(b.src.catalog) {
		filter = b.src.catalog[b.st.provider - 1]
	}

	if !folded {
		P := len(b.src.catalog)
		vis_providers: i64 = 0
		for j in 0 ..< P {
			vi := view_index(P, b.st.range, i64(j)+1)
			if vi >= 0 && vi < len(b.src.empty) && !b.src.empty[vi] {
				vis_providers += 1
			}
		}
		glass_panel(b,{16,14,l.w-32 if compact else 233,204+36*vis_providers})
		panel_text(b,"Filters",{32,25,168,32},16,INK)
		toggle_slot := toolbar_slot(l.w,.Sidebar_Toggle,false)
		rounded(b,abs_to_screen(b,toggle_slot),BUTTON_RADIUS,BUTTON)
		panel_text(b,"«",toggle_slot,15,DIM,.Center)
		b_fill(b,abs_to_screen(b,{32,66,201,1}),DIVIDER)
		panel_text(b,"Date Range",{32,77,102,24},13,DIM)
		for action,j in ([3]Toolbar{.Previous,.Next,.Latest}) {
			slot := toolbar_slot(l.w,action)
			enabled := j==0 || b.src.history_days > 0
			icons := [3]string{"‹","›","»"}
			rounded(b,abs_to_screen(b,slot),BUTTON_RADIUS,BUTTON)
			panel_text(b,icons[j],slot,18,INK if enabled else Color{0.48,0.50,0.54,1},.Center)
		}
		for label, j in names {
			i := i64(j)
			id := reg_id(b,.Range,.Cost,i,"")
			sel := i64(b.st.range)==i && !(j == 0 && b.src.history_days == 1)
			sidebar_button(b,dst.range_slot(l,i),id,label,sel,b.s.keyboard_focus && b.st.focus==dst.Focus{.Range,i})
		}
		{
			yest_slot := toolbar_slot(l.w,.Yesterday)
			yest_sel := b.st.range == .Today && b.src.history_days == 1
			r := abs_to_screen(b,yest_slot)
			if r.y+r.h > 0 && r.y < b.vp.h {
				if yest_sel {
					rounded(b,r,BUTTON_RADIUS+1,SELECT_BORDER)
					rounded(b,{r.x+1,r.y+1,r.w-2,r.h-2},BUTTON_RADIUS,SELECT_FILL)
				} else {
					rounded(b,r,BUTTON_RADIUS,BUTTON)
				}
				b_label(b,"Yest",r,r,12,INK if yest_sel else DIM,.Center)
			}
		}
		{
			gran_actions := [4]Toolbar{.Gran_15m,.Gran_1h,.Gran_6h,.Gran_Day}
			gran_labels := [4]string{"15m","1h","6h","Day"}
			gran_values := [4]Granularity{.Min15,.Hourly,.SixHour,.Daily}
			for ga, gi in gran_actions {
				slot := toolbar_slot(l.w,ga)
				sel := b.src.granularity == gran_values[gi]
				r := abs_to_screen(b,slot)
				if r.y+r.h > 0 && r.y < b.vp.h {
					if sel {
						rounded(b,r,BUTTON_RADIUS+1,SELECT_BORDER)
						rounded(b,{r.x+1,r.y+1,r.w-2,r.h-2},BUTTON_RADIUS,SELECT_FILL)
					} else {
						rounded(b,r,BUTTON_RADIUS,BUTTON)
					}
					b_label(b,gran_labels[gi],r,r,11,INK if sel else DIM,.Center)
				}
			}
		}
		group_prev := toolbar_slot(l.w,.Group_Prev)
		group := toolbar_slot(l.w,.Group)
		rounded(b,abs_to_screen(b,{group_prev.x,group_prev.y,group_prev.w+group.w,group.h}),BUTTON_RADIUS,BUTTON)
		panel_text(b,"‹",group_prev,15,DIM,.Center)
		panel_text(b,group_title(b),{group.x+4,group.y,group.w-28,28},13,INK,.Center)
		panel_text(b,"›",{group.x+group.w-24,group.y,24,28},15,DIM,.Center)
		sidebar_button(b,dst.provider_slot(l,0),reg_id(b,.Provider,.Cost,-1,""),"All",b.st.provider==0 && !has_multi_select(b.s),b.s.keyboard_focus && b.st.focus==dst.Focus{.Provider,0})
		vis_slot: i64 = 0
		for key, j in b.src.catalog {
			i := i64(j)+1
			vi := view_index(P, b.st.range, i)
			if vi < 0 || vi >= len(b.src.empty) || b.src.empty[vi] { continue }
			vis_slot += 1
			id := reg_id(b,.Provider,.Cost,i-1,key)
			sidebar_button(b,dst.provider_slot(l,vis_slot),id,key,is_provider_selected(b.s,b.st,j),b.s.keyboard_focus && b.st.focus==dst.Focus{.Provider,i},j)
		}
	}
	x, w := l.left-16, l.cw+32
	if !compact || folded {glass_panel(b,{x,14,w,46})}
	if folded {
		toggle_slot := toolbar_slot(l.w,.Sidebar_Toggle,true)
		rounded(b,abs_to_screen(b,toggle_slot),BUTTON_RADIUS,BUTTON)
		panel_text(b,"»",toggle_slot,15,INK,.Center)
	}
	first := b.src.dates[DAYS-int(dst.days_in_range(b.st.range))]
	last := b.src.dates[DAYS-1]
	if compact && !folded && b.src.history_days > 0 {panel_text(b,fmts(b,"%02d/%02d–%02d/%02d",first.month,first.day,last.month,last.day),{94,25,l.w-190,30},11,DIM)}
	if !compact || folded {
		tz := string(b.src.tz_label[:b.src.tz_label_len]) if b.src.tz_label_len > 0 else "UTC"
		prefix: string
		if b.st.range == .Today && b.src.history_days == 1 {
			prefix = fmts(b,"Yesterday  ·  %02d/%02d %s  ·  ",last.month,last.day,tz)
		} else if b.src.history_days > 0 {
			prefix = fmts(b,"%04d/%02d/%02d – %04d/%02d/%02d %s  ·  ",first.year,first.month,first.day,last.year,last.month,last.day,tz)
		} else if b.st.range == .Today {
			prefix = fmts(b,"Today  ·  %02d/%02d %s  ·  ",last.month,last.day,tz)
		} else {
			prefix = fmts(b,"%s  ·  %02d/%02d – %02d/%02d %s  ·  ",names[int(b.st.range)],first.month,first.day,last.month,last.day,tz)
		}
		hx := l.left + 32 if folded else l.left
		hw := l.cw - 106 if folded else l.cw - 74
		panel_text(b,join_temp(b, prefix, filter),{hx,14,hw,46},13,DIM)
	}
	for action in ([2]Toolbar{.Settings,.Refresh}) {
		slot := toolbar_slot(l.w,action)
		if action == .Refresh && b.s.refreshing {
			r := abs_to_screen(b,slot)
			rounded(b,r,BUTTON_RADIUS+1,SELECT_BORDER)
			rounded(b,{r.x+1,r.y+1,r.w-2,r.h-2},BUTTON_RADIUS,SELECT_FILL)
			draw_refresh_spinner(b,r,b.s.refresh_frame)
		} else {
			rounded(b,abs_to_screen(b,slot),BUTTON_RADIUS,BUTTON)
			panel_text(b,"⚙" if action == .Settings else "↻",slot,18,INK,.Center)
		}
	}
	glass_panel(b,l.sections[.Overview])
	ov := l.sections[.Overview]
	panel_text(b,"Overview",{ov.x+16,ov.y+10,ov.w-88,32},15,INK)
	if b.src.status_note_len > 0 && b.mode != .Empty {
		note := string(b.src.status_note[:b.src.status_note_len])
		panel_text(b,note,{ov.x+124,ov.y+14,ov.w-196,24},SIZE_SMALL,{1,0.72,0.3,1},.Right)
	}
	if b.src.subscriptions.count > 0 { subscription_panel(b) }
	if b.mode != .Empty {
		chart := l.sections[.Charts]
		if b_collapsed(b,.Charts) {
			glass_panel(b,chart)
			panel_text(b,"Charts",{chart.x+16,chart.y+8,chart.w-88,26},15,INK)
		} else {
			for top in l.chart_top { glass_panel(b,{chart.x,top-16,chart.w,dst.CHART_H+26}) }
		}
		detail := l.sections[.Detail]
		glass_panel(b,detail)
		if b_collapsed(b,.Detail) {panel_text(b,"Details",{detail.x+16,detail.y+8,detail.w-88,26},15,INK)}
	}
	for id in po.DEFAULT {
		r := l.sections[id]
		if r.w == 0 || b.mode == .Empty && (id == .Charts || id == .Detail) {continue}
		color := MINT if b.st.drag.source == id else DIM
		for i in 0..<3 {
			b_fill(b,abs_to_screen(b,{r.x+r.w-32,r.y+20+4*i64(i),14,2}),color)
		}
	}
	if g := b.st.drag; g.over != .None {
		row := l.rows[g.over]
		switch g.side {
		case .Before: row.h = 4
		case .After: row.y += row.h-4; row.h = 4
		case .Left: row.w = (row.w-dst.GAP)/2
		case .Right:
			offset := (row.w-dst.GAP)/2+dst.GAP
			row.x += offset
			row.w -= offset
		}
		b_ring(b,abs_to_screen(b,row),2,MINT)
	}
}

overview :: proc(b: ^Builder) {
	v := current_view(b)
	t := v.total.t
	budget := b.src.budget
	for i in i64(0)..<4 {
		r := abs_to_screen(b,dst.card_slot(b.l,i))
		card_fill(b,r)
		title, value, caption: string
		amount := INK
		switch i {
		case 0:
			title, value = "Total Cost", usd(b,t.cost)
			caption = "Yesterday" if (b.st.range == .Today && b.src.history_days == 1) else ("Today" if b.st.range == .Today else fmts(b,"Last %d days",dst.days_in_range(b.st.range)))
		case 1:
			title = "Weekly Budget" if budget.weekly else "Daily Budget"
			if budget.custom_hours > 0 {title = fmts(b, "Rolling %dh Budget", budget.custom_hours)}
			if r.w >= 250 && (!budget.configured || !budget.measured) {
				progress_ring(b,r.x+36,r.y+40,0,DIM,"—")
				r.x += 60
				r.w -= 60
			}
			if !budget.configured {
				value, caption = "Not set", "Set a limit in Settings"
			} else if !budget.measured {
				value, caption = usd_exact(b,budget.limit), "Spend unavailable"
			} else {
				d, cap := budget.spend, budget.limit
				value = fmts(b,"%s / %s",usd_short(b,d,false),usd_exact(b,cap))
				width := i64(100)
				filled := width
				color := MINT
				if d.mag != 0 && d.neg { b_fail(b,.Malformed); return }
				ok, valid := dst.dec_le(d.mag,d.scale,cap.mag,cap.scale)
				if !valid { b_fail(b,.Malformed); return }
				if ok {
					length, measured := dst.bar_len(width,d.mag,d.scale,cap.mag,cap.scale)
					if !measured { b_fail(b,.Inconsistent); return }
					filled = length
				} else {
					color = {1,0.38,0.41,1}
					amount = color
				}
				if r.w >= 250 {
					label := fmts(b,"%d%%",filled)
					caption = "Used"
					if amount != INK { label,caption = ">100%", "Over budget" }
					progress_ring(b,r.x+36,r.y+40,filled,color,label)
					r.x += 60
					r.w -= 60
				} else {
					rounded(b,{r.x+12,r.y+62,r.w-24,6},3,{0.32,0.33,0.36,1})
					rounded(b,{r.x+12,r.y+62,(r.w-24)*filled/100,6},3,color)
				}
			}
		case 2:
			title, value = "Total Tokens", token_label(b,v.total.tokens)
			caption = fmts(b,"In %s / Out %s",token_label(b,t.input),token_label(b,t.output))
		case 3:
			title, value = "Cache Tokens", token_label(b,t.read+t.creation)
			caption = fmts(b,"Read %s / Created %s",token_label(b,t.read),token_label(b,t.creation))
		}
		b_label(b,title,{r.x+12,r.y+6,r.w-24,19},r,12,DIM,.Left)
		b_label(b,value,{r.x+12,r.y+25,r.w-24,29},r,18,amount,.Left)
		b_label(b,caption,{r.x+12,r.y+55,r.w-24,18},r,12,DIM,.Left)
	}
}

quota_primary :: proc(w,h: i16) -> i16 {
	if w < 0 {return h}
	if h < 0 {return w}
	return min(w,h)
}

subscription_panel :: proc(b: ^Builder) {
	l := b.l
	section := l.sections[.Subscription]
	top := section.y
	glass_panel(b,l.sections[.Subscription])
	panel_text(b,"Subscription Usage",{section.x+16,top+8,section.w-88,30},15,INK)
	if b_collapsed(b,.Subscription) {return}
	names := [5]string{"Claude Code","Codex","Gemini","Kiro","Muse"}
	for item,i in b.src.subscriptions.items[:b.src.subscriptions.count] {
		slot := dst.Rect_I{section.x+16+i64(i)%l.sub_cols*(l.sub_width+dst.GAP),top+44+i64(i)/l.sub_cols*112,l.sub_width,100}
		rounded(b,abs_to_screen(b,slot),CARD_RADIUS,TILE)
		name := names[item.provider]
		if item.stale { name = fmts(b,"%s  ·  Not current",name) }
		panel_text(b,name,{slot.x+12,slot.y+7,slot.w-24,20},13,INK)
		if slot.w >= 220 {
			v := quota_primary(item.weekly_or_credit,item.five_hour)
			text := fmts(b,"%d%%",v) if v >= 0 else "—"
			progress_ring(b,slot.x+36,abs_to_screen(b,slot).y+58,i64(max(v,0)),usage_color(max(v,0)),text)
			slot.x += 60
			slot.w -= 60
		}
		for value,j in ([2]i16{item.weekly_or_credit,item.five_hour}) {
			credit := item.provider == 3
			if credit && j == 1 {break}
			y := slot.y+48 if credit else slot.y+33+30*i64(j)
			row := "Credits" if credit else ("Weekly" if j == 0 else "5-Hour")
			panel_text(b,row,{slot.x+12,y,62,20},12,DIM)
			width := slot.w-132
			track := abs_to_screen(b,{slot.x+74,y+7,width,6})
			rounded(b,track,3,{0.32,0.33,0.36,1})
			label := "—"
			if value >= 0 {
				track.w = width*i64(value)/100
				rounded(b,track,3,usage_color(value))
				label = fmts(b,"%d%%",value)
			}
			panel_text(b,label,{slot.x+slot.w-56,y,44,20},12,INK,.Right)
		}
	}
}

// Coalesce adjacent pixels with identical coverage and colour into a
// single decoration. A row crosses each radial boundary at most once.
progress_ring :: proc(b: ^Builder, cx,cy: i64, pct: i64, tint: Color, text: string) {
	if cy+24 <= 0 || cy-24 >= b.vp.h { return }
	if b_tight(b) {
		// Square outline: a track plus the tint when anything is filled.
		sq := dst.Rect_I{cx-24,cy-24,48,48}
		b_ring(b,sq,5,tint if pct > 0 else Color{0.32,0.33,0.36,1})
		b_label(b,text,{cx-22,cy-12,44,24},b.vp,12,INK,.Center)
		return
	}
	scale := int(b.st.vp.scale)
	radius := 24*scale
	unit := 1/f32(scale)
	sweep := ui.clockwise_sweep(f64(pct)/100)
	for row in 0..<2*radius {
		span, ok := ui.ring_row(radius,5*scale,row)
		if !ok { b_fail(b,.Inconsistent); return }
		for side in ([2]int{-1,1}) {
			start := span.first
			last: Color
			for x in span.first..=span.end {
				c := Color{0.32,0.33,0.36,1}
				if ui.sweep_contains(sweep,f64(side)*(f64(x)+0.5),f64(row-radius)+0.5) { c = tint }
				if x == span.first { c[3] *= span.inner }
				if x == span.end-1 { c[3] *= span.outer }
				if x != start && (c != last || x == span.end) {
					left := start if side > 0 else -x
					if last[3] > 0 {
						op(b,Op{kind=.Fill,rect={f32(cx)+f32(left)*unit,f32(cy-24)+f32(row)*unit,f32(x-start)*unit,unit},color=last})
					}
					start = x
				}
				last = c
			}
		}
	}
	b_label(b,text,{cx-22,cy-12,44,24},b.vp,12,INK,.Center)
}

usage_color :: proc(remaining: i16) -> Color {
	if remaining < 25 { return RESIDENT_HOVER }
	if remaining < 70 { return {0.64,0.87,0.23,1} }
	return {0.21,0.83,0.45,1}
}

group_title :: proc(b: ^Builder) -> string {
	titles := [5]string{"Agents","Models","Machines","Directories","Efforts"}; return titles[int(b.src.grouping)]
}
