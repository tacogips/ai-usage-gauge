# Resident dashboard surface — tests (S2/S3 review repair)

Test entry points and what each proves. All live checks print
`SURFACE_CHECK <name> ok=true` lines consumed by
`scripts/migration/surface_live.py`; `GAUGE_SURFACE_OK` prints once only
after every check succeeds.

## `odin/resident_app/dashboard_surface_live_test.odin` (`dashboard_surface_live`)

- **S1** (`surface_s1`): `dashboard_request` through public
  `gekko:window/backdrop` resolve/refresh → production decoder → `decide`:
  all reduced/supported pairs; blur→reduced downgrade and sticky latch;
  unsupported first/sticky under preference changes on both pages;
  reduced/blur page-switch stickiness; rejected solid→blur upgrade; fresh
  reopen; invalid tuples; explicit opaque requests (both titlebar choices).
- **S2** (`surface_s2`): production resident scene + generated snapshot
  through `dp.capture_with_clear` / `gp.capture`:
  - gap premultiply + alpha byte (±1 of `round(255·alpha)`) at 1x, 2x and
    after resize; dual-backing (black/white) composition of captured bytes
    vs the straight reference; blur separates, solid fallback identical;
  - opaque foreground ink (text, muted, teal/indigo bars, buttons)
    over transmitting panel, card and plot fields. Check premultiplied
    card and plot interiors over broad regions. Measure light ink against
    the brighter white composite, which gives the lower contrast bound.
  - labels-omitted comparison capture (glyph ink present only with labels);
  - breakdown swatches counted inside the layout-derived breakdown region
    in a 960×900 capture (teal and indigo separately), after selecting
    `.Days30` on the same scene so both fixture providers are in the
    query (`s2_swatch_range30`); at the default `.Days7` only the
    day-31 (indigo) provider is present;
  - state rings on one bound scene: focused+selected button (outer focus
    ring, light inner stroke, both contrasts, focus cleared via
    `ds.on_active`), plot hover ring + contrast, pinned column ring +
    contrast — all driven through production dispatch/`on_pointer`;
  - settings scene: 1x blur, solid fallback (alpha 1, backing-independent),
    and 2x captures with gap/alpha/composite/ink/contrast checks.
- **S3** (live driver): real `run()` window; verified blur, hidden window chrome,
  grab-area hit testing and Command-W close; pick resolution for range/day/gap;
  synthetic mouse click transitions `.Days7 → .Days30` (asserted only after the click was
  sent); gap miss keeps selection; Tab focus moves
  (asserted twice); installed focus hook deactivates/reactivates
  (`s3_focus_inactive/active`); reactivation leaves focus empty, so a
  Tab re-establishes non-empty focus (`s3_resize_refocus_send`,
  `s3_resize_focus_established`) before the live resize, which keeps
  that exact non-empty focus and the selection; day-bar pin at the
  new geometry (scan over `days_in_range(selection)`); settings panel
  isolation, Tab/Escape through the installed key hook, focus feed-forward
  redraw after a settled snapshot; settings return requires a newer settled
  dashboard draw, a new clear, the restored `.Days30` selection and hits,
  and the dashboard blur/solid clear (exact RGB); zero idle redraws over six pumps;
  close/Ended GPU counts; reopen with fresh blur draw; `GAUGE_SURFACE_OK`.

## `odin/resident_app/surface_policy_test.odin` (headless, inline suite)

- `surface_init_rejects_invalid_appearance` — `seed_surface` whitelist.
- `surface_draw_rejects_invalid_without_mutating_state` — `draw_plan`
  rejection identity.
- `surface_h_draw_invalid_faults_without_publishing` — production `h_draw`
  on an invalid live sample: `.Paint/.Draw/.Bad_Input`, first fault
  preserved against a distinct would-be `.Capacity` fault,
  state/draws unpublished, nil-window
  `h_draw`/`h_close` refused.
- `surface_h_draw_settings_not_ready_faults` — active panel without a ready
  settings painter faults the same way.
- `surface_settings_page_exhaustion_and_recommit` — `draw_settings_page`:
  generation exhaustion → `.Capacity`; not-ready → `.Bad_Input`; closed
  settings window recommit → `.Bad_Input` without consuming a generation.

## Gates

- `scripts/migration/surface_live.py`: builds `dashboard_surface_live` in
  none and speed modes (memory tracking, `MTL_DEBUG_LAYER=1`), requires
  every `SURFACE_CHECK` in `REQUIRED`, the labels-diff evidence, both Ended
  lines, the result line, exactly one `GAUGE_SURFACE_OK`, and the runner
  summary. `REQUIRED` now includes all S2/S3 checks added in this repair.
- `scripts/migration/test_surface_live.py`: evidence-parser unit tests,
  including `test_new_gates_are_required` (each new key required; removal
  rejected).
- `odin/resident_app/check.py`: inline suites exclude
  `dashboard_surface_live_test.odin` (`SMOKE_FILES`); the live test runs
  only via `verify:dashboard-surface`.
- `odin/dashboard_surface/check.py`: S4 Lean/Quint/TLC/replay/mutation
  harness unchanged except asserts that the `tamper-stale-reopen-prior`
  variant actually carries its `Reopen` op.

## Observed locally (sandbox: no Metal device, `.raven` unwritable)

- `test_surface_live.py`: OK (4 tests). All 95 `REQUIRED` names are
  emitted by the live test source.
- Policy tests: 5/5 pass. Inline resident suite (speed): 43/43 pass.
  `dashboard_scene`: 19/19. `dashboard_surface`: 4/4 in both modes.
  `test_tlc.py`: 4/4. `test_dashboard_proofs.py`: 2/2.
- `surface_live.py`: builds and runs; all S1 checks pass (including
  the page-alpha assert) and S2 state-level checks pass, but captures
  fail without a Metal device and the resident launch fails without a
  window server in this sandbox. The previous unsandboxed run passed
  every check except the empty-focus resize check repaired above.
  Passing evidence is outstanding until the independent unsandboxed
  verifier runs it twice with Metal validation.
- `odin/dashboard_surface/check.py`, `mise run verify:resident-app`,
  `mise run test`: not run to completion here (`.raven` is a symlink
  outside the sandbox writable roots); edited Python compiles cleanly.

### macOS compositor regression

With a visible Odin dashboard at least 740 × 450 points, use
`mise run manual:dashboard-backdrop PID` after building Raven. Supply the
running Gauge process ID. This opt-in Swift test needs screen capture access
and an active desktop with Reduce Transparency off. It brings the app forward
and places a test window with red and blue halves immediately behind it.
It swaps the colors and checks two 4 × 4 point patches in the gutter
between filters and panels. They must change in opposite directions,
so a single desktop-wide tint cannot pass.
The temporary images are removed after sampling.

Both sRGB channel deltas must reach 80 of 255 at each patch. In the previous
single-patch test on the development Mac the
stock material yielded 30 and 29, and the tint-corrected material yielded
157 and 125. This tests the composited desktop, which a Metal texture
readback or an isolated window capture cannot measure. If another window
obscures the patch, rerun on an unobstructed desktop.

On 2026-12-19 the two-patch probe at 6a2ad36 passed on the unlocked
macOS desktop with Gekko 748a57f. The upper patch changed from red to
blue and the lower patch from blue to red. Both had a red-channel delta
of 157 and a blue-channel delta of 125 after normalizing the direction
of the swap. These measurements cover the dashboard gutter, not the
more opaque chart, cards or settings panel.
