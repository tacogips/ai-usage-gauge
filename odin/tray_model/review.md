# Tray Model Implementation, Test & Proof Review

**Verdict: REJECTED (`approved: false`)**

Reviewed all files in `odin/tray_model/` against the approved [design.md](design.md), [design-review.md](design-review.md), frozen Rust baseline `163980da7b7c6e8ac473dd12a56a056b564994a3` (`tray_menu.rs`, `tray_icons.rs`, `tray_runtime.rs`, `tests/tray_icons_tests.rs`), `tests/tray_reference/`, `AGENTS.md`, `odin-package-design`, and the current verification run logs.

## Verification Log Audit

- **Aggregate & individual logs read**: `.raven/tray-model-check.log` (pointing to `ai-usage-gauge-dc18e8fd4da8c987/tray-model.c3a312308620/check.log` in the external Raven build directory), `manifest.json`, `deps-debug.json`, and all 57 stage logs under `logs/`. The verification run (`2026-12-16 01:47:01`) is newer than every file in `odin/tray_model/` (latest `01:17:31`).
- **Command status**: All 57 currently implemented stages exited as expected (`VERDICT PASS`, exit `0`):
  - `masks-check` (exact byte-for-byte match of all 5 regenerated masks against `tests/tray_reference/*.alpha`, `manifest.json`, and `masks.gen.odin`);
  - `bar-reference` (`tests/tray_reference/bars.py`: all 8 frozen `tiny-skia 0.11.4` 2x bars matched with interior delta `0` and edge deltas `22..32`; independent integer coverage oracle matches `bar_reference_test.odin`);
  - `oracle-check` (`tools/oracle_vectors.py --check`);
  - `test-debug` & `test-speed` (53 tests each, `-vet`, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `-custom-attribute:raven_checked,raven_wrap`, 0 leaks/bad frees);
  - `consumer-{build,run,otool}-{debug,speed}` (`consumer ok`, `otool -L` links only `/usr/lib/libSystem.B.dylib`, compiler dependency JSON closure contains only `odin/tray_model`, `odin/tray_model/consumer`, and `odin/usage_windows` with zero test sources);
  - `deps-py` (`odin/tray_model`, `odin/tray_model/consumer`, `odin/usage_windows` only);
  - `lean-prove` (`.raven/raven lean prove odin/tray_model/proofs/TrayModel.lean`: 52 declarations, 41 theorems, clean axiom audit; `manifest.json` now records `Lean 4.36.0`);
  - `quint-typecheck`, `quint-directed` (10 passing), `quint-run-safe` (40 traces, depth 12), 13 `quint-witness-*` (63 traces, 680 states covering all 12 outcomes + `Start` and all 5 modeled tags), `quint-tlc` (43,655 distinct states, 366,702,001 generated, depth 10, 654.4s);
  - `replay-build`, `replay-clean` (63 traces), 4 `replay-tamper-*` controls;
  - 10 Odin source-mutation controls (4 also replayed), 2 falsified Lean boundary controls, and post-control `recheck-clean-tests` (53 tests).
- **Resolved since prior review**:
  - `Bank` and `Slot` now store offsets/lengths (`Text`, `SEntry`, `CmdText`) with borrowed views materialized at stable address in `bank_live`/`view_of`, verified by `banks_and_slots_hold_no_internal_pointers` (`model_test.odin:257-280`).
  - `render_strip` sorts items stably by `chart` (`pixels.odin:407-417`), and `strip_layout_dedup_and_glyph_alpha` asserts both `6..<30` and `86..<122` (`model_more_test.odin:1036-1072`).
  - `init`, `invalidate`, and `view` guard `m == nil` (`model.odin:32,48,55`; `model_test.odin:244-254`).
  - `replay/main.odin` observes through public `tm.view(m)` (`replay/main.odin:176-203`).
  - Frozen `tiny-skia 0.11.4` reference captures (`tests/tray_reference/`), exact mask regeneration (`tools/gen_masks.py` + `tools/scan.py`), independent integer bar oracle & frozen bar checks (`tests/tray_reference/bars.py` + `bar_reference_test.odin`) are integrated and passing.
  - Budget 6 pairwise-distinct variants + warning equivalence (`model_more_test.odin:1115-1147`) and consumer 25% independent strip geometry/pixel checks (`consumer/main.odin:150-179`) are implemented.
  - `check.py` resolves `mise which lean`, checks `otool -L` dependency lines accurately, and gates negative controls on the full clean baseline (`check.py:324-332,393-401,510`).
