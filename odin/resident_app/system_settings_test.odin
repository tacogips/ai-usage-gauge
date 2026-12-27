#+test
#+build darwin
package resident_app

import "core:testing"
import win "gekko:window"
import ui "gekko:ui"

@(test)
system_settings_geometry :: proc(t: ^testing.T) {
 for id in u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE) {
  row, col, _ := system_cell(id)
  r := usage_bounds(id,960,720)
  v := usage_bounds(u8(2+col),960,720)
  testing.expect(t, r.top == f32(631+42*row) && r.left == v.left && r.width == v.width && r.height == 41)
  small := usage_bounds(id,300,320)
  if row == 0 {testing.expect(t, small.top == 293 && small.height == 15)} else {testing.expect(t, small == {})}
 }
 legacy_usage_bounds_contract(t)
}

@(test)
system_settings_hit :: proc(t: ^testing.T) {
 for size in ([2][2]f64{{960,720},{300,320}}) {
  for id in u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE) {
   r := usage_bounds(id,size[0],size[1])
   if r.width <= 0 {continue}
   testing.expect_value(t, usage_hit(true,size[0],size[1],f64(r.left+r.width/2),f64(r.top+r.height/2)),id)
  }
 }
 testing.expect(t, !is_system_setting(usage_hit(true,300,320,150,315)))
}

@(test)
system_settings_keyboard :: proc(t: ^testing.T) {
 for size in ([2][2]f64{{960,720},{300,320}}) {
  sc: Scope
  w: win.Window
  a := Attempt{scope=&sc,serial=1,panel_present=true,win=&w}
  a.host.user=&a; sc.attempt=&a; sc.s.phase=.Live; sc.s.outstanding=1
  a.panel=Settings_Panel{active=true,usage_open=true}
  a.settings_w,a.settings_h,a.settings_scale=size[0],size[1],1
  a.settings_submitted_w,a.settings_submitted_h=size[0],size[1]
  a.settings_submitted_panel=a.panel; a.settings_submitted_panel.usage_focus=USAGE_NONE; a.settings_visible=true
  h := attempt_hooks()
  expected := [7]u8{SYSTEM_CPU_MENU,SYSTEM_CPU_ICON,SYSTEM_CPU_VALUE,SYSTEM_MEM_MENU,SYSTEM_MEM_ICON,SYSTEM_MEM_VALUE,USAGE_BACK}
  n := 7 if size[0] == 960 else 4
  if n == 4 {expected[3] = USAGE_BACK}
  for i in 0..<n {
   _ = h.key(&w,&a.host,{kind=.Down,key_code=VK_TAB})
   testing.expect_value(t,a.mb.panel_keys[i].usage_id,expected[i])
  }
  a.mb.panel_key_count=0; a.settings_submitted_panel.usage_focus=USAGE_BACK
  for i in 0..<n {
   _ = h.key(&w,&a.host,{kind=.Down,key_code=VK_TAB,modifiers={.Shift}})
   previous := u8(USAGE_NONE) if i == n-1 else expected[n-2-i]
   testing.expect_value(t,a.mb.panel_keys[i].usage_id,previous)
  }
  a.mb.panel_key_count=0; a.settings_submitted_panel.usage_focus=SYSTEM_CPU_MENU
  for code in ([2]u16{VK_SPACE,VK_RETURN}) {
   _ = h.key(&w,&a.host,{kind=.Down,key_code=code})
   testing.expect_value(t,a.mb.panel_key_count,u8(1))
   testing.expect_value(t,a.mb.panel_keys[0].usage_id,u8(SYSTEM_CPU_MENU))
   a.mb.panel_key_count=0
  }
  _ = h.key(&w,&a.host,{kind=.Down,key_code=VK_TAB})
  _ = h.key(&w,&a.host,{kind=.Down,key_code=VK_SPACE})
  testing.expect_value(t,a.mb.panel_key_count,u8(1))
  if size[0] == 300 {
   a.mb.panel_key_count=0; a.settings_submitted_panel.usage_focus=SYSTEM_MEM_MENU
   for code in ([2]u16{VK_SPACE,VK_RETURN}) {
    _ = h.key(&w,&a.host,{kind=.Down,key_code=code})
    testing.expect_value(t,a.mb.panel_key_count,u8(0))
   }
  }
 }
}

@(test)
system_settings_drawing :: proc(t: ^testing.T) {
 a := Attempt{settings_win_ready=true,panel=Settings_Panel{active=true,usage_open=true}}
 ui.window_init(&a.settings_win,context.allocator)
 defer ui.window_close(&a.settings_win)
 for size in ([3][2]f64{{960,720},{960,800},{300,320}}) {
  width,height := size[0],size[1]
  if !testing.expect(t,commit_settings_scene(&a,width,height)) {return}
  for id in u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE) {
   r := usage_bounds(id,width,height)
   if r.width <= 0 {continue}
   found := false
   for cmd in ui.window_commands(&a.settings_win) {
    if cmd.rect.left >= r.left && cmd.rect.top >= r.top && cmd.rect.left+cmd.rect.width <= r.left+r.width && cmd.rect.top+cmd.rect.height <= r.top+r.height {found=true}
   }
   testing.expect(t,found)
  }
  if width == 300 {
   before: [MAX_QUADS]ui.Command
   cmds := ui.window_commands(&a.settings_win)
   count := len(cmds)
   copy(before[:],cmds)
   a.panel.system_mask = system_bit(SYSTEM_MEM_MENU) | system_bit(SYSTEM_MEM_ICON) | system_bit(SYSTEM_MEM_VALUE)
   testing.expect(t,commit_settings_scene(&a,width,height))
   after := ui.window_commands(&a.settings_win)
   if testing.expect_value(t,len(after),count) {
    for cmd,i in after {testing.expect(t,cmd.rect == before[i].rect && cmd.color == before[i].color)}
   }
   a.panel.system_mask = 0
  }
  labels,n := settings_labels(&a.panel,width,height,&a.panel_label_text)
  cpu,mem,help := false,false,false
  for label in labels[:n] {
   cpu ||= label.text == "CPU"; mem ||= label.text == "Memory"
   if label.text == "Expanded menu: dropdown rows  •  Menu bar · Icon: gauge icon  •  Menu bar · % / Text: label next to icon (saves at once)." {
    help=true; testing.expect(t,label.clip.top >= usage_bounds(SYSTEM_MEM_MENU,width,height).top+usage_bounds(SYSTEM_MEM_MENU,width,height).height)
   }
  }
  testing.expect(t,cpu && (mem == (width == 960)))
  if height == 720 {testing.expect(t,n == 65 && !help)}
  if height == 800 {testing.expect(t,n == 66 && help)}
 }
}
