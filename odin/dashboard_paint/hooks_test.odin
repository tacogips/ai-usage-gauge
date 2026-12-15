#+test
#+build darwin
package dashboard_paint

// Injected-failure recovery through every Gekko acquisition and effect site. The body runs only
// when both -define:DASHBOARD_PAINT_TEST_HOOKS=true and -define:SCENE_PAINT_TEST_HOOKS=true are
// set; otherwise the test is a no-op and prints no marker, so check.py can tell a real hooks run
// (marker present, all nine sites consumed) from a vacuous one.

import "core:fmt"
import "core:testing"
import scene "../dashboard_scene"
import gp "../../vendor/gekko/scene_paint"

// The marker check.py requires in hooks builds. Defined outside the `when` so the import is
// used (and -vet is satisfied) with the hooks off as well.
hooks_marker :: proc(sites, cold, warm, consumed: int) {
	fmt.printfln("dashboard_paint hooks sites=%d cold=%d warm=%d consumed=%d", sites, cold, warm, consumed)
}

// Independent reference: a fresh painter, the same committed scene.
reference_pixels :: proc(t: ^testing.T, s: ^scene.Scene) -> (px: gp.Pixels, ok: bool) {
	p: Painter
	if !new_capture_painter(t, &p) {return {}, false}
	defer destroy(&p)
	out, err := capture(&p, s)
	if !testing.expect_value(t, err, gp.Error.None) {return {}, false}
	return out, true
}

