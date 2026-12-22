# Implementation Plan: `plan-onboarding`

- **planId**: `plan-onboarding`
- **planPath**: `impl-plans/active/plan-onboarding.md`
- **dependsOn**: `["plan-usage-sources"]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§2.6, §3.5)
- **writePaths**:
  - `odin/gauge_app/onboarding/model.odin`
  - `odin/gauge_app/onboarding/paths.odin`
  - `odin/gauge_app/onboarding/recheck.odin`
  - `odin/gauge_app/onboarding/resolve.odin`
  - `odin/gauge_app/onboarding/store.odin`
  - `tests/onboarding/flow_test.odin`
  - `tests/onboarding/persist_test.odin`
  - `tests/onboarding/recheck_test.odin`
  - `tests/onboarding/validate_test.odin`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 1–2 security, lifetime, concurrency, and UX bugs in `odin/gauge_app/onboarding`:
- **B-02**: Fix OOM fail-open in `recheck_config` (`recheck.odin:24-31`) and unchecked `make`/`append` in `build_config` (`resolve.odin:171-190`).
- **B-03**: Fix `change_sources` double-close/UAF trap (`resolve.odin:354-376,544-545`) by setting `r.session = nil` before returning (matching `reload` ownership contract).
- **B-12 & Low #5**: Replace non-atomic `temp_counter += 1` with `sync.atomic_add(&temp_counter, 1)` (`store.odin:76,298`); handle `unlinkat(temp)` errors after `link_at` (`store.odin:336-337`) so `st_nlink == 2` files are not silently abandoned.
- **B-14**: Harden directory/file opens in `store.odin:119-146` with `.CLOEXEC`, `O_NOFOLLOW` traversal, and `0700` creation without `make_directory_all` -> `fchmod` TOCTOU window.
- **review-app B4**: Separate corrupt selection record from missing file in `resolve.odin`; seed `change_sources` edit draft omitting missing entries so users can repair rotated/deleted logs in-app; treat missing optional `rate_limits` file as "no limits" in `recheck_config` (while continuing to reject missing logs and unsafe/symlink/excluded limits files).
- **review-app B7**: Return distinct `.Count` error when picking a 129th file (`resolve.odin:446`, `model.odin:112`), keeping draft intact and showing the count notice instead of aborting as OOM.
- **review-app B8**: Eliminate main-thread `context.temp_allocator` leak in `paths.odin:62` / `store.odin:119,134` (use stack buffer for path components or explicit temp guard).
- **review-app B12**: Allow approved "Start Fresh" (`resolve.odin:317,516`) to reset a damaged record at max revision `0xFFFFFFFF` back to revision `1` (protected by exact-byte publish check).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/gauge_app/app/sources.odin` (owned by Wave 5 `plan-gauge-app-host`; its `if res.session != nil && res.session != c.session` guard remains compatible with `r.session = nil` in the interim).
- Do NOT break `tests/onboarding/recheck_test.odin`: missing **log** files in `recheck_config` MUST still return `.Missing`, and unsafe/alias/symlink `rate_limits` files MUST still fail `recheck_config` and `recheck_limits`!
- Keep `odin/gauge_app/onboarding` 100% headless (zero Gekko/UI/replay imports).

## 3. Exact File-Level Changes & Contracts

1. **`odin/gauge_app/onboarding/recheck.odin`**:
   - Check allocator error on `make([dynamic]Entry, ...)` and `append(&entries, ...)`; on error return `.Allocation` (fail-closed, never `.None`).
   - When `cfg.limits_explicit` is true, check `recheck_limits`: if it returns `.Missing`, treat as absent/no limits (proceed validating enabled logs); if it returns `.Unsafe`, `.Excluded`, `.Syntax`, or `.Allocation`, fail closed with that error! Enabled missing log files continue to return `.Missing`.
