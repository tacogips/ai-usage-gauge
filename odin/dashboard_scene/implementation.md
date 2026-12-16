# dashboard_scene implementation record

## Status: NOTHING WAS COMPILED, RUN OR PROVEN

This implementation session had no permission to execute `odin`, `python`,
`mise`, `quint` or `lean`, and could not read `.raven/dashboard-scene-check.log`
(outside the allowed directories). Every file below was written and reviewed by
reading only. Expect compile errors (`-vet`, shadowing, unused names), proof
failures and model typecheck errors on the first real run. The coordinator must
run `mise exec -- python -B odin/dashboard_scene/check.py` and feed the logs
back. No claim of passing tests, proofs or replays is made anywhere.

Retry 10 (after verify attempt 9): the tool permission situation was
unchanged. `mise`, `odin` and `python` still need approval, and the
`.raven/dashboard-scene-check.log` symlink target is outside the allowed
directories, so the failure cause of attempts 1-9 could not be read. Only a
static review was done. `source.odin` was checked against the real
`usage_windows` signatures (`cost_series`, `series_destroy`, `totals_*`,
`day_table_validate`, `offsets_validate`, `string_cmp`, `clone_string`) and the
example against Gekko `window` types (`Hooks`, `Config`, `Metrics`, `Pointer`,
`Scroll`, `Key`, `Modifiers`, `result_ok`, `result_diag`). Both match. The only
change is correcting deviation 6 below. The failures from attempts 1-9 remain
undiagnosed and unfixed.

Retry 12 (after verify attempt 11): still blocked. `mise exec -- python -B
odin/dashboard_scene/check.py` and `odin version` both returned "requires
approval", and reading `.raven/dashboard-scene-check.log` (directly or via its
symlink target under `/Volumes/Samsung SSD/builds/raven/`) was denied. No code
was changed; changing code blind against an unread failure would only add
unverified edits. Attempts 1-11 remain undiagnosed.

Retry 13 (after verify attempt 12): still blocked. `mise exec -- python -B
odin/dashboard_scene/check.py` returned "requires approval", and `Read` of
`.raven/dashboard-scene-check.log` was denied because the symlink resolves to
`/Volumes/Samsung SSD/builds/raven/ai-usage-gauge-dc18e8fd4da8c987/`, outside
the allowed directory. No code changed. Attempts 1-12 remain undiagnosed.

Retry 14 (after verify attempt 13): still blocked. `mise exec -- python -B
odin/dashboard_scene/check.py` returned "requires approval", and `tail` of
`.raven/dashboard-scene-check.log` was denied (symlink target
`/Volumes/Samsung SSD/builds/raven/ai-usage-gauge-dc18e8fd4da8c987/` is outside
the allowed directory). No code changed. Attempts 1-13 remain undiagnosed.

Retry 15 (after verify attempt 14): still blocked. `mise exec -- python -B
odin/dashboard_scene/check.py` returned "requires approval", and `Read`/`tail`
of `.raven/dashboard-scene-check.log` were denied (symlink target outside the
allowed directory). No code changed. Attempts 1-14 remain undiagnosed.

Retry 16 (after verify attempt 15): still blocked. `mise exec -- python -B
odin/dashboard_scene/check.py` returned "requires approval", and `Read` of
`.raven/dashboard-scene-check.log` was denied (symlink target outside the
allowed directory). No code changed. Attempts 1-15 remain undiagnosed.

Retry 17 (after verify attempt 16): still blocked. `mise exec -- python -B
odin/dashboard_scene/check.py` and `odin version` both returned "requires
approval", and `Read` of `.raven/dashboard-scene-check.log` was denied (symlink
target outside the allowed directory). No code changed. Attempts 1-16 remain
undiagnosed.

Retry 18 (after verify attempt 17): still blocked. `mise exec -- python -B
odin/dashboard_scene/check.py` returned "requires approval", and `tail`/`Read`
of `.raven/dashboard-scene-check.log` were denied (symlink target
`/Volumes/Samsung SSD/builds/raven/...` is outside the allowed directory). No
code changed. Attempts 1-17 remain undiagnosed.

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
| `example/main.odin` | `main` | Runnable macOS window; compiled and linked, never run by checks. |
| `check.py` | Python | Driver with log, coverage audit and negative controls. |

Runtime code (state, source, build, scene) imports only `usage_windows` and
pinned Gekko `ui`, `bridge`, `gpu`. Verification code (replay, oracle,
tests) is separate and nothing at runtime imports it.

## Decisions

- **Reducer owns every transition.** The scene resolves coordinates to a
  semantic `Target` through `ui.window_pick`; `dispatch` is atomic and bumps
  `generation` on source/status events and any view-key change, clearing hover
  and press.
- **Fixed-slot layout** shared by the Quint model and production: slots are
  computed from `(w, h, providers)` so the model can state layout literals
  (22 literals checked by replay against `layout_compute`).
- **Wheel**: 1/256 pt quantization with signed residues; outside the document
  the event is `Ignored` identically in Quint and production.
- **Exact bars**: `bar_len` uses u128 digit-by-digit division on the decimal
  parts, minimum 1 for positive values; the same function is proved in Lean
  (`barLen_*`) and compared by the oracle.
- **Atomic publication**: `stage_and_commit` stages the whole frame in the
  inactive buffer plus registry, then swaps; failure rolls the ID registry back.
- **Admission**: `source_build` validates sessions, builds all
  (range, provider) views and folds them twice in different orders; a mismatch
  or overflow is an error and the previous source stays.
- **Strings**: names are fitted with an ellipsis at a safe stop and remeasured.
  Formatting uses a stack buffer plus clone so allocator failures are visible.
- **Replay observations** are independent of the state diff: the model also
  emits `obs` (mode, detail day, max offsets) and `lay` (layout literals).
- Pointer operands in the model are limited to targets the scene can pick or
  that are malformed. Replay uses raw `dispatch` for malformed targets.

## Known deviations and gaps (honest list)

1. **Nothing executed** (above).
2. **Detail name wrapping** from the design is not implemented; the detail line
   is a single fitted label.
3. **TLC offset domain** is narrower than the design's: scroll offsets are
   restricted to the small values reachable in the wrapper families.
4. **Window example draws quads only.** Text compositing needs the frame's
   native target texture; the window session exposes no safe public API for
   it. Labels and their bitmap ink are tested offscreen instead.
5. **GPU pixel readback** of rendered quads is not tested because Gekko has no
   bulk readback API.
6. (Corrected) The example imports no Metal: it uses `gpu.Clear_Color`, so
   `tests/ui_boundary.py` is not violated by it.
7. The check driver guesses Quint 0.35 flags (`--out-dir`, `--n-traces`,
   `quint verify --backend tlc --init/--step`) and output naming; it globs
   traces and fails loudly when counts are short.

## Upstream Gekko gaps to report

- `surface.end_attach` completion and autorelease behavior for attached
  surfaces are not observable, so the example cannot prove resource retirement
  other than through `gpu_snapshot(...).settled`.
- No bulk texture/readback API for deterministic pixel checks of GPU output.
- No safe text-to-frame API on `window.Frame` (see deviation 4).
- `window.Hooks` names `gm.Renderer` through the Metal package; `gpu.Renderer`
  aliases it, which is what the example uses.

## Missing evidence

Every verification claim: Odin tests (debug and `-o:speed`), Lean proofs and
oracle, Quint typecheck, directed/random/witness runs, TLC, state and scene
ITF replays, negative controls, example link check, `ui_boundary.py`. All are
produced only by `check.py`, which has not been executed.
