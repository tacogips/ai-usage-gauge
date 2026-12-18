# Review: `odin/dashboard_scene`

## Verdict

**CHANGES REQUESTED (`approved: false`).**

All 77 stages in the current verification run (`dashboard-scene.a06b9803ab5a`) exited with their expected statuses and terminal `[ok]` markers, with zero reported memory leaks in debug and `-o:speed` Odin tests. Significant progress landed since the prior review (`dashboard-scene.20e74bd8afd2`): TLC now starts from 30 days / All (`mx = 496`), all 14 internal symbols are `@(private)` with `deps.py` and external consumer visibility checks in `check.py`, `scene.odin` guards all reads/adapters with `Closed`/`Busy`, `build.odin` fixes pressed marks / `b_ring` / sparse ticks / `BADGE_GAP`, `replay_test.odin` rejects missing reachable targets and checks rejection names across all 3 random seeds, `check.py` enforces pinned Lean 4.36.0, and `example/` now renders synthetic data with `text.encode_composite` and sprite retirement tests.

However, six blocking items remain (several explicitly left open in `implementation.md:29-45`, plus host-draw/lifecycle bugs found in the new `example/main.odin`).

---

## Verification Log Audit

* **Log paths checked:**
  * `.raven/dashboard-scene-workflow.log`: present, `exit 0`, `VERDICT PASS`, pointing to run dir `~/.builds/raven/ai-usage-gauge-dc18e8fd4da8c987/dashboard-scene.a06b9803ab5a`.
  * `.raven/dashboard-scene-check.log`: present, `verdict: "PASS"`, `problems: []`, matching run dir `~/.builds/raven/ai-usage-gauge-dc18e8fd4da8c987/dashboard-scene.a06b9803ab5a`.
  * Individual stage logs under `~/.builds/raven/ai-usage-gauge-dc18e8fd4da8c987/dashboard-scene.a06b9803ab5a/logs/`: all 77 stage logs audited; every log contains argv, exit status, and terminal `[ok]`.
* **Current passing evidence (verified from logs):**
  * `lean-version`: `exit 0` (`Lean (version 4.36.0, arm64-apple-darwin24.6.0, ...)` from mise-pinned bin dir).
  * `ui-boundary`: `exit 0`; `deps-state` (`odin/dashboard_scene/state` only) and `deps-replay-state` (`replay/decode`, `replay/state`, `state`, `quint-odin` only): both `exit 0` with `--forbid vendor/gekko --forbid odin/usage_windows`.
  * Odin tests (debug and `-o:speed`, `-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -custom-attribute:raven_checked,raven_wrap`, 0 leaks): `test-state` (15 tests), `test-scene` (17 tests), `test-example-retire` (3 tests).
  * `lean-prove`: `exit 0` (`70 declarations, 59 theorems, only propext/Classical.choice/Quot.sound`); `oracle-compare` / `oracle-compare-speed`: `exit 0` (`bar=290 col=70236 scr=1152 met=396 pix=1302`, 73,376 vectors).
  * Quint: `quint-typecheck` (`exit 0`), `quint-directed` (`11 passing`), `quint-random-{20261215,7,424242}` (`100` samples × `40` steps, 0 violations), 22 `witness-*` runs (`exit 1` with matching `❌ w_*`), 3 TLC runs (`tlc-nav`: 18 initial states, 36,158 distinct states; `tlc-filter`: 6 initial states, 18,866 distinct states; `tlc-scroll`: 18 initial states, 134,178 distinct states — all depth 5, 0 violations).
  * ITF replay: `replay-state` (`exit 0`, `states=1095`), `replay-scene-debug` / `replay-scene-speed` (`exit 0`, `states=1095 steps=1047`, all 3 random seeds included, 0 leaks).
  * `example-build` + `example-otool`: `exit 0`, links AppKit/Metal/CoreText/QuartzCore transitively via Gekko.
  * External API visibility: `consumer-public-api` (`exit 0`) and 14 `consumer-private-*` checks (`exit 1` with `not exported by 'ds'`).
  * 9 negative controls: all exited `1` with matching expected diagnostics; package sources unchanged.
