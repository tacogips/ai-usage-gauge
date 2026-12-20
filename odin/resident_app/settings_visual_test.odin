#+test
#+build darwin
package resident_app

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:testing"
import gp "gekko:scene_paint"
import ui "gekko:ui"
import ds "../dashboard_scene"
import dsurf "../dashboard_surface"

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
				glass ||= c.color == ds.GLASS
				border ||= c.color == ds.SELECT_BORDER
				fill ||= c.color == ds.SELECT_FILL
				tile ||= c.color == ds.TILE
			}
			testing.expect(t,glass && border && fill && (menu || tile))
		}
	}
}
