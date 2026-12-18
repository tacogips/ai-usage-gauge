# Resident dashboard surface | implementation report

Production implementation of the approved design in [design.md](design.md)
(review: [design-review.md](design-review.md), proofs:
[proofs/Verified.lean](proofs/Verified.lean)). Scope: this stage only.
Settings and refresh policy are unchanged; the tray, activation and data
paths are unchanged; no vendor files were modified.

## What was built

* `odin/dashboard_surface` (new, pure): `Page`, `Sample`, `State`, `Plan`,
  `decide` (exact transition table; out-of-range enums and impossible
  transitions reject with the previous state and zero alpha) and
  `straight` (returns the zero sentinel for rejected plans, N4). No Gekko
  or platform imports; the package root builds alone (deps.py: closure is
  exactly itself). Root tests cover all 32 state/sample/page combinations
  against an independent oracle, sticky latch, fresh reset, and the
  `straight` guards.
* `odin/dashboard_scene`: `init_resident` shares `init`'s initialization
  behind an immutable per-scene style flag. Resident scenes skip only the
  root `C_BG` fill in every mode; ordinary `init` output is unchanged.
  Resident palette (N2): muted text `(0.23,0.27,0.32)`, teal
  `(0.03,0.43,0.42)`, olive swatch `(0.38,0.47,0.06)` (was 2.77:1 on
  white), plot hover ring `(0.74,0.40,0.00)`, and a light inner focus
  stroke on dark selected buttons (C_FOCUS on C_BTN_ON is 1.88:1; white
  is 9.66:1). WCAG 2.1 linearization uses exponent 2.4 (N3).
* `odin/dashboard_paint`: `draw_with_clear` / `capture_with_clear` thread
  a `[4]f32` straight clear through the existing private submit into
  `gp.Scene.clear`; `draw`/`capture` keep the opaque `CLEAR` defaults and
  all validation precedence.
* `odin/resident_app`: `dashboard_request()` returns
  `win.Backdrop_Request{.Blurred, true}` in the actual Open config.
  `decode_surface` is a named-field whitelist for exactly the three
  verified Gekko rows. `h_init` seeds the attempt `State` from the first
  verified sample (invalid rejects init); `h_draw` resamples, decodes and
  decides per draw for the active page, fails invalid decisions as
  `.Paint/.Draw/.Bad_Input` before submission, submits `straight(plan)`
  to the dashboard painter or the settings page, and publishes the next
  state only after success. The dedicated settings scene is now an empty
  committed `ui.Window` (no full-viewport decoration) drawn with the
  settings straight clear. `h_close` copies the final live appearance
  before unbinding. Test-only submit-seam scalars are recorded under
  `ODIN_TEST` on the package-private attempt (N1); the production-absence
  probes in `check.py` remain valid.
* `odin/resident_app/check.py` (N1, exact paths only): added
  `odin/dashboard_surface` to `APP_DIRS`, `vendor/gekko/window/backdrop`
  to `TRANSITIVE_DIRS`, and `dashboard_surface` to `make_ctl_tree` sibs.
* `dashboard_surface_live` (S3): unconditional inline `@(test)` in
  `odin/resident_app/dashboard_surface_live_test.odin`. It runs S1
  vectors through public `gekko:window/backdrop` resolve/refresh (all
  reduced/supported pairs, downgrade latch, reopen, invalid tuples,
  explicit opaque requests), S2 captures of the production resident
  scene and settings scene over both backings (premultiplied gap bytes,
  opaque card/ink/bar interiors, WCAG 2.4 contrast minima), then drives
  the real `run` path with a generated snapshot: synthetic mouse on a
  range control and a gap miss through the live view, Tab/navigation
  through the installed key hook, live resize, settings submission with
  dashboard-input isolation and drained Tab/Escape panel keys, frozen
  idle redraws, close/reopen with per-serial Ended appearance and GPU
  counts. It prints `GAUGE_SURFACE_OK` once on its own line only after
  every check passes (N5: no LEAK_RE tokens in its diagnostics).
* S4: [model.qnt](model.qnt) (finite enums; `safe` invariant; nine
  `_run` witnesses), [replay/main.odin](replay/main.odin) (directed
  checks, ITF replay through production `decide`, `--table`),
  [check.py](check.py) (Odin/Lean/Quint/replay gates, 32-row
  differential table vs a Python oracle, and pristine/killed/restored
  mutation controls for latch, alpha, occluding fill and ignored clear
  on isolated copies).

