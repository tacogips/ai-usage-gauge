# Usage windows: independent review

Scope: `odin/usage_windows` against `odin/usage_windows/design.md`, `AGENTS.md`, `.agents/skills/odin-package-design/SKILL.md`, and the Rust reference snapshot at `fd49d63` (`.raven/port-reference/crates/ai-usage-core`). All paths below are relative to the repository root. No source code was edited in this review.

## Verdict

**CHANGES REQUIRED.**

The core pure Odin package (`instant.odin`, `bigint.odin`, `decimal.odin`, `calendar.odin`, `filter.odin`, `sort.odin`, `rolling.odin`, `buckets.odin`, `blocks.odin`, `totals.odin`) compiles cleanly under `-vet`, passes all 58 native tests (including the independent differential oracle and allocation-failure tests with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees), passes `tests/usage_boundaries`, and maintains clean headless dependency boundaries (zero floats, IO, OS, clock, network, timezone-database, or GUI/Metal imports).

However, **three blocking defects** fail live verification right now, and several **major** specification/verification gaps remain before integration:

1. Refactoring `odin/usage_windows/scalar.odin` to import `odin/usage_windows/kernel` broke the repository's existing `verify:usage-scalar` task (a dependency of `mise run test`).
2. `odin/usage_windows/replay/driver.odin.in` has a **use-after-free** on `context.temp_allocator` inside `apply_step` that corrupts replay failure diagnostics with binary garbage and crashes `odin/usage_windows/tools/verify.py` during tamper and mutant verification.
3. `bin/raven-lean prove odin/usage_windows/proofs/UsageWindowsProofs.lean` fails with exit status 1 (unused-variable warnings treated as errors), and no Lean correspondence proof links the extracted kernel (`Kernel.lean`) to the abstract contracts or discharges the 5 `raven-ir` obligations under clean and mutated code.

---

## Actionable findings

### Blocking

#### B1. `verify:usage-scalar` (and `mise run test`) fails after splitting `scalar.odin` into `kernel/`

* **Location**: `odin/usage_windows/scalar.odin:3`, `odin/usage_windows/kernel/kernel.odin`, `mise.toml:132-151`
* **Evidence**: Running the `verify:usage-scalar` commands against `.raven/raven` exited **1** with 15 errors (`.raven/usage_windows/review_logs/03-verify-usage-scalar.log`):
  ```text
  odin/usage_windows/scalar.odin:3:1: error[E_IMPORT]: imports are not part of the verified fragment (no IO, OS or FFI)
  odin/usage_windows/scalar.odin:9:19: error[E_UNKNOWN_IDENT]: unknown identifier 'kernel'
  ...
  odin/usage_windows/scalar.odin: rejected with 15 error(s)
  ```
* **Root cause**: `mise.toml`'s `verify:usage-scalar` already targets the single file `odin/usage_windows/scalar.odin` and concatenates `tests/usage_boundaries/Arithmetic.lean` against its extracted `Core.lean`. Splitting the procedures into `odin/usage_windows/kernel/kernel.odin` and turning `scalar.odin` into forwarding aliases broke that contract (and also dropped `cached_part`). Because `raven-ir` accepts a single `.odin` file directly, the `kernel/` subpackage is unnecessary and runs counter to `.agents/skills/odin-package-design/SKILL.md` ("Prefer merging packages that merely forward each other's state").
* **Fix**: Restore the Raven-IR scalar kernel procedures directly in `odin/usage_windows/scalar.odin` (keeping `package usage_windows` and any symbol `tests/usage_boundaries/Arithmetic.lean` expects), remove the forwarding `odin/usage_windows/kernel/` subpackage, point `odin/usage_windows/tools/verify.py` at `odin/usage_windows/scalar.odin`, and verify `verify:usage-scalar` exits 0.

#### B2. Use-after-free in `replay/driver.odin.in` corrupts failure output and crashes `verify.py`

