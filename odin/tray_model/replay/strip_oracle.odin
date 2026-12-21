package main

import "core:fmt"
import "core:strings"
import tm ".."

// Expected strip content in 2x coordinates, derived solely from trace inputs.
// Positions are -1 when the corresponding element is absent.
Strip_Expected_Item :: struct {
 chart: int,
 icon_x, ratio_x: int,
 fraction: f64,
 pie, has_fraction, unknown, warning: bool,
 ratio: string,
}
Strip_Expected :: struct {
 items: [CHART_IDS]Strip_Expected_Item,
 count, width: int,
}
Strip_Oracle :: struct {
 input: Inp,
 pie: u32,
 committed: bool,
}

// Call after applying an action. Failed updates and activations leave the
// committed bank untouched; successful toggles only replace its pie mask.
strip_oracle_step :: proc(s: ^Strip_Oracle, r: Rec, result: string) {
 if r.tag == "Init" && result == "Ok" { s^ = {}; return }
 if r.tag == "Update" && (result == "Ok" || result == "NoChange") {
  s.input = r.u
  s.pie = r.sel
  if s.pie == 0 { s.pie = 1 }
  s.committed = true
 }
 if r.tag == "Toggle" && result == "Ok" {
  chart := int(r.c)
  if chart >= 5 { chart -= 1 }
  if chart >= 0 && chart < CHART_IDS { s.pie ~= u32(1) << u32(chart) }
 }
 if r.tag == "Click" && result == "Ok" {
  if r.it.k == "SetRatioMask" || r.it.k == "SetBudgetDisplay" { s.input.ratio = r.it.mask }
  if r.it.k == "SetBudgetDisplay" { s.input.co = r.it.flag }
 }
}

strip_expected :: proc(s: ^Strip_Oracle) -> (out: Strip_Expected) {
 if !s.committed { return }
 u := s.input
 x := 0
 for chart in 0 ..< CHART_IDS {
  bit := u32(1) << u32(chart)
  pie := s.pie & bit != 0
  ratio := u.ratio & bit != 0 && (chart != 0 || !u.co)
  if !pie && !ratio { continue }
  item := Strip_Expected_Item{chart = chart, icon_x = -1, ratio_x = -1, pie = pie}
  if chart == 0 {
   item.unknown = u.sm == 0
   item.warning = u.sm == 0 || u.er
   if u.sm != 0 {
    item.has_fraction = true
    item.fraction = 0.2
    if u.sm == 2 { item.fraction = 0.2001 }
   }
  } else if chart == 2 {
   // Claude weekly is supplied by the provider fixture, independently of
   // used[2]. Provider status and menu visibility do not suppress its data.
   if u.pv == 1 || u.pv == 2 {
    item.has_fraction = true
    item.fraction = 0.4
    if u.pv == 2 { item.fraction = 0.402 }
   }
  } else {
   // build_input assigns each raw value to a distinct provider window or
   // credit account. Zero denotes an absent window/credit, not zero usage.
   raw_percent: i64
   switch chart {
   case 1: raw_percent = u.used[1]   // Claude five hour
   case 3: raw_percent = u.used[3]   // Codex five hour
   case 4: raw_percent = u.used[4]   // Codex weekly
   case 5: raw_percent = u.used[5]   // Gemini five hour
   case 6: raw_percent = u.used[6]   // Gemini weekly
   case 7: raw_percent = u.used[7]   // Kiro credit
   case 8: raw_percent = u.used[8]   // Muse five hour
   case 9: raw_percent = u.used[9]   // Muse weekly
   case 10: raw_percent = u.used[10] // Claude credit
   case 11: raw_percent = u.used[11] // Codex credit
   }
   if raw_percent != 0 {
    item.has_fraction = true
    item.fraction = f64(raw_percent) / 100.0
   }
  }
  if ratio && item.has_fraction {
   // All trace values are integral percentages except these two fixtures.
   percent := u.used[chart]
   if chart == 0 { percent = 20 }
   if chart == 2 { percent = 40 }
   item.ratio = fmt.tprintf("%d%%", percent)
  }
  icon := pie || (chart != 0 && ratio)
  if !icon && len(item.ratio) == 0 { continue }
  if out.count > 0 { x += 14 }
  if icon { item.icon_x = x; x += 36 }
  if len(item.ratio) > 0 { x += 6; item.ratio_x = x; x += 12 * len(item.ratio) }
  out.items[out.count] = item
  out.count += 1
 }
 out.width = x
 return
}

