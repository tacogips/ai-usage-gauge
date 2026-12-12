use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

use emaki_gpui::kit::bento::{bento_card, BentoTheme};
use emaki_gpui::kit::icon_button::{tooltip_view, IconTheme};
use gpui::prelude::*;
use gpui::{
    canvas, div, hsla, point, px, AnyElement, Context, Div, FontWeight, Hsla, MouseButton,
    PathBuilder, SharedString, Window,
};
use serde::{Deserialize, Serialize};

use ai_usage_core::paths::AppPaths;

use crate::ui::dashboard::DashboardView;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DashboardSectionId {
    Overview,
    Subscription,
    Chart,
    Machines,
    Directories,
}

impl DashboardSectionId {
    pub const ALL: [Self; 5] = [
        Self::Overview,
        Self::Subscription,
        Self::Chart,
        Self::Machines,
        Self::Directories,
    ];

    pub fn as_usize(self) -> usize {
        match self {
            Self::Overview => 0,
            Self::Subscription => 1,
            Self::Chart => 2,
            Self::Machines => 3,
            Self::Directories => 4,
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Overview => "Overview (KPIs)",
            Self::Subscription => "Subscription Usage",
            Self::Chart => "Usage Over Time",
            Self::Machines => "Machines",
            Self::Directories => "Directories",
        }
    }

