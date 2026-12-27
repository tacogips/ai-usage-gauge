# Implementation Plan: `plan-sysmon-tray-model`

- **planId**: `plan-sysmon-tray-model`
- **planPath**: `impl-plans/active/plan-sysmon-tray-model.md`
- **wave / dependsOn**: session-3 wave 1, `[]` (committed plans only). Wave-1 sibling: `plan-sysmon-dashboard-panel`.
- **designReference**: `design-docs/specs/design-system-monitor.md` revision 8 §1 (HEAD `2406274` baseline), §8.1, §8.2, §10 ("tray_model", output roots), §11 (revision 5–8 deltas), D2, D3, D17; user-QA Q2
- **Session 3 supersedes the paths below**: see "Amendment 2026-12-27 (session 3, design revision 8)" at the end. Outputs go to `G` and `L`, not to the old tmp-only root.
- **writePaths**:
  - `odin/tray_model/types.odin`
  - `odin/tray_model/model.odin`
  - `odin/tray_model/project.odin`
  - `odin/tray_model/pixels.odin`
  - `odin/tray_model/system.odin`
  - `odin/tray_model/system_test.odin`
  - `odin/tray_model/model_more_test.odin` (amendment round 2)
  - `odin/tray_model/proofs/TrayModel.lean`
  - `odin/tray_model/check.py`
  - `odin/tray_model/design.md`
  - `odin/tray_model/tests.md`
  - `impl-plans/progress/plan-sysmon-tray-model.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` (log root `L`; the only artifact root)
- **External generated root (not a repository path, so not in `writePaths`)**: `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model`. `.raven` is a symlink that resolves outside the working directory (plan-contract-validate round 1). README rule 3 and AGENTS.md authorize writing binaries and closure exports inside your own `G`.
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model"]`
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Let the tray projection show CPU and Memory strip items (procedural icon plus an optional `NN%` label) and up to three popover rows (`sep_system`, `system_cpu`, `system_mem`). They are driven by a new plain field `Input.system: System_Input`.

`tray_model` must **not** import `sys_metrics`. `resident_app` converts frames into this plain struct (`plan-sysmon-resident-app`). The zero value must leave every existing projection byte-identical, including pinned hashes, oracle vectors and Quint replay.

## 2. Non-goals and forbidden edits

- No new `Change` bit, no new `Intent_Kind`, no Quint model change (`odin/tray_model/model/tray_model.qnt` stays as is).
- No import of `odin/sys_metrics`.
- Do not touch `odin/tray_host/*`; that is `plan-sysmon-tray-host`.
- Do not touch `masks.gen.odin` or the generator under `tools/`. System masks are built procedurally at init (design §8.2).
- `project.odin` is 977 lines. Add at most about 15 lines there (calls and the constant). All system logic goes in `system.odin`.

## 3. Contract (exact; `plan-sysmon-resident-app` depends on it)

In `types.odin`:
```
System_Input :: struct {
	cpu_present: bool, cpu_pct, cpu_user_pct, cpu_system_pct, cpu_idle_pct: u8,
	mem_present: bool, mem_used, mem_total: u64,
	swap_present: bool, swap_used, swap_total: u64,
	strip: u8, // bit0 CPU icon, bit1 CPU value, bit2 Memory icon, bit3 Memory value
	rows:  u8, // bit0 CPU row, bit1 Memory row
}
```
- Add `system: System_Input` as the last field of `Input`.
- Export `SYSTEM_STRIP_MASK :: u8(0xF)`, `SYSTEM_ROWS_MASK :: u8(0x3)` and `SYSTEM_MEM_MAX :: u64(1) << 50`.
- Export `system_input_valid :: proc(s: System_Input) -> bool` from `system.odin`. resident_app calls it before submitting.
- Row IDs are exactly `"sep_system"`, `"system_cpu"` and `"system_mem"`.

## 4. File-level changes

- **`model.odin`**: `valid_input` additionally requires `system_input_valid(inp.system)`. On failure it returns the existing `InvalidInput` as a unit. Payloads marked absent are not checked.
- **`pixels.odin`**:
  - `STRIP_MAX_W :: 3890`.
  - Extend `StripKey` with a trailing `system: [2]System_Strip_Item`, where each item has `show_icon`, `has_data`, `pct: u8`, `has_label`, `label_len` and `label: [4]u8`. Keep `items` and its ordering untouched.
  - `strip_width` and `render_strip` lay out drawable system items after the chart items, using the existing `STRIP_ICON_GAP` (14 px). Item width = 36 (icon) + (6 + 12·len if label).
  - Icon: `artwork_render(&sys_art[k], has_data, f64(pct)/100, …)`. Missing data draws the existing slash via `has=false`.
  - Label glyphs use `draw_glyph`, as for chart labels.
