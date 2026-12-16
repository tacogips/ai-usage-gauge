# dashboard_paint tests

## Latest test node (run against index `dashboard-paint.327cb2e167a9`): still NOT VERIFIED

Again nothing could be executed. `odin`, `python3`, `mise` and `quint` were all refused as "requires
approval", including a Python `ast.parse` of `check.py`. Only file reads, `grep` and `stat` ran. No
pass is claimed for the current tree. Nothing in the production files was changed by this node.

**Evidence read from the newest index** (`.raven/dashboard-paint-check.log`, `"verdict": "FAIL"`,
`"complete": true`, written 03:41):

| Stage group | Result | Cause |
|---|---|---|
| `ui-boundary`, `deps-original-example`, `witness-*`, `quint-tlc`, `replay-*` (build and run, debug and speed) | ok | The Retry-7 replay fixture fix is confirmed by this run. |
| `test-debug`, `test-speed`, `test-hooks-debug`, `test-hooks-speed` | FAIL, 17 of 18 tests pass | `paint_test.odin:515 test_hover_and_wheel`: "press and release must each change pixels". The scene does not render `press`. |
| `probe-observation-enabled` | FAIL | Probe statements were inserted after `p` and `s` went out of scope: `Undeclared name: p`. |
| `consumer-*`, `example-*`, `probe-reference`, the hidden-symbol probes, `smoke-run`, `smoke-reject-init` | ok | Only the five stages above failed (`grep` of the manifest: every other stage has `"ok": true`). |
| negative controls | not run (baseline-first rule) | A baseline stage failed, so `control-widen-clip` and the others are still unexercised in this checkout. |

Debug test stages took 15m22s and 12m44s, against `STAGE_TIMEOUT = 3000`. There is headroom, but the
four test stages together cost about 30 minutes of the gate.

**Static review of the two Retry-8 fixes** (source files edited 03:42; the log was written 03:41, so
the log predates both fixes):

- `paint_test.odin:508-518` now asserts `press.valid` while pressed, `press.valid == false` and
  `range == Days30` after release, and requires only `released != before`. `check_view` returns a
  `u64` digest, so the comparison is valid Odin. `pressed` is consumed with `_ = pressed`, which
  satisfies `-vet`. The pressed view is still compared against the pixel oracle inside `check_view`.
- `check.py:465,489-491` anchors the probe at the `// Host wiring through the typed Gekko Host`
  comment, which is `consumer/main.odin:42`. At that line `s` (line 20) and `p` (line 27) are in
  scope and the earlier `defer`s have not run. The anchor string matches the file byte for byte
  as far as `grep` shows.
- Assertion-strength check: dropping the `pressed != before` requirement removes one assertion that
  the production painter cannot satisfy. The remaining assertions still catch a painter that
  ignores state changes (`released != before`) and one that draws the wrong pixels (oracle in
  `check_view`). Nothing was weakened for the clip witness, the matrix, picks, allocation counts or
  the mutant list.
- The `oracle rows=0 (no vectors supplied)` line in `test-debug.log` is the plain test stage. The
  `oracle-*` stages pass `-define:DASHBOARD_PAINT_VECTORS` and require `rows=[1-9]... mismatches=0`
  (`check.py:523`), so the Lean oracle is not vacuous. Those stages passed in this run.

**What the command node must do next** (unchanged; all of it is still required):

```
mise exec -- python -B odin/dashboard_paint/check.py
mise run test
```

The first run after these fixes is also the first time the controls run in this checkout. Treat a
surviving `control-widen-clip` (93 px at 1x, 246 px at 2x outside the mask, per `AGENTS.md`) as a real
test gap, not as a flake.

---

## Earlier node notes (kept for history)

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

## Update (latest test node): FAIL found in the log, fixed in test code, still unverified

