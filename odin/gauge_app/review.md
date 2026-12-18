# Review: `odin/gauge_app` (Stage 3 Resident App Review)

## Verdict

**REJECTED** (`approved: false`)

Approval is withheld for the `odin/gauge_app` stage (commits `8995120`, `990ac22`, plus uncommitted edit in `odin/gauge_app/implementation.md`) against `docs/migration/README.md`, `odin/gauge_app/design.md`, `odin/gauge_app/design-review.md`, `odin/gauge_app/proofs/Verified.lean`, `odin/resident_app`, `odin/tray_model`, `odin/dashboard_scene`, `docs/migration/{sources.tsv,cases.tsv}`, the Rust reference tree under `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`, and the fresh verification log `.raven/gauge-gauge_app-check.log` (`2026-12-18 08:54:16`, newer than all files under `odin/gauge_app/` and `odin/resident_app/`).

Full source inspection and independent read-only execution probes identified **nine blocking defects (`B1`–`B9`)** — including a catastrophic worker-thread death bug on the first `Cancel`/`Edit_Query`, a broken `Settings` `Apply` path that rejects default blank budgets and budget clearing, a settings-draft close leak, white-on-white settings rendering over dashboard quads, error snapshots leaking stale spend to the tray, missing lock/worker security validations, completely missing live Darwin Gekko acceptance (`G2`) despite WindowServer being live in this environment, severely incomplete `G1`/`G3`/`G4`/`G5` coverage (plus a literal `|| true` no-op test in `odin/resident_app/settings_test.odin:42`), and missing `check.py` gates (`deps.py`, bounded TLC, live Gekko, lock exit-3) plus an excluded Lean/Odin divergence. Zero implementation files were modified during this review.

---

## Blocking Findings

