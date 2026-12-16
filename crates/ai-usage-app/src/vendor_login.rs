use ai_usage_core::rate_limits::command_paths::{resolve_command_path, CommandPaths};
use ai_usage_core::types::RateLimitProvider as Provider;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::time::Duration;

pub fn provider(id: &str) -> Option<Provider> {
    match id {
        "login_claude" => Some(Provider::Claude),
        "login_codex" => Some(Provider::Codex),
        "login_gemini" => Some(Provider::Gemini),
        "login_muse" => Some(Provider::Muse),
        "login_kiro" => Some(Provider::Kiro),
        _ => None,
    }
}

fn command(provider: Provider) -> (&'static str, &'static str) {
    match provider {
        Provider::Claude => ("claude", "auth login --claudeai"),
        Provider::Codex => ("codex", "login"),
        Provider::Gemini => ("agy", "login"),
        Provider::Muse => ("muse", "login"),
        Provider::Kiro => ("kiro-cli", "login"),
    }
}

fn quote(value: &str) -> String {
    format!("'{}'", value.replace(char::from(39), "'\\''"))
}

fn script(provider: Provider, binary: &Path) -> String {
    let quoted = quote(&binary.to_string_lossy());
    let mut environment = String::new();
    for key in ["CLAUDE_CONFIG_DIR", "CODEX_HOME"] {
        if let Ok(value) = std::env::var(key) {
            environment.push_str(&format!("export {key}={}\n", quote(&value)));
        } else {
            environment.push_str(&format!("unset {key}\n"));
        }
    }
    let (_, args) = command(provider);
    format!(
        r#"#!/bin/sh
cd "$(dirname "$0")" || exit 1
unset CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
{environment}if {quoted} {args}; then
    touch ./success
    echo 'Signed in. AI Usage Gauge will refresh automatically.'
else
    touch ./failed
    echo 'Sign-in failed. Try again from AI Usage Gauge.'
    exit 1
fi
"#
    )
}

async fn launch(provider: Provider, paths: &CommandPaths) -> std::io::Result<bool> {
    let (name, _) = command(provider);
    let binary = resolve_command_path(paths.get(name), name)
        .ok_or(std::io::ErrorKind::NotFound)?;
    let binary = std::path::absolute(binary)?;
    let dir = tempfile::tempdir()?;
    let file = dir.path().join("Gauge Login.command");
    std::fs::write(&file, script(provider, &binary))?;
    std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o700))?;
    let status = tokio::process::Command::new("/usr/bin/open")
        .args(["-a", "Terminal"])
        .arg(file)
        .status()
        .await?;
    if !status.success() {
        return Err(std::io::Error::other("Terminal launch failed"));
    }
    for _ in 0..1200 {
        if dir.path().join("success").exists() {
            return Ok(true);
        }
        if dir.path().join("failed").exists() {
            return Ok(false);
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
    Ok(false)
}

pub async fn run(rt: &crate::runtime::AppRuntime, provider: Provider) {
    if ai_usage_core::paths::is_sandboxed() {
        return;
    }
    let paths = rt.fetcher_state.read().await.command_paths.clone();
    match launch(provider, &paths).await {
        Ok(true) => {
            if let Some(service) = &rt.rate_limits {
                service.invalidate_login_error(provider).await;
                rt.wake_rate_limits.notify_one();
            }
        }
        Ok(false) => {}
        Err(_) => {
            let _ = tokio::process::Command::new("/usr/bin/osascript")
                .args(["-e", r#"display alert "Could not start sign-in" message "Check that the vendor CLI is installed and its path is correct.""#])
                .status().await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn terminal_commands_report_only_successful_logins() {
        for (key, expected) in [
            ("claude", "auth login --claudeai"),
            ("codex", "login"),
            ("gemini", "login"),
            ("kiro", "login"),
            ("muse", "login"),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let cli = dir.path().join("vendor's cli");
            std::fs::write(
                &cli,
                "#!/bin/sh\necho \"$*\" > args\nexit \"$RETURN_CODE\"\n",
            )
            .unwrap();
            std::fs::set_permissions(&cli, std::fs::Permissions::from_mode(0o700)).unwrap();
            let file = dir.path().join("Gauge Login.command");
            let vendor = provider(&format!("login_{key}")).unwrap();
            std::fs::write(&file, script(vendor, &cli)).unwrap();
            for code in ["1", "0"] {
                let result = std::process::Command::new("/bin/sh")
                    .arg(&file)
                    .env("RETURN_CODE", code)
                    .output()
                    .unwrap();
                assert_eq!(result.status.success(), code == "0");
                assert_eq!(dir.path().join("success").exists(), code == "0");
                assert_eq!(
                    std::fs::read_to_string(dir.path().join("args"))
                        .unwrap()
                        .trim(),
                    expected
                );
            }
        }
    }
}
