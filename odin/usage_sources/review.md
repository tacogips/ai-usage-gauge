# Review: `odin/usage_sources`

## Verdict

**APPROVED** (`approved: true`)

Inspected all production sources (`scanner.odin`, `file_adapter_posix.odin`, `file_adapter_other.odin`, `transitions.odin`, `framer.odin`, `timestamp.odin`, `text.odin`, `json.odin`, `json_integer.odin`, `json_fields.odin`, `claude.odin`, `codex.odin`, `codex_identity.odin`, `antigravity.odin`), formal models and proofs (`model.qnt`, `bounded.qnt`, `proofs/Verified.lean`), external packages (`replay/main.odin`, `consumer/main.odin`, `consumer/fixtures/*`), verification driver (`check.py`), all 20 `*_test.odin` files (including the new `scanner_io_faults_test.odin`), design and status reports (`design.md`, `design-review.md`, `implementation.md`, `tests.md`), the Rust reference under `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/crates/ai-usage-core/src/scanner/` (`mod.rs`, `file_scan.rs`, `log_reader.rs`, `claude.rs`, `codex.rs`, `antigravity.rs`), `docs/migration/{README.md,sources.tsv,cases.tsv}`, and the fresh verification log `.raven/gauge-usage_sources-check.log` (`2026-12-17 23:42:54`, strictly newer than all working-tree files under `odin/usage_sources/`, latest edit `23:09:31`) together with its generated artifacts under `.raven/usage_sources.8d21be28d9ab/` and `.raven/traces.5587944341/`.

---

## Resolution of Prior Findings

All four blocking findings (B1–B4) and all four non-blocking notes (N1–N4) from the previous review have been resolved:

