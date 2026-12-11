use std::sync::Arc;
use std::time::Duration;

use ai_usage_core::paths::AppPaths;

use ai_usage_gauge_app::control_protocol::read_token_from_stdin;
use ai_usage_gauge_app::runtime::{build_runtime, local_timezone};
use ai_usage_gauge_app::tray_runtime::run_resident_tray;
use ai_usage_gauge_app::ui::backend::{
    resolve_direct_dashboard_backend, resolve_direct_settings_backend, ControlHttpBackend,
    InProcessBackend, UiBackend,
};
use ai_usage_gauge_app::ui::{run_dashboard_window, run_settings_window};
use ai_usage_gauge_app::{parse_app_args, AppMode};

fn build_tokio_runtime() -> Result<tokio::runtime::Runtime, String> {
    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .map_err(|e| format!("failed to initialize tokio runtime: {e}"))
}

fn spawn_standalone_refresh_loop(
    runtime: Arc<ai_usage_gauge_app::runtime::AppRuntime>,
    handle: &tokio::runtime::Handle,
) {
    let interval_secs = u64::from(runtime.config.poll_interval_seconds).max(10);
    handle.spawn(async move {
        let _ = runtime.refresh_committed().await;
        let mut ticker = tokio::time::interval(Duration::from_secs(interval_secs));
        ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        ticker.tick().await;
        loop {
            ticker.tick().await;
            let _ = runtime.refresh_committed().await;
        }
    });
}

fn run() -> Result<(), (i32, String)> {
    let mode = parse_app_args(std::env::args().skip(1)).map_err(|err| (2, err))?;
    let paths = AppPaths::production();

    match mode {
        AppMode::Resident => {
            // Zero-GPU resident menu-bar mode: never touches GPUI or Metal.
            run_resident_tray(paths).map_err(|err| (1, err))?;
        }
        AppMode::DashboardOnly => {
            let tokio_rt = build_tokio_runtime().map_err(|err| (1, err))?;
            let runtime = build_runtime(&paths, tokio_rt.handle()).map_err(|err| (1, err))?;
            let tz = runtime.tz;
            spawn_standalone_refresh_loop(Arc::clone(&runtime), tokio_rt.handle());
            let backend: Arc<dyn UiBackend> = Arc::new(InProcessBackend::new(runtime));
            run_dashboard_window(backend, tokio_rt.handle().clone(), tz);
        }
        AppMode::UiDashboard {
            control_port: Some(port),
        } => {
            let token = read_token_from_stdin().map_err(|err| (1, err))?;
            let tokio_rt = build_tokio_runtime().map_err(|err| (1, err))?;
            let backend: Arc<dyn UiBackend> = Arc::new(ControlHttpBackend::new(port, token));
            run_dashboard_window(backend, tokio_rt.handle().clone(), local_timezone());
        }
        AppMode::UiDashboard { control_port: None } => {
            let tokio_rt = build_tokio_runtime().map_err(|err| (1, err))?;
            let backend = resolve_direct_dashboard_backend(&paths, tokio_rt.handle())
                .map_err(|err| (1, err))?;
            run_dashboard_window(backend, tokio_rt.handle().clone(), local_timezone());
        }
        AppMode::UiSettings {
            control_port: Some(port),
        } => {
            let token = read_token_from_stdin().map_err(|err| (1, err))?;
            let tokio_rt = build_tokio_runtime().map_err(|err| (1, err))?;
            let backend: Arc<dyn UiBackend> = Arc::new(ControlHttpBackend::new(port, token));
            run_settings_window(backend, tokio_rt.handle().clone());
        }
        AppMode::UiSettings { control_port: None } => {
            let tokio_rt = build_tokio_runtime().map_err(|err| (1, err))?;
            let backend = resolve_direct_settings_backend(&paths);
            run_settings_window(backend, tokio_rt.handle().clone());
        }
    }

    Ok(())
}

fn main() {
    if let Err((code, msg)) = run() {
        eprintln!("ai-usage-gauge-app: {msg}");
        std::process::exit(code);
    }
}
