# Storage · stage 4 implementation report

## Implementation retry status: incomplete

The implementation has not passed its acceptance gates and is not ready for
handoff as completed storage. The table and fixture mapping below describe
intended coverage, not verified results. A retry corrected compile errors in
the storage package, indexed scanner and worker adapter. `odin check` exited
0 for `odin/usage_storage` (with `-no-entry-point -vet`), `odin/usage_sources`
(with `-no-entry-point -vet`) and `odin/gauge_app/app` (with the Gekko
collection and Raven attributes). These were interactive checks without
complete log files and do not establish test or acceptance success.

The earlier `.raven/gauge-usage_storage-check.log` ends with exit 1 on a
storage syntax error. A later storage test compile reached linking, but an
attempt to use `/dev/null` as the output exited 255 because it could not
execute that path; this is not a test pass. The stage driver and repository
suite remain unrun. The checkout's `.raven` is a symlink to
`~/.builds/raven/gauge-a8a23f8f16577606`, outside the
session's writable roots. An attempted log creation there failed with
`operation not permitted`. The required generated artifacts and complete
verification logs therefore cannot be written in this session. Restore write
access to that target before running the stage driver and `mise run test`,
then resolve all failures and update this report with complete log paths and
exit statuses. In particular, S1–S8, both app modes, crash recovery, cold/warm
equivalence, mutation controls and performance claims remain unverified.

Production implementation of the approved design in [design.md](design.md)
(proofs preserved in [proofs/Verified.lean](proofs/Verified.lean), review in
[design-review.md](design-review.md)). This stage implements the design;
it does not re-open it. Generated artifacts belong under `.raven` (the
driver writes `.raven/gauge-usage-storage-check.*/`).

## What shipped

| Area | Files | Notes |
|---|---|---|
| Storage library | `storage.odin`, `prefs.odin`, `decide.odin`, `sha256.odin` | One locked owner directory (`gauge.lock`, `preferences.bin`, `sessions.bin`), V1 canonical LE envelopes (`GAUGEP01`/`GAUGEI01`, schema+serial+length+SHA-256), bounded checked readers/writers, atomic publish (exclusive 0600 stage → write → fsync → checked close → destination revalidation → rename → dir sync), `Replaced_Unsynced` freeze, orphan-stage cleanup of verified temps only. |
| Preferences | `prefs.odin` | File tuples, enabled mask, budget, cycle, refresh, pie/ratio masks, cost flags, sorted directory names/filters. Strict decode (unknown tags, unsorted/duplicate keys, trailing bytes, forged counts) fails closed; only `Missing` allows defaults. |
| Derived index IO | `storage.odin` (`Stage`/`Reader`) | Worker stages only; owner installs. Bounded `pread` reader, sequential append + `pwrite` patch, second-pass envelope hash at `finish_stage`, one-shot `decide_index_install` fencing. |
| Scanner index | `odin/usage_sources/indexed.odin`, capture in `scanner.odin` | `refresh_indexed` with borrowed `Index_IO` (no reverse import), pre-since/pre-winner candidate capture in `process_row`, full-prefix SHA-256 verification on every pass, replay through the same `admit_local`/winner/global merge (`finalize_bank` shared with `refresh`), tail-only decoding, Codex context restore, index-limit overflow → ordinary result uncached. |
| Pricing fingerprint | `odin/usage_snapshot/fingerprint.odin` | Pure `rate_book_fingerprint` covering revision, entries, private fallback table and every Antigravity schedule/cutover branch. `windows/` untouched. |
| App wiring | `odin/gauge_app/storage_map.odin`, `config.odin` (`parse_options`), `worker.odin` slots, `app/main.odin` (`startup`) | Presence-aware CLI, merge precedence, persist-before-publish edits (preview through pure `step`, save, then assign), paired stage/stamp completion slot, directory selectors through the snapshot request, `--clear-cache` standalone, panel directory summary. `state.odin` is untouched (pure step + mutant anchor preserved). |

## Review notes N1–N7 disposition

- **N1 (lock mode vs duplicate-lock test):** `open_locked` attempts the
  nonblocking `F_SETLK` before rejecting loose `gauge.lock` modes, so a
  held 0644 lock reports `Busy` (exit 3); only after acquiring does it
  tighten `gauge.lock` itself to 0600. Pre-existing loose state dirs
  (0700), `preferences.bin` (0600) and `sessions.bin` (0600) fail closed
  as `Unsafe` with no chmod. `odin/gauge_app/check.py` is unmodified.