- **Why still rejected**: Four required design/acceptance obligation areas remain unimplemented (as also noted in `check.py:20-21` and `implementation.md:55-61`).

---

## Actionable Findings

### 1. Lean Proofs & Missing Executable Lean Oracle (`design.md` lines 145–146)

1. **`odin/tray_model/proofs/TrayModel.lean` omits most required independent theorems** (unchanged since prior review):
   - Add independent theorems without `sorry`, `admit`, new axioms, or tautological self-comparisons for:
     - finite-set pie normalization producing a legal nonempty set (`1..10`), enabled toggles implementing symmetric difference preserving bounds `1..10`, and rejected clicks preserving state and emitting nothing;
     - accepted actions requiring a live published state, matching instance + generation token, and membership in the enabled action set, plus generation changes never wrapping or reviving a token;
     - dirty-component equality characterizing no change (`changes = ∅ ↔ projections equal`);
     - title half-to-even rounding (nearest distance + even parity);
     - summary cents bounds (`q ≤ 100 * |cost| < q + 1`, whole + 2-digit reconstruction, sign iff negative and `q ≠ 0`);
     - exact cross-product Budget classification (absent, zero, negative spend, saturation, interior rational equality before floating conversion);
     - finite binary64 rational decoding `M * 2^e` compared against `15, 35, 65` thresholds with color interval membership including endpoints (replace the 6-constant `Nat` stand-in `barClass_boundaries` proved only via `decide`);
     - strip last-byte bounds for both 2x and 1x output buffers (currently only width `≤ 3066` is proved);
     - 2×2 RGBA8 downsample output bounds (`C ≤ 255`, `u32` fit for all intermediates, `A = 0 → RGB = 0`);
     - relating executable Lean decision functions universally to these specifications under explicit domain hypotheses.

2. **No executable Lean oracle comparison against production Odin** (`odin/tray_model/tools/oracle_vectors.py`, `odin/tray_model/check.py`):
   - `tools/oracle_vectors.py` computes expected values in Python only and never executes the proved Lean decision functions via a test-only Lean driver.
   - Add a test-only Lean driver executed by `check.py` (in the run-local directory) that serializes inputs and proved Lean outputs with explicit option tags, widths, signedness, and chart mapping, and differentially compares Lean outputs against production Odin `activate`, view flags, actual formatted labels (title, summary cents, countdown), dirty bits, strip dimensions, fill color decisions, and `reduce_block` downsample bytes, checking exact case IDs, counts, and nonempty branch coverage.
   - Expand vector coverage per `design.md` line 146 to include: enumerated masks/actions, maximum integer and midpoint title vectors, all derived signed summary examples, scale-28 and 96-bit (`2^96 - 1`) extremes in `budget_fraction` (currently capped at scale 18 and `< 10^20`), repeating thirds and halfway binary64 rounding ties, UTC nanosecond borrow across every countdown partition, both adjacent binary64 neighbors at `15, 35, 65`, largest finite / signed zero / `i64` saturation neighbors, and 2×2 blocks with alpha sums `0, 1, 2, 1020` plus mixed transparent colors.

---

### 2. Narrow Quint Specification & Shallow ITF Replay (`design.md` lines 147–148)

