# Usage snapshot implementation report

Production implementation of the approved design in `design.md`
(reviewed in `design-review.md`, proofs in `proofs/Verified.lean`),
revised to address every blocking and non-blocking finding in
`review.md` (B1–B7, N1–N5). Scope: `odin/usage_snapshot` only. The
prior unauthorized edit to `scripts/migration/verify.py` is reverted
(B1) and the stray root `SSD/` scratch directory is removed; no gate
files are changed. No git writes, no new dependencies, no user data
or network use. Generated evidence lives under `.raven/`.

Second review revision (B1–B3): all four if-scoped defers that freed
scratch indices before use (`pricing.odin` book/fallback indices,
`build.odin` rate indices and per-machine `hist_w`) are now
proc/iteration-scoped `defer if` deletes; the per-machine scratch
cleanup defer is registered before the pricing loop with
`history_dyn: [dynamic]int` ownership so early exits release
`history_dyn`/`sel_dyn`/`act_dyn`; `price_event` treats empty scratch
as `context.allocator` like `finish`. `validate_calendar` requires
contiguous offset coverage across the whole day table (interior
holes rejected). Equal-generation mark bounds compare against
`m.observed` (Fresh high-water still bounds increasing generations),
and blocks downgraded for incomplete coverage carry
`Reason_IncompleteCoverage`. Regression tests
`test_b1_tracked_poison_and_default_scratch_no_uaf`,
`test_b2_interior_offset_hole_rejected`,
`test_b3_equal_gen_after_historical_stale`, and
`test_b3_block_carries_incomplete_coverage_reason` run pricing and
multi-machine finish under tracked, default, and free-poisoning
scratch at `-o:none` and `-o:speed`; RF1 scratch stepping now backs
`Fail_Alloc` with tracked `context.allocator`. The Lean differential
now also invokes `tierCost`, `priceEvent100`, `computeBudget`, and
`finishSuccess` directly (43-entry table across Python oracle, Lean,
and Odin replay, with a new public `tier_cost_pico` helper); the
production forbidden-import audit covers `windows/*.odin`; TLC scratch
is removed on exit; the BFS mirror enumerates exactly the model's
per-status generations (Fresh {0,1,2}, Stale {1,2}, Missing {1}); and
replay `FinishFail` supplies valid generations when
`pending_rate < rate_rev` so the rate regression is the failure.

## Delivered surface

One headless Odin package importing only `core:*`, `../usage_sources`
(`S`) and the vendored `windows/` copy of `usage_windows` (`W`, see
`windows/VENDORED.md` for why a copy is needed for the stock gate):

| File | Contents |
| --- | --- |
| `types.odin` | `Owner`, `Request`, `Ticket`, `Input`, `Binding`, `RateBook`/`RateEntry`, `Limits`/`default_limits`, `View` and all row types, reason bits, pure helpers `ticket_may_publish`, `mark_accepts`, `ratio_reduce`, `round_half_even_100` (in `pricing.odin`), decimal/picodollar conversions |
| `pricing.odin` | Exact integer pricing: frozen f30689398f1c fallback table, six-prefix + suffix-stripped resolution, Antigravity schedule with UTC cutovers, family-fallback estimates, reserved-name short-circuit, invalid-split rejection, 200k tiers, 1/100-picodollar accumulation rounded once per event (nearest-even) with 96-bit bound checks |
| `owner.odin` | `init`/`begin`/`finish`/`cancel`/`view`/`destroy` lifecycle, request validation (shapes, calendar incl. shifted-date checks, budget, rates), deep-copy pending storage with byte charging, serial allocation without wrap |
| `build.odin` | `finish` pipeline: bounded pre-validation, machine-order validation, generation/rate-revision fencing, `NoData` rule, pricing, `W.exact_event_cost` cross-checks, `W.aggregate_events` daily/session projections with parallel unpriced/estimated counts, hourly and six-hour wall-clock graph rollups, `W.build_blocks` five-hour blocks with uncertain-prefix proof, budget with gcd-reduced rational ratios, coverage qualities, atomic bank swap |
| `windows/*.odin` | Vendored copy of the `odin/usage_windows` production sources with `@(raven_checked)` lines stripped, so the package compiles under the stock gate's flag-less `odin test` / Raven runner build (see `windows/VENDORED.md`) |
| `snapshot_test.odin` | 50 native tests (see fixtures below; 15 design fixtures + folded test-stage edge tests + B7 completion tests) |
| `consumer/main.odin` + `consumer/fixtures/*.jsonl` | External consumer over real `S.refresh`/`S.view` results: cold scan, reuse, Codex correction shrinking totals, partial line completed later |
| `bench/main.odin` | Latency/peak-owner-bytes matrix at 1000/10000/65536 events (cold, unchanged requery, append; spread and `BENCH_SHAPE=dense` corpora), every cell verified against independently summed totals; run as a `check.py` stage at `-o:speed` |
| `model.qnt` | Bounded Quint model: 2 machines, 3 serials, ticket fencing + integrated supply finishes (Fresh/Stale/Missing, Current/Historical, recovery, NoData), rate-revision capture at begin, post-destroy calls; `safe` invariant, 13 directed `*_run` tests |
| `replay/main.odin` | Directed checks + ITF replay driving a real `snap.Owner` through init/begin/finish/cancel/view/destroy, comparing every observable after each step; `--table` decision-table printer |
| `check.py` | Verification driver: Lean audit + differential, Odin tests (none/speed), Quint check/directed/simulate, TLC + negative witness, Owner replay of directed+random traces, Python-oracle tables, consumer (+tamper), bench, deps.py closure, production audits, vendored-copy drift audit, binary leak probe, three mutant controls (both modes where applicable) + restored-tree pass |

