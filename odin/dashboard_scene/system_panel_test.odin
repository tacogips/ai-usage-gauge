#+test
package dashboard_scene

import "core:testing"
import "core:mem"
import "core:strings"
import sm "../sys_metrics"
import dst "state"
import po "panel_order"

@(test)
test_system_frame_guards_and_copy :: proc(t: ^testing.T) {
	frame := sm.Frame{seq = 37}
	_, closed := set_system(nil, &frame)
	testing.expect_value(t, closed, Error.Closed)
	s: Scene
	testing.expect_value(t, init(&s, 800, 600, 1), Error.None)
	defer destroy(&s)
	s.busy = true
	_, busy := set_system(&s, &frame)
	testing.expect_value(t, busy, Error.Busy)
	s.busy = false
	changed, err := set_system(&s, &frame)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !changed && s.sys_have && s.sys_frame.seq == 37)
	frame.seq = 42
	testing.expect_value(t, s.sys_frame.seq, u64(37))
}

@(test)
test_system_collapse_pointer_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	s: Scene
	if !testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None) { return }
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	if !testing.expect_value(t, replace_source(&s, fixture_input(f)), Error.None) { return }
	l, ok := layout_cached(&s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), true, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	if !testing.expect(t, ok) { return }
	_, s.st.sy = dst.max_offsets(s.st, source_info(&s.src))
	slot := dst.collapse_slot(l.sections[.System])
	x, y := f64(slot.x+2), f64(slot.y+2-s.st.sy)
	hit, _ := dst.panel_hit(l, slot.x+2, slot.y+2, true, .None)
	testing.expect_value(t, hit, po.Panel.None)
	_, e := on_pointer(&s, .Down, x, y)
	testing.expect_value(t, e, Error.None)
	testing.expect(t, s.st.drag.source == .None && !s.st.press.valid)
	out, e2 := on_pointer(&s, .Up, x, y)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, out.changed && .System in s.st.collapsed)
	testing.expect_value(t, system_toggle_count(&s), u64(1))
	l, ok = layout_cached(&s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), true, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	if !testing.expect(t, ok) { return }
	testing.expect_value(t, l.sections[.System].h, i64(dst.COLLAPSED_H-16))
	slot = dst.collapse_slot(l.sections[.System])
	x, y = f64(slot.x+2), f64(slot.y+2-s.st.sy)
	_, e = on_pointer(&s, .Down, x, y)
	testing.expect_value(t, e, Error.None)
	out, e2 = on_pointer(&s, .Up, x, y)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, out.changed && .System not_in s.st.collapsed)
	testing.expect_value(t, system_toggle_count(&s), u64(2))
}

@(test)
test_system_memory_segments :: proc(t: ^testing.T) {
 gib :: u64(1)<<30
 cases := [3]sm.Mem{
  {present=true,total=32*gib,used=112*gib/10,available=32*gib-112*gib/10,app=81*gib/10,wired=2*gib,compressed=11*gib/10,cached=43*gib/10},
  {present=true,total=32*gib,used=30*gib,available=2*gib,app=20*gib,wired=10*gib,cached=10*gib},
  {present=true,total=32*gib,used=32*gib,available=0,app=20*gib,wired=10*gib,compressed=8*gib},
 }
 expected := [3][5]u64{
  {81*gib/10,2*gib,112*gib/10-81*gib/10-2*gib,43*gib/10,32*gib-112*gib/10-43*gib/10},
  {20*gib,10*gib,0,2*gib,0},
  {20*gib,10*gib,2*gib,0,0},
 }
 for &m,ci in cases {
  e := mem_segment_edges(&m,17,320)
  testing.expect_value(t,e[0],i32(17)); testing.expect_value(t,e[5],i32(337))
  prefix: u128
  for v,i in expected[ci] {
   prefix += u128(v)
   testing.expect(t,e[i] <= e[i+1])
   testing.expect_value(t,e[i+1],i32(17+320*prefix/u128(m.total)))
  }
 }
}

@(test)
test_system_memory_hit_pixels :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 s: Scene
 if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) { return }
 defer destroy(&s)
 f := fixture_make(); defer fixture_destroy(&f)
 if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) { return }
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 gib :: u64(1)<<30
 s.sys_have = true
 s.sys_frame.mem = {present=true,total=32*gib,used=30*gib,available=2*gib,app=20*gib,wired=10*gib,cached=10*gib}
 l,ok := layout_cached(&s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,false,s.st.sidebar_folded,s.st.collapsed)
 if !testing.expect(t,ok) { return }
 w := (l.system.w-16)/2
 x := l.system.x+w+16; y := l.system.y+16+128-s.st.sy
 edges := mem_segment_edges(&s.sys_frame.mem,i32(x),i32(w))
 for i in 0..<5 {
  for px in edges[i]..<edges[i+1] {
   kind,idx := system_hit(&s,f64(px),f64(y))
   testing.expect(t,kind == .Mem_Segment && idx == i)
  }
 }
 testing.expect_value(t,edges[4],edges[5])
 kind,_ := system_hit(&s,f64(edges[5]),f64(y))
 testing.expect(t,kind != .Mem_Segment)
}

