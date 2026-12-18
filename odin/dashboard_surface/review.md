# Review: `odin/dashboard_surface` (Implementation & Test Stage Review — Retry 3)

## Verdict

**APPROVED** (`approved: true`)

Approval is scoped strictly to the `odin/dashboard_surface` stage against `docs/migration/README.md`, `odin/dashboard_surface/design.md`, `odin/dashboard_surface/design-review.md`, `odin/dashboard_surface/proofs/Verified.lean`, `vendor/gekko/window/backdrop/design.md`, `docs/migration/{sources.tsv,cases.tsv}`, the Rust reference tree under `.raven/usage-migration/reference-f30689398f1c.iii6t9ey/`, and the fresh `.raven/gauge-dashboard_surface-check.log` (`2026-12-18 17:44:38`, strictly newer than every modified/untracked file in the checkout; newest edited file `odin/dashboard_surface/tests.md` at `17:34:43`).

Every blocking finding from prior reviews — including **B1** in S3 (`odin/resident_app/dashboard_surface_live_test.odin`) plus **N2** and **N3** — is resolved, verified in fresh `.raven/gauge-dashboard_surface-check.log` evidence across both `none` and `speed` builds with memory tracking and Metal API Validation, and independently re-verified by read-only reviewer runs. Zero implementation files were modified during this review.

---

## Resolution of Prior Blocking Finding

### B1 (Resolved) — Live range selection & settings-return draw verification in `dashboard_surface_live` (`odin/resident_app/dashboard_surface_live_test.odin`)
1. **Real range selection change (`s3_pick_range`, `s3_mouse_range`, `s3_resize_range_kept`, `s3_settings_isolation`, `s3_settings_return_range`)**:
   - `stage 1, sub 0` and the click arm at lines 585–587 / 873–888 now pick and synthetically click `dst.Target{.Range, 2, .Cost}` (`.Days30`, distinct from the initial default `.Days7`).
   - `s3_mouse_range` (line 608) asserts `obs.state.range != c.range_before && obs.state.range == .Days30`, and subsequent checks preserve `.Days30` across resize (`s3_resize_range_kept`), settings input isolation after clicking `.Range, 0` (`s3_settings_isolation`), and return from settings (`s3_settings_return_range`).
   - `stage 1, sub 7` (line 679) iterates `0 ..< dst.days_in_range(c.range_before)` (`30` days under `.Days30`), picks and clicks a nonzero `.Day` bar (`index=3`, `pin_before=-1`, `x=185`, `y=332`), and confirms `obs.state.pin == c.day_index` (`s3_day_pin ok=true`).
2. **Fresh settings-return baseline & dashboard clear verification (`stage 3 sub 8/4 -> stage 4`)**:
   - `stage 3, sub 8` (line 774) awaits `frame_done(v)` alongside `count > c.settings_base_clears` before sending `.Escape` (`settings_focus=Interval clears=3`).
   - `stage 3, sub 4` (lines 785–787) snapshots `c.base_clears` from `test_last_clear()` and `c.base_seq = v.draw_sequence` at the settings return itself.
   - `stage 4` (lines 799–803) requires `frame_done(v) && v.draw_sequence > c.base_seq && cok4 && clears4 > c.base_clears && clear4 == want4` (dashboard blur clear `[0.965, 0.969, 0.976, 0.82]`), verified in fresh logs (`s3 settings_return clear=[0.965, 0.969, 0.976, 0.82] clears=12 base_clears=11 seq=12 base_seq=11`).
3. **Prior N2 & N3 resolved**:
   - `odin/dashboard_surface/check.py:193-196` matches TLC's `"depth of the complete state graph search is (\d+)"` and now prints `PASS quint-tlc-report generated=6921 distinct=173 depth=5`.
   - Unused helper `surface_over` was removed from `odin/resident_app/dashboard_surface_live_test.odin`.

---

## Non-Blocking Findings & Coordinator Notes

- **N1 — Out-of-scope `-vet`-hygiene edits to `quint-odin/{contract,driver,itf,replay}.odin` (coordinator coordination item)**:
  - `git status` shows 4 modified files outside the granted directories (`quint-odin/contract.odin`, `driver.odin`, `itf.odin`, `replay.odin`).
  - Root cause: unmodified `scripts/migration/surface_live.py:22` runs `odin test odin/resident_app -vet ...` (bare `-vet`), transitively vetting `quint-odin` via `odin/dashboard_scene/replay_test.odin`. All 4 diffs are strictly behavior-preserving `-vet` hygiene (unused-import keep-alives for uninstantiated generic runners and a shadowed-variable rename in `itf.odin`); `quint-odin` tests pass `26/26`. Coordinator should either accept this cleanup at integration or scope `-vet-packages` in `scripts/migration/surface_live.py` and revert `quint-odin/`.
