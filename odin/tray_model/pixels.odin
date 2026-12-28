package tray_model

import "core:math"

// Rasterization. Top-down straight RGBA8. The 2x image is authoritative and
// the 1x image is its 2x2 reduction. The renderer owns no storage: callers
// pass the output buffers and a mask plane scratch of at least PLANES_BYTES.

@(private)
ART_N :: 36
@(private)
STRIP_H :: 36
@(private)
STRIP_MAX_W :: 3890
@(private)
BAR_W :: 220
@(private)
BAR_H :: 36
@(private)
STRIP_ICON_GAP :: 14
@(private)
PLANES_BYTES :: 16384

@(private)
StripItem :: struct {
	chart:     u8, // index into the chart table (0..9)
	show_icon: bool,
	has_frac:  bool,
	frac:      u64, // IEEE bits of the fraction
	has_label: bool,
	label_len: u8,
	label:     [24]u8,
	unset:     bool,
	unknown:   bool,
}

@(private)
System_Strip_Item :: struct {
 show_icon, has_data: bool,
 pct: u8,
 has_label: bool,
 label_len: u8,
 label: [4]u8,
}

// The complete input of the strip renderer. Plain data; compared with ==.
@(private)
StripKey :: struct {
	n:           u8,
	unavailable: bool,
	warnings:    bool,
	ncmd:        u8,
	cmd:         [5]u8, // ProviderKey of failed commands, in input order
	items:       [CHART_COUNT]StripItem,
 system: [2]System_Strip_Item,
}

@(private)
Art :: enum u8 {
	Claude,
	Codex,
	Gemini,
	Kiro,
	Muse,
}

@(private)
art_solid :: proc(a: Art) -> ^[ART_N * ART_N]u8 {
	switch a {
	case .Claude:
		return &MASK_CLAUDE
	case .Codex:
		return &MASK_CODEX
	case .Gemini:
		return &MASK_GEMINI
	case .Kiro:
		return &MASK_KIRO
	case .Muse:
		return &MASK_MUSE
	}
	return &MASK_CODEX
}

@(private)
normalize01 :: proc(f: f64) -> f64 {
	if math.is_nan(f) || math.is_inf(f) {
		return 0
	}
	return clamp_f64(f, 0, 1)
}

// Interior (3x3 minimum with zero border), outline and bottom-up cumulative
// interior mass of a solid mask.
@(private)
Artwork :: struct {
	solid:    []u8,
	interior: []u8,
	outline:  []u8,
	cum:      [ART_N]f64,
}

@(private)
artwork_build :: proc(solid: []u8, interior, outline: []u8) -> Artwork {
	a := Artwork{solid = solid, interior = interior, outline = outline}
	for i in 0 ..< ART_N * ART_N {
		interior[i] = 0
	}
	for y in 1 ..< ART_N - 1 {
		for x in 1 ..< ART_N - 1 {
			m := u8(255)
			for yy in y - 1 ..= y + 1 {
				for xx in x - 1 ..= x + 1 {
					m = min(m, solid[yy * ART_N + xx])
				}
			}
			interior[y * ART_N + x] = m
		}
	}
	for i in 0 ..< ART_N * ART_N {
		outline[i] = solid[i] - min(solid[i], interior[i])
	}
	total := 0.0
	for k in 0 ..< ART_N {
		y := ART_N - 1 - k
		s := 0.0
		for x in 0 ..< ART_N {
			s += f64(interior[y * ART_N + x])
		}
		a.cum[k] = s
		total += s
	}
	run := 0.0
	for k in 0 ..< ART_N {
		run += a.cum[k]
		a.cum[k] = run / total if total > 0 else 0
	}
	return a
}

// Precomputed artwork for a static mask (tables in masks.gen.odin); identical
// to `artwork_build` of the same solid.
@(private)
artwork_static :: proc(a: Art) -> Artwork {
	switch a {
	case .Claude:
		return Artwork{solid = MASK_CLAUDE[:], interior = INTERIOR_CLAUDE[:], outline = OUTLINE_CLAUDE[:], cum = CUM_CLAUDE}
	case .Codex:
		return Artwork{solid = MASK_CODEX[:], interior = INTERIOR_CODEX[:], outline = OUTLINE_CODEX[:], cum = CUM_CODEX}
	case .Gemini:
		return Artwork{solid = MASK_GEMINI[:], interior = INTERIOR_GEMINI[:], outline = OUTLINE_GEMINI[:], cum = CUM_GEMINI}
	case .Kiro:
		return Artwork{solid = MASK_KIRO[:], interior = INTERIOR_KIRO[:], outline = OUTLINE_KIRO[:], cum = CUM_KIRO}
	case .Muse:
		return Artwork{solid = MASK_MUSE[:], interior = INTERIOR_MUSE[:], outline = OUTLINE_MUSE[:], cum = CUM_MUSE}
	}
	return Artwork{}
}

