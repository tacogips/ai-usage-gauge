# Verification status

## Review-fix run (B1–B4, N1–N4)

Fixes applied after the review in [review.md](review.md):

- B1: `check.py` mutant-consumer now runs against a fresh pristine fixture
  copy and must fail on `FAIL codex counters`; mutant tests run in both
  `-o:none` and `-o:speed`; mutant replay receives the traces.
- B2: `model.qnt` `step` enables `doRescan(observed - 1)` and an older
  Claude candidate, so `Rescan`/`CandidateIgnored` are reachable through
  `step`; publish/reuse now commit the framing tail and rollback restores
  it (new `pending_rollback_run`); `check.py` audits the step-only traces
  separately (seeds 42/7/99/12345/2024/555) so directed witnesses cannot
  mask dead step transitions.
- B3: `fd_snapshot` no longer performs a redundant swallowed by-path stat;
  `with_path_ctime` propagates `.AllocationFailure`.
- B4: tautological poisoning assertion replaced (canonical path equality,
  retained `zone_id` reuse, Antigravity `conversation`/`workspace`
  poisoning); `split_parity_loop` compares prefix events/tail/counts and
  final counts against cold oracles; constant-memory test uses a 4 KiB
  variable budget and one live key over ~4 MiB streamed; I/O fault
  injection via the `Stop` seam (truncate → `.UnexpectedEOF`, rename →
  `.Changed`, handle close by `(device, inode)` → `.IO`) plus direct
  `verify_region`/`read_exact_into` mismatch and EOF units and
  pending/discard-sample rewrite rescans. `read_exact_into` and the
  payload loop now map core:os `.EOF` to `.UnexpectedEOF`.
- N1–N4: stale TLC fallback prose replaced; `init` returns `.Overflow` on
  scratch wrap; dead `index_insert` removed; POSIX `st_size < 0` checked.

Package tests: 68 passing in `-o:none` and `-o:speed`. The full gate
(`mise exec -- python3 -B odin/usage_sources/check.py`, complete log
`.raven/gauge-usage_sources-check.log`) is the authoritative run for this
fix; historical entries below describe earlier runs and their gaps are
superseded by the items above.

## Scanner depth check on 2026-12-17

The original TLC invocation passed a simulation depth flag and kept
exploring beyond the intended eight transitions. The scanner check now
requires TLC to finish on [bounded.qnt](bounded.qnt). This wrapper imports
the same initial state, transition relation and safety invariant used for
longer traces. It tracks the transition count separately and stutters
after eight. A blocked or failed run fails the check.

Two runs completed with 2,247,640 distinct states, an empty queue and
graph depth nine including the initial state. A separate run deliberately
asserted that the count stayed below eight. The resulting counterexample
recorded counts zero through eight in order. This verifies the depth
boundary. The full scanner review is still pending.

The following reports describe earlier runs.

## Independent verification retry

Stage approval remains withheld. `mise exec -- python3 -B
odin/usage_sources/check.py` exited 0; the complete log is
`.raven/gauge-usage_sources-independent-check.log` and its stage logs are in
`.raven/usage_sources.5e08124f22e4/`. Both Odin modes and restored modes
passed 62 tests; the 12 directed model runs, 13 trace replays (717 checks),
Lean/Odin differential checks, consumer and mutation controls passed. The
bounded TLC subprocess was blocked by the sandbox's socket-bind denial;
simulations are not a TLC proof. The gate's environment fallback also matches
generic `ClassNotFoundException` and `mktemp:` messages, so its exit 0 cannot
by itself establish a strict successful TLC run.

The default `mise run test` exited 1 before package tests because mise could
not write its state; complete log `.raven/gauge-usage_sources-independent-mise-test.log`.
With `XDG_STATE_HOME` redirected under `.raven`, `mise run test` completed
with exit 1; complete log `.raven/gauge-usage_sources-independent-mise-state-test.log`.
The separate resident-app verifier failed its TLC, both consumer executions,
and both smoke cases; detailed logs are under
`.raven/resident-app.0a5198e59e512c10/logs/`.
Injected short reads, premature EOF, concurrent changes and close failures
remain untested, and the broader inventory reconciliation remains incomplete.
The scanner reference and `impl-plans/active/rust-03-incremental-scanner.md`
support forward streaming in place of reverse stopping, explicit locations in
place of discovery and workspace lookup, and coverage rescan in place of
pinned-slot pruning. Relevant fixture mappings and further outstanding cases
are recorded below and in `implementation.md`. Historical plans are evidence,
not instructions.

