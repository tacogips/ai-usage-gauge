# Resident dashboard surface | design and migration report

Design stage only. Review the invariants below before implementation. No prior
surface review or check log was present. No runtime, proof or visual pass is
claimed. Scope is the existing resident dashboard and its in-window settings
page. Keep the tray, activation, data, settings and refresh policies unchanged.

## What the current tree does

* resident_app/app.odin issues a 960 × 720 Open with activation and normal
  keys, omitting appearance. dashboard.odin prepares the scene before a
  window exists. Its Host.draw chooses either dp.draw or draw_settings_page.
* dashboard_scene/build.odin:454 paints C_BG across the viewport even before
  selecting the content mode. dashboard_paint/paint.odin:237 always submits
  the dark opaque CLEAR. Changing just the clear leaves a solid light window.
  commit_settings_scene adds another full dark decoration to the dedicated
  settings window and draw_settings_page repeats that color as its clear.
* vendor/gekko/window/backdrop/design.md, backdrop.odin and ../session.odin
  distinguish a copied request, a verified live snapshot and the last verified
  result. Gekko owns preference sampling, material installation, refresh,
  sticky downgrade, invalidation, backing, presentation and GPU drain.
  vendor/gekko/scene_paint/lifecycle_test.odin covers an empty committed frame.

## Contract for review

One verified sample governs one draw. A gap transmits exactly when this
attempt's verified surface still permits transmission. A solid fallback is
legible without any material. No surface transition may change a target,
focus, selection, snapshot, generation policy or scheduling decision.

Use an allocation-free value package at odin/dashboard_surface with no Gekko,
platform, model or replay imports, including root tests. Use u8 enums and
bools. The following are proposed signatures and values for implementation.

| Interface | Meaning |
| --- | --- |
| Page | Dashboard or Settings |
| Sample | Invalid, Blur, Reduced or Unsupported |
| State | one field last, initially Invalid (no verified sample) |
| Plan | ok bool, next State, page Page, alpha_pct u8 |
| decide(previous State, sample Sample, page Page) → Plan | pure candidate decision, no writes |
| straight(plan Plan) → [4]f32 | accepted plans only, RGB below and alpha_pct / 100 in f32 |

In resident_app define a private dashboard_request() returning win.Backdrop_Request
with .Blurred and transparent_titlebar true. Put it in the actual Open config.
Map win.Appearance to Sample by named fields, never numeric enum casts.
Require valid and exactly one row below. All other tuples including unverified
zero, unexpected transparent, wrong titlebar or fallback mismatch give Invalid.
This decoder is specific to the resident request. Leave generic opaque clients
and their explicit config, chrome and paint requests alone.

| Surface | Transparent titlebar | Fallback | Sample | Dashboard / settings alpha percent |
| --- | --- | --- | --- | --- |
| Blurred | true | None | Blur | 82 / 88 |
| Opaque | false | Reduced_Transparency | Reduced | 100 / 100 |
| Opaque | false | Unsupported_Material | Unsupported | 100 / 100 |

On the first verified sample accept any row. From Blur accept Blur or Reduced.
From either solid row accept only the same row, including after the preference
clears. Gekko refresh leaves an initial unsupported result unchanged. Reject
impossible upgrades or changes of cause as a contract failure. Invalid input
never resets a live state. Rejection returns ok false, unchanged state and
zero alpha sentinel, never submitted. Success records the sampled row. Page
selects color only. Repetition is idempotent. A new Attempt starts empty.
The guard detects inconsistent sequences without polling OS preferences or
trying to install a material. Normal downgrade is a successful draw.

Dashboard straight RGB is (0.965, 0.969, 0.976), settings (0.07, 0.08, 0.10).
Keep these values even for fractional alpha. Only Gekko premultiplies.
Use the same RGB at alpha one for fallback. No global opacity. All submitted
glyph tints, bars, swatches, controls and indicators have alpha one. Natural
glyph edge coverage remains intact. Retain opaque local cards and plots.
For the resident palette darken muted text to (0.23, 0.27, 0.32), teal to
(0.03, 0.43, 0.42) and check every provider swatch against white, darkening
low-contrast orange and olive as necessary. Keep indigo and distinct selected
and unselected colors. Require at least 4.5:1 for text and 3:1 for data bars
against their immediate fields on both backing extremes. Preserve visible
focus outlines on selected and unselected buttons (use a light inner stroke
on dark selection) and a distinct ring on the plot. Check focused, hovered
and pinned states independently. Do not shrink hits or add intercepting
decorations. Fixed light content and dark settings are deliberate here.
Gekko's surface value does not describe system light/dark theme.

