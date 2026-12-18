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
  per-pass file identity (regular file, duplicates, lock alias) --
  deliberately without a parse-time inode pin, so rename-replace log
  rotation reads the new file (second-cycle B1); scratch allocations
  are checked; the folding loop and public `refresh` honor the
  caller's stop; offers are built before stepping `Offer` (no
  stranded outstanding offer on allocation failure) and revision
  resolution distinguishes Reject (unchanged) from a protocol fault
  (Quit).
- B7/G2: `odin/gauge_app/app/g2_smoke_test.odin` drives the real
  entry callbacks under Gekko (`GAUGE_G2=baseline`, inline main-thread
  test) at a fixed noon UTC (worker clock seam): generated Claude
  opus-4 input (100k tokens, $1.50) -> Open -> live dashboard asserted
  through read-only observations only -- real `dashboard_scene`
  totals via `ra.test_scene_tokens`, live tray-host title/summary/
  tooltip and strip-ring pixel checksum via `ra.test_tray_view`
  (test-only seams in `resident_app`/`tray_host`, absent from
  production builds), `draw_sequence > 0` and applied == accepted
  barriers, `rep.draws >= 2` -- -> Close through Ended/Idle release
  -> append a distinct 100k event while closed -> automatic refresh
  to $3.00/30% observed on the live tray with measured zero idle
  draws -> reopen reads applied 200,000 tokens from the live scene
  with a changed ring checksum -> Quit, asserting opens/ended and
  clean resident severity from the run report.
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

Second review cycle (B1-B5, N1-N5) is also addressed:

- B1: the parse-time inode pin is removed from the worker per-pass
  identity check (regular/non-symlink, lock-alias and duplicate
  `(dev,ino)` checks kept); `path_identity` now uses `w.allocator`.
  A true rename-replace rotation test proves new contributions.
- B2: launch-at-login feedback is surfaced via `tray.error` in
  Loading and Ready (spend kept, feedback never wiped by a Ready
  build; it clears only on a confirmed change), and `Launch_Adapter`
  is injected on `Ctx` (production: the honest Unavailable CLI
  adapter; tests: a reversible fake over On/Off/Requires_Approval/
  mismatch).
- B3: `main` checks tracking-allocator leaks/bad frees BEFORE
  `tracking_allocator_destroy` (which clears both), and `check.py`
  passes `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` on test-app and g2-live.
- B4: G2 rewritten as above (live scene/tray/ring observations,
  Ended/Idle and draw/applied barriers, measured idle draws,
  fixed noon UTC).
- B5: per-mask binding keys with reinit round-trip and exact
  Antigravity/combined spend; `SetRatioMask`, atomic
  `SetBudgetDisplay`, `ClearRefreshOverride`, fake launch adapter,
  Ready/Loading feedback, OOM admission rejection and Behind/
  resync intent tests; barrier tests at read and before delivery;
  worker/snapshot and bank allocation sweeps; quit-during-work.
- N1: `model.qnt` nondet choices are scoped per `step` branch (no
  1,536x-hoisted cross product; identical transitions); `check.py`
  removes its `/tmp` TLC staging dirs after every run.
- N2: the stale sandbox-failure evidence below is replaced with the
  fresh passing gate log.
- N3: `config.parse` checks the `strings.concatenate` allocator
  error and the root `/` alias edge; `acquire_lock` opens the state
  directory with `.NOFOLLOW`; the lock-release defer is registered
  first so it runs last, after worker/config destruction.
- N4: settings rows are spaced 28pt at 14pt font (Cancel edit/
  refresh no longer 12pt apart); `VK_*` constants are
  `@(private = "package")`.
- N5: at `issued_revision == max(u64)`, `app_next` still steps
  `Offer` into the exhaustion stop instead of skipping.

Third review cycle (Pass-3 B1-B4, N1-N4) is also addressed:

- B1: `odin/tray_host/host.odin` is pristine again (the Pass-2
  test seam there is removed). `resident_app/tray.odin`'s
  `when ODIN_TEST` seam now reads the live portable core directly
  (`#assert(size_of(th.Host) >= size_of(thp.Core))`, marker +
  attached guard, then `tm.view(&core.model)`) -- zero edits under
  `odin/tray_host`. The seam also copies the `open_dashboard`
  menu label.
