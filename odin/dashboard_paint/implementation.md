# dashboard_paint implementation

## Status: written, NOT verified

Every command that could build or check anything (`odin`, `mise exec`, `quint`, `lean`, `python3 -`, `sed -i`, `git -C`) was refused by the sandbox in this session. All files below were written by reading the pinned Gekko, dashboard_scene and quint-odin sources, and **none has been compiled, run or proved**. Expect compile errors, wrong Quint/Lean syntax and flag mistakes on the first real run. The command node runs `mise exec -- python -B odin/dashboard_paint/check.py` independently, then `mise run test` as its own gate. There was no prior `.raven/dashboard-paint-check.log` (first attempt).

## Retry 1 (after `.raven/dashboard-paint-check.log`, passed=false)

The log showed all earlier stages passing (including every `witness-*` stage and the targeted checks) with two failures:

1. `quint-tlc`: TLC explored the unbounded model (80M+ states, ~475s) and died. `model/dashboard_paint.qnt` now has a `dashboard_paint_bounded` module (`bounded_init`/`bounded_step`, 6 turns) and `check.py` verifies that module with `--max-steps 6`, requiring "0 states left on queue" and "No violation found".
2. `replay-debug-build`/`replay-speed-build`: `replay/main.odin` `decode` used `or_return` on `rec_of`, whose error is a `string`, which Odin rejects. It now checks `ea/eb/ep/el != ""` explicitly and returns the message.

Both fixes are **unverified in this session**: my own `odin build` and `quint` commands were refused, so the command node must rerun `check.py`.

Nothing in this document is a pass claim. What exists is the set of files and the checks that are meant to judge them.

## Files

| File | Role |
|---|---|
| `decide.odin` | Pure scalar decisions: ordered guard lists for init, attach and submit (`*_decide` returns guard index and error), `count_fits`, `list_fits`, `viewport_ok`, `metrics_match`, `seq_exhausted`/`seq_next`, `owner_admits`. Used directly by production paths. |
| `paint.odin` | Public `Painter`, `Mode`, `init`, `attach`, `draw`, `capture`, `destroy`. One private `submit` serves both entry points. |
| `hooks.odin` | `Observation`, `observe`, `observe_gp` only under `-define:DASHBOARD_PAINT_TEST_HOOKS=true` (and `SCENE_PAINT_TEST_HOOKS=true` for `observe_gp`). |
| `paint_test.odin` | Real Metal capture tests: independent fill raster, independent label ink (`text.rasterize` of each committed `Line`), fills-only control, 1x/2x, resize, hover, wheel, warm repeat, identity, budgets, host guards, allocation sweep with recovery. |
| `oracle_test.odin` | Compares every row printed by the Lean definitions with the production decisions. Vacuous without `-define:DASHBOARD_PAINT_VECTORS=`, and says so. |
| `proofs/Verified.lean`, `proofs/Main.lean.in` | Theorems and the executable row generator. |
| `model/dashboard_paint.qnt` | Bounded Quint model, 5 directed runs, 23 reachability witnesses, `safe`, `tlc_step`. |
| `replay/main.odin` | ITF replay against real scenes, a real painter and real capture. |
| `consumer/main.odin` | External consumer using only the public surface. |
| `check.py` | The gate. |
| `../dashboard_scene/example/main.odin` | Migrated to the Window painter. |

No other file was changed. dashboard_scene (apart from the example), usage_windows, vendor/gekko and tool configuration are untouched; `check.py` hashes them before and after.

## How the design is realised

