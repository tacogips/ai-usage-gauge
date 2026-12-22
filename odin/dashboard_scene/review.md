# Review: `odin/dashboard_scene`

## Verdict

**CHANGES REQUESTED (`approved: false`).**

All 57 stages in the current verification run exited with their expected statuses and terminal `[ok]` markers, with zero reported memory leaks in debug and `-o:speed` Odin tests. However, independent audit of the implementation, tests, Lean proofs, Quint/TLC model, ITF replay, runnable example, and `check.py` against `odin/dashboard_scene/design.md` and the task requirements identified concrete blocking defects in model-checking validity, the runnable window example, rendering/state correspondence, proof/oracle coverage, API boundaries, and gate enforcement.

---

## Verification Log Audit

* **Log paths checked:**
  * `.raven/layout-check.log`: **not present** in workspace (stale filename in review prompt).
  * `.raven/dashboard-scene-workflow.log`: present, `exit 0`, `VERDICT PASS`.
  * `.raven/dashboard-scene-check.log`: present, `verdict: "PASS"`, `problems: []`, pointing to `ai-usage-gauge-dc18e8fd4da8c987/dashboard-scene.3dbf65ca56ff` in the external Raven build directory.
  * Individual stage logs under `ai-usage-gauge-dc18e8fd4da8c987/dashboard-scene.3dbf65ca56ff/logs/` in the external Raven build directory: all 57 logs checked, complete with argv, exit status, and terminal `[ok]`.
