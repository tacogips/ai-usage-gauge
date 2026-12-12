use std::collections::HashMap;
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use chrono::Utc;
use chrono_tz::Tz;
use serde::de::DeserializeOwned;
use serde_json::Value;

use ai_usage_core::config::ConfigStore;
use ai_usage_core::dashboard::RouterRequest;
use ai_usage_core::paths::AppPaths;
use ai_usage_core::state::StateStore;
use ai_usage_core::types::{ChartColors, RateLimitsResponse, ResetCycle};

use crate::control_protocol::{probe_control_health, ControlRefreshResponse, CONTROL_TOKEN_HEADER};
use crate::dashboard_model::{
    BudgetApiPayload, CostSeriesApiPayload, DashboardFilterState, LoadStatusApiPayload,
    MachineStatusApiPayload, MachinesApiPayload, MetricsApiPayload, SubdirectoriesApiPayload,
};
use crate::launch_at_login::{LaunchAtLoginController, LaunchAtLoginState};
use crate::runtime::{build_runtime, local_timezone, AppRuntime};
use crate::settings_model::{
    apply_settings_toggle_to_state, build_settings_snapshot, SettingsSnapshot,
    SettingsToggleRequest,
};
use crate::state_lock::{is_pid_alive, read_control_descriptor, StateFileLock};

pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

#[derive(Debug, Clone)]
pub struct CoreDashboardSlice {
    pub metrics: MetricsApiPayload,
    pub cost_series: CostSeriesApiPayload,
    pub budget: BudgetApiPayload,
    pub machines: MachinesApiPayload,
    pub machine_status: MachineStatusApiPayload,
    pub load_status: LoadStatusApiPayload,
    pub chart_colors: ChartColors,
}

#[derive(Debug, Clone)]
pub struct DirectoriesDashboardSlice {
    pub directory_series: CostSeriesApiPayload,
    pub subdirectories: SubdirectoriesApiPayload,
}

#[derive(Debug, Clone)]
pub struct DashboardBundle {
    pub metrics: MetricsApiPayload,
    pub cost_series: CostSeriesApiPayload,
    pub directory_series: CostSeriesApiPayload,
    pub budget: BudgetApiPayload,
    pub rate_limits: RateLimitsResponse,
    pub subdirectories: SubdirectoriesApiPayload,
    pub machines: MachinesApiPayload,
    pub machine_status: MachineStatusApiPayload,
    pub load_status: LoadStatusApiPayload,
    pub chart_colors: ChartColors,
}

impl DashboardBundle {
    pub fn empty(now: chrono::DateTime<Utc>) -> Self {
        use ai_usage_core::types::{BudgetSummary, SessionCountStatus};
        use rust_decimal::Decimal;
        Self {
            metrics: MetricsApiPayload {
                range: "today".to_owned(),
                total_cost_usd: 0.0,
                total_tokens: 0,
                input_tokens: 0,
                output_tokens: 0,
                cache_creation_tokens: 0,
                cache_read_tokens: 0,
                records: Vec::new(),
                session_count: None,
                session_count_status: SessionCountStatus::Unavailable,
                session_observed_through: None,
            },
            cost_series: CostSeriesApiPayload::default(),
            directory_series: CostSeriesApiPayload::default(),
            budget: BudgetApiPayload {
                reset_cycle: ResetCycle::Daily,
                refresh_interval_seconds: 30,
                budget: BudgetSummary::new(Decimal::ZERO, None),
            },
            rate_limits: RateLimitsResponse {
                generated_at: now,
                scope: "local".to_owned(),
                providers: Vec::new(),
            },
            subdirectories: SubdirectoriesApiPayload::default(),
            machines: MachinesApiPayload::default(),
            machine_status: MachineStatusApiPayload::default(),
            load_status: LoadStatusApiPayload {
                phase: "loading".to_owned(),
                message: "Loading...".to_owned(),
                is_loading: true,
            },
            chart_colors: ChartColors::default(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BackendError {
    PersistFailed(String),
    ResidentShuttingDown,
    TransportUnconfirmed(String),
    Other(String),
}

impl std::fmt::Display for BackendError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::PersistFailed(msg) => write!(f, "Could not save settings: {msg}"),
            Self::ResidentShuttingDown => {
                f.write_str("Resident menu-bar service is shutting down; setting was not saved.")
            }
            Self::TransportUnconfirmed(msg) => f.write_str(msg),
            Self::Other(msg) => f.write_str(msg),
        }
    }
}

impl std::error::Error for BackendError {}

pub trait UiBackend: Send + Sync {
    fn load_dashboard<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<DashboardBundle, BackendError>>;

