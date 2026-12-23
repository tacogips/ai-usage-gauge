# Implementation status

The public scanner lifecycle, file adapter, bounded storage with rollback,
three typed decoders, external consumer, Quint model and trace replay are
implemented in `odin/usage_sources`. The approved `design.md`,
`design-review.md` and Lean proofs under `proofs/` are preserved unchanged.
The stage gate (`check.py`, exit 0 in the latest run below) now also runs:
Quint `*_run` directed tests with ITF traces replayed through the production
Odin decisions (plus a tampered-trace rejection), a Lean/Odin differential
decision table compared against an independent Python oracle, and a
production-code pristine/mutant/restored control.

## What is implemented

- `scanner.odin` — public API (`Limits`, `default_limits`, `Location`,
  `Coverage`, `Stop`, `Event`, `FileReport`, `View`, `Error`, `init`,
  `refresh`, `view`, `destroy`) plus checkpoint reuse/resume/rescan (I1).
  `FileReport` carries both `step: ScanStep` (`Reuse`/`Resume`/`Rescan`)
  and `tail_state: TailState` (`Empty`/`Pending`/`Discarding`).
  canonical-path ordering, boundary+pending verification, sampled-size reads,
  post-read identity rechecks, per-file local winners, deterministic global
  merge and sort (I3/I4), disposition counts, coverage filtering with
  pre-`since` context retention, oversized discard across polls (I2),
  cancellation checks, and double-bank atomic publication with rollback on
  any fatal error (IO, UnexpectedEOF, Changed, Cancelled, LimitExceeded,
  AllocationFailure, Overflow). All retained strings are owned through the
  allocator captured by `init`; receiver inputs are never retained.
- `file_adapter_posix.odin` / `file_adapter_other.odin` — private by-path
  stat adapter yielding real `(st_dev, st_ino, st_size, st_mtim, st_ctim)`
  on POSIX targets (core:os `File_Info.creation_time` is btime and its
  `fullpath` is cloned at open, so it cannot detect rename replacement).
  Files are resolved once to canonical paths, opened once with
  `O_NONBLOCK` (non-regular inputs return `InvalidInput`), and re-verified
  by fd stat plus a fresh by-path stat before acceptance, including reuse.
  All adapter allocations use the scanner allocator, never
  `context.temp_allocator`; allocation failures surface as
  `AllocationFailure`. Resource accounting charges scratch buffers in
  `init`, both banks' variable bytes and dynamic capacities against
  `max_total_bytes`, pending verification reuses `s.line`, replacements
  release the old byte budget before reserving, seeks are bounds-checked
  `u64 -> i64`, and per-file identity lookup uses a capped open-addressed
  index with full equality instead of a linear scan.
- `claude.odin`, `codex.odin`, `antigravity.odin` — typed per-source decoders
  (unchanged from the reviewed helpers, now wired into ingestion) with
  discriminator-before-fields classification order, Codex session/turn
  context retained per file across polls, five-counter total request
  identities (`codex_identity.odin`), and Antigravity effort-suffix handling.
- `consumer/main.odin` + `consumer/fixtures/` — runnable importing consumer
  over synthetic fixtures for all three sources: cold scan (`Rescan`),
  unchanged reuse (`Reuse`, zero payload reads), and an appended Codex
  correction on the resume path (`Resume` for that file, `Reuse` for the
  others). Asserts exact identities, counters, context, steps and report
  counts; exits nonzero on any discrepancy; prints a deterministic summary
  without paths.
- `model.qnt` — Quint model of checkpoint selection, LF framing, Codex
  transitions, winner choice, uncached conservation and publish/rollback.
  Staged state is separated from committed state (rollback restores staged
  from committed, including the committed framing tail
  `line_len`/`line_phys`/`discarding`; only publish/reuse commit it), every
  action records its inputs in `op_*` fields, framing advances `observed`
  per byte and `complete` by physical row bytes so
  `0 <= complete <= observed` holds by construction, and `step` includes
  `Reuse`/`Resume`/`Rescan` (via `doRescan(observed - 1)`, genuinely enabled
  whenever `observed > 0`)/framing/session/turn/candidate (all three
  sources plus an older Claude candidate so `CandidateIgnored` is reachable
  through `step`)/publish/rollback/overflow.
  `safe` is non-tautological (`sessionOk` requires a nonempty session) and
  masks nothing. Thirteen directed `*_run` witnesses cover reuse, resume,
  rescan, framing, session reset, Codex correction, Claude-older-ignored,
  Antigravity backdated, publish, rollback, committed pending-tail rollback,
  overflow and u64-max boundaries
  (`boundaries_run`, kept out of the TLC-checked `safe` invariant).
