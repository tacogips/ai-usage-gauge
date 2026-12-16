use super::{
    claude::ClaudeFetcher,
    codex::CodexFetcher,
    command_paths::{resolve_command_path, CommandPaths},
    gemini, kiro, muse,
    store::RateLimitObservationFileStore,
    transport::ReqwestRateLimitTransport,
};
use crate::{
    paths::AppPaths,
    types::{
        ProviderRateLimits, RateLimitErrorCode as Code, RateLimitObservation,
        RateLimitProvider as Provider, RateLimitStatus as Status, RateLimitWindowKind as Kind,
        RateLimitsResponse,
    },
};
use chrono::{DateTime, Utc};
use std::{future::Future, path::PathBuf, pin::Pin, sync::Arc, time::Duration};
use tokio::sync::Mutex;

pub trait RateLimitFetcher: Send + Sync {
    fn fetch(
        &self,
        now: DateTime<Utc>,
    ) -> Pin<Box<dyn Future<Output = Result<RateLimitObservation, Code>> + Send + '_>>;
    fn fallback(&self) -> Option<RateLimitObservation> {
        None
    }
}
impl RateLimitFetcher for ClaudeFetcher {
    fn fetch(
        &self,
        now: DateTime<Utc>,
    ) -> Pin<Box<dyn Future<Output = Result<RateLimitObservation, Code>> + Send + '_>> {
        Box::pin(ClaudeFetcher::fetch(self, now))
    }
}
impl RateLimitFetcher for CodexFetcher {
    fn fetch(
        &self,
        now: DateTime<Utc>,
    ) -> Pin<Box<dyn Future<Output = Result<RateLimitObservation, Code>> + Send + '_>> {
        Box::pin(CodexFetcher::fetch(self, now))
    }
    fn fallback(&self) -> Option<RateLimitObservation> {
        CodexFetcher::fallback(self)
    }
}
struct GeminiFetcher {
    paths: Arc<std::sync::RwLock<CommandPaths>>,
}
impl RateLimitFetcher for GeminiFetcher {
    fn fetch(
        &self,
        _: DateTime<Utc>,
    ) -> Pin<Box<dyn Future<Output = Result<RateLimitObservation, Code>> + Send + '_>> {
        let override_path = self.paths.read().ok().and_then(|p| p.agy.clone());
        Box::pin(async move {
            if crate::paths::is_sandboxed() {
                return Err(Code::CliMissing);
            }
            let path =
                resolve_command_path(override_path.as_deref(), "agy").ok_or(Code::CliMissing)?;
            let binary = path.clone();
            let result = tokio::task::spawn_blocking(move || {
                gemini::fetch(&binary, Duration::from_secs(12))
            })
            .await
            .map_err(|_| Code::InvalidResponse)?;
            if matches!(result, Err(Code::InvalidResponse | Code::Timeout))
                && gemini::signed_out(&path).await
            {
                return Err(Code::Unauthorized);
            }
            result
        })
    }
}
struct KiroFetcher {
    paths: Arc<std::sync::RwLock<CommandPaths>>,
}
impl RateLimitFetcher for KiroFetcher {
    fn fetch(
        &self,
        _: DateTime<Utc>,
    ) -> Pin<Box<dyn Future<Output = Result<RateLimitObservation, Code>> + Send + '_>> {
        let override_path = self.paths.read().ok().and_then(|p| p.kiro.clone());
        Box::pin(async move {
            if crate::paths::is_sandboxed() {
                return Err(Code::CliMissing);
            }
            let path = resolve_command_path(override_path.as_deref(), "kiro-cli")
                .ok_or(Code::CliMissing)?;
            tokio::task::spawn_blocking(move || kiro::fetch(&path, Duration::from_secs(15)))
                .await
                .map_err(|_| Code::InvalidResponse)?
        })
    }
}
struct MuseFetcher {
    paths: Arc<std::sync::RwLock<CommandPaths>>,
}
impl RateLimitFetcher for MuseFetcher {
    fn fetch(
        &self,
        _: DateTime<Utc>,
    ) -> Pin<Box<dyn Future<Output = Result<RateLimitObservation, Code>> + Send + '_>> {
        let override_path = self.paths.read().ok().and_then(|p| p.muse.clone());
        Box::pin(async move {
            if crate::paths::is_sandboxed() {
                return Err(Code::CliMissing);
            }
            let path =
                resolve_command_path(override_path.as_deref(), "muse").ok_or(Code::CliMissing)?;
            tokio::task::spawn_blocking(move || muse::fetch(&path, Duration::from_secs(15)))
                .await
                .map_err(|_| Code::InvalidResponse)?
        })
    }
}
#[derive(Default)]
struct State {
    last_attempt: Option<DateTime<Utc>>,
    cached: Option<ProviderRateLimits>,
    last_good: Option<RateLimitObservation>,
    restored: bool,
    throttles: u32,
    retry_at: Option<DateTime<Utc>>,
}
struct Slot {
    provider: Provider,
    fetcher: Arc<dyn RateLimitFetcher>,
    interval: i64,
    state: Mutex<State>,
}
pub struct RateLimitUsageService {
    slots: Vec<Slot>,
    store: Option<RateLimitObservationFileStore>,
    store_lock: Mutex<()>,
    command_paths: Arc<std::sync::RwLock<CommandPaths>>,
}
impl RateLimitUsageService {
    pub fn new(
        claude: Arc<dyn RateLimitFetcher>,
        codex: Arc<dyn RateLimitFetcher>,
        gemini: Arc<dyn RateLimitFetcher>,
        kiro: Arc<dyn RateLimitFetcher>,
        muse: Arc<dyn RateLimitFetcher>,
        store: Option<RateLimitObservationFileStore>,
    ) -> Self {
        Self::new_with_command_paths(
            claude,
            codex,
            gemini,
            kiro,
            muse,
            store,
            Arc::new(std::sync::RwLock::new(CommandPaths::default())),
        )
    }