// Verify the published dimensions and reduction, and probe the Budget disc at
// interior locations whose angular sectors are independent of raster edges.
check_strip_pixels :: proc(v: tm.View, c: Ctx, oracle: ^Strip_Oracle) -> bool {
 expected := strip_expected(oracle)
 s := v.strip
 ok := same(c, "strip expected width", int(s.w2), expected.width)
 if expected.width == 0 { return ok }
 if !same(c, "strip pixels present", len(s.px1) > 0 && len(s.px2) > 0, true) { return false }
 ok &= same(c, "strip 2x oracle bytes", len(s.px2), expected.width * 36 * 4)
 ok &= same(c, "strip 1x oracle bytes", len(s.px1), expected.width * 36)
 if !ok { return false }
 for y in 0 ..< 18 {
  for x in 0 ..< expected.width / 2 {
   sum := 0
   for dy in 0 ..< 2 { for dx in 0 ..< 2 {
    sum += int(s.px2[((y * 2 + dy) * expected.width + x * 2 + dx) * 4 + 3])
   }}
   actual := int(s.px1[(y * (expected.width / 2) + x) * 4 + 3])
   if actual != (sum + 2) / 4 {
    return same(c, "strip 1x alpha reduction", actual, (sum + 2) / 4)
   }
  }
 }
 for item in expected.items[:expected.count] {
  if item.chart != 0 || item.icon_x < 0 || item.warning { continue }
  // At (23, 12), the entire pixel lies in the first eighth of the disc.
  if item.fraction > 0.16 || item.fraction == 0 {
   alpha := s.px2[(12 * expected.width + item.icon_x + 23) * 4 + 3]
   want: u8 = 255
   if item.fraction == 0 { want = 89 }
   ok &= same(c, "strip budget arc alpha", alpha, want)
  }
 }
 for item in expected.items[:expected.count] {
  if (item.chart == 10 || item.chart == 11) && item.icon_x >= 0 {
   ok &= check_credit_icon(c, s.px2, expected.width, item)
  }
 }
 ok &= check_strip_glyphs(c, s.px2, s.px1, expected.width, expected)
 return ok
}

// ---------------------------------------------------------------------------
// Credit icons and ratio glyphs.
//
// The silhouettes are read from the generated golden mask file, never from the
// renderer. A credit icon fills its interior bottom-up so that the filled share
// of the interior equals the fraction; the check therefore separates 10% from
// 80% (or the Claude credit source from the Codex one) even when both labels
// have the same width.

ICON_N :: 36
CREDIT_MASKS_SRC :: #load("../masks.gen.odin", string)

g_credit_masks: [2][ICON_N * ICON_N]u8
g_credit_masks_state: int // 0 not loaded, 1 ready, -1 unreadable
g_glyph_ink2: [128]int    // first observed 2x ink per glyph; later cells must agree

parse_mask :: proc(name: string) -> (m: [ICON_N * ICON_N]u8, ok: bool) {
 src := CREDIT_MASKS_SRC
 at := strings.index(src, name)
 if at < 0 { return }
 body := src[at + len(name):]
 open := strings.index_byte(body, '{')
 if open < 0 { return }
 body = body[open + 1:]
 close := strings.index_byte(body, '}')
 if close < 0 { return }
 body = body[:close]
 n := 0
 v := 0
 in_num := false
 for k in 0 ..= len(body) {
  ch := u8(',')
  if k < len(body) { ch = body[k] }
  if ch >= '0' && ch <= '9' {
   v = v * 10 + int(ch - '0')
   in_num = true
   if v > 255 { return }
   continue
  }
  if in_num {
   if n >= len(m) { return }
   m[n] = u8(v)
   n += 1
   v = 0
   in_num = false
  }
 }
 return m, n == len(m)
}

credit_mask :: proc(chart: int) -> (^[ICON_N * ICON_N]u8, bool) {
 if g_credit_masks_state == 0 {
  a, aok := parse_mask("MASK_CLAUDE")
  b, bok := parse_mask("MASK_CODEX")
  if aok && bok { g_credit_masks = {a, b}; g_credit_masks_state = 1 } else { g_credit_masks_state = -1 }
 }
 if g_credit_masks_state != 1 { return nil, false }
 if chart == 10 { return &g_credit_masks[0], true }
 if chart == 11 { return &g_credit_masks[1], true }
 return nil, false
}

