use crate::aggregation::blocks::{local_midnight_utc, BlockContributor};
use crate::pricing::PricingEngine;
use crate::scanner::{antigravity, codex::CodexScanContext, LocalUsageScanner, ScanContext};
use crate::types::{
    MachineSessionSourcePlan, PricedUsageEvent, ScanFileTransition, ScanStats,
    TimestampedUsageEvent,
};
use chrono::{DateTime, Duration, NaiveDate, Utc};
use chrono_tz::Tz;
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone)]
pub(super) struct DiscoveredFile {
    pub(super) path: PathBuf,
    pub(super) context: ScanContext,
    pub(super) modified_unix_secs: i64,
}

pub fn local_day_bounds(day: NaiveDate, tz: Tz) -> (DateTime<Utc>, DateTime<Utc>) {
    let start = local_midnight_utc(day, tz);
    let end = local_midnight_utc(day.succ_opt().unwrap_or(day), tz);
    (start, end)
}

pub(super) fn discover_local_files(
    plan: &MachineSessionSourcePlan,
    antigravity_root: Option<&Path>,
    mtime_cutoff_unix_secs: Option<i64>,
) -> Vec<DiscoveredFile> {
    let mut out = Vec::new();
    for root in &plan.claude_roots {
        collect_jsonl(
            root,
            mtime_cutoff_unix_secs,
            &mut |path, modified_unix_secs| {
                out.push(DiscoveredFile {
                    path: fs::canonicalize(&path).unwrap_or(path),
                    context: ScanContext::Claude,
                    modified_unix_secs,
                });
            },
        );
    }
    for root in &plan.codex_roots {
        collect_jsonl(
            root,
            mtime_cutoff_unix_secs,
            &mut |path, modified_unix_secs| {
                out.push(DiscoveredFile {
                    path: fs::canonicalize(&path).unwrap_or(path),
                    context: ScanContext::Codex(CodexScanContext::default()),
                    modified_unix_secs,
                });
            },
        );
    }
    if let Some(agy_root) = antigravity_root {
        let workspaces = antigravity::workspaces(agy_root).unwrap_or_default();
        if let Ok(transcripts) = antigravity::transcripts(agy_root) {
            for (conv_id, path) in transcripts {
                let mtime = file_mtime_unix_secs(&path).unwrap_or(i64::MAX);
                if let Some(cutoff) = mtime_cutoff_unix_secs {
                    if mtime < cutoff {
                        continue;
                    }
                }
                let directory = workspaces.get(&conv_id).cloned();
                out.push(DiscoveredFile {
                    path: fs::canonicalize(&path).unwrap_or(path),
                    context: ScanContext::Antigravity {
                        conversation: conv_id,
                        directory,
                    },
                    modified_unix_secs: mtime,
                });
            }
        }
    }
    // Sort newest-first so progressive waves render the most recent activity first.
    out.sort_by(|a, b| {
        b.modified_unix_secs
            .cmp(&a.modified_unix_secs)
            .then_with(|| a.path.cmp(&b.path))
    });
    out
}

fn file_mtime_unix_secs(path: &Path) -> Option<i64> {
    let meta = fs::metadata(path).ok()?;
    let modified = meta.modified().ok()?;
    let dur = modified.duration_since(std::time::UNIX_EPOCH).ok()?;
    Some(dur.as_secs() as i64)
}

fn collect_jsonl(
    root: &Path,
    mtime_cutoff_unix_secs: Option<i64>,
    push: &mut impl FnMut(PathBuf, i64),
) {
    let Ok(entries) = fs::read_dir(root) else {
        return;
    };
    let mut children: Vec<PathBuf> = entries.flatten().map(|e| e.path()).collect();
    children.sort();
    for path in children {
        if path.is_dir() {
            collect_jsonl(&path, mtime_cutoff_unix_secs, push);
        } else if path.extension().and_then(|e| e.to_str()) == Some("jsonl") {
            let mtime = file_mtime_unix_secs(&path).unwrap_or(i64::MAX);
            if let Some(cutoff) = mtime_cutoff_unix_secs {
                if mtime < cutoff {
                    continue;
                }
            }
            push(path, mtime);
        }
    }
}

