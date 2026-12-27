# Implementation Plan: `plan-menubar-remaining-rate`

- **planId**: `plan-menubar-remaining-rate`
- **planPath**: `impl-plans/active/plan-menubar-remaining-rate.md`
- **wave / dependsOn**: wave 2, `["plan-sysmon-tray-model"]`
- **designReference**: `design-docs/specs/design-system-monitor.md` revision 4 §8.4, §10, §11, §12.1, D11, D12; user-QA Q5 (`design-docs/user-qa/system-monitor-defaults.md`)
- **writePaths**:
  - `odin/tray_model/remaining.odin` (new)
  - `odin/tray_model/remaining_test.odin` (new)
  - `odin/tray_model/project.odin`
  - `odin/tray_model/model_edge_test.odin`
  - `odin/tray_model/model_more_test.odin`
  - `odin/tray_model/model_test.odin`
  - `odin/tray_model/replay/main.odin`
  - `odin/tray_model/replay/strip_oracle.odin`
  - `odin/tray_model/replay/strip_oracle_test.odin`
  - `odin/tray_model/design.md`
  - `odin/tray_model/tests.md`
  - `odin/gauge_app/app/usage_test.odin`
  - `odin/gauge_app/app/observed_usage_test.odin`
  - `impl-plans/progress/plan-menubar-remaining-rate.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` (artifact root)
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate"]`
- **Serial co-ownership** (README "two owners only along a dependency"): `project.odin`, `model_more_test.odin`, `design.md` and `tests.md` are first edited by `plan-sysmon-tray-model` (wave 1). This plan starts only after that plan has joined. Read each file fresh, then layer your change on top of it. Never revert tray-model's system additions (`System_Input`, `system_key`, `add_system_rows`, `SLOT_ENTRIES 67`, `STRIP_MAX_W 3890`).
- Shared rules: `impl-plans/active/README-sysmon.md`.

## 1. Intent and context

The user wants the AI-usage menu bar icon percentage to show the **remaining** rate, matching the dropdown gauge rows, instead of the used rate. The CPU and Memory strip items (from `plan-sysmon-tray-model`) keep showing utilization.

