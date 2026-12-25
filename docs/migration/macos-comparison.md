# macOS comparison, 19 December 2026

Compare the installed 0.9.2 release with Odin candidate 341a4b6 and Gekko
722474a. Keep f306893 in scope for newer capabilities. The release's
[dashboard](https://github.com/tacogips/ai-usage-gauge/blob/v0.9.2/design-docs/screenshots/dashboard.png),
[menu](https://github.com/tacogips/ai-usage-gauge/blob/v0.9.2/design-docs/screenshots/menu-bar-menu.png)
and [status strip](https://github.com/tacogips/ai-usage-gauge/blob/v0.9.2/design-docs/screenshots/menu-bar-status.png)
are visual references. Check behavior against the tagged source when labels
differ. The installed resident remained running. The separate reference
dashboard launched, but accessibility inspection timed out. No direct
menu interaction or live subscription comparison is established by this run.

## Reproduction

Build the [native entry](../../odin/gauge_app/implementation.md) with the
pinned Gekko. Use an empty private state directory with mode 0700 and a
synthetic Claude JSONL file. Keep the user's profile untouched. Create
12 assistant records numbered 0 through 11 with distinct message and
request IDs, grouped three per session. At 2026-12-19 01:44 UTC the first
record was one minute old and successive records were 17 minutes older.
Each uses claude-opus-4, 10,000 + 500 times the zero-based index input
tokens and 1,000 output tokens. Set the budget to 10 and refresh to 60.

The unmodified entry launched, rejected a second launch on the same state
directory with exit 3, and rejected both direct UI targets with exit 2.
Two disposable builds requested dashboard open or OpenSettings once at
startup. They used the production renderer and worker. They bypassed menu
selection so repeat both actions through the menu before accepting them.

The seven-day dashboard showed 153,000 input and 12,000 output tokens.
Independent arithmetic at 15 and 75 dollars per million gives $3.195.
The two UTC buckets showed $1.7325 and $1.4625. This fixture crosses
midnight UTC on a single local day in Japan. Compare local-day and UTC
filters separately. The settings preview started with the budget focused.
Escape returned to the dashboard.

## Release checks still open

| Surface | Candidate behavior | Next acceptance check |
|---|---|---|
| Menu bar | The host maps menu actions, but the application sets a fixed menu mask. | Compare action order, independent provider visibility, progress bars, reset countdowns, missing limits and refresh with the real NSStatusItem. |
| Icons | The status strip and app icon have separate sources. The release ICNS equals the installed resource byte for byte. | Check the packaged icon, template identity, 1x and 2x rendering, light and dark appearance and independent ratio text toggles. |
| Settings | The resident drops pointer events while the panel is active. The keyboard list covers budget, refresh, cycle and sources. | Test mouse and keyboard editing, menu usage, icons, ratio text, aggregation, launch status, command paths, cancellation, settings persistence and reopen. |
| Dashboard | Two full-width charts dominate the window. The worker publishes day cells with model All and machine local. | Preserve model, session, timestamp and machine identity before adding filters. Check sidebar, range navigation, budget and subscription rings, responsive cards, light and dark compositing, and close during refresh. |

Apply Lean to arithmetic and transition properties, and Quint to action
ordering, stale results, close and reopen. Replay against Odin and exercise
native input and rendered output separately. A passing model cannot establish
pixel appearance, menu delivery, actual subscription data or launch at login.

## Signed developer build follow-up

The original Odin menu projection produced 61 entries with nine windows
selected. It passed template bitmaps of 39×18 and 78×36 to the host. The
fixture produced a rounded $2 title and $1.73 of $10 in the menu, consistent
with the dashboard's $1.7325 UTC day. This probe reads the input to AppKit.
It does not exercise native clicks.

The first signed LSUIElement app exited at Accessory during launch. Running
the identical executable outside its bundle or removing LSUIElement in a
disposable copy allowed launch. Gekko now checks the existing activation
policy before requesting a change. The signed fresh_accessory fixture failed
before the fix and passed afterward in debug and speed builds. The combined
developer app kept its original icon bytes, remained running with a synthetic
source and rejected a second launch against the same private state directory
with exit 3. The smoke test explicitly supplies --state-dir and --claude.
It does not cover launch from Finder.

The worker now retains the snapshot machine, agent and model for each UTC
day. A real scanner test distinguishes two models on one day. A separate
test erases the worker pool after publication and checks the bank's strings.
These are still daily aggregates. Individual session times, local-day
selection, filter controls and visual parity need their own checks.

## Settings pointer follow-up

Both explicit launch routes now open the requested page with a private
state directory and an explicit source. On the signed developer build,
clicking Budget cycle changed Daily to Weekly and moved the focus marker.
Clicking Back returned to the seven-day dashboard showing $3.195 and
165,000 tokens. No real account or saved user configuration was involved.

The resident uses the same bounds for labels, backgrounds and pointer
targets. It ignores disabled sources and cancels a press on leaving,
dragging out, resizing or switching pages. The app consumes clicks and
keys from one ordered mailbox. The compact controls cover the original
budget, refresh, cycle, source and action fields. Full preferences,
persistence, native close races and menu controls still need review.

Run `mise run verify:settings-gesture` to compare the native gesture
transition with Lean over 11 possible held targets, 6 pointer events and
11 possible hits. The checker also replays Quint traces against that
table. Geometry, OS delivery and focus are checked separately.

## Menu bar and integrated verification, 19 December 2026

The Rust v0.9.2 tray renderer expands each occupied cell of a 5 × 7 grid
into four opaque pixels. The Odin strip keeps the previous advance and
uses a generated 12 × 18 alpha mask with 16 × 16 coverage samples per
Retina pixel. The standard display image is reduced from the Retina strip.
Compare 32%, 12.5% and 100% on light and dark backgrounds. Regenerate with
`python3 -B odin/tray_model/tools/gen_ratio.py` and check with `--check`.

![Menu percentages before and after smoothing](percentage-comparison.png)

The left side shows the previous Odin renderer. The right side shows the
new coverage masks. Each background shows standard resolution above
Retina resolution, both enlarged to the same size using nearest-neighbor
sampling. These are rendered pixels before AppKit composition.

On revision 82ae085 the 75 tray tests passed. The separate integrated
`mise run --jobs 1 test` completed in 1,995 seconds on macOS. This included
the live Gauge window check, resident lifecycle, dashboard surface,
726 settings decisions, four directed scenarios and 6,000 random steps.
The earlier run during a console logout failed the live window check.
The successful run used an active local desktop.

The passing suite does not close the pending bundle interruption and
publication review or demonstrate end-to-end identity for every scanner
input. The comparison above covers generated menu pixels and synthetic
desktop data. It does not measure production usage or final packaging.

## Update, 25 December 2026 (`f4f6436`)

All four areas listed under *Release checks still open* above have been implemented and verified on macOS in the current Odin + Gekko build:

| Surface | Status at `f4f6436` |
|---|---|
| **Menu bar** | Replaced the static menu mask with a stay-open translucent popover (`NSVisualEffectView`), live concurrent rate-limit polling with atomic file replacement and instant change detection, per-window visibility toggles (Expanded menu / Menu bar icon / Value), compact numeric credit rows, and in-place Refresh. |
| **Icons** | Packaged `.app` bundle uses `AppIcon.icns`, 1×/2× Retina coverage-smoothed status strip rendering, default weekly icon display, and independent per-vendor disable cascading when a data source is turned off. |
| **Settings** | Full pointer + keyboard editing with iPhone-style toggle switches, `Budget & sources` + `Menu bar` tabs, Daily/Weekly/Monthly/Custom Hours rolling cycles, Clear cache, custom CLI paths, Kiro/Muse live-polling toggles, Launch at login, and persisted preferences. |
| **Dashboard** | Local-timezone bucketing (`Today` / `Yest` / `Week` / `Month`, `15m` / `1h` / `6h` / `Day`), 5 grouping dimensions (`Agents`, `Models`, `Machines`, `Directories`, `Efforts`) with multi-select filtering, deterministic vendor-scoped model colors (`chart-colors-v1.json`), directory display aliases (`directory-names-v1.json`), chart-header `‹ › »` range navigation, semi-transparent hover breakdown tooltips, collapsible/reorderable panels with persistence, and Lean 4 / Quint proofs (`FilterPrefs`, `DashboardView`, `FoldPlan`, `remote_status`). |

See [dashboard/README.md](dashboard/README.md) for the latest Metal captures and [rust-vs-odin-release-analysis.md](rust-vs-odin-release-analysis.md) for release size and runtime resource measurements.