- **`system.odin`** (new):
  - **Masks.** `@(private) sys_art: [2]Artwork`, built once from integer-rectangle solid masks with `artwork_build`:
    - CPU: an 18×18 body at [9,27)² plus three 2×5 pins per side at offsets 12/17/22.
    - Memory: a board at [3,33)×[10,24) plus seven 2×5 contacts at x = 5+4k.
    - Build lazily inside the model's init path. Copy the `artwork_static` pattern (`pixels.odin:133`); no allocation.
  - `system_input_valid`:
    - every percentage ≤ 100;
    - `strip &~ 0xF == 0` and `rows &~ 0x3 == 0`;
    - if `mem_present`: `0 < mem_total ≤ 2^50` and `mem_used ≤ mem_total`;
    - if `swap_present`: `swap_used ≤ swap_total ≤ 2^50`.
  - `system_key(inp: ^Input, key: ^StripKey)`:
    - item k is drawable iff its icon bit or value bit is set (a value implies the icon);
    - the label is `NN%` only when the value bit is set and data is present.
    - Called from `build_key` (`project.odin:523`).
  - `add_system_rows(b: ^Builder, inp: ^Input)` emits rows only for set row bits:
    - `sep_system` (Separator), then `system_cpu` and/or `system_mem` (disabled Text rows, `Meta{comp = .Vendor}`).
    - Called in `render` immediately before `add_entry(&b, "sep_options", …)` (`project.odin:858`).
  - Labels (design §8.2, ≤ `SYSTEM_LABEL_MAX :: 128` bytes, a `@(private)` constant in `system.odin`; compose each label in a `[SYSTEM_LABEL_MAX]u8` `Pool` and require `p.ok` before copying it into the slot pool):
    - CPU: `CPU 23%  ·  user 15%  sys 8%  idle 77%`, or `CPU —` when absent.
    - Memory: `Memory 11.2 / 32.0 GB (35%)  ·  swap 0.5 / 2.0 GB`, or `…  ·  swap n/a` when swap is absent, or `Memory —` when memory is absent.
    - GB = GiB tenths `(bytes*10 + 2^29) >> 30` computed in `u128`. Percent = `(used*100 + total/2)/total`.
    - Use the existing pool writers (`pool_bytes`, `pool_u128`).
- **`project.odin`**:
  - `SLOT_ENTRIES :: 67`.
  - The two call sites above.
  - Confirm the pool size stays ≤ 32,768 (design revision 4: ≤ 26,280 with 128-byte labels) and update the pool constant only if the existing static assert requires it.
- **`proofs/TrayModel.lean`**: the strip-width theorem near line 164 ("Twelve items … fit 3682") gains the two system items: `3682 + 2*(14+36+6+48) = 3890`. Keep zero `sorry`/`admit`/axioms.
- **`check.py`**: in the `deps-py` stage for `consumer` (around line 1263), add `"--forbid", "odin/sys_metrics"`.
- **`design.md` / `tests.md`**:
  - Document `System_Input`, the row IDs and the 67-entry capacity.
  - Document that `.VendorRows` now means "vendor and system status rows".
  - Document the equality rule: projected output decides the generation.

## 5. Patterns to imitate

- Row emission: the vendor gauge/reset rows in `project.odin:820-856` (`add_entry`, `pool_str`, `pool_id`, `Meta{comp=.Vendor}`).
- Strip items and labels: `strip_item_width`/`render_strip` in `pixels.odin:347-456`, and `draw_glyph`.
- Change classification: `comp_equal`/`slot_diff` in `model.odin:381-430`. System rows reuse the Vendor comp and system strip fields live in `StripKey`, so no new comparison code should be needed. Verify this with tests.

## 6. Pitfalls

- A zero `System_Input` must not create entries, change width or alter `StripKey` equality. Run the pinned-hash and oracle tests unchanged.
- The pie normalization that guarantees a drawable chart item must stay as it is. System items only append; never rely on them for the never-empty strip.
- Do not compare raw `u64` byte counts for dirtiness. Only the rendered label text matters: `11.2 → 11.3 GB` at the same 35 % must dirty `.VendorRows`, while byte changes that render identically must not change the generation.
- `label: [4]u8`: `100%` is 4 glyphs. Never write past it.
- Validation must reject an out-of-range field even when its row or strip bit is off, but only for payloads marked present.
- Multiply GiB tenths in `u128`, because `bytes*10` can overflow `u64` near `2^60`.