* **Read-only workspace check:**
  * `git status --short`: confirmed no edits outside `odin/dashboard_scene/` (only pre-existing untracked `odin/tray_model/`).

---

## Resolved Since Prior Review

* **TLC 30-day horizontal overflow (`model/dashboard_scene.qnt:664`):** Fixed; `t_init_ready` now includes `{ r: 2, p: 0 }` (`mx = 496`), and `tlc-nav`/`tlc-scroll` exhaustively check 18 initial states (36,158 and 134,178 distinct states).
* **Public API visibility & dependency checks (`build.odin`, `source.odin`, `scene.odin`, `check.py`):** Fixed; 14 internal symbols are `@(private)` and verified by `deps-state`, `deps-replay-state`, `consumer-public-api`, and 14 `consumer-private-*` stages.
* **`scene.odin` Closed/Busy guards:** Fixed via `guard()` across `view`, `observe`, `catalog`, `query_view`, `pick`, `on_pointer`, `on_wheel`, `on_resize` (and `project`).
* **`build.odin` partial fixes:** Pressed marks (`is_pressed`), `b_ring` tiny-rect guard, `BADGE_GAP :: 8`, and widened sparse date tick cells landed.
* **Lean pin & replay seed/rejection checks (`check.py`, `replay_test.odin`):** Fixed; no system-Lean fallback, `lean-version` asserts `4.36.0`, `replay_test.odin` fails on missing reachable targets and verifies rejection names, and all 3 random seeds run in `replay-scene-{debug,speed}`.
* **False Gekko gap removed (`implementation.md:83-89`, `example/`):** `example/main.odin` now uses synthetic sessions and `text.encode_composite`, with `example/retire.odin` + `example/retire_test.odin`.

---

## Blocking Findings

### 1. Host draw-skip, revision/gating, temp-allocation, and sprite-reuse defects in `example/main.odin`
* **Locations:** `odin/dashboard_scene/example/main.odin:118, 163-179, 181-241, 255-269, 281-309`.
* **Defect:**
  1. **Unencoded frames submitted as valid draws (`lines 257-264, 281-285`):** On both metrics-mismatch resync (`return !a.failed`) and retirement-pressure skip (`win.request_display(w); return true`), `h_draw` returns `true` without encoding any render pass and without calling `win.defer_frame(w)` (public in `vendor/gekko/window/appkit.odin:75`). Per `vendor/gekko/window/session.odin:491-528`, returning `true` without `win.defer_frame(w)` causes Gekko to commit and present an empty/uninitialized drawable (and on retirement pressure, immediately reschedules into a busy submission loop).
  2. **Unchecked narrowing at init (`line 118`):** `scene.init(&a.scene, i64(m.width), i64(m.height), i64(m.scale))` narrows `f64` to `i64` without verifying finiteness, integrality (`m.width == math.floor(m.width)`), `m.scale == 1 || m.scale == 2`, and `f64(m.pixel_w) == m.width * m.scale` (`design.md:61`).
  3. **Missing revision check and host input/failure gating (`lines 163-269`):** `h_draw` never verifies `f.metrics.revision` (`design.md:100`); `settle` sets `a.failed = true` without clearing `a.ready` or gating hooks on `a.failed`; and `h_pointer`, `h_scroll`, `h_key`, `h_resize`, `h_focus` do not gate on `a.failed`, stale revisions, or committed-vs-actual metrics/activation disagreement before delivering input (`design.md:54-55`).
  4. **Per-frame temp-allocator leak & missing sprite reuse (`lines 287-309`):** `sprites` and `draws` are allocated with `context.temp_allocator` and never freed (nor is `free_all(context.temp_allocator)` called), leaking temp memory every frame; and every draw re-rasterizes and re-uploads all labels instead of reusing sprites for identical bitmap content and scale (`design.md:102`).
