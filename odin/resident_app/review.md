# Review: `odin/resident_app`

## Verdict

**REJECTED** (`approved: false`)

Audited the full working-tree diff (`git status`, `git diff` against `HEAD` `d905310`), all files under `odin/resident_app/`, the reviewed design (`odin/resident_app/design.md` and `odin/resident_app/design-review.md`), dependency interfaces (`odin/tray_host`, `odin/tray_model`, `odin/dashboard_scene`, `odin/dashboard_paint`, `odin/usage_windows`, `vendor/gekko/{window,status_item,scene_paint}`), and the fresh verification run logged in `.raven/resident-app-workflow.log` and `.raven/resident-app.8d7a0c85f14f905b/{manifest.json,logs/*}`.

Although `mise exec -- python -B tests/ui_boundary.py` and `mise exec -- python -B odin/resident_app/check.py` both exited 0 on `.raven/resident-app.8d7a0c85f14f905b` (46 stages, 551.8s, `VERDICT PASS`, all stage logs ending in `END-OF-LOG`, including live native `baseline` and `recovery` runs), the review found seven blocking defects across policy/executor logic, Lean proofs, Quint exploration and negative controls, package visibility, native smoke evidence, test coverage, and working-tree scope.

---

## Verification Evidence Checked

- Workflow log: `.raven/resident-app-workflow.log` (`tests/ui_boundary.py` exit 0; `odin/resident_app/check.py` exit 0).
- Run directory: `.raven/resident-app.8d7a0c85f14f905b` (`manifest.json` `"verdict": "PASS"`, tools pinned: Odin `dev-2026-12-nightly:709b1cf`, Quint `0.35.0`, Lean `4.36.0`).
- Lean: `lean-prove` / `lean-olean` / `lean-audit` exited 0 (`704 declarations, 187 theorems, only propext/Classical.choice/Quot.sound`); `lean-vectors` produced `71320` cases (`51485` zero-effect), all matched by `replay_lean_vectors`.
- Quint / TLC: `quint-typecheck`, `quint-directed` (11 passing), `quint-directed-near` (1 passing), `quint-random-{7,20261216,near}` (5 traces each), and `quint-tlc-near` (`3,539,559` states generated, `1,003,876` distinct, depth 45, 0 violations) exited 0; `replay_quint_itf` replayed 27 traces / 971 steps.
- Native smoke: `smoke-baseline` (2 opens, 2 ended, 2 releases, 1 attach, 1 detach, `installed_revision` 1 -> 4 on same `lifetime=1 slot=0`, settled GPU frames on attempts 1 and 2, `severity=Clean`) and `smoke-recovery` (attempt 1 `Init_Rejected` with `init_calls=1 accepted_inits=0 draw_calls=0 close_calls=0`, attempt 2 settled GPU frame, `severity=Recovered`) exited 0 with memory tracking enabled and zero leak diagnostics.
- Consumer: `consumer --once` exited 0 in debug and speed modes (`severity=Clean`, tracking allocator clean).

---

## Blocking Findings

### B1. Policy and executor state-machine bugs violate `design.md` invariants and turn order

1. **Queued reopen during `Closing`/`Draining`/`Retired` sets tray toggle to `true`** (`odin/resident_app/policy/transition.odin:660-673`, mirrored in `proofs/Verified.lean:179-185` and `model/resident.qnt:109-115`):
   - `desired(s)` groups `.Idle, .Closing, .Draining, .Retired` together and returns `(s.request == .Open || s.pending_open) && s.request != .Close`.
   - When a reopen is queued during `Closing` or `Draining`, `decide` and `Offer` emit `toggle = true` ("Close Dashboard") while the window is closing/draining, and `Ended` (`policy/transition.odin:150-153`) later flips it back to `false`.
   - Directly violates `design.md:125` (*"The desired tray toggle is true for a selected admission (including preparation) or usable session until Close, Draining, Ended or quit. A queued reopen during drain stays labeled Open until admission."*). `.Closing`, `.Draining`, and `.Retired` must always have `desired == false`.

2. **Premature reconciliation before `Applied` and missing reconciliation when `Applied` fails** (`policy/transition.odin:331-346, 558-594`; `app.odin:222-239, 270-278`):
   - When `phase == .Live` and `applied < accepted`, `decide()` sets `e.apply = true` and falls through to lines 588–594, emitting `e.correct` (with `toggle = true`) or `e.resync` in the same step before `do_apply` has run.
   - In `app.odin:270-278`, `handle()` executes `do_apply(sc)` first; if `apply_content` fails, `Op.Applied` transitions to `.Closing`, yet `Op.Applied` never emits `e.correct(toggle = false)` or `e.resync`, `do_apply` never invokes `handle(sc, e, ...)`, and `handle()` then runs the stale `e.correct(toggle = true)` from `decide()` after the live update failed.
   - Violates `design.md:184, 209` (*"Decide (when no attempt work is required), Prepared, Applied and Ended emit correct or resync under the reconciliation rules below."* / *"A failed preparation or live application forces false before this correction."*).