Typed key events in the live test go through the installed attempt key
hook proc (`attempt_hooks().key`), because Gekko publishes no
synthetic-key sender and AppKit event construction is outside the
package boundary (`tests/ui_boundary.py`). Mouse, resize and all paint
submission go through the real public window/view paths.

## Verification evidence

All checks ran in the foreground in this sandbox. The sandbox seatbelt
denies window-server and Metal device access (existing, unmodified
suites fail identically: `dashboard_paint` captures return `Metal`,
`begin_accessory` returns `Native_Failure`), so S2 pixel assertions and
the live S3 run could not complete here; they are written to pass under
`scripts/migration/surface_live.py` in a window-server session, which
is the verifier's gate. No stage result below is claimed from an
incomplete log.

* `odin/dashboard_surface` tests (none+speed): PASS (4 tests).
* `odin/dashboard_scene` suite: PASS none 17/17 (before the resident
  test was added) and speed 18/18 including
  `resident_scene_has_no_root_fill`.
* `odin/resident_app` non-live suite: PASS 37/37 (none, memory
  tracking). The live test and staged smokes require a window server.
* Lean: `raven lean prove odin/dashboard_surface/proofs/Verified.lean`
  PASS (via check.py, axiom audit ok).
* Quint: `quint check` PASS; nine `_run` tests PASS (rust backend);
  `raven quint test model.qnt safe 1000 60 12345` with
  `RAVEN_RUNNER=odin/dashboard_surface/replay`: PASS, no violation,
  replay `files=1000 checks=554971`. Bounded TLC (`quint verify`,
  Apalache) could not run in this sandbox (temp creation denied);
  depth/state counts are therefore unreported, not claimed.
* `odin/dashboard_surface/check.py`: PASS in the complete run logged
  at `.raven/gauge-dashboard_surface-check.log` (all pristine gates,
  differential table, and latch/alpha/occluding-fill/ignored-clear
  mutants killed with restored copies passing).
* `dashboard_paint` suite here: 13 failures, all downstream of the
  sandbox `Metal` capture error (the default `draw`/`capture` paths are
  byte-identical in behavior; only the clear source changed).
* deps.py closures: `odin/dashboard_surface` alone (no Gekko);
  `odin/resident_app` includes `odin/dashboard_surface` and
  `vendor/gekko/window/backdrop` exactly as registered in check.py.
* S1 evidence from the live-test run in this sandbox: all resolve/
  refresh/invalid/opaque checks printed `ok=true` before the
  environment-blocked capture and accessory steps.

## Post-review fixes (verify retry)

* `scripts/migration/surface_live.py` uses bare `-vet`, which vets the
  `quint-odin` dependency pulled into the resident test closure by
  `dashboard_scene/replay_test.odin` and previously failed compilation
  there (unused `os`/`mem` imports used only by uninstantiated generic
  runners, and a shadowed `is_obj` in `quint-odin/itf.odin`). Minimal
  behavior-preserving fixes in `quint-odin/{replay,driver,contract}.odin`
  (file-private keep-alive references) and `quint-odin/itf.odin`
  (shadow rename) make the bare-vet live command compile; the
  `quint-odin` suite passes 26/26. No gate script was changed.
* Live-driver hangs fixed by auditing the reducer: the second
  navigation key is now Tab (Right-arrow is ignored unless Day focus
  is active, so it produced no redraw to settle on), and the gap-miss
  step synchronizes on ten live pumps instead of a newer draw (a miss
  may legitimately produce none).
* S2 swatch checks corrected for this fixture: the two-provider
  snapshot never selects the olive row, so olive is verified by
  computed contrast (all resident swatches >= 3:1 on white; olive
  5.01:1) and present-row swatch ink is checked in pixels instead.
* The post-close idle count now resets on entering the closed stage
  (six genuine post-close pumps), and the aggregate also requires
  `Severity.Clean` (the baseline smoke precedent).
