# Usage windows: implementation

Implements `design.md` as an Odin package (`dev-2026-12`, macOS) under
`odin/usage_windows`. Reference: `crates/ai-usage-core` at fd49d63, read with
`git show fd49d63:<path>` because `.raven` links outside the sandbox.

## Status, stated plainly

**Last verified state** (review of pass 7 content, `review-loop.md`): 68/68
native tests with `-vet` and bad-memory failure, `mise run test` exit 0, 40/40
`check.py` stages exit 0 (Lean correspondence, Lean mutant, multi-step shrink,
`build-bench`, `bench`), 0 leaks. The 60-cell 1k/10k/100k benchmark matrix
(Apple M4, Darwin 25.5.0 arm64, seed 20261215, `-o:speed` with the Raven
attributes and `-vet`) passed with inline oracle and sorted-vs-shuffled digest
checks; results are in `.raven/usage_windows/bench/report.{json,md}` and the
log `.raven/usage_windows/logs/40-bench.log`.

**Pass 12 (this pass) is written but unverified**: `odin`, `mise` and `python`
were refused at an approval prompt, so nothing below was compiled, run or
proved. The next `check.py` run is the first evidence. Changes:

* F4-quality: `SeriesQuality {Timestamped, SessionEstimated, Daily}` in
  `dashboard.odin`; `SeriesPoint.quality` uses it and plain daily series emit
  `.Daily` (design.md:85; `SessionRecord.quality` stays `Quality` so session
  input cannot forge `.Daily`). `test_cost_series_plain_daily_uses_daily_rows`
  asserts it, and the new `dashboard_daily_test.odin` differentially rescans
  plain daily series (fractional costs, four token columns, touched days).
* F3: the model gains `Choose` (replayed against production `choose_source`,
  source ordinals 0..6 with invariants stated as exclusivity rules), bucket
  underflow fault 6, directed runs `legacyFallbackRun`, `retentionInteriorRun`,
  `bucketOverflowRun`, witnesses `w_legacy_source` and `w_interior_source`;
  `driver.odin.in`, `check.py` (`REQUIRED_ACTIONS` includes Choose) and
  `tools/verify.py` (witness list) follow. **Explicit scope narrowing:** the
  retention-interior and legacy-completeness decisions enter the model as
  inputs; computing them from dates and rows, daily rows, legacy allocation and
  `aggregate_events` grouping stay covered by the differential oracle
  (`oracle_test.odin`, `aggregate_test.odin`, `dashboard_daily_test.odin`) and
  the Lean kernel correspondence, not by Quint/ITF. Extracted `kernel.qnt` is
  type-checked (`quint-check-kernel`) but not imported by the model.
* Minors: `decimal_to_string` allocates its exact length; `select_cost_points`
  documents that it validates timestamps only. Not done: broad `@(private)`
  marking of internal helpers, because the bench and replay packages and the
  tests could not be rebuilt to prove nothing else depends on them.

Passes 8 to 11 below were blocked, no-code-change retries and are superseded by
the state above; they are kept only as history.

## Pass 8 (retry after verify failure): read-only, no code change

`.raven/port-check.log` resolves outside the allowed directories and could not
be read. `mise exec -- odin test ...` and `odin check ...` were refused at an
approval prompt, so nothing was compiled or run. Source was not edited, because
changing unverified pass-7 code blind would hide the real failure.

What was checked by reading: every helper that `dashboard.odin` calls
(`string_cmp`, `opt_string_cmp`, `make_indices`, `sort_indices`,
`dirset_contains`, `instant_*`, `day_index_for_*`, `day_interval`,
`offset_lookup`, `offsets_validate`, `totals_add_parts`, `totals_total`,
`clone_*`, `delete_*`, `validate_*`, `date_ordinal`, `SECONDS_PER_DAY`) is
defined in the package with a matching name. Signatures and types were not
re-proved, so compile errors remain possible.

State is unchanged from pass 7: pass-7 work is unverified. First step for a
session that can run tools: `mise exec -- odin test odin/usage_windows -vet
-custom-attribute:raven_checked,raven_wrap
-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/loop-usage`, then read
`.raven/port-check.log` and the first failing stage log, then
`mise exec -- python -B odin/usage_windows/check.py`.

