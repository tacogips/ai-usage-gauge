use crate::types::{
    RateLimitCreditUnit, RateLimitCredits, RateLimitErrorCode as Code, RateLimitObservation,
};
use chrono::{DateTime, NaiveDate, Utc};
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
    dirs.into_iter()
        .map(|dir| dir.join("kiro-cli"))
        .find(|path| {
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

pub fn strip_ansi(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut output = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            0x1b if i + 1 < bytes.len() => {
                let kind = bytes[i + 1];
                i += 2;
                if kind == b'[' {
                    while i < bytes.len() {
                        let byte = bytes[i];
                        i += 1;
                        if (0x40..=0x7e).contains(&byte) {
                            break;
                        }
                    }
                } else if kind == b']' {
                    while i < bytes.len() {
                        if bytes[i] == 7 {
                            i += 1;
                            break;
                        }
                        if bytes[i] == 0x1b && bytes.get(i + 1) == Some(&b'\\') {
                            i += 2;
                            break;
                        }
                        i += 1;
                    }
                }
            }
            b'\r' => {
                output.push(b'\n');
                i += 1;
                if bytes.get(i) == Some(&b'\n') {
                    i += 1;
                }
            }
            byte => {
                output.push(byte);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&output).into_owned()
}

fn number(text: &str) -> Result<f64, Code> {
    let value = text
        .trim()
        .replace(',', "")
        .parse::<f64>()
        .map_err(|_| Code::InvalidResponse)?;
    if !value.is_finite() || value < 0.0 {
        return Err(Code::InvalidResponse);
    }
    Ok(value)
}

fn credits(
    used: f64,
    limit: f64,
    percent: Option<f64>,
    reset: Option<DateTime<Utc>>,
) -> RateLimitCredits {
    RateLimitCredits {
        unit: RateLimitCreditUnit::Credits,
        enabled: true,
        unlimited: false,
        used: Some(used),
        limit: Some(limit),
        balance: Some((limit - used).max(0.0)),
        used_percent: percent.or_else(|| (limit > 0.0).then_some(used / limit * 100.0)),
        resets_at: reset,
    }
}

pub fn parse(raw: &str, now: DateTime<Utc>) -> Result<RateLimitObservation, Code> {
    let stripped = strip_ansi(raw);
    let mut plan_type = None;
    let mut reset = None;
    let mut primary = None;
    let mut fallback = None;
    for line in stripped.lines() {
        let line = line.trim();
        let lower = line.to_ascii_lowercase();
        if lower.contains("estimated usage") {
            let segments: Vec<_> = line.split('|').map(str::trim).collect();
            if let Some(plan) = segments.get(2).filter(|s| !s.is_empty()) {
                plan_type = Some((*plan).to_owned());
            }
            if let Some(index) = lower.find("resets on ") {
                let date = line[index + "resets on ".len()..].trim_start();
                reset = date
                    .get(..10)
                    .and_then(|date| NaiveDate::parse_from_str(date, "%Y-%m-%d").ok())
                    .and_then(|date| date.and_hms_opt(0, 0, 0))
                    .map(|date| date.and_utc());
            }
        }
        if lower.starts_with("credits (") && lower.contains(" covered in plan)") {
            let start = "credits (".len();
            let end = lower
                .find(" covered in plan)")
                .ok_or(Code::InvalidResponse)?;
            let inside = &line[start..end];
            let (used, limit) = inside.split_once(" of ").ok_or(Code::InvalidResponse)?;
            let used = number(used)?;
            let limit = number(limit)?;
            let rest = line[end + " covered in plan)".len()..].trim();
            let percent = if rest.is_empty() {
                None
            } else {
                let rest = rest.strip_prefix(',').ok_or(Code::InvalidResponse)?.trim();
                let value = rest.split_whitespace().next().unwrap_or("");
                Some(number(
                    value.strip_suffix('%').ok_or(Code::InvalidResponse)?,
                )?)
            };
            primary = Some((used, limit, percent));
        } else if (lower.starts_with("trial credits:") || lower.starts_with("bonus credits:"))
            && fallback.is_none()
        {
            let Some((_, value)) = line.split_once(':') else {
                continue;
            };
            let value = value.split_whitespace().next().unwrap_or("");
            if let Some((used, limit)) = value.split_once('/') {
                fallback = Some((used.to_owned(), limit.to_owned()));
            }
        }
    }
    let (used, limit, percent) = match primary {
        Some(primary) => primary,
        None => {
            let (used, limit) = fallback.ok_or(Code::InvalidResponse)?;
            (number(&used)?, number(&limit)?, None)
        }
    };
    Ok(RateLimitObservation {
        plan_type,
        observed_at: now,
        windows: vec![],
        credits: Some(credits(used, limit, percent, reset)),
    })
}

pub fn classify_error(output: &str) -> Code {
    let lower = output.to_ascii_lowercase();
    if [
        "not logged in",
        "kiro-cli login",
        "kiro_api_key",
        "no credentials",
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
    let (mut status, mut stdout, mut stderr) = run(binary, directory.path(), true, deadline)?;
    let mut combined = format!("{}\n{}", strip_ansi(&stdout), strip_ansi(&stderr));
    let lower = combined.to_ascii_lowercase();
    if !status
        && lower.contains("--v2")
        && [
            "unexpected argument",
            "unrecognized",
            "unknown option",
            "unknown argument",
        ]
        .iter()
        .any(|s| lower.contains(s))
    {
        (status, stdout, stderr) = run(binary, directory.path(), false, deadline)?;
        combined = format!("{}\n{}", strip_ansi(&stdout), strip_ansi(&stderr));
    }
    if status {
        parse(&stdout, Utc::now()).map_err(|_| classify_error(&combined))
    } else {
        Err(classify_error(&combined))
    }
}

#[cfg(unix)]
fn run(
    binary: &Path,
    directory: &Path,
    v2: bool,
    deadline: Instant,
) -> Result<(bool, String, String), Code> {
    use std::{
        io::Read,
        os::{fd::AsRawFd, unix::process::CommandExt},
        process::{Command, Stdio},
    };
    if Instant::now() >= deadline {
        return Err(Code::Timeout);
    }
    let mut command = Command::new(binary);
    command.arg("chat");
    if v2 {
        command.arg("--v2");
    }
    command
        .args(["--no-interactive", "/usage"])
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
fn run(_: &Path, _: &Path, _: bool, _: Instant) -> Result<(bool, String, String), Code> {
    Err(Code::InvalidResponse)
}