- **Prior B1 (`mutant-consumer`, `mutant-replay`, `mutant-tests` in `check.py`)**: Resolved. `check.py:485-515` runs mutant package tests in both `-o:none` and `-o:speed` (5/68 tests fail specifically on `uncached_input` / Codex counters in both modes), passes all 19 multi-state traces to `mutant-replay` (fails on `uncached 10-3`), runs `mutant-consumer` against a fresh pristine copy of `consumer/fixtures/` (`mutant-fixture`) and explicitly asserts `"FAIL codex counters" in mclog` (verified in `.raven/usage_sources.8d21be28d9ab/mutant-consumer.log`), confirms `mutant-table != oracle`, and verifies the restored tree passes all 68 tests in both modes.
- **Prior B2 (Dead `doRescan` / unreachable `CandidateIgnored` / committed tail rollback in `model.qnt`)**: Resolved.
  - `model.qnt:290` uses `doRescan(st.observed - 1)` (genuinely enabled whenever `st.observed > 0`) and `model.qnt:298` adds `doCandidate("claude", 2, 0)` alongside `doCandidate("claude", 5, 0)`.
  - `check.py:356-386` runs 6 seeded `step`-only simulations (`42, 7, 99, 12345, 2024, 555`) and audits `STEP_REQUIRED_RES = {"Rescan", "CandidateIgnored"}` independently of directed `*_run` witnesses (`Rescan`: 13, `CandidateIgnored`: 4 in `check.py`; across `.raven/traces.5587944341/`'s 1,000 random traces, all 14 `res` tags fire through `step` alone, including `Rescan`: 2,199 and `CandidateIgnored`: 1,009).
  - `model.qnt` now persists `committed_line_len`, `committed_line_phys`, and `committed_discarding` on `doPublish`/`doReuse` and restores them on `doRollback`, verified by the new `pending_rollback_run` witness and checked in `replay/main.odin:270-280,311-318,415,430,436`.
  - Exhaustive 8-step TLC on `bounded.qnt` completes cleanly over the expanded state graph (`21,073,485` states generated, `4,286,838` distinct states, `0` states left on queue, graph depth `9`, `[ok] No violation found`), and `depth-control` fails as expected at depth 8 (`depths 0..8`).
- **Prior B3 (`fd_snapshot` swallowing `AllocationFailure`)**: Resolved. `scanner.odin:803-812` removes the redundant inner `path_snapshot` call; `fd_snapshot` only calls `os.fstat` and propagates `.AllocationFailure` / `.IO` / `.InvalidInput`. Every caller overlays `(mtime, ctime)` via `with_path_ctime` or post-read `path_snapshot`, propagating `.AllocationFailure` directly without downgrading `reliable = false`.
- **Prior B4 (No-op assertions and missing I/O fault-injection tests)**: Resolved.
  - `scanner_test.odin:976-988,1019-1046` replaces the tautological `path == path` check with canonical `os.stat` equality and `!= poisoned`, verifies retained `zone_id` via subsequent `.Reuse`, and adds `scanner_antigravity_poisoning` covering `conversation`/`workspace` buffer poisoning.
  - `scanner_test.odin:514-544` compares every `0..=len(content)` split prefix against an independent cold `prefix` scanner (events, `tail_state`, `counts`, `observed_size`, `new_complete_offset`) and verifies final `counts`, offsets, and `tail_state` against the cold oracle.
  - `scanner_test.odin:922-948` streams `20,000` Codex correction rows (~5.6 MiB) under a 4 KiB `max_bank_variable_bytes` and `max_local_entries = 1` budget.
  - `scanner_io_faults_test.odin` adds 5 real-file I/O fault and growth-mismatch tests: `scanner_verify_region_and_short_reads` (also led to fixing `core:os` `.EOF` -> `.UnexpectedEOF` mapping in `scanner.odin:772,982`), `scanner_io_truncate_unexpected_eof` (mid-scan truncate -> `.UnexpectedEOF`, rollback + cold parity retry), `scanner_io_replace_changed` (mid-scan rename -> `.Changed`, rollback + rescan retry), `scanner_io_close_fd_after_earlier_file` (closing open fd by `(device, inode)` after an earlier file staged -> `.IO`, rollback + retry with zero leaked memory), and `scanner_growth_pending_and_sample_mismatch_rescan` (both pending-byte rewrite and discard-sample rewrite force `.Rescan` with cold parity).
- **Prior N1–N4**: Resolved (`implementation.md` updated to the current TLC gate; `scanner.odin:225-228` returns `.Overflow` before `.LimitExceeded` on scratch wrap; dead `index_insert` removed; `file_adapter_posix.odin:19` guards `st.st_size < 0`).

---

## Non-Blocking Notes & Remaining Gaps

- **N1 (Cosmetic reference-path suffix in `implementation.md:107`)**: `implementation.md:107` cites `.raven/usage-migration/reference-f30689398f1c.lxe_qgvo/...` from an earlier scratch checkout of the same commit `f30689398f1c` (current checkout is `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`). Content is identical; no impact on code or evidence.
- **Gap G1 (Direct final-`os.close` error injection)**: As noted in `implementation.md:174-176`, handle-close injection during read exercises rollback and `.IO` propagation after an earlier file staged, while directly injecting an error return from the scanner's own final `os.close(fh)` call would require a mock filesystem seam.
- **Gap G2 (Sandbox `mise run test`)**: As noted in `implementation.md:186-191` and `tests.md`, repository-wide `mise run test` cannot write `~/.local/state/mise` under the sandbox and hits pre-existing unrelated `resident_app` failures. Stage approval is scoped to `odin/usage_sources`, whose full stage gate (`check.py`), Raven Lean/Quint checks, and `tests/ui_boundary.py` all pass cleanly.

---

## Reference & Inventory Reconciliation

Sources inspected under `.raven/usage-migration/reference-f30689398f1c.h00p_dlp/`:
- `crates/ai-usage-core/src/scanner/{mod.rs,file_scan.rs,log_reader.rs,claude.rs,codex.rs,antigravity.rs}`
- `docs/migration/{README.md,sources.tsv,cases.tsv}` (`sources` / `scanner_tests.rs` / `rust-03-incremental-scanner.md` rows)

| Reference behavior / `cases.tsv` row | Replacement / Design decision | Fixture IDs / Verification status |
| --- | --- | --- |
| `incremental_reuse_resume_and_rescan` | Forward streaming with explicit `ScanStep` (`Reuse`/`Resume`/`Rescan`) and `TailState` (`Empty`/`Pending`/`Discarding`) | Verified (`scanner_cold_mixed_and_reuse`, `scanner_split_append_and_cold_parity`, `scanner_per_byte_splits_all_sources`, `scanner_pending_only_shrink_and_inode_rotation`, `scanner_equal_size_mtime_rewrite_and_boundary_mismatch`, `scanner_growth_pending_and_sample_mismatch_rescan`, `consumer`) |
| `codex_forward_context_and_watermark`, `codex_reverse_preserves_pre_cutoff_context_and_append`, `review_long_codex_metadata_reverse_resume` | Forward streaming replacing reverse scan; changed nonempty `session_meta.id` clears `model`/`effort` (deliberate strengthening); 5-counter total vector request identity | Verified (`scanner_codex_corrections_and_session_reset`, `scanner_codex_transitions_matrix`, `codex_test.odin`, `codex_boundaries_test.odin`, `codex_identity_test.odin`, `consumer`) |
| `antigravity_effort_and_token_validation`, `antigravity_last_step_wins_and_wal_never_creates_shm` | Explicit `Location` (`conversation`, optional `workspace`); no SQLite/WAL reader in `usage_sources`; reject empty remaining model after effort-suffix strip | Verified (`antigravity_test.odin`, `antigravity_boundaries_test.odin`, `scanner_backdated_rules`, `scanner_binding_changes_rescan`, `scanner_antigravity_poisoning`, `consumer`) |
| `resume_reads_tail_and_boundary_only` | `FileReport.boundary_bytes_read` + `payload_bytes_read` accounting | Verified in `consumer` (`boundary=256`, `payload=334` on Codex resume; `0/0` on Claude/Antigravity reuse) |
| `rewrite_boundary_and_timezone_rebucket` | Any `Coverage` change (`since` or `zone_id`) rescans; POSIX `st_mtim` + `st_ctim` + post-read `fstat` and by-path recheck | Verified (`scanner_binding_changes_rescan`, `scanner_equal_size_mtime_rewrite_and_boundary_mismatch`, `scanner_io_replace_changed`, `scanner_truncate_epoch_and_malformed`) |
| `claude_latest_identity_and_effort` | Greatest timestamp wins, later traversal tie-break, `effort` before `perTurnEffort`, blank `cwd` absent | Verified (`claude_test.odin`, `claude_boundaries_test.odin`, `discriminator_order_test.odin`, `scanner_identity_ties_and_delimiters`, `scanner_blank_cwd_absent`, `scanner_multifile_shadow_restore_and_order`) |
| `active_boundary_retains_one_day_and_evicts`, `pinned_scanner_reuses_slot_and_reports_backdated_append`, `bounded_codex_scan_stops_before_old_history`, `review_resume_preserves_cached_coverage`, `review_prune_updates_coverage`, `claude_binary_search_skips_old_prefix_without_reading_full_file`, `antigravity_discovery_and_read_only_workspace`, `live_wal_workspace_and_historical_scan_isolation`, `review_closed_wal_and_invalid_workspace_rows` | Replaced by caller-owned scanners, explicit `Location`/`Coverage`, full rescan on coverage change, forward streaming, and host-owned discovery/workspace attribution | Replacement decisions documented in `design.md` and `implementation.md`; out of scope for headless `usage_sources` |

---

## Fresh Verification Evidence Audited

- **Primary log**: `.raven/gauge-usage_sources-check.log` (`2026-12-17 23:42:54`, newer than every file under `odin/usage_sources/`):
  - `.raven/raven lean prove odin/usage_sources/proofs/Verified.lean`: exit 0 (`643 declarations, 280 theorems, only propext/Classical.choice/Quot.sound`).
  - `odin test odin/usage_sources -vet -o:{none,speed} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1`: 68/68 passing with memory tracking in both modes, exit 0.
  - `.raven/raven quint check odin/usage_sources/model.qnt`: exit 0.
  - `quint test odin/usage_sources/model.qnt --backend rust --match _run$`: 13/13 passing, exit 0.
  - `.raven/raven quint test odin/usage_sources/model.qnt safe 1000 60 12345`: exit 0 (`replay: ok checks=28`, `replay-trace: ok files=1000 checks=507952`, traces in `.raven/traces.5587944341/`; audited all 14 `res` tags present via `step`).
  - `python -B odin/usage_sources/check.py`: exit 0 (scratch `.raven/usage_sources.8d21be28d9ab/`):
    - `quint-tlc` on `bounded.qnt`: `21,073,485` states generated, `4,286,838` distinct states, `0` states left on queue, depth `9`, `[ok] No violation found`; `depth-control` exited 1 at depth `8` (`belowLimit`, depths `0..8`).
    - `replay-traces` (19 files, 3,418 checks), `replay-tampered` (exit 1), `lean-differential` vs Odin `--table` vs Python oracle (exact match), `consumer` + `consumer-tampered` (`FAIL claude counters`), `deps` (`odin/usage_sources`, `odin/usage_sources/consumer`), test-tag & binary symbol leak audit all passed.
    - Production mutant (`uncached_input` `+ 1`): `mutant-tests-none` (5/68 failed), `mutant-tests-speed` (5/68 failed), `mutant-replay` (`FAIL uncached 10-3`), `mutant-consumer` on fresh fixture (`FAIL codex counters`), and `mutant-table` all failed as required; `test-restored-{none,speed}` passed 68/68.
  - `python -B tests/ui_boundary.py`: exit 0.
- **Package boundary & isolation audit**: Public API restricted to `scanner.odin` and `transitions.odin`; zero `core:testing` imports and zero `context.temp_allocator` calls in production code; all 20 `*_test.odin` files start with `#+test`; zero edits outside `odin/usage_sources/`.
