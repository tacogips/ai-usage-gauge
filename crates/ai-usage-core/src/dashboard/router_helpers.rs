use super::router::{MachineDashboardRouter, RouterResponse};
use crate::aggregation::blocks::local_midnight_utc;
use crate::cache::DirectoryNameError;
use crate::types::DashboardDataDisposition;
use chrono::{DateTime, Duration, NaiveDate, Utc};
use chrono_tz::Tz;
use percent_encoding::percent_decode_str;
use serde::Deserialize;
use serde_json::json;
use std::collections::{BTreeMap, BTreeSet};
use std::fs;

impl MachineDashboardRouter {
    pub(super) async fn handle_subdirectories(
        &self,
        params: &QueryParams,
        now: DateTime<Utc>,
    ) -> RouterResponse {
        let (selected, label) = match self.select_machines(params).await {
            Ok(v) => v,
            Err(r) => return r,
        };
        let merged = self
            .merged_for_selection(&selected, &label, DashboardDataDisposition::Historical, now)
            .await;
        let mut by_machine: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
        for s in &merged.snapshot.dashboard_sessions {
            if let Some(dir) = &s.directory {
                by_machine
                    .entry(s.machine.clone())
                    .or_default()
                    .insert(dir.clone());
            }
        }
        let directories: BTreeMap<String, Vec<String>> = by_machine
            .iter()
            .map(|(m, dirs)| (m.clone(), dirs.iter().cloned().collect()))
            .collect();

        let stored_names = match self.directory_name_store.names(&selected) {
            Ok(map) => map,
            Err(_) => {
                return RouterResponse::error(
                    503,
                    "directory_name_unavailable",
                    "Directory name storage is unavailable.",
                )
            }
        };

        let mut filtered_names: BTreeMap<String, BTreeMap<String, String>> = BTreeMap::new();
        for (m, map) in stored_names {
            if let Some(discovered) = by_machine.get(&m) {
                let kept: BTreeMap<String, String> = map
                    .into_iter()
                    .filter(|(dir, _)| discovered.contains(dir))
                    .collect();
                if !kept.is_empty() {
                    filtered_names.insert(m, kept);
                }
            }
        }

        let machines: Vec<serde_json::Value> = directories
            .iter()
            .map(|(m, dirs)| {
                let mut obj = json!({
                    "machine": m,
                    "directories": dirs,
                });
                if let Some(names_map) = filtered_names.get(m) {
                    obj["names"] = json!(names_map);
                }
                obj
            })
            .collect();

        let mut body = json!({
            "machines": machines,
            "directories": directories,
        });
        if !filtered_names.is_empty() {
            body["names"] = json!(filtered_names);
        }
        RouterResponse::json(200, &body)
    }

    pub(super) async fn handle_set_directory_name(
        &self,
        body: &[u8],
        now: DateTime<Utc>,
    ) -> RouterResponse {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Req {
            machine: String,
            directory: String,
            name: Option<String>,
        }
        let parsed: Req = match serde_json::from_slice(body) {
            Ok(v) => v,
            Err(_) => {
                return RouterResponse::error(
                    400,
                    "invalid_directory_name",
                    "Invalid directory name payload.",
                )
            }
        };
        let known: BTreeSet<String> = self
            .collector
            .store
            .statuses()
            .await
            .into_iter()
            .map(|s| s.id)
            .collect();
        if !known.contains(&parsed.machine) {
            return RouterResponse::error(404, "machine_not_found", "Machine not found.");
        }
        let ts = now.timestamp_millis() as f64 / 1000.0;
        match self.directory_name_store.set_name(
            &parsed.machine,
            &parsed.directory,
            parsed.name.as_deref(),
            ts,
        ) {
            Ok(saved) => RouterResponse::json(
                200,
                &json!({
                    "machine": parsed.machine,
                    "directory": parsed.directory,
                    "name": saved,
                }),
            ),
            Err(DirectoryNameError::InvalidInput) => RouterResponse::error(
                400,
                "invalid_directory_name",
                "Invalid directory or display name.",
            ),
            Err(DirectoryNameError::MachineDeletionPending) => {
                RouterResponse::error(404, "machine_not_found", "Machine not found.")
            }
            Err(DirectoryNameError::Database) => RouterResponse::error(
                503,
                "directory_name_unavailable",
                "Directory name storage is unavailable.",
            ),
        }
    }

    pub(super) async fn handle_clear_cache(&self, params: &QueryParams) -> RouterResponse {
        let targets: Vec<String> = match self.select_machines(params).await {
            Ok((ids, _)) => ids,
            Err(r) => return r,
        };
        let desired_from = params
            .get_one("from")
            .and_then(|s| NaiveDate::parse_from_str(s, "%Y-%m-%d").ok());
        let now = Utc::now();
        let mut results = Vec::new();
        let mut ok_count = 0usize;
        let mut err_count = 0usize;
        for id in targets {
            self.collector.reset_machine_cache(&id).await;
            match self.paths.aggregation_cache_file_for_machine(&id) {
                Ok(path) => {
                    let cleared = if path.exists() {
                        fs::remove_file(&path)
                    } else {
                        Ok(())
                    };
                    if cleared.is_ok() {
                        for suffix in ["-wal", "-shm"] {
                            let mut sidecar = path.as_os_str().to_os_string();
                            sidecar.push(suffix);
                            let sidecar_path = std::path::PathBuf::from(sidecar);
                            if sidecar_path.exists() {
                                let _ = fs::remove_file(&sidecar_path);
                            }
                        }
                    }
                    match cleared {
                        Ok(()) => {
                            ok_count += 1;
                            let collector = self.collector.clone();
                            let machine_id = id.clone();
                            tokio::spawn(async move {
                                collector
                                    .refresh_machine(&machine_id, desired_from, now)
                                    .await;
                            });
                            results.push(json!({ "machine": id, "status": "ok" }));
                        }
                        Err(_) => {
                            err_count += 1;
                            results.push(json!({
                                "machine": id,
                                "status": "failed",
                                "error": "cache_failed",
                            }));
                        }
                    }
                }
                Err(_) => {
                    err_count += 1;
                    results.push(json!({
                        "machine": id,
                        "status": "failed",
                        "error": "cache_failed",
                    }));
                }
            }
        }
        let status = if err_count == 0 {
            200
        } else if ok_count > 0 {
            207
        } else {
            500
        };
        RouterResponse::json(status, &json!({ "results": results }))
    }
}