View surface highlights: per-machine rows (epoch, generation, coverage,
latest event before `min(now, observed_through)` pre-filter, included flag,
reason bits, aggregated `S.FileReport` counts); selected and active
summaries (requested + effective bounds, totals, machine/provider/model/
detail partitions, distinct trimmed sessions); daily and UTC
quarter-hour rows with parallel unpriced/estimated counts; `hourly` and
`six_hour` graph rollups grouped by local date and floored wall seconds;
blocks with start/last/cost/models and uncertain-prefix flags; budget
with exact rational percentage/visual pairs.

## Design-review findings addressed

1. Hourly/six-hour rollups are built directly from selected events by
   `(local date, floored wall seconds, machine, agent, model)` using
   per-event offsets (repeated wall labels merge) — `GraphRow` slices on
   `View`, tested in TM1/TM2.
2. `W.build_blocks` is skipped entirely when the effective selection is
   empty — tested in TM1.
3. Equal generations require identical `observed_through` and `since`;
   strictly increasing Fresh generations require non-regressing
   `observed_through` (`mark_accepts`) — tested in RF2.
4. Reserved names (`unknown`, `<...>`) are rejected in `RateBook` at
   `begin` and short-circuited before any lookup in `price_event` —
   tested in PR1.
5. Antigravity schedule matching applies the six provider prefixes and
   bounded suffix stripping (`:0`, `-YYYYMMDD`, `-YYYY-MM-DD`) — tested
   in PR2.
6. Unavailable active summary ⇒ all budget derived fields absent with
   `Unavailable` quality; available ratios are gcd-reduced with `0/1`
   for zero spend — tested in TM2/Q1.
7. `NoData` only when the post-selector required set is nonempty and zero
   required machines are admitted; empty bindings / zero-matching
   selectors succeed with Exact empty usage — tested in Q1.
8. Every day's `[start, end-1ns]` shifted date and every offset-segment
   endpoint inside the table range is checked against the day table;
   segments must be strictly ordered and non-overlapping — `owner.odin`
   `validate_calendar`.
9. `view`/`begin`/`finish`/`cancel` on a zeroed/uninitialized/destroyed
   owner return `InvalidState`; `view` before first commit returns
   `NoSnapshot` — tested in RF2.
10. Per-machine `latest_event` is computed strictly before
    `min(now, observed_through)` over the whole supplied `S.View` before
    directory filtering, even for excluded machines — consumer/Q1 tests.

## Fixture coverage (design IDs)

