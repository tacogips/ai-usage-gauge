# Review: `odin/dashboard_paint` and `odin/dashboard_scene/example/main.odin`

## Verdict

**APPROVED** (`approved: true`).

All five blocking findings and three gate-alignment items from the prior review (`dashboard-paint.840197823130`) have been resolved in source and verified in a fresh, complete foreground run executed after all source edits:

* **Workflow log**: `.raven/dashboard-paint-workflow.log` (`2026-12-16 08:09:43`, `tests/ui_boundary.py` exit 0, `odin/dashboard_paint/check.py` exit 0, `DASHBOARD_PAINT_CHECK_COMPLETE`).
* **Fresh index & run dir**: `.raven/dashboard-paint-check.log` → `.raven/dashboard-paint.a5970d59cfed` (`verdict: PASS`, `exit_code: 0`, `complete: true`, `problems: []`, **91/91 stages `[ok]`**; newest source edit `check.py` `07:26:45`, `tests.md` `07:27:55`).
* **Toolchains**: `odin version dev-2026-12-nightly:709b1cf`, `quint 0.35.0`, `Lean 4.36.0 (Release)`.

---

## Resolution of Prior Review Findings

1. **False-positive `control-change-scale` (Fixed & Verified)**:
   * `paint_test.odin:313-325` returns early before buffer indexing when `a` or `b` disagrees with `vp * scale` in width, height, stride, or length.
   * `check.py:55, 158-159` enforces `CRASH_RE` (`[FATAL]|Bounds check failed|SIGSEGV|SIGABRT|...|panic:`) across every negative control.
   * `control-change-scale.log` fails cleanly with `expected a.width to be 1024, got 2048` / `expected a.width to be 2048, got 3072`, exit 1, zero crashes, zero leaks.
2. **Unexecuted `test-hooks-*` stages and omitted Gekko fault sites (Fixed & Verified)**:
   * `hooks_test.odin` (`#+test`, `#+build darwin`) arms all 9 `gp.Site` values cold (`Renderer`, `Pipeline`, `Upload`, `Target`, `Buffer`, `Command`, `Encode`, `Blit`, `Completion`) and 7 warm sites after a growth resize (`Upload` through `Completion`), checking `.Metal` / `.GPU`, `gp.hooks_armed() == .None`, `observe` and `observe_gp` rollback, byte-identical retry against independent reference pixels, and balanced `gp.hooks_counts()` (including `Scratch == 0`, `Drop > 0`, `Retain == Release`).
   * `check.py:59, 443-459` forbids the hooks marker in plain `test-*` and requires `dashboard_paint hooks sites=9 cold=9 warm=7 consumed=16` plus the full 18-test inventory in `test-hooks-debug` and `test-hooks-speed`. Both logs confirm exact execution (`Finished 18 tests`, `sites=9 cold=9 warm=7 consumed=16`).
3. **Unmeasured warm per-frame allocations (Fixed & Verified)**:
   * `paint_test.odin:608-677` (`test_warm_repeat_is_byte_identical`) counts painter, ambient, and temp allocators across 100 warm repeats: requires `pc.count - painter_allocs_before == 100` (owned `Pixels.data` only), `temp.count == 0`, `ambient.count == 0`, and (with hooks) zero `Sprite_New`/`Pipeline_New`/`Renderer_New`/`Target_New`/`Buffer_New`/`Scratch` events, `Output_New == 100`, `Hit > 0`, `Miss == 0`.
   * New negative control `control-alloc-per-warm-capture.log` confirms failure on an injected 8-byte allocation per submit (`expected pc.count - painter_allocs_before to be 100, got 200`).
