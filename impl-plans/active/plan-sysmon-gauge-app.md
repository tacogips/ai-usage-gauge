# Implementation Plan: `plan-sysmon-gauge-app`

- **planId**: `plan-sysmon-gauge-app`
- **planPath**: `impl-plans/active/plan-sysmon-gauge-app.md`
- **wave / dependsOn**: session-3 wave 3, `["plan-sysmon-dashboard-panel", "plan-sysmon-tray-host", "plan-menubar-remaining-rate"]`. Core, darwin-sampler and resident-contract (HEAD `2406274`) and panel-order (commit `350bb50`) are committed accepted dependencies. Wave-3 sibling: `plan-sysmon-resident-app`. The end-of-file session-3 amendment overrides outputs and gates.
- **designReference**: `design-docs/specs/design-system-monitor.md` §2, §5, §6, §7 ("Routing"), §10 ("gauge_app/app" plus the command list), §12, D1, D4, D9, D10; user-QA Q1
- **writePaths**:
  - `odin/gauge_app/app/system.odin`
  - `odin/gauge_app/app/system_test.odin`
  - `odin/gauge_app/app/main.odin`
  - `odin/gauge_app/app/app_loop.odin`
  - `odin/gauge_app/app/usage.odin`
  - `odin/gauge_app/design.md`
  - `odin/gauge_app/tests.md`
  - `mise.toml`
  - `odin/gauge_app/app/dir_cache_parallel.odin`
  - `odin/gauge_app/app/limits.odin`
  - `odin/gauge_app/app/limits_fetch.odin`
  - `odin/gauge_app/app/limits_proc.odin`
  - `odin/gauge_app/app/remote_ssh.odin`
  - `odin/gauge_app/worker.odin`
  - `odin/resident_app/system_test.odin`
  - `odin/dashboard_scene/check.py`
  - `odin/dashboard_paint/check.py`
  - `odin/tray_model/check.py`
  - `odin/tray_host/consumer/main.odin`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` (log root `L`; the only artifact root; it also holds the progress record `L/progress.md`. Session 5 removed `impl-plans/progress/plan-sysmon-gauge-app.md`; see the session-5 amendment)
- **External generated root (not a repository path, so not in `writePaths`)**: `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app`. `.raven` is a symlink that resolves outside the working directory (plan-contract-validate round 1). README rule 3 and AGENTS.md authorize writing binaries and closure exports inside your own `G`.
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app"]`
- **sharedPathNotes**:
  - `mise.toml`: Reconcile step 0b also edits it, serially, in the first post-wave Reconcile stage (possibly before or after this plan). This plan reads it fresh, keeps any step-0b define and `-o:` addition that is present without adding or removing any, adds the `verify:sys-metrics` task and adds it to `[tasks.test].run`. Leave the `verify:dashboard-panels` edit from `plan-sysmon-panel-order` untouched.
  - `odin/gauge_app/app/dir_cache_parallel.odin`, `odin/gauge_app/app/limits.odin`, `odin/gauge_app/app/limits_fetch.odin`, `odin/gauge_app/app/limits_proc.odin`, `odin/gauge_app/app/remote_ssh.odin` and `odin/gauge_app/worker.odin`: added by the round-1 checkpoint amendment (2026-12-27) for INT-S7-02, safety findings only. See Amendment A3.
  - `odin/resident_app/system_test.odin`, `odin/dashboard_scene/check.py`, `odin/dashboard_paint/check.py` and `odin/tray_model/check.py`: added by the round-2 checkpoint amendment (2026-12-27) under A-S7-2, for test infrastructure only. See Amendment B1–B3.
  - `odin/tray_host/consumer/main.odin`: owned conditionally by the round-2 amendment. See Amendment B4.
- **Conditional (A-S7-1, user-QA Q7)**: you may edit `odin/tray_host/consumer/main.odin` only if Q7 records Answer (a). Otherwise `git diff --quiet HEAD -- odin/tray_host` must exit 0.
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

The host owns the sampler, the demand-gated cadence, the `system-monitor-v1` preference and Settings routing. Every ordinary turn:
1. Compute demand.
2. Run the cadence: rising edge → `sm.cpu_reset`; sample only when `now ≥ next_due_ns`; the deadline survives demand changes.
3. Pass a borrowed frame and the mask to `resident_app`.
4. Bound the idle sleep so the 1 s cadence holds.

The cadence rules are the ones checked by the reviewed Quint model: `deadlineHonoured`, `noLiveEviction`, `quickToggleTest` and `resumeElapsedTest` passed in comm-000008.

## 2. Non-goals and forbidden edits

- Do not edit `odin/sys_metrics/**`, `odin/resident_app/**` or `odin/dashboard_scene/**`.
- Do not edit `gauge_app/app/order.odin` (panel-order plan, already done).
- No worker thread and no lock. Sampling runs on the main thread inside `app_next` (D1).
- Do not change `settings-v1`, `menu-usage-v1`, `Prefs.lean` or `prefs.qnt` (D4).
- `main.odin` is 820 lines: add only the `Ctx` field and the init/destroy calls. `app_loop.odin` is 509 lines: add call sites only. All logic goes in `system.odin`.

## 3. Contract (exact)

In `system.odin` (`#+build darwin`, `package main`):
```
SYSTEM_FILE :: "system-monitor-v1"
SYSTEM_DEFAULT_MASK :: u8(0b001001)
System_State :: struct {
	sampler: smd.Sampler, sampler_ok: bool,
	delta: sm.Delta_State, history: sm.History, frame: sm.Frame,
	mask: u8, next_due_ns: i64, demand_prev: bool, seq: u64,
}
Sample_Proc :: #type proc(user: rawptr, raw: ^sm.Raw) -> bool
system_turn :: proc(st: ^System_State, demand: bool, now_ns: i64, sample: Sample_Proc, user: rawptr) -> (sampled: bool)
system_demand :: proc(mask: u8, v: ra.View) -> bool        // (mask & 0x3F) != 0 || v.system_panel_wanted
system_idle_bound :: proc(st: ^System_State, demand: bool, now_ns: i64, ms: u32) -> u32
read_system_mask :: proc(dir: p.FD) -> u8                    // never writes
save_system_mask :: proc(dir: p.FD, mask: u8) -> bool
apply_system :: proc(c: ^Ctx, id: u8)                        // flip ra.system_bit(id), save, keep live value on failure
```

`system_turn` runs in this order (design §5):
1. If `demand && !st.demand_prev`, call `sm.cpu_reset(&st.delta)`. `next_due_ns` is unchanged.
2. If `demand && now_ns >= st.next_due_ns`:
   - `raw: sm.Raw`; call `sample(user, &raw)`; then **stamp `raw.now_ns = now_ns`**, so deadline and history share one clock.
   - `cpu := sm.cpu_step(&st.delta, &raw)`, `mem := sm.mem_build(&raw)`, `sm.history_record(&st.history, sm.point_of(now_ns, &cpu, &mem))`.
   - `st.seq += 1`, `st.frame = sm.frame_build(st.seq, now_ns, &cpu, &mem, &st.history)`, `st.next_due_ns = now_ns + sm.INTERVAL_NS`.
   - Return true.
3. `st.demand_prev = demand`.

A sampler failure still records a point; it marks CPU and memory absent through the `*_ok` flags.

`system_idle_bound`:
- With demand: return `min(ms, clamp((next_due_ns - now_ns) / 1e6, 16, 1000))`.
- Without demand: return `ms` unchanged.

## 4. File-level changes

- **`main.odin`**:
  - `Ctx.system: System_State`.
  - Startup:
    - `c.system.sampler_ok = smd.sampler_init(&c.system.sampler) == .None`.
    - `c.system.mask = read_system_mask(c.state_fd)` when the lock is held; otherwise `SYSTEM_DEFAULT_MASK`.
  - After `ra.run(...)` returns (`main.odin:784`), call `smd.sampler_destroy(&c.system.sampler)`.
- **`app_loop.odin`**, in `app_next`:
  - Early, compute `now := smd.monotonic_ns()` and `demand := system_demand(c.system.mask, v)`.
  - Call `system_turn(&c.system, demand && c.system.sampler_ok, now, real_sample, &c.system)`. `real_sample` wraps `smd.sample`.
  - Set `out.system = &c.system.frame` only when `sampled`. Set `out.system_mask = c.system.mask` every turn.
  - Set `out.panel.system_mask = c.system.mask` where `out.panel` is filled (`app_loop.odin:423`).
  - Wrap `out.idle_timeout_ms = system_idle_bound(&c.system, demand, now, idle_timeout_ms(c, v))` (`app_loop.odin:434`).
  - If the clock fails, skip sampling for that turn.
- **`usage.odin`**: `toggle_usage` (`usage.odin:92`) gets a first branch: `if ra.is_system_setting(id) { apply_system(c, id); return }`. Do **not** set `publish_pending`; the tray updates through resident correction (design §7).
- **`system.odin`**: read/save copies `read_fetch_mask`/`save_fetch_mask` (`usage.odin:146-160`):
  - `openat .NOFOLLOW|.NONBLOCK|.CLOEXEC`, regular file, size exactly 1, owner uid, `nlink 1`, no group/other bits;
  - byte `& 0xC0 == 0`, else default;
  - atomic `write_setting`.
