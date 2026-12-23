APPROVED

# Independent Design Review: `odin/gauge_app`

## Verdict

`odin/gauge_app/design.md` is **APPROVED** for the design stage.

This approval is scoped strictly to the stage 3 (`resident`) design specification and mathematical proof contracts ([Verified.lean](proofs/Verified.lean)). Production implementation (`odin/gauge_app`, `odin/gauge_app/app`, and minimal `odin/resident_app` integration extensions), Quint model checking and ITF replay, native Darwin Gekko execution (`G1`–`G6`), targeted mutation controls, and the repository-wide test suite (`mise run test`) remain pending for subsequent stages. No prior `.raven/gauge-gauge_app-check.log` was present.

## Independent Verification Against Reference, Sibling Packages, and Migration Inventory

1. **Package boundary and build compatibility (`odin-package-design`, `scripts/migration/verify.py`, `tests/ui_boundary.py`)**
   - Keeping `odin/gauge_app` headless (importing only `usage_sources`, `usage_snapshot`, and `usage_snapshot/windows`) cleanly satisfies unmodified `scripts/migration/verify.py`, which invokes bare `odin test odin/gauge_app -vet` without `-collection:gekko` or `-custom-attribute:raven_checked,raven_wrap`.
   - Separating `odin/gauge_app/app` as the Darwin executable entry (`-collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -out:.raven/gauge`) keeps all Gekko and `resident_app` dependencies outside the headless core and strictly respects `tests/ui_boundary.py` (no Metal, AppKit, or platform GPU internals).
   - Verified against `odin/resident_app/check.py`: `vendor/gekko/scene_paint` (`APP_DIRS`) and `vendor/gekko/ui` (`TRANSITIVE_DIRS`) are already in `resident_app`'s verified dependency closure, so adding an optional bounded settings panel (`Input`) and key mailbox (`View`) using `gekko:ui` + `gekko:scene_paint` preserves `resident_app`'s closure, zero-valued caller compatibility (`resident_app/consumer`), and `PRIVATE_SYMBOLS` visibility checks.
   - Explicit CLI path admission (`--state-dir`, repeatable `--claude`, `--codex`, `--agy CONVERSATION FILE`, `--budget`, `--refresh`), strict byte/count bounds, nonblocking exclusive `flock(LOCK_EX)` on owner-only single-link `O_NOFOLLOW` `gauge.lock`, and exit codes (`0`/`1`/`2`/`3`) cleanly replace Rust's ambient home discovery, child control protocol, and HTTP descriptor (`crates/ai-usage-app/src/{main,runtime,state_lock,child_manager,control_protocol,control_server}.rs`).

2. **Settings, tray projection, and resident settings page (`odin/tray_model`, `odin/resident_app`, `odin/dashboard_scene`)**
   - Verified against `odin/tray_model/types.odin`, `odin/tray_model/model.odin`, `crates/ai-usage-app/src/{settings_model,launch_at_login,tray_menu}.rs`, and `design-docs/user-qa/2026-10-31-ratio-text-decisions.md`.
   - Checked decimal budget parsing (`0.01..=999999.99`, ≤2 fractional digits, no exponent/rounding), daily/weekly UTC cycle, 1–3600s refresh interval, independent pie/ratio masks (empty pie normalized to `BUDGET_BIT`, empty ratio preserved, legacy bits `1<<3 | 1<<6` stripped), and atomic `SetBudgetDisplay` updates match `tray_model` semantics with zero synthesized vendor readings.
   - Injected `SetLaunchAtLogin` status/set adapter (`Off`, `On`, `RequiresApproval`, `Unavailable`) with read-back before reporting success matches `launch_at_login.rs` while keeping unbundled CLI runs honest and OS login items untouched.
   - Reusing the single `resident_app` window for the settings page with a separate attempt-owned `gp.Painter` and generation (≤32 labels × 160 B) avoids a second status item, avoids nested event loops, and never disturbs `dashboard_paint`'s monotonic generation stream.