@(test)
test_system_core_hits_and_cached_tooltip :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 s: Scene
 if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) { return }
 defer destroy(&s)
 f := fixture_make(); defer fixture_destroy(&f)
 if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) { return }
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 gib :: u64(1)<<30
 frame := sm.Frame{cpu={present=true,ncores=128},mem={present=true,total=32*gib,used=30*gib,available=2*gib,app=20*gib,wired=10*gib,cached=10*gib}}
 for i in 0..<128 { frame.cpu.core_present[i] = true; frame.cpu.core[i] = 500 }
 changed,err := set_system(&s,&frame)
 testing.expect(t,changed && err == .None)
 l,ok := layout_cached(&s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,false,s.st.sidebar_folded,s.st.collapsed)
 if !testing.expect(t,ok) { return }
 testing.expect_value(t,l.sections[.System].h,i64(dst.SYSTEM_H_WIDE-16))
 w := (l.system.w-16)/2; per := max(i64(1),(w+1)/3); rows := (128+per-1)/per
 bw := (w-(per-1))/per; rh := (64-(rows-1)*2)/rows
 testing.expect(t,bw >= 2 && rh >= 20)
 for i in 0..<128 {
  x := l.system.x+i64(i)%per*(bw+1)
  y := l.system.y+16+128+i64(i)/per*(rh+2)-s.st.sy
  kind,idx := system_hit(&s,f64(x),f64(y))
  testing.expect(t,kind == .Core && idx == i)
 }
 edges := mem_segment_edges(&frame.mem,i32(l.system.x+w+16),i32(w))
 _,e := on_pointer(&s,.Move,f64(edges[3]),f64(l.system.y+16+128-s.st.sy))
 testing.expect_value(t,e,Error.None)
 raw,tip := false,false
 for label in view(&s).labels {
  if strings.contains(label.text,"Cached 10.0") { raw = true }
  if strings.contains(label.text,"Cached · 2.0 GB") { tip = true }
 }
 testing.expect(t,raw && tip)
}

@(test)
test_system_history_tooltip_and_gap :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 s: Scene
 if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) { return }
 defer destroy(&s)
 f := fixture_make(); defer fixture_destroy(&f)
 if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) { return }
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 gib :: u64(1)<<30
 frame := sm.Frame{now_ns=60*sm.INTERVAL_NS,mem={present=true,total=32*gib,used=20*gib,available=12*gib}}
 sm.history_record(&frame.history,{at_ns=frame.now_ns-2*sm.INTERVAL_NS,cpu_present=true,busy=500,mem_present=true,mem_used=4*gib,mem_total=32*gib})
 _,err := set_system(&s,&frame); testing.expect_value(t,err,Error.None)
 l,ok := layout_cached(&s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,false,s.st.sidebar_folded,s.st.collapsed)
 if !testing.expect(t,ok) { return }
 w := (l.system.w-16)/2; y := f64(l.system.y+20-s.st.sy)
 x := l.system.x+w*57/60
 _,err = on_pointer(&s,.Move,f64(x),y); testing.expect_value(t,err,Error.None)
 found := false
 for label in view(&s).labels { if strings.contains(label.text,"4.0 / 32.0 GB") { found = true } }
 testing.expect(t,found)
 x = l.system.x+w*55/60
 _,err = on_pointer(&s,.Move,f64(x),y); testing.expect_value(t,err,Error.None)
 found = false
 for label in view(&s).labels { if strings.contains(label.text,"no sample") { found = true } }
 testing.expect(t,found)
}