    fn load_core_slice<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<CoreDashboardSlice, BackendError>>;

    fn load_rate_limits_slice<'a>(
        &'a self,
        cached_only: bool,
    ) -> BoxFuture<'a, Result<RateLimitsResponse, BackendError>>;

    fn load_directories_slice<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<DirectoriesDashboardSlice, BackendError>>;

    fn refresh_committed<'a>(
        &'a self,
    ) -> BoxFuture<'a, Result<(u16, ControlRefreshResponse), BackendError>>;

    fn load_settings<'a>(&'a self) -> BoxFuture<'a, Result<SettingsSnapshot, BackendError>>;

    fn toggle_setting<'a>(
        &'a self,
        req: SettingsToggleRequest,
    ) -> BoxFuture<'a, Result<SettingsSnapshot, BackendError>>;
}

fn default_cycle_from_config(paths: &AppPaths) -> ResetCycle {
    let term = ConfigStore::new(paths.config_file.clone())
        .load_or_create()
        .map(|c| c.default_reset_term)
        .unwrap_or_else(|_| "daily".to_owned());
    match term.as_str() {
        "hourly" => ResetCycle::Hourly,
        "weekly" => ResetCycle::Weekly,
        "monthly" => ResetCycle::Monthly,
        _ => ResetCycle::Daily,
    }
}

fn probe_live_resident(paths: &AppPaths) -> Option<(u16, String)> {
    let desc = read_control_descriptor(&paths.state_dir).ok().flatten()?;
    if is_pid_alive(desc.pid) && probe_control_health(desc.port, &desc.token) {
        Some((desc.port, desc.token))
    } else {
        None
    }
}

// ---------------------------------------------------------------------------
// ControlHttpBackend
// ---------------------------------------------------------------------------

pub struct ControlHttpBackend {
    port: u16,
    token: String,
    client: reqwest::Client,
    allow_offline_fallback: bool,
    offline: Option<Arc<OfflineSettingsBackend>>,
    fallback_active: AtomicBool,
}

impl ControlHttpBackend {
    pub fn new(port: u16, token: String) -> Self {
        Self::build(port, token, false, None)
    }

    pub fn new_direct(port: u16, token: String, paths: AppPaths, tz: Tz) -> Self {
        let offline = Arc::new(OfflineSettingsBackend::new(paths, tz));
        Self::build(port, token, true, Some(offline))
    }

    fn build(
        port: u16,
        token: String,
        allow_offline_fallback: bool,
        offline: Option<Arc<OfflineSettingsBackend>>,
    ) -> Self {
        let client = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(30))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());
        Self {
            port,
            token,
            client,
            allow_offline_fallback,
            offline,
            fallback_active: AtomicBool::new(false),
        }
    }

    pub fn is_offline_fallback_active(&self) -> bool {
        self.fallback_active.load(Ordering::SeqCst)
    }

    fn url(&self, path_and_query: &str) -> String {
        format!("http://127.0.0.1:{}{path_and_query}", self.port)
    }

    fn host_header(&self) -> String {
        format!("127.0.0.1:{}", self.port)
    }

    async fn get_json<T: DeserializeOwned>(&self, path_and_query: &str) -> Result<T, BackendError> {
        let resp = self
            .client
            .get(self.url(path_and_query))
            .header(reqwest::header::HOST, self.host_header())
            .header(CONTROL_TOKEN_HEADER, &self.token)
            .send()
            .await
            .map_err(|e| BackendError::TransportUnconfirmed(format!("request failed: {e}")))?;

        let status = resp.status().as_u16();
        let bytes = resp
            .bytes()
            .await
            .map_err(|e| BackendError::TransportUnconfirmed(format!("read failed: {e}")))?;

        if status != 200 {
            return Err(classify_http_error(status, &bytes));
        }
        serde_json::from_slice(&bytes)
            .map_err(|e| BackendError::Other(format!("failed to decode {path_and_query}: {e}")))
    }

    async fn verify_resident_absent_and_activate_offline(&self) -> bool {
        let Some(offline) = &self.offline else {
            return false;
        };
        let state_dir = offline.paths.state_dir.clone();
        let resident_alive = tokio::task::spawn_blocking(move || {
            let Ok(_lock) = StateFileLock::acquire(&state_dir) else {
                return false;
            };
            match read_control_descriptor(&state_dir) {
                Ok(Some(desc)) => {
                    is_pid_alive(desc.pid) && probe_control_health(desc.port, &desc.token)
                }
                _ => false,
            }
        })
        .await
        .unwrap_or(false);

        if !resident_alive {
            self.fallback_active.store(true, Ordering::SeqCst);
            true
        } else {
            false
        }
    }
}

