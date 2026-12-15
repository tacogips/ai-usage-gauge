# Review: `odin/dashboard_paint` and `odin/dashboard_scene/example/main.odin`

## Verdict

**REJECTED** (`approved: false`).

The core painter implementation (`paint.odin`, `decide.odin`, `hooks.odin`), migrated example (`odin/dashboard_scene/example/main.odin`), Lean proofs/oracle (`Verified.lean`, `oracle_test.odin`), Quint model/TLC check (`model/dashboard_paint.qnt`), narrow-plot clip witness (`test_clip_cuts_ink` from `.riela/workflows/dashboard-paint/clip.odin.in`), and bounded real-window smoke runs are largely sound and executed cleanly in the fresh verification run (`.raven/dashboard-paint-check.log`, run `.raven/dashboard-paint.840197823130`, completed after all source edits).

However, inspection of the full diff and individual stage logs under `.raven/dashboard-paint.840197823130/logs/` shows **one false-positive negative control passing on a bounds-check crash**, **unexecuted/vacuous verification stages** (`test-hooks-*`, discarded status check in replay, untracked standalone binaries), and **omitted verification cases** required by the task specification and approved `design.md`.

---

## Verified Baseline Evidence (Fresh Run `.raven/dashboard-paint.840197823130`)

* **Diff & boundary hygiene**: Only `odin/dashboard_paint/**` and `odin/dashboard_scene/example/main.odin` were authored/migrated (`AGENTS.md` and `.riela/workflows/dashboard-paint/clip.odin.in` are coordinator-supplied). `ui-boundary` passed; runtime sources and the example contain no GPU, bridge, text, ui, Metal, or frame-internal field access; `draw` and `capture` share one private `submit` path and clear used scratch descriptors on every exit.
* **Clip witness (`AGENTS.md` repair)**: `paint_test.odin:443-482` integrates `.riela/workflows/dashboard-paint/clip.odin.in` verbatim. `test_clip_cuts_ink` passes in debug and optimized builds, and `control-widen-clip.log` confirms the widened-clip mutant fails genuinely with `93` pixels at `(300,641)` (1×) and `246` pixels at `(600,1282)` (2×) outside independent label coverage.
* **Smoke**: `smoke-run.log` (`DASHBOARD_PAINT_SMOKE ok reason=Requested submitted=3 finished=3 completed=3 failed=0 frames=4 draws=4 defers=0 inits=1 closes=1`) and `smoke-reject-init.log` (`DASHBOARD_PAINT_SMOKE expected-rejection ok consumed=1`) both exited 0 cleanly.
* **Lean & Oracle**: `lean-prove.log` audited 81 declarations / 41 theorems with standard axioms only (`lean 4.36.0`); `oracle-debug.log` and `oracle-speed.log` compared 683 rows (`mismatches=0`) across all 7 families; all 6 `control-oracle-*`, `control-vectors-detected`, `control-lean-bound`, and `control-lean-ff-index` failed for the intended reasons.
* **Quint & Probes**: `quint-typecheck`, `quint-directed` (5/5), `quint-random-7`, `quint-random-20261215`, all 23 `witness-*`, `quint-tlc` (`6351 distinct states found, 0 states left on queue`, depth 7, `No violation found`), and all 6 hidden-symbol + 1 enabled-hooks compile probes passed genuinely.

---

## Blocking Findings

### 1. False-positive negative control: `control-change-scale` passes via `[FATAL]` crash and leak-dump match
* **Evidence**: `.raven/dashboard-paint.840197823130/logs/control-change-scale.log`, `odin/dashboard_paint/paint_test.odin:307-325`, `odin/dashboard_paint/check.py:276-277, 521-527`.
* **What happened**: Mutating `scale = f64(vp.scale) + 1` makes `a.width = 2048, a.height = 1520` at `sc = 1`. `check_view` logs `expected a.width to be 1024, got 2048` / `expected a.height to be 760, got 1520`, **does not return**, and then calls `compare(b.data, fills.bgra, a.width, a.height, 1)` where `b.data` and `fills.bgra` are `1024 × 760 × 4 = 3,112,960` bytes. That triggers a runtime crash:
  `[FATAL] [paint_test.odin:254:()] Bounds check failed: 3112960 is out of range 0..<3112960`.
  Because the crash skips `defer` cleanup, Odin's tracking allocator prints leak lines containing `native.odin:190:capture()`, which accidentally satisfies `check.py`'s `must_match = r"(?i)Bad_Input|capture"`. `check.py` sets `must_not_match=None` and does not reject `[FATAL]` crashes, violating `design.md` L167 (*"Reject unrelated compile failures, crashes, timeouts, unchanged mutations or surviving controls"*).