    fn new_with_command_paths(
        claude: Arc<dyn RateLimitFetcher>,
        codex: Arc<dyn RateLimitFetcher>,
        gemini: Arc<dyn RateLimitFetcher>,
        kiro: Arc<dyn RateLimitFetcher>,
        muse: Arc<dyn RateLimitFetcher>,
        store: Option<RateLimitObservationFileStore>,
        command_paths: Arc<std::sync::RwLock<CommandPaths>>,
    ) -> Self {
        Self {
            slots: vec![
                (Provider::Claude, claude, 300),
                (Provider::Codex, codex, 60),
                (Provider::Gemini, gemini, 60),
                (Provider::Kiro, kiro, 60),
                (Provider::Muse, muse, 60),
            ]
            .into_iter()
            .map(|(provider, fetcher, interval)| Slot {
                provider,
                fetcher,
                interval,
                state: Mutex::new(State::default()),
            })
            .collect(),
            store,
            store_lock: Mutex::new(()),
            command_paths,
        }
    }

    pub fn set_command_paths(&self, paths: CommandPaths) {
        if let Ok(mut guard) = self.command_paths.write() {
            *guard = paths;
        }
    }

    pub fn production(paths: &AppPaths) -> Result<Self, Code> {
        let transport = Arc::new(ReqwestRateLimitTransport::new()?);
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_default();
        let claude = std::env::var_os("CLAUDE_CONFIG_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".claude"));
        let codex = std::env::var_os("CODEX_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".codex"));
        let command_paths = Arc::new(std::sync::RwLock::new(CommandPaths::default()));
        Ok(Self::new_with_command_paths(
            Arc::new(ClaudeFetcher::new(claude, transport.clone())),
            Arc::new(CodexFetcher::new(codex, transport)),
            Arc::new(GeminiFetcher {
                paths: Arc::clone(&command_paths),
            }),
            Arc::new(KiroFetcher {
                paths: Arc::clone(&command_paths),
            }),
            Arc::new(MuseFetcher {
                paths: Arc::clone(&command_paths),
            }),
            Some(RateLimitObservationFileStore::new(&paths.rate_limits_file)),
            command_paths,
        ))
    }
    /// Load persisted rate-limit observations synchronously from disk (< 1ms, zero network)
    /// so the menu bar can render vendor usage gauges immediately on launch.
    pub fn cached_snapshot(&self, now: DateTime<Utc>) -> Option<RateLimitsResponse> {
        let store = self.store.as_ref()?;
        let mut map = store.load().ok()?;
        if map.is_empty() {
            return None;
        }
        let providers = [
            (Provider::Claude, "claude"),
            (Provider::Codex, "codex"),
            (Provider::Gemini, "gemini"),
            (Provider::Kiro, "kiro"),
            (Provider::Muse, "muse"),
        ]
        .into_iter()
        .map(|(provider, key)| match map.remove(key) {
            Some(obs) if provider != Provider::Kiro || kiro_valid(&obs, now) => {
                entry(provider, Status::Ok, None, Some(obs))
            }
            Some(_) => entry(provider, Status::Unavailable, None, None),
            None => entry(provider, Status::Unavailable, None, None),
        })
        .collect();
        Some(RateLimitsResponse {
            generated_at: now,
            scope: "local".into(),
            providers,
        })
    }

    pub async fn invalidate_login_error(&self, provider: Provider) {
        if let Some(slot) = self.slots.iter().find(|slot| slot.provider == provider) {
            let mut state = slot.state.lock().await;
            if state
                .cached
                .as_ref()
                .is_some_and(ProviderRateLimits::needs_login)
            {
                state.last_attempt = None;
            }
        }
    }

    pub async fn current(&self) -> RateLimitsResponse {
        let now = Utc::now();
        let (a, b, c, d, e) = tokio::join!(
            self.entry(0, now),
            self.entry(1, now),
            self.entry(2, now),
            self.entry(3, now),
            self.entry(4, now)
        );
        RateLimitsResponse {
            generated_at: now,
            scope: "local".into(),
            providers: vec![a, b, c, d, e],
        }
    }
    pub async fn entry(&self, index: usize, now: DateTime<Utc>) -> ProviderRateLimits {
        let slot = &self.slots[index];
        let mut state = slot.state.lock().await;
        let key = match slot.provider {
            Provider::Claude => "claude",
            Provider::Codex => "codex",
            Provider::Gemini => "gemini",
            Provider::Kiro => "kiro",
            Provider::Muse => "muse",
        };
        if !state.restored {
            state.restored = true;
            if let Some(store) = &self.store {
                state.last_good = store.load().ok().and_then(|mut m| m.remove(key));
            }
        }
        if let (Some(last), Some(cached)) = (state.last_attempt, &state.cached) {
            if now.signed_duration_since(last).num_seconds() < slot.interval
                || state.retry_at.is_some_and(|retry| now < retry)
            {
                let mut cached = cached.clone();
                if slot.provider == Provider::Kiro
                    && cached
                        .credits
                        .as_ref()
                        .is_some_and(|c| c.resets_at.is_some_and(|reset| reset <= now))
                {
                    cached.credits = None;
                    cached.fetched_at = None;
                    cached.plan_type = None;
                    cached.stale = false;
                    cached.status = if matches!(
                        cached.error_code,
                        Some(Code::Unauthorized | Code::TokenExpired)
                    ) {
                        Status::Unauthorized
                    } else {
                        Status::Unavailable
                    };
                }
                return cached;
            }
        }
        let outcome = slot.fetcher.fetch(now).await;
        state.last_attempt = Some(now);
        let result = match outcome {
            Ok(observation) => {
                state.throttles = 0;
                state.retry_at = None;
                state.last_good = Some(observation.clone());
                if let Some(store) = &self.store {
                    let _guard = self.store_lock.lock().await;
                    let _ = store.upsert(key, &observation);
                }
                entry(slot.provider, Status::Ok, None, Some(observation))
            }
            Err(code) => {
                if code == Code::RateLimited {
                    state.throttles = state.throttles.saturating_add(1);
                    let multiplier = 1_i64 << state.throttles.saturating_sub(1).min(20);
                    let delay = (slot.interval * multiplier).min(1800);
                    state.retry_at = now.checked_add_signed(chrono::Duration::seconds(delay));
                }
                let candidate = if matches!(slot.provider, Provider::Claude | Provider::Kiro)
                    && matches!(code, Code::Unauthorized | Code::TokenExpired)
                {
                    None
                } else {
                    [state.last_good.clone(), slot.fetcher.fallback()]
                        .into_iter()
                        .flatten()
                        .max_by_key(|o| o.observed_at)
                        .and_then(|mut o| {
                            if slot.provider == Provider::Kiro {
                                return kiro_valid(&o, now).then_some(o);
                            }
                            o.windows.retain(|w| w.resets_at.is_none_or(|r| r > now));
                            if o.windows.is_empty() {
                                None
                            } else {
                                Some(o)
                            }
                        })
                };
                let status = if candidate.is_some() {
                    Status::Stale
                } else if matches!(code, Code::Unauthorized | Code::TokenExpired) {
                    Status::Unauthorized
                } else {
                    Status::Unavailable
                };
                entry(slot.provider, status, Some(code), candidate)
            }
        };
        state.cached = Some(result.clone());
        result
    }
}
fn kiro_valid(observation: &RateLimitObservation, now: DateTime<Utc>) -> bool {
    observation
        .credits
        .as_ref()
        .is_some_and(|credits| credits.resets_at.is_none_or(|reset| reset > now))
}
fn entry(
    provider: Provider,
    status: Status,
    code: Option<Code>,
    observation: Option<RateLimitObservation>,
) -> ProviderRateLimits {
    let mut result = ProviderRateLimits {
        provider,
        status,
        error_code: code,
        message: code.map(|c| {
            match c {
                Code::CliMissing => match provider {
                    Provider::Gemini => "Install the Google Antigravity CLI (agy)",
                    Provider::Kiro => "Install the Kiro CLI (kiro-cli)",
                    Provider::Muse => "Install the Meta Muse CLI (muse)",
                    _ => "Required CLI was not found",
                },
                Code::CredentialsMissing => "CLI credentials were not found",
                Code::CredentialsUnreadable => "CLI credentials could not be read",
                Code::TokenExpired | Code::Unauthorized => {
                    "Sign in again with the CLI to refresh credentials"
                }
                Code::RateLimited => "Usage API is throttling requests; retrying later",
                Code::HttpError => "Rate limit request failed",
                Code::NetworkError => "Rate limit network request failed",
                Code::Timeout => "Rate limit request timed out",
                Code::InvalidResponse => "Rate limit response was invalid",
            }
            .into()
        }),
        plan_type: observation.as_ref().and_then(|o| o.plan_type.clone()),
        fetched_at: observation.as_ref().map(|o| o.observed_at),
        stale: status == Status::Stale,
        five_hour: None,
        weekly: None,
        other_windows: vec![],
        credits: observation.as_ref().and_then(|o| o.credits.clone()),
    };
    if let Some(o) = observation {
        for w in o.windows {
            match w.kind {
                Kind::FiveHour if result.five_hour.is_none() => result.five_hour = Some(w),
                Kind::Weekly if result.weekly.is_none() => result.weekly = Some(w),
                _ => result.other_windows.push(w),
            }
        }
    }
    result
}

impl ProviderRateLimits {
    pub fn needs_login(&self) -> bool {
        matches!(
            self.error_code,
            Some(Code::CredentialsMissing | Code::Unauthorized | Code::TokenExpired)
        ) || self.status == Status::Unauthorized
    }
}
