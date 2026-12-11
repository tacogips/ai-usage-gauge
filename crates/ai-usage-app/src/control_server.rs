use std::collections::HashMap;
use std::sync::Arc;

use http_body_util::{BodyExt, Full, Limited};
use hyper::body::{Bytes, Incoming};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper::{Request, Response, StatusCode};
use hyper_util::rt::TokioIo;
use serde::Serialize;
use serde_json::json;
use tokio::net::TcpListener;
use tokio::sync::oneshot;
use tokio::task::JoinHandle;

use ai_usage_core::dashboard::RouterRequest;

use crate::control_protocol::{
    validate_control_request, CONTROL_TOKEN_HEADER, MAX_CONTROL_BODY_BYTES,
};
use crate::launch_at_login::LaunchAtLoginController;
use crate::runtime::AppRuntime;
use crate::settings_model::{build_settings_snapshot, SettingsToggleRequest};

pub struct ControlServerHandle {
    pub port: u16,
    pub token: String,
    shutdown_tx: Option<oneshot::Sender<()>>,
    join: Option<JoinHandle<()>>,
}

impl ControlServerHandle {
    pub async fn stop(mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(join) = self.join.take() {
            let _ = join.await;
        }
    }
}

/// Starts the authenticated loopback control HTTP server on `127.0.0.1:0`.
pub async fn start_control_server(
    runtime: Arc<AppRuntime>,
    token: String,
) -> std::io::Result<ControlServerHandle> {
    let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
    let port = listener.local_addr()?.port();
    let (shutdown_tx, mut shutdown_rx) = oneshot::channel::<()>();

    let expected_token = Arc::new(token.clone());
    let join = tokio::spawn(async move {
        loop {
            tokio::select! {
                _ = &mut shutdown_rx => {
                    break;
                }
                accepted = listener.accept() => {
                    let Ok((stream, _peer)) = accepted else {
                        continue;
                    };
                    let runtime = runtime.clone();
                    let expected_token = expected_token.clone();
                    tokio::spawn(async move {
                        let io = TokioIo::new(stream);
                        let service = service_fn(move |req: Request<Incoming>| {
                            let runtime = runtime.clone();
                            let expected_token = expected_token.clone();
                            async move {
                                handle_control_request(req, runtime, port, &expected_token).await
                            }
                        });
                        let _ = http1::Builder::new()
                            .keep_alive(false)
                            .serve_connection(io, service)
                            .await;
                    });
                }
            }
        }
    });

    Ok(ControlServerHandle {
        port,
        token,
        shutdown_tx: Some(shutdown_tx),
        join: Some(join),
    })
}

async fn handle_control_request(
    req: Request<Incoming>,
    runtime: Arc<AppRuntime>,
    bound_port: u16,
    expected_token: &str,
) -> Result<Response<Full<Bytes>>, std::convert::Infallible> {
    let method = req.method().as_str().to_owned();
    let uri = req.uri().clone();
    let path = uri.path().to_owned();
    let query = uri.query().unwrap_or("").to_owned();

    let mut headers = HashMap::new();
    for (name, value) in req.headers() {
        if let Ok(text) = value.to_str() {
            headers.insert(name.as_str().to_ascii_lowercase(), text.to_owned());
        }
    }

    let host = headers.get("host").map(String::as_str);
    let token_header = headers.get(CONTROL_TOKEN_HEADER).map(String::as_str);

    // 1. Fail-closed gate BEFORE reading body or dispatching.
    if let Err((status, code, msg)) =
        validate_control_request(&method, host, token_header, bound_port, expected_token, 0)
    {
        return Ok(json_error(status, code, msg));
    }

    // 2. Bounded body read (enforces <= 1 MiB).
    let limited = Limited::new(req.into_body(), MAX_CONTROL_BODY_BYTES);
    let body = match limited.collect().await {
        Ok(collected) => collected.to_bytes().to_vec(),
        Err(_) => {
            return Ok(json_error(
                413,
                "payload_too_large",
                "Request body exceeds 1 MiB limit.",
            ));
        }
    };

    if let Err((status, code, msg)) = validate_control_request(
        &method,
        host,
        token_header,
        bound_port,
        expected_token,
        body.len(),
    ) {
        return Ok(json_error(status, code, msg));
    }

    // 3. Route dispatch.
    if path.starts_with("/api/") || path == "/api" {
        let router_req = RouterRequest {
            method,
            path,
            query,
            headers,
            body,
            is_trusted_ipc: true,
            expected_port: None,
        };
        let resp = runtime.router.route(router_req).await;
        let status = StatusCode::from_u16(resp.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
        let http_resp = Response::builder()
            .status(status)
            .header("Content-Type", resp.content_type)
            .header("Cache-Control", "no-store")
            .body(Full::new(Bytes::from(resp.body)))
            .unwrap_or_else(|_| Response::new(Full::new(Bytes::new())));
        return Ok(http_resp);
    }

    let normalized_path = path.trim_end_matches('/');
    match (method.as_str(), normalized_path) {
        ("GET", "/control/settings") => {
            let state = runtime.router.state.read().await.clone();
            let snapshot = build_settings_snapshot(&state, LaunchAtLoginController::status());
            Ok(json_response(200, &snapshot))
        }
        ("POST", "/control/settings/toggle") => {
            let toggle_req: SettingsToggleRequest = match serde_json::from_slice(&body) {
                Ok(parsed) => parsed,
                Err(err) => {
                    return Ok(json_error(
                        400,
                        "invalid_json",
                        &format!("Invalid settings toggle payload: {err}"),
                    ));
                }
            };
            match runtime.apply_settings_toggle(toggle_req).await {
                Ok(snapshot) => Ok(json_response(200, &snapshot)),
                Err((status, code, msg)) => Ok(json_error(status, code, &msg)),
            }
        }
        ("POST", "/control/refresh") => {
            let (status, resp) = runtime.refresh_committed().await;
            Ok(json_response(status, &resp))
        }
        _ => Ok(json_error(404, "not_found", "Control route not found.")),
    }
}

fn json_response(status: u16, value: &impl Serialize) -> Response<Full<Bytes>> {
    let body = serde_json::to_vec(value).unwrap_or_else(|_| b"{}".to_vec());
    let status = StatusCode::from_u16(status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    Response::builder()
        .status(status)
        .header("Content-Type", "application/json; charset=utf-8")
        .header("Cache-Control", "no-store")
        .body(Full::new(Bytes::from(body)))
        .unwrap_or_else(|_| Response::new(Full::new(Bytes::new())))
}

fn json_error(status: u16, code: &str, message: &str) -> Response<Full<Bytes>> {
    json_response(status, &json!({ "error": code, "message": message }))
}