I again could not run `odin`, `mise`, `python3` or `quint` (each call was refused as "requires
approval"). The newest index `.raven/dashboard-paint-check.log` is now run
`dashboard-paint.60d06a2cd975`, `"verdict": "FAIL"`, 55 stages ok and 9 failed. It supersedes the
`840197823130` PASS described above. The failed stages and their causes:

- **`test-debug`, `test-speed`, `test-hooks-debug`, `test-hooks-speed`, `oracle-debug`,
  `oracle-speed`, `probe-observation-enabled`.** These are compile failures, not test failures.
  `oracle-debug.log` shows `recovery_test.odin(265:6) Error: Declaration of 'rerr' shadows
  declaration at line 239` (`-vet`). I confirmed the shadowing is still in the tree. The package
  does not compile, so no test in it ran in this run, and nothing in this run supports the
  clip-witness or hooks claims.
  - **Fix (test code only):** I renamed the inner variable to `rerr_k` in
    `recovery_test.odin:265-266`. Not compiled. Other `-vet` complaints may surface behind it.
- **`replay-debug`, `replay-speed`.** Both fail with `captureRetryTest step 3: scene A mode: got
  Empty want Normal`. The replay fixture's sessions had fallen outside the scene's default 7-day
  range. `replay/main.odin` was edited afterwards (Retry 7: sessions on Mar 25, 27, 29 and 31, with
  the range ending Mar 31 per the fixture's `end`). I re-read it: those dates are inside the last 7
  days. That is a static check only, not a replay run.
- **Controls.** Not run, because a baseline stage failed (baseline-first rule).

Production files were not modified. The earlier claim in the implement notes that "the clip witness
stage passed" is not supported by this log, since the package did not compile.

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

## Retry 9 recheck (test node, 2026-12-16)

- **Commands refused.** `mise exec -- python -B odin/dashboard_paint/check.py` was refused
  ("This command requires approval") in this node, in the foreground and with output redirected
  to `.raven/`. No build, test, mutant, pixel or smoke result was produced here. **Everything
  below is unverified until the command node runs `check.py`.**
- **Read from the checkout.**
  - `test_clip_cuts_ink` (`paint_test.odin:561`) contains the `clip.odin.in` witness at 1x and 2x.
    It checks the pick before and after `check_view`, runs the full oracle comparison, resets
    `last_clipped_pixels` first, and requires it to be above 0. It differs from `clip.odin.in` only
    by that reset.
  - The `independent-fill-oracle` anchor `round_byte(src[ch] + d * (1 - a))` occurs once, at
    `paint_test.odin:157`. The previous failing control (clear color) is replaced by this oracle
    mutation, so it should be killed by `test_states_1x_and_2x` only if some fill is translucent.
- **Not measured.** The 93 and 246 pixel counts for `widen-clip` come from AGENTS.md. Confirm them
  in the `widen-clip` stage log; a differing count would be a finding, not a pass.
- **Pass criteria for the run.** Manifest `.raven/dashboard-paint-check.log` ends with a terminal
  verdict, every stage `ok: true`, `independent-fill-oracle` and `widen-clip` both killed with the
  expected failure regex, and the log path of the run is recorded. Keep a copy of the PASS log
  (weakness 4).
- No production file was modified by this node.

## Retry 10 recheck (test node, 2026-12-16)

- **Commands refused again.** `mise exec -- python -B odin/dashboard_paint/check.py` needs approval
  in this node, so no build, test, mutant, pixel or smoke result was produced. **Everything below
  is unverified until the command node runs `check.py`.**
- **Static finding on the fill-oracle mutant.** Every colour in `odin/dashboard_scene/build.odin`
  that I read (`C_BG` to `C_FOCUS`; the swatch table was not read) has alpha 1, so
  `d * (1 - a)` is always 0.
  - The Retry 9 mutant (`round_byte(src[ch])`) is therefore equivalent on this scene and could
    never be killed. The Retry 10 mutant (`round_byte(src[ch] + d)`) adds the destination to
    opaque fills, changes bytes, and compiles. It should be killed by `test_states_1x_and_2x`
    with `fills differ from independent raster` (`paint_test.odin:331`).
  - The Retry 9 note that the control is "only killed if some fill is translucent" is wrong for
    the current mutant.
- **Remaining gap.** If the swatches are also opaque, no scene fill is translucent and the
  `a < 1` source-over branch is exercised by neither oracle nor painter. Fixing that needs a
  fixture change, which this node does not make.
- **Pass criteria.** Same as Retry 9, plus `widen-clip` must report two outside-coverage lines,
  the second with x >= 320 (the 2x image). Confirm the 93 and 246 pixel counts in the stage log.
- No production file was modified by this node.