    pub fn description(self) -> &'static str {
        match self {
            Self::Overview => "Total cost, budget gauge, total tokens, and sessions",
            Self::Subscription => "Weekly and 5h quotas across Claude, Codex, Gemini, Muse, Kiro",
            Self::Chart => "Interactive stacked usage bar chart",
            Self::Machines => "Per-machine health and spending breakdown",
            Self::Directories => "Per-directory spending breakdown",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DropPlacement {
    BeforeRowOf(DashboardSectionId),
    AfterRowOf(DashboardSectionId),
    LeftOf(DashboardSectionId),
    RightOf(DashboardSectionId),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DragDropPreview {
    pub dragged: DashboardSectionId,
    pub placement: DropPlacement,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DashboardLayoutPrefs {
    #[serde(default)]
    pub rows: Vec<Vec<DashboardSectionId>>,
    #[serde(default)]
    pub hidden: BTreeSet<DashboardSectionId>,
}

impl Default for DashboardLayoutPrefs {
    fn default() -> Self {
        Self {
            rows: DashboardSectionId::ALL
                .into_iter()
                .map(|id| vec![id])
                .collect(),
            hidden: BTreeSet::new(),
        }
    }
}

impl DashboardLayoutPrefs {
    pub fn normalize(&mut self) {
        let mut seen = BTreeSet::new();
        let mut normalized: Vec<Vec<DashboardSectionId>> = Vec::new();
        for row in std::mem::take(&mut self.rows) {
            let mut clean: Vec<DashboardSectionId> =
                row.into_iter().filter(|id| seen.insert(*id)).collect();
            while clean.len() > 2 {
                let tail = clean.split_off(2);
                normalized.push(clean);
                clean = tail;
            }
            if !clean.is_empty() {
                normalized.push(clean);
            }
        }
        for id in DashboardSectionId::ALL {
            if seen.insert(id) {
                normalized.push(vec![id]);
            }
        }
        self.rows = normalized;
    }

    pub fn all_sections_in_order(&self) -> Vec<DashboardSectionId> {
        self.rows.iter().flat_map(|r| r.iter().copied()).collect()
    }

    pub fn is_visible(&self, id: DashboardSectionId) -> bool {
        !self.hidden.contains(&id)
    }

    pub fn set_visible(&mut self, id: DashboardSectionId, visible: bool) -> bool {
        if visible {
            self.hidden.remove(&id)
        } else {
            self.hidden.insert(id)
        }
    }

    pub fn toggle_visible(&mut self, id: DashboardSectionId) {
        if !self.hidden.remove(&id) {
            self.hidden.insert(id);
        }
    }

    pub fn projected_rows(
        &self,
        dragged: DashboardSectionId,
        placement: DropPlacement,
    ) -> Vec<Vec<DashboardSectionId>> {
        let mut rows: Vec<Vec<DashboardSectionId>> = self
            .rows
            .iter()
            .map(|r| r.iter().copied().filter(|id| *id != dragged).collect())
            .filter(|r: &Vec<DashboardSectionId>| !r.is_empty())
            .collect();

        let anchor = match placement {
            DropPlacement::BeforeRowOf(a)
            | DropPlacement::AfterRowOf(a)
            | DropPlacement::LeftOf(a)
            | DropPlacement::RightOf(a) => a,
        };

        let Some(row_idx) = rows.iter().position(|r| r.contains(&anchor)) else {
            rows.push(vec![dragged]);
            return rows;
        };

        match placement {
            DropPlacement::BeforeRowOf(_) => {
                rows.insert(row_idx, vec![dragged]);
            }
            DropPlacement::AfterRowOf(_) => {
                rows.insert(row_idx + 1, vec![dragged]);
            }
            DropPlacement::LeftOf(_) => {
                if rows[row_idx].len() < 2 {
                    rows[row_idx].insert(0, dragged);
                } else {
                    rows.insert(row_idx, vec![dragged]);
                }
            }
            DropPlacement::RightOf(_) => {
                if rows[row_idx].len() < 2 {
                    rows[row_idx].push(dragged);
                } else {
                    rows.insert(row_idx + 1, vec![dragged]);
                }
            }
        }
        rows
    }

    pub fn apply_drop(&mut self, dragged: DashboardSectionId, placement: DropPlacement) -> bool {
        self.normalize();
        let next = self.projected_rows(dragged, placement);
        if next == self.rows {
            return false;
        }
        self.rows = next;
        self.normalize();
        true
    }

    pub fn visible_rows_with_preview(
        &self,
        preview: Option<DragDropPreview>,
    ) -> Vec<Vec<DashboardSectionId>> {
        let source = match preview {
            Some(p) => self.projected_rows(p.dragged, p.placement),
            None => self.rows.clone(),
        };
        source
            .into_iter()
            .map(|r| {
                r.into_iter()
                    .filter(|id| self.is_visible(*id))
                    .collect::<Vec<_>>()
            })
            .filter(|r| !r.is_empty())
            .collect()
    }

    pub fn default_path() -> PathBuf {
        AppPaths::production()
            .state_dir
            .join("dashboard-layout.json")
    }

    pub fn load_from_path(path: &Path) -> Self {
        let Ok(raw) = std::fs::read_to_string(path) else {
            return Self::default();
        };
        let mut prefs: Self = serde_json::from_str(&raw).unwrap_or_default();
        prefs.normalize();
        prefs
    }

    pub fn save_to_path(&self, path: &Path) -> Result<(), String> {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("failed to create layout dir: {e}"))?;
        }
        let body = serde_json::to_string_pretty(self)
            .map_err(|e| format!("failed to serialize dashboard layout: {e}"))?;
        let tmp = path.with_extension("json.tmp");
        std::fs::write(&tmp, body).map_err(|e| format!("failed to write temp layout: {e}"))?;
        std::fs::rename(&tmp, path).map_err(|e| format!("failed to persist layout: {e}"))?;
        Ok(())
    }
}

pub fn classify_row_drop(
    rel_x: f32,
    rel_y: f32,
    non_dragged_in_row: &[DashboardSectionId],
) -> Option<DropPlacement> {
    let anchor = *non_dragged_in_row.first()?;
    if rel_y < 0.22 {
        return Some(DropPlacement::BeforeRowOf(anchor));
    }
    if rel_y > 0.78 {
        return Some(DropPlacement::AfterRowOf(anchor));
    }
    if non_dragged_in_row.len() == 1 {
        if rel_x < 0.5 {
            Some(DropPlacement::LeftOf(anchor))
        } else {
            Some(DropPlacement::RightOf(anchor))
        }
    } else if rel_y < 0.5 {
        Some(DropPlacement::BeforeRowOf(anchor))
    } else {
        Some(DropPlacement::AfterRowOf(anchor))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DraggedSection {
    pub id: DashboardSectionId,
}

pub struct DragPreview {
    label: SharedString,
    theme: BentoTheme,
}

impl DragPreview {
    pub fn new(label: &'static str, theme: BentoTheme) -> Self {
        Self {
            label: SharedString::from(label),
            theme,
        }
    }
}

impl Render for DragPreview {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .px(px(12.0))
            .py(px(7.0))
            .rounded(px(8.0))
            .bg(self.theme.surface_elevated)
            .border_1()
            .border_color(self.theme.accent)
            .text_xs()
            .font_weight(FontWeight::SEMIBOLD)
            .text_color(self.theme.text_primary)
            .child(self.label.clone())
    }
}

pub fn render_iphone_toggle(
    id: (&'static str, usize),
    checked: bool,
    theme: &BentoTheme,
) -> gpui::Stateful<Div> {
    let track_bg = if checked {
        theme.positive
    } else {
        theme.border
    };
    let knob = div()
        .size(px(18.0))
        .rounded_full()
        .bg(hsla(0.0, 0.0, 1.0, 0.96))
        .border_1()
        .border_color(hsla(0.0, 0.0, 0.0, 0.12));

    let mut track = div()
        .id(id)
        .flex()
        .flex_row()
        .items_center()
        .w(px(40.0))
        .h(px(22.0))
        .px(px(2.0))
        .rounded_full()
        .bg(track_bg)
        .cursor_pointer();
    track = if checked {
        track.justify_end()
    } else {
        track.justify_start()
    };
    track.child(knob)
}

pub fn render_drag_grip(color: Hsla) -> Div {
    let dot = || div().size(px(2.5)).rounded_full().bg(color.opacity(0.65));
    let row = || {
        div()
            .flex()
            .flex_row()
            .gap(px(2.5))
            .child(dot())
            .child(dot())
    };
    div()
        .flex()
        .flex_col()
        .gap(px(2.5))
        .pr(px(2.0))
        .child(row())
        .child(row())
        .child(row())
}

pub fn render_settings_gear_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let cx = f32::from(bounds.origin.x) + f32::from(bounds.size.width) * 0.5;
            let cy = f32::from(bounds.origin.y) + f32::from(bounds.size.height) * 0.5;
            let inner_r = 2.4f32;
            let outer_r = 5.0f32;
            let tooth_r = 6.8f32;

            // Inner circle
            let mut inner = PathBuilder::stroke(px(1.5));
            let segs = 16usize;
            for i in 0..=segs {
                let a = std::f32::consts::TAU * (i as f32 / segs as f32);
                let p = point(px(cx + inner_r * a.cos()), px(cy + inner_r * a.sin()));
                if i == 0 {
                    inner.move_to(p);
                } else {
                    inner.line_to(p);
                }
            }
            if let Ok(path) = inner.build() {
                window.paint_path(path, color);
            }

            // Outer ring
            let mut outer = PathBuilder::stroke(px(1.5));
            for i in 0..=segs {
                let a = std::f32::consts::TAU * (i as f32 / segs as f32);
                let p = point(px(cx + outer_r * a.cos()), px(cy + outer_r * a.sin()));
                if i == 0 {
                    outer.move_to(p);
                } else {
                    outer.line_to(p);
                }
            }
            if let Ok(path) = outer.build() {
                window.paint_path(path, color);
            }

            // 8 gear teeth
            let mut teeth = PathBuilder::stroke(px(1.8));
            for i in 0..8usize {
                let a = std::f32::consts::TAU * (i as f32 / 8.0);
                teeth.move_to(point(
                    px(cx + outer_r * a.cos()),
                    px(cy + outer_r * a.sin()),
                ));
                teeth.line_to(point(
                    px(cx + tooth_r * a.cos()),
                    px(cy + tooth_r * a.sin()),
                ));
            }
            if let Ok(path) = teeth.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(16.0))
}

pub fn render_hide_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let x0 = f32::from(bounds.origin.x) + 3.5;
            let y0 = f32::from(bounds.origin.y) + 3.5;
            let x1 = f32::from(bounds.origin.x) + f32::from(bounds.size.width) - 3.5;
            let y1 = f32::from(bounds.origin.y) + f32::from(bounds.size.height) - 3.5;
            let mut cross = PathBuilder::stroke(px(1.5));
            cross.move_to(point(px(x0), px(y0)));
            cross.line_to(point(px(x1), px(y1)));
            cross.move_to(point(px(x1), px(y0)));
            cross.line_to(point(px(x0), px(y1)));
            if let Ok(path) = cross.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(15.0))
}