@(private)
fill_height_fraction :: proc(a: ^Artwork, fraction: f64) -> f64 {
	f := normalize01(fraction)
	if f == 0 || f == 1 {
		return f
	}
	prev := 0.0
	for v, i in a.cum {
		if v >= f {
			return (f64(i) + (f - prev) / (v - prev)) / f64(ART_N)
		}
		prev = v
	}
	return f
}

@(private)
artwork_render :: proc(a: ^Artwork, has: bool, fraction: f64, out: []u8) {
	copy(out[:ART_N * ART_N], a.outline)
	if has {
		h := fill_height_fraction(a, fraction) * f64(ART_N)
		for y in 0 ..< ART_N {
			c := clamp_f64(h - f64(ART_N - 1 - y), 0, 1)
			for x in 0 ..< ART_N {
				i := y * ART_N + x
				v := math.round(f64(a.solid[i]) * c)
				out[i] = max(out[i], u8(clamp_f64(v, 0, 255)))
			}
		}
	} else {
		for y in 4 ..< 32 {
			for x in 4 ..< 32 {
				d := x + y - 35
				if d >= -1 && d <= 1 {
					out[y * ART_N + x] = 255
				}
			}
		}
	}
}

// Crisp exclamation badge with a transparent halo (frozen geometry).
@(private)
overlay_badge :: proc(alpha: []u8) {
	cx :: 29.0
	stem_top :: 14.0
	stem_bot :: 24.0
	stem_hw :: 2.0
	dot_cy :: 31.5
	dot_r :: 2.1
	halo :: 2.4
	for y in 10 ..< ART_N {
		for x in 22 ..< ART_N {
			in_glyph := 0
			in_halo := 0
			for sy in 0 ..< 4 {
				for sx in 0 ..< 4 {
					px := f64(x) + (f64(sx) + 0.5) / 4.0
					py := f64(y) + (f64(sy) + 0.5) / 4.0
					dx := math.abs(px - cx)
					dy := 0.0
					if py < stem_top {
						dy = stem_top - py
					} else if py > stem_bot {
						dy = py - stem_bot
					}
					d_stem := math.sqrt(dx * dx + dy * dy) - stem_hw
					d_dot := math.sqrt((px - cx) * (px - cx) + (py - dot_cy) * (py - dot_cy)) - dot_r
					d := min(d_stem, d_dot)
					if d <= 0 {
						in_glyph += 1
					} else if d <= halo {
						in_halo += 1
					}
				}
			}
			if in_glyph > 0 || in_halo > 0 {
				clear_frac := clamp_f64(f64(in_glyph + in_halo) / 16.0, 0, 1)
				base := f64(alpha[y * ART_N + x]) * (1.0 - clear_frac)
				glyph_a := f64(in_glyph) / 16.0 * 255.0
				alpha[y * ART_N + x] = u8(clamp_f64(math.round(max(base, glyph_a)), 0, 255))
			}
		}
	}
}

@(private)
warning_mask :: proc(out: []u8) {
	for y in 0 ..< ART_N {
		for x in 0 ..< ART_N {
			sum := 0
			for sy in 0 ..< 4 {
				for sx in 0 ..< 4 {
					px := f64(x) + (f64(sx) + 0.5) / 4.0
					py := f64(y) + (f64(sy) + 0.5) / 4.0
					if edge_hit(px, py, 18, 3, 34, 33) ||
					   edge_hit(px, py, 34, 33, 2, 33) ||
					   edge_hit(px, py, 2, 33, 18, 3) ||
					   (math.abs(px - 18) < 1.6 && py >= 15 && py < 26) ||
					   (math.abs(px - 18) < 1.8 && py >= 28 && py < 32) {
						sum += 1
					}
				}
			}
			out[y * ART_N + x] = u8(math.round(f64(sum) / 16.0 * 255.0))
		}
	}
}

