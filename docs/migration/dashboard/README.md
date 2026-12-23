# Dashboard capture comparison

[Rust v0.9.2 dashboard](https://github.com/tacogips/ai-usage-gauge/blob/v0.9.2/design-docs/screenshots/dashboard.png) and [historical Codex selection](https://github.com/tacogips/ai-usage-gauge/blob/v0.9.2/design-docs/screenshots/remote-machine-validation/09-filter-agent-codex.png) are archived references with different data. No fresh Rust session was recorded.

The two columns below show the Odin resident scene before and after the layout change. Each run begins in Week, then sends pointer down and up to Today and Month. The fixture supplies six synthetic rows. The new version also accepts a daily budget. Each PNG retains the alpha channel from Gekko. The desktop blur and macOS window chrome are outside the captured layer.

| Action | Odin at 56d7b9b | Odin with panels |
|---|---|---|
| Open Week | ![Week before](before-week.png) | ![Week](week.png) |
| Click Today | ![Today before](before-today.png) | ![Today](today.png) |
| Click Month | ![Month before](before-month.png) | ![Month](month.png) |
| Click Codex after Month | | ![Codex](codex.png) |

## Translucency

AppKit draws the standard title bar and its close, minimize and zoom
buttons. Gekko places the blurred view and Metal content below the title
bar. The macOS status item uses NSStatusBar and NSMenu. These controls
are outside the captured layer.

The dashboard clear has 44% opacity. The panel fill has 48% opacity,
so about 29% of the backing remains visible through the combined layers.
Cards transmit about 20% and the chart field transmits about 17%.
Text, controls and data bars retain full opacity. The macOS Reduce
Transparency setting keeps the entire window opaque.

## Grouping

Click the grouping control to cycle through agents, models and machines. Switching dimensions retains the date range and clears the previous selection. The click routing test runs separately from these captures.

| Select model-y | Select studio |
|---|---|
| ![Model](model.png) | ![Machine](machine.png) |

## Subscription snapshot

Replacing the source resets the range to Week. Four synthetic providers exercise remaining weekly and five-hour values and missing windows. This capture does not exercise network retrieval. [Retina resolution](subscriptions-2x.png)

![Subscription cards](subscriptions.png)

## Settings

The two drafts use production panel decorations and labels. These are fixed states. The pointer transition is tested separately in settings_pointer_shares_keyboard_draft.

| Budget focus | Weekly cycle focus |
|---|---|
| ![Settings](settings.png) | ![Weekly](settings-weekly.png) |

## Reproduce on macOS

Run from the checkout with Raven configured and initialized.

```sh
set -eu
root=$(python3 -B scripts/odin_paths.py)
run=$(mktemp -d "$root/run.XXXXXXXX")
export TMPDIR="$run" TMP="$run" TEMP="$run"
trap 'rm -rf "$run"' EXIT
out=$(mktemp -d .raven/dashboard.XXXXXXXX)
for target in dashboard_paint.visual_interactions resident_app.settings_visual; do
  mise exec -- odin test "odin/${target%%.*}" -vet -collection:gekko=vendor/gekko \
    -custom-attribute:raven_checked,raven_wrap "-define:ODIN_TEST_NAMES=$target" \
    "-define:VISUAL_PATH=$out" "-out:$out/$target"
done
echo "$out"
```

Remaining differences include simultaneous filtering across dimensions, twelve-hour and yesterday ranges, verified session totals, reset dates, rearranging cards and the settings layout. Week and Month currently mean rolling seven and thirty UTC days.

## Five providers at the default window size

The [offline view](offline.png) shows neutral rings with no budget or quota
data. Compare the [populated view](five.png) with [the result of dragging
Subscription Usage above Overview](five-moved.png). These 2x Metal captures
use synthetic data. They exclude AppKit window chrome and desktop compositing.

Run `mise run verify:dashboard-panels` to measure the six rings and replay
panel operations. The short-window regression presses Overview at (450, 96),
drags to (450, 370), scrolls down 300 points and releases at the same screen
point. The drop must move Overview below Subscription Usage. The test scrolls
back and counts all five provider percentages inside the rings.
