use crate::types::{
    RateLimitErrorCode as Code, RateLimitObservation, RateLimitWindow, RateLimitWindowKind,
};
use chrono::{DateTime, Utc};
use serde_json::Value;
use std::{
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

pub fn discover() -> Option<PathBuf> {
    let mut dirs: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|path| {
            std::env::split_paths(&path)
                .filter(|p| p.is_absolute())
                .collect()
        })
        .unwrap_or_default();
    if let Some(home) = std::env::var_os("HOME") {
        dirs.push(PathBuf::from(home).join(".local/bin"));
    }
    dirs.extend(["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].map(PathBuf::from));
    dirs.into_iter().map(|dir| dir.join("muse")).find(|path| {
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
    })
}

fn parse_timestamp(value: Option<&Value>) -> Option<DateTime<Utc>> {
    let value = value?;
    if let Some(ms) = value.as_i64() {
        // Distinguish epoch milliseconds (>= 1e12) from epoch seconds.
        return if ms.abs() >= 1_000_000_000_000 {
            DateTime::from_timestamp_millis(ms)
        } else {
            DateTime::from_timestamp(ms, 0)
        };
    }
    if let Some(raw) = value.as_f64().filter(|v| v.is_finite()) {
        let ms = raw.round() as i64;
        return if ms.abs() >= 1_000_000_000_000 {
            DateTime::from_timestamp_millis(ms)
        } else {
            DateTime::from_timestamp(ms, 0)
        };
    }
    value
        .as_str()
        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .map(|d| d.with_timezone(&Utc))
}

fn parse_window(
    obj: &serde_json::Map<String, Value>,
    kind: RateLimitWindowKind,
    default_seconds: u64,
) -> Result<RateLimitWindow, Code> {
    let used = obj
        .get("usedPercent")
        .or_else(|| obj.get("used_percent"))
        .and_then(Value::as_f64)
        .ok_or(Code::InvalidResponse)?;
    if !used.is_finite() || used < 0.0 {
        return Err(Code::InvalidResponse);
    }
    let window_seconds = obj
        .get("windowDurationMins")
        .or_else(|| obj.get("window_duration_mins"))
        .and_then(Value::as_u64)
        .filter(|&m| m > 0)
        .map(|m| m.saturating_mul(60))
        .unwrap_or(default_seconds);
    let resets_at = parse_timestamp(
        obj.get("resetsAtMs")
            .or_else(|| obj.get("resets_at_ms"))
            .or_else(|| obj.get("resetsAt"))
            .or_else(|| obj.get("resets_at")),
    );
    Ok(RateLimitWindow {
        kind,
        window_seconds,
        used_percent: used,
        remaining_percent: (100.0 - used).clamp(0.0, 100.0),
        resets_at,
    })
}

pub fn parse(raw: &str, now: DateTime<Utc>) -> Result<RateLimitObservation, Code> {
    let root: Value = serde_json::from_str(raw.trim()).map_err(|_| Code::InvalidResponse)?;
    let obj = root.as_object().ok_or(Code::InvalidResponse)?;

    let allowance = obj.get("allowance").and_then(Value::as_object);
    let Some(allowance) = allowance else {
        let reason = obj
            .get("reason")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_ascii_lowercase();
        return match reason.as_str() {
            // Before the first turn in a new subscription window, Meta's server omits the
            // allowance payload; treat both windows as 0% used (100% remaining) with unknown reset.
            "server_sent_no_usage" => Ok(RateLimitObservation {
                plan_type: None,
                observed_at: now,
                windows: vec![
                    RateLimitWindow {
                        kind: RateLimitWindowKind::FiveHour,
                        window_seconds: 18_000,
                        used_percent: 0.0,
                        remaining_percent: 100.0,
                        resets_at: None,
                    },
                    RateLimitWindow {
                        kind: RateLimitWindowKind::Weekly,
                        window_seconds: 604_800,
                        used_percent: 0.0,
                        remaining_percent: 100.0,
                        resets_at: None,
                    },
                ],
                credits: None,
            }),
            "not_logged_in" | "api_key" | "no_allowance" => Err(Code::CredentialsMissing),
            "unauthorized" | "token_expired" => Err(Code::Unauthorized),
            _ => Err(Code::InvalidResponse),
        };
    };

    let plan_type = allowance
        .get("tier")
        .or_else(|| allowance.get("planType"))
        .or_else(|| allowance.get("plan_type"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);

    let observed_at = parse_timestamp(
        allowance
            .get("observedAtMs")
            .or_else(|| allowance.get("observed_at_ms"))
            .or_else(|| allowance.get("observedAt"))
            .or_else(|| allowance.get("observed_at")),
    )
    .unwrap_or(now);

    let mut windows = Vec::new();
    if let Some(w) = allowance
        .get("window")
        .or_else(|| allowance.get("fiveHour"))
        .or_else(|| allowance.get("five_hour"))
        .and_then(Value::as_object)
    {
        windows.push(parse_window(w, RateLimitWindowKind::FiveHour, 18_000)?);
    }
    if let Some(w) = allowance.get("weekly").and_then(Value::as_object) {
        windows.push(parse_window(w, RateLimitWindowKind::Weekly, 604_800)?);
    }

    if windows.is_empty() {
        return Err(Code::InvalidResponse);
    }

    Ok(RateLimitObservation {
        plan_type,
        observed_at,
        windows,
        credits: None,
    })
}

pub fn classify_error(output: &str) -> Code {
    let lower = output.to_ascii_lowercase();
    if [
        "not logged in",
        "muse login",
        "no credentials",
        "no_allowance",
        "api_key",
    ]
    .iter()
    .any(|s| lower.contains(s))
    {
        Code::CredentialsMissing
    } else if [
        "unauthorized",
        "token expired",
        "session expired",
        "invalid token",
        "authentication failed",
        "401",
        "403",
    ]
    .iter()
    .any(|s| lower.contains(s))
    {
        Code::Unauthorized
    } else if ["rate limit", "too many requests", "429", "throttl"]
        .iter()
        .any(|s| lower.contains(s))
    {
        Code::RateLimited
    } else {
        Code::InvalidResponse
    }
}

pub fn fetch(binary: &Path, timeout: Duration) -> Result<RateLimitObservation, Code> {
    let deadline = Instant::now().checked_add(timeout).ok_or(Code::Timeout)?;
    let mut builder = tempfile::Builder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        builder.permissions(std::fs::Permissions::from_mode(0o700));
    }
    let directory = builder.tempdir().map_err(|_| Code::InvalidResponse)?;
    let (status, stdout, stderr) = run(binary, directory.path(), deadline)?;
    if status {
        parse(&stdout, Utc::now()).map_err(|code| {
            if code == Code::InvalidResponse {
                classify_error(&format!("{stdout}\n{stderr}"))
            } else {
                code
            }
        })
    } else {
        Err(classify_error(&format!("{stdout}\n{stderr}")))
    }
}

#[cfg(unix)]
fn run(binary: &Path, directory: &Path, deadline: Instant) -> Result<(bool, String, String), Code> {
    use std::{
        io::Read,
        os::{fd::AsRawFd, unix::process::CommandExt},
        process::{Command, Stdio},
    };
    if Instant::now() >= deadline {
        return Err(Code::Timeout);
    }
    let mut command = Command::new(binary);
    command
        .args(["usage", "--json"])
        .current_dir(directory)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .env("NO_COLOR", "1")
        .process_group(0);
    let child = command.spawn().map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            Code::CliMissing
        } else {
            Code::InvalidResponse
        }
    })?;
    let pgid = child.id() as i32;
    struct Group {
        child: std::process::Child,
        pgid: i32,
        reaped: bool,
    }
    impl Drop for Group {
        fn drop(&mut self) {
            unsafe {
                libc::kill(-self.pgid, libc::SIGKILL);
            }
            if !self.reaped {
                let _ = self.child.kill();
                let end = Instant::now() + Duration::from_millis(250);
                while Instant::now() < end {
                    if self.child.try_wait().ok().flatten().is_some() {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(2));
                }
            }
        }
    }
    let mut group = Group {
        child,
        pgid,
        reaped: false,
    };
    let mut out = group.child.stdout.take().ok_or(Code::InvalidResponse)?;
    let mut err = group.child.stderr.take().ok_or(Code::InvalidResponse)?;
    for fd in [out.as_raw_fd(), err.as_raw_fd()] {
        let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
        if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
            return Err(Code::InvalidResponse);
        }
    }
    let mut data = [Vec::new(), Vec::new()];
    let mut eof = [false, false];
    let mut status = None;
    loop {
        if status.is_none() {
            status = group.child.try_wait().map_err(|_| Code::InvalidResponse)?;
            group.reaped = status.is_some();
        }
        if status.is_some() && eof.iter().all(|done| *done) {
            break;
        }
        let now = Instant::now();
        if now >= deadline {
            return Err(Code::Timeout);
        }
        let mut fds = [
            libc::pollfd {
                fd: if eof[0] { -1 } else { out.as_raw_fd() },
                events: libc::POLLIN,
                revents: 0,
            },
            libc::pollfd {
                fd: if eof[1] { -1 } else { err.as_raw_fd() },
                events: libc::POLLIN,
                revents: 0,
            },
        ];
        let wait = deadline.saturating_duration_since(now).as_millis().min(50) as i32;
        let polled =
            unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as libc::nfds_t, wait.max(1)) };
        if polled < 0 {
            if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return Err(Code::InvalidResponse);
        }
        for index in 0..2 {
            if eof[index] || fds[index].revents == 0 {
                continue;
            }
            let reader: &mut dyn Read = if index == 0 { &mut out } else { &mut err };
            for _ in 0..16 {
                let mut buf = [0u8; 8192];
                match reader.read(&mut buf) {
                    Ok(0) => {
                        eof[index] = true;
                        break;
                    }
                    Ok(n) => {
                        let keep = n.min(65_536usize.saturating_sub(data[index].len()));
                        data[index].extend_from_slice(&buf[..keep]);
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => break,
                    Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                    Err(_) => return Err(Code::InvalidResponse),
                }
            }
        }
    }
    Ok((
        status.is_some_and(|s| s.success()),
        String::from_utf8_lossy(&data[0]).into_owned(),
        String::from_utf8_lossy(&data[1]).into_owned(),
    ))
}

#[cfg(not(unix))]
fn run(_: &Path, _: &Path, _: Instant) -> Result<(bool, String, String), Code> {
    Err(Code::InvalidResponse)
}
