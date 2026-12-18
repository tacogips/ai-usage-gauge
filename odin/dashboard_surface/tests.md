# dashboard_surface tests (independent test stage)

Entry point, from the repository root:

    mise exec -- python -B odin/dashboard_surface/check.py

`check.py` uses strict exit status, writes complete per-stage logs under an
exclusive `.raven/dashboard-surface-check*/` run directory, hashes the guarded
files before/after mutation controls, and never mutates the real tree.

## Coverage

- `surface_test.odin`: exhaustive `decide` table (4 previous × 4 samples ×
  2 pages = 32 rows) against an independent oracle, sticky latch, fresh
  reset, out-of-range enum and zero-sentinel `straight` guards (N4).
- `model.qnt`: finite `init`/`step` with the `open` idle-exclusion phase, `safe`
  invariant, ten `_run` witnesses (`blur_run`, `closed_idle_run`, `close_reopen_run`, `downgrade_run`, `panel_run`,
  `reduced_fallback_run`, `rejected_cause_change_run`, `rejected_upgrade_run`,
  `resize_run`, `unsupported_run`).
- `replay/main.odin`: directed checks, ITF replay through production
  `decide`, `--table` for the 32-row differential table.
- `check.py` gates: Odin tests (none+speed, bad-memory failure), Lean prove
  (`proofs/Verified.lean`, axiom audit), `quint check`, quint `_run` tests
  (rust), bounded TLC (`quint verify --backend tlc`), replay
  directed/simulated traces, tampered-trace negative controls, the
  32-row differential table vs a Python oracle and directly vs
  `Verified.lean` via `lean --run`, and pristine/killed/restored
  mutation controls (latch, alpha, occluding fill, ignored clear) on
  isolated copies, restored copies re-run for all four.
- Integration tests owned with the neighbours: `dashboard_scene`
  `resident_scene_has_no_root_fill` and
  `resident_no_full_fill_all_modes_and_inner_focus_stroke` (all five modes,
  resident palette, inner focus stroke),
  `dashboard_paint` `capture_with_clear_threads_the_clear`,
  `resident_app.dashboard_surface_live` (S1 backdrop vectors, S2 captures,
  S3 live run; prints `GAUGE_SURFACE_OK` once only on aggregate success).

## Observed in this sandbox (test stage)

Run in a writable copy of the checkout under `$TMPDIR` (the checkout `.raven`
symlink is not writable in this sandbox), foreground, complete logs kept:

- `dashboard_surface/check.py`: PASS except `mutant-ignored-clear-pristine`,
  which fails only with the sandbox `Metal` capture error
  (`clear_test.odin:20/31 expected None, got Metal`). All other pristine
  gates pass (Odin none+speed, Lean prove, quint check + nine `_run`,
  replay directed, quint simulate, replay traces, 32-row differential
  table); latch/alpha/occluding-fill mutants are killed by their targeted
  assertions, and the restored latch copy passes. The ignored-clear mutant
  also exits 1 here, but by the same `Metal` error, so its kill is not
  independently distinguishable in this sandbox. Earlier complete run on
  unchanged files (`.raven/gauge-dashboard_surface-check.log`): full PASS,
  including `mutant-ignored-clear-pristine`.
- `dashboard_scene` (none+speed): PASS 18/18 each mode.
- `dashboard_paint`: 19 tests, 13 fail, every failure downstream of the
  sandbox `Metal` device error (pre-existing capture tests fail identically).
- `resident_app`: 40 tests, 37 pass. Failures are exactly
  `dashboard_surface_live` (S1 all `ok=true`; S2 `err=Metal`, S3
  `Accessory/Launch`, no `GAUGE_SURFACE_OK` printed) and the two
  env-gated smokes (`RESIDENT_SMOKE` unset).
- `quint-odin`: PASS 26/26. `dashboard_surface` root builds alone as an
  object with no Gekko collection: PASS.
- `scripts/migration/surface_live.py` (both-build driver): bare-`-vet`
  compile PASS (binary runs, Metal validation banner present); runtime
  rejected with `missing validated live surface evidence for none` on the
  same sandbox `Metal`/`Accessory` denial. No `GAUGE_SURFACE_OK`.
- Bounded TLC (`quint verify`, Apalache): could not run here
  (`mktemp: mkdtemp failed ... Operation not permitted` in this sandbox).

## Review retry observations (B1–B3, this sandbox)

