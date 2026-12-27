# Implementation Plan: `plan-sysmon-tray-host`

- **planId**: `plan-sysmon-tray-host`
- **planPath**: `impl-plans/active/plan-sysmon-tray-host.md`
- **wave / dependsOn**: wave 2, `["plan-sysmon-tray-model"]`
- **designReference**: `design-docs/specs/design-system-monitor.md` §8.2 ("STRIP_MAX_W", "tray_host"), §10 ("tray_host"), D2
- **writePaths**:
  - `odin/tray_host/portable/map.odin`
  - `odin/tray_host/portable/portable_test.odin`
  - `odin/tray_host/host_test.odin`
  - `odin/tray_host/oracle/main.odin`
  - `odin/tray_host/proofs/TrayHost.lean`
  - `odin/tray_host/proofs/Eval.lean`
  - `odin/tray_host/design.md`
  - `odin/tray_host/tests.md`
  - `impl-plans/progress/plan-sysmon-tray-host.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host` (log root `L`; the only artifact root)
- **External generated root (not a repository path, so not in `writePaths`)**: `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host`. `.raven` is a symlink that resolves outside the working directory (plan-contract-validate round 1). README rule 3 and AGENTS.md authorize writing binaries inside your own `G`.
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host"]`
- **Session 3**: session-3 wave 2. The end-of-file amendment overrides outputs and gates.
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Let the host publish the two new system rows and accept the wider strip and the larger entry count produced by `plan-sysmon-tray-model`:
- `SLOT_ENTRIES` 67;
- 2x strip ≤ 3890, so 1x ≤ 1945.

The token, generation and stale-click contracts are unchanged.

## 2. Non-goals and forbidden edits

- Do not edit `odin/tray_model/*`, `vendor/gekko/*` or `odin/tray_host/host.odin`. Its arrays already size from `p.MAX_ROWS` and `p.STRIP_MAX_W`; verify that, and log it if not.
- Do not make `sep_system` "published" by id. Separators are handled by kind in the mapping, as today. Confirm this with the mapping test.
- No change to routing guards (`pending`, `published`).

## 3. Contract

In `portable/map.odin`:
- `MAX_ROWS :: 67`
- `STRIP_MAX_W :: 1945`
- `published` additionally returns true for `"system_cpu"` and `"system_mem"`.

In `proofs/TrayHost.lean`:
- `maxRows := 67`, `nativeRows := 67`. `row_capacity_limits` becomes `67 … ≤ nativeRows`; Gekko allows 128.
- Strip bounds `w1 ≤ 1945` and `w2 ≤ 3890` (still ≤ 4096).
- Update the boundary witnesses for a 67-entry input.
- `Eval.lean` follows the same constants.
- Zero `sorry`/`admit`/custom axioms.

## 4. File-level changes

- **`oracle/main.odin`**: count vectors `{0,1,2,10,64}` → add 66, 67 and 68. Width vectors `…1840,1841,1842` → add 1944, 1945 and 1946. Keep the old values too.
- **`host_test.odin:436`**: change the bound `w2 <= 3682` to `<= 3890`.
- **`portable_test.odin`**:
  - `published("system_cpu")` and `published("system_mem")` → true; `published("system_x")` → false.
  - A 67-row spec maps; 68 → `.Entries`.
  - Strip `w1 = 1945` accepted; 1946 rejected.
- **`design.md` / `tests.md`**: record the new limits and the system row IDs.

## 5. Patterns to imitate

- The existing `published` switch and prefix helpers: `portable/map.odin:198-210`.
- The capacity witnesses at `TrayHost.lean:356-416`.

## 6. Tests: situation → expected

- A mapping fixture built from a `tm.View` with system rows enabled (`tm.Input.system.rows = 0x3`, data present) → `sep_system` emitted as a separator between the vendor rows and the options; `system_cpu`/`system_mem` emitted as disabled rows; routing an activation on them → not actionable (disabled).
- Full fixture with 67 entries → accepted by `check_view` and the mapping.
- 1x strip of width 1945 → accepted; 1946 → `.Image` rejection.
- Lean and Odin oracle agreement on every vector, including the new counts and widths.