pub fn render_refresh_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let cx = f32::from(bounds.origin.x) + f32::from(bounds.size.width) * 0.5;
            let cy = f32::from(bounds.origin.y) + f32::from(bounds.size.height) * 0.5;
            let r = (f32::from(bounds.size.width).min(f32::from(bounds.size.height)) * 0.5 - 2.0)
                .max(3.0);

            let start_angle: f32 = -std::f32::consts::FRAC_PI_4;
            let sweep: f32 = std::f32::consts::PI * 1.55;
            let segments = 24usize;
            let mut arc = PathBuilder::stroke(px(1.6));
            for i in 0..=segments {
                let t = i as f32 / segments as f32;
                let a = start_angle + sweep * t;
                let p = point(px(cx + r * a.cos()), px(cy + r * a.sin()));
                if i == 0 {
                    arc.move_to(p);
                } else {
                    arc.line_to(p);
                }
            }
            if let Ok(path) = arc.build() {
                window.paint_path(path, color);
            }

            let tip_x = cx + r * start_angle.cos();
            let tip_y = cy + r * start_angle.sin();
            let mut head = PathBuilder::stroke(px(1.6));
            head.move_to(point(px(tip_x - 3.8), px(tip_y - 0.6)));
            head.line_to(point(px(tip_x + 0.3), px(tip_y + 0.3)));
            head.line_to(point(px(tip_x - 0.5), px(tip_y - 3.8)));
            if let Ok(path) = head.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(16.0))
}

