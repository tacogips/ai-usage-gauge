# dashboard_paint tests

## Verdict: CURRENT TREE NOT VERIFIED

This test node could not compile or run anything. Every `odin`, `python3`, `mise`, `quint` and
`lean` invocation was refused ("requires approval"). That includes `odin version`, `odin test
-build-only` and a Python parse of `check.py`. Only read-only `grep` and file reads ran.
No pass is claimed for the current tree.

The newest index, `.raven/dashboard-paint-check.log` (run `dashboard-paint.840197823130`, written
02:29), says `"verdict": "PASS"`, `"complete": true`. It does not cover the current tree:

- It ran 13 tests per mode. The current inventory is 18: `paint_test` 12, `oracle_test` 1,
  `recovery_test` 4 and `hooks_test` 1.
- `hooks_test.odin`, `recovery_test.odin`, the Retry-6 edits to `paint_test.odin`, `replay/main.odin`,
  `consumer/main.odin` and `check.py` were all modified after 02:29.
- So the following were never run: the nine-site hooks stage, `HOOKS_MARKER`, the 100-capture
  allocation count and the new controls `publish-extent-before-paint`, `alloc-per-warm-capture` and
  `control-itf-corrupt-mode`.

## Commands the command node must run

```
mise exec -- python -B odin/dashboard_paint/check.py   # staged gate, writes .raven/dashboard-paint.<rand>/ and the index log
mise run test                                          # separate integration gate; check.py never runs it
```

Success means all of the following:

- The index log has `"verdict": "PASS"`, `"complete": true` and the marker
  `DASHBOARD_PAINT_CHECK_COMPLETE`.
- Every stage log ends in `[ok]`.
- `test-*` stages report `Finished 18 tests`.
- `test-hooks-*` stages print `dashboard_paint hooks sites=9 cold=9 warm=7 consumed=16`.
- The process exits 0.
- The index log's `run_dir` is newer than the last source edit.

A missing tool, timeout, surviving control or incomplete log is a failure.

## Clip witness (AGENTS.md repair)

- **Integration.** `.riela/workflows/dashboard-paint/clip.odin.in` is integrated verbatim as
  `test_clip_cuts_ink` in `paint_test.odin`. It runs at 1x and 2x, uses a 320x800 Japanese scene
  with a 30-day range, and places the day-11 tick on the right plot edge by wheel. It checks pick
  stability before and after painting. `check_view` applies the oracle comparison and the
  fills-only negative control.
- **Evidence from an earlier run.** In run `840197823130`, `control-widen-clip.log` ran the
  widened-clip mutant against this test and failed it, as required:
  - 1x: `pixels changed outside label coverage: 93 first (300,641)`
  - 2x: `pixels changed outside label coverage: 246 first (600,1282)`

  These match the figures in AGENTS.md. They were measured on the pre-Retry-6 tree, so they are
  not a re-measurement of today's checkout.
- **Strengthening applied (test code only).** `last_clipped_pixels` is a package-level global
  assigned only after a successful capture in `check_view`. It was never reset. Before this edit, a
  stale positive value from an earlier test or from scale 1 could satisfy the final
  `last_clipped_pixels > 0` assertion even if `check_view` returned early at scale 2. The witness
  now sets it to 0 immediately before `check_view`. This edit has not been compiled; the change is
  one assignment to an existing `int` global.
- **Still to confirm.** Run `widen-clip` again and confirm the counts. The control passes when the
  test fails with "outside label coverage" or "label ink mismatch".

## Static audit of the gate (read from source)

- `RUNTIME_MUTANTS` has 15 entries. For 12 of them I grepped the single-line `old` anchor with
  `grep -c -F` and each occurs exactly once: `omit-all-labels`, `shift-pen`, `change-tint`,
  `change-family`, `change-size`, `change-scale`, `widen-clip`, `one-short-storage`,
  `accept-foreign-identity`, `independent-fill-oracle`, plus partial-string matches for
  `alloc-per-warm-capture` (`st.scratch[:n]`) and `publish-extent-before-paint` (`e: gp.Error`).
  The full multi-line anchors of `suppress-scratch-clear`, `advance-on-failed-paint`,
  `leak-an-owner`, `publish-extent-before-paint` and `alloc-per-warm-capture` were not checked, and
  neither were the `ORACLE_MUTANTS` anchors other than `list-fits-short`. The gate is expected to
  fail loudly if an anchor does not apply; confirm that on the first run.
- Every test named by a mutant exists: `test_states_1x_and_2x`, `test_clip_cuts_ink`,
  `test_label_budget_boundaries`, `test_foreign_scene_and_failed_paint_do_not_advance`,
  `test_allocation_sweep_with_recovery`, `test_failed_capture_after_resize_and_growth_sweep`,
  `test_warm_repeat_is_byte_identical` and `test_lean_oracle_rows`.
- `check_view` returns before indexing when the capture or the fills-only image extent differs
  from `vp * scale`. This closes the false positive in `control-change-scale`.
- The oracle shape: outside independent ink coverage the capture must equal a real fills-only
  capture byte for byte; inside it must match an independent composite within 1 byte per blend; the
  fills-only image must fail the ink comparison.
  - **Residual dependence.** The ink expectation uses `text.rasterize`, the same text engine Gekko
    uses. It is independent of the paint and clip/placement code, not of the font rasterizer.

## Weaknesses that remain (not fixed here)

1. `ORACLE_MUTANTS` and the Quint model cover a reduced tuple. Window-mode paths are not replayed
   from ITF.
2. `hooks_test.odin` asserts `Retain == Release` and specific error codes per Gekko fault site.
   These are the assumptions most likely to need adjusting on the first run.
3. The 100-capture allocation count assumes Cocoa does not allocate through `context.allocator`.
4. The `.raven/dashboard-paint-check.log` index is overwritten by each run. Keep a copy of the PASS
   log as evidence.

## Production

No production file was modified by this node. The only edit was the one assignment above, in
`paint_test.odin`.
