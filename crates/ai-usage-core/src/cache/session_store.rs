use std::collections::{BTreeMap, BTreeSet};

use chrono::{NaiveDate, Utc};
use rusqlite::{params, Connection, Transaction, TransactionBehavior};
use rust_decimal::Decimal;

use crate::aggregation::rolling::days_between;
use crate::types::{
    DailySessionEntry, DailySessionGap, LegacyPartitionDecision, MetricRecord, SessionMetricRecord,
    SnapshotSessionMeta,
};

use super::aggregation_cache::{
    classify, evaluate_legacy_partition_completeness, group_sessions, insert_daily, insert_session,
    mark, read_daily, read_ranges, replace_agy, AggregationCacheError, CoverageClassification,
    Result, UsageAggregationCache,
};

pub(super) fn create_local_session_tables(tx: &Transaction<'_>) -> Result<()> {
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS daily_sessions(
            day TEXT NOT NULL,
            agent TEXT NOT NULL,
            session_id TEXT NOT NULL,
            directory TEXT NOT NULL,
            PRIMARY KEY(day, agent, session_id, directory)
        );
        CREATE TABLE IF NOT EXISTS daily_session_gaps(
            day TEXT NOT NULL,
            directory TEXT NOT NULL,
            PRIMARY KEY(day, directory)
        );
        CREATE TABLE IF NOT EXISTS session_coverage_ranges(
            since_day TEXT NOT NULL,
            through_day TEXT NOT NULL,
            PRIMARY KEY(since_day, through_day)
        );
        CREATE TABLE IF NOT EXISTS live_day_session_watermarks(
            day TEXT PRIMARY KEY,
            watermark_unix INTEGER NOT NULL
        );",
    )?;
    Ok(())
}

pub(super) fn clear_local_session_tables(tx: &Transaction<'_>) -> Result<()> {
    for table in [
        "daily_sessions",
        "daily_session_gaps",
        "session_coverage_ranges",
        "live_day_session_watermarks",
    ] {
        tx.execute(&format!("DELETE FROM {table}"), [])?;
    }
    Ok(())
}

