#+test
#+build darwin
package resident_app

import "core:testing"
import sm "../sys_metrics"
import ds "../dashboard_scene"
import pol "policy"
import th "../tray_host"
import dst "../dashboard_scene/state"
import si "gekko:status_item"

@(private = "file")
system_correct_count :: proc(e: Event, user: rawptr) {
 if e.stage == .Correct { (^int)(user)^ += 1 }
}

@(test)
system_tray_of_mapping :: proc(t: ^testing.T) {
 f := sm.Frame{cpu={present=true,busy=234},mem={present=true,used=35,total=100}}
 s := system_tray_of(&f,true,0b001001)
 testing.expect(t,s.rows == 3 && s.strip == 0 && s.cpu_pct == 23)
 f.cpu.busy = 235
 s = system_tray_of(&f,true,0b110110)
 testing.expect(t,s.strip == 15 && s.cpu_pct == 24)
 f.mem.used = 101
 s = system_tray_of(&f,true,0b001001)
 testing.expect(t,s.rows == 3 && !s.cpu_present && !s.mem_present)
 f.cpu.busy = 2560
 s = system_tray_of(&f,true,0b001001)
 testing.expect(t,!s.cpu_present && s.rows == 3)
}

@(test)
system_correction_guard_table :: proc(t: ^testing.T) {
 base := pol.State{phase=.Idle,initialized=true,attached=true,accepted=1}
 testing.expect(t,pol.system_correct_allowed(base))
 h := new(th.Host)
 defer free(h)
 if !testing.expect_value(t,th.init(h,7).outcome,th.Outcome.Ok) { return }
 defer th.invalidate(h)
 corrections := 0
 allowed := Scope{s=base,host=h,accepted=loading_snapshot(),cfg=Config{observe=system_correct_count,user=&corrections}}
 allowed.system.tray.rows = 1
 sync_system(&allowed)
 testing.expect(t,allowed.system.submitted == allowed.system.tray && corrections == 1)
 sync_system(&allowed)
 testing.expect_value(t,corrections,1)
 for i in 0..<4 {
  s := base
  switch i {
  case 0: s.model_prefs_dirty = true
  case 1: s.candidate = 1
  case 2: s.host_behind = true
  case 3: s.quitting = true
  }
  testing.expect(t,!pol.system_correct_allowed(s))
  sc := Scope{s=s}
  sc.system.tray.rows = 1
  sync_system(&sc)
  testing.expect(t,sc.system.submitted.rows == 0)
 }
}

@(test)
system_update_carries_tray :: proc(t: ^testing.T) {
 h := new(th.Host)
 defer free(h)
 if !testing.expect_value(t,th.init(h,7).outcome,th.Outcome.Ok) { return }
 defer th.invalidate(h)
 sc := Scope{host=h,allocator=context.allocator,s=pol.State{phase=.Idle,initialized=true,attached=true}}
 snap := loading_snapshot()
 sc.system.tray.rows = 1
 offer(&sc,&snap)
 testing.expect(t,sc.have_accepted && sc.system.submitted == sc.system.tray)
 previous := sc.system.submitted
 sc.system.tray.rows = 255
 snap.revision = 2
 offer(&sc,&snap)
 testing.expect(t,sc.system.submitted == previous && sc.report.rejected_updates == 1)
}

@(test)
system_panel_wanted_rules :: proc(t: ^testing.T) {
 sc: Scope
 a := Attempt{serial=1,scope=&sc,scene_ready=true}
 sc.attempt = &a
 testing.expect(t,!system_panel_wanted(&sc))
 testing.expect_value(t,ds.init_resident(&a.sc,960,720,1),ds.Error.None)
 defer ds.destroy(&a.sc)
 sc.s.phase = .Live
 testing.expect(t,system_panel_wanted(&sc))
 a.panel_present = true
 a.panel.active = true
 testing.expect(t,!system_panel_wanted(&sc))
 a.panel.active = false
 a.mb.closed = true
 testing.expect(t,!system_panel_wanted(&sc))
 x,y: Settings_Panel
 y.system_mask = 1
 testing.expect(t,panel_changed(x,y))
}

@(test)
system_scene_push_rules :: proc(t: ^testing.T) {
 sc: Scope
 a := Attempt{serial=1,scope=&sc,scene_ready=true}
 sc.attempt = &a
 sc.s.phase = .Live
 if !testing.expect_value(t,ds.init_resident(&a.sc,960,720,1),ds.Error.None) { return }
 defer ds.destroy(&a.sc)
 frame := sm.Frame{seq=7}
 in_ := Input{system=&frame,system_mask=9}
 system_take_input(&sc,&in_)
 frame.seq = 8
 sync_system(&sc)
 testing.expect(t,sc.system.frame.seq == 7 && sc.system.pushed_seq == 7 && sc.system.pushed_attempt == 1)
 sc.system.frame.seq = 9
 a.panel_present, a.panel.active = true, true
 sync_system(&sc)
 testing.expect_value(t,sc.system.pushed_seq,u64(7))
 a.panel.active = false
 sync_system(&sc)
 testing.expect_value(t,sc.system.pushed_seq,u64(9))
 a.serial = 2
 sync_system(&sc)
 testing.expect_value(t,sc.system.pushed_attempt,u64(2))
}