* **Location**: `odin/usage_windows/replay/driver.odin.in:188`, interacting with `quint-odin/driver.odin:194,211,224-228`
* **Evidence**:
  * `odin/usage_windows/tools/verify.py` crashed with `UnicodeDecodeError: 'utf-8' codec can't decode byte 0xbc in position 184` on `tamper-result` (`.raven/usage_windows/review_logs/01-verify.log`) and byte `0xdf` on `mutant-replay` (`.raven/usage_windows/review_logs/07-verify-mutants.log`).
  * Raw capture of `.raven/usage_windows/clean_root/runner .raven/usage_windows/tamper/result.itf.json` (`.raven/usage_windows/review_logs/02-tamper-result-raw.bin`) and all five tamper cases (`.raven/usage_windows/review_logs/10-tamper-and-shrink.log`) shows the `action:` line printing overwritten memory — raw binary bytes on `tamper-result`, `tamper-fault`, and `mutant-replay`, and `[Row{t = 900, c = 2, d = 1}]` (the `expected.raw` diff buffer) as `action:` on `tamper-boundary`.
* **Root cause**: `quint-odin/driver.odin:211` formats `text := fmt.tprintf("%v", action)` into `context.temp_allocator` *before* calling `d.apply_step(state, action)`, and passes `text` to `set_failure` *after* `d.apply_step` returns (`quint-odin/driver.odin:226`). `quint-odin/driver.odin:194` already executes `defer free_all(context.temp_allocator)` at the end of `run_step`. Calling `free_all(context.temp_allocator)` inside `apply_step` (`driver.odin.in:188`) frees `text` prematurely; subsequent `diffs` allocations in `context.temp_allocator` overwrite it.
* **Fix**: Delete `free_all(context.temp_allocator)` at `odin/usage_windows/replay/driver.odin.in:188` (let `quint-odin/driver.odin:194` manage the per-step temp arena). Re-run `verify.py` through all five tamper cases, `shrink`, `shrunk-still-fails`, `mutant-replay`, and `mutant-native-tests`.

#### B3. Lean proof stage fails (`exit 1`) and lacks kernel correspondence + Lean mutant verification

* **Location**: `odin/usage_windows/proofs/UsageWindowsProofs.lean:63,135`, `odin/usage_windows/tools/verify.py:187-188,263-281`
* **Evidence**: `bin/raven-lean prove odin/usage_windows/proofs/UsageWindowsProofs.lean` exited **1** (`.raven/usage_windows/logs/09-lean-prove.log`):
  ```text
  odin/usage_windows/proofs/UsageWindowsProofs.lean:63:46: error: Variable name `h` is not explicitly referenced.
  odin/usage_windows/proofs/UsageWindowsProofs.lean:135:5: error: Variable name `ha` is not explicitly referenced.
  ```
  Because compilation failed before the axiom audit, `UsageWindowsProofs.lean` is unproved.
* **Proof correspondence gap**: Even after removing the two unused hypotheses, `UsageWindowsProofs.lean` only proves standalone properties over `Int`/`Nat`/`List` and never references the extracted Lean definitions (`Kernel.lean`: `choose_source`, `in_half_open`, `floor_remainder`, `floor_multiple_fits`, `floor_multiple`, `add_u64_fits`, `add_u64`, `hours_to_seconds`, `watermark_aligned`) or discharges the 5 `raven-ir obligations` (`.raven/usage_windows/logs/03-ir-obligations.log`: `Div_Nonzero`, `Div_No_Overflow` on `floor_remainder`; `No_Overflow` on `floor_multiple`, `add_u64`, `hours_to_seconds`). In particular, `UsageWindowsProofs.lean` proves properties of Lean's Euclidean `Int.%`, not Odin's truncated `Int.tmod` plus negative adjustment (`raven_rem_i64` + `if r < 0 then r + width else r`). Consequently, mutating `in_half_open` cannot fail any Lean theorem — failing requirement 4 of `design.md`.
* **Fix**:
  1. Remove unused bindings `h` (`line 63`) and `ha` (`line 135`) in `UsageWindowsProofs.lean`.
  2. Add a correspondence proof file (appended to or importing the extracted `.raven` Lean file, following `mise.toml:149-150` / `tests/usage_boundaries/Arithmetic.lean`) proving:
     * `in_half_open` agrees with `inWin` on `Inst.ns` for valid nanoseconds (`< 10^9`);
     * `choose_source` matches the independent `chooseSrc` contract across all 64 boolean combinations;
     * `floor_remainder` has no fault for `width > 0` and equals Euclidean `secs.toInt % width.toInt`;
     * `floor_multiple_fits` iff `floor_multiple` returns `some` with the mathematical floor;
     * `add_u64_fits` iff `add_u64` returns `some (a + b)`, `hours_to_seconds_no_fault`, and `watermark_aligned` no-fault + alignment iff.
  3. Add a Lean mutant check to `verify.py`: re-extract the mutated scalar file in scratch and assert `bin/raven-lean prove` fails on the corresponding `in_half_open` theorem.

