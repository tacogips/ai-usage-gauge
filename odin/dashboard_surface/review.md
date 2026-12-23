# Review: `odin/dashboard_surface` (Resident Dashboard Surface Integration)

## Verdict

**APPROVED** (`approved: true`)

Approval is scoped to this stage (`odin/dashboard_surface` and its integration into `odin/dashboard_scene`, `odin/dashboard_paint`, `odin/resident_app`, and `scripts/migration/surface_live.py`). The blocking `s3_resize_focus_kept` empty-focus regression and all non-blocking code items from the prior review are resolved. The fresh verifier log (`.raven/gauge-dashboard_surface-check.log`, timestamp `2026-12-18 18:13:14`, strictly newer than every edited file) and independent reviewer checks confirm full compliance with `odin/dashboard_surface/design.md` across S1–S4 with zero regressions, zero vendor edits, zero `gauge_app` (G2) edits, and zero memory or Metal diagnostics.

---

## Disposition of Prior Review Findings

| Prior Finding | Status | Verified Evidence |
| --- | --- | --- |
| Prior Blocking 1 (`s3_resize_focus_kept` compared `dst.Focus{} == dst.Focus{}` after `h_focus(false/true)`) | **Resolved** | `odin/resident_app/dashboard_surface_live_test.odin:859-893`: after `s3_focus_active`, `sub 10` sends Tab (`s3_resize_refocus_send`), `sub 11` waits for a newer settled draw and asserts `obs.state.focus.kind != .None && obs.state.focus != dst.Focus{}` (`s3_resize_focus_established`), snapshots `c.focus_before = obs.state.focus`, and only then requests `win.resize_content_by(w, 80, 60)`. `sub 6` asserts `c.focus_before.kind != .None && obs.state.focus == c.focus_before` (`s3_resize_focus_kept`). All three checks are in `REQUIRED` (`scripts/migration/surface_live.py:33`) and `NEW_GATES` (`scripts/migration/test_surface_live.py:31-32`). Fresh log confirms attempt 1 GPU count rose to `15/15` settled frames with all checks `ok=true` in both `none` and `speed` builds. |
| Earlier Blocking 1 (S3 range never transitioned from `.Days7`) | **Resolved** | `dashboard_surface_live_test.odin:760,791-796,888,984,1034,1116-1131`: verifies `s3_range_default` (`.Days7`), arms synthetic click on `.Range 2` (`.Days30`), gates `s3_mouse_range` on `c.range_clicked`, verifies `.Days30` across resize, settings isolation, and settings return, and scans day bars over `0 ..< dst.days_in_range(obs.state.range)`. |
| Earlier Blocking 2 (S3 settings return stale `base_seq` & missing draw/clear checks) | **Resolved** | `dashboard_surface_live_test.odin:986-1048`: `sub 2` snapshots `base_seq` when sending settings Tab; `sub 3` requires `c.panel_tab && frame_done(v) && v.draw_sequence > c.base_seq` before snapshotting `settings_base_clears`; `sub 8` requires `frame_done(v)` (`clears=3`); `sub 4` snapshots fresh `base_seq` and `base_clears` on panel drop; Stage 4 requires newer settled draw (`s3_settings_return_redraw`), `.Days30` (`s3_settings_return_range`), and exact dashboard clear (`s3_settings_return_clear`, exact blur or exact solid RGB). |
| Earlier Blocking 3 (S2 alpha on 2x/resized, vacuous swatch check, state rings, settings fallback/2x) | **Resolved** | `dashboard_surface_live_test.odin:476-690`: `surface_alpha_ok` (±1 of `round(255 * alpha)`) checked on 1x, 2x, resized, and settings 2x; resized composites verified over both black and white; swatches counted strictly at/below layout-derived `lay_w.break_top` (`676`) in a `960×900` `.Days30` capture (`teal=2424`, `indigo=2752`, `providers=2`); focused+selected outer ring (`448` vs `0`), light inner white stroke (`59490 -> 59074` via `ds.on_active`), plot hover ring (`RESIDENT_HOVER`, `n=1056`, contrast `3.62`), and pin ring (`C_PIN`, `n=552`, contrast `15.59`) verified on one bound `800×600` scene; settings solid fallback (`alpha=255`, backing-independent) and 2x (`1920×1440`) captures verified. |
| Earlier Blocking 4 (S1 unsupported/page vectors, headless `h_draw`/`draw_settings_page`, `SMOKE_FILES`) | **Resolved** | `surface_s1` (`L145-168`) exercises `s1_unsupported_first/sticky`, `s1_reduced_page_sticky`, `s1_unsupported_upgrade_rejected`, and `s1_blur_page_sticky` (including exact 82/88 alpha); `surface_policy_test.odin:66-154` tests production `h_draw` (invalid sample → `.Paint/.Draw/.Bad_Input`, first-fault preservation against a distinct `.Capacity` settings exhaustion condition, nil-window `h_draw`/`h_close` refusal), settings not-ready fault, and `draw_settings_page` generation exhaustion (`max(u64)` → `.Capacity`) and closed-window recommit failure without consuming generation; `odin/resident_app/check.py:64` adds `dashboard_surface_live_test.odin` to `SMOKE_FILES`. |
| Prior Non-Blocking Code Notes (`s1_blur_page_sticky` alpha, `sub 3` sync, fallback RGB, distinct second fault, `tamper-stale-reopen-prior` assert) | **Resolved** | All five code sharpenings are implemented and verified (`dashboard_surface_live_test.odin:167,963-964,987-991,1045-1046`; `surface_policy_test.odin:84-102`; `odin/dashboard_surface/check.py:365-370`). |