## Integration, failure order and ownership

1. Give dashboard_scene a separate init_resident with the same parameters
   as init, sharing private initialization. Set an immutable per-scene
   resident flag before the first staged build. Skip only the root C_BG
   fill for this style across Loading, Error, Undersized, Empty and Normal,
   including replacement, scrolling, input and resize. Select resident colors
   in the builder. Preserve ordinary init output and hit order. Keep the gap
   even on fallback where the clear alone supplies the solid field. No scene
   rebuild on appearance change. Keep stage_and_commit rollback, IDs, clips
   and layout. Commit an empty settings ui.Window at the existing metrics,
   with its own labels and no full-size decoration. Never draw dashboard
   commands beneath settings. Keep its resize and separate generation stream.
2. Add dashboard_paint.draw_with_clear(p, s, frame, clear) and
   capture_with_clear(p, s, clear), with clear of type [4]f32. Thread this
   value through the existing private submit into gp.Scene.clear. Preserve
   draw and capture with CLEAR and existing validation precedence, ownership,
   sequence exhaustion checks, scratch scrubbing and publication only on
   successful submit. Keep Host.scene unused. No additional render pass.
3. prepare_attempt owns one State on the existing stable Attempt. On any
   preparation failure unwind in reverse acquisition order. No window reads
   before binding. After attempt_of and the existing init refusal checks,
   validate win.current_appearance(w) in h_init, reject invalid before
   accepting the init and seed State on success. Preserve first error and
   existing init rejection cleanup. At every h_draw first check owner,
   serial, phase, window identity and mailbox fault, then sample again,
   decode and decide for panel_active_now. Never use a cached init plan or
   Ended result to paint. On invalid decision fail the draw as .Paint /
   .Draw / .Bad_Input before submission. Otherwise pass straight(plan)
   to dp.draw_with_clear or draw_settings_page and into its gp.Scene.
   Keep settings readiness, capacity and recommit checks. Publish next
   state, draw count and last_draw only after success. On paint failure
   record the first error and return false through the existing host path.
   Never retry with stale output, swallow a failed install or request a
   display from draw. Results may retain a valid appearance after failure.
4. h_resize continues through ds.on_resize and the existing mailbox error
   path. Gekko supplies geometry invalidation. On the next draw use current
   metrics and appearance, including if settings is active. A deferred frame
   stays deferred. No timer, worker, idle polling for appearance or extra
   redraw. h_close may copy the final live value before unbinding. Compare
   with Result.appearance in Ended, check success and GPU separately. Never
   dereference the window after close. Preserve drain before settings painter
   destruction, host teardown of the attached painter and idempotent rollback
   in release_attempt after Ended returns. Reopen uses fresh painters, scene,
   state and serial, even when the allocator reuses addresses.

Policy costs constant space and time, no arithmetic on generations or native
handles and no new allocation per frame. Keep 8192 quads, 8192 dashboard
labels and 32 settings labels, current text buffers and existing checked
capacity errors. Replace ring colors within existing geometry. Borrow labels,
commands and frame only through synchronous use, copy scalar observations
before scene mutation. Test captures own a separate painter per binding and
one gp.Pixels at a time, released with gp.release on every exit. At 960 × 720
and 2x the active BGRA payload is 11,059,200 bytes plus row padding. Validate
format, dimensions, stride and slice bounds before indexing. Compose samples
without retaining two more images. Only resident_app needs a new import of
../dashboard_surface. Check transitive closures with deps.py, no gekko
collection for the root, no verification imports for runtime. Allow only
exact new package paths where existing dependency checks require them.

## Acceptance fixtures

**S1 | decisions and recovery.** In resident tests feed dashboard_request
through public gekko:window/backdrop.resolve and refresh, then the production
decoder, decide and straight. Cover all reduced/supported pairs (reduction
first), true → false during blur, repeated refresh, resize and page switches
while latched, unsupported with preference changes, close and fresh resolve.
Enumerate invalid tuples and impossible transitions. Never change OS settings.
Check explicit opaque requests with both titlebar choices and old scene,
draw and capture defaults. Force preparation allocation failures, init refusal,
failed recommit and submit, stale callback, invalid metrics and exhausted
generation. Check first error, no spurious success and exactly-once release.