---

### Major

#### M1. `offset_at` does not reject overlapping or conflicting `OffsetSegment`s

* **Location**: `odin/usage_windows/calendar.odin:255-270`
* **Issue**: `offset_at` validates each segment in isolation (valid instants, `start < end`, `|offset_seconds| < 86400`), then returns the first segment matching `start <= now < end`. If the caller supplies overlapping segments (even with conflicting offsets covering `now`), `offset_at` silently picks the first instead of returning `.InvalidCalendar`.
* **Fix**: Validate that `OffsetSegment`s are ordered and non-overlapping (or at minimum reject any overlap/duplicate coverage with `.InvalidCalendar`), and add a directed test in `calendar_test.odin`.

#### M2. Extracted kernel procedures duplicated or bypassed in production

* **Location**: `odin/usage_windows/calendar.odin:307`, `odin/usage_windows/instant.odin:85-91`
* **Issue**:
  * `hours_to_seconds` is extracted and verified in the scalar kernel (`kernel/kernel.odin:110`) and tested in `aggregate_test.odin:344-345`, yet `calendar.odin:307` computes `i64(cycle.hours) * SECONDS_PER_HOUR` inline instead of calling `hours_to_seconds(cycle.hours)`.
  * `instant.odin:85-91` (`floor_mod_i64`) duplicates `floor_remainder` from the kernel (`kernel/kernel.odin:78-84`).
* **Fix**: Call `hours_to_seconds(cycle.hours)` in `calendar.odin:307` and delegate `floor_mod_i64` to `floor_remainder` (or remove the duplicate) so production executes the extracted procedures.

#### M3. Quint model and replay scope falls short of `design.md`

* **Location**: `odin/usage_windows/model/usage_windows.qnt`, `odin/usage_windows/replay/driver.odin.in`
* **Issues**:
  1. `model/usage_windows.qnt` does not import the extracted `kernel.qnt`; it rewrites `inWin`, `todayOf`, and `t - t % QUARTER` by hand.
  2. `bucket(t)` (`usage_windows.qnt:153-164`) guards `t >= 0`, so negative Unix timestamps (`-1 -> -900`, `-901 -> -1800`) and `InvalidBucket` underflow are never exercised in Quint simulation, directed runs, or ITF replay (`design.md` requirement 2 explicitly asks for negative floor and overflow directed sequences).
  3. Legacy fallback/allocation, retention interior days, and `aggregate_events` grouping are absent from the Quint model and replay driver (honestly disclosed in `implementation.md:155-158`, but listed in `design.md` Model correspondence).
  4. In `effect_ok` (`usage_windows.qnt:244-245`), `(fault == 11) implies (a.has_wm and a.lo < a.hi)` does not check the alignment/bounds condition (`wm < 0 or wm > DAY or wm % QUARTER != 0`) or its converse.
  5. `dir_names` (`driver.odin.in:51-57`) maps any `id != 1` to `"dir-2"` (`"dir-1" if id == 1 else "dir-2"`), which would mask a tampered directory ID such as `0` or `3`.