3. **Coordinator state machine, concurrency, and double-bank ownership**
   - Verified against `odin/resident_app/{app,dashboard,tray,admit}.odin`, `odin/resident_app/policy/transition.odin`, `odin/resident_app/ownership.md`, and `verification/AppInvariants.lean`.
   - Single worker thread with one request slot + one completion slot, release/acquire ownership transfer, wake primitive, and non-blocking main-thread hooks prevent deadlocks and unbounded queueing.
   - Lifecycle fencing (`Quit` absorbing over dispatch/publication/offers, `Cancel` clearing preexisting trailing pending work while allowing subsequent `Refresh` requeue, query-changing `Edit` incrementing `settings_epoch` and signaling stop, stale/duplicate completions inert, stale errors unable to overwrite status, checked `u64` exhaustion) is complete and internally consistent.
   - Two stable presentation banks (`accepted` and `offered`), single-flight offer tracking against `View.accepted_revision`, one bounded error-replacement retry on admission rejection before terminal stop, and pinning both banks until `run` returns match `resident_app`'s borrowed-snapshot lifetime rule (`ownership.md`).

4. **Scanner → snapshot → projection pipeline and failure precedence**
   - Verified against `odin/usage_sources/scanner.odin`, `odin/usage_snapshot/{types,owner,build,pricing}.odin`, `odin/dashboard_scene/{scene,source}.odin`, and `odin/usage_snapshot/review.md`.
   - Keeping `binding_epoch` distinct from `settings_epoch` and reinitializing `S.Scanner` + `snapshot.Owner` on binding changes prevents mark accumulation while allowing unchanged-selection refreshes to reuse scanner state incrementally.
   - 37-day UTC calendar (`[today - 29, today + 8)`) with one contiguous zero-offset segment satisfies both `dashboard_scene`'s exact 30-day table (`REQUIRED_DAYS = 30`) and `W.aggregation_interval`'s UTC weekly boundary checks (`[weekStart, weekStart + 7)`).
   - Folding `View.daily` by `(UTC day, agent)` into at most `30 × 3 = 90` `SessionRecord`s eliminates truncation against `resident_app.MAX_SESSIONS = 256` regardless of model count, while verifying sums against `View.selected.totals` and daily-mode `View.active.totals`.
   - Field-by-field scalar conversion between `usage_snapshot/windows` and `usage_windows` respects the grant boundary (leaving `usage_snapshot/review.md` `N1` de-vendoring outside this stage) and avoids `N5`/`N6` via one `Fresh` local binding and summary-level quality checks.
   - Rejecting partial/unavailable/unpriced/inconsistent results as exact display with a single-line sanitized reason ≤160 bytes (`ds.MAX_REASON_BYTES`), absent tray sample, matching tray error, and preserved private diagnostic totals prevents silent zero-spend display and never leaks paths or raw inputs.
   - Verified `G2` arithmetic against `odin/usage_snapshot/pricing.odin:20`: `claude-opus-4` input rate is `15,000,000` picodollars/token (`$15 / 1M`), so `100,000` input tokens cost exactly `$1.50` (`15%` of `$10` daily cap) and `200,000` input tokens cost exactly `$3.00` (`30%`).

5. **Reference & migration inventory reconciliation (`docs/migration/sources.tsv`, `docs/migration/cases.tsv`)**
   - Independently re-audited against `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`:
     - `sources.tsv`: **165** `resident`-tagged paths total (**157** present in the reference archive; **8** absent: `src/{lib,main}.rs` and `frontend/tests/{api,appMarkupGuards,flatThemeStyles,machineAdminPanel,machineForm,rangeControls}.test.ts`).
     - `cases.tsv`: **159** `resident`-tagged rows total (**152** present; **7** absent across `frontend/tests/{machineAdminPanel,rangeControls}.test.ts`, all deferred to `remote`/`views`).
   - Replacement decisions are explicit, justified, and aligned with `docs/migration/README.md` Gate 3:
     - Explicit CLI file arguments + `gauge.lock` replacing ambient discovery, HTTP control server/descriptors, and child process management (`G1`/`G3`/`G4`).
     - Existing `tray_model` + `tray_host` + `resident_app` + Gekko `scene_paint`/`ui` replacing Rust Tauri/GPUI/React frontends and browser dashboard (`G2`/`G3`/`G5`).
     - Single resident pump + bounded single-slot worker replacing `frontend/src/dashboardAutoRefresh.ts` and multi-fetch client loops (`G2`/`G4`/`G5`).
     - Package Lean proofs (`Verified.lean`) + Quint/TLC + real-`step` ITF replay replacing Rust Aeneas smoke (`G6`).
   - Fixture IDs `G1`–`G6` are well-defined, distinct, and cover every stage requirement.
   - **Remaining gaps** (correctly scoped as pending for implementation/verification or later migration gates):
     - Stage implementation, Quint model/TLC/ITF replay, native Darwin Gekko execution (`G1`–`G6`), mutation controls, and `mise run test`.
     - Absent bodies for the 8 inventory-only reference paths (7 cases, deferred to `remote`/`views`).
     - Later-gate features explicitly out of scope here: persistent preferences/derived cache (`storage`), bundled `SMAppService` login registration and sandbox/distribution packaging (`ship`/`foundation`), live vendor rate-limit gauges/logins (`limits`), SSH remote registry (`remote`), advanced dashboard charts/filters/browser mode (`query`/`views`), and `usage_snapshot/windows` de-vendoring (`N1`).