- **N2 — Minor TLC depth note in stage docs**:
  - `odin/dashboard_surface/{implementation.md,tests.md}` cite `depth 6` from an earlier multi-threaded TLC run, whereas the fresh `.raven/dashboard-surface-check.ffc0ivq8/logs/quint-tlc.log` reported `6921 states generated, 173 distinct states found, 0 states left on queue` with `The depth of the complete state graph search is 5.` (identical complete state space; multi-threaded TLC BFS depth estimate).

---

## Reference & Inventory Reconciliation

Independently re-verified against `.raven/usage-migration/reference-f30689398f1c.iii6t9ey/`:

- **Migration inventory (`docs/migration/sources.tsv`, `docs/migration/cases.tsv`)**:
  - `sources.tsv`: `317/347` indexed paths present (`30` missing).
  - `cases.tsv`: `1804/1976` indexed case rows have present source files (`172` missing).
- **Reference sources & replacement decisions**:
  - `crates/ai-usage-app/src/ui/mod.rs:73-80` (`WindowBackgroundAppearance::Blurred`, `appears_transparent: true`), `dashboard.rs:89-97,938`, `settings.rs:557` — replaced by `dashboard_request()` via Gekko `window/backdrop` plus pure `odin/dashboard_surface` policy, `dashboard_scene.init_resident` (no root fill across all 5 modes + darkened resident palette + inner selected focus stroke), and straight-alpha clears in `dashboard_paint` / `resident_app` (`S1`–`S3`).
  - `vendor/gekko/window/backdrop/design.md` — exact 3-row named-field whitelist in `decode_surface` (`Blur`, `Reduced`, `Unsupported`), straight-alpha clear threading into `gp.Scene.clear`, empty committed settings scene, sticky solid latch, and fresh reopen (`vendor/` completely untouched).
  - `design-docs/specs/{architecture,command,design-pure-gpui-migration}.md`, `impl-plans/active/gpui-06/07`, `frontend/src/*`, `verification/*`, `.riela/workflows/ccusage-gauge-*` — treated as evidence only; idle-rendering exclusion, legibility, focus/controls, and independent verification retained in `S1`–`S4`.
- **Fixture IDs**:
  - `S1` (decisions, fallback, sticky downgrade, invalid rejection, opaque compatibility, headless host policy — verified).
  - `S2` (actual offscreen pixels at 1x/2x, before/after resize, labels-omitted diff, solid fallback, settings capture, dual-backing composition, WCAG 2.1 contrast — verified).
  - `S3` (`resident_app.dashboard_surface_live` inline main-thread live test in `none` and `speed` with memory tracking & Metal API Validation — verified).
  - `S4` (Lean 4.36.0 proofs, 32/32 direct `lean --run` differential, Quint + 10 `_run` witnesses + bounded TLC + 1000×60 ITF replay, 5+8 tamper controls, 4 pristine/killed/restored mutations — verified).