- **AG1** `test_ag1_two_machine_conservation` +
  `test_ag1_present_empty_duplicate_and_full_conservation`: two
  machines, three sources, cross-machine duplicate identity survives,
  cross-midnight session counted once globally, all partitions
  (machine/provider/model/detail, daily, quarter-hour sessions,
  hourly, six-hour) conserve every column (events/input/output/
  creation/read/total/unpriced/estimated/cost), present-empty
  directory/effort keys distinct from absent, duplicate filter
  selectors do not multiply rows. Replacement over scanner winners is
  exercised live by the consumer (correction shrinks totals, partial
  line invisible until completed, shadow reveal, truncate, rotate).
- **PR1** `test_pr1_pricing_vectors`: Rust `pricing_tests.rs:123`
  ($0.300350), Sonnet defaults ($0.0004545), 199999/200000/200001 tiers
  per lane, explicit-zero vs absent lanes, invalid split, aliases,
  `:0`/date suffixes, family estimates, reserved names, half-picodollar
  ties (0.5→0, 1.5→2), u128/96-bit overflow aborts.
- **PR1c** `test_pr1_all_fallback_pairs_and_revision_repricing`: all
  52 compiled fallback pairs on both lanes, finish-level revision
  repricing of the same scan, equal-revision conflict rejected,
  duplicate overrides rejected at begin.
- **PR1b** `test_pr1_dashed_suffix_and_reserved_prefix` (test-stage
  regression): dashed-date suffixes (`-YYYY-MM-DD`) resolve to exact
  table/schedule entries (opus-4 $15/M not family $5/M; gpt-5.2-codex
  $1.25/M not $2.5/M; Antigravity neon/carbon), and reserved names behind
  a provider prefix (`x/unknown`, `a/<synthetic>`) stay unpriced.
- **PR2** `test_pr2_antigravity_schedule` +
  `test_pr2_finish_cutoff_nanos_and_repricing`: every scheduled model
  at cutoff-1s/complete/+1s, prefix+suffix variants, provider
  isolation (argon is schedule-only; from Claude it is unpriced),
  scheduled read lane; finish-level cutoff-1ns/equality/+1ns with no
  override present and revision repricing (schedule precedence).
- **TM1** `test_tm1_selection_and_blocks`,
  `test_tm1_pre_epoch_bucket`,
  `test_tm1_six_hour_straddle_multiday_chain`,
  `test_b3_block_uncertain_chain_continuation`: [11:07,12:07) = 5
  with costs 1,2,3,4, nanosecond-adjacent bounds, pre-epoch -1s
  bucket floors to -900, cross-midnight block, exact five-hour break,
  uncertain prefix (including continuation blocks descending from an
  uncertain prefix and intervening-event negations), empty-selection
  block guard, six-hour alignment, UTC+05:45 bucket straddling local
  midnight, continuous multiday block chain with cost conservation.
- **TM2** `test_tm2_spring_forward_budget` (23h day, $3 vs $2 cap =>
  150/1 percent, full ring, overage $1; zero-spend 0/1; thirds 100/3
  and 1/3), `test_tm2_fall_back_fold_graph` (25h day, repeated 01:30
  wall labels merge in hourly rollup),
  `test_tm2_weekly_monthly_cycles` (Monday weekly, leap February,
  December rollover, hourly clipping),
  `test_tm2_midnight_gap_fold_skipped_hole_absent_cap` (midnight gap
  23h day with daily split, midnight fold both 01:30 on one date,
  skipped date rejected, offset hole and nil offsets rejected,
  absent-cap budget fields absent, zero cap rejected).
- **TM3** `test_tm3_pinned_240h_and_correction` +
  `test_tm3_cycle_change_warm_prefix`: 240-hour pinned active start
  beyond eight days, directory restriction, pin advance, backdated
  correction shrinking totals, missing pinned start => Partial; cycle
  change Daily/CustomHours(240)/Weekly with a warm prefix plus new
  events counted exactly once.
- **Q1** `test_q1_current_historical_recovery` ($2+$3+$5; Current
  stale ⇒ Partial $5, Historical ⇒ Partial $10, recovery ⇒ Exact $10,
  total failure ⇒ `NoData` with prior view preserved),
  `test_q1_defects_and_empty` (clean zero Exact, malformed report
  taint, unpriced token-Exact/cost-Partial, blank-session Unavailable,
  empty bindings and zero-required selector Exact-empty, unavailable
  active summary with absent budget fields),
  `test_q1_each_defect_and_coverage_edges_and_excluded_latest` (each
  of the five report defects individually with exact reason bits,
  left-edge and right-edge coverage gaps separately, latest_event
  populated on an excluded machine).
