pub use super::router_helpers::QueryParams;
use super::router_helpers::{
    is_valid_loopback_host, is_valid_loopback_origin, parse_query, resolve_range_bounds,
};
use std::collections::{BTreeSet, HashMap};
use std::sync::Arc;

use chrono::{DateTime, Duration, NaiveDate, Utc};
use chrono_tz::Tz;
use percent_encoding::percent_decode_str;
use rust_decimal::prelude::ToPrimitive;
use serde::Serialize;
use serde_json::{json, Value};
use tokio::sync::RwLock;

use crate::aggregation::blocks::local_midnight_utc;
use crate::aggregation::collector::MachineCollector;
use crate::aggregation::merge::CostSnapshotMerge;
use crate::cache::{DashboardDirectoryNameStore, DashboardStateStore};
use crate::dashboard::query::{DashboardQueryService, DirectoryFilter};
use crate::paths::AppPaths;
use crate::rate_limits::service::RateLimitUsageService;
use crate::remote::registry::MachineRegistryStore;
use crate::types::{
    AppConfiguration, AppState, DashboardDataDisposition, DashboardUIState, MachineRegistry,
    RateLimitsResponse,
};

#[derive(Debug, Clone)]
pub struct RouterRequest {
    pub method: String,
    pub path: String,
    pub query: String,
    pub headers: HashMap<String, String>,
    pub body: Vec<u8>,
    pub is_trusted_ipc: bool,
    pub expected_port: Option<u16>,
}

#[derive(Debug, Clone)]
pub struct RouterResponse {
    pub status: u16,
    pub content_type: &'static str,
    pub body: Vec<u8>,
}

impl RouterResponse {
    pub fn json(status: u16, value: &impl Serialize) -> Self {
        let body = serde_json::to_vec(value).unwrap_or_else(|_| b"{}".to_vec());
        Self {
            status,
            content_type: "application/json; charset=utf-8",
            body,
        }
    }

    pub fn error(status: u16, code: &str, message: &str) -> Self {
        Self::json(status, &json!({ "error": code, "message": message }))
    }
}

pub struct MachineDashboardRouter {
    pub paths: AppPaths,
    pub config: RwLock<AppConfiguration>,
    pub state: RwLock<AppState>,
    pub collector: Arc<MachineCollector>,
    pub rate_limits: Option<Arc<RateLimitUsageService>>,
    pub dashboard_state_store: DashboardStateStore,
    pub directory_name_store: DashboardDirectoryNameStore,
    pub registry_store: MachineRegistryStore,
    pub legacy_local_days: RwLock<BTreeSet<String>>,
    pub timezone: Tz,
    pub(super) registry_revision: RwLock<u64>,
}

