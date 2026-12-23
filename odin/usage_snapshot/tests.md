# Usage snapshot test report (test stage)

Independent verification of the production `odin/usage_snapshot` package:
[types.odin](types.odin), [pricing.odin](pricing.odin), [owner.odin](owner.odin),
[build.odin](build.odin). Scope: this package only. Proofs in
[proofs/Verified.lean](proofs/Verified.lean) unchanged. No git writes, no new
dependencies, no network or user data. Generated evidence under `.raven/`.

## Verdict

Pass for the package in this sandbox (TLC bind-denied; see below),
after three defects found by independent probing (below). The
shipped suite alone did not detect any of them:
a pre-fix `check.py` run also exited 0.
Latest turn (b1fix re-verification, B1–B3 + N2): fresh
`mise exec -- python3 -B odin/usage_snapshot/check.py` exit 0
(`.raven/teststage-b1fix/check.log`, stages `.raven/usage_snapshot.mvmi8l4y/`):
50 native tests pass at `-o:none` and `-o:speed`, Lean differential and
decision table each 43 entries match the Python oracle, Quint directed
13/13, BFS mirror 189,999 states/depth 11/zero violations with all
61,058 trace states reachable, consumer/bench/deps audits pass, and
all three mutants (ticket-guard, inclusive-end, mark-equal) killed with
restored-tree pass. Plain flag-less `odin test` exit 0 in both modes
(`.raven/teststage-b1fix/plain-none.log`, `plain-speed.log`; vendored
`windows/`), and stock gate `scripts/migration/verify.py usage_snapshot`
exit 0 printing `{"passed": true}` (`.raven/teststage-b1fix/verify.log`).
Reconciled against `docs/migration/sources.tsv`/`cases.tsv` snapshot rows
and the reference tree under
`.raven/usage-migration/reference-f30689398f1c.h00p_dlp/` (crates,
design-docs, frontend/src, verification); fixture IDs AG1/PR1/PR2/TM1–TM3/
Q1/RF1/RF2/PF1 map to the shipped tests as in `implementation.md`.
Remaining gaps unchanged: N1 de-vendor `windows/` before Gate 3
(coordinator gate edit), real TLC in bind-permitted environments
(BFS mirror fallback used here), repository-wide `mise run test`
(coordinator gate), and 10 absent `frontend/tests/*.test.ts` files
(16 cases) inventory-only.
Latest turn (ts6): fresh
`check.py` exit 0 (`.raven/gauge-usage_snapshot-teststage6-check.log`,
stages `.raven/usage_snapshot.0mdicfwz/`; 46 tests both modes, drift
audit pass, replay 444,751 checks, BFS-mirror fallback), plain
flag-less `odin test` exit 0 (`.raven/gauge-usage_snapshot-teststage6-plain.log`),
and the stock gate `scripts/migration/verify.py usage_snapshot` exit 0
printing `{"passed": true}` (`.raven/gauge-usage_snapshot-teststage6-verify.log`,
gate log `.raven/gauge-usage_snapshot-check.log`). Three fresh-value
probes (scratch `.raven/probe-teststage6/`, both modes pass, no new
defect) are folded into the shipped suite for 46 tests total. This turn
also adds a vendored-copy drift audit to `check.py` (stage 7b): the 13
`windows/` production files must match `odin/usage_windows` modulo
`@(raven_checked)` stripping and the scalar header comment.
Latest turn (ts5): fresh
`check.py` exit 0 (`.raven/gauge-usage_snapshot-teststage5-check.log`,
stages `.raven/usage_snapshot.v1j0pjox/`; BFS-mirror fallback for the
bind-denied TLC stage, replay 444,751 checks) on the 41-test tree,
plus two fresh-value probes (scratch `.raven/probe-teststage5/`,
both modes pass, no new defect) now folded into the shipped suite
for 43 tests total, re-verified passing in both modes
(`.raven/probe-teststage5/shipped-none.log`, `shipped-speed.log`).
A later re-verification turn
(fresh `check.py` exit 0, `.raven/usage_snapshot.sv7i22dg/`; new scratch
probes in `.raven/probe-test.1uvxMZ/`, since folded into the shipped
suite as 10 further tests) found no further defect. The latest test
turn (scratch probes in `.raven/probe-test2.dEGzip/`, two since folded
in, 27 tests total; latest re-verification this turn folds five more
independent probes (scratch `.raven/probe-teststage.XM4q9T/`, both
modes pass, no new defect) for 32 tests total; fresh `check.py` exit 0 in
`.raven/gauge-usage_snapshot-teststage3-check.log`, stages under
`.raven/usage_snapshot.2e2u12yo/`) found defect 3 below, but
contradicts the implement stage's gate claim: the stock Riela
gate script `scripts/migration/verify.py` (at HEAD after the B1
revert) cannot compile this package (plain `odin test` without
`-custom-attribute:raven_checked,raven_wrap`). That harness fix
is a coordinator item (see Remaining gaps); package-level
evidence below remains the executed gate for this stage. The
current `check.py` additionally carries the B6 TLC stage, which
is sandbox-bind-blocked here (see Remaining gaps).

