use gpui::{hsla, Hsla};

use ai_usage_core::types::ChartColors;

use crate::dashboard_model::StackBy;

pub fn hex_to_hsla(hex: &str) -> Option<Hsla> {
    let clean = hex.trim().trim_start_matches('#');
    if clean.len() != 6 {
        return None;
    }
    let r = u8::from_str_radix(&clean[0..2], 16).ok()? as f32 / 255.0;
    let g = u8::from_str_radix(&clean[2..4], 16).ok()? as f32 / 255.0;
    let b = u8::from_str_radix(&clean[4..6], 16).ok()? as f32 / 255.0;
    let (max, min) = (r.max(g).max(b), r.min(g).min(b));
    let delta = max - min;
    let l = (max + min) * 0.5;
    let s = if delta == 0.0 {
        0.0
    } else {
        delta / (1.0 - (2.0 * l - 1.0).abs())
    };
    let mut h = if delta == 0.0 {
        0.0
    } else if (max - r).abs() < f32::EPSILON {
        (((g - b) / delta) % 6.0) / 6.0
    } else if (max - g).abs() < f32::EPSILON {
        (((b - r) / delta) + 2.0) / 6.0
    } else {
        (((r - g) / delta) + 4.0) / 6.0
    };
    if h < 0.0 {
        h += 1.0;
    }
    Some(hsla(h, s, l, 1.0))
}

