# Dashboard section order

Use a permutation of four existing vertical sections (Overview, Subscription,
both history charts together, and breakdown with day detail). The subscription
slot stays in the permutation when no observations exist. Omit it from layout
and hit testing. An empty filter result hides history and detail.

Capture a drag only on a visible section header. A drop on another visible
section moves the source to that index by shifting intervening sections one
slot. Each shift is an adjacent exchange. No section disappears, duplicates,
or changes identity. Hover never commits. Leaving the window, changing the
source, resizing, scrolling or deactivating cancels the gesture. Reject
generation overflow atomically. Use one placement for draw and pick.

This first step covers vertical moves in the wide resident layout.
The original side-by-side drop targets and folder panel need separate work.

The resident scope retains the committed order between dashboard attempts.
No file is written, so quitting the resident process resets it.

## Regression checks

Run `mise run verify:dashboard-panels` on macOS. Lean proves permutation
preservation under adjacent exchanges and the minimum of available quota
percentages. Quint exercises pointer sequences. The Odin runner checks
the held panel, hover, motion and order after every action. A duplicate
in the final ITF state must fail on the drop.

The scene suite covers a drag, cancellation and source replacement.
The Metal capture test measures the coloured arc of the budget and four
provider rings at fixed locations before and after the drop, including
a 2x capture. These images use synthetic data. The tolerance is three
percentage points to accommodate rasterization.

The separate live G2 test in `mise run verify:gauge-app` starts with
a temporary rate-limits.json and usage log. It checks ring commands,
dispatches through the resident pointer hooks, waits for another frame,
closes the window, refreshes while closed and checks the reopened order
and updated budget. It does not exercise OS mouse delivery, desktop
compositing or provider network access.
