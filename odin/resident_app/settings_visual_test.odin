#+test
#+build darwin
package resident_app

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:testing"
import gp "gekko:scene_paint"
import txt "gekko:text"
import ui "gekko:ui"
import ds "../dashboard_scene"
import dsurf "../dashboard_surface"
import tm "../tray_model"

@(test)
usage_compact_legibility :: proc(t: ^testing.T) {
	a := Attempt{settings_win_ready=true, panel=Settings_Panel{active=true,usage_open=true}}
	ui.window_init(&a.settings_win,context.allocator)
	defer ui.window_close(&a.settings_win)
	for size in ([2][2]f64{{300,300},{960,720}}) {
		w,h := size[0],size[1]
		for locked in ([2]bool{false,true}) {
			a.panel.usage = {0,tm.BUDGET_BIT,tm.BUDGET_BIT}
			if !locked {a.panel.usage[1] |= 1 << tm.CHART_BITS[USAGE_ROWS[0]]}
			a.panel.usage_focus = USAGE_BUDGET_ICON
			copy(a.panel.feedback[:],"Save failed")
			a.panel.feedback_len = 11
			labels,n := settings_labels(&a.panel,w,h,&a.panel_label_text)
			icon,percent,feedback := false,false,false
			for label in labels[:n] {
				if label.text == ("Locked" if locked else "Icon") && label.clip == usage_bounds(USAGE_BUDGET_ICON,w,h) {
					icon = true
					testing.expect_value(t,label.tint,ds.DIM if locked else ds.INK)
				}
				if label.text == "Budget %" && label.clip == usage_bounds(USAGE_BUDGET_PERCENT,w,h) {percent = true}
				if label.text == "Save failed" {feedback = true}
				// Native shaping uses the same family and point size as the painter.
				if label.clip.top < 70 && label.text != "Save failed" {continue}
				line: txt.Line
				if !testing.expect_value(t,txt.line_init(&line,label.text,label.family,label.size_pt),txt.Error.None) {continue}
				m := txt.line_metrics(&line)
				testing.expectf(t,label.baseline[0] >= f64(label.clip.left) && label.baseline[0]+m.advance <= f64(label.clip.left+label.clip.width),"horizontal clipping: %s",label.text)
				testing.expectf(t,label.baseline[1]-m.ascent >= f64(label.clip.top)-1 && label.baseline[1]+m.descent <= f64(label.clip.top+label.clip.height)+1,"vertical clipping: %s",label.text)
				txt.line_destroy(&line)
			}
			testing.expect(t,icon && percent && feedback)
			testing.expect_value(t,usage_enabled(&a.panel,USAGE_BUDGET_ICON),!locked)
			testing.expect(t,usage_on(&a.panel,USAGE_BUDGET_ICON) && usage_on(&a.panel,USAGE_BUDGET_PERCENT))
			if !testing.expect(t,commit_settings_scene(&a,w,h)) {return}
			focus,selected := false,false
			for cmd in ui.window_commands(&a.settings_win) {
				focus ||= cmd.color == ds.FOCUS_RING
				if cmd.color == ds.FOCUS_RING {
					r := usage_bounds(USAGE_BUDGET_ICON,w,h)
					testing.expect(t,cmd.rect.left >= r.left && cmd.rect.top >= r.top && cmd.rect.left+cmd.rect.width <= r.left+r.width && cmd.rect.top+cmd.rect.height <= r.top+r.height)
				}
				selected ||= cmd.color == ds.SELECT_FILL
			}
			testing.expect(t,focus && selected)
		}
		for id in u8(2)..=u8(USAGE_BUDGET_PERCENT) {
			r := usage_bounds(id,w,h)
			testing.expect(t,r.left >= 0 && r.top >= 0 && f64(r.left+r.width) <= w && f64(r.top+r.height) <= h)
			for other in u8(2)..<id {
				s := usage_bounds(other,w,h)
				testing.expect(t,r.left+r.width <= s.left || s.left+s.width <= r.left || r.top+r.height <= s.top || s.top+s.height <= r.top)
			}
		}
	}
}