- `dashboard_surface/check.py` from an isolated `/tmp` mirror
  (complete logs `/tmp/surfcheck.B3/.raven/dashboard-surface-check.l33u_nnh/logs/`):
  PASS every gate except `quint-tlc` (sandbox `mktemp` denial inside
  Quint/Apalache) and `mutant-ignored-clear-{pristine,restored}`
  (sandbox `Metal` denial; the kill exits 1 but is not independently
  distinguishable here). New gates observed PASS: Lean differential
  32/32 (`lean --run` vs Odin `--table` vs Python oracle), tampered
  traces rejected (bogus op, missing `fault`, wrong alpha, stale
  Reopen prior, step-after-close), synthetic idle step-after-close
  accepted, restored latch/alpha/occluding-fill PASS.
- `dashboard_scene` (none+speed): PASS 19/19 each mode, including
  `resident_no_full_fill_all_modes_and_inner_focus_stroke`.
- `resident_app`: 42 tests, 39 pass; failures exactly
  `dashboard_surface_live` (sandbox `Metal`/`Accessory`; S1 all
  `ok=true`, S2 captures `err=Metal`, no `GAUGE_SURFACE_OK`) and the
  two env-gated smokes. New `surface_init_rejects_invalid_appearance`
  and `surface_draw_rejects_invalid_without_mutating_state` PASS.
- `dashboard_paint`: 13 failures, all sandbox `Metal` (unchanged).
- Quint: check PASS; ten `_run` witnesses PASS incl `closed_idle_run`;
  replay directed PASS (9 checks); 20 simulated traces replay PASS.
- `dashboard_surface` root builds alone; deps closure exactly itself.

## Verify retry observations (labels-omitted trap, this sandbox)

- Root cause and fix: `odin/dashboard_paint/paint.odin` submit iterated
  all labels into the zero-length scratch when `omit_labels` was set;
  it now iterates exactly the admitted prefix `0..<n`. Regression:
  `capture_with_clear_threads_the_clear` also exercises
  `capture_with_clear_no_labels` (labels-present assertion passes here;
  capture needs Metal).
- `dashboard_surface/check.py` (isolated mirror, complete log
  `/tmp/surf-check-run.log`): PASS every gate except sandbox denials
  `lean-prove` (mise trust; re-run trusted PASS), `quint-tlc`
  (Apalache mktemp), `mutant-ignored-clear-{pristine,restored}` (Metal).
  Lean differential 32/32, tamper controls, and
  latch/alpha/occluding-fill pristine+killed+restored all PASS.
- `surface_live.py` here: S1 all `ok=true`; the five S2 captures fail
  only on sandbox `Metal` denial, no bounds trap. The labels-omitted
  capture sits inside the successful-capture branch, unreachable in
  this sandbox; post-fix status there is the verifier's gate.
- `dashboard_scene` (none+speed): PASS 19/19 each mode.
- `dashboard_paint`: 19 tests, 13 fail, all sandbox `Metal` denial
  (pre-existing count); `clear_test` shows no trap and its
  labels-present assertion passes.
- `resident_app`: 42 tests, 39 pass; failures exactly
  `dashboard_surface_live` (sandbox Metal/Accessory) and the two
  env-gated smokes. S1 policy tests pass.

## Verify retry observations (2x painter binding, this sandbox)

- Root cause and fix: the S2 2x capture reused the 1x painter, which
  stays bound to the first scene (`owner_admits` in
  `odin/dashboard_paint` submit), so `s2_capture_blur_2x` failed before
  reading pixels. It now uses a dedicated painter and logs
  `err`/dimensions/stride/format.
- `surface_live.py` here (none build): S1 all `ok=true`;
  `s2_painter_init_2x ok=true`; `s2_capture_blur_2x err=Metal` — the
  sandbox device denial shared by every capture, not the `Not_Ready`
  binding rejection. S2/S3 live completion remains the verifier gate.
- `dashboard_surface` tests: PASS none+speed 4/4.
- `dashboard_scene` PASS none 19/19; resident S1 policy tests PASS 2/2;
  quint check PASS, ten `_run` PASS; replay directed PASS (9) + table
  32 rows; `dashboard_paint` 13 `Metal`-denial failures (unchanged);
  `ui_boundary.py` blocked only by sandbox `.raven` mkdtemp denial.

## Review retry observations (S3 no-op checks, comm-000022)

