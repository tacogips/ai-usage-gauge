# Usage windows

This is the design contract for a pure Odin dev-2026-12 package on macOS. The review below compares the proposed invariants with the supplied Rust sources and synthetic test expectations. It does not certify an implementation.

## Scope and source map

Use the snapshot supplied as fd49d63 under `.raven/port-reference/crates/ai-usage-core`. Paths in this table are relative to that directory.

| Reference | Package responsibility |
| --- | --- |
| `src/aggregation/rolling.rs` | Exact event cost, single partition cost, selected period cost for owned and borrowed inputs, inclusive day enumeration |
| `src/types.rs`, `src/aggregation/buckets.rs` | Priced event, daily and session projections, four token counters, deterministic grouped results |
| `src/cache/aggregation_cache.rs` | Pure legacy completeness decision |
| `src/state/reset_window.rs` | Five reset intervals and scheduled start |
| `src/dashboard/query.rs`, `src/aggregation/blocks.rs` | Distinguish selected-day, directory, session and chart queries from rolling spend and block points |
| `tests/aggregation_tests.rs`, `tests/sqlite_stores_tests.rs`, `tests/config_state_logging_tests.rs`, `tests/dashboard_router_tests.rs` | Recreate relevant assertions with in-memory rows only |

Accept already priced, caller-deduplicated events. Count every supplied occurrence. Do not scan, deduplicate, price, persist, fetch, infer a timezone or read the clock. Cache lifecycle, baseline persistence, budget presentation, provider and machine collection, HTTP, graphics and UI state belong elsewhere. Emaki/Gekko Bento consumers can compose immutable rows and scalar queries without importing Metal into this package.

## Reviewed invariants

### I1. Time and calendar

Represent each UTC instant by signed i64 Unix floor seconds and u32 nanoseconds below one billion. Compare lexicographically. Check all shifts, products, date successors and floor conversions. Never flatten the full domain to i64 nanoseconds. A row matches exactly when `start <= t < end`. Exact scans and selected periods return zero for `start >= end` before calendar lookup. A single legacy partition still checks the complete input before summing matches.

Supply a validated, ordered table of Gregorian dates with UTC start and exclusive next start. Require valid consecutive labels, positive lengths, strictly increasing starts and shared adjacent endpoints. Reject duplicates, gaps, overlaps and missing required coverage. Use a distinct error for an unsupported skipped date. A day with no rows remains a valid day. The separate zone adapter resolves ambiguous midnight to the earlier instant and advances a nonexistent midnight to the first valid second within the next 86,399 seconds, or fails. These rules are adapter obligations. The core can verify structure but cannot infer zone history from endpoints.

Find touched days by interval intersection, equivalently from the day of start through that of end minus one nanosecond. End may equal the final exclusive boundary. Discard local timestamp rows outside that **whole-day span** before mapping to dates. Daily rows already have date keys. Enumerate `days_between(a,b)` inclusively in date order, empty for reversed bounds, stopping safely at the last representable day. Selected-day cost invokes the daily policy over exactly that day's pair of boundaries. Supplied today is independent of the selected date.

| Cycle | Interval given explicit now |
| --- | --- |
| Hourly | Subtract local minute, second and fractional second from now in UTC, then add one elapsed hour to that start |
| Daily | Today's local start through the next start |
| Weekly | Monday local start through the following Monday |
| Monthly | First local day through the first of the next month, including year rollover |
| CustomHours(n) | Positive u32 hours, `[now - n × 3600 seconds, now)`, preserving fractions |

The scheduled boundary is the left endpoint. Calendar cycles include the full period. Hourly needs the offset **at now**, supplied by a validated offset segment covering now, because midnight offset can change. Check that the derived local date agrees with the day table. Preserve both occurrences of a repeated hour. Never infer a calendar day by adding 24 elapsed hours. A direct selected-period query honors its supplied endpoints without recomputing them from the cycle.

### I2. Exact values and failure atomicity

Use signed decimal USD with a 96-bit magnitude and scale 0 through 28, matching the Rust decimal value domain. Canonicalize zero and remove trailing fractional zeros. Decode digits or integer parts directly. Reject malformed values and unrepresentable precision. Use checked widened integer intermediates for alignment, addition, subtraction, multiplication and division. For example, use bounded limb scratch for products of aligned coefficients. Reduce factors before division and check the final coefficient after removing exact zeros. No float conversion, saturation or unchecked wrap.

For proportional shares, evaluate the entire product over the denominator as a rational. After cancellation a finite decimal requires only factors two and five in the denominator. Return an explicit InexactCost if the share requires rounding, including thirds or scale above 28. Return CostOverflow for excessive magnitude. This deliberately tightens Rust Decimal's potentially rounded intermediate results under the exactness requirement. Never shift an unreported rounding loss to the final row. Division by a zero partition weight has a separate rule in I4.