* **Required fix:** Call `win.defer_frame(w)` on transient skips (or encode after successful resync) and never return `true` without either encoding a pass or deferring; validate initial metrics before narrowing; track/verify `metrics.revision` and gate input/draw hooks on `a.failed` and committed-vs-actual metrics/activation sync; free per-frame temp buffers; and cache/reuse uploaded sprites keyed by identical bitmap content and scale (moving superseded sets to `Retire`).

### 2. Remaining layout & detail wrapping gaps in `build.odin` (`design.md:23`)
* **Locations:** `odin/dashboard_scene/build.odin:22-35, 570-575, 727-753, 779-782`.
* **Defect:**
  1. `compose_detail` (`lines 727-753`) still fits lines into fixed single-line cells with ellipsis truncation instead of wrapping full provider names (including unbroken strings) and numeric groups with vertical access so all monetary and integer digits are preserved (acknowledged in `implementation.md:31-32`).
  2. `badge_w` (`lines 22-35`) estimates width via `BADGE_CHAR_W :: 9` instead of measuring the largest badge (`"[N]"`) via `gtext.line_init` and wrapping controls/rows before sacrificing badge space (`design.md:23`).
* **Required fix:** Implement wrapped detail rendering with vertical scroll access for full names and numeric groups (preserving all digits), and measure the widest catalog badge with `gtext.line_init` + 8 pt gap rather than a fixed character-width estimate.

### 3. Windowless rendering baseline (`scene_test.odin`) misses mandatory `design.md:33, 45, 55, 106` obligations
* **Locations:** `odin/dashboard_scene/scene_test.odin` (acknowledged open in `implementation.md:33-36`).
* **Defect:**
  1. `scene.project` / `bridge.project` and `gpu.quad_pixel_box` are never called or verified in any `*_test.odin` file (`design.md:106`).
  2. Repeated-build determinism (`test_commands_identical_across_scales`) only checks `1024×760`, omitting `375×600`, `320×200`, `319×200`, `320×199`, `c.clip`, `c.id`, and ordered label upload inputs (including rasterized bitmap bytes by active row, baseline, scale, and clip).
  3. `ink_in_clip` only checks `1024×760` `Normal` mode; it does not check contrasting ink against cell backgrounds, clipped sample bounds against independently specified cells, or visible ink across `375×600`, `320×200`, `Loading`, `Error`, `Empty`, `Undersized`, and scrolled frames.
  4. Pick tests omit clipped-away bar pixels (`Miss`), newly exposed bar pixels after scrolling, breakdown rows returning `Miss`, and expected fill/outline colors (`C_TEAL`, `C_INDIGO`, `C_PIN`, `C_HOVER`, `C_FOCUS`).
  5. Data/lifetime tests omit required `design.md:33, 45, 55` cases: split same-key point, bad timestamp, invalid decimal, maximum valid values, cross-group token overflow, uncovered empty source, shorter-range-only overflow, and caller buffer poisoning after `replace_source`.
* **Required fix:** Add the missing offscreen projection, pixel-box, determinism, bitmap-ink/contrast, clipped/scrolled pick, and data-admission/poisoning tests in `scene_test.odin`.

### 4. Lean theorem & executable oracle correspondence gaps (`design.md:87-88`)
* **Locations:** `odin/dashboard_scene/proofs/Verified.lean`; `odin/dashboard_scene/proofs/Main.lean.in`; `odin/dashboard_scene/oracle/main.odin` (acknowledged open in `implementation.md:37-41`).
* **Defect:**
  1. `Verified.lean` is missing required theorems (`design.md:87`): trailing range excluding the exclusive end `[start, end)`; decimal cross-products preserving rational order and scale-normalization equivalence (including equivalence to `state/geometry.odin:88-102` `dec_le`); full finite date × provider partition conservation and rational USD sums; 2D clipping/rectangle-intersection agreement at 1× and 2×; and non-trivial outward-delta idempotence for `scrollAxis` (`q ≥ 0` at `0` and `q ≤ 0` at `mx`, not just `q = 0`).
  2. `Main.lean.in` and `oracle/main.odin` are missing required vector families (`design.md:88`): **I1** exact rational/Nat fixture & breakdown sums and checked `u64`/decimal overflow rejections compared against `dashboard_scene` admission and `query_view`; **I3** state viewport containment predicate and committed `scene.pick` (currently `pix` only calls `ui.rect_contains` on a synthetic 1px rect); **I4** day cursor transitions (`cursorLeft`/`cursorRight`); and fractional metrics (`1024.5` at 2×) through `scene.on_resize`.
