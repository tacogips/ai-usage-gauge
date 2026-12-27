# Resident usage app | stage 3 design and evidence

Proposed for independent design review only. The acceptance condition is a single
macOS accessory whose menu and reopened dashboard reflect the same committed
local scan, including corrections and failures, while the user can still act
during I/O. No implementation, proof, native run or migration approval is
claimed here. No earlier gauge_app review or gauge-gauge_app-check.log was present.

## Boundary and entry

* Keep odin/gauge_app headless. Expose parse(args, allocator) → Config/Error,
  destroy_config, step(State, Event) → (State, Effects), refresh(^Worker, Job,
  usage_sources.Stop, scratch) → Result and destroy_worker. Use fixed-width
  value records and exhaustive enum switches for decisions. Keep storage and
  thread details private. Import usage_sources, usage_snapshot and its windows
  types. No UI, replay or proof imports. The existing verify.py invokes bare
  odin test here without Gekko collection or custom attributes.
* odin/gauge_app/app (Darwin main) imports the above, resident_app, tray_model,
  dashboard_scene and usage_windows. Build with mise exec -- odin build
  odin/gauge_app/app -collection:gekko=vendor/gekko
  -custom-attribute:raven_checked,raven_wrap -out:.raven/gauge.
  Run on the main thread via resident_app.run(Config{instance, initial, next,
  action, observe, user, allocator}). Use one stable Context as user. Follow
  resident_app/consumer and usage_snapshot/consumer for call order. Keep
  existing resident callers working with zero-valued optional extensions.
  No changes to scanner, snapshot, tray, scene, paint, vendor, or gates.
* Example invocation from an isolated generated directory D is
  `.raven/gauge --state-dir D --claude D/a.jsonl --codex D/b.jsonl --budget 10 --refresh 60`.
  Require an explicit private writable state directory and 1–128 exact files.
  Repeat --claude FILE, --codex FILE or --agy CONVERSATION FILE. Require
  nonempty single-line UTF-8, ≤2048 bytes per absolute resolved path, ≤256
  per conversation, ≤512 KiB aggregate arguments, no unknown or repeated
  scalar options, no duplicate paths or file identities. Reject ambiguous
  source mappings, symlinks, special files and lock-file aliases before reads.
  Validate file identity on the worker each pass. Missing/unreadable input
  is recoverable in the app. No home discovery, implicit recursion, child
  commands, log content in diagnostics, network or provider lookup.
* Acquire a nonblocking exclusive advisory lock on a private regular file
  gauge.lock relative to the opened directory, no-follow, owner-only, single
  link, fail closed. Hold its descriptor through worker and resident cleanup.
  Keep the inode on exit. Duplicate launch for that directory exits busy
  without a tray or scan. Distinct directories isolate tests. Syntax/config
  exit 2, busy 3, terminal runtime or cleanup failure 1, clean quit 0.

## Settings and interaction

Settings is a typed session value. Budget is absent by default or positive
USD with at most two decimal places, ≤999999.99, checked decimal parsing,
no exponent or rounding. Cycle is daily UTC by default or weekly UTC.
Refresh interval is 1–3600 whole seconds, default 60. Pie and ratio masks
start at Budget, show_cost true, cost_only false. Preserve empty ratio,
normalize an empty pie to Budget and strip legacy bits as tray_model does.
Never synthesize vendor readings. Unavailable charts remain unavailable.

Route every external Intent through action on the main thread. Refresh
requests work. ClearRefreshOverride also rearms the deadline. Apply SetShowCost,
SetPieMask, SetRatioMask and both fields of SetBudgetDisplay atomically to
the latest settings. Reproject presentation edits immediately from the retained
value, including during a scan. SetLaunchAtLogin uses an injected status/set
adapter returning Off, On, RequiresApproval or Unavailable. Read back before
showing success. The unbundled CLI reports unsupported with visible feedback
and keeps the prior checkbox. Test a reversible fake without modifying OS login
items. Actual bundled registration remains a distribution gap.

