#+test
#+build darwin
package resident_app

// S1/S2/S3 acceptance for the resident dashboard surface (design.md).
// Unconditional: runs the production resident_app.run path on the main
// thread with a generated snapshot, the real Gekko window/backdrop and
// scene painters, synthetic mouse delivery to the live view, and the
// installed key hook for typed events. Prints GAUGE_SURFACE_OK once on
// its own line only after every check below succeeds.

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import bd "gekko:window/backdrop"
import gp "gekko:scene_paint"
import ui "gekko:ui"
import win "gekko:window"
import ds "../dashboard_scene"
import dst "../dashboard_scene/state"
import dp "../dashboard_paint"
import dsurf "../dashboard_surface"

SURFACE_DEADLINE :: 60.0

Surface_Ctx :: struct {
	start:        time.Tick,
	a:            Snapshot,
	stage:        int,
	sub:          int,
	bad:          int,
	turns:        int,
	idle_turns:   int,
	quit_sent:    bool,
	saw_blur:     bool,
	saw_settings: bool,
	base_seq:     u64,
	base_clears:  u64,
	focus_before: dst.Focus,
	range_before: dst.Range,
	vp_w_before:  i64,
	ended_seen:   int,
	ended_blur:   [3]bool,
	ended_gpu_ok: [3]bool,
	ended_counts: [3]bool,
	ended_close_match: [3]bool,
	panel_tab:    bool,
	panel_esc:    bool,
	range_clicked: bool,
	gap_clicked:  bool,
	gap_turns:    int,
	base_submitted: u32,
	panel_focus:  Panel_Focus,
	iso_turns:    int,
	settings_base_clears: u64,
	day_clicked:  bool,
	day_index:    i64,
	pin_before:   i64,
	click_expected: dst.State, // scene a release without a drag must leave
}

surface_check :: proc(c: ^Surface_Ctx, cond: bool, name: string) {
	fmt.printfln("SURFACE_CHECK %s ok=%v", name, cond)
	if !cond {
		c.bad += 1
	}
}

surface_elapsed :: proc(c: ^Surface_Ctx) -> f64 {
	return time.duration_seconds(time.tick_diff(c.start, time.tick_now()))
}

surface_panel :: proc(active: bool, focus: Panel_Focus) -> Settings_Panel {
	p := Settings_Panel{active = active, focus = focus, enabled_mask = 7, configured_mask = 7}
	p.budget_text[0] = '2'
	p.budget_text[1] = '5'
	p.budget_len = 2
	p.interval_text[0] = '6'
	p.interval_text[1] = '0'
	p.interval_len = 2
	return p
}

surface_observe :: proc(e: Event, user: rawptr) {
	c := (^Surface_Ctx)(user)
	#partial switch e.stage {
	case .Ended:
		idx := e.view.attempt
		c.ended_seen += 1
		if idx < 3 {
			c.ended_blur[idx] = decode_surface(e.result.appearance) == .Blur
			g := e.result.gpu
			c.ended_gpu_ok[idx] = e.result.failure == .None && g.submitted > 0 &&
				g.submitted == g.finished && g.finished == g.completed && g.failed == 0
			c.ended_counts[idx] = e.init_calls >= 1 && e.accepted_inits == 1 && e.close_calls == 1
			// h_close's copied final appearance vs the Ended result.
			cap, cok := test_close_appearance()
			c.ended_close_match[idx] = cok && cap == e.result.appearance
		}
		fmt.printfln(
			"SURFACE_EVIDENCE ended attempt=%d appearance_blur=%v gpu_ok=%v counts_ok=%v close_match=%v submitted=%d finished=%d completed=%d failed=%d",
			e.view.attempt, decode_surface(e.result.appearance) == .Blur,
			e.result.failure == .None && e.result.gpu.failed == 0,
			e.accepted_inits == 1 && e.close_calls == 1,
			c.ended_close_match[idx] if idx < 3 else false,
			e.result.gpu.submitted, e.result.gpu.finished, e.result.gpu.completed, e.result.gpu.failed,
		)
	}
}

// ---- S1: deterministic preference vectors through public Gekko backdrop --

surface_s1 :: proc(c: ^Surface_Ctx) {
	req := dashboard_request()
	surface_check(c, req.surface == .Blurred && !req.transparent_titlebar, "s1_request")
	// All reduced/supported pairs (reduction first), fresh resolve each time.
	for reduced in ([2]bool{false, true}) {
		for supported in ([2]bool{false, true}) {
			app := bd.resolve(req, reduced, supported)
			sample := decode_surface(app)
			want_alpha: u8 = 100
			if reduced {
				want_alpha = 100
			} else if supported {
				want_alpha = 44
			}
			plan := dsurf.decide(dsurf.State{}, sample, .Dashboard)
			ok := plan.ok && plan.alpha_pct == want_alpha
			surface_check(c, ok, "s1_resolve")
			fmt.printfln("SURFACE_EVIDENCE s1 reduced=%v supported=%v sample=%v alpha=%d", reduced, supported, sample, plan.alpha_pct)
		}
	}
	// Live downgrade: Blur -> Reduced latches; refresh keeps the solid row.
	blur := bd.resolve(req, false, true)
	st := dsurf.decide(dsurf.State{}, decode_surface(blur), .Dashboard).next
	down := bd.refresh(blur, true)
	plan := dsurf.decide(st, decode_surface(down), .Settings)
	surface_check(c, plan.ok && plan.alpha_pct == 100 && plan.next.last == .Reduced, "s1_downgrade")
	again := bd.refresh(down, false)
	plan2 := dsurf.decide(plan.next, decode_surface(again), .Dashboard)
	surface_check(c, plan2.ok && plan2.next.last == .Reduced, "s1_downgrade_sticky")
	// Reopen: a fresh state accepts Blur again (no OS preference writes).
	reopen := dsurf.decide(dsurf.State{}, decode_surface(bd.resolve(req, false, true)), .Dashboard)
	surface_check(c, reopen.ok && reopen.alpha_pct == 44, "s1_reopen_fresh")
	// Unsupported latch: preference changes never upgrade or change cause,
	// on either page, and refresh leaves the unsupported result unchanged.
	unsup := bd.resolve(req, false, false)
	ust := dsurf.decide(dsurf.State{}, decode_surface(unsup), .Dashboard)
	surface_check(c, ust.ok && ust.next.last == .Unsupported && ust.alpha_pct == 100, "s1_unsupported_first")
	for page in ([2]dsurf.Page{.Dashboard, .Settings}) {
		for reduced in ([2]bool{false, true}) {
			up := dsurf.decide(ust.next, decode_surface(bd.refresh(unsup, reduced)), page)
			surface_check(c, up.ok && up.next.last == .Unsupported && up.alpha_pct == 100, "s1_unsupported_sticky")
		}
	}
	// Page switches while latched in Reduced keep the solid row.
	for page in ([2]dsurf.Page{.Dashboard, .Settings}) {
		rp := dsurf.decide(plan.next, decode_surface(bd.refresh(down, false)), page)
		surface_check(c, rp.ok && rp.next.last == .Reduced && rp.alpha_pct == 100, "s1_reduced_page_sticky")
	}
	// Impossible upgrade from a solid latch is rejected, state unchanged.
	bad_up := dsurf.decide(ust.next, decode_surface(bd.resolve(req, false, true)), .Dashboard)
	surface_check(c, !bad_up.ok && bad_up.alpha_pct == 0 && bad_up.next.last == .Unsupported, "s1_unsupported_upgrade_rejected")
	// Resize and page switches while latched in Blur keep the blur row.
	for page in ([2]dsurf.Page{.Dashboard, .Settings}) {
		bp := dsurf.decide(st, decode_surface(bd.refresh(blur, false)), page)
		surface_check(c, bp.ok && bp.next.last == .Blur && bp.alpha_pct == 44, "s1_blur_page_sticky")
	}
	// Invalid tuples never decode to a submittable sample.
	surface_check(c, decode_surface(win.Appearance{}) == .Invalid, "s1_zero_invalid")
	surface_check(c, decode_surface(win.Appearance{valid = true, surface = .Transparent, transparent_titlebar = true, fallback = .None}) == .Invalid, "s1_transparent_invalid")
	surface_check(c, decode_surface(win.Appearance{valid = true, surface = .Blurred, transparent_titlebar = true, fallback = .None}) == .Invalid, "s1_titlebar_invalid")
	surface_check(c, decode_surface(win.Appearance{valid = true, surface = .Opaque, transparent_titlebar = false, fallback = .None}) == .Invalid, "s1_fallback_invalid")
	bad := dsurf.decide(dsurf.State{.Blur}, .Invalid, .Dashboard)
	surface_check(c, !bad.ok && bad.alpha_pct == 0 && bad.next.last == .Blur, "s1_invalid_rejected")
	// Explicit opaque clients keep both titlebar choices (no resident decode).
	for tb in ([2]bool{false, true}) {
		op := bd.resolve(win.Backdrop_Request{surface = .Opaque, transparent_titlebar = tb}, false, true)
		surface_check(c, op.valid && op.surface == .Opaque && op.transparent_titlebar == tb, "s1_opaque_request")
	}
}