impl MachineDashboardRouter {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        paths: AppPaths,
        config: AppConfiguration,
        state: AppState,
        collector: Arc<MachineCollector>,
        rate_limits: Option<Arc<RateLimitUsageService>>,
        timezone: Tz,
    ) -> Self {
        let dashboard_state_store = DashboardStateStore::new(&paths.dashboard_state_file);
        let directory_name_store = DashboardDirectoryNameStore::new(&paths.dashboard_state_file);
        let registry_store = MachineRegistryStore::new(paths.machines_file.clone());
        Self {
            paths,
            config: RwLock::new(config),
            state: RwLock::new(state),
            collector,
            rate_limits,
            dashboard_state_store,
            directory_name_store,
            registry_store,
            legacy_local_days: RwLock::new(BTreeSet::new()),
            timezone,
            registry_revision: RwLock::new(1),
        }
    }

    pub async fn route(&self, req: RouterRequest) -> RouterResponse {
        // 1. Fail-closed security gate BEFORE any body decoding, validation, or store access.
        if let Some(rejection) = self.check_security_gate(&req) {
            return rejection;
        }

        let method = req.method.as_str();
        let path = req.path.trim_end_matches('/');
        let path = if path.is_empty() { "/" } else { path };
        let params = parse_query(&req.query);
        let now = Utc::now();

        match (method, path) {
            ("GET", "/api/health") => {
                let statuses = self.collector.store.statuses().await;
                RouterResponse::json(
                    200,
                    &json!({
                        "status": "ok",
                        "version": crate::version::APP_VERSION,
                        "machines": statuses.len(),
                        "timestamp": now,
                    }),
                )
            }
            ("GET", "/api/chart-colors") => {
                let cfg = self.config.read().await;
                RouterResponse::json(200, &cfg.chart_colors)
            }
            ("GET", "/api/rate-limits") => self.handle_rate_limits(&params, now).await,
            ("GET", "/api/machine-status") => {
                let statuses = self.collector.store.statuses().await;
                RouterResponse::json(
                    200,
                    &json!({
                        "requested": params.get_one("machine").unwrap_or("all"),
                        "generatedAt": now,
                        "machines": statuses,
                    }),
                )
            }
            ("GET", "/api/load-status") => self.handle_load_status(&params).await,
            ("GET", "/api/refresh") => {
                self.collector.refresh_all(None, now).await;
                let statuses = self.collector.store.statuses().await;
                RouterResponse::json(200, &json!({ "status": "ok", "machines": statuses }))
            }
            ("GET", "/api/recent") => self.handle_recent(&params, now).await,
            ("GET", "/api/day") => self.handle_day(&params, now).await,
            ("GET", "/api/period") => self.handle_period(&params, now).await,
            ("GET", "/api/metrics") => self.handle_metrics(&params, now).await,
            ("GET", "/api/cost-series") => self.handle_cost_series(&params, now).await,
            ("GET", "/api/budget") => self.handle_budget(&params, now).await,
            ("GET", "/api/subdirectories") => self.handle_subdirectories(&params, now).await,
            ("PUT", "/api/subdirectories/name") => {
                self.handle_set_directory_name(&req.body, now).await
            }
            ("GET", "/api/dashboard-state") => match self.dashboard_state_store.load() {
                Ok(Some(s)) => RouterResponse::json(200, &json!({ "state": s })),
                Ok(None) => RouterResponse::json(200, &json!({ "state": Value::Null })),
                Err(_) => RouterResponse::error(
                    503,
                    "dashboard_state_unavailable",
                    "Dashboard state storage is unavailable.",
                ),
            },
            ("PUT", "/api/dashboard-state") => {
                let parsed: DashboardUIState = match serde_json::from_slice(&req.body) {
                    Ok(v) => v,
                    Err(_) => {
                        return RouterResponse::error(
                            400,
                            "invalid_dashboard_state",
                            "Invalid dashboard state payload.",
                        )
                    }
                };
                let ts = now.timestamp_millis() as f64 / 1000.0;
                match self.dashboard_state_store.save(&parsed, ts) {
                    Ok(()) => RouterResponse::json(200, &parsed),
                    Err(crate::cache::DashboardStateError::InvalidState) => RouterResponse::error(
                        400,
                        "invalid_dashboard_state",
                        "Dashboard state failed validation.",
                    ),
                    Err(_) => RouterResponse::error(
                        503,
                        "dashboard_state_unavailable",
                        "Dashboard state storage is unavailable.",
                    ),
                }
            }
            ("DELETE", "/api/cache") => self.handle_clear_cache(&params).await,
            ("GET", "/api/machines") => self.handle_list_machines().await,
            ("POST", "/api/machines") => self.handle_add_machine(&req.body).await,
            _ if path.starts_with("/api/machines/") => {
                self.handle_machine_item(method, path, &req.body, now).await
            }
            _ => RouterResponse::error(404, "not_found", "API route not found."),
        }
    }

    fn check_security_gate(&self, req: &RouterRequest) -> Option<RouterResponse> {
        if req.method.eq_ignore_ascii_case("OPTIONS") {
            return Some(RouterResponse::error(
                405,
                "method_not_allowed",
                "OPTIONS is not supported.",
            ));
        }
        if req.is_trusted_ipc {
            return None;
        }
        let is_mutation = matches!(req.method.as_str(), "POST" | "PUT" | "PATCH" | "DELETE")
            || req.path.trim_end_matches('/') == "/api/refresh";

        if let Some(host) = req.headers.get("host") {
            if !is_valid_loopback_host(host, req.expected_port) {
                return Some(RouterResponse::error(
                    403,
                    "forbidden_host",
                    "Host header must target loopback.",
                ));
            }
        }
        if let Some(origin) = req.headers.get("origin") {
            if !is_valid_loopback_origin(origin, req.expected_port) {
                return Some(RouterResponse::error(
                    403,
                    "forbidden_origin",
                    "Cross-origin requests are forbidden.",
                ));
            }
        }
        if let Some(site) = req.headers.get("sec-fetch-site") {
            if site != "same-origin" && site != "none" {
                return Some(RouterResponse::error(
                    403,
                    "forbidden_fetch_site",
                    "Cross-site browser requests are forbidden.",
                ));
            }
        }
        if is_mutation {
            let header = req
                .headers
                .get("x-ai-usage-gauge-mutation")
                .or_else(|| req.headers.get("x-ai-usage-gauge-mutation"))
                .map(String::as_str);
            if header != Some("1") {
                return Some(RouterResponse::error(
                    403,
                    "mutation_header_required",
                    "X-AI-Usage-Gauge-Mutation: 1 header is required.",
                ));
            }
        }
        None
    }

    async fn handle_load_status(&self, params: &QueryParams) -> RouterResponse {
        let progress = self.collector.store.range_progress().await;
        let statuses = self.collector.store.statuses().await;
        let enabled: Vec<_> = statuses.into_iter().filter(|s| s.enabled).collect();
        let total = enabled.len().max(1);
        let mut completed = 0usize;
        let mut any_loading = progress.as_ref().is_some_and(|p| p.is_loading);
        let mut any_error = false;
        let mut any_snapshot = false;

        let machines: Vec<Value> = enabled
            .iter()
            .map(|st| {
                let is_loading = st.collection_in_progress
                    || (!st.snapshot_available
                        && matches!(
                            st.collection_state,
                            crate::types::MachineCollectionState::NeverCollected
                        ));
                if is_loading {
                    any_loading = true;
                }
                if st.snapshot_available {
                    any_snapshot = true;
                    completed += 1;
                } else if matches!(
                    st.collection_state,
                    crate::types::MachineCollectionState::Error
                ) {
                    any_error = true;
                    completed += 1;
                }
                let phase = if is_loading {
                    "loadingWeek"
                } else if st.snapshot_available {
                    "ready"
                } else if matches!(
                    st.collection_state,
                    crate::types::MachineCollectionState::Error
                ) {
                    "failed"
                } else {
                    "idle"
                };
                let message = match phase {
                    "loadingWeek" => "Loading usage data".to_owned(),
                    "ready" => "Usage data is ready".to_owned(),
                    "failed" => st
                        .last_error
                        .as_ref()
                        .map(|e| e.message.clone())
                        .unwrap_or_else(|| "Usage data loading failed".to_owned()),
                    _ => "Waiting to load".to_owned(),
                };
                json!({
                    "id": st.id,
                    "phase": phase,
                    "message": message,
                    "completed": usize::from(st.snapshot_available),
                    "total": 1,
                    "isLoading": is_loading,
                    "coverageStart": st.coverage_start,
                })
            })
            .collect();

        let (phase, message) = if any_loading {
            ("loadingWeek", "Loading usage data")
        } else if any_snapshot || !any_error {
            ("ready", "Usage data is ready")
        } else {
            ("failed", "Usage data loading failed")
        };

        RouterResponse::json(
            200,
            &json!({
                "phase": phase,
                "message": message,
                "completed": completed,
                "total": total,
                "isLoading": any_loading,
                "requested": params.get_one("machine").unwrap_or("all"),
                "machines": machines,
                "progress": progress,
            }),
        )
    }

    async fn handle_rate_limits(&self, params: &QueryParams, now: DateTime<Utc>) -> RouterResponse {
        let cached_only = params.get_one("cached") == Some("1");
        if let Some(service) = &self.rate_limits {
            if cached_only {
                let cached = service.cached_snapshot(now).unwrap_or(RateLimitsResponse {
                    generated_at: now,
                    scope: "local".into(),
                    providers: vec![],
                });
                let svc = Arc::clone(service);
                tokio::spawn(async move {
                    let _ = svc.current().await;
                });
                return RouterResponse::json(200, &cached);
            }
            let resp = service.current().await;
            RouterResponse::json(200, &resp)
        } else {
            RouterResponse::json(
                200,
                &RateLimitsResponse {
                    generated_at: now,
                    scope: "local".into(),
                    providers: vec![],
                },
            )
        }
    }

    pub(super) async fn select_machines(
        &self,
        params: &QueryParams,
    ) -> Result<(Vec<String>, String), RouterResponse> {
        let requested_vals = params.get_all("machine");
        let statuses = self.collector.store.statuses().await;
        let by_id: HashMap<String, _> = statuses.iter().map(|s| (s.id.clone(), s)).collect();

        if requested_vals.is_empty() || (requested_vals.len() == 1 && requested_vals[0] == "all") {
            let ids = statuses
                .iter()
                .filter(|s| s.enabled)
                .map(|s| s.id.clone())
                .collect();
            return Ok((ids, "all".into()));
        }

        if requested_vals.iter().any(|v| *v == "all") {
            return Err(RouterResponse::error(
                400,
                "invalid_machine_selection",
                "Cannot mix machine=all with specific machine IDs.",
            ));
        }

        let mut selected = Vec::new();
        for id in requested_vals {
            let Some(st) = by_id.get(id) else {
                return Err(RouterResponse::error(
                    404,
                    "machine_not_found",
                    "Requested machine ID was not found.",
                ));
            };
            if !st.enabled {
                return Err(RouterResponse::error(
                    409,
                    "machine_disabled",
                    "Requested machine is disabled.",
                ));
            }
            if !selected.contains(id) {
                selected.push(id.clone());
            }
        }
        let label = selected.join(",");
        Ok((selected, label))
    }

    async fn parse_directory_filter(
        &self,
        params: &QueryParams,
        selected_machines: &[String],
    ) -> Result<DirectoryFilter, RouterResponse> {
        let raw_dirs = params.get_all("directory");
        if raw_dirs.is_empty() {
            return Ok(DirectoryFilter::default());
        }
        let known: BTreeSet<String> = self
            .collector
            .store
            .statuses()
            .await
            .into_iter()
            .map(|s| s.id)
            .collect();
        let mut filter = DirectoryFilter::default();
        for raw in raw_dirs {
            let decoded = percent_decode_str(raw).decode_utf8_lossy().into_owned();
            let Some((machine, path)) = decoded.split_once(':') else {
                return Err(RouterResponse::error(
                    400,
                    "invalid_directory_filter",
                    "Directory filter must be formatted as <machine>:<path>.",
                ));
            };
            if machine.is_empty() || path.is_empty() {
                return Err(RouterResponse::error(
                    400,
                    "invalid_directory_filter",
                    "Directory filter machine and path must be non-empty.",
                ));
            }
            if !known.contains(machine) {
                return Err(RouterResponse::error(
                    404,
                    "machine_not_found",
                    "Directory filter references an unknown machine.",
                ));
            }
            if selected_machines.iter().any(|m| m == machine) {
                filter
                    .by_machine
                    .entry(machine.to_owned())
                    .or_default()
                    .insert(path.to_owned());
            }
        }
        Ok(filter)
    }

    pub(super) async fn merged_for_selection(
        &self,
        selected: &[String],
        requested: &str,
        disposition: DashboardDataDisposition,
        now: DateTime<Utc>,
    ) -> crate::aggregation::merge::MergedDashboardSnapshot {
        let all_inputs = self.collector.store.inputs().await;
        let filtered: Vec<_> = all_inputs
            .into_iter()
            .filter(|i| selected.contains(&i.status.id))
            .collect();
        let state = self.state.read().await.clone();
        CostSnapshotMerge::merge(
            &filtered,
            &state,
            requested,
            disposition,
            now,
            self.timezone,
        )
    }

    async fn handle_recent(&self, params: &QueryParams, now: DateTime<Utc>) -> RouterResponse {
        let (selected, label) = match self.select_machines(params).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let hours = params
            .get_one("hours")
            .and_then(|s| s.parse::<i64>().ok())
            .unwrap_or(12);
        let merged = self
            .merged_for_selection(&selected, &label, DashboardDataDisposition::Current, now)
            .await;
        let resp = DashboardQueryService::recent(&merged.snapshot, hours, now);
        RouterResponse::json(
            200,
            &json!({
                "generatedAt": resp.generated_at,
                "points": resp.points,
                "scope": merged.scope,
                "machineLatestEvents": merged.machine_latest_events,
            }),
        )
    }

    async fn handle_day(&self, params: &QueryParams, now: DateTime<Utc>) -> RouterResponse {
        let (selected, label) = match self.select_machines(params).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let day = match params.get_one("date") {
            Some(s) => match NaiveDate::parse_from_str(s, "%Y-%m-%d") {
                Ok(d) => d,
                Err(_) => {
                    return RouterResponse::error(400, "invalid_date", "Invalid date parameter.")
                }
            },
            None => now.with_timezone(&self.timezone).date_naive(),
        };
        let today = now.with_timezone(&self.timezone).date_naive();
        let disp = if day < today {
            DashboardDataDisposition::Historical
        } else {
            DashboardDataDisposition::Current
        };
        let merged = self
            .merged_for_selection(&selected, &label, disp, now)
            .await;
        let resp = DashboardQueryService::day(&merged.snapshot, day, self.timezone);
        RouterResponse::json(
            200,
            &json!({
                "generatedAt": resp.generated_at,
                "points": resp.points,
                "scope": merged.scope,
                "machineLatestEvents": merged.machine_latest_events,
            }),
        )
    }

    async fn handle_period(&self, params: &QueryParams, now: DateTime<Utc>) -> RouterResponse {
        let (selected, label) = match self.select_machines(params).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let (start, end, disp) = match resolve_range_bounds(params, now, self.timezone) {
            Ok(v) => v,
            Err(r) => return r,
        };
        self.trigger_historical_backfill_if_needed(&selected, start, now)
            .await;
        let merged = self
            .merged_for_selection(&selected, &label, disp, now)
            .await;
        let resp = DashboardQueryService::period(&merged.snapshot, start, end);
        RouterResponse::json(
            200,
            &json!({
                "generatedAt": resp.generated_at,
                "points": resp.points,
                "scope": merged.scope,
                "machineLatestEvents": merged.machine_latest_events,
            }),
        )
    }

    /// Trigger an async background backfill when a requested range (`month`, `custom`, etc.)
    /// starts earlier than a selected machine's current cached coverage.
    async fn trigger_historical_backfill_if_needed(
        &self,
        selected: &[String],
        start: DateTime<Utc>,
        now: DateTime<Utc>,
    ) {
        let requested_start_day = start.with_timezone(&self.timezone).date_naive();
        let requested_str = requested_start_day.format("%Y-%m-%d").to_string();
        let statuses = self.collector.store.statuses().await;
        for st in statuses {
            if !st.enabled || !selected.contains(&st.id) || st.collection_in_progress {
                continue;
            }
            let needs_backfill = match &st.coverage_start {
                None => true,
                Some(cov) => requested_str < *cov,
            };
            if needs_backfill {
                let col = self.collector.clone();
                let id = st.id.clone();
                // Mark in-progress synchronously so immediate /api/load-status polls see isLoading=true.
                let _ = self.collector.store.begin_attempt(&id, now).await;
                tokio::spawn(async move {
                    col.refresh_machine(&id, Some(requested_start_day), now)
                        .await;
                });
            }
        }
    }

    async fn handle_metrics(&self, params: &QueryParams, now: DateTime<Utc>) -> RouterResponse {
        let (selected, label) = match self.select_machines(params).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let dir_filter = match self.parse_directory_filter(params, &selected).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let (start, end, disp) = match resolve_range_bounds(params, now, self.timezone) {
            Ok(v) => v,
            Err(r) => return r,
        };
        self.trigger_historical_backfill_if_needed(&selected, start, now)
            .await;
        let use_sessions = params.get_one("range") == Some("recent12h");
        let merged = self
            .merged_for_selection(&selected, &label, disp, now)
            .await;
        let resp = DashboardQueryService::metrics_with_scope(
            &merged.snapshot,
            &merged.scope.included_machine_ids,
            start,
            end,
            use_sessions,
            &dir_filter,
            self.timezone,
        );
        let range_label = params.get_one("range").unwrap_or("today");
        let total_cost_num = resp.total_cost_usd.to_f64().unwrap_or(0.0);
        let mut body = json!({
            "range": range_label,
            "generatedAt": resp.generated_at,
            "rows": resp.records,
            "records": resp.records,
            "totals": {
                "costUSD": total_cost_num,
                "inputTokens": resp.input_tokens,
                "outputTokens": resp.output_tokens,
                "cacheCreationTokens": resp.cache_creation_tokens,
                "cacheReadTokens": resp.cache_read_tokens,
                "totalTokens": resp.total_tokens,
            },
            "totalCostUsd": total_cost_num,
            "totalTokens": resp.total_tokens,
            "inputTokens": resp.input_tokens,
            "outputTokens": resp.output_tokens,
            "cacheCreationTokens": resp.cache_creation_tokens,
            "cacheReadTokens": resp.cache_read_tokens,
            "sessionCountStatus": resp.session_count_status,
            "scope": merged.scope,
            "machineLatestEvents": merged.machine_latest_events,
        });
        if let Some(count) = resp.session_count {
            body["sessionCount"] = json!(count);
        }
        if let Some(observed_through) = resp.session_observed_through {
            body["sessionObservedThrough"] = json!(observed_through);
        }
        RouterResponse::json(200, &body)
    }

    async fn handle_cost_series(&self, params: &QueryParams, now: DateTime<Utc>) -> RouterResponse {
        let (selected, label) = match self.select_machines(params).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let dir_filter = match self.parse_directory_filter(params, &selected).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let directory_breakdown = match params.parse_strict_bool("directoryBreakdown") {
            Ok(v) => v.unwrap_or(false),
            Err(r) => return r,
        };
        let effort_breakdown = match params.parse_strict_bool("effortBreakdown") {
            Ok(v) => v.unwrap_or(false),
            Err(r) => return r,
        };
        let granularity = params.get_one("granularity").unwrap_or("daily");
        if !["15min", "hourly", "6hour", "daily"].contains(&granularity) {
            return RouterResponse::error(400, "invalid_granularity", "Invalid granularity.");
        }
        let range_label = params.get_one("range").unwrap_or("today");
        let (start, end, disp) = match resolve_range_bounds(params, now, self.timezone) {
            Ok(v) => v,
            Err(r) => return r,
        };
        self.trigger_historical_backfill_if_needed(&selected, start, now)
            .await;
        let merged = self
            .merged_for_selection(&selected, &label, disp, now)
            .await;
        let resp = DashboardQueryService::cost_series(
            &merged.snapshot,
            start,
            end,
            granularity,
            directory_breakdown,
            effort_breakdown,
            &dir_filter,
            self.timezone,
        );
        let total_usd: f64 = resp
            .points
            .iter()
            .map(|p| p.cost_usd.to_f64().unwrap_or(0.0))
            .sum();
        // Do not extend X-axis buckets into unreached future hours (sub-daily) or future days (daily).
        let today = now.with_timezone(&self.timezone).date_naive();
        let next_local_midnight =
            local_midnight_utc(today.succ_opt().unwrap_or(today), self.timezone);
        let timeline_end = if granularity == "daily" {
            if end > next_local_midnight {
                next_local_midnight.max(start)
            } else {
                end
            }
        } else if end > now {
            (now + Duration::seconds(1)).max(start).min(end)
        } else {
            end
        };
        RouterResponse::json(
            200,
            &json!({
                "range": range_label,
                "generatedAt": resp.generated_at,
                "granularity": resp.granularity,
                "timelineStart": start,
                "timelineEndExclusive": timeline_end,
                "rows": resp.points,
                "points": resp.points,
                "totalUSD": total_usd,
                "scope": merged.scope,
                "machineLatestEvents": merged.machine_latest_events,
            }),
        )
    }

    async fn handle_budget(&self, params: &QueryParams, now: DateTime<Utc>) -> RouterResponse {
        let (selected, label) = match self.select_machines(params).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let dir_filter = match self.parse_directory_filter(params, &selected).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let merged = self
            .merged_for_selection(&selected, &label, DashboardDataDisposition::Current, now)
            .await;
        let state = self.state.read().await.clone();
        let legacy = self.legacy_local_days.read().await.clone();
        let resp = DashboardQueryService::budget(
            &merged.snapshot,
            &state,
            &dir_filter,
            &legacy,
            now,
            self.timezone,
        );
        let poll_interval = self.config.read().await.poll_interval_seconds;
        let refresh_interval = state.refresh_interval_seconds.unwrap_or(poll_interval);
        let mut body = json!({
            "generatedAt": resp.generated_at,
            "activeBoundaryAt": resp.active_boundary_at,
            "resetCycle": resp.reset_cycle,
            "refreshIntervalSeconds": refresh_interval,
            "spentUSD": resp.budget.spent_usd.to_f64().unwrap_or(0.0),
            "overageUSD": resp.budget.overage_usd.to_f64().unwrap_or(0.0),
            "budget": resp.budget,
            "scope": merged.scope,
        });
        if let Some(v) = resp.budget.budget_usd.and_then(|d| d.to_f64()) {
            body["budgetUSD"] = json!(v);
        }
        if let Some(v) = resp.budget.remaining_usd.and_then(|d| d.to_f64()) {
            body["remainingUSD"] = json!(v);
        }
        if let Some(v) = resp.budget.usage_percentage.and_then(|d| d.to_f64()) {
            body["usagePercentage"] = json!(v);
        }
        if let Some(v) = resp.budget.visual_fraction.and_then(|d| d.to_f64()) {
            body["visualFraction"] = json!(v);
        }
        RouterResponse::json(200, &body)
    }
}

#[allow(dead_code)]
fn _registry_type_check(_: &MachineRegistry) {}