## Independent retry: current checkout

The package gate completed with exit 0 (`check: ok`), complete log
`.raven/terra-current-independent/check.log`, stage artifacts
`.raven/usage_sources.27ab1bcbec6f/`. Both Odin modes and restored modes
passed 62 tests; directed Quint runs, production-decision replay, Lean/Odin
oracle comparisons, consumer, tamper controls and the production mutant
control passed their expected outcomes. The bounded TLC subprocess did not
pass: Apalache's socket bind returned `Operation not permitted`; the driver
used multi-seed simulation as fallback. This exit 0 therefore does not establish
bounded TLC. The fixed Lean audit establishes properties of its mathematical
functions, not filesystem or decoder correspondence.

The offline, workspace-state `mise run test` completed with exit 1; complete
log `.raven/terra-current-independent/mise-test.log`. Its unrelated resident-app
verifier reported failures in `quint-tlc-near`, both consumer executions, and
both smoke scenarios; detailed logs are under
`.raven/resident-app.af8ce3dfdbed342b/logs/`. This is not a repository-wide pass.

Review of reference `crates/ai-usage-core/tests/scanner_tests.rs` and
`impl-plans/active/rust-03-incremental-scanner.md` confirms the existing
implementation report's choices: forward scan replaces reverse stopping;
explicit locations replace discovery and SQLite workspace lookup; coverage
changes rescan instead of retaining or pruning a pinned cache. Relevant case
IDs `review_long_codex_metadata_reverse_resume`,
`review_resume_preserves_cached_coverage`, and `review_prune_updates_coverage`
are addressed respectively by `scanner_codex_transitions_matrix` (long metadata
and resumed context, without reverse-read performance), and
`scanner_binding_changes_rescan` (coverage changes force rescan). Discovery,
WAL workspace and pinned-slot cases belong to omitted discovery/storage APIs.

Remaining gaps: injected short reads, unexpected EOF, concurrent mutation and
close errors have no filesystem fault harness; broader reference inventory
reconciliation is incomplete; and bounded TLC requires an environment allowing
the verifier to bind a socket. Stage approval is withheld pending those
verification requirements. Historical instructions remain evidence only.

## Independent verification, 2026-12-17

Stage approval is withheld: the complete `.raven/terra-final/check.log` ends
`check: FAIL stages=quint-tlc` (the gate's `main` returns 1 for that verdict;
the outer zsh wrapper also exited 1 after unsuccessfully assigning its read-only
`status` variable). Its TLC subprocess exited 1 with only a compilation banner
in `.raven/usage_sources.9baa6728ac9e/quint-tlc.log`. A separate standalone
`quint verify --backend tlc --invariant safe --max-steps 8`, using a writable
`TMPDIR`, exited 1: `.raven/terra-final/tlc-final.log` records the sandbox
rejecting the Apalache server socket bind. No TLC pass is claimed.

The repository-wide `mise run test` completed with a failed resident-app
verdict; complete log `.raven/terra-final/mise-test.log`. Its TLC, both
consumer launches and both smoke scenarios failed; stage logs are under
`.raven/resident-app.85fc89119fa8c1a5/logs/`. The outer shell exited 1
and also hit the read-only `status` assignment, so its wrapper did not retain
a separate `mise` exit code; the log explicitly records the task failure.

The gate's other reported stages passed: 61 allocation-tracked tests in both
Odin modes and both restored modes, 11 directed Quint runs, production trace
replay, Lean/Odin differential tables, consumer, tamper controls, dependency
check, and expected production mutant failures. Lean's axiom audit covers 280
theorems; it is not a proof of the filesystem or JSON implementation. Native
short-read, premature EOF, concurrent-change and close-failure injection remain
without a fake-filesystem harness. Full reference inventory reconciliation beyond
the scanner rows mapped in `implementation.md` remains unverified by this retry.