## Pass 11 (retry after verify failure): blocked, no code change

`mise exec -- odin test ...` (piped and unpiped) was refused at an approval
prompt, and `.raven/port-check.log` resolves to a path outside the allowed
directories, so `tail` and `Read` of it were refused. Nothing was compiled or
run; no source was edited. The verify failure (attempts 1-16) is undiagnosed and
pass-7 work (dashboard, bench, model, Lean converse) is still unverified. Next
step is unchanged from pass 8.

## Pass 10 (retry after verify failure): blocked, no code change

`mise exec -- odin test ...` (with and without a pipe) needed approval and was
not granted; `.raven/port-check.log` resolves outside the allowed directories
and could not be read. Nothing was compiled or run, so the verify failure is
still undiagnosed and pass 7 (dashboard, bench, model, Lean converse) is still
unverified. No source was edited, to avoid stacking blind changes on unverified
code. Next step for a session that can run tools is unchanged from pass 8.

## Pass 9 (retry after verify failure): read-only again, no code change

`mise`, `odin`, `git` and every read of `.raven/port-check.log` were refused at
an approval prompt or by the allowed-directory rule, so no log, compile or test
output was available and nothing was run. No source was edited.

Checked by reading `dashboard.odin` in full against the package: every helper it
calls exists (`grep` of the definitions), `Totals` fields (`cost`, `input`,
`output`, `creation`, `read`), `CostRecord` fields, the `Error` members it
returns (`InvalidCalendar`, `MissingBoundary`, `InvalidPartition`), `Index_Less`
and `SECONDS_PER_DAY` (`instant.odin:8`) match. No compile error was found by
reading, but the real verify failure remains undiagnosed. Pass 7/8 work is still
unverified. First step for a session that can run tools is unchanged from pass 8.

## Pass 7 (review-loop.md F3 part, F4, F5, minors)

| Finding | Change | Verified by |
| --- | --- | --- |
| F4 machine-scoped `DirectoryFilter` | `dashboard.odin`: `MachineSelector`, `MachineFilter`, `machine_filter_build/_matches/_active/_destroy`. Inactive (no selectors) accepts all; active needs the machine listed and a present directory in that machine's set; empty set matches nothing; duplicate machines merge by union; empty machine name is `InvalidPartition`. `dirset_contains` (strict membership) added to `filter.odin`. | `dashboard_test.odin` (`test_machine_filter_*`) |
| F4 `CostRecord` day/period selection | `select_cost_points`, `select_cost_points_for_day`, `cost_points_total`: `start <= t < end` via the scalar kernel, empty/reversed windows select nothing before any lookup, stable index order, checked sum. Returns indices so borrowed `models` slices are never copied. | `test_cost_point_selection` |
| F4 cost-series projection | `cost_series` (`SeriesGranularity` 15min/hourly/6hour/daily, `by_directory`, `by_effort`, machine filter). Sessions: window first, then local day from the validated `DayTable`, wall second from the instant-specific `OffsetSegment`, floored to the width, bucket = day start + floored wall seconds (repeated wall times coalesce); an offset-derived date that disagrees with the table is `InvalidCalendar`. Plain daily (daily, no breakdown, inactive filter) uses daily rows of every touched date. `SessionEstimated` dominates a group. Checked decimal and token sums; results own their strings (`series_destroy`). | `test_cost_series_*`, `test_differential_cost_series_against_rescans` |
| F5 benchmark matrix | `bench/main.odin` (package `main`, not part of the library), `tools/bench.py`; `verify.py` stages `build-bench` and `bench`, both in `REQUIRED_STAGES`. Report: `.raven/usage_windows/bench/report.{json,md}` | next `check.py` run |
| F3 directed negative floor | `bucketNegativeFloorRun` in `model/usage_windows.qnt` (-1 -> -900, -900 -> -900, -901 -> -1800) | `quint-directed` |
| Minor 1 | `floor_multiple_fits_of_representable` in `KernelCorrespondence.lean` (converse of the guard) | `lean-correspondence` |
| Minor 2 | `@(private)` on scratch types (`Item`, `Item_Ctx`, `Src_Kind`, `Agg_Ctx`, `Block_Acc`, `Block_Ctx`, `Total_Ctx`, `String_Ctx`, dashboard scratch). Procedures and `Big` were left public: a blind mass annotation could break replay/driver imports. | compile |
| Minor 3 | daily rows now assert output/creation/read tokens; `dec_micros` asserts `scale <= 6` | `test_differential_aggregate_events` |
| Minor 4 | `test_interval_quarter_hour_zone` (+05:45) and `test_interval_midnight_fold_adapter_boundaries` | `calendar_test.odin` |
| Minor 5 | `decimal_to_string` returns `(string, Error)`; allocation failure tested | `test_decimal_to_string_roundtrip` |
| Minor 6 | status prose in this file and `tests.md` updated | review |
| Supporting | `totals_add_parts` (shared by `totals_add`), `offsets_validate` + `offset_lookup` (so a series validates offsets once, not per row; `offset_at` unchanged in behavior) | compile and existing tests |

