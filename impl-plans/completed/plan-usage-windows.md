# Implementation Plan: `plan-usage-windows`

- **planId**: `plan-usage-windows`
- **planPath**: `impl-plans/active/plan-usage-windows.md`
- **dependsOn**: `[]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§1, §3.5, §4, §5.2, §5.3)
- **writePaths**:
  - `odin/usage_windows/blocks.odin`
  - `odin/usage_windows/buckets.odin`
  - `odin/usage_windows/calendar.odin`
  - `odin/usage_windows/dashboard.odin`
  - `odin/usage_windows/decimal.odin`
  - `odin/usage_windows/rolling.odin`
  - `odin/usage_windows/calendar_test.odin`
  - `odin/usage_windows/dashboard_test.odin`
  - `odin/usage_windows/decimal_test.odin`
  - `odin/usage_windows/rolling_test.odin`
  - `odin/usage_windows/proofs/UsageWindowsProofs.lean`
  - `odin/usage_snapshot/windows/blocks.odin`
  - `odin/usage_snapshot/windows/buckets.odin`
  - `odin/usage_snapshot/windows/calendar.odin`
  - `odin/usage_snapshot/windows/dashboard.odin`
  - `odin/usage_snapshot/windows/decimal.odin`
  - `odin/usage_snapshot/windows/rolling.odin`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 2 correctness bugs, Wave 3 performance bottlenecks, and Wave 4 Lean proof gaps in `odin/usage_windows` while keeping its vendored copy `odin/usage_snapshot/windows` textually identical (except package clause `usage_snapshot_windows` and `@(raven_checked)` stripping on `scalar.odin` per `odin/usage_snapshot/windows/VENDORED.md`).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT delete or merge `odin/usage_snapshot/windows/` (stock `vendor/raven` plain-build runners depend on it; see `design-odin-audit-resolution.md` §1).
- Do NOT edit `odin/usage_windows/scalar.odin` or `odin/usage_snapshot/windows/scalar.odin` unless required; keep all existing `@(raven_checked)` obligations intact.
- Do NOT edit `mise.toml`, `odin/usage_snapshot/build.odin`, or any file outside `writePaths`.

## 3. Exact File-Level Changes & Contracts

1. **5-hour block boundary arithmetic (`odin/usage_windows/blocks.odin` + mirror `odin/usage_snapshot/windows/blocks.odin`)**:
   - Align the `I64_MAX - 18000` upper-bound check in `build_blocks` (`blocks.odin:111-116`) to use checked `i128` difference arithmetic matching `odin/usage_snapshot/build.odin` so timestamps near `max(i64)` never overflow or diverge between packages.
2. **Scratch allocator discipline (`odin/usage_windows/dashboard.odin` + mirror `odin/usage_snapshot/windows/dashboard.odin`)**:
   - In `machine_filter_build` (`dashboard.odin:131`), allocate the temporary sorting buffer from the caller's `scratch` allocator rather than the long-lived `allocator`.
3. **Performance optimizations (all mirrored verbatim to `odin/usage_snapshot/windows/`)**:
   - `decimal.odin:220-234` (`decimal_cmp`): add an `a.scale == b.scale` fast path comparing `u128` magnitudes/signs directly before falling back to cross-scaling.
   - `rolling.odin:579-593`: size per-partition scratch buffers by the current partition's length rather than total event count across all partitions.
   - `calendar.odin:266-273`: replace the `O(Z^2)` duplicate/contiguity validation loop with an `O(Z)` single-pass sorted check (preserving exact rejection semantics for unsorted, overlapping, or duplicate zone entries).
   - `buckets.odin:151-157`: replace double `less(a, b) || less(b, a)` equality checks with a single direct key equality comparison or 3-way comparator.
4. **Mirror parity (`odin/usage_snapshot/windows/*.odin`)**:
   - Every edit made to `blocks.odin`, `buckets.odin`, `calendar.odin`, `dashboard.odin`, `decimal.odin`, and `rolling.odin` in `odin/usage_windows/` MUST be mirrored byte-for-byte into `odin/usage_snapshot/windows/` keeping only `package usage_snapshot_windows` as the package clause (imitate existing `odin/usage_snapshot/windows/blocks.odin` header).
5. **Strengthened Lean 4 proofs (`odin/usage_windows/proofs/UsageWindowsProofs.lean`)**:
   - Generalize `group_conservation` (`UsageWindowsProofs.lean:269`) from a 2-way split alias to an n-way key-partition conservation theorem over arbitrary finite key lists (`List.sum` over partitioned groups equals original list sum).
   - Strengthen `allocation_sums_to_cached` (`UsageWindowsProofs.lean:236`) and add a theorem characterizing exact vs `InexactCost` outcomes in `decimal_mul_div` / `partition_cost_set` (ranked item #7 in `audit-lean/report.md`: e.g., share `1/3` triggers `InexactCost`, while divisible quotients conserve cached cost).
   - Zero `sorry`, zero `admit`, zero custom axioms.

## 4. Existing Patterns to Imitate

- `odin/usage_windows/decimal.odin:decimal_add` for overflow-checked `u128` arithmetic.
- `odin/usage_snapshot/windows/VENDORED.md` for exact vendored-copy parity rules.
- `odin/usage_windows/proofs/UsageWindowsProofs.lean` existing theorem structure and Lean 4.36.0 pure-core proof style.

## 5. Key Pitfalls & Invariants

- **Drift audit failure**: `odin/usage_snapshot/check.py` stage 7b diffs every production file in `odin/usage_windows/` against `odin/usage_snapshot/windows/` line-by-line after stripping package clauses; even a trailing whitespace or comment difference outside the header will fail Wave 2 `verify:usage-snapshot`.
- **Signed zero in `decimal_cmp`**: `a.scale == b.scale` fast path MUST still treat `+0` and `-0` as equal (matching existing `decimal_cmp` semantics) and respect negative magnitude ordering (`-5 < -2`).
- **Allocator leaks**: Run all Odin tests with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in both `-o:none` and `-o:speed`.

## 6. Test Cases to Add

- `blocks.odin`: event timestamp at `max(i64) - 100` -> no overflow, consistent with `i128` 5-hour span comparison.
- `dashboard.odin`: `machine_filter_build` with distinct `allocator` vs `scratch` -> zero temporary allocations left on `allocator`.
- `decimal.odin`: `decimal_cmp` equal-scale cases (`+0` vs `-0`, negative vs negative, positive vs positive, `max(u96)` boundary) -> exact match with cross-scale reference.
- `calendar.odin`: unsorted, overlapping, duplicate, and valid large zone tables -> identical accept/reject decisions in `O(Z)`.
- `UsageWindowsProofs.lean`: n-way `group_conservation` over multi-key list and `InexactCost` witness (`1/3`) vs exact division witness -> compiles with zero `sorry`/custom axioms.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin test odin/usage_windows -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/uw-none` -> exit `0`, all tests pass, zero leaks/bad frees.
2. `odin test odin/usage_windows -o:speed -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/uw-speed` -> exit `0`, all tests pass.
3. `odin check odin/usage_windows -vet -vet-shadowing -vet-cast -custom-attribute:raven_checked,raven_wrap` and `odin check odin/usage_snapshot/windows -vet -vet-shadowing -vet-cast` -> exit `0`, zero warnings.
4. `mise run verify:usage-scalar` -> exit `0`.
5. `.raven/raven lean prove odin/usage_windows/proofs/UsageWindowsProofs.lean` -> exit `0`, zero `sorry`/custom axioms.
6. `python3 -B odin/usage_windows/check.py` (or `python3 -B odin/usage_windows/tools/verify.py`) -> exit `0`, confirming `KernelCorrespondence.lean` and `UsageWindowsProofs.lean` pass.

## 8. Completion Criteria & Progress Tracking

- All 6 mirrored source files in `odin/usage_windows/` and `odin/usage_snapshot/windows/` match verbatim modulo package clause.
- All 6 verification commands exit `0` with complete logs recorded in the worker's own progress log.
- Re-read each edited file fresh before editing and verify `git diff` touches only `writePaths`.