## 7. Verification (foreground; exit code and log path for each)

`G` = `.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host` (binaries). `L` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host` (logs). Run `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host`, `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host` and `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host` first (the worker creates its own `G`; see the blocked-wave round-1 amendment). Write each command's full output to `L/<step>.log`.

1. `odin check odin/tray_host -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/tray_host -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host/tray_host_test` → exit 0.
3. `odin test odin/tray_host/portable -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host/tray_host_portable_test` → exit 0.
4. Output-free proof and oracle checks. These replace `mise run verify:tray-host`, which writes `.raven/raven` plus a run directory with oleans under `.raven/`; it now runs in the Reconcile stage after wave 2, covering `Eval.lean`, the Lean/Odin oracle comparison and the replay. Run:
   - `lean odin/tray_host/proofs/TrayHost.lean` → exit 0. The file has no imports, and plain `lean` writes nothing.
   - `grep -nE "\bsorry\b|\badmit\b|^axiom" odin/tray_host/proofs/TrayHost.lean odin/tray_host/proofs/Eval.lean` → no matches.
   - `grep -n "67\|1945\|3890" odin/tray_host/proofs/Eval.lean` → the new constants are present.
   - `odin build odin/tray_host/oracle -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host/oracle` → exit 0. Add only the collection flags `odin/tray_host/check.py` uses for the oracle build if this differs.
5. `python3 -B .agents/odin-safety/check.py odin/tray_host/portable/map.odin odin/tray_host/portable/portable_test.odin odin/tray_host/host_test.odin odin/tray_host/oracle/main.odin` → exit 0. The repo-wide check runs at reconcile.

## 8. Done criteria

- The constants and `published` match §3.
- Commands 1–5 exit 0, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host/`.
- The progress log is complete.
- `mise run verify:tray-host` passes in the Reconcile stage after wave 2. A failure comes back to this plan for serial repair.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Trigger**: this wave-2 plan has not been dispatched yet, but it had the same defect that blocked wave 1. Its tests wrote under `.raven/sysmon/`, and `mise run verify:tray-host` writes `.raven/raven` and a `.raven` run directory, while `artifactRoots` was empty.
- **Decision**:
  - Declare the bounded artifact root `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host`. It is in `writePaths` and is the only `artifactRoots` entry.
  - Both test binaries, the oracle build and logs go there.
  - `mise run verify:tray-host` moves to the README Reconcile stage. It is replaced per plan by plain `lean` on `TrayHost.lean`, a `sorry`/constant grep and an oracle compile under `R`. `Eval.lean` imports `TrayHost` and needs an olean, so it is checked only by the reconcile driver.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and the §6 tests.

## Amendment 2026-12-27 (design revision 4, session 2, round 2)