The reviewed source evidence includes `crates/ai-usage-core/src/scanner/`
(the six source files) and `crates/ai-usage-core/tests/scanner_tests.rs`, and
`impl-plans/active/rust-03-incremental-scanner.md` under the reference tree.
The existing implementation report maps `incremental_reuse_resume_and_rescan`,
`codex_forward_context_and_watermark`, `antigravity_effort_and_token_validation`,
and `resume_reads_tail_and_boundary_only` to named fixtures. Forward streaming
replaces reverse/binary search; explicit locations and coverage replace discovery,
pinned slots and pruning; WAL storage behavior is outside this package.
Historical plans are evidence, not instructions.


## Completed gate (latest)

`mise exec -- python3 -B odin/usage_sources/check.py` exits 0 (complete log
`.raven/usage-check-final.log`, scratch `.raven/usage_sources.1725108f0e32/`):
Lean axiom audit (280 theorems); 46 package tests in `-o:none` and
`-o:speed` with allocation tracking; Quint check; 9 directed `*_run` tests
(the `_run$` match that previously failed in
`.raven/gauge-usage_sources-check.log`) with per-run ITF traces; seeded
random Quint run under invariant `safe`; ITF traces replayed through the
production Odin decisions (9 multi-state traces, 314 checks; init-only
overflow trace audited separately) with a tampered-trace rejection; Lean
(`lean --run` over `proofs/Verified.lean` functions) and Odin (`replay
--table`) differential tables both equal to an independent Python oracle;
consumer over synthetic fixtures plus tampered-fixture rejection;
dependency closure; and a production-code mutant control (`uncached_input`
+1 in a scratch copy fails tests and the differential table; restored tree
passes). No stage is skipped when a tool is missing.

## Independent scanner verification in progress

`scanner_refresh_allocation_rollback` walks allocation ordinals in an unchanged
incremental refresh. For each injected failure it checks the published generation
and event, retries, and destroys the scanner under allocation tracking. It does
not cover every allocation ordinal in cold scans, changed files or merges.
`scanner_split_utf8_and_cold_parity` splits a multibyte model name between polls
and compares the final event with a cold scan. Both use synthetic files.

The existing driver does not satisfy the full requested gate: it audits Lean but
does not compare Lean outputs with Odin; its negative control mutates a fixture,
not production code, and it does not verify pristine/mutant/restored runs; its
replay is hand-directed rather than replaying Quint traces. Passing it is not
stage approval. The historical notes below describing an absent scanner predate
the current implementation.

The updated package passed 46 tests in each Odin mode, the Lean axiom audit,
Quint check and nine directed runs, consumer, fixture negative control,
directed replay, and dependency closure via `check.py` (exit 0, complete log
`.raven/usage-sources-terra/check-final.log`; stage logs under
`.raven/usage_sources.bc1564ccc80b/`). The driver silently skips directed runs
if standalone Quint is unavailable; this remains a strict-exit-status gap.

The offline, workspace-state `mise run test` completed with exit 1; its
complete log is `.raven/usage-sources-terra/mise-test.log`. The unrelated
resident-app verifier failed its TLC, both native consumer runs, and baseline
and recovery smoke checks. Its logs are under
`.raven/resident-app.3518f610154e895a/logs/`.

## Antigravity suffix verification

`antigravity_effort_suffixes` exercises the production row decoder for all six
recognized suffixes, case sensitivity, and stripping only the final suffix.
It does not exercise file ingestion. Both Odin modes passed 35 tests with
allocation tracking (exit 0): `.raven/terra-suffix/none-final.log` and
`.raven/terra-suffix/speed-final.log`. The fixed Lean proof passed its axiom
audit (exit 0, `.raven/terra-suffix/lean.log`), without establishing native
correspondence. The model check failed because `model.qnt` is missing (exit 1,
`.raven/terra-suffix/model.log`). `mise run test` failed because mise could not
write its state outside the workspace (exit 1, `.raven/terra-suffix/mise-test.log`).
The scanner, consumer, model, replay, and required failure-path and differential
verification remain absent.

