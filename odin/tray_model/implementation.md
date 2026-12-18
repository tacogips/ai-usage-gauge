# tray_model implementation record

## Status: NOT VERIFIED; last run `tray-model.6ed287012969` was FAIL

The last passing run (`tray-model.c3a312308620`, 57 stages) predates retry 18.
The newest run failed in four stages (see retry 19). This session could run no command
(`mise`, `python3` and `.raven` reads need approval that was not given), so every
edit below was written against the design and read back by hand but **never
compiled, proved or run**. Run `mise exec -- python -B odin/tray_model/check.py`
and read the `VERDICT` line, `check.log`, `manifest.json` and `logs/<stage>.log`.

## Retry 20: `lean-oracle-run` failure (run `tray-model.93db9852c922`)

Per `verification.local.txt` every Quint, TLC, replay and tamper stage passed;
only `lean-oracle-run` failed (so compare, the two Lean-oracle Odin test stages
and all controls were skipped). This session could run no command and could not
read the stage log, so the exact error is unknown (**unverified**). Changes:

- `proofs/OracleDriver.lean`: the input loop no longer depends on
  `String.trim`/`trimAscii`/`splitOn` (a Lean API-drift risk, and another writer
  flipped it between the two); it uses a `List Char` tokenizer and a `repeat`
  loop (no reliance on tail-call elimination in the interpreter).
- `check.py`: `lean-oracle-compare` keeps only decision lines of `lean --run`
  stdout, because Lean prints elaboration warnings to stdout before the output.
- Next step: read `logs/lean-oracle-run.log`; if it shows an elaboration error
  in the driver, that is the remaining defect.

## Retry 19: repair after the failed run `tray-model.6ed287012969`

Coordinator result (`verification.local.txt`): `lean-prove`, `lean-oracle-run`,
`test-debug` and `test-speed` failed; every Quint, TLC, replay and tamper stage
passed (75 traces, 764 states, all scenario markers); controls were skipped
because the clean baseline failed. This session could run no command and could
not read the stage logs (they sit outside the allowed paths), so the failing
diagnostics are **unknown**. Work done without them:

- Desk-checked `oracle_lean_test.odin`, `model_edge_test.odin`, the seed file and
  the production signatures they use (`title_amount`, `cents_of`,
  `countdown_parts`, `seconds_until`, `budget_fraction`, `ratio_parts`,
  `bar_color`, `reduce_block`, `render_strip`, `render_usage_bar`, `Slot`/`Bank`
  fields, the `-vet` shadowing and unused rules) and every expected string
  against `project.odin`. No mismatch found; the Odin failure cause is still open.
- Desk-checked every Lean theorem added in retry 18. Hardened the three steps
  most likely to depend on tactic details: `no_dirty_iff_equal` (fallback to
  `omega` after `simp`), the positivity of `10 ^ bs` in `classify_interior`
  (three alternatives), and the driver's line trimming (`String.trim` instead of
  `trimAscii`). A single Lean error fails `lean-prove` and also
  `lean-oracle-run`, which appends the driver to the same file, so the first
  real diagnostic in `logs/lean-prove.log` decides what is left.
- `check.py` and `model_edge_test.odin` were modified by another writer while
  this session ran (timestamps 02:37 and 02:41); this session did not touch them.

Next step for the coordinator: read the `error:` lines of `logs/lean-prove.log`
and `logs/test-debug.log` (the first compiler error or the first failing test).

## Retry 18: the four review blockers