pub fn render_ghost_section_placeholder(id: DashboardSectionId, theme: &BentoTheme) -> AnyElement {
    let skeleton_bar = |w_frac: f32| {
        div()
            .h(px(10.0))
            .w(gpui::relative(w_frac))
            .rounded(px(5.0))
            .bg(theme.accent.opacity(0.18))
    };

    div()
        .flex()
        .flex_col()
        .flex_1()
        .min_w_0()
        .min_h(px(124.0))
        .p(px(14.0))
        .gap(px(10.0))
        .rounded(px(theme.card_radius))
        .bg(theme.accent_muted.opacity(0.32))
        .border_2()
        .border_color(theme.accent.opacity(0.75))
        .child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .justify_between()
                .w_full()
                .child(
                    div()
                        .text_xs()
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(theme.text_primary.opacity(0.85))
                        .child(id.label()),
                )
                .child(div().text_xs().text_color(theme.accent).child("Drop here")),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(8.0))
                .w_full()
                .pt(px(4.0))
                .child(skeleton_bar(0.72))
                .child(skeleton_bar(0.52))
                .child(skeleton_bar(0.85)),
        )
        .into_any_element()
}

pub fn bento_icon_theme(theme: &BentoTheme) -> IconTheme {
    IconTheme {
        surface_bg: theme.surface_subtle,
        text: theme.text_secondary,
        border: theme.border_subtle,
        hover_bg: theme.surface_elevated,
        active_bg: theme.accent_muted,
        active_fg: theme.text_primary,
        active_border: theme.accent,
        tooltip_bg: opaque_color(theme.surface_elevated),
        tooltip_border: theme.border,
        tooltip_text: theme.text_primary,
    }
}

