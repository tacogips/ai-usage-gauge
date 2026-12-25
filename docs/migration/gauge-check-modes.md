# Optimized builds only in the release check (`gauge-check-modes`)

**Outcome.** A check compiles and runs unoptimized. `ODIN_CHECK_RELEASE=1` runs exactly what runs at base
740fc35. Unset or empty is the default, `1` is release, any other value is an error (exit 2 in shell, `ValueError` in Python).
Only checks, tests, tasks and their docs change. No Odin file changes.

**Journey.** A developer runs `mise run test` and pays for one build per test. Before a release they run
`mise run test:release`. A new check with its own `-o:speed` fails `mise run verify:check-modes`, which names the file and line.

## Current gap and result per task

| Task (`T` = part of `mise run test`) | Optimized today at | Default | Release |
| --- | --- | --- | --- |
| verify:codex-quota T, verify:onboarding T, verify:finder, verify:menu-usage T, verify:settings-persistence T | `for mode in none speed` in mise.toml (173, 206, 225, 472, 561 are the first commands in the loops) | none | none, speed |
| verify:finder, fixture apps | tests/finder_bundle.py:24 | none | none, speed |
| verify:login T | tests/login/verify.py:107, 114 | none | none, speed |
| verify:usage-sources T, -usage-snapshot T, -gauge-app T, -dashboard-surface T | scripts/migration/verify.py:25 | none | none, speed |
| verify:dashboard-surface T, live window | scripts/migration/surface_live.py:100; odin/dashboard_surface/check.py:262 | none | none, speed |
| verify:usage-sources T | odin/usage_sources/check.py:372, 519 (mutant), 550 (restored) | none | none, speed |
| verify:usage-snapshot T | odin/usage_snapshot/check.py:654, 958, 961 (mutants) | none | none, speed |
| the same, benchmark step | odin/usage_snapshot/check.py:834 | not run | speed |
| verify:gauge-app T | odin/gauge_app/check.py:477; query_check.py:296-315 (second binary) | none; checked binary only | none, speed; both binaries |
| verify:resident-app T | odin/resident_app/check.py:58, 1069 | debug | debug, speed |
| verify:tray-model T | odin/tray_model/check.py:1192, 1203, 1305, 1386-1395 | debug | debug, speed |
| verify:tray-host T | odin/tray_host/check.py:32, 306, 554 | debug, all traces | debug, speed (as today) |
| verify:dashboard-paint T | odin/dashboard_paint/check.py:47, 540, 545, 612 | debug | debug, speed; smoke at speed |
| verify:dashboard-panels T | odin/dashboard_scene/check.py:235, 250, 329, 333 | debug | debug, speed; example at speed |
| no task: odin/usage_windows/check.py | tools/verify.py:374 (benchmark step) | benchmark not run | speed |
| build:gauge-bundle, verify:gauge-bundle | scripts/gauge_native_stage.py:105 | speed (product) | speed |
| scripts/build_homebrew_cask_release.sh | 96, 101 | speed (packaging) | speed |

All other tasks have no mode flag and stay as they are. `verify:gauge-bundle` stays optimized because it builds and publishes the
app the user starts; an unoptimized build would replace that app.

**Positions that expect two results.** These fail or skip silently if only the loop changes:
tray_model/check.py:1386-1395 (stage names and count keys) and check_test.py:287 (reads those names from the source text);
usage_windows/check.py `REQUIRED_STAGES` (`build-bench`, `bench`); dashboard_paint/check.py:612 `replay_ok["speed"]`;
resident_app/check.py:1069 (`consumers.get` skips a missing binary); tray_host/check.py:304-318 (only the speed binary replays the
random and witness traces, and tamper controls use it); migration/test_verdict.py (9 and 7 calls, and it copies verify.py without
the helper, with a cleaned environment); test_resident_mirror.py:24, 31, 44, 67; test_parallel_quint.py:231.
tray_model's recheck (1141, 1146) reads the debug counts, which always exist.

## Invariants

1. `scripts/check_modes.py` is a byte copy of Gekko's (sha256 `4a1e2e5cc803455572ad16d6dacd26b9dfee2e4db65d5b673a805679c8233ea2`) and the only reader of the variable.
2. The release command list of every script equals the base list, stage names included.
3. The default list is the release list minus optimized builds and what runs them. Two exceptions run unoptimized instead of
   disappearing: tray_host's full replay with its mutant replays, and the paint smoke and scene example builds.
4. Replays, seeds, sanitizers, mutation controls, assertions and count floors stay in the default run.
5. Required stages come from the planned modes. A run with no stage is an error.

