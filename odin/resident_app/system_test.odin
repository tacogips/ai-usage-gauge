#+test
#+build darwin
package resident_app

import "core:testing"
import sm "../sys_metrics"
import ds "../dashboard_scene"
import pol "policy"
import th "../tray_host"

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