## Defects found and fixed

1. **Dashed-date suffixes never stripped** ([pricing.odin](pricing.odin),
   `strip_suffixes`). The `-YYYY-MM-DD` branch exempted only the first inner
   dash (`len-6`) in its digit loop, so the second dash (`len-3`) always
   failed the test and the suffix was kept. Consequences: exact table and
   Antigravity-schedule resolution missed, falling back to family estimates
   or unpriced — e.g. `claude-opus-4-2025-01-01` at family $5/M instead of
   table $15/M, `gpt-5.2-codex-2026-02-01` at $2.5/M instead of $1.25/M,
   `gemini-4-neon-2026-01-01` unpriced instead of $3/M. The shipped alias
   vector (`anthropic/claude-sonnet-4-2025-08-07` = $3) passed coincidentally
   because the sonnet family and table rates are both $3/M. Fix: require and
   exempt both dash positions. Regression:
   `test_pr1_dashed_suffix_and_reserved_prefix` in
   [snapshot_test.odin](snapshot_test.odin).
2. **Prefixed reserved names priced** ([pricing.odin](pricing.odin),
   `price_event`). `x/unknown` with an override entry priced, contrary to
   design note 4 (short-circuit before lookup). Unreachable through
   `begin`-validated rate books, but the direct invariant now holds: the
   bare (post-prefix) name is also checked against the reserved set.
3. **Aggregate cost could exceed the 96-bit picodollar bound**
   ([build.odin](build.odin), `totals_add_ev`). Design requires each
   aggregate in picodollars ≤ 2^96−1, but aggregation used
   `W.decimal_add`, whose cap applies to the *normalized* magnitude:
   two events of 4e28 pico each (both individually valid) published a
   total of 8e28 pico. Fix: `cost_within_pico_limit` converts each
   aggregate back to its scale-12 picodollar magnitude and aborts with
   `CostOverflow` (view preserved) past the bound; applied in
   `totals_add_ev`, the exact-cost cross-check sum, `W.aggregate_events`
   daily/session rows, and `W.build_blocks` block costs. Regression:
   `test_agg_cost_overflow_aborts` (also checks a within-bound event
   still publishes). Pre-fix probe evidence:
   `.raven/probe-test2.dEGzip/probe-none.log` (serial advanced to 2).

## Independent probe coverage

Probes ran in a scratch copy of the package under `.raven/probe.5CRlTT/`
(created with `scripts/odin_paths.py` consulted; sandbox-writable scratch
kept under `.raven`, the same convention `check.py` uses). Expected values
were computed with an independent Python `Fraction` oracle, not derived from
the Odin code. Five probe tests, all passing after the fixes
(`probe-none3.log`, `probe-speed3.log` in the scratch directory):

- Pricing oracle: mixed input/output lanes ($1.432098); 200k upper-tier
  split at 199999/200000/200001 equivalents (250000 → $0.3); creation
  defaults (five lane = creation − 1h at 1.25× input, 1h at 2×; $0.17
  vector) and remainder billing at the five rate ($0.0001325); invalid-split
  boundary (`five+oneh == creation` valid, `+1` invalid); nearest-even
  rounding beyond shipped vectors (950→10, 1050→10, 1150→12, 949→9, 951→10,
  350→4, 450→4); gpt/haiku family estimates; Antigravity unknown model
  unpriced, combined `-YYYYMMDD:0` and dashed-date suffix resolution at the
  UTC cutoff.