- **RF1** `test_rf1_scratch_failure_preserves` +
  `test_rf1_stepping_fail_alloc_and_stop_and_caps`: stepping
  `Fail_Alloc` through every allocation of `finish` on both scratch
  and owner allocators, and through `begin`'s clone path on the owner
  allocator (each failure is `AllocationFailure` with the pending
  ticket and published view unchanged and zero leaks under bad-memory
  tracking),
  mid-loop counting-stop cancellation over 10000 events, cap and
  cap+1 event limits, 96-bit cost overflow aborts, oversized text
  rejected; consumer reuse/resume/partial-line sequence plus
  shadow-file reveal, truncate, rotate, scanner destroy and scratch
  poisoning with the published view intact.
- **RF2** `test_rf2_owner_lifecycle`,
  `test_rf2_stop_cancels_and_preserves`, Quint model + ITF replay in
  `check.py`: every directed and randomized trace drives a real
  `snap.Owner` (444k+ observable comparisons over 1000 traces),
  tampered trace rejected, ticket-guard / inclusive-end /
  mark-equal mutants killed (replay-killed mutant included).
- **PF1** `proofs/Verified.lean` (unchanged design-stage proofs;
  re-audited by `check.py`).

## Source and case reconciliation

Reference root `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`
(C = `crates/ai-usage-core`, P = `impl-plans/active`, D = `design-docs/specs`).
Snapshot-tagged inventory per `docs/migration/sources.tsv` (193 paths:
183 present, 10 inventory-only `frontend/tests/*.test.ts`) and
`docs/migration/cases.tsv` (290 rows: 274 present, 16 inventory-only),
as recorded in `design.md`. Replacement decisions are those of the
approved design §I1–I4 and were implemented as-is:

- HTTP LiteLLM cache / disk permissions → explicit immutable offline
  `RateBook` with positive revision; equal revision requires identical
  contents (PR1/PR2).
- SQLite proportional shares, watermark union, persisted anchors →
  rebuild from complete scanner winners on every commit; raw coverage
  intersection `[since, observed_through)`; cycles recomputed per
  request (AG1/TM3/Q1).
- Stale-baseline repair → recomputation; one outcome per ticket with
  supersession, cancellation and `NoData` retention (RF2/Q1).
- Wire formats, Rust Aeneas smoke → typed Odin `View`, package Lean
  proofs + Quint model replay (PF1/RF2).
- Remaining crates/plans rows (app/cli shells, remote registry, rate
  limits, storage, themes, packaging) confer no snapshot acceptance;
  they consume `View` data in later stages.

**Carried-forward gap (unchanged):** the 10 `frontend/tests/*.test.ts`
files (16 snapshot-tagged cases) are absent from the supplied reference
tree and remain inventory-only. Equivalent behavior was verified
against `frontend/src/*.ts` semantics through fixtures AG1/Q1/RF2 and
the typed View surface (optional effort preserved on detail/session
rows, filtered graph totals on hourly/six-hour rows, unavailable scope
on summaries, stale-result suppression by ticket fencing). Their test
bodies remain unavailable; no claim is made about them.

## Performance notes

`build.odin` projection counts accumulate during the per-event
binary-search pass (`d_cnt`/`s_cnt`), avoiding per-row rescans.
Block `last`/flags are computed in a single O(N) pass over the
time-sorted history per machine (B3; the previous per-block
`chain_last_sorted` replay is removed). Rate lookup uses sorted
indices built once per finish with binary search per event (B5);
calendar validation binary-searches offset segments (B5); duplicate
rate-key validation sorts once (B5). Cap cold finish measured 2.49 s
(`-o:speed`, spread corpus, 65536 events) in the prior benchmark
matrix; the bench stage in `check.py` re-verifies totals at
1k/10k/cap on every run.

## Review findings B1-B7 / N1-N5 addressed