2. **`odin/gauge_app/onboarding/resolve.odin` & `model.odin`**:
   - `build_config` (`resolve.odin:171-190`): check every `make`/`append` error, unwind partial allocations (including `conv`), and return `.Allocation`.
   - `change_sources` (`resolve.odin:354-376,544-545`): clear `r.session = nil` before returning on every exit path so caller retains sole ownership of `s` and `ob.destroy_result(&res)` never double-closes `s`.
   - Separate corrupt/damaged selection record from missing selected files (`resolve.odin:215-226,362-374`): when saved record bytes parse cleanly but one or more files are `.Missing`, allow entering `change_sources` / edit flow seeded with the still-valid entries (omitting missing ones) and reporting an explicit missing-file notice rather than "Saved setup is damaged" / unfixable refusal.
   - `draft_add` (`model.odin:112`, `resolve.odin:446`): return a typed result distinguishing `.Count` (exceeding 128 files) from `.Allocation`; on `.Count`, keep draft intact and stay in the picker menu with the count notice.
   - Start Fresh at `0xFFFFFFFF` (`resolve.odin:317,516`): when the user explicitly approves Start Fresh on a damaged record whose header revision is `max(u32)`, reset target revision to `1` while retaining exact-byte prior-content CAS validation in `publish`.
3. **`odin/gauge_app/onboarding/store.odin` & `paths.odin`**:
   - Replace `temp_counter += 1` with `sync.atomic_add(&temp_counter, 1)`.
   - After `link_at` in initial publish (`store.odin:336-337`), check `unlinkat(temp)` result and handle/report failure cleanly (do not leave `st_nlink == 2` silently).
   - Ensure all `open`/`openat` calls pass `.CLOEXEC` and use `O_NOFOLLOW` + `0700` mode on state dir creation/verification.
   - Eliminate unbounded `context.temp_allocator` allocations in `paths.odin:62` and `store.odin:119,134` by using fixed stack buffers for path segments (bounded by `NAME_MAX`/256 or `PATH_MAX`/2048) or freeing explicit allocations via `defer`.

## 4. Existing Patterns to Imitate

- `odin/gauge_app/onboarding/resolve.odin:reload` for `r.session = nil` non-owning session contract.
- `odin/gauge_app/onboarding/store.odin:348` for `fsync(dir)` after atomic publish.
- `tests/onboarding/recheck_test.odin` and `tests/onboarding/flow_test.odin` for synthetic macOS home fixtures.

## 5. Key Pitfalls & Invariants

- **OOM fail-closed**: Test `recheck_config` with a failing allocator — it MUST return `.Allocation`, NEVER `.None`.
- **`change_sources` + `destroy_result`**: Calling `res := change_sources(s, ...); destroy_result(&res)` MUST leave `s` open and usable, and closing `s` afterwards MUST pass `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` with zero double-free/UAF.
- **No `temp_allocator` growth**: Repeatedly calling `recheck_config` 100 times in a loop without calling `free_all(context.temp_allocator)` MUST show zero growth in `context.temp_allocator` usage.

## 6. Test Cases to Add

- `recheck_config` under failing allocator -> returns `.Allocation` (never `.None`).
- `recheck_config` with missing optional `rate_limits` file -> returns `.None`; with symlink/lock-alias `rate_limits` -> returns `.Unsafe`/`.Excluded`; with missing log file -> returns `.Missing`.
- `change_sources` followed immediately by `destroy_result(&res)` -> `s` remains valid and closes cleanly without double-close.
- Picking a 129th file -> returns count notice, preserves existing 128-file draft, stays in edit flow.
- Saved valid record where one log file was deleted -> `change_sources` seeds draft with remaining valid files instead of failing with damaged-state refusal.
- Damaged record with header revision `0xFFFFFFFF` + approved Start Fresh -> recovers cleanly at revision `1`.
- 100 consecutive `recheck_config` calls -> zero `context.temp_allocator` accumulation.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/gauge_app/onboarding -vet -vet-shadowing -vet-cast` -> exit `0`, zero warnings.
2. `mise run verify:onboarding` -> exit `0` (passes `Commit.lean`, Quint check/Rust sim/TLC, ITF replay, mutants, and checked + speed Odin tests with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`).

## 8. Completion Criteria & Progress Tracking

- Both commands exit `0`; `git diff` touches only `writePaths`; logs recorded in worker progress notes.