@(test)
test_system_stage_failure_and_cancelled_collapse :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 fa := Fail_Alloc{backing=context.allocator}
 alloc := mem.Allocator{procedure=fail_alloc_proc,data=&fa}
 s: Scene
 if !testing.expect_value(t,init_resident(&s,960,720,1,alloc),Error.None) { return }
 defer destroy(&s)
 f := fixture_make(); defer fixture_destroy(&f)
 if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) { return }
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 first := sm.Frame{seq=1}; changed,err := set_system(&s,&first)
 testing.expect(t,changed && err == .None)
 fa.fail_at = fa.count+1
 second := sm.Frame{seq=2}
 changed,err = set_system(&s,&second)
 testing.expect(t,!changed && err != .None && fa.failed && s.sys_frame.seq == 1)
 fa.fail_at = 0; fa.failed = false
 l,ok := layout_cached(&s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,false,s.st.sidebar_folded,s.st.collapsed)
 if !testing.expect(t,ok) { return }
 slot := system_collapse_slot(l); x,y := f64(slot.x+2),f64(slot.y+2-s.st.sy)
 _,err = on_pointer(&s,.Down,x,y); testing.expect_value(t,err,Error.None)
 _,err = on_pointer(&s,.Up,0,0); testing.expect_value(t,err,Error.None)
 testing.expect(t,!s.sys_collapse_pressed && .System not_in s.st.collapsed && system_toggle_count(&s) == 0)
 _,err = on_pointer(&s,.Down,x,y); testing.expect_value(t,err,Error.None)
 fa.fail_at = fa.count+1
 _,err = on_pointer(&s,.Up,x,y)
 testing.expect(t,err != .None && fa.failed && .System not_in s.st.collapsed && system_toggle_count(&s) == 0 && s.sys_frame.seq == 1)
 fa.fail_at = 0
}

@(test)
test_system_memory_paint_matches_hit :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 s: Scene
 if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) { return }
 defer destroy(&s)
 f := fixture_make(); defer fixture_destroy(&f)
 if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) { return }
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 gib :: u64(1)<<30
 cases := [3]sm.Mem{
  {present=true,total=32*gib,used=112*gib/10,available=32*gib-112*gib/10,app=81*gib/10,wired=2*gib,compressed=11*gib/10,cached=43*gib/10},
  {present=true,total=32*gib,used=30*gib,available=2*gib,app=20*gib,wired=10*gib,cached=10*gib},
  {present=true,total=32*gib,used=32*gib,available=0,app=20*gib,wired=10*gib,compressed=8*gib},
 }
 l,ok := layout_cached(&s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,false,s.st.sidebar_folded,s.st.collapsed)
 if !testing.expect(t,ok) { return }
 w := (l.system.w-16)/2; x := l.system.x+w+16; y := l.system.y+144-s.st.sy
 colors := [5]Color{MINT,{0.30,0.55,0.85,1},{0.65,0.45,0.80,1},{0.85,0.70,0.35,1},{0.32,0.33,0.36,1}}
 for m,ci in cases {
  frame := sm.Frame{mem=m}; changed,err := set_system(&s,&frame)
  testing.expect(t,changed && err == .None)
  if ci == 0 {
   app,cached := false,false
   for label in view(&s).labels {
    if strings.contains(label.text,"App 8.1") { app = true }
    if strings.contains(label.text,"Cached 4.3") { cached = true }
   }
   testing.expect(t,app && cached)
  }
  edges := mem_segment_edges(&frame.mem,i32(x),i32(w))
  for i in 0..<5 {
   found := 0
   for cmd in view(&s).commands {
    if cmd.color == colors[i] && cmd.rect.top == f32(y) && cmd.rect.height == 12 {
     if cmd.rect.left == f32(edges[i]) && cmd.rect.width == f32(edges[i+1]-edges[i]) { found += 1 }
     testing.expect(t,cmd.rect.left >= f32(x) && cmd.rect.left+cmd.rect.width <= f32(x+w))
    }
   }
   testing.expect_value(t,found,1 if edges[i+1] > edges[i] else 0)
   for px in edges[i]..<edges[i+1] {
    kind,idx := system_hit(&s,f64(px),f64(y))
    testing.expect(t,kind == .Mem_Segment && idx == i)
   }
  }
 }
}

@(test)
test_system_graph_time_window :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 s: Scene
 if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) { return }
 defer destroy(&s)
 f := fixture_make(); defer fixture_destroy(&f)
 if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) { return }
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 frame := sm.Frame{now_ns=60*sm.INTERVAL_NS}
 frame.history.count = 3
 frame.history.points[0] = {at_ns=0,cpu_present=true,busy=900}
 frame.history.points[1] = {at_ns=sm.INTERVAL_NS/2,cpu_present=true,busy=500}
 frame.history.points[2] = {at_ns=frame.now_ns-3*sm.INTERVAL_NS,cpu_present=true,busy=300}
 _,err := set_system(&s,&frame); testing.expect_value(t,err,Error.None)
 l,ok := layout_cached(&s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,false,s.st.sidebar_folded,s.st.collapsed)
 if !testing.expect(t,ok) { return }
 w := (l.system.w-16)/2
 tint := MINT; tint[3] = 0.25
 oldest,gap,recent := 0,0,0
 for cmd in view(&s).commands {
  if cmd.color != tint { continue }
  if cmd.rect.left == f32(l.system.x) { oldest += 1 }
  if cmd.rect.left == f32(l.system.x+w*57/60) { gap += 1 }
  if cmd.rect.left == f32(l.system.x+w*56/60) { recent += 1 }
 }
 testing.expect(t,oldest == 1 && gap == 0 && recent == 1)
}

