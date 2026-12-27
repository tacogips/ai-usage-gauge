# dashboard_scene tests

All of these are **unrun**; see implementation.md. Single entry point, from the
repository root:

    mise exec -- python -B odin/dashboard_scene/check.py

It writes `.raven/dashboard-scene.<id>/` (per-stage logs, traces, `manifest.json`)
and the aggregate `.raven/dashboard-scene-check.log` (running, then the verdict
and run directory). It never calls `mise run test`.

## Stages

1. `tests/ui_boundary.py` dependency boundary.
2. Odin tests, debug and `-o:speed`, with `-vet`,
   `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and
   `-custom-attribute:raven_checked,raven_wrap`; output scanned for leaks:
   - `state/state_test.odin`: bar lengths, columns, metrics, layout literals
     (1024x760 P=2 content 796, plot (76,250,928,120), max_sy 36; 320x200
     content 1100, max_sy 900), scroll/wheel quantization, keys, tab cycle,
     range select, press/release, empty/undersized/loading, generation overflow.
   - `scene_test.odin`: exact acceptance totals, shuffle and 1e-28 substitution,
     admission rejections, empty/zero rows, bar geometry and pick at 1x and 2x,
     scale-identical commands, label fit and bitmap ink, hover/pin/detail,
     keyboard/scroll/resize, status/error/undersized recovery, long and Unicode
     names, allocation-failure sweeps, busy and teardown.
3. Lean: `.raven/raven lean prove proofs/Verified.lean`; `lean --run` of
   `Verified.lean` + `Main.lean.in` produces vectors; `oracle/main.odin`
   compares them with production `bar_len`, `column_span`, `scroll_axis`,
   `metrics_valid`, `ui.rect_contains` (debug and speed).
4. Quint: typecheck; directed `.*Run` tests; seeded random runs (3 seeds,
   100 samples, 40 steps); every `w_*` witness must be violated (reachability);
   bounded TLC families `t_nav`, `t_filter`, `t_scroll`.
5. ITF replay: `replay/state` applies every trace to `dst.dispatch`;
   `replay_test.odin` applies directed, random and witness traces through the
   public scene API and checks that every committed target picks itself.
   Coverage audit: at least 300 applied transitions, a Quit, Invalid, Disabled
   and Ignored rejection, and every operation kind.
6. `example/` is built and linked (never run; no window, no desktop automation).
7. Negative controls on copies under the run directory (each must fail):
   viewport guard `<` to `<=`, cache-read tokens dropped, stale pin on toggle,
   omitted `Daily cost (USD)` label, corrupted proved bound, corrupted oracle
   vector, corrupted ITF field (state and scene replay), empty trace. A control
   whose pattern is not found exactly once is reported as a problem.
8. Package sources are hashed before and after; any change fails the run.

## Not covered

GPU pixel readback, text in the window example, name wrapping in the detail
card, and a minimized failing regression trace under `tests/` (none exists
yet because nothing has been run).

## Retry guidance

Read `.raven/dashboard-scene-check.log`, then the log named by each failed
stage, before changing code.

## System panel

`system_panel_test.odin` checks frame guards and rollback, collapse routing and failure, history gaps and tooltips, 128-core hit geometry, the full-panel budget, and the three bounded memory fixtures. The memory fixture tests inspect painted quads and every segment pixel through hit testing, including a zero-width Free segment and the bounded Cached tooltip. Test-only scene and state files carry `#+test` so production dependency closures exclude them.