- **`mise.toml`**:
  - Add `[tasks."verify:sys-metrics"]` with `depends = ["build:port-raven"]` and `shell = ".raven/raven builds run -- sh -e -c"`.
  - Loop over `modes=$(python3 -B scripts/check_modes.py modes)` and run:
    - `odin test odin/sys_metrics -o:"$mode" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/sys-metrics-$mode"`;
    - the same for `odin/sys_metrics/darwin`;
    - deps.py on `odin/sys_metrics` with `--forbid vendor/gekko --forbid odin/sys_metrics/darwin`;
    - deps.py on `odin/dashboard_scene` with `--collection gekko=vendor/gekko --forbid odin/sys_metrics/darwin`.
  - Add `"mise run verify:sys-metrics"` to `[tasks.test].run`.
  - Never hardcode a mode list; `mise run verify:check-modes` enforces this.
- **`gauge_app/design.md` / `tests.md`**: document `system-monitor-v1`, the cadence, demand, the idle bound and the test list.

## 5. Patterns to imitate

- Preference file I/O: `read_fetch_mask`/`save_fetch_mask` (`usage.odin:146-160`), `read_order`/`write_setting` (`order.odin:18-91`).
- Turn-level sync and idle: `idle_timeout_ms` (`app_loop.odin:461`), `sync_order` (`order.odin:93`).
- mise task with modes and `$RAVEN_RUN_DIR`: `[tasks."verify:finder"]` in `mise.toml`.

## 6. Pitfalls

- **Do not sample immediately on a rising edge.** The deadline is preserved: last sample at 59.0 s, demand off at 59.1 s, on at 59.2 s → no sample until 60.0 s. Sampling at 59.2 s would evict a live point (SYS-DES-04).
- `cpu_reset` only on the rising edge: exactly once per off → on transition, never on a falling edge or under steady demand.
- `out.system` must point at storage that outlives the call (`c.system.frame`). Never point at a stack local.
- `next_due_ns` starts at 0, so the first demand samples immediately.
- Never let a failed save change `c.system.mask` back. Keep the live value, as `save_fetch_mask` callers do.
- The idle bound applies only under demand. It must not wake an idle, monitor-off app every second.

## 7. Tests (`system_test.odin`, deterministic fake sampler via `Sample_Proc`): situation → expected

- First demand at t = 0 → sample; CPU absent (baseline).
- Steady demand, turns every 0.1 s from 0 to 3 s → samples at 0, 1, 2, 3 s only; the spacing is always ≥ 1 s.
- Stall: last sample at 2 s, next turn at 125 s → exactly one sample at 125 s; history count 1.
- No demand → no samples; `next_due_ns` unchanged.
- **Quick toggle**: samples at 0..59 s (60 points); off at 59.1 s, on at 59.2 s → no sample at 59.2 s or 59.9 s, `next_due_ns == 60 s`. One sample at 60.0 s with CPU absent (reset); the history still holds 60 points and the oldest is at 1 s (only the expired point was removed). Sample at 61.0 s → CPU present.
- **Elapsed resume**: last sample at 2.0 s, demand off 2.0–5.0 s, on at 5.0 s → sample at 5.0 s in the same turn, CPU absent; at 6.0 s → present.
- Edge count: a counting fake confirms one `cpu_reset` per rising edge, none on falling edges or steady demand. Detect it as `delta.has_prev` going false only at rising edges.
- `system_idle_bound`: demand with `next_due - now = 300 ms` and `ms = 1000` → 300; 5 ms → 16; without demand → `ms`.
- `system-monitor-v1`: missing → `0b001001`; size 2 → default; byte `0x40` → default; group-writable → default; valid `0x12` → `0x12`; reading never creates the file.
- `apply_system(SYSTEM_MEM_ICON)` flips bit 4 and saves; a failed save keeps the flipped live value.
- `system_demand`: mask 0 and the panel not wanted → false; mask `0b001000` → true; mask 0 and the panel wanted → true.

## 8. Verification (foreground; exit code and log path for each)

`G` = `.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` (binaries and closure exports). `L` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` (logs, design-check logs and the edited replay script). Run `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app`, `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` and `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` first (the worker creates its own `G`; see the blocked-wave round-1 amendment). In this section, `G/x` means `.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/x`, and `L/x` means `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/x`.

1. `odin check odin/gauge_app/app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_app_test` → exit 0 (146+ tests, including `main.real_host_deferred_pie_proposal_reaches_app`). Both AppKit defines are mandatory, because AppKit needs the main thread. A run without them is never recorded as a pass.
3. Plan-local equivalent of the new `verify:sys-metrics` task. The task itself depends on `build:port-raven`, runs under `.raven/raven builds run` and calls `deps.py`, so it runs in the Reconcile stage after wave 3. Run each step in the foreground:
   - `python3 -B scripts/check_modes.py modes` → print the modes. Do not hardcode them.
   - For each printed mode `M`: `odin test odin/sys_metrics -o:M -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:G/sys-metrics-M` → exit 0.
   - For each printed mode `M`: `odin test odin/sys_metrics/darwin -o:M -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:G/sys-metrics-darwin-M` → exit 0.
   - Plan-local dependency closure (README rule 10): tag `sysm`, package `odin/sys_metrics`, rules `+odin/sys_metrics` → `ok`.
   - Plan-local dependency closure: tag `scene`, package `odin/dashboard_scene`, collection flag `-collection:gekko=vendor/gekko`, rules `-odin/sys_metrics/darwin` → `ok`.
   - `python3 -B -c "import tomllib, sys; tomllib.load(open(sys.argv[1], 'rb'))" mise.toml` → exit 0. The edited `mise.toml` parses.
4. `python3 -B tests/check_modes/check.py` → exit 0. It is read-only; it lists files with `git ls-files` and scans them. Its self-test `tests/check_modes/test_check.py` creates temporary directories, so the full `mise run verify:check-modes` runs in the Reconcile stage after wave 3.
Commands 1 and 2 compile `odin/resident_app`, which wave-3 sibling `plan-sysmon-resident-app` is editing. Apply README rule 9: if every diagnostic points into that plan's files, record `blocked-by-sibling plan-sysmon-resident-app` with the log path, do not edit those files, and re-run after the wave joins.

5. `python3 -B .agents/odin-safety/check.py odin/gauge_app/app/system.odin odin/gauge_app/app/system_test.odin odin/gauge_app/app/main.odin odin/gauge_app/app/app_loop.odin odin/gauge_app/app/usage.odin` → exit 0. The repo-wide check runs at reconcile.
6. Design-check replay (unchanged sources; confirms the reviewed cadence model). Run the §12 script of `design-docs/specs/design-system-monitor.md` from the repo root with exactly one change: the line `out=.raven/design-check` becomes `out=tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check`. Every other line stays verbatim. Save the edited script as `L/design-check.sh` and run `sh tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check.sh` → exit 0. `L/design-check/sysmon-status.txt` must show `exit=0` for all six commands, and `L/design-check/sysmon-test.log` must list 10 passing tests. These are logs only; no binary is produced.
7. `wc -l odin/gauge_app/app/main.odin odin/gauge_app/app/app_loop.odin odin/gauge_app/app/system.odin` → each < 1000.

## 9. Done criteria

- §3 names are exact.
- Commands 1–7 pass, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/`, including `design-check/`.
- `mise.toml` `[tasks.test].run` includes `mise run verify:sys-metrics` (grep).
- The progress log is complete.
- `mise run verify:sys-metrics`, `mise run verify:check-modes` and then `mise run test` pass in the Reconcile stage after wave 3. A failure comes back to this plan for serial repair.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Trigger**: this wave-3 plan has not been dispatched yet, but it had the same defect that blocked wave 1. Its test wrote `.raven/sysmon/gauge_app_test`, `verify:sys-metrics` needs `build:port-raven`, the Raven home and `deps.py`, `verify:check-modes` creates temporary directories, and the §12 replay wrote `.raven/design-check/`. All of this happened while `artifactRoots` was empty.
- **Decision**:
  - Declare the bounded artifact root `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app`. It is in `writePaths` and is the only `artifactRoots` entry.
  - The test binary, the per-mode `sys_metrics` test binaries, the dependency exports, the replay logs (`R/design-check/`) and all logs go there.
  - `verify:sys-metrics` and `verify:check-modes` move to the README Reconcile stage (after wave 3). They are replaced per plan by the same per-mode `odin test` runs under `R`, README rule 10 closure exports, a `tomllib` parse of `mise.toml` and the read-only `tests/check_modes/check.py`.
  - The §12 replay only redirects its `out=` line into `R`. The model, commands and acceptance criteria are unchanged.
  - The `mise.toml` edits in §4 are still this plan's work and are unchanged. The task runs at reconcile.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and the §7 tests.

## Amendment 2026-12-27 (design revision 4, session 2, round 2)

