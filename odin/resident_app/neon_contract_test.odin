#+test
#+build darwin
package resident_app

import "core:fmt"
import "core:testing"
import ui "gekko:ui"
import ds "../dashboard_scene"
import tm "../tray_model"

import dst "../dashboard_scene/state"


@(test)
neon_panel_bounded_comparison :: proc(t: ^testing.T) {
 a, b: Settings_Panel
 b.configured_mask = 7
 testing.expect(t, panel_changed(a, b))
 b = a
 a.budget_len = 255
 b.budget_len = u8(len(b.budget_text))
 testing.expect(t, !panel_changed(a, b))
 b.budget_text[len(b.budget_text)-1] = 'x'
 testing.expect(t, panel_changed(a, b))
}

@(test)
neon_panel_interaction_invalidation :: proc(t: ^testing.T) {
 a, b: Settings_Panel
 testing.expect(t, !panel_changed(a, b))
 b.interaction_epoch = 1
 testing.expect(t, panel_changed(a, b))
 b = a
 b.usage_focus = 1
 testing.expect(t, panel_changed(a, b))
 b = a
 b.focus = .Interval
 testing.expect(t, panel_changed(a, b))
 b = a
 b.usage[2] = 1
 testing.expect(t, panel_changed(a, b))
}

@(test)
neon_usage_minimum_hit :: proc(t: ^testing.T) {
 sizes := [3][2]f64{{480,200},{480,299},{299,480}}
 for size in sizes {
  modes := [2]bool{false,true}
  for open in modes {
   r := settings_tab(size[0], size[1], !open)
   testing.expect(t, usage_hit(open, size[0], size[1], f64(r.left+r.width/2), f64(r.top+r.height/2)) == 0)
  }
 }
}

@(test)
neon_initial_settings_scene :: proc(t: ^testing.T) {
 p := surface_panel(true, .Budget)
 p.usage_open = true
 p.configured_mask = 7
 _, bit, _ := usage_cell(2)
 p.usage = {bit, 0, 0}
 sc := Scope{allocator = context.allocator, accepted = loading_snapshot(), have_panel = true, panel_cur = p, cfg = Config{next = neon_next}}
 a := content_attempt(t, &sc)
 if a == nil { return }
 defer release_attempt(&sc)
 neon_next_in = Input{panel_present = true, panel = p}
 do_next(&sc)
 testing.expect(t, !a.settings_dirty)
 fresh := Attempt{settings_win_ready = true, panel = p}
 ui.window_init(&fresh.settings_win, context.allocator)
 defer ui.window_close(&fresh.settings_win)
 if !testing.expect(t, commit_settings_scene(&fresh, 960, 720)) { return }
 actual := ui.window_commands(&a.settings_win)
 r := usage_bounds(2,960,720)
 selected := false
 for c in actual {
  if c.color == TOGGLE_TRACK_ON && c.rect.left >= r.left && c.rect.top >= r.top && c.rect.left+c.rect.width <= r.left+r.width && c.rect.top+c.rect.height <= r.top+r.height { selected = true }
 }
 testing.expect(t, selected)
 expected := ui.window_commands(&fresh.settings_win)
 if !testing.expect_value(t, len(actual), len(expected)) { return }
 for i in 0..<len(actual) {
  testing.expect(t, actual[i] == expected[i])
 }
}

@(test)
neon_mask_transition_repaints_settings :: proc(t: ^testing.T) {
 p := surface_panel(true, .Budget)
 p.configured_mask = 0
 sc := Scope{allocator = context.allocator, accepted = loading_snapshot(), have_panel = true, panel_cur = p, cfg = Config{next = neon_next}}
 a := content_attempt(t, &sc)
 if a == nil { return }
 defer release_attempt(&sc)
 r := panel_bounds(.Claude, 960, 720)
 x, y := f64(r.left+2), f64(r.top+2)
 testing.expect_value(t, panel_target(&a.panel, 960, 720, x, y), Panel_Target.None)
 labels, n := settings_labels(&a.panel, 960, 720, &a.panel_label_text)
 missing := 0
 for label in labels[:n] { if label.text == "Not configured" { missing += 1 } }
 testing.expect_value(t, missing, 3)
 p.configured_mask = 7
 neon_next_in = Input{panel_present = true, panel = p}
 do_next(&sc)
 testing.expect(t, a.settings_dirty)
 testing.expect_value(t, panel_target(&a.panel, 960, 720, x, y), Panel_Target.Claude)
 if !testing.expect(t, commit_settings_scene(a, 960, 720)) { return }
 labels, n = settings_labels(&a.panel, 960, 720, &a.panel_label_text)
 missing = 0
 for label in labels[:n] { if label.text == "Not configured" { missing += 1 } }
 testing.expect_value(t, missing, 0)
 do_next(&sc)
 testing.expect(t, !a.settings_dirty)
}

