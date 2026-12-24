package dashboard_scene

// Color palette constants and deterministic vendor-scoped series color mapping.

import ui "../../vendor/gekko/ui"

Color :: ui.Color

C_BG :: Color{0.965, 0.969, 0.976, 1}
C_CARD :: Color{1, 1, 1, 1}
C_TEXT :: Color{0.12, 0.14, 0.19, 1}
C_MUTED :: Color{0.36, 0.40, 0.45, 1}
C_WHITE :: Color{1, 1, 1, 1}
C_TEAL :: Color{0.06, 0.62, 0.60, 1}
C_INDIGO :: Color{0.31, 0.27, 0.90, 1}
C_BTN :: Color{0.88, 0.90, 0.94, 1}
C_BTN_ON :: Color{0.11, 0.29, 0.35, 1}
C_PLOT :: Color{0.92, 0.94, 0.97, 1}
C_GRID :: Color{0.70, 0.74, 0.80, 1}
C_PIN :: Color{0.07, 0.09, 0.15, 1}
C_FOCUS :: Color{0.15, 0.39, 0.92, 1}

SWATCHES := [6]Color {
	{0.06, 0.62, 0.60, 1},
	{0.31, 0.27, 0.90, 1},
	{0.85, 0.35, 0.20, 1},
	{0.55, 0.65, 0.10, 1},
	{0.70, 0.20, 0.55, 1},
	{0.25, 0.45, 0.75, 1},
}

// Bright ink is composited over dark panels, never over a bare blur.
RESIDENT_MUTED :: DIM
RESIDENT_TEAL :: MINT
RESIDENT_HOVER :: Color{1,0.72,0.24,1}
RESIDENT_SWATCHES := [6]Color{MINT,LILAC,{1,0.58,0.37,1},{0.72,0.88,0.33,1},{1,0.57,0.84,1},{0.38,0.77,1,1}}


@(private)
b_muted :: proc(b: ^Builder) -> Color {
	return DIM if b.resident else C_MUTED
}

@(private)
b_teal :: proc(b: ^Builder) -> Color {
	return MINT if b.resident else C_TEAL
}

@(private)
fnv1a_32 :: proc(s: string) -> u32 {
	h := u32(0x811c9dc5)
	for b in transmute([]u8)s {
		h ~= u32(b)
		h *= 0x01000193
	}
	return h
}

@(private)
ascii_contains_ci :: proc(hay, needle: string) -> bool {
	if len(needle) == 0 || len(needle) > len(hay) { return false }
	for i in 0 ..= len(hay) - len(needle) {
		match := true
		for j in 0 ..< len(needle) {
			a := hay[i + j]
			b := needle[j]
			if a >= 'A' && a <= 'Z' { a += 'a' - 'A' }
			if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
			if a != b { match = false; break }
		}
		if match { return true }
	}
	return false
}

@(private)
ascii_has_prefix_ci :: proc(s, prefix: string) -> bool {
	if len(prefix) > len(s) { return false }
	for j in 0 ..< len(prefix) {
		a := s[j]
		b := prefix[j]
		if a >= 'A' && a <= 'Z' { a += 'a' - 'A' }
		if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
		if a != b { return false }
	}
	return true
}

@(private)
is_openai_model :: proc(name: string) -> bool {
	if ascii_has_prefix_ci(name, "gpt-") || ascii_has_prefix_ci(name, "codex") || ascii_contains_ci(name, "codex") {
		return true
	}
	if len(name) >= 2 && (name[0] == 'o' || name[0] == 'O') && name[1] >= '0' && name[1] <= '9' {
		return true
	}
	return false
}

