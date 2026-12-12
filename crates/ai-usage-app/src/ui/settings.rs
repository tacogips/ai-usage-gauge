use std::sync::Arc;

use emaki_gpui::kit::bento::{bento_card, bento_section_header, BentoTheme};
use gpui::prelude::*;
use gpui::{div, px, Context, Div, Entity, FontWeight, SharedString, Subscription, Window};

use crate::settings_model::{SettingsSnapshot, SettingsToggleItem, SettingsToggleRequest};
use crate::ui::backend::{BackendError, UiBackend};
use crate::ui::command_paths::{CommandPathsEditor, CommandPathsEvent};

pub struct SettingsView {
    backend: Arc<dyn UiBackend>,
    tokio_handle: tokio::runtime::Handle,
    snapshot: Option<SettingsSnapshot>,
    banner: Option<String>,
    is_loading: bool,
    pending_toggles: usize,
    cmd_editor: Entity<CommandPathsEditor>,
    _cmd_sub: Subscription,
}

impl SettingsView {
    pub fn new(
        backend: Arc<dyn UiBackend>,
        tokio_handle: tokio::runtime::Handle,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let cmd_editor = cx.new(|cx| CommandPathsEditor::new(Vec::new(), false, cx));
        let cmd_sub = cx.subscribe(&cmd_editor, |this, _, event: &CommandPathsEvent, cx| {
            if let CommandPathsEvent::SavePath { id, path } = event {
                let key = format!("{id}={path}");
                this.dispatch_toggle("commandPath", &key, cx);
            }
        });
        let mut view = Self {
            backend,
            tokio_handle,
            snapshot: None,
            banner: None,
            is_loading: true,
            pending_toggles: 0,
            cmd_editor,
            _cmd_sub: cmd_sub,
        };
        view.load_initial(cx);
        view
    }