// Alpha evidence of one non-budget credit icon (Claude credit 10, Codex credit 11).
check_credit_icon :: proc(c: Ctx, px2: []u8, width: int, item: Strip_Expected_Item) -> bool {
 mask, mok := credit_mask(item.chart)
 if !same(c, "strip credit mask source", mok, true) { return false }
 if !item.has_fraction {
  // Absent credit: the unknown cross runs along x + y == 35.
  ok := same(c, "strip credit cross alpha a", px2[(25 * width + item.icon_x + 10) * 4 + 3], u8(255))
  ok &= same(c, "strip credit cross alpha b", px2[(18 * width + item.icon_x + 17) * 4 + 3], u8(255))
  return ok
 }
 want := clamp(item.fraction, 0, 1)
 // Interior = 3x3 minimum of the mask; the unfilled outline is mask - interior.
 // A filled interior pixel reaches the mask alpha, an unfilled one keeps only
 // the outline, so (alpha - outline) / interior is its filled share. Shares are
 // weighted by interior value, matching the bottom-up interior mass.
 total := 0
 weight := 0.0
 ink := 0.0
 for y in 1 ..< ICON_N - 1 {
  for x in 1 ..< ICON_N - 1 {
   lo := 255
   for yy in y - 1 ..= y + 1 { for xx in x - 1 ..= x + 1 { lo = min(lo, int(mask[yy * ICON_N + xx])) } }
   if lo < 100 { continue }
   outline := int(mask[y * ICON_N + x]) - lo
   a := int(px2[(y * width + item.icon_x + x) * 4 + 3])
   share := clamp(f64(a - outline) / f64(lo), 0, 1)
   ink += share * f64(lo)
   weight += f64(lo)
   total += 1
  }
 }
 if !same(c, "strip credit interior pixels", total >= 20, true) { return false }
 got := ink / weight
 name := fmt.tprintf("strip credit arc alpha area %.3f vs %.3f (chart %d)", got, want, item.chart)
 return same(c, name, abs(got - want) <= 0.18, true)
}

// Glyph ink rank for digits: "1" has less ink than "0", which has less than "8".
glyph_rank :: proc(ch: u8) -> int {
 switch ch {
 case '1': return 1
 case '0': return 2
 case '8': return 3
 }
 return 0
}

Glyph_Cell :: struct { ch: u8, ink2, ink1: int }

// Ink per ratio cell, at 2x and in the 1x reduction, against the digits the
// trace implies at those positions.
check_strip_glyphs :: proc(c: Ctx, px2, px1: []u8, width: int, expected_in: Strip_Expected) -> bool {
 expected := expected_in // parameters are not addressable, slicing needs a local
 cells: [128]Glyph_Cell
 n := 0
 ok := true
 w1 := width / 2
 for item in expected.items[:expected.count] {
  if item.ratio_x < 0 { continue }
  if item.icon_x >= 0 {
   // Nothing is drawn between the icon and its label.
   gap := 0
   for y in 0 ..< 36 { for x in item.icon_x + 36 ..< item.ratio_x { gap += int(px2[(y * width + x) * 4 + 3]) } }
   ok &= same(c, "strip ratio gap alpha", gap, 0)
  }
  for k in 0 ..< len(item.ratio) {
   if n >= len(cells) { break }
   x0 := item.ratio_x + 12 * k
   cell := Glyph_Cell{ch = item.ratio[k]}
   margin := 0
   for y in 0 ..< 36 { for x in 0 ..< 12 {
    a := int(px2[(y * width + x0 + x) * 4 + 3])
    if y < 9 || y >= 27 { margin += a } else { cell.ink2 += a }
   }}
   for y in 0 ..< 18 { for x in 0 ..< 6 { cell.ink1 += int(px1[(y * w1 + x0 / 2 + x) * 4 + 3]) } }
   ok &= same(c, fmt.tprintf("strip ratio glyph margin (%c at %d)", cell.ch, x0), margin, 0)
   ok &= same(c, fmt.tprintf("strip ratio glyph ink present (%c at %d)", cell.ch, x0), cell.ink2 > 0 && cell.ink1 > 0, true)
   ok &= same(c, fmt.tprintf("strip ratio glyph 1x reduction (%c at %d)", cell.ch, x0), abs(4 * cell.ink1 - cell.ink2) <= 128, true)
   if cell.ch < 128 {
    if g_glyph_ink2[cell.ch] == 0 { g_glyph_ink2[cell.ch] = cell.ink2 }
    ok &= same(c, fmt.tprintf("strip ratio glyph %c ink catalog", cell.ch), cell.ink2, g_glyph_ink2[cell.ch])
   }
   cells[n] = cell
   n += 1
  }
 }
 for i in 0 ..< n {
  for j in i + 1 ..< n {
   a, b := cells[i], cells[j]
   if a.ch == b.ch {
    ok &= same(c, fmt.tprintf("strip ratio glyph %c ink 2x repeat", a.ch), b.ink2, a.ink2)
    ok &= same(c, fmt.tprintf("strip ratio glyph %c ink 1x repeat", a.ch), b.ink1, a.ink1)
    continue
   }
   ra, rb := glyph_rank(a.ch), glyph_rank(b.ch)
   if ra == 0 || rb == 0 || ra == rb { continue }
   lo, hi := a, b
   if ra > rb { lo, hi = b, a }
   name := fmt.tprintf("strip ratio glyph %c lighter than %c", lo.ch, hi.ch)
   ok &= same(c, fmt.tprintf("%s at 2x", name), lo.ink2 < hi.ink2, true)
   ok &= same(c, fmt.tprintf("%s at 1x", name), lo.ink1 < hi.ink1, true)
  }
 }
 return ok
}