* **Fix**: Remove the `t >= 0` restriction on `bucket` (handling Euclidean floor and underflow fault), strengthen the `fault == 11` / `fault == 8` / `fault == 0` biconditionals in `effect_ok`, reject unknown dir IDs in `driver.odin.in`, and either extend the Quint model/directed runs to cover legacy fallback, retention, and aggregation or get coordinator sign-off on keeping those differential-only.

#### M4. Dashboard composition pieces from `design.md` I3/I5 are missing or unstated

* **Location**: `odin/usage_windows/filter.odin`, `odin/usage_windows/totals.odin`, `odin/usage_windows/implementation.md:90-98`
* **Issue**: `design.md` I3 specifies a machine-scoped dashboard filter (`DirectoryFilter` by machine, excluding missing machines when active) and I5 specifies dashboard cost-series projection and `CostRecord` day/period point selection (`dashboard/query.rs`). `implementation.md` discloses that cost-series projection was not ported, but does not mention the missing machine-scoped `DirectoryFilter` or `CostRecord` point selection.
* **Fix**: Confirm with the coordinator whether machine-scoped `DirectoryFilter`, `CostRecord` day/period filtering, and cost-series projection belong in `odin/usage_windows` or in a follow-up dashboard package; if in `odin/usage_windows`, implement and differentially test them.

#### M5. Performance matrix from `design.md` is unmeasured

* **Location**: `odin/usage_windows/design.md:92`, `odin/usage_windows/implementation.md:99-105`, `odin/usage_windows/tests.md:48`
* **Issue**: No benchmark has been run for 1k/10k/100k synthetic rows (sparse/dense keys, sorted/shuffled, 1 vs 100 overlapping queries, build flags, hardware, seed, median time, allocations, peak bytes).
* **Fix**: Add a repeatable synthetic benchmark harness (writing reports/binaries under `.raven`) and record measured numbers for the matrix in `design.md`.

---

### Minor / polish

1. **Public export of internal helpers** (`odin/usage_windows/*.odin`): Zero `@(private)` or `@(private = "file")` annotations exist in the package. Internal representation and scratch helpers (`Big`, `BIG_LIMBS`, `big_*`, `Item`, `Item_Ctx`, `Src_Kind`, `Agg_Ctx`, `Block_Acc`, `Block_Ctx`, `Total_Ctx`, `String_Ctx`, `*_abort`, `snapshot_row_ok`, `snapshot_opt_ok`, `validate_*`) are publicly visible to importing packages, contrary to `.agents/skills/odin-package-design/SKILL.md`. Mark internal declarations `@(private)` or `@(private = "file")`.
2. **Differential oracle daily token check** (`odin/usage_windows/oracle_test.odin:973-978`): `test_differential_aggregate_events` checks all four token columns individually on session rows (`lines 937-941`), but on daily rows it only checks `input_tokens` and `total_tokens`, omitting `output_tokens`, `cache_creation_tokens`, and `cache_read_tokens`. Also assert `d.scale <= 6` in `dec_micros` (`oracle_test.odin:115-124`) rather than silently skipping scaling if `scale > 6`.
3. **Calendar test matrix gaps** (`odin/usage_windows/calendar_test.odin`): `design.md` Acceptance Matrix calls for a quarter-hour offset zone (e.g., `+05:45`) and a midnight-fold table; `calendar_test.odin` tests half-hour (`+05:30`) and midnight-gap, but neither quarter-hour nor midnight-fold.
4. **Legacy completeness edge details** (`odin/usage_windows/rolling.odin:176-198,215-226`):
   * `daily_cost_is_zero` / `events_cost_is_zero` treat decimal overflow during zero-token classification as `false` (`PartialOrUnverifiable`). This matches Rust `aggregation_cache.rs:98-107` (`cached_cost == Some(Decimal::ZERO)`), though `design.md` I4 states "Arithmetic errors propagate"; keep this intentional Rust parity explicitly documented.
   * `[4]u128` accumulation uses unchecked `+=` (cannot physically overflow in 64-bit address space, though `design.md` I2 notes checked `u128`).
