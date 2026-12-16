# Review: `odin/resident_app`

## Verdict

**APPROVED** (`approved: true`)

Audited the full working-tree diff (`git status --short` shows only untracked `odin/resident_app/` against `HEAD` `7e8fb7d`, with empty `git diff`), all source, test, proof, model, replay, consumer, and gate files under `odin/resident_app/`, the reviewed design (`odin/resident_app/design.md` and `odin/resident_app/design-review.md`), dependency interfaces (`odin/tray_host/portable/host.odin`), and the fresh verification run logged in `.raven/resident-app-workflow.log` and `.raven/resident-app.3c908e1945a61b25/{manifest.json,logs/*}`.

All prior blocking findings (**B1.1–B1.4** and unit tests for the four **B3** executor fixes) are resolved, `MIN_TESTS` in `check.py` has been raised to match the full suite (`21` policy / `34` app / `3` API), and all `76/76` stages in `.raven/resident-app.3c908e1945a61b25` ran fresh after the latest edit (`09:19:42` → run `09:19:57`–`09:59:50`, `2394.7s`), exited with expected codes, ended in `END-OF-LOG`, and produced `VERDICT PASS` with zero problems and zero false-positive negative controls.

---

## Fresh Verification Evidence Checked

- **Working-tree scope**: `git status --short` shows only `?? odin/resident_app/` against `HEAD` `7e8fb7d`; `git diff --stat` is empty. No tracked dependency or submodule files are modified. Every test-only Odin file under `odin/resident_app/` begins with `#+test` on line 1.
- **Workflow log**: `.raven/resident-app-workflow.log` (`tests/ui_boundary.py` exit 0; `odin/resident_app/check.py` exit 0; `VERDICT PASS`).
- **Run manifest**: `.raven/resident-app.3c908e1945a61b25/manifest.json` (`verdict: "PASS"`, `76/76` stages `ok: true`, `problems: []`, all 76 stage logs verified present and ending with `END-OF-LOG`; pinned tools: Odin `dev-2026-12-nightly:709b1cf`, Quint `0.35.0`, Lean `4.36.0`, mise `2026.11.12`).
- **Prerequisites & vet/check**: `pre-tray-host`, `pre-tray-host-portable`, `pre-tray-host-consumer`, `check-resident-app`, `check-policy`, and `ui-boundary` all exited 0 with `-vet` on owned packages.
- **Unit & external API suites (debug and speed, inline, memory tracking + fail-on-bad-memory)**:
  - `test-policy-{debug,speed}`: `21` tests passed (`MIN_TESTS["policy"] == 21`).
  - `test-app-{debug,speed}`: `34` tests passed (`MIN_TESTS["app"] == 34`).
  - `test-api-{debug,speed}`: `3` tests passed (`MIN_TESTS["api"] == 3`).
- **Dependency closures & public surface**:
  - `deps-{policy,resident_app,consumer}` and `closure-{policy,resident_app,consumer}` verified exact project directory sets: `policy` imports only `odin/resident_app/policy`; `resident_app` and `consumer` include only the expected production packages and exclude `quint-odin`, `replay`, and `api_test`; `replay` imports only `policy`, `replay`, and root `quint-odin`; `api_test` excludes `consumer` and `replay`.
  - Static symbol audit confirmed `run` is the sole exported procedure of `package resident_app` alongside public vocabulary types/constants in `types.odin`. `probe-public-api`, all 15 `probe-private-*` controls, and `probe-absence` (confirming `test_refuse_init_serial`, `test_scope`, and `test_scene_total` are undeclared in production builds) all passed with exact expected diagnostics.
- **Lean proofs, axiom audit & executable vectors**:
  - `lean-prove` (472.5s), `lean-olean` (448.2s), `lean-audit` (225.9s: `1091 declarations, 544 theorems, only propext/Classical.choice/Quot.sound`, zero `sorry`/extra axioms), and `lean-vectors` (`76099` cases, `44614` zero-effect, all matched by `replay_lean_vectors`) passed.