1. **Lean proofs and executable oracle.**
   - `proofs/TrayModel.lean` now has independent theorems for: chart sets as
     numbers below 1024 with arithmetic membership (normalization legal and
     idempotent, symmetric difference on enabled clicks, bounds preserved,
     rejected clicks keep the state, rejection iff sole selected, double click
     restores), accepted action iff live + matching instance + generation +
     enabled, `nextGen` never wraps and kills older tokens, dirty equality
     (`anyDirty = false ↔ equal`, unchanged keeps and changed advances the
     generation), half-to-even rounding (`roundHE` nearest, tie even, Euclidean
     decomposition), summary cents bounds and digits, sign iff negative and
     nonzero, exact Budget classification (`classify`: absent, zero, saturation,
     interior with cross-multiplied equality), binary64 decoding `M * 2^e`
     against 15/35/65 (`leThr`, endpoint, monotone, four interval iff
     theorems, adjacent bit patterns on both sides of each threshold), integer
     borrowed seconds equal to the floor, countdown partitions, strip last-byte
     bounds at 2x and 1x, 2x2 reduction (`alphaOut`, `chanOut`: u32 fit, byte
     outputs, alpha 0 gives black). Finite-set theorems use `decide +kernel`
     (no `native_decide`, no extra axioms).
   - `proofs/OracleDriver.lean` is a test-only driver. `check.py` appends it to a
     run-local copy of `TrayModel.lean` and runs `lean --run`, so the executed
     functions are exactly the proved ones. Cases come from `tools/lean_oracle.py`
     (explicit kinds, widths, signs and the chart index mapping; thousands of cases:
     titles and cents incl. all midpoints at scales 1..28 and 2^96-1, countdowns,
     UTC borrow around every partition, Budget classes incl. scale 28 and 96-bit
     extremes, exact binary64 ties and thirds, both neighbours of 15/35/65,
     2x2 blocks with alpha sums 0, 1, 2, 1020 and mixed transparent colors, all
     1024 normalizations and pie clicks). The same script computes the expected
     lines independently with big integers and `Fraction`; Lean output must equal
     it byte for byte (`lean-oracle-compare`).
   - `oracle_lean_test.odin` loads the merged case file (`-define:LEAN_ORACLE=`,
     default is the small hand-derived `oracle_lean_seed.txt`) and compares
     production `title_amount`, `cents_of`, `countdown_parts`, `seconds_until`,
     `budget_fraction` + `ratio_parts` (N and D as 192-bit values, bits from
     Python), `bar_color`, `reduce_block`, pie normalization through `update`
     and view, and pie enable flags and intent masks through `activate`.
   - Seven production mutations (`ORACLE_MUTATIONS`) must be caught by that test.
2. **Quint model and replay.** `model/tray_model.qnt` now models ratio set,
   cost_only/Budget coupling, show_cost, dashboard, custom refresh and clearing,
   login on/off/approval, sample and provider classes (identical labels with
   different bits), a clock with a reset-only tick, the eight dirty components
   derived from a projection, value intents and the menu observables. Every
   nondet choice sits inside its own action. Twenty-one directed runs, eleven of them
   ending in scenario markers (`End` states). TLC uses the reduced `stepSmall` (bounds are
   written next to `BUNDLES` and in the manifest). `replay/main.odin` applies only
   decoded inputs and compares result, dirty bits, intent, life/instance/generation/
   pie and every `obs` field through the public `view` (entry count, enabled and
   checked flags, title, headers, gauge and reset text, closed state). Zero
   comparisons fail. Three more tamper controls (obs, chg, intent).
3. **Tests.** `model_edge_test.odin` adds Kiro balance-only, disabled credit,
   nonfinite used, independent nonfinite window fields, `CommandId.Other`,
   ratio-only Budget vs vendor, filtered empty sections, status headers,
   tooltip-only and combined dirty bits, remaining-bit change with identical
   percentage, custom-to-custom refresh, reset-only tick and sub-cent change with
   unset budget, input overlapping the model, activation id borrowing the view,
   late rollback with a hidden change, and canaries around render outputs. The
   unchecked tail of `late_failure_...` in `model_more_test.odin` was removed
   (the real test lives in the edge file and asserts everything).
4. **Hygiene.** `tools/_refactor.py` removed. Stale headers replaced.

## Decisions