---

## Independent Architecture, Policy & Model Audit

- **Pure policy package (`odin/dashboard_surface/surface.odin`)**: Allocation-free, zero Gekko/platform/model/replay imports, compiles cleanly with `-vet` without `-collection:gekko`, exact `deps.py` closure `odin/dashboard_surface`. Guards invalid enum values and rejected plans with zero alpha sentinel and unchanged state.
- **Scene & painter wiring (`odin/dashboard_scene/{scene,build,resident_test}.odin`, `odin/dashboard_paint/{paint,clear_test}.odin`)**: `init_resident` sets an immutable `resident` flag skipping root `C_BG` across all five modes (`Loading`, `Error`, `Undersized`, `Empty`, `Normal`) while leaving ordinary `init` unchanged. Resident palette meets WCAG 2.1 contrast (`text=9.55`, `muted=5.99`, `btn_text=12.29`, `sel_text=9.66`, `teal_plot=5.31`, `indigo_plot=5.53`, `swatch_min=3.87`, `focus_inner=9.66`, `focus_outer=4.09`, `hover=3.62`, `pin=15.59`, `settings=11.38`). `dp.draw_with_clear` / `dp.capture_with_clear` / `dp.capture_with_clear_no_labels` thread `clear` cleanly without disturbing `dp.draw` / `dp.capture`, validation order, or scratch scrubbing.
- **Resident host (`odin/resident_app/{app,dashboard,settings}.odin`)**: Uses `dashboard_request()` (`.Blurred`, `transparent_titlebar = true`) in `Open`, named-field 3-row whitelist `decode_surface`, `seed_surface` in `h_init`, live resampling + `draw_plan` in `h_draw` with `.Paint/.Draw/.Bad_Input` before submission, post-submit state publication, empty committed `settings_win` over straight-alpha settings clear, defensive `w == nil` guards in `h_draw` and `h_close`, final appearance snapshot in `h_close`, idempotent teardown, and fresh reopen state. Settings and refresh policies and `odin/gauge_app` (G2) are untouched.
- **Formal model, proof, replay & mutation controls (`proofs/Verified.lean`, `model.qnt`, `replay/main.odin`, `check.py`, `test_tlc.py`)**: Lean `Verified.lean` proves acceptance iff transition table, rejection identity, exact alphas/bounds, sticky solid induction, page independence, reopen reset, Gekko `resolve`/`refresh` soundness, and ideal integer source-over endpoint separation/opaque independence (`384` decls, `144` theorems, standard axioms only), differentially verified against Odin and Python oracle across all 32 combinations via `lean --run`. Quint model enforces closed-before-reopen and idle exclusion (`10/10` `_run` tests, bounded TLC `6385` generated / `177` distinct / depth `5`, initial-state counterexample `exit 1`, `1000 × 60` trace replay with `1,469,196` checks, 7 tampered-trace negative controls, and 4 isolated-copy mutations `latch`, `alpha`, `occluding-fill`, `ignored-clear` pristine/killed/restored with unchanged tree hashes).

