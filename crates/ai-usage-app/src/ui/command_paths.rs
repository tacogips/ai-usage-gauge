use std::collections::BTreeMap;

use emaki_gpui::kit::bento::{bento_card, BentoTheme};
use emaki_gpui::kit::icon_button::tooltip_view;
use gpui::prelude::*;
use gpui::{
    canvas, div, hsla, point, px, Context, Div, EventEmitter, FocusHandle, Focusable, FontWeight,
    Hsla, KeyDownEvent, MouseButton, PathBuilder, SharedString, Window,
};

use ai_usage_core::types::CommandPathStatus;

use crate::ui::dashboard_layout::{bento_icon_theme, opaque_color, render_hide_icon};

/// Crisp 15x15 monochrome warning triangle with exclamation mark.
pub fn render_warning_icon(color: Hsla) -> impl IntoElement {
    canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let x = f32::from(bounds.origin.x);
            let y = f32::from(bounds.origin.y);
            let w = f32::from(bounds.size.width);
            let h = f32::from(bounds.size.height);

            let top = point(px(x + w * 0.5), px(y + 1.8));
            let br = point(px(x + w - 1.5), px(y + h - 2.0));
            let bl = point(px(x + 1.5), px(y + h - 2.0));

            let mut tri = PathBuilder::stroke(px(1.5));
            tri.move_to(top);
            tri.line_to(br);
            tri.line_to(bl);
            tri.line_to(top);
            if let Ok(path) = tri.build() {
                window.paint_path(path, color);
            }

            // Exclamation stem + dot
            let mut excl = PathBuilder::stroke(px(1.5));
            excl.move_to(point(px(x + w * 0.5), px(y + h * 0.40)));
            excl.line_to(point(px(x + w * 0.5), px(y + h * 0.64)));
            excl.move_to(point(px(x + w * 0.5), px(y + h * 0.77)));
            excl.line_to(point(px(x + w * 0.5), px(y + h * 0.81)));
            if let Ok(path) = excl.build() {
                window.paint_path(path, color);
            }
        },
    )
    .size(px(15.0))
}

#[derive(Debug, Clone)]
pub enum CommandPathsEvent {
    SavePath { id: String, path: String },
    Close,
}

/// Reusable GPUI entity for editing CLI command paths (`agy`, `codex`, `muse`, `kiro-cli`).
/// Works identically inside the Settings window (inline card) and the Dashboard modal.
pub struct CommandPathsEditor {
    statuses: Vec<CommandPathStatus>,
    drafts: BTreeMap<String, String>,
    active_id: Option<String>,
    focus: FocusHandle,
    modal_mode: bool,
}

impl EventEmitter<CommandPathsEvent> for CommandPathsEditor {}

impl Focusable for CommandPathsEditor {
    fn focus_handle(&self, _cx: &gpui::App) -> FocusHandle {
        self.focus.clone()
    }
}

impl CommandPathsEditor {
    pub fn new(statuses: Vec<CommandPathStatus>, modal_mode: bool, cx: &mut Context<Self>) -> Self {
        let mut drafts = BTreeMap::new();
        for st in &statuses {
            drafts.insert(
                st.id.clone(),
                st.configured_path.clone().unwrap_or_default(),
            );
        }
        Self {
            statuses,
            drafts,
            active_id: None,
            focus: cx.focus_handle(),
            modal_mode,
        }
    }

    pub fn sync_statuses(&mut self, statuses: Vec<CommandPathStatus>, cx: &mut Context<Self>) {
        for st in &statuses {
            if self.active_id.as_deref() != Some(st.id.as_str()) {
                self.drafts.insert(
                    st.id.clone(),
                    st.configured_path.clone().unwrap_or_default(),
                );
            }
        }
        self.statuses = statuses;
        cx.notify();
    }

    fn handle_key_down(&mut self, event: &KeyDownEvent, cx: &mut Context<Self>) {
        let Some(active) = self.active_id.clone() else {
            return;
        };
        let key = event.keystroke.key.as_str();
        let mods = event.keystroke.modifiers;

        if key == "escape" {
            self.active_id = None;
            cx.notify();
            return;
        }
        if key == "enter" {
            let value = self.drafts.get(&active).cloned().unwrap_or_default();
            self.active_id = None;
            cx.emit(CommandPathsEvent::SavePath {
                id: active,
                path: value,
            });
            cx.notify();
            return;
        }
        if mods.platform && key.eq_ignore_ascii_case("v") {
            if let Some(clip) = cx.read_from_clipboard() {
                if let Some(text) = clip.text() {
                    let clean = text.lines().next().unwrap_or("").trim();
                    self.drafts.entry(active).or_default().push_str(clean);
                    cx.notify();
                }
            }
            return;
        }
        if mods.platform && (key.eq_ignore_ascii_case("a") || key == "backspace") {
            self.drafts.entry(active).or_default().clear();
            cx.notify();
            return;
        }
        if key == "backspace" {
            if let Some(buf) = self.drafts.get_mut(&active) {
                buf.pop();
                cx.notify();
            }
            return;
        }
        if !mods.control && !mods.platform && !mods.alt {
            if let Some(ch) = &event.keystroke.key_char {
                if !ch.chars().any(char::is_control) {
                    self.drafts.entry(active).or_default().push_str(ch);
                    cx.notify();
                }
            }
        }
    }