- Two canonical banks plus two projection slots. A bank deep-copies the input,
  holds offsets only and normalizes masks (legacy bits stripped, empty pie
  becomes Budget).
- Actions re-render from a staged bank copy; the published slot is untouched until
  `commit` succeeds. Zero-delta actions commit nothing and copy nothing.
- `activate` checks `GenerationExhausted` before staging +1 actions; Quit closes
  and republishes all entries disabled with `View.closed` set.
- The replay and the Quint model share the order of checks:
  state, instance, generation, unknown id, disabled, exhaustion.
- Late capacity failure cannot be provoked by valid input (the design bounds make
  overflow impossible), so the rollback test uses the generation check, which runs
  after staging and rendering, as the late failure.
- Quint sample classes use spend 2.00 and 2.001: same title ($2), summary ($2.00)
  and 20% label, different fraction bits. 2.501 would round the title to $3.
- The Controls component compares Budget through `B = ratio∋Budget ∧ ¬cost_only`
  and the raw ratio set, because a raw `cost_only` change is invisible when
  Budget is not a ratio.
- Controls live in `check.py` (anchors plus replacement on copies), not in the
  production tree. Anchors are counted so an ineffective control fails the run.

## Known risks (all unverified)

- Lean: `decide +kernel` needs a Lean that supports it (4.12+); simp-closed
  goals in `classify_interior`, `no_dirty_iff_equal`, `accept_iff` and
  `leThr_mono` may need small tactic adjustments.
- Quint: record spread, nested record types and `implies` are used; TLC export of
  these constructs and the runtime of `stepSmall` at depth 6 are unmeasured.
- Odin: `#load` of a `#config` constant path, `strings.split_lines_iterator`,
  and the many new expectations in `model_edge_test.odin` (exact label strings
  with U+2007/U+2012) may disagree with production and reveal a defect or a wrong
  expectation.
- `check.py` has not been executed, not even a syntax check.

## Missing evidence

- Any run of the tests, Lean proofs, Lean driver, Quint, TLC, replay or controls
  after these edits, and `.raven/tray-model-check.log` for this revision.

## Tray consumer build boundary

The approved linkage restrictions include Foundation. The failing executable
linked Foundation through test imports. The same consumer built without test
files links only libSystem on the current Mac. Keep the test-only build tags
in the model, usage windows, and the bar fixture generator. The verification
gate checks both compiler inputs and actual library dependencies.

### Straight-span coverage and precision follow-up

The mask grid samples midpoints at intervals of 1/8. For x in [9,211) all
three fixed capsules share the straight span. The 16px track covers rows
10 through 25. The outer minus inner mask covers six of eight samples
vertically at rows 9, 10, 25 and 26. A fill is counted without sampling
only when the pixel is fully inside its straight span or beyond the right
edge. Remaining pixels still use the original 8 by 8 stencil.

An isolated comparison against the preceding full stencil matched both
pixel buffers for 403 inputs (missing, then 0 through 100.25 by 0.25).
One local run with -o:speed took 2.397 s for the old loop and 0.2005 s for
the new one. This measures the bar function only, under concurrent load.
The checked-in coverage_equivalence test focuses on end-cap boundaries.
Also run tray_bar_reference, which compares independent expected hashes.

The Lean oracle classifies exact positive fractions before rounding.
For ratios just below 1, a correctly rounded f64 may equal 1. Compare
both rational components and require the independent binary64 bits for
each such case. Repeat verification from a clean source digest before
approval. Neon should check the span endpoints, clipping and rounding.

### Symbolic chart-selection proofs

The chart definitions and public theorem statements are unchanged. The proofs
now establish the exact single-bit change and its contribution to the count
by induction on prefix length. This removes eight exhaustive kernel reductions
from each verification run. The standalone candidate passed the Raven audit
(192 theorems) and the same 4,901 output rows as the independent Python
reference. No native decision procedure was added.