/// Partition newest-first files into time-period slices (last 1h, 1-3h, 3-6h, 6-12h, 12-24h,
/// and per-day older buckets) so concurrent workers finish the newest visible period first.
pub(super) fn partition_files_by_recency(
    files: &[DiscoveredFile],
    now_unix_secs: i64,
) -> Vec<Vec<DiscoveredFile>> {
    let mut by_bucket: BTreeMap<i64, Vec<DiscoveredFile>> = BTreeMap::new();
    for item in files {
        let age = now_unix_secs.saturating_sub(item.modified_unix_secs).max(0);
        let bucket_key = if age < 3_600 {
            0 // last 1 hour
        } else if age < 3 * 3_600 {
            1 // 1..3 hours ago
        } else if age < 6 * 3_600 {
            2 // 3..6 hours ago
        } else if age < 12 * 3_600 {
            3 // 6..12 hours ago
        } else if age < 24 * 3_600 {
            4 // 12..24 hours ago
        } else {
            5 + (age / 86_400) // per-day slices going backward
        };
        by_bucket.entry(bucket_key).or_default().push(item.clone());
    }
    // Split any very large slice (> 120 files) into sub-slices so workers stay balanced
    // and publish progress incrementally without waiting on one huge slice.
    let mut slices = Vec::new();
    for (_, group) in by_bucket {
        for chunk in group.chunks(120) {
            slices.push(chunk.to_vec());
        }
    }
    slices
}

type WaveFileOutcome = (PathBuf, ScanFileTransition, Vec<TimestampedUsageEvent>);

struct SliceJob {
    files: Vec<DiscoveredFile>,
    scanner: LocalUsageScanner,
}

#[allow(clippy::too_many_arguments)]
pub(super) fn run_time_slice_workers(
    scanner: &mut LocalUsageScanner,
    slices: Vec<Vec<DiscoveredFile>>,
    since: &str,
    tz: Tz,
    max_concurrency: usize,
    recent_by_id: &mut BTreeMap<String, TimestampedUsageEvent>,
    transitions: &mut BTreeMap<PathBuf, ScanFileTransition>,
    contributors: &mut BTreeMap<PathBuf, BlockContributor>,
    on_slice_complete: &mut dyn FnMut(&BTreeMap<String, TimestampedUsageEvent>),
) {
    if slices.is_empty() {
        return;
    }

    let worker_count = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4)
        .min(max_concurrency.max(1))
        .min(slices.len());

    // Pre-seed each slice job with any existing cached scanner entries for its files.
    let mut queue = std::collections::VecDeque::with_capacity(slices.len());
    for slice_files in slices {
        let mut local_scanner = LocalUsageScanner::new();
        for item in &slice_files {
            if let Some(existing) = scanner.entries.remove(&item.path) {
                local_scanner.entries.insert(item.path.clone(), existing);
            }
        }
        queue.push_back(SliceJob {
            files: slice_files,
            scanner: local_scanner,
        });
    }

    let shared_queue = std::sync::Mutex::new(queue);
    let (tx, rx) = std::sync::mpsc::channel::<(LocalUsageScanner, Vec<WaveFileOutcome>)>();

    std::thread::scope(|scope| {
        for _ in 0..worker_count {
            let queue_ref = &shared_queue;
            let tx_clone = tx.clone();
            scope.spawn(move || loop {
                let job = {
                    let Ok(mut guard) = queue_ref.lock() else {
                        break;
                    };
                    guard.pop_front()
                };
                let Some(mut job) = job else {
                    break;
                };
                let mut local_out = Vec::with_capacity(job.files.len());
                for item in &job.files {
                    if let Ok((events, transition)) =
                        job.scanner
                            .scan_file(&item.path, since, tz, item.context.clone())
                    {
                        local_out.push((item.path.clone(), transition, events));
                    }
                }
                if tx_clone.send((job.scanner, local_out)).is_err() {
                    break;
                }
            });
        }
        drop(tx);

        // Receive each completed time slice as soon as its worker finishes and publish live progress.
        for (local_scanner, local_out) in rx {
            scanner.stats.files_reused += local_scanner.stats.files_reused;
            scanner.stats.files_resumed += local_scanner.stats.files_resumed;
            scanner.stats.files_rescanned += local_scanner.stats.files_rescanned;
            scanner.stats.bytes_read += local_scanner.stats.bytes_read;
            for (path, entry) in local_scanner.entries {
                scanner.entries.insert(path, entry);
            }
            for (path, transition, events) in local_out {
                if let Some(entry) = scanner.entries.get(&path) {
                    contributors.insert(
                        path.clone(),
                        BlockContributor {
                            canonical_path: path.clone(),
                            file_size: entry.file_size,
                            modified: entry.modified,
                            scanned_through: entry.scanned_through,
                            boundary: entry.boundary.clone(),
                        },
                    );
                }
                transitions.insert(path, transition);
                for ev in events {
                    insert_dedup(recent_by_id, ev);
                }
            }
            on_slice_complete(recent_by_id);
        }
    });
}