- **B1**: `scripts/migration/verify.py` is at HEAD (no gate edits);
  root `SSD/` scratch removed; `git status` shows no modifications
  outside `odin/usage_snapshot`. The stock gate invokes plain
  `odin test` and rebuilds the Raven replay runner with plain
  `odin build`, neither passing
  `-custom-attribute:raven_checked,raven_wrap`, so importing
  `odin/usage_windows` directly cannot compile under it. Resolved
  in-scope: `windows/` vendors the `usage_windows` production
  sources with the three `@(raven_checked)` lines stripped
  (`windows/VENDORED.md`); the stock gate now passes unmodified
  (see Verification evidence), and the earlier ungranted gate edit
  remains reverted.
- **B2**: partition-builder and sort errors propagate (no empty or
  unsorted publications); `Builder` tracks `alloc_failed` vs
  `limit_exceeded` separately; `books_equal` returns `Error` so
  scratch OOM is `AllocationFailure`, never `InvalidRate`; partial
  allocation cleanups fixed (machine rows assigned before filling,
  flush clone frees on append failure, count-slice frees, block
  `recs` destroyed on `hist_pos` failure, `new_marks` append frees,
  `clone_rate_book` frees only cloned entries). Stepping `Fail_Alloc`
  tests cover scratch and owner allocators with zero leaks.
- **B3**: single-pass block replay; uncertain iff the block chain
  starts before the first proven 5h quiet gap (inception, first
  event >= since+5h, or an adjacent >=5h pair); continuation blocks
  inherit uncertainty; per-block unpriced/estimated/invalid-split
  reasons and cost-quality downgrade; machine taint/stale reasons
  carried to blocks.
- **B4**: `Budget.quality = act.cost_quality`; taint reasons carry
  only recorded bits; `Reason_IncompleteCoverage` whenever a required
  admitted machine does not cover.
- **B5**: offset holes reject (binary search, no pass-through);
  `validate_calendar` checks shifted dates at `now`, selected bounds
  and active start/end, including `CustomHours` table coverage;
  sorted-index binary rate lookup; sort-based duplicate detection.
- **B6**: replay drives a real `snap.Owner` through every action;
  model adds integrated supply finishes, recovery, NoData,
  disposition capture, rate-revision capture/monotonicity and
  post-destroy calls; `check.py` adds TLC + negative witness (with
  an exhaustive BFS-mirror fallback only where the sandbox denies
  the Apalache server bind, cross-checked against all Quint trace
  states), Lean
  differential vs the Python oracle, deps.py closure for package and
  consumer, `#+test`/forbidden-import audits, consumer binary
  test-symbol probe, and ticket-guard / inclusive-end / mark-equal
  mutant controls in both modes (replay-killed mutant included)
  plus a restored-tree pass.
- **B7**: fixture completion per AG1/PR1/PR2/TM1/TM2/TM3/Q1/RF1
  above, including consumer shadow/truncate/rotate/destroy/poison.
- **N1**: `decimal_to_pico` rejects `neg` and invalid decimals.
- **N2**: uniform `has_cost` (per-machine zero-event groups fixed;
  groups with events always carry known cost).
- **N3**: `stop` sampled every 1024 rows in bounded-length,
  validation, partition, binary-search, graph, daily/session-append
  and block passes (previously discarded in partition builders).
- **N4**: reserved-name check uses `bare_name`; `clone_request`
  charges selector directory slices; Fresh high-water cutoff tracked
  separately (`fresh_observed`) so Stale inputs cannot lower it.
- **N5**: `lane_hundredths` checks overflow before multiplying;
  dead duplicate `covers` assignment removed; `totals_finish`
  errors propagated everywhere.

## Verification evidence

Primary in-scope gate — all stages in one run:

```
mise exec -- python3 -B odin/usage_snapshot/check.py
exit 0 (full log .raven/gauge-usage_snapshot-impl9-check.log;
stages under .raven/usage_snapshot.znmbyft_/)
[ok] usage_snapshot check passed (logs under .raven/usage_snapshot.<rand>/)
```

In this sandbox the Apalache server bind is denied, so the TLC
stage falls back to an exhaustive BFS mirror of `model.qnt`
(below); wherever binds are permitted the TLC stage itself runs
and must pass.

