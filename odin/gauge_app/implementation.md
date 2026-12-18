# gauge_app implementation

Stage 3 resident app, implemented from `design.md` as approved in
`design-review.md`, including all six non-blocking findings. Production code
lives in `odin/gauge_app` (headless core), `odin/gauge_app/app` (Darwin
entry), and the minimal settings-panel integration in `odin/resident_app`.
Design, review and proofs are preserved unchanged.

## Runnable entry

Build (output under `.raven`):

```
mise exec -- odin build odin/gauge_app/app \
  -collection:gekko=vendor/gekko \
  -custom-attribute:raven_checked,raven_wrap \
  -out:.raven/gauge
```

Run:

```
.raven/gauge --state-dir D --claude F.jsonl [--codex F] [--agy CONV F] \
  [--budget 10.00] [--refresh 60]
```

`--state-dir` (explicit, private, writable) holds an owner-only
`gauge.lock` taken with a nonblocking `F_SETLK` write lock on an
`O_NOFOLLOW` descriptor; a duplicate launch for the same directory exits 3
without a tray or scan. Syntax/config errors exit 2, terminal runtime or
cleanup failure 1, clean quit 0.

## Headless core (`odin/gauge_app`)

- `config.odin` — `parse(args, allocator)`: 1–128 exact files, repeatable
  `--claude/--codex/--agy CONVERSATION FILE`, checked budget
  (`0.01..=999999.99`, ≤2 fraction digits, no exponent), refresh 1–3600,
  ≤2048-byte single-line absolute UTF-8 paths, ≤256-byte conversations,
  ≤512 KiB aggregate argv, no unknown/repeated scalars, no duplicate paths
  or `(device,inode)` identities, symlink/special existing inputs rejected
  before reads (missing inputs admitted, fail recoverably at scan).
  `destroy_config` frees with the parse allocator stored in `Config`.
- `types.odin` — fixed-width vocabulary: `Settings` (budget/cycle/refresh,
  pie normalized nonempty, ratio empty preserved, legacy bits stripped,
  `show_cost`, `cost_only`, enabled-source mask, injected launch-login
  status), `Job` (id, settings epoch, enabled kinds, cycle, budget,
  binding key), by-value `Result`/`Projection` (diagnostic stage + sanitized
  ≤160-byte single-line reason with unpriced/malformed counts, folded
  `(UTC day, agent)` cells, active spend). No borrowed scanner/snapshot
  memory crosses the worker boundary.
- `state.odin` — pure coordinator `step(State, Event)` mirroring
  `proofs/Verified.lean`: Start/Due/Refresh/Edit/Cancel/Complete/Offer/Ack/
  Reject/Quit; checked u64 issue/epoch/revision (exhaustion stops
  admission); quit absorbing; cancel clears trailing pending and a later
  Refresh requeues; query edits bump the settings epoch, fence stale work
  and publish Loading; display edits never advance data; completions free
  the busy slot only for the running `(id, epoch)`, consume once, publish
  only live/uncanceled/current-epoch successes with increasing job IDs;
  one outstanding offer, Ack promotes, unchanged-after-offer is Reject
  (one bounded error replacement, then stop), any other revision faults.
  Deadlines rearm from completion (sampled monotonic outside `step`);
  `due_now` collapses overdue ticks and ignores ticks while busy.
  `Edit_Query`/`Edit_Display` validate the patch inside the transition so
  rejected edits are inert (`settings.odin`: all-or-none patching,
  query-vs-display classification).
- `panel.odin` — settings-page draft: focus order Budget → Interval →
  Cycle → Sources → Apply → Cancel edit → Cancel refresh → Back; Tab/Shift-Tab, digits,
  decimal point (single), Backspace, Space (cycle toggle; source toggles
  via 1/2/3 or Space), Return (apply / advance), Escape (close, discard).
  Apply validates interval and budget text and requires ≥1 enabled
  configured kind; failure keeps the draft with a field-specific message.