* **Required fix**:
  1. In `paint_test.odin:check_view`, return early if `a.width != int(vp.w)*sc || a.height != int(vp.h)*sc || a.stride != a.width*4 || len(a.data) != a.stride*a.height` before indexing into `a.data`/`b.data`/`fills.bgra`.
  2. Tighten `control-change-scale`'s `must_match` in `check.py` to match the real scale/extent error (e.g. `expected a\.width to be|Bad_Input`) rather than the word `capture`.
  3. Reject crashes across all runtime and oracle controls in `check.py` (`must_not_match=r"\[FATAL\]|Bounds check failed|SIGSEGV|SIGABRT"`).

### 2. Unexecuted hook/fault-injection stages (`test-hooks-*`) and 8 of 9 `gp.hooks_arm` sites omitted
* **Evidence**: `odin/dashboard_paint/check.py:394-395`, `odin/dashboard_paint/paint_test.odin`, `odin/dashboard_paint/oracle_test.odin`, `odin/dashboard_paint/implementation.md:63`, `design.md` L119.
* **What happened**:
  * `test-hooks-debug` (374s) and `test-hooks-speed` (98.6s) build with `-define:DASHBOARD_PAINT_TEST_HOOKS=true -define:SCENE_PAINT_TEST_HOOKS=true`, yet **no test in `paint_test.odin` or `oracle_test.odin` calls `observe`, `observe_gp`, `gp.hooks_arm`, `gp.hooks_armed`, or `gp.hooks_counts`**. Both stages simply re-ran the exact same 13 uninstrumented tests.
  * Only `.Completion` is ever armed (in `replay/main.odin`). The other 8 required Gekko acquisition/effect sites (`Renderer`, `Pipeline`, `Upload`, `Target`, `Buffer`, `Command`, `Encode`, `Blit`) are never injected or verified for consumption, `observe_gp` rollback, recovery to reference pixels, or balanced resource counters.
* **Required fix**:
  1. Add a `when DASHBOARD_PAINT_TEST_HOOKS && GEKKO_HOOKS` test in `paint_test.odin` that exercises all 9 `gp.Site` values on fixtures forcing each site, asserts `.Metal` (and `.GPU` for `.Completion`), asserts `gp.hooks_armed() == .None`, verifies `observe` and `observe_gp` rollback (`sequence`, `width/height/scale`, `generation`, `pixel_w/pixel_h`), retries cleanly to byte-identical reference pixels, and asserts balanced resource counters via `gp.hooks_counts()` after teardown.
  2. In `check.py`, assert that `test-hooks-debug` and `test-hooks-speed` run the increased test count (or emit a required hook-site completion marker) so the hooks stages cannot be vacuous.

### 3. Per-frame scratch/conversion allocation avoidance is never measured
* **Evidence**: `odin/dashboard_paint/paint_test.odin:487-514`, `odin/dashboard_paint/implementation.md:62`, task prompt (*"avoid per-frame scratch allocations"*), `design.md` L120.
* **What happened**: `test_warm_repeat_is_byte_identical` repeats 100 captures and checks byte equality and `sequence == 101`, but never counts allocator calls, `context.temp_allocator` allocations, or sprite/pipeline creation.
* **Required fix**: Wrap both the painter's allocator and `context.temp_allocator` in counting allocators across the 100 warm repeats; require exactly 1 allocation per warm capture (the owned `Pixels.data` output), 0 temp allocations, and (under hooks-on) 0 `Sprite_New`, `Pipeline_New`, `Target_New`, `Buffer_New`, or `Scratch` events from `gp.hooks_counts()`.

### 4. Replay discards scene mode comparison, omits `observe_gp` fields/coverage checks, and standalone binaries lack leak tracking
* **Evidence**: `odin/dashboard_paint/replay/main.odin:425-450, 458-511`, `odin/dashboard_paint/consumer/main.odin`, `odin/dashboard_scene/example/main.odin:395-403`, `odin/dashboard_paint/check.py:401, 437, 442, 505, 507`, `design.md` L122, L146-157, L161.
* **What happened**:
  * `replay/main.odin:447-448` formats `got := fmt.tprintf("%v", scene.observe(s).mode)` and immediately discards it (`_ = got`) without comparing it against `cur.a.st` / `cur.b.st`.
  * `replay/main.odin:425-426` checks only `observe_gp(...).live`, omitting `generation`, `pixel_w`, and `pixel_h`, and never verifies `gp.hooks_armed() == .None` when `l.perr == "GPU"` or aggregate coverage across the replayed traces.
  * `replay/main.odin` (which also never frees `qo.Trace`), `consumer/main.odin`, and `example/main.odin` (`DASHBOARD_PAINT_REJECT_INIT`) are standalone `odin build` executables with **no `mem.Tracking_Allocator` installed**. Consequently `check.py`'s `leak_scan=True` on `replay-*`, `consumer-run-*`, and `smoke-reject-init` cannot observe leaks or bad frees (`design.md` L122 *"balanced tracked allocations"*, L161 *"tracked standalone ownership"*).
