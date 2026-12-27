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
 r := b.l.system
 w := r.w
 if w >= dst.WIDE_W { w = (w-16)/2 }
 cpu := dst.Rect_I{r.x,r.y,w,120}
 memory := dst.Rect_I{r.x,r.y+208,w,120}
 if r.w >= dst.WIDE_W { memory = {r.x+w+16,r.y,w,120} }
 panel_text(b, "CPU", {cpu.x,cpu.y,cpu.w,16}, 13, INK)
 panel_text(b, "Memory", {memory.x,memory.y,memory.w,16}, 13, INK)
 cpu.y += 16
 memory.y += 16
 sys_graph(b, cpu, f, true)
 sys_graph(b, memory, f, false)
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
  b_fill(b, abs_to_screen(b,{x0,r.y+r.h-h,x1-x0,2}),MINT)
 }
}
