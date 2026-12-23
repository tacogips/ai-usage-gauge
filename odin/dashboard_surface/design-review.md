APPROVED

# Independent Design Review: `odin/dashboard_surface`

## Verdict

`odin/dashboard_surface/design.md` is **APPROVED** for the design stage.

This approval is scoped strictly to the design specification and mathematical proof contracts ([Verified.lean](proofs/Verified.lean)). Production implementation (`odin/dashboard_surface`, `odin/dashboard_scene`, `odin/dashboard_paint`, `odin/resident_app`, and their tests), Quint model checking (`model.qnt`), ITF replay (`odin/dashboard_surface/replay`), targeted mutation controls (`odin/dashboard_surface/check.py`), live Metal-validated Darwin execution (`resident_app.dashboard_surface_live` via `scripts/migration/surface_live.py`), and the repository-wide test suite (`mise run test`) remain pending for subsequent stages. No prior `.raven/gauge-dashboard_surface-check.log` was present.

## Independent Verification Against Current Tree, Gekko Backdrop Contract, and Migration Inventory

1. **Package boundary and build compatibility (`odin-package-design`, `scripts/migration/verify.py`, `tests/ui_boundary.py`)**
   - Keeping `odin/dashboard_surface` as an allocation-free pure value package with zero Gekko, platform, model, or replay imports (including root tests) cleanly satisfies unmodified `scripts/migration/verify.py`, which runs `odin test odin/dashboard_surface -vet -o:{none,speed} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1` without `-collection:gekko` or `-custom-attribute`.
   - Verified `tests/ui_boundary.py`: keeping all native appearance sampling, material installation, layer flags, and compositing behind Gekko's public `gekko:window` and `gekko:scene_paint` APIs introduces zero Metal, AppKit, or platform GPU internals into `odin/`.
   - Verified current `deps.py` transitive closure of `odin/resident_app`: pinned `vendor/gekko/window/types.odin` already imports `vendor/gekko/window/backdrop`, and integrating `odin/dashboard_surface` adds only `odin/dashboard_surface` to `resident_app`'s direct imports while leaving `dashboard_scene` and `dashboard_paint` free of new dependencies.

2. **Exact correspondence with Gekko `window/backdrop` and `scene_paint` (`vendor/gekko/window/backdrop/{design.md,backdrop.odin}`, `vendor/gekko/window/{types,session,synthetic}.odin`, `vendor/gekko/scene_paint/{paint,lifecycle_test}.odin`)**
   - Verified `dashboard_request() = win.Backdrop_Request{surface = .Blurred, transparent_titlebar = true}` against `bd.resolve` and `bd.refresh`:
     - `resolve` produces exactly three reachable tuples: `{true, .Blurred, true, .None}` (`Blur`), `{true, .Opaque, false, .Reduced_Transparency}` (`Reduced`), and `{true, .Opaque, false, .Unsupported_Material}` (`Unsupported`).
     - `refresh` permits only `Blur → Blur`, `Blur → Reduced`, `Reduced → Reduced`, and `Unsupported → Unsupported` (leaving initial `Unsupported` unchanged on preference toggles and latching `Reduced` sticky until reopen).
   - The 3-row named-field whitelist decoder and transition table in `design.md` match Gekko's contract exactly, reject unverified zero tuples, `.Transparent`, wrong titlebar flags, fallback mismatches, and impossible upgrades/cause switches as contract failures before GPU submission.
   - Verified `vendor/gekko/scene_paint/lifecycle_test.odin:218-224`: an empty committed `ui.Window` (used for the dedicated resident settings scene after removing its full-viewport dark decoration at `odin/resident_app/dashboard.odin:207`) renders cleanly with `gp.Scene.clear` and `labels`.
   - Verified `vendor/gekko/window/session.odin:266,680,721`: `win.current_appearance(w)` is live from `.Delegates` publication through `h_close`, cleared before view disconnect, while `Result.appearance` preserves `last_appearance` for `Ended`.