- **Quint & TLC**:
  - `quint-typecheck`, `quint-directed` (16 passing), `quint-directed-near` (`nearLimitTest`), `quint-random-{7,20261216,near}` (non-vacuous: normal `open=8, retire=4, release=4` over 610 states; near `open=3, retire=3, release=3` over 205 states), `quint-tlc-near` (`2,941,922` states generated, `850,093` distinct, depth 45, 0 states left, 0 violations), and `replay_quint_itf` (`32` traces, `1127` steps, `open=28, notify=33, retire=16, release=14, invalidate=5, rollback=1, resync=2`) passed.
- **Consumer & native smoke**:
  - `consumer-{debug,speed}` built cleanly and `consumer-run-{debug,speed}` (`--once`) exited 0 (`severity=Clean opens=0 ended=0 intents=0 pumps=1 cleanup_complete=true`, zero leaks/bad frees under `mem.Tracking_Allocator`).
  - `smoke-baseline`: separate foreground process with `RESIDENT_SMOKE=baseline`; `severity=Clean, attaches=1, detach_attempts=1, opens=2, ended=2, releases=2, serial=2, released=2, cleanup_complete=true, pumps=11, polls=11, idle_views=7, idle_draws=0, pumps_idle=7, pumps_live=4`; attempt 1 settled frame (`submitted=finished=completed=1, failed=0, total=175`), duplicate open coalesced, clean `Requested` close + release, idle replacement (`installed_revision=4 > 1`, same `lifetime=1, slot=0`), attempt 2 settled frame with updated scene (`total=526 != 175`), clean quit and single detach.
  - `smoke-recovery`: separate foreground process with `RESIDENT_SMOKE=recovery`; injected `host_on_init` refusal on attempt 1 (`failure=Init_Rejected reason=Failure init_calls=1 accepted_inits=0 draw_calls=0 close_calls=0`), release, recovery open on attempt 2 (`live_recovered`, settled frame `submitted=finished=completed=1, failed=0, total=175`), clean quit and detach (`severity=Recovered, first_error=Window, terminal=None, cleanup_complete=true`).
  - Injected commands, snapshot replacements, and init refusal are explicitly labelled `source=injected`, separated from `source=native`, `source=adapter`, and `source=driver` observations.
- **Negative controls (no false positives)**:
  - `ctl-pristine` (exit 0) reproduced the passing baseline.
  - `ctl-stale-routing` (op `Ended`), `ctl-release-before-ended` (op `Released`), and `ctl-quit-dominance` (op `Decide`) each exited 1 and were caught by **both** `replay_lean_vectors` and `replay_quint_itf` at the exact expected operations/fields.
  - `ctl-theorem` exited 1 at `Verified.lean:526:90` (`unsolved goals ⊢ False`); `ctl-vector` exited 1 at `vector lifecycle.0 ... op Init: state field serial expected 4294967296 actual 0`.
  - All 13 `ctl-evidence-*` controls (`12` baseline + `1` recovery) rejected the mutated passing evidence with the exact expected checker diagnostic.

---

## Resolution of Prior Review Findings