- Pricing edges: prefixed reserved names (`x/unknown`, `a/<synthetic>`)
  unpriced even with an override entry; empty and non-ASCII model names
  unpriced without crashing; 96-bit picodollar boundary (7e16 tokens at
  10^12 pico/token priced, 8e16 → `CostOverflow`); `ratio_reduce` including
  `0/0 → 0/1`, `2^100/2^99 → 2/1`, coprime passthrough.
- Lifecycle edges: duplicate binding machines, epoch zero, and zone
  mismatch rejected (`InvalidInput`); overlapping offset segments rejected
  (`InvalidCalendar`); uppercase, reserved, and duplicate rate-book models
  rejected (`InvalidRate`); zero and negative budgets rejected; failed
  `begin` calls leave the owner usable; wrong-machine `finish` input
  rejected with the published view preserved.
- Serial exhaustion: with `next_serial` at `max(u64)`, `begin` issues the
  max ticket, `finish` publishes it, and the next `begin` returns
  `Overflow` (no wrap to 0).
- Conservation and `NoData`: 50 deterministic LCG events across two
  machines; totals and machine/provider/daily partitions match sums computed
  independently in the test from the generated slices. All-required-machines
  `Missing` on a fresh owner returns `NoData` and leaves `NoSnapshot`.

Latest-turn probes (`.raven/probe-test2.dEGzip/`, both modes pass on
fixed code: `probe-none-fixed2.log`, `probe-speed-fixed.log`): the
aggregate-overflow defect above; selection bounds clipped to `now`
(before-start and at-`now` excluded, at-start and `now`−1s at max
nanos included; folded as `test_selection_bounds_clipped_to_now`);
`begin` allocation failure leaves no pending ticket and the owner
publishes after the allocator recovers; pricing lower-casing
allocation failure returns `AllocationFailure`; one Fresh + one
Missing required machine publishes `Partial` from the fresh machine
only; begin/cancel/finish/view on an uninitialized owner all return
`InvalidState` without crashing.

Latest ts6 probes (`.raven/probe-teststage6/`, 46 tests in both
`-o:none` and `-o:speed`, logs `probe-none.log`/`probe-speed.log`):
fresh Python-Fraction pricing (mixed lanes $1.6098765; upper-input
350000 tokens $0.575; `claude-opus-9x` family estimate $3.5 estimated;
Antigravity `gemini-4-argon` at cutoff-1s $2 vs at-cutoff $4 for 1M
input, and unpriced from Claude; prefixed/uppercase reserved names
`x/<synthetic>`/`UNKNOWN` unpriced; nearest-even 650/750/850/950/1050/1150
-> 6/8/8/10/10/12; coprime ratio 1234567/765432 passthrough), fencing
(superseded and cancelled tickets finish `StaleTicket`; Fresh
generation with regressing `observed_through` and equal generation with
different `observed_through` finish `InvalidInput`; `Missing` carrying
a generation is `InvalidInput`; all-`Missing` Current finish is
`NoData`) with the published serial preserved after every rejection,
and an exact budget case ($0.905 spend on a $4 cap: pct 181/8, visual
181/800, remaining $3.095, quality `Exact`). No new defect was found.
One initial ts6 probe expectation was itself wrong (`Missing` inputs
must carry generation 0 per build validation); the probe was corrected,
not production code.

One probe expectation was itself wrong during development
(`gpt-5.2-codex` table rate is $1.25/M, not $1.75/M — that is `gpt-5.2`);
the production value was correct and the expectation was corrected. This is
recorded so the $1.25 regression value is not mistaken for a pricing change.

## Shipped suite and gate evidence

