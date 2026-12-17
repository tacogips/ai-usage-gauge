# Review: `odin/usage_sources`

## Verdict

**REJECTED** (`approved: false`)

Inspected all files under `odin/usage_sources/` (`scanner.odin`, `transitions.odin`, `framer.odin`, `timestamp.odin`, `text.odin`, `json.odin`, `json_integer.odin`, `json_fields.odin`, `claude.odin`, `codex.odin`, `codex_identity.odin`, `antigravity.odin`, `model.qnt`, `replay/main.odin`, `consumer/main.odin`, `consumer/fixtures/*`, `check.py`, `proofs/Verified.lean`, all 19 `*_test.odin` files, `design.md`, `design-review.md`, `implementation.md`, and `tests.md`), the Rust reference under `.raven/usage-migration/reference-f30689398f1c.lxe_qgvo/crates/ai-usage-core/` (`src/scanner/{mod,file_scan,log_reader,claude,codex,antigravity}.rs`, `tests/scanner_tests.rs`), `docs/migration/{README.md,sources.tsv,cases.tsv}`, Odin's `core:os` implementation (`stat_posix.odin`, `file_posix.odin`), and the fresh verification log `.raven/gauge-usage_sources-check.log` (`2026-12-17 12:31:22`, newer than all working-tree edits).

While the reviewed decoders (`claude.odin`, `codex.odin`, `antigravity.odin`), JSON/timestamp helpers, `transitions.odin`, and Lean proof (`proofs/Verified.lean`: 643 declarations, 280 theorems, clean axiom audit) provide a solid foundation, the delivered scanner, Quint model, replay driver, build hygiene, and verification gate contain **seven blocking defects** that must be fixed before stage approval.

---

## Blocking Findings

### B1. `FileReport` omits `ScanStep` (`Reuse`/`Resume`/`Rescan`), misdefining `step` as `TailState`
- **Where**: `odin/usage_sources/scanner.odin:90,103-114,832-840`; `odin/usage_sources/consumer/main.odin:121-125`; `.raven/gauge-usage_sources-check.log:260-262`.
- **Contract**: `design.md:35,109` requires `FileReport` to carry **both** `step` (`Reuse`/`Resume`/`Rescan`) and `tail_state` (`Empty`/`Pending`/`Discarding`), and requires tests to assert `Rescan`.
- **Defect**: `FileReport` has `step: TailState` and no `ScanStep` field at all (`report source=Claude step=Empty ...`). Neither callers nor tests can observe or verify whether a file was reused, resumed, or rescanned.
- **Required fix**: Add an explicit `ScanStep` enum (`Reuse`, `Resume`, `Rescan`) to `FileReport` alongside a distinct `tail_state: TailState` field, populate both accurately in `process_file` (including fallback from `Verify_Growth` to `Rescan` on sample mismatch), and assert `step` in both package tests and `consumer`.

### B2. Disconnected/broken Quint model and circular/vacuous trace replay
- **Where**: `odin/usage_sources/model.qnt:130-217,251-255`; `odin/usage_sources/replay/main.odin:303-364`; `.raven/gauge-usage_sources-check.log:96-109`.
- **Contract**: `design.md:40,115` and `raven-quint/SKILL.md:6-10` require independent invariants, state recording `prev`/`op`/action inputs, `0 <= C <= S` (I1), rollback preserving committed state (I3/I5), and replay applying decoded inputs (never expected outputs) to real production transitions.
- **Defects**:
  1. **Tautological invariant**: `model.qnt:209` defines `val sessionOk = not(ctx.model == "" and false)` which simplifies to `true` (also flagged in `tests.md:327`).
  2. **Model violates I1 (`0 <= C <= S`)**: `doFrame` (`model.qnt:130-147`) advances `complete` without advancing `observed`, producing states like `complete: 5, committed_complete: 4, observed: 0` (`.raven/gauge-usage_sources-check.log:98-105`). `offsetsOk` (`model.qnt:207`) masks this with `complete <= observed + 1000`. Additionally, `doFrame:135` adds `line_len + 1` on `Oversized`, miscounting bytes discarded beyond `LINE_LIMIT`.
  3. **Disconnected transitions & no staging separation**: `step` (`model.qnt:194-205`) never invokes `checkpoint(...)`, has no `Resume`, `Rescan`, `Antigravity`, or `Overflow` transitions (`overflow_run` is a 0-step `init.expect(...)` skipped by trace replay), and mutates live `complete`/`ctx`/`winner_secs` directly so `rollback` does not actually discard staged state.
  4. **Circular/vacuous replay**:
     - `replay/main.odin:331-340` (`Session`, `Turn`) passes expected post-state outputs (`cur.session`, `cur.directory`, `cur.model`, `cur.effort`) as inputs to `codex_session_meta`/`codex_turn`, violating `raven-quint/SKILL.md:10` and never exercising empty-id/empty-model inputs during trace replay.
     - `replay/main.odin:341-352` (`Candidate`) loops over hardcoded `{1, 5, 9} x {.Claude, .Codex}`; because `.Codex` always returns `winner_replaced == true`, any candidate with `winner_secs in {1, 5, 9}` passes even if `.Claude` winner logic were broken.
     - `replay/main.odin:303-310` (`Reuse`, `Published`, `Cancelled`) invokes no production procedures at all; `checkpoint_decision` and `uncached_input` are never exercised on any Quint trace.
