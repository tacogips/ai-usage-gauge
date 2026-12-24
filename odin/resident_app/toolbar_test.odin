#+test
#+build darwin
package resident_app

import "core:testing"
import dst "../dashboard_scene/state"
import ds "../dashboard_scene"
import tm "../tray_model"

@(test)
toolbar_release_and_subscription_snapshot :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make(1)
	defer fixture_destroy(&f)
	snap := snapshot_for(f,1,25)
	snap.tray.response_present = true
	snap.tray.providers = []tm.Provider{{key=.Codex,status=.Ok,weekly={present=true,remaining={true,74}}}}
	sc: Scope
	a := Attempt{scope=&sc, serial=1}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase, sc.s.outstanding = .Live,1
	if !testing.expect_value(t, ds.init_resident(&a.sc,960,720,1),ds.Error.None) { return }
	defer ds.destroy(&a.sc)
	if !testing.expect_value(t, apply_content(&a,&snap,context.allocator),ds.Error.None) { return }
	snap.tray.providers[0].weekly.remaining.value = 1
	seen := false
	for label in ds.view(&a.sc).labels { if label.text == "74%" { seen = true } }
	testing.expect(t, seen)
	h := attempt_hooks()
	for action,i in ([2]ds.Toolbar{.Settings,.Refresh}) {
		x := f64(882+34*i)
		h.pointer(nil,&a.host,{kind=.Down,x=x,y=34})
		h.pointer(nil,&a.host,{kind=.Drag,x=500,y=34})
		h.pointer(nil,&a.host,{kind=.Up,x=x,y=34})
		testing.expect_value(t,a.mb.toolbar,ds.Toolbar.None)
		h.pointer(nil,&a.host,{kind=.Down,x=x,y=34})
		h.pointer(nil,&a.host,{kind=.Move,x=x+1,y=34})
		h.pointer(nil,&a.host,{kind=.Up,x=x,y=34})
		view: View
		drain_panel_keys(&sc,&view)
		testing.expect_value(t,view.toolbar,action)
		view = {}
		drain_panel_keys(&sc,&view)
		testing.expect_value(t,view.toolbar,ds.Toolbar.None)
	}
	h.pointer(nil,&a.host,{kind=.Down,x=882,y=34})
	testing.expect_value(t,apply_content(&a,&snap,context.allocator),ds.Error.None)
	h.pointer(nil,&a.host,{kind=.Up,x=882,y=34})
	testing.expect_value(t,a.mb.toolbar,ds.Toolbar.None)
	sc.accepted,sc.have_accepted,sc.allocator = snap,true,context.allocator
	for name in ([5]string{"m1","local","(unknown)","default","Agents"}) {
		h.pointer(nil,&a.host,{kind=.Down,x=74,y=177})
		h.pointer(nil,&a.host,{kind=.Up,x=74,y=177})
		drain_group(&a)
		found := false
		for label in ds.view(&a.sc).labels { if label.text == name { found = true } }
		testing.expectf(t,found,"expected grouping label %s",name)
	}
}

@(test)
chart_period_mailbox :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make(1)
	defer fixture_destroy(&f)
	snap := snapshot_for(f,1,25)
	sc: Scope
	a := Attempt{scope=&sc,serial=1}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase,sc.s.outstanding = .Live,1
	if !testing.expect_value(t,ds.init_resident(&a.sc,960,720,1),ds.Error.None) {return}
	defer ds.destroy(&a.sc)
	if !testing.expect_value(t,apply_content(&a,&snap,context.allocator),ds.Error.None) {return}
	h := attempt_hooks()
	expected := [4]i64{-7,0,7,0}
	for x,i in ([4]f64{150,182,182,215}) {
		if i == 2 {
			snap.source.history_days = 7
			testing.expect_value(t,apply_content(&a,&snap,context.allocator),ds.Error.None)
		}
		h.pointer(nil,&a.host,{kind=.Down,x=x,y=87})
		h.pointer(nil,&a.host,{kind=.Up,x=x,y=87})
		v: View
		drain_panel_keys(&sc,&v)
		testing.expect_value(t,v.period_days,expected[i])
		testing.expect_value(t,v.toolbar,ds.Toolbar.Latest if i==3 else ds.Toolbar.None)
		v = {}
		drain_panel_keys(&sc,&v)
		testing.expect(t,v.period_days == 0 && v.toolbar == .None)
	}
	h.pointer(nil,&a.host,{kind=.Down,x=185,y=122})
	h.pointer(nil,&a.host,{kind=.Up,x=185,y=122})
	v: View
	drain_panel_keys(&sc,&v)
	h.scroll(nil,&a.host,{x=400,y=300,dy=-300,precise=true})
	obs := ds.observe(&a.sc)
	l,ok := dst.layout_compute(960,720,i64(obs.providers),true,obs.state.subscriptions,obs.state.order)
	if !testing.expect(t,ok && obs.state.range == .Days30 && obs.max_sx > 0) {return}
	x,y := f64(l.plot[0].x+55),f64(l.plot[0].y+12-obs.state.sy)
	h.pointer(nil,&a.host,{kind=.Down,x=x,y=y})
	h.pointer(nil,&a.host,{kind=.Drag,x=x+1000,y=y})
	h.pointer(nil,&a.host,{kind=.Drag,x=x+1079,y=y})
	testing.expect_value(t,a.mb.period_days,i64(0))
	h.pointer(nil,&a.host,{kind=.Drag,x=x+1080,y=y})
	h.pointer(nil,&a.host,{kind=.Up,x=x+1080,y=y})
	v = {}
	drain_panel_keys(&sc,&v)
	testing.expect_value(t,v.period_days,i64(-30))
	v = {}
	drain_panel_keys(&sc,&v)
	testing.expect_value(t,v.period_days,i64(0))
}