- **Source**: design-system-monitor.md revision 4 §10 and §11 (accepted by Step 3, comm-000063). Session-2 intake blocker (c).
- **Decision**:
  - §8 command 2 now passes `-define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1`. Every other `odin test odin/gauge_app/app` run of this plan must carry both defines too, along with `-o:none` and an `-out:` under `R`.
  - `dependsOn` drops `plan-sysmon-panel-order`. It is committed in HEAD `350bb50` and recorded as an accepted dependency, with its flagged integration recheck in the README Reconcile stage.
  - `dependsOn` adds `plan-menubar-remaining-rate` (wave 2), which edits `odin/gauge_app/app/usage_test.odin` and `observed_usage_test.odin`. This package's test run must start only after those edits have joined. This plan does not edit those two files.
  - `mise.toml` is now owned only by this plan. The panel-order `A2345` edit is already in HEAD; leave it untouched.
  - §8 command 6 (design-check replay) stays the §12 script of the design only: six commands and 10 passing tests. The §12.1 remaining-rate commands are run by `plan-menubar-remaining-rate` and by the Reconcile stage, not here.
  - Evidence goes only under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/`; `target/` is never used.
- **Unchanged**: planId, wave 3, source `writePaths`, the §3 contract and the §7 tests.

## Amendment 2026-12-27 (session 3, design revision 8)

Source: design revision 8 §1, §5, §6, §10 and §11, accepted by Step 3 comm-000112. This section overrides any earlier text it contradicts.

- **Wave and dependencies.**
  - Session-3 wave 3, `dependsOn: ["plan-sysmon-dashboard-panel", "plan-sysmon-tray-host", "plan-menubar-remaining-rate"]`.
  - The committed `sys_metrics`, `sys_metrics/darwin` and `resident_app` contracts already exist at HEAD `2406274`. `odin/gauge_app/app/system.odin` does not exist yet.
  - Wave-3 sibling: `plan-sysmon-resident-app`. Commands 1 and 2 compile `odin/resident_app` (README rule 9).
- **`mise.toml` (step 0b may or may not have run; see the round-1 amendment at the end of this file).**
  - Read the file fresh. Keep every step-0b flag that is present (AppKit defines and `-o:none`/`-o:"$mode"` on the README step-0b sites). Do not add or remove any of them, and never reorder a flag; 0b is Reconcile's.
  - Add only:
    - `[tasks."verify:sys-metrics"]`;
    - `"mise run verify:sys-metrics"` in `[tasks.test].run`.
  - Shape of the new task, copied from `[tasks."verify:finder"]`:
    - `depends = ["build:port-raven"]`, `shell = ".raven/raven builds run -- sh -e -c"`, `d="$RAVEN_RUN_DIR"`;
    - `modes=$(python3 -B scripts/check_modes.py modes) || exit 2`, then `for mode in $modes; do … done` running the `odin test odin/sys_metrics` and `odin/sys_metrics/darwin` lines with `-o:"$mode" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/…-$mode"`;
    - then, after the loop, exactly these two lines: `python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/sys_metrics --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid vendor/gekko --forbid odin/sys_metrics/darwin` and `python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/dashboard_scene --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics/darwin`, as in design §10 R3 (the task shell already runs under `.raven/raven builds run`).
  - Pitfalls:
    - never write a literal mode list (`verify:check-modes` C1/C2);
    - the `modes=` line must be the exact assignment form and must come before the loop;
    - every new `odin test` line has `-o:"$mode"`, so your edit adds no line to `grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug"` (command 9 checks this relatively; the absolute "only the `run_odin` body" check belongs to Reconcile after 0b).
- **Outputs (README rule 3).**
  - `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` holds the test binaries and `G/deps-sysm/` and `G/deps-scene/`.
  - `L = tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` holds the logs, `L/design-check.sh` and `L/design-check/`.
- **Verification (complete list):** §8 commands 1–7 as rewritten above, with every `R/` read as `G/` for binaries and closure exports and as `L/` for logs. `GAUGE_G2` and `ODIN_CHECK_RELEASE` stay unset. Also:
  8. `grep -n 'verify:sys-metrics' mise.toml` → the task header and the `[tasks.test].run` entry.
  9. Relative mode audit (`L/mode-audit.log`). Before your first `mise.toml` edit, record `grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug" | wc -l` as `N0` in the progress log. After the edit, the same command must print exactly `N0`. Also, `sed -n '/^\[tasks."verify:sys-metrics"\]/,/^\[/p' mise.toml | grep -n "odin test"` must show `-o:"$mode"` on every line. `N0` is 16 if step 0b has not run and 1 if it has; either is fine.
  10. `grep -c -- "-define:ODIN_TEST_INLINE=true" mise.toml` → not lower than the value recorded in the progress log before your edit. Any step-0b defines present survive.

  Record the exit status and log path of each in the progress log.
- **Reconcile after wave 3 (not run by the worker):** `mise run verify:gauge-app` (its `g2-live` stage is native), `verify:sys-metrics`, `verify:check-modes`, `verify:safety`, the `deps.py` gate `gauge_app` (`--require odin/sys_metrics/darwin`), and then `mise run test` with the full-suite recovery in README R5. A failure comes back here.
- **Non-goals added:**
  - no edit to `odin/gauge_app/check.py` (step 0b owns its mode lines);
  - no edit to `odin/gauge_app/app/usage_test.odin` or `observed_usage_test.odin` (remaining-rate owns them);
  - no new Lean or Quint proof in the repository (the reviewed §12 cadence model is replayed by command 6).
- **Done criteria (mechanical):** commands 1–10 meet their expectations; the progress log has hashes and results; nothing outside `writePaths` changed; nothing is staged.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Scope**: session 3, comm-000128. This is separate from the session-1 round-1 amendment above.
- **Applied preventively** (comm-000128): before its first odin command, the worker runs `mkdir -p .raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app`, then `test -d` on the same path → exit 0. A missing `G` is never a stop condition.
- **No fallback (session 6, SYS-DES-S6-03; the session-3 `G' = …/bin` fallback is history and is not executed).** Log `mkdir -p G` and `test -d G` to `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/setup-generated-root.log`. A successful setup is a precondition for every `odin check`, `odin test`, `odin build`, `sys-metrics-*`, `deps-sysm`, `deps-scene` and closure-checker step. If either command exits nonzero, record the log path and exit status in the progress record, run no compile, write no binary anywhere (nothing under `tmp/`) and report `blocked-generated-root`. Every `-out:` stays under `.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app`.
- **Step 0b independence (Step 5 SYS-PLAN-AMD-01, comm-000130).** The same root cause (no pre-wave Reconcile) means step 0b has not run at `e3823fd`: 16 non-mode `odin test` lines in `mise.toml`. 0b now runs in the first serial Reconcile stage that executes, which may come before or after this plan (README step 0b). Therefore:
  - keep every step-0b flag that is present in `mise.toml`, never add or remove one, and never edit `odin/gauge_app/check.py` or `tests/settings_gesture.py`;
  - command 9 is relative: the count `N0` recorded before your edit equals the count after it, and every `verify:sys-metrics` `odin test` line has `-o:"$mode"`. The absolute "only the `run_odin` body" check is Reconcile's, after 0b;
  - command 10 is unchanged (already relative).
- **Unchanged:** ownership, `dependsOn`, tests and the remaining done criteria. Done criterion for commands 9–10 is the relative form above.

## Amendment 2026-12-27 (session 4, design revisions 10–11)

Source: design revision 11 (§5 "Every path records demand" and "Partial sampler errors", §20, §20.1), accepted by Step 3 comm-000173. This section overrides every earlier statement it contradicts. That includes line 5, §3 steps 2–3 and the sentence "A sampler failure still records a point; it marks CPU and memory absent through the `*_ok` flags", the "Commands 1 and 2 compile `odin/resident_app`… README rule 9" paragraph in §8, the session-3 amendment's "Wave-3 sibling" and "Commands 1 and 2 compile `odin/resident_app`" lines, and the §8 command 6 test count.

- **Intent (unchanged).** The host owns the Darwin sampler. Each turn runs the demand-gated, deadline-preserving 1 s cadence, persists `system-monitor-v1`, routes the Settings toggles and hands a borrowed frame to `resident_app` (§1, §3, §4).
- **Wave and dependencies.** Session-4 **wave 2**, `dependsOn: ["plan-sysmon-resident-app"]`. This plan starts only after resident-app has completed and passed its gates. All other prerequisites are committed `acceptedDependencies`. There is **no sibling**. If an `odin check`/`odin test` diagnostic points only into resident-app's `writePaths`, record it with the log path and stop for serial repair by resident-app. Never edit `odin/resident_app/**`.
- **SYS-DES-S4-02: `system_turn` order (replaces §3 steps 1–3).** The signature stays `system_turn :: proc(st: ^System_State, demand: bool, now_ns: i64, sample: Sample_Proc, user: rawptr) -> (sampled: bool)`.
  1. `rising := demand && !st.demand_prev`, read from the **prior** value. If `rising`, call `sm.cpu_reset(&st.delta)`. `next_due_ns` is unchanged.
  2. If `demand && now_ns >= st.next_due_ns`, run the due branch: sample into a zeroed `raw`, stamp `raw.now_ns = now_ns`, then `cpu_step`, `mem_build`, `history_record(point_of(...))`, `seq += 1`, `frame_build`, `next_due_ns = now_ns + sm.INTERVAL_NS`, and set the local `sampled = true`.
  3. `st.demand_prev = demand` on **every** path.
  4. `return sampled`.

  There must be **no `return` before step 3**; the old "Return true" inside step 2 is the S4-02 bug. Otherwise every later due turn counts as a rising edge, `cpu_reset` runs each time and CPU never shows.
