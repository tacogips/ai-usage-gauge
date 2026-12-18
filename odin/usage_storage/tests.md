# Usage storage test report (test stage)

Independent test-stage review of the production
[storage.odin](storage.odin), [prefs.odin](prefs.odin),
[decide.odin](decide.odin) implementation and its scanner/snapshot/app
wiring ([indexed.odin](../usage_sources/indexed.odin),
[fingerprint.odin](../usage_snapshot/fingerprint.odin),
[storage_map.odin](../gauge_app/storage_map.odin), app `startup`).
Scope: storage stage only; gates (`mise.toml`,
`scripts/migration/verify.py`, gauge `check.py`) untouched. No git
writes, no new dependencies, no network or user data. Historical
instructions in the reference tree were treated as evidence only.

## Verdict

**Unverified — retry blocked before any gate ran.** On the latest retry,
`mise exec -- python -B odin/usage_storage/check.py` exited **1** at
`logs.mkdir(parents=True)`: the `.raven` symlink resolves to
`~/.builds/raven/gauge-a8a23f8f16577606`, outside the
session's writable roots. The attempted run directory was
`.raven/gauge-usage-storage-check.2a6c112ca47208e5`; it could not be
created, so there is no complete log for this attempt. A direct write
probe also exited 1 with `Operation not permitted`. The prior
`.raven/gauge-usage_storage-check.log` exists and ends in exit 1 on a
syntax error from an earlier version; it is not evidence for this retry.
`mise run test` was not run because its required artifact directory is
unwritable.

The current driver also has contract gaps visible without execution:
it proves Lean and compares Odin decisions with a Python oracle, but
does not run Lean/Odin differential cases; its benchmark times worker
refreshes and reports a cumulative child RSS high-water mark, but does
not measure filtered query latency or per-process memory. These need
implementation and verification before S7 and S8 can pass.

Earlier test-stage status: **Unverified — no gate was executed.** That session
had no shell tool, so neither `check.py` nor `mise run test` could be
run. The required commands remain:

```sh
mise exec -- python -B odin/usage_storage/check.py
mise run test
```

Expected logs land under `.raven/gauge-usage-storage-check.*/`
(manifest in each run dir) and `.raven/gauge-usage_storage-check.log`
(the stock `verify.py usage_storage` gate written by Riela).

## Defects found by inspection and fixed (this stage)

1. **`check.py` built a nonexistent app path.** The executable-exit
   gate built `odin/usage_storage/app` (`PKG / "app"`), which does
   not exist; both `-o:none` and `-o:speed` app builds would fail
   before any exit-code gate ran. The stock gate
   (`scripts/migration/verify.py` `usage_storage` branch) builds
   `odin/gauge_app/app`, and that is the path now used.
2. **Duplicate-lock gate used the wrong lock type.** The harness held
   the state lock with Python `fcntl.flock` (BSD `flock(2)`), while
   production locks with POSIX `F_SETLK` (in `open_locked` in
   [storage.odin](storage.odin), copied from the proven
   gauge_app pattern). BSD and POSIX locks do not contend on
   Linux/macOS, so the app would have acquired its lock, not exited
   3, and the gate (which has no timeout) could hang in GUI startup.
   The harness now uses `fcntl.lockf` (POSIX `F_SETLK`) for both the
   held lock and the reacquire probe.
3. **This `tests.md` was missing.** The stage contract requires it;
   it now exists (this file), recording the unverified status above
   instead of a fabricated pass.