fn classify_http_error(status: u16, body: &[u8]) -> BackendError {
    let parsed: Option<Value> = serde_json::from_slice(body).ok();
    let code = parsed
        .as_ref()
        .and_then(|v| v.get("error"))
        .and_then(Value::as_str)
        .unwrap_or("");
    let message = parsed
        .as_ref()
        .and_then(|v| v.get("message"))
        .and_then(Value::as_str)
        .unwrap_or("request failed")
        .to_owned();

    match (status, code) {
        (503, "resident_shutting_down" | "ownership_lost") => BackendError::ResidentShuttingDown,
        (503, "state_persist_failed" | "state_lock_failed" | "launch_at_login_failed") => {
            BackendError::PersistFailed(message)
        }
        _ => BackendError::Other(format!("HTTP {status}: {message}")),
    }
}

impl UiBackend for ControlHttpBackend {
    fn load_dashboard<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<DashboardBundle, BackendError>> {
        Box::pin(async move {
            let metrics_path = format!("/api/metrics?{}", filter.metrics_query());
            let series_path = format!("/api/cost-series?{}", filter.cost_series_query());
            let dir_series_path = format!("/api/cost-series?{}", filter.directory_series_query());
            let budget_path = format!("/api/budget?{}", filter.budget_query());
            let subdirs_path = format!("/api/subdirectories?{}", filter.subdirectories_query());

            let (
                metrics,
                cost_series,
                directory_series,
                budget,
                rate_limits,
                subdirectories,
                machines,
                machine_status,
                load_status,
                chart_colors,
            ) = tokio::try_join!(
                self.get_json::<MetricsApiPayload>(&metrics_path),
                self.get_json::<CostSeriesApiPayload>(&series_path),
                self.get_json::<CostSeriesApiPayload>(&dir_series_path),
                self.get_json::<BudgetApiPayload>(&budget_path),
                self.get_json::<RateLimitsResponse>("/api/rate-limits"),
                self.get_json::<SubdirectoriesApiPayload>(&subdirs_path),
                self.get_json::<MachinesApiPayload>("/api/machines"),
                self.get_json::<MachineStatusApiPayload>("/api/machine-status"),
                self.get_json::<LoadStatusApiPayload>("/api/load-status"),
                self.get_json::<ChartColors>("/api/chart-colors"),
            )?;

            Ok(DashboardBundle {
                metrics,
                cost_series,
                directory_series,
                budget,
                rate_limits,
                subdirectories,
                machines,
                machine_status,
                load_status,
                chart_colors,
            })
        })
    }

    fn load_core_slice<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<CoreDashboardSlice, BackendError>> {
        Box::pin(async move {
            let metrics_path = format!("/api/metrics?{}", filter.metrics_query());
            let series_path = format!("/api/cost-series?{}", filter.cost_series_query());
            let budget_path = format!("/api/budget?{}", filter.budget_query());

            let (metrics, cost_series, budget, machines, machine_status, load_status, chart_colors) =
                tokio::try_join!(
                    self.get_json::<MetricsApiPayload>(&metrics_path),
                    self.get_json::<CostSeriesApiPayload>(&series_path),
                    self.get_json::<BudgetApiPayload>(&budget_path),
                    self.get_json::<MachinesApiPayload>("/api/machines"),
                    self.get_json::<MachineStatusApiPayload>("/api/machine-status"),
                    self.get_json::<LoadStatusApiPayload>("/api/load-status"),
                    self.get_json::<ChartColors>("/api/chart-colors"),
                )?;

            Ok(CoreDashboardSlice {
                metrics,
                cost_series,
                budget,
                machines,
                machine_status,
                load_status,
                chart_colors,
            })
        })
    }

