use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommandPaths {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agy: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub codex: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub muse: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kiro: Option<String>,
}

impl CommandPaths {
    pub fn is_default(&self) -> bool {
        self.agy.is_none() && self.codex.is_none() && self.muse.is_none() && self.kiro.is_none()
    }

    pub fn get(&self, id: &str) -> Option<&str> {
        match id {
            "agy" => self.agy.as_deref(),
            "codex" => self.codex.as_deref(),
            "muse" => self.muse.as_deref(),
            "kiro" | "kiro-cli" => self.kiro.as_deref(),
            _ => None,
        }
    }

    pub fn set(&mut self, id: &str, value: Option<String>) -> Result<(), String> {
        let normalized = value.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty());
        match id {
            "agy" => self.agy = normalized,
            "codex" => self.codex = normalized,
            "muse" => self.muse = normalized,
            "kiro" | "kiro-cli" => self.kiro = normalized,
            other => return Err(format!("unknown command id: {other}")),
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommandPathStatus {
    pub id: String,
    pub label: String,
    pub default_command: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub configured_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resolved_path: Option<String>,
    pub executable: bool,
}

pub fn is_executable_file(path: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        path.metadata()
            .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
    }
    #[cfg(not(unix))]
    {
        path.is_file()
    }
}

pub fn expand_tilde(raw: &str) -> PathBuf {
    if let Some(rest) = raw.strip_prefix("~/") {
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home).join(rest);
        }
    }
    PathBuf::from(raw)
}

pub fn discover_in_path(command_name: &str) -> Option<PathBuf> {
    let mut dirs: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|p| {
            std::env::split_paths(&p)
                .filter(|p| p.is_absolute())
                .collect()
        })
        .unwrap_or_default();
    if let Some(home) = std::env::var_os("HOME") {
        let h = PathBuf::from(home);
        dirs.push(h.join(".local/bin"));
        dirs.push(h.join(".cargo/bin"));
    }
    dirs.extend(["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].map(PathBuf::from));
    dirs.into_iter()
        .map(|dir| dir.join(command_name))
        .find(|path| is_executable_file(path))
}

/// Resolves a CLI binary: if `override_path` is set (non-empty), checks ONLY that path
/// (or searches `$PATH` if the override is a bare command name); otherwise searches `$PATH`.
pub fn resolve_command_path(override_path: Option<&str>, default_command: &str) -> Option<PathBuf> {
    if let Some(raw) = override_path.map(str::trim).filter(|s| !s.is_empty()) {
        let expanded = expand_tilde(raw);
        if expanded.is_absolute() || raw.contains('/') {
            return is_executable_file(&expanded).then_some(expanded);
        }
        return discover_in_path(raw);
    }
    discover_in_path(default_command)
}

pub fn command_path_statuses(paths: &CommandPaths) -> Vec<CommandPathStatus> {
    if crate::paths::is_sandboxed() {
        return Vec::new();
    }
    const SPECS: [(&str, &str, &str); 4] = [
        ("agy", "Gemini (agy)", "agy"),
        ("codex", "Codex (codex)", "codex"),
        ("muse", "Muse (muse)", "muse"),
        ("kiro", "Kiro (kiro-cli)", "kiro-cli"),
    ];
    SPECS
        .into_iter()
        .map(|(id, label, default_cmd)| {
            let configured = paths.get(id).map(str::to_owned);
            let resolved = resolve_command_path(configured.as_deref(), default_cmd);
            let executable = resolved.is_some();
            CommandPathStatus {
                id: id.to_owned(),
                label: label.to_owned(),
                default_command: default_cmd.to_owned(),
                configured_path: configured,
                resolved_path: resolved.map(|p| p.to_string_lossy().into_owned()),
                executable,
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn command_paths_set_and_resolve_missing_override() {
        let mut cp = CommandPaths::default();
        assert!(cp.is_default());
        cp.set("agy", Some("  /nonexistent/path/to/agy  ".into()))
            .unwrap();
        assert_eq!(cp.get("agy"), Some("/nonexistent/path/to/agy"));
        assert!(resolve_command_path(cp.get("agy"), "agy").is_none());

        // Blank resets back to default ($PATH)
        cp.set("agy", Some("   ".into())).unwrap();
        assert!(cp.is_default());
        assert!(cp.set("unknown-cmd", None).is_err());
    }
}
