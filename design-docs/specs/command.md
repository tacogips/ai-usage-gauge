# Command-Line Contract

## Status

Updated for the v0.9.0 pure Rust + GPUI workspace (see
`design-docs/specs/design-pure-gpui-migration.md`).

## Public Commands

```text
ai-usage-gauge --help
ai-usage-gauge --version
ai-usage-gauge config-check
ai-usage-gauge usage-snapshot [--json]
ai-usage-gauge rate-limits [--json]
ai-usage-gauge serve [--port <port>] [--assets <directory>]
ai-usage-gauge dashboard
ai-usage-gauge client ...
```

`--help` documents commands without creating configuration or state. `--version`
prints the package version without side effects.

`config-check` resolves the production paths by default, creates the static
configuration only when missing, loads and validates both configuration and
mutable state stores, and reports actionable status. Because local usage
collection uses the native Rust incremental JSONL engine, `config-check` does
not require a local `ccusage` CLI binary to be installed; an existing
`ccusagePath` value is still syntax-validated as an absolute path for backward
compatibility. Test and development builds may expose environment-injected base
paths (`CCUSAGE_GAUGE_HOME`, `CCUSAGE_GAUGE_CONFIG_HOME`,
`CCUSAGE_GAUGE_STATE_HOME`, `CCUSAGE_GAUGE_CACHE_HOME`), while production
defaults remain `~/.config/ccusage-gauge/ccusage-config.json` and
`~/.local/ccusage-gauge/state.json`.

The generated configuration defaults are `ccusagePath: null`,
`defaultResetTerm: daily`, `dashboardPort: 18081`,
`dashboardAutostart: true` (controls whether resident menu-bar mode spawns the
on-demand GPUI dashboard child window on startup), and `pollIntervalSeconds: 20`. `config-check`
reports these effective values but does not rewrite an existing configuration
file.

`usage-snapshot` performs one asynchronous local usage collection through
`ccusage-core` (scanning local Claude Code, Codex, and Antigravity JSONL logs
incrementally and applying the Rust pricing and aggregation engine), then
reports the active reset boundary, cost since reset, and budget summary. It
validates or refreshes the persisted reset baseline first and applies the same
exact half-open `[baseline.activeBoundaryAt, interval.end)` window contract
(inclusive start, exclusive end) used by the tray and `GET /api/budget`: daily,
weekly, and monthly cycles sum daily rows, while `hourly` and rolling
`customHours(n)` cycles select one authoritative input per historical
`(day, agent, model)` partition across both the recent window and any pinned
boundary day—using unfloored priced local event timestamps for complete native
or reconstructible legacy partitions (exact integer token match with cached
`daily_metrics`), and exclusively using unmodified retained SQLite
`session_metrics` rows filtered by `[activeBoundaryAt, interval.end)` (and
stored `directory` when filtered) for partial, unverifiable, or absent-log
legacy partitions—while retaining 15-minute chart buckets in
`dashboardSessions`. Baseline metadata is never treated as monetary usage.
`--json` emits a stable machine-readable object.

`usage-snapshot` remains a local-only compatibility command. Multi-machine
collection is owned by `serve` and `ccusage-gauge-app`; this avoids turning a
one-shot diagnostic into a second collector lifecycle.

`rate-limits` fetches local subscription rate-limit observations across Claude
Code, Codex, Gemini (`agy`), and Amazon Kiro (`kiro-cli`) through
`RateLimitUsageService::production(paths)` without requiring a running `serve`
process, printing a concise human-readable summary or (`--json`) the exact
`RateLimitsResponse` JSON object. `client [--port <port>] [--json] dashboard
rate-limits` queries `GET /api/rate-limits` from a running loopback server.
Neither command prints, persists, or returns credentials or raw upstream output.

`dashboard` launches `ai-usage-gauge-app --dashboard-only` to open one tray-free
native GPUI translucent Bento dashboard window backed by an in-process
`MachineCollector` and `MachineDashboardRouter` without binding a TCP/loopback
HTTP port (always opening the window regardless of `dashboardAutostart`).
Executable resolution preserves the documented override precedence:

1. If `AI_USAGE_GAUGE_DESKTOP_EXECUTABLE` (or legacy
   `CCUSAGE_GAUGE_DESKTOP_EXECUTABLE`) is set in the environment (including
   empty), `ai-usage-gauge dashboard` validates that exact path as an executable
   file and launches it. It never falls back to sibling lookup when the explicit
   override is missing or not executable, exiting `1` with the sanitized
   diagnostic (`GPUI dashboard executable missing. Run mise run desktop:build,
   or set AI_USAGE_GAUGE_DESKTOP_EXECUTABLE.`).
2. When unset, `ai-usage-gauge dashboard` resolves the sibling
   `ai-usage-gauge-app` executable beside the canonicalized `ai-usage-gauge`
   binary, failing with the same exit-`1` diagnostic if missing or non-executable.

`ai-usage-gauge dashboard` runs in the foreground, waits for the launched
`--dashboard-only` GPUI process, and exits `0` once all GPUI windows close (or
terminates the child and exits cleanly on `SIGINT`/`SIGTERM`).

### Desktop Binary Modes (`ai-usage-gauge-app`)

```text
ai-usage-gauge-app                                # Resident zero-GPU menu-bar daemon
ai-usage-gauge-app --dashboard-only               # Standalone tray-free GPUI Dashboard window
ai-usage-gauge-app --ui dashboard [--control-port <port>]
ai-usage-gauge-app --ui settings  [--control-port <port>]
```

- Without UI flags, `ai-usage-gauge-app` acquires `<state_dir>/state.lock` to
  enforce single-resident ownership per state directory (exiting cleanly if a
  live resident already owns `<state_dir>`), runs in zero-GPU resident menu-bar
  mode (AppKit `ActivationPolicy::Accessory` + `tray-icon` + `muda` +
  `tiny-skia`), hosts an authenticated ephemeral loopback control server
  (`127.0.0.1:0`), publishes mode-`0600` `<state_dir>/control.json`, and on
  shutdown revokes resident mutation authority before removing `control.json`
  under `state.lock` so offline fallback can never race a draining resident.
- `--ui dashboard` and `--ui settings` spawn a dedicated GPUI child window:
  - When `--control-port <port>` is passed (tray-spawned child), the child reads
    the per-session bearer token from `stdin` and connects to the resident
    control server.
  - When `--control-port` is omitted (direct invocation), the process probes
    `<state_dir>/control.json` and attaches to the live resident's authoritative
    writer if one is running (so every Settings toggle persists and live-syncs
    the tray without stale overwrites). When no resident is running, direct
    `--ui settings` performs locked `<state_dir>/state.lock` read-modify-write
    saves (re-checking for a newly started resident under lock) and direct
    `--ui dashboard` runs standalone in-process.
  - Closing all GPUI windows exits the child process cleanly so macOS reclaims
    100% of Metal/GPU/VRAM.
- Unrecognized arguments print an error to `stderr` and exit `2`.

`serve` is a foreground host for the loopback HTTP dashboard service. It binds
only to `127.0.0.1`. `--port` must be in `1...65535`; `--assets` must name a
readable compiled frontend directory and is intended for development and
verification. SIGINT or SIGTERM stops the service cleanly.

The emulation does not relax this listener contract. Docker Compose under
Colima runs an emulation-only collector whose API is not published; smoke calls
execute with `docker compose exec` inside that container against
`http://127.0.0.1:18081`. Its SSH private key arrives by a pipe into container
tmpfs and never through a host file, Compose file-backed secret, bind mount, or
named volume. No proxy, relay, wildcard bind, origin-policy exception, Swarm
deployment, or credential-storage fallback is permitted.