    fn load_rate_limits_slice<'a>(
        &'a self,
        cached_only: bool,
    ) -> BoxFuture<'a, Result<RateLimitsResponse, BackendError>> {
        Box::pin(async move {
            let path = if cached_only {
                "/api/rate-limits?cached=1"
            } else {
                "/api/rate-limits"
            };
            self.get_json::<RateLimitsResponse>(path).await
        })
    }

    fn load_directories_slice<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<DirectoriesDashboardSlice, BackendError>> {
        Box::pin(async move {
            let dir_series_path = format!("/api/cost-series?{}", filter.directory_series_query());
            let subdirs_path = format!("/api/subdirectories?{}", filter.subdirectories_query());
            let (directory_series, subdirectories) = tokio::try_join!(
                self.get_json::<CostSeriesApiPayload>(&dir_series_path),
                self.get_json::<SubdirectoriesApiPayload>(&subdirs_path),
            )?;
            Ok(DirectoriesDashboardSlice {
                directory_series,
                subdirectories,
            })
        })
    }

    fn refresh_committed<'a>(
        &'a self,
    ) -> BoxFuture<'a, Result<(u16, ControlRefreshResponse), BackendError>> {
        Box::pin(async move {
            let resp = self
                .client
                .post(self.url("/control/refresh"))
                .header(reqwest::header::HOST, self.host_header())
                .header(CONTROL_TOKEN_HEADER, &self.token)
                .send()
                .await
                .map_err(|e| {
                    BackendError::TransportUnconfirmed(format!("Refresh request failed: {e}"))
                })?;

            let status = resp.status().as_u16();
            let bytes = resp.bytes().await.map_err(|e| {
                BackendError::TransportUnconfirmed(format!("Refresh read failed: {e}"))
            })?;

            if matches!(status, 200 | 207 | 503) {
                if let Ok(parsed) = serde_json::from_slice::<ControlRefreshResponse>(&bytes) {
                    return Ok((status, parsed));
                }
            }
            Err(classify_http_error(status, &bytes))
        })
    }

    fn load_settings<'a>(&'a self) -> BoxFuture<'a, Result<SettingsSnapshot, BackendError>> {
        Box::pin(async move {
            if self.fallback_active.load(Ordering::SeqCst) {
                if let Some(offline) = &self.offline {
                    return offline.load_settings().await;
                }
            }
            match self.get_json::<SettingsSnapshot>("/control/settings").await {
                Ok(snapshot) => Ok(snapshot),
                Err(err) => {
                    if self.allow_offline_fallback
                        && self.verify_resident_absent_and_activate_offline().await
                    {
                        if let Some(offline) = &self.offline {
                            return offline.load_settings().await;
                        }
                    }
                    Err(err)
                }
            }
        })
    }

    fn toggle_setting<'a>(
        &'a self,
        req: SettingsToggleRequest,
    ) -> BoxFuture<'a, Result<SettingsSnapshot, BackendError>> {
        Box::pin(async move {
            if self.fallback_active.load(Ordering::SeqCst) {
                if let Some(offline) = &self.offline {
                    return offline.toggle_setting(req).await;
                }
            }

            let send_res = self
                .client
                .post(self.url("/control/settings/toggle"))
                .header(reqwest::header::HOST, self.host_header())
                .header(CONTROL_TOKEN_HEADER, &self.token)
                .json(&req)
                .send()
                .await;

            let resp = match send_res {
                Ok(r) => r,
                Err(_) => {
                    if self.allow_offline_fallback {
                        let _ = self.verify_resident_absent_and_activate_offline().await;
                        return Err(BackendError::TransportUnconfirmed(
                            "Connection to resident was lost before confirmation; reloaded saved settings."
                                .to_owned(),
                        ));
                    }
                    return Err(BackendError::TransportUnconfirmed(
                        "Resident menu-bar service is unavailable; setting was not confirmed."
                            .to_owned(),
                    ));
                }
            };

            let status = resp.status().as_u16();
            let bytes = match resp.bytes().await {
                Ok(b) => b,
                Err(_) => {
                    if self.allow_offline_fallback {
                        let _ = self.verify_resident_absent_and_activate_offline().await;
                    }
                    return Err(BackendError::TransportUnconfirmed(
                        "Resident menu-bar service disconnected before confirmation; setting was not confirmed."
                            .to_owned(),
                    ));
                }
            };

            if status == 200 {
                return serde_json::from_slice(&bytes)
                    .map_err(|e| BackendError::Other(format!("invalid settings response: {e}")));
            }

            let err = classify_http_error(status, &bytes);
            if matches!(err, BackendError::ResidentShuttingDown) && self.allow_offline_fallback {
                if let Some(offline) = &self.offline {
                    self.fallback_active.store(true, Ordering::SeqCst);
                    return offline.toggle_setting(req).await;
                }
            }
            Err(err)
        })
    }
}

