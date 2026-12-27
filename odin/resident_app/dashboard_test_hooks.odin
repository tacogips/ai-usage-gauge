#+test
#+build darwin
package resident_app

// Test-only inspection hooks for resident dashboard attempts.

import ds "../dashboard_scene"
import dst "../dashboard_scene/state"
import win "gekko:window"

when ODIN_TEST {
	// Test seam: refuse Host.on_init for this attempt serial after real binding.
	@(private = "package")
	test_refuse_init_serial: u64

	// Test observation seam: the scope of the running `run`, valid only between its
	// start and return and only on the main thread inside callbacks.
	@(private = "package")
	test_scope: ^Scope

	test_drag_subscription :: proc(paired: bool) -> bool {
		if test_scope == nil || test_scope.attempt == nil {return false}
		a := test_scope.attempt
		// Route through NSWindow. Do not manufacture focus or call the view directly.
		x,y := f64(450), f64(67) // gutter above the first panel
		if paired {x,y = 800,200}
		// NSWindow routes drags and releases even beyond the content rect.
		// Tracking-area enter/leave callbacks are delivered separately by AppKit.
		before := ds.observe(&a.sc).state.order
		for release_outside in ([2]bool{true,false}) {
			if !win.send_synthetic_mouse(a.win,.Down,450,350,through_window=true) {return false}
			if !win.send_synthetic_mouse(a.win,.Drag,x,y,through_window=true) {return false}
			h_pointer(a.win,&a.host,{kind=.Leave,x=980,y=90})
			if !win.send_synthetic_mouse(a.win,.Drag,1080,90,through_window=true) {return false}
			grab := ds.observe(&a.sc).state.drag
			if !grab.dragged || grab.source != .Subscription || grab.over != .None {return false}
			if release_outside {
				if !win.send_synthetic_mouse(a.win,.Up,1080,90,through_window=true) {return false}
				st := ds.observe(&a.sc).state
				if st.order != before || st.drag.source != .None {return false}
			}
		}
		h_pointer(a.win,&a.host,{kind=.Enter,x=951,y=90})
		if !win.send_synthetic_mouse(a.win, .Drag, x, y, through_window = true) {return false}
		if !win.send_synthetic_mouse(a.win, .Up, x, y, through_window = true) {return false}
		return !a.mb.fault && test_subscription_layout(paired)
	}

	test_subscription_layout :: proc(paired: bool) -> bool {
		if test_scope == nil || test_scope.attempt == nil {return false}
		heading, ring, overview := false,false,false
		for l in ds.view(&test_scope.attempt.sc).labels {
			if l.text == "Subscription Usage" && l.cell.y == 82 && (l.cell.x > 610) == paired {heading = true}
			if l.text == "61%" && l.cell.h == 24 && l.cell.y < 200 && (l.cell.x > 610) == paired {ring = true}
			if l.text == "Overview" && (l.cell.y == 84 if paired else l.cell.y > 450) {overview = true}
		}
		return heading && ring && overview
	}

	// Probe the submitted ring geometry as well as its percentage. A bar
	// label alone must not pass the live dashboard regression.
	test_scene_ring :: proc(text: string) -> bool {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {return false}
		v := ds.view(&sc.attempt.sc)
		for l in v.labels {
			if l.text != text || l.cell.h != 24 {continue}
			x, y := f32(l.cell.x+22), f32(l.cell.y+12)
			if x < 24 || y < 24 || x+24 > WINDOW_WIDTH || y+24 > WINDOW_HEIGHT {continue}
			mask := 0
			for cmd in v.commands {
				r := cmd.rect
				if r.height <= 0 || r.height > 1 || r.width <= 0 || cmd.color[3] <= 0 {continue}
				dx, dy := r.left+r.width/2-x, r.top+r.height/2-y
				if dx*dx+dy*dy < 19*19 || dx*dx+dy*dy > 24*24 {continue}
				mask |= (1 if dx < 0 else 2) if dy < 0 else (4 if dx < 0 else 8)
			}
			if mask == 15 {return true}
		}
		return false
	}

	// Public-in-test read-only scene aggregate for integrators'
	// live acceptance (gauge_app G2): same real query as below.
	test_scene_tokens :: proc() -> (tokens: u64, present, ok: bool) {
		return test_scene_total()
	}

	// Same live query plus the 30-day total cost as scalar decimal
	// fields (Pass-3 B3: G2 must read $1.50/$3.00 from the scene,
	// not only tokens).
	test_scene_cost :: proc() -> (tokens: u64, cost_mag: u128, cost_scale: u8, cost_neg: bool, present, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return
		}
		v, vok := ds.query_view(&sc.attempt.sc, .Days30, 0)
		if !vok || v == nil {
			return
		}
		return v.total.tokens, v.total.t.cost.mag, v.total.t.cost.scale, v.total.t.cost.neg, v.total.present, true
	}

	// Read-only aggregate of the live scene (30-day, all providers) from the real
	// dashboard_scene query, used to prove which snapshot a live attempt rendered.
	@(private = "package")
	test_scene_total :: proc() -> (tokens: u64, present, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return
		}
		v, vok := ds.query_view(&sc.attempt.sc, .Days30, 0)
		if !vok || v == nil {
			return
		}
		return v.total.tokens, v.total.present, true
	}

	// Test-only scalar copies at the submit boundary: the actual clear and
	// frame sequence submitted for the live attempt, recorded by the
	// production draw path itself. Never reconstructed from an oracle.
	@(private = "package")
	test_last_clear :: proc() -> (clear: [4]f32, sequence: u64, count: u64, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil {
			return
		}
		return sc.attempt.test_last_clear, sc.attempt.test_last_sequence, sc.attempt.test_clears, true
	}

	@(private = "package")
	test_live_appearance :: proc() -> (win.Appearance, bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || sc.attempt.win == nil {
			return {}, false
		}
		return win.current_appearance(sc.attempt.win), true
	}

	@(private = "package")
	test_live_window :: proc() -> ^win.Window {
		sc := test_scope
		if sc == nil || sc.attempt == nil {
			return nil
		}
		return sc.attempt.win
	}

	@(private = "package")
	test_scene_stats :: proc() -> (labels, commands: int, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return
		}
		v := ds.view(&sc.attempt.sc)
		return len(v.labels), len(v.commands), true
	}

	@(private = "package")
	test_scene_target_point :: proc(t: dst.Target) -> (x, y: f64, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return
		}
		return ds.find_target_point(&sc.attempt.sc, t)
	}

	// Deliver at a deterministic plot location without moving the user's cursor.
	@(private = "package")
	test_chart_scroll :: proc(x, y, dy: f64) {
		if test_scope == nil || test_scope.attempt == nil {return}
		a := test_scope.attempt
		h_scroll(a.win, &a.host, {x=x, y=y, dy=dy, precise=true})
	}

	@(private = "package")
	test_scene_observe :: proc() -> (ds.Observation, bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return {}, false
		}
		return ds.observe(&sc.attempt.sc), true
	}

	@(private = "package")
	test_settings_clears :: proc() -> (count: u64, last: [4]f32, ok: bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil {
			return
		}
		return sc.attempt.test_settings_clears, sc.attempt.test_last_settings_clear, true
	}

	// Resolve one logical point through the production dashboard_scene
	// pick path on the live attempt scene.
	@(private = "package")
	test_scene_pick :: proc(x, y: f64) -> (ds.Pick_Result, ds.Error, bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || !sc.attempt.scene_ready {
			return {}, .Closed, false
		}
		r, e := ds.pick(&sc.attempt.sc, x, y)
		return r, e, true
	}

	// The final appearance h_close copied before unbinding, readable
	// during the matching Ended callback while the attempt still exists.
	@(private = "package")
	test_close_appearance :: proc() -> (win.Appearance, bool) {
		sc := test_scope
		if sc == nil || sc.attempt == nil || sc.attempt.mb.close_calls == 0 {
			return {}, false
		}
		return sc.attempt.mb.close_appearance, true
	}

	// Delivers one key event through the installed attempt key hook (the
	// same proc pointer Gekko calls for real key events). Gekko publishes
	// no synthetic-key sender and AppKit event construction is outside the
	// package boundary, so this is the typed-event path available here.
	@(private = "package")
	test_send_key :: proc(key_code: u16, shift: bool, modifiers: win.Modifiers = {}) -> bool {
		sc := test_scope
		if sc == nil || sc.attempt == nil || sc.attempt.win == nil {
			return false
		}
		mods := modifiers
		if shift {
			mods += {.Shift}
		}
		hooks := attempt_hooks()
		if hooks.key == nil {
			return false
		}
		return hooks.key(sc.attempt.win, &sc.attempt.host, win.Key{kind = .Down, key_code = key_code, modifiers = mods})
	}

	// Delivers one activation change through the installed attempt focus
	// hook (the same proc pointer Gekko calls for real focus events), so
	// the live test can exercise production h_focus -> ds.on_active.
	@(private = "package")
	test_send_focus :: proc(active: bool) -> bool {
		sc := test_scope
		if sc == nil || sc.attempt == nil || sc.attempt.win == nil {
			return false
		}
		hooks := attempt_hooks()
		if hooks.focus == nil {
			return false
		}
		hooks.focus(sc.attempt.win, &sc.attempt.host, active)
		return !sc.attempt.mb.fault
	}
}