- **Remaining gaps (outside this stage's automated scope)**:
  - `30` inventory-only absent reference source paths (`172` case rows).
  - Manual on-device visual evidence outside offscreen readback: real macOS WindowServer behind-window blur over light/dark desktop windows, native titlebar interactions, display migration, sleep/wake, and live OS Reduce Transparency toggling.
  - Repository-wide `mise run test` and full `resident_app/check.py` / `dashboard_paint/check.py` suites at coordinator integration.

---

## Verification Evidence Audited

- **Fresh stock-gate log**: `.raven/gauge-dashboard_surface-check.log` (`2026-12-18 17:44:38`, strictly newer than all checkout edits; `LEAK_RE` matches `[]`, `GAUGE_SURFACE_OK` count `2` [1 per build], `Metal API Validation Enabled` count `2`, `SURFACE_CHECK ok=false` count `0`, `SURFACE_CHECK ok=true` count `204`):
  - `.raven/raven lean prove odin/dashboard_surface/proofs/Verified.lean`: `exit 0` (`384` declarations, `144` theorems, standard axioms only) — initial and final runs.
  - `odin test odin/dashboard_surface -vet -o:{none,speed}`: `exit 0` (`4/4` tests each, memory tracking enabled).
  - `.raven/raven quint check` + `quint test --backend rust --match _run$`: `exit 0` (`10/10` passing, including `closed_idle_run`).
  - `.raven/raven quint test model.qnt safe 1000 60 12345`: `exit 0` (`replay: ok checks=9`, `replay-trace: ok files=1000 checks=1284977`).
  - `python -B odin/dashboard_surface/check.py`: `exit 0` (`.raven/dashboard-surface-check.ffc0ivq8/logs/`):
    - Bounded TLC (`quint-tlc.log`): `6921 states generated, 173 distinct states found, 0 states left on queue`, depth `5`, `[ok] No violation found (4175ms)`.
    - Lean-vs-Odin differential (`lean-differential`): `32/32` exact match via `lean --run` against `Verified.lean` (`allCases`/`decide`).
    - Tampered-trace negative controls: all 5 exit `1` at the exact expected check (`known op`, `st has exactly 9 fields`, `alpha`, `prior`, `accepted`) and `synthetic-idle-good` exits `0`.
    - Mutation controls (`latch`, `alpha`, `occluding-fill`, `ignored-clear`): all 4 pristine `exit 0`, all 4 killed `exit 1` with exact targeted assertion failures verified in `mutant-*-killed.log`, and all 4 restored `exit 0`.
  - `python -B tests/ui_boundary.py`: `exit 0`.
  - `python -B scripts/migration/surface_live.py`: `exit 0` for both `none` and `speed` builds (`Metal API Validation Enabled`, `GAUGE_SURFACE_OK`, `Finished 1 test ... The test was successful.`), with verified S1 vectors, S2 pixel/contrast evidence, and S3 live behavior (range `.Days30`, resize, day pin, settings isolation/focus/return clear `clears=12 > base_clears=11`, idle freeze, close/reopen, balanced GPU completion, `severity=Clean`).
- **Independent read-only reviewer checks executed (foreground, zero implementation edits)**:
  - `git status --short vendor/ odin/dashboard_surface/proofs/ scripts/ tests/ mise.toml`: clean.
  - `deps.py odin/dashboard_surface --forbid vendor/gekko --forbid quint-odin`: `exit 0` (closure strictly `odin/dashboard_surface`).
  - `odin build odin/dashboard_surface -build-mode:obj -vet -o:none` (no `-collection:gekko`): `exit 0`.
  - `deps.py odin/resident_app --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid quint-odin`: `exit 0` (adds strictly `odin/dashboard_surface` and `vendor/gekko/window/backdrop`).
  - `tests/ui_boundary.py`, `tests/test_resident_mirror.py`, `scripts/migration/test_surface_live.py`: all `exit 0`.
  - `8/8` independent edge-case tamper probes against `.raven/dashboard-surface-check.ffc0ivq8/replay`: all matched expected exit codes (`extra_field`, `wrong_type_open`, `init_second`, `panel_dashboard_page`, `close_bad_sample`, `reopen_rejected_open_true` rejected `rc=1`; valid rejected/accepted `Reopen` accepted `rc=0`).
  - Neighbor & regression suites (with memory tracking):
    - `odin/dashboard_surface` (`-o:none`): `4/4` PASS.
    - `odin/dashboard_scene` (`-o:none`, inline): `19/19` PASS.
    - `odin/dashboard_paint` (`-o:speed`, inline): `19/19` PASS.
    - `quint-odin` (`-o:none`): `26/26` PASS.
    - `odin/resident_app` S1 policy tests (`-o:none`, inline): `2/2` PASS.
    - `odin/resident_app` all 40 discovered inline tests (`-o:none`, memory tracking, including `dashboard_surface_live`): `40/40` PASS (`GAUGE_SURFACE_OK`, zero leaks/diagnostics).
    - `resident_app.smoke_baseline` (`-o:none`): PASS (`severity=Clean`, `idle_draws=0`).
    - `resident_app.smoke_recovery` (`-o:none`): PASS (`severity=Recovered`, `idle_draws=0`).
    - `main.g2_live_close_reopen_quit` (`GAUGE_G2=baseline`, `-o:none`): PASS (`GAUGE_G2_OK opens=2 ended=2 events=33 draws_idle_delta=0 tokens=200000 severity=Clean`).
