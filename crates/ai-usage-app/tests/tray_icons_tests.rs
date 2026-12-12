use ai_usage_core::types::{MenuBarStatusEntry, PieChartId, RateLimitProvider};
use ai_usage_gauge_app::tray_icons::{TrayIconRenderer, TrayPresentationDedup, TrayRenderState};
fn entry(id: PieChartId, fraction: Option<f64>) -> MenuBarStatusEntry {
    MenuBarStatusEntry {
        id,
        fraction,
        show_icon: true,
        ratio_label: None,
        is_budget_unset: false,
        is_budget_unknown: false,
    }
}
fn state(entries: Vec<MenuBarStatusEntry>) -> TrayRenderState {
    TrayRenderState {
        entries,
        is_usage_unavailable: false,
        has_warnings: false,
        command_error_providers: vec![],
    }
}
#[test]
fn assets_and_masks() {
    for (bytes, size) in [
        (
            include_bytes!("../assets/claude-template.png").as_slice(),
            72,
        ),
        (
            include_bytes!("../assets/chatgpt-template.png").as_slice(),
            36,
        ),
    ] {
        let reader = png::Decoder::new(std::io::Cursor::new(bytes))
            .read_info()
            .unwrap();
        assert_eq!((reader.info().width, reader.info().height), (size, size));
    }
    let r = TrayIconRenderer::new();
    for a in [&r.claude, &r.codex, &r.gemini, &r.kiro, &r.muse] {
        assert!(a.solid.iter().any(|v| *v > 0));
        assert!(a.interior.iter().any(|v| *v > 0));
        assert!(a.outline.iter().any(|v| *v > 0));
        assert!(a
            .cumulative_interior_by_row
            .windows(2)
            .all(|w| w[0] <= w[1]));
    }
}
#[test]
fn area_fill_and_unavailable() {
    let r = TrayIconRenderer::new();
    assert!(r.gemini.fill_height_fraction(0.05) > 0.15);
    assert_eq!(r.gemini.fill_height_fraction(0.0), 0.0);
    assert_eq!(r.gemini.fill_height_fraction(1.0), 1.0);
    for id in [
        PieChartId::Gemini5h,
        PieChartId::KiroCredit,
        PieChartId::Muse5h,
    ] {
        let draw = |f| r.render_strip(&state(vec![entry(id, f)])).unwrap();
        let mut prev = 0;
        for f in [0.0, 0.05, 0.5, 1.0] {
            let img = draw(Some(f));
            assert!(img
                .rgba
                .as_chunks::<4>()
                .0
                .iter()
                .all(|p| p[..3] == [0, 0, 0]));
            let sum: usize = img
                .rgba
                .as_chunks::<4>()
                .0
                .iter()
                .map(|p| p[3] as usize)
                .sum();
            assert!(sum >= prev);
            prev = sum;
        }
        assert_ne!(draw(None), draw(Some(0.0)));
    }
}
#[test]
fn budget_variants_and_warning() {
    let r = TrayIconRenderer::new();
    let mut images = Vec::new();
    for f in [0.0, 0.5, 1.0] {
        images.push(
            r.render_strip(&state(vec![entry(PieChartId::Budget, Some(f))]))
                .unwrap(),
        );
    }
    let mut e = entry(PieChartId::Budget, None);
    e.is_budget_unknown = true;
    images.push(r.render_strip(&state(vec![e.clone()])).unwrap());
    e.is_budget_unknown = false;
    e.is_budget_unset = true;
    images.push(r.render_strip(&state(vec![e])).unwrap());
    let mut s = state(vec![entry(PieChartId::Budget, None)]);
    s.has_warnings = true;
    images.push(r.render_strip(&s).unwrap());
    for (i, a) in images.iter().enumerate() {
        assert_eq!((a.width, a.height), (36, 36));
        assert!(a.rgba.iter().any(|v| *v > 0));
        for b in &images[i + 1..] {
            assert_ne!(a, b);
        }
    }
    s.has_warnings = false;
    s.is_usage_unavailable = true;
    assert_eq!(r.render_strip(&s).unwrap(), *images.last().unwrap());
}
#[test]
fn layout_and_dedup() {
    let r = TrayIconRenderer::new();
    assert!(r.render_strip(&state(vec![])).is_none());
    let mut a = entry(PieChartId::Claude5h, Some(0.45));
    a.ratio_label = Some("45%".into());
    let mut b = entry(PieChartId::Budget, None);
    b.show_icon = false;
    b.ratio_label = Some("--".into());
    let s = state(vec![a, b]);
    let image = r.render_strip(&s).unwrap();
    assert_eq!((image.width, image.height), (6 + 24 + 14 + 36 + 6 + 36, 36));
    for range in [6..30, 86..122] {
        assert!((0..36).any(|y| range
            .clone()
            .any(|x| image.rgba[(y * image.width as usize + x) * 4 + 3] > 0)));
    }
    // Ratio glyph strokes are fully opaque (alpha == 255), never semi-transparent 192.
    assert!((0..36).all(|y| (86..122).all(|x| {
        let a = image.rgba[(y * image.width as usize + x) * 4 + 3];
        a == 0 || a == 255
    })));
    let mut d = TrayPresentationDedup::default();
    assert!(d.update_icon(&s));
    assert!(!d.update_icon(&s));
    let mut t = s.clone();
    t.has_warnings = true;
    assert!(d.update_icon(&t));
    assert!(d.update_title("$1"));
    assert!(!d.update_title("$1"));
    assert!(d.update_title("$2"));
    assert!(d.update_tooltip("ok"));
    assert!(!d.update_tooltip("ok"));
    assert!(d.update_tooltip("new"));
}