**Explicitly narrowed (F3 remainder).** The Quint model and ITF replay still
cover the single-partition today rule, exact scans and the bucket floor, plus
the new directed negative-floor run. Legacy partitions, retention interior days,
`aggregate_events`, daily rows, dashboard composition and decimal/overflow
behavior are **not** in the Quint model or the replay: they are covered by
directed and differential Odin tests, the allocation-failure tests, and (for
the scalar kernel) the Lean correspondence proofs. Extending the model and the
typed replay manifest blind, without being able to run codegen, would risk
breaking the 40-trace replay and tamper stages. `kernel.qnt` is typechecked
(`quint-check-kernel`) but is not imported by `usage_windows.qnt`.

**Open after pass 7:** whether anything above compiles; measured benchmark
numbers (produced by the `bench` stage, not by this pass); `Big` and
procedure-level `@(private)`.

## Pass 6 (retry after verify failure): one root-cause fix, still unverified

Again `odin`, `mise`, `python`, `.raven/raven` and every read under `.raven/*`
were refused (`.raven` is a symlink outside the allowed directories), so
`.raven/port-check.log` could not be read and nothing was compiled or run.

Found by reading (not by running): `proofs/KernelCorrespondence.lean` used
`token_guard_exact` in `add_u64_spec`, but that lemma lives only in
`tests/usage_boundaries/Arithmetic.lean`, while `tools/verify.py` builds
`Checked.lean` from `Kernel.lean` plus the correspondence file alone. The name
was undefined, so `lean-correspondence` (and therefore `mutant-lean`, which only
means something after a clean proof) could not pass. Fixed by repeating the
lemma, with the proof proven by `mise run test`, in the correspondence file.
`hours_to_seconds_value` now falls back to the proven `unfold`/`ite_eq_left`
form if `simp` does not close the goal.

This is the most probable cause of the failed verification, not a confirmed one.
Other guessed lemma names in that file (`Int64.toInt_add`, `Int.bmod`, `Int.tmod`
facts) may still fail; read `.raven/usage_windows/logs/*lean-correspondence*.log`
first. F3 model rows, F4, F5 and minors 1-4 remain open and untouched, as they
need compile/test cycles.

## Pass 5 (retry after verify failure): no code change, blocked

The `verify` node reported `passed: false` for `.raven/port-check.log`, but that
path is a symlink to a directory outside the allowed working directories, so it
could not be read. `odin`, `mise`, `python` and `.raven/raven` were again
refused at an approval prompt, so no compile, test, proof or Quint run was
possible. Because nothing could be compiled, **no Odin, Lean, Quint or harness
source was changed in this pass**: editing verified code blind (the 58 native
tests, the 35 passing stages of pass 3) risks turning a known-good state into a
compile failure, and the pass-4 Lean/harness edits are already unverified.