**API used.** `check_modes.select(first, speed)`, `modes()`, `release()`, `binary_mode()`; in shell
`modes=$(python3 -B scripts/check_modes.py modes) || exit 2`. **Ownership:** none; no memory, threads or handles are involved.
**Lean/Quint:** none; there is no state or arithmetic to prove. **Gekko gaps:** none. No Emaki/Bukko duplication seen; the helper is shared by copy on purpose.

## `verify:check-modes`

```toml
[tasks."verify:check-modes"]
description = "Reject optimized builds in checks outside the release setting"
run = ["python3 -B tests/check_modes/check.py", "python3 -B tests/check_modes/test_check.py"]

[tasks."test:release"]
description = "Run the whole suite with optimized builds added"
env = { ODIN_CHECK_RELEASE = "1" }
run = "mise run test"
```

`check.py` (target: under 150 lines) reads mise.toml and the tracked or new `.py` and `.sh` files outside `vendor/`, `.agents/`,
`tests/check_modes/` and the helper. It compiles nothing, prints `RULE file:line text` per finding and exits 1 on any.

- **C1** Optimized literal: the word `speed`, or `-o:speed|size|aggressive`, in a non-comment line of a task's `run` or a shell file;
  in Python a string constant that equals `speed`, ends in `-speed` or contains such a flag. Docstrings and the arguments of
  `check_modes.select(...)` do not count. `ALLOWED` maps a file to its exact count and reason: build_homebrew_cask_release.sh 2,
  gauge_native_stage.py 1, tray_model/check_test.py (test data, count after the edit). A different count fails.
- **C2** Shell: each helper call has the form above and precedes a `for mode in $modes` loop. All five tasks in table row 1 have both.
- **C3** Each of the 16 converted Python files (list `USERS`) imports the helper and calls it. This catches a check that lost its release run.
- **C4** The string `ODIN_CHECK_RELEASE` occurs only in the helper, `tests/check_modes/` and the `env` of `test:release`.
- **C5** `test:release` has exactly the `env` and `run` above; `test` depends on `verify:check-modes`.
- **C6** The helper has the sha256 above. **C7** Fewer than 43 tasks or 80 scanned files is an error.

Limit: a flag assembled from pieces (`"spe" + "ed"`) passes. Review must catch that.

## Acceptance

Expected values come from the rule and from base 740fc35, not from the new code.

1. Helper: unset, empty and `1` give `none`, `none`, `none speed`; `0`, `2`, `true` and `" 1"` exit 2 with nothing on stdout.
2. test_verdict.py expects, for default and release: 8 and 9 calls on success, 1 and 1 when the first proof fails, 6 and 7 when
   check.py fails; an invalid value exits nonzero after 0 calls.
3. `baseline_stages(("debug",))` has no name ending in `-speed`; adding `speed` adds exactly `test-speed`,
   `lean-oracle-test-speed` and `consumer-{build,run,otool}-speed`.
4. Controls in `test_check.py`, each on a temporary copy that is clean first and then fails with the named rule:
   `for mode in none speed` restored in one task (C1); `("none", "speed")` restored in usage_sources/check.py (C1); an index
   `replay_ok["speed"]` (C1); a task without `|| exit 2` (C2); the helper call replaced by `("none",)` (C3); a private
   `os.environ` test (C4); `verify:check-modes` removed from `test` (C5); one changed byte in the helper (C6).
5. Real runs in the default setting: `verify:tray-model`, `verify:usage-sources`, `verify:ui-boundary`, `verify:check-modes`.
6. One optimized build: a `$modes` loop over `odin test odin/dashboard_surface` with the variable set runs none and speed.

Measured for this design: the debug tray_host replay of all 117 traces passes in 34 s under load, so its 900 s limit is ample.
A `mise` probe showed that `env` on `test:release` reaches nested `mise run` calls and `depends`.

## Implementation steps

Edit line by line. In Python add `sys.path.append(str(Path(__file__).resolve().parents[N] / "scripts"))` and `import check_modes`
(tray_host has `ROOT` as a string; use `os.path.join`). `N` is 2 for `odin/*/`, `tests/login/` and `scripts/migration/`, 3 for `odin/usage_windows/tools/`, 1 for `tests/`.

1. `cp` the helper; confirm the sha256.
2. mise.toml: in the five tasks put the assignment before the loop and change `none speed` to `$modes`. Add the two tasks. Add
   `"verify:check-modes"` to `[tasks.test] depends`. In the descriptions of verify:login, -onboarding, -finder and
   -settings-persistence, say that the speed builds belong to the release check.
