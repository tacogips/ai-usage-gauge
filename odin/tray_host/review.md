# Gauge Tray Host Review

## Verdict

**REJECTED**

Audited the full diff (`odin/tray_host/` against `odin/tray_model/`, `vendor/gekko/status_item/` including `media/design.md`, and approved `odin/tray_host/design.md`) and the fresh verification log `.raven/tray-host-check.log` plus run manifest `.raven/tray-host.2d4a9b77a3dd/manifest.json` and stage logs.

No implementation edits touched files outside `odin/tray_host/` (only coordinator-supplied `vendor/gekko/` media updates and `.riela/workflows/tray-host/` remain outside `odin/tray_host/`). The fresh run `.raven/tray-host.2d4a9b77a3dd` (`Dec 16 02:27`, after the `01:48–01:51` edits) passed all 80 currently implemented stages (`passed: true`, exit `0`) with zero leaks, crashes, or signal false positives. However, defects remain in the new prepare/finish wiring, and the bulk of required tests, Lean theorems/oracle coverage, Quint model/replay requirements, boundary/visibility/linkage gates, isolation guarantees, and negative controls from the task brief and approved `design.md` remain unimplemented (also acknowledged in `odin/tray_host/implementation.md:41-49`).

---

## Verified Progress Since Prior Review

- **Fresh run covers current sources:** `.raven/tray-host.2d4a9b77a3dd` ran after all edits: `portable-test-debug`/`-speed` (12 tests), 10 native host tests × 2 modes, `consumer-run-debug`/`-speed`, `replay-clean` (117 traces, 6,233 states, 6,116 ops, 338 granted, 1,385 rejected), `oracle-compare` (5,132 cases), and all currently implemented tamper, mutation, and oracle controls passed cleanly.
- **Partial Finding 1 progress (`portable/host.odin`, `portable/portable_test.odin`):** Added `Core.pending` (`Pending`: `None`, `Attach`, `Replace`, `Detach`), `prepare_detach`, `abandon_pending`, pending checks in `begin_publication`/`route`/`activate`, and unit test `pending_operation_is_single_use`.
- **Partial Finding 2 progress (`portable/portable_test.odin`, `consumer/main.odin`):** `all_actions_route_once` now exercises `"ratio_budget"` and opposite directions for `show_cost`, `cost_only`, and `login_enabled`, asserting `SetBudgetDisplay` `flag` and `SetPieMask`/`SetRatioMask` `mask`. `consumer/main.odin` now asserts attach `revision == lifetime`, `+1` revision increment with unchanged lifetime and new generation on `update_b`, zero-work unchanged update and clean `resync`, and distinct lifetime on `reattach`.
- **Partial Finding 5 progress (`check.py`):** Stale `_apalache-out/` was removed from repository root, `check.py:564-565` fails if it reappears, and `check.py:188-194` enforces exact milestone sequence equality (marking `rec["status"] = "BAD_MILESTONES"` on mismatch).

---

## Blocking Findings

### 1. Incomplete and unchecked prepare/finish contract (`portable/host.odin`, `host.odin`, `replay/main.odin`, `oracle/main.odin`)
- **Ignored commit return values:** `host.odin:233, 247`, `replay/main.odin:154, 171`, and `oracle/main.odin:142` discard the `bool` returned by `p.commit_attach` / `p.commit_replace`. In `host.odin:249`, `publish` unconditionally sets `rep.publication_committed = true` and returns `true` even if commit returns `false`.
- **Unenforced state and mutation guards (`design.md:124`):**
  - `refresh_desired` (`portable/host.odin:166`) does not reject `c.pending != .None`, allowing intervening desired-state mutation while an operation is pending.
  - `begin_publication` (`portable/host.odin:185`) does not validate `c.attached == replacing` or bind the prepared view token so commit verifies it matches; `commit_attach` (`portable/host.odin:232`) does not reject `lifetime == 0` or `c.attached`.
  - `drop_installed` (`portable/host.odin:258`) accepts any `Pending` state silently instead of requiring `c.pending == .Detach` for normal detach completion separately from `Lost_Ownership` teardown.