- B1 fixed in `dashboard_surface_live`: `ds.pick` and the live mouse
  click now use `Target{.Range, 2, .Cost}` (`.Days30`, not the default
  `.Days7`); `s3_mouse_range` asserts the selection changed to
  `.Days30`, and `s3_resize_range_kept`, `s3_settings_isolation` and
  `s3_settings_return_range` assert `.Days30`. The resized Day-bar
  search iterates `0..<dst.days_in_range(c.range_before)`. Stage-3
  sub-step 8 awaits `frame_done(v)` before Escape; sub-step 4 snapshots
  `base_seq`/`base_clears` at the return; stage 4 requires a newer
  sequence, newer clears and the dashboard blur clear
  (`s3_settings_return_clear`). Unused `surface_over` removed (N3).
- N2 fixed in `check.py`: TLC depth regex matches
  `depth of the complete state graph search is (\d+)` with fallback.
  Observed bounded-TLC counts (verifier environment): 6921 states
  generated, 173 distinct, depth 6.

## Test-stage rerun (comm-000023 fixes, this sandbox)

Foreground, complete logs under `/tmp/ds-teststage/` (mirror
`/tmp/ds-mirror/.raven/dashboard-surface-check.mbal7oev/logs/` for
check.py; the checkout `.raven` symlink is not writable here):

- `dashboard_surface/check.py` mirror rerun: exit 1, failures exactly
  `quint-tlc` (Apalache `mktemp` denied on `/var/folders/.../T`) and
  `mutant-ignored-clear-{pristine,restored}` (sandbox `Metal` denial in
  `clear_test.odin:20/34/43`). Every other gate PASS, including
  lean-prove (trusted mirror), quint check + ten `_run`, replay
  directed/traces/table, Lean differential 32/32, all five tamper
  controls + synthetic idle, and latch/alpha/occluding-fill
  pristine+killed+restored. Ignored-clear mutant exits 1 by the same
  `Metal` error, so its kill is not independently distinguishable here.
- `dashboard_surface` PASS none+speed 4/4; root builds alone as an
  object (no Gekko collection) exit 0; `dashboard_scene` PASS
  none+speed 19/19; `quint-odin` PASS 26/26.
- `dashboard_paint`: 13 failures in each mode, all sandbox `Metal`
  denial (pre-existing count, including `capture_with_clear_threads_the_clear`).
- `resident_app` (none): 42 tests, 39 pass; failures exactly
  `dashboard_surface_live` (S1 all `ok=true`; S2 `err=Metal`, S3
  `Accessory/Launch`) and the two env-gated smokes. Non-live includes
  the S1 policy tests (`surface_init_rejects...`,
  `surface_draw_rejects...`) PASS.
- `scripts/migration/surface_live.py` (none build attempted): exit 1
  `missing validated live surface evidence for none`; S1 all
  `ok=true`, S2 captures `err=Metal` (2x included — the binding
  rejection is gone), no trap, no `GAUGE_SURFACE_OK` claimed.
- `test_surface_live.py` (discover in `scripts/migration`): PASS.
  `tests/ui_boundary.py`: PASS in the mirror (exit 0; sandbox
  `.raven` denial in the real checkout), deps closures exact.
- comm-000022 fixes audited in source: `.Days30` range assertions
  (`s3_mouse_range`, resize/isolation/return), stage-3 sub-step 8
  awaits `frame_done(v)` before Escape, sub-step 4 baselines
  `base_seq`/`base_clears` at the return, stage 4 requires newer
  sequence+clears+blur clear (`s3_settings_return_clear`), TLC depth
  regex in `check.py`, `surface_over` removed from live test code.
  The live S3 path through these fixes remains unverified here
  (Metal/window-server denial) — verifier gate below. No test-scope
  defects found; no production, proof, or gate files changed in this
  stage.

## Remaining verifier gates (not claimed here)

- `surface_live.py` S2 pixel assertions and S3 live completion, twice with
  memory tracking and Metal validation, in a window-server session.
- `dashboard_paint`/`resident_app` full `check.py` suites and repo-wide
  `mise run test` in the same environment.
- Bounded TLC in-sandbox rerun (counts observed in the verifier
  environment: 6921 generated, 173 distinct, depth 6).
- Manual on-device evidence (WindowServer blur, titlebar interaction,
  display migration, sleep/wake, live OS Reduce Transparency toggling).