---

## Reference & Inventory Reconciliation

Reconciled against `.raven/reference-f30689398f1c.ieltu9mi/` (`docs/migration/sources.tsv`: `317/347` present; `docs/migration/cases.tsv`: `1804/1976` present) and `docs/migration/README.md`:

| Reference paths (`sources.tsv` / `cases.tsv`) | Replacement decision | Fixture IDs |
| --- | --- | --- |
| `crates/ai-usage-app/src/ui/mod.rs:73-80`, `dashboard.rs`, `settings.rs` (`S52-58`, `C4`) | Replaced GPUI launch/theme plumbing with Gekko `window/backdrop` request (`Blurred`, `transparent_titlebar = true`), pure `dashboard_surface.decide` policy, and straight-alpha clears (`82%` dashboard, `88%` settings, `100%` solid fallbacks). | S1, S2, S3 |
| `design-docs/specs/{architecture,command,design-pure-gpui-migration}.md`, `impl-plans/active/gpui-{06-gpui-bento-ui,07-app-wiring-and-full-gate}.md`, `gpui-migration-20261211-dispatch.json` (`S176,178,184,270-272`, `C250-253,264-267,968-970,976`) | Retained zero idle rendering and readable content over material; retired separate process, GPUI Bento layout, and Rust dispatch checks. | S2, S3 |
| `frontend/src/{App.tsx,DashboardComponents.tsx,DashboardLayout.tsx,styles.css}`, `impl-plans/completed/dashboard-03-dark-flat-theme.md` (`S201,203-204,233,310`) | Replaced CSS palette tokens with WCAG 2.1 contrast-checked resident palette (`RESIDENT_MUTED`, `RESIDENT_TEAL`, `RESIDENT_HOVER`, `RESIDENT_SWATCHES`, light inner focus stroke) and live pointer/keyboard/focus checks. | S2, S3 |
| `verification/{AppInvariants.lean,Smoke.lean,aeneas/*}`, `.riela/workflows/ccusage-gauge-*` (`S2-30,344-348`) | Historical evidence only; replaced by S4 Lean/Quint/TLC/replay/mutation harness. | S4 |

### Remaining Gaps / Manual Evidence (Non-Blocking for This Stage)

- **Manual on-device evidence (per `docs/migration/README.md` & `design.md`)**: Offscreen BGRA readback plus dual-backing composition proves premultiplied alpha transmission and contrast mathematically, but cannot measure live macOS WindowServer blur intensity; physical composition over real light/dark desktop windows, native titlebar drag/button interactions, display migration, sleep/wake, and live macOS Reduce Transparency toggling remain manual on-device verification.
- **Later migration stages**: System light/dark theme adaptation, full grid/sidebar/pane view parity, persistent storage, provider limits, remote SSH sources, and packaging/sandbox distribution remain in their respective downstream stages.
- **Doc note**: `odin/dashboard_surface/implementation.md` and `tests.md` accurately report the implementer's sandbox observations prior to the unsandboxed verifier run; the authoritative fresh unsandboxed pass is recorded in `.raven/gauge-dashboard_surface-check.log` below.

---

## Verification Evidence Audited