* **One request.** `submit` builds a stack `gp.Scene` from `scene.observe(s).state.vp`, `&s.win` and `scene.view(s).labels`. `draw` and `capture` differ only in the final `gp.draw` / `gp.capture` call. Labels map as `text = l.text`, `family = scene.FONT_FAMILY`, `size_pt = l.size`, `tint = l.color`, `baseline = l.pen`, `clip = {f32(l.clip.x), ...}` (inferred literal, no `ui` import).
* **One scale, no scratch growth.** Viewport and scale are validated in `viewport_ok`; in draw mode every one of `width, height, scale, pixel_w, pixel_h` is compared exactly (`metrics_match`). Descriptors live in `State.scratch`, reserved once at `init`; the used prefix is zeroed by a `defer` on every exit.
* **Stream.** `sequence` starts at 0, generation sent to Gekko is `sequence + 1`; the scene address, sequence and extent are installed only after Gekko accepts. A rejected call advances nothing. A second live scene is `Not_Ready`.
* **Ownership.** `init` unwinds in reverse on every failure and publishes `p.state` last. `destroy` detaches `host.painter`, frees descriptors, `gp.destroy`, frees the record, zeroes `p`; repeated or nil is harmless. Pixels are independent `gp.Pixels` released with `gp.release`.
* **Example.** The Window painter is initialised before `run`, attached to a stable `gp.Host`, and `gp.hooks()` plus the five input callbacks are passed. `on_init` starts suspended at a nominal 1024x760@1, `h_resize` checks `out.reject == .Invalid` to suspend, `on_draw` defers (`win.defer_frame`) while suspended and otherwise calls `dp.draw`. Focus reaches the scene even when suspended but does not request display (review note 1). Outer `dp.destroy` runs after `win.run` and before any exit.
* **Smoke.** `-define:DASHBOARD_PAINT_SMOKE=true` uses a populated Japanese sample, `activate = false`, closes from the draw after 4 encoded frames, hard-fails past 12 draws and prints one `DASHBOARD_PAINT_SMOKE ok ...` marker. With `-define:DASHBOARD_PAINT_REJECT_INIT=true` the sample allocator fails its second allocation (offsets, after days) and the process prints `DASHBOARD_PAINT_SMOKE expected-rejection ok consumed=1` only after cleanup.

## Retry 2 (after `.raven/dashboard-paint-check.log`, passed=false)

The log (run `dashboard-paint.3166550508c3`) passed every stage except `replay-debug` and `replay-speed`, both failing with `replay-paint FAIL ... captureRetryTest.itf.json step 2: owned bytes differ from the reference capture`.

Root cause: a bug in `replay/main.odin`, not in the painter. In the `capture` op the reference-byte comparison ran under `if e != .None`, so it fired on the *expected* `GPU` failure of the `Completion` fault witness (nil pixels vs a real reference). The condition is now `e == .None`; failed captures take the `else` branch, which requires nil pixel data. The success path was never compared before, so it is now exercised for the first time.

The earlier open item about `observe_gp` is obsolete: `State` does have the `renderer` field and `paint.odin` uses it consistently (`hooks.odin` only holds the `Observation` type; `observe`/`observe_gp` are in `paint.odin`). Those stages passed in the log.

**Unverified in this session:** my own `mise exec -- python3 -B odin/dashboard_paint/check.py` was refused by the sandbox, so the fix has not been run. The command node must rerun `check.py`. If the now-live success-path comparison reports a real byte difference, that is a genuine finding (reference painter vs the replay painter), not a flake to be masked.

## Deviations from design.md (deliberate or forced)

1. **`attach` lives in `paint.odin`**, not a separate `host.odin`; there is no `host.odin`.
2. **Reduced Quint tuple.** The model tracks status, viewport, a republication counter, and the painter record (live, mode, limits, owner, sequence, accepted extent, output ownership/extent, per-lifetime capture count). It does **not** model reducer generation, hover/wheel residues, `gpLive/gpGeneration`, `scratchZero`, or `bytesMatch` numerically. The replay checks those against production instead: hover must leave the real reducer generation unchanged, `scratch_zero` and `gp` liveness come from `dp.observe`/`observe_gp`, and owned bytes are compared with a separate real reference capture on every step until release. Model label/fill counts are lower bounds only (every status has at least 2 labels and 1 fill), so the zero and one-short budget presets always overflow; the replay compares the real `Capacity`.
3. **Window-mode paths are not in the model replay.** The replay never synthesises a frame. Draw-time metrics mismatch, deferral, `Host` attach guards and sequence exhaustion are covered by unit tests and by the scalar Lean/Odin vectors (`seq` rows include `max(u64)-1/max`), not by ITF.
4. **Clip-through-ink coverage (retry 3 fix).** Verification attempt 3 failed `control-widen-clip`: the mutant (clip +400px) survived `test_hover_and_wheel` because no label there is cut by its clip. `expected_ink` now counts bitmap ink the committed clip excludes (`Ink.clipped_pixels`), and the new `test_clip_cuts_ink` sweeps all five view kinds over 319x199@1x/2x, 400x260, 640x400@2x and 1024x760, fully oracle-compared each time, and **fails if no view has a clip that cuts ink**. `widen-clip` now targets that test. If the sweep finds no cut view the test fails loudly (it never passes vacuously); the fix is then a smaller or different fixture, not a weaker control. **Unverified**: my own `odin test` runs were refused, so it is not known whether one of these sizes cuts ink.
   Also in retry 3: `control-lean-bound` did fail as intended (omega error in `view_products`) but its `must_match` looked for the theorem name, which Lean's error line does not print. It now matches `Verified.lean:L:C: error: omega could not prove`.
