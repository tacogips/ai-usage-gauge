# Resident dashboard surface — implementation report (S2/S3 review repair)

Scope: this stage only. Production path unchanged in behavior: the resident
dashboard requests behind-window blur with a transparent title bar through
Gekko's public window/backdrop API; `dashboard_surface.decide` turns the live
verified appearance into the straight-alpha clear; opaque fallbacks submit
alpha 1. No vendor files changed. No direct GPU, platform or AppKit calls
added. Prior S4 proof/replay/mutation harness preserved untouched except the
tamper-control assert noted below.

## Review defects repaired

### S3 range selection actually transitions (defect 1)

`dashboard_surface_live` now asserts the default selection is `.Days7`
(`s3_range_default`), arms the synthetic mouse click on `.Range, 2, .Cost`
(`.Days30`) instead of the already-selected index 1, and asserts
`range == .Days30` after the click (`s3_mouse_range`), after live resize
(`s3_resize_range_kept`), under the settings panel (`s3_settings_isolation`),
and after settings return (`s3_settings_return_range`). Day-bar scans span
`dst.days_in_range(obs.state.range)` (initial pick and the resized pin click)
instead of a hardcoded 7. The second Tab now asserts focus moved
(`s3_nav_focus`); window activation (`ds.on_active`) is exercised in S2
(`s2_activate_clears_focus`).

### S3 settings return waits for a real restored-dashboard draw (defect 2)

Stage 3 sub 3 now requires `frame_done(v)` before snapshotting
`settings_base_clears`, and sub 8 requires `frame_done(v)` as well, so an
in-flight Tab redraw cannot satisfy the focus-change wait. Sub 4 snapshots
`base_seq = v.draw_sequence` and `base_clears` from `test_last_clear()` when
the panel is dropped. Stage 4 then requires a newer settled draw
(`v.draw_sequence > c.base_seq`), a new clear (`clears_now > c.base_clears`,
`s3_settings_return_redraw`), the restored `.Days30` selection, and the
dashboard clear itself (`s3_settings_return_clear`: the exact blur clear
`[0.965, 0.969, 0.976, 0.82]` when the live sample is Blur, alpha 1 on a
solid latch).

### S2 alpha, swatch, ring and settings coverage (defect 3)

- Alpha bytes: `s2_gap_premul_2x` and `s2_gap_premul_resized` now also require
  the captured alpha byte within ±1 of `round(255 * alpha)`
  (`surface_alpha_ok`); the resized check also composites over white.
- Swatches: the vacuous global indigo count is gone. The same scene is
  resized to 960×900 so both provider rows are in the viewport, and teal and
  indigo are counted only at or below the layout-derived breakdown heading
  (`s2_swatch_teal_region`, `s2_swatch_ink`).
- State rings on the same bound 800×600 scene: a focused+selected range
  button is produced through production pointer dispatch
  (`s2_ring_focus_state`), pixel-counted (`s2_focus_ring`), and its light
  inner stroke is proven by the white-pixel drop after `ds.on_active(&sc,
  false)` clears focus (`s2_focus_inner_stroke`,
  `s2_activate_clears_focus`); inner white vs selected field contrast
  (`s2_focus_inner_contrast`) and outer ring vs unselected field
  (`s2_focus_outer_contrast`) are computed from captured samples. Hover
  (`s2_hover_state/ring/contrast`, `RESIDENT_HOVER` vs plot field) and pin
  (`s2_pin_state/ring/contrast`, `C_PIN` vs plot field) use real
  `ds.on_pointer` moves/clicks on a nonzero bar.
- Settings: solid-fallback capture (`s2_capture_settings_solid`,
  `s2_settings_solid_fallback`: alpha 255, backing-independent composites)
  and a 2x capture (`s2_capture_settings_2x`, `s2_settings_gap_2x` including
  the alpha byte, `s2_settings_ink_2x`, `s2_settings_gap_composite_2x`)
  join the existing 1x blur settings capture.

### S1 and repository gates (defect 4)