State is therefore unchanged from pass 4. The most likely cause of the failing
verification is the unverified pass-4 work, in this order: `lean-correspondence`
(guessed lemma names such as `Int64.toInt_add`, `Int.bmod`, `Int.tmod` facts),
then `mutant-lean` (it also "fails" when the proof does not elaborate, so it is
meaningless until `lean-correspondence` is clean), then the `tamper-result`
step-index change. A session able to run tools should read
`.raven/usage_windows/logs/*lean-correspondence*.log` first.

Still open and unchanged: F3 model rows (negative `bucketFloorRun`, legacy,
retention, `aggregate_events`), F4 (machine-scoped `DirectoryFilter`,
`CostRecord` selection, cost-series projection), F5 benchmarks, and minors 1-4.

## Pass 4 (review-loop.md F1, F2, part of F3)

Written, unverified (no tool could run):

* **F1.** `proofs/KernelCorrespondence.lean` is appended to the extracted
  `.raven/usage_windows/Kernel.lean` (stage `lean-correspondence`) and proves,
  about the extracted `UsageWindows.*` procedures: `in_half_open` equals flat
  nanosecond `start <= t < end` (and includes start, excludes end);
  `cached_part` plus the live range partition `[start, end)`; `choose_source`
  priority rules and totality; `floor_remainder` returns the Euclidean
  remainder in `[0, width)` for `width > 0` (discharges `Div_Nonzero` and
  `Div_No_Overflow`); `floor_multiple` is exactly `secs - remainder` when
  `floor_multiple_fits` (discharges `No_Overflow`), and the guard always
  evaluates; `add_u64_fits <-> add_u64 = some (a+b)`; `hours_to_seconds` is
  `hours * 3600`; `watermark_aligned` iff zero nanos and a multiple of 900. The
  `mutant-lean` stage extracts the boundary mutant (`>=` -> `>`) and requires
  the same file to fail to prove. Risk: lemma names (`Int64.toInt_add`,
  `Int.bmod`, `Int64.le_toInt`, `Int.tmod` facts) are guessed with `first`
  fallbacks; the first `lean-correspondence` log will show what to adjust.
  `mutant-lean` only means something once `lean-correspondence` passes (a
  proof that fails to elaborate would also "fail" the mutant).
* **F2.** `tools/verify.py` deletes `logs/*.log` on a full run; `check.py` reads
  `by_stage["quint-directed"]["log"]` instead of globbing; `REQUIRED_STAGES` now
  includes `build-runner-clean_root`, `build-runner-mutant_root`,
  `lean-correspondence`, `mutant-ir-extract-lean`, `mutant-lean`.
* **F3 (shrink only).** `tamper-result` now alters a step at index >= 2 so
  `shrink` minimizes a multi-step trace. The negative `bucketFloorRun`, legacy,
  retention and `aggregate_events` model rows were not touched.

Still open: F3 model rows, F4 (machine-scoped `DirectoryFilter`, `CostRecord`
selection, cost-series projection), F5 benchmarks, minors 1-4 (`@(private)`,
daily oracle columns, `+05:45`/midnight-fold tests, `decimal_to_string`
allocation errors). Each needs compile/test cycles.

## Pass 3 (review-loop.md findings F1-F5): harness only

This pass again could not run `odin`, `mise`, `python`, `.raven/raven` or read
`.raven/*` (it resolves outside the allowed directories; every command was
refused at an approval prompt). Only Read/Edit were available, so nothing here
is compiled or run.

Done (F2, unverified): `tools/verify.py` and `check.py` now use `.raven/raven`
(`ir`/`lean`/`quint` subcommands) instead of `bin/raven*`; `native-tests` and
`mutant-native-tests` run with `-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`;
a `quint-check-kernel` stage runs `quint check` on the extracted `kernel.qnt`;
`quint test` passes `--backend rust`; `check.py` requires every stage (obligations,
Quint extract/check, all eight witnesses, check-codegen, shrink,
shrunk-still-fails) and requires each log to end in `[ok]`.