pub(super) fn scan_historical_range(
    scanner: &mut LocalUsageScanner,
    pricing: &PricingEngine,
    files: &[DiscoveredFile],
    since: NaiveDate,
    through: NaiveDate,
    tz: Tz,
) -> Vec<PricedUsageEvent> {
    let since_str = since.format("%Y-%m-%d").to_string();
    let mtime_cutoff = local_midnight_utc(since - Duration::days(1), tz).timestamp();
    let candidates: Vec<&DiscoveredFile> = files
        .iter()
        .filter(|item| item.modified_unix_secs >= mtime_cutoff)
        .collect();
    if candidates.is_empty() {
        return Vec::new();
    }

    let worker_count = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4)
        .min(5)
        .min(candidates.len());

    let mut buckets: Vec<Vec<&DiscoveredFile>> = (0..worker_count).map(|_| Vec::new()).collect();
    for (idx, item) in candidates.into_iter().enumerate() {
        buckets[idx % worker_count].push(item);
    }

    let results: Vec<(ScanStats, Vec<TimestampedUsageEvent>)> = std::thread::scope(|scope| {
        let handles: Vec<_> = buckets
            .into_iter()
            .map(|items| {
                let since_ref = &since_str;
                scope.spawn(move || {
                    let mut local_scanner = LocalUsageScanner::new();
                    let mut local_events = Vec::new();
                    for item in items {
                        if let Ok((events, _)) = local_scanner.scan_historical_once(
                            &item.path,
                            since_ref,
                            tz,
                            item.context.clone(),
                        ) {
                            for ev in events {
                                let d = ev.timestamp.with_timezone(&tz).date_naive();
                                if d >= since && d <= through {
                                    local_events.push(ev);
                                }
                            }
                        }
                    }
                    (local_scanner.stats, local_events)
                })
            })
            .collect();
        handles.into_iter().filter_map(|h| h.join().ok()).collect()
    });

    let mut by_id: BTreeMap<String, TimestampedUsageEvent> = BTreeMap::new();
    for (stats, events) in results {
        scanner.stats.files_reused += stats.files_reused;
        scanner.stats.files_resumed += stats.files_resumed;
        scanner.stats.files_rescanned += stats.files_rescanned;
        scanner.stats.bytes_read += stats.bytes_read;
        for ev in events {
            insert_dedup(&mut by_id, ev);
        }
    }
    let mut out: Vec<PricedUsageEvent> = by_id.values().map(|ev| pricing.price_event(ev)).collect();
    out.sort_by_key(|p| p.event.timestamp);
    out
}

pub(super) fn insert_dedup(
    map: &mut BTreeMap<String, TimestampedUsageEvent>,
    ev: TimestampedUsageEvent,
) {
    if ev.agent == "claude"
        && map
            .get(&ev.identity)
            .is_some_and(|existing| existing.timestamp > ev.timestamp)
    {
        return;
    }
    map.insert(ev.identity.clone(), ev);
}