- **N2 (fingerprint):** see table above; `usage_snapshot/windows/` untouched.
- **N3 (state purity/anchor):** directory-filter slices and stage handles
  travel in worker request/completion slots (`req_dirs`, `comp_stage`,
  stamps); `Job`/`Result` payloads stay value-only (one additive
  diagnostic bool on `Result`). Edits preview through unmodified `step`.
- **N4 (scanner rules):** production files carry no `core:testing`; tests
  start with `#+test`; no storage import in `usage_sources`. Restored
  Codex context with no Session row must equal `filename_stem(canonical)`;
  non-empty strings paired with false presence flags reject the section.
- **N5 (label order):** `prepare_directory_label` rejects Unicode Cc
  controls in the raw input before trimming, then trims, treats empty as
  deletion, and enforces ≤200 scalars / ≤800 bytes.
- **N6 (unchanged skip):** generation rewrite is skipped only when every
  enabled file matches its section (device, inode, `size == old observed`,
  mtime, ctime, `complete == old complete`, verified prefix SHA-256) and
  the section list, canonical selection, schema, parser and rate
  fingerprint are all unchanged.
- **N7 (summary clipping):** the OpenSettings selected-directory summary
  is clipped strictly on a UTF-8 boundary within 160 bytes and only when
  real feedback is absent.

## Fixture mapping (S1–S8)

| ID | Exercised by |
|---|---|
| S1 | `app/storage_integration_test.odin` (shared `startup` → `app_next` → worker completion → Ready; restart with state-dir alone; duplicate-lock and syntax exits in `check.py`); `storage_map_test.odin` merge table |
| S2 | Integration test directory-filtered restart + panel label; `storage_test.odin` label/collision tests; clear-cache + manual eviction in integration test |
| S3 | `storage_test.odin` corrupt/loose-mode tests; integration corrupt-preferences exit-1/byte-preservation; stage-orphan assertions in crash gate |
| S4 | `indexed_test.odin` cold/warm/append parity vs ordinary scanner oracle (events + counts), prefix tamper, since-shift, split tail, Codex stem; integration warm zero-decoder assertion |
| S5 | `check.py` crash gate over `crash_harness` (real save/install/clear at barrier points 1/2/3, SIGKILL returncode −9, old/new generation verification, orphan cleanup) |
| S6 | `storage_test.odin` allocation sweep + write-hook faults (partial/zero/EINTR); existing gauge_app allocation sweep; stage fencing tests |
| S7 | `check.py` benchmark gate (seed 12345; 1,024 / 10,240 / 50,000 events; 12 files, 3 agents, 8 directories; 7 paired cold/warm fresh processes; `bench-report.json` with hashes, samples, median/p95, RSS) |
| S8 | `model.qnt` + `bounded.qnt` TLC, directed rust witnesses, 1,000-trace `safe` replay through `replay/main.odin`, differential table vs Python oracle, six mutation controls in `check.py` |

## Replacement decisions (migration ledger)

As recorded in `design.md`: typed singleton `preferences.bin` replaces
SQLite dashboard-state/directory-name stores and HTTP mutation routes;
bounded replaceable `sessions.bin` generations replace SQLite session/
aggregation caches and WAL sidecars; resident CLI flags replace the Rust
control server/child protocol; pure `query_projection` over the accepted
90 cells replaces HTTP memoization; Lean + Quint/TLC/ITF + production
mutations replace the Rust Aeneas smoke. The 8 inventory-only
`frontend/tests/*.test.ts` paths (6 cases) remain absent from the
reference tree and are covered behaviorally by S1/S2 fixtures against
`frontend/src` semantics, per the design ledger. Later gates (Limits,
Remote, Query/views, Ship) remain out of scope exactly as designed.

## Verification status

