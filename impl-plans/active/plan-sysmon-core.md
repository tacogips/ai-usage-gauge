# Implementation Plan: `plan-sysmon-core`

- **planId**: `plan-sysmon-core`
- **planPath**: `impl-plans/active/plan-sysmon-core.md`
- **wave / dependsOn**: wave 1, `[]`
- **designReference**: `design-docs/specs/design-system-monitor.md` §2, §3, §10 ("sys_metrics" bullets), §12
- **writePaths**:
  - `odin/sys_metrics/sys_metrics.odin`
  - `odin/sys_metrics/cpu.odin`
  - `odin/sys_metrics/mem.odin`
  - `odin/sys_metrics/history.odin`
  - `odin/sys_metrics/sys_metrics_test.odin`
  - `odin/sys_metrics/design.md`
  - `odin/sys_metrics/tests.md`
  - `impl-plans/progress/plan-sysmon-core.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-core` (artifact root; amendment round 1)
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-core"]` (session 3: archive-only; only the Reconcile recheck writes here). The external generated root `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-core` is not an artifact root because `.raven` resolves outside the working directory (README rule 3, plan-contract-validate round 1).
- **Session 3 status**: committed in HEAD `2406274` and integration-reviewed. This is an archive-only accepted dependency, never dispatched. See the end-of-file amendment.
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Create the new headless package `odin/sys_metrics` (`package sys_metrics`). It holds all deterministic CPU and memory math and the 60-second history window. It does no I/O, reads no clock (time is a parameter), does not allocate, and imports only `base:` and `core:`.

Three later plans depend on its exact public shapes, pinned in §3:
- `plan-sysmon-darwin-sampler` fills `Raw`;
- `plan-sysmon-dashboard-panel` reads `Frame`;
- `plan-sysmon-resident-contract`, `plan-sysmon-resident-app` and `plan-sysmon-gauge-app` carry `Frame`.

## 2. Non-goals and forbidden edits

- No darwin code. `odin/sys_metrics/darwin/` belongs to `plan-sysmon-darwin-sampler`, so do not create that directory.
- No imports of `vendor/gekko`, other `odin/*` packages or `core:sys/*`.
- No dynamic arrays, maps, allocators or `context.allocator` use.
- No wall clock and no `time.now()`.
- Do not edit `mise.toml`. The test task is wired by `plan-sysmon-gauge-app`.

## 3. Public contract (exact names and shapes; other plans depend on them)

Constants, in `sys_metrics.odin`:
`MAX_CORES :: 128`, `HISTORY :: 60`, `WINDOW_NS :: i64(60_000_000_000)`, `INTERVAL_NS :: i64(1_000_000_000)`, `MAX_DELTA_GAP_NS :: i64(2_500_000_000)`, `WRAP_GUARD :: u32(1) << 31`, `MEM_MAX :: u64(1) << 50`.

Types, all plain fixed-size structs as in design §3:
- `Core_Ticks{user, system, idle, nice: u32}`
- `Vm_Pages{active, wire, purgeable, compressor, external, internal: u64}`
- `Raw{now_ns: i64, ncores: u32, cores: [MAX_CORES]Core_Ticks, cpu_ok: bool, vm: Vm_Pages, page_size: u64, mem_total: u64, vm_ok, mem_ok: bool, swap_used, swap_total: u64, swap_ok: bool}`
- `Cpu{present: bool, busy, user, system, nice, idle: u16, ncores: u16, core: [MAX_CORES]u16, core_present: [MAX_CORES]bool}`. Values are permille.
- `Mem{present: bool, total, used, available, app, active, wired, compressed, cached: u64, swap_present: bool, swap_used, swap_total: u64}`. Values are bytes.
- `Point{at_ns: i64, cpu_present: bool, busy, user, system, nice, idle: u16, mem_present: bool, mem_used, mem_total: u64}`
- `History{points: [HISTORY]Point, head, count: u8}`
- `Delta_State{has_prev: bool, prev_ns: i64, ncores: u32, prev: [MAX_CORES]Core_Ticks}`
- `Frame{seq: u64, now_ns: i64, cpu: Cpu, mem: Mem, history: History}`