### B1: Worker thread permanently terminates on the first `Cancel` or `Edit_Query` while busy (`odin/gauge_app/worker.odin:94-119, 129-157`)
- `worker_loop` uses a single `w.stop_flag` atomic for both per-job cooperative cancellation (`signal_stop`, line 144) and permanent worker-thread termination (`if !w.has_req && sync.atomic_load(&w.stop_flag) != 0 { sync.unlock(&w.mutex); break }`, lines 101–104).
- When `Cancel` or a query-changing `Edit_Query` fires while a job is running, `app/main.odin:93-95` calls `signal_stop(&c.worker)`. The worker finishes the canceled job, stores `w.comp`, and immediately loops back to line 97 where `w.has_req == false` and `w.stop_flag == 1` (long before the main thread's next pump polls `comp_ready`), causing `worker_loop` to `break` and exit permanently.
- Every subsequent `Refresh`, `Edit_Query`, or periodic `Due` job is enqueued by `dispatch` (which still returns `true`) into a dead worker slot and hangs forever.
- **Independent probe**: `start_worker` -> `dispatch(job 1)` -> `signal_stop` -> `take_completion(job 1, outcome=Canceled)` -> `clear_stop` -> `dispatch(job 2)` yielded `DISPATCHED=true RECEIVED=false` (worker thread already dead).
- **Required fix**: Separate permanent `shutdown_flag` (set only by `stop_worker`) from per-job cancellation (`cancel_flag` / canceled job ID), never breaking out of `worker_loop` on job cancellation, and cover with multi-threaded barrier tests (`G4`).

### B2: Settings `Apply` always fails when budget is blank (default) and clearing an existing budget is impossible (`odin/gauge_app/settings.odin:32-64`, `odin/gauge_app/panel.odin:203-240`)
- `validate_patch` (`settings.odin:36`) unconditionally returns `.Budget` whenever `p.budget_set && p.budget_clear` is true (`if p.budget_set && p.budget_clear { return .Budget }`).
- `panel_apply` (`panel.odin:218-220`) sets `patch.budget_set = true; patch.budget_clear = true` whenever the budget field is blank (the default when `--budget` is not passed or when the user clears the budget), and `apply_patch` (`settings.odin:50-53`) only inspects `p.budget_clear` inside `if p.budget_set`.
- As a result, applying *any* edit (interval, cycle, or sources) from the Settings panel with a blank budget always fails with `"Settings invalid; draft kept"`, and clearing an existing budget is impossible.
- **Independent probe**: `panel_open` on `default_settings(SRC_CLAUDE_BIT)` -> edit interval `60` to `30` -> `Return` on `Apply` produced `eff=None`, `err="Settings invalid; draft kept"`, `patch_budget_set=true`, `patch_budget_clear=true`; `validate_patch(Patch{budget_set=true, budget_clear=true})` returned `Budget`.
- Also in `panel.odin`: the `Cancel edit` control specified in `design.md:68` is missing from `Panel_Focus` and `settings_labels`, and `panel_apply` sets all four `*_set` bits unconditionally instead of patching only edited fields (`design.md:79`).
- **Required fix**: Allow `budget_set && budget_clear` (rejecting only contradictory `budget_clear && budget_cents != 0` or invalid nonzero cents when `!budget_clear`), track edited fields in `Panel_State`, add `Cancel edit`, and test blank-budget and budget-clear Apply paths.

### B3: Closing the dashboard window never discards the settings draft; reopening shows stale settings (`odin/gauge_app/app/main.odin:345-430`)
- `design.md:72`: *"Close discards the draft. Back restores the latest applied content."*
- `app_next` never resets `c.panel` when the dashboard closes or retires (`v.phase` leaving `.Live` / transitioning to `.Closing`/`.Draining`/`.Idle`, or `v.attempt` advancing). On every turn, `app/main.odin:427-428` unconditionally emits `out.panel_present = true; out.panel = panel_to_resident(&c.panel, c.state.busy)`.
- `resident_app/app.odin:404-405` retains `sc.panel_cur.active = true` across idle periods, and `prepare_attempt` (`resident_app/dashboard.odin:428-431`) copies that stale active draft into the next dashboard attempt. Reopening the dashboard after closing while Settings was open reopens into the discarded draft instead of the dashboard.
- **Required fix**: Track the active window attempt/phase in `Ctx` and discard `c.panel` (`c.panel = {}`) when the window closes/retires (preserving newly requested `OpenSettings` openings).

### B4: Settings page renders near-white text over light-themed dashboard quads (`odin/resident_app/dashboard.odin:191-204`, `odin/resident_app/settings.odin:97-129`)
- `draw_settings_page` passes `scene = &a.sc.win` (the dashboard's `ui.Window`, whose full-screen background quad is `C_BG = {0.965, 0.969, 0.976, 1}` and cards are `C_CARD = {1, 1, 1, 1}` in `odin/dashboard_scene/build.odin:27-28`) to `gp.draw(&a.settings_painter, ...)`, completely obscuring `clear = {0.07, 0.08, 0.1, 1}`, and then paints near-white text (`tint = {0.92, 0.94, 0.97, 1}`) directly over the white/light-gray dashboard cards.
- `design.md:73-76` requires a committed UI scene for the settings page with its own attempt-owned painter/generation, not reusing `a.sc.win`.
- **Required fix**: Own a dedicated minimal `ui.Window` on `Attempt` for the settings page (initialized/committed to the current viewport metrics with an intentional background fill, closed in `release_attempt`/`unwind`) and paint settings labels with high contrast on that scene.

### B5: Error/Canceled snapshots leak stale spend into `tray.sample` and omit unpriced/malformed counts from UI diagnostics (`odin/gauge_app/app/main.odin:151-165, 282-297`, `odin/gauge_app/worker.odin:383-405`, `odin/gauge_app/state.odin:167-178`)
- `app/main.odin:156, 164` calls `if s.has_projection { fill_ready(c, b, &s.last_projection) }` in `.Canceled` and `.Error` cases, setting `tray.sample.present = true` with stale spend (so `tray_model/project.odin:509, 533` renders an active budget ring/percentage rather than unavailable) and allocating unused `days`/`offsets`/`sessions` for an `.Error` snapshot. This violates `design.md:181-184` (*"absent tray sample and matching tray error"*).
- `worker.odin:389-400` never includes `unpriced` or `malformed` counts in `Diagnostic.reason` (`design.md:182`), verified empirically (`Probe B`: both `unpriced=1` and `malformed=1` produced the identical static string `"Partial usage data; showing no totals until a complete scan succeeds"`). Furthermore, line 395 double-counts `view.selected.totals.unpriced + view.active.totals.unpriced` when `active` overlaps `selected` (Daily mode), and is shadowed by the earlier `cost_quality != .Exact` branch at line 389.
- `state.odin:167-178` (`Edit_Query`) leaves `s.has_error` set, allowing a subsequent `Reject` error replacement to surface a stale error from the prior epoch.
- `app/main.odin:282-297` (`SetLaunchAtLogin`) writes `"Launch at login unavailable..."` only to `c.panel.feedback`, which is invisible while the dashboard is closed and zeroed by `panel_open` (`p^ = {}`) when Settings is opened (`design.md:61-62` requires visible feedback).

### B6: Admission, lock security, per-pass file identity, and allocation-safety gaps (`odin/gauge_app/config.odin`, `odin/gauge_app/worker.odin`, `odin/gauge_app/app/main.odin`)
- **Lock-file alias not rejected** (`config.odin`): `parse()` admits `<state_dir>/gauge.lock` as an input file (verified empirically: `PROBE_LOCK_ALIAS: cerr=None`), violating `design.md:34`. Also `path_identity` (`config.odin:34-39`) treats `os.lstat` allocation failures as `exists = false`, allowing symlinks/special files to bypass rejection under memory pressure.
- **Lock acquisition checks incomplete** (`app/main.odin:449-471`): `acquire_lock` does not check owner-only/writable directory mode (despite the comment at line 455), opens `gauge.lock` by path concatenation instead of `openat` relative to an opened directory FD, never `fstat`s `fd` for `S_ISREG`, owner-only permissions (`mode & 0o077 == 0`), `uid == geteuid()`, and single link (`st_nlink == 1`), and maps all `fcntl` errors to `busy = true` (exit 3) instead of checking `EAGAIN`/`EACCES` (`design.md:38-43`).
- **No per-pass worker file-identity validation** (`worker.odin`): `cfg.device_inodes` is never read; `refresh_worker` never validates that each enabled input is a non-symlink regular file with no duplicate `(dev, ino)` or lock-file alias before scanning (`design.md:35`). Because `odin/usage_sources/file_adapter_posix.odin:18` uses `posix.stat` (which follows symlinks), a missing-at-startup file later created as a symlink is followed and read.
- **Unchecked allocations, ignored `stop`, and protocol-fault handling**:
  - `worker.odin:264, 283`: `make([]SW.DayBoundary, 37, scratch)` and `make([dynamic]S.Location, ...)` ignore allocator errors (nil panic on OOM).
  - `worker.odin:530-533`: public `refresh(w, job, stop, scratch)` discards its `stop` parameter (`_ = stop`); the folding loop (`worker.odin:417-460`) never checks `stop` (`design.md:159`).
  - `app/main.odin:196, 197, 221`: `make` calls in `fill_ready` ignore allocator errors, and if `build_snapshot` ever returned `false` at line 418 after `do_step(.Offer)` at line 415, `state.outstanding_offer` would remain stuck nonzero forever.
  - `app/main.odin:362-366`: treats *any* `v.accepted_revision < c.offered_rev` as `Reject` instead of distinguishing unchanged `v.accepted_revision == c.state.accepted_revision` (`Reject`) from an unexpected revision (protocol fault -> `Ack`/stop per `design.md:122-124`).

### B7: Live Darwin Gekko acceptance (`G2`) is completely missing despite WindowServer being operational
- The stage requirement (*"Exercise live refresh with generated temporary inputs, dashboard close/reopen and quit under Gekko"*) and `design.md:194, 207` (*"No skipped native run counts as success"*) require an automated foreground Darwin Gekko run exercising generated Claude `opus-4` input (`$1.50` / `15%` -> open & observe real scene/tray -> close through `Ended` and release -> append distinct 100k-input event while idle -> wait for automatic refresh -> assert `$3.00`, `30%`, changed ring, zero idle draws -> reopen and read applied `200,000` tokens and `$3.00` -> quit) using read-only integration observations of real host menu labels, tooltip, ring buffers, and scene totals.
- No G2 harness or test exists anywhere in `odin/gauge_app` or `odin/gauge_app/check.py`, and `app_observe` (`app/main.odin:442-445`) is a no-op.
- **Independent verification in this environment proved WindowServer + Gekko is live and working**:
  - `odin/resident_app/consumer --once`: `exit 0`, `severity=Clean opens=0 ended=0 intents=0 pumps=1 cleanup_complete=true`.
  - `resident_app.smoke_baseline` (`RESIDENT_SMOKE=baseline`): `exit 0`, `severity=Clean`, real Metal frames on attempts 1 & 2 (`total=175` -> `total=526`), `opens=2 ended=2 releases=2 cleanup_complete=true`.
  - `resident_app.smoke_recovery` (`RESIDENT_SMOKE=recovery`): `exit 0`, `severity=Recovered`, `opens=2 ended=2 releases=2 cleanup_complete=true`.

### B8: Acceptance fixtures `G1`, `G3`, `G4`, `G5` are largely uncovered, and `odin/resident_app/settings_test.odin:42` has a no-op assertion
- **`G1`**: `worker_test.odin` only exercises Claude (missing Codex, Antigravity, correction, rotation, UTC midnight, weekly boundary, excluded source toggle, `>256` rows verifying folding avoids `MAX_SESSIONS=256`, and hard-link duplicate `(dev, ino)`).
- **`G3`**: Missing tests for tray intents (`SetShowCost`, `SetPieMask`, `SetRatioMask`, `SetBudgetDisplay`, `ClearRefreshOverride`, `OpenSettings`), launch-at-login adapter (`On`/`Off`/`Requires_Approval`/failure + read-back mismatch), blank/clear-budget settings apply, `Cancel_Refresh`, `Back`, `Shift-Tab`, `Sources` toggling, and duplicate-lock `exit 3` + reacquisition after exit in `check.py`.
- **`G4`**: Zero tests start the worker thread (`start_worker`/`dispatch`/`signal_stop`/`take_completion`/`stop_worker` are completely untested), zero barrier tests during read/delivery, zero reopen-during-close or native quit-during-work tests.
- **`G5`**: Missing tests for malformed/pending-tail JSONL, unknown-price unpriced diagnostic, arithmetic overflow, worker/snapshot/resident allocation failures (only `parse()` is swept in `alloc_test.odin`), admission rejection, `Behind`/resync, and terminal cleanup.
- **No-op assertion**: `odin/resident_app/settings_test.odin:41-42`:
  ```odin
  _, ok = decode_panel_key(9999 % 65536, {}, .Down)
  testing.expect(t, !ok || true)
  ```
  `!ok || true` is tautologically true and must be replaced with `testing.expect(t, !ok)`.

### B9: Missing verification gates in `odin/gauge_app/check.py`, unbounded `model.qnt`, and excluded Lean/Odin divergence
- `design.md:200-207` requires `odin/gauge_app/check.py` to enforce:
  1. **Bounded TLC** exhaustive verification (plus broken-invariant negative control). Currently `model.qnt:29` sets `MAXV = 18446744073709551615` (infinite state space under TLC) and `check.py` skips TLC altogether. Independent check confirmed `mise exec -- quint verify specs/counter.qnt --backend tlc --invariant safe` runs cleanly in `3.0s` (`421 states generated, 42 distinct states, 0 left on queue`) in this environment.
  2. **`deps.py` closure checks** on both `odin/gauge_app` (forbidding UI/Gekko/replay) and `odin/gauge_app/app` (forbidding replay/quint-odin).
  3. **Duplicate-lock `exit 3`** and **live Darwin Gekko `G2`–`G5`** checks (and full `odin/resident_app/check.py` / `mise run test` regression verification).
- **Lean/Odin divergence**: `state.odin:237-240` sets `s.status = .Canceled` with `pub = .None` on live `Complete(.Canceled)`, whereas `proofs/Verified.lean:260-269` leaves `s.status` unchanged; `check.py` hides the discrepancy by omitting `Complete(.Canceled)` from the differential table (`tests.md:76-80`). Align `state.odin` and `model.qnt` with `proofs/Verified.lean` (or prove the intended behavior in Lean if changed) and include `Complete(.Canceled)` in the differential table.

---

## Non-Blocking Findings

- **N1 (Uncommitted edit & inaccurate deviation section in `odin/gauge_app/implementation.md`)**: `git status --short` shows uncommitted changes in `odin/gauge_app/implementation.md`, and lines 138–148 still describe renaming `odin/usage_snapshot/windows` to `usage_snapshot_windows` as a stage deviation even though commit `19d098c` already landed that rename before this stage.
- **N2 (`odin/resident_app/settings.odin:136`)**: `sources_line` writes into a global `@(static) store: [96]u8` instead of writing directly into the attempt-owned label buffer, and displays all three sources (`Claude`/`Codex`/`Agy`) without distinguishing unconfigured kinds from disabled configured kinds.
- **N3 (`odin/gauge_app/config.odin:109-125`)**: `--budget` and `--refresh` value strings are not added to `total` (`MAX_ARGS_BYTES`), unlike `--state-dir`/`--claude`/`--codex`/`--agy`.
- **N4 (`odin/gauge_app/worker.odin:261-275, 483-496`)**: `ord * SW.SECONDS_PER_DAY` lacks an overflow check for extreme timestamps, and `sum_cells` uses unchecked `u64` addition and silently ignores `SW.decimal_add` errors (`if aerr == .None`).

---

## Reference & Inventory Reconciliation

Re-verified independently against `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/` and `docs/migration/{sources.tsv,cases.tsv}`:

- **Inventory counts**:
  - `sources.tsv` (`resident` area): **165** paths total (**157** present in reference tree; **8** inventory-only: `src/{lib,main}.rs`, `frontend/tests/{api,appMarkupGuards,flatThemeStyles,machineAdminPanel,machineForm,rangeControls}.test.ts`).
  - `cases.tsv` (`resident` area): **159** rows total (**152** present; **7** inventory-only across `frontend/tests/{machineAdminPanel,rangeControls}.test.ts`, deferred to `remote`/`views`).
- **Replacement decisions**: Architecture matches approved `design.md` (headless `odin/gauge_app` + Darwin `odin/gauge_app/app` + minimal `odin/resident_app` settings integration; explicit CLI file arguments + `gauge.lock` replacing Rust ambient discovery/HTTP control server/child manager; Gekko + `tray_model` + `dashboard_scene` replacing Tauri/GPUI/React; Lean + Quint + replay replacing Rust Aeneas smoke).
- **Fixture IDs**: `G6` is partially covered (excluding `Complete(.Canceled)` and bounded TLC); `G1`, `G3`, `G4`, `G5` are incomplete; `G2` is unimplemented and unexecuted.
- **Out-of-scope later-gate items (unchanged)**: Durable storage/preferences (stage 4), live vendor limit adapters/logins (stage 5), SSH remote registry (stage 6), advanced query/views/browser dashboard (stage 7), bundled `SMAppService` login registration & sandbox/distribution packaging (stage 8), and `usage_snapshot/windows` de-vendoring (`usage_snapshot/review.md` N1).

---

## Verification Evidence Audited

- **Fresh stock-gate log**: `.raven/gauge-gauge_app-check.log` (`2026-12-18 08:54:16`, strictly newer than all files under `odin/gauge_app/` and `odin/resident_app/`):
  - All 9 commands in `scripts/migration/verify.py gauge_app` exited `0`, including `proofs/Verified.lean` (`624` declarations, `242` theorems, standard axioms only), `odin test odin/gauge_app -vet` (`15` tests debug & speed), Quint check/directed (`8` runs)/1000-trace replay (`1,587,838` checks), `odin/gauge_app/check.py` (`VERDICT PASS`, `.raven/gauge-app-check.c53540e8dd9e73f5`), and `tests/ui_boundary.py`.
  - Scope of git changes (`19d098c..HEAD`): `odin/gauge_app/*` and granted `odin/resident_app/{app,dashboard,settings,settings_test,types}.odin` only (no out-of-grant edits).
- **Independent read-only reviewer checks executed**:
  - `deps.py` on `odin/gauge_app` (`exit 0`, headless closure clean: `gauge_app`, `usage_snapshot`, `usage_snapshot/windows`, `usage_sources`) and `odin/gauge_app/app` (`exit 0`, clean Gekko/resident closure).
  - `odin check -vet` on `odin/resident_app` and `odin/gauge_app/app` (`exit 0`).
  - Targeted `odin/resident_app` regression checks (`ODIN_TEST_INLINE=true`, memory tracking on): `app_test` (`37/37` pass, `exit 0`), `api_test` (`3/3` pass, `exit 0`), `consumer --once` (`exit 0`, `severity=Clean pumps=1 cleanup_complete=true`), `smoke_baseline` (`exit 0`, `severity=Clean`), `smoke_recovery` (`exit 0`, `severity=Recovered`).
  - TLC availability probe: `mise exec -- quint verify specs/counter.qnt --backend tlc --invariant safe` (`exit 0`, `421 states generated, 42 distinct states`, `2982ms`).
  - Read-only Odin defect probes (built under `scripts/odin_paths.py` scratch and deleted on exit): empirically reproduced **B1** (`PROBE_WORKER_JOB2_DISPATCHED=true RECEIVED=false` after `signal_stop`), **B2** (`PROBE_BLANK_BUDGET_APPLY: eff=None err="Settings invalid; draft kept"`, `PROBE_BUDGET_CLEAR_VALIDATE: verr=Budget`), **B5** (`PROBE_UNPRICED`/`PROBE_MALFORMED` missing counts in `reason`), and **B6** (`PROBE_LOCK_ALIAS: cerr=None`).