Not done, and why: F1 (Lean correspondence and Lean mutant) needs the generated
`Kernel.lean` declaration shapes, which cannot be read here; guessing them
would add a proof file that fails `lean-prove`. F3, F4 (machine-scoped
`DirectoryFilter`, `CostRecord` selection, cost-series projection), F5
(benchmarks) and the minor polish items need compile/test cycles to land safely.
Next step for a session with tool access: run `mise run build:port-raven`, then
`mise exec -- python -B odin/usage_windows/check.py`; fix any stage the stricter
harness now reports; then take F1, F3, F4, F5 in that order.

## Review-fix pass (retry after `.raven/port-check.log` failure)

`.raven/port-check.log` resolves outside the sandbox and could not be read, so
this pass was driven by `review.md`. As in the first pass, `odin`, `mise`,
`quint`, `bin/raven*` and compound shell commands were denied: **the fixes
below are edited but not compiled or run.** Run `mise run test` and
`odin/usage_windows/tools/verify.py` to confirm.

| Finding | Change |
| --- | --- |
| B1 `verify:usage-scalar` failed | `kernel/` package removed; `scalar.odin` is the single-file kernel again (HEAD layout plus `cached_part`); `verify.py` targets `scalar.odin` and mutates it |
| B2 replay use-after-free | removed `free_all(context.temp_allocator)` from `apply_step` in `replay/driver.odin.in`; `verify.py` also decodes logs with `errors="replace"` so a bad byte can no longer crash it |
| B3 Lean unused variables | dropped `h` in `last_included_second` and `ha` in `add_u64_guard_iff` |
| M1 overlapping offset segments | `offset_at` rejects any overlapping pair with `InvalidCalendar`; directed test added (overlap rejected, adjacent accepted) |
| M2 duplicated kernel logic | `aggregation_interval` uses `hours_to_seconds`; `floor_mod_i64` delegates to `floor_remainder` |
| M3 Quint scope | `bucket` accepts negative instants (floor toward -inf; i64 underflow stays in Odin tests and Lean); `fault == 8` and `fault == 11` are now exact biconditionals; replay driver maps an unknown directory id to a name no row carries instead of `dir-2` |

**Still open (not done):** B3 Lean correspondence proof against the extracted
kernel and the Lean mutant check (needs the generated `Kernel.lean` shapes,
which could not be extracted here); M3 legacy/retention/aggregation in Quint;
M4 machine-scoped `DirectoryFilter`, `CostRecord` selection and cost-series
projection (not ported; decision belongs to the coordinator); M5 benchmarks;
minor items 1-3, 5, 6 (`@(private)` markings, daily token assertions in the
oracle, quarter-hour/midnight-fold calendar cases, `decimal_to_string` error
handling). Legacy cost overflow classification stays "not known zero" for
Rust parity.

## What was added

All paths are relative to the repository root.

| Path | Role |
| --- | --- |
| `odin/usage_windows/instant.odin` | `Instant` (i64 seconds, u32 nanos), checked shifts, floor division |
| `odin/usage_windows/bigint.odin` | 640-bit scratch integer used only by decimal arithmetic |
| `odin/usage_windows/decimal.odin` | exact signed decimal, 96-bit magnitude, scale 0..28, checked add/sub/compare, exact `c*w/r` |
| `odin/usage_windows/types.odin` | `Error`, `OptString`, row types, clone/delete helpers |
| `odin/usage_windows/calendar.odin` | Gregorian dates, validated `DayTable`, offset segments, reset-cycle intervals |
| `odin/usage_windows/scalar.odin` | scalar kernel in the Raven IR core fragment, a single file in `package usage_windows` (checked by `verify:usage-scalar` and extracted by `verify.py`); production calls these procedures directly |
| `odin/usage_windows/filter.odin`, `sort.odin` | directory set, stable index merge sort |
| `odin/usage_windows/rolling.odin` | `exact_event_cost`, `exact_session_cost`, legacy decision and allocation, `partition_cost`, `selected_period_cost`, snapshot, `selected_day_cost`, `reset_cycle_cost` |
| `odin/usage_windows/buckets.odin` | `aggregate_events` (daily and session projections) |
| `odin/usage_windows/blocks.odin` | `build_blocks` (five-hour blocks) |
| `odin/usage_windows/totals.odin` | `directory_totals`, `session_totals` |
| `odin/usage_windows/*_test.odin` | native tests (see "Tests") |
| `odin/usage_windows/model/usage_windows.qnt` | bounded Quint model, invariants, witnesses, directed runs |
| `odin/usage_windows/replay/driver.odin.in`, `replay/raven.model.json` | typed ITF replay driver template and codegen manifest |
| `odin/usage_windows/proofs/UsageWindowsProofs.lean` | independent Lean contracts |
| `odin/usage_windows/tools/verify.py` | runs every stage, keeps logs under `.raven/usage_windows` |