3. **Incomplete preference-dirty / `host_behind` reconciliation in `Prepared` and `Ended`** (`policy/transition.odin:150-153, 280-304`):
   - `Prepared` success (line 282) checks only `!n.model_toggle && !n.tray_model_closed`, omitting `n.model_prefs_dirty`.
   - `Prepared` failure/cancellation (line 300) checks only `n.model_toggle && !n.quitting && !n.tray_model_closed`, omitting `n.model_prefs_dirty` and `n.host_behind`. If a turn polled an optimistic preference edit (setting `model_prefs_dirty = true` and possibly `host_behind = true`), received `Open` from `next`, entered `Preparing` (early return in `decide` at line 556), and failed preparation, `model_prefs_dirty` is never reconciled and `host_behind` is never resynced.
   - `Ended` (line 150) checks only `n.model_toggle`, omitting `n.model_prefs_dirty` and `n.host_behind`, contrary to `design.md:210` (*"Ended uses the same correction and retry limits on its own boundary"*).

4. **Startup hooks not drained before `si.pump_once`; impossible driver boundaries and stale `Ended` mis-handled** (`app.odin:397-466`; `policy/transition.odin:89-155`):
   - `ordinary_turn()` calls `si.pump_once(16)` before `drain_hooks(sc)`, violating `design.md:205` (*"Flush any earlier startup, draw and close mailbox records before classifying Ended or acting on an already latched stop"*). A startup hook `quit` or `fault` therefore still executes a pump.
   - `begin_idle()` does not pass `ev.attempt` to `Op.Idle` (`design.md:192`: *"Idle(k): Require no outstanding loan and the last serial k"*).
   - Impossible driver boundaries (`Idle` with an active loan, or `Live`/`Draining`/`Ended` with wrong `attempt` or wrong phase) are silently ignored in `policy.step` rather than raising a protocol fault (`design.md:201`), and `handle_ended()` (`app.odin:399-406`) overwrites `sc.report.last_ended` and increments `sc.report.ended` unconditionally before checking `e.retire`.

5. **Error, cleanup, and hook-guard defects** (`app.odin:187-189, 322-329, 522-529`; `dashboard.odin:78-140`; `policy/transition.odin:455-463`):
   - `close_scope()` (`app.odin:522-529`) checks local `if !good` instead of `!sc.s.clean` / `e.fault != .None`. When `rep.cleanup_complete && rep.phase == .Zero && !rep.has_installed` holds while `sc.s.attached` was true and `detach_attempted && si_result == .Ok` was false, `policy.step(.Invalidated)` marks `clean = false, fault = .Cleanup`, yet `app.odin` omits `sc.report.cleanup_error` and emits `.Accepted`.
   - `pol.is_fatal(.Input)` is `true` (`policy/transition.odin:457`), so `do_update()` (`app.odin:188`) records `sc.report.first_terminal` on a non-fatal later `Invalid_Input` update rejection even though `Op.Update` intentionally does not set `s.terminal` or `quitting`.
   - `offer()` (`app.odin:322-329`) never calls `fail()` or populates `Event.failure` when rejecting a malformed/stale replacement (`design.md:225`), and counts `e.canceled` (quitting) as `rejected_updates` / `.Rejected` instead of `.Canceled`.
   - `dashboard.odin:78-88` (`hook_outcome`) overwrites `a.mb.fault_scene` without checking `!a.mb.fault` and writes `a.mb.fault_reject = out.reject` even on ordinary non-fault ignored inputs (pointer/wheel/unhandled key), tainting later faults. `h_init`, `h_close`, and `h_draw` (`dashboard.odin:102-140`) omit null/active-attempt/`&a.host == host`/phase guards (`design.md:216`).

### B2. Lean proofs omit required routing, lifetime-preservation, and trace-induction theorems