    fn render_rows(&self, theme: &BentoTheme, cx: &mut Context<Self>) -> Div {
        let icon_theme = bento_icon_theme(theme);
        let row_bg = if self.modal_mode {
            opaque_color(theme.surface)
        } else {
            theme.surface_subtle
        };

        let mut list = div().flex().flex_col().gap(px(8.0)).w_full();
        for (idx, st) in self.statuses.iter().enumerate() {
            let id = st.id.clone();
            let draft = self.drafts.get(&st.id).cloned().unwrap_or_default();
            let is_focused = self.active_id.as_deref() == Some(st.id.as_str());
            let has_override = st.configured_path.is_some();
            let is_dirty = draft.trim() != st.configured_path.as_deref().unwrap_or("");

            let status_tip = if st.executable {
                format!(
                    "Executable: {}",
                    st.resolved_path.as_deref().unwrap_or(&st.default_command)
                )
            } else if let Some(cfg) = &st.configured_path {
                format!("Not executable: {cfg}")
            } else {
                format!("'{}' not found in $PATH", st.default_command)
            };

            let status_badge = div()
                .id(("cmd-status", idx))
                .flex()
                .items_center()
                .justify_center()
                .size(px(20.0))
                .tooltip(move |_, cx| tooltip_view(status_tip.clone(), icon_theme, cx))
                .child(if st.executable {
                    div()
                        .size(px(8.0))
                        .rounded_full()
                        .bg(theme.positive)
                        .into_any_element()
                } else {
                    render_warning_icon(theme.warning).into_any_element()
                });

            let resolved_hint = if st.executable {
                st.resolved_path
                    .clone()
                    .unwrap_or_else(|| format!("$PATH ({})", st.default_command))
            } else {
                format!("{} not found", st.default_command)
            };

            let id_for_focus = id.clone();
            let input_text = if draft.is_empty() {
                SharedString::from(format!("Default ($PATH: {})", st.default_command))
            } else {
                SharedString::from(if is_focused {
                    format!("{draft}|")
                } else {
                    draft.clone()
                })
            };

            let input_box = div()
                .id(("cmd-input", idx))
                .flex_1()
                .min_w_0()
                .px(px(8.0))
                .py(px(5.0))
                .rounded(px(6.0))
                .bg(if self.modal_mode {
                    opaque_color(theme.surface_subtle)
                } else {
                    theme.surface
                })
                .border_1()
                .border_color(if is_focused {
                    theme.accent
                } else if !st.executable {
                    theme.warning.opacity(0.75)
                } else {
                    theme.border_subtle
                })
                .text_xs()
                .text_color(if draft.is_empty() {
                    theme.text_muted
                } else {
                    theme.text_primary
                })
                .truncate()
                .cursor_text()
                .on_mouse_down(
                    MouseButton::Left,
                    cx.listener(move |this, _, window, cx| {
                        this.active_id = Some(id_for_focus.clone());
                        window.focus(&this.focus, cx);
                        cx.stop_propagation();
                        cx.notify();
                    }),
                )
                .child(input_text);

            let id_for_save = id.clone();
            let save_val = draft.clone();
            let save_btn = div()
                .id(("cmd-save", idx))
                .px(px(8.0))
                .py(px(5.0))
                .rounded(px(6.0))
                .bg(if is_dirty {
                    theme.accent_muted
                } else {
                    theme.surface_subtle
                })
                .border_1()
                .border_color(if is_dirty {
                    theme.accent
                } else {
                    theme.border_subtle
                })
                .text_xs()
                .text_color(theme.text_primary)
                .cursor_pointer()
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.active_id = None;
                    cx.stop_propagation();
                    cx.emit(CommandPathsEvent::SavePath {
                        id: id_for_save.clone(),
                        path: save_val.clone(),
                    });
                    cx.notify();
                }))
                .child("Save");

            let id_for_reset = id.clone();
            let reset_btn = div()
                .id(("cmd-reset", idx))
                .px(px(8.0))
                .py(px(5.0))
                .rounded(px(6.0))
                .bg(theme.surface_subtle)
                .border_1()
                .border_color(theme.border_subtle)
                .text_xs()
                .text_color(theme.text_secondary)
                .opacity(if has_override || !draft.is_empty() {
                    1.0
                } else {
                    0.42
                })
                .cursor_pointer()
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.drafts.insert(id_for_reset.clone(), String::new());
                    this.active_id = None;
                    cx.stop_propagation();
                    cx.emit(CommandPathsEvent::SavePath {
                        id: id_for_reset.clone(),
                        path: String::new(),
                    });
                    cx.notify();
                }))
                .child("Default");

            let row = div()
                .flex()
                .flex_col()
                .gap(px(5.0))
                .w_full()
                .px(px(10.0))
                .py(px(8.0))
                .rounded(px(theme.tile_radius))
                .bg(row_bg)
                .border_1()
                .border_color(if st.executable {
                    theme.border_subtle
                } else {
                    theme.warning.opacity(0.65)
                })
                .child(
                    div()
                        .flex()
                        .flex_row()
                        .items_center()
                        .justify_between()
                        .gap(px(6.0))
                        .w_full()
                        .child(
                            div()
                                .flex()
                                .flex_row()
                                .items_center()
                                .gap(px(6.0))
                                .child(status_badge)
                                .child(
                                    div()
                                        .text_xs()
                                        .font_weight(FontWeight::SEMIBOLD)
                                        .text_color(theme.text_primary)
                                        .child(st.label.clone()),
                                ),
                        )
                        .child(
                            div()
                                .flex_1()
                                .min_w_0()
                                .text_right()
                                .text_xs()
                                .text_color(if st.executable {
                                    theme.text_muted
                                } else {
                                    theme.warning
                                })
                                .truncate()
                                .child(resolved_hint),
                        ),
                )
                .child(
                    div()
                        .flex()
                        .flex_row()
                        .items_center()
                        .gap(px(6.0))
                        .w_full()
                        .child(input_box)
                        .child(save_btn)
                        .child(reset_btn),
                );
            list = list.child(row);
        }
        list
    }
}