- `worker.odin` — one thread, one request slot, one completion slot
  (mutex/condvar handshake, atomic stop + completion-ready flags; main
  only polls `completion_ready` on ordinary turns). `refresh_worker`:
  reinitializes scanner + snapshot `Owner` with a new binding epoch on
  binding-key change; samples UTC once; **clock rollback guard (finding
  5)** fails at the Clock stage when `now` regresses within an unchanged
  binding epoch (cutoff committed only after a successful finish);
  37-day UTC calendar `[today-29, today+8)` with one zero offset covers
  the 30-day selected window and every weekly active interval; scanner
  refresh over enabled-kind locations with windowed coverage, one `Fresh`
  input at the same cutoff/generation/epoch, pending ticket canceled when
  abandoned; quality gates reject missing totals, partial/unavailable
  selected or active usage, and any unpriced records as exact display;
  folding by `(day, agent)` into ≤90 cells with checked lanes/cost and
  **both conservation checks (finding 6)**: all folded cells equal
  `View.selected.totals` and, in daily mode, today's cells equal
  `View.active.totals` across all four lanes, total tokens and picodollar
  cost. Failure precedence: config/lock, allocation/startup, clock,
  scan/identity, begin/finish/view, quality, projection.

## Resident integration (`odin/resident_app`, darwin)

- `types.odin`: optional bounded `Settings_Panel` on `Input`
  (`panel_present`/`panel`, zero-valued = absent) and key mailbox on
  `View` (`panel_keys[8]`, count, overflow), plus `Day_Slice`/
  `Session_Slice`/`Offset_Slice` aliases so integrators own bank storage
  without naming `usage_windows`. Existing callers need no edits.
- `settings.odin`: **AppKit-free key decoding (finding 3)** from
  `win.Key.key_code` + `win.Key.modifiers` only (macOS virtual codes for
  Tab/Shift-Tab, digits incl. keypad, `.`/keypad decimal, Backspace,
  Space, Return/keypad Enter, Escape); bounded mailbox enqueue with
  visible overflow; label construction (≤32 labels × ≤160 bytes into
  attempt-owned buffers) for the separate settings painter. All helpers
  `@(private = "package")` **(finding 4)**.
- `dashboard.odin`: attempt-owned `gp.Painter` + generation for the
  settings page (dashboard generation untouched); drawn instead of the
  dashboard while the panel is active, using the scene's committed
  `ui.Window`. **Painter teardown (finding 1)**: destroyed inside
  `h_close` (after GPU drain, renderer still alive, matching `gp.Host`'s
  `host_close`) and again idempotently in `release_attempt`/`unwind` for
  unissued rollbacks. **Resize (finding 2)**: `h_resize` always forwards
  to `ds.on_resize` (and records the settings viewport) even while the
  panel suppresses dashboard pointer/scroll/key/focus inputs, so Back
  after a resize cannot fail `metrics_match`.
- `app.odin`: mailbox drained exactly once per ordinary `next`; panel
  value stored on scope/attempt (applied at prepare); `request_display`
  on panel change only when `phase == .Live && win != nil && !closed &&
  !quitting` **(finding 4)**.

## App entry (`odin/gauge_app/app/main.odin`)

One stable `Ctx` as resident `user`. `action` records tray intents;
`next` resolves the outstanding offer first (Ack promote / Reject), applies
intents (Refresh, ClearRefreshOverride rearm, display edits atomically to
latest settings, launch-at-login via injected adapter with read-back —
the unbundled CLI adapter honestly returns `Unavailable`, keeps the prior
checkbox and shows panel feedback; OpenSettings opens the panel), drains
panel keys (Apply → `Edit_Query`/`Edit_Display`, Cancel refresh), polls the
worker completion, fires Start/Due, and publishes at most one offer per
turn into the non-accepted of two stable banks (strictly increasing
revisions; projection → tray sample/budget + 30-day dashboard source via
field-by-field scalar conversion through inferred resident/tray types —
neither windows package is named here). On run return: signal stop, join
once, drain, release banks/`Config`/lock last. Tracking allocator reports
leaks as exit 1.

### Vendored package rename (pre-existing, commit 19d098c)

`odin/usage_snapshot/windows` declares `package usage_snapshot_windows`
while `odin/usage_windows` declares `usage_windows`. That rename landed
before this stage (commit `19d098c`); this stage builds on it unchanged.
The design's field-by-field conversion through inferred resident/tray
types still applies, and `usage_snapshot/check.py`'s drift audit strips
package-clause lines. Full de-vendoring remains out of scope.
## Verification

Review findings B1-B9 and N1-N4 (see `review.md`) are addressed in code:

- B1: worker per-job `cancel_flag` is now separate from permanent
  `shutdown_flag` (`stop_worker` only); a threaded regression test
  cancels job 1 and proves job 2 completes.
- B2: `budget_set && budget_clear` with zero cents is the valid clear
  patch; the panel tracks edited fields and patches only those, and
  gains the Cancel edit control.
- B3: `app_next` discards the panel draft when its live window leaves
  `.Live` or the attempt advances, so reopening shows the dashboard.