4. **Replay comparisons & standalone leak tracking (Fixed & Verified)**:
   * `replay/main.odin:434-469` compares `scene.observe(s).mode` for both A and B, compares `observe_gp` `live`/`generation`/`pixel_w`/`pixel_h`/`max_quads`/`max_labels`/`mode`, asserts `.Completion` consumption on `GPU` failures and `gp.hooks_armed() == .None` after every step, destroys every `qo.Trace`, enforces aggregate coverage (`captured=21 released=15 gpu_faults=14` across 38 traces in both `replay-debug.log` and `replay-speed.log`), and runs under `mem.Tracking_Allocator`.
   * New negative control `control-itf-corrupt-mode.log` proves the mode check is live (`replay-paint FAIL ... step 3: scene A mode: got Normal want Loading`).
   * `consumer/main.odin:65-81` and `odin/dashboard_scene/example/main.odin:58-59, 370-379, 386-387, 417-420` (including `DASHBOARD_PAINT_REJECT_INIT`) now run under `mem.Tracking_Allocator` and exit 1 on any leak or bad free before emitting success markers.
5. **Visual, resize, interaction, identity, and recovery matrix (Fixed & Verified)**:
   * Japanese ink witness (`ink.japanese_pixels > 0`) is asserted in `check_view` (`paint_test.odin:352-354`) for `.Japanese` and `.Error` views.
   * `test_undersized_and_resize` (`paint_test.odin:390-458`) runs `check_view` with `expect_ink = true` (including fills-only negative control) on all 9 resize steps (`640x400@1`, `320x200@1`, `319x200@1`, `320x199@1`, `319x199@1`, `319x199@2`, `320x200@2`, `1024x760@2`, `1024x760@1`), round-trip byte equality, and 7 rejected metric cases.
   * `test_hover_and_wheel` (`paint_test.odin:466-554`) verifies pick before/after painting, detail-day tracking, hover leave restoration, 30-day press/release, Tab/Shift+Tab/arrows, focus loss & restore, and wheel displacement (`(post != pre) == moved`).
   * `recovery_test.odin` covers explicit `.Loading` after data, 4 invalid `.Error` reasons falling back to `DEFAULT_REASON` plus valid Japanese reason, caller buffer poisoning/freeing for status and source strings, output buffer independence, failed `replace_source` (uncovered calendar + allocation sweep) preserving exact bytes before retry, and failed capture after resize (growth + warm hover allocation sweeps) preserving prior accepted extent and surviving earlier `Pixels` across failures and painter teardown (backed by `control-publish-extent-before-paint.log`).
6. **Gate-alignment items (Fixed & Verified)**:
   * `example/main.odin:239-242` fails the example on `out.reject == .Exhausted`.
   * `parse-only-importers.log` confirms zero production files in `dashboard_paint`, `consumer`, `dashboard_scene`, `state`, or `example` import `replay/decode` or `quint-odin`, with `odin/dashboard_scene/replay_test.odin` confirmed as the dependency test importer.
   * Hidden-symbol and enabled-observation probes (`probe-*-hidden.log`, `probe-observation-enabled.log`) anchor inside `consumer/main.odin:run()` where `p` and `s` are in scope; all 6 hidden probes fail specifically on unexported/undeclared `dp` symbols and `probe-observation-enabled` exits 0.

---

## Clip Regression Witness (`AGENTS.md` / `README.md` / `clip.odin.in`)

* **Integration**: `paint_test.odin:561-603` integrates `.riela/workflows/dashboard-paint/clip.odin.in` verbatim into `test_clip_cuts_ink`, strengthened with `last_clipped_pixels = 0` immediately before `check_view(t, &p, &s, true)` so a stale value from scale 1 cannot satisfy scale 2.
* **Picks & visual matrix**: `test_clip_cuts_ink` asserts `scene.pick` stability before and after painting at both 1× and 2×; `test_hover_and_wheel` also asserts pick stability before and after painting; the full visual matrix (`test_states_1x_and_2x`, `test_undersized_and_resize`, `test_hover_and_wheel`, `recovery_test.odin`) is intact.
* **Both-scale mutant kill**: `check.py:319-322` requires two outside-coverage failure lines in `control-widen-clip`, the second at `x >= 320` (2× image). Actual measured output in `.raven/dashboard-paint.a5970d59cfed/logs/control-widen-clip.log`:
  * 1×: `pixels changed outside label coverage: 93 first (300,641)`
  * 2×: `pixels changed outside label coverage: 246 first (600,1282)`

---

## Full Evidence Summary (Run `.raven/dashboard-paint.a5970d59cfed`)