@(private = "file")
neon_text_field :: proc(p: ^Settings_Panel, field: int) -> (buf: []u8, n: ^u8) {
 switch field {
 case 0: return p.budget_text[:], &p.budget_len
 case 1: return p.interval_text[:], &p.interval_len
 case 2: return p.error[:], &p.error_len
 case: return p.feedback[:], &p.feedback_len
 }
}

@(private = "file")
neon_expect_label :: proc(t: ^testing.T, a: ^Attempt, expected: string) {
 labels, n := settings_labels(&a.panel, 960, 720, &a.panel_label_text)
 found := false
 for label in labels[:n] { if label.text == expected { found = true } }
 testing.expect(t, found)
}

@(test)
neon_retained_panel_bounded_text :: proc(t: ^testing.T) {
 for field in 0..<4 {
  p := surface_panel(true, .Budget)
  p.budget_blank = false
  p.error_len = 0
  p.feedback_len = 0
  buf, n := neon_text_field(&p, field)
  for i in 0..<len(buf) { buf[i] = 'a' }
  n^ = u8(len(buf))
  sc := Scope{allocator = context.allocator, accepted = loading_snapshot(), have_panel = true, panel_cur = p, cfg = Config{next = neon_next}}
  a := content_attempt(t, &sc)
  if a == nil { continue }
  if !commit_settings_scene(a, 960, 720) { testing.expect(t, false); release_attempt(&sc); continue }
  expected := fmt.tprintf("%s|", string(buf)) if field == 0 else string(buf)
  neon_expect_label(t, a, expected)
  // Equal bounded values in both directions and with both lengths over capacity.
  n^ = 255
  neon_next_in = Input{panel_present = true, panel = p}
  do_next(&sc)
  testing.expect(t, !a.settings_dirty)
  neon_expect_label(t, a, expected)
  do_next(&sc)
  testing.expect(t, !a.settings_dirty)
  n^ = u8(len(buf))
  neon_next_in.panel = p
  do_next(&sc)
  testing.expect(t, !a.settings_dirty)
  n^ = 255
  neon_next_in.panel = p
  do_next(&sc)
  testing.expect(t, !a.settings_dirty)
  buf[len(buf)-1] = 'z'
  neon_next_in.panel = p
  do_next(&sc)
  testing.expect(t, a.settings_dirty)
  expected = fmt.tprintf("%s|", string(buf)) if field == 0 else string(buf)
  neon_expect_label(t, a, expected)
  testing.expect(t, commit_settings_scene(a, 960, 720))
  // Bytes beyond a short declared length do not affect the retained value.
  n^ = 1
  neon_next_in.panel = p
  do_next(&sc)
  testing.expect(t, a.settings_dirty)
  testing.expect(t, commit_settings_scene(a, 960, 720))
  buf[len(buf)-1] = 'q'
  neon_next_in.panel = p
  do_next(&sc)
  testing.expect(t, !a.settings_dirty)
  release_attempt(&sc)
 }
}

@(private = "file")
neon_next_in: Input

@(private = "file")
neon_next :: proc(v: View, user: rawptr) -> Input { return neon_next_in }

@(test)
neon_usage_geometry_boundary :: proc(t: ^testing.T) {
 for size in ([3][2]f64{{480,200},{480,299},{299,480}}) {
  w, h := size[0], size[1]
  for id in u8(1)..=u8(USAGE_NONE) {
   testing.expect(t, usage_bounds(id,w,h) == ui.Rect{})
  }
  // Former first cell, calculated from this viewport's unguarded layout.
  panel_w := min(w-32, f64(672))
  start := f64(130) if h >= 390 else 108
  pitch := clamp((h-start-4)/12,16,42)
  gap := f64(8) if pitch >= 34 else 2
  x := (w-panel_w)/2+124+((panel_w-124)/3-gap)/2
  y := start+(pitch-gap)/2
  for open in ([2]bool{false,true}) {
   testing.expect_value(t, usage_hit(open,w,h,x,y),u8(0))
   for menu in ([2]bool{false,true}) {
    r := settings_tab(w,h,menu)
    testing.expect_value(t, usage_hit(open,w,h,f64(r.left+r.width/2),f64(r.top+r.height/2)),u8(0))
   }
  }
 }
 for size in ([2][2]f64{{300,320},{480,340}}) {
  w, h := size[0], size[1]
  // The first eleven rows fit at both viewports.
  for id in u8(2)..<u8(USAGE_ALL) {
   r := usage_bounds(id,w,h)
   testing.expect(t, r.width > 0 && r.height > 0)
   testing.expect_value(t, usage_hit(true,w,h,f64(r.left+r.width/2),f64(r.top+r.height/2)),id)
  }
  for open in ([2]bool{false,true}) {
   r := settings_tab(w,h,!open)
   testing.expect_value(t,usage_hit(open,w,h,f64(r.left+r.width/2),f64(r.top+r.height/2)),u8(USAGE_TAB))
  }
 }
}