## Behaviour implemented (Rust → Odin)

* **Exact scans**: half-open `[start, end)`, `start >= end` is zero before any
  lookup, empty directory set accepts everything including an absent
  directory, absent differs from present-empty, duplicate selectors collapse.
* **`partition_cost`**: native flag always selects raw (even if empty);
  otherwise token totals are validated first, then the completeness decision,
  then allocation `C*w/R` per nonfinal row (zero when `R` is zero), final row
  gets `C - sum(previous)`, in caller order. All allocations are checked
  before selection, so an unselected row can still raise `InexactCost`.
* **`selected_period_cost`**: remote sessions once, remote daily never;
  local rows grouped by (day, agent, model) in ascending order; interior
  shortcut for `CustomHours` strictly inside the span and before the
  retention floor; today with or without watermark; legacy override beats a
  watermark on historical days; a legacy day that is also today is not
  legacy. Group and row order, and therefore the order checked sums are
  evaluated, follow the reference.
* **Calendar**: callers supply a validated `DayTable` (ordered local days with
  UTC `[start, end)`); the core never reads a zone database. Cycles use table
  boundaries (never "+24 h"): hourly needs an `OffsetSegment` covering now and
  cross-checks the derived local date with the table; weekly/monthly need the
  whole period covered, else `MissingBoundary`. Custom hours preserve
  fractions. A skipped local date label is `UnsupportedDate`.
* **Buckets**: `aggregate_events` replays events in input order into
  pre-assigned groups so the first failing event decides the error, exactly
  like the reference (bucket, session add, day, daily add). Output strings are
  copied; one `aggregation_destroy` releases them.
* **Blocks**: stable time order, hour floor start, `>= 5 h` from block start or
  previous event opens a block, whole-block overlap filter.

## Deliberate departures from the reference

1. **Exact rational shares.** Rust computes `checked_mul` then `checked_div`
   on `Decimal`, which can round silently. Here `c*w/r` is evaluated as one
   rational (cancel gcds, require the denominator to contain only 2 and 5,
   scale <= 28) and anything else is `InexactCost`; magnitude beyond 96 bits
   is `CostOverflow`. This is stricter than Rust, as the design requires.
2. **Typed dates, no strings.** `today`, `retention_floor`, legacy days and
   daily-row dates are `Date` values, not `YYYY-MM-DD` strings.
3. **Cost overflow while classifying a legacy partition** is "not known zero"
   (as in Rust, where it only affects the zero-token case); overflow while
   summing for allocation is an error.
4. **Watermark validation** (UTC quarter hour, zero nanos, inside today's
   `[start, end]`, today present in the table) is new; Rust did not check it.
5. **Row validation**: nanos < 1e9, canonical decimals, non-empty machine,
   valid dates; failures are explicit errors.
6. `build_blocks` never panics: shifted instants and hour floors are checked.

## Not ported (out of scope, stated so nobody assumes otherwise)

* Block anchors, prefix discovery, incremental `BlockBuilder`.
* Cache lifecycle, persistence, budget presentation, collection, pricing.
* A time zone database adapter (only the validated-table contract).

## Efficiency

Linear validation, stable merge sorts (O(N log N)) over compact index arrays,
binary search of the day table and of the sorted directory set. The design's
O(N log(D+1) + K log(K+1) + D) bound holds with sorting in place of hashing.
There is no persistent index: repeated windows rescan rows linearly, and
`aggregate_events` is the grouping step whose output can be queried instead
(15-minute aligned windows agree exactly). The `bench` stage measures setup
(`aggregate_events`) separately from query time for 1k/10k/100k rows, sparse and
dense keys, sorted and shuffled order, 1 and 100 overlapping windows, checking
every cell against an inline oracle. **This pass recorded no numbers**; read
`.raven/usage_windows/bench/report.md` after `check.py` runs.