OpenSettings must lead to usable controls. Use the existing resident window
with a settings page, opening it if idle. Add an optional bounded panel value
to resident Input and an optional key mailbox to View (budget edit, interval
edit, cycle, enabled source groups, Apply, Cancel edit, Cancel refresh, Back).
Show current values, units, selected kinds, in-flight status and key hints.
Use Tab/Shift-Tab, digits, decimal point, backspace, Space, Return and Escape.
Suppress dashboard input while active. Capture only down events for the
current attempt, drain once on next, reject overflow visibly. Close discards
the draft. Back restores the latest applied content. Use Gekko scene_paint
labels and a committed UI scene in resident integration with a separate
attempt-owned painter/generation for this page, bounded to 32 labels of
160 bytes each. Never disturb dashboard_paint's generation. Invalidate only
on changes, release on attempt retirement. No nested event loop or second
status item. A validation error keeps the draft with a field-specific message.
Apply patches only edited fields, requires ≥1 enabled configured kind and
commits all or none. A changed mask of enabled sources, cycle or budget
invalidates old data immediately and queues a fresh query. Keep path grants
immutable for the run. Persistence and arbitrary new path grants belong to
later storage and sandbox stages.

## Coordinator protocol and invariants

State contains stopping, busy, pending, canceled, settings epoch, issued job,
running epoch, last consumed job, accepted data job, issued revision, accepted
revision and outstanding offer. IDs are u64, zero reserved. Initial loading
is revision 1, query epoch 1. A Job copies (id, epoch, enabled kinds, cycle,
budget) and borrows immutable configuration. A Result carries (id, epoch,
outcome, diagnostic, projection) by value. The main thread alone steps on
Start, Due, Refresh, Edit, Cancel, Complete, Offer, Ack, Reject and Quit.
Effects specify dispatch, signal stop, retire result, publish kind, and stop.
Sample monotonic time outside step. Rearm from completion, collapse overdue
ticks after wake, ignore ticks during work. Manual requests while busy set
one trailing bit. Start immediately even with no dashboard.

1. One worker thread, one request slot and one completion slot, no unbounded
   queue. Use release/acquire transfer of exclusive slot ownership and a
   wake primitive. Worker sleeps between jobs. Main only polls ready flags
   on ordinary next turns, never waits for disk, joins or spins in hooks.
   Do not reuse a cancellation flag until the matching completion is drained.
2. Quit wins over edits, cancel and completion. Revoke admission, clear pending,
   set the atomic stop flag and wake. Signal also on native quitting events
   and unconditionally on run return. Cancel clears preexisting trailing work,
   invalidates the running job even after worker success and shows Canceled
   with retry. An edit requiring new data increments epoch, signals old work
   and leaves one latest request. A subsequent explicit Refresh can queue
   again. Close only retires a window. Open/Close/Quit intents stay internal
   to resident_app. Programmatic Open and Close echo View.attempt.
3. A completion frees the busy slot only for its running (id, epoch). Consume
   it once even if canceled. Publish data only if live, uncanceled, successful,
   current epoch, and id greater than last accepted data job. Stale errors
   cannot overwrite status. Consume before dispatching pending work. Preserve
   last success separately from the current status. Never reuse a data job
   as a new success for a display edit. Checked increment before every issue,
   epoch change or offer. Exhaustion stops admission and exits with error.
4. Offer at most one immutable resident.Snapshot per next, strictly increasing
   revision even on rejection. Bind tray and dashboard together. Keep two
   stable presentation banks, accepted and offered. Resolve the prior offer
   first on the next ordinary View. Matching accepted_revision promotes,
   unchanged after synchronous offer means rejected, any other revision is a
   protocol fault. Observe records failures without freeing storage. Model
   acceptance even if native replacement is Behind pins the new bank. Leave
   resync to resident. Applied revision may lag during close or until a frame.
   Never claim display until applied and drawn. Rejection retains the old
   bank and attempts one bounded error replacement, then stops on recurrence.
   Pin both until run returns if no further View arrives.