5. **`decimal_to_string` allocation check** (`odin/usage_windows/decimal.odin:314-343`): Ignores allocator errors on `make`/`append`; fine if strictly diagnostic/test-only, otherwise return `(string, Error)` and handle failure explicitly.
6. **`decimal_parse` trailing zero at 96-bit limit** (`odin/usage_windows/decimal.odin:111-119`): Inputs like `"79228162514264337593543950335.0"` fail `.InvalidDecimal` because `mag * 10` is checked before stripping trailing fractional zeros (matches `rust_decimal::Decimal::from_str`, worth documenting).

---

## Independent audit summary

### Functional parity against `fd49d63` and `design.md`

* **I1 (Time & calendar)**: `Instant` (`i64` secs + `u32` nanos `< 1e9`), lexicographic comparison, checked `instant_add_seconds`/`instant_sub_one_nano`, `start >= end` short-circuit before calendar lookup on exact scans and `selected_period_cost` (and *not* on `partition_cost`), `DayTable` structural checks (gaps, overlaps, zero length, duplicate/reversed labels, distinct `UnsupportedDate` for skipped labels), `days_between` safe stop at `DATE_MAX_YEAR`, and all five `ResetCycle` intervals (`Hourly` using instant offset + day-table agreement, `Daily`, `Weekly` Monday-to-Monday, `Monthly` including Dec rollover and leap Feb, `CustomHours(n)` preserving fractions) match Rust `rolling.rs` / `reset_window.rs` and `design.md`, except for M1 (`offset_at` overlap check) and M2 (`hours_to_seconds` unused).
* **I2 (Exact decimal & checked arithmetic)**: Canonical 96-bit magnitude, scale `0..28`, zero floats, 640-bit `Big` scratch (verified worst-case intermediate in `decimal_mul_div` is `< 2^413` when `scale >= 0` and `< 2^349` when `scale < 0`, safely inside 640 bits), exact rational reduction with explicit `InexactCost` / `CostOverflow` / `DivisionByZero`, checked `u64` token sums ignoring caller `total_tokens` — all sound and verified.
* **I3 (Filtering & views)**: Flat `DirSet` matches Rust (`empty` accepts all including absent; absent != present `""`; duplicate selectors collapsed via sort+dedup). `exact_event_cost`, `exact_session_cost`, `directory_totals` (with distinct absent key), and `session_totals` match. Machine-scoped `DirectoryFilter` is not implemented (M4).
* **I4 (Source selection & legacy conservation)**: `selected_period_cost` precedence matches `rolling.rs` verbatim: nonlocal sessions once, nonlocal daily ignored; local rows pruned to touched whole-day span and stably grouped by `(day, agent, model)`; `CustomHours` strict interior `< retention_floor` shortcut (daily unfiltered, sessions filtered); today with watermark (`[start, min(end,w))` sessions + `[max(start,w), end)` raw), today without watermark (raw if non-empty else sessions pre-seed); legacy historical override even with watermark (never on today); other historical (raw if no watermark and raw exists, else sessions). `partition_cost` validates raw token totals first, classifies completeness, allocates `C*w/R` for nonfinal rows (0 if `R==0`) and `C - allocated` for final row in caller order, checks every share before filtering. `selected_period_cost_snapshot` delegates to `selected_period_cost`.
* **I5 (Buckets & blocks)**: `aggregate_events` produces lexicographically sorted independent daily and 15-minute UTC session projections, replaying in input order so first failing event decides the error; negative Unix timestamps floor toward `-inf` with checked i64 guard (`I64_MIN + 7` -> `InvalidBucket`, `I64_MIN + 8` -> fits). `build_blocks` stably sorts by timestamp, opens new blocks at UTC hour floor on empty / `>= 5h` from block start / `>= 5h` from last event, checks overflow/underflow, sorts unique models, and filters whole-block overlap `last >= range_start && start < range_end`.

### Differential oracle independence audit (`odin/usage_windows/oracle_test.odin`)

