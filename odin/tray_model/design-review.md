# Tray Model Design Review

**Verdict: APPROVED**

Audited the revised [design.md](design.md) against frozen Rust reference commit `163980da7b7c6e8ac473dd12a56a056b564994a3` (`crates/ai-usage-app/src/{tray_menu.rs,tray_icons.rs,tray_runtime.rs,settings_model.rs}`, `crates/ai-usage-app/tests/{tray_icons_tests.rs,menu_and_settings_model_tests.rs}`, `crates/ai-usage-core/src/{types.rs,state/pie_chart_selection.rs,state/reset_window.rs,state/app_state.rs,rate_limits/command_paths.rs}`), pinned crate sources (`rust_decimal 1.43.0`, `tiny-skia 0.11.4`), [odin/usage_windows](../usage_windows/types.odin), `odin-package-design`, [deps.py](../../.agents/skills/odin-package-design/scripts/deps.py), and local toolchains (Odin `dev-2026-12`, Lean `4.36.0`, Quint `0.35.0`, `.raven/raven`).

All six repair categories from the prior review are resolved cleanly, and the specification is ready for implementation.

---

## Audit Summary

### 1. Parity & Action Semantics — Pass
- **Menu order, IDs, and labels**: `launch_approval` placement is consistent between prose and the action table (immediately after `launch_at_login`, before `show_cost`). All 10 `pie_<chart>` and 10 `ratio_<chart>` IDs, bit indices (0..11 with legacy bits 3 and 6 stripped), and labels (`<label>` and `<label> %`) are unambiguous and match `PieChartId::ALL` order.
- **`cost_only` / `ratio_budget` coupling**: Defining `B = (Budget in ratios) && !cost_only` and atomically updating both flags on either toggle matches `settings_model.rs:208-211,272-286` across all four imported flag pairs without affecting `show_cost`.
- **Action table and terminal lifecycle**: Every action specifies live enablement/check state, intent, optimistic mutation, and generation delta (`refresh`, `open_settings`, and `launch_at_login` have delta `0`; toggles, `open_dashboard`, `use_default_refresh`, and `quit` have delta `+1`). `max(u64)` exhaustion (`GenerationExhausted`, including `quit`), `Closed` post-quit state, and idempotent `invalidate(model)` are fully specified.
- **Intentional Departures**: Consolidated explicitly (1x reduction, deterministic 8×8 sampled bars, extended menu controls and terminal quit, legacy bit stripping before Budget fallback, default refresh floor at 1s, per-field nonfinite normalization, monetary negative-zero suppression, direct rational Budget fraction conversion).

### 2. Numeric & Text Contract — Pass
- **Summary truncation (`rust_decimal 1.43.0`)**: Independently verified against `rust_decimal-1.43.0/src/{decimal.rs,str.rs}` (`Display::fmt` -> `to_str_internal`), confirming `{:.2}` truncates without rounding or carry propagation. `floor(mag * 100 / 10^scale)` in `u128` cannot overflow (`mag * 100 < 2^103`, `10^28 < 2^94`). Zero-normalization suppresses `$-0` / `$-0.00`.
- **Budget `visual_fraction` conversion**: Exact cross-product `N/D` uses 3×`u64` limbs (`< 2^190`; doubled remainders `< 2^191 < 2^192`), and the minimum positive ratio `10^-28 / (2^96 - 1) > 2^-190` is strictly normal in binary64, with carry renormalization handling round-up to `1.0`.
- **Ratio and float formatting**: `f * 100` ties-away rounding guards Odin `i64` casts at exact `±9223372036854775808.0` (`±2^63`). Exact binary64 integer formatting for `credits.balance` and diagnostics via `M × 2^e` fits in 310 ASCII bytes (309 digits + sign, preserving `-0`), matching Rust `{:.0}` without heap allocation.
- **Timestamps and countdowns**: Offsets in `-86399..=86399`, `i128` local-day validation against `usage_windows.Date` (`-9999-01-01..=9999-12-31`), and sub-second borrow when `reset > now` and `reset.nanos < now.nanos` match `chrono::Duration::num_seconds()` and prevent `date_from_ordinal` overflow.

