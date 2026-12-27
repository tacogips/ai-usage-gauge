# Implementation Plan: `plan-sysmon-gauge-app`

- **planId**: `plan-sysmon-gauge-app`
- **planPath**: `impl-plans/active/plan-sysmon-gauge-app.md`
- **wave / dependsOn**: wave 3, `["plan-sysmon-resident-contract", "plan-sysmon-darwin-sampler", "plan-sysmon-panel-order", "plan-sysmon-core"]`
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
  - `impl-plans/progress/plan-sysmon-gauge-app.md`
- **sharedPaths**: `[]`
- **sharedPathNotes**:
  - `mise.toml`: add a `verify:sys-metrics` task and add it to `[tasks.test].run`. Leave the `verify:dashboard-panels` edit from `plan-sysmon-panel-order` untouched.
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

1. `odin check odin/gauge_app/app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon/gauge_app_test` → exit 0.
3. `mise run verify:sys-metrics` → exit 0.
4. `mise run verify:check-modes` → exit 0.
Commands 1–3 compile `odin/resident_app`, which wave-3 sibling `plan-sysmon-resident-app` is editing. Apply README rule 9: if every diagnostic points into that plan's files, record `blocked-by-sibling plan-sysmon-resident-app` with the log path, do not edit those files, and re-run after the wave joins.

5. `python3 -B .agents/odin-safety/check.py odin/gauge_app/app/system.odin odin/gauge_app/app/system_test.odin odin/gauge_app/app/main.odin odin/gauge_app/app/app_loop.odin odin/gauge_app/app/usage.odin` → exit 0. The repo-wide check runs at reconcile.
6. Design-check replay (unchanged sources; confirms the reviewed cadence model). Run the §12 script of `design-docs/specs/design-system-monitor.md` verbatim from the repo root → exit 0. `.raven/design-check/sysmon-status.txt` must show `exit=0` for all six commands, and `sysmon-test.log` must list 10 passing tests.
7. `wc -l odin/gauge_app/app/main.odin odin/gauge_app/app/app_loop.odin odin/gauge_app/app/system.odin` → each < 1000.

## 9. Done criteria

- §3 names are exact.
- Commands 1–7 pass, with logs under `.raven/sysmon/plan-sysmon-gauge-app/` and `.raven/design-check/`.
- `mise run test` includes `verify:sys-metrics`.
- The progress log is complete.
