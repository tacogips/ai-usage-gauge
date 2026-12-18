# Review: `odin/gauge_app` (Stage 3 Resident App — Pass 4 Review)

## Verdict

**APPROVED** (`approved: true`)

Approval is granted for Stage 3 (`resident`: `odin/gauge_app`, `odin/gauge_app/app`, and the explicitly granted `odin/resident_app` settings/test-observation integration) on the current working tree on top of `c3263d0` (full stage diff `19d098c..HEAD` + uncommitted working-tree changes), audited against `docs/migration/README.md`, `odin/gauge_app/design.md`, `odin/gauge_app/design-review.md`, `odin/gauge_app/proofs/Verified.lean`, `odin/resident_app`, `odin/tray_host`, `odin/tray_model`, `odin/dashboard_scene`, `odin/usage_snapshot/pricing.odin`, `docs/migration/{sources.tsv,cases.tsv}`, `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`, and fresh `.raven/gauge-gauge_app-check.log` (`2026-12-18 13:11:53`, strictly newer than all stage sources).

All four Pass 3 blocking findings (**B1**–**B4**) and all four Pass 3 non-blocking findings (**N1**–**N4**) are cleanly resolved. No blocking defects or regressions remain. Zero implementation files were modified during this review.

---

## Pass 3 Findings Disposition

| Pass 3 ID | Status in Pass 4 | Evidence |
|---|---|---|
| B1 (unauthorized edit to `odin/tray_host/host.odin`) | **Resolved** | `git diff odin/tray_host` is empty; full stage diff `19d098c..working-tree` touches only `odin/gauge_app/*` and granted `odin/resident_app/{app,dashboard,settings,settings_test,tray,types}.odin`. `resident_app/tray.odin:9,16,152-198` reads the live `thp.Core` at `th.Host` offset 0 (`#assert(size_of(th.Host) >= size_of(thp.Core))`, verifying `core.marker == thp.MARKER && core.attached` before `tm.view(&core.model)`) within `resident_app`'s existing `APP_DIRS` closure, with zero edits to `odin/tray_host`. |
| B2 (permanent CLI `SetLaunchAtLogin` feedback clobbering `.Error`/`.Canceled`/`.Loading`) | **Resolved** | `app/main.odin:89-96,135-149,179-230,423-424,467`: `.Error` always prefers `s.last_error` when `s.has_error`, `.Canceled` always shows the canceled message, `.Loading`/`.Ready` surface transient feedback without wiping it inside `build_snapshot`, and `clear_ctx_feedback` clears it on `Refresh`/`Edit_Query`/`Cancel`, publishing `Complete`, and panel/window close. Verified by `intent_launch_feedback_never_masks_real_error_and_clears` (`app/intent_test.odin:212-260`). |
| B3 (type-confusion UB in `g2_smoke_test.odin` + G2 observation gaps) | **Resolved** | `app/g2_smoke_test.odin:64-66,326` wraps `app_action` in `g2_action` unwrapping `(^G2_Ctx)(user).c`. Added `ra.test_scene_cost()` (`resident_app/dashboard.odin:37-47`) asserting live `$1.50` / `$3.00` (`1_500_000_000_000` / `3_000_000_000_000` at scale 12) alongside `100,000` / `200,000` tokens; empty tooltip text; `open_dashboard` menu labels (`"Open dashboard window"` while idle, `"Close dashboard"` while live); settled GPU frames (`g2_gpu_settled`); strict `v.phase == .Idle` on every closed turn; and verified live in `g2-live.log` (`GAUGE_G2_OK opens=2 ended=2 events=97 draws=2 draws_idle_delta=0 scene=100000/200000 ring=d604018404fe43a4/b7e7a9fb2d7cf960 severity=Clean first=None/None turns=39`, `exit 0`). Confirmed in `tray_model/project.odin:543-551,714-729` that `15%`/`30%` ratio text renders in the strip bitmap rather than `budget_summary`. |
| B4 (`G1`/`G4`/`G5` test gaps) | **Resolved** | `acceptance_test.odin:98-130` asserts Antigravity `$0.02` and combined `$1.62` against independent literals. `worker.odin:72` exits `test_gate_wait` on `shutdown_flag`, and both barrier tests defer gate clears before `destroy_worker` (`acceptance_test.odin:524,573`). `g4_barrier_before_delivery_holds_completion` (`acceptance_test.odin:560-642`) drives real coordinator refresh bursts, query edit, cancel, fenced held completion, duplicate delivery, and single-follow-up coalescing. `app/intent_test.odin` adds `intent_reopen_during_close_shows_fresh_panel` (`lines 265-287`), real `Behind`/resync rev 6 offer (`lines 324-343`), synchronous `app_next` `Reject` -> bounded retry -> stop/`Quit` (`lines 350-373`), and the `budget = 0..7` bank-OOM sweep (`lines 381-422`). |
| N1–N4 (Pass 3 non-blocking) | **Resolved** | Same-turn `.Quit` after publication failure (`app/main.odin:544-547`), tray-visible `app_action` overflow feedback (`app/main.odin:564-565`), `defer free_banks(&ctx)` (`app/main.odin:686`), and `Oracle.step` `EditQuery` `has_error = False` (`check.py:167`). |