Current code (`odin/tray_model/project.odin` at HEAD `350bb50`, before tray-model's +≤15 lines):
- `chart_fraction` (line 440) returns `used/100` for chart ids 1–11.
- `build_key` (line 523) stores that value in `StripItem.frac`, which drives the pie fill. When the ratio bit is on, it also writes the label `ratio_percent(f)` and `%`.
- Budget (chart 0) uses `budget_fraction(spend, budget)` (line 550), which is the used share.
- The dropdown gauge rows (around line 812–836) already show remaining. Window rows use `norm_opt(win.remaining)`. Credit rows use `clamp_f64(100 - used, 0, 100)` and fall back to `put_balance` when only a balance is known. Both paths print through `put_aligned_percent`.

## 2. Non-goals and forbidden edits

- Do not change `budget_fraction`, `ratio_percent`, `norm_opt` or `clamp_f64` (`numeric.odin`), nor `render_usage_bar`, `budget_mask` or `artwork_render` (`pixels.odin`).
- Do not touch these files: `masks.gen.odin`, `oracle_vectors_test.odin`, `oracle_lean_test.odin`, `oracle_lean_seed.txt`, `tools/`, `proofs/` (TrayModel.lean, OracleDriver.lean), `bar_reference_test.odin`, `model/tray_model.qnt`, `check.py`, `check_test.py`, `consumer/`, `types.odin`, `model.odin`, `pixels.odin`, `system.odin` and `system_test.odin`.
- Do not change the CPU or Memory system strip items.
- Add no fallback `100 - used` for windows when `remaining` is absent (design D11).
- Do not change the unset or unknown Budget disc states.
- Do not edit any `odin/gauge_app/app` file except the two test files listed above. That excludes `usage.odin`, which is owned by `plan-sysmon-gauge-app`.
- Do not touch the six protected chromeless-window files (README rule 1).
- Do not run `mise run verify:*` or other `.raven/` writers. They run at reconcile.

## 3. Contract (exact)

New file `odin/tray_model/remaining.odin`, package `tray_model`, both procedures `@(private)`:
```
chart_remaining :: proc(inp: ^Input, chart: int) -> OptF64   // remaining percent, absent when unknown
percent_value   :: proc(o: OptF64) -> u64                    // u64(math.round(clamp_f64(o.value, 0, 100)))
```
- `chart_remaining` keeps exactly the chart → (provider, window) mapping of the current `chart_fraction`:
  - 1 Claude 5h, 2 Claude weekly, 3 Codex 5h, 4 Codex weekly, 5 Gemini 5h, 6 Gemini weekly, 8 Muse 5h, 9 Muse weekly.
  - 7 Kiro credit, 10 Claude credit, 11 Codex credit.
  - Any other chart id, or a missing provider (`find_provider`), returns absent.
- Window charts: `norm_opt(win.remaining)` if `win.present`, else absent.
- Credit charts: when `credits.present && credits.enabled && norm_opt(credits.used).present`, return `OptF64{true, clamp_f64(100 - used, 0, 100)}`; otherwise absent.
- `percent_value` is the rounding that `put_aligned_percent` uses today. Refactor `put_aligned_percent` (project.odin) to call it, with no output change.

## 4. File-level changes

- **`project.odin`**:
  - Delete `chart_fraction`. Its only callers are `build_key` and `model_edge_test.odin`.
  - In `build_key`, for `i ∈ 1..11`: `r := chart_remaining(inp, i)`. When it is present, set `has = true` and `f = clamp_f64(r.value, 0, 100) / 100`. The ratio label is `percent_value(r)` written as an unsigned integer (`pool_u128`), followed by `%`. Do **not** derive the label from `ratio_percent(f)`, because `28.5/100*100` may round differently from the dropdown.
  - The credit balance-label branch (`text && !has && (i == 7 || i == 10 || i == 11)`) is unchanged.
  - In `build_key`, for `i == 0` (Budget): keep `f, has = budget_fraction(...)`. When `has`, use `rem := 1.0 - f`, `it.frac = transmute(u64)rem` and label `ratio_percent(rem)` with `%`. `unset` and `unknown` are unchanged.
  - Dropdown vendor gauge rows: compute `rem := chart_remaining(inp, row.chart)`. This replaces the per-kind computation for windows and for credits with a known `used`. The credit branch keeps its order: if `rem.present`, call `put_aligned_percent(rem)`; else if the balance is present, call `put_balance`; else call `put_aligned_percent(OptF64{})`. `Meta.rem_present`/`rem_bits`, `set_bar` and the reset row are byte-identical to today. `reset` still comes from the window or credit as now.
  - `put_aligned_percent` calls `percent_value`.
  - The file must stay < 1000 lines (`wc -l`).
- **`remaining_test.odin`** (new): §7 tests.
- **`model_edge_test.odin`**:
  - `credit_chart_disabled_is_absent` (around line 508): use `chart_remaining(&inp, 7)`. Disabled → absent. Enabled with used 68 → `{true, 32}`.
  - The ratio-label test around line 176: Budget spend 2.5 of budget 10 → label `"75%"` (was `"25%"`). The Claude weekly used 50 / remaining 50 case keeps `"50%"`.
- **`model_more_test.odin`, `model_test.odin`**: run the suite after the change. For each failure, decide whether its expectation encodes used semantics (a label, `frac`, alpha-sum direction or pinned strip hash derived from `used` or `spend/budget`). If it does, update the expectation to the remaining value from §3/§4 and note the old value → new value in the progress log. Any other failure is a real regression: fix the code, never the test. Never delete a test or weaken an unrelated assertion. Keep the tray-model `3682` legacy-width and `STRIP_MAX_W` assertions untouched.
- **`replay/main.odin`** (`build_input`, around line 323–340): for window charts (`case 1, 3, 5, 8` and the weekly `case`) also set `remaining = tm.OptF64{true, f64(100 - value)}`. Credits are unchanged (`chart_remaining` derives them from `used`). The `pv` Claude-weekly fixtures already set remaining 60 / 59.8.
- **`replay/strip_oracle.odin`** (`strip_expected`):
  - chart 0: fraction `0.8` (sm 1) / `0.7999` (sm 2), label `"80%"`.
  - chart 2: `0.6` (pv 1) / `0.598` (pv 2), label `"60%"`.
  - other charts: `f64(100 - raw)/100`, label `"%d%%"` of `100 - raw`.
  - Keep `raw == 0 → absent` (zero still means "no window").
  - The budget arc probe stays (`fraction > 0.16 || fraction == 0`), and so does the credit icon check.
- **`replay/strip_oracle_test.odin`**: chart 10 (used 10) → fraction `0.9`; chart 11 (used 80) → fraction `0.2`, ratio `"20%"`. Adapt the glyph-rank assertion to the glyphs now drawn (`'2'`, `'0'`), keeping its intent: labels of equal width are told apart only by glyph and arc evidence.
- **`odin/gauge_app/app/usage_test.odin`** `vendor_usage_pixels` (around line 100–131): inputs are unchanged (used 10 → 90, remaining 100-used). For every chart 1–11, the expectation becomes `.StripKey in changes && sum1 < old1 && sum2 < old2`: less remaining means less fill.
- **`odin/gauge_app/app/observed_usage_test.odin`** (`main.observed_usage`, which runs only with `-define:OBSERVED_RATES`):
  - Windows (index 0,1,2,3,5,7,8): mutate `remaining` (`item.five_hour.remaining` / `item.weekly.remaining`) instead of `used`, keeping the direction check `(sum > prev) == (sample > old)`.
  - Credits (index 6,9,10): keep mutating `used`, with the inverted check `(sum > prev) == (sample < old)`.
  - The skip condition is `!remaining.present` for windows and `!used.present` for credits; the balance branch is unchanged.
- **`design.md` / `tests.md`** (tray_model): document `chart_remaining` and `percent_value` as the single remaining source for strip and dropdown; the Budget remaining `1.0 - budget_fraction`; that the fill follows the label (Q5); and the new tests.

## 5. Patterns to imitate

- `odin/tray_model/project.odin:chart_fraction` (mapping switch, `find_provider`, `norm_opt`) is the template for `chart_remaining`. Copy the switch exactly.
- `odin/tray_model/project.odin:put_aligned_percent` (rounding) and the vendor gauge row block (`rem`, `Meta{rem_present, rem_bits}`, `set_bar`).
- `odin/tray_model/model_edge_test.odin:label_of` and `einput` for label tests; `odin/tray_model/model_more_test.odin:mk_fixture`/`mk_input`/`view` for dropdown entry lookups.

## 6. Pitfalls

- The label must be built from `percent_value(r)` (rounded from the clamped remaining percent), not from `f*100`. Example: remaining 28.5 → `29` on both surfaces.
- Clamp before both the fill and the label: remaining 120 → `100%` and fill 1.0; −5 → `0%` and fill 0.0. NaN or ±Inf → absent (slash, no label).
- Credits with only a balance: the strip keeps the balance label path (`has == false`), and the dropdown keeps `put_balance`. Do not turn the balance into a percent.
- Budget: `budget_fraction` returns `+0` for spend ≤ 0, which gives remaining `1.0` → `100%`. It returns `1` for spend ≥ budget, giving `+0` → `0%`.
- The `StripKey` bits change for every present item. That is expected, and the generation advances once.
- `tray_model.qnt` stays as is. If replay change bits disagree, fix `build_input`/`strip_oracle.odin`, never the Quint model.
- `model_more_test.odin` around line 800 ("remaining and used change, but nothing visible depends on them") uses `menu_mask = 0` and no weekly pie/ratio bit, so remaining is still invisible there. If it fails, check whether the strip now includes that chart before changing anything.
- Drift: record `shasum -a 256` before and after every edit (README rule 4). If a co-owned file differs from the post-tray-model hash in tray-model's progress log, stop and log the drift.

## 7. Tests (`remaining_test.odin`): situation → expected

- For each chart 1–11 with remaining (or credit used giving remaining) in `{absent, NaN, -5, 0, 12.5, 28.5, 70, 99.5, 100, 120}`, with `pie_mask` and `ratio_mask` set for the chart and `menu_mask` including it:
  - the strip item `has_frac` equals the dropdown `Meta.rem_present`;
  - when present, the strip label digits equal the digits in the dropdown gauge label (strip the U+2007 padding) and equal `percent_value`;
  - `frac == clamp(remaining,0,100)/100`.
- A window with used 30 and remaining absent → no strip label, slash icon (`has_frac == false`); the dropdown shows `‒‒%`.
- Kiro credit with used 32, enabled → strip `"68%"`, dropdown `68%`. Disabled → absent on both.
- A credit with only a balance (used absent) → strip balance label unchanged (for example `"12.75"`), dropdown `put_balance`.
- Budget, spend 2.5, budget 10 → `"75%"` and `frac == 0.75`. Spend 0 → `"100%"`. Spend 12 → `"0%"`. Budget absent → `unset`, no label. Sample absent → `unknown`, no label.
- With the CPU value bit set (`System_Input{cpu_present=true, cpu_pct=23, strip=0x3}`) and Memory used 35% (`strip |= 0xC`), the system labels read `"23%"` and `"35%"` whatever the provider remaining values are.
- A dropdown regression on the existing vendor fixture: every `vendor_gauge_*` label and `Meta` matches a snapshot taken from the same input before the refactor. Capture the expected strings from the current dropdown semantics, which are unchanged.

## 8. Verification (foreground; exit code and log path for each)

`R` = `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate`. Run `mkdir -p R R/design-check` first. Write each command's full combined output to `R/<step>.log` and record the exit status and log path in the progress log.

1. `odin check odin/tray_model -no-entry-point -vet -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/tray_model -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/tray_model_test` → exit 0, every test passing, new `remaining_test.odin` tests included.
3. `odin test odin/tray_model/replay -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/tray_replay_test` → exit 0.
4. `odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/gauge_app_test` → exit 0 (146+ tests, including `main.vendor_usage_pixels`). Both AppKit defines are mandatory.
5. Formal remaining-rate check (design §12.1; sources unchanged, reviewer-verified). Run each command separately with its output in `R/design-check/<name>.log`:
   - `quint typecheck .riela/design-check/menubar_remaining.qnt` → exit 0.
   - `quint test --backend rust --match 'Test$' .riela/design-check/menubar_remaining.qnt` → exit 0, 6 passing.
   - `quint run --backend rust --invariant=remainingSafe --max-samples 500 --max-steps 40 --seed=0x5250 --verbosity 1 .riela/design-check/menubar_remaining.qnt` → exit 0, no violation.
   - `lean .riela/design-check/MenubarRemaining.lean` → exit 0, printed axioms only `propext`/`Quot.sound`.
6. `! grep -n "chart_fraction" odin/tray_model/project.odin odin/tray_model/remaining.odin odin/tray_model/model_edge_test.odin` → exit 0 (no matches). `grep -c "chart_remaining" odin/tray_model/project.odin` → ≥ 2.
7. `git diff --stat -- odin/tray_model/numeric.odin odin/tray_model/masks.gen.odin odin/tray_model/oracle_vectors_test.odin odin/tray_model/oracle_lean_test.odin odin/tray_model/oracle_lean_seed.txt odin/tray_model/tools odin/tray_model/bar_reference_test.odin odin/tray_model/model` → empty. None of these files is edited by any plan before this one. Separately, `shasum -a 256 odin/tray_model/pixels.odin odin/tray_model/proofs/TrayModel.lean` must equal the post-edit hashes in `plan-sysmon-tray-model`'s progress log, because tray-model legitimately edits those two and this plan must not.
8. `python3 -B .agents/odin-safety/check.py odin/tray_model/remaining.odin odin/tray_model/remaining_test.odin odin/tray_model/project.odin odin/tray_model/model_edge_test.odin odin/tray_model/model_more_test.odin odin/tray_model/model_test.odin odin/tray_model/replay/main.odin odin/tray_model/replay/strip_oracle.odin odin/tray_model/replay/strip_oracle_test.odin odin/gauge_app/app/usage_test.odin odin/gauge_app/app/observed_usage_test.odin` → exit 0.
9. `wc -l odin/tray_model/project.odin odin/tray_model/remaining.odin` → each < 1000.

Sibling overlap (README rule 9, wave 2):
- Commands 1–3 compile `odin/tray_model` only.
- Command 4 also compiles `odin/resident_app` (being edited by `plan-sysmon-resident-contract`), `odin/dashboard_scene` (`plan-sysmon-dashboard-panel`) and `odin/tray_host` (`plan-sysmon-tray-host`). If every diagnostic points into a sibling's `writePaths`, record `blocked-by-sibling <planId>` with the log path and re-run after the wave joins.

## 9. Done criteria

- §3 names exist exactly. `chart_fraction` is gone.
- Commands 1–9 exit 0 on the joined tree, with logs under `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/`.
- Every changed test expectation is listed in the progress log as old → new, with the reason "used → remaining".
- No change outside `writePaths`. The six protected files keep their hashes.
- `mise run verify:tray-model` (Lean, oracle, Quint replay, deps-py) passes in the Reconcile stage after wave 2. The Reconcile stage also writes `.raven/design-check/sysmon-rem-*.log`. A failure comes back to this plan for serial repair.