// ---- S2: real offscreen pixels over two backings --------------------------

surface_lin :: proc(v: f64) -> f64 {
	if v <= 0.04045 {
		return v / 12.92
	}
	return math.pow((v + 0.055) / 1.055, 2.4)
}

surface_lum :: proc(rgb: [3]f64) -> f64 {
	return 0.2126 * surface_lin(rgb[0]) + 0.7152 * surface_lin(rgb[1]) + 0.0722 * surface_lin(rgb[2])
}

surface_contrast :: proc(a, b: [3]f64) -> f64 {
	la, lb := surface_lum(a), surface_lum(b)
	hi, lo := max(la, lb), min(la, lb)
	return (hi + 0.05) / (lo + 0.05)
}

surface_over :: proc(clear: [4]f32, backing: f64) -> [3]f64 {
	a := f64(clear[3])
	return {f64(clear[0]) * a + (1 - a) * backing, f64(clear[1]) * a + (1 - a) * backing, f64(clear[2]) * a + (1 - a) * backing}
}

surface_pixel :: proc(px: gp.Pixels, x, y: int) -> (b, g, r, a: int) {
	// Bounds-checked: never index outside the captured buffer.
	if x < 0 || y < 0 || x >= px.width || y >= px.height || px.stride < px.width * 4 ||
	   len(px.data) < px.height * px.stride {
		return 0, 0, 0, 0
	}
	idx := y * px.stride + x * 4
	return int(px.data[idx]), int(px.data[idx + 1]), int(px.data[idx + 2]), int(px.data[idx + 3])
}

same_plot :: proc(a,b: gp.Pixels, plot: dst.Rect_I) -> bool {
	if !surface_capture_ok(a,800,600) || !surface_capture_ok(b,800,600) {return false}
	x0,x1 := max(0,int(plot.x)),min(800,int(plot.x+plot.w))
	y0,y1 := max(0,int(plot.y)),min(600,int(plot.y+plot.h))
	if x1-x0 < 100 || y1-y0 < 50 {return false}
	for y in y0..<y1 {
		if string(a.data[y*a.stride+4*x0:y*a.stride+4*x1]) != string(b.data[y*b.stride+4*x0:y*b.stride+4*x1]) {return false}
	}
	return true
}

surface_capture_ok :: proc(px: gp.Pixels, w, h: int) -> bool {
	return px.format == .BGRA8_Unorm && px.width == w && px.height == h &&
		px.stride >= px.width * 4 && len(px.data) >= px.height * px.stride
}

// Ideal source-over of one captured premultiplied sample over an owned
// backing byte: C + ((255 - A) * backing) / 255 per channel.
surface_composite :: proc(b, g, r, a, backing: int) -> [3]int {
	return {r + (255 - a) * backing / 255, g + (255 - a) * backing / 255, b + (255 - a) * backing / 255}
}

// The same composition applied to the straight reference clear.
surface_ref_composite :: proc(clear: [4]f32, backing: int) -> [3]int {
	a := int(math.round(255 * f64(clear[3])))
	return {
		int(math.round(255 * f64(clear[0] * clear[3]))) + (255 - a) * backing / 255,
		int(math.round(255 * f64(clear[1] * clear[3]))) + (255 - a) * backing / 255,
		int(math.round(255 * f64(clear[2] * clear[3]))) + (255 - a) * backing / 255,
	}
}

surface_close3 :: proc(a, b: [3]int, tol: int) -> bool {
	return math.abs(a[0] - b[0]) <= tol && math.abs(a[1] - b[1]) <= tol && math.abs(a[2] - b[2]) <= tol
}

Surface_Sample :: struct {
	x, y:       int,
	r, g, b, a: int,
}

// BGRA capture stores premultiplied channels. Sample broad interiors so
// isolated antialiasing pixels cannot stand in for a translucent panel.
surface_field :: proc(px: gp.Pixels, card: bool) -> (Surface_Sample, int) {
	want := [4]int{21,24,29,205} if card else [4]int{13,15,20,211}
	sample: Surface_Sample
	count := 0
	// Restrict samples to overview tiles or the chart below them. Rounded
	// toolbar edges can otherwise approximate a tile's premultiplied color.
	top := 128 if card else 330
	bottom := min(px.height,300) if card else px.height
	for y in top..<bottom {
		for x in 280..<px.width {
			b,g,r,a := surface_pixel(px,x,y)
			if math.abs(a-want[3]) > 2 || math.abs(r-want[0]) > 2 ||
			   math.abs(g-want[1]) > 2 || math.abs(b-want[2]) > 2 { continue }
			if count == 0 { sample = {x,y,r,g,b,a} }
			count += 1
		}
	}
	return sample,count
}

// White is the highest-luminance backing and gives the lowest contrast
// for every light foreground used on these dark fields.
bright_field :: proc(s: Surface_Sample) -> [3]int {
	return surface_composite(s.b,s.g,s.r,s.a,255)
}

// Nearest opaque captured sample to a nominal RGB color (glyph cores and
// fill interiors are exact; antialiased edges lose to the closest core).
surface_find_sample :: proc(px: gp.Pixels, rgb: [3]f32) -> (Surface_Sample, bool) {
	if !surface_capture_ok(px, px.width, px.height) || px.width <= 0 || px.height <= 0 {
		return {}, false
	}
	best: Surface_Sample
	best_diff := 1 << 30
	for y in 0 ..< px.height {
		for x in 0 ..< px.width {
			b, g, r, a := surface_pixel(px, x, y)
			if a != 255 {
				continue
			}
			d := max(
				math.abs(r - int(math.round(255 * f64(rgb[0])))),
				math.abs(g - int(math.round(255 * f64(rgb[1])))),
				math.abs(b - int(math.round(255 * f64(rgb[2])))),
			)
			if d < best_diff {
				best_diff = d
				best = {x, y, r, g, b, a}
			}
		}
	}
	return best, best_diff <= 16
}

surface_log_sample :: proc(name: string, px: gp.Pixels, rgb: [3]f32) -> (Surface_Sample, bool) {
	s, ok := surface_find_sample(px, rgb)
	surface_log_composites(name,s,ok)
	return s, ok
}

surface_log_composites :: proc(name: string, s: Surface_Sample, ok: bool) {
	ob, ow := surface_composite(s.b, s.g, s.r, s.a, 0), surface_composite(s.b, s.g, s.r, s.a, 255)
	fmt.printfln(
		"SURFACE_EVIDENCE s2 sample=%s found=%v x=%d y=%d rgba=%d,%d,%d,%d over_black=%v over_white=%v",
		name, ok, s.x, s.y, s.r, s.g, s.b, s.a, ob, ow,
	)
}

surface_contrast_bytes :: proc(a, b: [3]int) -> f64 {
	return surface_contrast({f64(a[0]) / 255, f64(a[1]) / 255, f64(a[2]) / 255}, {f64(b[0]) / 255, f64(b[1]) / 255, f64(b[2]) / 255})
}

surface_close_byte :: proc(v: int, want: f32) -> bool {
	d := v - int(math.round(255 * f64(want)))
	return d >= -1 && d <= 1
}

surface_count_color :: proc(px: gp.Pixels, rgb: [3]f32) -> int {
	n := 0
	for y in 0 ..< px.height {
		for x in 0 ..< px.width {
			b, g, r, a := surface_pixel(px, x, y)
			if a == 255 && surface_close_byte(r, rgb[0]) && surface_close_byte(g, rgb[1]) && surface_close_byte(b, rgb[2]) {
				n += 1
			}
		}
	}
	return n
}

// Count an exact opaque ink color at or below pixel row y0 only (the
// breakdown region), so chart bars above the region cannot satisfy it.
surface_count_color_region :: proc(px: gp.Pixels, rgb: [3]f32, y0: int) -> int {
	n := 0
	for y in max(y0, 0) ..< px.height {
		for x in 0 ..< px.width {
			b, g, r, a := surface_pixel(px, x, y)
			if a == 255 && surface_close_byte(r, rgb[0]) && surface_close_byte(g, rgb[1]) && surface_close_byte(b, rgb[2]) {
				n += 1
			}
		}
	}
	return n
}

surface_alpha_ok :: proc(a: int, alpha: f32) -> bool {
	want := int(math.round(255 * f64(alpha)))
	return a >= want - 1 && a <= want + 1
}

surface_window_chromeless :: proc() -> bool {
	w := test_live_window()
	if w == nil { return false }
	window := win.native_window(w)
	if window == nil { return false }
	chrome := window_chrome(w)
	return chrome != nil && intrinsics.objc_send(bool, chrome, "isHidden") &&
	       window->titleVisibility() == .Hidden && .Resizable in window->styleMask() &&
	       window->canBecomeKeyWindow() && window->isMovable() &&
	       window->contentView()->bounds().size == window->frame().size
}