Latest Terra verification adds `test_checkpoint_rejects_each_missing_prerequisite`,
covering each missing checkpoint prerequisite for unchanged and growing files.
Both Odin modes passed 34 tests with allocation tracking (exit 0):
`.raven/usage-sources-terra/none.log` and `speed.log`. The unchanged Lean proof
passed its axiom audit (exit 0, `.raven/usage-sources-terra/lean.log`); it does
not prove correspondence to the Odin code. The Quint check failed because the
model is absent (exit 1, `.raven/usage-sources-terra/model.log`). `mise run test`
failed at build:cli because mise could not write its state outside the workspace
(exit 1, `.raven/usage-sources-terra/mise-test.log`). The missing scanner and
verification artifacts described below remain blockers.

`discriminator_order_test.odin` is a regression for classification order: a
syntactically valid Claude row with message role `user` and an invalid timestamp
must be Unrelated. The production decoder now checks the role before the
timestamp. Both Odin optimization modes pass the regression; complete logs are
in `.raven/usage-sources-test-handoff/none.log` and `speed.log` (exit 0).

The reviewed contract is not implemented: the package has private source
decoders and checkpoint, framing, Codex context, winner, and uncached-input
decisions, but no public scanner lifecycle, file adapter, allocator-owned
publication, or consumer. Consequently end-to-end, allocation-failure, rollback, malformed-row,
Lean/Odin differential, replay, and mutation-control checks cannot establish
the requested scanner behavior. A passing transition test is not a scanner pass.

`transitions_test.odin` exercises production decisions, including invalidation
when an observed partial tail shrinks, all four checkpoint binding failures,
oversized-line recovery, context reset, winner ordering, and u64 extremes.
Run both debug and optimized Odin tests with allocation tracking. Complete logs
and exit statuses for this run are recorded in the delivery response under
`.raven/usage-sources-verification/`.

`decision_properties_test.odin` checks every two-poll split of a stream with
CRLF, an oversized row, and a pending suffix against physical line lengths for
four limits. It also exhaustively checks small checkpoint offsets, sizes, and
stamp states. These tests exercise decisions only; they do not test buffering,
file I/O, allocation, or the absent scanner.

`timestamp_test.odin` also checks all 2,880 signed numeric offsets at a fixed
local instant against arithmetic UTC conversion, including offsets that cross
the Unix epoch. This exercises the private timestamp helper, not a decoder.

A complete verification handoff still requires the model and named witnesses,
production replay, independent parser and I/O fixtures, injected allocation and
I/O failures, and strict pristine/mutant/restored checks against fixed proofs.

`test_buffered_framer_boundaries` directly exercises the buffered framer at a
zero-byte limit, recovery after an oversized row, counting CR toward the limit,
stripping only one trailing CR, and copying a short trailing ring sample. It
does not exercise scanner I/O or source decoders.

`test_buffered_framer_sample_all_lengths` compares the production ring sample
against a linear byte history for every output capacity from zero through 256
and every input prefix through two wraps. This covers the helper only, not
checkpoint verification or a scanner's use of the sample.

`json_test.odin` tests structural JSON validation, malformed escapes and UTF-8,
number grammar, complete consumption, and depth bounds. It does not exercise
typed field decoding or ingestion.

`json_boundaries_test.odin` independently checks complete-record consumption,
number and container punctuation, escaped surrogate pairs, raw control bytes,
overlong UTF-8, encoded surrogates, out-of-range scalars and truncated UTF-8.
It tests the structural helper, not typed decoders or scanner failure isolation.

`json_integer_test.odin` checks strict integer lexemes and signed and unsigned
64-bit boundaries. Both debug and optimized package test runs passed with memory
tracking; these private readers are not yet used by a source decoder.

`json_fields_boundaries_test.odin` checks decoded top-level field names,
including escaped duplicates and supplementary Unicode, rejects invalid objects,
and checks string escape and output-capacity boundaries. These are helper tests;
they do not validate a source decoder or ingestion failure isolation.

`antigravity_boundaries_test.odin` exercises the private production row decoder
at signed step and count limits, null and non-integer counts, duplicate source
fields, malformed unrelated rows, and exact versus insufficient scratch space.
It does not test file ingestion, allocation failures, or a public scanner.

`claude_boundaries_test.odin` exercises the private production decoder for null
identity and counters, subtype independence, insufficient scratch, invalid
numeric values, escaped duplicate fields, invalid dates and trailing garbage.
It also checks that a subsequent valid row decodes after malformed rows. This
does not test streaming isolation, retained ownership or scanner rollback.