@(test)
test_system_narrow_core_geometry_and_budget :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 s: Scene
 if !testing.expect_value(t,init_resident(&s,320,720,1,context.allocator),Error.None) { return }
 defer destroy(&s)
 f := fixture_make(); defer fixture_destroy(&f)
 if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) { return }
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 frame := sm.Frame{now_ns=60*sm.INTERVAL_NS,cpu={present=true,ncores=128},mem={present=true,total=100,used=50,available=50}}
 frame.history.count = 60
 for i in 0..<60 { frame.history.points[i] = {at_ns=i64(i+1)*sm.INTERVAL_NS,cpu_present=true,busy=500,mem_present=true,mem_used=50,mem_total=100} }
 for i in 0..<128 { frame.cpu.core_present[i]=true; frame.cpu.core[i]=500 }
 _,err := set_system(&s,&frame); testing.expect_value(t,err,Error.None)
 l,ok := layout_cached(&s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,false,s.st.sidebar_folded,s.st.collapsed)
 if !testing.expect(t,ok) { return }
 testing.expect_value(t,l.sections[.System].h,i64(dst.SYSTEM_H_NARROW-16))
 w := l.system.w; per := max(i64(1),(w+1)/3); rows := (128+per-1)/per
 bw := (w-(per-1))/per; rh := (64-(rows-1)*2)/rows
 testing.expect(t,bw >= 2 && rh >= 20)
 for i in 0..<128 {
  x := l.system.x+i64(i)%per*(bw+1)
  y := l.system.y+144+i64(i)/per*(rh+2)-s.st.sy
  kind,idx := system_hit(&s,f64(x),f64(y))
  testing.expect(t,kind == .Core && idx == i)
 }
 _,err = on_pointer(&s,.Move,f64(l.system.x),f64(l.system.y+144-s.st.sy))
 testing.expect_value(t,err,Error.None)
 builder := Builder{s=&s,a=context.temp_allocator,st=s.st,src=&s.src,l=l,sy=s.st.sy,vp={0,0,s.st.vp.w,s.st.vp.h},resident=true}
 builder.ops = make([dynamic]Op,context.temp_allocator)
 builder.labels = make([dynamic]Label,context.temp_allocator)
 builder.temps = make([dynamic]string,context.temp_allocator)
 compose_system_panel(&builder)
 compose_system_tooltip(&builder)
 testing.expect_value(t,builder.err,Error.None)
 testing.expectf(t,builder.quads <= 450 && len(builder.labels) <= 26,"quads=%d labels=%d",builder.quads,len(builder.labels))
}

@(test)
test_system_collapsed_frame_and_empty :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 s: Scene
 if !testing.expect_value(t,init_resident(&s,960,720,1,context.allocator),Error.None) { return }
 defer destroy(&s)
 f := fixture_make(); defer fixture_destroy(&f)
 if !testing.expect_value(t,replace_source(&s,fixture_input(f)),Error.None) { return }
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 testing.expect_value(t,toggle_panel(&s,.System),Error.None)
 gib :: u64(1)<<30
 frame := sm.Frame{seq=73,mem={present=true,total=32*gib,used=4*gib,available=28*gib,app=4*gib}}
 changed,err := set_system(&s,&frame)
 testing.expect(t,!changed && err == .None && s.sys_frame.seq == 73)
 testing.expect_value(t,toggle_panel(&s,.System),Error.None)
 _,s.st.sy = dst.max_offsets(s.st,source_info(&s.src))
 testing.expect_value(t,stage_and_commit(&s,s.st,&s.src,s.reason),Error.None)
 found := false
 for label in view(&s).labels { if strings.contains(label.text,"Used 4.0 / 32.0") { found = true } }
 testing.expect(t,found)
 empty := fixture_only(); defer fixture_destroy(&empty)
 testing.expect_value(t,replace_source(&s,fixture_input(empty)),Error.None)
 testing.expect_value(t,observe(&s).mode,dst.Mode.Empty)
 for label in view(&s).labels { testing.expect(t,label.text != "System") }
}
