//! Dedicated GPUI child-window helper binary for Mac App Store (`Contents/Helpers/ai-usage-gauge-ui`),
//! signed with `com.apple.security.app-sandbox` + `com.apple.security.inherit`.

use std::sync::Arc;

use ai_usage_gauge_app::control_protocol::read_token_from_stdin;
use ai_usage_gauge_app::runtime::local_timezone;
use ai_usage_gauge_app::ui::backend::{ControlHttpBackend, UiBackend};
use ai_usage_gauge_app::ui::{run_dashboard_window, run_settings_window};
use ai_usage_gauge_app::{parse_app_args, AppMode};

fn run() -> Result<(), (i32, String)> {
    let mode = parse_app_args(std::env::args().skip(1)).map_err(|err| (2, err))?;
    let tokio_rt = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .map_err(|e| (1, format!("failed to initialize tokio runtime: {e}")))?;

    match mode {
        AppMode::UiDashboard {
            control_port: Some(port),
        } => {
            let token = read_token_from_stdin().map_err(|err| (1, err))?;
            let backend: Arc<dyn UiBackend> = Arc::new(ControlHttpBackend::new(port, token));
            run_dashboard_window(backend, tokio_rt.handle().clone(), local_timezone());
            Ok(())
        }
        AppMode::UiSettings {
            control_port: Some(port),
        } => {
            let token = read_token_from_stdin().map_err(|err| (1, err))?;
            let backend: Arc<dyn UiBackend> = Arc::new(ControlHttpBackend::new(port, token));
            run_settings_window(backend, tokio_rt.handle().clone());
            Ok(())
        }
        _ => Err((
            2,
            "ai-usage-gauge-ui requires --ui <dashboard|settings> --control-port <port>".into(),
        )),
    }
}

fn main() {
    if let Err((code, msg)) = run() {
        eprintln!("error: {msg}");
        std::process::exit(code);
    }
}