`odin/usage_storage/check.py` is the single driver (Lean, tests in both
build modes for every touched package, Quint/TLC/replay/differential,
executable gates, crash barriers, benchmarks, mutation controls, deps
closures, UI boundary) and is wired into the existing
`scripts/migration/verify.py usage_storage` gate, which also runs the
app build/test in both modes. **This implementation session had no shell
available, so no gate was executed here; treat the first `check.py` /
`mise run test` run as unverified until its log exists.** The test
stage (see [tests.md](tests.md)) likewise had no shell: it fixed two
`check.py` defects by inspection (nonexistent `odin/usage_storage/app`
build path; BSD-vs-POSIX lock mismatch in the duplicate-lock gate)
and left the first live run outstanding. A later inspection pass
fixed, by reading only: a `u8`-vs-enum comparison in `prefs.odin`, a
duplicate `specs` declaration in `config.odin`, a single-value
unpack of `os.get_current_directory` in `storage_test.odin`,
`posix.off_t` casts for `pread`/`pwrite` offsets, `posix.Signal(9)`
in the crash harness, the S7 corpus model (`gemini-xhigh` was
unpriced; now `gemini-4-neon`), the missing pre-cutover fingerprint
probe at 1798761599, and Codex context restore dropping
model/directory/effort when no Session row existed. Known
first-run risks are concentrated in POSIX binding signatures
(`pread`/`pwrite`/`fsync`/`kill`) where this repo had no prior usage.

## Remaining gaps

- Executing the full gate suite (above) and fixing any first-run issues.
- Later migration gates intentionally out of scope: Limits, Remote,
  Query/views (browser/GPUI layout, inline rename, model colors, range
  pan), Ship (sandbox grants/packaging).
- Captured candidates are charged against the index limits rather than
  the scanner bank; `bank_capacity_bytes` does not count them. Overflow
  stops capture and reports uncached instead of failing the scan.

## Verification retry (incomplete)

The checkout's `.raven` target is still outside the writable sandbox. This
retry used isolated copies under the checkout-hash scratch directory, each
with its own `.raven`, without changing verification gates or real data.
The complete first storage driver log is
`/private/tmp/odin-builds/gauge-a8a23f8f1657/storage.Kuke55kT/.raven/check.log`;
its final exit was **1**. Its per-stage logs and generated artifacts are in
`/private/tmp/odin-builds/gauge-a8a23f8f1657/storage.Kuke55kT/.raven/gauge-usage-storage-check.e87e28899bfb26ea/`.
It predates the fixes below, so its passes and failures are not a final
verification of the current tree. The crash barriers, executable clear-cache,
and dependency and UI boundary checks passed in that run; TLC could not bind
its local port. Lean failed there because the copied configuration was not
trusted, not because the theorem audit found a counterexample.

The retry corrected the staged index descriptor's read access, the index
reader's lifetime in the worker, merge failure cleanup, test fixture ownership,
JSON formatting, and compilation of the scanner and replay tests. With the
pinned toolchain in the second isolated copy, storage tests exited 0
(`.raven/storage-test.log` in the first copy), the three indexed scanner tests
exited 0 (`.raven/indexed.log`), the real app startup/restart/cache-clear test
exited 0 (`.raven/app-target.log`), the replay executable exited 0
(`.raven/replay.log`), and the gauge package tests exited 0 with memory
checking (`.raven/gauge.log`). The latter four paths are relative to
`/private/tmp/odin-builds/gauge-a8a23f8f1657/storage.LDsf8ZiU`.

`mise run test` exited 1 in that second copy; its complete log is
`.raven/mise-test.log` there. It found merge ownership failures subsequently
fixed and checked by the gauge package run. A full current-tree storage driver,
repository suite, optimized integration run, mutation controls, and performance
acceptance remain required. The large benchmark reached snapshot allocation
failure with the worker's fixed 4 MiB scratch arena at 10,240 events; the
50,000-event case also failed in the first driver. A diagnostic warm run at
10,240 events used zero decoders but failed snapshot finish. Consequently S7,
cold-rebuild equivalence at the required sizes, and the complete stage are not
approved. See the design ledger above for reference paths and S1–S8 mappings;
no migration area beyond Storage is approved by this report.

A separate scratch-only experiment increased the worker's fixed arena to
128 MiB and ran the generated 50,000-event corpus once cold and once warm.
Both exited 0 with input 22,300,121 and 37,532,960 total tokens; the warm run
reported 12 hits and zero decodes. Logs are
`/private/tmp/odin-builds/gauge-a8a23f8f1657/storage.Kuke55kT/.raven/bench-large-cold.log`
and `bench-large.log` in the same directory. This was not applied to the
checkout: its resident-memory cost and full performance criteria have not
been evaluated, and single samples are not S7 acceptance evidence.