### 3. Bounds, Ownership, Staging & Rollback — Pass
- **Input validation**: Rejects negative `configured_budget`, bits `> 11` in all masks, non-`CustomHours` with `hours != 0`, zero refresh override, absent provider response with records, simultaneous `login_enabled && approval_required`, duplicate/invalid command IDs, empty command strings, invalid UTF-8 / embedded NUL, and malformed decimals/instants/offsets.
- **Fixed storage & pool budgets**:
  - Canonical banks (`2 × 16,896` string bytes = `4096 + 5 × (256 + 256 + 2048)`) cover all input strings and provide atomic rollback on late failures without corrupting the last good state.
  - Per-slot UTF-8 pool sum (`25,928 <= 32,768` bytes) fits comfortably with bounded diagnostics (`10 × 336`) and Kiro balance (`+320`).
  - All 2x strip widths (`36`, `6 + 12*len`, `14`, max `3066`) and heights (`36`) as well as bars (`220×36`) are strictly even, so 2×2 downsampling to 1x (`width/2 × height/2`) is exact.
  - `Scratch` (`[]u8`, `>= 65,536` bytes, 16-byte aligned) specifies overflow-safe range and disjointness checks against `Model` and nested `input` slices, while permitting `activate` IDs borrowed from the current view.
- **Dirty-bit contract**: All 8 dirty components (including strip-level `is_usage_unavailable` and `has_warnings`, and `refresh_interval` under `controls`) form a clean bi-implication with generation advancement.

### 4. Pixel Contract & Offline Provenance — Pass
- **1x reduction**: Premultiplied integer block reduction `A = (S + 2) / 4`, `C = (sum(c_i * a_i) + S / 2) / S` (black at `A == 0`) avoids intermediate 8-bit premultiplication quantization and fits `u32` (`<= 260,610`).
- **Template artwork masks**: Independently verified `tiny-skia-0.11.4/src/painter.rs:78` sets `anti_alias: true` in `Paint::default()` and `scan/path_aa.rs` uses 4× supersampling (`SUPERSAMPLE_SHIFT = 2`), making a pure Python stdlib offline regenerator feasible and bit-exact against captured frozen references.
- **Colored bars**: 8×8 grid at `(2i+1)/16` with rounded-rectangle closest-point predicate in binary64 is exact relative to rational Python `Fraction` arithmetic for every `binary32` fill width `w in [6, 218]` and dyadic border geometry (`±0.75`). SourceOver and unpremultiply integer formulas stay in `0..=255`.
- **Test seam**: Direct package-internal calls to `render_strip` / `render_usage_bar` cleanly cover frozen pixel tests whose inputs are unreachable via `Model.update`.

### 5. Verification Plan & Isolation — Pass
- **Lean & Oracle**: Covers finite set selection/toggles, token/generation monotonicity, dirty-bit bi-implication, title rounding, summary cents bounds, exact Budget cross-product classification, UTC borrow/countdown partitions, binary64 rational color threshold intervals, strip bounds, and 1x downsample arithmetic bounds, paired with differential execution against production Odin functions.
- **Quint, TLC & ITF Replay**: Standalone Quint Rust backend directed + random (`>= 400` samples, `40` traces, depth `12`) plus bounded TLC model check, strictly decoded and replayed against production reducers without seeding actual state from expected outputs.
- **Tool isolation & `check.py`**: Verified `.raven/raven` honors `RAVEN_LEAN_OLEAN` and `RAVEN_LEAN_OUT` (`cli/lean.odin:231,290`), and all listed `deps.py --forbid` directories (`vendor/gekko`, `vendor/raven`, `cli`, `ir`, `lean-odin`, `quint-odin`) exist. External consumer leak checking via `mem.Tracking_Allocator`, `otool -L` linkage checks, clean-baseline-before-negative-controls, and isolated `.raven/tray-model.<random>/` run directories satisfy all requirements.

---

## Non-Blocking Implementation Notes

1. **Menu entry count breakdown typo (`design.md` line 66)**: The maximum entry total (`62`) and capacity (`64`) are correct, but the inline sum reads `5 + 28 + 1 + 25 + 1 + 2 = 62`; the actual breakdown is `5` (top commands + `sep_top` + `budget_summary`) + `28` (vendor sections) + `1` (`sep_options`) + `26` (`refresh_interval`, `use_default_refresh`, `launch_at_login`, `launch_approval`, `show_cost`, `cost_only`, 10 `pie_*`, 10 `ratio_*`) + `2` (`sep_bottom`, `quit`) = `62`.
2. **Frozen reference capture**: When capturing the one-time offline `tiny-skia 0.11.4` reference masks and bars from commit `163980da7b7c6e8ac473dd12a56a056b564994a3`, keep all temporary build directories inside `.raven/` and check in only synthetic fixture artifacts plus provenance metadata under `odin/tray_model/` so `check.py` remains completely independent of Rust/Cargo.

---

## Missing Evidence (Expected at Design Stage)

- No `.raven/tray-model-check.log` or per-stage verification logs exist yet.
- Implementation, Lean proofs (`.raven/raven lean prove`), differential oracle execution, Quint/TLC runs, ITF replay, external `usage_windows` consumer run, `deps.py` / `otool -L` checks, frozen reference captures, and negative controls remain pending implementation.