    fn load_initial(&mut self, cx: &mut Context<Self>) {
        let backend = self.backend.clone();
        let handle = self.tokio_handle.clone();
        cx.spawn(async move |weak, cx| {
            let res = handle
                .spawn(async move { backend.load_settings().await })
                .await;
            let _ = weak.update(cx, |this, cx| {
                this.is_loading = false;
                match res {
                    Ok(Ok(snapshot)) => {
                        let cmd_paths = snapshot.command_paths.clone();
                        this.snapshot = Some(snapshot);
                        this.cmd_editor.update(cx, |ed, cx| {
                            ed.sync_statuses(cmd_paths, cx);
                        });
                    }
                    Ok(Err(err)) => {
                        this.banner = Some(err.to_string());
                    }
                    Err(join_err) => {
                        this.banner = Some(format!("Failed to load settings: {join_err}"));
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn dispatch_toggle(&mut self, kind: &str, key: &str, cx: &mut Context<Self>) {
        let req = SettingsToggleRequest {
            kind: kind.to_owned(),
            key: key.to_owned(),
        };
        self.pending_toggles += 1;
        let backend = self.backend.clone();
        let handle = self.tokio_handle.clone();

        cx.spawn(async move |weak, cx| {
            let toggle_res = handle
                .spawn({
                    let backend = backend.clone();
                    async move { backend.toggle_setting(req).await }
                })
                .await;

            // On ambiguous transport drop, reload authoritative disk state so checkboxes
            // always reflect confirmed persisted truth.
            let reload_snapshot = match &toggle_res {
                Ok(Err(BackendError::TransportUnconfirmed(_))) => handle
                    .spawn(async move { backend.load_settings().await })
                    .await
                    .ok()
                    .and_then(Result::ok),
                _ => None,
            };

            let _ = weak.update(cx, |this, cx| {
                this.pending_toggles = this.pending_toggles.saturating_sub(1);
                match toggle_res {
                    Ok(Ok(confirmed)) => {
                        let cmd_paths = confirmed.command_paths.clone();
                        this.snapshot = Some(confirmed);
                        this.banner = None;
                        this.cmd_editor.update(cx, |ed, cx| {
                            ed.sync_statuses(cmd_paths, cx);
                        });
                    }
                    Ok(Err(err)) => {
                        if let Some(reloaded) = reload_snapshot {
                            this.snapshot = Some(reloaded);
                        }
                        this.banner = Some(err.to_string());
                    }
                    Err(join_err) => {
                        this.banner = Some(format!("Settings task failed: {join_err}"));
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn render_menu_usage_card(
        &self,
        snapshot: &SettingsSnapshot,
        theme: &BentoTheme,
        cx: &mut Context<Self>,
    ) -> Div {
        let actions = div()
            .flex()
            .flex_row()
            .items_center()
            .gap(px(6.0))
            .child(
                small_action_button("menu-usage-all", "All", theme).on_click(cx.listener(
                    |this, _, _, cx| {
                        this.dispatch_toggle("menuUsageAll", "", cx);
                    },
                )),
            )
            .child(
                small_action_button("menu-usage-none", "None", theme).on_click(cx.listener(
                    |this, _, _, cx| {
                        this.dispatch_toggle("menuUsageNone", "", cx);
                    },
                )),
            );

        let header = div()
            .flex()
            .flex_row()
            .items_center()
            .justify_between()
            .w_full()
            .child(bento_section_header("Menu usage", None, theme))
            .child(actions);

        bento_card(theme)
            .w_full()
            .child(header)
            .child(self.render_checkbox_grid("menuUsage", &snapshot.menu_usage, theme, cx))
    }

    fn render_usage_icons_card(
        &self,
        snapshot: &SettingsSnapshot,
        theme: &BentoTheme,
        cx: &mut Context<Self>,
    ) -> Div {
        bento_card(theme)
            .w_full()
            .child(bento_section_header(
                "Usage icons (Menu bar)",
                Some(SharedString::from("At least one required")),
                theme,
            ))
            .child(self.render_checkbox_grid("icon", &snapshot.usage_icons, theme, cx))
    }

    fn render_ratio_text_card(
        &self,
        snapshot: &SettingsSnapshot,
        theme: &BentoTheme,
        cx: &mut Context<Self>,
    ) -> Div {
        let cost_item = SettingsToggleItem {
            key: "cost".to_owned(),
            label: "Cost (USD)".to_owned(),
            checked: snapshot.ratio_cost,
            disabled: false,
        };
        let cost_row = render_checkbox_row("ratio-cost-row", 0, &cost_item, theme).on_click(
            cx.listener(|this, _, _, cx| {
                this.dispatch_toggle("ratioCost", "", cx);
            }),
        );

        let divider = div().w_full().h(px(1.0)).bg(theme.border_subtle);

        bento_card(theme)
            .w_full()
            .child(bento_section_header("Ratio text (Menu bar)", None, theme))
            .child(cost_row)
            .child(divider)
            .child(self.render_checkbox_grid("ratio", &snapshot.ratio_labels, theme, cx))
    }

    fn render_aggregation_card(
        &self,
        snapshot: &SettingsSnapshot,
        theme: &BentoTheme,
        cx: &mut Context<Self>,
    ) -> Div {
        let cycles = [
            ("hourly", "Hourly"),
            ("daily", "Daily"),
            ("weekly", "Weekly"),
            ("monthly", "Monthly"),
        ];
        let mut row = div().flex().flex_row().gap(px(6.0)).w_full();
        for (idx, (key, label)) in cycles.into_iter().enumerate() {
            let active = snapshot.reset_cycle == key;
            row = row.child(
                div()
                    .id(("cycle-pill", idx))
                    .flex_1()
                    .py(px(6.0))
                    .rounded(px(theme.tile_radius))
                    .flex()
                    .items_center()
                    .justify_center()
                    .bg(if active {
                        theme.accent_muted
                    } else {
                        theme.surface_subtle
                    })
                    .border_1()
                    .border_color(if active {
                        theme.accent
                    } else {
                        theme.border_subtle
                    })
                    .text_xs()
                    .font_weight(if active {
                        FontWeight::SEMIBOLD
                    } else {
                        FontWeight::NORMAL
                    })
                    .text_color(if active {
                        theme.text_primary
                    } else {
                        theme.text_secondary
                    })
                    .cursor_pointer()
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.dispatch_toggle("cycle", key, cx);
                    }))
                    .child(label),
            );
        }

        bento_card(theme)
            .w_full()
            .child(bento_section_header("Aggregation period", None, theme))
            .child(row)
    }

    fn render_sandbox_folders_card(&self, theme: &BentoTheme, cx: &mut Context<Self>) -> Div {
        let store = crate::sandbox_bookmarks::SandboxBookmarkStore::new(
            &ai_usage_core::paths::AppPaths::production().state_dir,
        );
        let statuses = store.statuses();
        let granted_count = statuses.iter().filter(|s| s.granted).count();
        let sub = SharedString::from(format!("{granted_count}/{} granted", statuses.len()));

        let mut list = div().flex().flex_col().gap(px(8.0)).w_full();
        for (idx, st) in statuses.into_iter().enumerate() {
            let id_select = st.id.clone();
            let label_select = st.label.clone();
            let id_clear = st.id.clone();
            let status_line = st
                .path
                .clone()
                .unwrap_or_else(|| format!("Not granted (select {})", st.hint));

            let mut actions = div().flex().flex_row().items_center().gap(px(6.0)).child(
                div()
                    .id(("sandbox-pick", idx))
                    .px(px(8.0))
                    .py(px(4.0))
                    .rounded(px(6.0))
                    .bg(theme.accent_muted)
                    .border_1()
                    .border_color(theme.accent)
                    .text_xs()
                    .text_color(theme.text_primary)
                    .cursor_pointer()
                    .on_click(cx.listener(move |this, _, _, cx| {
                        let title = format!("Select {label_select} folder");
                        match crate::sandbox_bookmarks::pick_folder_with_bookmark(
                            &title,
                            "Grant Access",
                        ) {
                            Ok(Some((path, bytes))) => {
                                let store = crate::sandbox_bookmarks::SandboxBookmarkStore::new(
                                    &ai_usage_core::paths::AppPaths::production().state_dir,
                                );
                                if let Err(err) = store.save_bookmark(&id_select, &path, &bytes) {
                                    this.banner = Some(err);
                                } else {
                                    this.banner = None;
                                }
                                cx.notify();
                            }
                            Ok(None) => {}
                            Err(err) => {
                                this.banner = Some(err);
                                cx.notify();
                            }
                        }
                    }))
                    .child("Select..."),
            );
            if st.granted {
                actions = actions.child(
                    div()
                        .id(("sandbox-clear", idx))
                        .px(px(8.0))
                        .py(px(4.0))
                        .rounded(px(6.0))
                        .bg(theme.surface_subtle)
                        .border_1()
                        .border_color(theme.border_subtle)
                        .text_xs()
                        .text_color(theme.text_secondary)
                        .cursor_pointer()
                        .on_click(cx.listener(move |this, _, _, cx| {
                            let store = crate::sandbox_bookmarks::SandboxBookmarkStore::new(
                                &ai_usage_core::paths::AppPaths::production().state_dir,
                            );
                            if let Err(err) = store.remove_bookmark(&id_clear) {
                                this.banner = Some(err);
                            } else {
                                this.banner = None;
                            }
                            cx.notify();
                        }))
                        .child("Clear"),
                );
            }

            list = list.child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .gap(px(8.0))
                    .p(px(8.0))
                    .rounded(px(6.0))
                    .bg(theme.surface_subtle)
                    .border_1()
                    .border_color(theme.border_subtle)
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap(px(2.0))
                            .min_w_0()
                            .flex_1()
                            .child(
                                div()
                                    .text_xs()
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(theme.text_primary)
                                    .child(st.label),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(theme.text_muted)
                                    .truncate()
                                    .child(status_line),
                            ),
                    )
                    .child(actions),
            );
        }

        bento_card(theme)
            .w_full()
            .child(bento_section_header(
                "Data folders (Sandbox)",
                Some(sub),
                theme,
            ))
            .child(list)
    }

    fn render_general_card(
        &self,
        snapshot: &SettingsSnapshot,
        theme: &BentoTheme,
        cx: &mut Context<Self>,
    ) -> Div {
        let item = SettingsToggleItem {
            key: "launchAtLogin".to_owned(),
            label: "Launch at Login".to_owned(),
            checked: snapshot.launch_at_login,
            disabled: false,
        };
        let row = render_checkbox_row("launch-at-login", 0, &item, theme).on_click(cx.listener(
            |this, _, _, cx| {
                this.dispatch_toggle("launchAtLogin", "", cx);
            },
        ));

        let mut card = bento_card(theme)
            .w_full()
            .child(bento_section_header("General", None, theme))
            .child(row);

        if snapshot.launch_at_login_requires_approval {
            card = card.child(
                div()
                    .text_xs()
                    .text_color(theme.text_muted)
                    .child("Approval required in System Settings -> General -> Login Items."),
            );
        }
        card
    }

    fn render_checkbox_grid(
        &self,
        kind: &'static str,
        items: &[SettingsToggleItem],
        theme: &BentoTheme,
        cx: &mut Context<Self>,
    ) -> Div {
        let mut grid = div().flex().flex_col().gap(px(6.0)).w_full();
        for (pair_idx, pair) in items.chunks(2).enumerate() {
            let mut row = div().flex().flex_row().gap(px(8.0)).w_full();
            for (col_idx, item) in pair.iter().enumerate() {
                let idx = pair_idx * 2 + col_idx;
                let key = item.key.clone();
                let disabled = item.disabled;
                let cell = render_checkbox_row(kind, idx, item, theme)
                    .flex_1()
                    .on_click(cx.listener(move |this, _, _, cx| {
                        if !disabled {
                            this.dispatch_toggle(kind, &key, cx);
                        }
                    }));
                row = row.child(cell);
            }
            if pair.len() == 1 {
                row = row.child(div().flex_1());
            }
            grid = grid.child(row);
        }
        grid
    }
}

impl Render for SettingsView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = BentoTheme::from_window_appearance(window.appearance());

        let mut content = div()
            .flex()
            .flex_col()
            .gap(px(12.0))
            .w_full()
            .px(px(16.0))
            .pt(px(34.0))
            .pb(px(16.0));

        if let Some(banner) = &self.banner {
            content = content.child(
                div()
                    .w_full()
                    .px(px(12.0))
                    .py(px(8.0))
                    .rounded(px(theme.tile_radius))
                    .bg(theme.surface_elevated)
                    .border_1()
                    .border_color(theme.critical)
                    .text_xs()
                    .text_color(theme.text_primary)
                    .child(banner.clone()),
            );
        }

        if let Some(snapshot) = self.snapshot.clone() {
            let sixth_card = if ai_usage_core::paths::is_sandboxed() {
                self.render_sandbox_folders_card(&theme, cx)
            } else {
                let missing_count = snapshot
                    .command_paths
                    .iter()
                    .filter(|c| !c.executable)
                    .count();
                let cmd_sub = if missing_count > 0 {
                    SharedString::from(format!("{missing_count} missing"))
                } else {
                    SharedString::from("Default: $PATH")
                };
                bento_card(&theme)
                    .w_full()
                    .child(bento_section_header("Command paths", Some(cmd_sub), &theme))
                    .child(self.cmd_editor.clone())
            };

            content = content
                .child(self.render_menu_usage_card(&snapshot, &theme, cx))
                .child(self.render_usage_icons_card(&snapshot, &theme, cx))
                .child(self.render_ratio_text_card(&snapshot, &theme, cx))
                .child(self.render_aggregation_card(&snapshot, &theme, cx))
                .child(self.render_general_card(&snapshot, &theme, cx))
                .child(sixth_card);
        } else {
            let status_msg = if self.is_loading {
                "Loading settings..."
            } else {
                "Settings are currently unavailable."
            };
            content = content.child(
                bento_card(&theme).w_full().child(
                    div()
                        .py(px(24.0))
                        .flex()
                        .items_center()
                        .justify_center()
                        .text_xs()
                        .text_color(theme.text_muted)
                        .child(status_msg),
                ),
            );
        }

        div()
            .id("settings-scroll-root")
            .size_full()
            .bg(theme.window_tint)
            .overflow_y_scroll()
            .child(content)
    }
}

fn small_action_button(
    id: &'static str,
    label: &'static str,
    theme: &BentoTheme,
) -> gpui::Stateful<Div> {
    div()
        .id(id)
        .px(px(8.0))
        .py(px(3.0))
        .rounded(px(5.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .text_xs()
        .text_color(theme.text_secondary)
        .cursor_pointer()
        .child(label)
}

fn render_checkbox_row(
    kind: &'static str,
    idx: usize,
    item: &SettingsToggleItem,
    theme: &BentoTheme,
) -> gpui::Stateful<Div> {
    let box_bg = if item.checked {
        theme.accent
    } else {
        theme.surface_subtle
    };
    let box_border = if item.checked {
        theme.accent
    } else {
        theme.border
    };
    let label_color = if item.disabled {
        theme.text_muted
    } else {
        theme.text_primary
    };

    let mut check_box = div()
        .w(px(14.0))
        .h(px(14.0))
        .rounded(px(3.5))
        .bg(box_bg)
        .border_1()
        .border_color(box_border)
        .flex()
        .items_center()
        .justify_center()
        .flex_none();

    if item.checked {
        check_box = check_box.child(
            div()
                .w(px(6.0))
                .h(px(6.0))
                .rounded(px(1.5))
                .bg(theme.surface_elevated),
        );
    }

    let mut row = div()
        .id((kind, idx))
        .flex()
        .flex_row()
        .items_center()
        .gap(px(8.0))
        .px(px(8.0))
        .py(px(5.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .child(check_box)
        .child(
            div()
                .text_xs()
                .text_color(label_color)
                .truncate()
                .child(item.label.clone()),
        );

    if item.disabled {
        row = row.opacity(0.55);
    } else {
        row = row.cursor_pointer();
    }
    row
}