#[allow(clippy::too_many_arguments)]
pub fn render_section_shell(
    id: DashboardSectionId,
    title: &'static str,
    subtitle: Option<SharedString>,
    help_tooltip: Option<&'static str>,
    extra_right: Option<Div>,
    body: AnyElement,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> AnyElement {
    let theme_copy = *theme;
    let icon_theme = bento_icon_theme(theme);

    let mut title_row = div()
        .flex()
        .flex_row()
        .items_center()
        .flex_1()
        .min_w_0()
        .overflow_hidden()
        .gap(px(8.0))
        .child(
            div()
                .flex_none()
                .text_xs()
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(theme.text_secondary)
                .whitespace_nowrap()
                .child(title),
        );
    if let Some(sub) = subtitle {
        title_row = title_row.child(
            div()
                .flex_1()
                .min_w_0()
                .text_xs()
                .text_color(theme.text_muted)
                .truncate()
                .child(sub),
        );
    }

    let mut drag_handle = div()
        .id(("section-drag-handle", id.as_usize()))
        .flex()
        .flex_row()
        .items_center()
        .gap(px(8.0))
        .flex_1()
        .min_w_0()
        .overflow_hidden()
        .cursor_grab()
        .on_drag(DraggedSection { id }, move |dragged, _pos, _window, cx| {
            cx.new(|_| DragPreview::new(dragged.id.label(), theme_copy))
        })
        .child(render_drag_grip(theme.text_muted).flex_none())
        .child(title_row);

    if let Some(tip) = help_tooltip {
        drag_handle = drag_handle.tooltip(move |_, cx| tooltip_view(tip, icon_theme, cx));
    }

    let hide_btn = div()
        .id(("section-hide-btn", id.as_usize()))
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
        .flex()
        .items_center()
        .justify_center()
        .cursor_pointer()
        .on_click(cx.listener(move |this, _, _, cx| {
            this.hide_section(id, cx);
        }))
        .child(render_hide_icon(theme.text_muted));

    let mut right_controls = div()
        .flex()
        .flex_row()
        .flex_none()
        .items_center()
        .gap(px(4.0));
    if let Some(extra) = extra_right {
        right_controls = right_controls.child(extra);
    }
    right_controls = right_controls.child(hide_btn);

    let header = div()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .gap(px(8.0))
        .w_full()
        .min_w_0()
        .child(drag_handle)
        .child(right_controls);

    bento_card(theme)
        .id(("section-card", id.as_usize()))
        .flex_1()
        .min_w_0()
        .overflow_hidden()
        .child(header)
        .child(body)
        .into_any_element()
}

pub fn opaque_color(c: Hsla) -> Hsla {
    hsla(c.h, c.s, c.l, 1.0)
}

pub fn render_layout_settings_modal(
    prefs: &DashboardLayoutPrefs,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> AnyElement {
    let dialog_bg = opaque_color(theme.surface_elevated);
    let row_bg = opaque_color(theme.surface);
    let close_btn = div()
        .id("layout-settings-close")
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
        .flex()
        .items_center()
        .justify_center()
        .cursor_pointer()
        .on_click(cx.listener(|this, _, _, cx| {
            this.close_layout_settings(cx);
        }))
        .child(render_hide_icon(theme.text_secondary));

    let header = div()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .w_full()
        .child(
            div()
                .text_sm()
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(theme.text_primary)
                .child("Dashboard Panels"),
        )
        .child(close_btn);

    let mut rows = div().flex().flex_col().gap(px(8.0)).w_full();
    for section_id in prefs.all_sections_in_order() {
        let visible = prefs.is_visible(section_id);
        let toggle = render_iphone_toggle(
            ("layout-section-toggle", section_id.as_usize()),
            visible,
            theme,
        )
        .on_click(cx.listener(move |this, _, _, cx| {
            this.toggle_section_visibility(section_id, cx);
        }));

        rows = rows.child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .justify_between()
                .gap(px(12.0))
                .w_full()
                .px(px(10.0))
                .py(px(8.0))
                .rounded(px(theme.tile_radius))
                .bg(row_bg)
                .border_1()
                .border_color(theme.border_subtle)
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .flex_1()
                        .min_w_0()
                        .gap(px(2.0))
                        .child(
                            div()
                                .text_xs()
                                .font_weight(FontWeight::SEMIBOLD)
                                .text_color(theme.text_primary)
                                .child(section_id.label()),
                        )
                        .child(
                            div()
                                .text_xs()
                                .text_color(theme.text_muted)
                                .truncate()
                                .child(section_id.description()),
                        ),
                )
                .child(toggle),
        );
    }

    let footer = div()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .gap(px(6.0))
        .w_full()
        .pt(px(4.0))
        .child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .gap(px(6.0))
                .child(
                    div()
                        .id("layout-settings-reset")
                        .px(px(10.0))
                        .py(px(5.0))
                        .rounded(px(6.0))
                        .bg(theme.surface_subtle)
                        .border_1()
                        .border_color(theme.border_subtle)
                        .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
                        .text_xs()
                        .text_color(theme.text_secondary)
                        .cursor_pointer()
                        .on_click(cx.listener(|this, _, _, cx| {
                            cx.stop_propagation();
                            this.reset_layout_prefs(cx);
                        }))
                        .child("Reset Layout"),
                )
                .when(!ai_usage_core::paths::is_sandboxed(), |el| {
                    el.child(
                        div()
                            .id("layout-settings-cmd-paths")
                            .px(px(10.0))
                            .py(px(5.0))
                            .rounded(px(6.0))
                            .bg(theme.surface_subtle)
                            .border_1()
                            .border_color(theme.border_subtle)
                            .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
                            .text_xs()
                            .text_color(theme.text_secondary)
                            .cursor_pointer()
                            .on_click(cx.listener(|this, _, _, cx| {
                                cx.stop_propagation();
                                this.open_command_paths_modal(cx);
                            }))
                            .child("Command Paths..."),
                    )
                }),
        )
        .child(
            div()
                .id("layout-settings-done")
                .px(px(12.0))
                .py(px(5.0))
                .rounded(px(6.0))
                .bg(theme.accent_muted)
                .border_1()
                .border_color(theme.accent)
                .text_xs()
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(theme.text_primary)
                .cursor_pointer()
                .on_click(cx.listener(|this, _, _, cx| {
                    cx.stop_propagation();
                    this.close_layout_settings(cx);
                }))
                .child("Done"),
        );

    let dialog = bento_card(theme)
        .id("layout-settings-dialog")
        .occlude()
        .w(px(390.0))
        .bg(dialog_bg)
        .border_color(theme.border)
        .gap(px(12.0))
        .on_mouse_down(MouseButton::Left, |_, _, cx| {
            cx.stop_propagation();
        })
        .on_click(|_, _, cx| {
            cx.stop_propagation();
        })
        .child(header)
        .child(rows)
        .child(footer);

    div()
        .id("layout-settings-backdrop")
        .absolute()
        .inset_0()
        .bg(hsla(0.0, 0.0, 0.0, 0.42))
        .flex()
        .items_center()
        .justify_center()
        .on_click(cx.listener(|this, _, _, cx| {
            this.close_layout_settings(cx);
        }))
        .child(dialog)
        .into_any_element()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn layout_prefs_1col_and_2col_drop_and_persist_roundtrip() {
        let mut prefs = DashboardLayoutPrefs::default();
        assert_eq!(prefs.rows.len(), 5);
        assert!(prefs.is_visible(DashboardSectionId::Overview));

        // Insert Chart to the right of Overview -> 2-column row [Overview, Chart]
        assert!(prefs.apply_drop(
            DashboardSectionId::Chart,
            DropPlacement::RightOf(DashboardSectionId::Overview),
        ));
        assert_eq!(
            prefs.rows,
            vec![
                vec![DashboardSectionId::Overview, DashboardSectionId::Chart],
                vec![DashboardSectionId::Subscription],
                vec![DashboardSectionId::Machines],
                vec![DashboardSectionId::Directories],
            ]
        );

        // Move Machines to the left of Directories -> [Machines, Directories]
        assert!(prefs.apply_drop(
            DashboardSectionId::Machines,
            DropPlacement::LeftOf(DashboardSectionId::Directories),
        ));
        assert_eq!(
            prefs.rows,
            vec![
                vec![DashboardSectionId::Overview, DashboardSectionId::Chart],
                vec![DashboardSectionId::Subscription],
                vec![
                    DashboardSectionId::Machines,
                    DashboardSectionId::Directories
                ],
            ]
        );

        // Pull Chart out to its own 1-col row before Overview
        assert!(prefs.apply_drop(
            DashboardSectionId::Chart,
            DropPlacement::BeforeRowOf(DashboardSectionId::Overview),
        ));
        assert_eq!(
            prefs.rows,
            vec![
                vec![DashboardSectionId::Chart],
                vec![DashboardSectionId::Overview],
                vec![DashboardSectionId::Subscription],
                vec![
                    DashboardSectionId::Machines,
                    DashboardSectionId::Directories
                ],
            ]
        );

        // Classify left/right/before/after on a 1-col row
        assert_eq!(
            classify_row_drop(0.75, 0.5, &[DashboardSectionId::Overview]),
            Some(DropPlacement::RightOf(DashboardSectionId::Overview))
        );
        assert_eq!(
            classify_row_drop(0.25, 0.5, &[DashboardSectionId::Overview]),
            Some(DropPlacement::LeftOf(DashboardSectionId::Overview))
        );
        assert_eq!(
            classify_row_drop(0.5, 0.1, &[DashboardSectionId::Overview]),
            Some(DropPlacement::BeforeRowOf(DashboardSectionId::Overview))
        );
        assert_eq!(
            classify_row_drop(0.5, 0.9, &[DashboardSectionId::Overview]),
            Some(DropPlacement::AfterRowOf(DashboardSectionId::Overview))
        );

        prefs.toggle_visible(DashboardSectionId::Directories);
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("dashboard-layout.json");
        prefs.save_to_path(&path).expect("save layout");
        let loaded = DashboardLayoutPrefs::load_from_path(&path);
        assert_eq!(loaded, prefs);
    }
}