## Non-Blocking Implementation Notes

The following details do not block design approval and should be enforced directly during implementation:

1. **Settings-page `gp.Painter` teardown order (`odin/resident_app/dashboard.odin`)**: `gp.Host`'s `host_close` runs `h_close` after GPU drain and before `win.Window` releases its `metal.Renderer`, then calls `gp.destroy(h.painter)`. Destroy the separate attempt-owned `settings_painter` inside `h_close` (so its Metal pipeline, sprites, and device/queue retains release while the renderer is still alive) AND call `gp.destroy` idempotently in `release_attempt` (covering unissued or init-rejected rollbacks).
2. **Keep `h_resize` forwarding to `a.sc` while the settings page is active**: While the settings page suppresses dashboard pointer/scroll/key inputs, `h_resize` must continue calling `ds.on_resize(&a.sc, ...)` alongside updating the settings page viewport. Otherwise returning via `Back` after a window resize will fail `metrics_match` in `dp.draw`.
3. **AppKit-free settings key decoding (`tests/ui_boundary.py`)**: `win.Key` delivers `key_code: u16`, `modifiers: win.Modifiers`, and `kind == .Down`. Decode Tab/Shift-Tab, digits (`0`–`9` + keypad), decimal point (`.` + keypad `.`), Backspace, Space, Return/Enter, and Escape from standard macOS virtual key codes without importing `vendor:darwin/AppKit` or dereferencing `e.event` in `resident_app` or `gauge_app`.
4. **Preserve `resident_app/check.py` invariants**: Keep all new internal settings-panel types/procs `@(private = "package")` so `PRIVATE_SYMBOLS` and `PUBLIC_PROBE` remain clean; keep all new fields on `ra.Input` and `ra.View` zero-valued by default so existing callers (`resident_app/consumer`, `native_smoke_test.odin`, `api_test`) require zero edits; trigger `win.request_display(a.win)` on settings-panel changes only when `sc.s.phase == .Live && a.win != nil && !a.mb.closed && !sc.s.quitting`.
5. **Clock rollback guard within an unchanged `binding_epoch` (`G5`)**: Track the last committed UTC observation cutoff per `binding_epoch` on the worker; if the sampled UTC clock regresses (`now < last_observed`) within the same `binding_epoch`, fail cleanly at the clock/calendar stage rather than passing a regressing `observed_through` to `snapshot.finish`.
6. **Daily-mode `today == active` check (`G1`)**: Verify both `sum(folded cells) == View.selected.totals` and (when `cycle == .Daily`) `sum(folded cells for today) == View.active.totals` across all four token lanes, total tokens, and picodollar cost before marking the projection `Ready`.

## Formal Proofs Authored

Independent mathematical contracts and proofs are checked in at [Verified.lean](proofs/Verified.lean) using Lean 4 stdlib only, with zero `sorry`, zero postulates, and zero custom axioms:

- **Coordinator state machine & lifecycle fencing (`initState_wellFormed`, `step_preserves_wellFormed`, `runTrace_preserves_wellFormed`, `only_current_live_job_advances_data`, `stale_epoch_error_cannot_overwrite_status`, `canceled_job_cannot_advance_data`, `mismatched_or_consumed_completion_inert`, `duplicate_consumption_inert`, `quit_absorbing_step`, `quit_absorbing_trace`, `quit_immediately_stops`, `display_edit_never_advances_data`, `refresh_while_busy_idempotent`, `single_pending_bit_coalesces`, `cancel_clears_pending_and_refresh_requeues`, `offer_single_flight_and_strictly_increasing`, `second_reject_stops_admission`)**: Proves over all general well-formed states and arbitrary finite event traces that only the current live uncanceled current-epoch job can advance `acceptedDataJob`, stale errors never overwrite status, duplicate/mismatched completions are strictly inert, `Quit` is absorbing for dispatch/publication/offers/data advancement, any burst of `Refresh` events while busy coalesces into one pending bit, `Cancel` clears preexisting pending work while allowing subsequent requeue, presentation-only edits never advance data, and single-flight offers strictly increase revisions and halt on recurrent rejection.
- **Checked `(UTC day, agent)` cell folding & conservation (`foldCells_keys_nodup`, `foldCells_conserves_totals`, `foldCells_conserves_totalTokens`, `foldCells_today_conserves_active`, `foldCells_card_le_90`, `foldCells_cell_fits_fixed_width`)**: Proves by list induction that folding arbitrary `DailyRow` lists into `(day, agent)` cells produces unique keys, conserves all four token lanes, `totalTokens`, picodollar `cost`, and `estimated` disjunction (both globally and filtered to `today` for daily mode), yields at most `90 ≤ 256` cells for 30-day inputs, and preserves `u64` / 96-bit fixed-width representability for every cell.
- **Settings validation, tray masks & atomic patch (`normalizePieMask_nonempty_and_clean`, `normalizeRatioMask_preserves_empty_and_clean`, `validBudgetCents_fits_pico96`, `applySettingsPatch_all_or_none`)**: Proves pie masks are nonempty and legacy-bit-free, ratio masks preserve empty selection and strip legacy bits, valid USD budgets (`0.01..=999999.99`) fit in 96-bit picodollars, and settings patches apply all-or-none.
- **37-day UTC calendar coverage (`calendar37_covers_selected_daily_and_weekly`)**: Proves `[today - 29, today + 8)` covers the 30-day selected range, the daily active interval, and every UTC weekly active interval `[today - wd, today - wd + 7)` (`0 ≤ wd ≤ 6`).
- **Executable G6/G2 vectors (`g6_vector_cancel_and_requeue`, `g6_vector_edit_epoch_fencing`, `g6_vector_offer_reject_and_recovery`, `g6_vector_double_reject_stops`, `g2_vector_opus4_budget_arithmetic`)**: Machine-checked differential vectors ready for Odin comparison in `check.py`.

*Proof scope*: These theorems certify pure mathematical models and decision contracts in Lean 4; they do not certify POSIX `flock`, thread synchronization, file I/O, AppKit/Gekko rendering, or Odin compiler code generation.

## Verification Evidence

- **Lean proof & axiom audit**:
  - Command: `mise exec -- .raven/raven lean prove odin/gauge_app/proofs/Verified.lean`
  - Exit status: `0`
  - Complete log: `.raven/ai-usage-gauge-1a6192fc7a80/gauge-design-review.hS1Jq7T4/lean-prove.log`
  - Result: `axiom audit ok: odin/gauge_app/proofs/Verified.lean (624 declarations, 242 theorems, only propext/Classical.choice/Quot.sound)` (zero `sorry`, postulates, custom axioms, or warnings).
- **Independent inventory, G2 arithmetic & package contract audit**:
  - Exit status: `0`
  - Complete log: `.raven/ai-usage-gauge-1a6192fc7a80/gauge-design-review.hS1Jq7T4/review-check.log`
  - Result: Verified `165` `resident`-tagged sources (`157` present, `8` absent), `159` `resident`-tagged cases (`152` present, `7` absent), `claude-opus-4` fallback rate (`$1.50` = `15%`, `$3.00` = `30%`), `resident_app` limits/closures (`MAX_SESSIONS=256`, `REQUIRED_DAYS=30`, `MAX_REASON_BYTES=160`, `vendor/gekko/{scene_paint,ui}`), and zero `sorry`/`axiom`/`postulate` tokens in Lean code.