### 1. Fresh Independent Verifier Log (`.raven/gauge-dashboard_surface-check.log`, `2026-12-18 18:13:14`)

All stages exited `0` (run directories `.raven/dashboard-surface-check.g8rmu7eu/` and `.raven/dashboard_surface.3sa2mh46/`):
- `.raven/raven lean prove odin/dashboard_surface/proofs/Verified.lean`: `exit 0` (`384` declarations, `144` theorems, only `propext`/`Classical.choice`/`Quot.sound`).
- `odin test odin/dashboard_surface -vet -o:{none,speed}` (no `-collection:gekko`, bad-memory fail on): `4/4` passing in both modes, `exit 0`.
- Quint check, `10/10` `_run` tests (Rust backend), Raven `1000 × 60` trace replay (`seed 12345`, `1,469,196` checks): `exit 0`.
- `python -B odin/dashboard_surface/check.py`: `PASS` (`exit 0`; bounded TLC `6385` generated / `177` distinct / depth `5`, `quint-tlc-initial` `exit 1`; `32`-row Odin/Lean/Oracle differential match via `lean --run`; all 7 tampered-trace controls `exit 1` with exact failure witnesses; all 4 isolated-copy mutations pristine/killed/restored pass).
- `python -B tests/ui_boundary.py`, `python -B odin/dashboard_surface/test_tlc.py` (`4/4`), `python -B scripts/migration/test_surface_live.py` (`4/4`): `exit 0`.
- `python -B scripts/migration/surface_live.py`: both `none` and `speed` builds passed with memory tracking and `MTL_DEBUG_LAYER=1` (`95/95` `REQUIRED` checks matched, `133` unique `SURFACE_CHECK` keys all `ok=true`, `labels_diff=11626 text_with=488 text_without=0`, attempt 1 `15/15` & attempt 2 `2/2` (`none`) / `1/1` (`speed`) settled GPU frames with `failed=0` and `close_match=true`, `severity=Clean`, single `GAUGE_SURFACE_OK`, `exit 0`).

### 2. Independent Read-Only Reviewer Checks Executed

- `git diff --stat vendor/ odin/gauge_app/`: empty (zero vendor or G2 edits); `grep` for absolute checkout paths across `design.md`, `implementation.md`, `tests.md`: zero matches.
- `odin check odin/dashboard_surface -no-entry-point -vet` (without `-collection:gekko`) and `deps.py odin/dashboard_surface --forbid vendor/gekko --forbid vendor/raven/quint-odin`: `exit 0`, exact closure `odin/dashboard_surface`.
- `deps.py odin/resident_app --collection gekko=vendor/gekko ... --forbid quint-odin --forbid vendor/raven/quint-odin`: `exit 0`, exact expected closure.
- `scripts/migration/surface_live.py` `accepted()` re-parsed against both runs in `.raven/gauge-dashboard_surface-check.log`: `run 1: accepted=True 95/95`, `run 2: accepted=True 95/95`.
- `scripts/migration/test_surface_live.py` (`4/4`), `odin/dashboard_surface/test_tlc.py` (`4/4`), `tests/ui_boundary.py`, `tests/test_resident_mirror.py` (`2/2`), `tests/test_dashboard_proofs.py` (`2/2`): all `exit 0`.
- `odin/resident_app` non-smoke inline suite (43 tests discovered via `SMOKE_FILES`, `-debug`, `-vet`, memory tracking + fail-on-bad-memory): `43/43` passed, `exit 0`.
- `odin/resident_app/policy` (`21/21`), `odin/resident_app/api_test` (`3/3`), `odin check odin/resident_app/consumer -vet`, `odin check odin/gauge_app -no-entry-point -vet`: all `exit 0`.
- `odin/dashboard_scene` (`19/19`, `-o:none`, `-vet`, fail-on-bad-memory): `exit 0`.
- `odin/dashboard_paint` (`19/19`, `-o:speed`, `-vet`, fail-on-bad-memory): `exit 0`.