5. ~~Allocation sweep scope~~ **Resolved in Retry 6**: the warm repeat now counts allocations (1 per capture, 0 temp, 0 ambient), and `recovery_test.odin` sweeps scene replacement and growth captures.
6. ~~Per-site fault injection limited to Completion~~ **Resolved in Retry 6**: `hooks_test.odin` arms all 9 `gp.Site` values.
7. ~~`gpGeneration/gpPixelW/H` not compared~~ **Resolved in Retry 6**: the replay and `hooks_test.odin` compare generation, pixel extent, limits and mode.
8. ~~No file-level parse-only importer evidence~~ **Resolved in Retry 6**: `check.py` `parse_only_importers` writes `logs/parse-only-importers.log`.

## Gekko capabilities that are missing (documented, not worked around)

* **No pre-shaped `Line` input.** `gp.Label` takes text, family, size, tint; Gekko reshapes. Dashboard labels were fitted/ellipsised against the same family selector (`""`), so the request is reproducible, but equality with the committed `Line` is only verified by pixels, not by construction.
* **No lifetime token for scene identity.** A same-address reinitialised Scene looks identical to the bound one; the contract is "fresh painter per scene lifetime", enforced by caller discipline.
* **No UI commit serial.** Gekko accepts equal generations, so `sequence` numbers submissions rather than publications.
* **No public fault injection in release builds** (only `SCENE_PAINT_TEST_HOOKS`) and **no frame readback for live windows**: the smoke proves window execution and GPU completion counts, not live pixels.
* **Capture staging cap** (256 MiB aligned) propagates as `Capacity`.

## Checks, by evidence kind (all unrun)

* **Proof scope** (`lean-prove`, `oracle-*`, `control-lean-bound`): ordered-guard selection and tail independence, `count*stride <= max(int)` iff, scratch scrub, viewport product bounds, clip membership at scale 1/2, owner/sequence step lemmas with induction over arbitrary submission sequences, reverse-unwind release counts. Not covered: pointer lifetimes, floating conversions, real frees, CoreText, GPU completion.
* **Model coverage** (`quint-*`, `witness-*`, `replay-*`, `control-itf-corrupt`): seeds 7 and 20261215, 100 samples, 40 steps; TLC to depth 6 over `tlc_step`. No unbounded claim.
* **Native pixels** (`test-debug`, `test-speed`, `test-hooks-*`, `control-*`): real Metal capture A versus independent fills-only B and independently rasterised ink E, at 1x and 2x.
* **Resource accounting**: Odin test tracking allocator with fail-on-bad-memory, single thread, `leak-an-owner` control.
* **Smoke** (`smoke-run`, `smoke-reject-init`): bounded 90 s foreground processes with the structured markers above.

`check.py` publishes `.raven/dashboard-paint-check.log` atomically (`running`, then `PASS`/`FAIL`), indexes each stage's log before it starts, refuses to overwrite a newer run's index, and only runs negative controls after every baseline stage passed.

## Known risks I could not resolve without a compiler