// Deterministic, filter-invariant color derived purely from (grouping, key)
// with per-vendor base hue families (matching Rust seriesColors.ts).
@(private)
stable_series_color :: proc(grouping: Grouping, key: string) -> Color {
	// Curated dark-theme vendor families (WCAG >= 3:1 on dark plot background).
	ANTHROPIC_FAMILY := [6]Color{
		{1.00, 0.35, 0.37, 1}, // coral red (opus)
		{1.00, 0.68, 0.32, 1}, // warm amber (sonnet)
		{1.00, 0.85, 0.30, 1}, // warm gold (haiku)
		{1.00, 0.50, 0.40, 1}, // salmon (fable)
		{0.93, 0.42, 0.52, 1}, // rose coral
		{0.96, 0.74, 0.45, 1}, // apricot
	}
	OPENAI_FAMILY := [6]Color{
		{0.18, 0.76, 0.85, 1}, // cyan
		{0.24, 0.84, 0.62, 1}, // emerald mint
		{0.30, 0.62, 0.96, 1}, // sky blue
		{0.39, 0.86, 0.22, 1}, // bright green
		{0.44, 0.82, 0.76, 1}, // aqua teal
		{0.22, 0.52, 0.88, 1}, // cobalt
	}
	GEMINI_FAMILY := [6]Color{
		{0.66, 0.54, 0.91, 1}, // lilac (neon)
		{0.92, 0.40, 0.96, 1}, // magenta (carbon)
		{0.48, 0.40, 0.94, 1}, // indigo violet (argon)
		{0.91, 0.48, 0.62, 1}, // rose (hydrogen)
		{0.78, 0.52, 1.00, 1}, // bright lavender (flash)
		{0.75, 0.28, 0.52, 1}, // berry
	}
	SERIES_PALETTE := [8]Color{
		{0.33, 0.79, 0.54, 1},
		{0.44, 0.65, 0.91, 1},
		{0.90, 0.63, 0.36, 1},
		{0.66, 0.54, 0.91, 1},
		{0.91, 0.48, 0.62, 1},
		{0.44, 0.78, 0.76, 1},
		{0.76, 0.68, 0.34, 1},
		{0.56, 0.65, 0.71, 1},
	}

	h := fnv1a_32(key)

	switch grouping {
	case .Agents:
		if ascii_contains_ci(key, "claude") { return ANTHROPIC_FAMILY[1] }
		if ascii_contains_ci(key, "codex")  { return OPENAI_FAMILY[1] }
		if ascii_contains_ci(key, "antigravity") || ascii_contains_ci(key, "gemini") { return GEMINI_FAMILY[0] }
		if ascii_contains_ci(key, "kiro")   { return OPENAI_FAMILY[3] }
		if ascii_contains_ci(key, "muse")   { return GEMINI_FAMILY[1] }
		return SERIES_PALETTE[h % u32(len(SERIES_PALETTE))]

	case .Models:
		// Select vendor family, then assign a deterministic shade from the model name
		// (spreading common tiers across distinct slots so e.g. opus/sonnet/haiku never collide).
		if ascii_contains_ci(key, "claude") {
			slot: u32
			if ascii_contains_ci(key, "opus")        { slot = 0 }
			else if ascii_contains_ci(key, "sonnet") { slot = 1 }
			else if ascii_contains_ci(key, "haiku")  { slot = 2 }
			else if ascii_contains_ci(key, "fable")  { slot = 3 }
			else                                     { slot = h % u32(len(ANTHROPIC_FAMILY)) }
			c := ANTHROPIC_FAMILY[slot]
			// Subtle per-version deterministic shade shift (bounded to keep contrast).
			delta := (f32(int(h % 5) - 2)) * 0.035
			return Color{clamp(c[0] + delta, 0.25, 1.0), clamp(c[1] - delta * 0.6, 0.25, 1.0), clamp(c[2] + delta * 0.4, 0.20, 1.0), 1}
		}
		if is_openai_model(key) {
			slot: u32
			if ascii_contains_ci(key, "astra") || ascii_contains_ci(key, "gpt-6") { slot = 0 }
			else if ascii_contains_ci(key, "codex") || ascii_contains_ci(key, "sol") { slot = 1 }
			else if ascii_contains_ci(key, "terra") { slot = 2 }
			else if ascii_contains_ci(key, "mini") || ascii_contains_ci(key, "spark") { slot = 3 }
			else if ascii_contains_ci(key, "luna") { slot = 4 }
			else { slot = h % u32(len(OPENAI_FAMILY)) }
			c := OPENAI_FAMILY[slot]
			delta := (f32(int(h % 5) - 2)) * 0.035
			return Color{clamp(c[0] + delta * 0.5, 0.14, 1.0), clamp(c[1] + delta, 0.30, 1.0), clamp(c[2] - delta * 0.5, 0.20, 1.0), 1}
		}
		if ascii_contains_ci(key, "gemini") || ascii_contains_ci(key, "neon") || ascii_contains_ci(key, "carbon") || ascii_contains_ci(key, "argon") || ascii_contains_ci(key, "hydrogen") {
			slot: u32
			if ascii_contains_ci(key, "neon")          { slot = 0 }
			else if ascii_contains_ci(key, "carbon")   { slot = 1 }
			else if ascii_contains_ci(key, "argon")    { slot = 2 }
			else if ascii_contains_ci(key, "hydrogen") { slot = 3 }
			else if ascii_contains_ci(key, "flash")    { slot = 4 }
			else                                       { slot = h % u32(len(GEMINI_FAMILY)) }
			c := GEMINI_FAMILY[slot]
			delta := (f32(int(h % 5) - 2)) * 0.035
			return Color{clamp(c[0] + delta, 0.28, 1.0), clamp(c[1] - delta * 0.5, 0.24, 1.0), clamp(c[2] + delta * 0.4, 0.35, 1.0), 1}
		}
		return GEMINI_FAMILY[h % u32(len(GEMINI_FAMILY))]

	case .Efforts:
		if ascii_contains_ci(key, "xhigh")  { return ANTHROPIC_FAMILY[0] }
		if ascii_contains_ci(key, "high")   { return ANTHROPIC_FAMILY[1] }
		if ascii_contains_ci(key, "medium") { return OPENAI_FAMILY[1] }
		if ascii_contains_ci(key, "low")    { return OPENAI_FAMILY[2] }
		if ascii_contains_ci(key, "default") { return GEMINI_FAMILY[0] }
		return SERIES_PALETTE[h % u32(len(SERIES_PALETTE))]

	case .Machines, .Directories:
		return SERIES_PALETTE[h % u32(len(SERIES_PALETTE))]
	}
	return SERIES_PALETTE[h % u32(len(SERIES_PALETTE))]
}

@(private)
b_swatch :: proc(b: ^Builder, j: int) -> Color {
	if j >= 0 && j < len(b.src.catalog_colors) && b.src.catalog_colors[j][3] != 0 {
		return b.src.catalog_colors[j]
	}
	if b.resident {
		if j >= 0 && j < len(b.src.catalog) {
			return stable_series_color(b.src.grouping, b.src.catalog[j])
		}
		return RESIDENT_SWATCHES[j % len(RESIDENT_SWATCHES)]
	}
	return SWATCHES[j % len(SWATCHES)]
}