1. **Prior B1.1 — Routing (`design.md:268`)**: **Resolved & verified.** `tray_routing_test.odin` drives a real heap-backed `portable.Core` (`tm.init`, `tm.update`, `refresh_desired`, `begin_publication`, `commit_attach`, `route`, `activate`, `snapshot`) through `host_class`, `policy_intent`, `tray_intent`, `external_intent`, and `policy.step`. Covers all enabled actions across both open/closed states (every non-`None` `tm.Intent_Kind` verified, `covered >= 20`, no repeated notification, duplicate stale delivery after revision advance), all `portable.route` rejection classes (`Stale_Handle`, `Stale_Revision`, `Foreign_Instance`, `Stale_Generation`, `Disabled`, `Unknown` including separators and out-of-range IDs, `Closed`), synthetic overflow failure vs sticky overflow bit, and failed replacement (`.Native_Error` at `.Replace` with `.Behind`) followed by stale rejection and single resync. Synthetic rows are explicitly distinguished from native polls.
2. **Prior B1.2 — Turn conflicts (`design.md:269`)**: **Resolved & verified.** `policy/matrix_test.odin` covers all 5 optimistic preference edits (`ClearRefreshOverride`, `SetShowCost`, `SetBudgetDisplay`, `SetPieMask`, `SetRatioMask`) across confirming, rejected, and absent replacements (verifying a single authoritative write), `Behind` + queued `Open` (correction before resync, no resync when correction succeeds, single resync when still behind, protocol fault on persistent behind), tray `Quit` suppressing all host/scene writes through `Ended` and release, and live hook failure + same-turn `Open` (`s.phase == .Closing`, `s.pending_open == true`, `!e.apply`, `e.reply == .Close`).
3. **Prior B1.3 — Lifetime, Executor & Memory (`design.md:270, 272`) and B3 fixes**: **Resolved & verified.**
   - `executor_test.odin` adds 11 headless tests covering `run()` Scope and `th.Host` allocation refusal (`Refusing` + `Tracking_Allocator`, `g_active == 0`, zero leaks), single rollback counting on `do_prepare` failure (B3.1), `close_scope` rollback of unissued `.Preparing` attempts (B3.2), `finalize` severity precedence (`Incomplete > Fatal > Recovered > Clean`), `do_next` stale `Open`/`Close` stamp rejections (B3.3), `release_attempt` draw accumulation and `counter_overflow` saturation (B3.4 + prior non-blocking note 1), `drain_hooks` deduplication, `offer` rejection/cancellation, `answer` dispositions, `handle_ended` stale/duplicate guards, and `begin_idle` release + saved turn.
   - `policy/matrix_test.odin` adds policy table tests for `Quit` in every non-`Done` phase, `Return` with an outstanding loan (quarantine without release), unissued rollback on `Close`/`Quit`/`Return` during `Preparing`, and `Invalidated` cleanup failure combinations.
4. **Prior B1.4 — Data and rendering (`design.md:271`)**: **Resolved & verified.** `content_test.odin` verifies `apply_content` across `Loading`, `Error` (including multiline fallback to `ds.DEFAULT_REASON`), and `Ready` with distinct `ds.query_view` totals while preserving `Attempt`/`Scene` identity and rejecting invalid replacements without clobbering the prior scene, plus `h_key` `Command+Q` (non-repeat accepted, repeat declined) and all 6 `win.Pointer_Kind` mappings without spurious redraws.

---

## Non-Blocking Notes

1. **Pre-verify status notes in `implementation.md` and `tests.md`**: Both files record the earlier sandboxed implement/test turns where accessory/display access was unavailable; the coordinator `verify` step subsequently ran `.raven/resident-app.3c908e1945a61b25` (`VERDICT PASS`, `76/76` stages) after all edits.
2. **Documentation & probe completeness (minor)**: `ownership.md:34-36` does not list the pre-pump `drain_hooks` flush (`app.odin:469`). `PRIVATE_SYMBOLS` in `check.py:353-358` checks the original 15 package-private symbols; the executor helpers widened to `@(private = "package")` in `app.odin` for unit testing are confirmed non-exported in source (`@(private = "package")`), though not yet added to `PRIVATE_SYMBOLS`.
3. **Upstream dependency capability limits (reported, not invented)**: As documented in `implementation.md`, `tests.md`, and `native_smoke_test.odin`, the checked-in `tray_host`/`gekko` interfaces do not expose a native menu-selection injector, accessory end operation, red-button simulator, or physical compositor visibility receipt. Proof, bounded exploration, executable replay, synthetic headless tests, and native smoke observations are cleanly reported separately.
