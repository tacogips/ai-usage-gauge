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
  - `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` (log root `L`; the only artifact root)
- **External generated root (not a repository path, so not in `writePaths`)**: `G = .raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` (binaries, the generated `observed-rates.json`). `.raven` is a symlink that resolves outside the working directory (plan-contract-validate round 1). README rule 3 and AGENTS.md authorize writing inside your own `G`.
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate"]`
- **Session 3 (design revision 8, §8.4.1)**: session-3 wave 2. The end-of-file amendment overrides §4 (observed set), §7 (new cases) and §8 (outputs, fixture gate, `cov-*` checks).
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
  - Windows (index 0,1,2,3,4,5,7,8; index 4 is Gemini 5h, corrected in session 3 per design §8.4.1): mutate `remaining` (`item.five_hour.remaining` / `item.weekly.remaining`) instead of `used`, keeping the direction check `(sum > prev) == (sample > old)`.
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

`G` = `.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` (binaries, observed fixture). `L` = `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` (logs). Run `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/design-check` then `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` and `test -d .raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` first (the worker creates its own `G`; see the blocked-wave round-1 amendment). Write each command's full combined output to `L/<step>.log`, and record the exit status and log path in the progress log. The session-3 amendment adds commands 10–11.

1. `odin check odin/tray_model -no-entry-point -vet -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/tray_model -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/tray_model_test` → exit 0, every test passing, new `remaining_test.odin` tests included.
3. `odin test odin/tray_model/replay -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/tray_replay_test` → exit 0.
4. `odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/gauge_app_test` → exit 0 (146+ tests, including `main.vendor_usage_pixels`). Both AppKit defines are mandatory, and `GAUGE_G2` must be unset. Log: `L/gauge_app_test.log`.
5. Formal remaining-rate and chart-coverage checks (design §12.1 and §12.2; the sources are unchanged and the reviewer verified them). Run each command separately, with its output in `L/design-check/<name>.log`:
   - `quint typecheck .riela/design-check/menubar_remaining.qnt` → exit 0.
   - `quint test --backend rust --match 'Test$' .riela/design-check/menubar_remaining.qnt` → exit 0, 6 passing.
   - `quint run --backend rust --invariant=remainingSafe --max-samples 500 --max-steps 40 --seed=0x5250 --verbosity 1 .riela/design-check/menubar_remaining.qnt` → exit 0, no violation.
   - `lean .riela/design-check/MenubarRemaining.lean` → exit 0, printed axioms only `propext`/`Quot.sound`.
   - `quint typecheck .riela/design-check/menubar_chart_coverage.qnt` → exit 0 (`cov-typecheck.log`).
   - `quint test --backend rust --match 'Test$' .riela/design-check/menubar_chart_coverage.qnt` → exit 0, 5 passing (`cov-test.log`).
   - `quint run --backend rust --invariant=chartRemainingSafe --max-samples 500 --max-steps 30 --seed=0x4335 --verbosity 1 .riela/design-check/menubar_chart_coverage.qnt` → exit 0, no violation (`cov-run.log`).
   - `lean .riela/design-check/MenubarChartCoverage.lean` → exit 0, axioms limited to `propext`, `Quot.sound` and `Classical.choice` (`cov-lean.log`).
6. `! grep -n "chart_fraction" odin/tray_model/project.odin odin/tray_model/remaining.odin odin/tray_model/model_edge_test.odin` → exit 0 (no matches). `grep -c "chart_remaining" odin/tray_model/project.odin` → ≥ 2.
7. `git diff --stat -- odin/tray_model/numeric.odin odin/tray_model/masks.gen.odin odin/tray_model/oracle_vectors_test.odin odin/tray_model/oracle_lean_test.odin odin/tray_model/oracle_lean_seed.txt odin/tray_model/tools odin/tray_model/bar_reference_test.odin odin/tray_model/model` → empty. None of these files is edited by any plan before this one. Separately, `shasum -a 256 odin/tray_model/pixels.odin odin/tray_model/proofs/TrayModel.lean` must equal the post-edit hashes in `plan-sysmon-tray-model`'s progress log, because tray-model legitimately edits those two and this plan must not.
8. `python3 -B .agents/odin-safety/check.py odin/tray_model/remaining.odin odin/tray_model/remaining_test.odin odin/tray_model/project.odin odin/tray_model/model_edge_test.odin odin/tray_model/model_more_test.odin odin/tray_model/model_test.odin odin/tray_model/replay/main.odin odin/tray_model/replay/strip_oracle.odin odin/tray_model/replay/strip_oracle_test.odin odin/gauge_app/app/usage_test.odin odin/gauge_app/app/observed_usage_test.odin` → exit 0.
9. `wc -l odin/tray_model/project.odin odin/tray_model/remaining.odin` → each < 1000.

