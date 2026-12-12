use std::collections::BTreeSet;
use std::ops::{Deref, DerefMut};
use std::path::{Path, PathBuf};

use emaki_gpui::kit::bento::{
    bento_card, bento_drag_grip, bento_icon_theme, bento_toggle_switch, opaque_hsla, BentoTheme,
};
use emaki_gpui::kit::bento_grid::{
    BentoDragChip, BentoDragPreview, BentoDraggedItem, BentoDropPlacement, BentoGridLayout,
};
use emaki_gpui::kit::bento_icons::render_close_x_icon;
use emaki_gpui::kit::icon_button::tooltip_view;
use gpui::prelude::*;
use gpui::{div, hsla, px, AnyElement, Context, Div, FontWeight, MouseButton, SharedString};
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

pub type DropPlacement = BentoDropPlacement<DashboardSectionId>;
pub type DragDropPreview = BentoDragPreview<DashboardSectionId>;
pub type DraggedSection = BentoDraggedItem<DashboardSectionId>;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DashboardLayoutPrefs {
    #[serde(flatten)]
    pub grid: BentoGridLayout<DashboardSectionId>,
    #[serde(default)]
    pub hidden_providers: BTreeSet<String>,
}

impl Default for DashboardLayoutPrefs {
    fn default() -> Self {
        Self {
            grid: BentoGridLayout::from_ordered(&DashboardSectionId::ALL),
            hidden_providers: BTreeSet::new(),
        }
    }
}

impl Deref for DashboardLayoutPrefs {
    type Target = BentoGridLayout<DashboardSectionId>;

    fn deref(&self) -> &Self::Target {
        &self.grid
    }
}

impl DerefMut for DashboardLayoutPrefs {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.grid
    }
}

impl DashboardLayoutPrefs {
    pub fn normalize(&mut self) {
        self.grid.normalize(&DashboardSectionId::ALL);
    }

    pub fn all_sections_in_order(&self) -> Vec<DashboardSectionId> {
        self.grid.all_items_in_order()
    }

    pub fn toggle_provider_visible(&mut self, key: &str) {
        if !self.hidden_providers.remove(key) {
            self.hidden_providers.insert(key.to_owned());
        }
    }

    pub fn show_all_providers(&mut self) {
        self.hidden_providers.clear();
    }

    pub fn apply_drop(&mut self, dragged: DashboardSectionId, placement: DropPlacement) -> bool {
        self.grid
            .apply_drop(dragged, placement, &DashboardSectionId::ALL)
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
            cx.new(|_| BentoDragChip::new(dragged.id.label(), theme_copy))
        })
        .child(bento_drag_grip(theme.text_muted).flex_none())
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
        .child(render_close_x_icon(theme.text_muted));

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

pub fn render_layout_settings_modal(
    prefs: &DashboardLayoutPrefs,
    theme: &BentoTheme,
    cx: &mut Context<DashboardView>,
) -> AnyElement {
    let dialog_bg = opaque_hsla(theme.surface_elevated);
    let row_bg = opaque_hsla(theme.surface);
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
        .child(render_close_x_icon(theme.text_secondary));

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
        let toggle = bento_toggle_switch(
            ("layout-section-toggle", section_id.as_usize()),
            visible,
            false,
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
    use emaki_gpui::kit::bento_grid::classify_bento_row_drop;

    use super::*;

    #[test]
    fn layout_prefs_1col_and_2col_drop_and_persist_roundtrip() {
        let mut prefs = DashboardLayoutPrefs::default();
        assert_eq!(prefs.rows.len(), 5);
        assert!(prefs.is_visible(DashboardSectionId::Overview));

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

        assert_eq!(
            classify_bento_row_drop(0.75, 0.5, &[DashboardSectionId::Overview]),
            Some(DropPlacement::RightOf(DashboardSectionId::Overview))
        );

        prefs.toggle_visible(DashboardSectionId::Directories);
        prefs.toggle_provider_visible("claude_5h");

        let json: serde_json::Value = serde_json::to_value(&prefs).expect("serialize");
        assert!(json.get("rows").is_some());
        assert!(json.get("hidden").is_some());
        assert!(json.get("hiddenProviders").is_some());

        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("dashboard-layout.json");
        prefs.save_to_path(&path).expect("save layout");
        let loaded = DashboardLayoutPrefs::load_from_path(&path);
        assert_eq!(loaded, prefs);
    }
}
