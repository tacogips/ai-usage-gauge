pub mod backend;
pub mod command_paths;
pub mod dashboard;
pub mod dashboard_grid;
pub mod dashboard_layout;
pub mod dashboard_panes;
pub mod dashboard_sidebar;
pub mod settings;

use std::sync::Arc;

use chrono_tz::Tz;
use gpui::{
    actions, px, size, App, AppContext, Application, Bounds, Entity, KeyBinding, Render,
    TitlebarOptions, Window, WindowBackgroundAppearance, WindowBounds, WindowOptions,
};

use self::backend::UiBackend;
use self::dashboard::DashboardView;
use self::settings::SettingsView;

actions!(ai_usage_gauge, [CloseWindow, QuitApp]);

#[cfg(target_os = "macos")]
fn promote_to_regular_activation_policy() {
    use objc2::MainThreadMarker;
    use objc2_app_kit::{NSApplication, NSApplicationActivationPolicy};

    if let Some(mtm) = MainThreadMarker::new() {
        let app = NSApplication::sharedApplication(mtm);
        app.setActivationPolicy(NSApplicationActivationPolicy::Regular);
    }
}

#[cfg(not(target_os = "macos"))]
fn promote_to_regular_activation_policy() {}

fn launch_single_window<V: Render + 'static>(
    title: &'static str,
    width: f32,
    height: f32,
    min_width: f32,
    min_height: f32,
    build_root: impl FnOnce(&mut Window, &mut App) -> Entity<V> + 'static,
) {
    Application::with_platform(gpui_platform::current_platform(false)).run(move |cx| {
        promote_to_regular_activation_policy();

        cx.bind_keys([
            KeyBinding::new("cmd-w", CloseWindow, None),
            KeyBinding::new("cmd-q", QuitApp, None),
        ]);
        cx.on_action(|_: &QuitApp, cx| {
            cx.quit();
        });
        cx.on_action(|_: &CloseWindow, cx| {
            if let Some(window) = cx.active_window() {
                let _ = window.update(cx, |_, window, _| {
                    window.remove_window();
                });
            }
        });
        cx.on_window_closed(|cx, _| {
            if cx.windows().is_empty() {
                cx.quit();
            }
        })
        .detach();

        let bounds = Bounds::centered(None, size(px(width), px(height)), cx);
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(bounds)),
            window_min_size: Some(size(px(min_width), px(min_height))),
            window_background: WindowBackgroundAppearance::Blurred,
            titlebar: Some(TitlebarOptions {
                title: Some(title.into()),
                appears_transparent: true,
                ..Default::default()
            }),
            ..Default::default()
        };

        let _ = cx.open_window(options, move |window, cx| build_root(window, cx));
        cx.activate(true);
    });
}

pub fn run_dashboard_window(
    backend: Arc<dyn UiBackend>,
    tokio_handle: tokio::runtime::Handle,
    tz: Tz,
) {
    launch_single_window(
        "AI Usage Gauge",
        1080.0,
        760.0,
        820.0,
        560.0,
        move |window, cx| cx.new(|cx| DashboardView::new(backend, tokio_handle, tz, window, cx)),
    );
}

pub fn run_settings_window(backend: Arc<dyn UiBackend>, tokio_handle: tokio::runtime::Handle) {
    launch_single_window(
        "AI Usage Gauge — Settings",
        480.0,
        660.0,
        400.0,
        480.0,
        move |window, cx| cx.new(|cx| SettingsView::new(backend, tokio_handle, window, cx)),
    );
}