3. `for mode in ("none", "speed")` becomes `for mode in check_modes.modes()`: migration/verify.py, surface_live.py, login/verify.py (2),
   dashboard_surface, usage_sources (3), usage_snapshot:654. Both `("none", "speed")` arguments of `run_mutant` become
   `check_modes.modes()`; `("none",)` stays. finder_bundle: `MODES = check_modes.select(("checked", "none"), ("speed", "speed"))`.
   gauge_app/check.py:477: `check_modes.select(("none", "test-debug"), ("speed", "test-speed"))`.
4. usage_snapshot:834 and usage_windows/tools/verify.py:374: run the benchmark under `if check_modes.release():` with
   `f"-o:{check_modes.binary_mode()}"`, otherwise print `benchmark: release check only`. usage_windows/check.py: add `build-bench`
   and `bench` to `REQUIRED_STAGES` only in release. tools/verify.py returns 2 when `h.results` is empty.
5. query_check.py `gate`: build and run `gauge-{m}` for `m in check_modes.modes()[1:]`, keeping the case label `optimized`. The barrier build stays.
6. resident_app: `MODES = check_modes.select(("debug", "-debug"), ("speed", "-o:speed"))`. At 1069 loop over `MODES` and call
   `run.problem` when the binary is missing.
7. dashboard_scene: the same `MODES`, used at 235 and 329. The second oracle build and compare loop over `MODES[1:]` with the suffix
   `-{mode}`. The example uses `MODES[-1][1]`.
8. dashboard_paint and tray_host: `MODES = dict(check_modes.select(("debug", ["-debug", "-o:none"]), ("speed", ["-o:speed"])))` and
   `LAST = list(MODES)[-1]`. Paint: both smoke builds use `LAST`; the replay loops over `MODES`, runs `replay-{mode}` and never indexes `"speed"`.
   tray_host `replay`: build `replay` as today; for `list(MODES)[1:]` build `replay-build-{mode}` and first run
   `replay-clean-debug-directed`; then `replay-clean` runs all files with the last binary, which is returned. The mutant replay at 554
   uses `*MODES[LAST]`.
9. tray_model: `MODES` as in step 6 at 1192, 1203 and 1305. Move the list at 1386-1393 into `baseline_stages(modes)` and build the
   count keys at 1395 from the same modes. check_test.py:280-289 calls it as in acceptance 3; keep its other assertions.
10. test_verdict.py: copy the helper to `scripts/check_modes.py` in the temporary tree, pass the setting through
    `check_modes.VARIABLE`, and check acceptance 2. test_resident_mirror.py: `for mode, _ in gate["MODES"]` (4). test_parallel_quint.py:231:
    take name and flag from `SCENE.MODES[-1]`.
11. Write `tests/check_modes/check.py` and `test_check.py`.
12. AGENTS.md, two lines: "Checks compile unoptimized. Only the release check, `mise run test:release` (`ODIN_CHECK_RELEASE=1`), adds `-o:speed`."
    and "Take the modes from `scripts/check_modes.py`, never from a list in a script; `mise run verify:check-modes` enforces this."
    Fix the same claim in scripts/migration/README.md and in the docstrings of the edited checkers.
13. Search again for `speed`, `MODES`, `len(` over modes, and fixed stage or call counts. Then run acceptance 1-6 with at most two jobs.
    For every other script, record its `odin` commands with stubbed tools in `$TMPDIR`, in both settings and from the base version; release must equal base.
    Quote file and line for loops that a stubbed run cannot reach.

## Open

- **Gate conflict.** The gate rejects a slice with "no production Odin change", but this slice must not change product code.
  Do not invent an Odin edit; the coordinator has to waive that rule.
- Commands without a mode flag (23 in mise.toml, more in scripts) use Odin's default, `-o:minimal`. They are the same in both settings and stay.
- The paint smoke has only run at speed, and it needs a window. Its first unoptimized run, and the other window checks, are left to the coordinator.
- `verify:finder` and `verify:gauge-bundle` are not part of `test`, so `test:release` does not reach them. Run
  `ODIN_CHECK_RELEASE=1 mise run verify:finder` before a release.
- CI (`.github/workflows/verify.yml`) runs `mise run test`, so it no longer builds at speed. Whether CI also runs `test:release` is the user's decision.

## Implementation status (2026-12-25)

Implemented. `verify:check-modes` passes with its controls, and stubbed command recording shows release equal to 740fc35.
Not run: the whole suite, `test:release`, any native window check, and a real `verify:tray-model`, `verify:usage-sources` or
`verify:ui-boundary` (left to the gate).