Use checked u64 component sums and recompute each total from input, output, cache creation and cache read. Creation subtypes are already included. Ignore any serialized total. Use checked u128 vectors for completeness. Distinguish TokenOverflow, invalid decimal, invalid timestamp or bucket, invalid calendar or missing boundary, invalid cycle, invalid watermark, invalid partition and allocation failure. Return an error with no partial rows or usable partial cost. A failed operation leaves the snapshot and previously published results unchanged. Check sizes and allocations as well as arithmetic.

### I3. Filtering and independent views

An empty directory set accepts all rows including absent directory. Otherwise require a present, byte-exact member. Absent and present-empty differ. Duplicate selectors never multiply costs. Rolling uses this same flat set across machines. For a machine-scoped dashboard filter use membership in the supplied machine's set, with missing machine excluded when the overall filter is active. Never narrow legacy inputs before deciding completeness.

Provide direct raw and session scans, per-directory totals including a separate absent key, and selected-day and period queries. Session rows contribute at their stored timestamp, including estimated rows. A raw session-ID view may group by the original session ID within agent and machine. Cached session metrics lack that ID and cannot reconstruct it. A breakdown by directory uses attributed sources, so for old interior days its sum may differ from an unfiltered daily cache total.

### I4. Source selection and conservation

Borrow local raw events, daily rows, session rows, legacy local dates, today, retention floor and optional live watermark. Require a nonempty machine identifier, with omitted machine normalized to local at ingress. Validate watermark as a UTC quarter-hour boundary within today's bounds. Both snapshot and borrowed entry points delegate to one query.

First add every matching nonlocal session once. Ignore nonlocal daily rows. Group the union of local keys by **local date, agent, model**, retaining input order within each source. Use the exact raw timestamp or stored session timestamp for day assignment. Walk dates and keys in ascending order. The first applicable rule wins.

| Condition | Local contribution |
| --- | --- |
| CustomHours, strictly between first and last touched dates, strictly before retention floor | All cached daily totals without a filter, otherwise only directory-matching cached sessions. Ignore raw and legacy flags |
| Today with watermark w | Matching sessions before w plus matching raw at or after w |
| Today without w | Raw if any exists in the partition, otherwise cached sessions, including startup |
| Historical legacy date | Apply the complete-partition algorithm below even with w |
| Other historical date | Raw only when w is absent and raw exists, otherwise cached sessions |

Except for the full interior shortcut, apply I1 and I3 to each chosen timestamped contribution. A missing chosen source contributes zero. A nonempty raw partition whose rows all miss the filter still wins where specified. Do not substitute daily totals on a pinned start day or at the retention floor. The single-partition native flag always selects raw, even if empty. The enclosing query owns fallback.

1. Require a single whole partition from the caller. Validate each raw token total before deciding completeness. Empty raw means Absent. Otherwise require cached daily rows and equality of all four token sums. At least one component must be positive, or both full cost sums must equal zero. Any other valid case is PartialOrUnverifiable. Arithmetic errors propagate.
2. For either incomplete decision use only matching retained sessions. For Complete let C be all cached daily cost and R all raw cost. For each nonfinal raw row in caller order assign `C × row.cost / R` if R is nonzero, otherwise zero. Assign the final row `C - sum(previous shares)`, even for R zero. Check every allocation before selection.
3. Sum only shares whose original row matches. Successful full allocation sums to C by subtraction. Disjoint selections covering the rows recover C. Sorting raw by time before allocation would change the zero-weight recipient. Permutation tests must account for this and checked intermediate limits.

### I5. Bucket keys and conservation

From the same input build two independent, lexicographically sorted projections. Use byte order for strings and absent before present for optional keys.

* Daily keys are (local date of the unfloored event, agent, model). Emit local machine, absent directory and absent effort.
* Session keys are (UTC bucket, agent, model, optional directory, optional effort). Bucket seconds equal `900 × floor(seconds / 900)` with zero nanos. Emit local machine and Timestamped quality. Preserve provided effort. Wire normalization belongs at ingress.

Each event enters one group in each projection. The cost and each token column summed over either output equal the corresponding input sum on success. A UTC bucket may straddle local midnight. Never derive daily totals or exact interval membership from that bucket. Empty input emits no metric rows. Zero-filled day series use the calendar spine separately.

For dashboard composition keep these distinctions explicit.

