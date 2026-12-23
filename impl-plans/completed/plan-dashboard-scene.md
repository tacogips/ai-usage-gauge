# Implementation Plan: `plan-dashboard-scene`

- **planId**: `plan-dashboard-scene`
- **planPath**: `impl-plans/active/plan-dashboard-scene.md`
- **dependsOn**: `["plan-usage-windows"]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§3.1, §3.3, §3.4, §4, §5.1 items 7–8, §5.2)
- **writePaths**:
  - `odin/dashboard_scene/panel_order/order.odin`
  - `odin/dashboard_scene/panel_order/order.qnt`
  - `odin/dashboard_scene/panel_order/Order.lean`
  - `odin/dashboard_scene/panel_order/replay/main.odin`
  - `odin/dashboard_scene/chart_pan/pan.odin`
  - `odin/dashboard_scene/chart_pan/Chart.lean`
  - `odin/dashboard_scene/chart_pan/replay/main.odin`
  - `odin/dashboard_scene/state/layout.odin`
  - `odin/dashboard_scene/state/reducer.odin`
  - `odin/dashboard_scene/state/state_test.odin`
  - `odin/dashboard_scene/model/dashboard_scene.qnt`
  - `odin/dashboard_scene/replay/state/main.odin`
  - `odin/dashboard_scene/replay_test.odin`
  - `odin/dashboard_scene/panels.odin`
  - `odin/dashboard_scene/build.odin`
  - `odin/dashboard_scene/toolbar.odin`
  - `odin/dashboard_scene/scene.odin`
  - `odin/dashboard_scene/source.odin`
  - `odin/dashboard_scene/scene_test.odin`
  - `odin/dashboard_scene/resident_test.odin`
  - `odin/dashboard_scene/drag_test.odin`
  - `odin/dashboard_scene/chart_input_test.odin`
  - `odin/dashboard_scene/input_boundary_test.odin`
  - `odin/dashboard_scene/check.py`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 2 correctness bugs, Wave 3 performance bottlenecks, and Wave 4 Lean/Quint verification drifts in `odin/dashboard_scene` (including `panel_order` and `chart_pan`):
- **Wave 2**:
  - Quad reduction (`rounded`, `progress_ring` in `panels.odin`) + graceful degradation to square corners / simplified rings when approaching quad budget (`max_quads`) instead of failing `.Capacity`.
  - **B-08**: Visibility-aware `panel_order.step` so hidden `.Subscription` pairing never desyncs layout drop preview from drop commit (`panel_order/order.odin`, `state/layout.odin`, `panels.odin`).
  - Toolbar period navigation (Previous/Next/Today) and Refresh remain live in `.Error` (`toolbar.odin:17`, `scene.odin:285-289`).
  - Preserve `range`, `provider`, and `scroll` across `.Loading`/`.Error` transitions (`scene.odin:214`, `reducer.odin:520-527`).
  - Remap `pin` and chart cursor by date ordinal across refreshes when grouping and period are unchanged (`reducer.odin:528-534`).
  - Format chart peak labels cleanly (2 decimals or `K`/`M`, `build.odin:704-706`), round spend on overview budget card (`panels.odin:178`), clamp breakdown token count width to row right edge (`build.odin:838`).
  - Fix `replace_source` `away_from_end` when `mx == 0` (`scene.odin:235`), `Escape` clearing `chart.held` (`reducer.odin:752`), negative `history_days` validation (`source.odin:351`), `.Closed` checked before `.Invalid` in `on_resize`/`on_pointer` (`scene.odin:436-512`), vertical wheel over plot, invalid budget decimal handling (`panels.odin:183-190`), and `chart_pan/pan.odin:31,37` clamping `limit < 0 -> 0`.
- **Wave 3**:
  - Per-scene CoreText shaped-line cache + cached `"…"` ellipsis advance (`build.odin:65-178`), avoiding unused `^gtext.Line` heap allocations when painting uses text sprites.
  - Render-key diffing excluding `press`, `chart.last`, `chart.edge`, `rx`, `ry` (`scene.odin:314`) so no-op pointer/scroll events don't rebuild/repaint.
  - Reuse `ops`, `labels`, and string scratch buffers across frames (`Scene`-owned, freed in `destroy`).
  - Fix `O(P^2)` `source_build` (`source.odin:409-499`) so single-provider views (`p > 0`) are `O(P)` / lazy.
  - O(1) map for `reg_id`/`target_of_id` + prune day entries on `replace_source` (`build.odin:425`, `scene.odin:339`).
  - Deduplicate repeated `layout_compute` calls per turn (`on_pointer`, `toolbar.odin`).
- **Wave 4**:
  - Drift #7 (`panel_order/Order.lean` + `order.qnt`): model actual `order.odin` reducer (`detach`, `o.left` pairing, `visible` mask, `insert`, gutter `16`) and prove valid permutation & unrelated-pair preservation over the finite state space.
  - Ranked #6 (`odin/dashboard_scene/panel_order/Order.lean`, proved in `verify:dashboard-panels`): prove **document-space** section disjointness within `[0, w) x [0, content_h)` (explicitly admitting off-viewport scrollable sections `r.y >= h`), document the viewport-to-document scroll transform `(i64(vx), i64(vy) + sy)` (`scene.odin:403`), and prove distinct mouse-down header hit bounds (`l.sections[id]`, `[r.y, r.y+42)`, gutter/body inert) vs drag row/paired-row/16pt-upper-gutter (`[max(60, r.y-16), r.y)`) hit bounds (`l.rows[id]`, `layout.odin:185-214`), with witnesses for `320x200` off-viewport (`y=234`), `(r.x+10, r.y-1)` gutter, and hidden `.Subscription` pairing.
  - Drift #8 (`chart_pan/Chart.lean`): align `limit < 0 -> 0` with fixed `pan.odin`, add `pointerDrag` ±20480 & `period` trigger theorems + vector check.

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/resident_app/`, `odin/dashboard_paint/`, or `mise.toml`.
- Keep all public signature additions backward-compatible via default parameters (`visible := po.ALL_PANELS` on `po.step`, optional `quad_budget: int = 0` on `Scene`/`build_frame`) so `dashboard_paint` and `resident_app` keep compiling seamlessly until Waves 3–4.
- Keep `panel_order` wire encoding `encode`/`decode` (`'1'..'4'`, `'A'..'D'`) 100% backward-compatible with `verify:dashboard-panels` restart/corrupt tests.