Sibling overlap (README rule 9, session-3 wave 2):
- Commands 1–3 compile `odin/tray_model` only.
- Commands 4 and 10 also compile `odin/tray_host`, which `plan-sysmon-tray-host` is editing in the same wave. `odin/resident_app` and `odin/dashboard_scene` are no longer being edited in wave 2. If every diagnostic points into tray-host's `writePaths`, record `blocked-by-sibling plan-sysmon-tray-host` with the log path, and rerun after the wave joins.

## 9. Done criteria

- §3 names exist exactly. `chart_fraction` is gone.
- Commands 1–11 exit 0 on the joined tree, with logs under `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/` and binaries and the fixture under `.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/`. A command 10 run blocked for an environmental reason is recorded as blocked, never as passed.
- Every changed test expectation is listed in the progress log as old → new, with the reason "used → remaining".
- No change outside `writePaths`. The six protected files keep their hashes.
- In the Reconcile stage after wave 2, `mise run verify:tray-model` (Lean, oracle, Quint replay, deps-py), the `deps.py` gates `tray_model` and `tray_consumer`, and the design-check replay with the `rem-*`, `cov-*` and `seg-*` lines into `.raven/design-check/` all pass. A failure comes back to this plan for serial repair.

## Amendment 2026-12-27 (session 3, design revision 8)

Source: design revision 8 §8.4.1, §10, §11 and §12.2, accepted by Step 3 comm-000112. This section overrides any earlier text it contradicts.

- **Wave and dependencies.** Session-3 wave 2, `dependsOn: ["plan-sysmon-tray-model"]`. The wave-2 sibling is `plan-sysmon-tray-host`. The co-owned tray_model files are handed over through tray-model's progress-log hashes; check them before your first edit.
- **The rule applies to every chart, including chart 5 / observed index 4 (Gemini 5h).** Design §8.4.1 is authoritative. Observed index *i* checks chart *i*+1:

  | Index | Chart | Provider | Kind | Field mutated |
  |---|---|---|---|---|
  | 0 / 2 / 4 / 7 | 1 / 3 / 5 / 8 | Claude / Codex / Gemini / Muse | 5h | `five_hour.remaining` |
  | 1 / 3 / 5 / 8 | 2 / 4 / 6 / 9 | Claude / Codex / Gemini / Muse | weekly | `weekly.remaining` |
  | 6 / 9 / 10 | 7 / 10 / 11 | Kiro / Claude / Codex | credit | `credits.used` (inverted check) |

- **`observed_usage_test.odin`:**
  - The window set is `{0,1,2,3,4,5,7,8}` and the credit set is `{6,9,10}`. Every index 0–10 is in exactly one set.
  - Keep the existing `case 0,2,4,7` five-hour switch.
  - Windows: skip when `!ptr.present`, and check `(sum > prev) == (sample > old)`.
  - Credits: keep the `credits.enabled` skip and the balance-only branch, and check `(sum > prev) == (sample < old)`.
  - Leave `five_hour.used`/`weekly.used` unchanged.
  - Pitfall: the revision-4 list `0,1,2,3,5,7,8` left out index 4. Do not copy it.