`codex_test.odin` checks typed session, turn and token rows, empty-model
no-op disposition, missing usage operands, explicit null numeric fields and
escaped duplicate recognized fields. It does not exercise retained context,
streaming, request identity formatting or the missing scanner.

`codex_boundaries_test.odin` exercises malformed typed values, unsigned
overflow, negative counts, duplicate total counters, exact scratch sizing and
decoding a valid row immediately after each malformed row. These checks do not
establish file-level isolation or scanner rollback.

`test_codex_identity_decimal_boundaries` compares the production formatter to
the standard decimal formatter at representative digit-width boundaries and
the u64 maximum. It also checks that an undersized destination is unchanged.
This checks identity formatting alone, not its use in ingestion.

`codex_unrelated_subtype_precedes_timestamp_test` checks that an `event_msg`
whose payload type is `user_message` is Unrelated even when its timestamp is
invalid. The decoder checks the subtype before the timestamp. This tests row classification only;
the absent scanner prevents testing its effect on file reports.

## Latest independent verification

The current package tests passed in both `-o:none` and `-o:speed` modes
with allocation tracking (33 tests each, exit 0). Complete logs are
`.raven/terra-none.log` and `.raven/terra-speed.log`. The fixed Lean proof
passed the Raven axiom audit (exit 0, `.raven/terra-lean.log`); this does not
prove that the Odin code implements it. The Raven Quint check failed because
`model.qnt` is absent (exit 1, `.raven/terra-model.log`).

A fresh `mise run test` was interrupted while running the resident-app gate;
its captured output was incomplete and it is not a verification pass. The
prior failed complete run remains `.raven/usage-sources-retry-mise-test.log`
(exit 1). Scanner integration, replay, differential checking, allocation
failure and mutation controls remain unverified and are not delivered.

## Current retry

The existing production decision and decoder tests pass in both Odin modes with
allocation tracking: `.raven/terra-current/none.log` and
`.raven/terra-current/speed.log`, exit 0. The fixed Lean proof passes the Raven
axiom audit (`.raven/terra-current/lean.log`, exit 0); the proof does not establish
correspondence with native code. The Raven model check fails because `model.qnt`
is missing (`.raven/terra-current/model.log`, exit 1).

The public scanner, file adapter and consumer are absent. Therefore no test can
currently exercise the requested end-to-end lifecycle, rollback, allocator failure,
production replay or pristine/mutant/restored scanner controls. These checks remain
required; the passing helper tests do not meet the ingestion acceptance criteria.

The workspace-local-state `mise run test` completed with exit 1. The unrelated
resident-app verifier reported failures in its TLC, consumer-run and smoke
stages; see the complete `.raven/terra-current/mise-test.log` and its referenced
resident-app stage logs. This is not a repository-wide pass.

## Fresh verification retry

The existing 33 package tests passed in each Odin mode with allocation tracking:
`.raven/terra-fresh/none.log` and `.raven/terra-fresh/speed.log` (both exit 0).
The unchanged Lean proof passed the Raven axiom audit (`.raven/terra-fresh/lean.log`,
exit 0); no Lean/Odin correspondence was established. Raven's Quint check failed
because `model.qnt` is absent (`.raven/terra-fresh/model.log`, exit 1).

The workspace-local-state `mise run test` was interrupted during the unrelated
resident-app TLC stage; `.raven/terra-fresh/mise-test.log` is incomplete and is
not a pass. The prior complete run remains `.raven/terra-current/mise-test.log`
(exit 1). The scanner, external consumer, model, replay, and required end-to-end,
allocation-failure, differential, and mutation-control checks remain undelivered.

## Session 12 verification

Both existing helper-test modes passed 35 tests with allocation tracking (exit 0):
`.raven/terra-session-12/none.log` and `.raven/terra-session-12/speed.log`.
Raven's usage-sources model check failed (exit 1) because `model.qnt` is missing:
`.raven/terra-session-12/model.log`. These checks do not verify ingestion.

The offline, workspace-state `mise run test` completed with exit 1:
`.raven/terra-session-12/mise-offline.log`. The resident-app gate failed its TLC,
consumer-run, and smoke stages; the TLC log reports a Java class-loading failure,
and the consumer reports an Accessory error at launch. Negative controls were
skipped because the baseline failed. The separate initial mise attempt was
interrupted after it attempted tool downloads; its log is incomplete and is not
a pass. No production scanner, consumer, model, replay, differential harness,
or allocation-failure tests were added in this session.