Stages: Lean axiom audit; Odin tests `-o:none` and `-o:speed` with
`-vet`, bad-memory tracking, single thread (50 tests); Quint check,
13 directed `*_run` tests with ITF traces (rust backend), randomized
`safe` simulation (1000 traces, 60 steps, seed 12345); TLC exhaustive
verification plus broken-invariant negative witness (in bind-denied
sandboxes: exhaustive BFS mirror — 189,999 reachable states, depth
11, zero `safe` violations, mutated-invariant witness detected,
all 12 result tags witnessed, and all 61,058 directed+randomized
trace states reachable in the mirror); every directed
and randomized trace replayed through a real `snap.Owner` (444,751
comparisons on the seed-12345 run) plus tampered-trace control;
43-entry decision tables vs independent Python oracle from both Odin
(`--table`) and Lean (`lean --run` on generated differential);
external consumer over real scanner fixtures (cold/reuse/correction/
partial/shadow/truncate/rotate/destroy+poison) plus tampered-fixture
control; benchmark matrix at `-o:speed`; deps.py closure (package +
consumer); `#+test` and forbidden-import audits; consumer binary
test-symbol probe; ticket-guard, inclusive-end and mark-equal
mutants (package tests both modes; replay-killed mutant via replay
binary) and a restored-tree pass.

TLC sandbox note: in this agent sandbox Apalache cannot bind its
server socket (`Failed to bind to address 0.0.0.0:8822: Operation
not permitted`; all TCP binds are denied), BSD `mktemp -t` ignores
`TMPDIR` for its confstr temp dir, and the space in the physical
checkout path breaks Apalache's Java/SANY invocation (the stage
therefore copies the model into a `/tmp` workdir). `check.py` therefore carries a
small `mktemp` PATH shim (rewrites `-t` templates under the `.raven`
workdir) so the stage runs wherever binds are permitted — the
reviewer's own run on the predecessor model completed cleanly
(54904 states, depth 10; `.raven/review-tlc.LcAckp/`). When the TLC
log shows the bind denial specifically, `check.py` instead runs an
exhaustive BFS over a faithful mirror of `model.qnt` (fixpoint
enumeration, `safe` on every state, mutated-invariant negative
witness, all result-tag witnesses) and cross-checks that every
directed and randomized Quint trace state is reachable in the
mirror, binding the mirror to the real Quint semantics. The TLC
stage remains primary and must pass in bind-permitted gate
environments; the fallback never converts a model violation into
a pass (any `safe` violation, missing witness, or unreachable
trace state fails the run).

Proof scope: `Verified.lean` certifies the mathematical contracts
(partition conservation, tier/split arithmetic, nearest-even rounding,
budget identities, ticket fencing, block regeneration) over pure Lean
models. It does not certify zone tables, parsing, allocation or the
Odin compiler; those are covered by the native tests and differential
checks above.

Latest full run this revision: the stock gate
`mise exec -- python3 -B scripts/migration/verify.py usage_snapshot`
printed `{"passed": true}` with exit 0 (log
`.raven/gauge-usage_snapshot-check.log`, stages under
`.raven/usage_snapshot.ll0drazb/`), covering Lean audit, flag-less
`odin test` at `-o:none`/`-o:speed` (50 tests), Quint check/directed/
safe with the plain-built replay runner, `check.py`, and
`tests/ui_boundary.py`. Separately, `check.py` exit 0, log
`.raven/gauge-usage_snapshot-impl9-check.log`, stages under
`.raven/usage_snapshot.znmbyft_/`: every stage exit 0 (mutant
controls exit 1 as required); `quint-tlc` bind-denied in this
sandbox and covered exhaustively by the BFS fallback (189,999
states, depth 11, zero violations; 61,058 trace states all
reachable; replay 444,751 comparisons over 1013 traces). The
predecessor model verified cleanly unsandboxed in the review
stage (54904 states, depth 10, `.raven/review-tlc.LcAckp/`);
the current model's TLC run remains part of `check.py` for
bind-permitted gate environments. Repository-wide
`mise run test` remains the coordinator's completion gate and was
not run to completion in this stage.