## 7. Tests (`system_test.odin`): situation → expected

- zero `System_Input` on the existing fixtures → identical entries, strip bytes and generation (compare against current pinned hashes and fixtures).
- strip bits 0x1, 0x2, 0x3, 0x4, 0x8, 0xF with data → widths match the formula; CPU comes before Memory; 14 px gap; the 1x image equals the 2×2 reduction of the 2x image.
- value bit set with data absent → icon with slash, no label.
- mask tables: CPU and Memory solid masks equal independent 36-row ASCII literal tables written in the test.
- rows 0x3 → entries `sep_system`, `system_cpu`, `system_mem` appear immediately before `sep_options`; rows 0 → none.
- labels: CPU 23/15/8/77; Memory 11.2/32.0 GB 35 % with swap 0.5/2.0; swap absent → `swap n/a`; memory absent → `Memory —`. The worst-case memory label (mem and swap totals and used = `2^50`) is exactly 73 bytes: `Memory 1048576.0 / 1048576.0 GB (100%)  ·  swap 1048576.0 / 1048576.0 GB`. The worst-case CPU label `CPU 100%  ·  user 100%  sys 100%  idle 100%` is exactly 44 bytes. Both are `≤ SYSTEM_LABEL_MAX` (128).
- strip width (`model_more_test.odin`, the assertions near line 1100): the 12-chart maximum keeps `w == 3682` (legacy width); the old `w == STRIP_MAX_W` becomes `w <= STRIP_MAX_W`. Add a case with the 12 chart items plus both system items with 4-glyph labels (`100%`) → `w == STRIP_MAX_W` and `STRIP_MAX_W == 3890`. Keep the `out2`/`out1` buffers sized by `STRIP_MAX_W`.
- validation: pct 101 → `InvalidInput`; `strip = 0x10` → `InvalidInput`; `mem_used > mem_total` with `mem_present` → `InvalidInput`; the same values with `mem_present = false` → accepted.
- equality:
  - identical input twice → no generation change;
  - same memory % with 11.2 → 11.3 GB → `.VendorRows` only;
  - swap tenths change → `.VendorRows`;
  - strip pct change → `.StripKey`;
  - row bit 0 → 1 → `.Structure`.
- capacity: a fixture that fills 64 existing entries plus the 3 system rows → 67 entries, no `CapacityExceeded`.
- never empty: every pie mask × strip mask 0..15 gives strip width ≥ 1.

## 8. Verification (foreground; exit code and log path for each)

`G` = `.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` (binaries and closure exports; Reconcile already created it). `L` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` (logs). Run `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` first, and write each command's full output to `L/<step>.log`.

1. `odin check odin/tray_model -no-entry-point -vet -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/tray_model -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model/tray_model_test` → exit 0. All old and new tests pass. Log: `L/tray_model_test.log`.
3. Output-free proof and driver checks. These replace `mise run verify:tray-model`, which writes `.raven/raven` and `.raven/tray-model.<random>/` and now runs in the Reconcile stage after wave 1. Run:
   - `lean odin/tray_model/proofs/TrayModel.lean` → exit 0, no errors. The file has no imports, and plain `lean` writes no output files.
   - `grep -nE "\bsorry\b|\badmit\b|^axiom" odin/tray_model/proofs/TrayModel.lean` → no matches.
   - `python3 -B -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" odin/tray_model/check.py` → exit 0.
   - `grep -n '"--forbid", "odin/sys_metrics"' odin/tray_model/check.py` → one match in the consumer `deps-py` stage.
   - Plan-local dependency closure (README rule 10): tag `consumer`, package `odin/tray_model/consumer`, rules `-odin/sys_metrics -vendor/gekko -vendor/raven` → `ok`. Do not add a `+` rule.
4. `python3 -B .agents/odin-safety/check.py odin/tray_model/types.odin odin/tray_model/model.odin odin/tray_model/project.odin odin/tray_model/pixels.odin odin/tray_model/system.odin odin/tray_model/system_test.odin odin/tray_model/model_more_test.odin` → exit 0. The repo-wide check runs at reconcile.
5. `wc -l odin/tray_model/*.odin` → `project.odin`, `pixels.odin` and `system.odin` each < 1000.

## 9. Done criteria

