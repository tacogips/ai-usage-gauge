# Dashboard section order

Store four sections in row order. Overview, subscriptions, both history
charts together, and the breakdown with day detail each appear exactly
once. Mark the left member of each pair. A mark on the last item or two
adjacent marks would create an invalid row. There are 24 permutations and
five valid row partitions per permutation.

A header press begins a gesture. The top and bottom 22% of a row select
insertion before and after it. The middle selects a side by horizontal
position. Remove the source from its old row first. If the destination
still has two members, split its vertical extent at the midpoint and
insert a new row. On the 42-point header of a lower row, insert after it so dragging
between adjacent headers changes their order. The preceding gap still
inserts before it. Hover only previews. Leaving the window clears the
drop indicator while retaining the source and drag state. Release outside
clears the grab without committing. Changing the source, resizing or
deactivating cancels the gesture. Scrolling preserves
the source and whether dragging began, and clears the obsolete drop zone.
Release uses the new document point even without another drag event.
Generation
overflow rejects the entire change.

The same rectangles drive painting, pointer selection and chart scrolling.
A 588-point row fits two panels with a 12-point gutter and 16-point inner
padding on both sides. Below that width expand pairs vertically without
changing the saved layout. Hide empty history and breakdown panels and
expand a visible partner to the available width. The separate directories
panel and provider visibility preferences remain outside this change.

The resident scope retains the committed order between dashboard attempts.
After a successful drop the next ordinary turn writes dashboard-panels-v1
relative to the locked private state directory. Four ASCII bytes hold
the stable IDs 1 (overview), 2 (subscriptions), 3 (charts) and 4 (detail).
A through D encode those same IDs on the left side of a pair.
A successful rename commits a complete permutation. A missing, truncated,
duplicated or unknown record selects the default. A failed write leaves
the prior file in place and the current in-memory order usable. Restarting
forgets pointer capture and never restores an in-progress preview.
The previous application's dashboard-layout.json remains untouched.

## Regression checks

Run `mise run verify:dashboard-panels` on macOS. Lean proves permutation
preservation under removal and reinsertion and the minimum of available quota
percentages. Quint exercises pointer sequences. The Odin runner checks
the held panel, hover, motion and order after every action. A duplicate
in the final ITF state must fail on the drop.

The scene suite covers a drag, cancellation and source replacement.
The Metal capture test measures the coloured arc of the budget and all five
provider rings at fixed locations before and after the drop at 960 × 720
points and 2x scale. It also checks the neutral tracks on offline startup. These images use synthetic data. The tolerance is three
percentage points to accommodate rasterization.

The live G2 test in `mise run verify:gauge-app` starts with
a temporary rate-limits.json and usage log. It checks ring commands,
sends synthetic mouse events through the NSView responder and resident pointer hooks, waits for another frame,
closes the window, refreshes while closed and checks the reopened order
and updated budget. The panels task also starts a second process against
the same state directory and verifies the first rendered layout. Two more processes check recovery from a
duplicate entry, a right-side drop and restoration of the resulting pair. It does not exercise OS mouse delivery, desktop
compositing or provider network access.

## Coordinate replay

The panel task runs surface.qnt at 960 × 720 logical points with 2x backing.
The trace starts in Subscription Usage, repeats an active notification,
drags into Overview, repeats the viewport metrics and releases. The visual
test passes the coordinates into the production scene, checks capture and
all six ring labels at every step, then checks Metal pixels before and
after the move. G2 checks all six ring geometries again on reopen.

The original reducer lost capture at the repeated activation in step 2.
A focus loss or a real resize still cancels the gesture. Lean checks the
fixture's hit regions and six distinct in-bounds centers. These checks do
not establish foreground event delivery or correctness of live quotas.


Orders contain five panels, with System last by default. The five-byte record uses `5` for System and `E` when it leads a pair. Legacy four-byte records append unpaired System; older binaries fall back to their default when reading a five-byte record.