- **New always-on tests in `remaining_test.odin`:**
  - `gemini_5h_strip_shows_remaining`: provider 2 (Gemini), `five_hour {present, used 30, remaining 70}`, `pie_mask|ratio_mask = 1 << CHART_BITS[5]` → strip label `"70%"`, `frac == 0.70`, and the dropdown Gemini 5h gauge `70%`. Remaining absent with used 30 → slash, no label, and dropdown `‒‒%`.
  - The table-driven §7 case iterates all chart ids 1–11 and asserts the iteration count is exactly 11, so a missing id fails.
  - `usage_test.odin` `vendor_usage_pixels` keeps looping charts 1–11 (chart 5 included) with decreasing alpha sums.
- **Outputs (README rule 3).**
  - `G = .raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` holds the binaries and the generated `observed-rates.json`.
  - `L = tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate` holds the logs, including `L/design-check/`.
- **Command 10, the observed fixture gate (design §8.4.1).**
  - Write `G/observed-rates.json` at run time. Its `observedAt` is the current UTC second (`date -u +%Y-%m-%dT%H:%M:%SZ`). Contents:
    - `claude`, `codex`, `gemini` and `muse`: `fiveHour` and `weekly` with `usedPercent` 30;
    - `claude` and `codex`: `credits {"enabled":true,"usedPercent":32}`;
    - `kiro`: `credits {"enabled":true,"usedPercent":32}`.
  - Copy the exact JSON key layout from the parser that `observed_usage_test.odin` uses. Read it, do not guess it.
  - Then run `odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:OBSERVED_RATES="$PWD/.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/observed-rates.json" -define:ODIN_TEST_NAMES=main.observed_usage -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/observed_usage_test` → exit 0. `L/observed_usage_test.log` must contain `Verified observed usage at 1x and 2x for 11 of 11 windows`.
  - If the fixture cannot be read for an environmental reason, record the run as blocked with its log, never as passed. The always-on tests still decide acceptance.
- **Command 11:** `grep -n "gemini_5h_strip_shows_remaining" odin/tray_model/remaining_test.odin` → one match. In `odin/gauge_app/app/observed_usage_test.odin` (current structure: `for chart,index in ([11]int{0,0,1,1,2,2,3,4,4,0,1})`, with weekly as the default pointer, `case 0,2,4,7` five-hour and `case 6,9,10` credits):
- `grep -c "five_hour.remaining\|weekly.remaining" odin/gauge_app/app/observed_usage_test.odin` → ≥ 2;
- `grep -n "case 6,9,10" odin/gauge_app/app/observed_usage_test.odin` → one match;
- `grep -nE "index == 4|case 4[,:]" odin/gauge_app/app/observed_usage_test.odin` → no match, so index 4 is never special-cased out of the window set.

Quote the final switch in the progress log.
- **Command 5** now also runs the four §12.2 `cov-*` checks listed above.
- **Reconcile after wave 2 (not run by the worker):** `mise run verify:tray-model`, the `deps.py` gates `tray_model` and `tray_consumer`, and the design-check replay with `rem-*`, `cov-*` and `seg-*` into `.raven/design-check/`.
- **Non-goals added:**
  - no change to any percentage helper outside `tray_model`;
  - no dashboard change;
  - no edit to `odin/gauge_app/app/usage.odin` or other gauge_app production files;
  - no `mise.toml` edit (step 0b already set `-o:none` and both defines on `mise.toml:627` `manual:observed-usage`).
- **Done criteria (mechanical):** commands 1–11 meet their expectations; `chart_fraction` is gone; old → new expectations are logged; the six protected files are unchanged; nothing is staged.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Applied preventively** (comm-000128): the wave-1 plans stopped because no `G` existed. Before its first odin command, this worker runs `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate`, then `test -d` on the same path → exit 0. A missing `G` is never a stop condition.
- **Fallback (only if `mkdir -p G` exits nonzero):** `G' = tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/bin`. Substitute it in every `-out:` and in the `observed-rates.json` path of command 10, including the `-define:OBSERVED_RATES=` value. Record `generated-root-fallback: <exit status>` in the progress log and continue. Reconcile reruns the gates with the real `G`.
- **Unchanged:** ownership, `dependsOn: [plan-sysmon-tray-model]`, tests and done criteria. Command 11's grep expectations still apply.