4. **Implementation-stage inspection fixes (latest session, still no
   shell):** `prefs.odin` compared the `u8` source tag against the
   `.Antigravity` enum literal (now `SRC_TAG_ANTIGRAVITY`);
   `config.odin` declared `specs` twice in `parse_options` (duplicate
   removed); `storage_test.odin` unpacked `os.get_current_directory`
   as a single value (now two); POSIX `pread`/`pwrite` offsets are
   cast to `posix.off_t` and the crash harness signals via
   `posix.Signal(9)` so distinct-type signatures compile either way;
   the S7 corpus used the unpriced model `gemini-xhigh` (now
   `gemini-4-neon`, so the quality gate can reach Ready); the rate
   fingerprint now probes both sides of the 1798761600 cutover; and
   indexed Codex context restore now clones model/directory/effort
   even when no Session row was seen (previously dropped, which
   could turn a tail Usage row into a spurious missing-context
   count on a warm hit).

## Verified by inspection (not execution)

- `decide_prefs_save` / `decide_index_install` in
  [decide.odin](decide.odin) match the independent Python oracle in
  [check.py](check.py) case-by-case (frozen first; conflict before
  exhaustion; zero ticket/epoch refusal; base-revision equality):
  save cases s0–s7 and install cases i0–i6 agree.
- Mutation anchors in `check.py` are unique and exact: the
  stale-epoch and newer-overwrite anchors match `decide.odin`
  verbatim; the clear-prefs anchor matches the guarded block in
  `clear_index` ([storage.odin](storage.odin)) including tabs.
- Quint TLC staging needles are unique: the production bound
  `pure val MAXV = 18446744073709551615` occurs once in
  [model.qnt](model.qnt), as does `st.prefs_serial >= 0` in `safe`;
  [bounded.qnt](bounded.qnt) imports `./model` and is staged next to
  a same-directory `model.qnt` copy by `verify_tlc`.
- `RAVEN_RUNNER=odin/usage_storage/replay` (a directory) for
  `raven quint test model safe 1000 60 12345` matches the stock
  gate's convention in `scripts/migration/verify.py`.
- Test floors in `check.py` are attainable on inspection:
  `odin/usage_storage` carries exactly 9 `@(test)` procedures
  (floor 8).
- The `fcntl`/`flock` struct usage, `mode_t` bit-set literals, and
  `u32(st.st_uid)` casts in [storage.odin](storage.odin) copy the
  already-compiling gauge_app `acquire_lock` pattern verbatim.

## First-run risks remaining (run the commands, then fix)

- POSIX signatures with no other repo precedent: `posix.pread` /
  `posix.pwrite` (returning `(int, Errno)`), `posix.fsync`
  returning `.OK`, `posix.getpid`, and `posix.kill(..., .KILL)` in
  [crash_harness/main.odin](crash_harness/main.odin). Any mismatch
  surfaces as a compile error in the first `check.py` test stage.
- Quint/TLC staging details: expected output strings
  (`[ok] No violation found`, `error: found a counterexample`),
  directed-trace file counts, and the tampered-trace witness line
  are asserted exactly in `check.py` and have never been observed.
- Benchmark/cache gates (S7 warm zero-decoder assertion, SIGKILL
  barrier returncode −9) depend on the same unverified first run.

## Fixture and source reconciliation

Contract mapping S1–S8 is recorded in
[implementation.md](implementation.md) (fixture table) and traced to
`docs/migration/sources.tsv` / `cases.tsv` storage rows and the
reference tree in [design.md](design.md)'s replacement ledger
(typed `preferences.bin` replacing SQLite dashboard-state and HTTP
mutation routes; replaceable `sessions.bin` generations replacing
SQLite caches/WAL; resident CLI flags replacing the Rust control
protocol). The 8 inventory-only `frontend/tests/*.test.ts` paths
remain absent from the reference tree and are covered behaviorally
by S1/S2 fixtures per that ledger; Limits, Remote, Query/views and
Ship gates remain out of scope for this stage.

## Remaining gaps

- Executing `check.py` and `mise run test` in a shell-capable
  environment and fixing any first-run failures above; quoting the
  real exit status and complete log path here once they exist.
- Later migration gates intentionally out of scope: Limits, Remote,
  Query/views, Ship.
- Captured scanner candidates are charged against the index limits
  rather than the scanner bank (see `implementation.md`).
