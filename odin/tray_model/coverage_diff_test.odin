#+test
package tray_model

import "core:testing"
import "core:math"


@(private = "file")
reference_bar :: proc(has: bool, remaining: f64, out2, out1: []u8) {
	assert(len(out2) >= BAR_W * BAR_H * 4 && len(out1) >= BAR_W / 2 * BAR_H / 2 * 4)
	for i in 0 ..< BAR_W * BAR_H * 4 {
		out2[i] = 0
	}
	f := 0.0
	rgb := bar_color(remaining)
	fill_w := 0.0
	if has && !math.is_nan(remaining) && !math.is_inf(remaining) {
		f = clamp_f64(remaining / 100.0, 0, 1)
	}
	if f > 0 {
		fill_w = f64(f32(clamp_f64(218.0 * f, 6, 218)))
	}
	fill_r := min(fill_w / 2, 8.0)
	for y in 9 ..< 27 {
		for x in 0 ..< BAR_W {
			track_n, fill_n, border_n := u32(0), u32(0), u32(0)
			for j in 0 ..< 8 {
				sy := f64(y) + f64(2 * j + 1) / 16.0
				for i in 0 ..< 8 {
					sx := f64(x) + f64(2 * i + 1) / 16.0
					in_track := in_round_rect(sx, sy, 1, 10, 218, 16, 8)
					if in_track {
						track_n += 1
						if f > 0 && in_round_rect(sx, sy, 1, 10, fill_w, 16, fill_r) {
							fill_n += 1
						}
					}
					if in_round_rect(sx, sy, 0.25, 9.25, 219.5, 17.5, 8.75) && !in_round_rect(sx, sy, 1.75, 10.75, 216.5, 14.5, 7.25) {
						border_n += 1
					}
				}
			}
			if track_n == 0 && border_n == 0 {
				continue
			}
			px: [4]u32
			layer_over_rgb(&px, [3]u8{128, 128, 128}, 72, track_n)
			layer_over_rgb(&px, rgb, 255, fill_n)
			layer_over_rgb(&px, [3]u8{128, 128, 128}, 130, border_n)
			o := (y * BAR_W + x) * 4
			if px[3] != 0 {
				for k in 0 ..< 3 {
					out2[o + k] = u8(min(255, (px[k] * 255 + px[3] / 2) / px[3]))
				}
				out2[o + 3] = u8(px[3])
			}
		}
	}
	downsample2x(out2[:BAR_W * BAR_H * 4], BAR_W, BAR_H, out1)
}

@(test)
coverage_equivalence :: proc(t: ^testing.T) {
	a,b: [220*36*4]u8
	c,d: [110*18*4]u8
	// Check both sides of a 16px fill diameter and of the straight-span
	// boundary. The reference samples the entire image, including x=9,210.
	for w in ([]f64{6, 8, 9, 15.99, 16, 16.01, 17, 17.01, 104.33, 209.99, 210, 217.99, 218}) {
		p := w * 100 / 218
		reference_bar(true, p, a[:], c[:])
		render_usage_bar(true, p, b[:], d[:])
		testing.expectf(t, a == b && c == d, "fill width %v", w)
	}
}
