package dashboard_scene

import sm "../sys_metrics"
import dst "state"

Sys_Hover_Kind :: enum u8 { None, Cpu_Plot, Mem_Plot, Core, Mem_Segment }

system_toggle_count :: proc(s: ^Scene) -> u64 {
	if s == nil || !s.initialized { return 0 }
	return s.sys_toggle_serial
}

set_system :: proc(s: ^Scene, f: ^sm.Frame) -> (changed: bool, err: Error) {
	if s == nil || !s.initialized { return false, .Closed }
	if s.busy { return false, .Busy }
	if f == nil { return false, .Malformed }
	s.busy = true
	defer s.busy = false
	prev_frame, prev_have := s.sys_frame, s.sys_have
	s.sys_frame, s.sys_have = f^, true
	if !s.resident || s.st.status != .Ready || .System in s.st.collapsed { return false, .None }
	mode := dst.mode_of(s.st, source_info(&s.src))
	if mode != .Normal { return false, .None }
	l, ok := layout_cached(s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), true, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	section := l.sections[.System]
	if !ok || section.w <= 0 || section.h <= 0 || section.y + section.h <= s.st.sy || section.y >= s.st.sy + s.st.vp.h { return false, .None }
	if e := stage_and_commit(s, s.st, &s.src, s.reason); e != .None {
		s.sys_frame, s.sys_have = prev_frame, prev_have
		return false, e
	}
	return true, .None
}

// Compose the System section using document coordinates and existing quad primitives.
@(private)
compose_system_panel :: proc(b: ^Builder) {
 section := b.l.sections[.System]
 if section.w <= 0 { return }
 glass_panel(b, section)
 panel_text(b, "System", {section.x+16,section.y+8,section.w-88,26}, 15, INK)
 if b_collapsed(b, .System) { return }
 if !b.s.sys_have {
  panel_text(b, "Waiting for first sample…", {section.x+16,section.y+44,section.w-32,24}, 13, DIM)
  return
 }
 f := &b.s.sys_frame
 header_cpu := "CPU —"
 if f.cpu.present { header_cpu = fmts(b,"CPU %d%%",(int(f.cpu.busy)+5)/10) }
 header_mem := "Memory —"
 if f.mem.present && f.mem.total > 0 { header_mem = fmts(b,"Memory %d%%",(u128(f.mem.used)*100+u128(f.mem.total)/2)/u128(f.mem.total)) }
 panel_text(b,fmts(b,"%s  %s",header_cpu,header_mem),{section.x+100,section.y+8,section.w-150,26},12,DIM,.Right)
 r := b.l.system
 w := r.w
 if w >= dst.WIDE_W { w = (w-16)/2 }
 cpu := dst.Rect_I{r.x,r.y,w,120}
 memory := dst.Rect_I{r.x,r.y+208,w,120}
 if r.w >= dst.WIDE_W { memory = {r.x+w+16,r.y,w,120} }
 cpu_label := "CPU"
 if f.cpu.present { cpu_label = fmts(b,"CPU  user %d%% · sys %d%% · nice %d%% · idle %d%%",(int(f.cpu.user)+5)/10,(int(f.cpu.system)+5)/10,(int(f.cpu.nice)+5)/10,(int(f.cpu.idle)+5)/10) }
 panel_text(b, cpu_label, {cpu.x,cpu.y,cpu.w,16}, 10, INK)
 panel_text(b, "Memory", {memory.x,memory.y,memory.w,16}, 13, INK)
 cpu.y += 16
 memory.y += 16
 sys_graph(b, cpu, f, true)
 sys_graph(b, memory, f, false)
 sys_strips(b, cpu, memory, f)
 if !f.cpu.present { panel_text(b, "CPU —", {cpu.x,cpu.y+120,cpu.w,24}, 12, DIM) }
}

@(private)
sys_graph :: proc(b: ^Builder, r: dst.Rect_I, f: ^sm.Frame, cpu: bool) {
 for k in 1..=3 { b_fill(b, abs_to_screen(b, {r.x,r.y+r.h*i64(k)/4,r.w,1}), DIM) }
 panel_text(b, "100%", {r.x,r.y,r.w,14}, 10, DIM, .Right)
 points: [60]sm.Point
 valid: [60]bool
 for i in 0..<int(f.history.count) {
  p := sm.history_at(&f.history, i)
  age := i128(f.now_ns)-i128(p.at_ns)
  if age < 0 || age >= i128(sm.WINDOW_NS) { continue }
  c := 59-int(age/i128(sm.INTERVAL_NS))
  points[c], valid[c] = p, true
 }
 for p,c in points {
  if !valid[c] { continue }
  value: i64
  if cpu { if !p.cpu_present {continue}; value = i64(p.busy) } else {
   if !p.mem_present || p.mem_total == 0 {continue}
   value = i64(min(u128(1000), u128(p.mem_used)*1000/u128(p.mem_total)))
  }
  value = clamp(value,0,1000)
  x0 := r.x+r.w*i64(c)/60
  x1 := r.x+r.w*i64(c+1)/60
  h := r.h*value/1000
  tint := MINT
  tint[3] = 0.25
  b_fill(b, abs_to_screen(b,{x0,r.y+r.h-h,x1-x0,h}),tint)
  b_fill(b, abs_to_screen(b,{x0,min(r.y+r.h-2,r.y+r.h-h),x1-x0,2}),MINT)
 }
}