// ---------------------------------------------------------------------------
// OfflineSettingsBackend
// ---------------------------------------------------------------------------

pub struct OfflineSettingsBackend {
    paths: AppPaths,
    tz: Tz,
}

impl OfflineSettingsBackend {
    pub fn new(paths: AppPaths, tz: Tz) -> Self {
        Self { paths, tz }
    }
}

enum LockedSettingsAction {
    ForwardToResident { port: u16, token: String },
    Completed(SettingsSnapshot),
}

impl UiBackend for OfflineSettingsBackend {
    fn load_dashboard<'a>(
        &'a self,
        _filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<DashboardBundle, BackendError>> {
        Box::pin(async {
            Err(BackendError::Other(
                "Dashboard is not available in offline settings mode.".to_owned(),
            ))
        })
    }

    fn load_core_slice<'a>(
        &'a self,
        _filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<CoreDashboardSlice, BackendError>> {
        Box::pin(async {
            Err(BackendError::Other(
                "Dashboard is not available in offline settings mode.".to_owned(),
            ))
        })
    }

    fn load_rate_limits_slice<'a>(
        &'a self,
        _cached_only: bool,
    ) -> BoxFuture<'a, Result<RateLimitsResponse, BackendError>> {
        Box::pin(async {
            Err(BackendError::Other(
                "Dashboard is not available in offline settings mode.".to_owned(),
            ))
        })
    }

    fn load_directories_slice<'a>(
        &'a self,
        _filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<DirectoriesDashboardSlice, BackendError>> {
        Box::pin(async {
            Err(BackendError::Other(
                "Dashboard is not available in offline settings mode.".to_owned(),
            ))
        })
    }

    fn refresh_committed<'a>(
        &'a self,
    ) -> BoxFuture<'a, Result<(u16, ControlRefreshResponse), BackendError>> {
        Box::pin(async {
            Err(BackendError::Other(
                "Refresh is not available in offline settings mode.".to_owned(),
            ))
        })
    }

    fn load_settings<'a>(&'a self) -> BoxFuture<'a, Result<SettingsSnapshot, BackendError>> {
        Box::pin(async move {
            let paths = self.paths.clone();
            let action = tokio::task::spawn_blocking(
                move || -> Result<LockedSettingsAction, BackendError> {
                    let _lock = StateFileLock::acquire(&paths.state_dir)
                        .map_err(BackendError::PersistFailed)?;
                    if let Some((port, token)) = probe_live_resident(&paths) {
                        return Ok(LockedSettingsAction::ForwardToResident { port, token });
                    }
                    let default_cycle = default_cycle_from_config(&paths);
                    let state = StateStore::new(paths.state_file.clone())
                        .load(default_cycle)
                        .map_err(|e| BackendError::Other(format!("failed to load state: {e}")))?;
                    Ok(LockedSettingsAction::Completed(build_settings_snapshot(
                        &state,
                        LaunchAtLoginController::status(),
                    )))
                },
            )
            .await
            .map_err(|e| BackendError::Other(format!("settings task failed: {e}")))??;

            match action {
                LockedSettingsAction::ForwardToResident { port, token } => {
                    ControlHttpBackend::new(port, token).load_settings().await
                }
                LockedSettingsAction::Completed(snapshot) => Ok(snapshot),
            }
        })
    }

    fn toggle_setting<'a>(
        &'a self,
        req: SettingsToggleRequest,
    ) -> BoxFuture<'a, Result<SettingsSnapshot, BackendError>> {
        Box::pin(async move {
            let paths = self.paths.clone();
            let tz = self.tz;
            let req_for_block = req.clone();
            let action = tokio::task::spawn_blocking(
                move || -> Result<LockedSettingsAction, BackendError> {
                    // Always acquire StateFileLock and check control.json BEFORE reading state.json.
                    let _lock = StateFileLock::acquire(&paths.state_dir)
                        .map_err(BackendError::PersistFailed)?;
                    if let Some((port, token)) = probe_live_resident(&paths) {
                        return Ok(LockedSettingsAction::ForwardToResident { port, token });
                    }

                    let default_cycle = default_cycle_from_config(&paths);
                    let store = StateStore::new(paths.state_file.clone());
                    let fresh = store
                        .load(default_cycle)
                        .map_err(|e| BackendError::PersistFailed(e.to_string()))?;

                    let candidate_opt =
                        apply_settings_toggle_to_state(&fresh, &req_for_block, tz, Utc::now())
                            .map_err(BackendError::Other)?;

                    let Some(candidate) = candidate_opt else {
                        let target = LaunchAtLoginController::status() != LaunchAtLoginState::On;
                        let updated = LaunchAtLoginController::set_enabled(target)
                            .map_err(BackendError::PersistFailed)?;
                        return Ok(LockedSettingsAction::Completed(build_settings_snapshot(
                            &fresh, updated,
                        )));
                    };

                    // Persist atomically BEFORE acknowledging.
                    store
                        .save(&candidate)
                        .map_err(|e| BackendError::PersistFailed(e.to_string()))?;

                    Ok(LockedSettingsAction::Completed(build_settings_snapshot(
                        &candidate,
                        LaunchAtLoginController::status(),
                    )))
                },
            )
            .await
            .map_err(|e| BackendError::Other(format!("settings task failed: {e}")))??;

            match action {
                LockedSettingsAction::ForwardToResident { port, token } => {
                    ControlHttpBackend::new(port, token)
                        .toggle_setting(req)
                        .await
                }
                LockedSettingsAction::Completed(snapshot) => Ok(snapshot),
            }
        })
    }
}

