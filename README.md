# ai-usage-gauge

**[Product Site](https://tacogips.github.io/ai-usage-gauge/)** · **[Support](https://tacogips.github.io/ai-usage-gauge/support/)** · **[Privacy Policy](https://tacogips.github.io/ai-usage-gauge/privacy/)** · **[Releases](https://github.com/tacogips/ai-usage-gauge/releases)**

**ai-usage-gauge shows how much of your Claude Code, Codex (ChatGPT), Gemini
(Antigravity CLI), Meta Muse, and Amazon Kiro subscription limits you have used — the 5-hour and weekly windows as used and
remaining percentages with reset countdowns, plus extra-usage and Kiro monthly credits — together
with token counts and API-equivalent cost history.** It runs as a zero-GPU macOS menu-bar
app, a native translucent Bento GPUI dashboard (or optional browser dashboard), a CLI, and a local HTTP API.

### Quick Install (Homebrew)

```bash
# macOS menu-bar app + native GPUI dashboard + CLI (signed & notarized)
brew install --cask tacogips/tap/ai-usage-gauge

# Upgrade
brew upgrade --cask tacogips/tap/ai-usage-gauge
```

## What it shows

ai-usage-gauge displays two different kinds of information and keeps them apart:

| Information | Meaning | Source |
| --- | --- | --- |
| Subscription limit usage: window percentages and Kiro monthly credits, with reset times | How much of your plan's allowance is left right now | Provider usage endpoints for Claude Code and Codex, the local Antigravity CLI status line for Gemini, local `muse usage --json` for Meta Muse, and local `kiro-cli` for Kiro monthly credits |
| Extended usage ("credit") | Claude extra-usage spend against its monthly limit; Codex credit balance | Same usage endpoints |
| Token counts and API-equivalent cost | What you have consumed, priced at API rates | Native Rust scanner over local Claude Code JSONL logs, Codex JSONL logs, and Antigravity CLI transcripts (no local `ccusage` CLI required); remote machines over SSH |

Subscription percentages are **not** estimated from token cost; they are the
values the providers report for your account.

Where it appears:

- **macOS menu bar**: Claude, ChatGPT/Codex, Gemini, Muse, and Kiro icons that fill from bottom to
  top as subscription usage rises, optional percentages, spend or budget
  progress, per-vendor colored remaining-% gauge bars with reset countdowns in
  the dropdown menu, and a `!` badge overlay with a mouse-over warning tooltip
  when a CLI command cannot be executed.
- **Native GPUI Dashboard** (or `ai-usage-gauge serve` in a browser): a
  translucent Bento UI with a foldable filter sidebar, draggable 1-col / 2-col
  Bento sections (Overview KPIs with DonutGauge, Subscription Usage across all 5
  providers, left-click draggable Stacked Bar Chart with vendor-family model
  colors, and independent Machines & Directories panels), plus Panel Settings
  and a dedicated native Settings window.
- **CLI and HTTP API**: `GET /api/rate-limits` returns the subscription windows
  and credits as JSON; other endpoints return token and cost metrics.

## FAQ

- **Does it show remaining subscription percentages?**
  Yes. Claude Code, Codex, and Gemini windows show used and remaining
  percentages with reset countdowns when the provider reports them.
- **Does it support Codex / ChatGPT plans?** Yes, alongside Claude Code
  subscriptions. Codex credits and Claude extra usage are shown as "credit".
- **Does it support Kiro?** Yes. Kiro monthly covered plan credits and their reset date are reported by `kiro-cli`; Kiro token and cost history is not scanned.
- **Is the remaining percentage derived from ccusage cost?** No. Cost and tokens
  come from local usage logs. Limits come from the providers.
- **Which platforms?** The menu-bar app is macOS (Apple silicon and Intel). The
  CLI and dashboard server also run on Linux.
- **How do I install it?** `brew install --cask tacogips/tap/ai-usage-gauge`
  (see [Install with Homebrew](#install-with-homebrew)).
- **Does it send my credentials anywhere?** Only to the provider's own usage
  endpoint. Tokens are never logged, stored, or returned; see
  [Subscription usage and display controls](#subscription-usage-and-display-controls).

## Overview

ai-usage-gauge is a pure Rust and GPUI application that scans local Claude Code,
Codex, and Antigravity CLI usage logs directly without requiring a local `ccusage`
installation. Remote SSH machines can still collect usage via a remote `ccusage`
binary. When only the menu bar is running, the resident daemon uses pure AppKit
without initializing GPUI or Metal (zero GPU/VRAM usage); the translucent Bento
Dashboard and Settings windows launch in on-demand GPUI child processes and exit
cleanly when closed.

By default, the status item shows a budget-progress pie and cost for the selected
aggregation period. You can instead show the spending amount and Claude Code,
Codex, Gemini, or Kiro usage icons that fill from bottom to top as subscription usage rises.
Percentages beside the icons are optional; see
[Subscription usage and display controls](#subscription-usage-and-display-controls).
Its menu supports budget editing, hourly/daily/weekly/
monthly/custom-hour aggregation periods, Launch at Login, dashboard open/close,
refresh, and quit. Collection or configuration errors change the
status icon to a warning and expose diagnostics plus retry in an Error Details
submenu.

## Screenshots

### Menu bar

The compact status item shows current spend and budget usage at a glance.

<p align="center">
  <img src="design-docs/screenshots/menu-bar-status.png" alt="ai-usage-gauge menu-bar status showing spend and budget usage" width="384">
</p>

The expanded menu provides budget, aggregation-period, refresh-interval, settings,
and dashboard controls.

<p align="center">
  <img src="design-docs/screenshots/menu-bar-menu.png" alt="ai-usage-gauge expanded menu" width="320">
</p>

### Dashboard

![ai-usage-gauge translucent Bento GPUI dashboard](design-docs/screenshots/dashboard.png)

## Install with Homebrew

Install the AI Usage Gauge Cask:

```bash
brew install --cask tacogips/tap/ai-usage-gauge
```

The Cask installs the macOS menu-bar app (`AIUsageGauge.app`) and the `ai-usage-gauge`
command-line tool. Open **AI Usage Gauge** from Applications after installation, or run
`ai-usage-gauge dashboard` to open the native dashboard. Use
`ai-usage-gauge serve` for the optional browser dashboard.

To update the app:

```bash
brew upgrade --cask tacogips/tap/ai-usage-gauge
```

Quit and reopen **AI Usage Gauge** after upgrading so it uses the installed version.

The SolidJS dashboard provides:

- exact per-agent and per-model rows aggregated natively from local Claude Code
  and Codex JSONL logs plus Antigravity CLI transcripts (and remote SSH machines
  when configured);
- a **Subscription usage** panel above the cost cards, with chart selection
  controls at the upper right and percentages always visible;
- one compact line per provider, showing only enabled windows and their reset
  countdowns; disabling Codex 5h, for example, hides it from both chart and text;
- optional **Claude Code credit**, **Codex credit**, and **Kiro credit** charts
  for extended usage and monthly credits (Claude extra usage spend, Codex credit
  balance, and Kiro monthly covered plan credits);
- independent subscription refresh (Codex, Gemini, and Kiro every 60 seconds,
  Claude Code every 5 minutes) and countdown updates every 30 seconds;
- compact chevron controls for collapsing sections and individual metric cards,
  with section choices remembered locally;
- left-side model and agent filters;
- top-right Last 12 hours, Today, Yesterday, This week, This month, and Custom date controls;
- cost-over-time graph with a rolling 12-hour Hourly default, 15-minute,
  6-hour, and Daily aggregation, and hover details for each bar;
- horizontal touch swipes, trackpad scrolling, and mouse dragging with momentum,
  without a visible graph scrollbar;
- selected-period cost/token totals and detailed agent/model rows;
- budget and aggregation-period summaries from the same AppCore snapshot;
- automatic cost-data refresh using the menu bar's effective refresh interval;
- an All machines aggregate, per-machine filtering and row attribution, SSH
  machine registration, enable/disable/remove controls, and sanitized collection
  health without exposing command, connection, or credential details.

Automatic refreshes retain the current dashboard while data loads in the
background, then replace it with the completed response without flashing the
full-page loading state. A compact `Updating…` indicator remains visible while
the background request is active.

Changing the selected data range intentionally clears the previous graph and
uses the initial loading state until the new range's metrics and graph rows are
both ready. This prevents values from the previous range appearing under the
new range label.

Changing between 15 min, Hourly, 6 hour, and Daily uses the same blocking
transition, so bars from the previous granularity are never displayed under the
new label.

The 15-minute graph reads timestamped response usage from local Claude Code and
Codex JSONL logs. Claude streaming snapshots are deduplicated by session,
request, and message ID; Codex token events are deduplicated by session and
cumulative token watermark while retaining the active turn model. Each
agent/model/day is reconciled to the authoritative
ccusage detailed daily cost using weighted input, output, cache-read,
and cache-creation usage, so its 15-minute buckets preserve the reported daily
total. The timestamp and token counts are taken from the raw event; the
sub-daily cost is a reconciled allocation rather than an amount reported
directly by the agent. Hourly and 6-hour graphs aggregate those same cached
buckets. This enables granular Fable and Opus graphs when their local response
events are present, even when the unified `ccusage session` report omits
Claude, and avoids assigning an entire Codex session total to its last activity.

Models for which neither raw timestamped events nor session rows exist remain
visible in the Models filter but are disabled and struck through for the
affected granularity. Hover a disabled model for the source-data explanation,
or select Daily to view its aggregate usage. The dashboard does not invent a
timestamp when only a daily total is available.

Concurrent dashboard API requests share one in-flight AppCore snapshot. This
avoids launching duplicate `ccusage` process groups for metrics, graph, and
budget requests during initial load and automatic refresh.

The HTTP server prewarms its snapshot at startup. Range changes reuse the last
completed snapshot immediately, while automatic and manual refreshes explicitly
replace it through `/api/refresh` before the visible resources are refetched.

Only the active period's metric and graph rows are requested by the frontend.
The Models menu omits models with no data in that period. If period data exists
but the selected graph granularity has no usable timestamped source, the model
remains visible but is disabled and struck through.

## Native dashboard (GPUI)

The desktop binary (`ai-usage-gauge-app`) is a pure Rust + GPUI application with
a zero-GPU resident menu-bar architecture:

- **Resident menu-bar mode (default)**: runs AppKit (`NSApplicationActivationPolicy::Accessory`)
  + `tray-icon` + `muda` + `dispatch2` without initializing GPUI or Metal, exposing
  an authenticated ephemeral loopback control server (`127.0.0.1:0`).
- **On-demand GPUI windows (`--ui dashboard`, `--ui settings`, `--dashboard-only`)**:
  spawn as dedicated child processes with translucent blurred Bento windows
  (`WindowBackgroundAppearance::Blurred`) consuming reusable `emaki-gpui` Bento
  and chart primitives, and exit cleanly when closed so 100% of GPU/VRAM is
  reclaimed.

```bash
mise run desktop:run
```

After `mise run desktop:build`, use `cargo run -p ai-usage-cli -- dashboard` (or
`ai-usage-gauge dashboard`). The CLI resolves the sibling `ai-usage-gauge-app`
executable, or uses `AI_USAGE_GAUGE_DESKTOP_EXECUTABLE=/absolute/path/to/ai-usage-gauge-app`
when set, and launches it with `--ui dashboard`.
Closing the dashboard window exits the GPUI child process while leaving the
zero-GPU menu-bar daemon running. **Open dashboard** focuses an existing window
or spawns a new one on demand. `dashboardAutostart` opens the native window at
menu-bar startup; set it to `false` to open the dashboard only on demand.

The desktop build requires Rust and Xcode Command Line Tools on macOS (no
WebView or Bun frontend build is needed for `AIUsageGauge.app`). Both the macOS
app bundle and Formula release archives include `ai-usage-gauge` and
`ai-usage-gauge-app`. The Cask installs the signed and notarized
`AIUsageGauge.app` bundle and CLI.

## Optional dashboard server (macOS and Linux)

The `ai-usage-gauge` CLI runs the dashboard on both macOS and Linux. Only the
menu-bar application is macOS-specific.

Start the loopback server with:

```bash
ai-usage-gauge serve
```

It binds to `127.0.0.1` and uses the configured `dashboardPort`, which defaults
to `18081`. Override the port or use a development frontend build with:

```bash
ai-usage-gauge serve --port 19090 --assets frontend/dist
```

The installed Linux layout places the executable at `bin/ai-usage-gauge` and
the dashboard files under `share/ai-usage-gauge/web`.

## Installation with Nix (nix-darwin)

AI Usage Gauge can be installed declaratively through nix-darwin's Homebrew
integration. Homebrew must already be installed, either separately or through
a Nix Homebrew integration such as `nix-homebrew`.

Add the tap and the AI Usage Gauge Cask to a nix-darwin module:

```nix
{ ... }:
{
  homebrew = {
    enable = true;
    taps = [ "tacogips/tap" ];
    casks = [ "tacogips/tap/ai-usage-gauge" ];
  };
}
```

Apply the configuration using the configuration name defined by your flake:

```bash
darwin-rebuild switch --flake .#<configuration>
```

If the local Homebrew policy requires explicit trust for third-party taps,
trust the tap once before rebuilding:

```bash
brew trust --tap tacogips/tap
```

The repository's own `flake.nix` provides the development shell described
below; it is not the application installation package.

## Development

```bash
mise install
mise run build
mise run test
mise run lint
mise run app:build
mise run app:run
cargo run -p ai-usage-cli -- --help
```

`mise run app:build` creates an ad-hoc signed `target/AIUsageGauge.app` bundle with
`Resources/AppIcon.icns`, `Contents/MacOS/ai-usage-gauge-app`, `Contents/MacOS/ai-usage-gauge`,
and `Contents/Resources/Web`. `mise run app:run` builds and launches that menu-bar app.
Because it is an `LSUIElement` utility, it uses the icon in Finder and launch
surfaces but intentionally does not remain in the Dock.

The Cargo workspace contains:

- Core library crate: `crates/ai-usage-core` (`ai-usage-core`)
- CLI binary crate: `crates/ai-usage-cli` (executable: `ai-usage-gauge`)
- Desktop / menu-bar GPUI crate: `crates/ai-usage-app` (executable: `ai-usage-gauge-app`)
- Optional browser dashboard assets: `frontend/` (SolidJS + TypeScript, built with Bun for `ai-usage-gauge serve`)

## Configuration and state

Static configuration is created once at
`~/.config/ai-usage-gauge/config.json`. It is safe to manage this file
read-only with Nix after creation. The application does not rewrite an existing
configuration file, including one managed by Nix.

The generated defaults are:

```json
{
  "ccusagePath": null,
  "defaultResetTerm": "daily",
  "dashboardPort": 18081,
  "dashboardAutostart": true,
  "pollIntervalSeconds": 20,
  "cacheRetentionDays": 365,
  "remoteRetryCount": 3,
  "remoteRetryDelaySeconds": 2,
  "remoteTimeoutSeconds": 15,
  "chartColors": {
    "light": { "machines": {}, "models": {} },
    "dark": { "machines": {}, "models": {} }
  }
}
```

| Field | Type and default | Behavior and validation |
| --- | --- | --- |
| `ccusagePath` | string or `null`; default `null` | Retained for backward compatibility (and optional remote/legacy tooling). Local usage is scanned natively from Claude Code, Codex, and Antigravity logs without invoking a local `ccusage` binary. An explicit value, when set, must be an absolute executable path. |
| `defaultResetTerm` | string; default `"daily"` | Initial aggregation period when mutable state has no selection. Supported values are `"hourly"`, `"daily"`, `"weekly"`, and `"monthly"`. |
| `dashboardPort` | integer; default `18081` | Loopback port in the range `1` through `65535` for the optional `serve` command. The native window does not use it. |
| `dashboardAutostart` | boolean; default `true` | Opens the native GPUI dashboard when the menu-bar application starts. |
| `pollIntervalSeconds` | integer; default `20` | Usage refresh interval in seconds. It must be positive. |
| `cacheRetentionDays` | integer; default `365` | Retains the aggregate cache for this many days from its creation time. It must be positive. Expired cache data is purged during regular snapshot refreshes and rebuilt once. |
| `remoteRetryCount` | integer; default `3` | Number of retries after a failed remote SSH command, from `0` through `10`. The default permits four total attempts. |
| `remoteRetryDelaySeconds` | integer; default `2` | Fixed delay before each remote SSH retry, from `0` through `600` seconds. Cancellation interrupts the delay immediately. |
| `remoteTimeoutSeconds` | integer; default `15` | Timeout for each remote SSH command attempt, from `1` through `600` seconds. Local collection retains its existing timeout behavior. |
| `chartColors` | object; default empty `light` and `dark` schemes | Optional fixed graph colors for each appearance, keyed by exact machine ID or model name. Values must use `#RRGGBB`. Identities without an override, including newly introduced models, receive a deterministic scheme-specific fallback color that stays stable across metric, range, and filter changes. |

Configuration is loaded when the application starts. After changing any field,
quit and relaunch `ai-usage-gauge`; the menu's **Refresh** action refreshes usage
data but does not reload configuration. For example, to use port `19090`, set
`"dashboardPort": 19090`, restart `ai-usage-gauge serve`, and visit
`http://127.0.0.1:19090/`. This setting does not affect the native window.

For example, fixed custom graph colors can be configured as follows:

```json
"chartColors": {
  "light": {
    "machines": { "local": "#596D7A", "build-host": "#468A86" },
    "models": { "claude-opus-4-8": "#7B5EB5", "gpt-5.6-sol": "#3F75B5" }
  },
  "dark": {
    "machines": { "local": "#8FA6B5", "build-host": "#70C7C1" },
    "models": { "claude-opus-4-8": "#A98AE8", "gpt-5.6-sol": "#70A7E8" }
  }
}
```

Use the sun/moon icon below the dashboard refresh button to switch schemes. The
browser remembers the selection. Legacy flat `machines` and `models` maps are
accepted and applied to both schemes.

Historical daily and timestamped event aggregates are cached at
`~/.cache/ai-usage-gauge/aggregates-<machine-id>.sqlite3`. The first multi-machine
startup atomically migrates a valid legacy `aggregates.sqlite3` to
`aggregates-local.sqlite3` when no destination exists. After the initial cache build,
refreshes run the block, daily, and session queries concurrently while limiting
daily/session and raw Claude event reads to uncached and current dates. Set
`AI_USAGE_GAUGE_CACHE_HOME` to override the `.cache` root.

The cache uses the system SQLite library. Metadata, daily aggregates, and
session aggregates are stored in normalized tables and updated transactionally.

Validate the production configuration with:

```bash
ai-usage-gauge config-check
```

During source development, the equivalent command is:

```bash
cargo run -p ai-usage-cli -- config-check
```

Mutable budget/aggregation-period state is stored separately at
`~/.local/ai-usage-gauge/state.json` with user-only permissions. Menu actions do
not rewrite the static configuration. The **Refresh interval** submenu can set
a persistent positive whole-number override in seconds or return to the
`pollIntervalSeconds` configuration default. The dashboard automatically uses
the same effective interval for cost data and adopts menu-bar interval changes
after its next refresh. Subscription limits use a separate refresh cycle, so
cost-history loading does not delay their updates.

## Subscription usage and display controls

The dashboard shows Claude Code, Codex, Gemini, and Kiro subscription usage for the local
machine's accounts. Enabled 5-hour and weekly windows show the percentage used
and a compact reset countdown, such as `reset in 3d` or `reset in 2h`. Exact
reset dates and times are omitted to keep the panel small. Dashboard pies show
the used share; menu-bar provider icons fill from bottom to top. Subscription
limits do not include remote machines.

Extended usage ("credit") is reported alongside the windows:

- Claude Code reads `extra_usage` from the same usage response. When extra usage
  is enabled, the credit chart shows the monthly spend against its limit, for
  example `$12.34 / $50 used (25%)`; otherwise it reads `not enabled`.
- Codex reads `credits` from the usage response (or the session fallback) and
  shows the remaining balance, for example `62,500 credits left`. Codex reports
  no credit limit, so its pie stays empty and only the text carries the value.

- Kiro shows covered plan credits used and the limit, percentage, and reset date,
  for example `0.25 / 1,928 credits (0%)`. Trial or bonus credits are used
  when covered credits are absent; add-on and overage lines are handled gracefully.

Data comes from the following sources:

- Claude Code requests `https://api.anthropic.com/api/oauth/usage`. On macOS,
  credentials are read from the Keychain item `Claude Code-credentials` via
  `/usr/bin/security`; otherwise, or if that read fails, they are read from
  `$CLAUDE_CONFIG_DIR/.credentials.json` (default `~/.claude/.credentials.json`).
- Codex requests `https://chatgpt.com/backend-api/wham/usage` using credentials
  from `$CODEX_HOME/auth.json` (default `~/.codex/auth.json`). If the request
  fails, the newest rate-limit event in `$CODEX_HOME/sessions/**/*.jsonl` can
  provide a stale fallback.
- Gemini reads the five-hour and weekly Gemini buckets from the
  [Antigravity CLI status line](https://antigravity.google/docs/cli/statusline).
  Install `agy` and sign in normally. The gauge starts a short-lived CLI
  session with a temporary status line command. It sends no model prompts.

- Kiro invokes local `kiro-cli chat --v2 --no-interactive "/usage"` in an
  isolated temporary directory with a bounded timeout, falling back to the
  older CLI syntax when needed. It sends no LLM prompts and does not read or
  store credentials from `~/.kiro` or `~/Library/Application Support/kiro-cli`.

Local Antigravity token history is collected from
`~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl`.
It appears under the `agy` agent in usage snapshots and dashboard filters.
Cost estimates use [Google's published Gemini API rates](https://ai.google.dev/gemini-api/docs/pricing)
for supported models. Models without a matching rate still contribute token
counts. Antigravity history collection currently uses local transcripts.

Credentials are read-only and held in memory only for a fetch attempt. Tokens
are never refreshed, logged, stored, or returned by the app. The
`GET /api/rate-limits` response contains derived usage numbers, statuses, plan
types, and timestamps, not credentials or account IDs. Requests are limited to
at most one attempt every 60 seconds for Codex, Gemini, and Kiro and every 5 minutes
for Claude Code, whose usage endpoint throttles frequent callers. The limits include
failures. When a provider answers HTTP 429, the next attempt is delayed
exponentially (one interval, then double, up to 30 minutes) and resets after a
success. The last successful observation per provider is saved to
`~/.local/ai-usage-gauge/rate-limits.json` (derived numbers only, mode `0600`),
so after a restart or while throttled the app shows that data as stale with its
"as of" time instead of an error. Updates are locked across processes. Kiro
credits expire at their reset boundary on startup, throttled reuse, and fallback. Opening
the dashboard triggers rate-limit requests; the menu bar requests them only when
a subscription usage icon or subscription percentage is selected.

The status `ok` indicates a successful observation; `stale` shows a previous
observation with its "as of" time; `unauthorized` indicates a login problem;
and `unavailable` means no usable observation is available. If a token is
expired or authorization fails, choose **Sign in again…** under the affected
provider in the macOS menu. Complete the CLI login in Terminal within ten minutes.
Gauge then retries the provider immediately. Claude Code uses the Claude.ai
subscription login. You can also sign in directly from your terminal and wait
for the next scheduled check.

In the dashboard's **Subscription usage** panel, use the upper-right buttons to
select budget, Claude Code 5h, Claude Code weekly, Claude Code credit, Codex 5h,
Codex weekly, Codex credit, Gemini 5h, Gemini weekly, and Kiro credit (`kiroCredit`).
The selection controls both the charts and the provider summary text and is
saved in dashboard state.

### External CLI command paths and missing-command warnings

By default, external CLI tools used for local subscription-limit collection
(`agy` for Gemini, `codex` for Codex, `muse` for Meta Muse, and `kiro-cli` for
Kiro) are resolved from `$PATH`.

- **Warning icons**: If any of these commands cannot be found or executed:
  - The corresponding **menu bar provider icon** overlays a `!` badge in the
    bottom-right corner (distinct from the diagonal slash used for ordinary
    unavailable state) and shows the failing command message in the menu bar
    mouse-over tooltip (usage details are omitted from the hover tooltip).
  - An amber warning triangle icon appears in the **Dashboard** top header, on
    the affected provider card in **Subscription Usage**, and next to that
    command in **Settings**. Hovering the icon shows which command or custom
    path failed.
- **Changing command paths**: Click any warning icon on the Dashboard, open
  **Panel Settings -> Command Paths...**, or scroll to the **Command paths**
  card in the **Settings** window to enter a custom executable path (supports
  `~` expansion) and save. Changes take effect immediately and trigger a
  rate-limit refresh.
- **Resetting to `$PATH` default**: Click **Default** next to any command (or
  save an empty path) to clear the override and revert to `$PATH` resolution.
  Overrides are persisted in `commandPaths` inside
  `~/.local/ai-usage-gauge/state.json` and omitted when all commands use their
  `$PATH` defaults.

Click the menu bar item and open **Usage icons** to show or hide individual
icons. Checked items are visible. **Settings > Menu bar display…** also lets
you edit usage icons and ratio text together, with changes saved immediately.

- **Usage icons** controls the budget and subscription icons. Keep at least one
  enabled. This selection is independent of the dashboard and is saved as
  `menuBarPieCharts` in `~/.local/ai-usage-gauge/state.json`.
- Under **Ratio text**, **Cost (USD)** shows the amount spent in the selected
  period, even without a configured budget. **Budget percentage** independently
  shows the budget usage percentage. Each subscription switch shows its usage
  percentage beside the provider icon.
- Subscription icons include Claude's burst, the ChatGPT knot for Codex, and a template Kiro icon. Kiro credit is available under both **Usage icons** and **Ratio text**. They fill
  from bottom to top as usage increases, with an outline at 0% and full fill at
  100%. Unavailable values show an outlined icon with a diagonal slash.

Groups appear in a fixed order. Ratio selections are saved as
`menuBarRatioLabels`; cost visibility is saved as `menuBarShowCost`. Existing
preferences, including `menuBarCostOnly`, retain their display when upgraded.
Hiding cost text also hides its warning marker, while the warning remains in
the tooltip, accessibility label, and selected budget pie.

Hovering over the menu-bar item shows a tooltip with the selected indicators
and, when subscription data has been fetched, one line for each active credit,
such as `Claude Code credit: $12.34 / $50 used (25%)` or
`Codex credit: 62,500 credits left`. Claude and Codex credits are not offered as menu-bar icons or ratio text.

To show today's spending amount with only the two weekly usage icons:

1. Choose **Aggregation period > Daily**.
2. Open **Settings > Menu bar display…**. Under **Usage icons**, enable **Claude Code weekly** and
   **Codex weekly**, then disable **Budget** and both **5h** items.
3. On the same page under **Ratio text**, enable **Cost (USD)** and disable
   **Budget percentage** and all subscription percentages.

The menu bar then shows the two provider icons filling with weekly usage,
followed by today's spending amount. To add a percentage immediately to an
icon's right, enable its weekly item under **Ratio text**.

The dashboard puts **Subscription usage** above the cost summaries. It always
shows chart percentages and has no per-chart **Ratio** buttons. Each provider
has one compact line, for example:

```text
Claude Code  Weekly 61% used reset in 3d  5h 27% used reset in 2h  Credit $12.34 / $50 used (25%)
Codex        Weekly 34% used reset in 5d  Credit 62,500 credits left
```

Only enabled windows appear: turning off **Codex 5h** removes both its chart and
its 5-hour text while preserving the weekly display. Reset countdowns use days,
hours, or minutes rather than a full date/time. Subscription data refreshes
independently of cost-history loading; countdowns update every
30 seconds.

Use the compact chevron buttons to collapse dashboard sections and individual
cost/token cards. Section choices are remembered locally across reloads. The
spending graph supports native touch swipes, trackpad scrolling, and mouse
dragging with momentum, without a visible scrollbar.

For example, request the local API:

```bash
curl http://127.0.0.1:18081/api/rate-limits
```

An illustrative response with synthetic values is:

```json
{
  "generatedAt": "2026-10-31T12:00:00Z",
  "scope": "local",
  "providers": [
    {
      "provider": "claude", "status": "ok", "errorCode": null,
      "message": null, "planType": "max", "fetchedAt": "2026-10-31T12:00:00Z",
      "stale": false,
      "fiveHour": {"kind": "fiveHour", "windowSeconds": 18000, "usedPercent": 47, "remainingPercent": 53, "resetsAt": "2026-10-31T13:00:00Z"},
      "weekly": null, "otherWindows": [],
      "credits": {"unit": "usd", "enabled": true, "unlimited": false, "used": 12.34, "limit": 50, "balance": null, "usedPercent": 24.68}
    },
    {
      "provider": "codex", "status": "ok", "errorCode": null,
      "message": null, "planType": "pro", "fetchedAt": "2026-10-31T12:00:00Z",
      "stale": false, "fiveHour": null,
      "weekly": {"kind": "weekly", "windowSeconds": 604800, "usedPercent": 82, "remainingPercent": 18, "resetsAt": "2026-11-01T12:00:00Z"},
      "otherWindows": [],
      "credits": {"unit": "credits", "enabled": true, "unlimited": false, "used": null, "limit": null, "balance": 62500, "usedPercent": null}
    },
    {
      "provider": "kiro", "status": "ok", "errorCode": null,
      "message": null, "planType": "KIRO PRO+", "fetchedAt": "2026-10-31T12:00:00Z",
      "stale": false, "fiveHour": null, "weekly": null, "otherWindows": [],
      "credits": {"unit": "credits", "enabled": true, "unlimited": false, "used": 0.25, "limit": 1928, "balance": 1927.75, "usedPercent": 0.013, "resetsAt": "2026-11-01T00:00:00Z"}
    }
  ]
}
```

The CLI exposes the same subscription data with `ai-usage-gauge rate-limits`
(or `ai-usage-gauge rate-limits --json`) and through a running server with
`ai-usage-gauge client dashboard rate-limits`.

## Remote machines

`serve` always exposes the synthetic `local` machine and loads SSH descriptors
from the closed, version-3 `~/.config/ai-usage-gauge/machines.json` registry.
Registry creation and edits are available from the dashboard. SSH collection
executes the remote `ccusage` binary through an operator-provided forwarded port;
it does not deploy an agent, push data, or persist a cache remotely. Identity
files remain operator-managed references and are never copied into the registry.
Existing version-1 registries are validated and atomically migrated before
collection starts. Registry CRUD persists and reconciles the affected collector
generation as one serialized transaction; failed reconciliation restores the
prior disk/runtime revision or fails closed until controlled restart recovery.

Connections are provider-neutral: direct SSH is the default, a structured jump
host can be configured with independently enforced known-hosts verification, and
a command adapter invokes only a validated absolute executable using the fixed
`connect --host <host> --port <port>` protocol. Raw `ProxyCommand`, `ProxyJump`,
shell fragments, and host-key-disabling options are not accepted.

The registry directory must be owned by the current user with mode `0700`; an
existing registry must be a regular, single-link, current-user-owned mode-`0600`
file. Unsafe metadata, malformed JSON, or invalid descriptors fail startup before
the loopback listener binds. Machine connection tests and targeted refreshes
validate and reload the registry before acting, so a valid edit can be used
without restarting. Invalid edits leave the running registry and collectors
unchanged.

Startup and early runtime failures are written as sanitized JSONL records below
`~/.local/ai-usage-gauge/logs`. The active file rotates before exceeding 10 MiB,
rotated files are retained for 72 hours, and log directories/files require
current-user ownership with modes `0700`/`0600`. Logs never contain raw stderr,
command lines, request bodies, credentials, or private-key material.

Local emulation uses standalone Docker Compose under Colima only. It creates two
SSH machines, an unprivileged collector, and one key-generation service. Client
and host private keys live only in service-scoped tmpfs mounts and are transferred
through non-logging pipes; the collector HTTP port is not published.

```bash
mise run emulation:config
mise run smoke:remote-machines
mise run test:coverage
```

If Colima, Docker, Compose, host-gateway, or tmpfs support is unavailable, the
smoke script reports an explicit limitation and does not claim runtime or
credential-isolation verification. Docker Swarm, file-backed Compose secrets,
host SSH mounts, credential bind mounts, and named volumes are not supported
fallbacks.

## Session source directories

Every machine — the synthetic `local` machine and each SSH machine — carries
its own list of Codex home directories (`codexSessionDirs`) and Claude config
directories (`claudeConfigDirs`), plus two flags that control whether the
default locations are also read (`includeDefaultCodexDir` for `~/.codex` or
`CODEX_HOME`, `includeDefaultClaudeDir` for `~/.claude` or
`CLAUDE_CONFIG_DIR`). Usage from every configured directory of a machine is
collected and summed into that machine's row. All fields default to today's
behavior: empty lists with both defaults enabled.

Typical setups:

- **One machine, many agents.** A host runs several Codex instances in Docker
  with their session directories bound to host volumes. Add each bound path to
  the machine's `codexSessionDirs` and the machine row aggregates all of them
  together with the default directories.
- **One host, separate rows.** To track directories on the same host
  separately, register the host as multiple logical machines, give each one
  its own directory list, and disable the default directories on entries that
  must not read `~/.codex`/`~/.claude`.

Paths must be absolute or `~`-prefixed; for SSH machines they are resolved on
the remote host (`~` expands to the remote `$HOME`), and a directory that does
not exist yet simply contributes no usage. Directories can be edited from the
dashboard's machine admin panel, the CLI, or the HTTP API:

```bash
# CLI: replace the Codex directory list and stop reading ~/.codex.
ai-usage-gauge client machines update build-server \
  --codex-session-dir /srv/codex-a --codex-session-dir /srv/codex-b \
  --exclude-default-codex-dir

# API: the same change as a tri-state PATCH (omitted fields stay unchanged).
curl -X PATCH http://127.0.0.1:18081/api/machines/build-server \
  -H 'Content-Type: application/json' \
  -H 'X-AI-Usage-Gauge-Mutation: 1' \
  -d '{"codexSessionDirs":["/srv/codex-a","/srv/codex-b"],"includeDefaultCodexDir":false}'
```

Committed edits apply without restarting ai-usage-gauge: the collector rebuilds
the machine's source plan, discards caches produced under the previous
configuration, and recollects with the new directory set on the next cycle.
The dashboard intentionally returns to its loading state for that machine
while the recollection replaces values from the old configuration.

## Dashboard client commands

The `ai-usage-gauge client` command tree talks to a running dashboard server over
loopback for operators and scripts that want to inspect or add SSH machines and
read the same data the dashboard shows. The server remains the only owner of the
machine registry, collection state, historical expansion, and query semantics;
the client issues plain HTTP requests to it.

Every client subcommand accepts:

- `--port <port>`: loopback dashboard port. When omitted, the configured
  `dashboardPort` is used (default `18081`).
- `--json`: emit the server's JSON response verbatim, preserving `scope` and any
  additive fields for scripting. Without `--json`, a compact text summary is
  printed.

The host is fixed to `127.0.0.1`; the client never targets a remote host and
does not add a remote unauthenticated control plane.

### Machines

```bash
# List registered machines (local plus SSH descriptors).
ai-usage-gauge client machines list

# Show one machine.
ai-usage-gauge client machines show remote-box

# Register a new SSH machine.
ai-usage-gauge client machines add remote-box \
  --host box.example.internal --user ccusage \
  --display-name "Remote box" --ssh-port 22 \
  --identity-file ~/.ssh/id_ed25519 \
  --remote-ccusage-path /usr/local/bin/ccusage

# Use a structured SSH jump host.
ai-usage-gauge client machines add remote-via-jump \
  --host box.example.internal --user ccusage \
  --proxy-jump-host bastion.example.internal --proxy-jump-user ccusage \
  --proxy-jump-known-hosts-file ~/.ssh/known_hosts

# Register an SSH machine that reads only explicit session directories.
ai-usage-gauge client machines add docker-host \
  --host docker.example.internal --user ccusage \
  --codex-session-dir /srv/codex-a --codex-session-dir /srv/codex-b \
  --exclude-default-codex-dir

# Update session-source directories on an existing machine (see
# "Session source directories" above); applies without a restart.
ai-usage-gauge client machines update local \
  --claude-config-dir ~/work/claude --include-default-claude-dir

# Validate connectivity or collect one machine immediately.
ai-usage-gauge client machines test-connection remote-box
ai-usage-gauge client machines refresh remote-box
```

Machine creation and actions send the exact closed request shapes accepted by the server,
with `Content-Type: application/json` and the `X-AI-Usage-Gauge-Mutation: 1`
header. Read commands never send the mutation header. A connection test runs
only the fixed `--version` probe and does not modify collection state or cache.
A targeted refresh reports HTTP-200 `status: failed` as a CLI failure while
preserving its structured sanitized diagnostic.

SSH options that begin with a dash must use the `--ssh-option=<value>` form so
they are not mistaken for flags, for example `--ssh-option=-4` or, quoted so the
shell keeps the embedded space, `'--ssh-option=-o ConnectTimeout=10'`. The
option is repeatable.

### Dashboard reads

```bash
ai-usage-gauge client dashboard rate-limits
ai-usage-gauge client dashboard budget [--machine <id|all>]
ai-usage-gauge client dashboard recent [--machine <id|all>] [--limit <1...500>]
ai-usage-gauge client dashboard day --date YYYY-MM-DD [--machine <id|all>]
ai-usage-gauge client dashboard period [--range today|yesterday|week|month|custom]
  [--start YYYY-MM-DD --end YYYY-MM-DD] [--machine <id|all>]
ai-usage-gauge client dashboard metrics [--range all|recent12h|today|yesterday|week|month|custom]
  [--start YYYY-MM-DD --end YYYY-MM-DD] [--machine <id|all>]
ai-usage-gauge client dashboard cost-series [--range ...] [--granularity 15min|hourly|6hour|daily]
  [--start YYYY-MM-DD --end YYYY-MM-DD] [--machine <id|all>]
ai-usage-gauge client dashboard machine-status [--machine <id|all>]
ai-usage-gauge client dashboard load-status [--machine <id|all>]
```

The `--machine` value is `all` (the default aggregate), `local`, or a canonical
machine id. A `custom` range requires both `--start` and `--end`; every other
range rejects them. Dates use strict `YYYY-MM-DD`. Partial aggregate reads are
never silent: text output lists stale and unavailable machines from the response
`scope`. Current ranges exclude stale, error, never-collected, and disabled
machines before computing rows, totals, budgets, and summaries; retained stale
history remains available only to explicit historical queries. Cost-series
responses include per-machine latest-event markers and last-hour data-gap
metadata independently of row eligibility.

Exit statuses are stable for scripting: `0` success, `2` usage/validation error,
`3` dashboard unreachable, `4` API rejection (validation, conflict, not found),
`5` API 5xx or snapshot/range unavailable, and `1` other runtime failures. In
`--json` mode a server error body is written unchanged to standard error while
standard output stays empty.

### Connection metadata and security

Machine list and show return the existing `MachineDescriptor` contract: SSH host,
port, user, identity-file path, extra SSH options, and remote ccusage path. These
are operationally sensitive topology fields but are not secret key material. The
client never opens, copies, prints, or transmits the contents of an identity
file; it only reports the path already stored in the registry.

The dashboard API is unauthenticated loopback: any local process able to reach
the dashboard port can already retrieve this metadata. JSON output may contain
hostnames, usernames, and local identity-file paths, so review it before pasting
into public reports.

## E2E testing

Build an isolated app bundle with a deterministic `ccusage` fixture:

```bash
mise run e2e:build -- fixture
```

Build the partial-success scenario with the same local fixture and a registered
SSH machine at the reserved non-routable address `192.0.2.1`:

```bash
mise run e2e:build -- unreachable
```

The Computer Use scenarios and recorded evidence are under
`design-docs/e2e/`. E2E app bundles and runtime files stay below `target/e2e` and do
not touch the operator's production files.

## Homebrew Formula

Build local formula archives:

```bash
mise run build:homebrew -- darwin-arm64 darwin-x64
```

Render a formula after both platform archives exist:

```bash
mise run homebrew:formula -- "$(cat VERSION)"
```

Render directly into the default sibling tap checkout:

```bash
mise run homebrew:tap-formula -- "$(cat VERSION)"
```

Install from the tap after the formula is published:

```bash
brew tap tacogips/tap
brew install ai-usage-gauge
```

## Homebrew Cask

The Cask workflow builds signed, notarized, and stapled macOS app archives with
the project icon for Apple Silicon and Intel Macs. Assets are published to
[ai-usage-gauge releases](https://github.com/tacogips/ai-usage-gauge/releases);
the Formula and Cask definitions live in `tacogips/homebrew-tap`.
Apple signing credentials must stay local and must not be committed.

Check the build plan:

```bash
mise run build:homebrew-cask -- --dry-run darwin-arm64 darwin-x64
```

Build with local signing credentials:

```bash
kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- \
  mise run build:homebrew-cask -- darwin-arm64 darwin-x64
```

Render a Cask:

```bash
mise run homebrew:cask -- "$(cat VERSION)"
```

For a tagged release, build, upload, and render the tap Cask:

```bash
kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- \
  mise run release:homebrew-cask-local -- "v$(cat VERSION)"
```

See `packaging/homebrew/README.md` and `.agents/skills/` for release workflows.

## License

This project is available under the [MIT License](LICENSE).