5. Worker owns scanner, snapshot Owner, allocator and per-job scratch. Main
   owns configuration, lock, presentation and callbacks. Reserve all mailbox
   storage before starting. On any exit signal, join once outside run, drain,
   release banks, configuration and lock last. Respect resident incomplete
   cleanup reports and its outstanding-loan rules. Never force free a live
   hook. Cancellation is cooperative, with no latency promise for blocked OS
   reads. No rendering, window, panel painter or scene persists between attempts.

## From files to one replacement

Use one S.Scanner across refreshes of an unchanged selection. Reinitialize
on binding change with a new epoch and a fresh snapshot Owner so old marks
never accumulate. Keep binding epoch distinct from settings epoch. Use S.default_limits (128 files, 32 KiB
chunks, 1 MiB lines, depth 64, 65536 entries, 64 MiB variable bank, 256 MiB
total limit). Use snapshot.default_limits with one machine, 65536 events,
128 reports, 37 days, one offset, 16 MiB pending, 256 MiB per bank and
256 MiB scratch limit. These are separate package limits, not an RSS bound.
Check allocator errors, unwind partial initialization in reverse and reset
scratch after each job. No borrowed scanner or snapshot memory crosses threads.

Sample UTC once before reading. Build 30 days ending tomorrow plus seven
future guard days for the weekly interval, checked ordinal arithmetic and
one contiguous zero offset. S.refresh(locations, UTC coverage, stop), S.view,
snapshot.begin with Current, local binding, selected source bits, matching
coverage, version 1 offline rate book and zone, selected [day −29 midnight,
tomorrow), active cycle and optional cap. Finish with one Fresh input at that
same observation cutoff, scanner generation and matching epoch, same Stop
and scratch. Cancel an abandoned pending ticket before finish. A matched
finish consumes it even on error. Read snapshot.view only after success.
Check stop between phases and during folding. Never combine an old view with
new clock bounds or regress the observation cutoff within an epoch.

Project active spend and cap to tray sample/budget with cycle, now, offset
zero and latest settings. Use selected daily rows to fold checked sums by
UTC day and agent into at most 30 × 3 SessionRecords, one per occupied cell
at day start with machine local, model All, four token lanes, total, cost
and estimated quality if applicable. This is a day chart, no invented
session counts. Verify sums against selected totals, including today's
daily cycle against active for daily mode. Use only the first 30 days and
their exclusive end for dashboard_scene. No truncation at resident's 256
row limit. Convert snapshot/windows to usage_windows field by field through
fixed scalar values, including decimal sign, magnitude and scale. Never cast
between the nominal packages. De-vendoring requested in usage_snapshot/review.md
N1 is outside this grant. Avoid N5 and N6 by using only one Fresh binding
and summary quality. Honor source admission and tray_model masks and formatting.

Failure precedence after lifecycle fencing is configuration/lock, allocation
or worker startup, clock/calendar, file identity and scan, begin/finish/view,
quality, projection, resident admission, native application, cleanup. Stop at
the first failed operation, retain its typed stage/code and record cleanup
separately. Reject missing totals, unavailable or partial selected/active
usage, unknown prices or inconsistent folds as exact display. Use Error with
a safe single-line reason ≤160 bytes including counts for unpriced or malformed
data and retry guidance, absent tray sample and matching tray error. Preserve
known totals privately for diagnostics. Never draw partial spend as zero.
Clean empty input can show zero. Initial Loading has no sample. Refreshing
an existing result keeps its as-of data until replacement, with work visible
in Settings. Successful retry clears the error. No paths or raw inputs in UI.

## Acceptance fixtures and proof obligations