## Independent verification retry

The existing 35 helper tests passed in each Odin optimization mode with allocation
tracking (exit 0): `.raven/terra-independent-13/none.log` and `speed.log`. The
unchanged Lean proof passed its axiom audit (exit 0,
`.raven/terra-independent-13/lean.log`); this does not prove correspondence to
Odin. Raven's usage-sources model check failed because `model.qnt` is missing
(exit 1, `.raven/terra-independent-13/model.log`).

The offline workspace-state `mise run test` completed with exit 1; the complete
log is `.raven/terra-independent-13/mise-test.log`. The resident-app gate
reported a TLC failure and native consumer and smoke failures. The scanner,
consumer, model, production replay, allocation-failure tests, differential
harness and mutation controls remain absent. These helper checks do not verify
end-to-end ingestion or transactional rollback.

## Current independent verification

The existing 35 helper tests passed in both Odin optimization modes with
allocation tracking (exit 0): `.raven/terra-verification-current/none.log` and
`.raven/terra-verification-current/speed.log`. The unchanged Lean proof passed
its axiom audit (exit 0, `.raven/terra-verification-current/lean.log`); this
is not a proof of correspondence with Odin. The usage-sources Quint check failed
because `model.qnt` is absent (exit 1, `.raven/terra-verification-current/model.log`).

`mise run test` completed with exit 1 using offline, workspace-local state and
cache: `.raven/terra-verification-current/mise-test.log`. The unrelated
resident-app gate reported failures in TLC, consumer execution and smoke stages;
its stage logs are under `.raven/resident-app.51e39ef4b9dc8353/logs`.

The scanner, consumer, model and production replay remain absent. These helper
checks cannot establish ingestion, allocator failure handling, rollback, or the
required differential and mutation controls.

## Partition-reduction check

`test_winner_partition_equivalence` exhaustively compares single-traversal and
partitioned reductions of three rows for all three sources, including equal
instants and backdated corrections. It exercises `winner_replaced` directly;
it does not test per-file storage, scanner merge, or publication. Both Odin
optimization modes passed 36 tests with allocation tracking (exit 0):
`.raven/terra-current-run/none.log` and `.raven/terra-current-run/speed.log`.
The fixed Lean proof passed its axiom audit (exit 0,
`.raven/terra-current-run/lean.log`); this is not a correspondence proof.
The Raven model check failed because the model is missing (exit 1,
`.raven/terra-current-run/model.log`).

The offline workspace-state `mise run test` completed with exit 1. Its complete
log is `.raven/terra-current-run/mise-test.log`. The resident-app verifier
reported failures in TLC, consumer execution and smoke stages; its stage logs
are under `.raven/resident-app.2e129f9c8cca77e3/logs`.

## Scanner implementation verification

The public scanner is delivered (`scanner.odin`, `consumer/`, `model.qnt`,
`replay/`, `check.py`); see `implementation.md` for the contract, reference
reconciliation and remaining gaps.

- `scanner_cold_mixed_and_reuse`: cold mixed fixture across all three sources
  (exact identities/counters/context, primary total 28), unchanged reuse with
  zero payload/boundary reads, empty selection clears.
- `scanner_split_append_and_cold_parity`: partial tail without LF stays
  pending, completion on append, and parity with a cold scanner.
- `scanner_truncate_epoch_and_malformed`: malformed isolation, truncate-to-zero
  rescan drops stale keys, same-size rewrite requires an epoch bump.
- `scanner_codex_corrections_and_session_reset`: repeated total vector
  replaces with smaller counters, changed session id clears the turn
  (`missing_context`), fresh turn re-admits under the new session.
- `scanner_rollback_coverage_and_oversized`: cancellation and missing-file
  rollbacks preserve the prior view; narrowed `since` excludes the event as
  `before_since`; oversized line discarded once with the next row intact.
- `scanner_discard_across_polls`: oversized suffix split across polls stays
  `Discarding`, then counts once at LF.
- `scanner_backdated_rules`: Antigravity last-occurrence wins backdated;
  Claude greatest-timestamp wins.