---

## Blocking Findings (Pass 4)

None.

---

## Non-Blocking Findings (Pass 4)

- **N1 (`odin/gauge_app/app/main.odin:223`)**: Minor stale inline comment in `case .Ready:` still says `// Feedback clears only on a confirmed launch change.`, whereas `clear_ctx_feedback` (`lines 89-96`) and `do_step` (`lines 135-148`) implement and document transient clearing on `Refresh`/`Edit_Query`/`Cancel`, publishing `Complete`, and panel/window close. Runtime behavior and tests are correct.
- **N2 (`odin/gauge_app/implementation.md:308-331`, `odin/gauge_app/tests.md:118-144`)**: Stage docs written during the in-sandbox implement/test steps still reference the earlier run dir `.raven/gauge-app-check.cac94673f8a9f205` and note that the Pass-3 outside-sandbox full gate was still pending; the fresh Pass-4 outside-sandbox gate has now passed (`.raven/gauge-gauge_app-check.log`, run dir `.raven/gauge-app-check.53ccb03cdb82edd3`).
- **N3 (`odin/gauge_app/check.py:800` vs `odin/gauge_app/app/main.odin:624`)**: `check.py` holds the busy test lock via `fcntl.flock`, whereas `acquire_lock` uses POSIX `fcntl(F_SETLK)`. Both share the Darwin/XNU vnode lock table (confirmed by `duplicate-lock-exit3` exiting `3` with the busy message), though `fcntl.fcntl(..., F_SETLK, ...)` would mirror the production syscall directly.

---

## Reference & Inventory Reconciliation

Re-verified against `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/` and `docs/migration/{sources.tsv,cases.tsv}`:

- **Inventory counts**: `sources.tsv` (`resident` area): **165** paths (**157** present, **8** inventory-only); `cases.tsv` (`resident` area): **159** rows (**152** present, **7** inventory-only deferred to `remote`/`views`).
- **Source paths & replacement decisions**:
  - `crates/ai-usage-app/src/{main,lib,runtime,state_lock,child_manager,control_protocol,control_server,tray_runtime}.rs`, `src/bin/ai-usage-gauge-ui.rs`, `tests/{app_cli_and_sync_tests,resident_control_and_menu_tests}.rs` -> replaced by explicit CLI arguments (`--state-dir`, repeatable `--claude`/`--codex`/`--agy`), `O_NOFOLLOW` owner-only `gauge.lock` (`F_SETLK`), headless `odin/gauge_app`, and Darwin `odin/gauge_app/app`; HTTP control server and child-process protocol retired.
  - `crates/ai-usage-app/src/{tray_menu,tray_icons,settings_model,launch_at_login}.rs`, `design-docs/user-qa/2026-10-31-ratio-text-decisions.md` -> replaced by `odin/tray_model` + `odin/tray_host` + injected `Launch_Adapter` (honest `Unavailable` in unbundled CLI build; reversible fake verified in `app/intent_test.odin`).
  - `crates/ai-usage-app/src/{dashboard_model,ui/{backend,settings,dashboard}}.rs`, `crates/ai-usage-core/src/{aggregation/snapshot_service,state/app_state}.rs`, `frontend/src/{App.tsx,dashboardAutoRefresh.ts,api.ts,DashboardComponents.tsx,DashboardLayout.tsx,RangeControls.tsx}` -> replaced by bounded single-worker `usage_sources` -> `usage_snapshot` -> `Projection` (≤90 folded `(UTC day, agent)` cells) and Gekko-backed `odin/resident_app` dashboard + attempt-owned settings page (no Metal/AppKit internals).
  - `verification/{AppInvariants.lean,aeneas/README.md}` and historical `.riela/workflows/ccusage-gauge-remote-validation-loop/` -> replaced by `odin/gauge_app/proofs/Verified.lean` (`242` theorems), `odin/gauge_app/model.qnt` + `bounded.qnt` (Rust Quint simulation, exhaustive TLC, ITF replay), and `odin/gauge_app/check.py`.