- **SYS-DES-S4-03: partial sampler errors.**
  - `real_sample :: proc(user: rawptr, raw: ^sm.Raw) -> bool` calls `smd.sample(&st.sampler, raw)` and returns `true` for every result, including a partial `Sample_Error` (`.Cpu`, `.Vm`, `.Memsize`, `.Swap`) and `.Clock`.
  - `system_turn` does **not** branch on the `Sample_Proc` result or on `Sample_Error`. It never clears `raw.cpu_ok`, `vm_ok`, `mem_ok` or `swap_ok`, and it records exactly one point per due turn. `cpu_step` and `mem_build` alone decide presence. In the committed sampler (`odin/sys_metrics/darwin/sampler.odin:98–120`), a swap failure returns `.Swap` while the other flags stay true; `.Clock` and `.Not_Initialized` leave `Raw` zeroed, which gives a gap point.
  - `.Not_Initialized` cannot reach `real_sample`, because `app_next` passes `demand && c.system.sampler_ok`.
- **`apply_system` save rule.** Save with `save_system_mask(c.state_fd, mask)` only when `c.has_lock`, following `usage.odin:66` (`if c.has_lock { _ = save_custom_cycle_hours(c.state_fd, next_h) }`). The live `c.system.mask` keeps the flipped value whether the save fails or is skipped.
- **New §7 tests (`system_test.odin`, fake `Sample_Proc` with monotonically increasing per-core ticks; each case → expected):**
  - `system_turn_consecutive_due`: demand true, turns at exactly 0, 1e9 and 2e9 ns with no turn in between → `sampled` true each time; `frame.cpu.present` false, true, true; `st.demand_prev == true` after every turn; history count 3.
  - `system_turn_swap_only_error`: a baseline at 0; at 1e9 the fake sets `swap_ok = false` (all else ok) and returns `true`, as `real_sample` does for `.Swap` → CPU present, `mem.present` true, `mem.swap_present` false, history count 2.
  - `system_turn_cpu_only_error`: a baseline at 0; at 1e9 the fake sets `cpu_ok = false` → CPU absent, memory and swap present. At 2e9, all ok → CPU absent (rebaseline). At 3e9 → CPU present. One point per turn.
  - The existing §7 cases stay: quick-toggle, elapsed-resume, stall, edge-count, idle-bound, pref record, `apply_system`, `system_demand`. In the edge-count case, also assert that a sampled steady-demand turn leaves `demand_prev == true`.
- **Command 6 (design check, replaces the earlier test count).**
  - `L/design-check.sh` is the design §12 script with exactly one changed line, `out=tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check`. The four §20.1 `turn-*` lines go before `cat`, verbatim: `turn-typecheck`, `turn-test`, and `turn-run` with `--invariant=turnSafe --max-samples 500 --max-steps 30 --seed=0x5354`, then `turn-lean` on `SystemTurn.lean`.
  - Expect: `sh tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check.sh` → exit 0; `grep -c 'exit=0' L/design-check/sysmon-status.txt` → 10; `L/design-check/sysmon-test.log` → 10 passing; `L/design-check/sysmon-turn-test.log` → 5 passing; `L/design-check/sysmon-turn-run.log` → no violation.
  - Do not edit `.riela/design-check/*`. A failure there is a design blocker, not this plan's code.
- **Command 2 (unchanged gate, explicit env):** `env -u GAUGE_G2 -u ODIN_CHECK_RELEASE odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_app_test`, logged to `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_app_test.log`. Expect exit 0, with the three new cases among the passing tests.
- **Additional verification:** 11. `grep -nE "return" odin/gauge_app/app/system.odin` → inside `system_turn`, the only `return` is the final `return sampled`. Quote the proc lines in the progress log.
- **Reconcile (not run by the worker).** The final `afterWave2` stage runs, in README R2 order, `verify:gauge-app`, `verify:resident-app`, `verify:dashboard-panels`, `verify:sys-metrics`, `verify:safety` and `verify:check-modes`. Then come `deps.py` tags `resident_app`/`gauge_app`, 0c (nine rechecks), R4 (including `turn-*`), R5 (`mise run test` with recovery) and R6. After that, Step 8 archives the 13 files.
- **Done criteria (mechanical):**
  - commands 1–11 meet their expectations (9–10 in the relative form);
  - the three new test cases pass;
  - `system_turn` has a single final `return`;
  - nothing outside `writePaths` changed, nothing is staged, and `odin/resident_app/**` and `.riela/**` are untouched;
  - the progress log has hashes, `N0`, the INLINE count, and every command with its exit status and log path.

## Amendment 2026-12-27 (session 5, design revision 12)

Source: design revision 12 §5 "Idle", §21 "Wave 2 `plan-sysmon-gauge-app`", D25, the progress policy and the "Session-5 Reconcile order", accepted by Step 3 comm-000209. This section overrides every earlier statement it contradicts. That includes line 5, the session-4 "Wave and dependencies" bullet, §4's `system_idle_bound(&c.system, demand, …)` line (line 91), command 6's "→ 10" count, and every "progress log" path.

- **Wave and dependencies.** Session-5 **wave 2**, `dependsOn: ["plan-sysmon-resident-runtime", "plan-sysmon-resident-settings"]`. The plan starts only after both Wave-1 plans are accepted and the serial `afterWave1` stage has passed: the 29-test run, then the joined-tree check, then 0b, then 0c. `plan-sysmon-resident-app` is superseded and never dispatched. A diagnostic that points only into `odin/resident_app/**` is recorded with its log path and goes back to the owning Wave-1 plan (1A: `system.odin`/`app.odin`/`system_test.odin`; 1B: the Settings files) for serial repair. Never edit `odin/resident_app/**`.
- **Progress record (SYS-DES-S5-01).** The only progress record is `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/progress.md`, inside `L`. `impl-plans/progress/plan-sysmon-gauge-app.md` is removed from `writePaths` here and in the manifest. Every earlier "progress log" in this plan means `L/progress.md`. Never create anything under `impl-plans/progress/`.
- **Effective demand (D25; supersedes §4 line 91).** In `app_next`, compute `demand := system_demand(c.system.mask, v)` and `eff := demand && c.system.sampler_ok` once. Pass `eff` to **both** `system_turn(&c.system, eff, now, real_sample, &c.system)` and `out.idle_timeout_ms = system_idle_bound(&c.system, eff, now, idle_timeout_ms(c, v))` (`app_loop.odin:434`). After a failed `sampler_init`, `next_due_ns` never advances, so passing raw `demand` would clamp the sleep to 16 ms on every turn, which is a busy wake. The design check `session5.qnt` `noBusyWake` covers this.
- **Production-entry regression (SYS-DES-S5-04).** Add the test `system_app_next_sampler_failure_no_busy_wake` to the already-owned `odin/gauge_app/app/system_test.odin`. It is headless and uses the `make_ctx`/`free_ctx` + `app_next(ra.View{phase = .Live, attempt = 7}, c)` fixture of `intent_test.odin:99–118`.
  - Arrange:
    - `c.system.mask = SYSTEM_DEFAULT_MASK` (CPU row on, so raw demand is true);
    - `c.system.sampler_ok = false`;
    - `c.system.next_due_ns = 0` and `c.system.seq = 0`;
    - assert the precondition `idle_timeout_ms(c, v) == 1000`. If `make_ctx` gives another base, clear only this test's `Ctx` fields (`state.deadline_secs = 0`, no cached limits) and record that.
  - Act: `out := app_next(v, c)`.
  - Assert:
    - `out.idle_timeout_ms == 1000`;
    - `out.system == nil`;
    - `c.system.next_due_ns == 0` and `c.system.seq == 0`;
    - `out.system_mask == SYSTEM_DEFAULT_MASK`.

  With the legacy raw-demand wiring the idle is 16 and the test fails. Keep the helper-level `system_idle_bound` cases. The test runs in the unchanged command 2 (`L/gauge_app_test.log`).
- **Command 6 (SYS-DES-S5-03; supersedes "→ 10").** `L/design-check.sh` is the design §12 script with `out=tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check`. Before `cat`, it adds the four §20.1 `turn-*` lines and then these four lines, verbatim (design §21):
  ```
  check s5-typecheck quint typecheck "$dir/session5.qnt"
  check s5-test      quint test --backend rust --match 'Test$' "$dir/session5.qnt"
  check s5-run       quint run --backend rust --invariant=session5Safe --max-samples 500 --max-steps 30 --seed=0x5335 --verbosity 1 "$dir/session5.qnt"
  check s5-lean      lean "$dir/Session5.lean"
  ```
  Expect:
  - `sh tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check.sh` → exit 0;
  - `grep -c 'exit=0' tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check/sysmon-status.txt` → `14`;
  - `sysmon-test.log` 10 passing, `sysmon-turn-test.log` 5 passing, `sysmon-s5-test.log` 5 passing;
  - `sysmon-run.log`, `sysmon-turn-run.log` and `sysmon-s5-run.log` show no violation;
  - `sysmon-lean.log`, `sysmon-turn-lean.log` and `sysmon-s5-lean.log` show no errors, and their axioms are limited to `propext`, `Quot.sound` (and `Classical.choice` if present).

  Never edit `.riela/design-check/*`. A failure there is a design blocker.
