APPROVED

# Independent Design Review: `odin/usage_sources`

## Verdict

`odin/usage_sources/design.md` is **APPROVED**.

The design satisfies the bounded streaming ingestion contract for Claude Code, Codex and Antigravity, preserves the behavioral rules of `.raven/reference/crates/ai-usage-core/src/scanner` (with explicit, well-justified strengthenings), aligns with `odin/usage_windows/design.md` and `PricedEvent`, enforces strict package and allocator boundaries, and defines verifiable invariants (`I1`–`I5`) suitable for Lean proofs and Quint replay.

## Verification Against Reference and Requirements

1. **Equivalence to a fresh forward scan (`I1`–`I4`)**
   - Choosing forward streaming over the Rust reference's reverse-scan (`codex.rs`) and binary-search (`log_reader.rs`) shortcuts eliminates subtle edge cases on unordered timestamps, backdated appends and mid-file session resets while keeping memory strictly bounded.
   - Rebuilding on *any* `Coverage` change — including narrowing `since` — avoids a real divergence where in-place pruning after a backdated Codex/Antigravity overwrite would hide an earlier eligible version of the same key.
   - Merging per-file local winners in ascending canonical path order fixes the nondeterministic worker-completion order in `aggregation/snapshot_scan.rs` (`run_time_slice_workers`).
   - Requiring `content_epoch` increments for undetectable interior rewrites (equal size + preserved stamps, or truncate-and-regrow matching boundary/pending samples) is explicit and honest about filesystem limits.

2. **Per-source typed decoders and corrections**
   - **Claude Code**: Correctly matches `scanner/claude.rs` on `type == "assistant"`, `message.role == "assistant"`, `sessionId` default `""`, `requestId` fallback to `message.id` only on absence/null (preserving explicit `""`), verbatim nonblank `cwd`, `effort` before `perTurnEffort` with non-string fallback and invalid-string precedence, independent `cache_creation_input_tokens` vs `ephemeral_5m_input_tokens`/`ephemeral_1h_input_tokens`, missing/null counters as zero, and timestamp-maximum deduplication with later-traversal tie-break.
   - **Codex**: Correctly matches `scanner/codex.rs` on canonical filename stem fallback, `turn_context` model/effort replacement, `event_msg`/`token_count` requiring both `last_token_usage` and `total_token_usage` (with missing/null `info` or operand treated as `unrelated`, missing numeric components defaulting to zero and explicit `null` numeric components failing), 5-tuple `total_token_usage` identity, `uncached = max(0, input - cached)` and `cache_read = cached`, and last-occurrence replacement even when backdated. Clearing `model` and `effort` when `session_meta` switches to a different nonempty `payload.id` is a sound strengthening that prevents stale turn attribution without erasing prior emitted sessions.
   - **Antigravity**: Correctly matches `scanner/antigravity.rs` on `source == "MODEL"`, `step_index: i64`, `created_at` RFC3339, single case-sensitive effort suffix stripping (`-xhigh`, `-high`, `-medium`, `-low`, `-max`, `-minimal`), optional signed counts in `[0, 2147483647]` with at least one positive, ignoring all-zero rows, opaque caller-supplied `conversation` and optional absolute `workspace`, and last-occurrence replacement. Rejecting an empty remaining model after suffix stripping improves on the Rust code.

3. **Checkpointing, framing, resource bounds, and rollback (`I1`, `I2`, `I3`, `I5`)**
   - `I1` distinguishes complete offset `C` from observed size `S` (`0 ≤ C ≤ S`), rescans on shrink below `S` (including pending-only shrink) and equal-size stamp changes, verifies boundary + pending bytes (or discard trailing sample) on growth, and rechecks opened identity, path binding, size and stamps before acceptance (including reused files).
   - `I2` defines a chunk-partition-invariant LF framer that counts CR against the physical line limit before stripping one final CR, retains partial tails across polls, and discards oversized lines through LF in O(1) extra memory.
   - `I3` and `I5` enforce double-bank atomic swap with zero partial publication, reclaimable string storage under repeated corrections to a single key, explicit checked arithmetic, deterministic classification order at LF, and clean rollback on I/O, limit, cancellation, or allocation failure.

