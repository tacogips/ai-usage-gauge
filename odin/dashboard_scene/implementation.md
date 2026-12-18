# dashboard_scene implementation record

## Status

Last reviewed verification run: `dashboard-scene.a06b9803ab5a` (all 77 stages
passed: Odin tests debug and `-o:speed` with 0 leaks, Lean 4.36.0 proofs,
73,376 oracle vectors, Quint typecheck/directed/random/witness/TLC with 30d/All
horizontal overflow, ITF replays, example link, API visibility, 9 negative
controls). That run predates the repairs below.

**The repairs in this revision (second block below) were made without any
ability to execute `odin`, `mise`, `python`, `quint` or `lean` (every such
command returned "requires approval"; `.raven` resolves outside the allowed
directory).** They are unverified: nothing was compiled, tested or proven. The
coordinator must run `mise exec -- python -B odin/dashboard_scene/check.py` and
feed `.raven/dashboard-scene-check.log` back. No pass is claimed.

**Retry note (later implement attempt):** execution was again unavailable
(`odin`, `mise`, `python`, `quint`, `lean` all need approval; `.raven` resolves
outside the allowed directory, so neither the workflow log nor the check log
could be read). By source reading only, review blocker 1 is already addressed
by the current `example/main.odin` and `example/sprites.odin` (see the table
below); no further code was changed, because unverifiable edits to the Lean
proofs, the Quint model or `check.py` could turn the last passing stages red.
Blockers 3 (offscreen baseline completeness), 4 (Lean/oracle), 5 (replay
isolation, offscreen-pin witness, control alignment) and detail vertical access
remain open as listed under "Known remaining gaps". Still no pass is claimed.

**Retry note (third implement attempt, still no execution):** `mise exec --
python -B odin/dashboard_scene/check.py` returned "requires approval", and
`.raven` (a symlink into `~/.builds/raven/...`) cannot be read
by `Read`, `cat` or `tail`, so neither `.raven/dashboard-scene-workflow.log` nor
the matching `.raven/dashboard-scene-check.log` nor any stage log could be
inspected. The cause of the failed verify attempts 20-24 is therefore unknown
to this attempt; the coordinator must read the failing stage log first. Work
done by source reading only:

- Cross-checked `example/main.odin`, `example/sprites.odin` and
  `example/retire.odin` against the pinned Gekko declarations
  (`text.Bitmap`/`Draw`/`Sprite`/`rasterize`/`upload`/`encode_composite`,
  `window.Metrics`/`Frame`/`Hooks`/`Modifier`/`Gpu_Snapshot`/`defer_frame`,
  `bridge.Project_Error`, `gpu.Rect`): types, field names and arities agree.
- `scene_extra_test.odin` `test_project_and_pixel_boxes` asserted a hard-coded
  bar position (x = 873, 129 x 120 pt) that could not be confirmed offscreen.
  It now asserts the exact relation `box = bounds * scale` for every quad with
  integral in-viewport bounds (1x and 2x) and only requires that cost and token
  bar quads exist with height > 8 pt. Helper names and signatures used by the
  file were verified to exist in `scene_test.odin`.
- Not changed: Lean theorems, oracle families, Quint model, `check.py`
  controls and replay isolation (blockers 4 and 5), because unverifiable edits
  to proof and model files could break the stages that passed in
  `dashboard-scene.a06b9803ab5a`. Detail vertical access also stays open.

**Retry note (fourth implement attempt, still no execution):** `odin`, `mise`,
`python`, `quint` and `lean` again returned "requires approval", and the
symlinked `.raven` logs cannot be read (`Read`, `cat`, `tail` all refused), so the
cause of verify attempts 20-25 remains unknown. Done by source reading only:

- Re-audited `build.odin` (`badge_w`, `measure_w`, `b_wrap`, `compose_detail`),
  `scene_extra_test.odin` and `example/*.odin` against the pinned Gekko
  declarations (`gpu.quad_pixel_box(q, lw, lh, w, h)`, `gpu.Pixel_Box`,
  `gpu.Quad{bounds, clip, rgba}`, `ui.Command{kind, clip{empty, b}, color}`,
  `ui.rect_bounds`, `text.Bitmap`, `text.rasterize(bm, line, rgba, [2]f64)`),
  and the helper signatures in `scene_test.odin`; no mismatch found.