- B2: real diagnostics outrank launch feedback: `.Error` shows
  `s.last_error` (including `[unpriced=.. malformed=..]`) and
  `.Canceled` shows the canceled text whenever they exist;
  feedback remains only for `.Loading`/`.Ready` and as the
  no-error fallback. Feedback is transient: `do_step` clears it
  on Refresh/Edit_Query/Cancel and on a publishing Complete, and
  panel/window close clears it -- never inside `build_snapshot`.
  Regression test `intent_launch_feedback_never_masks_real_error_and_clears`.
- B3: G2 passes `action = g2_action` (wrapping `app_action` with
  the embedded `^Ctx`) instead of the type-confused direct cast.
  Live assertions added: scene cost $1.50/$3.00 via the new
  `ra.test_scene_cost` (scale-12 normalized literals), empty
  tooltip text, `open_dashboard` label per phase ("Open dashboard
  window" while idle / "Close dashboard" while live), settled
  GPU frame (`gpu_valid && settled && completed>0 == submitted ==
  finished, failed==0`), and strict `v.phase == .Idle` on every
  closed turn. Steps 1/4 are wait-style barriers (3000-turn cap
  fails a genuine never-match). Percent is evidenced by the live
  $ amounts plus the changed strip ring: the tray summary carries
  no percent text (verified in `tray_model/project.odin`).
- B4: Antigravity spend asserted against independent literals
  ($0.02 alone, $1.62 combined; no captured-value circularity).
  The delivery-barrier test now steps the coordinator through a
  refresh burst, a query edit and a cancel while the worker is
  held, then proves the held success publishes nothing, a
  duplicate delivery is inert, and a later burst coalesces to
  exactly one follow-up dispatch; both barrier tests defer gate
  resets and `test_gate_wait` exits on `shutdown_flag`.
  Reopen-during-close (`intent_reopen_during_close_shows_fresh_panel`),
  synchronous `app_next` Reject -> bounded retry -> stop/Quit
  (`intent_app_next_reject_bounded_retry_then_quit`), a real
  Behind/resync offer (rev 6 replacement, no fault), and the
  bank-OOM sweep over budgets 0..8 (days/offsets/sessions unwind,
  success from budget 3) are covered in `app/intent_test.odin`.
- N1: a `want_quit` latched during publication (Offer exhaustion /
  bank OOM) emits `.Quit` the same turn. N2: `app_action` overflow
  also sets tray-visible `c.feedback` + `publish_pending`. N3:
  banks are freed by a `free_banks` defer registered with the
  other run_app defers (lock still released last). N4: the
  Python oracle's `EditQuery` resets `has_error`, matching
  `state.odin` and `model.qnt`.

Focused re-runs in this worker sandbox after Pass-3 fixes
(`.raven/focused-pass3/`): headless `odin/gauge_app` 30/30
(debug, bad-memory fail on), `odin/gauge_app/app` 15/15,
production app build OK, CLI `--bogus` exit 2,
`odin check odin/resident_app` OK. The live G2 stage was
attempted here and failed at launch (`Accessory/Launch`, 0 turns,
no window-server session in this sandbox) -- the strengthened
live assertions are therefore verified only by the outside-sandbox
full gate, which must be re-run on this tree; the previously
recorded full-gate log below predates the Pass-3 fixes.

Evidence: the latest full gate run
(`.raven/gauge-gauge_app-check.log`, run dir
`.raven/gauge-app-check.cac94673f8a9f205`) passes every stage,
including real bounded TLC and the live G2 scenario. In this
worker sandbox shell there is no window-server session (the
untouched `odin/resident_app/consumer` fails identically with
`Accessory at Launch`, exit 1) and the Apalache bind/mktemp is
denied, so here only the headless suites (30 tests debug+speed,
app-package tests), Quint check/directed, replay, the differential
table (36 keys), the BFS mirror fallback (13,598 states to depth
8, 0 violations, mutant killed), the production app build and CLI
exit 2 were re-run; the live G2 and real TLC passes are the
outside-sandbox gate results above, not re-claimed from this
shell. Remaining gaps per `docs/migration/README.md`: bundled
login-item registration (adapter honestly Unavailable in the CLI
build), persistence/storage, vendor live gauges, remote registry,
and advanced query/views.