surface_window_grab_ready :: proc() -> bool {
	w := test_live_window()
	if w == nil { return false }
	window := win.native_window(w)
	if window == nil { return false }
	content := window->contentView()
	bounds := content->bounds()
	x := bounds.size.width / 2
	y := 8.0
	point := content->convertPoint_toView({x, bounds.size.height - y}, nil)
	hit := content->superview()->hitTest(point)
	a := test_scope.attempt
	return rawptr(hit) == rawptr(win.native_view(w)) && h_first_mouse(w, &a.host, x, y)
}

surface_s2 :: proc(c: ^Surface_Ctx) {
	blur_clear := dsurf.straight(dsurf.decide(dsurf.State{}, .Blur, .Dashboard))
	solid_clear := dsurf.straight(dsurf.decide(dsurf.State{}, .Reduced, .Dashboard))
	// Production resident scene (init_resident) with generated data.
	sc: ds.Scene
	e := ds.init_resident(&sc, 960, 720, 1, context.allocator)
	surface_check(c, e == .None, "s2_scene_init")
	if e != .None {
		return
	}
	defer ds.destroy(&sc)
	e = ds.replace_source(&sc, c.a.source, context.temp_allocator)
	surface_check(c, e == .None, "s2_scene_source")
	// Both fixture agents must be visible. Their stable palette entries
	// are keyed by "A" and "B", independent of chart metric.
	surface_check(c, ds.select_range(&sc, .Days30) == .None, "s2_month")
	agent_a := [3]f32{0.91, 0.48, 0.62}
	agent_b := [3]f32{0.44, 0.78, 0.76}
	p: dp.Painter
	pe := dp.init(&p, .Capture, gp.Config{max_quads = MAX_QUADS, max_labels = MAX_LABELS}, context.allocator)
	surface_check(c, pe == .None, "s2_painter_init")
	if pe != .None {
		return
	}
	defer dp.destroy(&p)
	// No viewport decoration: first committed command is not a full-viewport fill.
	v := ds.view(&sc)
	full_fill := false
	for cmd in v.commands {
		if cmd.kind == .Decoration && cmd.rect.left == 0 && cmd.rect.top == 0 && cmd.rect.width == 960 && cmd.rect.height == 720 {
			full_fill = true
		}
	}
	surface_check(c, !full_fill && len(v.labels) > 0, "s2_no_full_fill")
	px, ce := dp.capture_with_clear(&p, &sc, blur_clear)
	fmt.printfln("SURFACE_EVIDENCE s2 capture_blur err=%v w=%d h=%d stride=%d fmt=%v", ce, px.width, px.height, px.stride, px.format)
	surface_check(c, ce == .None && surface_capture_ok(px, 960, 720), "s2_capture_blur")
	if ce == .None {
		defer gp.release(&px)
		// Uncovered margin gap: premultiplied bytes match round(255*RGB*alpha).
		gb, gg, gr, ga := surface_pixel(px, 2, 2)
		ok_gap := surface_close_byte(gr, blur_clear[0] * blur_clear[3]) && surface_close_byte(gg, blur_clear[1] * blur_clear[3]) && surface_close_byte(gb, blur_clear[2] * blur_clear[3])
		ok_a := ga - int(math.round(255 * f64(blur_clear[3]))) >= -1 && ga - int(math.round(255 * f64(blur_clear[3]))) <= 1
		surface_check(c, ok_gap && ok_a, "s2_gap_premul")
		fmt.printfln("SURFACE_EVIDENCE s2 gap_rgba=%d,%d,%d,%d", gr, gg, gb, ga)
		// Glass interiors and opaque foreground ink.
		tile_s,tile_count := surface_field(px,true)
		surface_check(c, tile_count > 1000, "s2_card_interior")
		surface_check(c, surface_count_color(px, {0.97, 0.97, 0.99}) > 50, "s2_text_ink")
		surface_check(c, surface_count_color(px, agent_a) > 50, "s2_agent_a_bars")
		surface_check(c, surface_count_color(px, agent_b) > 50, "s2_agent_b_bars")
		// Breakdown swatches are checked below in a taller capture
		// (s2_swatch_ink / s2_swatch_agent_a_region): at 720pt the second
		// provider row falls under the fold, and a global agent_b count
		// would be satisfied by the token chart alone.
		// Dual-backing composition of the ACTUAL captured gap bytes over
		// owned black/white vs the straight reference composite.
		gap_black := surface_composite(gb, gg, gr, ga, 0)
		gap_white := surface_composite(gb, gg, gr, ga, 255)
		surface_check(c, surface_close3(gap_black, surface_ref_composite(blur_clear, 0), 2), "s2_gap_composite_black")
		surface_check(c, surface_close3(gap_white, surface_ref_composite(blur_clear, 255), 2), "s2_gap_composite_white")
		surface_check(c, math.abs(gap_black[0] - gap_white[0]) > 10, "s2_blur_separates")
		fmt.printfln("SURFACE_EVIDENCE s2 gap_composites black=%v white=%v", gap_black, gap_white)
		// Captured samples for every ink/field class (coordinates and
		// both composites logged by surface_log_sample).
		text_s, text_ok := surface_log_sample("text", px, {0.97, 0.97, 0.99})
		muted_s, muted_ok := surface_log_sample("muted", px, {0.80, 0.82, 0.86})
		agent_a_s, agent_a_ok := surface_log_sample("agent_a_bar", px, agent_a)
		agent_b_s, agent_b_ok := surface_log_sample("agent_b_bar", px, agent_b)
		plot_s,plot_count := surface_field(px,false)
		btn_s, btn_ok := surface_log_sample("btn", px, {0.17, 0.18, 0.20})
		btnon_s, btnon_ok := surface_log_sample("btn_on", px, {0.14, 0.29, 0.25})
		tile_ok,plot_ok := tile_count > 1000,plot_count > 1000
		surface_log_composites("card",tile_s,tile_ok)
		surface_log_composites("plot",plot_s,plot_ok)
		fmt.printfln("SURFACE_EVIDENCE s2 card_alpha=%d plot_alpha=%d card_pixels=%d plot_pixels=%d",tile_s.a,plot_s.a,tile_count,plot_count)
		samples_ok := text_ok && muted_ok && agent_a_ok && agent_b_ok && plot_ok && btn_ok && btnon_ok && tile_ok
		// Opaque interiors are backing-invariant in the captured bytes.
		invariant := samples_ok
		all_samples := [6]Surface_Sample{text_s, muted_s, agent_a_s, agent_b_s, btn_s, btnon_s}
		for s in all_samples {
			ob := surface_composite(s.b, s.g, s.r, s.a, 0)
			ow := surface_composite(s.b, s.g, s.r, s.a, 255)
			invariant = invariant && s.a == 255 && ob == ow && ob == [3]int{s.r, s.g, s.b}
		}
		surface_check(c, invariant, "s2_opaque_invariant")
		raw := proc(s: Surface_Sample) -> [3]int {
			return {s.r, s.g, s.b}
		}
		// WCAG 2.1 contrast (exponent 2.4) from composited captured
		// samples: labels are on glass panels, not on the uncovered window margin.
		pb, pg, pr, pa := surface_pixel(px, 274, 38)
		panel_black := surface_composite(pb,pg,pr,pa,0)
		panel_white := surface_composite(pb,pg,pr,pa,255)
		surface_check(c, pa > ga && pa <= 185 && panel_black != panel_white, "s2_panel_transmits")
		text_c := min(surface_contrast_bytes(raw(text_s), panel_black),surface_contrast_bytes(raw(text_s),panel_white))
		muted_c := min(surface_contrast_bytes(raw(muted_s),panel_black),surface_contrast_bytes(raw(muted_s),panel_white))
		btn_text_c := surface_contrast_bytes(raw(text_s), raw(btn_s))
		sel_text_c := surface_contrast_bytes(raw(text_s), raw(btnon_s))
		fmt.printfln("SURFACE_EVIDENCE s2 contrast text=%.2f muted=%.2f btn_text=%.2f sel_text=%.2f", text_c, muted_c, btn_text_c, sel_text_c)
		surface_check(c, samples_ok && text_c >= 4.5 && muted_c >= 4.5 && btn_text_c >= 4.5 && sel_text_c >= 4.5, "s2_text_contrast")
		// Data ink vs the captured plot field, and captured swatch rows
		// (agent_a/agent_b) vs the captured dark card.
		agent_a_plot_c := surface_contrast_bytes(raw(agent_a_s), bright_field(plot_s))
		agent_b_plot_c := surface_contrast_bytes(raw(agent_b_s), bright_field(plot_s))
		agent_a_white_c := surface_contrast_bytes(raw(agent_a_s), bright_field(tile_s))
		agent_b_white_c := surface_contrast_bytes(raw(agent_b_s), bright_field(tile_s))
		fmt.printfln("SURFACE_EVIDENCE s2 data_contrast agent_a_plot=%.2f agent_b_plot=%.2f agent_a_white=%.2f agent_b_white=%.2f", agent_a_plot_c, agent_b_plot_c, agent_a_white_c, agent_b_white_c)
		surface_check(c, samples_ok && agent_a_plot_c >= 3.0 && agent_b_plot_c >= 3.0 && agent_a_white_c >= 3.0 && agent_b_white_c >= 3.0, "s2_data_contrast")
		// Every resident swatch (including the olive, which no row of
		// this two-provider fixture selects) clears 3:1 on the captured
		// dark card sample.
		swatch_min: f64 = 1e9
		bright_tile := bright_field(tile_s)
		for sw in ds.RESIDENT_SWATCHES {
			sc := surface_contrast({f64(sw[0]), f64(sw[1]), f64(sw[2])}, {f64(bright_tile[0]) / 255, f64(bright_tile[1]) / 255, f64(bright_tile[2]) / 255})
			swatch_min = min(swatch_min, sc)
		}
		fmt.printfln("SURFACE_EVIDENCE s2 swatch_min_contrast=%.2f", swatch_min)
		surface_check(c, tile_ok && swatch_min >= 3.0, "s2_swatch_contrast")
		// Labels-omitted comparison capture (same scene/clear): glyph
		// ink disappears, the uncovered gap is unchanged.
		pxn, cne := dp.capture_with_clear_no_labels(&p, &sc, blur_clear)
		surface_check(c, cne == .None && surface_capture_ok(pxn, 960, 720), "s2_capture_no_labels")
		if cne == .None {
			defer gp.release(&pxn)
			diff := 0
			for y in 0 ..< px.height {
				for x in 0 ..< px.width {
					b1, g1, r1, a1 := surface_pixel(px, x, y)
					b2, g2, r2, a2 := surface_pixel(pxn, x, y)
					if b1 != b2 || g1 != g2 || r1 != r2 || a1 != a2 {
						diff += 1
					}
				}
			}
			nb, ng, nr, na := surface_pixel(pxn, 2, 2)
			text_with := surface_count_color(px, {0.97, 0.97, 0.99})
			text_without := surface_count_color(pxn, {0.97, 0.97, 0.99})
			fmt.printfln("SURFACE_EVIDENCE s2 labels_diff=%d text_with=%d text_without=%d", diff, text_with, text_without)
			surface_check(c, diff > 100 && text_without < text_with && nb == gb && ng == gg && nr == gr && na == ga, "s2_labels_omitted_diff")
		}
	}
	// Solid fallback capture: gap is the opaque field, backing-independent.
	px2, ce2 := dp.capture_with_clear(&p, &sc, solid_clear)
	surface_check(c, ce2 == .None && surface_capture_ok(px2, 960, 720), "s2_capture_solid")
	if ce2 == .None {
		defer gp.release(&px2)
		sb, sg, sr, sa := surface_pixel(px2, 2, 2)
		surface_check(c, sa == 255 && surface_close_byte(sr, solid_clear[0]), "s2_solid_gap_opaque")
		// Captured solid gap composites are identical over both backings
		// and match the straight solid reference within two bytes.
		sob := surface_composite(sb, sg, sr, sa, 0)
		sow := surface_composite(sb, sg, sr, sa, 255)
		surface_check(c, sob == sow && surface_close3(sob, surface_ref_composite(solid_clear, 0), 2) && surface_close3(sow, surface_ref_composite(solid_clear, 255), 2), "s2_solid_independent")
		fmt.printfln("SURFACE_EVIDENCE s2 solid_gap_composites black=%v white=%v", sob, sow)
	}
	// Breakdown swatches: resize the same scene taller so every provider
	// row is inside the viewport, then count each swatch color only at or
	// below the breakdown heading row (layout-derived, scroll offset 0).
	wout, werr := ds.on_resize(&sc, 960, 1020, 1, 960, 1020)
	surface_check(c, werr == .None && wout.reject == .None, "s2_resize_tall")
	// Both fixture providers must be present in the breakdown. At the
	// default .Days7 range only the day-31 session falls inside the
	// window, so only its (agent_b) row renders and the agent_a row is
	// absent. Select .Days30 through the production pointer dispatch
	// on this same scene so every provider row is in the query.
	_, swd_err := ds.dispatch(&sc, dst.Event{kind = .Pointer, pk = .Down, target = dst.Target{.Range, 2, .Cost}})
	_, swu_err := ds.dispatch(&sc, dst.Event{kind = .Pointer, pk = .Up, target = dst.Target{.Range, 2, .Cost}})
	obs_sw := ds.observe(&sc)
	surface_check(c, swd_err == .None && swu_err == .None && obs_sw.state.range == .Days30 && obs_sw.providers >= 2, "s2_swatch_range30")
	pxw, cew := dp.capture_with_clear(&p, &sc, blur_clear)
	surface_check(c, cew == .None && surface_capture_ok(pxw, 960, 1020), "s2_capture_swatch")
	if cew == .None {
		defer gp.release(&pxw)
		obs_w := ds.observe(&sc)
		lay_w, lay_ok := dst.layout_compute(960, 1020, i64(obs_w.providers), true)
		agent_a_region := surface_count_color_region(pxw, agent_a, int(lay_w.break_top)) if lay_ok else 0
		agent_b_region := surface_count_color_region(pxw, agent_b, int(lay_w.break_top)) if lay_ok else 0
		fmt.printfln("SURFACE_EVIDENCE s2 swatch_region break_top=%d agent_a=%d agent_b=%d providers=%d", lay_w.break_top, agent_a_region, agent_b_region, obs_w.providers)
		surface_check(c, lay_ok && obs_w.providers >= 2 && agent_a_region > 20, "s2_swatch_agent_a_region")
		surface_check(c, lay_ok && agent_b_region > 20, "s2_swatch_ink")
	}
	// A painter binds to one scene. Exercise a real scale transition while
	// retaining that scene, its data and its renderer through both resizes.
	scale_out, scale_err := ds.on_resize(&sc, 960, 720, 2, 1920, 1440)
	scaled := scale_err == .None && scale_out.reject == .None
	surface_check(c, scaled, "s2_resize_2x")
	if scaled {
		px2x, ce2x := dp.capture_with_clear(&p, &sc, blur_clear)
		surface_check(c, ce2x == .None && surface_capture_ok(px2x, 1920, 1440), "s2_capture_blur_2x")
		if ce2x == .None {
			defer gp.release(&px2x)
			gb2, gg2, gr2v, ga2 := surface_pixel(px2x, 2, 2)
			ok2 := surface_close_byte(gr2v, blur_clear[0] * blur_clear[3]) && surface_close_byte(gg2, blur_clear[1] * blur_clear[3]) && surface_close_byte(gb2, blur_clear[2] * blur_clear[3]) && surface_alpha_ok(ga2, blur_clear[3])
			surface_check(c, ok2, "s2_gap_premul_2x")
			surface_check(c, surface_count_color(px2x, agent_a) > 50, "s2_agent_a_bars_2x")
			surface_check(c, surface_close3(surface_composite(gb2, gg2, gr2v, ga2, 255), surface_ref_composite(blur_clear, 255), 2), "s2_gap_composite_2x")
		}
	}
	// Before/after resize: production scene resized, then recaptured.
	rout, rerr := ds.on_resize(&sc, 800, 600, 1, 800, 600)
	surface_check(c, rerr == .None && rout.reject == .None, "s2_resize")
	pxr, cre := dp.capture_with_clear(&p, &sc, blur_clear)
	surface_check(c, cre == .None && surface_capture_ok(pxr, 800, 600), "s2_capture_resized")
	if cre == .None {
		defer gp.release(&pxr)
		rb, rg, rr, ra := surface_pixel(pxr, 2, 2)
		okr := surface_close_byte(rr, blur_clear[0] * blur_clear[3]) && surface_close_byte(rg, blur_clear[1] * blur_clear[3]) && surface_close_byte(rb, blur_clear[2] * blur_clear[3]) && surface_alpha_ok(ra, blur_clear[3])
		surface_check(c, okr && surface_close3(surface_composite(rb, rg, rr, ra, 0), surface_ref_composite(blur_clear, 0), 2) && surface_close3(surface_composite(rb, rg, rr, ra, 255), surface_ref_composite(blur_clear, 255), 2), "s2_gap_premul_resized")
		_,resized_tiles := surface_field(pxr,true)
		surface_check(c, resized_tiles > 500, "s2_card_interior_resized")
	}
	// Keyboard focus retains its outline. Hover highlights the day.
	// Releasing the click must restore the pre-gesture plot.
	{
		_, derr := ds.dispatch(&sc, dst.Event{kind = .Pointer, pk = .Down, target = dst.Target{.Range, 2, .Cost}})
		_, uerr := ds.dispatch(&sc, dst.Event{kind = .Pointer, pk = .Up, target = dst.Target{.Range, 2, .Cost}})
		_, key_err := ds.on_key(&sc, dst.KEY_RETURN, {}, false)
		obs_f := ds.observe(&sc)
		surface_check(c, key_err == .None && derr == .None && uerr == .None && obs_f.state.range == .Days30 && obs_f.state.focus == dst.Focus{.Range, 2}, "s2_ring_focus_state")
		pxf, cef := dp.capture_with_clear(&p, &sc, blur_clear)
		surface_check(c, cef == .None && surface_capture_ok(pxf, 800, 600), "s2_capture_focus")
		if cef == .None {
			defer gp.release(&pxf)
			focus_n := surface_count_color(pxf, {0.46, 0.91, 0.75})
			white_f := surface_count_color(pxf, {1, 1, 1})
			// Deactivate through the production adapter: focus clears, so
			// the unfocused capture must lose the focus ring and the
			// selected button's light inner stroke.
			_, aerr := ds.on_active(&sc, false)
			obs_u := ds.observe(&sc)
			surface_check(c, aerr == .None && obs_u.state.focus == dst.Focus{} && !obs_u.state.active, "s2_activate_clears_focus")
			pxu, ceu := dp.capture_with_clear(&p, &sc, blur_clear)
			surface_check(c, ceu == .None && surface_capture_ok(pxu, 800, 600), "s2_capture_unfocused")
			if ceu == .None {
				defer gp.release(&pxu)
				focus_u := surface_count_color(pxu, {0.46, 0.91, 0.75})
				white_u := surface_count_color(pxu, {1, 1, 1})
				fmt.printfln("SURFACE_EVIDENCE s2 focus_ring focused=%d unfocused=%d white focused=%d unfocused=%d", focus_n, focus_u, white_f, white_u)
				surface_check(c, focus_n > 10 && focus_u < focus_n, "s2_focus_ring")
				surface_check(c, white_f > white_u, "s2_focus_inner_stroke")
			}
			// Inner-stroke contrast: captured white stroke vs captured
			// selected-button field; outer ring vs unselected field.
			_, act_err := ds.on_active(&sc, true)
			_ = act_err
			tile_s2, white2_ok := surface_find_sample(pxf, {1, 1, 1})
			btnon2_s, btnon2_ok := surface_find_sample(pxf, {0.14, 0.29, 0.25})
			focus_s2, focus2_ok := surface_find_sample(pxf, {0.46, 0.91, 0.75})
			btn2_s, btn2_ok := surface_find_sample(pxf, {0.17, 0.18, 0.20})
			inner_c := surface_contrast_bytes({tile_s2.r, tile_s2.g, tile_s2.b}, {btnon2_s.r, btnon2_s.g, btnon2_s.b})
			outer_c := surface_contrast_bytes({focus_s2.r, focus_s2.g, focus_s2.b}, {btn2_s.r, btn2_s.g, btn2_s.b})
			fmt.printfln("SURFACE_EVIDENCE s2 focus_contrast inner=%.2f outer=%.2f", inner_c, outer_c)
			surface_check(c, white2_ok && btnon2_ok && inner_c >= 4.5, "s2_focus_inner_contrast")
			surface_check(c, focus2_ok && btn2_ok && outer_c >= 3.0, "s2_focus_outer_contrast")
		}
		// Hover then click on a nonzero day bar (30-day range after the
		// focused range click above).
		// At 800 pt the Overview stacks four cards. Scroll through
		// the production input path before picking the chart below it.
		_, scroll_err := ds.on_wheel(&sc, 400, 300, 0, -300, true)
		surface_check(c, scroll_err == .None && ds.observe(&sc).state.sy == 300, "s2_chart_scroll")
		day_x, day_y: f64
		day_idx: i64 = -1
		for i in i64(0) ..< dst.days_in_range(.Days30) {
			dx, dy, dok := ds.find_target_point(&sc, dst.Target{.Day, i, .Cost})
			if dok {
				day_idx, day_x, day_y = i, dx, dy
				break
			}
		}
		surface_check(c, day_idx >= 0, "s2_ring_day_point")
		if day_idx >= 0 {
			base := ds.observe(&sc)
			lay,valid := dst.layout_compute(800,600,i64(base.providers),true,base.state.subscriptions,base.state.order)
			before,be := dp.capture_with_clear(&p,&sc,blur_clear)
			if be == .None {defer gp.release(&before)
				plot := lay.plot[0]
				plot.y -= base.state.sy
				surface_check(c,valid && surface_capture_ok(before,800,600),"s2_plot_baseline")
				_,herr := ds.on_pointer(&sc,.Move,day_x,day_y)
				hover := ds.observe(&sc)
				surface_check(c,herr == .None && hover.state.hover.kind == .Day && hover.detail_day == day_idx,"s2_hover_state")
				pxh,ceh := dp.capture_with_clear(&p,&sc,blur_clear)
				surface_check(c,ceh == .None && surface_capture_ok(pxh,800,600),"s2_capture_hover")
				if ceh == .None {
					defer gp.release(&pxh)
					surface_check(c,!same_plot(before,pxh,plot),"s2_hover_highlight")
				}
				_,de := ds.on_pointer(&sc,.Down,day_x,day_y)
				held := ds.observe(&sc).state
				_,ue := ds.on_pointer(&sc,.Up,day_x,day_y)
				click := ds.observe(&sc).state
				surface_check(c,de == .None && ue == .None && held.chart.held && held.hover.kind == .None &&
					!click.chart.held && click.pin == -1 && click.sx == base.state.sx && click.focus == base.state.focus,"s2_click_released")
				pxc,cec := dp.capture_with_clear(&p,&sc,blur_clear)
				surface_check(c,cec == .None && surface_capture_ok(pxc,800,600),"s2_capture_click")
				if cec == .None {
					defer gp.release(&pxc)
					surface_check(c,same_plot(before,pxc,plot),"s2_click_unchanged")
				}
			} else {surface_check(c,false,"s2_plot_baseline")}
		}
	}
	// Render the same settings panel and controls as the resident window.
	settings := Attempt{settings_win_ready = true, panel = surface_panel(true, .Budget)}
	ui.window_init(&settings.settings_win, context.allocator)
	defer ui.window_close(&settings.settings_win)
	surface_check(c, commit_settings_scene(&settings, 960, 720), "s2_settings_commit")
	settings_ink := [3]f32{0.97, 0.97, 0.99}
	sp: gp.Painter
	se := gp.init(&sp, gp.Config{max_quads = MAX_QUADS, max_labels = PANEL_MAX_LABELS}, context.allocator)
	surface_check(c, se == .None, "s2_settings_painter")
	if se == .None {
		defer gp.destroy(&sp)
		labels, n := settings_labels(&settings.panel, 960, 720, &settings.panel_label_text)
		set_clear := dsurf.straight(dsurf.decide(dsurf.State{}, .Blur, .Settings))
		spx, sce := gp.capture(&sp, gp.Scene{scene = &settings.settings_win, generation = 1, width = 960, height = 720, scale = 1, clear = set_clear, labels = labels[:n]})
		surface_check(c, sce == .None && surface_capture_ok(spx, 960, 720), "s2_capture_settings")
		if sce == .None {
			defer gp.release(&spx)
			gb, gg, gr, ga := surface_pixel(spx, 2, 2)
			ok_gap := surface_close_byte(gr, set_clear[0] * set_clear[3]) && surface_close_byte(gg, set_clear[1] * set_clear[3]) && surface_close_byte(gb, set_clear[2] * set_clear[3])
			expected_a := int(math.round(255 * f64(set_clear[3])))
			surface_check(c, ok_gap && ga >= expected_a - 1 && ga <= expected_a + 1, "s2_settings_gap")
			surface_check(c, surface_count_color(spx, settings_ink) > 20, "s2_settings_ink")
			fmt.printfln("SURFACE_EVIDENCE s2 settings_gap_rgba=%d,%d,%d,%d", gr, gg, gb, ga)
			// The outer gap remains transparent over both backings.
			sgb := surface_composite(gb, gg, gr, ga, 0)
			sgw := surface_composite(gb, gg, gr, ga, 255)
			surface_check(c, surface_close3(sgb, surface_ref_composite(set_clear, 0), 2) && surface_close3(sgw, surface_ref_composite(set_clear, 255), 2), "s2_settings_gap_composite")
			surface_check(c, math.abs(sgb[0] - sgw[0]) > 5, "s2_settings_gap_separates")
			// Sample the glass next to the title. The outer gap is not the
			// background behind the glyphs.
			title := settings_title_bounds(960,720)
			sb, sg, sr, sa := surface_pixel(spx, int(title.left+title.width/2), int(title.top+title.height/2))
			surface_check(c, surface_alpha_ok(sa, 0.48 + 0.52 * set_clear[3]), "s2_settings_glass")
			label_s, label_ok := surface_log_sample("settings_label", spx, settings_ink)
			set_c := min(
				surface_contrast_bytes(surface_composite(label_s.b, label_s.g, label_s.r, label_s.a, 0), surface_composite(sb, sg, sr, sa, 0)),
				surface_contrast_bytes(surface_composite(label_s.b, label_s.g, label_s.r, label_s.a, 255), surface_composite(sb, sg, sr, sa, 255)),
			)
			fmt.printfln("SURFACE_EVIDENCE s2 settings_contrast=%.2f", set_c)
			surface_check(c, label_ok && set_c >= 4.5, "s2_settings_contrast")
		}
		// Solid-fallback settings capture: the Reduced latch submits the
		// opaque settings clear, backing-independent at alpha 1.
		solid_set := dsurf.straight(dsurf.decide(dsurf.State{}, .Reduced, .Settings))
		spx2, sce2 := gp.capture(&sp, gp.Scene{scene = &settings.settings_win, generation = 2, width = 960, height = 720, scale = 1, clear = solid_set, labels = labels[:n]})
		surface_check(c, sce2 == .None && surface_capture_ok(spx2, 960, 720), "s2_capture_settings_solid")
		if sce2 == .None {
			defer gp.release(&spx2)
			fb, fg, fr, fa := surface_pixel(spx2, 2, 2)
			fob := surface_composite(fb, fg, fr, fa, 0)
			fow := surface_composite(fb, fg, fr, fa, 255)
			surface_check(c, fa == 255 && fob == fow && surface_close3(fob, surface_ref_composite(solid_set, 0), 2), "s2_settings_solid_fallback")
			fmt.printfln("SURFACE_EVIDENCE s2 settings_solid_gap_rgba=%d,%d,%d,%d", fr, fg, fb, fa)
		}
		// 2x settings capture on the same painter/scene: pixel dimensions
		// double, gap premultiply and alpha follow the straight clear.
		surface_check(c, commit_settings_scene(&settings, 960, 720, 2), "s2_settings_commit_2x")
		spx3, sce3 := gp.capture(&sp, gp.Scene{scene = &settings.settings_win, generation = 3, width = 960, height = 720, scale = 2, clear = set_clear, labels = labels[:n]})
		surface_check(c, sce3 == .None && surface_capture_ok(spx3, 1920, 1440), "s2_capture_settings_2x")
		if sce3 == .None {
			defer gp.release(&spx3)
			hb, hg, hr, ha := surface_pixel(spx3, 2, 2)
			hok := surface_close_byte(hr, set_clear[0] * set_clear[3]) && surface_close_byte(hg, set_clear[1] * set_clear[3]) && surface_close_byte(hb, set_clear[2] * set_clear[3]) && surface_alpha_ok(ha, set_clear[3])
			surface_check(c, hok, "s2_settings_gap_2x")
			surface_check(c, surface_count_color(spx3, settings_ink) > 20, "s2_settings_ink_2x")
			surface_check(c, surface_close3(surface_composite(hb, hg, hr, ha, 255), surface_ref_composite(set_clear, 255), 2), "s2_settings_gap_composite_2x")
		}
	}
}