// ---------------------------------------------------------------------------
// InProcessBackend
// ---------------------------------------------------------------------------

pub struct InProcessBackend {
    runtime: Arc<AppRuntime>,
}

impl InProcessBackend {
    pub fn new(runtime: Arc<AppRuntime>) -> Self {
        Self { runtime }
    }

    async fn route_json<T: DeserializeOwned>(
        &self,
        path: &str,
        query: &str,
    ) -> Result<T, BackendError> {
        let resp = self
            .runtime
            .router
            .route(RouterRequest {
                method: "GET".to_owned(),
                path: path.to_owned(),
                query: query.to_owned(),
                headers: HashMap::new(),
                body: Vec::new(),
                is_trusted_ipc: true,
                expected_port: None,
            })
            .await;
        if resp.status != 200 {
            return Err(classify_http_error(resp.status, &resp.body));
        }
        serde_json::from_slice(&resp.body)
            .map_err(|e| BackendError::Other(format!("failed to decode {path}: {e}")))
    }
}

impl UiBackend for InProcessBackend {
    fn load_dashboard<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<DashboardBundle, BackendError>> {
        Box::pin(async move {
            let metrics_q = filter.metrics_query();
            let series_q = filter.cost_series_query();
            let dir_series_q = filter.directory_series_query();
            let budget_q = filter.budget_query();
            let subdirs_q = filter.subdirectories_query();

            let (
                metrics,
                cost_series,
                directory_series,
                budget,
                rate_limits,
                subdirectories,
                machines,
                machine_status,
                load_status,
                chart_colors,
            ) = tokio::try_join!(
                self.route_json::<MetricsApiPayload>("/api/metrics", &metrics_q),
                self.route_json::<CostSeriesApiPayload>("/api/cost-series", &series_q),
                self.route_json::<CostSeriesApiPayload>("/api/cost-series", &dir_series_q),
                self.route_json::<BudgetApiPayload>("/api/budget", &budget_q),
                self.route_json::<RateLimitsResponse>("/api/rate-limits", ""),
                self.route_json::<SubdirectoriesApiPayload>("/api/subdirectories", &subdirs_q),
                self.route_json::<MachinesApiPayload>("/api/machines", ""),
                self.route_json::<MachineStatusApiPayload>("/api/machine-status", ""),
                self.route_json::<LoadStatusApiPayload>("/api/load-status", ""),
                self.route_json::<ChartColors>("/api/chart-colors", ""),
            )?;

            Ok(DashboardBundle {
                metrics,
                cost_series,
                directory_series,
                budget,
                rate_limits,
                subdirectories,
                machines,
                machine_status,
                load_status,
                chart_colors,
            })
        })
    }