- **Fixture IDs (`G1`–`G6`)**:
  - `G1`: Verified (`worker_test.odin`, `acceptance_test.odin` — cold/incremental Claude `$1.50` -> `$3.00`, Codex `$0.10`, Antigravity `$0.02`, combined `$1.62`, truncate & rename-replace rotation, UTC midnight/weekly boundaries, >256-row folding, missing-file recovery, hard-link/symlink/lock-alias rejection).
  - `G2`: Verified live under Darwin Gekko (`g2-live` exit `0`, `GAUGE_G2_OK`, `100,000`/$1.50 -> Close/Ended/Idle -> append while closed -> auto-refresh with 0 idle draws -> reopen `200,000`/$3.00, live menu labels, empty tooltip, distinct ring checksums, settled GPU frames, clean severity, zero memory leaks).
  - `G3`: Verified (`state_test.odin`, `acceptance_test.odin`, `app/intent_test.odin`, `resident_app/settings_test.odin`, `duplicate-lock-exit3` + reacquisition).
  - `G4`: Verified (`acceptance_test.odin` read & delivery barriers with coordinator burst/edit/cancel/duplicate-delivery, `app/intent_test.odin` reopen-during-close & quit-during-work).
  - `G5`: Verified (`worker_test.odin`, `acceptance_test.odin`, `alloc_test.odin` parse & worker OOM sweeps, `app/intent_test.odin` bank OOM sweep 0..7, synchronous `app_next` `Reject` retry/stop, `Behind`/resync & foreign-revision fault).
  - `G6`: Verified (`proofs/Verified.lean` 624 decls / 242 theorems standard axioms only, `model.qnt` 8 directed runs + 1,000-trace replay `1,587,920` checks, real bounded TLC `15,272,819` generated / `520,234` distinct states depth 9 in `91.9s` + negative control, 36-key Odin/Oracle + 24-key Lean/Oracle differential, pristine/mutant/restored controls).
- **Remaining out-of-scope gaps (later migration gates)**: Durable storage/preferences (stage 4), live vendor limit adapters/logins (stage 5), SSH remote registry (stage 6), advanced query/views/browser dashboard (stage 7), bundled `SMAppService` login registration & sandbox/distribution packaging (stage 8), and `usage_snapshot/windows` de-vendoring (`usage_snapshot/review.md` N1).

---

## Verification Evidence Audited

- **Fresh stock-gate log**: `.raven/gauge-gauge_app-check.log` (`2026-12-18 13:11:53`, strictly newer than all stage files; `odin/gauge_app/check.py` run dir `.raven/gauge-app-check.53ccb03cdb82edd3`):
  - All 9 commands in `scripts/migration/verify.py gauge_app` exited `0`: `proofs/Verified.lean` (`624` declarations, `242` theorems, standard axioms only), `odin test odin/gauge_app -vet` (`30` tests debug & speed, memory tracking + fail-on-bad-memory on), Quint check / directed (`8` runs) / 1,000-trace replay (`1,587,920` checks), `odin/gauge_app/check.py` (`VERDICT PASS`, including real TLC `15,272,819` generated / `520,234` distinct states depth 9 in `91.9s` + `quint-tlc-bad` exit `1`, 36-key Odin/Oracle + 24-key Lean/Oracle differential, `deps-headless`, `deps-app`, `duplicate-lock-exit3` + reacquisition, `test-app` `15/15` with bad-memory fail on, `g2-live` exit `0` with `GAUGE_G2_OK opens=2 ended=2 events=97 draws=2 draws_idle_delta=0 scene=100000/200000 ring=d604018404fe43a4/b7e7a9fb2d7cf960 severity=Clean first=None/None turns=39`, `ui-boundary` clean, pristine/mutant/restored controls), `tests/ui_boundary.py`, and final Lean audit.
  - **Scope audit (`git diff --name-status 19d098c`)**: strictly `odin/gauge_app/*` and granted `odin/resident_app/{app,dashboard,settings,settings_test,tray,types}.odin`.
- **Independent read-only reviewer checks executed**:
  - `odin check odin/resident_app -no-entry-point -vet -vet-packages:resident_app` (`exit 0`).
  - `deps.py odin/resident_app --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid quint-odin` (`exit 0`, exact `APP_DIRS | TRANSITIVE_DIRS` closure preserved).
  - `odin/resident_app` non-smoke inline suite (`37/37` non-smoke tests pass with memory tracking + bad-memory fail on; `smoke_baseline`/`smoke_recovery` require `RESIDENT_SMOKE`), `odin/resident_app/api_test` (`3/3` pass, `exit 0`), `odin/resident_app/consumer --once` (`exit 0`, `severity=Clean pumps=1 cleanup_complete=true`), and `RESIDENT_SMOKE=baseline` `resident_app.smoke_baseline` (`exit 0`, `severity=Clean opens=2 ended=2 releases=2 cleanup_complete=true`, settled Metal GPU frames on attempts 1 & 2, zero idle draws).
  - Re-verified `sources.tsv` (`165` resident: `157` present, `8` missing) and `cases.tsv` (`159` resident: `152` present, `7` missing) against `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`.