- §3 names exist exactly.
- Commands 1–5 exit 0, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model/` and binaries under `.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model/`.
- The progress log has hashes and results for every step.
- No change outside `writePaths`.
- In Reconcile after wave 1, `mise run verify:tray-model` (Lean via Raven, oracle, Quint replay, deps-py) and the `deps.py` gates `tray_model` and `tray_consumer` (README R3) pass. A failure there comes back to this plan for serial repair.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Blocker**: wave 1 dispatched this plan with `artifactRoots: []`. The required test wrote `.raven/sysmon/tray_model_test`. `odin/tray_model/check.py`, through `mise run verify:tray-model`, creates `.raven/tray-model.<random>/` and depends on `build:port-raven`, which writes `.raven/raven`. The worker stopped before any edit.
- **Decision**:
  - Declare the bounded artifact root `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model`. It is in `writePaths` and is the only `artifactRoots` entry.
  - The test binary and logs go there.
  - `mise run verify:tray-model` moves to the README Reconcile stage. It is replaced per plan by output-free checks (plain `lean` on `TrayModel.lean`, a `sorry`/`admit` grep, a syntax check of the edited `check.py`, a grep of the new forbid) and a README rule 10 closure export under `R`.
  - The pinned-hash, oracle-vector and Quint-replay identity for the zero `System_Input` is still asserted by the plan's Odin tests (§7). The full driver re-checks it at reconcile.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and the tests.

## Amendment 2026-12-27 (design revision 4, session 2, round 2)

- **Source**: design-system-monitor.md revision 4 §8.2, §10, §11 (accepted by Step 3, comm-000063). Session-2 intake blocker (b).
- **Decision**:
  - The system label limit is `SYSTEM_LABEL_MAX :: 128` bytes (was 64), with exact worst-case lengths of 73 bytes (memory) and 44 bytes (CPU) asserted in `system_test.odin`.
  - `odin/tray_model/model_more_test.odin` joins `writePaths`. It keeps the `3682` legacy-width assertion, turns `w == STRIP_MAX_W` into `w <= STRIP_MAX_W`, and adds the 12 + 2 system item case `== 3890`.
  - The pool estimate goes to ≤ 26,280.
  - Evidence goes only under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model/`; `target/` is never used.
  - `plan-menubar-remaining-rate` (wave 2) depends on this plan and later edits `project.odin`, `model_more_test.odin`, `design.md` and `tests.md`. Record the post-edit SHA-256 of those four files in the progress log so that plan can detect drift. Do **not** implement any remaining-rate change here.
- **Unchanged**: planId, wave 1, dependsOn `[]`, the §3 contract and all other tests and commands.

## Amendment 2026-12-27 (session 3, design revision 8)

Source: design revision 8, accepted by Step 3 comm-000112 (§1, §10, §11). This section overrides any earlier text it contradicts.

- **Wave and dependencies.** Session-3 wave 1, `dependsOn: []`. The five committed plans (policy-guard, panel-order, core, darwin-sampler, resident-contract) are accepted dependencies, not plans. The wave-1 sibling is `plan-sysmon-dashboard-panel`. Its `odin check odin/resident_app` compiles this package, so a sibling's diagnostics in your files are yours to fix.
- **Finish, do not recreate, the HEAD `2406274` scaffolding.** Read each file fresh and keep committed names. Already present: `System_Input`, `SYSTEM_STRIP_MASK`/`SYSTEM_ROWS_MASK`/`SYSTEM_MEM_MAX`, `system_input_valid`, `add_system_rows`, `SYSTEM_LABEL_MAX 128`, `SLOT_ENTRIES 67`, `Input.system`, and the `valid_input` call (`model.odin`), with tests in `system_test.odin`. Remaining work:
  1. `pixels.odin`: `STRIP_MAX_W :: 3890` (it is still 3682), the trailing `StripKey.system: [2]System_Strip_Item`, and system items in `strip_width`/`render_strip`.
  2. `system.odin`: the procedural `sys_art` masks and `system_key`, with its call in `build_key`.
  3. `proofs/TrayModel.lean`: 3682 → 3890.
  4. `check.py`: the consumer `--forbid odin/sys_metrics`.
  5. `model_more_test.odin`: the 3682 legacy width and the `== STRIP_MAX_W == 3890` case.
  6. The §7 tests that `system_test.odin` does not yet have.
  7. `design.md` and `tests.md`.

  If a committed name differs from §3, keep the committed name, log the difference as drift, and do not rename it.
- **Line budget.** `project.odin` is 979 lines at HEAD. This plan adds at most 15 (keep it at ≤ 994), so that `plan-menubar-remaining-rate` can stay < 1000 after removing `chart_fraction`.
- **Outputs (README rule 3).**
  - `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` holds the test binary and the closure export (`G/deps-consumer/`).
  - `L = tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` holds every log (`L/<step>.log`).
  - Only `L` is in `writePaths`/`artifactRoots`. `G` is the external generated root (plan-contract-validate round 1), and the worker creates it itself (blocked-wave round 1). Rule 10 writes its closure export under `G`.