pub(super) fn load_local_session_meta(
    db: &Connection,
    machine_id: &str,
) -> Result<SnapshotSessionMeta> {
    if machine_id != "local" {
        return Ok(SnapshotSessionMeta::default());
    }

    let mut stmt = db.prepare(
        "SELECT day, agent, session_id, directory FROM daily_sessions ORDER BY day, agent, session_id, directory",
    )?;
    let daily_sessions = stmt
        .query_map([], |r| {
            let dir: String = r.get(3)?;
            Ok(DailySessionEntry {
                day: r.get(0)?,
                machine: "local".to_owned(),
                agent: r.get(1)?,
                session_id: r.get(2)?,
                directory: if dir.is_empty() { None } else { Some(dir) },
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);

    let mut stmt =
        db.prepare("SELECT day, directory FROM daily_session_gaps ORDER BY day, directory")?;
    let daily_session_gaps = stmt
        .query_map([], |r| {
            let dir: String = r.get(1)?;
            Ok(DailySessionGap {
                day: r.get(0)?,
                machine: "local".to_owned(),
                directory: if dir.is_empty() { None } else { Some(dir) },
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);

    let mut covered_days = BTreeSet::new();
    for range in read_ranges(db, "session_coverage_ranges")? {
        if let (Ok(s), Ok(e)) = (
            NaiveDate::parse_from_str(&range.since, "%Y-%m-%d"),
            NaiveDate::parse_from_str(&range.through, "%Y-%m-%d"),
        ) {
            for d in days_between(s, e) {
                covered_days.insert(d.format("%Y-%m-%d").to_string());
            }
        }
    }

    let mut stmt = db.prepare("SELECT day FROM live_day_session_watermarks ORDER BY day")?;
    let live_days = stmt
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);
    for day in live_days {
        covered_days.insert(day);
    }

    Ok(SnapshotSessionMeta {
        daily_sessions,
        daily_session_gaps,
        session_covered_days: covered_days.into_iter().collect(),
        raw_events_observed_from: None,
        raw_events_observed_through: None,
    })
}

fn insert_daily_sessions(
    tx: &Transaction<'_>,
    day: &str,
    entries: &[DailySessionEntry],
) -> Result<()> {
    for entry in entries {
        if entry.day != day {
            continue;
        }
        let trimmed = entry.session_id.trim();
        if trimmed.is_empty() {
            continue;
        }
        let dir = entry.directory.as_deref().unwrap_or("");
        tx.execute(
            "INSERT OR IGNORE INTO daily_sessions(day, agent, session_id, directory) VALUES (?1, ?2, ?3, ?4)",
            params![day, entry.agent, trimmed, dir],
        )?;
    }
    Ok(())
}

fn insert_daily_session_gaps(
    tx: &Transaction<'_>,
    day: &str,
    gaps: &[DailySessionGap],
) -> Result<()> {
    for gap in gaps {
        if gap.day != day {
            continue;
        }
        let dir = gap.directory.as_deref().unwrap_or("");
        tx.execute(
            "INSERT OR IGNORE INTO daily_session_gaps(day, directory) VALUES (?1, ?2)",
            params![day, dir],
        )?;
    }
    Ok(())
}

impl UsageAggregationCache {
    /// Returns true if a v0.9+ full-day session baseline watermark exists for `day`.
    pub fn has_live_day_session_watermark(&self, day: &str) -> bool {
        if self.machine_id != "local" {
            return false;
        }
        self.connection
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM live_day_session_watermarks WHERE day=?1)",
                [day],
                |r| r.get::<_, bool>(0),
            )
            .unwrap_or(false)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn save_live_day_with_sessions(
        &mut self,
        day: &str,
        start: f64,
        end: f64,
        replace_from: f64,
        watermark_unix: i64,
        daily: &[MetricRecord],
        sessions: &[SessionMetricRecord],
        daily_sessions: &[DailySessionEntry],
        daily_session_gaps: &[DailySessionGap],
        fingerprint: &str,
        generation: u64,
    ) -> Result<()> {
        self.save_live_day_inner(
            day,
            start,
            end,
            replace_from,
            watermark_unix,
            daily,
            sessions,
            daily_sessions,
            daily_session_gaps,
            true,
            fingerprint,
            generation,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) fn save_live_day_inner(
        &mut self,
        day: &str,
        start: f64,
        end: f64,
        replace_from: f64,
        watermark_unix: i64,
        daily: &[MetricRecord],
        sessions: &[SessionMetricRecord],
        daily_sessions: &[DailySessionEntry],
        daily_session_gaps: &[DailySessionGap],
        record_sessions: bool,
        fingerprint: &str,
        generation: u64,
    ) -> Result<()> {
        if self.expected_fingerprint.as_deref() != Some(fingerprint)
            || self.generation != generation
        {
            return Err(AggregationCacheError::StaleGeneration);
        }
        if start >= end {
            return Err(AggregationCacheError::InvalidData(
                "invalid live day bounds".into(),
            ));
        }
        let tx = self
            .connection
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS live_day_watermarks(day TEXT PRIMARY KEY, watermark_unix INTEGER NOT NULL);",
        )?;
        tx.execute("DELETE FROM daily_metrics WHERE date=?1", [day])?;
        if replace_from <= start {
            tx.execute(
                "DELETE FROM session_metrics WHERE source_day=?1 OR (source_day IS NULL AND timestamp>=?2 AND timestamp<?3)",
                params![day, start, end],
            )?;
        } else {
            tx.execute(
                "DELETE FROM session_metrics WHERE (source_day=?1 OR source_day IS NULL) AND timestamp>=?2 AND timestamp<?3",
                params![day, replace_from, end],
            )?;
        }
        for row in daily {
            if row.date == day {
                insert_daily(&tx, row)?;
            }
        }
        for row in group_sessions(sessions)? {
            insert_session(&tx, &row, Some(day))?;
        }
        tx.execute(
            "INSERT INTO live_day_watermarks(day, watermark_unix) VALUES (?1, ?2)
             ON CONFLICT(day) DO UPDATE SET watermark_unix=excluded.watermark_unix",
            params![day, watermark_unix],
        )?;

        if self.machine_id == "local" && record_sessions {
            if replace_from <= start {
                tx.execute("DELETE FROM daily_sessions WHERE day=?1", [day])?;
                tx.execute("DELETE FROM daily_session_gaps WHERE day=?1", [day])?;
                insert_daily_sessions(&tx, day, daily_sessions)?;
                insert_daily_session_gaps(&tx, day, daily_session_gaps)?;
                tx.execute(
                    "INSERT INTO live_day_session_watermarks(day, watermark_unix) VALUES (?1, ?2)
                     ON CONFLICT(day) DO UPDATE SET watermark_unix=excluded.watermark_unix",
                    params![day, watermark_unix],
                )?;
            } else {
                // Watermarked tail scan: union new afternoon sessions with existing morning rows.
                insert_daily_sessions(&tx, day, daily_sessions)?;
                insert_daily_session_gaps(&tx, day, daily_session_gaps)?;
                tx.execute(
                    "UPDATE live_day_session_watermarks SET watermark_unix=?2 WHERE day=?1",
                    params![day, watermark_unix],
                )?;
            }
        }

        tx.commit()?;
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    pub fn merge_day_with_sessions(
        &mut self,
        day: &str,
        start: f64,
        end: f64,
        daily: &[MetricRecord],
        sessions: &[SessionMetricRecord],
        daily_sessions: &[DailySessionEntry],
        daily_session_gaps: &[DailySessionGap],
        fingerprint: &str,
        generation: u64,
    ) -> Result<()> {
        self.merge_day_inner(
            day,
            start,
            end,
            daily,
            sessions,
            daily_sessions,
            daily_session_gaps,
            true,
            fingerprint,
            generation,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) fn merge_day_inner(
        &mut self,
        day: &str,
        start: f64,
        end: f64,
        daily: &[MetricRecord],
        sessions: &[SessionMetricRecord],
        daily_sessions: &[DailySessionEntry],
        daily_session_gaps: &[DailySessionGap],
        record_sessions: bool,
        fingerprint: &str,
        generation: u64,
    ) -> Result<()> {
        if self.expected_fingerprint.as_deref() != Some(fingerprint)
            || self.generation != generation
        {
            return Err(AggregationCacheError::StaleGeneration);
        }
        if start >= end
            || daily.iter().any(|r| r.date != day)
            || sessions.iter().any(|r| {
                let t = r.timestamp.timestamp_millis() as f64 / 1000.0;
                t < if self.machine_id == "local" {
                    ((start.floor() as i64).div_euclid(900) * 900) as f64
                } else {
                    start
                } || t >= end
            })
        {
            return Err(AggregationCacheError::InvalidData(
                "day rows outside supplied bounds".into(),
            ));
        }
        let tx = self
            .connection
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute("INSERT OR IGNORE INTO coverage_ranges(since_day,through_day) SELECT cached_from,cached_through FROM cache_metadata WHERE cached_from IS NOT NULL AND NOT EXISTS(SELECT 1 FROM coverage_ranges)", [])?;
        let state = classify(&tx, &self.machine_id, day)?;
        if self.machine_id != "local" {
            if state == CoverageClassification::Uncovered {
                tx.execute("DELETE FROM daily_metrics WHERE date=?1", [day])?;
                for row in daily {
                    insert_daily(&tx, row)?;
                }
                mark(&tx, "coverage_ranges", day)?;
            }
            tx.execute(
                "DELETE FROM session_metrics WHERE timestamp>=?1 AND timestamp<?2",
                params![start, end],
            )?;
            for row in group_sessions(sessions)? {
                insert_session(&tx, &row, None)?;
            }
            mark(&tx, "directory_coverage_ranges", day)?;
        } else {
            match state {
                CoverageClassification::Uncovered => {
                    tx.execute("DELETE FROM daily_metrics WHERE date=?1", [day])?;
                    tx.execute(
                        "DELETE FROM session_metrics WHERE source_day=?1 OR (source_day IS NULL AND timestamp>=?2 AND timestamp<?3)",
                        params![day, start, end],
                    )?;
                    for row in daily {
                        insert_daily(&tx, row)?;
                    }
                    for row in group_sessions(sessions)? {
                        insert_session(&tx, &row, Some(day))?;
                    }
                    mark(&tx, "coverage_ranges", day)?;
                    mark(&tx, "directory_coverage_ranges", day)?;
                    mark(&tx, "antigravity_coverage_ranges", day)?;
                    if record_sessions {
                        tx.execute("DELETE FROM daily_sessions WHERE day=?1", [day])?;
                        tx.execute("DELETE FROM daily_session_gaps WHERE day=?1", [day])?;
                        tx.execute(
                            "DELETE FROM live_day_session_watermarks WHERE day=?1",
                            [day],
                        )?;
                        insert_daily_sessions(&tx, day, daily_sessions)?;
                        insert_daily_session_gaps(&tx, day, daily_session_gaps)?;
                        mark(&tx, "session_coverage_ranges", day)?;
                    }
                }
                CoverageClassification::AggregateCoveredProvenanceUnscanned => {
                    let cached = read_daily(&tx, day, "local")?;
                    let mut partitions: BTreeMap<(String, String), Vec<MetricRecord>> =
                        BTreeMap::new();
                    for row in cached
                        .into_iter()
                        .filter(|r| r.agent == "claude" || r.agent == "codex")
                    {
                        partitions
                            .entry((row.agent.clone(), row.model.clone()))
                            .or_default()
                            .push(row);
                    }
                    for ((agent, model), rows) in partitions {
                        let raw: Vec<_> = sessions
                            .iter()
                            .filter(|r| r.agent == agent && r.model == model)
                            .cloned()
                            .collect();
                        if evaluate_legacy_partition_completeness(&rows, &raw)
                            == LegacyPartitionDecision::Complete
                        {
                            tx.execute("DELETE FROM session_metrics WHERE (source_day=?1 OR (source_day IS NULL AND timestamp>=?2 AND timestamp<?3)) AND agent=?4 AND model=?5", params![day,start,end,agent,model])?;
                            let cost = rows
                                .iter()
                                .try_fold(Decimal::ZERO, |sum, r| sum.checked_add(r.cost_usd))
                                .ok_or_else(|| {
                                    AggregationCacheError::InvalidData(
                                        "cached cost overflow".into(),
                                    )
                                })?;
                            let raw_cost = raw
                                .iter()
                                .try_fold(Decimal::ZERO, |sum, r| sum.checked_add(r.cost_usd))
                                .ok_or_else(|| {
                                    AggregationCacheError::InvalidData("raw cost overflow".into())
                                })?;
                            let mut allocated = Decimal::ZERO;
                            let mut allocated_rows = Vec::with_capacity(raw.len());
                            for (index, mut row) in raw.iter().cloned().enumerate() {
                                row.cost_usd = if index + 1 == raw.len() {
                                    cost.checked_sub(allocated).ok_or_else(|| {
                                        AggregationCacheError::InvalidData(
                                            "cost allocation overflow".into(),
                                        )
                                    })?
                                } else if raw_cost.is_zero() {
                                    Decimal::ZERO
                                } else {
                                    cost.checked_mul(row.cost_usd)
                                        .and_then(|v| v.checked_div(raw_cost))
                                        .ok_or_else(|| {
                                            AggregationCacheError::InvalidData(
                                                "cost allocation overflow".into(),
                                            )
                                        })?
                                };
                                allocated =
                                    allocated.checked_add(row.cost_usd).ok_or_else(|| {
                                        AggregationCacheError::InvalidData(
                                            "cost allocation overflow".into(),
                                        )
                                    })?;
                                allocated_rows.push(row);
                            }
                            for row in group_sessions(&allocated_rows)? {
                                insert_session(&tx, &row, Some(day))?;
                            }
                        }
                    }
                    replace_agy(&tx, day, start, end, daily, sessions)?;
                    mark(&tx, "directory_coverage_ranges", day)?;
                    mark(&tx, "antigravity_coverage_ranges", day)?;
                }
                CoverageClassification::LegacyCoveredNeedsAntigravity => {
                    replace_agy(&tx, day, start, end, daily, sessions)?;
                    mark(&tx, "antigravity_coverage_ranges", day)?;
                }
                CoverageClassification::NativeComplete => {}
            }
        }
        let now = Utc::now().timestamp_millis() as f64 / 1000.0;
        let exists: bool =
            tx.query_row("SELECT EXISTS(SELECT 1 FROM cache_metadata)", [], |r| {
                r.get(0)
            })?;
        if exists {
            tx.execute("UPDATE cache_metadata SET updated_at=?1, cached_from=CASE WHEN cached_from IS NULL OR cached_from>?2 THEN ?2 ELSE cached_from END, cached_through=MAX(cached_through, ?2), source_configuration_fingerprint=?3", params![now,day,fingerprint])?;
        } else {
            tx.execute(
                "INSERT INTO cache_metadata(created_at,updated_at,cached_from,cached_through,source_configuration_fingerprint) VALUES (?1,?1,?2,?2,?3)",
                params![now, day, fingerprint],
            )?;
        }
        tx.commit()?;
        Ok(())
    }
}