- **Added to `proofs/Verified.lean` (unproven, written blind):**
  `trailing_excludes_end`, `trailing_includes_last`, `trailing_mono`
  (trailing range excludes the exclusive end); `decLe_refl`, `decLe_total`,
  `pow10_pos`, `decLe_scale` (cross-product order is total and invariant under
  scale normalization); `clip2d_intersect`, `scale2_member`, `scale1_member`
  (2D half-open clipping and pixel-center membership at 1x and 2x);
  `scrollAxis_outward_low` / `scrollAxis_outward_high` (outward-delta fixed
  points). If `lean-prove` fails, the first error names the faulty theorem; the
  likeliest candidates are `decLe_scale` (AC normalization with `simp only`,
  `Nat.le_of_mul_le_mul_right`) and the two `scrollAxis_outward_*` proofs
  (`repeat' split; omega` after unfolding `trunc256`). Remove or repair only
  the failing theorem. `Main.lean.in` is unchanged, so oracle vectors are
  unaffected.
- Still **not** done (needs execution to do safely): the date x provider
  Fubini/rational-sum theorem, the new oracle families (I1 admission/sums, I3
  viewport predicate and committed `scene.pick`, I4 cursor transitions,
  fractional `on_resize`), the separate scene-replay consumer package, the
  offscreen-pin Quint witness, re-aimed `control-stale-pin` /
  `control-label-omitted`, and detail vertical access.