@(test)
neon_range_delivery_hooks :: proc(t: ^testing.T) {
 defer free_all(context.temp_allocator)
 for keyboard in ([2]bool{false,true}) {
  f := fixture_make(1)
  snap := snapshot_for(f,1,25)
  snap.source.history_days = 7
  sc: Scope
  a := Attempt{scope=&sc,serial=1}
  a.host.user = &a
  sc.attempt = &a
  sc.s.phase,sc.s.outstanding = .Live,1
  if !testing.expect_value(t,ds.init_resident(&a.sc,960,720,1),ds.Error.None) { fixture_destroy(&f); continue }
  if !testing.expect_value(t,apply_content(&a,&snap,context.allocator),ds.Error.None) { ds.destroy(&a.sc); fixture_destroy(&f); continue }
  h := attempt_hooks()
  if keyboard {
   for _ in 0..<100 {
    if ds.observe(&a.sc).state.focus == (dst.Focus{.Range,2}) { break }
    h.key(nil,&a.host,{kind=.Down,key_code=dst.KEY_TAB})
   }
   testing.expect_value(t,ds.observe(&a.sc).state.focus,dst.Focus{.Range,2})
   v: View
   drain_panel_keys(&sc,&v)
   testing.expect_value(t,v.toolbar,ds.Toolbar.None)
   h.key(nil,&a.host,{kind=.Down,key_code=dst.KEY_SPACE})
  } else {
   h.pointer(nil,&a.host,{kind=.Down,x=185,y=122})
   h.pointer(nil,&a.host,{kind=.Up,x=185,y=122})
  }
  testing.expect_value(t,ds.observe(&a.sc).state.range,dst.Range.Days30)
  v: View
  drain_panel_keys(&sc,&v)
  testing.expect_value(t,v.toolbar,ds.Toolbar.Latest)
  v = {}
  drain_panel_keys(&sc,&v)
  testing.expect_value(t,v.toolbar,ds.Toolbar.None)
  if keyboard { h.key(nil,&a.host,{kind=.Down,key_code=dst.KEY_SPACE}) } else {
   h.pointer(nil,&a.host,{kind=.Down,x=185,y=122})
   h.pointer(nil,&a.host,{kind=.Up,x=185,y=122})
  }
  v = {}
  drain_panel_keys(&sc,&v)
  testing.expect_value(t,v.toolbar,ds.Toolbar.None)
  ds.destroy(&a.sc)
  fixture_destroy(&f)
 }
}

// Spend is shown rounded to cents and the cap is shown exactly.
@(private = "file")
budget_fixture_label :: "$2.00 / $10"

