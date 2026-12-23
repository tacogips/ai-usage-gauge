#+test
#+build darwin
package dashboard_paint

import "core:fmt"
import "core:encoding/json"
import q "../../vendor/gekko/vendor/raven/quint-odin"
import "core:image"
import "core:image/png"
import "core:testing"
import scene "../dashboard_scene"
import dst "../dashboard_scene/state"
import surface "../dashboard_surface"
import gp "../../vendor/gekko/scene_paint"

// Capture the same scene and labels used in the resident window. The PNG
// stores straight alpha so viewers can composite against either backing.
visual_save :: proc(t: ^testing.T, p: ^Painter, s: ^scene.Scene, path: string, check_rings := false, moved := false, paired := false, five := false, unavailable := false, boundary := false) {
	clear := surface.straight(surface.decide({}, .Blur, .Dashboard))
	px, e := capture_with_clear(p, s, clear)
	if !testing.expect_value(t, e, gp.Error.None) { return }
	defer gp.release(&px)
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
	if check_rings {
		// Count coloured pixels in the annulus, excluding the label and bars.
		// Positions are fixed independently of the layout implementation.
		compact := px.width == 320 || px.width == 640
		width,height := 320 if compact else 960, 1440 if compact else 720
		scale := px.width/width
		if !testing.expect(t, (scale == 1 || scale == 2) && px.width == width*scale && px.height == height*scale) {return}
		expected := [6]int{25,61,47,59,25,75}
		if boundary {expected = {25,0,1,24,99,100}}
		for pct,i in expected {
			if !compact && !five && i == 5 {break}
			cx := 647 if i == 0 || i%2 == 0 else 318
			cy := (432 if i < 3 else 544) - (256 if moved else 0)
			if i == 0 {cy = 168 + (286 if moved else 0)}
			if five {
				if i == 5 {cy = 400 if moved else 656}
				if moved && i == 0 {cy = 566}
			}
			if paired {
				cx = 318 if i == 0 else 663
				cy = 260 if i == 0 else 176+112*(i-1)
			}
			if compact {
				// Two filters above the first header, then a single column.
				cx = 68
				cy = 408 + 112*(i-1) + (0 if moved else 440)
				if i == 0 {cy = 492 + (622 if moved else 0)}
			}
			coloured, samples, track := 0,0,0
			for dy in -24*scale..<24*scale {
				for dx in -24*scale..<24*scale {
					d := (2*dx+1)*(2*dx+1)+(2*dy+1)*(2*dy+1)
					if d < 40*40*scale*scale || d > 46*46*scale*scale {continue}
					j := ((cy*scale+dy)*px.width+cx*scale+dx)*4
					if int(img.pixels[j+1])-int(img.pixels[j+2]) > 20 {coloured += 1}
					if img.pixels[j] >= 70 && img.pixels[j+1] >= 70 && img.pixels[j+2] >= 70 && img.pixels[j+3] >= 245 {track += 1}
					samples += 1
				}
			}
			if boundary {
				hits := 0
				for l in scene.view(s).labels {
					if l.cell.h == 24 && l.cell.x+22 == i64(cx) && l.cell.y+12 == i64(cy) && l.text == fmt.tprintf("%d%%",pct) {hits += 1}
				}
				testing.expect_value(t,hits,1)
				if pct == 1 {testing.expect(t,coloured > 0)}
			}
			if unavailable || pct == 0 {
				testing.expect(t, coloured == 0 && track*100 >= 95*samples,fmt.tprintf("missing neutral ring %d: %d/%d",i,track,samples))
				continue
			}
			testing.expect(t, abs(100*coloured-pct*samples) <= 3*samples,fmt.tprintf("ring %d expected %d, saw %d/%d",i,pct,coloured,samples))
		}
	}
	testing.expect(t, png.save_to_file(path, &img) == nil)
}