@(test)
settings_visual :: proc(t: ^testing.T) {
	dir :: #config(VISUAL_PATH, "")
	if len(dir) == 0 { return }
	defer free_all(context.temp_allocator)
	a := Attempt{settings_win_ready=true, panel=surface_panel(true,.Budget)}
	ui.window_init(&a.settings_win,context.allocator)
	defer ui.window_close(&a.settings_win)
	sp: gp.Painter
	if !testing.expect_value(t,gp.init(&sp,gp.Config{max_quads=MAX_QUADS,max_labels=PANEL_MAX_LABELS},context.allocator),gp.Error.None) { return }
	defer gp.destroy(&sp)
	for name,step in ([3]string{"settings","settings-weekly","settings-menu"}) {
		if step == 2 {
			a.panel.usage_open = true
			a.panel.usage = {0xffffffff,1,2}
		}
		if step == 1 {
			// Show a weekly draft with the cycle control focused. The input
			// transition itself is covered by settings_pointer_shares_keyboard_draft.
			a.panel.focus, a.panel.cycle_weekly = .Cycle,true
		}
		if !testing.expect(t,commit_settings_scene(&a,960,720)) { return }
		labels,n := settings_labels(&a.panel,960,720,&a.panel_label_text)
		px,e := gp.capture(&sp,gp.Scene{scene=&a.settings_win,generation=u64(step+1),width=960,height=720,scale=1,clear=dsurf.straight(dsurf.decide({},.Blur,.Settings)),labels=labels[:n]})
		if !testing.expect_value(t,e,gp.Error.None) { return }
		defer gp.release(&px)
		path := fmt.tprintf("%s/%s.png",dir,name)
		img := image.Image{width = px.width, height = px.height, channels = 4, depth = 8}
		img.pixels = make([dynamic]u8, px.width*px.height*4)
		defer delete(img.pixels)
		for y in 0..<px.height {
			for x in 0..<px.width {
				i := y*px.stride + x*4
				j := (y*px.width+x)*4
				alpha := int(px.data[i+3])
				for k in 0..<3 {
					img.pixels[j+k] = u8(min(255, (255*int(px.data[i+2-k])+alpha/2)/max(1,alpha)))
				}
				img.pixels[j+3] = u8(alpha)
			}
		}
		testing.expect(t, png.save_to_file(path, &img) == nil)
	}
}

@(test)
settings_style :: proc(t: ^testing.T) {
	a := Attempt{settings_win_ready=true, panel=surface_panel(true,.Budget)}
	ui.window_init(&a.settings_win,context.allocator)
	defer ui.window_close(&a.settings_win)
	a.panel.usage = {0xffffffff,0xffffffff,0xffffffff}
	for menu in ([2]bool{false,true}) {
		a.panel.usage_open = menu
		for sc in 1..=2 {
			if !testing.expect(t,commit_settings_scene(&a,960,720,f64(sc))) {return}
			cmds := ui.window_commands(&a.settings_win)
			testing.expect(t,len(cmds) > 0 && len(cmds) <= MAX_QUADS)
			glass,border,fill,tile := false,false,false,false
			for c in cmds {
				if c.color == ds.GLASS {
					glass = true
					title := settings_title_bounds(960,720)
					testing.expect(t,c.rect.left >= title.left && c.rect.top >= title.top &&
						c.rect.left+c.rect.width <= title.left+title.width &&
						c.rect.top+c.rect.height <= title.top+title.height)
				}
				border ||= c.color == ds.SELECT_BORDER
				fill ||= c.color == ds.SELECT_FILL
				tile ||= c.color == CARD_TINT
				// No broad wash and no opaque-ish tile may sit over the blurred material.
				testing.expect(t,c.color != ds.TILE)
			}
			testing.expect(t,glass && border && fill && (menu || tile))
		}
	}
}

@(test)
budget_menu_tab_focus_ring :: proc(t: ^testing.T) {
 a := Attempt{settings_win_ready=true, panel=surface_panel(true,.Budget)}
 ui.window_init(&a.settings_win,context.allocator)
 defer ui.window_close(&a.settings_win)
 for focus in ([2]Panel_Focus{.Back,.Budget}) {
  a.panel.focus = focus
  a.panel.usage_focus = USAGE_TAB
  if !testing.expect(t,commit_settings_scene(&a,960,720)) {return}
  r := settings_tab(960,720,true)
  found := false
  for cmd in ui.window_commands(&a.settings_win) {
   if cmd.color == ds.FOCUS_RING {
    found = true
    testing.expect(t,cmd.rect.left >= r.left && cmd.rect.top >= r.top && cmd.rect.left+cmd.rect.width <= r.left+r.width && cmd.rect.top+cmd.rect.height <= r.top+r.height)
   }
  }
  testing.expect(t,found)
 }
}