- `surface_s1` now exercises the unsupported vector with preference changes
  in both directions on both pages (`s1_unsupported_first/sticky`), page
  switches while latched Reduced (`s1_reduced_page_sticky`) and Blur
  (`s1_blur_page_sticky`), and rejected solid→blur upgrade
  (`s1_unsupported_upgrade_rejected`). Resize retention is covered by the
  live S3 resize stage; no OS settings are written.
- Headless host failure paths in `surface_policy_test.odin` now call the
  production `h_draw`/`h_close` (visibility widened to package-private;
  nil-window guards added to match `h_init`):
  `surface_h_draw_invalid_faults_without_publishing` (invalid sample →
  `.Paint/.Draw/.Bad_Input`, first fault preserved, no state/draw
  publication), `surface_h_draw_settings_not_ready_faults`, and
  `surface_settings_page_exhaustion_and_recommit` (`settings_gen ==
  max(u64)` → `.Capacity`; closed settings window recommit → `.Bad_Input`
  without consuming the generation).
- `odin/resident_app/check.py` adds `dashboard_surface_live_test.odin` to
  `SMOKE_FILES`, so the inline debug/speed suites no longer execute the
  AppKit/Metal live test; `verify:dashboard-surface` runs it standalone via
  `scripts/migration/surface_live.py`.
- `odin/dashboard_surface/check.py`: the `tamper-stale-reopen-prior`
  control now asserts the synthesized `Reopen` op is present before and
  after tampering instead of silently depending on it.

## Gate strengthening

`scripts/migration/surface_live.py` `REQUIRED` gains every new check above
(including `s3_settings_clear_blur`, `s3_settings_return_range`,
`s3_settings_return_clear`, `s3_settings_return_redraw`,
`s2_settings_solid_fallback`, `s2_settings_gap_2x`, ring and swatch-region
checks). `scripts/migration/test_surface_live.py` gains
`test_new_gates_are_required`, asserting each new key is required and that
removing any one rejects the evidence. No gate was weakened.

## Later live-run repair (this retry)

The first unsandboxed live run passed every S1/S2/S3 check except
`s2_swatch_teal_region` (`bad=1`; evidence `teal=0 indigo=2752`). Root
cause, from the generated fixture: at the default `.Days7` range only
the day-31 session is inside the window, so only its provider row
(indigo, catalog index 1) renders in the breakdown; the teal row
(catalog index 0, days 5 and 20) is outside the query. The swatch
capture now selects `.Days30` through production pointer dispatch on
the same scene first (`s2_swatch_range30`: range transition and both
catalog providers present), then counts teal and indigo at or below
the layout-derived breakdown heading. The threshold (> 20) is
unchanged. Two further hardenings from re-review:

- The S3 range assertion (`s3_mouse_range`) is gated on the click
  actually having been sent, so a settled redraw in the arming turn
  cannot be mistaken for the post-click redraw.
- The installed focus hook is exercised in S3, not only `ds.on_active`
  in S2: `test_send_focus` (same test-boundary pattern as
  `test_send_key`) drives production `h_focus`; deactivation must
  clear focus (`s3_focus_inactive`) and reactivation must restore
  `active` (`s3_focus_active`) on newer settled draws, before the
  existing resize checks. `s2_capture_focus/unfocused/hover/pin` and
  `s2_ring_day_point` are now also in `REQUIRED`.

## Later live-run repair (h_focus resize regression)

The installed-focus-hook sequence left keyboard focus empty across the
live resize: deactivation clears `state.focus` to `dst.Focus{}` and
reactivation (`ds.on_active`) restores only `active`, so
`s3_resize_focus_kept` compared empty focus to empty focus. S3 now
re-establishes a non-empty focus before resizing: after
`s3_focus_active` it sends Tab (`s3_resize_refocus_send`), waits for a
newer settled draw, asserts `focus.kind != .None`
(`s3_resize_focus_established`), snapshots that focus, and only then
requests the resize. The resize check itself now requires
`c.focus_before.kind != .None && obs.state.focus == c.focus_before`.
The same retry also takes the remaining non-blocking strengthenings:
`s1_blur_page_sticky` asserts the page alpha (82 dashboard / 88
settings); stage 3 sub 3 waits for `v.draw_sequence > c.base_seq`
(snapshotted when the settings Tab is sent) before snapshotting
`settings_base_clears`; the stage 4 and stage 3 sub 0 solid fallbacks
compare the exact straight clear (`[0.965, 0.969, 0.976, 1]`
dashboard, `[0.07, 0.08, 0.10, 1]` settings via `decide`/`straight`)
instead of alpha only; and
`surface_h_draw_invalid_faults_without_publishing` preserves the first
`.Bad_Input` fault against a distinct would-be `.Capacity` fault
(valid Blur sample, active ready settings page, exhausted
generation), which only the fault gate can be holding back.
`s3_resize_refocus_send`, `s3_resize_focus_established` and
`s3_resize_focus_kept` are in `REQUIRED` (95 checks) and in
`test_surface_live.py` `NEW_GATES`.