**S2 | actual pixels and contrast.** Capture the production committed dashboard
through dp.capture_with_clear, and the dedicated settings scene with the same
label construction and gp.capture. Use generated data with nonzero cost and
token bars. Exercise both live scene output and controlled S1 plans, 1x and
2x, before and after resize. Inspect ui commands, ds.view labels and actual
submitted clear, including settings. Verify nonempty uncovered margins and
no viewport decoration in every mode. Compare to a labels-omitted capture
to locate real glyph coverage within clips. Require solid interior glyph
samples in large text, controls, both charts and swatches. Check every tint.
Read BGRA8_Unorm premultiplied bytes, compare gap channels to round(255 ×
RGB × alpha) and A to round(255 × alpha) within one byte. Independently
compose the captured bytes over owned black and white in test code using
C + (255 − A) × backing / 255 per channel. Compare both to the straight
reference within two bytes. Require different gaps in blur, equal opaque
interiors and identical fallback gaps. Compute contrast from normalized
composited sRGB, linearizing c ≤ 0.04045 by c/12.92 and otherwise by
((c+0.055)/1.055)^2. Use luminance weights (0.2126,0.7152,0.0722) and
(lighter+0.05)/(darker+0.05). Include muted header, axes, button states,
settings labels, plot and provider bars. Log sample coordinates, RGBA, both
composites and minima. Offscreen readback plus arithmetic cannot measure
WindowServer blur intensity.

**S3 | dashboard_surface_live.** An unconditional Darwin inline @(test) in
odin/resident_app, run on the main thread by scripts/migration/surface_live.py.
Use run, native_smoke_test.odin fixture_make/snapshot_for and a bounded Next
and Observe driver with positive waits, a 60-second deadline and quit on
failure. No test environment switch, mock backend, direct native calls or
replacement view. Run S1 preference vectors and S2 pixel checks as required
parts of this test. Use test_scope only during callbacks. Observe actual
request, init, submitted frame values, draw and close snapshots and Ended
results per serial. A test-only scalar copy at the submit boundary may record
the actual clear and generation. Never reconstruct observed values from the
oracle. Require all of the following before success.

* Wait for settled drawing and verify the generated query total, visible
  labels, controls, opaque ink and contrast on the live scene. Require a
  verified blurred transparent-titlebar frame and fresh drawing on reopen.
  Record a genuine OS fallback separately and fail a missing blur witness.
* Use ds.find_target_point and ds.pick, then win.send_synthetic_mouse down/up
  at logical coordinates for another range and a nonzero bar. Check selection,
  pin, gap miss, keyboard focus and visible redraw. Exercise installed focus
  and key hooks with typed events (Tab, navigation), no global input. Request
  win.resize_content_by on the live window, await changed metrics and newer
  settled drawing. Recompute picks, verify focus and contrast again.
* Supply an active settings panel through Input.panel_present. Require an
  actual settings submission, readable labels, dashboard input isolation,
  Tab and Escape through the installed key hook and drained View.panel_keys.
  Feed the resulting panel focus and return state through Input. Check the
  restored dashboard selection, hits and a newer draw. No preference writes.
* After settling, require unchanged draw sequence, draw count and submitted
  count over at least six unchanged live pumps. Close, wait for Ended,
  require at least six successful idle pumps with zero draws and no live
  attempt, reopen and quit cleanly. For both serials check one accepted init,
  one close, successful result and settled submitted = finished = completed
  greater than zero with failed = 0. Log each interval and terminal counts.
  Preserve existing smoke tests and main.g2_live_close_reopen_quit including
  its closed update, totals, tray and quit assertions. G2 remains independent.
* Aggregate every check including cleanup and timeout status. Print
  `GAUGE_SURFACE_OK` exactly once on its own line only on complete success.
  Require successful single-test output in none and speed with memory
  tracking, Metal validation enabled and no diagnostics.