- **Required fix**: Model explicit `op` and action inputs (and prior/committed vs staged state), maintain `0 <= complete <= observed` with exact byte counting including discarded bytes, include `Reuse`/`Resume`/`Rescan`/`Framing`/`Session`/`Turn`/`Candidate` (all three sources)/`Publish`/`Rollback`/`Overflow` in `step` and non-tautological `safe`, and update `replay/main.odin` to feed only recorded inputs (never `cur.*` outputs) into production procedures and compare all post-state observables.

### B3. No-op post-read path recheck, wrong timestamp stamp (`btime` vs `ctime`), double symlink resolution, and implicit `context.temp_allocator` usage
- **Where**: `odin/usage_sources/scanner.odin:622-650,819-828,905-917`.
- **Contract**: `design.md:32,40,47,88` and `Verified.lean:306`.
- **Defects**:
  1. **No-op path-binding recheck**: `scanner.odin:820-826` calls `os.fstat(fh, context.temp_allocator)` and checks `info2.fullpath != res.canonical`. In Odin's `core:os/stat_posix.odin:49-65`, `_fstat` only clones `fh.impl.name` captured once at `os.open`, so `info2.fullpath != res.canonical` is always `false`. Atomic rename replacement or unlinking of `res.canonical` while open goes completely undetected.
  2. **Wrong metadata stamp**: `snapshot_of` (`scanner.odin:622-628`) records `creation_time` (`st_birthtimespec`) instead of high-resolution status-change time (`ctime`, `st_ctim`). `btime` does not change on inode/metadata mutations or in-place rewrites with preserved mtime.
  3. **Double symlink resolution & blocking open**: `refresh` (`scanner.odin:906-912`) opens and closes `loc.path`, and `process_file` (`scanner.odin:643`) opens `res.loc.path` (not `res.canonical`) a second time. Non-regular files return `.IO` instead of `.InvalidInput` (lines 649, 911), and opening without `O_NONBLOCK` can block indefinitely on a FIFO.
  4. **Implicit temporary heap**: `os.fstat(..., context.temp_allocator)` (`scanner.odin:646,820,908`) allocates `File_Info.fullpath` in the caller's `context.temp_allocator` without freeing it, violating `design.md:88` ("No implicit temporary heap") and leaking temp memory across `refresh` calls.
- **Required fix**: Resolve canonical paths once via a private POSIX file adapter (using `O_NONBLOCK` + `fstat` for regular-file verification returning `.InvalidInput` for non-regular files, recording `(st_dev, st_ino, st_size, st_mtim, st_ctim)`), allocate temporary/path storage strictly through `s.allocator` (never `context.temp_allocator`), open `res.canonical` (with `O_NOFOLLOW` where appropriate or verified against resolved identity), and re-verify both `fstat(fd)` and `stat(res.canonical)` (confirming `(dev, ino)` still matches the opened FD) before accepting each file (including reused files).