- `scanner_lifecycle_and_alloc_failure`: zero-scanner `InvalidState`, safe
  destroy on zero/failed init, always-failing allocator at `init`, invalid
  limits.

Latest full driver run (`mise exec -- python3 -B odin/usage_sources/check.py`,
exit 0, log `.raven/usage-sources-impl/check-final.log`): Lean audit ok (280
theorems), package tests in both modes with allocation tracking, Quint check
and 9 directed runs, consumer over synthetic fixtures plus tampered-fixture
rejection, directed replay, dependency closure. The earlier
`.raven/gauge-usage_sources-check.log` failure (`model.qnt` missing, exit 1)
is resolved: the model now exists and passes `quint check`.

## Independent retry

`mise exec -- python3 -B odin/usage_sources/check.py` completed with exit 0;
complete log `.raven/terra-independent-final/check-retry.log`, stage logs and
artifacts `.raven/usage_sources.412e164c4d53/`. Both Odin modes passed 46
tests, and the driver completed its Lean audit, Quint runs, production-decision
replay, differential tables, fixture controls, and mutant/restored controls.
The Quint `safe` property checks a limited abstraction; in particular
`sessionOk` is tautological, so this is not a proof of session reset or the
scanner lifecycle. No bounded TLC run was performed. See `implementation.md`
for source decisions, fixture mapping, and allocator and filesystem gaps.

The offline `mise run test` reached a complete resident-app `VERDICT FAIL`:
`.raven/terra-independent-final/mise-test.log`, with stage logs in
`.raven/resident-app.69b6580a1e4856b9/logs/`. Resident-app TLC failed with a
Java class-loading error involving the checkout path, and its native consumer
and smoke checks failed with an Accessory error. The shell wrapper itself
exited 1 because it attempted to assign zsh's read-only `status` variable, so
the underlying `mise` exit code was not captured; the suite is not a pass.

## Review-retry verification (B1-B7)

Scanner acceptance coverage now includes: multi-file dedup with reversed
caller order and shadow restoration on winner removal; per-byte split
polling against a cold oracle for all three sources (CRLF split, final LF
alone, chunk size 1); pending-only shrink, inode rotation via rename,
equal-size mtime rewrite and boundary-mismatch rescan fallback; binding
changes (source, workspace, conversation, zone_id, since narrowing and
widening) each asserting `Rescan`; the Codex transition matrix (pre-since
long session_meta over 10 KiB, turn A/B resume without a new turn,
reasoning-only and decreasing total vectors, cached > input flooring,
same-id metadata retaining the turn, malformed meta isolation, null info,
filename-stem fallback); Claude equal-instant different-offset ties and
delimiter-collision identities; the full disposition-count matrix
(blank, unrelated, malformed, oversized, context_rows, missing_context,
before_since, candidate); exact-limit and exceed-by-one bounds for line
bytes, files, local entries, bank variable bytes (including same-key
replacement reclaiming at exact capacity) and total bytes at init;
constant-memory streaming corrections (2000 rows, one local winner);
caller-input poisoning; Location validation negatives; mid-file
cancellation with rollback; blank-cwd absence at scanner level; and
allocation-ordinal rollback across init, cold scan, resume and merge.
`FileReport.step` (`Reuse`/`Resume`/`Rescan`) and `tail_state` are asserted
in package tests and in the external consumer.

Gate evidence for the section above: `mise exec -- python3 -B
odin/usage_sources/check.py` — exit 0; complete log
`.raven/gauge-usage_sources-check.log`, scratch
`.raven/usage_sources.a660948691b4/` (62 tests in both modes; 12 directed
Quint runs including `boundaries_run`; trace replay 13 files / 717 checks;
mutant rejected by tests, replay and consumer; restored passes both modes).
Bounded TLC was attempted in-gate and reported environment-blocked here
(sandbox denies the Apalache server socket bind, complete log beside the
scratch); bounded multi-seed simulator runs stand in for sandbox runs, and
no TLC pass is claimed here. In a run where TLC itself executed, its only
failure was the u64-max literal formerly inside `safe` ("TLC can't handle
a number this big"); that literal now lives in the Rust-simulator-only
`boundaries_run`, and `safe` carries only TLC-representable bounds.
