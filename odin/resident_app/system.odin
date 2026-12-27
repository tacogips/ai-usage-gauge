#+build darwin
package resident_app

import sm "../sys_metrics"
import tm "../tray_model"
import ds "../dashboard_scene"
import pol "policy"
import win "gekko:window"

@(private = "package")
System_Scope :: struct {
 frame: sm.Frame, have_frame: bool, mask: u8,
 tray, submitted: tm.System_Input,
 pushed_attempt, pushed_seq, toggle_seen, toggle_attempt: u64,
}

@(private = "package")
system_tray_of :: proc(f: ^sm.Frame, have: bool, mask: u8) -> tm.System_Input {
 s := tm.System_Input{strip = ((mask >> 1) & 1) | (((mask >> 2) & 1) << 1) | (((mask >> 4) & 1) << 2) | (((mask >> 5) & 1) << 3), rows = (mask & 1) | (((mask >> 3) & 1) << 1)}
 if have {
  if f.cpu.present && (f.cpu.busy > 1004 || f.cpu.user > 1004 || f.cpu.system > 1004 || f.cpu.idle > 1004) { return s }
  s.cpu_present = f.cpu.present
  s.cpu_pct = u8((u32(f.cpu.busy) + 5) / 10)
  s.cpu_user_pct = u8((u32(f.cpu.user) + 5) / 10)
  s.cpu_system_pct = u8((u32(f.cpu.system) + 5) / 10)
  s.cpu_idle_pct = u8((u32(f.cpu.idle) + 5) / 10)
  s.mem_present, s.mem_used, s.mem_total = f.mem.present, f.mem.used, f.mem.total
  s.swap_present, s.swap_used, s.swap_total = f.mem.swap_present, f.mem.swap_used, f.mem.swap_total
 }
 if !tm.system_input_valid(s) { return tm.System_Input{strip = s.strip, rows = s.rows} }
 return s
}

@(private = "package")
system_take_input :: proc(sc: ^Scope, in_: ^Input) {
 if in_.system != nil { sc.system.frame = in_.system^; sc.system.have_frame = true }
 sc.system.mask = in_.system_mask
 sc.system.tray = system_tray_of(&sc.system.frame, sc.system.have_frame, sc.system.mask)
}

@(private = "package")
system_tray_input :: proc(sc: ^Scope, snap: ^Snapshot, open: bool) -> tm.Input {
 in_ := tray_input(snap, open)
 in_.system = sc.system.tray
 return in_
}

@(private = "package")
system_panel_wanted :: proc(sc: ^Scope) -> bool {
 a := sc.attempt
 return sc.s.phase == .Live && a != nil && a.scene_ready && !a.mb.closed && !panel_active_now(a) && .System not_in ds.observe(&a.sc).state.collapsed
}

@(private = "package")
sync_system :: proc(sc: ^Scope) {
 if sc.system.tray != sc.system.submitted && pol.system_correct_allowed(sc.s) {
  do_correct(sc, sc.s.model_toggle, 0)
 }
 a := sc.attempt
 if sc.s.phase != .Live || a == nil || !a.scene_ready || a.mb.closed || a.mb.fault { return }
 if !panel_active_now(a) && sc.system.have_frame && (sc.system.frame.seq != sc.system.pushed_seq || a.serial != sc.system.pushed_attempt) {
  changed, err := ds.set_system(&a.sc, &sc.system.frame)
  if err == .None {
   sc.system.pushed_seq, sc.system.pushed_attempt = sc.system.frame.seq, a.serial
   if changed && a.win != nil { win.request_display(a.win) }
  }
 }
 count := ds.system_toggle_count(&a.sc)
 if a.serial != sc.system.toggle_attempt {
  sc.system.toggle_attempt, sc.system.toggle_seen = a.serial, count
 } else if count != sc.system.toggle_seen {
  sc.system.toggle_seen = count
  if !sc.view_state.valid { set_view_key(&sc.view_state, a.user_grouping, "") }
  if .System in ds.observe(&a.sc).state.collapsed { sc.view_state.collapsed += {.System} } else { sc.view_state.collapsed -= {.System} }
 }
}