### B4. Resource budget (`max_total_bytes`), reclaimable replacements, and identity-index contract violations
- **Where**: `odin/usage_sources/scanner.odin:202-229,294-316,406-430,685,693-701,706,753,977`.
- **Contract**: `design.md:88-90`.
- **Defects**:
  1. **Unchecked `max_total_bytes`**: `init` allocates `chunk` + `line` + `scratch` (`chunk_bytes + 3 * max_line_bytes`, ~3 MiB by default) without checking `max_total_bytes`. `bank_reserve_var:302` explicitly admits it only tracks staging+current string bytes, omitting scratch buffers, fixed boundary/sample bytes, dynamic array capacities (`files`, `reports`, `locals`, `refs`, `winners`, `resolved`), `evs`, `s.zone_id`, and the temporary pending-verification buffer (`scanner.odin:694`, which also violates `design.md:88`'s single line-buffer limit when `s.line` is already available).
  2. **No identity index (`O(E^2)`)**: `admit_local:407` linearly scans `f.locals` (`[dynamic]local_entry`) on every candidate instead of using a capped identity index with full equality (`design.md:90`).
  3. **Non-reclaimable replacement at limit**: `admit_local:410-414` reserves new string bytes before releasing the replaced event's strings, so a replacement to an existing key at `max_bank_variable_bytes` fails with `.LimitExceeded` even when net variable bytes would stay within budget.
  4. **Unchecked `u64 -> i64` seek casts**: `scanner.odin:685,693,706,753` cast `u64` offsets directly to `i64` for `os.seek` without checking `<= u64(max(i64))`.
- **Required fix**: Account for all live requested allocations (scratch, banks, dynamic capacities, boundaries/samples, indexes, `zone_id`) against `max_total_bytes` (including in `init`), verify pending bytes using `s.line` instead of a fresh heap allocation, replace linear `f.locals` scan with a bounded identity index, allow same-key replacement to reclaim old byte budget cleanly without spurious `LimitExceeded`, and check `u64 -> i64` conversions before seeking.

### B5. Blank `cwd` leaks raw text into `Event.directory` / `ctx.directory`, and `valid_location_shape` misses metadata/UTF-8 checks
- **Where**: `odin/usage_sources/claude.odin:69-73`; `odin/usage_sources/codex.odin:59-62`; `odin/usage_sources/scanner.odin:480,532,725,874-889`.
- **Contract**: `design.md:32,36,59`.
- **Defects**:
  1. When `cwd` is whitespace-only (e.g. `"   "` or `"\u2003"`), `decode_claude` and `decode_codex` set `row.has_directory = false` while leaving `row.directory` populated with the raw whitespace string. `scanner.odin:480` and `scanner.odin:532` copy `row.directory` unconditionally into `Event.directory` and `f.ctx.directory`, charging `b.variable`, exposing raw rejected whitespace text, and breaking struct equality against missing/null `cwd`.
  2. `valid_location_shape` (`scanner.odin:874-889`) accepts non-empty `loc.workspace` whenever `loc.has_workspace == false` (for any source, including Claude/Codex), and `process_file:725` then clones that stray string into `new_state.workspace`. It also fails to check `utf8.valid_string(loc.conversation)` for Antigravity or validate `loc.source` against enum values.
- **Required fix**: Clear `row.directory = ""` when `!row.has_directory` (both in decoders and defensively in `process_row`), reject non-empty `loc.workspace` when `!loc.has_workspace`, validate `utf8.valid_string(loc.conversation)` and `loc.source`, and guard `clone_str` on `has_workspace`.

### B6. 13 of 19 test files omit `#+test`, leaking test symbols and `core:testing`/`core:fmt` into production builds
- **Where**: `odin/usage_sources/{scanner,claude,claude_boundaries,codex,codex_boundaries,antigravity,antigravity_boundaries,discriminator_order,json,json_boundaries,json_fields,json_fields_boundaries,json_integer}_test.odin`; `odin/usage_sources/check.py:371-376`.
- **Contract**: `odin-package-design/SKILL.md:15-17,56`; repository convention (cf. `odin/resident_app/review.md:15`).
- **Defect**: Without `#+test` on line 1, `odin build odin/usage_sources/consumer` (and any downstream importer like `usage_snapshot`) compiles `core:testing`, `core:fmt`, and un-`@(private)` test fixtures/procedures (`claude_row1`, `codex_rows`, `antigravity_row`, `scanner_cold_mixed_and_reuse`, etc.) into the production `usage_sources` package. `check.py` only runs `deps.py` on project directories and has no public-API / private-symbol / test-import isolation check.
- **Required fix**: Add `#+test` as line 1 of every `*_test.odin` file, verify all internal helpers remain `@(private)`, and add a production-build visibility/symbol probe and `deps.py` forbidden-subtree check in `check.py`.

### B7. Missing TLC gate, incomplete mutant control, and major acceptance-matrix test gaps
- **Where**: `odin/usage_sources/check.py:294-417`; `odin/usage_sources/scanner_test.odin`; `.raven/gauge-usage_sources-check.log`.
- **Contract**: `AGENTS.md`; `design.md:105-118`.
- **Defects**:
  1. **Missing TLC gate**: Neither `check.py` nor `.raven/gauge-usage_sources-check.log` runs bounded TLC model checking on `model.qnt` (admitted in `implementation.md:120` and `tests.md:328`).
  2. **Incomplete mutant control**: `check.py:387-416` mutates only `uncached_input` in `transitions.odin` and never runs the mutant against Quint ITF trace replay or `consumer`; `test-restored` checks only `-o:speed` (not `-o:none`).
  3. **Acceptance-matrix gaps (`design.md:105-113`)**:
     - *Multi-file merge & shadow restoration*: Zero tests with two files containing the same key, reversed caller input order, or removing a winning file to restore a shadowed event (`I3`/`I4`).
     - *Poll/split parity*: Only two single-cut Claude splits are tested; missing per-byte splits across all three sources (including CRLF split, chunk size 1, final LF arriving alone, and Codex context split across polls) compared against a cold oracle.
     - *Rewrite/invalidation*: Missing tests for pending-only shrink (`C <= size < S`), inode rotation, equal-length mtime rewrite, boundary/pending verification mismatch falling back to `Rescan`, and binding changes (source, workspace, conversation, `zone_id`, and `since` narrowing/widening).
     - *Codex transitions at scanner level*: Missing pre-`since` long `session_meta` (>10 KiB) + `turn_context` A/B + resume without new turn, reasoning-only total change, decreasing total vector, `cached > input`, same-id `session_meta`, cross-session vector reuse, null `info`, malformed `session_meta`, and filename-stem fallback.
     - *Identity/isolation at scanner level*: Missing equal-instant different-offset comparison, Claude equal-time tie-break and newer-smaller replacement, delimiter collisions, and full disposition-count matrix (`blank`, `unrelated`, `malformed`, `oversized`, `context_rows`, `missing_context`, `before_since`, `candidate`).
     - *Bounds, validation & rollback*: Missing exact-limit + exceed-by-1 tests (`max_files`, `max_local_entries`, `max_bank_variable_bytes`, `max_total_bytes`, exact `max_line_bytes`), constant-memory streaming-corrections test, caller-input poisoning test, `Location`/`Coverage` negative validation tests, mid-file/mid-merge cancellation tests, and allocation-ordinal failure injection across `init`, cold scan, resume/rescan, replacement, and merge (currently only unchanged 1-file reuse is tested).
- **Required fix**: Add bounded TLC verification to `check.py`, strengthen mutant controls to exercise replay and consumer as well as both optimization modes, and expand `scanner_test.odin` (plus any private test seam for short-read/EOF/change/close fault injection) to close all acceptance-matrix gaps above.

---

## Reference & Inventory Reconciliation

Evidence inspected under `.raven/usage-migration/reference-f30689398f1c.lxe_qgvo/`:
- `crates/ai-usage-core/src/scanner/{mod.rs,file_scan.rs,log_reader.rs,claude.rs,codex.rs,antigravity.rs}`
- `crates/ai-usage-core/tests/scanner_tests.rs`
- `docs/migration/{README.md,sources.tsv,cases.tsv}` (`scanner` / `sources` rows)

| Reference behavior / `cases.tsv` fixture | Design decision | Implementation & test status |
| --- | --- | --- |
| `incremental_reuse_resume_and_rescan` | Forward streaming + explicit `ScanStep` (`Reuse`/`Resume`/`Rescan`) | Partial: reuse/resume/truncate exist, but `FileReport` omits `ScanStep` (B1) and lacks pending-only shrink, inode rotation, equal-size mtime rewrite, and mismatch fallback tests (B7) |
| `codex_forward_context_and_watermark` & `review_long_codex_metadata_reverse_resume` | Forward streaming replacing reverse scan; session id change clears turn | Partial: basic watermark + session reset tested; missing pre-`since` long `session_meta` (>10 KiB) + turn A/B + resume, reasoning-only delta, decreasing total vector, stem fallback, same-id meta (B7) |
| `antigravity_effort_and_token_validation` & `antigravity_last_step_wins_and_wal_never_creates_shm` | Explicit `Location` (no SQLite/WAL reader in `usage_sources`), reject empty model after suffix strip | Decoder + single-file backdated rule implemented; missing multi-conversation & invalid-location tests (B5, B7) |
| `resume_reads_tail_and_boundary_only` | `FileReport` `boundary_bytes_read` + `payload_bytes_read` | Implemented, exercised in `consumer` (334 payload, 256 boundary) |
| `rewrite_boundary_and_timezone_rebucket` | Any `Coverage` change rescans; `ctime`+`mtime`+path recheck | Partial: `since` change tested once; `zone_id` change untested; path recheck is a no-op and uses `btime` instead of `ctime` (B3) |
| `claude_latest_identity_and_effort` | Greatest timestamp wins, later traversal tie-break, `effort` before `perTurnEffort` | Decoder unit-tested; blank `cwd` leaks raw text in `scanner.odin` (B5); scanner-level tie-break & delimiter collision untested (B7) |
| `pinned_scanner_reuses_slot_and_reports_backdated_append` / `active_boundary_retains_one_day_and_evicts` / `review_resume_preserves_cached_coverage` / `review_prune_updates_coverage` / `claude_binary_search_skips_old_prefix_without_reading_full_file` | Replaced by separate caller-owned scanners, explicit `Coverage`, rebuild on any coverage change, forward streaming | Replacement decision documented in `design.md` and `implementation.md` |

---

## Fresh Verification Evidence Audited

- **Primary log**: `.raven/gauge-usage_sources-check.log` (timestamp `2026-12-17 12:31:22`, after latest source edit `12:21:26`):
  - `.raven/raven lean prove odin/usage_sources/proofs/Verified.lean`: exit 0 (`643 declarations, 280 theorems, only propext/Classical.choice/Quot.sound`).
  - `odin test odin/usage_sources -vet -o:{none,speed} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1`: 46/46 passing in both modes, exit 0.
  - `.raven/raven quint check odin/usage_sources/model.qnt`: exit 0.
  - `quint test odin/usage_sources/model.qnt --backend rust --match _run$`: 9 passing, exit 0 (however `overflow_run` has 0 transitions and `safe` contains tautological/broken predicates — see B2).
  - `.raven/raven quint test odin/usage_sources/model.qnt safe 1000 60 12345`: exit 0 (`replay: ok checks=28`, `replay-trace: ok files=1000 checks=307581`, however model/replay are disconnected — see B2).
  - `python -B odin/usage_sources/check.py`: exit 0 (scratch `.raven/usage_sources.e90002764a5f/`; missing TLC, missing visibility/test-tag check, incomplete mutant control — see B6, B7).
  - `python -B tests/ui_boundary.py`: exit 0.
- **Repository-wide `mise run test`**: Not part of `.raven/gauge-usage_sources-check.log`; `tests.md:331-337` documents an unrelated pre-existing `resident_app` failure under the sandbox (`VERDICT FAIL` in `.raven/resident-app.69b6580a1e4856b9/logs/`). That unrelated failure is **not** counted as a `usage_sources` defect; all blocking findings above (B1–B7) are strictly within `odin/usage_sources`.
