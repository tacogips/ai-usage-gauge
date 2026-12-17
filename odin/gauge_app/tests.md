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
  15-test floor so accidental removal fails the gate:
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
    repairs cleanly (`worker_test.odin`).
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
  thirteen fixed event traces (including a stale-epoch completion
  whose id still matches the running job) plus pie/ratio mask cases
  are evaluated by three implementations — production Odin `step`,
  Lean `Verified.lean` `step`/`normalizePieMask`/`normalizeRatioMask`
  (via a generated `lean --run` program), and an independent Python
  oracle in `check.py` — and must agree key-for-key (35 keys; budget
  text cases, 12 keys, are Odin-vs-oracle only because Lean models
  budget validity over cents, not text parsing). Known intentional
  divergence excluded from the traces: a live `Complete(.canceled)`
  sets status `Canceled` in Odin but leaves status unchanged in
  Lean; accepted-data behaviour agrees, and the Quint model follows
  Odin.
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

- **Live Gekko run (G2)**: dashboard close/reopen, quit during
  refresh, and any composited-window observation need a window
  server. In this sandbox the built app exits 1 with
  `Accessory at Launch` (see `implementation.md`); that is an
  environment limit, not a pass, and is left to the
  outside-sandbox native run. No claim is made for it here.
- **TLC exhaustive verification** of `model.qnt`: the Rust-backend
  directed + randomized runs and ITF replay above are the Quint
  evidence for this pass; TLC/Apalache bind and temp-path limits in
  this sandbox are documented by sibling packages (`usage_snapshot`
  check.py carries a BFS-mirror fallback for the same reason).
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