- **Additional verification:** 12. `grep -n "system_idle_bound(" odin/gauge_app/app/app_loop.odin` → the call passes the same effective-demand variable as `system_turn` (quote both lines in `L/progress.md`). 13. `grep -n "system_app_next_sampler_failure_no_busy_wake" L/gauge_app_test.log` → listed as passing.
- **Unchanged:** the other `writePaths` (`system.odin`, `system_test.odin`, `main.odin`, `app_loop.odin`, `usage.odin`, `odin/gauge_app/design.md`, `odin/gauge_app/tests.md`, `mise.toml`, `L`), preferences in `system.odin` (D22), the sampler, the cadence (S4-02/S4-03), host wiring, gates 1–5 and 7–11, and the AppKit defines.
- **Reconcile (`afterWave2`, not run by the worker):** the revision-11 order, with the design-check replay naming `turn-*` and `s5-*`. Then Step 8 archives 16 files.
- **Done criteria (mechanical):** commands 1–13 meet their expectations (9–10 in the relative form). The command-6 count is 14. The new regression passes. `L/progress.md` holds hashes, `N0`, the INLINE count and every command with its exit status and log path. Nothing outside `writePaths` changed, and nothing is staged.

## Amendment 2026-12-27 (session 6, Step 4; design rev 12 unchanged)

Source: session-6 `workflowInput` item 3, Step 2 S6-D6 and Step 3 acceptance comm-000252. Plan ID, `writePaths`, `dependsOn`, the D25 effective-demand rule, the `app_next` regression and command 6 (14 statuses) do not change.