fn splitmix_hash64(input: &str) -> u64 {
    let mut h = input.bytes().fold(0xcbf29ce484222325u64, |acc, b| {
        (acc ^ u64::from(b)).wrapping_mul(0x100000001b3)
    });
    h = (h ^ (h >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
    h = (h ^ (h >> 27)).wrapping_mul(0x94d049bb133111eb);
    h ^ (h >> 31)
}

pub fn infer_vendor_family(model: &str) -> String {
    let lower = model.trim().to_ascii_lowercase();
    if let Some((prefix, _)) = lower.split_once('/') {
        let p = prefix.trim();
        if !p.is_empty() {
            return p.to_owned();
        }
    }
    if lower.starts_with("claude") || lower.contains("anthropic") {
        return "anthropic".to_owned();
    }
    if lower.starts_with("gpt")
        || lower.starts_with("codex")
        || lower.starts_with("o1")
        || lower.starts_with("o3")
        || lower.starts_with("o4")
        || lower.contains("openai")
    {
        return "openai".to_owned();
    }
    if lower.starts_with("gemini") || lower.starts_with("gemma") || lower.contains("google") {
        return "google".to_owned();
    }
    if lower.starts_with("muse") || lower.starts_with("llama") || lower.contains("meta") {
        return "meta".to_owned();
    }
    if lower.starts_with("kiro")
        || lower.starts_with("nova")
        || lower.starts_with("titan")
        || lower.contains("amazon")
    {
        return "amazon".to_owned();
    }
    if lower.starts_with("deepseek") {
        return "deepseek".to_owned();
    }
    if lower.starts_with("qwen") {
        return "alibaba".to_owned();
    }
    if lower.starts_with("mistral") || lower.starts_with("codestral") {
        return "mistral".to_owned();
    }
    if lower.starts_with("grok") {
        return "xai".to_owned();
    }
    lower
        .split(['-', '_', ':'])
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or("other")
        .to_owned()
}

fn vendor_base_hue(vendor: &str) -> f32 {
    match vendor {
        "anthropic" => 0.055, // coral / terracotta orange
        "amazon" => 0.135,    // golden amber
        "openai" => 0.430,    // emerald / teal green
        "deepseek" => 0.515,  // cyan
        "google" => 0.595,    // azure / cobalt blue
        "xai" => 0.675,       // indigo
        "meta" => 0.765,      // violet / purple
        "alibaba" => 0.895,   // magenta / rose
        "mistral" => 0.975,   // crimson
        other => ((splitmix_hash64(other) & 0xffff) as f32) / 65536.0,
    }
}

pub fn deterministic_series_color(
    key: &str,
    stack_by: StackBy,
    colors: &ChartColors,
    is_dark: bool,
) -> Hsla {
    let scheme = if is_dark { &colors.dark } else { &colors.light };
    let configured = match stack_by {
        StackBy::Machine => scheme.machines.get(key),
        StackBy::Model => scheme.models.get(key),
        StackBy::Effort => {
            let base = key.split_once(" (").map_or(key, |(m, _)| m);
            scheme.models.get(key).or_else(|| scheme.models.get(base))
        }
        StackBy::Directory => None,
    };
    if let Some(color) = configured.and_then(|h| hex_to_hsla(h)) {
        return color;
    }

    let (base_key, effort_shift) = if stack_by == StackBy::Effort {
        match key.split_once(" (") {
            Some((m, rest)) => {
                let shift = match rest.trim_end_matches(')') {
                    "low" | "minimal" => -0.07f32,
                    "medium" => 0.0,
                    "high" => 0.06,
                    _ => 0.11,
                };
                (m, shift)
            }
            None => (key, 0.0),
        }
    } else {
        (key, 0.0)
    };

    if matches!(stack_by, StackBy::Model | StackBy::Effort) {
        let vendor = infer_vendor_family(base_key);
        let vendor_h = vendor_base_hue(&vendor);
        let model_hash = splitmix_hash64(base_key);
        // Subtle hue offset (±0.038 = ±13.7 deg) keeps same-vendor models in one color family.
        let hue_delta = (((model_hash & 0xffff) as f32) / 65535.0 - 0.5) * 0.076;
        let h = (vendor_h + hue_delta).rem_euclid(1.0);
        let s = 0.58 + (((model_hash >> 16) & 0xff) as f32 / 255.0) * 0.26;
        let base_l = if is_dark { 0.50 } else { 0.34 };
        let l = (base_l + (((model_hash >> 24) & 0xff) as f32 / 255.0) * 0.18 + effort_shift)
            .clamp(0.28, 0.74);
        return hsla(h, s, l, 1.0);
    }

    let h64 = splitmix_hash64(base_key);
    let h = ((h64 & 0xffff) as f32) / 65536.0;
    let s = 0.60 + (((h64 >> 16) & 0xff) as f32 / 255.0) * 0.22;
    let base_l = if is_dark { 0.54 } else { 0.38 };
    let l = (base_l + (((h64 >> 24) & 0xff) as f32 / 255.0) * 0.12).clamp(0.30, 0.74);
    hsla(h, s, l, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn circular_hue_dist(a: f32, b: f32) -> f32 {
        let d = (a - b).abs();
        d.min(1.0 - d)
    }

    #[test]
    fn same_vendor_models_share_color_family_with_distinct_shades() {
        let colors = ChartColors::default();
        let g_pro = deterministic_series_color("gemini-2.5-pro", StackBy::Model, &colors, true);
        let g_flash = deterministic_series_color("gemini-2.5-flash", StackBy::Model, &colors, true);
        assert_ne!(g_pro, g_flash);
        assert!(
            circular_hue_dist(g_pro.h, g_flash.h) <= 0.08,
            "expected same-vendor Gemini hues to stay close: {} vs {}",
            g_pro.h,
            g_flash.h
        );

        let c_opus = deterministic_series_color("claude-opus-4-6", StackBy::Model, &colors, true);
        let c_sonnet =
            deterministic_series_color("claude-sonnet-4-6", StackBy::Model, &colors, true);
        assert_ne!(c_opus, c_sonnet);
        assert!(circular_hue_dist(c_opus.h, c_sonnet.h) <= 0.08);
        assert!(
            circular_hue_dist(c_opus.h, g_pro.h) >= 0.25,
            "Claude and Gemini must be in distinct color families: {} vs {}",
            c_opus.h,
            g_pro.h
        );

        let custom_a =
            deterministic_series_color("acme/model-alpha", StackBy::Model, &colors, true);
        let custom_b = deterministic_series_color("acme/model-beta", StackBy::Model, &colors, true);
        assert_ne!(custom_a, custom_b);
        assert!(circular_hue_dist(custom_a.h, custom_b.h) <= 0.08);
    }
}