@(private)
edge_hit :: proc(px, py, ax, ay, bx, by: f64) -> bool {
	dx := bx - ax
	dy := by - ay
	t := clamp_f64(((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy), 0, 1)
	ex := px - ax - t * dx
	ey := py - ay - t * dy
	return math.sqrt(ex * ex + ey * ey) < 1.5
}

// Budget disc: radius 14 around (18,18), clockwise from the top.
@(private)
budget_mask :: proc(it: StripItem, out: []u8) {
	f := 0.0
	if it.unset {
		f = 0.0
	} else if it.unknown {
		f = 0.25
	} else if it.has_frac {
		f = normalize01(transmute(f64)it.frac)
	}
	TAU :: 2.0 * math.PI
	for y in 0 ..< ART_N {
		for x in 0 ..< ART_N {
			sum := 0.0
			for sy in 0 ..< 4 {
				for sx in 0 ..< 4 {
					px := f64(x) + (f64(sx) + 0.5) / 4.0
					py := f64(y) + (f64(sy) + 0.5) / 4.0
					dx := px - 18.0
					dy := py - 18.0
					if dx * dx + dy * dy <= 196.0 {
						ang := math.atan2(dx, -dy)
						ang = math.mod(ang, TAU)
						if ang < 0 {
							ang += TAU
						}
						ang /= TAU
						if ang < f || (it.unset && math.abs(dx) < 1.5 && math.abs(dy) < 10.0) {
							sum += 1.0
						} else {
							sum += 0.35
						}
					}
				}
			}
			out[y * ART_N + x] = u8(math.round(sum / 16.0 * 255.0))
		}
	}
}

@(private)
draw_glyph :: proc(rgba: []u8, width, x: int, ch: u8) {
	index: int
	switch ch {
	case '0' ..= '9': index = int(ch - '0')
	case '%': index = 10
	case '-': index = 11
	case '.': index = 12
	case: return
	}
	// Coverage is baked at 16x16 samples per Retina pixel.
	for y in 0 ..< 18 {
		base := ((9 + y) * width + x) * 4 + 3
		for col in 0 ..< 12 {
			rgba[base + col * 4] = RATIO_ALPHA[index][y][col]
		}
	}
}

@(private)
provider_art :: proc(chart: u8) -> (art: Art, provider: i8) {
	switch chart {
	case 1, 2, 10:
		return .Claude, i8(ProviderKey.Claude)
	case 3, 4, 11:
		return .Codex, i8(ProviderKey.Codex)
	case 5, 6:
		return .Gemini, i8(ProviderKey.Gemini)
	case 7:
		return .Kiro, i8(ProviderKey.Kiro)
	case 8, 9:
		return .Muse, i8(ProviderKey.Muse)
	}
	return .Codex, -1
}

@(private)
strip_label_width :: proc(label: []u8) -> int {
	cells := len(label)
	// Percentages use a four-glyph field so 0% through 100% have the
	// same advance. Credit balances use their natural width.
	if cells > 0 && label[cells - 1] == '%' {
		cells = max(cells, 4)
	}
	return 6 + 12 * cells
}

@(private)
draw_strip_label :: proc(rgba: []u8, width, x: int, label: []u8) -> int {
	end := x + strip_label_width(label)
	start := end - 12 * len(label)
	for ch, i in label {
		draw_glyph(rgba, width, start + 12 * i, ch)
	}
	return end
}

@(private)
strip_item_width :: proc(it: ^StripItem) -> int {
	w := 0
	if it.show_icon {
		w += ART_N
	}
	if it.has_label {
		w += strip_label_width(it.label[:it.label_len])
	}
	return w
}

// Width in 2x pixels of the strip described by `key`; zero when nothing is
// drawable.
@(private)
strip_width :: proc(key: ^StripKey) -> int {
	w := 0
	drawn := 0
	for i in 0 ..< int(key.n) {
		it := &key.items[i]
		if !it.show_icon && !it.has_label {
			continue
		}
		w += strip_item_width(it)
		drawn += 1
	}
	for &it in key.system {
        if !it.show_icon {continue}
        w += ART_N
        if it.has_label {w += strip_label_width(it.label[:it.label_len])}
        drawn += 1
    }
	if drawn > 1 {
		w += (drawn - 1) * STRIP_ICON_GAP
	}
	return w
}

// Renders the 2x strip into `out2` (zeroed here) and its 1x reduction into
// `out1`. Returns the 2x width, or zero when nothing is drawable. `planes`
// is caller scratch of PLANES_BYTES.
@(private)
render_strip :: proc(key: ^StripKey, planes: []u8, out2, out1: []u8) -> int {
	width := strip_width(key)
	if width == 0 {
		return 0
	}
	assert(width <= STRIP_MAX_W && len(out2) >= width * STRIP_H * 4 && len(out1) >= width * STRIP_H)
	rgba := out2[:width * STRIP_H * 4]
	for i in 0 ..< len(rgba) {
		rgba[i] = 0
	}
	alpha := planes[0:1296]
	x := 0
	first := true
	// Draw in chart order (PieChartId::ALL), stable for equal charts, like
	// the frozen `entries.sort_by_key`.
	order: [CHART_COUNT]u8
	for i in 0 ..< int(key.n) {
		j := i
		for j > 0 && key.items[order[j - 1]].chart > key.items[i].chart {
			order[j] = order[j - 1]
			j -= 1
		}
		order[j] = u8(i)
	}
	for oi in 0 ..< int(key.n) {
		i := int(order[oi])
		it := key.items[i]
		if !it.show_icon && !it.has_label {
			continue
		}
		if !first {
			x += STRIP_ICON_GAP
		}
		first = false
		if it.show_icon {
			if it.chart == 0 {
				if key.unavailable || key.warnings {
					warning_mask(alpha)
				} else {
					budget_mask(it, alpha)
				}
			} else {
				kind, provider := provider_art(it.chart)
				art := artwork_static(kind)
				artwork_render(&art, it.has_frac, transmute(f64)it.frac, alpha)
				if provider >= 0 {
					for c in 0 ..< int(key.ncmd) {
						if i8(key.cmd[c]) == provider {
							overlay_badge(alpha)
							break
						}
					}
				}
			}
			for y in 0 ..< ART_N {
				for col in 0 ..< ART_N {
					rgba[(y * width + x + col) * 4 + 3] = alpha[y * ART_N + col]
				}
			}
			x += ART_N
		}
		if it.has_label {
			x = draw_strip_label(rgba, width, x, it.label[:it.label_len])
		}
	}
    for &it, k in key.system {
        if !it.show_icon {continue}
        if !first {x += STRIP_ICON_GAP}
        first = false
        system_art_init()
        artwork_render(&sys_art[k], it.has_data, f64(it.pct) / 100, alpha)
        for y in 0 ..< ART_N {
            for col in 0 ..< ART_N {
                rgba[(y * width + x + col) * 4 + 3] = alpha[y * ART_N + col]
            }
        }
        x += ART_N
        if it.has_label {
            x = draw_strip_label(rgba, width, x, it.label[:it.label_len])
        }
    }
	assert(x == width)
	downsample2x(rgba, width, STRIP_H, out1)
	return width
}

// 2x2 reduction in premultiplied space with unsigned integer division.
@(private)
reduce_block :: proc(p0, p1, p2, p3: [4]u8) -> [4]u8 {
	s := u32(p0[3]) + u32(p1[3]) + u32(p2[3]) + u32(p3[3])
	a := (s + 2) / 4
	if a == 0 {
		return [4]u8{}
	}
	out: [4]u8
	for c in 0 ..< 3 {
		sum := u32(p0[c]) * u32(p0[3]) + u32(p1[c]) * u32(p1[3]) + u32(p2[c]) * u32(p2[3]) + u32(p3[c]) * u32(p3[3])
		out[c] = u8((sum + s / 2) / s)
	}
	out[3] = u8(a)
	return out
}

@(private)
pixel_at :: proc(buf: []u8, width, x, y: int) -> [4]u8 {
	o := (y * width + x) * 4
	return [4]u8{buf[o], buf[o + 1], buf[o + 2], buf[o + 3]}
}

@(private)
downsample2x :: proc(src: []u8, w, h: int, dst: []u8) {
	w1 := w / 2
	h1 := h / 2
	for y in 0 ..< h1 {
		for x in 0 ..< w1 {
			r := reduce_block(pixel_at(src, w, 2 * x, 2 * y), pixel_at(src, w, 2 * x + 1, 2 * y), pixel_at(src, w, 2 * x, 2 * y + 1), pixel_at(src, w, 2 * x + 1, 2 * y + 1))
			o := (y * w1 + x) * 4
			dst[o] = r[0]
			dst[o + 1] = r[1]
			dst[o + 2] = r[2]
			dst[o + 3] = r[3]
		}
	}
}

// Bar color by remaining percent: inclusive upper thresholds 15, 35, 65.
@(private)
bar_color :: proc(p: f64) -> [3]u8 {
	v := clamp_f64(p, 0, 100) if !(math.is_nan(p) || math.is_inf(p)) else 0
	if v <= 15 {
		return {239, 68, 68}
	}
	if v <= 35 {
		return {234, 179, 8}
	}
	if v <= 65 {
		return {132, 204, 22}
	}
	return {34, 197, 94}
}

@(private)
in_round_rect :: proc(sx, sy, rx, ry, rw, rh, r: f64) -> bool {
	cx := clamp_f64(sx, rx + r, rx + rw - r)
	cy := clamp_f64(sy, ry + r, ry + rh - r)
	dx := sx - cx
	dy := sy - cy
	return dx * dx + dy * dy <= r * r
}

@(private)
layer_over_rgb :: proc(px: ^[4]u32, rgb: [3]u8, alpha: u32, n: u32) {
	a := (n * alpha + 32) / 64
	if a == 0 {
		return
	}
	for k in 0 ..< 3 {
		px[k] = (u32(rgb[k]) * a + px[k] * (255 - a) + 127) / 255
	}
	px[3] = (255 * a + px[3] * (255 - a) + 127) / 255
}

// Renders a 220x36 usage bar for a remaining percentage into `out2` and its
// 110x18 reduction into `out1`. A missing value, or zero fill, draws only the
// track and border.
@(private)
render_usage_bar :: proc(has: bool, remaining: f64, out2, out1: []u8) {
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