**S4 | independent verification.** Under dashboard_surface use proofs/Verified.lean
for general acceptance iff the transition table permits it, rejection identity,
exact alpha and bounds, sticky solid induction over arbitrary accepted histories,
page independence of state and fresh open reset. Prove ideal integer source-over
endpoint separation and opaque independence. Keep floating-point conversion,
native sampling, pixels and lifetimes outside the proof. Differentially compare
Lean and production Odin for every state/sample/page combination. In model.qnt
use init, step, safe and named _run witnesses for blur, both fallbacks,
downgrade, rejected upgrade, resize, panel, close and reopen. Track prior state,
op and inputs, accepted, next state, page, alpha and faults. Independently
specify effects and idle exclusion. Use finite enums, no unbounded counters,
Rust simulator and bounded TLC (report depth and states). Replay init and every
step through actual production decisions from decoded inputs, compare every
observable, reject corrupt rows. Run Raven's 1000 × 60 traces with seed 12345.
Minimize deterministic divergences under tests. In check.py require pristine,
targeted failing and restored runs on isolated copies for latch, alpha,
occluding fill and ignored clear mutations. Fail on wrong failure or timeout.
Keep proof fixed. Run the repository suite and strict stage verification in
the implementation verification phase. Preserve complete foreground logs,
paths and final statuses under .raven including .raven/gauge-dashboard_surface-check.log.
No incomplete run counts. No changes to gates or vendor code.

## Reference reconciliation and remaining evidence

Paths below are relative to
`.raven/usage-migration/reference-f30689398f1c.iii6t9ey/`.
S and C columns give physical lines of docs/migration/sources.tsv and
cases.tsv, including header line 1. Fixture IDs above are planned.

| S | C | Source and decision |
| --- | --- | --- |
| 52–58 | 4 (layout only) | crates/ai-usage-app/src/ui/mod.rs:73–80, dashboard.rs:89–97,938 and settings.rs:557 establish blur, transparent chrome and tinted content. S1–S3 replace GPUI launch and theme plumbing. Keep resident dimensions and in-window settings. Grid, panes, sidebar and layout persistence remain separate. |
| 176,178,184 | 250–253,264–267,282–283,383,385–387 | design-docs/specs/architecture.md, command.md and design-pure-gpui-migration.md:282–337. Preserve idle rendering exclusion and readable content over material in S2–S3. Retire separate process, window sizing and Bento widget requirements. System theme adaptation and full view parity remain open. |
| 270–272 | 963–980 especially 968–970,976, 984–993,998–999 | impl-plans/active/gpui-06-gpui-bento-ui.md:59–94,131, gpui-07-app-wiring-and-full-gate.md and gpui-migration-20261211-dispatch.json. S1–S4 replace historical launch and visual checks. Dispatch order, Rust tools, backend and refresh tests confer no appearance evidence. |
| 201,203–204,233,310 | 495–507,555–559,1621–1631 | frontend/src/App.tsx, DashboardComponents.tsx, DashboardLayout.tsx, styles.css and impl-plans/completed/dashboard-03-dark-flat-theme.md. Replace CSS geometry and theme tokens with S2 contrast and S3 pressed/focus checks. Browser theme storage is separate. C523 refers to editor focus loss. |
| 344–348 | no surface case | verification/AppInvariants.lean, Smoke.lean and aeneas/{Proof.lean,README.md,check.sh} supply no window appearance proof. S4 owns the new invariants. |
| 2–30 | no surface case | .riela/workflows/ccusage-gauge-{final-review,remote-implementation,remote-validation-loop}/ including prompts/codex-verify.md in the remote workflows. Retain independent evidence and recovery checks in S1–S4. No historical workflow execution, remote access or screenshot replay. |

The supplied extraction contains 317 of 347 indexed source paths and files
for 1804 of 1976 case rows. Missing frontend/tests, frontend build files and
top-level src files are inventory evidence only. Actual desktop composition
over controlled light and dark windows, native titlebar interactions, physical
display migration, sleep/wake and accessibility preference changes on device
remain manual evidence under docs/migration/README.md. No stage approval,
implementation result or wider migration closure follows from this design.

## Design check log

The sandbox denied writing .raven/dashboard-surface-design.log (exit 1).
Complete foreground rerun output for name, inventory and source checks follows.

```text
design fixture and API names present
sources 317/347
cases 1804/1976
74:            window_background: WindowBackgroundAppearance::Blurred,
77:                appears_transparent: true,
266:current_appearance :: proc(w: ^Window) -> Appearance {
106:resize_content_by :: proc(w: ^Window, dw, dh: f64) -> bool {
454:	b_fill(&b, b.vp, C_BG)
237:		clear      = CLEAR,
207:	if ui.add_decoration(&a.settings_win, vp, .Ordinary, ui.Color{0.07, 0.08, 0.1, 1}) != .None {
exit 0
```