- Prompt and reviewed `design.md:242, 248, 251` require proving `Inv` preservation by `step` across all operations, finite-trace induction, exclusivity (`0 <= R <= E <= I <= R + 1`), routing authority (only consumed & committed poll routes; poll consumes `routeDue`), `modelPrefsDirty` clearing on accepted reprojection, quitting excluding correction/resync even on `Ended`, failed Live hook preventing subsequent `apply` in that turn, sticky first failure, at-most-once teardown, and reachability of the near-limit family `B` plus positive examples.
- `odin/resident_app/proofs/Verified.lean:478-535` proves only `inv_init` (on `{}`) and 9 trivial 1–3 line single-branch lemmas (`quitS_quitting` only inspects the `quitS` struct literal, not preservation across `step`). As `implementation.md:47-49` concedes, `Inv` preservation, progress conditions, dirty-clearing, and finite-trace induction are completely unproved.

### B3. Quint random walks are vacuous on lifecycles, required directed witnesses are missing, and two negative controls pass without ITF replay catching the mutation

- **Vacuous random Rust traces**: `replay.log:9` reports `open=8` across all 27 ITF traces (`12` directed + `15` random). The directed runs alone contain `8` `openTurn` calls (`lifecycleTest`=2, `coalesceTest`=1, `delayedDrainTest`=1, `rejectedInitRecoveryTest`=2, `quitDuringDrainTest`=1, `hookFailureClosesTest`=1). Thus **all 15 random traces combined executed 0 opens, 0 retires, and 0 releases**. Because `resident.qnt:430-447` (`step`) picks uniformly across all 22 ops with arbitrary fault/host combinations, random runs immediately trigger `Resync`/`Fail`/`Return` and enter `quitting`/`Done` within a few steps (`logs/quint-random-7.log`, `logs/quint-random-near.log`).
- **Missing directed witnesses (`design.md:251, 254`)**:
  - `nearLimitTest` (`model/resident.qnt:700-707`) tests only `Offer` revisions 1, 2, duplicate 2; it omits the required directed witnesses for the final legal serial increment (`1 -> 2`) and serial exhaustion at offset `2` (`Exhausted` + quit).
  - `lifecycleTest` (`model/resident.qnt:610-619`) omits the idle replacement + fresh reopen witness (`design.md:254`).
  - No directed Quint run exercises stale `Ended` rejection or premature `Released` rejection.
- **False-positive replay controls (`check.py:677-696`)**:
  - In `logs/ctl-stale-routing.log:9` and `logs/ctl-release-before-ended.log:9`, `replay_quint_itf` **passed** (`replay-itf ok traces=27 steps=971`) on both mutated policies; only `replay_lean_vectors` caught them. Because `check.py:681, 685` accepts `trace ... | vector ...` with an OR, both controls passed even though Quint ITF replay failed to detect either bug. Require both Lean-vector replay and Quint ITF replay (or dedicated ITF witnesses) to catch these mutations.

### B4. Internal declarations are publicly exported and `probe-public-api` is a false-positive stub

- `design.md:19, 263, 295` and `odin-package-design` require all implementation details to be package-private (`@(private = "package")`) and verified by a valid importing probe plus negative private-visibility probes and production-absence probes for `when ODIN_TEST` seams.
- Currently all internal symbols in `odin/resident_app` are **public**:
  - `Scope`, `MAX_EFFECT_DEPTH` (`app.odin:18, 20`)
  - `admit` (`admit.odin:31`) — and `api_test/public_test.odin:86` directly calls `ra.admit(...)`
  - `tray_input`, `host_class`, `policy_intent`, `tray_intent`, `external_intent` (`tray.odin:13-61`); additionally `policy_intent`/`tray_intent` (`tray.odin:43-49`) cast by enum ordinal instead of exhaustive name mapping (`design.md:181`)
  - `Mailbox`, `Attempt`, `attempt_hooks`, `apply_content`, `Prepare_Result`, `prepare_attempt`, `release_attempt` (`dashboard.odin:23-329`)
- `check.py:635-638` (`probe-public-api`) creates an empty `probe/` directory and merely runs `odin check odin/resident_app/consumer -no-entry-point`, never compiling a privacy-rejection probe or a production absence probe for `test_refuse_init_serial`.

### B5. Native smoke omits scene-aggregate verification for reopened snapshot B and Live-phase pump evidence

- `design.md:280` requires *"Live(2), actual scene query matching B, draw and a fresh settled positive completion for attempt 2"*, using a `when ODIN_TEST` + `@(private = "package")` `ds.query_view` observation seam (`design.md:263`). `native_smoke_test.odin` never queries `ds.query_view` on either attempt 1 (A) or attempt 2 (B) — it checks only scalar `accepted=2 applied=2` on `View`.
- `native_smoke_test.odin:130` logs `Pump` evidence only when `e.view.phase == .Idle`, omitting Live-phase positive-wait pump evidence (`design.md:278`).
- `native_smoke_test.odin:168` prints a hardcoded string `(idle draws: none)` without asserting `v.draw_sequence == 0` / zero draw calls during the initial idle interval (`design.md:278`).
- `native_smoke_test.odin:108` (`frame_done`) checks `submitted == finished && completed > 0` without checking `completed == submitted` (inconsistent with `check.py:340`).