@(test)
neon_ready_projection_response_and_budget :: proc(t: ^testing.T) {
 f := fixture_make(1)
 defer fixture_destroy(&f)
 s := snapshot_for(f, 1, 10)
 s.source.subscriptions = {count=1, items={0={0,31,-1,true}}}
 providers := []tm.Provider{{key=.Claude,status=.Ok,weekly={present=true,remaining={true,74}}}}
 s.tray.providers = providers
 s.tray.response_present = true
 s.tray.budget.present = true
 s.tray.budget.value = {mag=10}
 s.tray.sample.present = true
 s.tray.sample.spend = {mag=2}
 projected := ready_projection(&s, s.source.grouping)
 testing.expect_value(t, projected.subscriptions.count, 1)
 testing.expect_value(t, projected.subscriptions.items[0].weekly_or_credit, i16(74))
 testing.expect_value(t, s.source.subscriptions.items[0].weekly_or_credit, i16(31))
 testing.expect_value(t, admit(&s, context.allocator), Error.None)
 sc := Scope{allocator=context.allocator, accepted=loading_snapshot()}
 a := content_attempt(t, &sc)
 if a == nil { return }
 defer release_attempt(&sc)
 testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
 testing.expect(t, content_has_label(ds.view(&a.sc), "74%"))
 testing.expect(t, !content_has_label(ds.view(&a.sc), "31%"))
 testing.expect(t, content_has_label(ds.view(&a.sc), "Claude Code"))
 testing.expect_value(t, s.source.subscriptions.items[0].weekly_or_credit, i16(31))
 testing.expect(t, content_has_label(ds.view(&a.sc), budget_fixture_label))
 // A fractional cent is rounded for display only.
 s.tray.sample.spend = {mag=2005, scale=3}
 testing.expect_value(t, admit(&s, context.allocator), Error.None)
 precise := ready_projection(&s, s.source.grouping)
 testing.expect(t, precise.budget.spend.mag == 2005 && precise.budget.spend.scale == 3)
 testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
 testing.expect(t, content_has_label(ds.view(&a.sc), "$2.01 / $10"))
 testing.expect(t, s.tray.sample.spend.mag == 2005 && s.tray.sample.spend.scale == 3)
 s.tray.sample.spend = {mag=2}
 s.tray.response_present = false
 s.tray.providers = nil
 testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
 testing.expect(t, content_has_label(ds.view(&a.sc), "31%"))
 testing.expect(t, content_has_label(ds.view(&a.sc), "Claude Code  ·  Not current"))
 s.tray.response_present = true
 s.tray.providers = nil
 testing.expect_value(t, admit(&s, context.allocator), Error.None)
 testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
 testing.expect(t, !content_has_label(ds.view(&a.sc), "Subscription Usage"))
 s.tray.budget.present = false
 testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
 testing.expect(t, content_has_label(ds.view(&a.sc), "Not set"))
 testing.expect(t, content_has_label(ds.view(&a.sc), "Set a limit in Settings"))
 s.tray.budget.present = true
 s.tray.sample.present = false
 testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
 testing.expect(t, content_has_label(ds.view(&a.sc), "Spend unavailable"))
 testing.expect(t, content_has_label(ds.view(&a.sc), "$10"))
 s.tray.sample.present = true
 s.tray.budget.value = {}
 testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
 s.tray.budget.value = {mag=10}
 s.tray.sample.spend = {mag=1, neg=true}
 testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
}

@(private = "file")
Neon_Log :: struct { rejected: int, updates: int, code: Error }

@(private = "file")
neon_record :: proc(e: Event, user: rawptr) {
 l := (^Neon_Log)(user)
 if e.stage == .Validate && e.disposition == .Rejected { l.rejected += 1; l.code = e.failure.code }
 if e.stage == .Update { l.updates += 1 }
}

@(test)
neon_offer_invalid_budget_preserves_live_scene :: proc(t: ^testing.T) {
 f := fixture_make(1)
 defer fixture_destroy(&f)
 prior := snapshot_for(f, 1, 10)
 prior.tray.budget = {present=true, value={mag=10}}
 prior.tray.sample.present = true
 prior.tray.sample.spend = {mag=2}
 log: Neon_Log
 sc := Scope{allocator=context.allocator, accepted=loading_snapshot(), cfg=Config{observe=neon_record,user=&log}}
 sc.accepted = prior
 a := content_attempt(t, &sc)
 if a == nil { return }
 defer release_attempt(&sc)
 sc.s.initialized = true
 sc.s.attached = true
 sc.s.accepted = 1
 testing.expect_value(t, apply_content(a, &prior, sc.allocator), ds.Error.None)
 testing.expect(t, content_has_label(ds.view(&a.sc), budget_fixture_label))
 for invalid_limit in ([2]bool{true, false}) {
  bad := prior
  bad.revision = 2
  if invalid_limit { bad.tray.budget.value = {} } else { bad.tray.sample.spend = {mag=1, neg=true} }
  log = {}
  offer(&sc, &bad)
  testing.expect_value(t, log.rejected, 1)
  testing.expect_value(t, log.code, Error.Invalid_Snapshot)
  testing.expect_value(t, log.updates, 0)
  testing.expect_value(t, sc.report.first_error.code, Error.Invalid_Snapshot)
  testing.expect_value(t, sc.report.first_error.stage, Stage.Validate)
  testing.expect_value(t, sc.s.accepted, u64(1))
  testing.expect_value(t, sc.accepted.revision, u64(1))
  testing.expect(t, sc.attempt == a && sc.s.outstanding == 1)
  testing.expect(t, content_has_label(ds.view(&a.sc), budget_fixture_label))
 }
}