1. **`odin/tray_model/model/tray_model.qnt` omits required state, actions, and scenario traces** (unchanged since prior review):
   - Currently models only `life`, `instance`, `gen`, `pie` (`0..3`), and 5 actions (`Init`, `Update`, `Toggle`, `Quit`, `Refresh`).
   - Extend the specification to model: `ratio_mask`, `cost_only`/`ratio_budget` coupling, `show_cost`, `dashboard_open` reversal, custom refresh override + `use_default_refresh`, `login_enabled`/`approval_required`/`launch_at_login`, provider/sample classes, time/reset-only tick, changed fractions with identical labels, dirty change bits (`Changes`), and emitted intents (`Intent`).
   - Add separate deterministic scenario step relations exported via `quint run --backend rust --out-itf` with directed end markers covering accepted and rejected branches, unchanged input, reset-only tick, changed fractions with identical labels, approval, custom refresh clear, last pie, foreign/stale/disabled/unknown clicks, dashboard/toggle reversal, and terminal quit.
   - For bounded TLC, use a cleanly bounded finite reduced instance (and report its exact bounds in `manifest.json` / logs). Also scope `nondet` parameter choices inside each branch of `any { ... }` rather than taking a global Cartesian product before `any` (currently `step` at lines 131–143 multiplies every action's branching factor by `3 × 7 × 5 × 16`, driving TLC to 366M generated states / 654s on just 4 charts).

2. **`odin/tray_model/replay/main.odin` checks too few observables**:
   - Currently compares only `life`, `instance`, `gen`, `pie` (`0..3`), and `res`.
   - Extend strict ITF decoding and post-step verification to compare every modeled observable at init and after every step: ordered visible menu IDs, entry `enabled` flags (all-disabled `Closed` view, sole-pie disabled, `launch_at_login` under approval, `use_default_refresh` without override), `checked` flags, `Changes` dirty bits, `Intent` values, and projected text/image decisions.

---

### 3. Remaining Functional, Dirty-Bit & Rollback Test Gaps (`odin/tray_model/model_more_test.odin`, `design.md` lines 32, 34, 143)

1. **Provider, credit, ratio-only, and section edge cases**:
   - Kiro balance-only (`credits.enabled=true`, `used` absent, `balance` present → `<integer> Credit` with neutral bar).
   - Kiro disabled credit (`credits.enabled=false` → unknown ` ‒‒% Credit` with `Reset: -` even when `credits.reset` is present).
   - Kiro nonfinite `credits.used` (NaN / ±Inf) falling back to `credits.balance`.
   - Nonfinite `window.used` and `window.remaining` (NaN / ±Inf) normalized independently while preserving sibling fields and resets.
   - `CommandId.Other` report: included in tooltip, never adds a provider badge.
   - Ratio-only Budget (`pie_mask` omits Budget, `ratio_mask` includes Budget, `cost_only=false` → `show_icon=false`, text only) vs ratio-only vendor (`show_icon=true` + text).
   - Filtered empty vendor sections: when `menu_mask` excludes all rows of a vendor, neither `sep_<vendor>` nor `vendor_hdr_<vendor>` appears.
   - Explicit assertions for `Status.Unauthorized` (`— Unauthorized`) and `Status.Unavailable` (`— Unavailable`) on a present provider record.

2. **Dirty-bit & snapshot equality edge cases**:
   - `.Tooltip`-only change (via `CommandId.Other` failure without dirtying `.Title`, `.StripKey`, `.Structure`), plus combined dirty-bit cases (currently `dirty_bits_individually` `.Tooltip` uses `next.error`, which sets 4 bits).
   - Changed `remaining` IEEE bit with identical rounded percentage (e.g. `75.1` → `75.2`) dirtying `.VendorRows`.
   - Custom-to-custom refresh change (`override_refresh` `30` → `45`) dirtying `.Controls` only.
   - Time tick (`now` advances) with unchanged reset label preserving generation (`Changes{}`).
   - Sub-cent spend change with unset budget and unchanged title/summary preserving generation (`Changes{}`).

3. **Aliasing, late rollback, and buffer canary edge cases**:
   - `input` (or nested `input` slice/string) overlapping `Model` rejected as `.InvalidInput`.
   - `activate` `id` borrowing `v.entries[i].id` from the current `View` succeeds.
   - Late `CapacityExceeded` rollback preserving last good state alongside a hidden input change, then verifying the uncorrupted previous state on a later action (`design.md` line 32). Also fix `late_failure_rolls_back_and_hidden_input_is_revealed_later` (`model_more_test.odin:791-795`), which currently calls `update(f.m, &g, scr(f))` while `f.m.generation == max(u64)` and ignores the returned `GenerationExhausted` error without asserting anything.
   - Exact one-short / canary byte checks around render output buffers (`render_strip` / `render_usage_bar`).

---

### 4. Package Hygiene & Stale Documentation

1. **Leftover scratch script**: Remove unreferenced `odin/tray_model/tools/_refactor.py` (currently left in `tools/` and hashed by `check.py`'s `tree_digest`).
2. **Stale documentation**: Update `odin/tray_model/implementation.md` (lines 3–41, 107–125, 142–146) and `odin/tray_model/tests.md` (lines 3–13, 44–51) to remove obsolete `NOT VERIFIED after the retry-15 edits` headers, outdated run references (`tray-model.64037b1568d0`), and already-completed items once the remaining obligations above are verified.