- `replay/main.odin` — directed replay applying the same sequences to the
  production value-level procedures (`checkpoint_decision`, `frame_byte`,
  `codex_session_meta`, `codex_turn`, `winner_replaced`, `uncached_input`),
  ITF trace replay (every Quint transition re-derived from its recorded
  `op_*` inputs only — never from expected post-state outputs — comparing
  all staged/committed observables), and `--table`, which prints the
  differential decision table for checkpoint, framing, uncached, winner
  and Codex cases at zero/equal/reversed/u64-max bounds.
- `check.py` — foreground verification driver with no silently skipped
  stages (missing quint/lean/odin/raven fails): Lean audit, Odin tests in
  `-o:none` and `-o:speed` with allocation tracking, Quint check, directed
  `*_run` tests with per-run ITF traces (count derived from `model.qnt`)
  and seeded random runs through `step` (trace coverage audited: every
  `res` tag exercised overall, and `Rescan`/`CandidateIgnored` required in
  the step-only traces independently of the directed witnesses), a bounded
  TLC stage (`raven quint verify --backend tlc` on `bounded.qnt`,
  `--invariant boundedSafe`, exhaustive 8-step graph with empty queue plus
  a `depth-control` counterexample at depth 8), trace replay with a
  tampered-trace negative control, Lean differential execution
  (`lean --run` over the theorem functions in `proofs/Verified.lean`) and
  Odin `--table` both compared against an independent Python oracle,
  consumer build/run with a tampered-fixture negative control, a
  test-isolation audit (every `*_test.odin` starts with `#+test`; no
  production file imports `core:testing`), dependency closure, and the
  pristine/mutant/restored control (mutant: `uncached_input` returns
  `input - cached + 1` in a scratch copy; package tests in both modes,
  trace replay (with traces), the consumer against a fresh pristine
  fixture copy (must fail on `FAIL codex counters`), and the differential
  table must all fail, and the restored tree must pass in both modes).
  Logs land in a fresh `.raven/usage_sources.<random>/` directory.

## Reconciliation with the reference tree

Sources used as evidence (historical instructions treated as evidence only):
`.raven/usage-migration/reference-f30689398f1c.lxe_qgvo/crates/ai-usage-core/src/scanner/`
(`log_reader.rs`, `file_scan.rs`, `mod.rs`, `claude.rs`, `codex.rs`,
`antigravity.rs`), `crates/ai-usage-core/tests/scanner_tests.rs`, and the
relevant `sources` rows in `docs/migration/sources.tsv`. The approved design
already records the replacement decisions; this implementation follows them:

| Reference behavior | Odin decision |
| --- | --- |
| Reverse scan / binary-search shortcuts in `codex.rs`/`log_reader.rs` | Forward streaming only; equivalent results on unordered timestamps and reset context, strictly bounded memory |
| In-place pruning after coverage narrowing | Any `Coverage` change rescans, so a backdated correction cannot hide an eligible earlier version |
| Worker-completion merge order in `snapshot_scan.rs` | Deterministic merge in canonical path order, then `(timestamp, source, identity)` sort |
| Rust `update_meta` retaining turn after session change | Changed nonempty session id clears model/effort (strengthening, prevents stale attribution) |
| Empty model after Antigravity suffix strip accepted downstream | Rejected as malformed at decode time |
| On-disk checkpoints / pinned slots | No checkpoint format; in-memory banks keyed by canonical path + binding (epoch, source, conversation, workspace, coverage) |