### B6. Major omissions from the reviewed test matrix and closure checks

- Only 3 tests exist in `odin/resident_app` (`tray_test.odin`) and 3 in `odin/resident_app/api_test` (`public_test.odin`). Nearly the entire verification matrix in `design.md:268-272` is unimplemented (acknowledged in `implementation.md:74-78`):
  - **Routing**: no `tray_host/portable.Core` test driving `route`/`activate` with synthetic stamped rows through the production adapter.
  - **Turn conflicts**: no tests for the 5 optimistic preference edits with confirming/rejected/absent replacements, Behind + queued Open correction-before-resync, no host writes after tray Quit through Ended, or Live hook failure during pump + same-turn Open at the executor level.
  - **Lifetime & Memory**: no allocator-refusal and reverse-rollback tests (`prepare_attempt`, `Scope`/`th.Host` allocation), no reentry refusal (`g_active`) test, and no executor-level table tests for startup prefixes, unissued rollback, close during pump, direct Ended, delayed drain, stale hooks, or cleanup failures.
  - **Data & Rendering**: no tests for Ready snapshot bounds (30 days, 64 offsets, 256 sessions, all 5 `SessionRecord` string bounds, negative/nil slices), `ds.source_build` validation failures, multiline `reason` fallback, hook mapping (`h_pointer`, `h_scroll`, `h_key`, `h_focus`, `h_resize`), or zero display on idle/unchanged input.
- `check.py` omissions:
  - Does not pass `-export-dependencies:json` on `test-api-*` or verify `api_test`'s dependency closure (`design.md:263`).
  - Does not assert exact executed test counts/names from `Finished N tests` in `test-policy-*`, `test-app-*`, `test-api-*` (`design.md:272`).
  - Runs the evidence-checker negative controls (`check.py:730-758`) only in memory without recording them as manifest stages, and line 755 passes `fn(good)` without `END-OF-LOG` (unlike line 737).

### B7. Out-of-scope dirty working-tree modifications outside `odin/resident_app/` and stale documentation

- `git status -s` shows two tracked dependency files modified outside `odin/resident_app/`:
  - `odin/tray_host/portable/portable_test.odin` (mtime `Dec 16 03:24:58`, adds `#+test` and `expected_chart_bit`)
  - `odin/tray_model/proofs/OracleDriver.lean` (mtime `Dec 16 03:24:43`, replaces `line.trim` with `line.trimAscii.toString`)
- The assignment forbids editing dependencies (`Only edit odin/resident_app/`). Although timestamps (aligned with `.raven/core-check.1yrQNA4A`) and `implementation.md:124-126` indicate these may have been applied externally in the worktree, they currently appear in `git diff` against `HEAD` (`d905310`) and are the reason `pre-tray-host*` passed. Meanwhile `implementation.md:14-18, 124-126, 162-163` and `tests.md:52-55` still report the `tray_host` blocker as open, and `implementation.md:143-149` misdescribes the TLC domain/depth that actually ran. The coordinator must baseline or revert those two dependency edits so the `resident_app` diff touches only `odin/resident_app/`, and `implementation.md`/`tests.md` must reflect the current verified run.

---

## Non-Blocking Notes

1. **`admit.odin:82-85`**: `ds.source_build` returns `.Alloc` on allocation failure; `admit` maps all `ds.Error` values to `.Invalid_Snapshot` instead of returning `.Allocation` for `.Alloc`.
2. **`policy/transition.odin:522-526` / `app.odin:598-599`**: `closeout()` moves `!initialized` straight to `.Done` without setting `clean = true`, forcing `run()` to overwrite `out.severity = .Fatal; out.cleanup_complete = true` after `th.init` failure. Setting `n.clean = true` in `closeout` when `!n.initialized` removes that override.
3. **`app.odin:615-619`**: `si.begin_accessory()` returning `.Wrong_Thread` is classified as `code = .Accessory` (with `status = .Wrong_Thread`) instead of `code = .Wrong_Thread` (unlike `th.init` at line 588).
4. **Stale banners**: `check.py:22-25` still contains `STATUS: UNVERIFIED`, `implementation.md:3` still opens with `Nothing in this change has been compiled...`, and `tests.md` still cites the prior run `.raven/resident-app.17caf1eb193baf29` rather than `.raven/resident-app.8d7a0c85f14f905b`.