## Fresh observations (this sandbox)

- `test_surface_live.py`: 4 tests OK (includes the new gate test);
  every `REQUIRED` name (95) is emitted by the live test source.
- Headless policy tests (5, incl. the h_draw/settings tests): pass.
- Inline resident suite (speed, memory tracking, live/smoke excluded
  per the new `SMOKE_FILES`): 43 tests pass. `dashboard_scene` suite:
  19 tests pass. `dashboard_surface` unit tests: 4 pass in both
  modes. `test_tlc.py`: 4/4. `test_dashboard_proofs.py`: 2/2.
- `surface_live.py` (none, Metal validation, evidence under `/tmp`):
  **blocked in this sandbox** — it has no Metal device and no window
  server, so captures fail and the resident launch fails before S3
  can run; the binary builds, all S1 checks pass (including the new
  page-alpha assert), and S2 state-level checks pass. An unsandboxed
  retry was denied (approval prompts disabled). `.raven/` is a
  symlink outside this sandbox's writable roots, so
  `odin/dashboard_surface/check.py`, `mise run test`,
  `verify:resident-app` and `ui_boundary.py` could not write their
  scratch/logs here; the edited Python compiles and parses cleanly.
  The independent verifier (unsandboxed, twice with memory tracking
  and Metal validation) must re-run `verify:dashboard-surface`, which
  regenerates `.raven/gauge-dashboard_surface-check.log`.

## Reference reconciliation (fixture IDs S1–S4)

Relative to the extracted reference tree used by `docs/migration`:

| Source rows | Replacement decision |
| --- | --- |
| `crates/ai-usage-app/src/ui/mod.rs` (blurred background, transparent chrome), `dashboard.rs`, `settings.rs` | S1–S3: Gekko backdrop request + straight-alpha clears; GPUI launch retired. |
| `design-docs/specs/architecture.md`, `command.md`, `design-pure-gpui-migration.md`; `impl-plans/active/gpui-06-gpui-bento-ui.md`, `gpui-07-app-wiring-and-full-gate.md` | S2/S3 replace historical launch/visual checks; idle-exclusion and readable-content requirements retained. |
| `frontend/src/App.tsx`, `DashboardComponents.tsx`, `DashboardLayout.tsx`, `styles.css` | S2 contrast and S3 pressed/focus checks replace CSS tokens; browser theme storage separate. |
| `verification/AppInvariants.lean`, `verification/Smoke.lean`, `verification/aeneas/*` | No surface proof; S4 owns the new invariants. |
| `.riela/workflows/ccusage-gauge-*` | Evidence only; no historical workflow execution. |

## Remaining gaps / limitations

- Live S2/S3 pixel and window evidence is compile-verified,
  vet-clean and logic-reviewed here, and the state-level parts pass
  in the sandbox; the full passing run (both modes, Metal validation)
  is outstanding until the unsandboxed verifier executes
  `surface_live.py`. The previous unsandboxed run in
  `.raven/gauge-dashboard_surface-check.log` passed everything except
  the empty-focus resize check repaired above.
- Offscreen readback still cannot measure WindowServer blur intensity;
  gap separation is proven by dual-backing composition of captured
  bytes, as before. Actual desktop composition over controlled
  light/dark windows, native titlebar interaction, physical display
  migration, sleep/wake and on-device accessibility preference
  changes remain manual evidence (see `docs/migration/README.md`).
