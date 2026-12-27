# gauge_app: test and evidence status

Independent test stage for the resident gauge app integration
(`odin/gauge_app` + `odin/gauge_app/app`, with the granted
`odin/resident_app` settings integration read-only here). Proofs in
`proofs/Verified.lean` are fixed and were not edited by this stage.

## Reproduce

```
mise exec -- python -B odin/gauge_app/check.py
```

Foreground only. Every stage logs under a fresh
`.raven/gauge-app-check.<nonce>/logs/` directory; the driver exits 1
unless every gate passes and prints the run-dir manifest last.
Latest complete run: see the stage report for this pass (exit status
and log path recorded there, not hand-copied into this file).

## What is covered

- **Lean proofs** (`lean-prove`): `proofs/Verified.lean` unchanged,
  checked by the pinned Raven Lean toolchain.
- **Odin unit tests, debug and `-o:speed`** (`test-debug`,
  `test-speed`), with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and a
  26-test floor so accidental removal fails the gate:
  - G6 coordinator vectors through real `step`: cancel-and-requeue,
    edit-epoch fencing, offer reject/recovery, double-reject stop,
    quit-absorbing, display-edit-never-advances, full trace replay
    with deadlines (`state_test.odin`, 11 tests).
  - Checked-counter exhaustion at `max(u64)` for job id, settings
    epoch and offer revision: each stops admission instead of
    wrapping (`checked_counter_exhaustion_stops`).
  - Settings/mask/budget validation and panel key editing
    (`settings_validation_and_masks`, `panel_keys_and_apply`,
    `panel_invalid_apply_keeps_draft`).
  - G1 end-to-end worker arithmetic over generated Claude JSONL:
    100k tokens at `claude-opus-4` = $1.50 cold, appended event
    while idle = $3.00 on the same binding, clock rollback fails at
    the Clock stage (`g1_cold_incremental_and_rollback`); parse
    rejections; missing file is a recoverable Scan error that
    repairs cleanly (`worker_test.odin`); Codex/Antigravity kinds,
    excluded source, rotation, UTC midnight/weekly boundaries,
    >256-row folding, hard-link/lock-alias rejection (`g1_*`);
    malformed/unpriced counts, checked arithmetic, scratch-OOM
    (`g5_*`); threaded cancel/redispatch (`g4_*`); blank/clear
    budget, Cancel edit, Shift-Tab, source toggles (`g3_*`).
    App-package tests (`app/intent_test.odin`) cover tray intents,
    launch-feedback visibility, panel-draft discard on window close
    and attempt advance (B3, through production `app_next`), and
    absent tray sample on Error/Canceled snapshots with a Ready
    control (B5, through production `build_snapshot`); both new
    tests were mutant-killed in a scratch copy during the test
    stage (close-discard removed; `fill_ready` re-added to the
    Error case).
  - **Allocation-failure sweep** (`alloc_test.odin`): `parse` is run
    under a counting allocator that fails after 0..63 successful
    allocations. Every budget must end in a clean success (with
    `destroy_config`) or a clean rejection; at least one budget must
    produce `Config_Error.Allocation` and at least one must succeed.
    Leaks from any path are caught by Odin's tracking allocator
    under the strict flag above.
- **Quint model** (`model.qnt`, `quint-check`, `quint-directed`,
  `quint-simulate`): `init`/`step`/`safe` plus eight named
  `*_run` directed tests (cancel_requeue, edit_fencing,
  offer_reject_recovery, double_reject, quit_absorbing,
  display_edit, stale_error, third_dispatch). Randomized Rust-backend
  simulation (300 traces x 40 steps, seed 12345) must keep `safe`.
  The model mirrors production `step` for valid edits only;
  IDs/epochs/revisions use the production `max(u64)` bound, so
  replay traces stay faithful at any counter value. Not modelled:
  settings/projection payloads, deadlines, binding key (covered by
  Odin tests/design review).
- **ITF replay** (`replay/main.odin`, `replay-directed`,
  `replay-traces`, `replay-tampered`): the production `step` is
  driven from recorded `op_*` inputs (expected state is never used
  to seed production state) and every modelled state field and
  `Effects` field is compared after init and each step, over all
  directed and randomized traces. A tampered trace (one integer
  field corrupted) must be rejected.
- **Lean/Odin differential** (`replay-table`, `lean-differential`):
  fourteen fixed event traces (including a stale-epoch completion
  whose id still matches the running job and a live
  `Complete(.Canceled)` trace t13) plus pie/ratio mask cases
  are evaluated by three implementations — production Odin `step`,
  Lean `Verified.lean` `step`/`normalizePieMask`/`normalizeRatioMask`
  (via a generated `lean --run` program), and an independent Python
  oracle in `check.py` — and must agree key-for-key (36 keys; budget
  text cases, 12 keys, are Odin-vs-oracle only because Lean models
  budget validity over cents, not text parsing). Production `step`
  and `model.qnt` now match Lean on live `Complete(.Canceled)`
  (trace t13, status unchanged, no publish): the Cancel event owns
  the Canceled display.