Fixture/test mapping from `docs/migration/cases.tsv` (`scanner` area):
`incremental_reuse_resume_and_rescan` → `scanner_cold_mixed_and_reuse`,
`scanner_split_append_and_cold_parity`; `codex_forward_context_and_watermark`
→ `scanner_codex_corrections_and_session_reset`; `antigravity_effort_and_token_validation`
→ decoder tests + cold mixed; `resume_reads_tail_and_boundary_only` → consumer
report (boundary/payload split); `rewrite_boundary_and_timezone_rebucket` →
`scanner_truncate_epoch_and_malformed`, coverage case in
`scanner_rollback_coverage_and_oversized`; `claude_latest_identity_and_effort`
→ Claude decoder tests; `antigravity_last_step_wins_and_wal_never_creates_shm`
→ `scanner_backdated_rules` (last-step rule; WAL behavior dropped as obsolete
storage topology); `pinned_scanner_reuses_slot_and_reports_backdated_append`
and `claude_binary_search_skips_old_prefix_without_reading_full_file` →
replaced by explicit-location checkpoints (no slot API, no skipping).

## Verification evidence (this run)

- `mise exec -- python3 -B odin/usage_sources/check.py` — the stage gate;
  complete log `.raven/gauge-usage_sources-check.log`, scratch under
  `.raven/usage_sources.<random>/` printed by the final `check: ok` line
  (Lean audit ok; 68 tests in `-o:none` and `-o:speed` with allocation
  tracking; Quint check ok; 13 directed `*_run` tests passing with ITF
  traces, including `boundaries_run` for the u64-max conservation cases
  the Rust simulator checks but TLC cannot represent, and
  `pending_rollback_run` for committed-tail restore; seeded random runs
  through `step` only (seeds 42/7/99/12345/2024/555, 60 steps each) with
  invariant `safe` and `Rescan`/`CandidateIgnored` audited in those
  step-only traces; bounded TLC on `bounded.qnt` completes the exhaustive
  8-step graph (0 states left on queue, graph depth 9) with a
  `depth-control` counterexample at depth 8; trace replay ok over all
  directed and step traces; tampered trace rejected; Lean and Odin
  differential tables both equal the Python oracle; consumer ok with
  `Rescan`/`Reuse`/`Resume` step assertions and no test symbols in the
  production binary; tampered fixture rejected; test-tag isolation audit
  ok; deps ok; mutant package tests (both modes), trace replay, consumer
  (fresh fixture, `FAIL codex counters`) and differential table failed as
  required; restored tree passed in both modes).

## Remaining gaps

- Allocation-ordinal fault injection covers `init` with an always-failing
  allocator plus every allocation ordinal through cold scan, unchanged
  reuse, resume-with-append and multi-file merge refreshes (each failure
  must leave the published snapshot intact and permit an immediate retry);
  `fd_snapshot` no longer swallows allocation failure (the by-path
  `with_path_ctime` overlay propagates `.AllocationFailure`).
- I/O fault injection runs on real files through the public `Stop` seam
  plus direct units of the private exact-read/verify helpers: short
  positive reads and premature EOF (`read_exact_into`/`verify_region`,
  mapping core:os `.EOF` to `.UnexpectedEOF`), mid-scan truncation
  (`.UnexpectedEOF` rollback + retry parity), mid-scan rename replacement
  (`.Changed` rollback + rescan parity), closing the open handle by
  `(device, inode)` after an earlier file succeeded (`.IO` rollback), and
  pending/discard-sample rewrite rescans with cold parity. The scanner's
  own final `os.close` error return is not directly injectable without a
  filesystem seam; handle-close injection covers the rollback contract.
- Quint evidence is typecheck + directed runs with ITF trace replay +
  seeded random `step` simulations trace-replayed the same way + the
  bounded TLC run above (`bounded.qnt` wrapper counts depth explicitly so
  the bound is independent of CLI depth flags). The u64-max literal lives
  in `boundaries_run`; `safe` carries only TLC-representable bounds.
- Lean/Odin differential covers the value-level decisions (checkpoint,
  framing, uncached, winner, Codex transitions) at boundary cases; it does
  not cover JSON decoding, filesystem behavior or allocator ordinals, which
  remain native-test territory.
- `mise run test` (repository-wide) was attempted in this run and failed at
  its `build:cli` task because mise cannot write `~/.local/state/mise/...`
  under the sandbox (`Operation not permitted`, exit 1, complete log
  `.raven/usage-sources-mise-test-final.log` (rerun this session, same sandbox denial)); it never reached package tests.
  `check.py` is the stage gate. Pre-existing resident-app failures documented
  in `tests.md` are unrelated to this package.