// Rendered-material regression. Capture the production committed Settings
// scene with its real labels over the surface clear and require the background
// to admit light. Reduce Transparency and Unsupported must stay opaque.
@(test)
settings_background_admits_light :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	sp: gp.Painter
	if !testing.expect_value(t,gp.init(&sp,gp.Config{max_quads=MAX_QUADS,max_labels=PANEL_MAX_LABELS},context.allocator),gp.Error.None) { return }
	defer gp.destroy(&sp)
	samples,generation := 0,u64(0)
	for sample in ([3]dsurf.Sample{.Blur,.Reduced,.Unsupported}) {
		plan := dsurf.decide({},sample,.Settings)
		if !testing.expect(t,plan.ok) { return }
		translucent := sample == .Blur
		for menu in ([2]bool{false,true}) {
			for sc in 1..=2 {
				a := Attempt{settings_win_ready=true, panel=surface_panel(true,.Budget)}
				ui.window_init(&a.settings_win,context.allocator)
				defer ui.window_close(&a.settings_win)
				a.panel.usage_open = menu
				a.panel.usage = {0,tm.BUDGET_BIT,tm.BUDGET_BIT}
				if !testing.expect(t,commit_settings_scene(&a,960,720,f64(sc))) { return }
				labels,n := settings_labels(&a.panel,960,720,&a.panel_label_text)
				generation += 1
				px,e := gp.capture(&sp,gp.Scene{scene=&a.settings_win,generation=generation,width=960,height=720,scale=f64(sc),clear=dsurf.straight(plan),labels=labels[:n]})
				if !testing.expect_value(t,e,gp.Error.None) { return }
				defer gp.release(&px)
				l := settings_layout(960,720)
				interior: [2][2]f32
				if menu {
					r,s := usage_bounds(2,960,720),usage_bounds(20,960,720)
					interior = {{l.x+112,r.top+r.height/2},{l.x+112,s.top+s.height/2}}
				} else {
					interior = {{l.x+l.w/2,l.top+l.pitch/2},{l.x+l.w/2,l.top+3*l.pitch+l.gap+l.pitch/2}}
				}
				// The last point is the plain page state: no control, label or card.
				points := [3][2]f32{interior[0],interior[1],{8,712}}
				for pt,i in points {
					plain := i == 2
					cx,cy := int(f64(pt[0])*f64(px.width)/960),int(f64(pt[1])*f64(px.height)/720)
					for dy in -2..<2 {
						for dx in -2..<2 {
							x,y := cx+dx,cy+dy
							if !testing.expectf(t,x >= 0 && y >= 0 && x < px.width && y < px.height,"sample outside capture: mode %v menu %v scale %d point %d",sample,menu,sc,i) { return }
							o := y*px.stride + x*4
							alpha := int(px.data[o+3])
							samples += 1
							if !translucent {
								testing.expectf(t,alpha == 255,"opaque fallback must stay opaque: mode %v menu %v scale %d point %d alpha %d",sample,menu,sc,i,alpha)
							} else if plain {
								testing.expectf(t,alpha >= 111 && alpha <= 113,"clear alpha 112+-1: menu %v scale %d alpha %d",menu,sc,alpha)
							} else {
								testing.expectf(t,alpha >= 111 && alpha <= 153,"interior alpha must admit light: menu %v scale %d point %d alpha %d",menu,sc,i,alpha)
							}
							for k in 0..<3 {
								c := int(px.data[o+k])
								change := min(255,c+(255-alpha)) - c
								if translucent {
									testing.expectf(t,change >= 102,"white/black composite differs by %d (need 102): menu %v scale %d point %d",change,menu,sc,i)
								} else {
									testing.expect_value(t,change,0)
								}
							}
						}
					}
				}
			}
		}
	}
	// 3 modes x 2 tabs x 2 scales x 3 points x 16 pixels.
	testing.expect_value(t,samples,3*2*2*3*16)
}

@(test)
budget_draft_focus_ring :: proc(t: ^testing.T) {
 a := Attempt{settings_win_ready=true, panel=surface_panel(true,.Budget)}
 ui.window_init(&a.settings_win,context.allocator)
 defer ui.window_close(&a.settings_win)
 for focus in ([2]Panel_Focus{.Budget,.Interval}) {
  a.panel.focus = focus
  if !testing.expect(t,commit_settings_scene(&a,960,720)) {return}
  found := false
  for cmd in ui.window_commands(&a.settings_win) {
   if cmd.color == ds.FOCUS_RING {found = true}
  }
  testing.expect(t,found)
 }
}