| ID | Required experiment and oracle |
|---|---|
| G1 | Generate private JSONL for each kind. Compare cold and incremental folds to independent literal amounts, correction, rotation, empty, midnight, weekly boundary, excluded source and >256 rows. Reject duplicate identity, unsupported arguments and all-disabled edits. |
| G2 | Foreground Darwin Gekko run of the same entry and callbacks with generated Claude opus-4 input, daily cap $10 and fixed noon UTC. 100000 input tokens cost $1.50. Open and confirm actual scene and tray. Close through Ended and release. Append a distinct 100000-input event while idle. Wait for automatic refresh, assert $3, 30% and changed ring versus 15%, zero new draws while closed. Reopen and read applied 200000 tokens and $3. Verify real host menu labels, tooltip, ring buffers and scene totals through read-only integration observations, never inferred from offers. |
| G3 | Exercise real settings actions and panel keys, invalid rollback, budget and cycle recomputation, source switch, interval reset, independent pie/ratio, empty text and cost-only. Check launch adapter On/Off/approval/failure, unavailable live feedback, duplicate process lock and reacquisition after exit. |
| G4 | Hold worker at a barrier during read and again before delivery. Keep pumping, issue refresh bursts, edit, cancel, deliver late success/error twice. Assert one follow-up, no stale display, recovery, reopen during close and native quit during work. Require join, balanced releases and no draw after retirement. Use bounded timeouts with failure and full reap. |
| G5 | Missing file, malformed/pending tail, unknown price, clock rollback, arithmetic and ID maxima, allocation failure at each owned allocation, admission rejection, Behind/resync and terminal cleanup. Check both surfaces and retry after repair. |
| G6 | Prove over general states that only the current live job can advance data, duplicate consumption is inert, quit is absorbing for dispatch/publication, one pending bit suffices and checked cell folding conserves lanes. Compare Lean vectors to production decisions. Quint init/step/safe and named _run witnesses cover cancel, edit, duplicate, quit, reject and recovery. Replay every observable from real step after each input. |

Keep previous tests. Use mise run build:port-raven, .raven/raven, standalone
Rust Quint and bounded TLC, debug and optimized tests, dependency helper on
headless and app entries, UI boundary, existing resident native checks,
check.py with pristine/failing mutant/restored and mise run test. Include
app collection and attributes above in check.py. Report bounds, seeds,
actual native observations and theorem scope separately. Record foreground
exit codes and complete logs under .raven, with scratch from scripts/odin_paths.py
then mktemp under the hash. No skipped native run counts as success.

## Stage report | reference reconciliation

Base is .raven/usage-migration/reference-f30689398f1c.h00p_dlp/.
The inventory audit below preserves exact paths, source line or dispatch
dependencies and case text. The following decisions apply by behavior across
all matching rows, including older plans and test headings. Paths in braces
denote alternatives. Fixture IDs are proposed acceptance criteria.

