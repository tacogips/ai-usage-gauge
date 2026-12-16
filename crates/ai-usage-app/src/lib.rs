pub mod child_manager;
pub mod control_protocol;
pub mod control_server;
pub mod dashboard_colors;
pub mod dashboard_model;
pub mod launch_at_login;
pub mod runtime;
pub mod sandbox_bookmarks;
pub mod settings_model;
pub mod state_lock;
pub mod tray_icons;
pub mod tray_menu;
pub mod tray_runtime;
#[cfg(target_os = "macos")]
mod vendor_login;
pub mod ui;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AppMode {
    Resident,
    DashboardOnly,
    UiDashboard { control_port: Option<u16> },
    UiSettings { control_port: Option<u16> },
}

pub fn parse_app_args<I>(args: I) -> Result<AppMode, String>
where
    I: IntoIterator<Item = String>,
{
    let mut iter = args.into_iter();
    let mut dashboard_only = false;
    let mut ui_target: Option<String> = None;
    let mut control_port: Option<u16> = None;

    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--dashboard-only" => {
                if dashboard_only {
                    return Err("duplicate flag: --dashboard-only".into());
                }
                dashboard_only = true;
            }
            "--ui" => {
                if ui_target.is_some() {
                    return Err("duplicate flag: --ui".into());
                }
                let target = iter
                    .next()
                    .ok_or_else(|| "--ui requires a value (dashboard | settings)".to_owned())?;
                if target != "dashboard" && target != "settings" {
                    return Err(format!(
                        "invalid --ui target '{target}' (expected 'dashboard' or 'settings')"
                    ));
                }
                ui_target = Some(target);
            }
            "--control-port" => {
                if control_port.is_some() {
                    return Err("duplicate flag: --control-port".into());
                }
                let raw = iter
                    .next()
                    .ok_or_else(|| "--control-port requires a numeric port".to_owned())?;
                let port: u16 = raw
                    .parse()
                    .map_err(|_| format!("invalid --control-port value '{raw}'"))?;
                if port == 0 {
                    return Err("--control-port must be greater than 0".into());
                }
                control_port = Some(port);
            }
            other => {
                return Err(format!("unknown argument: {other}"));
            }
        }
    }

    if dashboard_only && (ui_target.is_some() || control_port.is_some()) {
        return Err("--dashboard-only cannot be combined with --ui or --control-port".into());
    }

    if control_port.is_some() && ui_target.is_none() {
        return Err("--control-port requires --ui <dashboard|settings>".into());
    }

    if dashboard_only {
        return Ok(AppMode::DashboardOnly);
    }

    match ui_target.as_deref() {
        None => Ok(AppMode::Resident),
        Some("dashboard") => Ok(AppMode::UiDashboard { control_port }),
        Some("settings") => Ok(AppMode::UiSettings { control_port }),
        Some(other) => Err(format!("invalid --ui target '{other}'")),
    }
}