- B4: the settings page owns a dedicated committed `ui.Window` scene
  with a dark background fill on the attempt; near-white labels never
  paint over the dashboard scene.
- B5: Error/Canceled snapshots carry an absent tray sample; quality
  diagnostics include unpriced/malformed counts in the reason (counted
  once over the selected window); `Edit_Query` clears `has_error`;
  launch-at-login feedback is stored on the context and surfaced in
  the next snapshot/tray error even while the panel is closed.
- B6: parse rejects the `gauge.lock` alias and allocator failures are
  never read as "missing"; `acquire_lock` opens the state directory,
  uses `openat` + `fstat` (regular, owner-only, single-link, owned)
  and maps only `EAGAIN`/`EACCES` to exit 3; the worker revalidates
  per-pass file identity (regular file, parse-time device/inode,
  duplicates, lock alias); scratch allocations are checked; the
  folding loop and public `refresh` honor the caller's stop; offers
  are built before stepping `Offer` (no stranded outstanding offer on
  allocation failure) and revision resolution distinguishes Reject
  (unchanged) from a protocol fault (Quit).
- B7/G2: `odin/gauge_app/app/g2_smoke_test.odin` drives the real
  entry callbacks under Gekko (`GAUGE_G2=baseline`, inline main-thread
  test): generated Claude input at the real clock -> first Ready
  ($1.50) -> Open -> live dashboard -> Close -> append while closed ->
  automatic refresh to $3.00 with zero idle draws (constant
  `draw_sequence` across closed turns) -> reopen reads 200,000 tokens
  from the accepted bank -> Quit, asserting opens/ended and clean
  resident severity from the run report.
- B8/G1/G3/G4/G5: `acceptance_test.odin` adds Codex/Antigravity/
  excluded-source, rotation, UTC midnight and weekly boundaries,
  >256-row folding, hard-link and lock-alias rejection, blank/clear
  budget panel apply, Cancel edit, Shift-Tab wrap, source toggles,
  malformed/unpriced diagnostic counts, checked arithmetic and
  scratch-OOM, and the threaded cancel/redispatch barrier test;
  `app/intent_test.odin` covers tray intents and launch feedback;
  the resident settings no-op assertion is fixed.
- B9: `check.py` gains bounded TLC over `bounded.qnt` (depth-counted
  wrapper; the staged TLC copy rewrites `MAXV` to 8 because TLC
  rejects the production 2^64-1 literal, checked-in `model.qnt`
  bound unchanged for replay) with a
  broken-invariant negative control, an exhaustive BFS-mirror
  fallback to the same depth when the Apalache bind is sandbox-denied,
  `deps.py` closures on headless and app entries, duplicate-lock
  exit-3 (plus reacquisition) and the live G2 stage. `step` and
  `model.qnt` now match `proofs/Verified.lean` on live
  `Complete(.Canceled)` (status unchanged, no publish), covered by
  trace t13 in the Odin/Python-oracle/Lean differential (36 keys).
- N1: the vendored rename note above now records the pre-existing
  commit. N2: `sources_line` writes into the caller-owned buffer and
  distinguishes unconfigured from disabled. N3: `--budget`/`--refresh`
  values count toward `MAX_ARGS_BYTES`. N4: ordinal multiplication,
  malformed sums and `sum_cells` are overflow-checked.

Evidence from the latest full gate run in the worker sandbox
(`.raven/gauge-gauge_app-check.log`, exit 1 solely for `g2-live`,
run dir `.raven/gauge-app-check.524423f7e88793e0`): every stage
passes except
`g2-live`, which fails at `Accessory at Launch` because this sandbox
shell has no window-server session -- corroborated by the untouched
`odin/resident_app/consumer --once` failing identically
(`Accessory at Launch`, exit 1) in the same shell. The G2 harness is
therefore implemented and gated, but its live pass is only obtainable
outside this sandbox (where WindowServer/Gekko were independently
shown live: resident consumer and smoke baselines exit 0); no skipped
native run is claimed as success. Bounded TLC likewise ran via the
BFS fallback here (`Failed to bind` denied by the sandbox;
13,598 states to depth 8, 0 violations, mutant killed) and runs as
real TLC wherever bind works. Headless suites: 26 tests debug+speed,
app-package tests, Lean prove, Quint directed/randomized, replay,
differential, deps closures, duplicate-lock exit 3, pristine/mutant
controls all pass. Remaining gaps per `docs/migration/README.md`:
bundled login-item registration (adapter honestly Unavailable in the
CLI build), persistence/storage, vendor live gauges, remote registry,
and advanced query/views.
