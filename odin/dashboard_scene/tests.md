# dashboard_scene tests

The latest revision (example host repairs, measured badge width, wrapped
detail rows, `scene_extra_test.odin`, state-level `viewport_contains` and its
test) was edited without being able to run `odin`, `mise`, `python`, `quint` or
`lean` in that session, so it is **unrun**; see implementation.md. The previous
run (`dashboard-scene.a06b9803ab5a`, 77 stages) predates it. Single entry
point, from the repository root:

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
   - `scene_extra_test.odin` (new, unrun): `scene.project` / `bridge.project`
     with short-output and closed cases, `gpu.quad_pixel_box` on every quad at
     both scales, bar colors; repeated-build determinism of commands (rect,
     color, id, clip) and labels (text, cell, clip, pen, bitmap bytes) at
     1024x760, 375x600, 320x200, 319x200, 320x199; ink and contrast in Normal,
     scrolled, Loading, Error and Empty; pick equals an independent
     rect-and-clip brute force on a pixel-center grid in initial, 30-day,
     Home, End and paged frames (clipped and newly exposed bars, breakdown rows
     Miss); bad timestamp, invalid decimal, cross-group and cross-day token
     overflow, uncovered empty source, maximum valid values, split same-key
     point, and caller buffer poisoning after `replace_source`.
   - `state/state_test.odin` also pins `viewport_contains` at the exact edges.
3. Lean (new theorems for trailing ranges, `decLe` order/scale normalization,
   2D clipping at 1x/2x and outward scroll fixed points are **unproven**, see
   implementation.md): `.raven/raven lean prove proofs/Verified.lean`; `lean --run` of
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
   state `viewport_contains` `x < w` to `x <= w` (compared directly at x = width
   by the state test), cache-read tokens dropped, stale pin on toggle,
   omitted `Daily cost (USD)` label, corrupted proved bound, corrupted oracle
   vector, corrupted ITF field (state and scene replay), empty trace. A control
   whose pattern is not found exactly once is reported as a problem.
8. Package sources are hashed before and after; any change fails the run.

## Not covered

GPU pixel readback (blocked upstream, see implementation.md), vertical access
to detail text that overflows the fixed 84 pt detail box, the open
Lean/oracle/replay-consumer/witness/control gaps listed in implementation.md,
and a minimized failing regression trace under `tests/` (none has been
produced).

## Retry guidance

Read `.raven/dashboard-scene-check.log`, then the log named by each failed
stage, before changing code.