| Evidence relative to base | Decision and remaining gap |
|---|---|
| crates/ai-usage-app/src/{main,lib,runtime,state_lock,child_manager,control_protocol,control_server,tray_runtime}.rs, src/bin/ai-usage-gauge-ui.rs within that crate, tests/{app_cli_and_sync_tests,resident_control_and_menu_tests}.rs | G1/G3/G4 replace authenticated discovery, port/token parsing, child ownership and offline transition with explicit arguments, exclusive lock, one settings writer and revoke-before-release. Retire HTTP codes, descriptors and standalone UI modes. Keep committed success, partial and failure distinct. |
| crates/ai-usage-app/src/{tray_menu,tray_icons,settings_model,launch_at_login}.rs and tests/{menu_and_settings_model_tests,tray_icons_tests}.rs, design-docs/user-qa/2026-10-31-ratio-text-decisions.md | G2/G3/G5 use existing tray_model and tray_host for sole icon, fill, fractional text, warnings, masks, checkmarks, tooltip and unavailable state. Later ratio decisions supersede fixed title. Retain prior raster tests. Vendor gauges, command badges and login flows await limits. |
| crates/ai-usage-app/src/{dashboard_model,ui/backend,ui/settings,ui/dashboard}.rs and tests/dashboard_model_and_ui_backend_tests.rs, crates/ai-usage-core/src/{aggregation/snapshot_service,state/app_state}.rs and tests/sessions_and_refresh_tests.rs | G1–G5 replace independent fetches with one bounded projection, suppress stale work and validate edits before publication. Storage owns durable writes, custom resets and relaunch restore. Advanced panes, directory labels, stacked charts and filters remain views work. |
| design-docs/e2e/{menubar-computer-use,results/2026-07-16-computer-use}.md, design-docs/screenshots/menu-bar-{menu,status}.png, design-docs/product-hunt/2026-11-15/ | E2E-001 through 004 map to G2/G3, 005 and 010 to G5 source failure, 009 to G3 adapter, 011 to future remote recovery. Assets are visual references only. No pixel parity, translucency, scale, sleep/wake or real login certification. |
| design-docs/specs/{architecture,design-pure-gpui-migration,design-rust-tauri-migration,design-dashboard-light-theme-and-flat-icons}.md, impl-plans/active/gpui-0{1,3,5,6,7}-*.md and gpui-migration-20261211-dispatch.json | G2/G4 preserve idle release, one owner, coalescing and on-demand windows. Gekko owns native UI and rendering. Drop old workspace, process, server and packaging tasks. |
| impl-plans/active/{ccusage-gauge,rust-08-tray-icon-renderer,rust-12-tauri-tray-app,rl-08-menubar-views,rl-09-integration-wiring,rl-10-menubar-wiring}.md, impl-plans/completed/{ltf-*,rt-*,kiro-04-*,dashboard-11-*} and related dispatch manifests | G2/G3 replace historical icon/asset builds and browser wiring. Keep display choices. Dispatch ordering, progress logs, file splits and release gates supply provenance only. |
| frontend/src/{App.tsx,dashboardAutoRefresh.ts,api.ts,DashboardComponents.tsx,DashboardLayout.tsx,RangeControls.tsx} | G2/G4/G5 move interval, pending, retry and focus catch-up to the resident pump, even while closed. Browser routes and full range/pie interaction deferred to query/views. |
| verification/{AppInvariants.lean,aeneas/README.md} | G6 restates stale_generation_cannot_mutate and single-flight safety over actual job ownership. Keep tray tests for cost_only_hides_budget_ratio. No inherited proof credit for threading or UI. |
| .riela/workflows/ccusage-gauge-remote-validation-loop/prompts/{codex-review,fable-proposal}.md | Historical evidence only. G5 borrows degraded/recovered sequencing. No remote execution. |

Other resident search hits concerning CLI/HTTP, provider commands, SSH,
machine administration, sandbox bookmarks, build assets and shipping map to
the corresponding later README stages. No claim of closing those rows.

Evidence directory is
`.raven/ai-usage-gauge-1a6192fc7a80/gauge-design.m58UiHZt/`.
Initial inventory.log exited 1 on dispatch line “-”. reconcile.log exited 1
on empty dependency whitespace. Final checked.log exited 0 after matching
normalized dispatch entries and source lines. Of 165 resident source rows,
157 paths exist. Of 159 resident cases, 152 matched. Outside this archive
are src/{lib,main}.rs and frontend/tests/{api,appMarkupGuards,flatThemeStyles,
machineAdminPanel,machineForm,rangeControls}.test.ts. Seven missing cases
are machine administration and range controls, deferred to remote/views.
No implementation commit or passing G1–G6 evidence exists at design time.

## Realtime system monitor

The host owns the Darwin sampler. Demand is evaluated after input and settings changes; an enabled menu item or visible System panel requests samples at a deadline-preserving one-second cadence. Rising demand resets the CPU baseline without moving the deadline. A failed clock read still records demand and resets on a rising edge, but never samples, moves the deadline, or bounds idle. The idle bound applies only with demand, an initialized sampler, and a valid clock. `system-monitor-v1` stores the six-bit mask; reads do not write, and writes require the instance lock. The live mask survives save failures.