At startup, `serve` loads the machine registry, synthesizes `local`, starts one
background snapshot poller per enabled machine, and exposes machine-aware query,
registry, and health endpoints. Local collection uses the native Rust
incremental JSONL scanner and pricing engine; SSH collection invokes the remote
`ccusage` binary through a direct endpoint or the remote-machine design's
validated direct/jump/command adapter. An operator-opened local forward is a
direct endpoint. `serve` does not create a provider-specific tunnel, deploy
remote software, push data, or persist anything remotely.

Only an absent registry file selects an empty SSH registry. Unsafe directory or
file ownership/type/permissions, malformed JSON, invalid descriptors, or an
unusable persistence path fail startup before the listener or pollers start;
there is no entry quarantine or synthetic-local fallback for a present invalid
file. Recovery is to stop the service, repair or intentionally remove the file,
and restart.
The persisted document is the closed version-3
`schemaVersion`/`localSessionSources`/`machines` envelope from the
session-source design. Exact valid version-1 and version-2 documents are
atomically migrated before listener or poller startup; migration failure keeps
the original bytes and fails startup. Missing or unsupported versions and
duplicate or unknown fields fail closed; API defaults are normalized before
the canonical version-3 document is written.

One serialized registry owner validates and stages the complete candidate,
synchronizes an atomic mode-`0600` save, reconciles the affected poller
generation and snapshot/status state, then publishes the advanced revision
before responding. A reconciliation failure compensates disk and runtime back
to the prior revision; failed compensation latches
`registry_reconciliation_required` until controlled restart recovery. Invalid
descriptors, attempts to mutate `local`, unsafe machine ids or SSH options, and
inline secret material leave both persisted and running state unchanged.
Registry mutations, `GET /api/refresh`, and `DELETE /api/cache` require the
remote-machine design's loopback/same-origin gate and
`X-CCUsage-Gauge-Mutation: 1`; rejected requests perform no work.

### Remote-machine observability actions

The existing `client` command group adds:

```text
ccusage-gauge client machines test-connection <id> [--api-port <port>] [--json]
ccusage-gauge client machines refresh <id> [--api-port <port>] [--json]
```

Both commands call the guarded additive routes defined in
`design-docs/specs/design-remote-machine-collection.md` and set
`X-CCUsage-Gauge-Mutation: 1`. Test connection reports `reachable` or `failed`
plus the sanitized diagnostic and safe remediation. Refresh reloads the
registry, recollects the selected enabled machine immediately, and reports
refreshed/failed ids. Neither command accepts raw SSH arguments or a command to
execute. A decoded action result with `status: "failed"` is written to stderr
and exits `4`; successful `reachable` or `ok` results are written to stdout and
exit `0`. `--json` preserves the exact action response on the corresponding
stream.

`config-check`, `usage-snapshot`, `serve`, and client runtime failures use the
persistent bootstrap logger defined in `design-docs/specs/architecture.md`.
Runtime commands activate it before configuration parsing; help and version do
not activate it and remain side-effect free. The active file is still created
lazily on the first record. CLI stderr and JSON error behavior remain
authoritative for the caller even when persistent logging is unavailable.

## Exit and Error Behavior

- `0`: requested operation completed successfully.
- `2`: invalid command, option, or user-supplied value.
- `3`: a `client` command could not reach the dashboard API.
- `4`: a `client` command received an actionable non-5xx rejection or a
  completed machine action with `status: "failed"`.
- `5`: a `client` command received an API 5xx or unavailable snapshot/range.
- `1`: configuration, state, `ccusage`, asset, bind, decoding, or other runtime
  failure.

Human-readable errors go to standard error and identify the failed boundary
without printing raw usage output or environment contents. JSON output includes a
machine-readable error code when JSON mode was requested. A relative or
malformed `ccusagePath` fails configuration validation without modifying the
configuration file.
`design-docs/specs/client-commands.md` remains authoritative for the complete
client-command error-stream and exit-status mapping.

The CLI reuses `ccusage-core` configuration, persistence, validation,
aggregation, and HTTP behavior. It must not become a second implementation of
product rules.
