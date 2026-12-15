# Usage windows: tests, results and limitations

Scope: `odin/usage_windows` only. Paths below are relative to the repository root. All fixtures are synthetic and in memory. No test reads a clock, file, environment variable, network or credential.

## Status

**Last verified result** (`review-loop.md`, `.raven/port-check.log`): 68/68 native tests (`-vet`, bad memory fatal), `mise run test` exit 0, 40/40 `check.py` stages exit 0 (Lean correspondence, Lean mutant, shrink, `build-bench` and `bench` included), 0 leaks. The 60-cell 1k/10k/100k benchmark matrix passed on Apple M4 (Darwin 25.5.0, arm64, seed 20261215); numbers are in `.raven/usage_windows/bench/report.{json,md}`.

**Pass 12 additions are written but not run** (`odin`, `mise` and `python` were refused at an approval prompt, so they have no exit status; the next `check.py` run is the evidence): `SeriesQuality.Daily` assertions, `dashboard_daily_test.odin` (plain daily series against a linear rescan with fractional costs and four token columns), the Quint `Choose` action, bucket underflow fault, directed runs `legacyFallbackRun`, `retentionInteriorRun`, `bucketOverflowRun` and witnesses `w_legacy_source`, `w_interior_source`, plus the matching ITF replay of `choose_source`. Scope narrowing: retention-interior and legacy-completeness decisions are model inputs; their derivation, daily rows, legacy allocation and `aggregate_events` are covered by the differential oracle, not Quint.

`check.py` (run as `mise exec -- python -B odin/usage_windows/check.py`) requires every stage in `REQUIRED_STAGES` to have a complete log ending in `[ok]`, nonzero ITF traces whose actions include Exact, Today, Bucket and Choose, and at least one passing directed Quint test.

## Commands to run (coordinator)

Run in the foreground from the repository root, and keep each exit status and log path:

```
mise run build:cli
mise exec -- odin test odin/usage_windows -custom-attribute:raven_checked,raven_wrap -out:.raven/usage_windows_test
mise exec -- python odin/usage_windows/tools/verify.py
mise run test
```

`verify.py` writes its logs to `.raven/usage_windows/logs/`. Only the native test command is needed for the tests described below. The replay, Quint and Lean stages are separate evidence (see `odin/usage_windows/implementation.md`).

## Test inventory

| File | Tests | Covers |
| --- | --- | --- |
| `odin/usage_windows/decimal_test.odin` | parse, canonical form, malformed text, make rules, exact add, overflow with no partial output, compare, mul/div exact and errors, wide intermediate, to-string round trip, bigint | I2 numeric: 0.1+0.2, signs, 28 places, thirds, max plus one, bad scale |
| `odin/usage_windows/calendar_test.odin` | ordinal round trip, weekday and successor, date parse, `days_between`, day-table validation, lookup boundaries, New York cycles, hourly fall-back and half hours, hourly failures, custom hours, month rollover and leap year, midnight-gap adapter boundaries | I1 calendar matrix |
| `odin/usage_windows/rolling_test.odin` | half-open exact windows, filters, session scan, legacy decision matrix, allocation, zero weight and inexact, partial uses retained sessions, retention scenario, watermark, watermark validation, historical and legacy precedence, remote and local sources, errors and empty days, selected day and reset cycle, snapshot equals borrowed | I1, I3, I4 directed cases |
| `odin/usage_windows/aggregate_test.odin` | Tokyo single date, chart buckets, negative floor, midnight-straddling bucket, explicit errors, blocks (cross-midnight, gap, order, range), directory and session totals, scalar kernel tables, floors and guards, stable sort | I5 output and kernel guards |
| `odin/usage_windows/oracle_test.odin` | `test_differential_selected_period`, `test_differential_exact_scans`, `test_differential_split_additivity_fixed_authority`, `test_differential_aggregate_events` | Differential tests, below |
| `odin/usage_windows/dashboard_test.odin` | machine filter semantics and allocation failure, `CostRecord` day/period selection (edges, filter, empty/reversed, bad rows), fall-back wall-clock series (coalesced repeated hour, 25 h day, 15 min/hourly/6 h/daily, directory/effort breakdown, estimated dominance), plain daily rows, error matrix, allocation failure, 24 seeded rescans against an independent oracle | I3 machine filter, I5 composition |
| `odin/usage_windows/alloc_test.odin` | allocation failure in selected period, in exact scans and totals, in aggregate and blocks, in snapshot and dirset; results survive release of input and scratch; repeated queries are stable and leak free | Ownership |

## Independence of the differential tests

`oracle_test.odin` is the test-only oracle required by `design.md`. It rescans the original rows per candidate day and key, uses its own boundary walk and its own exact arithmetic, and compares full results and errors. It must not call production predicates, grouping, calendar, allocation or rounding helpers. **This independence has not been audited in this pass** because the 997-line file was not read. Whoever first runs it should confirm that by search: any reference in `oracle_test.odin` to `instant_in_window`, `dir_matches`, `decimal_add`, `decimal_mul_div`, `day_index_for_instant` or `choose_source` weakens the claim. Calls to those names may legitimately appear only in the production-side half of each comparison.

Coverage claimed by the test names: overlapping windows, out-of-order events, empty days, boundaries, filters, fixed seeds, and split additivity only for fixed source authority (changing endpoints can change interior policy, as `design.md` warns).

## Known gaps and limitations

* **Pass 7 code has no result yet.** Its runtime behavior is unknown until `check.py` runs.
* **Benchmarks.** `bench/main.odin` and `tools/bench.py` implement the 1k/10k/100k matrix (sparse/dense keys, sorted/shuffled, 1 and 100 overlapping windows; setup, raw scan and aggregated-session scan; median time, allocations, peak bytes, seed 20261215). Numbers are written by the `bench` stage to `.raven/usage_windows/bench/report.{json,md}` with build flags and hardware. None were measured in the session that wrote them.
* **Quint scope.** The model and replay cover the single-partition rule, exact scans and bucket floor (positive and negative). Legacy, retention, `aggregate_events`, daily rows and dashboard composition are covered by Odin directed and differential tests only.
* **Finite random coverage.** Fixed-seed differential runs sample the input space and cannot prove unbounded correctness. Lean and Quint are the separate evidence.
* **Lean mutant check.** `KernelCorrespondence.lean` ties the extracted kernel to the contracts; `mutant-lean` fails only inside `in_half_open_spec`.
* **Stricter than Rust.** Allocation division returns `InexactCost` where Rust Decimal may round. Tests assert the explicit error, not a rounded value.
* **Zone data.** Tests use hand-built day tables (`build_days` in `odin/usage_windows/testutil_test.odin`) with fixed rules for Tokyo, Kolkata and New York 2026. Zone-database accuracy is outside this package.
* **Not ported.** Block anchors and a timezone-database adapter. `dashboard/query.rs` could not be read in pass 7; the dashboard composition follows `design.md` I3/I5.
* **Risks if the first run fails.** Most likely: compile errors in files not read here; the `raven-ir` extraction of `kernel/kernel.odin`; Lean `simp`/`omega` steps; Quint typechecking. Fix in that order, because later stages depend on a compiling package.

## Changes made in this pass

See `implementation.md`, "Pass 7", for the list of source and test changes.