* Rerun evidence in this sandbox: `dashboard_surface` tests PASS
  (none+speed, 4/4); `dashboard_scene` PASS 18/18;
  `resident_app` 37 pass with only `dashboard_surface_live`
  (sandbox Metal/accessory denial) and the two env-gated smokes
  failing; quint check + nine `_run` tests PASS; replay directed and
  32-row table PASS; bare-vet `surface_live.py` compile PASS
  (runtime still sandbox-blocked on Metal/window-server access).
  Lean prove and Quint simulation need `.raven` writes this sandbox
  denies; both passed in the earlier complete check
  (`.raven/gauge-dashboard_surface-check.log`) on unchanged files.

## Verify retry: live-driver gap-miss deadlock

The verify attempt (`passed=false`, comm-000008) ran
`scripts/migration/surface_live.py` in a window-server session: S1, S2
captures and the live blur/clear/scene/mouse-range checks all passed,
then the driver hit its 60-second deadline after `s3_mouse_range`.
Root cause was in the test driver only, not production: stage-1 sub-step
2 waited for a *newer* settled draw (`surface_settled_newer`) before
sending the gap-miss click, but no input was pending, so no newer draw
could ever arrive. The wait now gates on the current settled frame
(`frame_done(v)`); the click is sent synchronously through the live
view, and the following ten live pumps (already in the driver) are the
synchronization before the unchanged-range assertion. Every later
stage was re-audited against the production reducer for the same
wait-before-send pattern: Tab steps send first and wait for the redraw
their changed flag causes; resize sends first and waits for the Gekko
geometry invalidation; settings activation/deactivation, panel-key
drain, idle-freeze, close/reopen and quit waits are all triggered by a
preceding production request, so no other stage waits on an event it
itself must produce.

Evidence from this sandbox (Metal/window-server denied here, so the
live S2/S3 completion remains the verifier's gate; logs under
`/tmp/surface-gates.K73U1P/`): bare-vet compile of the edited
`dashboard_surface_live` PASS (test binary builds and runs; it then
fails only on the sandbox `Metal` capture denial); full
`odin/dashboard_surface/check.py` re-run from an isolated `/tmp`
mirror PASS on every gate except `mutant-ignored-clear-pristine`,
which fails solely on the same sandbox `Metal` capture denial
(`capture_with_clear_threads_the_clear` expected `None`, got `Metal`);
lean-prove PASS in that mirror run; `dashboard_surface` tests PASS
none+speed 4/4; `dashboard_scene` PASS 18/18; `resident_app`
non-live suite PASS 37/37 (none, memory tracking); quint check and
nine `_run` tests PASS; quint simulate (20 traces) + replay PASS
(`replay-trace: ok files=20 checks=11079`); 32-row differential table
PASS. `tests/ui_boundary.py` and direct `raven lean prove` fail in
this sandbox only on `.raven` write denial (`PermissionError` on
mkdtemp under `.raven`), not on any source assertion.

## Review retry: blocking findings B1–B3 (comm-000012)

Addresses every blocking item in [review.md](review.md); production
policy (`surface.odin`, `Verified.lean`, design) unchanged.

* **B1 (S2 pixels).** `surface_s2` now validates every capture
  (`BGRA8_Unorm`, positive size, `stride >= width*4`,
  `len(data) >= height*stride`) before bounds-checked indexing, and
  composes the *captured* premultiplied gap bytes over owned black/white
  with `C + ((255-A)*backing)/255`: both composites must match the
  straight reference within two bytes, blur gap composites strictly
  separate, the solid fallback gap composites are identical, and opaque
  interiors (card, text, muted, teal/indigo bars, plot, both button
  states) are backing-invariant. WCAG 2.1 (`^2.4`) contrasts are
  computed from composited captured samples (nearest opaque sample per
  ink class; coordinates/RGBA/both composites/minima logged), covering
  text and muted header/axes over both gap composites, button states,
  teal and `C_INDIGO` bars over the captured plot field, captured
  swatch rows and all six resident swatches over the captured white
  card, and settings labels over both settings-gap composites. Added
  `1x` and `2x` captures, a before/after-resize capture, solid-fallback
  composite checks, and a labels-omitted comparison capture (new
  `dp.capture_with_clear_no_labels`): glyph ink changes, the gap is
  byte-identical. `dashboard_scene/resident_test.odin` now covers all
  five modes (Loading, Error, Undersized, Empty, Normal) for the
  no-full-viewport-fill rule and the resident white inner focus stroke
  on the focused selected control (absent in the ordinary scene).