* **Required fix**:
  1. In `replay/main.odin:compare`, compare `scene.observe(s).mode` against `m.st`, compare `observe_gp` `generation`/`pixel_w`/`pixel_h`, verify `.Completion` hook consumption when `l.perr == "GPU"`, and assert required aggregate replay coverage across all traces.
  2. Free `qo.Trace` (`qo.trace_destroy`) in `replay/main.odin` and install `mem.Tracking_Allocator` (reporting leaks/bad frees and failing nonzero) in `replay/main.odin`, `consumer/main.odin`, and `example/main.odin` (`DASHBOARD_PAINT_REJECT_INIT`).

### 5. Omitted visual, identity, resize, and recovery test cases in `paint_test.odin`
* **Evidence**: `odin/dashboard_paint/paint_test.odin:168, 220, 354-436, 525-558, 783-836`, prompt, `design.md` L103-107, L115, L119.
* **What is missing**:
  * **Japanese ink witness unasserted**: `expected_ink` computes `ink.japanese_pixels` (`paint_test.odin:168, 220`), but nothing ever asserts `ink.japanese_pixels > 0` for `.Japanese` or `.Error` (Japanese reason) views.
  * **Undersized and intermediate resizes skip ink & fills-only negative control**: `test_undersized_and_resize` (`paint_test.odin:389`) passes `expect_ink = false` for all 5 resize steps (`640x400@1`, `319x199@1`, `319x199@2`, `1024x760@2`, `1024x760@1`), skipping both `labels_with_ink > 0` and the fills-only negative control on the undersized `319×199` prompt and intermediate resizes. It also omits the `320×200` threshold and rejected stale-pixel / oversized / unsupported-scale metrics.
  * **Loading / Error / Interaction gaps**: `test_states_1x_and_2x` omits explicit `.Loading` after populated data (verifying stale values vanish) and `.Error` with invalid-reason fallback (`DEFAULT_REASON`). `test_hover_and_wheel` does not check detail-date change, press/release/Tab/arrows/focus loss & restore, wheel displacement, or `pick` stability before/after painting (only `test_clip_cuts_ink` checks `pick`).
  * **Identity / poisoning / failed replacement / post-resize failure / warm & growth sweep gaps**: No package test poisons caller text buffers or alternates equal-size same-length different strings to prove no borrowed strings survive publication/paint; no package test verifies failed `replace_source` (invalid calendar and injected allocation error) preserves old state and exact captured bytes before retry; no package test verifies failed `capture` after a successful `on_resize` retains the old accepted extent while the scene holds the new committed `vp`, then recovers on retry; `test_allocation_sweep_with_recovery` (`paint_test.odin:784-836`) only sweeps `init` + first cold capture, omitting warm changed capture, resize/growth capture, and verifying previously captured `Pixels` remain intact across failed captures and painter teardown.
* **Required fix**: Add/extend tests in `paint_test.odin` to cover all of the above (enabling `expect_ink = true` on `test_undersized_and_resize` and asserting `ink.japanese_pixels > 0` on Japanese fixtures).

---

## Secondary / Gate Alignment Findings (Address on Same Retry)

1. **Missing `.Exhausted` handling in example `settle`** (`odin/dashboard_scene/example/main.odin:228-240`, `design.md` L77): `scene.dispatch` returns `err == .None` with `out.reject == .Exhausted`. `settle` should treat `out.reject == .Exhausted` as fatal (`fail(a, "generation exhausted")`).
2. **`control-independent-fill-oracle` mutates the oracle rather than the fills-only capture** (`odin/dashboard_paint/check.py:291-293`, `design.md` L167): Mutating `v.commands[:1]` mutates `expected_fills` rather than giving `capture_fills_only` an independently committed UI window missing a visible bar while keeping the original command oracle.
3. **Parse-only importer evidence for `deps.py`** (`odin/dashboard_paint/check.py:360-383`, `design.md` L165): `deps-migrated-example`, `deps-package`, and `deps-consumer` all include `odin/dashboard_scene/replay/decode` and `quint-odin`; `check.py` should resolve file-level direct imports to prove those packages enter solely via `odin/dashboard_scene/replay_test.odin` and never through production files.
