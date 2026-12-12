//! Platform-independent template tray artwork.
use ai_usage_core::types::{MenuBarStatusEntry, PieChartId, RateLimitProvider};
use std::io::Cursor;
use tiny_skia::{FillRule, Mask, Paint, Path, PathBuilder, Pixmap, Rect, Stroke, Transform};
const N: usize = 36;
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenderedTrayIcon {
    pub rgba: Vec<u8>,
    pub width: u32,
    pub height: u32,
}
#[derive(Debug, Clone)]
pub struct TrayRenderState {
    pub entries: Vec<MenuBarStatusEntry>,
    pub is_usage_unavailable: bool,
    pub has_warnings: bool,
    pub command_error_providers: Vec<RateLimitProvider>,
}
impl PartialEq for TrayRenderState {
    fn eq(&self, b: &Self) -> bool {
        self.is_usage_unavailable == b.is_usage_unavailable
            && self.has_warnings == b.has_warnings
            && self.command_error_providers == b.command_error_providers
            && self.entries.len() == b.entries.len()
            && self.entries.iter().zip(&b.entries).all(|(a, b)| {
                a.id == b.id
                    && a.fraction.map(f64::to_bits) == b.fraction.map(f64::to_bits)
                    && a.show_icon == b.show_icon
                    && a.ratio_label == b.ratio_label
                    && a.is_budget_unset == b.is_budget_unset
                    && a.is_budget_unknown == b.is_budget_unknown
            })
    }
}
impl Eq for TrayRenderState {}
#[derive(Clone)]
pub struct Artwork {
    pub solid: Vec<u8>,
    pub interior: Vec<u8>,
    pub outline: Vec<u8>,
    pub cumulative_interior_by_row: Vec<f64>,
}
impl Artwork {
    fn new(solid: Vec<u8>) -> Self {
        let mut interior = vec![0; N * N];
        for y in 1..N - 1 {
            for x in 1..N - 1 {
                let mut m = 255;
                for yy in y - 1..=y + 1 {
                    for xx in x - 1..=x + 1 {
                        m = m.min(solid[yy * N + xx]);
                    }
                }
                interior[y * N + x] = m;
            }
        }
        let outline = solid
            .iter()
            .zip(&interior)
            .map(|(s, i)| s.saturating_sub(*i))
            .collect();
        let mut rows: Vec<f64> = (0..N)
            .rev()
            .map(|y| {
                interior[y * N..(y + 1) * N]
                    .iter()
                    .map(|v| f64::from(*v))
                    .sum()
            })
            .collect();
        let total: f64 = rows.iter().sum();
        let mut sum = 0.0;
        for row in &mut rows {
            sum += *row;
            *row = if total > 0.0 { sum / total } else { 0.0 };
        }
        Self {
            solid,
            interior,
            outline,
            cumulative_interior_by_row: rows,
        }
    }
    pub fn fill_height_fraction(&self, fraction: f64) -> f64 {
        let f = normalize(fraction);
        if f == 0.0 || f == 1.0 {
            return f;
        }
        let mut prev = 0.0;
        for (i, &v) in self.cumulative_interior_by_row.iter().enumerate() {
            if v >= f {
                return (i as f64 + (f - prev) / (v - prev)) / N as f64;
            }
            prev = v;
        }
        f
    }
    fn render(&self, fraction: Option<f64>) -> Vec<u8> {
        let mut a = self.outline.clone();
        if let Some(f) = fraction {
            let h = self.fill_height_fraction(f) * N as f64;
            for y in 0..N {
                let c = (h - (N - 1 - y) as f64).clamp(0.0, 1.0);
                for x in 0..N {
                    let i = y * N + x;
                    a[i] = a[i].max((f64::from(self.solid[i]) * c).round() as u8);
                }
            }
        } else {
            for y in 4..32 {
                for x in 4..32 {
                    if (x as i32 + y as i32 - 35).abs() <= 1 {
                        a[y * N + x] = 255;
                    }
                }
            }
        }
        a
    }
}
fn normalize(f: f64) -> f64 {
    if f.is_finite() {
        f.clamp(0.0, 1.0)
    } else {
        0.0
    }
}
fn png_art(data: &[u8]) -> Artwork {
    let mut d = png::Decoder::new(Cursor::new(data));
    d.set_transformations(png::Transformations::EXPAND | png::Transformations::STRIP_16);
    let mut r = d.read_info().expect("PNG header");
    let mut b = vec![0; r.output_buffer_size()];
    let info = r.next_frame(&mut b).expect("PNG frame");
    let c = match info.color_type {
        png::ColorType::Rgba => 4,
        png::ColorType::GrayscaleAlpha => 2,
        _ => panic!("PNG alpha"),
    };
    let (w, h) = (info.width as usize, info.height as usize);
    let (mut x0, mut y0, mut x1, mut y1) = (w, h, 0, 0);
    for y in 0..h {
        for x in 0..w {
            if b[(y * w + x) * c + c - 1] > 5 {
                x0 = x0.min(x);
                y0 = y0.min(y);
                x1 = x1.max(x);
                y1 = y1.max(y);
            }
        }
    }
    let mut s = vec![0; N * N];
    for y in 0..N {
        for x in 0..N {
            let mut sum = 0u32;
            for sy in 0..4 {
                for sx in 0..4 {
                    let px = x0 + (x * 4 + sx) * (x1 - x0 + 1) / (N * 4);
                    let py = y0 + (y * 4 + sy) * (y1 - y0 + 1) / (N * 4);
                    sum += u32::from(b[(py * w + px) * c + c - 1]);
                }
            }
            s[y * N + x] = (sum / 16) as u8;
        }
    }
    Artwork::new(s)
}
fn gemini_art() -> Artwork {
    let mut p = PathBuilder::new();
    p.move_to(18.0, 35.0);
    p.cubic_to(21.0, 25.0, 25.0, 21.0, 35.0, 18.0);
    p.cubic_to(25.0, 15.0, 21.0, 11.0, 18.0, 1.0);
    p.cubic_to(15.0, 11.0, 11.0, 15.0, 1.0, 18.0);
    p.cubic_to(11.0, 21.0, 15.0, 25.0, 18.0, 35.0);
    p.close();
    let mut pix = Pixmap::new(36, 36).unwrap();
    let mut paint = Paint::default();
    paint.set_color_rgba8(0, 0, 0, 255);
    pix.fill_path(
        &p.finish().unwrap(),
        &paint,
        FillRule::Winding,
        Transform::identity(),
        None,
    );
    Artwork::new(pix.data().as_chunks::<4>().0.iter().map(|p| p[3]).collect())
}
fn kiro_art() -> Artwork {
    let mut p = PathBuilder::new();
    p.move_to(4.0, 31.0);
    p.line_to(4.0, 17.0);
    p.cubic_to(4.0, 0.0, 32.0, 0.0, 32.0, 17.0);
    p.line_to(32.0, 31.0);
    p.cubic_to(32.0, 34.0, 28.0, 34.0, 26.0, 31.0);
    p.cubic_to(24.0, 34.0, 21.0, 34.0, 18.0, 31.0);
    p.cubic_to(15.0, 34.0, 12.0, 34.0, 10.0, 31.0);
    p.cubic_to(8.0, 34.0, 4.0, 34.0, 4.0, 31.0);
    p.close();
    let mut pix = Pixmap::new(36, 36).unwrap();
    let mut paint = Paint::default();
    paint.set_color_rgba8(0, 0, 0, 255);
    pix.fill_path(
        &p.finish().unwrap(),
        &paint,
        FillRule::Winding,
        Transform::identity(),
        None,
    );
    Artwork::new(pix.data().as_chunks::<4>().0.iter().map(|p| p[3]).collect())
}
fn muse_art() -> Artwork {
    let mut p = PathBuilder::new();
    p.move_to(3.0, 32.0);
    p.line_to(3.0, 5.0);
    p.line_to(11.0, 5.0);
    p.line_to(18.0, 17.0);
    p.line_to(25.0, 5.0);
    p.line_to(33.0, 5.0);
    p.line_to(33.0, 32.0);
    p.line_to(25.0, 32.0);
    p.line_to(25.0, 18.0);
    p.line_to(18.0, 29.0);
    p.line_to(11.0, 18.0);
    p.line_to(11.0, 32.0);
    p.close();
    let mut pix = Pixmap::new(36, 36).unwrap();
    let mut paint = Paint::default();
    paint.set_color_rgba8(0, 0, 0, 255);
    pix.fill_path(
        &p.finish().unwrap(),
        &paint,
        FillRule::Winding,
        Transform::identity(),
        None,
    );
    Artwork::new(pix.data().as_chunks::<4>().0.iter().map(|p| p[3]).collect())
}
pub struct TrayIconRenderer {
    pub claude: Artwork,
    pub codex: Artwork,
    pub gemini: Artwork,
    pub kiro: Artwork,
    pub muse: Artwork,
    warning_mask: Vec<u8>,
}
impl Default for TrayIconRenderer {
    fn default() -> Self {
        Self::new()
    }
}
impl TrayIconRenderer {
    pub fn new() -> Self {
        Self {
            claude: png_art(include_bytes!("../assets/claude-template.png")),
            codex: png_art(include_bytes!("../assets/chatgpt-template.png")),
            gemini: gemini_art(),
            kiro: kiro_art(),
            muse: muse_art(),
            warning_mask: render_warning_mask(),
        }
    }
    pub fn render_strip(&self, state: &TrayRenderState) -> Option<RenderedTrayIcon> {
        let mut entries: Vec<_> = state
            .entries
            .iter()
            .filter(|e| e.show_icon || e.ratio_label.is_some())
            .collect();
        entries.sort_by_key(|e| PieChartId::ALL.iter().position(|id| *id == e.id).unwrap());
        let width = entries
            .iter()
            .map(|e| {
                usize::from(e.show_icon) * N
                    + e.ratio_label
                        .as_ref()
                        .map_or(0, |s| 6 + s.chars().count() * 12)
            })
            .sum::<usize>()
            + entries.len().saturating_sub(1) * 14;
        if width == 0 {
            return None;
        }
        let mut rgba = vec![0; width * N * 4];
        let mut x = 0;
        for e in entries {
            if e.show_icon {
                let alpha_owned;
                let alpha: &[u8] = if e.id == PieChartId::Budget {
                    if state.is_usage_unavailable || state.has_warnings {
                        &self.warning_mask
                    } else {
                        alpha_owned = budget(e);
                        &alpha_owned
                    }
                } else {
                    let provider = e.id.provider();
                    let mut rendered = match provider {
                        Some(RateLimitProvider::Claude) => &self.claude,
                        Some(RateLimitProvider::Gemini) => &self.gemini,
                        Some(RateLimitProvider::Kiro) => &self.kiro,
                        Some(RateLimitProvider::Muse) => &self.muse,
                        _ => &self.codex,
                    }
                    .render(e.fraction);
                    if let Some(p) = provider {
                        if state.command_error_providers.contains(&p) {
                            overlay_exclamation_badge(&mut rendered);
                        }
                    }
                    alpha_owned = rendered;
                    &alpha_owned
                };
                for y in 0..N {
                    for col in 0..N {
                        rgba[(y * width + x + col) * 4 + 3] = alpha[y * N + col];
                    }
                }
                x += N;
            }
            if let Some(label) = &e.ratio_label {
                x += 6;
                for ch in label.chars() {
                    glyph(&mut rgba, width, x, ch);
                    x += 12;
                }
            }
            x += 14;
        }
        Some(RenderedTrayIcon {
            rgba,
            width: width as u32,
            height: N as u32,
        })
    }
}
/// Overlays a crisp `!` badge in the bottom-right corner of a 36x36 provider icon
/// with a transparent knockout halo so it remains readable over filled or outline artwork.
fn overlay_exclamation_badge(alpha: &mut [u8]) {
    let cx = 29.0_f64;
    let stem_top = 14.0_f64;
    let stem_bot = 24.0_f64;
    let stem_hw = 2.0_f64;
    let dot_cy = 31.5_f64;
    let dot_r = 2.1_f64;
    let halo = 2.4_f64;

    let dist_to_stem = |px: f64, py: f64| -> f64 {
        let dx = (px - cx).abs();
        let dy = if py < stem_top {
            stem_top - py
        } else if py > stem_bot {
            py - stem_bot
        } else {
            0.0
        };
        (dx * dx + dy * dy).sqrt() - stem_hw
    };
    let dist_to_dot =
        |px: f64, py: f64| -> f64 { ((px - cx).powi(2) + (py - dot_cy).powi(2)).sqrt() - dot_r };

    for y in 10..N {
        for x in 22..N {
            let mut in_glyph = 0.0_f64;
            let mut in_halo = 0.0_f64;
            for sy in 0..4 {
                for sx in 0..4 {
                    let px = x as f64 + (sx as f64 + 0.5) / 4.0;
                    let py = y as f64 + (sy as f64 + 0.5) / 4.0;
                    let d = dist_to_stem(px, py).min(dist_to_dot(px, py));
                    if d <= 0.0 {
                        in_glyph += 1.0;
                    } else if d <= halo {
                        in_halo += 1.0;
                    }
                }
            }
            if in_glyph > 0.0 || in_halo > 0.0 {
                let clear_frac = ((in_glyph + in_halo) / 16.0).clamp(0.0, 1.0);
                let base = f64::from(alpha[y * N + x]) * (1.0 - clear_frac);
                let glyph_a = (in_glyph / 16.0) * 255.0;
                alpha[y * N + x] = base.max(glyph_a).round().clamp(0.0, 255.0) as u8;
            }
        }
    }
}