## Tests

Native (`odin test`, tracking allocator reports leaks and bad frees):

* `decimal_test.odin`: parse/canonical/reject, 0.1+0.2, cancellation, 28
  places, max+1, thirds, scale > 28, wide intermediates, text round trip.
* `calendar_test.odin`: ordinal round trip, weekday, leap, skipped labels,
  table corruption (gap, overlap, zero length, duplicate), New York 23 h/25 h
  days, both repeated hours, half-hour zone, month rollover, leap February,
  midnight-gap adapter table, custom hours 0/max/underflow.
* `rolling_test.odin`: ±1 ns, adjacent splits, retention scenario (11),
  watermark equality and ±1 ns, pre-seed, 55, legacy matrix, allocation
  2/6, zero weight, thirds, partial retains sessions, remote once, errors.
* `aggregate_test.odin`: Tokyo date/bucket, Unix −1 → −900, Kolkata midnight,
  every token component overflow, cost overflow, bucket underflow, blocks,
  directory/session totals, kernel table and floor guard.
* `oracle_test.odin`: differential tests against an independent scan
  (flat i128 nanoseconds, naive per-key rescans, i128 fractions, micro-dollar
  integers; shares no helper with production). Fixed seeds: 250 cases × ~10
  overlapping/nested windows for `selected_period_cost` (4 zones, DST days,
  out-of-order rows, empty days, filters with duplicates and `""`, legacy
  days, watermarks, remote machines), 120 for exact scans, 150 for split
  additivity under fixed authority, 120 for `aggregate_events` (grouping,
  sort order, tokens, conservation).
* `alloc_test.odin`: fail every allocation in turn for selected period, exact
  scans, directory/session totals, aggregation, blocks, snapshot, dirset;
  inputs unchanged; results survive release of inputs and scratch; repeated
  queries leak-free.

## Model correspondence

Kernel procedures (`scalar.odin`) are the only Raven-extracted code:
`choose_source`, `in_half_open`, `floor_remainder`, `floor_multiple(_fits)`,
`add_u64(_fits)`, `hours_to_seconds`, `watermark_aligned`, `cached_part`.
Production calls these procedures directly. Everything else (decimals, strings,
slices, allocation, calendar, grouping) is ordinary Odin, **differential-test
only**: it is not extracted and has no proof.

| Quint action | Production call | Compared observables |
| --- | --- | --- |
| `Init` | `apply_init` | rows, result, fault, steps |
| `AddRaw`, `AddSession` | driver appends the decoded row | row lists, prev lists |
| `Exact` | `exact_event_cost` | result (cents), fault |
| `Today` | `selected_period_cost` (one-day UTC table, `Daily`) | result, fault |
| `Bucket` | `floor_multiple_fits` / `floor_multiple` | result, fault |

Encodings: `t` seconds in `[0, 86400)`; cost `c` cents = `Decimal(c, scale 2)`;
directory `0` absent, `1` `"dir-1"`, `2` `"dir-2"`; `fault` is the numeric
`Error` (0, 8 MissingBoundary, 11 InvalidWatermark). The model covers one
partition and no legacy allocation, retention, overflow or decimal rules:
those are covered by the directed Odin tests, the oracle and the Lean
contracts only. The driver never reads expected fields to produce actual
ones; it applies only decoded action inputs.

The Quint invariants decompose differently from the transitions: split
additivity at midpoints for exact scans, clamped complementary windows
`[lo, min(hi, w))` and `[max(lo, w), hi)` for the watermark (production uses
clamped windows; the model uses per-row predicates), floor characterisation
for buckets, failure atomicity, and exact fault classification. Eight
witnesses (`w_*`) are deliberately violated invariants that `quint run` must
violate.

## Proof scope