* Odin: `#+test`/`#+build` tag order, `defer for`, the nested proc in `test_init_attach_and_destroy_guards`, anonymous struct return of `dp_observe`, and `-vet` unused-variable rules in test helpers.
* `os.read_entire_file` and `strconv.parse_*` use the signatures seen in neighbouring code.
* Quint: nullary `action` definitions, `nondet` scoping inside `any {}`, `.then(all { assert(..), act })` runs, and the `--match ".*Test"` filter.
* Lean: `ff_fail`'s `congr 1; omega` step and `step_owner_stable`'s `simp at h1` cases are the most fragile proofs; the first `lean-prove` run will say.
* Whether `uw.SessionRecord` with a Japanese `agent` passes `single_line_ok`, and whether a calendar without offsets yields `.Calendar` (the replay's `badcal` fixture) are inferred from source, not observed.

## Retry 4 (after `.raven/dashboard-paint-check.log`, run `dashboard-paint.8875012a6218`, passed=false)

That log passed every stage that ran (boundary, deps, builds, Lean, Quint, TLC, replay debug/speed, all witnesses). Four stages failed, `test-debug`, `test-speed`, `test-hooks-debug` and `test-hooks-speed`, all for one test: `test_clip_cuts_ink` reported `cut_views=0`. The other 12 tests passed. Because a baseline stage failed, the negative controls did not run.

Root cause: a fixture gap, not a painter bug. `fit_line` fits every label to its cell and every unscrolled label sits fully inside `cell ∩ viewport`, so no static view has ink outside its committed clip. A clip only cuts ink when a label straddles the viewport edge.

Fix (`paint_test.odin`, `test_clip_cuts_ink`): for the Normal and Japanese kinds, each fixture size now also scrolls through six wheel steps (`dy = 13 + 7*step`, about the viewport centre). After each step it runs the full oracle comparison and counts views whose `last_clipped_pixels > 0`. The test still fails if no view cuts ink. It stays non-vacuous, and `control-widen-clip` still targets it.

**Unverified in this session.** My own `odin test` run was refused by the sandbox. I don't know whether these scroll offsets produce a straddling label. If `cut_views` is still 0, change the wheel offsets or sizes. Don't weaken the assertion. The command node must rerun `check.py`.

## Retry 5 (after `.raven/dashboard-paint-check.log`, run `dashboard-paint.ba856033f59c`, passed=false)

That run's `test-debug` log shows 13 tests in 16m34s with one failure: `test_clip_cuts_ink`, `cut_views=0`. The Retry 4 wheel sweep did not cut any ink either, and it was slow. `test-speed`, `test-hooks-debug` and `test-hooks-speed` failed on the same test. Every other stage passed (boundary, deps, builds, Lean, Quint/TLC, replay, witnesses). The negative controls were skipped because a baseline failed.

Fix (`paint_test.odin`, `test_clip_cuts_ink`): I replaced the sweep with the narrow plot witness from `.riela/workflows/dashboard-paint/clip.odin.in`, as `AGENTS.md` instructs. That is a 320x800 Japanese scene at 1x and 2x. It selects the 30-day range, then wheel-scrolls so the day-11 tick label straddles the right plot edge. It runs `check_view` with the full oracle comparison and the fills-only negative control. It also checks that `pick` returns the same hit before and after painting. It asserts `last_clipped_pixels > 0` at each scale. The earlier visual matrix (`test_states_1x_and_2x`, `test_undersized_and_resize`, `test_hover_and_wheel`), the pick checks, the allocation sweep and the mutant list in `check.py` are untouched. `control-widen-clip` still targets `test_clip_cuts_ink`.

Reported evidence from AGENTS.md, not re-measured here: the witness passes in isolation, and the widened-clip mutant changes 93 pixels at 1x and 246 at 2x outside the mask.

**Unverified in this session.** My own `odin test` runs were refused by the sandbox (every attempt needed approval). I only confirmed that the witness identifiers exist in the checkout: `scene.find_target_point` (`scene.odin:461`), `dst.col_edge` and `dst.history_width` (`state/geometry.odin`), and `dst.Target` (`state/reducer.odin:34`). I did not compile it. The command node must rerun `check.py`.

## Retry 6 (review.md, run `dashboard-paint.840197823130`, approved=false)

The fresh run passed the clip witness (`test_clip_cuts_ink` from `.riela/workflows/dashboard-paint/clip.odin.in`, already integrated in `paint_test.odin`; the review confirmed the widened-clip mutant fails with 93 pixels at 1x and 246 at 2x). It found five blocking defects and three gate-alignment items. All are addressed in source below. **Nothing in this retry has been compiled or run**: every `odin`, `mise exec`, `python3` and `quint` command I issued needed approval and was refused. The clip evidence above is the review's measurement of the earlier checkout, not mine. The command node must run `check.py`; if it reports a compile error or a surprising count, treat that as a defect in this retry's unrun code.

| # | Finding | Change |
|---|---|---|
| 1 | `control-change-scale` passed on a crash | `check_view` now returns before any indexing when the capture or the fills-only image differs from `vp * scale` in width, height, stride or length. `check.py` `stage()` rejects `[FATAL]`, `Bounds check failed`, SIG*, `panic:` in every negative control, and the scale control matches `expected a.width to be N, got M` or `expected err to be None, got ...` instead of the word `capture`. |
| 2 | Hooks stages were vacuous | New `hooks_test.odin`. With both hook defines it arms each of the 9 `gp.Site` values on a fresh painter (Renderer, Pipeline, Upload, Target, Buffer, Command, Encode, Blit, Completion; `.Metal`, `.GPU` for Completion), then 7 on a warm painter after a growth resize. For each it requires consumption (`hooks_armed() == .None`), nil output, unchanged `observe` and `observe_gp` (sequence, extent, generation, pixel_w/h, mode), a retry equal to a fresh reference painter's bytes, and balanced Pipeline/Renderer/Target/Buffer/Sprite/Retain counters plus zero `Scratch` after destroy. It prints `dashboard_paint hooks sites=9 cold=9 warm=7 consumed=16`; `check.py` requires that marker in `test-hooks-*` and forbids it in `test-*`, and both must report the full test inventory. |
| 3 | No warm allocation measurement | `test_warm_repeat_is_byte_identical` wraps the painter allocator, the ambient `context.allocator` and `context.temp_allocator` in counters for 100 repeats: exactly 100 painter allocations (the owned output), 0 temp, 0 ambient. With hooks it also requires zero Sprite/Pipeline/Renderer/Target/Buffer/Scratch events, 100 `Output_New`, and no cache miss. Control `alloc-per-warm-capture` adds one allocation per submit and must fail that check. |
| 4 | Replay/standalone gaps | `replay/main.odin` compares `scene.observe(s).mode` with the model state, compares Gekko generation, pixel extent, limits and mode, requires the armed Completion fault to be consumed when the model expects `GPU`, requires no armed fault after any step, frees each trace with `qo.destroy_trace`, and checks aggregate coverage over multi-trace runs. `replay`, `consumer` and the example (including `DASHBOARD_PAINT_REJECT_INIT`) now run under a `mem.Tracking_Allocator` and exit 1 on a leak or bad free. The example routes its scene, painter and sample allocations through the tracked allocator explicitly because host callbacks may not inherit `context`. New control `control-itf-corrupt-mode`. |
| 5 | Omitted test cases | `check_view` takes `expect_japanese` and asserts `japanese_pixels > 0` for the Japanese and Error views. `test_undersized_and_resize` now runs ink and the fills-only control on every step, including 319x199 at 1x/2x, 319x200, 320x199 and the 320x200 threshold, and rejected metrics (fractional, stale pixel extent, other-scale extent, scale 3, oversized, NaN, zero) must leave the viewport and the bytes unchanged. `test_hover_and_wheel` adds pick-before/after, detail day, hover leave, press/release on the 30-day control, Tab/Shift+Tab/arrows, focus loss and restore, and pixels-change-iff-scroll-moved for four wheel deltas. New `recovery_test.odin`: Loading after data, invalid reason fallback (empty, multi-line, invalid UTF-8, 161 bytes) and valid Japanese reason; caller buffer poisoning and freeing for status reason and source text, and independence of returned pixels; failed `replace_source` (uncovered calendar, injected allocation failure at every ordinal) preserving the exact bytes then retrying; failed capture after a successful resize with the painter keeping its old extent, swept over every allocation of the growth capture and the first ordinals of a warm changed capture, with earlier `Pixels` surviving failures and painter teardown. New controls `publish-extent-before-paint` and `alloc-per-warm-capture`. |
| 6 | `settle` ignored `.Exhausted` | `settle` fails the example on `out.reject == .Exhausted`. |
| 7 | Fill-oracle control mutated the oracle | `independent-fill-oracle` now changes the clear color of the fills-only capture in `capture_fills_only`; the oracle and its commands are untouched. |
| 8 | Importer evidence | `parse_only_importers` scans every `.odin` file's imports, requires that no production file of the painter, consumer, scene, state package or example imports `replay/decode` or `quint-odin`, and requires `odin/dashboard_scene/replay_test.odin` to be present among the importers. It writes `logs/parse-only-importers.log`. |

### Things I could not confirm and expect may need adjustment on the first run

* The exact allocation counts (100 painter allocations, 0 ambient/temp) assume Gekko allocates the output through the painter's allocator and nothing else on a warm path. If Foundation/Cocoa calls use `context.allocator`, `ambient.count` will be nonzero; fix by narrowing the counted region, not by weakening the 1-per-capture assertion.
* `gp.Error.Allocation` for allocator failure inside `gp.capture`, `Metal`/`GPU` per site, and the cold-failure observation of `generation == 0 && pixel == 0` come from Gekko's `alloc_test.odin` and `lifecycle_test.odin`, not from running this package.
* `Retain == Release` after destroy is asserted in `hooks_test.odin`; Gekko's own tests do not assert it.
* Whether the undersized prompt and every resize step contain label ink (required now at every step), that `Tab` focuses a control, and that focus loss clears focus, are read from the reducer source.
* Imports unused under `-vet` when the hooks are off were guarded by keeping every import used outside the `when`.

## Retry 7 (verify run `dashboard-paint.60d06a2cd975`, replay stages failed)

Every stage before `replay-debug` passed in that run, including the tests, the hooks stages, the clip witness and the controls. `replay-debug` and `replay-speed` failed on `captureRetryTest` step 3 with `scene A mode: got Empty want Normal`. That is the mode comparison added in retry 6.

Cause: the replay's own `fixture_make` put its four sessions on Mar 5, 10, 15 and 20. The scene's default range is the last 7 days ending Mar 31, so the real reducer correctly reported `Empty` for the `march` fixture while the Quint model says `Normal`. The replay fixture was wrong. The production code was right.

Fix (`replay/main.odin`): the sessions now fall on Mar 25, 27, 29 and 31 (`u8(25 + 2 * i)`), inside the default range. No production, model or `check.py` change.

**Unverified.** My `odin build` and `odin test` commands were refused by the sandbox, so I did not compile or run this edit. The command node must rerun `check.py`. The `empty` fixture has no sessions and should still give `Empty`. If another replay step reports a mode mismatch, check its fixture dates against the 7-day default range before suspecting production code.

## Retry 8 (verify run `dashboard-paint.327cb2e167a9`, passed=false)

Evidence from that run's logs: 17 of 18 tests passed in every test stage (`test-debug`, `test-speed`, `test-hooks-debug`, `test-hooks-speed`). The single failure was `test_hover_and_wheel`: `press and release must each change pixels`. The clip witness, the hooks test, the allocation checks and the recovery tests all passed there. A second failure was `probe-observation-enabled`: `odin check` reported `Undeclared name: p` and `s`.

| Failure | Cause | Change |
|---|---|---|
| `test_hover_and_wheel` | The assertion was wrong. The reducer keeps `press` as state, but the scene never renders it (`press` appears only in `state/reducer.odin`). Pixels need not change on press. | `paint_test.odin` still oracle-checks the pressed view and still asserts `press.valid` and the committed `Days30` range. It now requires only `released != before`, which the range change guarantees. |
| `probe-observation-enabled` | `check.py` inserted the probe statements after the tracking-allocator teardown in `main`, where `p` and `s` are out of scope. The hidden-symbol probes had the same anchor, so they matched the error text only by accident. | The anchor is now the `// Host wiring ...` comment inside `run()`, where `p` and `s` are live. The hidden-symbol probes now fail on the missing declaration itself. |

The visual matrix, picks, allocation counts and mutant list (including `control-widen-clip`) are unchanged. The clip witness `test_clip_cuts_ink` from `.riela/workflows/dashboard-paint/clip.odin.in` was already integrated and passed in that run. The 93 and 246 pixel figures for the widened-clip mutant are the earlier measurement from AGENTS.md and the review. I did not re-measure them.

**Unverified.** My own `python3`, `odin` and `mise` commands were refused (approval required), so neither edit has been compiled or run. The negative controls did not run in `327cb2e167a9` because a baseline stage failed, so they remain unexercised in this checkout. The command node must rerun `check.py`.

## Retry 10 (verify run `dashboard-paint.a201720c2c36`, passed=false)

Evidence read: `.raven/dashboard-paint-workflow.log` and the stage logs of that run. Every section passed (proof 4/4, model 30/30, pixels 2/2, resources 2/2, smoke 2/2). Every control was killed except `control-independent-fill-oracle`.

**Cause.** The retry 9 mutant removed the only use of `d` in `expected_fills`. Odin reported `'d' declared but not used` at `paint_test.odin:156`, so the mutant never compiled and never reached its assertion. The control was defective. Production code and tests were not.

**Clip witness.** `test_clip_cuts_ink` holds the `clip.odin.in` witness. The `control-widen-clip` log shows the widened clip caught at both scales: `outside label coverage: 93 first (300,641)` at 1x and `246 first (600,1282)` at 2x. These are measured values from that log.

**Changes (`check.py` only).**
1. `independent-fill-oracle` now rewrites the blend to `round_byte(src[ch] + d)`. `d` stays used, so the mutant compiles, and the oracle disagrees with the real fills-only capture.
2. `widen-clip` now requires two outside-coverage reports, the second at x of at least 320, which only the 2x image has. A mutant caught at a single scale no longer passes.

**Unverified.** `python3 check.py` needed approval and was not run, so neither edit has been executed. The command node's next run decides.

## Retry 9 (verify run `dashboard-paint.7eff07a54896`, passed=false)

Evidence read: `.raven/dashboard-paint-workflow.log`. Every stage passed (proof 4/4, model 30/30, pixels 2/2, resources 2/2, smoke 2/2), and every negative control was killed, including `control-widen-clip`. The one exception was `control-independent-fill-oracle`: it exited 0, so the mutant survived (`.raven/dashboard-paint.7eff07a54896/logs/control-independent-fill-oracle.log`).

**Cause.** The mutant changed `clear` on the fills-only capture request in `paint_test.odin`. `test_states_1x_and_2x` still passed, so the clear color is not observable there. Inference, not measured: opaque full-viewport fills cover it. The defect is in the control, not in production code.

**Clip witness.** `.riela/workflows/dashboard-paint/clip.odin.in` is integrated in `test_clip_cuts_ink`. It selects 30 days by pointer, wheels by `offset - sx` and keeps the 20 pt margin inside the capture. It compares picks before and after `check_view`. It resets `last_clipped_pixels` first and then requires it to be above 0 at 1x and 2x. The `widen-clip` mutant targets that test and was killed in the last run. The visual matrix, picks, allocation checks and other mutants are unchanged.

**Change.** In `check.py`, mutant `independent-fill-oracle` now breaks the independent oracle's source-over blend in `expected_fills` (`round_byte(src[ch] + d * (1 - a))` becomes `round_byte(src[ch])`). The real fills-only capture is untouched, so "fills differ from independent raster" must fire if a translucent fill is painted.

**Unverified.** Copy and build commands in my shell were refused, so I did not run the new mutant. If no state in `test_states_1x_and_2x` paints a translucent fill, this mutant also survives. The fallback is to mutate the fills-only request's `width`, which the extent check catches. The 93 and 246 pixel figures for the widened clip come from AGENTS.md and were not re-measured. The command node's next `check.py` run decides.