* **Current passing evidence (verified from logs):**
  * `ui-boundary`: `exit 0` (`odin/usage_windows` and `odin/dashboard_scene/example` pass `tests/ui_boundary.py`).
  * Odin unit/scene tests: `test-state-debug` / `test-state-speed` (15 tests, 0 leaks), `test-scene-debug` / `test-scene-speed` (17 tests, 0 leaks), built with `-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -custom-attribute:raven_checked,raven_wrap`.
  * `lean-prove`: `exit 0` (`70 declarations, 59 theorems, only propext/Classical.choice/Quot.sound`).
  * `oracle-compare` / `oracle-compare-speed`: `exit 0` (`bar=290 col=70236 scr=1152 met=396 pix=1302`, total 73,376 vectors).
  * Quint: `quint-typecheck` (`exit 0`), `quint-directed` (`11 passing`), `quint-random-{20261215,7,424242}` (`100` samples × `40` steps, no violations), 22 `witness-*` runs (`exit 1` with matching `❌ w_*`), 3 TLC runs (`tlc-nav`: 2,502 distinct states; `tlc-filter`: 18,866 distinct states; `tlc-scroll`: 3,366 distinct states — **see Blocking Finding #1 below**).
  * ITF replay: `replay-state` (`exit 0`, `states=1095`), `replay-scene-debug` / `replay-scene-speed` (`exit 0`, `states=726 steps=687`, 0 leaks).
  * `example-build` + `example-otool`: `exit 0`, links AppKit/Metal/CoreText/QuartzCore transitively via Gekko.
  * 9 negative controls: all exited `1` with matching expected diagnostics; originals unchanged.
* **Read-only independent checks run during review:**
  * `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/dashboard_scene/state --forbid vendor/gekko --forbid odin/usage_windows`: passed (`odin/dashboard_scene/state` only).
  * `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/dashboard_scene/replay/state --forbid vendor/gekko --forbid odin/usage_windows`: passed (`replay/decode`, `replay/state`, `state`, `quint-odin` only).
  * `$(mise where github:leanprover/lean4)/bin/lean --version`: confirmed `Lean (version 4.36.0, arm64-apple-darwin24.6.0, ...)`.

---

## Blocking Findings

### 1. TLC families `tlc-nav` and `tlc-scroll` are vacuously stuck in `Loading` mode
* **Locations:** `odin/dashboard_scene/model/dashboard_scene.qnt:327-331, 653-669`.
* **Defect:** `t_init` calls `init`, which always initializes `st.status = "Loading"`. Neither `t_nav` (`n_key, n_resize, n_active`) nor `t_scroll` (`n_wheel, n_key, n_resize`) includes `a_source`. Consequently, `st.status` can **never** become `"Ready"` in either TLC family: `controls_on(st)` and `history_on(st)` remain permanently `false`, and every navigation key (except `Quit`/`None`) and every wheel event is immediately rejected as `"Disabled"`. Meanwhile `t_filter` includes `a_source` but excludes `n_key`, `n_wheel`, `n_resize`, and `n_active`.
* **Required fix:** Initialize `t_nav` and `t_scroll` from explicit ready (and empty/undersized) initial states or include `a_source` so TLC exhaustively checks active navigation (`Tab`, `Shift_Tab`, `Left`, `Right`, `Home`, `End`, `Activate`, `Escape`, focus/reveal) and active scrolling (`wheel` horizontal/vertical, residue clamping, `Page_Up`/`Page_Down`) across `Normal` and `Empty` modes.

### 2. Runnable macOS window example omits text compositing, ships empty data, and reports a false Gekko gap
* **Locations:** `odin/dashboard_scene/example/main.odin:8-12, 43-55, 115, 159-163, 176-193`; `odin/dashboard_scene/implementation.md:119-121, 136`.
* **Defect:**
  1. `example/main.odin:52-55` supplies **zero sessions** (`s.sessions` is `nil`), so the example only displays the `Empty` state instead of synthetic `usage_windows` sessions (daily charts, metric cards, provider breakdown, hover/pin detail).
  2. `example/main.odin:176-193` calls `gpu.encode_quads(...)` with a dark clear color `{0.07, 0.08, 0.1, 1}` and **never renders text labels**. Both `example/main.odin:9-12` and `implementation.md:119-121, 136` falsely claim Gekko lacks a public text-to-frame API on `window.Frame`. In fact, `vendor/gekko/text/composite.odin:32-40` provides `text.encode_composite(p: ^Painter, cmd: ^MTL.CommandBuffer, rpd: ^MTL.RenderPassDescriptor, logical_size: [2]f64, quads: []metal.Quad, draws: []Draw, clear: MTL.ClearColor) -> Error`, and `vendor/gekko/gpu/pass.odin:10-25, 40-50` provides `gpu.Renderer`, `gpu.Quad`, `gpu.Rect`, `gpu.Clear_Color`, `gpu.color_target`, and `gpu.target_size` — exactly as designed and verified in `design.md:98-102` and `design-review.md`.
  3. `example/main.odin` omits: `text.painter_init` / `painter_destroy`, `text.rasterize` + `text.upload` + `text.Draw` + `text.encode_composite` (with light canvas `C_BG`), attachment size & revision verification (`gpu.target_size(gpu.color_target(f.pass))`, `f.metrics.revision`), metrics/activation resynchronization, sprite retirement gated on `window.gpu_snapshot(w).settled`, and tests for simulated `unsettled`/`settled`/`close` retirement sequences (`design.md:100-102`).
  4. `example/main.odin:115` calls `win.request_display(a.w)` unconditionally even when `out.changed == false`; `h_key` (`lines 159-163`) silently drops `.Help` instead of rejecting disallowed modifiers (`design.md:78`).
* **Required fix:** Feed synthetic `usage_windows` sessions in `example/main.odin`, implement the full `design.md:98-102` public `gpu`+`text`+`window` composite and sprite-retirement path (without Metal/AppKit imports), add unit tests for sprite retirement sequences, gate `request_display` on `out.changed`, reject `.Help` modifier, and remove the false `window.Frame` upstream gap claim from `implementation.md` (keeping only the genuine upstream `surface.end_attach` completion/pool wrapper and bulk pixel readback gaps).

### 3. State/scene contract deviations against `design.md`
* **Blur fails to reset wheel residues (`design.md:83`):**
  * `odin/dashboard_scene/state/reducer.odin:487-491` and `odin/dashboard_scene/model/dashboard_scene.qnt:222-224` clear `focus` (and bump generation, clearing `hover`/`press`) on `Activate(false)` (blur), but leave `rx` and `ry` unchanged. `design.md:83` explicitly requires: *"Reset residue on resize, blur, status/source/filter reset and explicit paging or reveal on that axis."*
* **Same-filter re-selection can scroll (`design.md:75`):**
  * `state/reducer.odin:419-445` (`select_filter`) calls `reveal(n, src)` even when `changed == false`. Clicking a partially scrolled filter button whose selection is already active changes `n.sy`, violating *"Same selection leaves filters and scroll unchanged."*
* **Missing `Busy` / `Closed` guards on reads and host adapters (`design.md:54`):**
  * `scene.odin:418-449`: `view`, `observe`, `catalog`, and `query_view` do not reject calls when `s.busy` is true (`observe`, `catalog`, `query_view` also do not check `s == nil || !s.initialized`).
  * `scene.odin:340-353, 355-385, 393-410`: `on_pointer` and `on_resize` return `.Invalid` before checking `Closed`/`Busy`, and `on_wheel` reads `s.st` and `s.src` before `dispatch` checks `s.busy`.
* **Visual & layout gaps in `build.odin` (`design.md:23`):**
  * Pressed state (`b.st.press`) is never rendered on buttons or chart bars (`build.odin:536-550, 655-663`).
  * `BADGE_W :: 36` and `BADGE_GAP :: 4` (`build.odin:22-23`) are hardcoded instead of measuring the largest badge plus an 8 pt gap (badges `[1000]`..`[4096]` truncate inside 36 pt).
  * `compose_detail` (`build.odin:680-706`) truncates long values and names with single-line ellipsis instead of wrapping numeric groups / full names with vertical access to preserve all monetary and integer digits (also admitted in `implementation.md:115-116`).
  * `compose_chart` (`build.odin:659, 662`) passes `col.w - 2` / `col.w - 4` to `b_ring` without guarding `r.w < 2 * t`, which draws inverted vertical strips outside narrow columns (`col.w < 4`), and tick cells (`line 674`) use single-column width `c - a` (`24 pt` at 30d/320px), truncating `"03-31"` even when `step` skips adjacent columns.

### 4. Public API visibility leaks and missing consumer/dependency enforcement
* **Locations:** `odin/dashboard_scene/build.odin:70, 81, 177-221, 409-422`; `odin/dashboard_scene/source.odin:60-70, 100, 259, 385`; `odin/dashboard_scene/scene.odin:461`; `odin/dashboard_scene/check.py:215`.
* **Defect:** `design.md:50-53` requires keeping data projection, formatting, ID registry, and frame staging private with `@(private)`, exposing only the public `Scene` API, and verifying via `deps.py` and an external importing consumer that private helpers cannot be named and that `state` and `replay/state` exclude `vendor/gekko` and `odin/usage_windows`. Currently `build_frame`, `frame_destroy`, `label_destroy`, `labels_destroy`, `source_build`, `source_destroy`, `single_line_ok`, `catalog_index`, `find_target_point`, `Frame`, `Op`, `Builder`, `Reg_Entry`, and `Source_Data` are all public, and `check.py` never runs `.agents/skills/odin-package-design/scripts/deps.py` on `state` or `replay/state` nor runs an external-package API/visibility check.
* **Required fix:** Mark internal types and helpers `@(private)` (move `find_target_point` to test/replay helpers or keep it out of the public surface), add `deps.py` stages to `check.py` for `odin/dashboard_scene/state` and `odin/dashboard_scene/replay/state` forbidding `vendor/gekko` and `odin/usage_windows`, and verify public API usage from an external importing test package.

### 5. Windowless rendering baseline (`scene_test.odin`) misses mandatory `design.md:106` & `33, 45, 55` obligations
* **Locations:** `odin/dashboard_scene/scene_test.odin:248-359, 372-513, 714-800`.
* **Defect:**
  1. `scene.project` / `bridge.project` and `gpu.quad_pixel_box` are **never called or tested** in any `*_test.odin` file (`design.md:106`).
  2. Repeated-build determinism (`test_commands_identical_across_scales`, `scene_test.odin:444-467`) only tests `1024×760` (missing `375×600`, `320×200`, `319×200`, `320×199`), omits comparing `c.clip` and `c.id`, and never compares ordered label inputs (`pen`, `clip`, `color`, `size`, and rasterized bitmap bytes by active row) across repeated builds.
  3. `ink_in_clip` only runs on `1024×760` `Normal` mode; it never verifies contrasting ink against cell backgrounds, clipped sample bounds against independently specified cells, or visible ink in `375×600`, `320×200`, `Loading`, `Error`, `Empty`, `Undersized`, or scrolled frames.
  4. Pick tests never cover **clipped** bar regions (asserting clipped-away pixels return `Miss`), **newly exposed** bar pixels after scrolling, breakdown rows returning `Miss`, or expected fill/outline colors (`C_TEAL`, `C_INDIGO`, `C_PIN`, `C_HOVER`, `C_FOCUS`).
  5. Data/lifetime tests omit required `design.md:33, 45, 55` cases: split same-key point, bad timestamp, invalid decimal, maximum valid values, cross-group token overflow, uncovered empty source (empty sessions + incomplete offset interval), shorter-range-only overflow, and caller buffer poisoning after `replace_source`.

### 6. Lean theorem & executable oracle correspondence gaps (`design.md:87-88`)
* **Locations:** `odin/dashboard_scene/proofs/Verified.lean`; `odin/dashboard_scene/proofs/Main.lean.in`; `odin/dashboard_scene/oracle/main.odin`.
* **Defect:**
  1. `Verified.lean` is missing proved theorems required by `design.md:87`:
     * trailing range excluding the exclusive end `[start, end)`;
     * decimal cross-products preserving rational order and scale-normalization equivalence (including equivalence to the `dec_le` division/ceiling branches used in `state/geometry.odin:88-102`);
     * full finite date × provider partition conservation (not only binary `sum_split`) and rational USD sums;
     * clipping / rectangle-intersection agreement at 1× and 2× scales;
     * non-trivial limit idempotence for `scrollAxis` (`Verified.lean:210-212` only proves `q = 0`, not outward deltas `q ≥ 0` at `0` and `q ≤ 0` at `mx`).
  2. `Main.lean.in` and `oracle/main.odin` are missing oracle vector families required by `design.md:88`:
     * **I1:** zero vectors comparing Lean exact rational/Nat fixture and breakdown sums or checked `u64` / decimal overflow rejections against `dashboard_scene` admission and `query_view`;
     * **I3:** `pix` only calls `ui.rect_contains` on a synthetic 1px rect (`oracle/main.odin:213`), never testing the viewport predicate or committed `scene.pick`;
     * **I4:** zero vectors for day cursor transitions (`cursorLeft`/`cursorRight`);
     * fractional metrics (e.g., `1024.5` at 2×) are not exercised through `scene.on_resize`.

### 7. Scene replay fallback & `check.py` gate weaknesses (`design.md:94, 114, 118`)
* **Locations:** `odin/dashboard_scene/replay_test.odin:74-82, 161`; `odin/dashboard_scene/check.py:144-152, 208-212, 308, 326-343`; `odin/dashboard_scene/model/dashboard_scene.qnt:557-579`.
* **Defect:**
  1. **Silent pick bypass in scene replay (`replay_test.odin:76-78`):** When `find_target_point(s, st.target)` returns `ok = false`, `replay_test.odin` silently falls back to raw `dispatch(s, ev)` instead of failing! Only genuinely malformed targets (`!well_formed(t)`) should bypass `pick`; any valid `pickable` target that fails `find_target_point` must fail replay. Also, `replay_test.odin:161` only checks `rejected == st.ok` without verifying that the rejection code (`Invalid`/`Disabled`/`Ignored`) matches `st.reject`, and it runs inside `package dashboard_scene` rather than a separate importing consumer.
  2. **Lean pin fallback not rejected (`check.py:144-152, 208-212`):** `lean_env()` silently returns `{}` if `mise where github:leanprover/lean4` fails, allowing `shutil.which("lean")` to fall back to system Lean. `check.py` also never runs `lean --version` to assert `4.36.0` (`design.md:114`).
  3. **Negative control mismatches (`check.py:326-343` vs `design.md:118`):**
     * `control-stale-pin` mutates day toggle (`n.pin = index`) checked by a unit test, instead of keeping a stale pin on range shrink caught at a **replay step**.
     * `control-label-omitted` renames `"Daily cost (USD)"` to `"Daily cost"` caught by `has_label`, instead of omitting the label from the committed upload list caught by the **required visible bitmap ink assertion**.
     * `control-viewport-guard` mutates `scene.odin` tested via wheel instead of the viewport containment predicate at `x = width` before `ui.window_pick`.
  4. **Incomplete replay/witness coverage:** `check.py:308` selects `random_[:6]` from alphabetically sorted traces (5 from seed `20261215`, 1 from `424242`, **0 from seed `7`**), and no witness or test exercises an **offscreen pin** (`design.md:94`).

### 8. Stale implementation/test documentation
* **Locations:** `odin/dashboard_scene/implementation.md:3-65, 112-145`; `odin/dashboard_scene/tests.md:3, 47-51`; `odin/dashboard_scene/check.py:14-16`.
* **Defect:** `implementation.md`, `tests.md`, and `check.py` still state `"NOTHING WAS COMPILED, RUN OR PROVEN"` / `"STATUS: UNVERIFIED"` with 18 obsolete retry blocks, and `implementation.md` retains the false Gekko `window.Frame` text-compositing blocker. Update all three documents once the fixes above are implemented and re-verified, separating proven scope, replay counts, native/offscreen results, and the genuine upstream Gekko readback/completion blockers.

---

## Proof Scope vs Upstream Blockers (Accurate Separation)

* **Covered by current proofs/tests (subject to fixes above):** Pure integer bar/column/scroll/metric arithmetic (`Verified.lean` + 73,376 oracle vectors), `usage_windows` daily cost/token aggregation for the acceptance fixture, Gekko `ui` scene command/pick correspondence and offscreen `text.rasterize` bitmap alpha presence.
* **Not blocked upstream (must be fixed in `odin/dashboard_scene`):** Text + quad compositing in the runnable window example (`text.encode_composite` is already public in `vendor/gekko/text/composite.odin`).
* **Genuinely blocked upstream on Gekko (coordinate separately):** Completed GPU pixel readback (handle-free synchronous wrapper for `surface.end_attach` completion/autorelease pool + bulk frame readback API). Do not claim completed GPU composite pixel equivalence until those upstream APIs exist.