`proofs/UsageWindowsProofs.lean` proves, over `Int`/`Nat`/lists, with no
reference to the Odin text: half-open split/disjointness/empty/reversed;
lexicographic order equals flat nanosecond order; floor to 900/3600 bounds,
divisibility, idempotence, monotonicity; the i64 floor guard iff
representability; the u64 guard iff representability and checked-add
none/some; watermark cover and disjointness (including "at `w` is live");
source-choice exclusivity facts by `decide`; residual conservation,
zero-weight-on-final, and conservation of disjoint selections.

`proofs/KernelCorrespondence.lean` is appended to the extracted
`.raven/usage_windows/Kernel.lean` and relates the extracted `UsageWindows.*`
procedures to independent contracts (see Pass 4). The `mutant-lean` stage
mutates `in_half_open` and requires a counterexample inside
`in_half_open_spec` only.

**Not proved:** anything about decimal arithmetic, calendars, grouping, the
dashboard composition or allocation behaviour, and Odin compilation. Those are
differential-test only.

## How to verify

From the repository root, in the prepared offline environment, after
`mise run build:cli` (the coordinator owns that step because it writes outside
`.raven`):

```
mise exec -- python odin/usage_windows/tools/verify.py
```

which runs, each with a complete log under `.raven/usage_windows/logs/NN-name.log`
and a terminal status in `.raven/usage_windows/summary.json`:

1. `odin test odin/usage_windows -custom-attribute:raven_checked,raven_wrap -out:.raven/usage_windows/usage_windows_test`
2. `bin/raven-ir check|obligations|extract-quint|check-quint|extract-lean|check-lean odin/usage_windows/scalar.odin` and `bin/raven-lean olean`
3. `bin/raven-lean prove odin/usage_windows/proofs/UsageWindowsProofs.lean`
4. `bin/raven-quint check` and `quint test` of the directed runs; seeded
   `quint run ... --backend rust --invariant safe --max-steps 8 --max-samples 400 --n-traces 40 --seed 20261215 --out-itf ...`;
   each `w_*` witness (must report a violation)
5. `bin/raven-quint codegen` / `check-codegen` of the staged manifest in
   `.raven/usage_windows_replay`, `odin build` of the runner, replay of the
   real ITF traces, five tamper cases (altered result, fault, row time,
   missing field, unknown action) that must be rejected with the field named,
   and `bin/raven-quint shrink ... --runner`
6. a boundary mutant (`>=` → `>` in `in_half_open`) built in a scratch copy:
   native tests and replay must both fail

Bounded Apalache (`quint verify`) is not part of the script; run it offline
separately if available and report it separately from the random simulation.

## Known risks to look at first

* **Compile errors**, the likeliest outcome of a first run. Places to suspect:
  `max(u32)` used as a type argument in tests, `for row in x` over large
  structs, local procedures declared inside loop bodies (`oracle_test.odin`),
  `mem.arena_init` usage, enum `.None` shorthand in ternaries.
* **Raven extraction.** `kernel.odin` follows the documented core fragment, but
  it has never been given to `raven-ir`; attribute placement or `%` on `i64`
  may need adjustment.
* **Lean.** `simp`/`omega` combinations in `floorChecked_*`, `checkedAdd_*`,
  `splitSel_conserves` and `watermark_*` (which rely on `split` and `omega`
  handling `↔`) are the most likely to need a tweak.
* **Quint.** The model has not been typechecked; `match` on the sum type,
  list `foldl`, and `Set(Set(), ...)` literal inference are the fragile spots.
* **Replay staging.** The runner is built from a scratch root that mirrors the
  repository paths because generated adapters import `../../quint-odin`.
* Oracle assumptions: costs are quarter-dollar micro-dollar multiples so
  shares stay within 28 places in nearly every case; the oracle stops at the
  first non-terminating share to keep i128 denominators bounded.

## Trust boundary

Trusted and unverified here: the Odin compiler and runtime, `raven-ir`
translators, Lean and its kernel, Quint and its simulator, the ITF decoder,
the generated adapters, and the hand-written driver. Model checking and
simulation cover only the bounds written in `model/usage_windows.qnt`;
finite simulation cannot establish unbounded correctness. Time zone history is
an adapter obligation the core can only check structurally.