pub struct QueryParams {
    entries: Vec<(String, String)>,
}

impl QueryParams {
    pub fn get_one(&self, key: &str) -> Option<&str> {
        self.entries
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.as_str())
    }

    pub fn get_all(&self, key: &str) -> Vec<&String> {
        self.entries
            .iter()
            .filter(|(k, _)| k == key)
            .map(|(_, v)| v)
            .collect()
    }

    pub fn parse_strict_bool(&self, key: &str) -> Result<Option<bool>, RouterResponse> {
        let vals = self.get_all(key);
        if vals.is_empty() {
            return Ok(None);
        }
        if vals.len() > 1 {
            return Err(RouterResponse::error(
                400,
                "invalid_boolean",
                "Duplicate boolean query parameter.",
            ));
        }
        match vals[0].as_str() {
            "true" => Ok(Some(true)),
            "false" => Ok(Some(false)),
            _ => Err(RouterResponse::error(
                400,
                "invalid_boolean",
                "Boolean query parameter must be true or false.",
            )),
        }
    }
}

pub(super) fn parse_query(query: &str) -> QueryParams {
    let mut entries = Vec::new();
    for pair in query.split('&') {
        if pair.is_empty() {
            continue;
        }
        let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
        let key = percent_decode_str(k).decode_utf8_lossy().into_owned();
        let val = v.to_owned();
        entries.push((key, val));
    }
    QueryParams { entries }
}

pub(super) fn resolve_range_bounds(
    params: &QueryParams,
    now: DateTime<Utc>,
    tz: Tz,
) -> Result<(DateTime<Utc>, DateTime<Utc>, DashboardDataDisposition), RouterResponse> {
    let today = now.with_timezone(&tz).date_naive();
    let range = params.get_one("range").unwrap_or("today");
    match range {
        "recent12h" => Ok((
            now - Duration::hours(12),
            now,
            DashboardDataDisposition::Current,
        )),
        "today" => Ok((
            local_midnight_utc(today, tz),
            local_midnight_utc(today.succ_opt().unwrap_or(today), tz),
            DashboardDataDisposition::Current,
        )),
        "yesterday" => {
            let y = today.pred_opt().unwrap_or(today);
            Ok((
                local_midnight_utc(y, tz),
                local_midnight_utc(today, tz),
                DashboardDataDisposition::Historical,
            ))
        }
        "week" => {
            let start = today - Duration::days(6);
            Ok((
                local_midnight_utc(start, tz),
                local_midnight_utc(today.succ_opt().unwrap_or(today), tz),
                DashboardDataDisposition::Current,
            ))
        }
        "month" => {
            let start = today - Duration::days(29);
            Ok((
                local_midnight_utc(start, tz),
                local_midnight_utc(today.succ_opt().unwrap_or(today), tz),
                DashboardDataDisposition::Current,
            ))
        }
        "custom" => {
            let s = params.get_one("start").ok_or_else(|| {
                RouterResponse::error(400, "missing_start", "Custom range requires start.")
            })?;
            let e = params.get_one("end").ok_or_else(|| {
                RouterResponse::error(400, "missing_end", "Custom range requires end.")
            })?;
            let sd = NaiveDate::parse_from_str(s, "%Y-%m-%d")
                .map_err(|_| RouterResponse::error(400, "invalid_date", "Invalid start date."))?;
            let ed = NaiveDate::parse_from_str(e, "%Y-%m-%d")
                .map_err(|_| RouterResponse::error(400, "invalid_date", "Invalid end date."))?;
            if sd > ed {
                return Err(RouterResponse::error(
                    400,
                    "invalid_range",
                    "start must be <= end.",
                ));
            }
            let disp = if ed < today {
                DashboardDataDisposition::Historical
            } else {
                DashboardDataDisposition::Current
            };
            Ok((
                local_midnight_utc(sd, tz),
                local_midnight_utc(ed.succ_opt().unwrap_or(ed), tz),
                disp,
            ))
        }
        _ => Err(RouterResponse::error(
            400,
            "invalid_range",
            "Unsupported range value.",
        )),
    }
}

pub(super) fn is_valid_loopback_host(host: &str, expected_port: Option<u16>) -> bool {
    let lower = host.trim().to_ascii_lowercase();
    match expected_port {
        Some(p) => lower == format!("127.0.0.1:{p}") || lower == format!("localhost:{p}"),
        None => {
            lower == "127.0.0.1"
                || lower == "localhost"
                || lower.starts_with("127.0.0.1:")
                || lower.starts_with("localhost:")
        }
    }
}

pub(super) fn is_valid_loopback_origin(origin: &str, expected_port: Option<u16>) -> bool {
    let lower = origin.trim().to_ascii_lowercase();
    match expected_port {
        Some(p) => {
            lower == format!("http://127.0.0.1:{p}") || lower == format!("http://localhost:{p}")
        }
        None => lower.starts_with("http://127.0.0.1") || lower.starts_with("http://localhost"),
    }
}
