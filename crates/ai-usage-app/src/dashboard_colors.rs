use emaki_gpui::kit::charts::{deterministic_key_color, deterministic_vendor_model_color};
pub use emaki_gpui::kit::charts::{hex_to_hsla, infer_vendor_family};
use gpui::Hsla;

use ai_usage_core::types::ChartColors;

use crate::dashboard_model::StackBy;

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
                    "low" | "minimal" => -0.07_f32,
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
        return deterministic_vendor_model_color(base_key, effort_shift, is_dark);
    }

    deterministic_key_color(base_key, is_dark)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn circular_hue_dist(a: f32, b: f32) -> f32 {
        let d = (a - b).abs();
        d.min(1.0 - d)
    }

    #[test]
    fn series_color_maps_vendor_families_effort_shifts_and_overrides() {
        let mut colors = ChartColors::default();
        let g_pro = deterministic_series_color("gemini-2.5-pro", StackBy::Model, &colors, true);
        let c_opus = deterministic_series_color("claude-opus-4-6", StackBy::Model, &colors, true);
        assert!(circular_hue_dist(c_opus.h, g_pro.h) >= 0.25);

        let low =
            deterministic_series_color("claude-opus-4-6 (low)", StackBy::Effort, &colors, true);
        let high =
            deterministic_series_color("claude-opus-4-6 (high)", StackBy::Effort, &colors, true);
        assert_eq!(low.h, high.h);
        assert!(high.l > low.l);

        colors
            .dark
            .models
            .insert("claude-opus-4-6".to_owned(), "#ff3366".to_owned());
        assert_eq!(
            deterministic_series_color("claude-opus-4-6", StackBy::Model, &colors, true),
            hex_to_hsla("#ff3366").expect("hex")
        );
    }
}
