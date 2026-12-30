# Dashboard & Settings Capture Reference

Updated: 25 December 2026 (Odin `main` at `f4f6436`).

## Live macOS composited captures (frosted-glass translucency)

Captured directly from the running macOS window over the desktop wallpaper (`screencapture -R`) so the native `NSVisualEffectView` backdrop blur, window chrome, and semi-transparent hover breakdown popup are visible as rendered on macOS:

| Dashboard (Today · 15m · hover popup) | Settings (Budget & sources) | Settings (Menu bar) |
|---|---|---|
| ![Live translucent dashboard](live-dashboard.png) | ![Live translucent settings](live-settings.png) | ![Live translucent menu bar settings](live-settings-menu.png) |

## Offscreen Metal regression comparison

[Rust v0.9.2 dashboard](https://github.com/tacogips/ai-usage-gauge/blob/v0.9.2/design-docs/screenshots/dashboard.png) and [historical Codex selection](https://github.com/tacogips/ai-usage-gauge/blob/v0.9.2/design-docs/screenshots/remote-machine-validation/09-filter-agent-codex.png) are archived references with different data. No fresh Rust session was recorded.

The two columns below show the earlier Odin resident scene (`56d7b9b`) side by side with the latest Odin build (`f4f6436`). Each run begins in Week, then sends pointer down and up to Today and Month, followed by selecting Codex. The fixture supplies six synthetic rows plus a daily budget. Each PNG retains the alpha channel from Gekko. The desktop blur and macOS window chrome are outside the captured layer.

| Action | Odin at 56d7b9b | Odin latest (`f4f6436`) |
|---|---|---|
| Open Week | ![Week before](before-week.png) | ![Week](week.png) |
| Click Today | ![Today before](before-today.png) | ![Today](today.png) |
| Click Month | ![Month before](before-month.png) | ![Month](month.png) |
| Click Codex after Month | | ![Codex](codex.png) |

## Translucency & Theme

AppKit draws the standard title bar and its close, minimize and zoom buttons. Gekko places the blurred view and Metal content below the title bar. The macOS status bar item opens a stay-open translucent popover (`NSVisualEffectView`) so Refresh updates live without closing the menu. These native layers are outside the captured Metal surface.

The dashboard uses a pale-mint theme with recessed cards and bright mint CTA accents. The dashboard clear has 44% opacity and panel fills have 48% opacity (~29% backing transmission; cards ~20%, chart field ~17%). Text, controls, chart bars, and the semi-transparent hover breakdown popup (`72%` glass fill, offset `28 pt` from the bar) retain crisp legibility. The macOS Reduce Transparency setting keeps the entire window opaque.

## Grouping, Multi-Select & Colors

Use the `‹ … ›` arrows (or click the grouping control) to switch across all five dimensions: **Agents**, **Models**, **Machines**, **Directories**, and **Efforts**. Switching dimensions retains the date range and clears the previous selection.

- **Multi-select filtering**: Clicking individual filter chips toggles them in/out simultaneously; `All` resets the selection, and the left filter sidebar can be collapsed (`‹`).
- **Deterministic vendor-scoped colors**: Models, agents, directories, machines, and efforts derive stable colors from their vendor base hue so colors never shift when filters change. Custom per-model overrides are loaded from `chart-colors-v1.json`, and directory aliases from `directory-names-v1.json`.
- **View-range & granularity controls**: Supports `Today`, `Yest` (Yesterday), `Week`, and `Month` ranges in local machine time, `15m`, `1h`, `6h`, and `Day` buckets, and `‹ › »` chart-header navigation icons to pan backward/forward or jump back to the latest window.

| Select model-y | Select studio |
|---|---|
| ![Model](model.png) | ![Machine](machine.png) |

## Subscription snapshot

Replacing the source resets the range to Week. Four synthetic providers exercise remaining weekly and five-hour values and missing windows. This capture does not exercise network retrieval. [Retina resolution](subscriptions-2x.png)

![Subscription cards](subscriptions.png)

## Settings

The Settings view has two tabs—**Budget & sources** and **Menu bar**—with iPhone-style mint toggle switches, recessed numeric inputs, rolling **Custom Hours** / Daily / Weekly / Monthly reset cycles, **Clear cache**, per-source data toggles (including **Kiro** and **Muse** live polling), and **Launch at login**. The captures below show fixed states; pointer/keyboard synchronization is tested separately in `settings_pointer_shares_keyboard_draft`.

| Budget & sources (Budget focus) | Budget & sources (Weekly cycle focus) |
|---|---|
| ![Settings](settings.png) | ![Weekly](settings-weekly.png) |

### Menu bar tab

Configure per-window visibility across **Expanded menu**, **Menu bar icon**, and **Value** (icon + percentage/credit text), with bulk `Show all` / `Hide all` toggles.

![Menu bar settings](settings-menu.png)

## Reproduce on macOS

Run from the checkout with Raven configured and initialized.

```sh
set -eu
root=$(python3 -B scripts/odin_paths.py)
run=$(mktemp -d "$root/run.XXXXXXXX")
export TMPDIR="$run" TMP="$run" TEMP="$run"
trap 'rm -rf "$run"' EXIT
out=$(mktemp -d "$(mise exec -- raven home --create)/dashboard.XXXXXXXX")
for target in dashboard_paint.visual_interactions resident_app.settings_visual; do
  mise exec -- odin test "odin/${target%%.*}" -vet -collection:gekko=vendor/gekko \
    -custom-attribute:raven_checked,raven_wrap "-define:ODIN_TEST_NAMES=$target" \
    "-define:VISUAL_PATH=$out" "-out:$out/$target"
done
echo "$out"
```

## Five providers at the default window size

The [offline view](offline.png) shows neutral rings with no budget or quota
data. Compare the [populated view](five.png) with [the result of dragging
Subscription Usage above Overview](five-moved.png). These 2x Metal captures
use synthetic data. They exclude AppKit window chrome and desktop compositing.

Run `mise run verify:dashboard-panels` to measure the six rings and replay
panel operations (including panel collapse and persistence across relaunches).
The short-window regression presses Overview at (450, 96),
drags to (450, 370), scrolls down 300 points and releases at the same screen
point. The drop must move Overview below Subscription Usage. The test scrolls
back and counts all five provider percentages inside the rings.