3. **Integration, ownership, failure order, and backward compatibility (`odin/resident_app/{app,dashboard,settings,types,lifetime_test,native_smoke_test}.odin`, `odin/dashboard_scene/{build,scene,scene_test}.odin`, `odin/dashboard_paint/paint.odin`, `odin/gauge_app/app/g2_smoke_test.odin`)**
   - `ds.init_resident` isolates the transmitting resident path (skipping only the root `b_fill(&b, b.vp, C_BG)` at `build.odin:454` across all five modes and selecting the resident palette) while preserving `ds.init`, hit order, IDs, clips, `stage_and_commit` rollback, and all existing `dashboard_scene` callers and tests.
   - `dp.draw_with_clear` and `dp.capture_with_clear` thread `[4]f32` into `gp.Scene.clear` through private `submit`, keeping `dp.draw` and `dp.capture` on `CLEAR` with identical validation precedence, scratch scrubbing, sequence exhaustion checks, and post-submit publication.
   - `resident_app`: seeding `Attempt`'s surface `State` in `h_init` after `attempt_of` and `test_refuse_init_serial`, rejecting invalid appearance before accepting init, resampling and deciding in `h_draw` for `panel_active_now`, failing invalid decisions as `.Paint / .Draw / .Bad_Input` before submission, publishing `next` state only after submit succeeds, keeping `h_resize` forwarding to `ds.on_resize` without display requests, copying final live appearance in `h_close` before unbinding, and keeping `settings_painter` teardown and `release_attempt` idempotent preserve all existing lifecycle, recovery, and G2 (`main.g2_live_close_reopen_quit`) invariants without modifying settings or refresh policy.

4. **Independent contrast and legibility audit**
   - Independently computed WCAG 2.1 (`gamma = 2.4`) and conservative `gamma = 2.0` contrast ratios across black (`0`) and white (`1`) backings for dashboard (`(0.965, 0.969, 0.976)` at `alpha = 0.82` / `1.0`) and settings (`(0.07, 0.08, 0.10)` at `alpha = 0.88` / `1.0`):
     - `C_TEXT` on dashboard over black: `9.55:1` (`2.4`) / `8.29:1` (`2.0`); over white: `14.71:1` / `11.90:1` (≥ `4.5:1`).
     - Darkened resident muted text `(0.23, 0.27, 0.32)` on dashboard over black: `5.99:1` (`2.4`) / `4.90:1` (`2.0`), up from `3.58:1` / `3.00:1`; on white card: `9.76:1` / `7.37:1` (≥ `4.5:1`).
     - Darkened resident teal `(0.03, 0.43, 0.42)` on `C_PLOT`: `5.32:1` (`2.4`) / `4.33:1` (`2.0`), up from `2.87:1` / `2.51:1`; `C_INDIGO` on `C_PLOT`: `5.51:1` / `4.62:1` (≥ `3.0:1`).
     - Settings text `(0.92, 0.94, 0.97)` on settings over white: `11.43:1` (`2.4`) / `9.01:1` (`2.0`); over black: `16.34:1` / `14.62:1` (≥ `4.5:1`).
     - Confirmed why `design.md` calls out selected-button focus (`C_FOCUS` on `C_BTN_ON` is `1.88:1`, requiring the light inner stroke) and low-contrast swatches (olive `{0.55, 0.65, 0.10}` on white is `2.77:1`).

5. **Reference & migration inventory reconciliation (`docs/migration/README.md`, `sources.tsv`, `cases.tsv`)**
   - Independently re-audited `.raven/usage-migration/reference-f30689398f1c.iii6t9ey/`:
     - `sources.tsv`: `317` of `347` indexed paths present.
     - `cases.tsv`: `1804` of `1976` indexed case rows have present source files.
   - Verified every cited source path and line range in `design.md`:
     - `S52–58` / `C4`: `crates/ai-usage-app/src/ui/{mod.rs:73–80, dashboard.rs:89–97, settings.rs:557}` (`WindowBackgroundAppearance::Blurred`, `appears_transparent: true`, tinted root) — replaced by `S1`–`S3` over Gekko `window/backdrop` + resident `dashboard_scene`/`dashboard_paint`.
     - `S176,178,184` / `C250–253,264–267,282–283,383,385–387`: `design-docs/specs/{architecture,command,design-pure-gpui-migration}.md` — idle rendering exclusion and legibility preserved in `S2`–`S3`; separate process and Bento grid layouts retired/deferred.
     - `S270–272` / `C963–980,984–993,998–999`: `impl-plans/active/gpui-{06-gpui-bento-ui,07-app-wiring-and-full-gate}.md` and `gpui-migration-20261211-dispatch.json` — replaced by `S1`–`S4`.
     - `S201,203–204,233,310` / `C495–507,555–559,1621–1631`: `frontend/src/{App.tsx,DashboardComponents.tsx,DashboardLayout.tsx,styles.css}` and `impl-plans/completed/dashboard-03-dark-flat-theme.md` — CSS tokens replaced by `S2` contrast and `S3` focus/control checks; `C523` verified unrelated (directory editor focus).
     - `S344–348`: `verification/{AppInvariants,Smoke}.lean` and `aeneas/` — replaced by `S4` (`Verified.lean`, `model.qnt`, replay, mutation controls).
     - `S2–30`: historical `.riela/workflows/ccusage-gauge-*` — treated as evidence only; independent verification and recovery discipline retained in `S1`–`S4`.
   - Fixture IDs `S1`–`S4` cover all prompt requirements cleanly (`S1` deterministic decisions/fallback/recovery, `S2` real offscreen pixels + dual-backing composition + contrast, `S3` live Metal-validated `resident_app.dashboard_surface_live` printing `GAUGE_SURFACE_OK`, `S4` Lean/Quint/TLC/replay/mutation controls).
   - **Remaining gaps** (correctly scoped as pending for implementation/verification or manual/later-gate evidence):
     - Implementation of `odin/dashboard_surface` and integration in `dashboard_scene`, `dashboard_paint`, `resident_app`, Quint/TLC/ITF replay, `check.py` mutations, `surface_live.py`, and `mise run test`.
     - Inventory-only absent reference paths (`30` source paths / `172` case rows, primarily `frontend/tests` and legacy top-level `src/`).
     - Manual on-device visual evidence outside offscreen readback: real WindowServer desktop blur over light/dark desktop windows, native titlebar interactions, physical display migration, sleep/wake, and live macOS Reduce Transparency toggling.
     - Later migration gates: system light/dark theme adaptation, Bento grid/sidebar/pane layouts, persistent preferences/cache, vendor limits, SSH remotes, and packaging/sandbox distribution.