// ---- S3: live driver --------------------------------------------------------

surface_quit :: proc(c: ^Surface_Ctx) -> Input {
	c.quit_sent = true
	return Input{command = .Quit}
}

surface_settled_newer :: proc(c: ^Surface_Ctx, v: View) -> bool {
	return frame_done(v) && v.draw_sequence > c.base_seq
}

surface_next :: proc(v: View, user: rawptr) -> Input {
	c := (^Surface_Ctx)(user)
	c.turns += 1
	if c.quit_sent {
		return {}
	}
	if surface_elapsed(c) > SURFACE_DEADLINE {
		surface_check(c, false, "deadline")
		return surface_quit(c)
	}
	// Panel keys drained by production arrive on the View.
	for i in 0 ..< int(v.panel_key_count) {
		if v.panel_keys[i].kind == .Tab {
			c.panel_tab = true
		}
		if v.panel_keys[i].kind == .Escape {
			c.panel_esc = true
		}
	}
	out: Input
	if c.stage >= 3 && c.stage <= 5 {
		out.panel_present = true
		out.panel = surface_panel(c.stage == 3, c.panel_focus)
	}
	switch c.stage {
	case 0:
		if v.phase == .Idle && v.attempt == 0 {
			c.idle_turns += 1
			if c.idle_turns >= 3 {
				fmt.println("SURFACE_EVIDENCE injected command=Open")
				c.stage = 1
				out.command = .Open
				out.attempt = 0
			}
		}
	case 1:
		if v.phase == .Live && v.attempt == 1 && frame_done(v) {
			switch c.sub {
			case 0:
				app, aok := test_live_appearance()
				sample := decode_surface(app)
				surface_check(c, surface_window_chromeless(), "s3_live_chromeless")
				surface_check(c, surface_window_grab_ready(), "s3_grab_ready")
				surface_check(c, aok && app.valid && !app.transparent_titlebar && sample == .Blur, "s3_live_blur")
				if sample == .Blur {
					c.saw_blur = true
				}
				fmt.printfln("SURFACE_EVIDENCE s3 live sample=%v titlebar=%v", sample, app.transparent_titlebar)
				clear, seq, count, cok := test_last_clear()
				want := dsurf.straight(dsurf.decide(dsurf.State{}, .Blur, .Dashboard))
				surface_check(c, cok && count > 0 && clear == want, "s3_live_clear")
				fmt.printfln("SURFACE_EVIDENCE s3 clear=%v seq=%d count=%d", clear, seq, count)
				tokens, present, tok_ok := test_scene_total()
				surface_check(c, tok_ok && present && tokens == fixture_tokens_raw(c), "s3_scene_total")
				labels, commands, sok := test_scene_stats()
				surface_check(c, sok && labels > 0 && commands > 0, "s3_scene_output")
				fmt.printfln("SURFACE_EVIDENCE s3 labels=%d commands=%d tokens=%d", labels, commands, tokens)
				if obs, ook := test_scene_observe(); ook {
					w := test_live_window()
					surface_check(c, w != nil && win.request_focus(w) && w == test_live_window(), "s3_refocus_live")
					surface_check(c, obs.state.range == .Days7, "s3_range_default")
					c.range_before = obs.state.range
					c.focus_before = obs.state.focus
					c.vp_w_before = obs.state.vp.w
					c.pin_before = obs.state.pin
				}
				// Production pick resolution on the live scene: a range
				// control, a nonzero day bar, and the uncovered gap.
				rx, ry, rp_ok := test_scene_target_point(dst.Target{.Range, 1, .Cost})
				pr, pe, pk := test_scene_pick(rx, ry)
				surface_check(c, rp_ok && pk && pe == .None && pr.kind == .Target && pr.target == dst.Target{.Range, 1, .Cost}, "s3_pick_range")
				day_pick_ok := false
				for i in i64(0) ..< dst.days_in_range(c.range_before) {
					dx, dy, dok := test_scene_target_point(dst.Target{.Day, i, .Cost})
					if !dok {
						continue
					}
					dr, de, dpk := test_scene_pick(dx, dy)
					day_pick_ok = dpk && de == .None && dr.kind == .Target && dr.target == dst.Target{.Day, i, .Cost}
					break
				}
				surface_check(c, day_pick_ok, "s3_pick_day")
				gr, ge, gk := test_scene_pick(3, 3)
				surface_check(c, gk && ge == .None && gr.kind != .Target, "s3_pick_gap")
				c.base_seq = v.draw_sequence
				c.sub = 1
			case 1:
				// Synthetic mouse on another range button (.Days30, index
				// 2) through the live view: the selection must transition.
				// The click is armed below on the first sub-1 turn, after
				// this switch runs, so assert only once it was sent.
				if c.range_clicked && surface_settled_newer(c, v) {
					if obs, ook := test_scene_observe(); ook {
						surface_check(c, obs.state.range == .Days30, "s3_mouse_range")
						c.range_before = obs.state.range
						c.focus_before = obs.state.focus
					}
					c.base_seq = v.draw_sequence
					c.sub = 2
				}
			case 2:
				// Gap miss at the uncovered margin: no selection change.
				// A miss may produce no redraw at all, so synchronization
				// is a bounded number of live pumps, not a newer draw:
				// the synthetic events are delivered during those pumps,
				// then the range is observed unchanged.
				if !c.gap_clicked {
					if frame_done(v) {
						w := test_live_window()
						surface_check(c, w != nil && win.send_synthetic_mouse(w, .Down, 3, 3) && win.send_synthetic_mouse(w, .Up, 3, 3), "s3_gap_click")
						c.gap_clicked = true
						c.gap_turns = 0
					}
				} else {
					c.gap_turns += 1
					if c.gap_turns >= 10 {
						if obs, ook := test_scene_observe(); ook {
							surface_check(c, obs.state.range == c.range_before, "s3_gap_miss")
						}
						// Typed Tab through the installed key hook moves focus.
						surface_check(c, test_send_key(48, false), "s3_tab_send")
						c.base_seq = v.draw_sequence
						c.sub = 4
					}
				}
			case 4:
				if surface_settled_newer(c, v) {
					if obs, ook := test_scene_observe(); ook {
						surface_check(c, obs.state.focus != c.focus_before, "s3_tab_focus")
						c.focus_before = obs.state.focus
					}
					// Second Tab moves focus Range -> Provider; arrow keys
					// are ignored unless Day focus is active.
					surface_check(c, test_send_key(48, false), "s3_nav_send")
					c.base_seq = v.draw_sequence
					c.sub = 5
				}
			case 5:
				if surface_settled_newer(c, v) {
					if obs, ook := test_scene_observe(); ook {
						surface_check(c, obs.state.focus != c.focus_before, "s3_nav_focus")
						c.focus_before = obs.state.focus
					}
					// Installed focus hook: deactivating the window
					// clears keyboard focus through production h_focus.
					surface_check(c, test_send_focus(false), "s3_focus_send")
					c.base_seq = v.draw_sequence
					c.sub = 9
				}
			case 9:
				if surface_settled_newer(c, v) {
					if obs, ook := test_scene_observe(); ook {
						surface_check(c, !obs.state.active && obs.state.focus == dst.Focus{}, "s3_focus_inactive")
						c.focus_before = obs.state.focus
					}
					surface_check(c, test_send_focus(true), "s3_focus_restore_send")
					c.base_seq = v.draw_sequence
					c.sub = 10
				}
			case 10:
				if surface_settled_newer(c, v) {
					if obs, ook := test_scene_observe(); ook {
						surface_check(c, obs.state.active, "s3_focus_active")
					}
					// Reactivation alone leaves focus empty (ds.on_active
					// does not restore it); re-establish a non-empty
					// keyboard focus via Tab before resizing, otherwise
					// s3_resize_focus_kept would compare empty == empty.
					surface_check(c, test_send_key(48, false), "s3_resize_refocus_send")
					c.base_seq = v.draw_sequence
					c.sub = 11
				}
			case 11:
				if surface_settled_newer(c, v) {
					if obs, ook := test_scene_observe(); ook {
						surface_check(c, obs.state.focus.kind != .None && obs.state.focus != dst.Focus{}, "s3_resize_focus_established")
						c.focus_before = obs.state.focus
					}
					// Resize the live window by a known amount.
					w := test_live_window()
					surface_check(c, w != nil && win.resize_content_by(w, 80, 60), "s3_resize_send")
					c.base_seq = v.draw_sequence
					c.sub = 6
				}
			case 6:
				if obs, ook := test_scene_observe(); ook && obs.state.vp.w == c.vp_w_before + 80 {
					if frame_done(v) && v.draw_sequence > c.base_seq {
						surface_check(c, c.focus_before.kind != .None && obs.state.focus == c.focus_before, "s3_resize_focus_kept")
						surface_check(c, surface_window_chromeless(), "s3_resize_kept_chromeless")
						surface_check(c, obs.state.range == .Days30, "s3_resize_range_kept")
						c.vp_w_before = obs.state.vp.w
						c.pin_before = obs.state.pin
						c.sub = 7
					}
				}
			case 7:
				// Click a nonzero chart bar at the resized geometry and
				// verify the click leaves no pin on a settled view. Capture and
				// release need not repaint, so no newer draw is awaited. The bar
				// scan spans the live selection (Days30 after the range
				// click), not a hardcoded week.
				if !c.day_clicked {
					chosen: i64 = -1
					cx, cy: f64
					day_n: i64 = 7
					if obs7, ook7 := test_scene_observe(); ook7 {
						day_n = dst.days_in_range(obs7.state.range)
					}
					for i in i64(0) ..< day_n {
						if i == c.pin_before {
							continue
						}
						dx, dy, dok := test_scene_target_point(dst.Target{.Day, i, .Cost})
						if dok {
							chosen = i
							cx, cy = dx, dy
							break
						}
					}
					surface_check(c, chosen >= 0, "s3_day_point")
					if chosen >= 0 {
						dr, de, dpk := test_scene_pick(cx, cy)
						surface_check(c, dpk && de == .None && dr.kind == .Target && dr.target == dst.Target{.Day, chosen, .Cost}, "s3_pick_day_resized")
						w := test_live_window()
						before, before_ok := test_scene_observe()
						c.click_expected = before.state
						c.click_expected.hover, c.click_expected.press = {}, {}
						// Synthetic mouse events reach the pointer hook before
						// the send returns, so capture is observable in between.
						down := w != nil && win.send_synthetic_mouse(w, .Down, cx, cy)
						held, held_ok := test_scene_observe()
						up := down && win.send_synthetic_mouse(w, .Up, cx, cy)
						held_scene := held.state
						held_scene.chart = {}
						surface_check(c, before_ok && !before.state.chart.held && down && held_ok &&
							held.state.chart.held && held_scene == c.click_expected, "s3_day_held")
						surface_check(c, down && up, "s3_day_click")
						c.day_index = chosen
						fmt.printfln("SURFACE_EVIDENCE s3 day_click index=%d pin_before=%d x=%v y=%v", chosen, c.pin_before, cx, cy)
					}
					c.day_clicked = true
				} else if frame_done(v) {
					obs, ook := test_scene_observe()
					surface_check(c, ook && obs.state.pin == c.pin_before && !obs.state.chart.held && obs.state.hover.kind == .None, "s3_click_released")
					surface_check(c, ook && obs.state == c.click_expected, "s3_day_click_unchanged")
					x, y, found := test_scene_target_point(dst.Target{.Day, c.day_index, .Cost})
					// A click must release the plot and pass vertical wheel input to the page.
					step: i64 = 1 if obs.state.sy < obs.max_sy else -1
					if found {test_chart_scroll(x, y, -f64(step))}
					moved, ok := test_scene_observe()
					surface_check(c, ook && found && ok && moved.state.sy == obs.state.sy+step &&
						moved.state.sx == obs.state.sx && !moved.state.chart.held &&
						moved.state.pin == c.pin_before, "s3_click_wheel")
					if found {test_chart_scroll(x, y, f64(step))}
					back, restored := test_scene_observe()
					surface_check(c, ook && restored && back.state.sy == obs.state.sy &&
						back.state.sx == obs.state.sx, "s3_click_wheel_restore")
					c.stage = 2
					c.sub = 0
				}
			}
		}
	case 2:
		// Recompute the range pick at the new size, then present settings.
		if v.phase == .Live && frame_done(v) {
			w := test_live_window()
			x, y, pok := test_scene_target_point(dst.Target{.Range, 2, .Cost})
			surface_check(c, pok && w != nil, "s3_repick_point")
			pr2, pe2, pk2 := test_scene_pick(x, y)
			surface_check(c, pk2 && pe2 == .None && pr2.kind == .Target && pr2.target == dst.Target{.Range, 2, .Cost}, "s3_repick_pick")
			fmt.printfln("SURFACE_EVIDENCE s3 repick x=%v y=%v", x, y)
			c.stage = 3
			c.sub = 0
			c.base_seq = v.draw_sequence
			out.panel_present = true
			out.panel = surface_panel(true, c.panel_focus)
		}
	case 3:
		switch c.sub {
		case 0:
			if count, last, ok := test_settings_clears(); ok && count > 0 && frame_done(v) {
				want := dsurf.straight(dsurf.decide(dsurf.State{}, .Blur, .Settings))
				// A Reduced latch would submit the solid settings clear; the
				// observed sample decides which exact value is required.
				app, aok := test_live_appearance()
				if aok && decode_surface(app) == .Blur {
					surface_check(c, last == want, "s3_settings_clear_blur")
				} else {
					want_solid := dsurf.straight(dsurf.decide(dsurf.State{}, .Reduced, .Settings))
					surface_check(c, last == want_solid, "s3_settings_clear_solid")
				}
				c.saw_settings = true
				fmt.printfln("SURFACE_EVIDENCE s3 settings count=%d clear=%v", count, last)
				c.base_seq = v.draw_sequence
				c.sub = 1
			}
		case 1:
			// Dashboard input isolation while the panel is active.
			w := test_live_window()
			x, y, pok := test_scene_target_point(dst.Target{.Range, 0, .Cost})
			surface_check(c, pok && w != nil && win.send_synthetic_mouse(w, .Down, x, y) && win.send_synthetic_mouse(w, .Up, x, y), "s3_settings_isolation_click")
			c.iso_turns = 0
			c.sub = 2
		case 2:
			// Wait a bounded number of live pumps for delivery of the
			// isolation click before asserting the range is unchanged.
			c.iso_turns += 1
			if c.iso_turns >= 8 {
				if obs, ook := test_scene_observe(); ook {
					surface_check(c, obs.state.range == .Days30, "s3_settings_isolation")
				}
				surface_check(c, test_send_key(48, false), "s3_settings_tab_send")
				c.base_seq = v.draw_sequence
				c.sub = 3
			}
		case 3:
			if c.panel_tab && frame_done(v) && v.draw_sequence > c.base_seq {
				surface_check(c, true, "s3_settings_tab_drained")
				// Snapshot the settings-clear count only after the Tab
				// redraw settled, so an in-flight redraw cannot satisfy
				// the focus-change wait below. Feed the resulting panel
				// focus forward: the next turns submit
				// Settings_Panel{focus = .Interval} through Input.panel.
				if count, _, ok := test_settings_clears(); ok {
					c.settings_base_clears = count
				}
				c.panel_focus = .Interval
				c.sub = 8
			}
		case 8:
			if frame_done(v) {
				if count, _, ok := test_settings_clears(); ok && count > c.settings_base_clears {
					surface_check(c, true, "s3_settings_focus_redraw")
					fmt.printfln("SURFACE_EVIDENCE s3 settings_focus=Interval clears=%d", count)
					surface_check(c, test_send_key(53, false), "s3_settings_esc_send")
					c.sub = 4
				}
			}
		case 4:
			if c.panel_esc {
				surface_check(c, true, "s3_settings_esc_drained")
				c.panel_focus = .Budget
				c.stage = 4
				c.sub = 0
				// Fresh baselines at the moment the panel is dropped:
				// stage 4 must observe a dashboard redraw newer than
				// every settings draw, not the stale stage-3 sequence.
				c.base_seq = v.draw_sequence
				_, _, clears_base, _ := test_last_clear()
				c.base_clears = clears_base
				out.panel = surface_panel(false, c.panel_focus)
			}
		}
	case 4:
		// Panel inactive: dashboard redraws with the restored selection.
		if frame_done(v) && v.draw_sequence > c.base_seq {
			_, _, clears_now4, cok4 := test_last_clear()
			surface_check(c, cok4 && clears_now4 > c.base_clears, "s3_settings_return_redraw")
			if obs, ook := test_scene_observe(); ook {
				surface_check(c, obs.state.range == .Days30, "s3_settings_return_range")
			}
			// The restored dashboard submits the dashboard clear again
			// (blur, or the solid latch if the live sample downgraded).
			{
				app4, aok4 := test_live_appearance()
				clear4, _, _, cok4b := test_last_clear()
				if aok4 && decode_surface(app4) == .Blur {
					want4 := dsurf.straight(dsurf.decide(dsurf.State{}, .Blur, .Dashboard))
					surface_check(c, cok4b && clear4 == want4, "s3_settings_return_clear")
				} else {
					want_solid4 := dsurf.straight(dsurf.decide(dsurf.State{}, .Reduced, .Dashboard))
					surface_check(c, cok4b && clear4 == want_solid4, "s3_settings_return_clear")
				}
			}
			// Restored dashboard hits after the settings return.
			rx4, ry4, rp4 := test_scene_target_point(dst.Target{.Range, 1, .Cost})
			pr4, pe4, pk4 := test_scene_pick(rx4, ry4)
			surface_check(c, rp4 && pk4 && pe4 == .None && pr4.kind == .Target && pr4.target == dst.Target{.Range, 1, .Cost}, "s3_settings_return_pick_range")
			dx4, dy4, dp4 := test_scene_target_point(dst.Target{.Day, c.day_index, .Cost})
			pd4, ped4, pkd4 := test_scene_pick(dx4, dy4)
			surface_check(c, dp4 && pkd4 && ped4 == .None && pd4.kind == .Target && pd4.target == dst.Target{.Day, c.day_index, .Cost}, "s3_settings_return_pick_day")
			c.base_seq = v.draw_sequence
			c.base_submitted = v.gpu.submitted
			_, _, clears_now, _ := test_last_clear()
			c.base_clears = clears_now
			c.idle_turns = 0
			c.stage = 5
			c.sub = 0
		}
	case 5:
		// Zero idle redraws: settled draw sequence, clear count and GPU
		// submitted count frozen over six unchanged live pumps.
		_, _, clears_now, _ := test_last_clear()
		if v.draw_sequence == c.base_seq && clears_now == c.base_clears && v.gpu.submitted == c.base_submitted {
			c.idle_turns += 1
			if c.idle_turns >= 6 {
				surface_check(c, v.gpu.submitted == c.base_submitted, "s3_idle_submitted_frozen")
				surface_check(c, true, "s3_idle_frozen")
				fmt.printfln("SURFACE_EVIDENCE s3 idle submitted=%d seq=%d clears=%d", v.gpu.submitted, v.draw_sequence, clears_now)
				surface_check(c, test_send_key(13, false, {.Command}), "s3_command_w")
				c.stage = 6
				c.idle_turns = 0
			}
		} else {
			c.idle_turns = 0
			c.base_seq = v.draw_sequence
			c.base_clears = clears_now
			c.base_submitted = v.gpu.submitted
		}
		out.panel_present = true
		out.panel = surface_panel(false, c.panel_focus)
	case 6:
		if v.phase == .Idle && v.attempt == 1 && c.ended_seen >= 1 {
			c.idle_turns += 1
			if c.idle_turns >= 6 {
				surface_check(c, v.draw_sequence == 0, "s3_closed_idle")
				fmt.println("SURFACE_EVIDENCE injected command=Open reopen")
				c.stage = 7
				c.sub = 0
				out.command = .Open
				out.attempt = 1
				out.panel_present = false
			}
		}
	case 7:
		if v.phase == .Live && v.attempt == 2 && frame_done(v) && !c.quit_sent {
			app, aok := test_live_appearance()
			surface_check(c, surface_window_chromeless(), "s3_reopen_chromeless")
			surface_check(c, aok && decode_surface(app) == .Blur, "s3_reopen_blur")
			clear, _, count, cok := test_last_clear()
			want := dsurf.straight(dsurf.decide(dsurf.State{}, .Blur, .Dashboard))
			surface_check(c, cok && count > 0 && clear == want, "s3_reopen_clear")
			tokens, present, tok_ok := test_scene_total()
			surface_check(c, tok_ok && present && tokens == fixture_tokens_raw(c), "s3_reopen_total")
			c.stage = 8
			return surface_quit(c)
		}
	}
	// Arm the range click once on the first settled live frame. Index 2
	// (.Days30) is another range: the default selection is .Days7.
	if c.stage == 1 && c.sub == 1 && !c.range_clicked && v.phase == .Live && v.attempt == 1 {
		x, y, pok := test_scene_target_point(dst.Target{.Range, 2, .Cost})
		if pok {
			w := test_live_window()
			if w != nil && win.send_synthetic_mouse(w, .Down, x, y) && win.send_synthetic_mouse(w, .Up, x, y) {
				c.range_clicked = true
				c.base_seq = v.draw_sequence
			} else {
				surface_check(c, false, "s3_mouse_send")
				c.range_clicked = true
			}
		} else {
			surface_check(c, false, "s3_mouse_point")
			c.range_clicked = true
		}
	}
	return out
}

