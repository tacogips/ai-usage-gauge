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
  Cycle → Sources → Apply → Cancel refresh → Back; Tab/Shift-Tab, digits,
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

### Necessary deviation: vendored package rename

`odin/usage_snapshot/windows` declared `package usage_windows`, identical
to `odin/usage_windows`. Odin rejects two same-named packages in one
program, so no binary could ever link the snapshot engine to
`resident_app` (the design's field-by-field conversion assumed both
coexist). The vendored copy's package clause is renamed to
`usage_snapshot_windows` (13 files, one line each); all imports already
alias it (`W`), algorithms are unchanged, and `usage_snapshot/check.py`'s
drift audit strips package-clause lines so it still passes. Full
de-vendoring (review N1) remains out of scope.

## Verification

Headless (`odin/gauge_app`, 15 tests, plain `odin test` as in
`scripts/migration/verify.py`; retry fix: unused `e1..e5` declarations in
`state_test.odin` removed so the suite also passes under `-vet`, the flag
in the failing `.raven/gauge-gauge_app-check.log`):

- G6 vectors from `Verified.lean` replayed through real `step`:
  cancel-and-requeue, edit-epoch fencing, offer reject/recovery, double
  reject stops, plus quit-absorbing, display-edit-never-advances, full
  trace replay with deadlines.
- Settings/masks/budget validation, panel key editing and invalid-apply
  draft retention.
- G1: generated Claude JSONL at fixed noon UTC — 100,000 input tokens at
  `claude-opus-4` $15/M = $1.50 (15% of $10) cold; appended event while
  idle → $3.00 (30%) on unchanged binding; clock rollback → Clock-stage
  error; parse rejections (unknown flag, duplicate path, bad budget,
  refresh 0, missing state-dir, no files, relative path, symlink);
  missing file → recoverable Scan error, repaired empty file → clean zero.

Resident (`odin/resident_app/check.py`, run
`.raven/resident-app.52112d558ae2dbf7`): 35 stages pass, including
ui-boundary, app/api tests in debug+speed (with the 3 new windowless
settings tests: key decoding incl. keypad/shift, mailbox overflow,
bounded labels), dependency closures, public/private probes, Lean,
Quint (Rust simulator) and replay. Five stages fail only on sandbox
environment limits, identically on untouched code paths: the accessory
launch (`consumer-run-*`, `smoke-*`: `Accessory at Launch` -- no window
server session is reachable from this sandbox shell, the same failure
the gauge entry reports) and `quint-tlc-near` (Apalache `mktemp` under
`/var/folders` denied by the sandbox despite a workspace `TMPDIR`).
`odin/gauge_app/check.py` (headless debug+speed, app build, CLI exit-2
asserted exactly, UI-boundary scan) passes fully; latest run
`.raven/gauge-app-check.5d12656c13b6bb39` recorded in
`.raven/gauge-gauge_app-check.log` (exit 0). Retry focused evidence
(`.raven/gauge-focus2/`, 2026-12-18): `odin test odin/gauge_app -vet`
debug and `-o:speed` both exit 0 (15 tests, logs
`test-vet-none.log`/`test-vet-speed.log`); app build with the Gekko
collection exits 0 (`build-app.log`); `--bogus` exits exactly 2;
replay builds under `-vet`, `--table` prints the differential rows and
a bare run exits 0 (`build-replay.log`). Full `check.py` (Lean, Quint,
mutant controls) and native G2 remain for the outside-sandbox runs. The three resident settings
tests pass standalone (`.raven/gauge-settings-test.log`, exit 0); a bare
`odin test odin/resident_app` additionally fails three harness tests that
need the main thread / `RESIDENT_SMOKE` env their `check.py` provides, not
gauge code. A live foreground probe on 2026-12-18 (generated Claude
100k-token input, `--budget 10 --refresh 2`, scratch
`.raven/gauge-live.yIZPJf/live.log`) exited 1 with `Accessory at Launch`
in this sandbox, so dashboard close/reopen and quit under Gekko remain
unverified here and are left to the outside-sandbox native run.
`odin/usage_snapshot` tests (50) pass
after the package rename. Native G2 (live accessory + window composited
observations, append-while-closed reopen) could not be exercised in
this sandbox for the same launch reason; it remains the one open
acceptance item, with the headless G1 arithmetic ($1.50 -> $3.00) and
the resident native-smoke harness covering every non-launch path.
Remaining gaps per `docs/migration/README.md`: bundled login-item
registration (adapter honestly Unavailable in the CLI build),
persistence/storage, vendor live gauges, remote registry, and
advanced query/views.
