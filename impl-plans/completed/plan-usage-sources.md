# Implementation Plan: `plan-usage-sources`

- **planId**: `plan-usage-sources`
- **planPath**: `impl-plans/active/plan-usage-sources.md`
- **dependsOn**: `[]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§2.3, §3.5, §4, §5.2)
- **writePaths**:
  - `odin/usage_sources/scanner.odin`
  - `odin/usage_sources/framer.odin`
  - `odin/usage_sources/json_fields.odin`
  - `odin/usage_sources/json_integer.odin`
  - `odin/usage_sources/claude.odin`
  - `odin/usage_sources/codex.odin`
  - `odin/usage_sources/codex_quota.odin`
  - `odin/usage_sources/file_adapter_posix.odin`
  - `odin/usage_sources/text.odin`
  - `odin/usage_sources/timestamp.odin`
  - `odin/usage_sources/model.qnt`
  - `odin/usage_sources/replay/main.odin`
  - `odin/usage_sources/check.py`
  - `odin/usage_sources/proofs/Verified.lean`
  - `odin/usage_sources/scanner_test.odin`
  - `odin/usage_sources/framer_test.odin`
  - `odin/usage_sources/json_fields_test.odin`
  - `odin/usage_sources/text_test.odin`
  - `odin/usage_sources/timestamp_test.odin`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 1–4 findings in `odin/usage_sources`: H4 opt-in append-only strict-growth eligibility + attempt-private `retry_cache` for bounded `.Changed` retry; B-09/B6 `max_total_bytes` blind spot for the in-progress file; B-22c symlink deduplication; POSIX `tv_sec * 1e9` overflow & `st_dev` sign extension; `filename_stem("..")`; Wave 3 single-pass JSON field extraction, `.Reuse` zero-clone ownership move, running `bank_capacity_bytes`, stat-first fewer syscalls, newline bulk framing, index sorting, byte-loop JSON integer parsing; and Wave 4 strengthened Lean proofs (`admit_local` identity index/rehash, order-independent merge, two-bank rollback/swap, H4 recheck vs append-only prefix, and Ranked #11 `parse_timestamp` + JSON integer range acceptance).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT relax Codex quota future-filter ordering or `300`/`10080` minute window matching (`design-docs/user-qa/codex-quota-policy.md` preserves `quota.md` defaults).
- Do NOT publish a partial scanner view into `s.current` during `.Changed` retries.
- Do NOT assume ordinary user-selected files are append-only (`append_only_eligible` MUST default to `false`).
- Do NOT break existing public signatures of `S.refresh` (keep defaulted parameters for backward compatibility with Wave 1 siblings).

## 3. Exact File-Level Changes & Contracts

1. **Public additive contract (`odin/usage_sources/scanner.odin`)**:
   - Add `append_only_eligible: bool` (default `false`) to `Location`.
   - Keep `refresh(s: ^Scanner, locations: []Location, coverage: Coverage, stop: Stop = {}, max_changed_retries: u32 = 0) -> Error` backward-compatible via default parameter so existing callers pass 0 retries and `gauge_app/worker.odin` (Wave 3) passes `max_changed_retries = 2`.
2. **H4 Post-read recheck & attempt-private `retry_cache` (`odin/usage_sources/scanner.odin`)**:
   - **Equal-size files (`new_size == snap.size`)**: preserve full existing `fd_snapshot` (`device`, `inode`, `size`, `mtime`) and `path_snapshot` (`device`, `inode`, `size`, `mtime`, `ctime`) checks; any mismatch rejects `.Changed`.
   - **Replacement or shrink (`!sameInode || new_size < snap.size`)**: always reject `.Changed`.
   - **Strict growth (`new_size > snap.size`)**: accept ONLY when (a) `r.loc.append_only_eligible == true` (or kernel-enforced `UF_APPEND` on Darwin `st_flags`), (b) fd + path `(device, inode)` match and `new_size > snap.size`, and (c) re-reading trailing boundary (`min(complete, 256)` bytes ending at `complete`) and carried pending bytes `[complete, snap.size)` matches the scanned buffer byte-for-byte. Keep `new_state.observed = snap.size` (never chase growing end). Unqualified inputs (`append_only_eligible == false`) ALWAYS reject growth with `.Changed` even when tail bytes match!
   - **Attempt-private `retry_cache`**: When `process_file` returns `.Changed` at file index `i` and `retry < max_changed_retries`:
     - Move completed `s.staging.files[0..<i]` into an attempt-private `retry_cache: [dynamic]file_state` (allocated from `s.allocator`, charged against `s.limits.max_total_bytes` alongside `s.current` + `s.staging`, NEVER published into `s.current` or `S.view`).
     - Free `s.staging.reports` and failed partial file `i`.
     - On retry `retry + 1` (checking `stop` first): for each resolved file `r`, check `retry_cache` first (then `s.current`). Require full binding + fd/path stamp revalidation (`design.md:45`) before reusing a cached candidate (zero-clone move into new `s.staging`); if the candidate changed on disk, discard its stale `retry_cache` entry and rescan from disk cleanly.
     - Always free `retry_cache` via `defer` on commit, cancellation, retry exhaustion, or any error; commit `s.staging -> s.current` atomically ONLY when all files succeed and merge cleanly.
3. **Memory accounting & symlink dedup (`odin/usage_sources/scanner.odin`)**:
   - **B-09 / B6**: Include the in-progress `new_state` (`locals` + `index` capacity) in `total_live_bytes(s)` before every growth (`admit_local`, `copy_file_state`, `index_rehash`), and maintain a running `capacity_bytes` counter on each bank (`P6`, replacing `O(files)` loops per cloned string).
   - **B-22c**: Canonicalize / resolve symlinks (or compare canonical resolved paths and `(dev, ino)` where `dev != 0`) before scanning so symlink aliases pointing to the same file are rejected/deduplicated instead of double-counted.
4. **POSIX adapter & text helpers (`file_adapter_posix.odin`, `text.odin`)**:
   - `file_adapter_posix.odin:21-24`: use checked/widening `i128` for `tv_sec * 1_000_000_000 + tv_nsec` and zero-extend `st_dev` cleanly (`u64(u32(st.st_dev))` or unsigned cast matching platform width, avoiding sign extension).
   - `text.odin:8-20`: fix `filename_stem("..")` to return `".."` instead of `"."`.
5. **Wave 3 performance optimizations**:
   - `json_fields.odin`, `claude.odin`, `codex.odin`, `codex_quota.odin` (`P-01`/`P2`): implement single-pass validating `json_extract_fields` that validates the object once, preserves duplicate-key rejection (including after unescaping), and records all requested raw field slices in one walk.
   - `scanner.odin` (`P-02`/`P3`/`P8`/`P9`): on `.Reuse` (unchanged binding/identity/size/stamps), avoid cloning strings/rebuilding indexes by moving ownership from `s.current` ONLY at commit time (preserving rollback safety if any later file fails!); stat-first before opening when checking reuse; reserve `refs`/`winners` upfront; sort compact index/key records instead of moving 224-byte `global_ref` and `Event` structs by value.
   - `framer.odin:16-32` (`P7`): replace byte-at-a-time loop with newline scan (`bytes.index_byte`) + bulk slice copy, updating the 256-byte boundary ring sample in bulk at line ends.
   - `json_integer.odin:9` (`P-19`): iterate raw bytes (`for i in 0..<len(s)`) instead of UTF-8 rune decoding.
6. **Wave 4 Lean proofs, Quint model, replay & check harness (`odin/usage_sources/proofs/Verified.lean`, `model.qnt`, `replay/main.odin`, `check.py`)**:
   - Update `model.qnt`, `replay/main.odin`, and `check.py` together to distinguish equal-size recheck, unqualified growth `.Changed`, eligible append-only growth, and private `retry_cache` rollback/cleanup, keeping `verify:usage-sources` ITF replay and differential checks in lockstep.
   - Strengthen `Verified.lean`:
     - Ranked #1: identity index lookup/rehash preservation (`admit_local`).
     - Ranked #2: order-independent merge (`reduceCandidates` equivalence).
     - Replace trivial 2-line `rollback_preserves_committed_state` with two-bank rollback/swap model (including `.Reuse` move-only-on-commit safety).
     - Ranked #11 (`parse_timestamp` & JSON integers): prove exact RFC3339 Gregorian leap-year/seconds/offset/nanos range acceptance without `i64` overflow and JSON unsigned/signed integer bounds (`u64::max` vs `u64::max + 1`, no exponents/leading zeros).

## 4. Existing Patterns to Imitate

- `odin/usage_sources/scanner.odin:process_file` for transactional rollback and fd/path recheck order.
- `odin/usage_sources/json_fields.odin:json_field` for duplicate-key rejection and depth limits.
- `odin/usage_sources/proofs/Verified.lean` existing Lean 4 proof organization.

## 5. Key Pitfalls & Invariants

- **Rollback invariant on `.Reuse` zero-clone**: NEVER mutate or steal slices from `s.current.files[k]` before all files in the batch pass and merge; store a non-owning reuse reference (`reuse_from_current_idx`) in `s.staging` and transfer ownership ONLY at the final commit swap so any failure leaves `s.current` 100% intact!
- **`max_total_bytes` under retry**: `retry_cache` bytes MUST be counted in `total_live_bytes` so retry cannot silently exceed `Limits.max_total_bytes`.
- **Unescaped duplicate keys**: `json_extract_fields` MUST still reject duplicate keys even when one key uses `\uXXXX` escapes (matching `json_fields_boundaries_test.odin`).

## 6. Test Cases to Add

- H4 cold two-file retry: stable `a.jsonl` + unqualified `b.jsonl` appended mid-scan -> `a.jsonl` reused after revalidation on retry, `b.jsonl` rescanned, both committed atomically; if `a.jsonl` mutates before retry, `a.jsonl` is rescanned; on retry exhaustion, `s.current` unchanged and zero leaks.
- H4 rewrite rejection: equal-size rewrite (`mtime` changed), unchanged-tail interior rewrite + append (`append_only_eligible=false`), and eligible strict append (`append_only_eligible=true`) -> first two reject `.Changed`, third accepts with `observed == snap.size` and resumes to cold-scan parity.
- B-09: single huge file exceeding `max_total_bytes` during `admit_local` -> returns `.LimitExceeded` (not OOM or overrun).
- B-22c: symlink alias to already-selected file -> rejected/deduplicated without double counting.
- `filename_stem("..") -> ".."`, `file_adapter_posix` large `tv_sec` / high-bit `st_dev` -> no overflow/sign extension.
- Ranked #11 boundary vectors: `2024-02-29T23:59:59.999999999+23:59` (ok), `2023-02-29T00:00:00Z` (reject), `2024-01-01T23:59:60Z` (reject), `18446744073709551615` (ok), `18446744073709551616` (reject), `1e3` (reject).

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/usage_sources -vet -vet-shadowing -vet-cast` -> exit `0`, zero warnings.
2. `odin test odin/usage_sources -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/us-none` and `-o:speed` -> exit `0`, zero leaks/bad frees.
3. `mise run verify:usage-sources` -> exit `0` (passes Lean proofs, Quint check/replay, file faults, and mutation controls).

## 8. Completion Criteria & Progress Tracking

- All verification commands exit `0` with complete logs recorded in worker progress notes.
- `git diff` touches only `writePaths`; no partial scanner state can ever be observed on error.
