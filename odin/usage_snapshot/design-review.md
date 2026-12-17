APPROVED

# Independent Design Review: `odin/usage_snapshot`

## Verdict

`odin/usage_snapshot/design.md` is **APPROVED** for the design stage.

This approval is scoped strictly to the design specification and mathematical proof contracts (`proofs/Verified.lean`). Production implementation, external consumer tests, offline oracle differentials, Quint model checking and replay, measured memory/latency benchmarks, targeted mutation checks, and the full repository test suite remain pending for subsequent stages.

## Independent Verification Against Reference, Sibling Packages, and Migration Inventory

1. **Boundary and Odin package surface (`odin/usage_sources`, `odin/usage_windows`)**
   - Single headless package `odin/usage_snapshot` importing only `core:*`, `../usage_sources` (`S`), and `../usage_windows` (`W`), with no file I/O, ambient clock, timezone database, transport, persistence, provider limits, UI, or verification imports.
   - Aligns directly with `S.View`, `S.Event`, `S.FileReport`, `S.Coverage`, `S.Stop` in `odin/usage_sources/scanner.odin` and `W.Decimal`, `W.Instant`, `W.DayTable`, `W.OffsetSegment`, `W.Cycle`, `W.aggregation_interval`, `W.machine_filter_build`, `W.aggregate_events`, `W.build_blocks`, and `W.exact_event_cost` in `odin/usage_windows/*.odin`.
   - Synchronous owner-thread `init`/`begin`/`finish`/`cancel`/`view`/`destroy` with double-bank atomic swap, explicit scratch cleanup, and non-reentrant `Stop` checks satisfies `odin-package-design` and `odin-coding` ownership rules.
   - Memory caps are internally consistent: 2 request copies (`2 × 16 MiB`) + 2 result banks (`2 × 256 MiB`) + scratch (`256 MiB`) ≤ `800 MiB` peak live allocator payload. Complexity `O((N+F+K+M) log(N+F+K+M+1) + N log(D+Z+1) + MD + Z²)` accurately reflects `W.offsets_validate`'s `O(Z²)` pairwise check and `W.aggregate_events`'s per-machine `O(D)` table validation.

2. **Replacement, generation fencing, and rate-revision ordering (`I1`)**
   - Strictly increasing nonzero `u64` ticket serials, single pending slot with supersession on valid `begin`, one-shot consumption on matching `finish`, and `StaleTicket` precedence prevent late completions or old errors from corrupting newer work.
   - Rebuilding projections from complete scanner winner views on every commit (including `Reuse` and `Resume`) avoids append-delta drift and cleanly handles corrections, removals, truncations, rotations, and rate repricing.
   - Per-`(machine, epoch)` high-water mark enforcement (rejecting zero/decreasing generations and regressing `Fresh` cutoffs, retaining marks across `Missing`) and monotonic rate-book revision checks with exact content equality for equal revisions are sound.

3. **Pricing and exact fixed-scale arithmetic (`I2`)**
   - Verified against `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/crates/ai-usage-core/src/pricing/{engine,fallback_table,antigravity}.rs` and `tests/pricing_tests.rs`.
   - All Antigravity schedule rates and UTC cutovers (`1796083200` for `gemini-4-argon`/`gemini-4-carbon`, `1798761600` for `gemini-3.8-flash`) and `PR1` numeric vectors (`$0.300350` for `pricing_tests.rs:123` and `$0.0004545` for Sonnet defaults with zero input) match independently.
   - Computing in exact integer `1/100` picodollars (`10^-14` USD) with checked `u128` arithmetic represents absent `read` (`1/10` → `10r`), `5m` (`5/4` → `125r`), and `1h` (`2` → `200r`) with zero intermediate rounding, then rounds once per event by nearest-even to picodollars (`≤ 2^96 - 1`), guaranteeing exact compatibility with `W.Decimal` (`scale ≤ 12`).
   - Rejecting inconsistent creation splits (`5m + 1h > creation`) as unpriced (`InvalidSplit`) while retaining all four primary token counters is a clear semantic improvement over Rust `engine.rs` (which could overbill more tokens than `creation`).