* **B2 (S3 live).** New `ODIN_TEST` seams `test_scene_pick` and
  `test_close_appearance`; the live driver verifies `ds.pick` on a
  range control, a nonzero `.Day` bar and the gap (before and at the
  resized geometry, and again after the settings return), clicks a
  nonzero `.Day` bar through the live view and checks `pin` on the
  settled redraw, waits eight live pumps after the settings-isolation
  click before asserting isolation, feeds the drained-Tab panel focus
  forward (`Budget -> Interval` through `Input.panel`) and awaits the
  newer settings submission before Escape, freezes `v.gpu.submitted`
  alongside draw sequence and clears over the six idle pumps, and
  compares `h_close`'s copied `close_appearance` with
  `e.result.appearance` in `Ended` for both attempts (part of the
  aggregate). N2: `test_settings_clears` now returns the dedicated
  `test_last_settings_clear` field.
* **B3 (S4 gates).** `model.qnt` gains the `open` phase: Close clears
  it, Step/Resize/Panel while closed are no-op idle records (never a
  draw), only an accepted Reopen re-enters; `closed_idle_run` witness
  added (ten `_run` witnesses). `replay/main.odin` strictly requires
  exactly the nine typed `st` fields, whitelists ops, enforces exact
  `prior` per op (`Invalid` only on Reopen) and the open phase.
  `check.py` now (a) differentially evaluates `proofs/Verified.lean`
  (`allCases`/`decide`) with `lean --run` on a scratch copy and compares
  all 32 rows against production Odin and the Python oracle, (b) runs
  bounded TLC (`quint verify --backend tlc --invariant safe`, reporting
  generated/distinct states and depth), (c) runs tampered-trace
  negative controls (bogus op, missing `fault`, wrong alpha, stale
  Reopen prior, step-after-close: all exit 1; a correct idle
  step-after-close exits 0), and (d) re-runs the restored test for all
  four mutations (the mutant `-out` path is now absolute so restored
  runs execute in the isolated tree). New headless S1 unit tests
  (`surface_policy_test.odin`) exercise the production
  `seed_surface`/`draw_plan` decisions behind `h_init`/`h_draw`:
  invalid appearances and impossible transitions reject as
  `.Paint/.Draw/.Bad_Input` plans without mutating `surface_state`.

Evidence in this sandbox (foreground; complete per-stage logs under
`/tmp/surfcheck.B3/.raven/dashboard-surface-check.l33u_nnh/logs/` from
an isolated `/tmp` mirror, since this sandbox denies writes to the
checkout `.raven`): `dashboard_surface` PASS none+speed 4/4;
`dashboard_scene` PASS none+speed 19/19 (new all-modes test included);
`resident_app` 42 tests, 39 pass — failures are exactly
`dashboard_surface_live` (sandbox `Metal`/`Accessory` denial, S1 all
`ok=true`, no `GAUGE_SURFACE_OK`) and the two env-gated smokes;
`dashboard_paint` 13 failures, all the pre-existing sandbox `Metal`
denial (unchanged count). Lean prove PASS; quint check PASS; ten
`_run` witnesses PASS (rust); `quint verify --backend tlc` could not
run here (`mktemp: mkdtemp failed ... Operation not permitted` inside
Quint/Apalache temp creation — the stage is wired in `check.py` and
remains a verifier-environment gate, no TLC counts claimed); replay
directed PASS (9 checks), simulated 20 traces PASS, 32-row table PASS,
Lean differential 32/32 PASS, all tamper controls PASS; mutants
latch/alpha/occluding-fill pristine+killed (assertion failures)+
restored PASS, ignored-clear pristine/restored fail only on the sandbox
`Metal` denial (its kill is not independently distinguishable here, as
before). `odin/dashboard_surface` root builds alone; deps closure is
exactly itself. N1 (`quint-odin` `-vet` hygiene) untouched this retry
— still a coordinator decision. `surface_live.py` live completion
remains the window-server verifier gate.

## Verify retry: labels-omitted capture bounds trap (comm-000015)

The verify attempt (`passed=false`, comm-000015) ran
`scripts/migration/surface_live.py` in a window-server session: S1 and
every S2 check through `s2_swatch_contrast` passed on real captured
pixels, then the test trapped at `odin/dashboard_paint/paint.odin:241`
(`0 is out of range 0..<0`) before the labels-omitted comparison.