impl Render for CommandPathsEditor {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = BentoTheme::from_window_appearance(window.appearance());
        let rows = self.render_rows(&theme, cx);

        if !self.modal_mode {
            return div()
                .track_focus(&self.focus)
                .on_key_down(cx.listener(|this, event: &KeyDownEvent, _, cx| {
                    this.handle_key_down(event, cx);
                }))
                .w_full()
                .child(rows)
                .into_any_element();
        }

        let close_btn = div()
            .id("cmd-paths-close")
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
            .on_click(cx.listener(|_, _, _, cx| {
                cx.stop_propagation();
                cx.emit(CommandPathsEvent::Close);
            }))
            .child(render_hide_icon(theme.text_secondary));

        let dialog = bento_card(&theme)
            .id("cmd-paths-dialog")
            .occlude()
            .track_focus(&self.focus)
            .w(px(460.0))
            .bg(opaque_color(theme.surface_elevated))
            .border_color(theme.border)
            .gap(px(12.0))
            .on_mouse_down(MouseButton::Left, |_, _, cx| {
                cx.stop_propagation();
            })
            .on_click(|_, _, cx| {
                cx.stop_propagation();
            })
            .on_key_down(cx.listener(|this, event: &KeyDownEvent, _, cx| {
                this.handle_key_down(event, cx);
            }))
            .child(
                div()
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
                            .child("Command Paths"),
                    )
                    .child(close_btn),
            )
            .child(rows);

        div()
            .id("cmd-paths-backdrop")
            .absolute()
            .inset_0()
            .bg(hsla(0.0, 0.0, 0.0, 0.42))
            .flex()
            .items_center()
            .justify_center()
            .on_click(cx.listener(|_, _, _, cx| {
                cx.emit(CommandPathsEvent::Close);
            }))
            .child(dialog)
            .into_any_element()
    }
}

pub fn missing_commands_summary(statuses: &[CommandPathStatus]) -> Option<String> {
    let missing: Vec<&str> = statuses
        .iter()
        .filter(|s| !s.executable)
        .map(|s| s.default_command.as_str())
        .collect();
    if missing.is_empty() {
        None
    } else {
        Some(format!(
            "Command not executable: {} (click to configure paths)",
            missing.join(", ")
        ))
    }
}

pub fn command_status_for_provider<'a>(
    statuses: &'a [CommandPathStatus],
    provider_display_name: &str,
) -> Option<&'a CommandPathStatus> {
    let id = match provider_display_name {
        "Gemini" => "agy",
        "Codex" => "codex",
        "Muse" => "muse",
        "Kiro" => "kiro",
        _ => return None,
    };
    statuses.iter().find(|s| s.id == id)
}
