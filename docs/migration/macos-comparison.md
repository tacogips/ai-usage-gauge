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