// All segment geometry is derived from the same bounded partition.
@(private)
mem_segment_edges :: proc(m: ^sm.Mem, x, w: i32) -> (edges: [6]i32) {
 edges[0] = x
 if m == nil || !m.present || m.total == 0 || w <= 0 { return }
 app := min(m.app, m.used)
 wired := min(m.wired, m.used-app)
 compressed := m.used-app-wired
 cached := min(m.cached, m.available)
 values := [5]u64{app, wired, compressed, cached, m.available-cached}
 prefix: u128
 for v, i in values {
  prefix += u128(v)
  edges[i+1] = x+i32(u128(w)*prefix/u128(m.total))
 }
 return
}

@(private)
sys_strips :: proc(b: ^Builder, cpu, memory: dst.Rect_I, f: ^sm.Frame) {
 n := min(int(f.cpu.ncores), sm.MAX_CORES)
 if f.cpu.present && n > 0 {
  per_row := max(i64(1), (cpu.w+1)/3)
  rows := (i64(n)+per_row-1)/per_row
  bar_w := (cpu.w-(per_row-1))/per_row
  row_h := (64-(rows-1)*2)/rows
  for i in 0..<n {
   if !f.cpu.core_present[i] { continue }
   x := cpu.x+i64(i)%per_row*(bar_w+1)
   y := cpu.y+128+i64(i)/per_row*(row_h+2)
   h := max(i64(1),row_h*i64(min(f.cpu.core[i],1000))/1000)
   b_fill(b, abs_to_screen(b,{x,y+row_h-h,bar_w,h}),MINT)
  }
 }
 m := &f.mem
 if m.present && m.total > 0 && memory.w > 0 {
  edges := mem_segment_edges(m,i32(memory.x),i32(memory.w))
  colors := [5]Color{MINT, {0.30,0.55,0.85,1}, {0.65,0.45,0.80,1}, {0.85,0.70,0.35,1}, {0.32,0.33,0.36,1}}
  for i in 0..<5 {
   if edges[i+1] > edges[i] { b_fill(b,abs_to_screen(b,{i64(edges[i]),memory.y+128,i64(edges[i+1]-edges[i]),12}),colors[i]) }
  }
  panel_text(b,fmts(b,"Used %s / %s GB (%d%%) · Available %s GB",sys_gb(b,m.used),sys_gb(b,m.total),(u128(m.used)*100+u128(m.total)/2)/u128(m.total),sys_gb(b,m.available)),{memory.x,memory.y+140,memory.w,13},10,DIM)
  panel_text(b,fmts(b,"App %s · Wired %s · Compressed %s",sys_gb(b,m.app),sys_gb(b,m.wired),sys_gb(b,m.compressed)),{memory.x,memory.y+153,memory.w,13},10,DIM)
  panel_text(b,fmts(b,"Active %s · Cached %s",sys_gb(b,m.active),sys_gb(b,m.cached)),{memory.x,memory.y+166,memory.w,13},10,DIM)
  swap := "Swap unavailable"
  if m.swap_present { swap = fmts(b,"Swap %s / %s GB",sys_gb(b,m.swap_used),sys_gb(b,m.swap_total)) }
  panel_text(b,swap,{memory.x,memory.y+179,memory.w,13},10,DIM)
 }
}

@(private)
sys_gb :: proc(b: ^Builder, bytes: u64) -> string {
 t := (u128(bytes)*10+(u128(1)<<29))>>30
 return fmts(b,"%d.%d",t/10,t%10)
}

@(private)
system_collapse_slot :: proc(l: dst.Layout) -> dst.Rect_I { return dst.collapse_slot(l.sections[.System]) }