4. **Time intervals, aggregation, 5-hour blocks, and budget (`I3`)**
   - Verified against `crates/ai-usage-core/src/state/reset_window.rs`, `aggregation/blocks.rs`, `dashboard/sessions.rs`, and `odin/usage_windows/{calendar,buckets,blocks,dashboard,rolling}.odin`.
   - Replacing legacy SQLite proportional shares, live-day watermarks, and persisted reset baselines with raw coverage intersection and per-request `W.aggregation_interval` recomputation eliminates legacy approximation drift while preserving pinned active-start coverage semantics (`TM3`).
   - Exact rational `(num, den)` pairs for budget percentage (`100S/B`) and visual fraction (`min(S,B)/B`) avoid `W.Decimal` `InexactCost` failures on non-terminating ratios like thirds while preserving `S + remaining = B + overage` and `[0, 1]` clamp (`TM2`).
   - Requiring inception coverage or a proven quiet 5-hour gap before the first relevant chain for exact 5-hour block context accurately captures the regenerative reset property of `blocks.rs`.

5. **Coverage quality and multi-machine observability (`I4`)**
   - Verified against `crates/ai-usage-core/src/aggregation/merge.rs`, `dashboard/sessions.rs`, `verification/AppInvariants.lean`, and `frontend/src/{currentViewMetrics,effort,machineObservability}.ts`.
   - Explicit separation of `Current` (Fresh only) vs `Historical` (Fresh + Stale), `Exact`/`Partial`/`Unavailable` quality, independent token vs cost quality, `NoData` retention of the prior published view on total failure, and session-count downgrade rules on blank IDs or coverage gaps match or improve upon the reference.

6. **Source and case reconciliation (`docs/migration/sources.tsv`, `docs/migration/cases.tsv`)**
   - Independently re-verified the snapshot-tagged inventory against `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`:
     - `sources.tsv`: **193** snapshot-tagged paths total (**183** present in the supplied reference tree; **10** absent `frontend/tests/*.test.ts` paths recorded honestly as inventory-only).
     - `cases.tsv`: **290** snapshot-tagged rows total (**274** present; **16** inventory-only across those 10 absent frontend test files).
   - Replacement decisions (replacing HTTP LiteLLM cache, SQLite/watermark proportional shares, stale baseline repair, wire formats, and Rust Aeneas extraction smoke with immutable offline rate books, raw winner rebuilds, recomputed cycles, typed Odin views, and Lean/Quint verification) are explicitly justified and match `docs/migration/README.md`.
   - All ten acceptance fixture IDs (`AG1`, `PR1`, `PR2`, `TM1`, `TM2`, `TM3`, `Q1`, `RF1`, `RF2`, `PF1`) are distinct, independently specified against offline oracles, and cover Gate 2 requirements.
   - **Remaining gaps** (correctly kept open for implementation/test stages): absent bodies for the 10 `frontend/tests/*.test.ts` files (mitigated by verifying against `frontend/src/*.ts` and independent fixtures `AG1`, `Q1`, `RF2`); all 10 fixture implementations; external consumer binary; Quint model + ITF replay; debug/optimized Odin tests; memory/latency measurements at 1k/10k/cap; targeted mutation/restore check; full repository `mise run test`.

## Non-Blocking Implementation Notes

The following clarifications do not block design approval and should be enforced directly during implementation:

1. **Hourly and six-hour graph rollups (`View` surface & `TM1`)**: Section `I3` requires graph rollups for hourly and six-hour display to aggregate selected events directly by `(local date, floored wall seconds, ...)` using event offsets before losing local-day information (merging repeated wall labels), and `TM1` requires testing six-hour alignment and UTC buckets straddling local midnight. Ensure `View` exposes these selected hourly and six-hour rollup slices (or a typed rollup projection built during `finish` from the selected events with parallel unpriced/estimated counts) rather than attempting to derive them later from UTC quarter-hour rows.
2. **Empty effective selection guard before `W.build_blocks`**: `odin/usage_windows/blocks.odin` filters blocks with `range_start <= b.last && b.start < range_end`, which returns a spanning block if invoked with `range_start == range_end`. Explicitly skip `W.build_blocks` and emit zero blocks whenever the effective selected interval is empty (matching `I3`: "none for empty selection").
3. **Equal-generation requery cutoff (`I1`)**: Enforce that equal `generation` on the same `(machine, epoch)` requires identical `observed_through` and `since` bounds, whereas strictly increasing `generation` requires non-regressing `observed_through` for `Fresh`.
4. **Reserved synthetic model names vs overrides (`I2`)**: Enforce "Reserve unknown and angle-bracket synthetic names as unpriced" either by rejecting normalized `"unknown"` and `"<...>"` keys when validating `RateBook` overrides or by short-circuiting them before override lookup.
5. **Antigravity schedule normalization (`I2`)**: Apply the same six recognized provider prefixes (`anthropic/`, `openai/`, `google/`, `gemini/`, `vertex_ai/`, `bedrock/`) and bounded snapshot suffix stripping (`:0`, `-YYYYMMDD`, `-YYYY-MM-DD`) when matching `agy` scheduled model names.
6. **Unavailable active summary & canonical budget ratios (`I3`/`I4`)**: When the active summary has `Unavailable` coverage (no observed overlap in the active cycle while `finish` succeeds on the selected interval), budget `spent`, `remaining`, `overage`, `percentage`, and `visual_fraction` must all be absent with `Unavailable` quality rather than substituting `$0`. When available with a positive cap, reduce rational pairs `(num, den)` by `gcd` (with `0/1` for zero spend) for canonical test equality.
7. **Empty required machines vs `NoData` (`I4`)**: Trigger `NoData` only when the post-selector required machine set is nonempty and zero required machines have an admitted input (`Fresh`, or `Stale` under `Historical`). Empty `bindings` or an active selector matching zero enabled bindings succeeds with `Exact` empty usage.
8. **Calendar and offset boundary checks (`I3`)**: Validate each day's `[start, end - 1ns]` shifted local date against `day.date` (not `days[last].end`, which belongs to the next day outside `table`), validate each offset segment's `start` and `end - 1ns` where they fall within `[days[0].start, days[last].end)`, and require strictly ordered non-overlapping segments (`seg[i].end <= seg[i+1].start`) prior to binary search.
9. **Owner lifecycle errors**: Calling `view`, `begin`, `finish`, or `cancel` on a zeroed, uninitialized, or destroyed `Owner` returns `InvalidState`; calling `view` on an initialized `Owner` before its first commit returns `NoSnapshot`.
10. **Machine-wide `latest_event`**: Compute per-machine `latest_event` strictly before `min(now, observed_through)` across the machine's supplied `S.View` prior to directory filtering (matching `merge.rs` machine observability), even when the machine is excluded from `Current` totals.

## Formal Proofs Authored

Independent mathematical contracts and proofs are checked in at [Verified.lean](proofs/Verified.lean) using Lean 4 stdlib only, with zero `sorry`, zero postulates, and zero custom axioms:

- **I3 / PF1 — Disjoint partition conservation (`partitionBy_keys_nodup`, `partitionBy_conserves_totals`, `partitionBy_conserves_totalTokens`, `sumTotals_filter_split`, `partitionBy_group_fits_fixed_width`)**: Proves by list induction that partitioning any event list by any decidable key function yields duplicate-free keys and conserves every additive column (`events`, `input`, `output`, `creation`, `read`, `totalTokens`, `cost`, `unpriced`, `estimated`), and that grand-total `u64` / 96-bit bounds guarantee overflow-free representability for every individual group.
- **I2 / PF1 — Tiered pricing, creation split, exact scaling, and nearest-even rounding (`tier_reconstruct`, `tierCost_flat`, `splitCreation_valid_conserves`, `splitCreation_invalid_iff`, `defaultRead_exact_ratio`, `default5m_exact_ratio`, `default1h_exact_ratio`, `roundHalfToEven100_error_bound`, `roundHalfToEven100_exact_multiple`, `roundHalfToEven100_midpoint_even`, `roundHalfToEven100_mono`, `roundHalfToEven100_fixed_bound`, `eventTotals_invalidSplit_unpriced`, `pr1_ties_to_even`, `pr1_pricing_tests_123`, `pr1_sonnet_defaults_zero_input`)**: Proves tier reconstruction, valid creation conservation and equivalence to the reference expression, invalid-split rejection without overbilling, exact 1/100 picodollar rate ratios, half-unit rounding error bound, midpoint evenness, monotonicity, 96-bit post-round bound, and executable `PR1` boundary vectors.
- **I3 / PF1 — Budget conservation, clamp, and 128-bit safety (`budget_conservation`, `budget_remaining_or_overage_zero`, `budget_visual_clamped`, `budget_visual_full_at_or_over_cap`, `budget_pct_identities`, `budget_fixed_width_safe`)**: Proves `S + remaining = B + overage`, mutual exclusion, `[0, 1]` visual clamp, and `100S < 2^128` safety for 96-bit fixed-scale inputs.
- **I3 / I4 — Half-open intervals, clipping, regenerative 5-hour block reset, and coverage quality (`instLt_iff_flatNs_lt`, `inHalfOpen_iff_flatNs`, `inHalfOpen_empty`, `antigravity_cutoff_equiv`, `clipInterval_valid`, `replayBlocks_regenerative_reset`, `current_admits_only_fresh`, `missing_never_admitted`, `costQuality_downgrades_on_unpriced`, `costQuality_downgrades_on_estimated`, `costQuality_preserves_unavailable`)**: Proves half-open instant equivalence, future interval collapse, regenerative block-phase invariance across any 5-hour quiet gap regardless of unseen prior history, `Current`/`Historical` eligibility, and cost/token quality separation.
- **I1 / PF1 — Ticket fencing, high-water marks, and rollback (`finishSuccess_mismatched_cannot_publish`, `beginOp_failed_preserves_state`, `superseded_ticket_cannot_publish`, `cancel_prevents_commit`, `finishSuccess_one_shot`, `finishFailure_preserves_published`, `markUpdate_monotone`, `destroyOp_prevents_publish`)**: Proves mismatched, superseded, cancelled, duplicate, and post-destroy tickets cannot publish; failed `begin`/`finish` preserves published data, marks, and rate revisions; accepted commits preserve monotonic generations, non-regressing `Fresh` cutoffs, and retained marks across `Missing`.

*Proof scope*: These theorems certify the mathematical contracts over pure Lean models; they do not certify external timezone tables, file I/O, JSON decoding, allocator behavior, or Odin compiler code generation.

## Verification Evidence

- **Lean proof & axiom audit**:
  - Command: `mise exec -- .raven/raven lean prove odin/usage_snapshot/proofs/Verified.lean`
  - Exit status: `0`
  - Complete log: `.raven/ai-usage-gauge-1a6192fc7a80/snapshot-design-review.SCZMejAn/lean-prove.log`
  - Result: `axiom audit ok: odin/usage_snapshot/proofs/Verified.lean (708 declarations, 300 theorems, only propext/Classical.choice/Quot.sound)` (warnings treated as errors; zero `sorry`, postulates, or custom axioms).
- **Independent inventory & pricing/DST oracle check**:
  - Exit status: `0`
  - Complete log: `.raven/ai-usage-gauge-1a6192fc7a80/snapshot-design-review.SCZMejAn/review-check.log`
  - Result: Verified `193` snapshot-tagged sources (`183` present, `10` inventory-only `frontend/tests/*.test.ts`), `290` snapshot-tagged cases (`274` present, `16` inventory-only), `PR1` exact rational vectors (`6007/20000`, `909/2000000`), and `TM2` New York DST lengths (`23h`, `25h`).