* **Required fix:** Add the missing Lean theorems and oracle vector families and verify them through `lean-prove` and `oracle-compare` / `oracle-compare-speed`.

### 5. Remaining replay isolation, offscreen-pin witness, and negative control alignment gaps (`design.md:63, 94, 118`)
* **Locations:** `odin/dashboard_scene/scene.odin:296-298`; `odin/dashboard_scene/replay_test.odin`; `odin/dashboard_scene/model/dashboard_scene.qnt:556-578`; `odin/dashboard_scene/check.py:64-68, 359-370` (partially acknowledged in `implementation.md:42-45`).
* **Defect:**
  1. **Viewport guard placement & control (`design.md:63, 118`):** `inside` lives in `scene.odin:296-298` rather than `state/`, so `control-viewport-guard` mutates `scene.odin` and checks wheel scrolling instead of mutating `x < width` to `x <= width` in the production `state` viewport containment predicate and comparing that predicate directly at `x = width` before `ui.window_pick`.
  2. **Negative control targets (`check.py:359-370` vs `design.md:118`):**
     * `control-stale-pin` mutates day toggle (`n.pin = index`) caught by a unit test, instead of keeping a stale pin on range shrink caught at a **replay step**.
     * `control-label-omitted` renames `"Daily cost (USD)"` to `"Daily cost"` caught by `has_label`, instead of omitting the label from the committed upload list caught by the **required visible bitmap ink assertion**.
  3. **Scene replay consumer & offscreen-pin witness (`design.md:94`):** `replay_test.odin` still runs inside `package dashboard_scene` (reading private struct fields `s.st`, `s.src`, `s.win`, `s.last_reject`) instead of a separate Gekko-linked importing consumer using only the public API, and no Quint witness/trace covers an **offscreen pin**.
* **Required fix:** Move the half-open viewport containment predicate into `state/` and call it from `scene.pick`/`scene.on_wheel`; move scene replay into a separate importing consumer package; add an offscreen-pin witness in `model/dashboard_scene.qnt`; and align `control-viewport-guard`, `control-stale-pin`, and `control-label-omitted` to the exact mutations and detectors specified in `design.md:118`.

### 6. Documentation still reports the current revision as uncompiled/unrun
* **Locations:** `odin/dashboard_scene/implementation.md:10-16, 91-95`; `odin/dashboard_scene/tests.md:3`.
* **Defect:** Both files still state that the latest revision has not been compiled or run and list all stages under "Missing evidence". Once Blockers 1–5 are fixed and re-verified, update `implementation.md` and `tests.md` to reflect the final verified run, separating proven scope, replay counts, native/offscreen results, and the genuine upstream Gekko readback/completion blockers.

---

## Proof Scope vs Upstream Blockers

* **Covered by current run (`dashboard-scene.a06b9803ab5a`, subject to Blockers 1–5):** Pure integer bar/column/scroll/metric arithmetic (`Verified.lean` + 73,376 oracle vectors), `usage_windows` daily cost/token aggregation for the acceptance fixture, Quint/TLC bounded navigation/filter/scroll invariants (18 initial states including 30d/All horizontal overflow), ITF state & scene replay (1,095 states / 1,047 steps across all 3 seeds), external API visibility/dependency boundaries, and simulated sprite retirement sequences.
* **Genuinely blocked upstream on Gekko (coordinate separately):** Synchronous completed-frame wrapper around `surface.end_attach` completion block/autorelease pool and bulk owned pixel readback. Do not claim completed GPU composite pixel equivalence until those upstream APIs exist.