Procedures:
- `cpu_step :: proc(st: ^Delta_State, raw: ^Raw) -> Cpu` (cpu.odin)
- `cpu_reset :: proc(st: ^Delta_State)`: sets only `has_prev = false` (cpu.odin)
- `mem_build :: proc(raw: ^Raw) -> Mem` (mem.odin)
- `history_expire :: proc(h: ^History, now_ns: i64)`, `history_record :: proc(h: ^History, p: Point)`, `history_at :: proc(h: ^History, i: int) -> Point` (oldest to newest; precondition `0 <= i < count`, asserted) (history.odin)
- `point_of :: proc(now_ns: i64, cpu: ^Cpu, mem: ^Mem) -> Point` (history.odin)
- `frame_build :: proc(seq: u64, now_ns: i64, cpu: ^Cpu, mem: ^Mem, h: ^History) -> Frame`: copy only (history.odin)
- `permille :: proc(x, total: u64) -> u16`, i.e. `(2000*x + total) / (2*total)`. Precondition `total > 0` and `x <= total`. Compute in `u128` or use a proven bound so `2000*x` cannot overflow `u64` (cpu.odin).

## 4. Behavior rules (design §3; each needs a test)

**CPU** (`cpu_step`), applied in this order:
1. If `!raw.cpu_ok`, `raw.ncores == 0` or `raw.ncores > MAX_CORES`: return absent and set `st.has_prev = false`.
2. If `!st.has_prev`, `raw.ncores != st.ncores`, or `raw.now_ns - st.prev_ns > MAX_DELTA_GAP_NS`: store the counters, `ncores` and `prev_ns`, set `has_prev = true`, and return absent.
3. Compute `d = cur - prev` per state using wrapping `u32` subtraction. Odin `u32` subtraction wraps; do not convert to signed first. If any `d > WRAP_GUARD`: store the counters as a new baseline and return absent.
4. Per core, `busy = user + system + nice` and `total = busy + idle`, both in `u64`.
   - A core with `total == 0` gets `core_present[k] = false`.
   - The overall values sum the present cores only. If no core is present, return absent.
5. Compute permille for `busy`, `user`, `system`, `nice`, `idle` and each `core[k]` with `permille()`. The parts are rounded independently.
6. Always store the counters and `prev_ns` (steps 2, 3 and 5).

**Memory** (`mem_build`):
- Return absent if `!vm_ok`, `!mem_ok`, `page_size == 0`, `mem_total == 0` or `mem_total > MEM_MAX`.
- Convert pages to bytes with checked multiplication (`u128` intermediate, or an overflow check before multiplying). Any overflow returns absent.
- `app = sat_sub(internal, purgeable)`, `cached = external + purgeable` (checked), `used = min(total, app + wired + compressed)` (checked addition), `available = total - used`.
- Swap: present iff `swap_ok && swap_used <= swap_total && swap_total <= MEM_MAX`. Otherwise `swap_present = false` and both values are 0. Swap absence never clears `present`.

**History**:
- `history_expire` pops from the oldest end while `now_ns - at_ns >= WINDOW_NS`.
- `history_record(h, p)` calls `history_expire(h, p.at_ns)`, then pushes. It evicts the oldest point only when `count == HISTORY`.
- Ring indexing uses `head` (oldest) and `count`. `history_at(h, i)` returns `points[(head + i) % HISTORY]`.

## 5. Patterns to imitate

- Pure headless package layout and doc style: `odin/usage_windows` (pure; `base`/`core` only).
- Allocation-free fixed arrays: `odin/resident_app/policy/transition.odin` (no imports, value semantics).
- Test style (`@(test)` procs, `testing.expect`, table-driven): `odin/usage_windows/*_test.odin`.

## 6. Pitfalls

- Do not compute a delta as `i64(cur) - i64(prev)`, which breaks the single-wrap case. Use wrapping `u32` subtraction.
- The rebaseline in step 3 must also update `prev_ns`. Otherwise the next sample would be judged against an old timestamp.
- `permille` on `busy == total` must give exactly 1000. Never divide by 0.
- `cpu_reset` must not clear `prev`, `ncores` or `prev_ns`. Tests compare those fields.
- `history_expire` uses `>=` at the 60 s boundary: a point aged exactly 60 s is dropped.
- `Frame` is about 3.9 KiB. Pass it by pointer in the API and copy by value only in `frame_build`.

## 7. Tests (`sys_metrics_test.odin`): situation → expected