#[test]
fn fractional_budget_label_draws_decimal_point() {
    let mut budget = entry(PieChartId::Budget, None);
    budget.show_icon = false;
    budget.ratio_label = Some("12.5%".into());
    let image = TrayIconRenderer::new()
        .render_strip(&state(vec![budget]))
        .unwrap();
    assert_eq!((image.width, image.height), (66, 36));
    assert!(image
        .rgba
        .as_chunks::<4>()
        .0
        .iter()
        .all(|pixel| pixel[..3] == [0, 0, 0]));
    assert!((0..36).any(|y| (30..42).any(|x| image.rgba[(y * 66 + x) * 4 + 3] > 0)));
}

#[test]
fn menu_usage_bar_renders_colored_fill_by_threshold_and_monotonic_width() {
    use ai_usage_gauge_app::tray_icons::{
        render_usage_bar_icon, usage_bar_color, MENU_USAGE_BAR_HEIGHT, MENU_USAGE_BAR_WIDTH,
    };

    const RED: (u8, u8, u8) = (239, 68, 68);
    const YELLOW: (u8, u8, u8) = (234, 179, 8);
    const GREEN_YELLOW: (u8, u8, u8) = (132, 204, 22);
    const GREEN: (u8, u8, u8) = (34, 197, 94);

    assert_eq!(usage_bar_color(0.0), RED);
    assert_eq!(usage_bar_color(15.0), RED);
    assert_eq!(usage_bar_color(15.1), YELLOW);
    assert_eq!(usage_bar_color(35.0), YELLOW);
    assert_eq!(usage_bar_color(35.1), GREEN_YELLOW);
    assert_eq!(usage_bar_color(65.0), GREEN_YELLOW);
    assert_eq!(usage_bar_color(65.1), GREEN);
    assert_eq!(usage_bar_color(100.0), GREEN);

    let count_colored = |rgba: &[u8], target: (u8, u8, u8)| -> usize {
        rgba.as_chunks::<4>()
            .0
            .iter()
            .filter(|px| px[3] > 200 && (px[0], px[1], px[2]) == target)
            .count()
    };

    let unavailable = render_usage_bar_icon(None);
    assert_eq!(
        (unavailable.width, unavailable.height),
        (MENU_USAGE_BAR_WIDTH, MENU_USAGE_BAR_HEIGHT)
    );
    for color in [RED, YELLOW, GREEN_YELLOW, GREEN] {
        assert_eq!(count_colored(&unavailable.rgba, color), 0);
    }

    let pct_10 = render_usage_bar_icon(Some(10.0));
    let pct_30 = render_usage_bar_icon(Some(30.0));
    let pct_55 = render_usage_bar_icon(Some(55.0));
    let pct_85 = render_usage_bar_icon(Some(85.0));

    let c10 = count_colored(&pct_10.rgba, RED);
    let c30 = count_colored(&pct_30.rgba, YELLOW);
    let c55 = count_colored(&pct_55.rgba, GREEN_YELLOW);
    let c85 = count_colored(&pct_85.rgba, GREEN);

    assert!(c10 > 0);
    assert!(c30 > c10);
    assert!(c55 > c30);
    assert!(c85 > c55);
}

#[test]
fn provider_icon_overlays_exclamation_badge_on_command_error() {
    let r = TrayIconRenderer::new();
    let base_unavailable = state(vec![entry(PieChartId::GeminiWeekly, None)]);
    let mut cmd_err = state(vec![entry(PieChartId::GeminiWeekly, Some(0.5))]);
    cmd_err.command_error_providers = vec![RateLimitProvider::Gemini];
    let normal = state(vec![entry(PieChartId::GeminiWeekly, Some(0.5))]);

    let img_unavail = r.render_strip(&base_unavailable).unwrap();
    let img_normal = r.render_strip(&normal).unwrap();
    let img_err = r.render_strip(&cmd_err).unwrap();

    // Command error icon is visually distinct from both normal and unavailable icons.
    assert_ne!(img_err.rgba, img_normal.rgba);
    assert_ne!(img_err.rgba, img_unavail.rgba);

    // Exclamation stem (29, 20) and dot (29, 31) are solid; gap between them (29, 28) is cleared.
    let alpha_at = |x: usize, y: usize| img_err.rgba[(y * img_err.width as usize + x) * 4 + 3];
    assert_eq!(alpha_at(29, 20), 255);
    assert_eq!(alpha_at(29, 31), 255);
    assert_eq!(alpha_at(29, 28), 0);

    // Dedup detects command_error_providers changes.
    let mut dedup = TrayPresentationDedup::default();
    assert!(dedup.update_icon(&normal));
    assert!(!dedup.update_icon(&normal));
    assert!(dedup.update_icon(&cmd_err));
}