* A cost-series projection uses sessions for 15-minute, hourly, six-hour, directory-filtered or directory/effort breakdown queries. Filter stored times first. Group by local midnight UTC plus floored local wall-clock seconds at the chosen width, local date, machine, agent, model and enabled dimensions. Daily breakdown uses midnight. Supply instant-specific offsets for wall time. As in the reference, repeated wall times can coalesce. Estimated quality dominates. Plain daily series uses daily rows for all touched dates with daily quality.
* A day or period point selection filters existing CostRecord timestamps. If building five-hour cost points, replay full history from a known reset in stable time order. Start a new block at the UTC hour floor when empty, at least five hours from block start or at least five hours since the previous event. Sum checked costs, emit sorted unique models, local machine and absent directory. Include whole blocks with last event at or after range start and block start before range end. Block overlap differs from point selection. Prefix discovery and file anchors stay outside.

## Ownership and measurement

Callers own immutable slices, strings, day tables and filters through each call. Pass explicit scratch and result allocators. Release temporary maps, indices and buffers on every exit with defer. Publish owned result slices with copied or result-interned strings and one documented destroy operation per owner. Never expose scratch pointers. Scalar scans need no result allocation. Replay copies retained decoded values before the step arena expires and destroys owned failures.

Start with a linear exact scan. Binary-search the validated boundary table, index relevant rows by key once, keep stable row indices and sort distinct keys for output. For N rows, D days and K keys target expected O(N log(D+1) + K log(K+1) + D) work and O(N + K) scratch with hashed membership, excluding string bytes and filter construction. Avoid rescanning every partition for each day. For repeated windows measure index build separately from query time before adding persistent caches. Compare equal outputs for 1k, 10k and 100k synthetic rows, sparse and dense keys, sorted and shuffled order, one and 100 overlapping queries. Record build flags, hardware, seed, median time, allocations and peak bytes over repeated runs. These are measurement goals, not measured results.

## Acceptance matrix

Use a test-only oracle that walks explicit boundaries linearly, rescans original rows per candidate key and window, and calculates with independent integer fractions or decimal strings. Do not reuse production predicates, grouping, calendar, allocation or rounding helpers. Compare complete ordered rows, optional fields, component totals and errors. Compare raw scans to raw-authoritative windows only. For mixed inputs independently enumerate the chosen source contributions.

| Coverage | Synthetic cases and required observations |
| --- | --- |
| I1, I3 exact | Costs 1,2,3,4 at 11:06, 11:07, 11:08, 12:07 UTC. Window [11:07,12:07) gives 5, selected directory 2, chart bucket 6. Test ±1 ns, adjacent splits, coincident events, reversed and empty windows |
| Calendar | New York 2026-03-08 starts 05:00 UTC and lasts 23 h. At 16:30 UTC hourly starts 16:00, week March 2 and month March 1 at 05:00 UTC. Include 25 h fall day, both repeated hours, half-hour shift, quarter-hour zone, midnight gap/fold, leap February, December rollover, empty and missing days, malformed spans, zero and maximum custom hours |
| I2 numeric | 0.1 + 0.2 equals 0.3, signs, cancellation, 28 places, large reducible product, thirds, max plus one, bad scales, each component and combined overflow, negative bucket underflow. Assert precise errors and no partial output |
| I4 precedence | Cross raw-only, session-only, daily-only and mixed keys across agents and models. Remote sessions once and remote daily never. Watermark 08:00 with cached 40 and duplicated recent 15 gives 55, including preseed. Test w ±1 ns, equality, invalid alignment, historical suppression and legacy override |
| I4 retention | CustomHours(240) ending Nov 25 12:07 UTC, floor Nov 17. Exclude Nov 15 12:06, include 12:08 cost 2, Nov 16 cached 4 and today 5 for 11. Vary filter, exact floor, midnight end, edge-day cache and noncustom cycle |
| I4 legacy | Missing raw, missing daily, equal total but swapped components, zero tokens with zero and nonzero costs, multiple daily rows. Partial 4 of 10 retains 10 and deleted directory 6. Weights 1 and 3 allocate 8 as 2 and 6 before filtering. Zero weight puts all cost on final input. Test reversed chronology |
| I5 output | Tokyo events 14:06 and 14:08 UTC give one date, cost 3, eight tokens and two directories. Unix −1 second floors to −900 on Tokyo Jan 1. Split midnight inside a bucket. Vary effort, machine, estimated quality, six-hour offset alignment and five-hour gap. Cross-midnight block 22:05 and 01:05 returns full 3 for next day's overlap |
| Differential | Fixed seeds, shuffled duplicates, overlapping and nested windows, empty days, disjoint filters, absent vs empty strings, repeated selectors, sparse retention, offsets and mixed sources. Check split additivity for fixed authority only, since changing endpoints can change interior policy |
| Ownership | Fail each allocation in turn, release input and scratch before inspecting successful owned results, repeat queries and destruction of successive results under leak tracking, verify unchanged inputs and stable ordering |