@(private)
system_hit :: proc(s: ^Scene, x,y: f64) -> (Sys_Hover_Kind,int) {
 if !s.resident || !s.sys_have || s.st.status != .Ready || .System in s.st.collapsed || !inside(s,x,y) || dst.mode_of(s.st,source_info(&s.src)) != .Normal { return .None,0 }
 l,ok := layout_cached(s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,false,s.st.sidebar_folded,s.st.collapsed)
 if !ok { return .None,0 }
 r := l.system
 w := r.w
 if w >= dst.WIDE_W { w = (w-16)/2 }
 cpu := dst.Rect_I{r.x,r.y+16,w,120}
 mem := dst.Rect_I{r.x,r.y+224,w,120}
 if r.w >= dst.WIDE_W { mem = {r.x+w+16,r.y+16,w,120} }
 px,py := i64(x),i64(y)+s.st.sy
 plots := [2]dst.Rect_I{cpu,mem}
 for q,i in plots {
  if px >= q.x && px < q.x+q.w && py >= q.y && py < q.y+q.h && q.w > 0 {
   for c in 0..<60 { if px < q.x+q.w*i64(c+1)/60 { return (.Cpu_Plot if i == 0 else .Mem_Plot),c } }
  }
 }
 n := min(int(s.sys_frame.cpu.ncores),sm.MAX_CORES)
 if s.sys_frame.cpu.present && n > 0 && px >= cpu.x && px < cpu.x+cpu.w && py >= cpu.y+128 && py < cpu.y+192 {
  per := max(i64(1),(cpu.w+1)/3); rows := (i64(n)+per-1)/per
  bw := (cpu.w-(per-1))/per; rh := (64-(rows-1)*2)/rows
  col := (px-cpu.x)/(bw+1); row := (py-cpu.y-128)/(rh+2); idx := int(row*per+col)
  if idx < n && (px-cpu.x)%(bw+1) < bw && (py-cpu.y-128)%(rh+2) < rh && s.sys_frame.cpu.core_present[idx] { return .Core,idx }
 }
 m := &s.sys_frame.mem
 if m.present && m.total > 0 && px >= mem.x && px < mem.x+mem.w && py >= mem.y+128 && py < mem.y+140 {
  edges := mem_segment_edges(m,i32(mem.x),i32(mem.w))
  for i in 0..<5 { if px >= i64(edges[i]) && px < i64(edges[i+1]) { return .Mem_Segment,i } }
 }
 return .None,0
}

@(private)
compose_system_tooltip :: proc(b: ^Builder) {
 kind,idx := b.s.sys_hover_kind,b.s.sys_hover_idx
 if kind == .None { return }
 f := &b.s.sys_frame
 title := ""
 detail := ""
 extra := ""
 #partial switch kind {
 case .Core:
  if idx < 0 || idx >= int(f.cpu.ncores) || idx >= sm.MAX_CORES { return }
  title = fmts(b,"Core %d · %d%%",idx,(int(f.cpu.core[idx])+5)/10)
 case .Mem_Segment:
  if idx < 0 || idx >= 5 || f.mem.total == 0 { return }
  m := &f.mem; app := min(m.app,m.used); wired := min(m.wired,m.used-app); cached := min(m.cached,m.available)
  values := [5]u64{app,wired,m.used-app-wired,cached,m.available-cached}
  names := [5]string{"App","Wired","Compressed","Cached","Free"}
  title = fmts(b,"%s · %s GB · %d%%",names[idx],sys_gb(b,values[idx]),(u128(values[idx])*100+u128(m.total)/2)/u128(m.total))
 case .Cpu_Plot,.Mem_Plot:
  if idx < 0 || idx >= 60 { return }
  found := false; point: sm.Point
  for i in 0..<int(f.history.count) {
   p := sm.history_at(&f.history,i); age := i128(f.now_ns)-i128(p.at_ns)
   if age >= 0 && age < i128(sm.WINDOW_NS) && 59-int(age/i128(sm.INTERVAL_NS)) == idx { point,found = p,true }
  }
  title = fmts(b,"-%ds",59-idx)
  if !found { title = fmts(b,"-%ds · no sample",59-idx) } else {
   cpu := "CPU —"; mem := "Memory —"
   if point.cpu_present { cpu = fmts(b,"CPU %d%% (user %d%% · sys %d%% · nice %d%% · idle %d%%)",(int(point.busy)+5)/10,(int(point.user)+5)/10,(int(point.system)+5)/10,(int(point.nice)+5)/10,(int(point.idle)+5)/10) }
   if point.mem_present && point.mem_total > 0 { mem = fmts(b,"Memory %d%% · %s / %s GB",(u128(point.mem_used)*100+u128(point.mem_total)/2)/u128(point.mem_total),sys_gb(b,point.mem_used),sys_gb(b,point.mem_total)) }
   detail,extra = cpu,mem
  }
 case: return
 }
 box := dst.Rect_I{max(i64(0),min(b.l.system.x,b.vp.w-360)),max(i64(0),min(b.l.system.y-b.st.sy,b.vp.h-72)),min(i64(360),b.vp.w),72}
 b_fill(b,box,Color{0.1,0.12,0.15,0.94})
 b_ring(b,box,1,Color{0.52,0.60,0.66,0.65})
 b_label(b,title,{box.x+8,box.y+4,box.w-16,20},b.vp,12,INK,.Left)
 if detail != "" { b_label(b,detail,{box.x+8,box.y+24,box.w-16,20},b.vp,10,DIM,.Left) }
 if extra != "" { b_label(b,extra,{box.x+8,box.y+44,box.w-16,20},b.vp,10,DIM,.Left) }
}