### 2. Incomplete action, mapping, attached native lifecycle/fault-injection, cost, and consumer tests (`portable/portable_test.odin`, `host_test.odin`, `consumer/main.odin`)
- **Action-coverage gaps (`portable/portable_test.odin:322-441`):**
  - Lines 397-401 only compare `cost_only` and `ratio_budget` `rep.intent.mask` against each other (`coupled_mask`), never asserting the expected mask value (`inp.ratio_mask &~ tm.BUDGET_BIT` vs `inp.ratio_mask | tm.BUDGET_BIT`).
  - Still omits negative actionability cases (`design.md:106,183`): disabled last pie, approval-blocked `launch_at_login`, and `use_default_refresh` without override.
- **Missing portable lifetime & boundary tests (`portable/portable_test.odin`, `design.md:182-183`):**
  - Still missing: caller-input poisoning after return, repeated model bank/slot cycling before routing/resync, row-movement / same-numeric-ID reuse across publications, and `tm.GenerationExhausted` propagation probe.
  - `check_view_rejections` still omits non-nil empty pixels, `> 9` gauges, trailing/adjacent/flag-set/non-absent-image separators, enabled `.Gauge`, negative lengths, and overflowing pointer spans.
- **Mapping test omissions (`host_test.odin:277-331`, `design.md:182`):**
  - Still omits empty title/tooltip clears, 15,950-byte and 16,384-byte multibyte tooltips through `map_spec`, unavailable gauge bars, `approval_required` row, disabled checked rows, and closed-view mapping.
- **Missing attached native lifecycle, fault-injection, and cost tests (`host_test.odin`, `design.md:178,182-184`):**
  - Still zero attached native tests (each inline native test already runs in its own fresh process where `si.begin_accessory()` can be called just like `consumer/main.odin`).
  - Missing: failed replacement (`si.update` refusal) on an attached host, `resync` (behind -> synced and clean zero-work `resync`), `invalidate` refusal leaving `Closing` + `invalidate` retry completing cleanup, rapid `A -> B -> A` updates, `detach` refusal + recovery, `detach` & `reattach`, `take_overflow` and `poll` refusals, genuine `Invalid_Handle` (`Lost_Ownership`) via explicit `si.detach` of a test-owned item in a private fixture (outside and inside `invalidate`), `Misaligned` pointer guard, `Closed` before `Nil_Input` guard precedence on `update`, failing-allocator test for caller `new(Host)` asserting zero init/native calls, allocation-count and native-call-count assertions proving zero host allocations and zero native work on unchanged updates and clean `resync`, and malformed staging rejected by real Gekko.
- **Consumer fixture gap (`consumer/main.odin:17-30`, `design.md:185`):**
  - `fixture()` still passes zero providers/vendors (`response_present = false`), so real Gekko never receives `Row.images` (Gauge bars) or a long tooltip in `consumer-run-*`.

### 3. Incomplete Lean proof obligations and differential oracle (`proofs/TrayHost.lean`, `proofs/Eval.lean`, `oracle/main.odin`, `check.py`)
- **Missing Lean theorems (`design.md:141-146`):**
  - Layout/numbering: no list-level mapping theorem (length/order preservation, no joins, distinct nonzero IDs exactly for nonseparators) and no warning-text byte-bound theorem (`9 + 4096 + 5 * (1 + 9 + 256 + 2 + 16 + 2048 + 1 + 1) ≤ 16384`).
  - Paired media: only proves 4-Nat `stripOk`/`gaugeOk`; omits canonical absence, `template` flag, `stride1`/`stride2`, buffer lengths, signed-invalid lengths, nil pointers, missing-sibling rejection, and u32/u64 representability.
  - Publication: omits optional binding `B`, attach initialization from nonzero lifetime, preservation on refusal/no-op, removal on detach/lost ownership, and induction over arbitrary sequences of successful replacements.
  - Routing: omits separate stale-slot, stale-lifetime, stale-revision, foreign-instance, stale-generation, unknown, and disabled rejection lemmas, failed-publication post-generation rejection, `resync` non-delivery, and single-intent preservation across display failure.
