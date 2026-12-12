use std::collections::HashMap;
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::control_protocol::write_token_to_stdin;

const TERMINATE_GRACE_PERIOD: Duration = Duration::from_millis(500);
const TERMINATE_POLL_INTERVAL: Duration = Duration::from_millis(20);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum UiWindowKind {
    Dashboard,
    Settings,
}

impl UiWindowKind {
    fn cli_arg(self) -> &'static str {
        match self {
            Self::Dashboard => "dashboard",
            Self::Settings => "settings",
        }
    }
}

/// Manages on-demand GPUI child processes (at most one per `UiWindowKind`).
/// Never reads, writes, or deletes `<state_dir>/control.json`.
pub struct ChildManager {
    children: Mutex<HashMap<UiWindowKind, Child>>,
}

impl Default for ChildManager {
    fn default() -> Self {
        Self::new()
    }
}

impl ChildManager {
    pub fn new() -> Self {
        Self {
            children: Mutex::new(HashMap::new()),
        }
    }

    pub fn is_running(&self, kind: UiWindowKind) -> bool {
        let Ok(mut guard) = self.children.lock() else {
            return false;
        };
        reap_if_exited(&mut guard, kind);
        guard.contains_key(&kind)
    }

    /// Reaps any exited child of `kind`; if still alive, activates its PID without spawning
    /// a duplicate; otherwise spawns `current_exe --ui <kind> --control-port <port>` and
    /// delivers the bearer token over `stdin`.
    pub fn open_or_focus(
        &self,
        kind: UiWindowKind,
        control_port: u16,
        control_token: &str,
    ) -> Result<(), String> {
        let mut guard = self
            .children
            .lock()
            .map_err(|_| "child manager lock poisoned".to_owned())?;

        reap_if_exited(&mut guard, kind);
        if let Some(existing) = guard.get(&kind) {
            let pid = existing.id();
            drop(guard);
            activate_pid(pid);
            return Ok(());
        }

        let exe = resolve_ui_helper_exe()?;
        let mut child = Command::new(&exe)
            .arg("--ui")
            .arg(kind.cli_arg())
            .arg("--control-port")
            .arg(control_port.to_string())
            .stdin(Stdio::piped())
            .spawn()
            .map_err(|e| format!("failed to spawn UI child {}: {e}", exe.display()))?;

        let Some(stdin) = child.stdin.take() else {
            let _ = child.kill();
            let _ = child.wait();
            return Err("spawned UI child missing piped stdin".into());
        };
        if let Err(err) = write_token_to_stdin(stdin, control_token) {
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!("failed to write control token to UI child: {err}"));
        }

        guard.insert(kind, child);
        Ok(())
    }

    /// Sends `SIGTERM` to all tracked children, waits up to 500ms total for clean exit,
    /// and force-kills any stragglers. Never touches `<state_dir>/control.json`.
    pub fn terminate_all(&self) {
        let mut tracked: Vec<Child> = {
            let Ok(mut guard) = self.children.lock() else {
                return;
            };
            guard.drain().map(|(_, child)| child).collect()
        };

        if tracked.is_empty() {
            return;
        }

        for child in &mut tracked {
            if matches!(child.try_wait(), Ok(None)) {
                let pid = child.id();
                if pid > 0 && pid <= i32::MAX as u32 {
                    unsafe {
                        libc::kill(pid as libc::pid_t, libc::SIGTERM);
                    }
                }
            }
        }

        let deadline = Instant::now() + TERMINATE_GRACE_PERIOD;
        loop {
            tracked.retain_mut(|child| matches!(child.try_wait(), Ok(None)));
            if tracked.is_empty() || Instant::now() >= deadline {
                break;
            }
            std::thread::sleep(TERMINATE_POLL_INTERVAL);
        }

        for child in &mut tracked {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

fn resolve_ui_helper_exe() -> Result<std::path::PathBuf, String> {
    let current = std::env::current_exe()
        .map_err(|e| format!("failed to resolve current executable: {e}"))?;
    if let Some(contents_dir) = current.parent().and_then(|p| p.parent()) {
        let helper = contents_dir.join("Helpers").join("ai-usage-gauge-ui");
        if helper.is_file() {
            return Ok(helper);
        }
    }
    Ok(current)
}

fn reap_if_exited(children: &mut HashMap<UiWindowKind, Child>, kind: UiWindowKind) {
    let exited = match children.get_mut(&kind) {
        Some(child) => !matches!(child.try_wait(), Ok(None)),
        None => false,
    };
    if exited {
        children.remove(&kind);
    }
}

#[cfg(target_os = "macos")]
fn activate_pid(pid: u32) {
    use objc2_app_kit::{NSApplicationActivationOptions, NSRunningApplication};

    if pid == 0 || pid > i32::MAX as u32 {
        return;
    }
    if let Some(app) = NSRunningApplication::runningApplicationWithProcessIdentifier(pid as i32) {
        #[allow(deprecated)]
        let _ = app.activateWithOptions(NSApplicationActivationOptions::ActivateIgnoringOtherApps);
    }
}

#[cfg(not(target_os = "macos"))]
fn activate_pid(_pid: u32) {}