- Package tests: 46 tests in [snapshot_test.odin](snapshot_test.odin) (ts6 folds three further probes, below)
  (41 prior + 2 ts5 folded probes: mixed-lane $0.3483025, upper-tier
  412345 → $0.62469, nearest-even 1250/1350/1450/1550/2450/2550 →
  12/14/14/16/24/26, ratio 123456/789 → 41152/263,
  negative/scale-13 decimal rejection, invalid-split at 999, and a
  $0.558023-vs-$2 budget with unpriced Partial quality plus
  gen2-correction-equals-cold $0.25; one initial probe expectation
  was wrong — `has_overage` is present with zero overage under cap —
  and the probe was corrected, not production code)
  (AG1, PR1, PR1b dashed/reserved regression, PR2, TM1–TM3, Q1, RF1, RF2,
  plus the folded test-stage edges: pricing oracle/edge cases, begin
  validation, serial exhaustion, LCG conservation/NoData, output/read/
  creation upper tiers, suffix combinations, round/ratio oracles,
  owner edge cases, token-overflow and incremental-vs-cold equivalence,
  aggregate pico overflow, selection bounds clipped to now, plus the
  latest test-stage folded probes: duplicate/foreign inputs, invalid
  event shapes (nanos, empty model, source mask), serial-0 tickets and
  re-init after destroy, empty selection and rate revision 0, and
  Stale-only Current `NoData` vs Historical `Partial`),
  run with `-custom-attribute:raven_checked,raven_wrap`, `-vet`,
  bad-memory tracking, single thread, in both `-o:none` and `-o:speed`
  modes. Earlier scratch probes passed in both modes (logs in
  `.raven/probe.5CRlTT/probe-none3.log` and
  `.raven/probe.5CRlTT/probe-speed3.log`); the re-verification probes
  passed in both modes in `.raven/probe-test.1uvxMZ/` before folding.
- Primary gate: `mise exec -- python3 -B odin/usage_snapshot/check.py`
  (latest test-stage run: wrapper log
  `.raven/gauge-usage_snapshot-test.log`, stages under
  `.raven/usage_snapshot.2u1_g2xg/`) exited 1 with the sole failure
  `quint-tlc` (sandbox Apalache bind denial, see Remaining gaps).
  Every other stage exited 0: Lean axiom audit (708 declarations,
  300 theorems); Odin tests none+speed (41 tests, bad-memory
  tracking); Quint check and 13 directed `*_run` tests; 1000
  randomized `safe` traces replayed through a real `snap.Owner`
  (1013 files, 444,751 checks) with tampered-trace control rejected;
  28-entry decision tables vs the Python oracle from both Odin
  (`--table`) and Lean (`lean --run`); external consumer over real
  scanner fixtures with tampered control; bench matrix; deps.py
  closure (package + consumer); production audits and binary
  test-symbol probe; ticket-guard, inclusive-end and mark-equal
  mutants killed (both modes where applicable, mark-equal also via
  replay) with the restored tree passing. Independent scratch
  probes this turn (`.raven/probe-teststage2/`, 4 tests with fresh
  values: B3 review counterexamples incl. proven-quiet case, B4
  budget quality/taint bits, B5 offset hole + N1 negative decimal,
  Python-oracle $0.905 pricing and correction-vs-cold equivalence)
  passed in both modes (45 tests total) and found no new defect;
  probes were not folded into the shipped suite. This turn's fresh
  re-verification (`check.py` exit 1, sole failure `quint-tlc` bind
  denial, complete log `.raven/gauge-usage_snapshot-teststage4-check.log`,
  stages under `.raven/usage_snapshot.4oa4mqmf/`) again passed every
  other stage including all mutant controls and the restored tree;
  a new scratch probe (`.raven/probe-teststage4.5U568h/`, 42 tests in
  both `-o:none` and `-o:speed`, logs `probe-none.log`/`probe-speed.log`
  in that directory) with fresh Python-Fraction values — mixed-lane
  $0.4229555, upper-tier $0.3, nearest-even ties 550/650/750/850 →
  6/6/8/8, negative-decimal rejection, and a $0.905 priced + unpriced
  budget case (pct 181/4, budget quality mirroring active cost
  quality) — passed both modes and found no new defect; the probe was
  not folded into the shipped suite. One initial probe expectation
  misplaced its events before the daily active start (spend 0 was the
  correct active-cycle result); the probe, not production code, was
  corrected.
  Latest ts5 turn: fresh `check.py` exit 0 (complete log
  `.raven/gauge-usage_snapshot-teststage5-check.log`, stages
  `.raven/usage_snapshot.v1j0pjox/`) on the pre-fold 41-test tree —
  Lean audit, Odin tests none+speed, Quint check/directed, TLC
  bind-denied then BFS mirror (249,883 states, depth 11, zero
  violations, all tags witnessed), replay 444,751 checks over 1013
  traces with tampered control, oracle tables, consumer, bench,
  deps/audits, all three mutants killed, restored tree passing.
  Folded 43-test suite re-verified in both modes afterwards
  (`.raven/probe-teststage5/shipped-none.log` NONE:0,
  `shipped-speed.log` SPEED:0, 43 tests each).