@(private = "file")
System_Order :: struct { stages: [8]Stage, count: int }

@(private = "file")
system_order_observe :: proc(e: Event, user: rawptr) {
 if e.stage == .Poll || e.stage == .Correct {
  order := (^System_Order)(user)
  if order.count < len(order.stages) { order.stages[order.count] = e.stage; order.count += 1 }
 }
}

@(test)
system_click_routed_before_correction :: proc(t: ^testing.T) {
 result := si.begin_accessory()
 if !testing.expect(t,result == .Ok || result == .Existing_App) { return }
 h := new(th.Host)
 defer free(h)
 if !testing.expect_value(t,th.init(h,7).outcome,th.Outcome.Ok) { return }
 defer th.invalidate(h)
 snap := loading_snapshot()
 inp := tray_input(&snap,false)
 if !testing.expect_value(t,th.update(h,&inp).outcome,th.Outcome.Ok) { return }
 if !testing.expect_value(t,th.attach(h).outcome,th.Outcome.Ok) { return }
 defer th.detach(h)
 id := th.fixture_published_id("Refresh")
 if !testing.expect(t,id != 0 && th.fixture_perform_id(h,id)) { return }
 order: System_Order
 sc := Scope{host=h,accepted=snap,allocator=context.allocator,cfg=Config{observe=system_order_observe,user=&order},s=pol.State{phase=.Idle,initialized=true,attached=true,accepted=1,poll_due=true}}
 sc.system.tray.rows = 1
 if result == .Ok {
  _ = ordinary_turn(&sc)
 } else {
  // When an earlier in-process test already created NSApplication, status_item does
  // not own NSApp so si.pump_once returns .Not_Owner; simulate the Pump transition
  // and exercise the same poll-before-correction path directly on the live host.
  e := feed(&sc, pol.Input{op = .Pump, ok = true})
  if e.poll { do_poll(&sc) }
  _ = feed(&sc, pol.Input{op = .Decide})
  sync_system(&sc)
 }
 testing.expect(t,order.count == 2 && order.stages[0] == .Poll && order.stages[1] == .Correct)
 testing.expect(t,sc.system.submitted == sc.system.tray && sc.report.intents == 1)
}

@(test)
system_collapse_persistence_and_repaint :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 f := fixture_make(1)
 defer fixture_destroy(&f)
 snap := snapshot_for(f,1,25)
 sc: Scope
 a := Attempt{serial=1,scope=&sc,scene_ready=true}
 sc.attempt = &a
 sc.s.phase = .Live
 if !testing.expect_value(t,ds.init_resident(&a.sc,960,720,1),ds.Error.None) { return }
 defer ds.destroy(&a.sc)
 if !testing.expect_value(t,ds.replace_source(&a.sc,snap.source),ds.Error.None) { return }
 sync_system(&sc)
 for _ in 0..<20 {
  _, wheel_err := ds.on_wheel(&a.sc,400,300,0,-300,true)
  testing.expect_value(t,wheel_err,ds.Error.None)
 }
 for i in 0..<2 {
  obs := ds.observe(&a.sc)
  visible := dst.visible_provider_count(obs.state,dst.Source{providers=i64(obs.providers),empty=a.sc.src.empty})
  l, ok := dst.layout_compute(obs.state.vp.w,obs.state.vp.h,visible,true,obs.state.subscriptions,obs.state.order,obs.mode == .Empty,obs.state.sidebar_folded,obs.state.collapsed)
  if !testing.expect(t,ok) { return }
  slot := dst.collapse_slot(l.sections[.System])
  x,y := f64(slot.x+2),f64(slot.y+2-obs.state.sy)
  _, down_err := ds.on_pointer(&a.sc,.Down,x,y)
  testing.expect_value(t,down_err,ds.Error.None)
  out, up_err := ds.on_pointer(&a.sc,.Up,x,y)
  testing.expectf(t,up_err == .None && out.changed,"x=%v y=%v sy=%v max=%v providers=%v status=%v",x,y,obs.state.sy,obs.max_sy,obs.providers,obs.state.status)
  a.mb.changed = false
  _ = hook_outcome(&a,out,up_err,.Input)
  testing.expect(t,a.mb.changed)
  sync_system(&sc)
  testing.expect(t,(.System in sc.view_state.collapsed) == (i == 0))
  testing.expect(t,system_panel_wanted(&sc) == (i != 0))
  if i == 0 {
   sc.system.have_frame = true
   sc.system.frame.seq = 42
   a.mb.changed = false
   sync_system(&sc)
   testing.expect(t,sc.system.pushed_seq == 42 && !a.mb.changed)
   changed, err := ds.set_system(&a.sc,&sc.system.frame)
   testing.expect(t,err == .None && !changed)
  }
 }
}