Audited all 997 lines of `odin/usage_windows/oracle_test.odin`:
* The oracle side (`oracle_gcd`, `rat_*`, `ons`, `oracle_str_lt`, `oracle_date_*`, `oracle_dir_ok`, `oracle_day_of`, `oracle_in`, `oracle_selected`, and the linear grouping loops in `test_differential_aggregate_events`) does **not** call any production predicate, calendar binary search, grouping, sorting, source selector, or decimal arithmetic helper (`instant_in_window`, `dir_matches`, `decimal_add`, `decimal_mul_div`, `day_index_for_instant`, `choose_source`, `floor_multiple`, `sort_indices`, `legacy_partition_decision`).
* Production helpers appear only on the production/input side (`micros_dec` to construct input `Decimal`s, `decimal_add` on the production side of split additivity at line 804, and `build_days` for shared table fixtures whose underlying Gregorian ordinal bijection is independently verified exhaustively over `-9999..=9999` by `tests/usage_boundaries/calendar_test.odin`).
* Independence is genuine, with only the minor daily-token assertion omission noted in Minor #2.

### Ownership & memory safety

* Production package (`odin/usage_windows/*.odin`): `alloc_test.odin` fails every allocation in turn across `selected_period_cost`, `exact_event_cost`, `directory_totals`, `session_totals`, `aggregate_events`, `build_blocks`, `snapshot_clone`, and `dirset_build`, verifies inputs unchanged, verifies owned results survive release of inputs and scratch arena, and runs 100 repeated queries under Odin's tracking allocator with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (0 leaks, 0 bad frees).
* Replay driver (`odin/usage_windows/replay/driver.odin.in:188`): **Fails ownership safety** due to the `free_all(context.temp_allocator)` use-after-free (B2).

---

## Verification evidence

All commands ran in the foreground from the repository root with complete logs under `.raven/usage_windows/`.

Toolchain versions (`.raven/usage_windows/review_logs/00-versions.log`, exit `0`):
* `odin`: `dev-2026-12-nightly:709b1cf`
* `quint`: `0.35.0`
* `lean`: `4.36.0` (`arm64-apple-darwin24.6.0`)
* `python`: `3.13.18`
* `bin/raven` & `.raven/raven`: `raven-cli 1`