- Mutant control: `check.py` copies the package, removes the ticket guard
  (`ticket_may_publish` → `false`), and requires the package tests to fail;
  they do (2 lifecycle tests), and the pristine tree is restored by
  construction (mutation only in the scratch copy). The restored baseline
  passes in the same run.
- Allocation-failure control: shipped RF1 test drives `finish` with a
  failing scratch allocator and requires `AllocationFailure` with the
  published view preserved; oversized text and 96-bit cost overflow abort
  publication likewise. Bad-memory tracking is enabled on every test run.

## Source and case reconciliation

Independent recount against
`.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`:

- `docs/migration/sources.tsv`: 193 snapshot-tagged rows, 183 present,
  10 missing — all `frontend/tests/*.test.ts`.
- `docs/migration/cases.tsv`: 290 snapshot-tagged rows, 274 present,
  16 missing rows from the same `frontend/tests/*.test.ts` files.

Replacement decisions are those recorded in [implementation.md](implementation.md)
and [design.md](design.md) §§I1–I4 (offline `RateBook` instead of HTTP
LiteLLM cache; rebuild from scanner winners instead of SQLite shares;
recomputation instead of stale-baseline repair; typed Odin `View` instead of
wire formats). Historical instructions in the reference tree were treated as
evidence only.

## Remaining gaps

- The 10 `frontend/tests/*.test.ts` files (16 snapshot-tagged cases) are
  absent from the supplied reference tree and remain inventory-only; no
  claim is made about their test bodies. Equivalent behavior is covered
  through AG1/Q1/RF2 fixtures and the typed `View` surface.
- The stock Riela gate script (`scripts/migration/verify.py`, at
  HEAD; the earlier ungranted edit was reverted per B1) invokes plain
  `odin test` and Raven's `quint test` runner build without
  `-custom-attribute:raven_checked,raven_wrap`, so it cannot compile
  `odin/usage_windows` imports. Resolved in-scope instead: a vendored
  copy of the `usage_windows` production sources lives at
  `windows/` with the `@(raven_checked)` lines stripped (see
  `windows/VENDORED.md`), so the package compiles under the stock
  gate with no flag. No gate was changed by this stage. Ts6
  re-verified the stock gate unmodified passes (`{"passed": true}`,
  exit 0; logs above), and `check.py` stage 7b now fails on any
  vendored-copy drift from upstream beyond the stripped attributes
  and scalar header comment.
- TLC model checking: `check.py`'s `quint-tlc` stage is bind-denied
  in this sandbox (Apalache `Failed to bind ... Operation not
  permitted`) and falls back to the exhaustive BFS mirror
  (249,883 states, depth 11, zero violations; ts5 run exit 0).
  A true TLC run on the current model still belongs to a
  bind-permitted gate environment (the reviewer's clean TLC run
  was on the predecessor model; ts6 fresh run: 249,883 states,
  depth 11, zero violations, 61,058 trace states all reachable,
  exit 0 via the fallback). Rust-simulator `safe` (1000
  traces) plus real-`Owner` replay pass here. Latency/memory at
  1k/10k/cap events is covered by the `bench` stage in `check.py`.
- `mise run test` was not used as the gate: it stops on sandbox-denied
  writes outside the workspace (mise task cache) after `verify:ui-boundary`
  passes, as recorded by the implement stage. Package-level both-mode Odin
  tests plus `check.py` above are the executed evidence for this stage.