    fn load_core_slice<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<CoreDashboardSlice, BackendError>> {
        Box::pin(async move {
            let metrics_q = filter.metrics_query();
            let series_q = filter.cost_series_query();
            let budget_q = filter.budget_query();

            let (metrics, cost_series, budget, machines, machine_status, load_status, chart_colors) =
                tokio::try_join!(
                    self.route_json::<MetricsApiPayload>("/api/metrics", &metrics_q),
                    self.route_json::<CostSeriesApiPayload>("/api/cost-series", &series_q),
                    self.route_json::<BudgetApiPayload>("/api/budget", &budget_q),
                    self.route_json::<MachinesApiPayload>("/api/machines", ""),
                    self.route_json::<MachineStatusApiPayload>("/api/machine-status", ""),
                    self.route_json::<LoadStatusApiPayload>("/api/load-status", ""),
                    self.route_json::<ChartColors>("/api/chart-colors", ""),
                )?;

            Ok(CoreDashboardSlice {
                metrics,
                cost_series,
                budget,
                machines,
                machine_status,
                load_status,
                chart_colors,
            })
        })
    }

    fn load_rate_limits_slice<'a>(
        &'a self,
        cached_only: bool,
    ) -> BoxFuture<'a, Result<RateLimitsResponse, BackendError>> {
        Box::pin(async move {
            let query = if cached_only { "cached=1" } else { "" };
            self.route_json::<RateLimitsResponse>("/api/rate-limits", query)
                .await
        })
    }

    fn load_directories_slice<'a>(
        &'a self,
        filter: &'a DashboardFilterState,
    ) -> BoxFuture<'a, Result<DirectoriesDashboardSlice, BackendError>> {
        Box::pin(async move {
            let dir_series_q = filter.directory_series_query();
            let subdirs_q = filter.subdirectories_query();
            let (directory_series, subdirectories) = tokio::try_join!(
                self.route_json::<CostSeriesApiPayload>("/api/cost-series", &dir_series_q),
                self.route_json::<SubdirectoriesApiPayload>("/api/subdirectories", &subdirs_q),
            )?;
            Ok(DirectoriesDashboardSlice {
                directory_series,
                subdirectories,
            })
        })
    }

    fn refresh_committed<'a>(
        &'a self,
    ) -> BoxFuture<'a, Result<(u16, ControlRefreshResponse), BackendError>> {
        Box::pin(async move { Ok(self.runtime.refresh_committed().await) })
    }

    fn load_settings<'a>(&'a self) -> BoxFuture<'a, Result<SettingsSnapshot, BackendError>> {
        Box::pin(async move {
            let state = self.runtime.router.state.read().await.clone();
            Ok(build_settings_snapshot(
                &state,
                LaunchAtLoginController::status(),
            ))
        })
    }

    fn toggle_setting<'a>(
        &'a self,
        req: SettingsToggleRequest,
    ) -> BoxFuture<'a, Result<SettingsSnapshot, BackendError>> {
        Box::pin(async move {
            self.runtime
                .apply_settings_toggle(req)
                .await
                .map_err(|(status, code, msg)| match (status, code) {
                    (503, "resident_shutting_down" | "ownership_lost") => {
                        BackendError::ResidentShuttingDown
                    }
                    (
                        503,
                        "state_persist_failed" | "state_lock_failed" | "launch_at_login_failed",
                    ) => BackendError::PersistFailed(msg),
                    _ => BackendError::Other(msg),
                })
        })
    }
}

// ---------------------------------------------------------------------------
// Direct Launch Resolvers
// ---------------------------------------------------------------------------

pub fn resolve_direct_settings_backend(paths: &AppPaths) -> Arc<dyn UiBackend> {
    let tz = local_timezone();
    if let Some((port, token)) = probe_live_resident(paths) {
        return Arc::new(ControlHttpBackend::new_direct(
            port,
            token,
            paths.clone(),
            tz,
        ));
    }
    Arc::new(OfflineSettingsBackend::new(paths.clone(), tz))
}

pub fn resolve_direct_dashboard_backend(
    paths: &AppPaths,
    tokio_handle: &tokio::runtime::Handle,
) -> Result<Arc<dyn UiBackend>, String> {
    let tz = local_timezone();
    if let Some((port, token)) = probe_live_resident(paths) {
        return Ok(Arc::new(ControlHttpBackend::new_direct(
            port,
            token,
            paths.clone(),
            tz,
        )));
    }
    let runtime = build_runtime(paths, tokio_handle)?;
    Ok(Arc::new(InProcessBackend::new(runtime)))
}