- **Oracle & proof-gate gaps (`oracle/main.odin`, `proofs/Eval.lean`, `check.py`, `design.md:148`):**
  - `oracle` is built/run in `-debug` only (`check.py:383`, missing `-o:speed`).
  - `oracle/main.odin` never exercises closed-model verdict `5` (`check.py:349` skips `"5"`), `image_absent`, malformed strides/lengths/nil/template, full row lists, emitted scale bits, `commit_attach`/`drop_installed`, or u32/u64 geometry extremes.
  - `check.py:212-218, 354-368` does not verify named theorem inventory, `.olean` file existence on disk, axiom-audit output (`axiom audit ok` / no `sorry`), or `-DwarningAsError=true` on `Eval.lean`.

### 4. Reduced Quint model and incomplete replay gate (`model/host.qnt`, `replay/main.odin`, `check.py`)
- **Omitted state-machine behavior (`model/host.qnt`, `design.md:152-167`):**
  - Still hardcodes one slot (`0`), fixed lifetime `1` reused across detach/reattach, fixed instance, and `MAX_REV = 3, MAX_GEN = 3`.
  - Still omits `closed`/`quit` (`closed` at line 17 is never set), `overflow`, `Lost_Ownership`, `Revision_Exhausted` (`MAX_REV = 16` with `REV_BASE = max(u64) - 16` lift), rejected model updates, stale handle (wrong slot/lifetime), foreign instance, disabled/unknown/separator IDs, rapid `A -> B -> A` reversal, and post-update/post-action publication.
  - `tlcStep` still caps depth at `turns < 5` instead of `6` (`host.qnt:99`), and `check.py:271-277` does not verify TLC distinct-state/completed-exploration counts.
- **Replay omissions (`replay/main.odin`, `check.py`, `design.md:126,134,168`):**
  - `replay/main.odin` still does not import pinned `vendor/raven/quint-odin`.
  - `check.py:300-303` replays random and witness traces in `-o:speed` only (not both debug and speed modes) and does not report random vs directed coverage separately.

### 5. Incomplete isolation, missing package-closure/visibility/linkage gates, missing negative controls, and checker gaps (`check.py`)
- **Incomplete run isolation (`design.md:192`):**
  - `deps.py` (`check.py:201-209`) and `.raven/raven lean prove`/`lean olean` (`check.py:217-218, 364-365`) still run with `cwd=ROOT` instead of staged snapshots under `RUN`; `lean-prove` wrote to `ROOT/.raven/audit` during run `2d4a9b77a3dd` (`Dec 16 02:08`).
- **Missing boundary, linkage, and visibility gates (`design.md:130-135`):**
  - Missing `deps.py` closure check for `odin/tray_host/consumer`.
  - Missing `--forbid` rules for `vendor/gekko/{window,metal,ui,bridge}`, `vendor/raven` (except `vendor/raven/quint-odin` for `replay`), root `cli`/`ir`/`lean-odin`/`quint-odin`, and exact directory membership excluding `odin/tray_host` from `portable`/`replay`/`oracle`.
  - Missing `otool` linked-library cross-check.
  - Missing external importing visibility probes rejecting `th.Impl`, `th.impl`, `th.before_call`, `th.map_spec`, `h.model`, and `h.binding`.
- **Missing required negative controls (`design.md:188`):**
  - No pristine baseline reproduction inside each staged mutant tree (and no compiler path/digest verification excluding the original host).
  - Missing controls: false-bound Lean theorem, second-scale omission (`mapping.odin`), tooltip clipping, advancing `B` on failed publication, and lost intent on display error.
- **Checker hardening and cleanup (`check.py` and sources):**
  - `native_tests()` (`check.py:161-177`) still combines compilation and execution under `BUILD_TIMEOUT` (300 s) instead of enforcing `NATIVE_TIMEOUT` (30 s) separately on native test execution.
  - `expect_tests()` (`check.py:107-114, 153`) still checks `>= 11` (stale against 12 portable tests) rather than exact executed test names.
  - `mutation_controls()` (`check.py:531-533`) runs `control-*-test` with default `BUILD_TIMEOUT` (300 s) instead of `PORTABLE_TIMEOUT` even though debug mutant tests already take up to 177 s.
  - `manifest.json` omits tool versions, dependency revisions, and before/after source hashes (`design.md:192`).
  - Stale `UNVERIFIED` comments remain in `check.py`, `host_test.odin`, `portable_test.odin`, `consumer/main.odin`, `TrayHost.lean`, `Eval.lean`, `host.qnt`, `replay/main.odin`, and `oracle/main.odin`.