- prev user `0xFFFF_FFFD`, +7 user, +3 idle, 1 s later → `present`, busy 700, user 700, idle 300.
- one state delta > 2^31 → absent; the next normal sample (+1 busy, +1 idle) → 500.
- all-zero delta → absent; the second identical sample → still absent, `has_prev` true.
- ncores 1 → 2 → absent, `st.ncores == 2`.
- `ncores = 129` → absent and `has_prev == false`; `cpu_ok = false` → absent.
- gap 2.6 s → absent (rebaseline); gap exactly 2.5 s with a valid delta → present.
- baseline, then `cpu_reset`, then a sample 1 s later → absent; the next sample → exact value. After `cpu_reset`, `prev`, `ncores` and `prev_ns` are unchanged.
- rounding: `permille(1,2000) == 1` (0.5 rounds up), `permille(1,2001) == 0`, `permille(3,2000) == 2` (1.5 rounds up), `permille(n,n) == 1000`.
- nice 6, idle 4 → busy 600, nice 600, user 0, system 0, idle 400.
- per-core: 2 cores, one with total 0 → `core_present = {false, true}`; the overall value uses only core 1.
- memory: `used + available == total` for several vectors; purgeable > internal → app 0; a page count × page size overflow → absent; invalid swap (used > total) → `swap_present = false` with `present` true; swap 0/0 with `swap_ok` → present.
- history: 61 samples at 1 s spacing (t = 1..61 s) → count 60, oldest `at_ns` = 2 s, age 59 s at t = 61 s.
- history: samples at 1 s and 2 s, then 5 s (3 s gap) → count 3, the 5 s point is present, ages are by elapsed time.
- history: 30 samples, then one at +120 s → count 1.
- history: at 1 s spacing, a push never removes a point with `now - at < 60 s`. Assert this over 200 samples.
- `frame_build` copies: changing the source history afterwards does not change the frame.

## 8. Verification (run from the repo root, foreground; record the exit code and log path)

`G` = `.raven/sysmon-cpu-mem-20261227/plan-sysmon-core` (binaries) and `L` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-core` (logs). Reconcile step 0a creates both.

1. `odin check odin/sys_metrics -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/sys_metrics -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-core/sys_metrics_test` → exit 0, every test passes, no leak report.
3. Plan-local dependency closure (README rule 10): tag `core`, package `odin/sys_metrics`, no collection flags, rules `+odin/sys_metrics` → exit 0 and `ok`. This shows the closure is `base`/`core` plus `odin/sys_metrics` only, with no `vendor/gekko`. The Raven `deps.py` form (`mise run build:port-raven`, then `.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/sys_metrics --attribute raven_checked --attribute raven_wrap --forbid vendor/gekko`) writes under `.raven/`, so it runs only in the Reconcile stage.
4. `python3 -B .agents/odin-safety/check.py odin/sys_metrics/sys_metrics.odin odin/sys_metrics/cpu.odin odin/sys_metrics/mem.odin odin/sys_metrics/history.odin odin/sys_metrics/sys_metrics_test.odin` → exit 0. This is the scoped safety check; the repo-wide check runs at reconcile (README rule 7).
5. `wc -l odin/sys_metrics/*.odin` → every file < 1000 lines.

## 9. Done criteria

- All source files in `writePaths` exist, and the public names in §3 match exactly (grep for each signature).
- Commands 1–5 exit 0, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-core/`.
- `design.md` documents the contract and the rules in §4. `tests.md` lists every test in §7.
- The progress log is complete.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Blocker**: wave 1 dispatched this plan with `artifactRoots: []`. Its required test wrote `.raven/sysmon/sys_metrics_test`, and `mise run build:port-raven` wrote `.raven/raven`. The worker stopped before any edit.
- **Decision**:
  - The plan now declares one bounded artifact root, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-core`. It is in `writePaths` and is the only `artifactRoots` entry. It lies inside no source path and is not shared.
  - The test binary and all logs now go there.
  - The `build:port-raven` + `deps.py` gate, which writes into the shared `.raven` Raven home, has moved to the README Reconcile stage (after wave 1).
  - It is replaced per plan by the README rule 10 dependency export, which writes only under `R`.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and all tests.
- **Resume criterion met**: every generated output of the per-plan commands lands under the declared artifact root, and nothing writes to `.raven/`.

## Amendment 2026-12-27 (session 3, design revision 8): archive-only

- Committed in HEAD `2406274` (4/4 tests, integration review accepted). The plan is not dispatched and not reimplemented.
- Reconcile step 0c (before wave 1, again after wave 3) runs §8 commands 1–2 with binaries in `.raven/sysmon-cpu-mem-20261227/plan-sysmon-core/` and logs in `tmp/sysmon-cpu-mem-20261227/plan-sysmon-core/`. Both roots are prepared by step 0a. The exact commands are in the dispatch JSON `acceptedDependencies`.
- The `deps.py` gate `sys_metrics` (`--forbid-tests-under odin --forbid vendor/gekko --forbid odin/sys_metrics/darwin`, README R3) runs after wave 1.
- At Step 8 the workflow `plan-archive` node moves this file to `impl-plans/completed/`.
