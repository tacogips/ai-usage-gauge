use std::io::{BufRead, Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::process::ChildStdin;
use std::time::Duration;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

pub const CONTROL_TOKEN_HEADER: &str = "x-ai-usage-gauge-control-token";
pub const MAX_CONTROL_BODY_BYTES: usize = 1_048_576;
const PROBE_TIMEOUT: Duration = Duration::from_millis(500);

/// Constant-time equality comparison for bearer tokens.
pub fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ControlRefreshResponse {
    pub status: String,
    pub refreshed_at: DateTime<Utc>,
    pub succeeded: Vec<String>,
    pub failed: Vec<String>,
    pub machines: Vec<serde_json::Value>,
}

/// Fail-closed validation gate for loopback control HTTP requests.
/// Enforces:
/// 1. Reject `OPTIONS` (`405 method_not_allowed`)
/// 2. Exact `Host: 127.0.0.1:<expected_port>` (`403 forbidden_host`)
/// 3. Constant-time `X-AI-Usage-Gauge-Control-Token` match (`403 forbidden`)
/// 4. Body length `<= MAX_CONTROL_BODY_BYTES` (`413 payload_too_large`)
pub fn validate_control_request(
    method: &str,
    host: Option<&str>,
    token_header: Option<&str>,
    expected_port: u16,
    expected_token: &str,
    body_len: usize,
) -> Result<(), (u16, &'static str, &'static str)> {
    if method.eq_ignore_ascii_case("OPTIONS") {
        return Err((405, "method_not_allowed", "OPTIONS is not supported."));
    }
    let expected_host = format!("127.0.0.1:{expected_port}");
    if host != Some(expected_host.as_str()) {
        return Err((
            403,
            "forbidden_host",
            "Host header does not match loopback control server.",
        ));
    }
    match token_header {
        Some(token) if constant_time_eq(token.as_bytes(), expected_token.as_bytes()) => {}
        _ => {
            return Err((403, "forbidden", "Missing or invalid control token."));
        }
    }
    if body_len > MAX_CONTROL_BODY_BYTES {
        return Err((
            413,
            "payload_too_large",
            "Request body exceeds 1 MiB limit.",
        ));
    }
    Ok(())
}

/// Writes the per-session bearer token as a single line to a child process's `stdin` and closes it.
pub fn write_token_to_stdin(mut stdin: ChildStdin, token: &str) -> std::io::Result<()> {
    writeln!(stdin, "{token}")?;
    stdin.flush()?;
    drop(stdin);
    Ok(())
}

/// Reads a single trimmed non-empty control token line from `stdin`.
pub fn read_token_from_stdin() -> Result<String, String> {
    let stdin = std::io::stdin();
    let mut line = String::new();
    stdin
        .lock()
        .read_line(&mut line)
        .map_err(|e| format!("failed to read control token from stdin: {e}"))?;
    let trimmed = line.trim().to_owned();
    if trimmed.is_empty() {
        return Err("control token from stdin was empty".into());
    }
    Ok(trimmed)
}

/// Synchronous 500ms-timeout loopback health probe over raw `std::net::TcpStream`.
/// Returns `true` iff `GET /api/health` with exact `Host` and control token responds HTTP `200`.
pub fn probe_control_health(port: u16, token: &str) -> bool {
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    let Ok(mut stream) = TcpStream::connect_timeout(&addr, PROBE_TIMEOUT) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(PROBE_TIMEOUT));
    let _ = stream.set_write_timeout(Some(PROBE_TIMEOUT));

    let request = format!(
        "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nX-AI-Usage-Gauge-Control-Token: {token}\r\nConnection: close\r\n\r\n"
    );
    if stream.write_all(request.as_bytes()).is_err() {
        return false;
    }

    let mut buf = [0u8; 256];
    let Ok(n) = stream.read(&mut buf) else {
        return false;
    };
    if n == 0 {
        return false;
    }
    let header_prefix = String::from_utf8_lossy(&buf[..n]);
    let Some(status_line) = header_prefix.lines().next() else {
        return false;
    };
    status_line.starts_with("HTTP/1.1 200") || status_line.starts_with("HTTP/1.0 200")
}