| Check | Command | Exit | Result | Complete log path |
| --- | --- | --- | --- | --- |
| Native tests (`verify.py` stage 1) | `odin test odin/usage_windows -custom-attribute:raven_checked,raven_wrap -out:.raven/usage_windows/usage_windows_test` | `0` | Pass (58/58) | `.raven/usage_windows/logs/01-native-tests.log` |
| Native tests (`-vet` + bad-memory fail) | `mise exec -- odin test odin/usage_windows -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/usage_windows/review-usage-windows-vet` | `0` | Pass (58/58, 0 leaks) | `.raven/usage_windows/review_logs/05-odin-test-vet.log` |
| Boundary tests (`test:usage-boundaries`) | `mise exec -- odin test tests/usage_boundaries -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/usage_windows/review-usage-boundaries` | `0` | Pass (2/2) | `.raven/usage_windows/review_logs/04-test-usage-boundaries.log` |
| Package dependency audit (`deps.py`) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/usage_windows --attribute raven_checked --attribute raven_wrap` | `0` | Pass (`odin/usage_windows`, `odin/usage_windows/kernel` only) | `.raven/usage_windows/review_logs/06-deps.log` |
| Repo scalar check (`verify:usage-scalar`) | `.raven/raven ir check odin/usage_windows/scalar.odin` (+ extract/prove pipeline from `mise.toml:132-151`) | `1` | **FAIL** (`E_IMPORT`, 15 errors — B1) | `.raven/usage_windows/review_logs/03-verify-usage-scalar.log` |
| `raven-ir` on `kernel/` (`verify.py` stage 2) | `bin/raven-ir check\|obligations\|extract-quint\|check-quint\|extract-lean\|check-lean odin/usage_windows/kernel` + `bin/raven-lean olean` | `0` | Pass (5 obligations reported; no correspondence proof) | `.raven/usage_windows/logs/02-ir-check.log` .. `.raven/usage_windows/logs/08-ir-lean-olean.log` |
| Lean prove (`verify.py` stage 3) | `bin/raven-lean prove odin/usage_windows/proofs/UsageWindowsProofs.lean` | `1` | **FAIL** (2 unused-variable errors — B3) | `.raven/usage_windows/logs/09-lean-prove.log` |
| Quint check, directed, random & witnesses (`verify.py` stage 4) | `bin/raven-quint check`, `quint test --match .*Run`, `quint run --backend rust --invariant safe --max-steps 8 --max-samples 400 --n-traces 40 --seed 20261215`, 8 `w_*` witnesses (`--max-samples 3000`) | `0` (`1` expected on witnesses) | Pass (7/7 directed runs, 400/400 samples safe, 8/8 witnesses violated as expected; bounded Apalache not run) | `.raven/usage_windows/logs/10-quint-typecheck.log` .. `.raven/usage_windows/logs/20-quint-witness-w_filtered.log` |
| Replay codegen & clean ITF replay (`verify.py` stage 5a) | `bin/raven-quint codegen`, `check-codegen`, `odin build`, `.raven/usage_windows/clean_root/runner .raven/usage_windows/traces/safe_*.itf.json` | `0` | Pass (40/40 traces, `leaks=0 bad_frees=0`) | `.raven/usage_windows/logs/21-codegen.log` .. `.raven/usage_windows/logs/24-replay-clean.log` |
| Full `verify.py` (aborted in stage 5b) | `mise exec -- python odin/usage_windows/tools/verify.py` | `1` | **FAIL** (`UnicodeDecodeError` on `tamper-result` due to UAF — B2) | `.raven/usage_windows/review_logs/01-verify.log` |
| `verify.py` mutants stage | `mise exec -- python odin/usage_windows/tools/verify.py --skip native ir lean quint replay` | `1` | **FAIL** (`UnicodeDecodeError` on `mutant-replay` due to UAF — B2) | `.raven/usage_windows/review_logs/07-verify-mutants.log` |
| Direct tamper & shrink probe (raw bytes) | Direct invocation of `.raven/usage_windows/clean_root/runner` on all 5 tampered traces + `bin/raven-quint shrink` | `1` on all 5 tampers, `0` on `shrink` | Confirms runner detects all 5 tampers & shrinks, but emits UAF garbage on `action:` (`tamper-result`, `tamper-fault`, `tamper-boundary`) | `.raven/usage_windows/review_logs/02-tamper-result-raw.bin`, `.raven/usage_windows/review_logs/10-tamper-and-shrink.log` |
| Direct mutant probe (raw bytes) | `.raven/usage_windows/mutant_root/runner` on 40 clean traces + `odin test .raven/usage_windows/mutant_root/odin/usage_windows` | `1` / `1` | Confirms mutant is caught by replay (`safe_13.itf.json` step 8, with UAF garbage on `action:`) and 8 native tests; no Lean mutant check | `.raven/usage_windows/review_logs/08-mutant-runner-raw.bin`, `.raven/usage_windows/review_logs/09-mutant-native.log` |

## Trust boundary & scope note

Even once B1–B3 are fixed:
* The Odin compiler and runtime, `raven-ir` translators, Lean kernel, Quint 0.35 Rust simulator, ITF decoder (`quint-odin`), and generated replay adapters are trusted.
* Bounded Quint simulation (`--max-steps 8 --max-samples 400 --seed 20261215`) covers only the finite single-day domain in `model/usage_windows.qnt` and cannot prove unbounded correctness; Apalache (`quint verify`) was not run.
* Only the scalar kernel procedures are extracted to Lean/Quint; decimal arithmetic, calendars, grouping, sorting, blocks, totals, and allocation remain verified by native directed and fixed-seed differential tests only.
* Time zone history (ambiguous/nonexistent midnight resolution) remains a caller-side adapter obligation beyond structural `DayTable` validation.