- **App build and CLI** (`build-app`, `cli-syntax-exit2`): the
  Darwin entry builds with `-collection:gekko=vendor/gekko` and the
  Raven attributes; `--bogus` exits with exactly code 2.
- **UI boundary** (`ui-boundary`): no `vendor:darwin`, `AppKit`,
  `e.event` key decoding, or `metal.` tokens in
  `odin/gauge_app/app` or the `odin/resident_app` settings/dashboard
  integration files (comment lines ignored).
- **Pristine/mutant/restored controls** (`ctl-*`): a scratch copy of
  `odin/` under the run dir passes its tests pristine; mutating the
  epoch-fencing guard in `state.odin`
  (`r.epoch == s.settings_epoch` removed) is killed by both the
  package tests and the differential table; the real `state.odin`
  is SHA-256 hashed before and after to prove the controls never
  touched it.

## Not covered here (explicit gaps)

- **Live Gekko run (G2)** (`g2-live` stage): implemented in
  `app/g2_smoke_test.odin` (real entry callbacks, generated input
  at fixed noon UTC, close/append/reopen/quit) asserting only live
  observations: `dashboard_scene` totals via the resident test
  seam, live tray title/summary/tooltip and strip-ring checksum
  via `test_tray_view`, draw/applied barriers and Ended/Idle
  release. It is a hard gate in `check.py`, not a skip, and the
  latest full gate run (`.raven/gauge-gauge_app-check.log`, run
  dir `gauge-app-check.cac94673f8a9f205`) passes it. This worker
  sandbox shell has no window-server session (the untouched
  resident consumer fails identically with `Accessory at Launch`
  here), so the live pass is only obtainable outside the sandbox;
  no skipped native run is claimed as success.
- **Bounded TLC** (`quint-tlc` over `bounded.qnt`, depth-counted
  wrapper) with a broken-invariant negative control
  (`quint-tlc-bad`). Require a clean bounded check before testing the
  inverted lower bound on accepted data. Only a depth-zero invariant
  violation with accepted data equal to zero counts. A tool failure
  or bind denial fails the gate. Both runs use isolated directories
  under Raven home. The staged TLC copy rewrites
  `MAXV` to 8 (TLC rejects the 2^64-1 literal; exhaustion branches
  trigger earlier at depth 8); production `model.qnt` bound
  (max u64) is unchanged for simulator replay. Both TLC runs retain their logs
  under Raven home.
- Pass-3 test-stage run on the current tree (`.raven/gauge-test-pass3/full-check.log`,
  run dir `gauge-app-check.b8b2205067d0903f`, exit 1): every stage passes
  except `g2-live`, which fails at `Accessory/Launch` (turns=0) in this
  sandbox shell exactly as before; `quint-tlc` used the BFS mirror
  fallback (bind denied; 13,598 states, depth 8, 0 violations, mutant
  killed). Resident settings tests pass scoped inline (3/3,
  `.raven/gauge-test-pass3/resident-settings-scoped.log`). The
  strengthened live G2 assertions and real TLC still require the
  outside-sandbox full gate on this tree; the earlier full-gate passes
  cited above predate the Pass-3 edits.
- Test-stage fix (N4 follow-up): the 28pt row respace left the
  `Refreshing...` row 12pt below `Back`. It now sits at 328pt
  (error/feedback shifted to 356/380pt), and
  `settings_labels_are_bounded` asserts >=20pt between every pair
  of baselines with all optional rows present. Independent test
  run `.raven/gauge-test-stage/full-check.log` (run dir
  `gauge-app-check.186dab8e0b6ae72a`): exit 1 solely for `g2-live`
  (`Accessory/Launch`, 0 turns, this shell); all other gates pass.
- Launch-at-login registration (adapter honestly `Unavailable` in
  the CLI build), persistence/storage, vendor live gauges, remote
  registry and advanced query/views per
  `docs/migration/README.md` stages 4-8 remain out of scope.
- Migration reconciliation: resident-area rows in
  `docs/migration/sources.tsv`/`cases.tsv` (crates `ai-usage-app`
  tray/runtime/settings/state_lock, `frontend/src` dashboard) map
  to the replacement decisions recorded in `design.md`,
  `design-review.md` and `implementation.md` (retire the Rust child
  control protocol; Gekko owns rendering; settings panel and tray
  projection replace the legacy layouts). This test stage adds the
  executable evidence above; it does not re-litigate those
  replacement decisions and `tests.md` claims no coverage for
  storage, limits-provider, remote or ship areas.

## System monitor host

Host tests cover cadence and demand edges, partial sampler errors, preference validation and persistence, settings routing, idle bounds, initialization failure, and clock-failure rebaselining. The first sample after a demand edge has memory but no CPU baseline.