- **Wave:** session-6 wave 2. Dispatch happens only after 1A and 1B are accepted and `afterWave1` has passed in order: the 29-test run plus strict closure, `joined_tree.py check` with `violations 0`, then 0b, then 0c.
- **Baseline:** this plan's own files are unchanged since session 5. `odin/gauge_app/app/system.odin` and `system_test.odin` do not exist yet. `c445c87` changed only `odin/resident_app/{app,system,system_test}.odin`. Re-locate the anchors (`app_loop.odin` `idle_timeout_ms` call, `main.odin` `Ctx`) by symbol after a fresh read, because line numbers may have drifted after 0b's `mise.toml` edits.
- **Generated root:** no fallback (S6-03; see the session-3 amendment's replacement bullet). Log `mkdir -p G` and `test -d G` to `L/setup-generated-root.log` before any compile.
- **Command 6 versus the intake wording:** the intake's "six exit=0 lines, 10 passing tests" describes the original §12 script only. The accepted design (§21, SYS-DES-S5-03) requires the superset: 14 `exit=0` lines, with test counts 10/5/5. Use 14, and record the six original §12 lines separately in `progress.md` so both readings are evidenced.
- **Inputs from Wave 1:** use `resident_app` only through `ra.Input.system`/`system_mask` and `ra.View.system_panel_wanted` as committed by 1A, and the system IDs and `system_on` semantics as committed by 1B. Any mismatch is recorded with its log path and goes back to the owning Wave-1 plan. Never edit `odin/resident_app/**`.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

Session 6 checkpoint amendment round 1 of 2 (implementation-wave-outcome comm-000285, wave-003; previous checkpoint `34dd1e9feec2e1bf382c96532373fe357c4f1d57`). This section overrides the session-6 "Wave" bullet above. `writePaths`, the D25 rule, the regression, command 6 (14 statuses) and every other command are unchanged.

- **Blocker resolved:** the previous dispatch stopped with `blocked` because `afterWave1` steps 0b and 0c had no completion evidence (`tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/readiness.log`). They are now executed by the new wave-2 plan `plan-sysmon-wave1-closeout`. That plan adopts step 3 from the stable-tree joined-tree precheck, then runs 0b, then 0c.
- **Wave and dependencies:** session-6 **wave 3**, `dependsOn: ["plan-sysmon-resident-runtime", "plan-sysmon-resident-settings", "plan-sysmon-wave1-closeout"]`.
- **Readiness check:** this is command R, the first command, logged to `L/readiness.log` and appended to the existing file. Both checks must pass:
  - `tail -1 tmp/sysmon-cpu-mem-20261227/plan-sysmon-wave1-closeout/afterwave1-step3-adoption.log` → `adopted`;
  - `tail -1 tmp/sysmon-cpu-mem-20261227/reconcile/check-modes-alignment.log` → `0b completion: PASS`.

  The 0c evidence is in the closeout plan's accepted output (31 `afterwave1-recheck-<k>.log` files ending `exit=0`). Do not wait for any other serial stage, and do not rerun 0b, 0c or the joined-tree check. If either check fails, report `blocked` with the log path, and make no edit.
- **`mise.toml`:** 0b has run, so `N0` for command 9 is expected to be 1 (relative form unchanged). The `-define:ODIN_TEST_INLINE=true` count recorded before your edit must not drop. Keep every 0b flag. Add only `verify:sys-metrics` and its `[tasks.test].run` entry.
- **Never edit** `tests/settings_gesture.py`, `odin/gauge_app/check.py` or `odin/resident_app/check.py`. They belong to the closeout plan's 0b.

## Amendment 2026-12-27 (session 7)

Source: `workflowInput` of `opus-terra-design-and-implement-review-loop-session-7` (intake comm-000307), Step 2 decisions S7-D1 … S7-D10, accepted by Step 3 comm-000311 (prior review comm-000309, findings SYS-DES-S7-01 and SYS-DES-S7-02 resolved). Design rev 12 is reused unchanged. **This section is the only executable contract for session 7.** It overrides every earlier statement it contradicts, including: line 5; every earlier "Wave and dependencies"/"Wave" bullet; the session-6 round-1 readiness command R; §4 lines 86–87 and 91 ("Early, compute …", the `system_turn` call, the idle line) and the session-5 D25 `eff` bullet; §8 command 3's `odin/sys_metrics`/`odin/sys_metrics/darwin` loops and closure sub-steps; §9's Reconcile sentence; the session-4/5 commands 12 and 13; and every Reconcile, `afterWave1`, `afterWave2`, step 0b/0c, joined-tree and README rule-9/10 reference. Earlier amendments are dated history only.

### S7.1 Intent and context

- All other sysmon plans (policy-guard, panel-order, core, darwin-sampler, resident-contract, tray-model, menubar-remaining-rate, dashboard-panel, tray-host, resident-runtime, resident-settings, wave1-baseline, wave1-closeout) are committed at HEAD `20e3d72ec2f33fda925833823d8b6e20da94b488`. They are accepted dependencies: never re-dispatched, never re-tested by this worker.
- **Wave 1, `dependsOn: []`. No readiness gate.** Start immediately. Do not look for or wait on any earlier log under `tmp/sysmon-cpu-mem-20261227/` (that directory does not exist at HEAD).
- Committed inputs you consume (read only; verify by grep before coding, never edit):
  - `odin/resident_app/types.odin`: `Input.system: ^sm.Frame`, `Input.system_mask: u8`, `View.system_panel_wanted: bool`, `Settings_Panel.system_mask: u8`.
  - `odin/resident_app/usage.odin`: `SYSTEM_CPU_MENU … SYSTEM_MEM_VALUE`, `is_system_setting(id)`, `system_bit(id)`.
  - `odin/sys_metrics`: `cpu_reset`, `cpu_step`, `mem_build`, `history_record`, `point_of`, `frame_build`, `INTERVAL_NS`.
  - `odin/sys_metrics/darwin` (`smd`): `sampler_init`, `sampler_destroy`, `sample`, `monotonic_ns :: proc() -> (ns: i64, ok: bool)`.
- If any of these differ from the description, record the mismatch with a log path in `L/progress.md` and stop. Never edit `odin/resident_app/**` or `odin/sys_metrics/**`.

### S7.2 Contract delta (S7-D7; adds exactly one name to §3)

Everything in §3 and the session-4 S4-02/S4-03 text stays. `system_turn`'s signature, order and single final `return sampled` do not change. Add in `system.odin`:

```
system_host_turn :: proc(st: ^System_State, demand, clock_ok: bool, now_ns: i64, sample: Sample_Proc, user: rawptr) -> (sampled: bool, bound_demand: bool)
```

Semantics (decisions, not code):
- `eff := demand && st.sampler_ok`.
- `clock_ok` true → `sampled = system_turn(st, eff, now_ns, sample, user)`.
- `clock_ok` false → only the edge part: if `eff && !st.demand_prev` call `sm.cpu_reset(&st.delta)`; then `st.demand_prev = eff`. Do **not** touch `next_due_ns`, `history`, `seq` or `frame`; do not call `sample`; `sampled = false`.
- `bound_demand = eff && clock_ok`.

`app_next` wiring (`app_loop.odin`):
- **Placement:** exactly one block, after the second `want_quit` → `.Quit` emission block (currently lines 411–414, "Publication above may have latched want_quit") and before output assembly (currently line 416, `if c.panel.active && v.phase == .Live …`). By then every tray intent, panel key, `toggle_usage` → `apply_system` mask change, the launch-route `apply_intent`, and both `stopping_turn` returns (currently lines 136 and 335) have run. Re-locate these anchors by symbol after a fresh read; line numbers may drift.
- In that block: `now, clock_ok := smd.monotonic_ns()`, then `sampled, bound := system_host_turn(&c.system, system_demand(c.system.mask, v), clock_ok, now, real_sample, &c.system)`.
- At output assembly: `out.system = &c.system.frame` only when `sampled`; `out.system_mask = c.system.mask` every ordinary turn; `out.panel.system_mask = c.system.mask` next to the other `out.panel.*` fields; and `out.idle_timeout_ms = system_idle_bound(&c.system, bound, now, idle_timeout_ms(c, v))` replacing the current line 434.
- `stopping_turn` is not modified. Shutdown turns neither sample nor bound the idle.

Pitfalls:
- Do **not** compute demand or call `system_turn` early in `app_next` (the old §4 line 86). A Settings toggle later in the same turn would make the sampled mask differ from the delivered mask.
- Do **not** skip the whole system turn on a failed clock (the SYS-DES-S7-01 bug). Demand must still be recorded, or a quick off/on during a clock failure reuses a stale CPU baseline.
- Do **not** pass raw `demand` or `eff` to `system_idle_bound`. Pass `bound` (D25 plus clock).
- `out.system` must point at `c.system.frame`, never a stack local.

### S7.3 Tests added (S7-D9) in `odin/gauge_app/app/system_test.odin`

The first two lines of the file are `#+test` then `#+build darwin`, followed by `package main` (copy `intent_test.odin`). Keep every earlier §7, session-4 and session-5 case, including `system_app_next_sampler_failure_no_busy_wake`. Add:

- `system_host_turn_clock_fail_rebaselines` (fake `Sample_Proc` with increasing per-core ticks, `st.sampler_ok = true`, `system_host_turn` driven directly with explicit `clock_ok`):
  - 0 s, 1 s … 59 s, `clock_ok` true, demand on → 60 samples.
  - 59.1 s, `clock_ok` false, demand off → `sampled == false`, `bound == false`, `system_idle_bound(st, bound, now, 1000) == 1000`, `demand_prev == false`; `next_due_ns == 60e9`; `seq`, history count and `frame.seq` unchanged from 59 s.
  - 59.2 s, `clock_ok` true, demand on → no sample, `delta.has_prev == false` (exactly one reset), `next_due_ns == 60e9`.
  - 59.9 s → no sample.
  - 60.0 s → exactly one sample; `frame.cpu.present == false`, `frame.mem.present == true`; history count 60, oldest point at 1 s.
  - 61.0 s → `frame.cpu.present == true`.
  - Sub-case: `st.sampler_ok = false`, `clock_ok` false, demand on → `bound == false`, and `system_idle_bound(st, bound, now, 1000) == 1000`.

### S7.4 Verification (complete list; foreground; each with exit status and full log)

`L = tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app`, `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app`. `ODIN_CHECK_RELEASE` and `GAUGE_G2` stay unset. Workers never run `mise run …`, `.raven/raven …`, `deps.py` or package `check.py` drivers.

- S0 setup: `mkdir -p tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app .raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` then `test -d .raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app` → exit 0, logged to `L/setup-generated-root.log`. On failure: record it, compile nothing and report `blocked-generated-root`.
- S1 baseline (before any `mise.toml` edit), to `L/mode-audit.log`: `grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug" | wc -l` → record as `N0` (expected 1), and `grep -c -- "-define:ODIN_TEST_INLINE=true" mise.toml` → record as `I0` (expected 21).
1. `odin check odin/gauge_app/app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0 (`L/odin_check.log`).
2. `env -u GAUGE_G2 -u ODIN_CHECK_RELEASE odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_app_test` → exit 0, every test passing (`L/gauge_app_test.log`).
3. `python3 -B -c "import tomllib, sys; tomllib.load(open(sys.argv[1], 'rb'))" mise.toml` → exit 0 (`L/toml_parse.log`). No package test loops: the new task runs once, inside the post-plan `mise run test`.
4. `python3 -B tests/check_modes/check.py` → exit 0 (`L/check_modes.log`).
5. `python3 -B .agents/odin-safety/check.py odin/gauge_app/app/system.odin odin/gauge_app/app/system_test.odin odin/gauge_app/app/main.odin odin/gauge_app/app/app_loop.odin odin/gauge_app/app/usage.odin` → exit 0 (`L/safety.log`).
6. Design-check replay: `L/design-check.sh` is the design §12 script with only `out=` changed to `out=tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check`, plus the four §20.1 `turn-*` lines and the four §21 `s5-*` lines before `cat`. `sh tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check.sh` → exit 0. `grep -c 'exit=0' tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check/sysmon-status.txt` → 14. Test logs: 10/5/5 passing. No violation in `run`/`turn-run`/`s5-run`. Lean logs have no errors and no `sorryAx`. If quint or lean are unavailable, report `blocked`, never pass.
7. `wc -l odin/gauge_app/app/main.odin odin/gauge_app/app/app_loop.odin odin/gauge_app/app/system.odin` → each < 1000 (`L/wc.log`).
8. `grep -n 'verify:sys-metrics' mise.toml` → the task header and the `[tasks.test].run` entry (`L/grep_task.log`).
9. After the edit, the S1 `N0` command prints the same value, and `sed -n '/^\[tasks."verify:sys-metrics"\]/,/^\[/p' mise.toml | grep -n "odin test"` shows `-o:"$mode"` on every line (`L/mode-audit.log`).
10. `grep -c -- "-define:ODIN_TEST_INLINE=true" mise.toml` ≥ `I0` (`L/mode-audit.log`).
11. `grep -nE "return" odin/gauge_app/app/system.odin` → inside `system_turn` the only `return` is the final `return sampled`. Quote the lines in `L/progress.md`.
12. `grep -nE 'system_host_turn\(|system_idle_bound\(' odin/gauge_app/app/app_loop.odin` → exactly one of each. The `system_idle_bound` argument is the `bound_demand` returned by `system_host_turn` on the same turn (`L/wiring.log`).
13. `grep -nE 'system_app_next_sampler_failure_no_busy_wake|system_host_turn_clock_fail_rebaselines' tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_app_test.log` → both listed as passing.

### S7.5 Progress record

Use `L/progress.md` only. Record: tasks started and finished; `shasum -a 256` before and after each edited file (`absent` before for `system.odin` and `system_test.odin`); `N0` and `I0`; every command above with exit status and full log path; deviations with the reason. Never stage or commit anything under `tmp/` or `.raven/`, and run no git write command.

### S7.6 Post-plan gate `afterGaugeApp` (serial, run by the workflow after this worker passes; not by the worker)

Logs go to `tmp/sysmon-cpu-mem-20261227/reconcile/`. Order:
1. `env -u ODIN_CHECK_RELEASE mise run verify:safety` → exit 0.
2. `env -u ODIN_CHECK_RELEASE mise run verify:check-modes` → exit 0.
3. `env -u ODIN_CHECK_RELEASE mise run build:port-raven`, then `.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/gauge_app/app --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --require odin/sys_metrics/darwin` → exit 0.
4. `git diff --quiet HEAD -- odin/dashboard_surface/design.md odin/dashboard_surface/tests.md odin/resident_app/dashboard.odin odin/resident_app/dashboard_surface_live_test.odin odin/resident_app/dashboard_test_hooks.odin scripts/migration/surface_live.py` → exit 0.
5. `env -u ODIN_CHECK_RELEASE -u GAUGE_G2 mise run test` → exit 0 (`reconcile/test.log`), using README R5 recovery and native-blocked classification on failure. This is the only execution of `verify:sys-metrics`. `verify:gauge-app` and `verify:check-modes` also run through `[tasks.test].depends`.

There is no standalone `mise run verify:sys-metrics`, `verify:resident-app` or `verify:dashboard-panels` run, and no recheck of a committed plan. A failure that points only outside this plan's `writePaths` is recorded as a blocker with its log path. Those files are not edited and Step 8 does not start. A failure inside `writePaths` comes back here for serial repair.

### S7.7 Done criteria (mechanical)

- S0, S1 and commands 1–13 meet their expectations, with logs under `L`.
- The §3 names plus `system_host_turn` exist exactly as specified.
- Both new and all earlier `system_test.odin` cases pass in `L/gauge_app_test.log`.
- Nothing outside `writePaths` changed (`git status --porcelain` lists only `writePaths` and `tmp/`). Nothing is staged.
- `L/progress.md` is complete.
- Step 8 (workflow, after `afterGaugeApp` passes): `git mv` 17 files to `impl-plans/completed/` (15 plan files including the superseded `plan-sysmon-resident-app`, `README-sysmon.md`, the dispatch JSON). Then one local commit on `main` with `gitPush=false`, staging only this plan's source `writePaths` (not `tmp/`) and the renames.

## Amendment 2026-12-27 (integration-paths-outside-writePaths, round 1)

Checkpoint amendment round 0 → 1 of 2. Reason: `integration-paths-outside-writePaths` (dispatch-plans comm-000329, previous checkpoint `b5638dd9d5d83fbcdfd08532dc7a8a4aa38b3115`). Source: integration review of reconcile comm-000327, findings INT-S7-01 (high) and INT-S7-02 (mid). Plan ID, `dependsOn: []`, wave 1, design rev 12, the S7.2 contract and every existing gate stay. This section adds work. Where earlier text conflicts with it, this section wins.

### A1. Work already done (do not redo)

The gauge-app wiring is implemented and verified at the current tree: `system.odin` `ddfad20a…`, `system_test.odin` `809bb959…`, `app_loop.odin` `416a4ead…`, `main.odin` `6a50c652…`, `usage.odin` `e5da832c…`, `design.md` `23a93181…`, `tests.md` `4276fc9f…`, and `mise.toml` `80232747…` after reconcile repair RECON-S7-R1. The gauge_app test run gave 153/153 and the design check gave 14 `exit=0` lines. Re-read each file, then compare its hash with this list and record any drift. Do not change these files except as A2 says.

### A2. INT-S7-01: put every `odin test` line in mise.toml in package-first order

- **Why.** The installed `odin dev-2026-12-nightly:709b1cf` rejects `odin test -o:none <pkg>` with "takes a package/directory as its first argument". There are 15 such lines in mise.toml, all inherited from HEAD `20e3d72` step 0b (`tmp/sysmon-cpu-mem-20261227/reconcile/head-flag-first-odin-test-lines.log`). As a result, `mise run test` fails at `test:usage-boundaries`, `verify:resident-app`, `verify:usage-scalar` and `verify:codex-quota`, and the run entries after them never start (`reconcile/test-continue-diagnostic.log`). The package-first form passes (`reconcile/usage-boundaries-argorder-diagnostic.log`).
- **Authority.** mise.toml is in `writePaths`. The session-7 amendment replaces the session-3 rule "never reorder a flag; 0b is Reconcile's" (a step-0b reference). The rule still in force is: keep every existing define and `-o:` flag. Four of the targets are the `verify:dashboard-panels` lines (HEAD lines 266, 267, 269 and 270). Argument reordering is the only change allowed there. For those four lines it replaces the earlier rule to leave `verify:dashboard-panels` untouched; every other line of that task stays byte-identical. No target is in `verify:safety`.
- **Change.**
  1. Find the targets with `grep -nE 'odin test +-' mise.toml`. They must be the 15 HEAD lines listed in the log above: HEAD lines 64, 131, 137, 138, 266, 267, 269, 270, 426, 446, 483, 507, 550, 565 and 627. In the current file, lines after HEAD 238 are shifted by +16 and lines after HEAD 303 by +17.
  2. On each line, move the package or directory token so it comes directly after `odin test`. Examples: `tests/usage_boundaries`, `odin/tray_model/replay`, `"$p/app"`, `"$p"`, `odin/usage_windows`, `odin/dashboard_scene`, `odin/dashboard_paint`, `odin/gauge_app/app`, `odin/resident_app`.
  3. Keep every other token, in its original relative order. Leave env prefixes (`FIRST_RUN_ITF=…`, `GAUGE_G2=baseline`) and wrappers (`python3 -B -c '…' odin test …`) as they are.
  4. For the helper at HEAD line 550, `odin test -o:none "$@" …`, first use grep to confirm that every caller passes the package as its first argument. Then write it as `odin test "$@" -o:none …`. If any caller does not pass the package first, record `blocked` instead of guessing.
- **Do not** add, remove or edit any flag, define, `-out:` path, test name or the `verify:sys-metrics` task, which already passes. Do not edit `odin/gauge_app/check.py`, `odin/resident_app/check.py` or `tests/settings_gesture.py`. If a remaining argument-order failure comes from one of those files, `afterGaugeApp` records it as a new blocker.

### A3. INT-S7-02: the seven verify:safety findings in odin/gauge_app

New `writePaths`, exact files only:
- `odin/gauge_app/app/dir_cache_parallel.odin`
- `odin/gauge_app/app/limits.odin`
- `odin/gauge_app/app/limits_fetch.odin`
- `odin/gauge_app/app/limits_proc.odin`
- `odin/gauge_app/app/remote_ssh.odin`
- `odin/gauge_app/worker.odin`

`.agents/odin-safety/check.py` (template commit `9e1c38a`) reports these at HEAD, before any session-7 edit:

| Site | Rule | Required change |
|---|---|---|
| `dir_cache_parallel.odin:129` (`vendor_walk_run`), `:302` (`parse_pool_worker`) | THREAD-RAW | see "THREAD-RAW pattern" |
| `limits.odin:280` (`limits_worker_loop`) | THREAD-RAW | same |
| `limits_fetch.odin:578` (`fetch_task_proc`) | THREAD-RAW | same |
| `remote_ssh.odin:320` (`remote_worker_loop`) | THREAD-RAW | same |
| `odin/gauge_app/worker.odin:276` (`worker_loop`) | THREAD-RAW | same |
| `limits_proc.odin:275` (`run_cmd_exit`, `return buf[:]`) | SHORT-SLICE | see "SHORT-SLICE" |

- **THREAD-RAW pattern** (copy `.agents/odin-safety/GUIDE.md` lines 37–40):
  - Change `thread.create_and_start_with_data(x, fn, …)` to `thread.create_and_start_with_poly_data(x, fn, …)`.
  - Change the thread proc's parameter from `rawptr` to the concrete pointer type it already casts to inside its body, and remove that cast.
  - Read `core:thread` in the installed toolchain for the exact `create_and_start_with_poly_data` parameter list (init_context, priority, self_cleanup, name). Keep the existing priority, self_cleanup and thread name arguments where the API supports them. If the name argument has no poly equivalent, record that in `L/progress.md` and drop only the name.
  - The direct calls `vendor_walk_run(&tasks[i])` and `vendor_walk_run(&tasks[last_active])` (`dir_cache_parallel.odin:131,136`), `parse_pool_worker(&pool)` (`:304`) and `fetch_task_proc(&tasks[i])` (`limits_fetch.odin:576,582`) must still compile unchanged.
  - Where the data argument contains `&` (`&tasks[i]`, `&pool`), check.py then raises THREAD-PTR. On the same line, or up to three lines above, add a true `// lifetime: <owner> outlives the thread: <where it is joined>` comment. Name the actual join site, for example "tasks lives in this proc's frame until the join loop below".
  - Do not change thread counts, join order, locking, allocation, the inline fallback or the error handling. Do not use `// safety:` to silence THREAD-RAW.
- **SHORT-SLICE** (`run_cmd_exit` success path): return an exact-size copy of `buf[:]`, allocated with the same allocator `a`, and `delete(buf)` before returning. If the copy fails to allocate, delete `buf` and return `nil` with `Sync_Exit{end = .Not_Started, code = -1}`. Leave the signature and every caller unchanged. `run_cmd_bounded` keeps calling `delete(out, a)`.
- **Not authorized:** `odin/tray_host/consumer/main.odin:63` (DEFER-RESULT). The session-7 intake declares `odin/tray_host` read-only. This file is scope amendment **A-S7-1** (`approved: false`, user-QA Q7 in `design-docs/user-qa/system-monitor-defaults.md`). Never edit it while `scopeAmendment.approved != true`. If it is approved later, a checkpoint amendment adds the file to `writePaths`. The fix is then to make a failed `th.invalidate` set the returned exit code without assigning `code` inside a defer.

### A4. Tests and verification added (foreground; full logs under L; binaries under G)

Keep S0, S1 and commands 1–13. Re-run commands 1, 2, 3, 4, 7 and 9–13 after the edits. Re-run command 6 only if `.riela/design-check` changed, which it must not. Add:

- 14. `grep -cE 'odin test +-' mise.toml` → `0` (`L/argorder-audit.log`). The N0 command still prints `N0`. `grep -c -- "-define:ODIN_TEST_INLINE=true" mise.toml` equals `I0`. `git diff -U0 HEAD -- mise.toml` shows only argument reordering on the A2 lines, plus the existing `verify:sys-metrics` additions.
- 15. `env -u ODIN_CHECK_RELEASE odin test tests/usage_boundaries -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/usage-boundaries` → exit 0 (`L/usage-boundaries.log`).
- 16. `odin check odin/gauge_app -no-entry-point -vet -custom-attribute:raven_checked,raven_wrap` → exit 0 (`L/odin_check_gauge.log`).
- 17. `env -u ODIN_CHECK_RELEASE odin test odin/gauge_app -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_pkg_test` → exit 0, all tests passing (`L/gauge_pkg_test.log`). This covers `worker.odin`.
- 18. Command 2, the `odin/gauge_app/app` run with INLINE and THREADS, → exit 0 with at least 153 tests passing, which covers the dir_cache, limits, limits_fetch and remote_ssh tests (`L/gauge_app_test-a1.log`).
- 19. `python3 -B .agents/odin-safety/check.py odin/gauge_app/app/dir_cache_parallel.odin odin/gauge_app/app/limits.odin odin/gauge_app/app/limits_fetch.odin odin/gauge_app/app/limits_proc.odin odin/gauge_app/app/remote_ssh.odin odin/gauge_app/worker.odin odin/gauge_app/app/system.odin odin/gauge_app/app/system_test.odin odin/gauge_app/app/main.odin odin/gauge_app/app/app_loop.odin odin/gauge_app/app/usage.odin` → exit 0 with no findings (`L/safety-a1.log`).
- 20. `python3 -B .agents/odin-safety/check.py` (repo-wide, read-only) → exactly one finding, `odin/tray_host/consumer/main.odin:63: DEFER-RESULT`, while A-S7-1 is unapproved (`L/safety-repo-a1.log`). Any other finding is yours to fix if it is in `writePaths`; otherwise record it as a blocker.
- 21. `wc -l` on every edited `.odin` file → each < 1000.

Record the before and after `shasum -a 256` of every edited file in `L/progress.md`.

### A5. Post-plan gate and Step 8 (workflow, not the worker)

`afterGaugeApp` keeps its order.
- Step 1 (`mise run verify:safety`) passes only with exit 0. That requires Q7 option (a) to be approved and applied. Under option (b), step 1 passes only when the `check.py` findings are exactly the waived line, and `python3 -B .agents/odin-safety/test_check.py`, `odin check src -vet-nil-deref -vet-uninitialized -vet-atomic-access` and the safety examples command from mise.toml each exit 0 when run separately.
- Step 5 (`mise run test`) must exit 0 after A2.
- Until Q7 is answered, Step 8 does not start.

### A6. Done criteria (added)

- A2: command 14 prints 0, command 15 exits 0, and N0 and the INLINE count are unchanged.
- A3: commands 16–19 exit 0, and command 20 shows only the tray_host line.
- `odin/tray_host/**` is unchanged (`git diff --quiet HEAD -- odin/tray_host`). Round 2 B4 relaxes this only when Q7 records Answer (a).
- Nothing outside the amended `writePaths` changed and nothing is staged.
- `L/progress.md` records hashes and every command with its exit status and log path.

## Amendment 2026-12-27 (integration-paths-outside-writePaths, round 2)

This is the last amendment round (2 of 2). The previous checkpoint is `797f101`. Integration review r2 found four blockers. All of them are pre-existing, sit outside the round-1 `writePaths`, and none comes from gauge_app changes. Evidence is under `tmp/sysmon-cpu-mem-20261227/reconcile/` (`test-r2.log`, `test-continue-r2.log`, `test-remaining-r2/`, `verify-safety-r2.log`). The A1–A3 work is done and accepted by test-integrity and adversarial review (153/153, 86/86, 2/2, safety 0 findings in the owned files). Do not redo it.

### B0. Authority

- **A-S7-2** (Opus author decision, test infrastructure only, recorded in user-QA Q8, which the user may veto) authorizes exactly these files: `odin/resident_app/system_test.odin`, `odin/dashboard_scene/check.py`, `odin/dashboard_paint/check.py` and `odin/tray_model/check.py`. No runtime `.odin` source in `resident_app`, `tray_model`, `dashboard_scene` or `dashboard_paint` may change.
- **A-S7-1** stays `approved:false`. `odin/tray_host/consumer/main.odin` is owned conditionally (B4).
- Never weaken a test or a negative control. Never delete or skip a test, control, stage or assertion.

### B1. INT-S7-R2-01: order-dependent `resident_app.system_click_routed_before_correction`

- **Symptom.** In the full 137-test `-debug` list (from `odin/resident_app/check.py`, stage `test-app-debug`), the assertions at `system_test.odin:160-161` fail on 3 of 3 runs. The test passes alone (`resident-click-debug-r2-{1,2,3}.log`, `resident-click-onone-r2.log`).
- **Context.** The test drives the real tray host: `si.begin_accessory`, `th.init(h,7)`, `th.update`, `th.attach`, then `th.fixture_perform_id(h, th.fixture_published_id("Refresh"))`. It then runs one `ordinary_turn` and expects exactly the stages Poll then Correct and one intent. A likely cause is native host or fixture state left behind by an earlier test, such as a queued action or a stale published id, so that the turn sees an extra intent or a different stage order. This is unconfirmed.
- **Suite and flags (mirror `check.py` stage `test-app-debug`).** The failing stage runs only `suites["app"]` (`odin/resident_app/check.py:924`): every `@(test)` proc in the sorted `odin/resident_app/*_test.odin` files, excluding `native_smoke_test.odin`, `dashboard_surface_live_test.odin` and `settings_geometry_replay_test.odin`, which leaves 137 names. `proposal_fixture_darwin.odin` is outside the glob. The list is passed through `-define:ODIN_TEST_NAMES` with `TEST_FLAGS` (`check.py:53-59`: INLINE=true, THREADS=1, TRACK_MEMORY=true, FAIL_ON_BAD_MEMORY=true) and `VET` (`check.py:68`). Build the list once with manifest command 22(a) into `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/resident-app-names.txt` (asserting 137 entries). Every B1 run uses that file or a subset of it, with exactly those flags. Never run the whole package without `ODIN_TEST_NAMES`: that runs 143 procs, including the opt-in native-smoke and protected `dashboard_surface_live_test.odin` fixtures.
- **Steps.**
  0. Baseline before any edit: run manifest command 22(b) once. It must fail at `system_test.odin:160-161`, matching `test-r2.log:282-304` (`L/resident-full-b1-baseline.log`). If it passes, record `INT-S7-R2-01 not reproduced` and make no B1 edit.
  1. Bisect with subsets of `resident-app-names.txt` in file order, always ending with `resident_app.system_click_routed_before_correction`, using the 22(b) flags (`-debug`, INLINE=true, THREADS=1, TRACK_MEMORY=true, FAIL_ON_BAD_MEMORY=true). Halve the predecessor prefix until you reach the shortest failing pair. Record each run.
  2. Fix it only inside `system_test.odin`, with test-local setup. For example, before `fixture_perform_id`, drain or discard host intents that already exist, using existing public `th` or resident_app calls already used by other tests. Imitate how neighbouring tests in this file set up and tear down. Do not change the assertions at the old lines 160-161. Do not add sleeps.
  3. If the leak can only be fixed in a non-test file, such as a missing cleanup in `tray_host` or resident_app runtime, do not edit it. Record `blocked: INT-S7-R2-01 needs <file>` with the bisect logs.
- **Tests.** Before the edit, the full `resident-app-names.txt` list with the 22(b) flags fails (baseline). After the edit, the same list gives `Finished 137 tests` with `system_click_routed_before_correction` Successful on 3 consecutive `-debug` runs (command 22(d)) and 1 `-o:none` run (command 23). The bisect pair, run with the same flags, passes. The test count is unchanged.

### B2. INT-S7-R2-02: control trees miss `sys_metrics`

- `odin/dashboard_scene/scene.odin:16` has imported `"../sys_metrics"` since `2406274`. The control-tree builders only symlink `usage_windows` and `vendor`: `odin/dashboard_scene/check.py:186-194` `make_ctl_tree` (usage_windows symlink at line 193) and `odin/dashboard_paint/check.py:286-292` (line 290).
- **Change.** In each builder, add exactly one line directly after the `usage_windows` symlink: `(base / "odin" / "sys_metrics").symlink_to(ROOT / "odin" / "sys_metrics")`. Change nothing else. Do not alter mutations, expectations or stage lists.
- **Pitfall.** The symlink must point to the real `odin/sys_metrics` so that `../sys_metrics` resolves from the copied package at the same depth. Do not copy the directory.

### B3. INT-S7-R2-03: stale `credit-source-swap` anchor

- `odin/tray_model/check.py:186-189` mutates `project.odin` with the old string `case 10: pk, which = .Claude, 2\n\tcase 11: pk, which = .Codex, 2`. That text has not existed since `820c9c0`. The credit sources now live in the table at `odin/tray_model/project.odin:189-190`: Claude `{"credit","Credit",10,2}` and Codex `{"credit","Credit",11,2}`.
- **Change.** Replace only the tuple's old and new strings. old is a span that occurs exactly once in `project.odin` and contains both credit entries. new is the same span with chart ids 10 and 11 swapped. Keep the file name `"project.odin"`, the trace `hiddenCreditUpdateRun` and the expected regex.
- **Pitfall.** A bare `{"credit","Credit",10,2}` may not be unique, so check with `grep -cF`. The control must still be effective: after the mutation the directed trace must fail with the expected observable-strip message. Do not edit `project.odin`.

### B4. INT-S7-R2-00: `odin/tray_host/consumer/main.odin:63` DEFER-RESULT (conditional)

- Read Q7 in `design-docs/user-qa/system-monitor-defaults.md`.
- **No recorded Answer, or Answer (b).** Make no edit. `git diff --quiet HEAD -- odin/tray_host` must exit 0. The workflow handles (b) through the waiver, using the r2 sub-step evidence.
- **Answer (a).** Make the exit code a named result that is assigned outside the `defer`, so that a failed `th.invalidate` changes it without a defer assignment. Then run `python3 -B .agents/odin-safety/check.py` (0 findings) and `odin check odin/tray_host/consumer -vet -custom-attribute:raven_checked,raven_wrap` (exit 0).

### B5. Verification (manifest commands 22–29, foreground, logs under L, binaries under G)

Re-run 2, 16, 17 and 19. Then run:
- 22: (a) build `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/resident-app-names.txt`, asserting 137 names; (b) the `test-app-debug` mirror is `odin test odin/resident_app … -debug -define:ODIN_TEST_NAMES=$(cat …/resident-app-names.txt)` with INLINE, THREADS=1, `ODIN_TEST_TRACK_MEMORY=true`, FAIL_ON_BAD_MEMORY and the `check.py` VET flags; (c) a baseline run fails before the edit; (d) 3 runs after the edit, each exit 0 with `Finished 137 tests`.
- 23: the same name list and flags with `-o:none` → exit 0 and `Finished 137 tests`.
- 24: the resident_app diff is limited to `system_test.odin`, the test count is unchanged, and the assertions are byte-identical.
- 25: `py_compile` on the three drivers exits 0.
- 26: the driver diff is exactly one symlink line per file.
- 27: the new anchor occurs exactly once, and only the tuple strings changed.
- 28: the tray_host condition holds.
- 29: `check.py` on `system_test.odin` reports 0 findings.

The worker never runs `mise run`, `.raven/raven` or package `check.py` drivers. `afterGaugeApp` (Reconcile) runs `mise run verify:resident-app`, `verify:dashboard-panels`, `verify:dashboard-paint` and `verify:tray-model` through `mise run test`.

### B6. Done criteria

- B1–B4 acceptance criteria in the manifest are met.
- `afterGaugeApp` step 5 (`mise run test`) exits 0.
- `afterGaugeApp` step 1 passes under Q7 (a), or under the Q7 (b) waiver.
- If Q7 is still unanswered, Step 8 does not start, and the workflow reports Q7 as the single remaining user decision.