- New wave-2 sibling overlap (README rule 9): this plan's `odin test odin/tray_host` compiles `odin/tray_model`, which `plan-menubar-remaining-rate` is editing in the same wave. Diagnostics that point only into that plan's files are recorded as `blocked-by-sibling plan-menubar-remaining-rate` and re-run after the join.
- `host_test.odin` keeps its legacy `v.strip.w2 <= 3682` check for its provider-only fixture. The remaining-rate change does not affect strip width.
- Evidence goes only under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host/`; `target/` is never used. Everything else is unchanged.

## Amendment 2026-12-27 (session 3, design revision 8)

Source: design revision 8 §1, §8.2, §10 and §11, accepted by Step 3 comm-000112. This section overrides any earlier text it contradicts.

- **Wave and dependencies.** Session-3 wave 2, `dependsOn: ["plan-sysmon-tray-model"]`. The wave-2 sibling is `plan-menubar-remaining-rate`, which edits `odin/tray_model` while this plan's `odin test odin/tray_host` compiles it. Its `odin/gauge_app/app` runs compile this package. Apply README rule 9 in both directions.
- **Baseline.** Nothing is started at HEAD `2406274`: `portable.STRIP_MAX_W` is 1841 and `MAX_ROWS` is 64. Read every file fresh. tray-model has already joined, so `tm.STRIP_MAX_W == 3890`, `SLOT_ENTRIES == 67` and the system row IDs exist. Confirm this with `grep -n "STRIP_MAX_W :: 3890" odin/tray_model/pixels.odin` before editing. If it is missing, stop and log `blocked-by-dependency plan-sysmon-tray-model`.
- **Contract pin** (consumed by resident-app through tray_host routing): `portable.MAX_ROWS :: 67`, `portable.STRIP_MAX_W :: 1945`, and `published(id)` also true for exactly `"system_cpu"` and `"system_mem"`. Separators stay kind-routed, so `sep_system` is not in `published`.
- **Pitfalls.**
  - Do not change `host.odin`. Its arrays size from `p.MAX_ROWS`/`p.STRIP_MAX_W`; confirm by grep and log the result.
  - Keep the old oracle vectors and add 66/67/68 and 1944/1945/1946.
  - `host_test.odin:436` (`w2 <= 3682`): the session-2 amendment says to keep the legacy check for the provider-only fixture. Add a separate system-items assertion `w2 <= 3890` rather than loosening the legacy one.
  - `TrayHost.lean` must keep zero `sorry`/`admit`/axioms.
- **Outputs (README rule 3).** `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host` holds the test binaries and the oracle. `L = tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host` holds the logs.
- **Verification (complete list):** §7 commands 1–5 as rewritten above, plus:
  6. `grep -n "MAX_ROWS *:: *67\|STRIP_MAX_W *:: *1945" odin/tray_host/portable/map.odin` → two matches.
  7. `grep -n '"system_cpu"\|"system_mem"' odin/tray_host/portable/map.odin` → both present.

  Record the exit status and log path of each in the progress log.
- **Reconcile after wave 2 (not run by the worker):** `mise run verify:tray-host` (`Eval.lean`, Lean/Odin oracle comparison, replay; `odin/tray_host/check.py` already passes `-debug -o:none` from `check_modes.select`) and the `deps.py` gate `tray_host`. A failure comes back here.
- **Non-goals added:** no `odin/tray_host/check.py` edit (its modes are already explicit; design §10); no `mise.toml` edit; no `odin/tray_model` edit.
- **Done criteria (mechanical):** commands 1–7 meet their expectations; the progress log is complete; nothing outside `writePaths` changed; nothing is staged.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Scope**: session 3, comm-000128. This is separate from the session-1 round-1 amendment above.
- **Applied preventively** (comm-000128): before its first odin command, the worker runs `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host`, then `test -d` on the same path → exit 0. A missing `G` is never a stop condition. The `STRIP_MAX_W :: 3890` dependency check still applies.
- **Fallback (only if `mkdir -p G` exits nonzero):** `G' = tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-host/bin`. Substitute it in every `-out:`, including the oracle binary. Record `generated-root-fallback: <exit status>` in the progress log and continue. Reconcile reruns the gates with the real `G`.
- **Unchanged:** ownership, `dependsOn: [plan-sysmon-tray-model]`, tests and done criteria.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 2; session 6)

This plan is archive-only and its code is unchanged. The `afterWave1` step 0c recheck (`acceptedDependencies[plan-sysmon-tray-host].recheck` in the dispatch manifest) is now 16 commands. A single threaded `odin test odin/tray_host` failed 10/16 with `Wrong_Thread`. The new commands mirror `odin/tray_host/check.py` `native_tests` with `-o:none`:
- `worker_rejection` with `ODIN_TEST_INLINE=false`;
- each of the 12 main-thread scenarios alone, with `INLINE=true` and `THREADS=1`;
- the 3 pure tests together.

The recheck still covers 16/16 host and 14/14 portable. No test is edited or skipped. See `plan-sysmon-wave1-closeout.md` §9.