@(test)
visual_interactions :: proc(t: ^testing.T) {
	dir :: #config(VISUAL_PATH, "")
	if len(dir) == 0 { return }
	defer free_all(context.temp_allocator)
	s: scene.Scene
	if !testing.expect_value(t, scene.init_resident(&s, 960, 720, 1), scene.Error.None) { return }
	defer scene.destroy(&s)
	f := fixture_make(false, true)
	defer fixture_destroy(&f)
	f.sessions[5].timestamp.secs = f.days[29].start.secs + 7200
	f.sessions[1].model = "model-y"
	f.sessions[4].machine = "studio"
	input := input_of(f)
	input.budget = {configured=true, measured=true, spend={mag=25,scale=1}, limit={mag=10}}
	if !testing.expect_value(t, scene.replace_source(&s, input), scene.Error.None) { return }
	p: Painter
	if !new_capture_painter(t, &p) { return }
	defer destroy(&p)
	visual_save(t, &p, &s, fmt.tprintf("%s/week.png", dir))
	for target, i in ([3]dst.Target{{.Range,0,.Cost},{.Range,2,.Cost},{.Provider,2,.Cost}}) {
		x, y, ok := scene.find_target_point(&s, target)
		if !testing.expect(t, ok) { return }
		for kind in ([2]dst.Pointer_Kind{.Down,.Up}) {
			_, err := scene.on_pointer(&s, kind, x, y)
			if !testing.expect_value(t, err, scene.Error.None) { return }
		}
		state := scene.observe(&s).state
		if i == 0 { testing.expect(t, state.range == .Today) }
		if i == 1 { testing.expect(t, state.range == .Days30) }
		if i == 2 { testing.expect(t, state.provider == 2) }
		visual_save(t, &p, &s, fmt.tprintf("%s/action-%d.png", dir, i))
	}
	for dimension,i in ([2]scene.Grouping{.Models,.Machines}) {
		input.grouping = dimension
		if !testing.expect_value(t,scene.replace_source(&s,input),scene.Error.None) { return }
		if !testing.expect(t,scene.observe(&s).state.range == .Days30) { return }
		x,y,ok := scene.find_target_point(&s,{.Provider,2,.Cost})
		if !testing.expect(t,ok) { return }
		for kind in ([2]dst.Pointer_Kind{.Down,.Up}) {
			_,err := scene.on_pointer(&s,kind,x,y)
			if !testing.expect_value(t,err,scene.Error.None) { return }
		}
		if !testing.expect(t,scene.observe(&s).state.provider == 2) { return }
		visual_save(t,&p,&s,fmt.tprintf("%s/%s.png",dir,"model" if i == 0 else "machine"))
	}
	input.grouping = .Agents
	if !testing.expect_value(t,scene.replace_source(&s,input),scene.Error.None) { return }
	// Match the default resident viewport and all five slots, including
	// offline startup. Use a separate scene to isolate the persisted order.
	{
		full: scene.Scene
		if !testing.expect_value(t,scene.init_resident(&full,960,720,2),scene.Error.None) {return}
		defer scene.destroy(&full)
		full_painter: Painter
		if !new_capture_painter(t,&full_painter) {return}
		defer destroy(&full_painter)
		data := input
		data.budget = {}
		data.subscriptions.count = 5
		for &item,i in data.subscriptions.items {item = {u8(i),-1,-1,true}}
		if !testing.expect_value(t,scene.replace_source(&full,data),scene.Error.None) {return}
		visual_save(t,&full_painter,&full,fmt.tprintf("%s/offline.png",dir),check_rings=true,five=true,unavailable=true)
		data.budget = input.budget
		data.subscriptions.items = {{0,0,80,false},{1,1,-1,false},{2,-1,24,false},{3,99,-1,false},{4,100,100,false}}
		if !testing.expect_value(t,scene.replace_source(&full,data),scene.Error.None) {return}
		visual_save(t,&full_painter,&full,fmt.tprintf("%s/boundary.png",dir),check_rings=true,five=true,boundary=true)
		data.subscriptions.items = {{0,61,-1,false},{1,80,47,false},{2,59,-1,false},{3,25,-1,false},{4,75,90,false}}
		if !testing.expect_value(t,scene.replace_source(&full,data),scene.Error.None) {return}
		visual_save(t,&full_painter,&full,fmt.tprintf("%s/five.png",dir),check_rings=true,five=true)
		trace :: #config(SURFACE_ITF, "")
		when trace != "" {
			model := q.Model(scene.Scene){selector="op",matches=surface_matches}
			model.actions = make(type_of(model.actions))
			defer delete(model.actions)
			for op in ([9]string{"init","down","drag","leave","enter","blur","focus","metrics","up"}) {model.actions[op] = surface_input}
			if !testing.expect(t,q.replay(model,&full,trace)) {return}
		} else {
			for k,i in ([3]dst.Pointer_Kind{.Down,.Drag,.Up}) {
				_,err := scene.on_pointer(&full,k,920,354 if i == 0 else 94)
				if !testing.expect_value(t,err,scene.Error.None) {return}
			}
		}
		visual_save(t,&full_painter,&full,fmt.tprintf("%s/five-moved.png",dir),check_rings=true,five=true,moved=true)
	}
	input.subscriptions = {count=4, items={0={0,61,-1,false},1={1,80,47,false},2={2,59,-1,false},3={4,100,25,false}}}
	if !testing.expect_value(t, scene.replace_source(&s, input), scene.Error.None) { return }
	visual_save(t, &p, &s, fmt.tprintf("%s/subscriptions.png", dir),true)
	_, _ = scene.on_active(&s,true)
	for k,i in ([3]dst.Pointer_Kind{.Down,.Drag,.Up}) {
		_,e := scene.on_pointer(&s,k,450,350 if i == 0 else 100)
		if !testing.expect_value(t,e,scene.Error.None) {return}
	}
	visual_save(t,&p,&s,fmt.tprintf("%s/subscriptions-moved.png",dir),true,true)
	_, resize_err := scene.on_resize(&s,960,720,2,1920,1440)
	if !testing.expect_value(t,resize_err,scene.Error.None) { return }
	visual_save(t,&p,&s,fmt.tprintf("%s/subscriptions-2x.png",dir),true,true)
	for k,i in ([3]dst.Pointer_Kind{.Down,.Drag,.Up}) {
		_,e := scene.on_pointer(&s,k,450 if i == 0 else 800,96 if i == 0 else 466)
		if !testing.expect_value(t,e,scene.Error.None) {return}
	}
	visual_save(t,&p,&s,fmt.tprintf("%s/subscriptions-pair-2x.png",dir),true,false,true)
	_,e := scene.on_resize(&s,960,720,1,960,720)
	if !testing.expect_value(t,e,scene.Error.None) {return}
	visual_save(t,&p,&s,fmt.tprintf("%s/subscriptions-pair.png",dir),true,false,true)

	input.subscriptions.count = 5
	input.subscriptions.items[4] = {3,75,-1,false}
	if !testing.expect_value(t,scene.replace_source(&s,input),scene.Error.None) {return}
	_,compact_err := scene.on_resize(&s,320,1440,1,320,1440)
	if !testing.expect_value(t,compact_err,scene.Error.None) {return}
	visual_save(t,&p,&s,fmt.tprintf("%s/compact.png",dir),true)
	for k,i in ([3]dst.Pointer_Kind{.Down,.Drag,.Up}) {
		_,drag_err := scene.on_pointer(&s,k,279,770 if i == 0 else 330)
		if !testing.expect_value(t,drag_err,scene.Error.None) {return}
	}
	visual_save(t,&p,&s,fmt.tprintf("%s/compact-moved.png",dir),true,true)
}