4. **Package boundary and testability**
   - Single headless `odin/usage_sources` package with private helpers, separate importing `odin/usage_sources/consumer` and `odin/usage_sources/replay` packages, no implicit roots/env/clock/UI/DB/network dependencies, and explicit pure value-level procedures for Quint replay and differential checking against Lean definitions.

## Non-Blocking Implementation Notes

The following minor clarifications do not require design revision and should be observed directly during implementation:

1. **Lifecycle distinction on `view`**: Calling `view` on a zeroed, uninitialized or destroyed `Scanner` should return `InvalidState`; calling `view` on an initialized `Scanner` before its first successful `refresh` returns `NoSnapshot`. An empty first `refresh` succeeds, advances `generation` to `1`, and makes `view` return an empty snapshot rather than `NoSnapshot`.
2. **Pre-open file count limit**: Enforce `len(files) <= limits.max_files` (`LimitExceeded`) during step 1 validation (I5) before opening any file handles.
3. **Discard-mode trailing sample**: Retain `min(S, 256)` bytes ending at `S` (not only `min(S - C, 256)`) while in `discarding` state. When `limits.max_line_bytes < 256` and the oversized line finishes with LF fewer than 256 bytes past `S`, this directly supplies the rolling 256-byte boundary ending at `C_new` without having to re-read or splice across `C`.
4. **Codex no-op `turn_context` and `cwd` blankness**: Ensure a `turn_context` with missing/null/empty `model` receives a consistent disposition (`unrelated` or `context`) across both cold and incremental paths, and check `cwd` blankness using UTF-8 whitespace (matching Rust `str::trim()`) while keeping JSON blank-line detection strictly on JSON whitespace (`0x20`, `0x09`, `0x0D`).
5. **Canonical filename stem**: Match Rust `Path::file_stem()` on edge names (e.g. `foo.bar.jsonl` → `"foo.bar"`, `.jsonl` → `".jsonl"`, `noext` → `"noext"`).
6. **RFC3339 edge bounds**: Accept standard `T`/`t` and `Z`/`z`, reject offset hours `> 23`, offset minutes `> 59`, leap second `60`, trailing `.` with 0 fraction digits, and `> 9` fraction digits.

## Formal Proofs Authored

Independent mathematical contracts and proofs are checked in at [Verified.lean](proofs/Verified.lean) covering:
- LF framing chunk-partition invariance, line-length bound, single-CR stripping, and oversized discard recovery (`I2`).
- Checkpoint decision soundness/completeness and `0 ≤ C ≤ S` offset preservation (`I1`).
- Candidate rank total order, winner reduction over stream concatenation and file merges, `since` pre-filtering, and a formal proof that coverage narrowing can diverge from post-hoc pruning (`I4`).
- Codex session-change turn reset preventing stale model/effort attribution, plus invariance under malformed/unrelated rows.
- Codex uncached-input conservation (`uncached + cached = max(input, cached)`) over both `Nat` and `UInt64`, and checked 4-counter primary token sum representability.
- Double-bank rollback preserving committed state across single and multi-step failures, generation monotonicity on commit, and shadow restoration when a winning file is removed (`I3`, `I5`).

Verification evidence:
- Command: `mise exec -- .raven/raven lean prove odin/usage_sources/proofs/Verified.lean`
- Exit status: `0`
- Complete log: `.raven/usage_sources-lean-prove.log`
- Result: `axiom audit ok: odin/usage_sources/proofs/Verified.lean (643 declarations, 280 theorems, only propext/Classical.choice/Quot.sound)` (warnings treated as errors; no `sorry`, axioms or postulates).