## Model correspondence and evidence required for implementation

Use production scalar procedures in the Raven IR fragment for membership, bucket floor, checked accumulation and source choice. Keep collection traversal and allocation in ordinary Odin. Mark checked arithmetic with `@(raven_checked)`, retain native checking and inspect obligations. Record exactly which procedures extract and which remain differential-only. Never replace a production procedure with a model-only copy.

| Model action and inputs | Production operation | Independently checked observables |
| --- | --- | --- |
| init, append tagged raw/daily/session row | Empty fixture, then extend caller-owned inputs | Counts, exact fields and stable input order |
| configure dates, cycle, now, watermark, retention, legacy set and filter | Validate calendar and calculate interval | Bounds, day identifiers, validity and error |
| query endpoints or selected day | Exact, partition and selected-period calls | Source decision per key, shares where exposed, cost, error and unchanged inputs |
| aggregate | Production daily and session grouping | Every key, cost, four counters, total, machine and quality |

Map bounded integer IDs bijectively to fixture strings and reserve a separate absence tag. Encode fractional costs as coefficient and scale, timestamps as seconds and nanos. Document any restricted ranges. Model source decisions through the same selector used in production. Compare distributions by querying individual directories when shares are internal.

1. Use the embedded CLI built by `mise run build:cli` and `bin/raven` aliases. The root build writes outside `.raven`, so the coordinator must supply it or run it in an isolated checkout under `.raven`. Keep extracted files, adapters, binaries, traces, caches and logs there. Use `bin/raven-ir check`, `obligations`, `extract-quint`, `extract-lean`, `check-quint` and `check-lean` with identical fragment options. Inspect advanced bounds if used.
2. Handwrite Quint invariants against mathematical scans and I1–I5. Keep previous state, op initially init, all action inputs, result, fault and step count. Require no unexpected overflow on safe domains and exact fault behavior elsewhere. Bound depth and domain explicitly. Run `bin/raven-quint check`, then standalone Quint 0.35 `quint run SPEC --backend rust --invariant safe --max-steps N --max-samples M --seed S --out-itf TRACE`. Exercise directed sequences for watermark equality, legacy fallback, retention, negative floor and overflow plus seeded random runs. Require reachability witnesses. Report bounded Apalache verification separately if available offline. Never use Node or TypeScript.
3. Map each typed field in the replay manifest. Run `bin/raven-quint codegen` and `check-codegen` in staged scratch. Use `quint-odin/driver.odin` with actual ITF from Quint. Decode only action inputs into production calls. Compare initialization and every step against independently decoded expectations. Reject missing fields, unknown actions and altered expected cost, key, error or boundary at the affected step. Require a clean replay first and a specific mismatch for valid tampering. Retain seed and minimized failing trace via `bin/raven-quint shrink INPUT NEW --runner BIN` under `.raven`.
4. State Lean theorems independently over mathematical integers, finite sums and rationals. Prove half-open split, floor bounds and divisibility, checked success and failure iff representability, disjoint watermark coverage, source exclusivity and final-residual conservation. Relate extracted functions to those definitions for all supported inputs, including fault and unchanged state. Use `bin/raven-lean prove` with warnings and axiom audit, no admits or new axioms. Distinguish abstract conservation proofs from extraction correspondence. Mutate a boundary comparison in scratch and require invariant, replay and corresponding theorem failures.
5. Run focused native tests with `mise exec -- odin test odin/usage_windows -custom-attribute:raven_checked,raven_wrap -out:.raven/usage_windows_test` in the prepared offline environment. The coordinator owns `mise run test`. Record commands, versions, bounds, seeds, terminal exit statuses and complete relative log paths. Incomplete runs cannot pass. Trust the compiler, translators, proof kernel, model tools, adapter data and any ABI separately. Finite simulation cannot establish unbounded correctness.

This design stage has no production package, model, replay runner or proofs to execute. The matrix and commands specify future acceptance checks.

## Design verification evidence

The first attempt exited 1 before the checks ran. The workspace denied redirection to `.raven/usage-windows-design-check.log` because `.raven` links outside the writable workspace. No standalone log exists. The foreground retry used find, test, grep and awk on the design above. Its terminal exit status was 0. The complete retry transcript is recorded here in `odin/usage_windows/design.md`.

```text
Target files: design.md only
11 source and test paths present and cited
17 required terms present
No trailing whitespace or absolute user paths
```

These checks establish document structure and reference presence only. No runtime or proof checks were attempted.