// Exercise the production picker, reducer and display list using only
// coordinates from Quint. Never inject the expected panel or drop zone.
surface_input :: proc(s: ^scene.Scene, row: q.Row) -> bool {
	op,_ := row["op"].(string)
	x,xok := q.integer(row["x"])
	y,yok := q.integer(row["y"])
	if !xok || !yok {return false}
	e: scene.Error
	switch op {
	case "init": return true
	case "blur": _,e = scene.on_active(s,false)
	case "focus": _,e = scene.on_active(s,true)
	case "metrics": _,e = scene.on_resize(s,960,720,2,1920,1440)
	case "leave": _,e = scene.on_pointer(s,.Leave,f64(x),f64(y))
	case "enter": _,e = scene.on_pointer(s,.Enter,f64(x),f64(y))
	case "down": _,e = scene.on_pointer(s,.Down,f64(x),f64(y))
	case "drag": _,e = scene.on_pointer(s,.Drag,f64(x),f64(y))
	case "up": _,e = scene.on_pointer(s,.Up,f64(x),f64(y))
	case: return false
	}
	return e == .None
}

surface_matches :: proc(s: ^scene.Scene, row: q.Row) -> bool {
	active,a := row["active"].(bool)
	if !a || active != scene.observe(s).state.active {return false}
	held,h := row["captured"].(bool)
	moving,m := row["dragging"].(bool)
	first,f := row["first"].(bool)
	rings,r := row["rings"].(json.Array)
	g := scene.observe(s).state.drag
	if row["op"].(string) == "leave" && g.over != .None {return false}
	if !h || !m || !f || !r || len(rings) != 6 || g.dragged != moving ||
	   (g.source == .Subscription) != held || (!held && g.source != .None) {return false}
	for v,i in rings {
		pct,ok := q.integer(v)
		if !ok {return false}
		x := 647 if i%2 == 0 else 318
		y := (176 if first else 432) + 112*((i-1)/2)
		if i == 0 {y = 566 if first else 168}
		name := fmt.tprintf("%d%%",pct)
		found := 0
		for l in scene.view(s).labels {
			if l.cell.h == 24 && l.cell.x+22 == i64(x) && l.cell.y+12 == i64(y) && l.text == name {found += 1}
		}
		if found != 1 {return false}
	}
	return true
}