fn render_warning_mask() -> Vec<u8> {
    let mut out = vec![0; N * N];
    for y in 0..N {
        for x in 0..N {
            let mut sum = 0.0;
            for sy in 0..4 {
                for sx in 0..4 {
                    let px = x as f64 + (sx as f64 + 0.5) / 4.0;
                    let py = y as f64 + (sy as f64 + 0.5) / 4.0;
                    let edge = |ax: f64, ay: f64, bx: f64, by: f64| {
                        let dx = bx - ax;
                        let dy = by - ay;
                        let t = (((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy))
                            .clamp(0.0, 1.0);
                        ((px - ax - t * dx).powi(2) + (py - ay - t * dy).powi(2)).sqrt() < 1.5
                    };
                    if edge(18.0, 3.0, 34.0, 33.0)
                        || edge(34.0, 33.0, 2.0, 33.0)
                        || edge(2.0, 33.0, 18.0, 3.0)
                        || (px - 18.0).abs() < 1.6 && (15.0..26.0).contains(&py)
                        || (px - 18.0).abs() < 1.8 && (28.0..32.0).contains(&py)
                    {
                        sum += 1.0;
                    }
                }
            }
            out[y * N + x] = (sum / 16.0 * 255.0_f64).round() as u8;
        }
    }
    out
}

fn budget(e: &MenuBarStatusEntry) -> Vec<u8> {
    let f = if e.is_budget_unset {
        0.0
    } else if e.is_budget_unknown {
        0.25
    } else {
        normalize(e.fraction.unwrap_or(0.0))
    };
    let mut out = vec![0; N * N];
    for y in 0..N {
        for x in 0..N {
            let mut sum = 0.0;
            for sy in 0..4 {
                for sx in 0..4 {
                    let px = x as f64 + (sx as f64 + 0.5) / 4.0;
                    let py = y as f64 + (sy as f64 + 0.5) / 4.0;
                    let dx = px - 18.0;
                    let dy = py - 18.0;
                    if dx * dx + dy * dy <= 196.0 {
                        let angle =
                            dx.atan2(-dy).rem_euclid(std::f64::consts::TAU) / std::f64::consts::TAU;
                        sum += if angle < f
                            || e.is_budget_unset && dx.abs() < 1.5 && dy.abs() < 10.0
                        {
                            1.0
                        } else {
                            0.35
                        };
                    }
                }
            }
            out[y * N + x] = (sum / 16.0 * 255.0_f64).round() as u8;
        }
    }
    out
}
fn glyph(rgba: &mut [u8], width: usize, x: usize, ch: char) {
    let rows: [u8; 7] = match ch {
        '0' => [14, 17, 19, 21, 25, 17, 14],
        '1' => [4, 12, 4, 4, 4, 4, 14],
        '2' => [14, 17, 1, 2, 4, 8, 31],
        '3' => [30, 1, 1, 14, 1, 1, 30],
        '4' => [2, 6, 10, 18, 31, 2, 2],
        '5' => [31, 16, 16, 30, 1, 1, 30],
        '6' => [14, 16, 16, 30, 17, 17, 14],
        '7' => [31, 1, 2, 4, 8, 8, 8],
        '8' => [14, 17, 17, 14, 17, 17, 14],
        '9' => [14, 17, 17, 15, 1, 1, 14],
        '%' => [17, 2, 4, 8, 17, 0, 0],
        '-' => [0, 0, 0, 31, 0, 0, 0],
        '.' => [0, 0, 0, 0, 0, 12, 12],
        _ => [0; 7],
    };
    for (y, row) in rows.iter().enumerate() {
        for col in 0..5 {
            if row & (1 << (4 - col)) != 0 {
                for dy in 0..2 {
                    for dx in 0..2 {
                        rgba[((10 + y * 2 + dy) * width + x + col * 2 + dx) * 4 + 3] = 255;
                    }
                }
            }
        }
    }
}
#[derive(Default)]
pub struct TrayPresentationDedup {
    icon: Option<TrayRenderState>,
    title: Option<String>,
    tooltip: Option<String>,
}
impl TrayPresentationDedup {
    pub fn update_icon(&mut self, v: &TrayRenderState) -> bool {
        if self.icon.as_ref() == Some(v) {
            false
        } else {
            self.icon = Some(v.clone());
            true
        }
    }
    pub fn update_title(&mut self, v: &str) -> bool {
        if self.title.as_deref() == Some(v) {
            false
        } else {
            self.title = Some(v.to_owned());
            true
        }
    }
    pub fn update_tooltip(&mut self, v: &str) -> bool {
        if self.tooltip.as_deref() == Some(v) {
            false
        } else {
            self.tooltip = Some(v.to_owned());
            true
        }
    }
}

pub const MENU_USAGE_BAR_WIDTH: u32 = 220;
pub const MENU_USAGE_BAR_HEIGHT: u32 = 36;

/// Returns `(r, g, b)` color for a remaining-quota percentage bar:
/// - `<= 15%`: red
/// - `<= 35%`: yellow
/// - `<= 65%`: green-yellow
/// - `> 65%`: green
pub fn usage_bar_color(remaining_percent: f64) -> (u8, u8, u8) {
    let pct = if remaining_percent.is_finite() {
        remaining_percent.clamp(0.0, 100.0)
    } else {
        0.0
    };
    if pct <= 15.0 {
        (239, 68, 68)
    } else if pct <= 35.0 {
        (234, 179, 8)
    } else if pct <= 65.0 {
        (132, 204, 22)
    } else {
        (34, 197, 94)
    }
}

fn rounded_rect_path(x: f32, y: f32, w: f32, h: f32, radius: f32) -> Option<Path> {
    let r = radius.min(w * 0.5).min(h * 0.5);
    if w <= 0.0 || h <= 0.0 {
        return None;
    }
    let k = r * 0.552_284_8;
    let x1 = x + w;
    let y1 = y + h;
    let mut pb = PathBuilder::new();
    pb.move_to(x + r, y);
    pb.line_to(x1 - r, y);
    pb.cubic_to(x1 - r + k, y, x1, y + r - k, x1, y + r);
    pb.line_to(x1, y1 - r);
    pb.cubic_to(x1, y1 - r + k, x1 - r + k, y1, x1 - r, y1);
    pb.line_to(x + r, y1);
    pb.cubic_to(x + r - k, y1, x, y1 - r + k, x, y1 - r);
    pb.line_to(x, y + r);
    pb.cubic_to(x, y + r - k, x + r - k, y, x + r, y);
    pb.close();
    pb.finish()
}

/// Renders a colored horizontal usage bar icon (220x36 px @2x -> 110x18 pt in macOS tray menus).
pub fn render_usage_bar_icon(used_percent: Option<f64>) -> RenderedTrayIcon {
    let mut pix = Pixmap::new(MENU_USAGE_BAR_WIDTH, MENU_USAGE_BAR_HEIGHT).expect("bar pixmap");
    let bar_x = 1.0_f32;
    let bar_y = 10.0_f32;
    let bar_w = (MENU_USAGE_BAR_WIDTH as f32) - 2.0;
    let bar_h = 16.0_f32;
    let radius = bar_h * 0.5;

    let track_path = rounded_rect_path(bar_x, bar_y, bar_w, bar_h, radius).expect("track path");

    // Neutral translucent track so it reads cleanly in both Light and Dark macOS menus.
    let mut track_paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    track_paint.set_color_rgba8(128, 128, 128, 72);
    pix.fill_path(
        &track_path,
        &track_paint,
        FillRule::Winding,
        Transform::identity(),
        None,
    );

    if let Some(pct) = used_percent.filter(|v| v.is_finite()) {
        let fraction = (pct / 100.0).clamp(0.0, 1.0);
        if fraction > 0.0 {
            let mut clip_mask =
                Mask::new(MENU_USAGE_BAR_WIDTH, MENU_USAGE_BAR_HEIGHT).expect("clip mask");
            clip_mask.fill_path(&track_path, FillRule::Winding, true, Transform::identity());

            let fill_w = ((bar_w as f64) * fraction).clamp(6.0, bar_w as f64) as f32;
            let (r, g, b) = usage_bar_color(pct);
            let mut fill_paint = Paint {
                anti_alias: true,
                ..Paint::default()
            };
            fill_paint.set_color_rgba8(r, g, b, 255);
            if let Some(rect) = Rect::from_xywh(bar_x, bar_y, fill_w, bar_h) {
                let fill_path =
                    rounded_rect_path(bar_x, bar_y, fill_w, bar_h, (fill_w * 0.5).min(radius))
                        .unwrap_or_else(|| PathBuilder::from_rect(rect));
                pix.fill_path(
                    &fill_path,
                    &fill_paint,
                    FillRule::Winding,
                    Transform::identity(),
                    Some(&clip_mask),
                );
            }
        }
    }

    // Subtle border over track + fill for crisp edge definition.
    let mut border_paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    border_paint.set_color_rgba8(128, 128, 128, 130);
    let stroke = Stroke {
        width: 1.5,
        ..Stroke::default()
    };
    pix.stroke_path(
        &track_path,
        &border_paint,
        &stroke,
        Transform::identity(),
        None,
    );

    // Unpremultiply RGBA from tiny-skia for straight-alpha PNG encoding in muda/Tauri.
    let mut rgba = Vec::with_capacity(pix.data().len());
    for px in pix.data().as_chunks::<4>().0 {
        let a = px[3];
        if a == 0 {
            rgba.extend_from_slice(&[0, 0, 0, 0]);
        } else if a == 255 {
            rgba.extend_from_slice(px);
        } else {
            let a_u16 = u16::from(a);
            let unpremul = |c: u8| ((u16::from(c) * 255 + a_u16 / 2) / a_u16).min(255) as u8;
            rgba.extend_from_slice(&[unpremul(px[0]), unpremul(px[1]), unpremul(px[2]), a]);
        }
    }

    RenderedTrayIcon {
        rgba,
        width: MENU_USAGE_BAR_WIDTH,
        height: MENU_USAGE_BAR_HEIGHT,
    }
}