- **Verification (complete list, foreground).** Record the exit status and log path of each in the progress log:
  1. `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model`, then `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model`, then `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` → exit 0. The worker creates its own `G` (blocked-wave round 1 amendment); a missing `G` is never a blocker. Only a failing `mkdir -p` triggers the fallback in the round-1 amendment at the end of this file.
  2. `odin check odin/tray_model -no-entry-point -vet -custom-attribute:raven_checked,raven_wrap` → exit 0 (`L/check.log`).
  3. `odin test odin/tray_model -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model/tray_model_test` → exit 0, every existing and new test passing (`L/tray_model_test.log`). Record the `Finished N tests` count.
  4. `lean odin/tray_model/proofs/TrayModel.lean` → exit 0 (`L/lean.log`). `grep -nE "\bsorry\b|\badmit\b|^axiom" odin/tray_model/proofs/TrayModel.lean` → no match.
  5. `python3 -B -c "import ast, sys; ast.parse(open(sys.argv[1]).read())" odin/tray_model/check.py` → exit 0. `grep -n '"--forbid", "odin/sys_metrics"' odin/tray_model/check.py` → one match.
  6. Rule-10 closure, tag `consumer`, package `odin/tray_model/consumer`, rules `-odin/sys_metrics -vendor/gekko -vendor/raven` → `ok`. Use the exact commands in the dispatch JSON. The export goes to `G/deps-consumer/`.
  7. `python3 -B .agents/odin-safety/check.py odin/tray_model/types.odin odin/tray_model/model.odin odin/tray_model/project.odin odin/tray_model/pixels.odin odin/tray_model/system.odin odin/tray_model/system_test.odin odin/tray_model/model_more_test.odin` → exit 0.
  8. `wc -l odin/tray_model/project.odin odin/tray_model/pixels.odin odin/tray_model/system.odin` → `project.odin` ≤ 994, and the others < 1000.
  9. `grep -n "STRIP_MAX_W :: 3890" odin/tray_model/pixels.odin` → one match. `grep -n "3890" odin/tray_model/proofs/TrayModel.lean` → at least one match.
  10. `shasum -a 256 odin/tray_model/project.odin odin/tray_model/model_more_test.odin odin/tray_model/design.md odin/tray_model/tests.md odin/tray_model/pixels.odin odin/tray_model/proofs/TrayModel.lean` → recorded in the progress log as the handoff hashes for `plan-menubar-remaining-rate`.
- **Reconcile after wave 1 (not run by the worker):** `mise run build:port-raven`, `mise run verify:tray-model`, and the `deps.py` gates `tray_model` and `tray_consumer` (README R3). A failure comes back here for serial repair.
- **Non-goals added:** no remaining-rate change; no `mise.toml` or driver mode edit (Reconcile step 0b owns them); no edit to `odin/tray_model/replay/*`.
- **Done criteria (mechanical):** commands 1–10 meet their expectations; the progress log lists hashes and results; `git status --short` shows no change outside `writePaths` from this plan; nothing is staged.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Scope**: session 3, comm-000128. This is separate from the session-1 round-1 amendment above, and it takes precedence over any earlier readiness rule for `G`.
- **Blocker decided** (implementation-wave-outcome comm-000128, checkpoint `e3823fd`): wave 1 stopped at `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` (exit 1, log `tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model/generated-root-check.log`). The orchestrator ran no pre-wave Reconcile, so `G` did not exist. No source file was edited.
- **Decision (additive readiness rule, no redesign):** the worker owns creation of its own `G`. Command 1 is now `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model`, then `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model`, then `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` → exit 0. A missing `G` is never a stop condition. The parent `.raven/sysmon-cpu-mem-20261227` exists (checked at amendment time: `test -d` exit 0).
- **Fallback (only if `mkdir -p G` exits nonzero):** use `G' = tmp/sysmon-cpu-mem-20261227/plan-sysmon-tray-model/bin` (`mkdir -p` it). Replace `.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model` with `G'` in every `-out:`, `deps-consumer` and closure-checker path of commands 3 and 7–9. Record `generated-root-fallback: <mkdir exit status>` in the progress log and continue. `G'` lies inside the declared artifact root `L`. Reconcile reruns the gates with the real `G`.
- **Unchanged:** `writePaths`, `sharedPaths`, `artifactRoots`, `dependsOn: []`, symbols, tests, acceptance and done criteria. Keep the earlier blocked entry in `impl-plans/progress/plan-sysmon-tray-model.md` and append the redispatch results below it.