## Non-Blocking Implementation Notes

The following details do not block design approval and should be enforced directly during implementation:

1. **Exact dependency-check updates in `odin/resident_app/check.py`**:
   - Add `"odin/dashboard_surface"` to `APP_DIRS`, `"vendor/gekko/window/backdrop"` to `TRANSITIVE_DIRS` (already pulled in by pinned `vendor/gekko/window/types.odin`), and `"dashboard_surface"` to `make_ctl_tree`'s `sib` tuple (so `privacy_controls`'s `probe-absence-pristine` compiles cleanly). Limit edits strictly to these exact package paths.
   - Gate any test-only submit observation seam in `odin/resident_app` under `when ODIN_TEST` and `@(private = "package")` so `PUBLIC_PROBE`, `PRIVATE_SYMBOLS`, and `probe-absence` remain green.
2. **Resident palette contrast for olive swatch, selected focus ring, and plot hover ring**:
   - In `dashboard_scene/build.odin`'s resident palette, darken the olive swatch (`{0.55, 0.65, 0.10}` is `2.77:1` on `C_CARD`, below `3:1`, e.g. to `{0.38, 0.47, 0.06}` ≈ `5.2:1`), use a light inner focus stroke on dark selected buttons (`C_FOCUS` on `C_BTN_ON` is `1.88:1`, whereas `C_WHITE` is `9.66:1`), and darken the resident plot hover ring (`C_HOVER` `{0.96, 0.62, 0.04}` on `C_PLOT` is `1.87:1`, e.g. to `{0.74, 0.40, 0.00}` ≈ `4.23:1`) if hover rings are checked at ≥ `3:1`.
3. **WCAG linearization exponent in S2 (`design.md:173`)**:
   - `design.md` line 173 writes `((c+0.055)/1.055)^2` instead of the standard WCAG 2.1 exponent `2.4`. Note that `^2.0` is strictly more conservative (yields lower contrast ratios) than `^2.4` across all checked pairs, and all resident palette colors pass under both. Use standard WCAG 2.1 `^2.4` (`math.pow`) in S2/S3 contrast checks (and optionally verify against `^2.0` as a stricter margin).
4. **Defensive enum/sentinel guards in `odin/dashboard_surface`**:
   - In `decide`, validate `page == .Dashboard || page == .Settings` alongside `previous.last` and `sample` so out-of-range `u8` enum values reject cleanly with `ok = false`, unchanged `previous`, and `alpha_pct = 0`.
   - In `straight(plan)`, guard `!plan.ok` (or invalid `page`/out-of-range `alpha_pct`) to return `[4]f32{}` rather than an arbitrary color.
5. **`dashboard_surface_live` execution under both `surface_live.py` and `resident_app/check.py`**:
   - `resident_app/check.py`'s `discover_tests` skips only `SMOKE_FILES = {"native_smoke_test.odin"}`. Keep `dashboard_surface_live` unconditional (no env-var gate), ensure its diagnostic log lines avoid `LEAK_RE` tokens (`leak`, `bad free`, `double free`, `panic`, `assertion failed`, etc.), and print `GAUGE_SURFACE_OK` once on its own line only after all assertions, cleanup, and timeout checks pass so it succeeds in both `scripts/migration/surface_live.py` (with `MTL_DEBUG_LAYER=1`) and `resident_app/check.py` (if discovered in `test-app-{debug,speed}`).

## Formal Proofs Authored

Independent mathematical contracts and proofs are checked in at [Verified.lean](proofs/Verified.lean) using Lean 4 stdlib only, with zero `sorry`, zero postulates, and zero custom axioms:

- **Surface decision policy (`decide_ok_iff`, `decide_reject_identity`, `decide_invalid_always_rejects`, `decide_accept_records_sample`, `decide_accept_alpha_exact`, `decide_alpha_bounds`, `decide_transmitting_iff`, `decide_blur_alphas`, `decide_solid_alpha_100`, `decide_page_independence`, `decide_idempotent`, `decide_first_sample_accepts_noninvalid`, `decide_blur_allows_downgrade`, `decide_blur_rejects_unsupported`, `decide_no_upgrade_or_cause_change_from_solid`)**: Proves exact acceptance iff the transition table permits it, rejection identity with zero alpha sentinel, exact alpha values (`82`/`88` for transmitting dashboard/settings, `100` for solid rows) and `[82, 100]` accepted bounds, page independence of acceptance and next state, idempotence of repetition, and rejection of `.Invalid` and impossible upgrades or cause changes.
- **Arbitrary-history induction, sticky solid latch, and fresh open reset (`sticky_solid_step`, `sticky_solid_history`, `sticky_solid_accepted_history`, `downgrade_latches_forever`, `decide_rank_monotone`, `history_rank_monotone`, `history_page_independence`, `fresh_open_resets_any_state`, `reopen_after_latched_solid_allows_blur`)**: Proves by induction over arbitrary finite histories that solid states stay latched on their cause with `alphaPct = 100` on every accepted step, state rank is monotone, page choices never alter state trajectories, and fresh reopen (`initState`) restores `.Blur` reachability after any latched history.
- **Gekko `Appearance` decoder & `backdrop.{resolve, refresh}` soundness (`decodeResident_spec`, `decodeResident_invalid_unverified`, `decodeResident_rejects_transparent`, `gekko_resolve_always_accepted_initial`, `gekko_refresh_single_accepted`, `gekko_stream_always_accepted_from`, `gekko_attempt_always_accepted`)**: Proves the 3-row named-field whitelist rejects unverified/transparent/mismatched tuples and that every Gekko `resolve` + arbitrary finite `refresh`/page stream for `{.Blurred, true}` is accepted at every step by `decide`.
- **Ideal integer source-over composition algebra (`compose_bounds`, `compose_opaque_value`, `compose_opaque_independent`, `compose_transparent_value`, `compose_monotone_backing`, `compose_endpoint_difference`, `compose_endpoint_strict_separation`, `compose_black_white_gap`, `byteComposeFloor_opaque_independent`, `byteComposeFloor_black_white_diff`, `byteComposeFloor_endpoint_strict_separation`, `byteComposeFloor_bound`, `transmitting_plan_separates_endpoints`, `solid_plan_backing_independent`)**: Proves over arbitrary positive denominators `d` and 8-bit premultiplied floor composition (`C ≤ A ≤ 255`) that opaque alpha (`a = d` / `A = 255` / solid plans) is completely backing-independent while transmitting alpha (`a < d` / `A < 255` / blur plans) strictly separates distinct backings (`bgLo < bgHi`), with exact gap `(d - a) * (bgHi - bgLo)` / `255 - A` and zero byte overflow.
- **Exhaustive differential universe (`allCases_length`, `allCases_complete`)**: Certifies the complete `4 × 4 × 2 = 32` `(State, Sample, Page)` domain for exhaustive Lean-vs-Odin differential verification.

*Proof scope*: These theorems certify the pure surface decision policy, Gekko backdrop resolution/refresh correspondence, and ideal integer source-over arithmetic in Lean 4; they do not certify floating-point `[4]f32` conversion, GPU/Metal premultiplication, native AppKit sampling, offscreen pixel readback, or Odin lifetimes.

## Verification Evidence

- **Lean proof & axiom audit**:
  - Command: `mise exec -- .raven/raven lean prove odin/dashboard_surface/proofs/Verified.lean`
  - Exit status: `0`
  - Complete log: `.raven/dashboard-surface-design-review.JmTK4Tvd/lean-prove.log`
  - Result: `axiom audit ok: odin/dashboard_surface/proofs/Verified.lean (384 declarations, 144 theorems, only propext/Classical.choice/Quot.sound)` (zero `sorry`, postulates, custom axioms, or warnings).
- **Independent inventory, contrast, Lean hygiene, and `resident_app` dependency closure audit**:
  - Exit status: `0`
  - Complete log: `.raven/dashboard-surface-design-review.JmTK4Tvd/review-check.log`
  - Result: Verified `317/347` sources and `1804/1976` cases in `.raven/usage-migration/reference-f30689398f1c.iii6t9ey/`, WCAG contrast margins (`text_black=9.55`, `muted_black=5.99`, `teal_plot=5.32`, `settings_white=11.43`), clean Lean hygiene, and current `resident_app` `deps.py` closure including `vendor/gekko/window/backdrop`.