## 3. Exact File-Level Changes & Contracts

1. **Visibility-aware `panel_order` contract (`odin/dashboard_scene/panel_order/order.odin`)**:
   - Define `ALL_PANELS :: bit_set[Panel]{.Overview, .Subscription, .Charts, .Detail}`.
   - Update `step :: proc(order: ^Order, g: ^Gesture, action: Action, target: Panel, side := Side.Before, visible := ALL_PANELS) -> bool`.
   - When computing `full` and drop insertion indices on `.Up`, ignore `o.left` pairing with any panel not in `visible` (and strip broken pairing when a hidden panel is detached/reordered) so layout preview (`layout.odin:127`) and drop commit agree identically when `.Subscription` is hidden.
2. **Quad reduction & graceful degradation (`odin/dashboard_scene/panels.odin`, `build.odin`, `scene.odin`)**:
   - Add an optional `quad_budget: int` field/setter on `Scene` (default `0` = uncapped; `resident_app` sets `MAX_QUADS` in Wave 4).
   - Coalesce/reduce redundant quads in `rounded` and `progress_ring`. When `quad_budget > 0` and remaining quad headroom drops below a conservative threshold, automatically degrade `rounded` to single 1-quad square fills and `progress_ring` to simplified low-quad arcs so frame build succeeds instead of exhausting painter capacity.
3. **Scene state, formatting, & performance (`scene.odin`, `build.odin`, `source.odin`, `toolbar.odin`, `state/reducer.odin`, `state/layout.odin`)**:
   - Keep `toolbar_hit` active for Previous/Next/Today/Refresh in `.Error`.
   - Preserve `range`, `provider` key, and scroll offsets across `.Loading`/`.Error` transitions; remap `pin` and chart cursor by `date_ordinal` when grouping and period match on `replace_source`.
   - Sanitize/reject control chars cleanly in `source.odin` helper or provide a validation helper callable across all 3 groupings (`source_validate_all_groupings`) so `resident_app/admit.odin` (Wave 4) can validate all groupings at admission and fall back safely.
   - Cache shaped line metrics `(text, font_size, max_width)` and cached `"…"` advance inside `Scene`; skip allocating unused `^gtext.Line` objects on the production path when painter uses text sprites (preserving test/inspect paths if needed); reuse `ops`, `labels`, and text scratch buffers; use a `map` for `reg_id`/`target_of_id` and prune day entries on `replace_source`; make `source_build` `O(P)` for `p > 0`.
   - Add `render_key` comparison in `scene.odin:314` excluding `press`, `chart.last`, `chart.edge`, `rx`, `ry` so no-op pointer/scroll events commit state without rebuilding or setting `changed = true`.
   - Keep `odin/dashboard_scene/model/dashboard_scene.qnt`, `odin/dashboard_scene/replay/state/main.odin`, and `odin/dashboard_scene/replay_test.odin` synchronized with the `reducer.odin` / `scene.odin` `.Error` toolbar, `.Loading`/`.Error` preservation, `Escape`, and `pin` remap transitions so `odin/dashboard_scene/check.py` Quint/replay checks stay green.
4. **`chart_pan/pan.odin` & `Chart.lean`**:
   - Clamp `limit < 0` to `0` before clamping pan offset (`pan.odin:31,37`).
   - Prove `pointerDrag` ±20480 threshold and `period` trigger theorems in `Chart.lean` and verify vector correspondence in `chart_pan/replay/main.odin`.