fixture_tokens_raw :: proc(c: ^Surface_Ctx) -> u64 {
	// Snapshot A sessions are borrowed from the fixture behind c.a.
	return fixture_tokens_of(c.a)
}

fixture_tokens_of :: proc(s: Snapshot) -> u64 {
	total: u64
	for r in s.source.sessions {
		total += r.input_tokens + r.output_tokens + r.cache_creation_tokens + r.cache_read_tokens
	}
	return total
}

@(test)
dashboard_surface_live :: proc(t: ^testing.T) {
	fa := fixture_make(1)
	defer fixture_destroy(&fa)
	c := Surface_Ctx{start = time.tick_now(), a = snapshot_for(fa, 1, 25)}
	surface_s1(&c)
	surface_s2(&c)
	cfg := Config{
		instance  = 1,
		initial   = &c.a,
		next      = surface_next,
		action    = action_sink,
		observe   = surface_observe,
		user      = &c,
		allocator = context.allocator,
	}
	rep := run(cfg)
	fmt.printfln(
		"SURFACE_EVIDENCE result severity=%v first=%v/%v terminal=%v opens=%d ended=%d releases=%d cleanup=%v serial=%d released=%d bad=%d stage=%d",
		rep.severity, rep.first_error.code, rep.first_error.stage, rep.first_terminal.code, rep.opens, rep.ended, rep.releases, rep.cleanup_complete, rep.serial, rep.released, c.bad, c.stage,
	)
	ok := c.bad == 0 && c.stage == 8 && c.saw_blur && c.saw_settings &&
		rep.severity == .Clean &&
		rep.cleanup_complete && rep.opens == 2 && rep.ended == 2 &&
		rep.serial == rep.released && rep.attaches == 1 && rep.detach_attempts == 1 &&
		c.ended_blur[1] && c.ended_blur[2] && c.ended_gpu_ok[1] && c.ended_gpu_ok[2] &&
		c.ended_counts[1] && c.ended_counts[2] &&
		c.ended_close_match[1] && c.ended_close_match[2]
	testing.expect(t, ok, "dashboard_surface_live aggregate")
	if ok {
		fmt.println("GAUGE_SURFACE_OK")
	}
}