| Evidence area | Stages & results | Key observations |
|---|---|---|
| **Diff & boundaries** | `ui-boundary`, `deps-original-example`, `deps-migrated-example`, `deps-package`, `deps-consumer`, `parse-only-importers` — all `[ok]` | Only `odin/dashboard_paint/**` and `odin/dashboard_scene/example/main.odin` authored/migrated (`AGENTS.md`, `.riela/**`, `vendor/gekko/scene_paint` are coordinator-supplied). Zero GPU/bridge/native/frame-internal access in runtime sources or example. Guarded file hashes unchanged before/after run. |
| **Native pixels & resources** | `test-debug` (8m13s), `test-speed` (52.4s), `test-hooks-debug` (11m11s), `test-hooks-speed` (1m4.3s), `consumer-{debug,speed}-build`, `consumer-run-{debug,speed}`, `example-{debug,speed}-build`, 8 `probe-*` — all `[ok]` | 18/18 tests pass in all 4 modes with `ODIN_TEST_TRACK_MEMORY=true`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `ODIN_TEST_THREADS=1`, zero leaks, zero skips. `hooks_test` reports `sites=9 cold=9 warm=7 consumed=16` in hooks builds only. |
| **Live window smoke** | `example-smoke-build`, `smoke-run`, `example-smoke-reject-build`, `smoke-reject-init` — all `[ok]` | `smoke-run`: `DASHBOARD_PAINT_SMOKE ok reason=Requested submitted=3 finished=3 completed=3 failed=0 frames=4 draws=4 defers=0 inits=1 closes=1`. `smoke-reject-init`: `DASHBOARD_PAINT_SMOKE expected-rejection ok consumed=1`. Tracked allocations balanced. |
| **Lean proofs & oracle** | `lean-prove`, `lean-oracle-vectors`, `oracle-debug`, `oracle-speed` — all `[ok]` | `Verified.lean`: 81 declarations, 41 theorems, standard axioms only (`propext`, `Classical.choice`, `Quot.sound`), Lean 4.36.0. `oracle-debug` and `oracle-speed`: `rows=683 mismatches=0` across all 7 families (`submit`, `init`, `attach`, `fits`, `list`, `view`, `seq`). |
| **Quint, TLC & replay** | `quint-typecheck`, `quint-directed` (5/5), `quint-random-7`, `quint-random-20261215`, 23 `witness-*`, `quint-tlc`, `replay-{debug,speed}-build`, `replay-{debug,speed}` — all `[ok]` | TLC bounded model: `37793 states generated, 6351 distinct states found, 0 states left on queue`, depth 7, `No violation found`. All 23 witnesses violated with non-empty counterexample traces. Replay across 38 traces passes debug & speed with `captured=21 released=15 gpu_faults=14` and zero leaks. |
| **Negative controls (27)** | 15 runtime mutants, 2 Lean mutants, 6 oracle mutants, `control-vectors-generate` + `control-vectors-detected`, `control-itf-corrupt`, `control-itf-corrupt-mode` — all 27 `[ok]` | Every control compiled/executed cleanly and failed on its exact targeted assertion (no crashes, no compile errors, no false positives). |

---

## Non-Blocking Observations

1. **`control-independent-fill-oracle` mechanism** (`check.py:338-340`): Mutates `expected_fills` (`round_byte(src[ch] + d * (1 - a))` → `round_byte(src[ch] + d)`) rather than supplying a missing-bar UI window to `capture_fills_only` as sketched in `design.md:167`. It is a genuine, non-vacuous kill (`fills differ from independent raster: worst=9 at (0,0)` on `paint_test.odin:331`), proving the fills-only image `b` is actively checked against `expected_fills`.
2. **Stale "UNVERIFIED" headers in narrative notes**: `check.py:16`, `implementation.md`, and `tests.md` retain "NOT VERIFIED" status headers from sandboxed implement/test nodes; the authoritative verification evidence is `.raven/dashboard-paint-workflow.log` and `.raven/dashboard-paint-check.log` (run `.raven/dashboard-paint.a5970d59cfed`).
3. **Separate integration gate**: Per `check.py:681` and `AGENTS.md`, `mise run test` is not invoked recursively by `check.py` and remains a separate repository integration gate.