5. **`panel_order/Order.lean`, `order.qnt`, `replay/main.odin`**:
   - Replace adjacent-swap stub in `Order.lean` with the actual `order.odin` reducer (`detach`, `o.left` pairing, `visible` mask, `insert`, gutter `16`) and prove valid permutation & unrelated-pair preservation.
   - Add Ranked #6 document-space `layout_compute` disjointness and distinct mouse-down vs drag/gutter `panel_hit` theorems & witnesses (`320x200` off-viewport `y=234` + scroll `sy=100`, upper gutter `(r.x+10, r.y-1)`, hidden `.Subscription` pairing).
   - Update `order.qnt` and `panel_order/replay/main.odin` to replay visibility-aware gestures.

## 4. Existing Patterns to Imitate

- `odin/dashboard_scene/state/layout.odin:121-141,185-214` for exact resident document-space layout and mouse-down vs drag/gutter hit logic.
- `odin/dashboard_scene/panel_order/replay/main.odin` for ITF trace replay.
- `odin/dashboard_scene/drag_test.odin` for drag-and-drop regression expectations (preserve panel-drag cancellation on snapshot replacement where asserted!).

## 5. Key Pitfalls & Invariants

- **Do NOT break `drag_test.odin`**: `review-dashboard` #8 notes `drag_test.odin` explicitly asserts panel-drag cancellation on snapshot replacement; preserve panel-drag cancellation while remapping `pin` and chart cursor by date ordinal!
- **Memory leaks in caches**: All per-scene shaped-line cache entries, `reg` maps, and reusable `ops`/`labels` buffers MUST be freed cleanly in `scene.destroy`, verified under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- **Document-space vs viewport-space**: Never clip `l.sections` to `[0, h)` in `layout_compute` or `Order.lean`; off-viewport sections in scrollable documents are legal and reached via `doc_y = vy + sy`.

## 6. Test Cases to Add

- Hidden `.Subscription` paired with `.Overview` -> dragging `.Charts` onto `.Overview`'s `.Left`/`.Right` commits the paired row matching the preview.
- `.Error` status -> `toolbar_hit` hits Previous/Next/Today/Refresh; period navigation changes period cleanly.
- `.Ready -> .Error -> .Ready` -> range (e.g. Month), provider filter, and scroll preserved; identical refresh preserves `pin` by date ordinal.
- Large model-heavy scene (40 models at `3008x1650` @ 2x) with `quad_budget = 32768` (and tight budget e.g. `4096`) -> degrades gracefully without `.Capacity` failure.
- No-op mouse-down / 1 pt non-scrolling drag / mouse-up on chart -> `changed == false` (no rebuild).
- `replace_source` with `mx == 0` -> `away_from_end` stays `false`; `Escape` clears `chart.held`; negative `history_days` rejected cleanly; `pan.odin` with `limit = -5` returns `0`.
- Peak label `$987.65432199`, budget card `$123.45678925 / $500` at 320pt, breakdown `2880235104 tokens` at 320pt -> no truncation of limit or overrun past row edge.
- `layout_compute`/`panel_hit`: `320x200` `providers=0` (`y=234`, scrolled `sy=100`), gutter `(r.x+10, r.y-1)` (`.None` on down, `.Before` on drag).

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/dashboard_scene -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings.
2. `odin test odin/dashboard_scene -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/ds-scene` -> exit `0`, zero leaks.
3. `python3 -B odin/dashboard_scene/check.py` -> exit `0`.
4. `mise run verify:chart-pan` -> exit `0` (passes `Chart.lean`, `pan.qnt`, replay, negative tests).
5. `.raven/raven lean prove odin/dashboard_scene/panel_order/Order.lean`, `.raven/raven quint check odin/dashboard_scene/panel_order/order.qnt`, and `quint test odin/dashboard_scene/panel_order/order.qnt --backend rust --match 'Test$' --out-itf '.raven/po-itf/{test}.itf.json'` -> exit `0`, zero `sorry`/custom axioms.
6. `odin build odin/dashboard_scene/panel_order/replay -vet -out:.raven/po-replay` and `.raven/po-replay .raven/po-itf/forwardTest.itf.json .raven/po-itf/backwardTest.itf.json .raven/po-itf/cancelTest.itf.json .raven/po-itf/restartTest.itf.json .raven/po-itf/twoPairsTest.itf.json .raven/po-itf/scrollTest.itf.json` and `RAVEN_RUNNER=odin/dashboard_scene/panel_order/replay .raven/raven quint test odin/dashboard_scene/panel_order/order.qnt safe 100 50 12345` -> all exit `0`.

## 8. Completion Criteria & Progress Tracking

- All 6 verification commands exit `0`; `git diff` touches only `writePaths`; logs recorded in worker progress notes.