**Retry note (fifth implement attempt, still no execution):** `mise exec --
python -B odin/dashboard_scene/check.py` and `odin version` both returned
"requires approval", and the `.raven` symlink target is outside the allowed
directories, so the workflow log, check log and stage logs for verify attempts
20-26 remain unread. No source, proof, model or check.py changes were made in
this attempt: edits that cannot be compiled, proven or replayed risk turning
the last passing stages red. The open items are unchanged (see "Known
remaining gaps"). No pass is claimed.

## Repairs in this revision (review.md of run a06b9803ab5a)

| # | Blocker | Change (unverified) |
| --- | --- | --- |
| 1 | Example host draw/lifecycle | `example/main.odin`: `metrics_valid` (finite, integral, scale 1 or 2, pixels = extent x scale, 1...16384) before `scene.init` narrows; `usable`/`gate`/`sync` gate every hook on `a.failed`, stale revision and committed-vs-actual metrics and activation (`a.active`); `h_draw` calls `win.defer_frame` before returning true on resync or retirement pressure (resync then `request_display`), verifies `f.metrics.revision`; per-frame temp allocations removed (persistent `draws`); new `example/sprites.odin` reuses a sprite only for byte-identical bitmaps at the same scale, retires unused entries after an encoded frame, destroys fresh uploads of a failed frame and everything at close. |
| 2 | Badge and detail layout | `build.odin`: `badge_w(b)` measures `[N]` and the widest-digit string with `gtext.line_init` (cached in `Builder.bw`) plus the 8 pt gap; `compose_detail` now wraps date, USD/token and component lines with `b_wrap` at caret stops (preferring spaces, any stop inside unbroken runs) instead of ellipsis truncation, so no digit is dropped from the label text. |
| 3 | Offscreen baseline | New `scene_extra_test.odin` (see tests.md). |
| 5 (part) | Viewport guard in state | `state.viewport_contains` is the half-open predicate; `scene.inside` calls it; new state test pins x = width; `control-viewport-guard` now mutates it in `state/geometry.odin` and runs the state package test. |

### Known remaining gaps (not done)

- **Detail vertical access:** wrapped detail rows live in the fixed 84 pt
  `DETAIL_H` box (shared with the Quint model's frozen layout). Rows that do not
  fit (very narrow window with maximal digit strings) are clipped, not
  scrollable. Real vertical access needs a layout change coordinated with the
  model literals; not attempted blind.
- **Lean/oracle (blocker 4):** theorems (trailing range, `dec_le` equivalence,
  date x provider partition, 2D 1x/2x clipping, outward-delta `scrollAxis`
  idempotence) and oracle families (I1 admission/sums, I3 viewport predicate and
  committed `scene.pick`, I4 cursor transitions, fractional `on_resize`) were
  **not added**: unverified proofs could break the currently passing
  `lean-prove` stage.
- **Replay isolation (blocker 5):** scene replay still runs inside
  `package dashboard_scene` (`replay_test.odin`), no offscreen-pin Quint
  witness exists, and `control-stale-pin` / `control-label-omitted` still use
  unit-test detection rather than a replay step and a bitmap-ink assertion.
- **Possible fallout to check first:** compile or `-vet` errors in
  `example/main.odin`, `example/sprites.odin`, `build.odin`, and
  `scene_extra_test.odin`; label/target counts or cell positions asserted by
  `scene_test.odin` that depend on the previous badge width (36 floor) or detail
  row geometry; `viewport-guard` control expected-text regex in `check.py`;
  tight assumptions in the new tests (contrast threshold 0.3, bad-timestamp and
  scale-40 decimal both mapping to `Malformed`, maximum-valid cost admission).

## Repairs in the previous revision (review.md of run 20e74bd8afd2)

## Repairs in this revision (review.md blockers)

| # | Blocker | Change |
| --- | --- | --- |
| 1 | TLC never exercised horizontal scrolling | `t_init_ready` now also starts from 30 days / All (`{r: 2, p: 0}`, `mx = 496` at the first viewport). |
| 2 | Example had no data, no text, wrong `request_display` | `example/main.odin` feeds nine synthetic sessions across three agents, initializes a `text.Painter`, rasterizes and uploads one sprite per label, calls `text.encode_composite` with the projected quads and a light clear colour, verifies metrics and `gpu.target_size(gpu.color_target(f.pass))` before drawing (resynchronizing through `on_resize` on disagreement), requests display only when `out.changed`, and rejects `.Help`. `example/retire.odin` retires sprites only when `window.gpu_snapshot(w).settled` and at close; `example/retire_test.odin` simulates unsettled, settled and close sequences. The earlier "no text-to-frame API on `window.Frame`" claim was wrong: `text.encode_composite` is public. |
| 3 | Missing guards, visuals | `guard()` (Closed then Busy) now runs first in `view`, `observe`, `catalog`, `query_view`, `pick`, `on_pointer`, `on_wheel`, `on_resize`; read helpers return zero values on refusal. Buttons and day bars draw a pressed mark (`is_pressed`). Badge width is `badge_w(catalog size)` (digits + 2 glyphs, at least 36) with an 8 pt gap. `b_ring` no longer draws inverted strips on tiny rects. Sparse date ticks use up to 56 pt centred across skipped columns instead of one 24 pt column. |
| 4 | Public leaks | `@(private)` on `build_frame`, `frame_destroy`, `label_destroy`, `labels_destroy`, `source_build`, `source_destroy`, `single_line_ok`, `catalog_index`, `find_target_point`, `Frame`, `Op`, `Op_Kind`, `Builder`, `Reg_Entry`, `Reg_Kind`, `Source_Data`. `check.py` adds `deps-state` and `deps-replay-state` (`deps.py --forbid vendor/gekko --forbid odin/usage_windows`) and external consumer stages: `consumer-public-api` must compile, `consumer-private-<name>` must fail to compile for each private symbol. |
| 7 | Replay and gate weaknesses | `replay_test.odin` uses raw dispatch only for `Leave` and targets `dst.target_eligible` rejects; a reachable target that is not found is a failure. The rejection code name is compared with the model. `check.py` has no system-Lean fallback and asserts `lean --version` 4.36.0; scene replay uses all random traces (every seed checked). |
| 8 | Stale docs | This file, `tests.md` and the `check.py` docstring were rewritten. |

## Historical: items open before run a06b9803ab5a (superseded by "Known remaining gaps" above)

- **Blocker 3:** `compose_detail` still fits one line with an ellipsis; wrapping
  numeric groups and full names with vertical access is not implemented.
- **Blocker 5:** `scene_test.odin` still lacks `scene.project`/`bridge.project`
  and `gpu.quad_pixel_box` checks, determinism at 375x600/320x200/below-minimum
  including clips and label bitmap bytes, ink contrast across modes, clipped and
  newly exposed pick checks, and the extra admission/poisoning cases.
- **Blocker 6:** `Verified.lean` still lacks the trailing-range, `dec_le`
  equivalence, date x provider partition, 2D clipping and outward-delta
  `scrollAxis` idempotence theorems; `Main.lean.in` and `oracle/main.odin` still
  lack the I1, I3 (viewport/`scene.pick`), I4 cursor and fractional-metric
  families.
- **Blocker 7 (part):** negative controls `stale-pin`, `label-omitted` and
  `viewport-guard` still use unit-test detection instead of the replay step,
  bitmap-ink assertion and state-level predicate named in design.md:118; no
  offscreen-pin witness exists.
- Possible fallout of this revision to look for first: `-vet` or compile errors
  in `example/main.odin` and `build.odin`; changed label/target counts in
  `scene_test.odin` (badge gap 4 to 8, tick cells, pressed marks); replay
  failing if the model emits a reachable target that is clipped away.

## Layout

| Path | Package | Role |
| --- | --- | --- |
| `state/geometry.odin`, `layout.odin`, `reducer.odin` | `dashboard_state` | Pure integer geometry, fixed-slot layout, atomic reducer. No Gekko import. |
| `source.odin` | `dashboard_scene` | Admission of usage_windows data into precomputed, double-folded `View_Data`. |
| `build.odin` | `dashboard_scene` | Label fitting, semantic ID registry, composition into Gekko decorations and targets. |
| `scene.odin` | `dashboard_scene` | Public scene API: `init`, `replace_source`, `set_status`, `on_*`, `view`, `observe`, `project`, `pick`. |
| `proofs/Verified.lean`, `Main.lean.in` | Lean | Theorems and the vector generator for the oracle. |
| `oracle/main.odin` | `main` | Compares production arithmetic with the Lean vectors. |
| `model/dashboard_scene.qnt` | Quint | Reducer mirror, invariants, witnesses, directed runs, TLC wrappers. |
| `replay/decode`, `replay/state` | Odin | Strict ITF decoder and state-only replay against `dst.dispatch`. |
| `replay_test.odin` | test | Scene-level replay through the public API. |
| `example/main.odin`, `retire.odin` | `main` | Runnable macOS window with text compositing and sprite retirement. |
| `check.py` | Python | Driver with log, coverage audit and negative controls. |

Runtime code imports only `usage_windows` and pinned Gekko `ui`, `bridge`,
`gpu`, `text` (and `window` in the example). Verification code is separate.

## Decisions

- The reducer owns every transition; the scene resolves coordinates through
  `ui.window_pick` and `dispatch` is atomic with a generation counter.
- Fixed-slot layout shared by the Quint model and production.
- Wheel is quantized to 1/256 pt with signed residues.
- `bar_len` is exact (u128 / decimal), proved in Lean and compared by the oracle.
- `stage_and_commit` stages the whole frame then swaps; failure rolls the ID
  registry back. Admission folds every view twice and rejects any mismatch.
- The example retires sprites by GPU settledness, never by frame count.
- Pressed state is shown as an inset outline (buttons) or white outline (bars),
  so it is not colour only.

## Upstream Gekko gaps (genuine)

- `surface.end_attach` needs a Foundation completion block and autorelease
  pooling, so no handle-free synchronous completed-frame wrapper exists.
- No bulk owned pixel readback (stride, format, release) for full-frame
  comparison. Completed GPU pixel equivalence is therefore not claimed; only
  projected fills and rasterized glyph bitmaps are checked offscreen.

## Missing evidence

Everything for this revision: compile of the edited example, `build.odin` and
the new tests, Odin tests (debug and speed), the changed `viewport-guard`
control, and a full `check.py` run. Lean, oracle, Quint, TLC and replay stages
are untouched by this revision but unrun with it. Only run
`dashboard-scene.a06b9803ab5a` exists as evidence (see Status).