@(test)
test_hooks_every_gekko_site_rolls_back_and_recovers :: proc(t: ^testing.T) {
	when DASHBOARD_PAINT_TEST_HOOKS && GEKKO_HOOKS {
		gp.hooks_reset()
		s: scene.Scene
		fx, ok := make_scene(t, &s, 320, 240, 1, .Japanese)
		if !ok {return}
		defer fixture_destroy(&fx)
		defer scene.destroy(&s)
		small_ref, sok := reference_pixels(t, &s)
		if !sok {return}
		defer gp.release(&small_ref)
		_, rerr := scene.on_resize(&s, 640, 400, 2, 1280, 800)
		testing.expect_value(t, rerr, scene.Error.None)
		big_ref, bok := reference_pixels(t, &s)
		if !bok {return}
		defer gp.release(&big_ref)
		_, rerr = scene.on_resize(&s, 320, 240, 1, 320, 240)
		testing.expect_value(t, rerr, scene.Error.None)

		balanced :: proc(t: ^testing.T, what: string) {
			c := gp.hooks_counts()
			testing.expectf(t, c[.Pipeline_New] == c[.Pipeline_Free], "%s: pipelines %d/%d", what, c[.Pipeline_New], c[.Pipeline_Free])
			testing.expectf(t, c[.Renderer_New] == c[.Renderer_Free], "%s: renderers %d/%d", what, c[.Renderer_New], c[.Renderer_Free])
			testing.expectf(t, c[.Target_New] == c[.Target_Free], "%s: targets %d/%d", what, c[.Target_New], c[.Target_Free])
			testing.expectf(t, c[.Buffer_New] == c[.Buffer_Free], "%s: buffers %d/%d", what, c[.Buffer_New], c[.Buffer_Free])
			testing.expectf(t, c[.Sprite_New] == c[.Sprite_Free], "%s: sprites %d/%d", what, c[.Sprite_New], c[.Sprite_Free])
			testing.expectf(t, c[.Retain] == c[.Release], "%s: retain/release %d/%d", what, c[.Retain], c[.Release])
			testing.expectf(t, c[.Scratch] == 0, "%s: %d forbidden scratch allocations", what, c[.Scratch])
		}

		consumed, cold_sites, warm_sites := 0, 0, 0

		// Cold: every site fails the first capture of a fresh painter.
		all := [?]gp.Site{.Renderer, .Pipeline, .Upload, .Target, .Buffer, .Command, .Encode, .Blit, .Completion}
		for site in all {
			p: Painter
			if !new_capture_painter(t, &p) {return}
			gp.hooks_arm(site)
			px, err := capture(&p, &s)
			want := gp.Error.GPU if site == .Completion else gp.Error.Metal
			testing.expectf(t, err == want, "cold %v: got %v want %v", site, err, want)
			testing.expectf(t, px.data == nil && px.width == 0, "cold %v: stale output", site)
			if gp.hooks_armed() == .None {consumed += 1} else {testing.expectf(t, false, "cold %v: fault not consumed", site)}
			gp.hooks_arm(.None) // clear only the fault; the effect counters keep accumulating
			// Rolled back: nothing accepted by dashboard_paint or by Gekko.
			o := observe(&p, &s)
			testing.expectf(t, o.live && o.sequence == 0 && !o.bound && !o.matches && o.scratch_zero && o.width == 0 && o.height == 0 && o.scale == 0, "cold %v: dashboard_paint state %v", site, o)
			g := observe_gp(&p)
			testing.expectf(t, g.live && g.generation == 0 && g.pixel_w == 0 && g.pixel_h == 0, "cold %v: gekko state %v", site, g)
			// Retry of the same request reaches the reference bytes and publishes.
			px, err = capture(&p, &s)
			if testing.expectf(t, err == .None, "cold %v retry: %v", site, err) {
				testing.expectf(t, string(px.data) == string(small_ref.data), "cold %v: retry bytes differ from reference", site)
				o = observe(&p, &s)
				testing.expectf(t, o.sequence == 1 && o.bound && o.matches && o.width == 320 && o.height == 240 && o.scale == 1, "cold %v: retry state %v", site, o)
				g = observe_gp(&p)
				testing.expectf(t, g.generation == 1 && g.pixel_w == 320 && g.pixel_h == 240, "cold %v: retry gekko state %v", site, g)
			}
			gp.release(&px)
			destroy(&p)
			balanced(t, fmt.tprintf("cold %v", site))
			cold_sites += 1
		}

		// Warm: a painter with an accepted baseline; a resize makes each remaining site reachable.
		warm := [?]gp.Site{.Upload, .Target, .Buffer, .Command, .Encode, .Blit, .Completion}
		for site in warm {
			p: Painter
			if !new_capture_painter(t, &p) {return}
			base, e0 := capture(&p, &s)
			testing.expect_value(t, e0, gp.Error.None)
			o0 := observe(&p, &s)
			g0 := observe_gp(&p)
			_, rerr = scene.on_resize(&s, 640, 400, 2, 1280, 800)
			testing.expect_value(t, rerr, scene.Error.None)

			gp.hooks_arm(site)
			px, err := capture(&p, &s)
			want := gp.Error.GPU if site == .Completion else gp.Error.Metal
			testing.expectf(t, err == want, "warm %v: got %v want %v", site, err, want)
			testing.expectf(t, px.data == nil, "warm %v: stale output", site)
			if gp.hooks_armed() == .None {consumed += 1} else {testing.expectf(t, false, "warm %v: fault not consumed", site)}
			gp.hooks_arm(.None)
			// observe: the accepted identity is exactly the pre-failure one.
			o1 := observe(&p, &s)
			testing.expectf(t, o1 == o0, "warm %v: dashboard_paint state changed %v -> %v", site, o0, o1)
			// observe_gp: generation and pixel extent roll back; the cache stays consistent.
			g1 := observe_gp(&p)
			testing.expectf(t, g1.generation == g0.generation && g1.pixel_w == g0.pixel_w && g1.pixel_h == g0.pixel_h && g1.mode == g0.mode && g1.live, "warm %v: gekko state %v -> %v", site, g0, g1)
			testing.expectf(t, string(base.data) == string(small_ref.data), "warm %v: earlier pixels changed", site)
			// Retry reaches the reference bytes of the new view.
			px, err = capture(&p, &s)
			if testing.expectf(t, err == .None, "warm %v retry: %v", site, err) {
				testing.expectf(t, string(px.data) == string(big_ref.data), "warm %v: retry bytes differ", site)
				o2 := observe(&p, &s)
				testing.expectf(t, o2.sequence == o0.sequence + 1 && o2.width == 640 && o2.height == 400 && o2.scale == 2, "warm %v: retry state %v", site, o2)
				g2 := observe_gp(&p)
				testing.expectf(t, g2.generation == g0.generation + 1 && g2.pixel_w == 1280 && g2.pixel_h == 800, "warm %v: retry gekko state %v", site, g2)
			}
			gp.release(&px)
			gp.release(&base)
			destroy(&p)
			balanced(t, fmt.tprintf("warm %v", site))
			warm_sites += 1
			_, rerr = scene.on_resize(&s, 320, 240, 1, 320, 240)
			testing.expect_value(t, rerr, scene.Error.None)
		}
		c := gp.hooks_counts()
		testing.expect(t, c[.Drop] > 0, "failed command/encode/blit sites must drop their command")
		testing.expect_value(t, consumed, len(all) + len(warm))
		gp.hooks_reset()
		hooks_marker(len(all), cold_sites, warm_sites, consumed)
	}
}