Root cause: `submit` computed `n = 0 if omit_labels else len(v.labels)`
and sliced `used := st.scratch[:n]`, but the copy loop still iterated
**all** scene labels (`for l, i in v.labels { used[i] = ... }`), so
`capture_with_clear_no_labels` indexed a zero-length scratch on the
first label. Fix (in `odin/dashboard_paint/paint.odin` submit): iterate
exactly the admitted prefix, `for i in 0 ..< n { l := v.labels[i]; ... }`
— identical behavior when labels are admitted, empty when omitted.
Regression coverage: `capture_with_clear_threads_the_clear` in
`odin/dashboard_paint/clear_test.odin` now also captures with
`capture_with_clear_no_labels` on a scene asserted to carry labels
(assertion observed passing here; the capture itself needs Metal).
Also corrected `s2_solid_gap_opaque` to compare against
`solid_clear[0]` (same RGB value, honest name).

Evidence in this sandbox (foreground; Metal/window-server denied
here, so live completion remains the verifier's gate): mirror run of
`odin/dashboard_surface/check.py` PASS on every gate except the four
sandbox denials — `lean-prove` (mise trust in the mirror; re-run with
the mirror trusted: PASS, axiom audit ok), `quint-tlc` (Apalache
`mktemp` denial here; PASS in the verifier environment, 6921
generated / 173 distinct), and `mutant-ignored-clear-{pristine,restored}`
(sandbox `Metal` denial, kill also exits 1). New gates all PASS:
Lean differential 32/32, five tamper controls rejected, synthetic
idle accepted, latch/alpha/occluding-fill pristine+killed+restored.
`surface_live.py` in this sandbox: S1 all `ok=true`; the five S2
capture checks fail only on the sandbox `Metal` denial (no trap, no
`GAUGE_SURFACE_OK` claimed). The labels-omitted capture itself is
inside the successful-blur-capture branch, which this sandbox cannot
reach; in the verifier environment that branch now executes the
fixed prefix loop. `odin/dashboard_scene` PASS 19/19 (none and
speed). `odin/dashboard_paint`: 19 tests, 13 fail — every failure is
the pre-existing sandbox `Metal` denial (unchanged count);
`clear_test` reports only `expected None, got Metal` at its three
captures, no bounds trap, and its labels-present assertion passes.
`odin/resident_app`: 42 tests, 39 pass; failures are exactly
`dashboard_surface_live` (sandbox Metal/Accessory denial; S1 all
`ok=true`, no `GAUGE_SURFACE_OK`) and the two env-gated smokes. The
headless S1 policy tests pass inside that run.

## Verify retry: 2x capture painter binding (comm-000018)

The verify attempt (`passed=false`, comm-000018) ran
`scripts/migration/surface_live.py` in a window-server session:
`odin/dashboard_surface/check.py` PASS on every gate (Lean differential
32/32, bounded TLC 6921 generated / 173 distinct, five tamper controls
rejected, all four mutants pristine+killed+restored), and every S2/S3
live check passed except `s2_capture_blur_2x ok=false`, which made the
aggregate fail (`missing validated live surface evidence for none`).

Root cause was in the test driver only, not production: `surface_s2`
reused the first capture painter `p` for the second (2x) scene `sc2`,
but `dashboard_paint` submit binds a painter to the first scene it
submits (`owner_admits`, `paint.odin` scene check), so the 2x capture
was rejected as a different bound scene before any pixels were read.
Fix: the 2x capture now uses its own `dp.Painter` (`p2x`, destroyed by
defer), and logs `err`/dimensions/stride/format as
`SURFACE_EVIDENCE s2 capture_blur_2x ...`. A binding rejection returns
`Not_Ready`; in this sandbox the fixed capture now returns `Metal`
(the sandbox device denial, identical to the 1x capture) with
`s2_painter_init_2x ok=true`, proving the binding no longer blocks
before the GPU capture attempt. Live completion at 2x (1920x1440
premultiplied gap within tolerance, teal bars, white composite) remains
the window-server verifier gate, as with the other S2 captures.

Evidence in this sandbox (foreground): `dashboard_surface` tests PASS
none+speed 4/4; `dashboard_scene` PASS none 19/19; resident S1 policy
tests PASS 2/2; quint check PASS and ten `_run` witnesses PASS (rust,
incl. `closed_idle_run`); replay directed PASS (9 checks) and `--table`
32 rows; `dashboard_paint` 13 failures all the sandbox `Metal` denial
(unchanged count); `tests/ui_boundary.py` fails only on the sandbox
`.raven` write denial in `deps.py` (`PermissionError` on mkdtemp, PASS
in the verifier log above). `surface_live.py` (none build reached,
sandbox `Metal` denial on all captures, `Accessory/Launch` fatal for
S3 — pre-existing environment limits) shows S1 all `ok=true`,
`s2_painter_init_2x ok=true`, `s2_capture_blur_2x err=Metal` (not
`Not_Ready`). No `GAUGE_SURFACE_OK` claimed here.

## Review retry: S3 no-op range and settings-return checks (comm-000022)

Addresses B1/N2/N3 from the comm-000022 review; production policy
(`odin/dashboard_surface`, scene, paint, resident host) unchanged.

* **B1 (S3 live driver).** The range-control checks previously clicked
  `Target{.Range, 1, .Cost}` (`.Days7`), already the default selection
  (`dashboard_state.init` sets `.Days7`), so the mouse-range, resize,
  settings-isolation and settings-return assertions were no-ops. The
  driver now verifies `ds.pick` on `Range 2` (`.Days30`) first, clicks
  it through the live view, and asserts
  `range != range_before && range == .Days30`
  (`s3_mouse_range`), `.Days30` after resize
  (`s3_resize_range_kept`), while the settings panel suppresses a
  `Range 0` click (`s3_settings_isolation`), and on settings return
  (`s3_settings_return_range`). The resized Day-bar click now iterates
  `0..<dst.days_in_range(c.range_before)` (30 under `.Days30`) instead
  of a hardcoded 7. The settings-return baseline is no longer the
  stage-3 sub-step-0 snapshot: sub-step 8 now also awaits
  `frame_done(v)` with settings clears past its baseline before
  Escape, sub-step 4 records `base_seq = v.draw_sequence` and
  `base_clears` from `test_last_clear()` at the return, and stage 4
  requires `frame_done && draw_sequence > base_seq &&
  test_clears > base_clears` plus `test_last_clear()` equal to the
  dashboard blur clear (`s3_settings_return_clear`, coordinates/
  counts logged) — the earlier settings redraw can no longer satisfy
  the return check, and a return emitting zero dashboard redraws
  fails it.
* **N2 (`check.py`).** The bounded-TLC report regex now matches
  `depth of the complete state graph search is (\d+)` (with the prior
  `depth\s+...` form as fallback) instead of printing `depth=?`.
  Observed TLC counts (verifier environment, `quint-tlc.log`):
  6921 states generated, 173 distinct, depth 6.
* **N3.** Removed the unused `surface_over` helper from
  `dashboard_surface_live_test.odin`; this report and `tests.md` now
  carry the TLC counts above.

N1 (`quint-odin` `-vet` hygiene) remains a coordinator decision,
untouched this retry.

## Remaining gaps

* Live S2/S3 completion and `surface_live.py` (both Mac builds) in a
  window-server session; repository-wide `mise run test` and the
  resident_app/dashboard_paint full check.py suites in the same
  environment.
* Bounded TLC now reports depth/state counts (6921 generated,
  173 distinct, depth 6); only its in-sandbox rerun is blocked by the
  Apalache temp denial noted in earlier sections.
* 30 inventory-only absent reference source paths (172 case rows) in
  the supplied extraction (317/347 sources, 1804/1976 cases present).
* Manual on-device evidence: desktop WindowServer blur over light/dark
  windows, native titlebar interactions, display migration, sleep/wake,
  live OS Reduce Transparency toggling.
* Later gates: system light/dark theme, Bento layouts, persistence,
  vendor limits, SSH remotes, packaging.

## Replacement decisions and fixture ids

As recorded in design.md (GPUI blur/titlebar plumbing replaced by
Gekko backdrop requests plus pure `dashboard_surface` policy; opaque
full-viewport fills replaced by straight-alpha clears; CSS/GPUI visual
checks replaced by S2 readback and S3 live checks; Rust/Aeneas smoke
replaced by Lean/Quint/replay/mutation controls). Fixture ids: S1
decisions and recovery, S2 pixels and contrast, S3
`dashboard_surface_live`, S4 independent verification.
