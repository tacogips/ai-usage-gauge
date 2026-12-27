# Design: Realtime CPU and Memory Monitor (menu bar, popover, dashboard)

Revision 4. Revision 3 (accepted by Step 3 review comm-000008) addressed SYS-DES-01 … SYS-DES-06; see §14. Revision 4 adds the AI-usage menu bar remaining-rate change (§8.4), raises the system label limit to 128 bytes (§8.2), and fixes the evidence root and AppKit test flags in the verification policy (§10); see §15. Revision 5 (session 3) keeps every revision-4 decision. It adds the per-chart remaining-rate rule including chart 5 / observed index 4 (Gemini 5h) (§8.4.1, §12.2), fixes the `resident_app` test invocation (§10), and records the session-3 plan topology and archive step (§11); see §16. Revision 7 resolves the open parts of SYS-DES-11 … SYS-DES-13 from review comm-000108: mode alignment and recovery for `depends` failures, full `deps.py` commands, and archive-only root preparation; see §18. Revision 8 completes SYS-DES-11 from review comm-000110: unoptimized-mode alignment for every `odin test` reached by a required Reconcile gate, including `dashboard_scene` and `tray_model/replay`, with no new AppKit defines; see §19. Revision 6 resolves Step 3 findings SYS-DES-11 … SYS-DES-14: aggregate AppKit flags and native stages, explicit `deps.py` production gates, split `.raven`/`tmp` output roots, and bounded memory-bar segments (§9.2.1, §10, §11, §12.3); see §17. Revision 9 (session 4) keeps every revision-8 decision. It records the HEAD `820c9c0` baseline, which has 9 committed plans and 2 remaining. It runs `plan-sysmon-resident-app` before `plan-sysmon-gauge-app` because `gauge_app/app` imports `resident_app`, lists the rechecks for the four newly committed plans, and fixes the archive set; see §20. Revision 10 resolves Step 3 findings SYS-DES-S4-01 … S4-04 from comm-000169. It assigns the session-4 topology handoff to Step 4, requires `demand_prev` to be recorded on every turn path, keeps per-source readings after a partial sampler error, and gives `do_correct` package visibility. It also adds the turn-level design check §20.1 (§5, §8.3, §20). Revision 11 resolves SYS-DES-S4-01 and S4-05 from comm-000171. The Step 4 handoff now binds the manifest's final Reconcile and Step 8 archive to gauge-app wave 2 and checks this with `jq`, and the Quint turn-model assignments are grouped (§20.1). Revision 12 (session 5) keeps every revision-11 rule. It replaces `plan-sysmon-resident-app` with two parallel wave-1 plans that write disjoint files, `plan-sysmon-resident-runtime` (1A) and `plan-sysmon-resident-settings` (1B), with gauge-app as wave 2. It gives the idle bound the effective demand `demand && sampler_ok`, puts `#+test` first in `system_ids_test.odin`, and sets the 15-file archive. The four extra Settings files, including `PANEL_MAX_LABELS` 72, form scope amendment A-S5-1, which needs approval before 1B is dispatched. Round 2 resolves SYS-DES-S5-01 … S5-04 from comm-000201. Round 3 (comm-000203) adds the progress policy and per-worker attribution. Round 4 (comm-000205) replaces the joined-tree gate with a digest-based capture and check that covers evidence files, removals and baseline content. Round 5 (comm-000207) fixes the session-5 Reconcile order: 0a, self-test and capture come before either dispatch, and the joined-tree check comes before 0b and 0c; see §21.

## 1. Context and baseline

- **Issue reference (revision 5)**: `workflowInput` of execution `opus-terra-design-and-implement-review-loop-session-3` (`workflowMode: issue-resolution`). No GitHub issue URL or number was supplied. Title: "Finish remaining sysmon plans (tray-model, dashboard-panel, tray-host, resident-app, gauge-app) and menu bar remaining-rate fix". Five plans are committed and are only archived: `plan-sysmon-policy-guard` and `plan-sysmon-panel-order` (HEAD~1 `350bb50`), plus `plan-sysmon-core`, `plan-sysmon-darwin-sampler` and `plan-sysmon-resident-contract` (HEAD `2406274`).
- **HEAD `2406274` scaffolding (baseline for revision 5)**:
  - `tray_model`: `System_Input`, `system_input_valid`, `add_system_rows`, `SLOT_ENTRIES 67` and `SYSTEM_LABEL_MAX 128` exist. The strip side (`system_key`, procedural masks, `STRIP_MAX_W 3890`) does not exist yet; `pixels.odin` still has `STRIP_MAX_W :: 3682`.
  - `chart_fraction` still drives the strip at `project.odin:440/553`. `project.odin` has 979 lines.
  - `dashboard_scene`: `set_system`, `system_toggle_count`, `Sys_Hover_Kind`, the `Scene` fields and the 60-column graphs exist. Per-core bars, the memory breakdown, hover hit-testing and tooltips do not exist yet.
  - `tray_host` (`STRIP_MAX_W 1841`, `MAX_ROWS 64`), `resident_app/system.odin` and `gauge_app/app/system.odin` are not started.
- **Issue reference (revision 4)**: `local:no-github-issue`, the `workflowInput` of execution `opus-terra-design-and-implement-review-loop-session-2` (`workflowMode: issue-resolution`). Title: "Complete realtime CPU/memory monitor (remaining sysmon plans) and fix menu bar icon percentage to show remaining rate". `plan-sysmon-policy-guard` and `plan-sysmon-panel-order` are already in HEAD `350bb50`. They are checked for integration and archived, not reimplemented.
- **Issue reference (revisions 1–3)**: `workflowInput` (`workflowMode: issue-resolution`). No issue URL or number was supplied. Title: "Add realtime CPU and memory usage monitoring to menu bar icon, popover, and dashboard (btm-inspired)".
- **Baseline checked**: `design-docs/specs/design-odin-audit-resolution.md` keeps its package-boundary, quad-budget, pump-timeout, tray-generation and settings-record rules. `design-docs/user-qa/codex-quota-policy.md` is unrelated. Per-package contracts read: `odin/tray_model/design.md`, `odin/tray_host/design.md`, `odin/resident_app/design.md` + `ownership.md`, `odin/dashboard_scene/design.md` + `panel_order/design.md`, `odin/gauge_app/design.md`. None covers system resources. This dedicated document exists because the feature adds a package and touches seven existing ones. Per-package `design.md`/`tests.md` files receive only the deltas named here during implementation.
- **Scope**:
  - Sampling about once per second on macOS. CPU: overall busy, user, system, nice and idle, plus per core. Memory: used, total, available, app, active, wired, compressed, cached files. Swap: used and total.
  - Four surfaces: menu bar strip, stay-open popover rows, a dashboard System panel, and Settings → Menu bar toggles.
  - Revision 4: the AI-usage strip items (provider quota windows, credit accounts, Budget) show the **remaining** percentage, which matches the dropdown gauge rows (§8.4). The CPU and Memory strip items keep showing utilization.
- **Out of scope**: per-process lists, network, disk, GPU, temperature, non-darwin samplers, persisted history, Gekko changes, and edits to the six preserved chromeless-window files (§11).

## 2. Package boundaries and data flow

| Package | Role | Allowed imports (production) |
|---|---|---|
| `odin/sys_metrics` (new, headless) | Pure types, tick-delta math, memory derivation, time-windowed history, `Frame` assembly | `base`, `core` only |
| `odin/sys_metrics/darwin` (new, `#+build darwin`) | `Sampler`: Mach `host_processor_info`, `host_statistics64` (revision-1 layout, §4), `host_page_size`, `sysctlbyname("hw.memsize")`, `sysctlbyname("vm.swapusage")`, `clock_gettime(CLOCK_MONOTONIC)`. Uses a file-private `foreign import "system:System"` block, following `vendor/gekko/gputest/sample.odin` | `../` (`sys_metrics`), `core:sys/posix` |
| `odin/tray_model` | New plain `System_Input` field on `Input`; strip items and popover rows | unchanged (`base`, `core`, `usage_windows`); does **not** import `sys_metrics` |
| `odin/tray_host` | Publishes the new rows; capacity constants | unchanged |
| `odin/dashboard_scene` (+ `panel_order`, `state`) | `.System` panel: layout, rendering, hover, `set_system` | adds `../sys_metrics` (headless) |
| `odin/resident_app` | Carries frames from `Input` to the tray (system correction) and to the scene; Settings IDs, bounds and labels; new file `system.odin` | adds `../sys_metrics` |
| `odin/gauge_app/app` | Owns the `Sampler`, demand, cadence, the `system-monitor-v1` record and Settings routing; new file `system.odin` | adds `../../sys_metrics`, `../../sys_metrics/darwin` |

Data flow runs entirely on the main thread. There is no new thread, lock or atomic.

```
gauge_app/app app_next (each ordinary turn)
  └─ demand && now ≥ next_due → smd.sample(&sampler, &raw, &now_ns) → sm.cpu_step / sm.mem_build / sm.history_record → Ctx.system.frame
       └─ ra.Input{ system = &Ctx.system.frame (new sample only), system_mask }
resident_app do_next → Scope.system_frame (copy), Scope.system_tray := derive(frame, mask)
  ├─ do_update / do_correct use tray_input(sc, snap, toggle), which merges Scope.system_tray
  ├─ ordinary_turn → sync_system: pol.system_correct_allowed(s) && projected tray input differs → do_correct(model_toggle)
  └─ ordinary_turn → sync_system: Live scene && System panel expanded → ds.set_system → win.request_display
```

`deps.py` gates (detail for the implementation plan):
- `odin/sys_metrics` forbids `vendor/gekko` and `odin/sys_metrics/darwin`.
- `odin/tray_model/consumer` adds `--forbid odin/sys_metrics`.
- `odin/dashboard_scene` and `odin/resident_app` forbid `odin/sys_metrics/darwin`.

## 3. `sys_metrics` core (pure, deterministic; time is an explicit parameter)

**Constants**:
- `MAX_CORES :: 128`, `HISTORY :: 60`, `WINDOW_NS :: 60e9`, `INTERVAL_NS :: 1e9`.
- `MAX_DELTA_GAP_NS :: 2_500_000_000`, `WRAP_GUARD :: 1 << 31`, `MEM_MAX :: 1 << 50`.

**Types** (fixed size, no allocation, compared with `==`):
- `Core_Ticks :: struct { user, system, idle, nice: u32 }`. Mach `natural_t` values; they wrap modulo 2^32.
- `Vm_Pages :: struct { active, wire, purgeable, compressor, external, internal: u64 }`. These are the only VM counts consumed.
- `Raw :: struct { now_ns: i64, ncores: u32, cores: [MAX_CORES]Core_Ticks, cpu_ok: bool, vm: Vm_Pages, page_size: u64, mem_total: u64, vm_ok, mem_ok: bool, swap_used, swap_total: u64, swap_ok: bool }`.
- `Cpu :: struct { present: bool, busy, user, system, nice, idle: u16, ncores: u16, core: [MAX_CORES]u16, core_present: [MAX_CORES]bool }`. All values are permille.
- `Mem :: struct { present: bool, total, used, available, app, active, wired, compressed, cached: u64, swap_present: bool, swap_used, swap_total: u64 }`.
- `Point :: struct { at_ns: i64, cpu_present: bool, busy, user, system, nice, idle: u16, mem_present: bool, mem_used, mem_total: u64 }`. Each point carries everything its historical tooltip shows (§9.3).
- `History :: struct { points: [HISTORY]Point, head, count: u8 }`.
- `Delta_State :: struct { has_prev: bool, prev_ns: i64, ncores: u32, prev: [MAX_CORES]Core_Ticks }`.
- `Frame :: struct { seq: u64, now_ns: i64, cpu: Cpu, mem: Mem, history: History }`. About 3.9 KiB, copied by value.

**CPU delta** (`cpu_step(st: ^Delta_State, raw: ^Raw) -> Cpu`). Each rule has its own test:
1. If `!raw.cpu_ok`, `raw.ncores == 0` or `raw.ncores > MAX_CORES`: return `present=false` and set `has_prev=false`.
2. Baseline: no previous sample (`has_prev == false`, including after `cpu_reset`), `raw.ncores != st.ncores` (core count change), or `raw.now_ns - st.prev_ns > MAX_DELTA_GAP_NS` (skipped interval or stall, so a long-gap average is never labelled current). Store the counters and return `present=false`.
3. For each core and state, `d = u32(cur - prev)` using wrapping subtraction, so one wrap is exact. If any `d > WRAP_GUARD`, a counter reset happened: rebaseline every core and return `present=false`.
4. `busy_d = d.user + d.system + d.nice` and `total_d = busy_d + d.idle`, summed in `u64`. A core with `total_d == 0` gets `core_present=false`. Overall values sum the present cores. If no core is present, return `present=false`.
5. Permille uses round-half-up `r(x, T) = (2000*x + T) / (2*T)` for `busy`, `user`, `system`, `nice`, `idle` and each `core[k]` (its busy). Each value is ≤ 1000. The parts are rounded independently, so `user+system+nice` may differ from `busy` by at most 2. Example: nice 6 and idle 4 give busy 600, nice 600, user 0, system 0, idle 400.
6. Store the counters and `prev_ns = raw.now_ns` after every step, including steps 2 and 3.

**Explicit baseline reset** (`cpu_reset(st: ^Delta_State)`): sets `has_prev = false` and changes nothing else. The cadence (§5) calls it on every rising demand edge (off → on). The next `cpu_step` is therefore a baseline that returns `present=false`, however short the off period was. Resumed demand never depends on the elapsed-gap rule. The Quint model labels this step `"resume"`, and it takes precedence over the core-count and gap rules.

**Memory** (`mem_build(raw: ^Raw) -> Mem`), Activity Monitor style:
- Return `present=false` if `!raw.vm_ok`, `!raw.mem_ok`, `page_size == 0`, `mem_total == 0` or `mem_total > MEM_MAX`.
- `app = sat_sub(internal, purgeable)`, `cached = external + purgeable`, `wired = wire`, `compressed = compressor`, `active = active`. Every page count is converted to bytes with checked `u64` multiplication. Overflow gives `present=false`.
- `used = min(total, app + wired + compressed)` with checked addition, and `available = total - used`. So `used + available == total`.
- Swap: `swap_present = raw.swap_ok && swap_used ≤ swap_total ≤ MEM_MAX`. Otherwise `swap_present=false` and both values are zero. Swap absence never clears `present`. "Swap unavailable" is distinct from a valid `0 / 0`.

**Time-windowed history** (`history_record(h: ^History, p: Point)`, `history_expire(h, now_ns)`, `history_at(h, i)` oldest→newest):
- `history_expire` drops points from the oldest end while `now_ns - at_ns ≥ WINDOW_NS`. `history_record` expires at `p.at_ns`, then pushes, evicting the oldest point only when `count == HISTORY`.
- The cadence (§5) keeps consecutive samples at least `INTERVAL_NS` apart, including across demand toggles (Quint `deadlineHonoured`). After expiry the live points therefore have ages in `[1 s, 60 s)`, so at most 59 remain and the push never evicts a live point. This bound is checked by the Quint `noLiveEviction` invariant.
- Bounded: 60 points. Timestamps come from the monotonic clock only (§4). Wall clock is never used.

**Frame** (`frame_build(seq, now_ns, cpu, mem, h) -> Frame`) only copies. Every sample records exactly one point. A point whose CPU or memory is absent is a gap for that series.

## 4. Darwin sampler (`sys_metrics/darwin`)

- `sampler_init(s: ^Sampler) -> Sample_Error` stores `mach_host_self()` and `host_page_size` (kernel page units, matching `vm_statistics64`). `sampler_destroy(s)` calls `mach_port_deallocate(mach_task_self_, host)` once. It accepts a zeroed or already destroyed sampler.
- `sample(s: ^Sampler, out: ^sm.Raw) -> Sample_Error`:
  - Sets `out.now_ns` from `clock_gettime(CLOCK_MONOTONIC)`. On macOS this clock continues across sleep and is not wall-clock adjustable.
  - Each source (CPU, VM, memsize, swap) sets its own `*_ok` flag independently. A failure clears only that flag and is never fatal.
  - Errors: `None, Not_Initialized, Clock, Cpu, Vm, Memsize, Swap`.
- **CPU**: `host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &info_count)`.
  - On `KERN_SUCCESS`, immediately `defer vm_deallocate(mach_task_self_, vm_address_t(info), vm_size_t(info_count) * size_of(integer_t))`, before any validation.
  - Require `info_count == count * CPU_STATE_MAX` (4) and `count ≤ MAX_CORES`. Otherwise `cpu_ok=false`.
  - Copy the counters out using `CPU_STATE_USER=0, SYSTEM=1, IDLE=2, NICE=3`. `info` is never retained.
- **VM (matched ABI, SYS-DES-02)**:
  - The installed SDK has `sizeof(struct vm_statistics64) == 416`, `HOST_VM_INFO64_COUNT == 104` and `HOST_VM_INFO64_REV1_COUNT == 38` (reviewer clang probe, exit 0).
  - The sampler uses the **revision-1 prefix**: a file-private `Vm_Statistics64_Rev1` of exactly 152 bytes (38 `integer_t` words) with C layout and `#assert(size_of == 152)`. Offset asserts:

    | Field | Offset |
    |---|---|
    | `free_count` | 0 |
    | `active_count` | 4 |
    | `wire_count` | 12 |
    | `zero_fill_count` (u64) | 16 |
    | `purgeable_count` | 88 |
    | `compressor_page_count` | 128 |
    | `external_page_count` | 136 |
    | `internal_page_count` | 140 |
    | `total_uncompressed_pages_in_compressor` (u64) | 144 |

  - Call `host_statistics64(host, HOST_VM_INFO64, &buf, &n)` with input `n = HOST_VM_INFO64_REV1_COUNT` (38). The kernel never writes more than `n` words, so the 152-byte storage always covers the reply.
  - Read fields only if `KERN_SUCCESS` **and** the returned `n ≥ VM_NEEDED_WORDS` (36, the end of `internal_page_count`) **and** `n ≤ 38`. Otherwise `vm_ok=false`: memory is absent, while CPU and swap results are kept.
- `sysctlbyname("hw.memsize")` reads a `u64` and requires the returned length to equal 8. `sysctlbyname("vm.swapusage")` reads `xsw_usage` (`#assert size_of == 32`) and requires length 32.
- There is no subprocess, allocation, callback, thread or retained kernel memory. All foreign declarations are `@(private="file")`. Safety guide §§2, 5 and 8 apply: the `defer` releases a local kernel buffer.

## 5. Sampling cadence and demand (`gauge_app/app/system.odin`)

- `Ctx.system: System_State { sampler, sampler_ok, delta: sm.Delta_State, history: sm.History, frame: sm.Frame, mask: u8, next_due_ns: i64, demand_prev: bool, seq: u64 }`. `next_due_ns` starts at 0, so the first sample under demand runs immediately.
  - `sampler_init` runs once at startup. On failure `sampler_ok=false` and frames are absent.
  - `sampler_destroy` runs after `resident_app.run` returns.
- **Demand**: `rows(mask) != 0 || strip(mask) != 0 || v.system_panel_wanted`. `ra.View.system_panel_wanted` is computed in `view_of` (`app.odin`) and is true iff the phase is `.Live`, the attempt scene is ready, Settings is not active, and `.System ∉ view_state.collapsed`.
- **Cadence** (`system_turn(st, demand, now)`, pure apart from the sampler call):
  1. **Rising edge** (`demand && !demand_prev`): call `sm.cpu_reset(&st.delta)`. `next_due_ns` is **not** changed.
  2. **Sample** only when `demand && now ≥ next_due_ns`. Afterwards set `next_due_ns = now + INTERVAL_NS`. Consecutive samples are therefore always ≥ 1 s apart, and nothing bursts to catch up.
  3. Set `demand_prev = demand`. When demand is off, nothing is sampled and `next_due_ns` is kept.
  - **Every path records demand (revision 10, SYS-DES-S4-02).** Step 1 reads the *prior* `demand_prev`, and step 3 runs on every path, including a sampled turn. There is no return between the sample and step 3: `sampled` is computed and returned only after step 3. Otherwise a sampled turn would leave `demand_prev = false`, every later due turn would count as a rising edge and call `cpu_reset`, and CPU would stay absent.
  - **Partial sampler errors (revision 10, SYS-DES-S4-03).** `smd.sample` returns the first failing source as `Sample_Error` (`sampler.odin:98–120`). The per-source flags in `Raw` (`cpu_ok`, `vm_ok`, `mem_ok`, `swap_ok`) stay valid whatever error it returns. The host keeps `Raw` as filled and ignores the error value when deciding what is present. Only `cpu_step` and `mem_build` decide presence from the flags (§3, §4). Each due turn records exactly one point. For example, a swap-only error keeps CPU and memory, and a CPU-only error keeps memory and swap. On `.Clock` or `.Not_Initialized` the sampler leaves `Raw` zeroed, so every flag is false and the point is a gap for both series. The host's own `now_ns` stamp keeps the cadence.
- **Resumption**: the deadline survives demand changes. A quick toggle does not sample early. Example: last sample at 59.0 s, demand off at 59.1 s and back on at 59.2 s. Nothing is sampled at 59.2 s. The next sample waits for the existing deadline at 60.0 s, so it is 1 s after the previous point and the 60-point capacity bound still holds. If the deadline has already passed when demand returns (an off period ≥ 1 s), the sample runs in that same turn. In both cases the first sample after resumption is a CPU baseline, because of `cpu_reset`. CPU is absent for that one frame, while memory is present. Expiry drops stale points without any history reset.
- **Idle**: under **effective** demand (`demand && sampler_ok`, the same value passed to `system_turn`), `idle_timeout_ms = min(existing, clamp(next_due - now, 16, 1000))`. Otherwise it is unchanged. Revision 12: with a failed `sampler_init`, `next_due_ns` never advances, so passing raw demand would clamp the sleep to 16 ms on every turn (a busy wake). Checked by `session5.qnt` `noBusyWake` (§21).
- `ra.Input` gains `system: ^sm.Frame` (nil when there is no new sample this turn; borrowed until `next` returns) and `system_mask: u8` (sent every turn).

## 6. Preferences: `system-monitor-v1`

- A 1-byte record in the locked state directory, read and written like `fetch-sources-v1`: `openat .NOFOLLOW|.NONBLOCK|.CLOEXEC`, regular file, size 1, owner uid, atomic `write_setting`.
- Bits: 0 CPU menu row, 1 CPU icon, 2 CPU value, 3 Memory menu row, 4 Memory icon, 5 Memory value. Bits 6–7 must be 0.
- A missing or invalid record yields the **default `0b001001`**: popover rows on, strip gauges off. Reading never writes. Each toggle saves immediately. A failed save keeps the live value, like `save_fetch_mask`.
- `settings-v1`, `menu-usage-v1`, `Prefs.lean` and `prefs.qnt` are unchanged, so no migration is needed.

## 7. Settings → Menu bar

- Two rows appear below the existing All/None row: **CPU** and **Memory**. Each has the existing columns *Expanded menu* (popover row), *Menu bar icon* and *Value*. Labels match the vendor rows: `Visible` / `Icon` / `Icon + value` / "Included with value".
- **IDs (SYS-DES-03)**: the six system IDs are placed *inside* the `1 … USAGE_BACK` range that the preserved key ingress cycles (`odin/resident_app/dashboard.odin:735–761`, read only). In `usage.odin`:
  - `SYSTEM_CPU_MENU :: USAGE_NONE+3`, `SYSTEM_CPU_ICON :: USAGE_NONE+4`, `SYSTEM_CPU_VALUE :: USAGE_NONE+5`.
  - `SYSTEM_MEM_MENU :: USAGE_NONE+6`, `SYSTEM_MEM_ICON :: USAGE_NONE+7`, `SYSTEM_MEM_VALUE :: USAGE_NONE+8`.
  - `USAGE_BACK :: USAGE_NONE+9`. `GENERAL_COST … CYCLE_CUSTOM` remain defined relative to `USAGE_BACK` and stay contiguous.
  - These IDs live only in memory. They are not persisted, and the protected files do not reference them.
  - `is_system_setting(id)`, `system_cell(id) -> (row, col)`. `usage_cell` returns `ok=false` for these IDs, so `usage_enabled` returns true for them unchanged.
- **Keyboard path**, with no edit to `dashboard.odin`. Its Tab and Shift-Tab loop walks the IDs `1 … USAGE_BACK` in painted order (vendor cells, then Budget icon/%, then Show/Hide all), then the system IDs in ascending order (CPU Menu, Icon, Value, then Memory Menu, Icon, Value), then Back. It skips zero-bound or disabled targets and stores `key.usage_id`. Space and Return activate only `focus == submitted usage_focus` with non-zero bounds. The host's existing `apply_panel_key` usage-open branch (`usage_focus = key.usage_id`; Space/Return → `toggle_usage`) then routes the key. No scope amendment is needed.
- **Geometry**: `usage_bounds` places the system IDs at rows `len(USAGE_ROWS)+2` and `+3` using the **unchanged** pitch formula (`/13`), so every existing control keeps its exact bounds. A row with `y+pitch-2 > h` returns `{}`, which makes it hidden, inert and skipped by Tab. At 960×720 both rows are visible. At the 300×320 minimum the Memory row is hidden. The help text moves below the last visible system row.
- **Labels and help (revision 12).** `settings_labels` adds a `CPU` and a `Memory` row name plus one title per visible cell. The titles follow the vendor-row rule: `Visible`/`Icon`/`Icon + value` and "Included with value" at width ≥ 570, otherwise `✓  On`/`Off`. The help label anchors to the last visible row among All/None, CPU and Memory, and keeps the existing condition `bottom + 24 ≤ h`. So at 960×720 (Memory row bottom 714) the help is hidden, and it shows from h ≥ 738. At 960×720 the page then has 65 labels (58 today), and a window of h ≥ 738 has 66. That exceeds `PANEL_MAX_LABELS :: 64` (`types.odin:105`), where `add` silently drops labels, so the constant becomes **72**. The label edits and this constant are applied only under the approved scope amendment A-S5-1 (§21, Q6). Every user, including the protected `dashboard.odin:91/903`, refers to it by name, so no protected file changes.
- **Hit test**: the open-page `usage_hit` loop scans `1 … USAGE_BUDGET_PERCENT` plus the system IDs. `Settings_Panel` gains `system_mask: u8`, and `panel_changed` compares it.
- **Routing**: `toggle_usage` → `is_system_setting(id)` → `apply_system(c, id)`. It flips one bit, saves the record and updates `Ctx.system.mask`. It does not set `publish_pending`: the tray changes through §8.3.

## 8. Menu bar strip and popover (`tray_model`, `tray_host`, `resident_app`)

### 8.1 `tray_model.Input.system`
```
System_Input :: struct {
	cpu_present: bool, cpu_pct, cpu_user_pct, cpu_system_pct, cpu_idle_pct: u8, // 0..100
	mem_present: bool, mem_used, mem_total: u64,
	swap_present: bool, swap_used, swap_total: u64,
	strip: u8, // bit0 CPU icon, bit1 CPU value, bit2 Memory icon, bit3 Memory value
	rows:  u8, // bit0 CPU row, bit1 Memory row
}
```
- The zero value produces no system output. Existing callers, fixtures, oracle vectors and pinned hashes therefore keep identical projections.
- **Validation** (`InvalidInput` as a unit):
  - Percentages ≤ 100.
  - `strip &~ 0xF == 0` and `rows &~ 0x3 == 0`.
  - When `mem_present`: `0 < mem_total ≤ 2^50` and `mem_used ≤ mem_total`.
  - When `swap_present`: `swap_used ≤ swap_total ≤ 2^50`.
  - Payloads marked absent are ignored.
- `resident_app` converts permille to integer percent with `(p + 5) / 10`. This quantization only reduces churn. **Generation stability is decided by projected output** (SYS-DES-06), under the existing snapshot equality in `odin/tray_model/model.odin` (`comp_equal`/`slot_diff`):
  - Byte-identical strip key, row IDs and row labels keep the generation, and no native update happens.
  - Any visible change advances the generation. A CPU or memory percentage change in the strip dirties `.StripKey`. A changed row label dirties `.VendorRows`, including a same-percent memory change such as `11.2 → 11.3 GB` at 35 % or a swap tenths change.

### 8.2 Strip and rows
- **Strip items**: CPU, then Memory, after the chart items, separated by the existing 14 px gap. Item *k* is drawable iff its icon or value bit is set; a value request implies the icon.
  - Icons are procedural 36×36 solid masks built at init from integer rectangles:
    - CPU: an 18×18 body at [9,27)² with three 2×5 pins per side at offsets 12/17/22.
    - Memory: a board at [3,33)×[10,24) with seven 2×5 contacts at x=5+4k.
  - Tests compare the masks with independent 36-row ASCII literal tables.
  - The icon is drawn with `artwork_render`, fraction `pct/100`. Missing data draws the existing slash.
  - The label is `NN%` (≤ 4 glyphs) when the value bit is set and data is present.
  - Output is a black 2x template, with 1x produced by the existing premultiplied 2×2 reduction.
- **Non-empty icon invariant is preserved**: pie normalization still guarantees a drawable chart item, and system items only append.
- `STRIP_MAX_W` becomes `3682 + 2*(14+36+6+48) = 3890` at 2x (1945 at 1x). `odin/tray_model/model_more_test.odin` (around line 1100) currently asserts `w == STRIP_MAX_W` and `w == 3682` for the 12-chart maximum. It keeps the `3682` legacy-width assertion for the 12 chart items alone, replaces the `w == STRIP_MAX_W` equality with `w ≤ STRIP_MAX_W`, and adds a case where all 12 chart items plus both system items with 4-glyph labels give `w == STRIP_MAX_W == 3890`. `tray_host.STRIP_MAX_W` becomes 1945. Lean bounds change in `tray_model/proofs/TrayModel.lean` (3682 → 3890) and `tray_host/proofs/TrayHost.lean` (1841/3682 → 1945/3890, still ≤ 4096).
- **Rows**: after the vendor sections and before `sep_options`, emitted only for set row bits. `sep_system` is a Separator; `system_cpu` and `system_mem` are disabled Text rows. Labels:
  - `CPU 23%  ·  user 15%  sys 8%  idle 77%`. Absent: `CPU —`.
  - `Memory 11.2 / 32.0 GB (35%)  ·  swap 0.5 / 2.0 GB`. When swap is absent: `…  ·  swap n/a`. When memory is absent: `Memory —`.
  - GB uses GiB tenths `(bytes*10 + 2^29) >> 30` in `u128`. Percent is `(used*100 + total/2)/total`.
  - **Label limit (revision 4)**: `SYSTEM_LABEL_MAX :: 128` bytes, raised from 64. With `MEM_MAX = 2^50`, the worst-case memory label `Memory 1048576.0 / 1048576.0 GB (100%)  ·  swap 1048576.0 / 1048576.0 GB` is 73 bytes (the `·` is 2 UTF-8 bytes). The worst-case CPU label `CPU 100%  ·  user 100%  sys 100%  idle 100%` is 44 bytes. Both fit with margin. Tests assert both exact lengths and `≤ SYSTEM_LABEL_MAX`.
  - The pool bound grows by at most 2 × 64 bytes over the revision-3 figure (26,152 → ≤ 26,280), still ≤ 32,768. The existing pool static assert decides; the constant changes only if that assert requires it.
- **Dirty classification** adds no `Change` bit: system strip fields belong to `StripKey`; system row labels belong to `.VendorRows`, now documented as "vendor and system status rows"; row presence is covered by `.Structure`.
- **Capacity**: `SLOT_ENTRIES` 64 → **67**. That is the current 63 without approval, plus 1 for approval, plus 3 system rows. The pool grows to 26,152 ≤ 32,768.
- **`tray_host`**: `portable.published` accepts `system_cpu` and `system_mem`. `portable.MAX_ROWS` 64 → 67 (Gekko allows 128). `TrayHost.lean` sets `maxRows`/`nativeRows` to 67.

### 8.3 System correction (`resident_app/system.odin`, guard in `resident_app/policy`)
- **`Scope` additions**: `system_frame`, `have_system_frame`, `system_mask`, `system_tray: tm.System_Input`, `system_submitted: tm.System_Input`, `system_pushed_attempt`, `system_pushed_seq`. `do_next` copies `in_.system^` when it is non-nil, copies `in_.system_mask`, and recomputes `system_tray`.
- Every authoritative update (`do_update`, `do_correct`) carries `sc.system_tray`, and `system_submitted` is recorded after the model accepts it. Revision 12: the merge is a `system.odin` wrapper `system_tray_input(sc, snap, open) -> tm.Input`. It calls the unchanged package-private `tray_input(snap, open)` (`tray.odin:21`) and sets `.system`, so `tray.odin` is not edited.
- **Guard**: the pure read-only predicate `pol.system_correct_allowed(s: State) -> bool` lives in the policy package. It adds no `Op` and no state. It is true iff all of these hold:
  - `s.initialized && s.attached`
  - `s.accepted > 0` and `s.candidate == 0`
  - `!s.quitting` and `!s.tray_model_closed`
  - `!s.host_behind` and `!s.model_prefs_dirty`
  - `s.terminal == .None` and phase `!= .Done`
- **Visibility (revision 10, SYS-DES-S4-04).** `do_correct` is declared `@(private = "file")` at `odin/resident_app/app.odin:289–290`, so `system.odin` cannot call it. Resident-app's existing `app.odin` edit changes that one attribute line to `@(private = "package")`, matching `ordinary_turn` at `app.odin:707–708`. `do_correct` is not exported, its body does not change and it is not duplicated. Any other `app.odin` helper that `system.odin` needs is either recomputed in `system.odin` from package-visible state or raised to package visibility the same way, within the ≤ 20-line `app.odin` budget. The protected files are never edited.
- **`sync_system(sc)`** runs in `ordinary_turn` after the `.Decide` effects. If `system_tray != system_submitted` and the guard holds, it calls `do_correct(sc, sc.s.model_toggle, 0)`. The existing `.Correct` feed records the outcome. A replacement failure leaves the host behind, followed by a resync, as today.
- **What it leaves alone**: the accepted revision, `model_toggle` and optimistic deferred preferences are never disturbed. While `model_prefs_dirty` is set it waits for the authoritative update, which then carries the system view.
- **Click ordering**: the turn's tray poll runs before `do_next` and `sync_system`. A stale queued click is still rejected and never retargeted.
- **Validation**: `resident_app` checks `system_tray` against §8.1 before submitting. Invalid values are dropped and never sent, so a `tm` rejection cannot become a fatal `.Input`.
- **Efficiency**: a native `si.update` happens only when the projected output changes (§8.1). Gekko cannot report whether the popover is open, so enabled popover rows republish on visible label changes even while it is closed (user-QA Q2).

### 8.4 AI-usage strip shows the remaining rate (revision 4, `tray_model` only)

**Current behavior.** In `odin/tray_model/project.odin`, `build_key` (line 523) fills each chart `StripItem` from `chart_fraction` (line 440), which returns `used/100`, or from `budget_fraction(spend, budget)` (line 550) for Budget. The same fraction drives the pie or disc fill (`artwork_render`, `budget_mask`) and the `NN%` label (`ratio_percent(f)`). The dropdown gauge rows (line 812–836) show **remaining**: `norm_opt(win.remaining)` for the 5-hour and weekly windows, and `clamp_f64(100 - used, 0, 100)` for credit accounts, through `put_aligned_percent`. So the strip and the dropdown disagree (used 30 % shows `30%` in the bar and `70%` in the menu).

**Rule.** One remaining source feeds both surfaces.
- New private `chart_remaining(inp: ^Input, chart: int) -> OptF64` in a new file `odin/tray_model/remaining.odin`. It returns remaining percent and keeps the existing chart → provider/window mapping of `chart_fraction`:
  - Window charts (1–6, 8, 9): `norm_opt(win.remaining)` when `win.present`, otherwise absent. There is **no fallback** to `100 - used`. The dropdown has none, and production `gauge_app/app/limits.odin:limit_window` always sets both fields.
  - Credit charts (7, 10, 11): when `credits.present && credits.enabled` and `norm_opt(credits.used)` is present, `clamp_f64(100 - used, 0, 100)`; otherwise absent. The balance-label fallback in `build_key` is unchanged.
- New private `percent_value(o: OptF64) -> u64 = u64(math.round(clamp_f64(o.value, 0, 100)))`. This is the rounding `put_aligned_percent` already uses, extracted so that `put_aligned_percent` calls it.
- The dropdown gauge row value becomes `rem := chart_remaining(inp, row.chart)`. This replaces the inline per-kind computation and leaves the output byte-identical (same `rem_present`/`rem_bits` in `Meta`, same bar, same label). The `put_balance` branch for credits with only a balance is unchanged.
- `build_key` for charts 1–11: `r := chart_remaining(inp, i)`. When present: `has_frac = true`, `frac = clamp_f64(r.value, 0, 100) / 100`, label `percent_value(r)` followed by `%`. So the strip label digits are always the dropdown digits. `chart_fraction` is deleted. Its only callers are `build_key` and `model_edge_test.odin`.
- Budget (chart 0): `f, has := budget_fraction(spend, budget)`; when `has`, `frac = 1.0 - f` and label `ratio_percent(1.0 - f)`. That is the remaining budget `100 % - spend/budget`: `100%` with no spend, `0%` at or over budget. `budget_fraction` and its exact-rounding proof, oracle vectors and Lean seed stay unchanged. `1.0 - f` is exact in binary64 for `f ≥ 0.5` and rounded once otherwise. Labels can therefore differ from the exact rational only at non-dyadic half boundaries, the same tolerance the used label already had. The dropdown has no Budget percentage row (`budget_summary` shows money), so there is nothing to match there.
- **Missing data is unchanged.** An absent or non-finite remaining value draws the existing slash icon with no label, and the dropdown shows `‒‒%`. Budget `unset` (empty disc) and `unknown` (0.25 placeholder disc) are states, not fractions, and keep their current drawing.
- **Fill follows the label.** The pie, credit and Budget disc fill shows the remaining share, like the dropdown bar (`render_usage_bar(remaining)`). No artwork, mask or `masks.gen.odin` change.
- **CPU and Memory strip items are not affected.** Their fraction and label stay `cpu_pct` and memory used % (§8.2).
- **Generation.** `StripKey` bits change once for any state with a present fraction, so the first update after upgrade advances the generation. `StripKey` is never persisted, and no migration is needed.

**Tests that encode used semantics and must change** (existing oracles stay authoritative; mismatches are corrected in the oracle input, never suppressed):
- `odin/tray_model/model_edge_test.odin` (`chart_fraction` cases at lines 511–515 become `chart_remaining`), `model_more_test.odin` and `model_test.odin`: every assertion whose expected label or fraction is derived from `used`.
- `odin/tray_model/replay/main.odin` `build_input`: window fixtures also set `remaining = 100 - value`. `replay/strip_oracle.odin`: the expected fraction and label come from remaining. Budget fixtures go from `0.2`/`0.2001`/`20%` to `0.8`/`0.7999`/`80%`, Claude weekly from `0.4`/`0.402`/`40%` to `0.6`/`0.598`/`60%`, other charts from `raw/100` to `(100 - raw)/100`. The Budget arc probe (fraction `> 0.16`) still applies. `replay/strip_oracle_test.odin` is updated to match.
- `odin/tray_model/model/tray_model.qnt` is **unchanged**. Its `fracOf` values are abstract presence and identity classes, and `build_input` keeps one remaining value per class, so the Quint replay traces stay valid.
- `odin/gauge_app/app/usage_test.odin` `vendor_usage_pixels` sets used 10 → 90 (remaining 90 → 10) and now expects the alpha sums to **decrease**. `odin/gauge_app/app/observed_usage_test.odin` (`main.observed_usage`, run only with `OBSERVED_RATES`) mutates `remaining` for windows and `used` for credits, with the pixel-direction check following remaining. The exact per-index sets, including index 4, are in §8.4.1.
- Unchanged: `oracle_vectors_test.odin`, `oracle_lean_test.odin`, `oracle_lean_seed.txt`, `tools/oracle_vectors.py`, `proofs/TrayModel.lean`, `proofs/OracleDriver.lean`, `bar_reference_test.odin`, `masks.gen.odin`. They cover `budget_fraction`, `ratio_percent`, the dropdown bar and the artwork, none of which changes.

**New tests** (`odin/tray_model/remaining_test.odin`):
- For every chart 1–11 and remaining values `{absent, NaN, -5, 0, 12.5, 28.5, 70, 99.5, 100, 120}`, the strip label digits equal the dropdown percent digits, and `has_frac` equals `rem_present`.
- Used present with remaining absent: slash, no label; the dropdown shows `‒‒%`.
- Credit used 32 → `68%` on both surfaces.
- Budget spend 2.5 of budget 10 → `75%`; spend 0 → `100%`; spend ≥ budget → `0%`; no budget → unset disc, no label.
- With the CPU and Memory value bits set (`System_Input` from `plan-sysmon-tray-model`), their labels show `cpu_pct` and memory used %, whatever the provider remaining values are.

### 8.4.1 Every chart, including chart 5 / observed index 4 (revision 5)

The remaining rule applies to **every** AI-usage chart. No chart id keeps used semantics. This table is authoritative for `chart_remaining`, the tests and `observed_usage_test.odin`. Observed index *i* checks chart *i*+1 (`CHART_BITS[1+index]`).

| Observed index | Chart | Provider (`b.providers[...]`) | Source | Field the strip reads | Field `observed_usage` mutates |
|---|---|---|---|---|---|
| 0 | 1 | 0 Claude | 5h | `five_hour.remaining` | `five_hour.remaining` |
| 1 | 2 | 0 Claude | weekly | `weekly.remaining` | `weekly.remaining` |
| 2 | 3 | 1 Codex | 5h | `five_hour.remaining` | `five_hour.remaining` |
| 3 | 4 | 1 Codex | weekly | `weekly.remaining` | `weekly.remaining` |
| **4** | **5** | **2 Gemini** | **5h** | **`five_hour.remaining`** | **`five_hour.remaining`** |
| 5 | 6 | 2 Gemini | weekly | `weekly.remaining` | `weekly.remaining` |
| 6 | 7 | 3 Kiro | credit | `100 - credits.used` | `credits.used` (inverted check) |
| 7 | 8 | 4 Muse | 5h | `five_hour.remaining` | `five_hour.remaining` |
| 8 | 9 | 4 Muse | weekly | `weekly.remaining` | `weekly.remaining` |
| 9 | 10 | 0 Claude | credit | `100 - credits.used` | `credits.used` (inverted check) |
| 10 | 11 | 1 Codex | credit | `100 - credits.used` | `credits.used` (inverted check) |

- **Observed test (stale plan text corrected).** The revision-4 plan listed the window indices as `0,1,2,3,5,7,8`, which leaves out index 4. The required sets are **windows `{0,1,2,3,4,5,7,8}`** (the existing `case 0,2,4,7` five-hour switch stays, and index 4 is a five-hour window) and **credits `{6,9,10}`**. Every index 0–10 is in exactly one set.
  - Windows: `ptr := &item.five_hour.remaining` (indices 0, 2, 4, 7) or `&item.weekly.remaining` (1, 3, 5, 8). Skip when `!ptr.present`. Check `(sum > prev) == (sample > old)`.
  - Credits: `ptr := &item.credits.used`. Keep the `credits.enabled` skip and the balance-only branch. Check `(sum > prev) == (sample < old)`.
  - The test leaves `item.five_hour.used` / `item.weekly.used` unchanged. They no longer affect the strip.
- **Executable gate for index 4.** `observed_usage` runs only with `-define:OBSERVED_RATES=<file>`. The remaining-rate plan therefore writes a deterministic generated fixture `.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/observed-rates.json` at run time, inside its generated root (§10, SYS-DES-13). Its `observedAt` is the current UTC second (`date -u +%Y-%m-%dT%H:%M:%SZ`), so the live-clock staleness check accepts it. Contents:
  - `claude`, `codex`, `gemini` and `muse`: `fiveHour` and `weekly` windows with `usedPercent` 30.
  - `claude` and `codex`: `credits {"enabled":true,"usedPercent":32}`.
  - `kiro`: `credits {"enabled":true,"usedPercent":32}`.

  The plan then runs `odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:OBSERVED_RATES="$PWD/.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/observed-rates.json" -define:ODIN_TEST_NAMES=main.observed_usage -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/observed_usage_test`, with its log at `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/observed_usage_test.log`. It must exit 0, and its log must contain `Verified observed usage at 1x and 2x for 11 of 11 windows`. If the run cannot read the fixture for an environmental reason, it is recorded as blocked with its log, never as passed. The always-on tests below still decide acceptance.
- **Always-on chart-5 coverage** (no opt-in define):
  - `remaining_test.odin` names one case `gemini_5h_strip_shows_remaining`: provider 2, `five_hour {present, used 30, remaining 70}`, with `pie_mask|ratio_mask = 1 << CHART_BITS[5]` → strip label `"70%"` and `frac == 0.70`, and the dropdown Gemini 5h gauge shows `70%`. Remaining absent with used 30 → slash and `‒‒%`.
  - The table-driven case iterates **all** chart ids 1–11. A missing id fails the test (assert the iteration count is 11).
  - `usage_test.odin` `vendor_usage_pixels` already loops charts 1–11, including chart 5, and expects decreasing alpha sums.
- **Scope of the change.** Only the `tray_model` strip (label and fill) changes. The dropdown rows keep their output byte-identical. No percentage helper outside `tray_model` changes. The dashboard (`dashboard_scene`, `resident_app/dashboard_content.odin`) does not call `chart_fraction`, `ratio_percent` or `budget_fraction` (checked with `grep` at HEAD `2406274`). `budget_fraction`, `ratio_percent`, `norm_opt` and `clamp_f64` stay unchanged.
- **Line budget.** `project.odin` (979 lines at HEAD) must stay < 1,000 after both tray plans. Tray-model adds at most 15 lines (`system_key` call and constants). Remaining-rate deletes `chart_fraction` (≈ 50 lines) and puts the new logic in `remaining.odin`.

## 9. Dashboard System panel (`dashboard_scene`)

### 9.1 Order, collapse and persistence
- `po.Panel` gains `.System` (5). Changes:
  - `Order.items: [5]Panel`
  - `DEFAULT = {.Overview, .Subscription, .Charts, .Detail, .System}`
  - `.System` added to `ALL_PANELS`
  - `step`, `valid` and `paired` use `len(items)-1` in place of the literal `3`.
- `Order.lean`, `order.qnt`, `surface.qnt` and `panel_order/replay` are extended to 5 items. Gesture geometry is unchanged.
- **Order record**: encode writes 5 bytes (`'5'`, or `'E'` when paired). Decode accepts 5 bytes, or the legacy 4-byte form with `.System` appended unpaired. `read_order` accepts file size 4 or 5, and the file name stays `dashboard-panels-v1`. An older binary that reads the 5-byte form falls back to its default order.
- **View record**: `dashboard-view-v1` gives `.System` collapsed bit `1<<4`, and decode accepts `buf[2] < 32`.
- Collapse uses the existing header button and `COLLAPSED_H`. The panel is placed only in the resident layout. In the non-resident layout `.System` is hidden under the B-08 visibility rule.

### 9.2 Content and rendering (quads only, existing palette, `glass_panel`/`card_fill`)
- **Header**: `System`, with `CPU 23%  Memory 35%` at the right.
- **Columns**: wide (`w ≥ WIDE_W`) puts CPU on the left and Memory on the right; narrow stacks them.
- **Graph (60-second window, SYS-DES-04)**:
  - Each series gets a 120 pt graph with 60 columns. Column `c ∈ [0,60)` (59 is newest) covers ages `[59-c, 60-c)` seconds, where `age = frame.now_ns - point.at_ns`.
  - A point is drawn in the column of its age. If two points share a column, the newer one wins.
  - A column with no point, or whose point lacks that series, is a gap.
  - A present point draws a step-area quad (series tint at alpha 0x40) plus a 2 pt top-edge quad.
  - Grid lines sit at 25/50/75 %, with a `100%` axis label.
- **Per-core bars (SYS-DES-05)**: every core in `0 … ncores-1` (≤ 128) gets a bar inside a fixed 64 pt strip below the CPU graph.
  - `per_row = max(1, (col_w + 1) / 3)`, with minimum bar 2 pt and gap 1 pt. `rows = ceil(ncores / per_row)`.
  - `bar_w = (col_w - (per_row-1)) / per_row` and `row_h = (64 - (rows-1)*2) / rows`.
  - Supported widths give `col_w ≥ 128`, so `rows ≤ 3` and `row_h ≥ 20`. The narrowest resident content (~256 pt) shows 128 cores in 2 rows of 85.
  - Each bar has a hit rectangle of at least 2×20 pt. No core is dropped.
- **Memory panel**: under the graph, one stacked bar (App, Wired, Compressed, Cached, Free; sizing in §9.2.1), followed by legend rows:
  - `Used 11.2 / 32.0 GB (35%) · Available 20.8 GB`
  - `App 8.1 GB · Wired 2.0 GB · Compressed 1.1 GB`
  - `Active 6.0 GB · Cached 4.3 GB`
  - `Swap 0.5 / 2.0 GB`, or `Swap unavailable`.
  - The legend shows the raw `sm.Mem` values unchanged (Q3). Only the bar uses the bounded segments.
- **CPU header line**: `user 15% · sys 8% · nice 0% · idle 77%`.
- **Placeholders**: no frame yet: `Waiting for first sample…`. CPU absent: `CPU —`.
- **Height**: wide `SYSTEM_H = 42 + 16 + 120 + 8 + 64 + 16 = 266`. Narrow `42 + 2*(16+120+8+64) + 16 = 474`. Collapsed uses `COLLAPSED_H`.
- **Budget**: at most 2×60×2 graph quads, 128 core quads, and about 40 breakdown, grid and tooltip quads (≈ 410 total), plus ≤ 26 labels. This sits well within `MAX_QUADS 32768` / `MAX_LABELS 1024` and the existing degradation path.

#### 9.2.1 Memory bar segments (revision 6, SYS-DES-14)

The bar is a nonnegative partition of `total`, computed from the frame's `sm.Mem` (`present`, so `0 < total ≤ 2^50`). It changes no `sys_metrics` accounting.
- Let `T = total`, `U = used = min(T, app + wired + compressed)` and `A = available = T − U` (§3).
- **Used segments** take a prefix clamp in bar order, so they sum to exactly `U`:
  - `App' = min(app, U)`
  - `Wired' = min(wired, U − App')`
  - `Compressed' = U − App' − Wired'`
  - When `app + wired + compressed ≤ T`, the three values are the raw ones. When the raw sum exceeds `T`, the cap clips Compressed first, then Wired.
- **Cached' = min(cached, A)** and **Free' = A − Cached'**. Cached that exceeds available is shown only up to the available share, and Free is never negative.
- Sum: `App' + Wired' + Compressed' + Cached' + Free' = T`. Every segment is ≥ 0.
- **Geometry, shared by drawing and hover.** One private helper computes the edges, and both the draw path and the hit test call it.
  - For a bar at `x` with width `W`, edge `k ∈ 0…5` is `x + ⌊W · P_k / T⌋` (computed in `u128`), where `P_k` is the sum of the first `k` segments.
  - Edges are monotone, edge 0 is `x` and edge 5 is `x + W`, so the stack never leaves the bar.
  - Segment *k* covers the half-open range `[edge_k, edge_{k+1})`. A zero-width segment is neither painted nor hoverable.
  - A boundary pixel belongs to the right-hand segment.
- **Tooltip** (§9.3): it shows the bounded segment value and its share of `T`: `Cached · 2.0 GB · 6%` or `Free · 16.5 GB · 52%`, with `(bytes*100 + T/2)/T`. The legend keeps the raw values.
- **Required fixtures** (`system_panel_test.odin`):
  - (a) The design example (total 32.0, App 8.1, Wired 2.0, Compressed 1.1, Cached 4.3 GiB) gives segments 8.1 / 2.0 / 1.1 / 4.3 / 16.5, summing to 32.0.
  - (b) Cached above available (total 32, used 30, available 2, cached 10 GiB) gives Cached' 2 and Free' 0. Free has zero width and a hover over its position selects nothing.
  - (c) A capped raw sum (App 20, Wired 10, Compressed 8, total 32 GiB) gives 20 / 10 / 2 / 0 / 0.
  - In each case: the painted quads lie inside the bar rectangle, hover at each edge pixel selects the right-hand painted segment, and hover over every painted pixel selects the segment painted there.

### 9.3 Hover
- `Scene` gains non-reducer fields `sys_hover_kind: enum {None, Cpu_Plot, Mem_Plot, Core, Mem_Segment}` and `sys_hover_idx: int`. `on_pointer` sets them on Move/Enter/Down by hit-testing the System panel rectangles, the same way `subday_hover_*` works. Leave or a miss clears them. A change re-stages the frame. The reducer, `dst.State`, gestures and chart pan are untouched.
- **Tooltip**: a semi-transparent card in the `compose_hover_tooltip` style, drawn last and clamped to the viewport. Values come only from the selected point or current frame:
  - Plot column with a point: `-Ns` (N = whole seconds of that point's age), `CPU 23% (user 15% · sys 8% · nice 0% · idle 77%)` from the point's CPU fields, and `Memory 35% · 11.2 / 32.0 GB` from the point's `mem_used`/`mem_total`. Each series line shows `—` when absent in that point.
  - Gap column: `-Ns · no sample`.
  - Core bar: `Core 3 · 45%` (current frame).
  - Memory segment: `Wired · 2.0 GB · 6%` (current frame, bounded segment value from §9.2.1; zero-width segments have no hover target).

### 9.4 API
- `set_system(s: ^Scene, f: ^sm.Frame) -> (changed: bool, err: Error)` copies the frame into scene-owned fixed storage, with no allocation. It re-stages through `stage_and_commit` only when resident, `.System` is not collapsed, and the panel intersects the viewport. On failure the previous frame and view are kept. Busy, Closed and reentrancy rules match the other mutators.
- `resident_app.sync_system` calls it when the scene is Live and ready, Settings is inactive, and either the frame `seq` or the attempt serial has changed since the last push. When it returns `changed`, it calls `win.request_display`. The same call seeds newly opened windows without editing `dashboard.odin`.

## 10. Verification plan

Focused foreground commands from the repository root. Modes come from `scripts/check_modes.py`: `-o:none`, plus `-o:speed` only when `ODIN_CHECK_RELEASE=1`.

**Verification policy (revision 4)**:
- **Output roots (revision 6, SYS-DES-13; replaces the revision-4 single evidence root).** Each plan has exactly two artifact roots. Nothing else is shared, and no root overlaps a source path or another plan's root:
  - **Generated root `G = .raven/sysmon-cpu-mem-20261227/<planId>/`** holds every generated binary (`-out:`), object file, closure export (README rule 10), ITF trace and generated fixture input. This follows AGENTS.md:6.
    - `.raven` is a symlink into the configured Raven build volume, outside the repository. Only the serial Reconcile stage creates these roots. Workers never create anything at a shared `.raven/` top level.
    - **Root preparation (revision 7, SYS-DES-13).** Root creation follows every producer of artifacts, not only worker fanout.
      - **Reconcile step 0a**, once, before the flag/mode alignment (step 0b) and before the pre-wave-1 committed-plan rechecks (step 0c), with the log at `tmp/sysmon-cpu-mem-20261227/reconcile/prepare.log`:
        - run `mise run builds:prepare`;
        - run `mkdir -p` for the generated root `.raven/sysmon-cpu-mem-20261227/<planId>` and the log root `tmp/sysmon-cpu-mem-20261227/<planId>` of each of the five archive-only plans: `plan-sysmon-policy-guard`, `plan-sysmon-panel-order`, `plan-sysmon-core`, `plan-sysmon-darwin-sampler`, `plan-sysmon-resident-contract`;
        - run `mkdir -p tmp/sysmon-cpu-mem-20261227/reconcile`;
        - check each directory with `test -d`.

        Each path is written out explicitly in the command; brace expansion is not used, so `sh` and `zsh` behave the same. The archive-only plans stay outside fanout; only their serial rechecks write into these roots.
      - **Before each wave**, Reconcile runs `mkdir -p` for `G` and `L` of each plan in that wave and checks them with `test -d`.
      - The rechecks after wave 3 reuse the step-0a roots.
      - Step 4 carries this timing into the README Reconcile list and the dispatch handoff. The dispatch lists `G` and `L` only for the six active plans; the archive-only roots belong to Reconcile.
    - Step 4 records each root in the dispatch `artifactRoots` and `writePaths` in two forms: the logical `.raven/...` form and the resolved form, `python3 -B -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' ".raven/sysmon-cpu-mem-20261227/<planId>"`, quoted because the resolved path contains a space.
    - A worker writes only inside its own `G`. It never runs `build:port-raven`, `deps.py`, `mise run verify:*` or package `check.py` drivers, which write elsewhere under the Raven home.
  - **Log root `L = tmp/sysmon-cpu-mem-20261227/<planId>/`** holds every verification log (`<step>.log`, each recording the command, its exit status and the full log path), as the effective input requires. Binaries never go to `L`. Logs never go to `G`.
  - This repository has no `target/` directory. No plan, gate or policy creates, requires or reads `target/`. A truncated log is not a pass.
  - Before any wave is dispatched, plan review checks every output path in the plans, the README and the dispatch JSON: `rg -n -- '-out:|--out-itf|artifactRoots|evidence root' design-docs/specs/design-system-monitor.md impl-plans/active` shows only `G` for binaries and traces and only `L` for logs, and `python3 -B -m json.tool impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` exits 0.
- **Check before build.** Use `odin check <pkg> -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` (add `-no-entry-point` for library packages) whenever nothing needs to run. `odin build` is used only for the README rule-10 dependency closure (`-build-mode:obj`) and for shipped binaries.
- **Tests.** Every `odin test` uses `-o:none` (never `-o:speed`) and an `-out:` under the plan's generated root `G`, with its log in `L`.
- **AppKit main thread.** Every `odin test odin/gauge_app/app` passes `-define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1`, matching `mise.toml`. The package includes `main.real_host_deferred_pie_proposal_reaches_app`, and AppKit requires the main thread. Without these defines the run fails or hangs, and such a run is never recorded as a pass.
- Gates that write elsewhere under the Raven home (`mise run verify:*`, `build:port-raven`, `deps.py`, package `check.py` drivers) run only in the serial Reconcile stage (`impl-plans/active/README-sysmon.md`). Reconcile logs go to `tmp/sysmon-cpu-mem-20261227/reconcile/<step>.log`.
Per-plan foreground gates (SYS-DES-10, outputs per SYS-DES-13). `G` stands for `.raven/sysmon-cpu-mem-20261227` and `L` for `tmp/sysmon-cpu-mem-20261227`. Each test writes its binary only under the owning plan's `G/<planId>/`, using the `-out:` name already used by that plan's §8 gate. Its full combined output goes to `L/<planId>/<name>.log`, which records the exit status. The owning plan runs `mkdir -p L/<planId>` first; Reconcile has already created `G/<planId>`. The owning plan's own command is authoritative; these lines are the same commands, not alternatives. The core and darwin lines are integration rechecks of committed plans and run in Reconcile.
```
odin check odin/sys_metrics -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap                       # plan-sysmon-core (recheck)
odin check odin/sys_metrics/darwin -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap                # plan-sysmon-darwin-sampler (recheck)
odin test odin/sys_metrics -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-core/sys_metrics_test
odin test odin/sys_metrics/darwin -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler/sys_metrics_darwin_test
odin test odin/tray_model -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-model/tray_model_test
odin test odin/tray_model -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/tray_model_test
odin test odin/tray_host -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-tray-host/tray_host_test
odin test odin/dashboard_scene -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/dashboard_scene_test
odin test odin/dashboard_scene/state -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-dashboard-panel/dashboard_state_test
odin test odin/resident_app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=<focused list, rule below> -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/resident_app_test
odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_app_test
```
`plan-menubar-remaining-rate` also runs the gauge_app line above with `-out:.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/gauge_app_test` (both AppKit defines, log `L/plan-menubar-remaining-rate/gauge_app_test.log`) to cover `usage_test.odin`. It also runs the `observed_usage` fixture command from §8.4.1 (log `observed_usage_test.log`, which must report `11 of 11 windows`).

**`resident_app` test policy (revision 5).** A full `odin test odin/resident_app` is never a gate.
- The package contains `resident_app.dashboard_surface_live`, an **unguarded** live-window test in the protected file `dashboard_surface_live_test.odin`. Other fixtures are guarded by defines that must never be passed: `SETTINGS_GEOMETRY_REPLAY`, `GAUGE_GESTURE_VECTORS`, `VISUAL_PATH`, and any `SURFACE_*` or `GAUGE_*_FIXTURE`.
- Every `odin test odin/resident_app` passes `-define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1` and an explicit `-define:ODIN_TEST_NAMES=` list, matching `mise.toml`.
- The owning plan writes the list literally in its gate. It contains:
  - every `@(test)` in `system_ids_test.odin` and in the plan's new system test file(s);
  - the existing settings and keyboard names it can affect: the `verify:resident-app` grid list at `mise.toml:507` (without the computed journey suffix) and `resident_app.limits_dashboard_states`.
  - It never contains `resident_app.dashboard_surface_live`. That test keeps its dedicated coverage through the unchanged `verify:dashboard-surface` native stage, which runs only in Reconcile and is recorded separately (SYS-DES-11 below).
- The log must contain `Finished N tests`, where N is the list length. A smaller N means a name did not match and the gate fails.
- The same rule applies to the integration recheck of the committed `plan-sysmon-resident-contract` (`resident_app.system_id_contract`, `resident_app.legacy_usage_bounds_contract`). `odin check odin/resident_app` (no tests run) is unaffected.
- `odin/resident_app/policy` is a separate headless package. It is tested as a whole.

**Other run conditions (revision 5).**
- Per-plan gates run with `ODIN_CHECK_RELEASE` unset, so `scripts/check_modes.py modes` yields only `-o:none`.
- `GAUGE_G2` is unset for every `odin/gauge_app/app` run. That keeps `g2_smoke_test.odin` on its staged path, and `GAUGE_BUDGET_FIXTURE`/`GAUGE_SETTINGS_FIXTURE` are never defined.
- Package boundaries are checked inside plans with README rule 10, writing its export under `G`, and in Reconcile with the explicit `deps.py` commands below.

**Production dependency gates (revision 6, SYS-DES-12).** There is no `verify:packages` task in `mise.toml`, so revision 6 drops that reference.
- `deps.py` (`.agents/skills/odin-package-design/scripts/deps.py:110–131`) rejects `*_test.odin` in the compiler's production source list **only** when `--forbid-tests-under` is given. The pinned compiler includes test files that lack `#+test`. An existing report, `.raven/resident-app.de94b031455e91e1/deps-resident_app.json`, lists `dashboard_scene/scene_test.odin` and state test files.
- Every sysmon boundary command therefore passes `--forbid-tests-under odin`, keeps the §2 `--forbid` rules, and runs in Reconcile after `mise run build:port-raven`. Each command logs to `tmp/sysmon-cpu-mem-20261227/reconcile/deps-<tag>.log` and must exit 0:
```
# Full commands, one per line; no shell variable, function, eval or shell-option change (revision 7, SYS-DES-12).
# tag sys_metrics; after wave 1 (committed recheck)
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/sys_metrics --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid vendor/gekko --forbid odin/sys_metrics/darwin
# tag darwin; after wave 1 (committed recheck)
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/sys_metrics/darwin --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid vendor/gekko
# tag tray_model; after waves 1 and 2
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/tray_model --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics --forbid vendor/gekko
# tag tray_consumer; after waves 1 and 2
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/tray_model/consumer --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics --forbid vendor/gekko --forbid vendor/raven
# tag tray_host; after wave 2
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/tray_host --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics
# tag dashboard_scene; after wave 1
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/dashboard_scene --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics/darwin
# tag resident_app; after wave 3
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/resident_app --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --forbid odin/sys_metrics/darwin
# tag gauge_app; after wave 3
.raven/raven builds run -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/gauge_app/app --collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap --forbid-tests-under odin --require odin/sys_metrics/darwin
```
Each command runs from the repository root after `mise run build:port-raven`, with combined output redirected to `tmp/sysmon-cpu-mem-20261227/reconcile/deps-<tag>.log` and the exit status recorded. The README and dispatch handoff copy these eight lines verbatim.
- **Missing `#+test` tags (current evidence, `grep -rL --include=*_test.odin "^#+test" odin`).** Four files lack the tag. Each owner adds the `#+test` line and changes nothing else, so platform conditions, test names and assertions stay as they are:

  | File | Existing first line | Owner (Step 4 adds it to `writePaths`) |
  |---|---|---|
  | `odin/dashboard_scene/scene_test.odin` | `package dashboard_scene` | `plan-sysmon-dashboard-panel` (wave 1) |
  | `odin/dashboard_scene/state/state_test.odin` | `package dashboard_state` | `plan-sysmon-dashboard-panel` (wave 1; panel-order is committed, so the `state/*` restriction no longer applies to this tag-only edit) |
  | `odin/dashboard_scene/state/compact_test.odin` | `package dashboard_state` | `plan-sysmon-dashboard-panel` (wave 1) |
  | `odin/resident_app/system_ids_test.odin` | `#+build darwin` (revision 12: `#+test` becomes line 1 and `#+build darwin` line 2, because `odin/resident_app/check.py:901–903` rejects any `*_test.odin` whose first line is not `#+test`; `usage_keyboard_test.odin` uses the same order) | `plan-sysmon-resident-settings` (session-5 wave 1B) |

  - Counts stay the same after tagging. The dashboard-panel plan records the `Finished N tests` counts of `odin test odin/dashboard_scene` and `odin test odin/dashboard_scene/state` from an untouched-tree baseline run before its first edit. After the edit, it requires the state count to be unchanged and the scene count to be the baseline plus its new tests.
  - The resident-app focused run still reports `resident_app.system_id_contract` and `resident_app.legacy_usage_bounds_contract`.
  - The `dashboard_scene` gate runs after wave 1. The `resident_app` and `gauge_app` gates run after wave 3, because their closures include `system_ids_test.odin`.
  - README rule 10 plan-local closures already reject `*_test.odin` and stay as the in-plan check.

**Aggregate gates and native stages (revisions 6–8, SYS-DES-11).**
- **Flag and mode alignment (Reconcile step 0b).** The pinned `odin test` defaults to `-o:minimal` unless `-o:` or `-debug` is given. Every `odin/gauge_app/app` and `odin/resident_app` test reached by a Reconcile aggregate must use both AppKit defines and an unoptimized mode taken from the repository mode convention (`scripts/check_modes.py`). The convention is:
  - inside an existing `modes=$(python3 -B scripts/check_modes.py modes) || exit 2` loop, keep `-o:"$mode"`;
  - in Python drivers that already import the helper (`odin/gauge_app/check.py:54`), use `"-o:" + check_modes.modes()[0]`, which is `none`;
  - `odin/resident_app/check.py` already gets its mode from `check_modes.select(("debug", "-debug"), …)` (line 60), so it changes no mode;
  - for single shell or Python invocations outside a mode loop, use the literal `-o:none`. This is the helper's unoptimized choice; check-modes rule C1 rejects only `speed`/`size`/`aggressive`, and C2 allows only the exact `modes=` assignment form for helper calls.

  Audit (`grep -nE "odin test" mise.toml` plus the drivers these aggregates reach):

  | Site | Task (aggregate path) | Add |
  |---|---|---|
  | `mise.toml:131` (`"$p/app"`) | `verify:codex-quota` (`test` run list) | `-o:none`, `-define:ODIN_TEST_THREADS=1` |
  | `mise.toml:184` | `verify:codex-quota` (mode loop) | `-define:ODIN_TEST_INLINE=true` |
  | `mise.toml:187` | `verify:codex-quota` (mode loop) | both defines |
  | `mise.toml:269` | `verify:dashboard-panels` | `-o:none`, `-define:ODIN_TEST_THREADS=1` |
  | `mise.toml:270` (`GAUGE_G2=baseline`, native) | `verify:dashboard-panels` | `-o:none` |
  | `mise.toml:507` | `verify:menu-usage` | `-o:none`, `-define:ODIN_TEST_THREADS=1` |
  | `mise.toml:550` (`run_odin` body; callers at 556–560 include `resident_app` and `gauge_app/app`) | `verify:settings-clarity` | `-o:none` |
  | `mise.toml:565` (native) | `verify:settings-clarity` | `-o:none` |
  | `mise.toml:627` | `manual:observed-usage` (manual, for consistency with §8.4.1) | `-o:none` and both defines |
  | `tests/settings_gesture.py:59–62` | `verify:settings-gesture` (dependency of `verify:resident-app`) | `"-o:none"`, `"-define:ODIN_TEST_THREADS=1"` |
  | `odin/gauge_app/check.py:641–652` (`test-app`, `g2-live`) | `verify:gauge-app` (`test` dependency) via `scripts/migration/verify.py` | `"-o:" + check_modes.modes()[0]` |
  | `odin/resident_app/check.py:53–58` `TEST_FLAGS` | `verify:resident-app` (`test` dependency) | `"-define:ODIN_TEST_THREADS=1"` |

  Already aligned, unchanged: `mise.toml:235/236/510/513/520/602/612` and the protected `scripts/migration/surface_live.py:104–108`.

  **Mode-only alignment (revision 8, SYS-DES-11).** Every other `odin test` reached by a required Reconcile gate (`[tasks.test].depends`, `[tasks.test].run` and the per-wave aggregates) gets the unoptimized mode too, so none falls back to `-o:minimal`. These packages are not AppKit hosts, so they get **no** AppKit define (the define audit above stays specific to `odin/gauge_app/app` and `odin/resident_app`):

  | Site | Task (aggregate path) | Add |
  |---|---|---|
  | `mise.toml:64` (`odin/tray_model/replay`) | `verify:resident-app` (`test` dependency) | `-o:none` |
  | `mise.toml:137` (`odin/usage_sources`) | `verify:codex-quota` (`test` run list; before the mode loop at :180) | `-o:none` |
  | `mise.toml:138` (`"$p"` = `odin/gauge_app`) | `verify:codex-quota` (before the mode loop) | `-o:none` |
  | `mise.toml:266` (`odin/dashboard_paint`) | `verify:dashboard-panels` | `-o:none` |
  | `mise.toml:267` (`odin/dashboard_scene`) | `verify:dashboard-panels` | `-o:none` |
  | `mise.toml:426` (`odin/usage_windows`) | `verify:usage-scalar` (`test` dependency) | `-o:none` |
  | `mise.toml:446` (`tests/usage_boundaries`) | `test:usage-boundaries` (`test` dependency) | `-o:none` |
  | `mise.toml:483` (`odin/dashboard_scene`) | `verify:chart-pan` (`test` run list) | `-o:none` |
  | `odin/gauge_app/check.py:687` (`ctl-pristine`) and `:701` (`ctl-mutant-killed`, `expect_code=1`) | `verify:gauge-app` (`test` dependency) | `"-o:" + check_modes.modes()[0]` (the helper is already imported at :54); `STRICT`, the mutant anchor, the expected exit code and the witness regex stay the same |

  Every line in this table sits outside a `$modes` loop. Each edit adds one argument and nothing else.

  Already explicit, unchanged (valid mode loops or explicit debug modes): `mise.toml:181/184/187/215/235/236/510/513/520/612`, the `run_odin` callers at `:600/602` that pass `-o:"$mode"`, `odin/tray_host/check.py:154/172/180` (flags from `MODES = check_modes.select(("debug", ["-debug", "-o:none"]), …)`) and `:554` (`-debug`), `odin/tray_model/check.py:646` (`opt` defaults to `-debug`, otherwise from `MODES`), `odin/dashboard_scene/check.py:176` and `odin/dashboard_paint/check.py:270/629/658/677` (`MODES`), `odin/gauge_app/check.py:480`, `odin/usage_sources/check.py`, `odin/usage_snapshot/check.py`, `odin/dashboard_surface/check.py`, `tests/login/verify.py:110`, and the protected `scripts/migration/surface_live.py:104` and `scripts/migration/verify.py:28`.

  Not reached by any required gate, unchanged: `tests/stage2_itf.py:22` (`test:itf`), `tests/stage3_quint_connect.py:38` (`test:quint`) and `odin/usage_windows/tools/verify.py:235/365` (manual `mise exec -- python …`, no task). `tests/negative.py` only runs `odin build`.

  Each change only adds flags. Test names, counts, `grep` assertions and every other flag stay the same.
  - **Owner:** the serial Reconcile stage, as one step (0b) after root preparation (0a) and before the committed-plan rechecks (0c) and wave 1. Step 4 amends README ownership first: Reconcile owns `mise.toml` (the AppKit table lines plus mode-only lines 64, 137, 138, 266, 267, 426, 446 and 483), `tests/settings_gesture.py`, `odin/gauge_app/check.py` (lines 641–652 plus 687 and 701) and `odin/resident_app/check.py` only for these additions. No other file joins step 0b. Afterwards `mise.toml` returns to `plan-sysmon-gauge-app`, which reads it fresh and layers its `verify:sys-metrics` edit on top, and the drivers return to their existing owners.
  - **Completion check:**
    - `grep -nE "odin test .*(gauge_app/app|resident_app|p/app)" mise.toml` shows both defines and an `-o:` on every line, and line 550 has `-o:none`;
    - `grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug"` prints only line 592, the `verify:settings-persistence` `run_odin` body, whose callers at 600/602 pass `-o:"$mode"` from the mode loop (revision 8). Before step 0b it prints 64, 131, 137, 138, 266, 267, 269, 270, 426, 446, 483, 507, 550, 565, 592 and 627 (pre-edit audit of this design);
    - the Python sites (`tests/settings_gesture.py:59–62`, `odin/gauge_app/check.py:641–652, 687, 701`, `odin/resident_app/check.py:53–58`) show the added flags;
    - `env -u ODIN_CHECK_RELEASE mise run verify:check-modes` exits 0 (log `tmp/sysmon-cpu-mem-20261227/reconcile/check-modes-alignment.log`).
- **Native stages.** These existing stages need a WindowServer session and are **kept unchanged**:
  - `verify:dashboard-surface` → `scripts/migration/verify.py:39–42` → protected `scripts/migration/surface_live.py:104–108`, which selects `resident_app.dashboard_surface_live`. This is the dedicated coverage of the user's chromeless-window work.
  - `verify:dashboard-panels` `GAUGE_G2=baseline/restore/corrupt/paired` (`mise.toml:270–275`).
  - The native fixtures at `mise.toml:520` (`verify:menu-usage`), `:565` (`verify:settings-clarity`) and `:612` (`verify:settings-persistence`).
  - The native smoke cases of `odin/resident_app/check.py` (`SMOKE_FILES`, line 1087).
  - `verify:gauge-app` → `scripts/migration/verify.py gauge_app` → `odin/gauge_app/check.py:646–657` stage `g2-live` (`GAUGE_G2=baseline`, requires `GAUGE_G2_OK`). It is reached through `[tasks.test].depends` (`mise.toml:288`), before the `test` run list starts.

  D15 applies only to the sysmon per-plan and focused gates. These stages are not suppressed. They run only inside their aggregate task in the serial Reconcile stage, in the foreground, with results recorded separately.
- **Reconcile order and recording.** Every aggregate runs as `env -u ODIN_CHECK_RELEASE -u GAUGE_G2 mise run <task> > tmp/sysmon-cpu-mem-20261227/reconcile/<task>.log 2>&1`, with the exit status recorded next to the log path:
  - after wave 1: `verify:tray-model`, `verify:dashboard-panels`;
  - after wave 2: `verify:tray-model`, `verify:tray-host`, `verify:dashboard-panels`;
  - after wave 3: `verify:gauge-app`, `verify:resident-app`, `verify:dashboard-panels`, `verify:sys-metrics` (added by gauge-app), `verify:safety`, `verify:check-modes`, then `test`.
- **Classifying a failure.**
  - A failure is `native-blocked` only when the first failing command in the log is one of the native stages above and the log shows that the WindowServer or AppKit session is unavailable. `native-blocked` is never a pass.
  - Any other failure is attributed to the plan whose diff caused it and goes back for serial repair.
- **Full-suite recovery (`test`).**
  1. **Original result.** Run `env -u ODIN_CHECK_RELEASE -u GAUGE_G2 mise run test > tmp/sysmon-cpu-mem-20261227/reconcile/test.log 2>&1` and record its exit status. Neither the status nor the log is ever overwritten or replaced.
  2. **Locate the failure.** On a non-zero exit, find the first failing task in `test.log`. mise runs `[tasks.test].depends` (`build:port-raven`, `verify:gauge-app`, `verify:usage-sources`, `verify:usage-snapshot`, `verify:resident-app`, `verify:ui-boundary`, `build:cli`, `verify:usage-scalar`, `test:usage-boundaries`, `verify:check-modes`) before any `[tasks.test].run` entry.
  3. **Failure in `depends`.** The run list never started. Reconcile runs **every** dependency individually, in the listed order: `env -u ODIN_CHECK_RELEASE -u GAUGE_G2 mise run <dep> > tmp/sysmon-cpu-mem-20261227/reconcile/test-dep-<dep>.log 2>&1`. A dependency can abort its siblings, so even those that appeared to pass are rerun. Reconcile then runs **every** `[tasks.test].run` entry individually from the **first** entry, in order, each logged to `reconcile/test-run-<NN>.log` with its exit status.
  4. **Failure in `run`.** The dependencies passed. Reconcile runs each run-list entry **after** the failing one, individually and in order, with the same logging.
  5. **Native results.** For every `native-blocked` result, record the stage, its log and the reason. If the failing stage is `verify:dashboard-surface` or the dependency `verify:gauge-app` (stage `g2-live`), also run that task on its own: `reconcile/verify-dashboard-surface.log` or `reconcile/test-dep-verify-gauge-app.log`.
  6. **Report:**
     - the original `mise run test` exit status and `tmp/sysmon-cpu-mem-20261227/reconcile/test.log`;
     - each individual dependency and run-entry result with its log path;
     - the list of native stages that still need a rerun in a WindowServer session.

     The full suite counts as passed only when the original run exits 0. Individual reruns add evidence; they never turn a failed suite into a pass.
**Required tests**:
- **sys_metrics, CPU**:
  - Wraparound: prev `0xFFFF_FFFD`, +7 busy, +3 idle → 700‰.
  - A reset delta > 2^31 → absent, then rebaseline.
  - Zero delta → absent.
  - Core count change → absent.
  - `ncores > MAX_CORES` → absent.
  - Elapsed gap > 2.5 s → absent and rebaselined.
  - `cpu_reset` then a sample only 1 s later → absent (baseline). The next sample gives the exact value from the new baseline. `cpu_reset` leaves `ncores`, `prev` and `prev_ns` unchanged apart from `has_prev`.
  - Round-half-up neighbors at 1/2000 boundaries. busy = total → 1000.
  - Nice-only (6 nice, 4 idle) → busy 600, nice 600, user 0, system 0, idle 400.
- **sys_metrics, history**:
  - Uninterrupted 1 s cadence for 61 samples → 60 points, the oldest aged 59 s.
  - Skipped interval (3 s): the plot shows gap columns, CPU rebaselines, and ages match elapsed time.
  - 120 s stall then one sample → exactly one point; every pre-stall point expired.
  - Capacity eviction never removes a point aged < 60 s.
- **sys_metrics, memory**:
  - `used + available == total`.
  - Purgeable > internal saturates at zero.
  - Multiplication overflow → absent.
  - Invalid swap → `swap_present=false` with memory still present.
  - Valid `0/0` swap stays present.
- **sys_metrics/darwin**: live smoke test.
  - Two samples 1 s apart: `cpu_ok`, `ncores ≥ 1`, `vm_ok`, `mem_total > 0`, `used ≤ total`, `now_ns` increasing.
  - The VM reply decoder, as a file-private seam test: a 38-word reply is accepted; a 35-word reply (short) gives `vm_ok=false` while `cpu_ok` and `swap_ok` are kept; a failing return code gives `vm_ok=false`.
  - 1,000 `sample` calls: resident size grows ≤ 1 MiB (proves `vm_deallocate`).
  - Calling `sampler_destroy` twice is safe.
  - The layout and offset `#assert`s compile.
- **tray_model**:
  - A zero `System_Input` leaves every pinned hash and entry list identical.
  - Strip-bit combinations, widths, order and the slash. Mask tables, `NN%` glyphs, 1x reduction. A 67-entry fixture. Validation rejections. The never-empty strip for all masks.
  - Worst-case labels: memory 73 bytes and CPU 44 bytes, both `≤ SYSTEM_LABEL_MAX` (128). The legacy 12-item width stays `3682`; 12 items plus both system items with 4-glyph labels give `STRIP_MAX_W = 3890` (`model_more_test.odin`).
  - Remaining rate: the §8.4 test list (`remaining_test.odin`, the updated replay oracle and the gauge_app pixel-direction tests).
  - **Equality cases**: identical projected output → no generation change. Same memory % with `11.2 → 11.3 GB` → `.VendorRows` only. Swap tenths change → `.VendorRows`. Strip % change → `.StripKey`.
- **tray_host**: mapping with system rows, 67-row and 1945-wide fixtures, and the `published` filter.
- **resident_app**:
  - `system_correct_allowed` truth table. No correction while `model_prefs_dirty`, while `candidate != 0`, while behind or while quitting. Snapshot updates carry `system_tray`. A same-turn poll is routed before the correction.
  - `set_system` pushes on Live, on reopen, and while collapsed.
  - Settings geometry: existing bounds unchanged; the Memory row hidden at 300×320.
  - Keyboard at 960×720: from Show/Hide all, Tab visits CPU Menu → CPU Icon → CPU Value → Mem Menu → Mem Icon → Mem Value → Back. Shift-Tab reverses. At 300×320 Tab skips the hidden Memory row. Space/Return toggles only the submitted visible focus. A queued Tab followed by Space is inert.
- **dashboard_scene**:
  - 5-panel order: `valid`, `step`, encode/decode including the legacy 4-byte form. Collapsed bit 4.
  - System panel heights. 128 cores at the narrowest resident width: all 128 bars visible and hoverable. Quad budget.
  - Hover: a historical tooltip uses the selected point's `mem_used` even when it differs from the current frame. Gap tooltip. `set_system` rollback.
- **gauge_app/app**:
  - `system-monitor-v1` missing, invalid and valid cases.
  - Cadence (`system_turn` with injected `now` and a fake sampler): the first demand samples immediately; ≥ 1 s spacing; one sample per resumed turn after a stall; stops without demand.
  - **Quick toggle**: last sample at 59.0 s, demand off at 59.1 s, on at 59.2 s. No sample at 59.2 s or 59.9 s; `next_due_ns` is still 60.0 s. Exactly one sample at 60.0 s, whose CPU is absent (reset baseline), and a CPU value at 61.0 s. With 60 prior points at 1 s spacing, the 60.0 s push only removes the expired point.
  - **Elapsed resume**: last sample at 2.0 s, demand off for 3.0 s, back on at 5.0 s. Sample in that same turn with CPU absent (reset baseline), and a value at 6.0 s.
  - The rising edge calls `cpu_reset` exactly once. Neither the falling edge nor steady demand calls it.
  - `idle_timeout_ms` bound. Toggles persist and route.

## 11. Rollout constraints

- Do not modify, revert or stage the six preserved files: `odin/dashboard_surface/design.md`, `odin/dashboard_surface/tests.md`, `odin/resident_app/dashboard.odin`, `odin/resident_app/dashboard_surface_live_test.odin`, `odin/resident_app/dashboard_test_hooks.odin`, `scripts/migration/surface_live.py`. None needs editing: the keyboard path reaches the new IDs through symbolic `USAGE_BACK` (§7). Integration goes through `app.odin`, `tray.odin`, `usage.odin`, `settings*.odin`, `types.odin` and the new `system.odin`. Stage files explicitly. `gitPush=false`.
- No `vendor/gekko` change. Prefer `odin check` and focused `odin test -o:none`. Generated traces and binaries go under `.raven`. Production files stay < 1,000 lines; System rendering lives in a new `dashboard_scene/system_panel.odin`.
- **Plan topology (revision 4)**. Step 4 applies these deltas. Each existing plan keeps its tasks and paths.
  - `plan-sysmon-policy-guard` and `plan-sysmon-panel-order` are in HEAD `350bb50`. They are not reimplemented. Their integration is checked again (policy guard 22/22; panel order 21, 62 and 146 tests, with the gauge_app run using the §10 AppKit defines), and they are archived out of `impl-plans/active` at Step 8 together with the eight remaining plans.
  - `plan-sysmon-tray-model` (wave 1): adds `odin/tray_model/model_more_test.odin` to `writePaths` and moves the label limit from 64 to 128 bytes (its §4 "Labels" and §7 "labels" lines).
  - `plan-sysmon-gauge-app` (wave 3): its `odin test odin/gauge_app/app` gate adds `-define:ODIN_TEST_INLINE=true`.
  - **AppKit recheck handoff (SYS-DES-09)**. Two existing runnable commands still pass only `-define:ODIN_TEST_THREADS=1`:
    - `impl-plans/active/plan-sysmon-panel-order.md:99` (`-out:R/gauge_app_order_test`)
    - its dispatch counterpart, `impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json:207`

    Step 4 replaces both with the flagged integration-only recheck below and applies the same flags to the `plan-sysmon-gauge-app` plan gate (line 142) and its dispatch gate:
    ```
    odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-panel-order/gauge_app_order_test
    ```
    - Its log is `tmp/sysmon-cpu-mem-20261227/plan-sysmon-panel-order/gauge_app_order_test.log`, with the exit status recorded. Exit 0 (146+ tests) is required before archive.
    - Panel-order stays out of implementation fanout. This recheck and the policy-guard 22/22 recheck are integration-only gates, and their results are kept for the Step 8 archive.
    - Completion check for Step 4: `rg -n 'odin test odin/gauge_app/app' design-docs/specs/design-system-monitor.md impl-plans/active` shows no runnable invocation without both `-define:ODIN_TEST_INLINE=true` and `-define:ODIN_TEST_THREADS=1`. Each such invocation also has `-o:none` and an `-out:` under the owning plan's generated root `.raven/sysmon-cpu-mem-20261227/<planId>/` (revision 6), with its log under `tmp/sysmon-cpu-mem-20261227/<planId>/`.
  - **New `plan-menubar-remaining-rate`** (wave 2, `dependsOn: [plan-sysmon-tray-model]`) implements §8.4. It is a separate plan, so that tray-model keeps its original tasks. It runs serially after tray-model because both write `odin/tray_model/project.odin`, `model_more_test.odin`, `design.md` and `tests.md`; README rule "two owners only along a dependency" holds.
    - `writePaths`: `odin/tray_model/remaining.odin` (new), `remaining_test.odin` (new), `project.odin`, `model_edge_test.odin`, `model_more_test.odin`, `model_test.odin`, `replay/main.odin`, `replay/strip_oracle.odin`, `replay/strip_oracle_test.odin`, `design.md`, `tests.md`, `odin/gauge_app/app/usage_test.odin`, `odin/gauge_app/app/observed_usage_test.odin`, its progress log, and `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate`.
    - The README rule-9 sibling table gains wave-2 rows: tray-host, dashboard-panel and resident-contract compile `odin/tray_model` while this plan edits it.
    - Its Reconcile gate after wave 2 is `mise run verify:tray-model` (Lean, oracle, Quint replay, deps-py).
    - `project.odin` stays < 1,000 lines: `chart_fraction` (≈50 lines) is removed and the new logic goes into `remaining.odin`.
  - The dispatch JSON (`impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json`) and the README wave table are reconciled with these write scopes.
- **Plan topology (revision 5, session 3)**. This supersedes the revision-4 wave numbers. Plan IDs, `writePaths`, contracts and tests are unchanged, apart from the deltas listed below. Step 4 applies them to the plans, `README-sysmon.md` and the dispatch JSON.

  | Wave | Plans (parallel) | dependsOn |
  |---|---|---|
  | committed (archive only) | `plan-sysmon-policy-guard`, `plan-sysmon-panel-order`, `plan-sysmon-core`, `plan-sysmon-darwin-sampler`, `plan-sysmon-resident-contract` | – |
  | 1 | `plan-sysmon-tray-model`, `plan-sysmon-dashboard-panel` | committed plans only |
  | 2 | `plan-menubar-remaining-rate`, `plan-sysmon-tray-host` | `plan-sysmon-tray-model` |
  | 3 | `plan-sysmon-resident-app`, `plan-sysmon-gauge-app` | `plan-sysmon-dashboard-panel`, `plan-sysmon-tray-host`, `plan-menubar-remaining-rate` |
  | archive | move all 11 plan files, plus `README-sysmon.md` and `sysmon-cpu-mem-20261227-dispatch.json`, from `impl-plans/active/` to `impl-plans/completed/` (the existing archive directory) | after the wave-3 integration review |

  - Each plan finishes the HEAD `2406274` scaffolding (§1) instead of recreating it. Before editing, the plan reads the current file and keeps the committed names and contracts.
  - Sibling overlaps (README rule 9):
    - wave 1: dashboard-panel `odin check odin/resident_app` compiles `odin/tray_model`, which tray-model is editing;
    - wave 2: tray-host `odin test odin/tray_host` compiles `odin/tray_model`, which remaining-rate is editing; remaining-rate's `odin/gauge_app/app` runs compile `odin/tray_host`, which tray-host is editing;
    - wave 3: resident-app and gauge-app compile each other's packages.
  - `plan-menubar-remaining-rate` deltas (§8.4.1):
    - the observed test window set becomes `{0,1,2,3,4,5,7,8}`;
    - add the always-on `gemini_5h_strip_shows_remaining` case and the 11-chart iteration assertion;
    - add the observed fixture gate. The fixture and the test binary go under its generated root `.raven/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/`, and the log under `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/`;
    - its formal-check command (plan §8 command 5) adds the four §12.2 `cov-*` commands, with logs in `tmp/sysmon-cpu-mem-20261227/plan-menubar-remaining-rate/design-check/`. The README wave-2 Reconcile replay adds the same lines.
  - `plan-sysmon-resident-app` delta: its `odin test odin/resident_app` gate follows the §10 `resident_app` test policy (both AppKit defines and a literal focused list).
- **Revision 6 deltas (Step 3 review comm-000106).** Step 4 applies them to the plans, `README-sysmon.md` and the dispatch JSON **together**, before any wave is dispatched:
  - **Outputs (SYS-DES-13).** In every plan, README rules 3, 6 and 10, and the dispatch JSON:
    - `-out:` paths, closure exports (`R/deps-<tag>` → `G/deps-<tag>`) and the observed fixture move to the generated root `G = .raven/sysmon-cpu-mem-20261227/<planId>/`;
    - logs stay in `L = tmp/sysmon-cpu-mem-20261227/<planId>/`;
    - `artifactRoots` and `writePaths` list both roots, with `G` in logical and resolved form (§10);
    - README rule 3's "never write to `.raven/`" becomes "write only inside your own `G`; never run the shared Raven-home writers".
  - **Dependency gates (SYS-DES-12).**
    - Reconcile uses the explicit `deps.py` list in §10. `mise run verify:packages` is removed everywhere.
    - `plan-sysmon-dashboard-panel` adds `odin/dashboard_scene/scene_test.odin`, `odin/dashboard_scene/state/state_test.odin` and `odin/dashboard_scene/state/compact_test.odin` to `writePaths` (a `#+test` line only), adds the `odin/dashboard_scene/state` test gate, and records the baseline and after counts.
    - `plan-sysmon-resident-app` adds `#+test` to `odin/resident_app/system_ids_test.odin` under `#+build darwin`.
  - **Aggregate flags and native stages (SYS-DES-11).**
    - Revision 7 adds Reconcile steps 0a, 0b and 0c to the README:
      - 0a: root preparation, including the five archive-only plans and `tmp/sysmon-cpu-mem-20261227/reconcile`;
      - 0b: flag and mode alignment. It owns only the define and `-o:` additions in the two §10 tables (AppKit and, from revision 8, mode-only), across `mise.toml`, `tests/settings_gesture.py`, `odin/gauge_app/check.py` and `odin/resident_app/check.py`. Revision 8 extends the handoff with the exact mode-only additions: `-o:none` on `mise.toml:64, 137, 138, 266, 267, 426, 446, 483` and `"-o:" + check_modes.modes()[0]` on `odin/gauge_app/check.py:687, 701`. Step 4 amends serial ownership before it assigns these edits; the file set does not grow;
      - 0c: the committed-plan rechecks, with binaries in each archive-only plan's `.raven/sysmon-cpu-mem-20261227/<planId>/` and logs in its `tmp/sysmon-cpu-mem-20261227/<planId>/`.
    - The README Reconcile list follows the §10 order, recording, native-stage classification and the full-suite recovery that covers both `[tasks.test].depends` and `[tasks.test].run`.
    - The eight `deps.py` lines are copied verbatim, with no shell variable.
    - `plan-sysmon-gauge-app` reads `mise.toml` fresh after the alignment step and keeps the added defines.
  - **Memory bar (SYS-DES-14).** `plan-sysmon-dashboard-panel` §4/§7 implements §9.2.1: prefix-clamped used segments, Cached bounded by available, Free as the remainder, one shared edge helper for drawing and hover, and fixtures (a)–(c).
  - Committed-plan rechecks before the archive: the existing policy-guard and panel-order integration commands (§11, revision 4), plus the resident-contract focused run (§10) and the core/darwin package tests from §10.
  - The six preserved files keep their pre-session SHA-256 (README Reconcile step 5). No plan stages them or `tmp/`.

## 12. Acceptance invariant and formal design check

**Invariant `safe`** (`.riela/design-check/system_monitor_design.qnt`, revision 3) holds across all reachable transitions. Time is in deciseconds: `WINDOW = 600`, `INTERVAL = 10`, `MAX_GAP = 25`.

The model's state includes `now`, `lastAt` (the deadline is `lastAt + INTERVAL`), `demand` and `resetPending`. It has these transitions:
- **Sampling**, `sampleWith(dt, …)` at `t = now + dt` with `dt ≥ 0`. It is enabled only when `dueAt(t)`, i.e. `demand ∧ t − lastAt ≥ INTERVAL`. The step kind is decided in this order: baseline, then resume (`resetPending`), then core-count change, then elapsed gap (`t − lastAt > MAX_GAP`), then reset, zero delta and value. Simulated `dt` values: 0, 1, 1.5, 3, 61 and 120 s.
- `tickWith(dt)`: time passes with no sample. `dt` is 0.1 or 0.5 s.
- `demandWith(b)`: leaves `lastAt` unchanged. A rising edge sets `resetPending`.
- **Tray**: offer, authoritative update (native success or failure), deferred activation, frame, prefs edit, guarded system correction (native success or failure), resync and quit.

`safe` is the conjunction of:
1. `histBounded`: `hist.length() ≤ 60` and `lastAt ≤ now`. Every point has `0 ≤ lastAt − at < WINDOW` and a CPU value that is `NONE` or in `[0,1000]`. Timestamps are strictly increasing.
2. `deadlineHonoured`: consecutive points are ≥ `INTERVAL` apart, including across demand toggles (SYS-DES-04).
3. `noLiveEviction`: capacity eviction never discards a point aged < 60 s. Capacity stays at 60.
4. `countersInRange`, `cpuExact` (`value` steps satisfy `0 < T`, `B ≤ T` and `v·2T ≤ 2000B+T < (v+1)·2T`), and `noValueWithoutDelta`. Baseline, resume, cores, gap, reset and zero steps carry no CPU value. A value therefore needs a held baseline, no pending reset and `t − lastAt ≤ 2.5 s`.
5. `correctionSafe`: a system correction happens only under the modeled guard. It preserves `accepted`, `modelToggle` and `prefsDirty` (= false), and sets `modelSys = sysWanted`.
6. `stripNonEmpty`.

**Guard coverage (SYS-DES-01)**:
- Modeled directly: `accepted > 0`, `candidate == 0`, `!prefsDirty`, `!behind`, `!quitting`, `sysWanted ≠ modelSys`. `quit` also stands for `tray_model_closed`, since quit is the only path that closes the tray model.
- Omitted: `initialized && attached`, `terminal == .None`, `phase != .Done`. These are extra conjuncts of the production predicate. Leaving them out only enlarges the set of enabled corrections, so `correctionSafe` proven for the model implies it for production. Their truth-table coverage is a `resident_app` unit test (§10).

**Lean** (`.riela/design-check/SystemMonitorDesign.lean`, core Lean 4, no `sorry`/`admit`/axioms): `modsub_lt`, `modsub_wrap`, `roundPermille_le`, `roundPermille_nearest`, `push_length_le`, `push_full_evicts`, `push_not_full_keeps`, `push_ends_with`, `expire_ages_lt_window`, `used_le_total`, `used_add_available`, `memPercent_le`, `systemCorrect_preserves`, `systemCorrect_blocked_when_dirty`, `strip_never_empty`, `decodePrefs_valid`, plus `#print axioms`.

**Replay** from the repository root. Model sources are gitignored by `/.riela/*`, and logs go to `.raven/design-check/` (generated output, per AGENTS.md).

There are no pipes. Each tool's own exit status is captured directly and written to `sysmon-status.txt`. Each log holds the complete combined stdout and stderr. The script exits non-zero if any command failed, so a failing tool can no longer be masked the way `cmd | tee` masked it in revision 2 (`false | cat` exits 0).
```sh
#!/bin/sh
dir=.riela/design-check
out=.raven/design-check
mkdir -p "$out" || exit 1
: > "$out/sysmon-status.txt" || exit 1
fail=0
check() {                       # check <name> <command...>
  name=$1; shift
  "$@" > "$out/sysmon-$name.log" 2>&1
  rc=$?
  printf '%s exit=%s\n' "$name" "$rc" >> "$out/sysmon-status.txt"
  [ "$rc" -eq 0 ] || fail=1
}
check quint-version quint --version
check lean-version  lean --version
check typecheck quint typecheck "$dir/system_monitor_design.qnt"
check test      quint test --backend rust --match 'Test$' "$dir/system_monitor_design.qnt"
check run       quint run --backend rust --invariant=safe --max-samples 300 --max-steps 80 --seed=0x5157 --verbosity 1 "$dir/system_monitor_design.qnt"
check lean      lean "$dir/SystemMonitorDesign.lean"
cat "$out/sysmon-status.txt"
exit "$fail"
```
Acceptance criteria:
- the script exits 0, and every line of `sysmon-status.txt` reads `exit=0`;
- `sysmon-test.log` lists all 10 directed tests as passed;
- `sysmon-run.log` reports no violation of `safe` at seed `0x5157`, 300 samples and 80 steps;
- `sysmon-lean.log` shows no errors and axioms limited to `propext`, `Quot.sound` (and `Classical.choice` if it appears).

Directed Quint tests (10). Each ends with `.expect(… and safe)`:
- `wrapTest`: 700‰ across the 2^32 wrap.
- `resetTest`: a delta > 2^31 is absent, then the value is 500‰.
- `zeroDeltaTest`
- `coreChangeTest`
- `evictionTest`: samples from 1 s to 61 s at 1 s spacing → 60 points, the oldest at 2 s, and no live eviction.
- `skipTest`: a 3 s gap → rebaseline, a point at 5 s, then 750‰.
- `stallTest`: 120 s → one point.
- **`quickToggleTest`** (SYS-DES-04). Samples run from 1 s to 60 s (60 points). Demand goes off at 60.1 s and back on at 60.2 s. The test expects:
  - at 60.2 s: `¬due`, `¬dueAt(60.9 s)`, `dueAt(61.0 s)` and `resetPending`;
  - the sample at 61.0 s has kind `resume`, CPU `NONE`, 60 points, the oldest at 2 s, the newest at 61 s, and the reset consumed;
  - at 62.0 s: 750‰, with the oldest point at 3 s.
- **`resumeElapsedTest`**: demand goes off after the 2 s sample and returns at 5 s, when the sample is due. The `dt = 0` sample has kind `resume` (which takes precedence over `gap`), then 250‰.
- `gateTest`

**Evidence log**:
- **Revision 1, reviewer run** (Quint 0.35.0, Lean 4.36.0, from the Step 3 transcripts): typecheck, test and run all exited 1 with QNT101 (the reserved name `fail` used as a parameter at lines 137/181). `lean` exited 0 with 3 deprecation warnings, and its axioms were limited to `propext` and `Quot.sound`.
- **Revision 2 changes**: the parameters are renamed `nativeFail`. `update` is renamed `authUpdate`. The parameter `is` is renamed `idles`. Elapsed time, expiry, `noLiveEviction` and two directed tests are added. `expire_ages_lt_window` is added to Lean.
- **Revision 2, reviewer run** (comm-000006, source SHA-256 `4648693e…`): typecheck, test and run all exited 1. The errors were QNT200 at `sampleWith` (line 106) and QNT000 at `wrapTest` (line 241), both caused by the ungrouped `liveEvicted' = liveEvicted or evictsLive(kept)`, which parses as `(liveEvicted' = liveEvicted) or …`. `lean` exited 0 (source `9cc4fe97…`, unchanged in revision 3). The reviewer's probe also showed that `cmd | tee` masked the exit status.
- **Revision 3 changes**:
  - The assignment is grouped as `liveEvicted' = (liveEvicted or evictsLive(kept))`. This is the repository idiom; see `odin/gauge_app/prefs.qnt`, `touch_r' = (touch_r or fld == 0)`.
  - The time model is now in deciseconds, with `lastAt`, `demand`, `resetPending`, `tickWith`, `demandWith`, `dueAt` and `deadlineHonoured`.
  - Two directed tests are added (`quickToggleTest`, `resumeElapsedTest`), and the 8 existing tests are rescaled.
  - The replay is rewritten without pipes.
  - `safe` is strengthened, not weakened, and capacity stays at 60.
- **Revision 3 Step 2 status**: in this sandbox, `quint --version` and `lean --version` returned "This command requires approval" again, with no exit code and no log. Revision 3 is therefore **unverified (blocked), not passed**. Acceptance is the replay above exiting 0 under the stated criteria.

### 12.1 Remaining-rate check (revision 4)

**Invariant `remainingSafe`** (`.riela/design-check/menubar_remaining.qnt`, gitignored scratch like the revision-3 model) is the conjunction of:
- `windowsConsistent`: for the 5-hour and weekly windows, the strip item is present iff the dropdown percent is present, its label equals the dropdown percent, the label is in `[0,100]` and the fill is in `[0,1000]` permille.
- `creditConsistent`: the same for a credit account (remaining `clamp(100 − used)`).
- `budgetComplement`: with a positive budget, sample and set budget, `remN + usedN == budget`, the label is in `[0,100]`, spend ≥ budget gives `0`, spend ≤ 0 gives `100`; otherwise no item.
- `systemUtilization`: the CPU label equals the sampled CPU %, and memory % is used % (≤ 100, and 100 at used = total).

State: two windows, one credit account, a budget, CPU and memory. Initial state is all absent. Transitions: `setWin5`, `setWeekly`, `setCred` (tenths ∈ {−5, 0, 0.5, 12.5, 28.5, 30, 70, 99.5, 100, 120} %, with present/absent flags), `setBud` (spend ∈ {−1.00 … 2.50}, budget ∈ {−0.01, 0, 0.01, 1.00, 3.00}), `setSystem` and stutter. Failure cases covered: remaining absent with used present, non-positive budget, out-of-range values, over-budget spend.

Directed tests (6, each ending in `.expect(… and remainingSafe)`):
- `oldDiffersTest`: the revision-3 used-based strip shows 30 while the dropdown shows 70 (non-vacuity); the new strip shows 70.
- `remainingAbsentTest`, `clampTest` (−0.5 → 0, 120 → 100, 28.5 → 29 on both surfaces), `creditTest` (used 32 → 68), `budgetTest` (75, 0, 100, absent) and `systemTest` (CPU 23, memory 11/32 → 34).

**Lean** (`.riela/design-check/MenubarRemaining.lean`, core Lean 4, no imports, `sorry`, `admit` or axioms): `strip_eq_drop_win`, `win_absent_without_remaining`, `strip_eq_drop_cred` (through `clamp_idem`), `pct_le_100`, `pct_nonneg`, `rem_add_used`, `over_budget_zero`, `no_spend_full`, `rem_antitone`, `remLabel_le`, `remLabel_overspent` and `cpu_label_is_utilization`, plus `#print axioms`. Assumption: the proof covers the exact rational remaining budget. The Odin `1.0 - budget_fraction` approximation is bounded in §8.4.

**Replay** (append to the §12 script before `cat`, same `check` helper, logs under `.raven/design-check/`):
```sh
check rem-typecheck quint typecheck "$dir/menubar_remaining.qnt"
check rem-test      quint test --backend rust --match 'Test$' "$dir/menubar_remaining.qnt"
check rem-run       quint run --backend rust --invariant=remainingSafe --max-samples 500 --max-steps 40 --seed=0x5250 --verbosity 1 "$dir/menubar_remaining.qnt"
check rem-lean      lean "$dir/MenubarRemaining.lean"
```
Acceptance: every `rem-*` line in `sysmon-status.txt` reads `exit=0`; `sysmon-rem-test.log` lists 6 passed tests; `sysmon-rem-run.log` reports no violation of `remainingSafe` at seed `0x5250`, 500 samples and 40 steps; `sysmon-rem-lean.log` has no errors and the axioms are limited to `propext`, `Quot.sound` (and `Classical.choice` if it appears).

**Evidence log (§12.1)**:
- **Revision 4, first Step 2 run**: in the author sandbox, `quint --version`, `lean --version` and `mise exec -- quint --version` each returned "This command requires approval", with no exit code and no log.
- **Revision 4, Step 3 reviewer run** (comm-000059; Quint 0.35.0, Lean 4.36.0).
  - Baseline: the revision-3 replay passed. `typecheck` exit 0, `test` exit 0 (10 passing), `run --invariant=safe` exit 0 (no violation at seed `0x5157`, 300 samples, 80 steps), `lean SystemMonitorDesign.lean` exit 0 (axioms `propext`, `Quot.sound`).
  - New model, source `54f19bea…`: all three Quint commands exited 1 with **QNT101**. The nondeterministic binder `enabled` at line 100 (`setCred`) collides with a Quint built-in (SYS-DES-07).
  - New proof, source `d2a665b8…`: `lean MenubarRemaining.lean` exited 1 at `remLabel_le` (`sorryAx`). `Nat.div_le_of_le_mul` demanded `201 ≤ 200` at spend 0, budget 1 (SYS-DES-08).
- **Revision 4, round-2 changes**:
  - Quint:
    - `nondet enabled` is renamed `creditEnabled`. It still fills the `enabled` record field, so the credit enabled and disabled cases are kept.
    - The `Bud` field `set` (also a Map built-in name) is renamed `budgetSet`.
    - Record literals after `if (…)` are replaced by the constructors `someOpt`/`mkItem`.
    - The `budgetComplement` branch is grouped with `and { … }`.
    - The `cpuItem` parameter is renamed `cpuPresent`.
    - All 6 directed tests and every `remainingSafe` conjunct are unchanged in meaning.
  - Lean: `remLabel_le` keeps its statement. A zero budget is discharged by `simp` (`x / 0 = 0`). For a positive budget the proof uses `0 < 2*b`, `rem_le` and `Nat.div_lt_iff_lt_mul` to show the quotient is `< 101`, the same pattern as `SystemMonitorDesign.lean:40`.
- **Round-2 Step 3 reviewer run** (comm-000061). Current sources: `menubar_remaining.qnt` SHA-256 `5bbb2994…6440`, `MenubarRemaining.lean` SHA-256 `8ca4deb8…171c`.
  - `quint typecheck` exited 0.
  - `quint test --backend rust --match 'Test$'` exited 0 (6 passing).
  - `quint run --backend rust --invariant=remainingSafe --max-samples 500 --max-steps 40 --seed=0x5250` exited 0 (no violation).
  - `lean MenubarRemaining.lean` exited 0, with axioms limited to `propext` and `Quot.sound`.
  - SYS-DES-07 and SYS-DES-08 are verified resolved. Those sources are unchanged since. The persisted `.raven/design-check/` replay artifacts are produced when the extended §12 script runs, at the latest in the Reconcile stage.
- **Round-2 Step 2 status (historical)**: the author sandbox returned "This command requires approval" for `quint --version`, so these sources were unverified at authoring time. Acceptance needs the extended §12 script to exit 0 for the current sources with logs `.raven/design-check/sysmon-rem-{typecheck,test,run,lean}.log` and `sysmon-status.txt`. The QNT101 and `sorryAx` baselines above stay recorded.

### 12.2 Per-chart coverage check (revision 5)

**Invariant `chartRemainingSafe`** (`.riela/design-check/menubar_chart_coverage.qnt`, gitignored scratch) is the conjunction of:
- `everyChartConsistent`: for **every** chart 1–11, the strip item read through the `chart_remaining` mapping is present iff the dropdown percent is present. Its label equals the dropdown percent and is in `[0,100]`, and its fill is in `[0,1000]`.
- `observedCoverage`: the observed window set `{0,1,2,3,4,5,7,8}` and credit set `{6,9,10}` partition indices 0–10. Each index *i* mutates the source of chart *i*+1. Windows are never credit sources and credits always are. Index 4 is a window, and its source is Gemini 5h (id 6).
- `observedDirection`: after an observed mutation, the fill moves with remaining for windows and against `used` for credits.

State: 15 sources (5 providers × {5h, weekly, credit}), each `{present, creditOn, used, rem}`, plus the last observed mutation. Initial state: everything absent. Transitions:
- `setAny`: any source, with presence flags and tenths ∈ {−5, 0, 0.5, 12.5, 28.5, 30, 32, 70, 99.5, 100, 120} %;
- `mutateAny`: an observed index and a new value. It is enabled only when the field it mutates is present, the same skip the test uses;
- stutter.

Failure cases covered: remaining absent with used present, out-of-range values, disabled credits, and the revision-4 list without index 4 (`oldListTest`, non-vacuity).

Directed tests (5): `gemini5hTest`, `gemini5hUsedOnlyTest`, `oldListTest`, `allChartsTest`, `creditTest`.

**Lean** (`.riela/design-check/MenubarChartCoverage.lean`, core Lean 4, no imports, `sorry`, `admit` or axioms):
- `obs_matches_chart`, `obs_covers_all`, `kinds_agree`, `gemini_5h` and `old_list_misses_gemini_5h`, by `decide` over the explicit tables;
- `fill_mono`, `cred_fill_anti` and `fill_range`, by `omega`;
- `#print axioms` for each.

Assumption: per-source label equality and rounding are already proven in `MenubarRemaining.lean` (§12.1). This proof covers the chart and index mapping and the fill direction.

**Replay** (append to the §12 script before `cat`, same `check` helper):
```sh
check cov-typecheck quint typecheck "$dir/menubar_chart_coverage.qnt"
check cov-test      quint test --backend rust --match 'Test$' "$dir/menubar_chart_coverage.qnt"
check cov-run       quint run --backend rust --invariant=chartRemainingSafe --max-samples 500 --max-steps 30 --seed=0x4335 --verbosity 1 "$dir/menubar_chart_coverage.qnt"
check cov-lean      lean "$dir/MenubarChartCoverage.lean"
```
Acceptance: every `cov-*` line in `sysmon-status.txt` reads `exit=0`. `sysmon-cov-test.log` lists 5 passing tests. `sysmon-cov-run.log` reports no violation at seed `0x4335`, 500 samples and 30 steps. `sysmon-cov-lean.log` has no errors, and its axioms are limited to `propext`, `Quot.sound` (and `Classical.choice` if it appears).

**Evidence (revision 5, author run)**: in the Step 2 sandbox, `quint --version`, `lean --version`, `mise exec -- quint --version`, `quint typecheck .riela/design-check/menubar_chart_coverage.qnt`, `lean .riela/design-check/MenubarChartCoverage.lean` and `shasum` each returned "This command requires approval", with no exit code and no log. The new sources are therefore **unverified (blocked), not passed**. Acceptance requires the replay above to exit 0 in Step 3 or, at the latest, in the wave-2 Reconcile stage. The §12 and §12.1 sources are unchanged in revision 5.

**Evidence (revision 5, Step 3 reviewer run, comm-000106; Quint 0.35.0, Lean 4.36.0)**:
- Sources: `menubar_chart_coverage.qnt` SHA-256 `30e936ab…bf65`, `MenubarChartCoverage.lean` SHA-256 `92d1917a…dd18b`.
- `cov` checks: `quint typecheck` exited 0; `quint test --backend rust --match 'Test$'` exited 0 (5 passed); `quint run --invariant=chartRemainingSafe --max-samples 500 --max-steps 30 --seed=0x4335` exited 0 (no violation); `lean` exited 0 (8 theorems, axioms `propext`, `Quot.sound`, `Classical.choice`).
- Same run: §12.1 (`rem`, 6 passed, no violation, lean 0) and §12 (`typecheck` 0, `test` 10 passed). The `run --invariant=safe` first attempt was interrupted (exit 130); the full retry exited 0 with no violation in 136 s. `lean SystemMonitorDesign.lean` exited 0.
- These sources are unchanged in revision 6. The persisted `.raven/design-check/` bundle is still produced by the Reconcile replay.

### 12.3 Memory bar partition check (revision 6, SYS-DES-14)

**Invariant `segSafe`** (`.riela/design-check/memory_segments.qnt`, gitignored scratch), for the §9.2.1 rule:
- every segment ≥ 0, and the five segments sum to `total`;
- App' + Wired' + Compressed' equals `used`;
- Cached' ≤ available and Cached' ≤ raw cached;
- the pixel edges `⌊W·P_k/T⌋` are monotone, with edge 0 at 0 and edge 5 at `W`.

State: `total ∈ {1, 80, 320}`, `app`, `wired`, `compressed ∈ {0, 11, 20, 81, 100, 300, 400}`, `cached ∈ {0, 20, 43, 100, 400}`, `W ∈ {1, 128, 256, 1000}` (tenths of a GiB and pixels). Initial state: `setAll(320, 0, 0, 0, 0, 256)`. Transitions: `sample` (any combination) and stutter. Failure cases covered: a raw used sum above total (capping), cached above available, a 1-pixel bar and a tiny total.

Directed tests (3): `exampleTest` (8.1/2.0/1.1/4.3/16.5), `cachedOverAvailableTest` (Cached' 2.0, Free' 0, zero-width Free) and `cappedTest` (20/10/2/0/0).

**Lean** (`.riela/design-check/MemorySegments.lean`, core Lean 4, no imports, `sorry`, `admit` or axioms): `used_part`, `seg_sum`, `cached_le_available`, `cached_le_raw`, `edge_mono`, `edge_last` and `edge_first`, plus `#print axioms`. Assumption: `total > 0` (memory present) for `edge_last`. Natural numbers make every segment nonnegative by construction, and `seg_sum` shows that truncated subtraction never loses bytes.

**Replay** (append to the §12 script before `cat`, same `check` helper):
```sh
check seg-typecheck quint typecheck "$dir/memory_segments.qnt"
check seg-test      quint test --backend rust --match 'Test$' "$dir/memory_segments.qnt"
check seg-run       quint run --backend rust --invariant=segSafe --max-samples 500 --max-steps 20 --seed=0x4d53 --verbosity 1 "$dir/memory_segments.qnt"
check seg-lean      lean "$dir/MemorySegments.lean"
```
Acceptance: every `seg-*` line in `sysmon-status.txt` reads `exit=0`. `sysmon-seg-test.log` lists 3 passing tests. `sysmon-seg-run.log` reports no violation at seed `0x4d53`, 500 samples and 20 steps. `sysmon-seg-lean.log` has no errors, and its axioms are limited to `propext`, `Quot.sound` (and `Classical.choice` if it appears). This is a design check of arithmetic, not a repository proof: the dashboard-panel plan verifies the Odin code with fixtures (a)–(c), `odin check` and `ODIN_TEST_FAIL_ON_BAD_MEMORY`, following the intake rule against new proofs for thin UI wrappers.

**Evidence (revision 6, author run)**: in the Step 2 sandbox, `quint --version` and `lean --version` returned "This command requires approval" again, with no exit code and no log. §12.3 is therefore **unverified (blocked), not passed** until the replay above exits 0 (Step 3 or the wave-1 Reconcile stage).

## 13. Decisions and divergences

- **D1** Sampling runs on the main thread inside `app_next`. The Mach and sysctl calls take tens of microseconds, so there is no worker thread or lock.
- **D2** System data enters the tray through `tray_model.Input` (one coherent projection per generation). The tray_host token contract is unchanged.
- **D3** There is no new `Change` bit and no new policy `Op`. The read-only guard predicate lives in `policy`.
- **D4** A separate `system-monitor-v1` record is used, so there is no prefs migration.
- **D5** Panel order is extended to 5 items, with legacy 4-byte decode.
- **D6** Rendering uses quads only. There is no `dashboard_paint` or Gekko primitive.
- **D7** The VM sample uses the revision-1 `vm_statistics64` prefix (152 bytes, 38 words), with a returned-count check.
- **D8** System Settings IDs are numbered below `USAGE_BACK`, so the preserved key ingress reaches them unchanged.
- **D9** History is windowed by the monotonic `CLOCK_MONOTONIC` clock, which continues across sleep. Cadence spacing is ≥ 1 s and capacity is 60.
- **D10** The sample deadline (`next_due_ns`) survives demand changes. A rising demand edge resets the CPU baseline explicitly (`cpu_reset`) and never moves the deadline earlier. The first sample after resumption shows CPU absent for one frame, which is the price of never showing an average across the off period.
- **D11** The AI-usage strip shows remaining percent from the same `chart_remaining` source as the dropdown rows, with no `100 - used` fallback for windows. Fill follows the label. Budget uses `1.0 - budget_fraction`, so `budget_fraction` and its proofs stay unchanged (§8.4).
- **D12** The remaining-rate change is its own wave-2 plan (`plan-menubar-remaining-rate`) that depends on `plan-sysmon-tray-model`. That serializes the shared `odin/tray_model` files without growing tray-model's scope (§11).
- **D13** The system label limit is 128 bytes, and the verification policy fixes the evidence root (`tmp/sysmon-cpu-mem-20261227/<planId>/`, never `target/`) and the AppKit inline test defines (§8.2, §10).
- **D14** The remaining rule covers every chart 1–11 through one table (§8.4.1). `observed_usage_test.odin` mutates `remaining` for windows `{0,1,2,3,4,5,7,8}`, including index 4 / chart 5 (Gemini 5h), and `used` for credits `{6,9,10}`. It is run against a generated fixture under the plan's artifact root and must report `11 of 11`.
- **D15** `resident_app` tests always run with an explicit focused name list and both AppKit defines. The unguarded `dashboard_surface_live` lives in a protected file and is never selected by a sysmon per-plan or focused gate. Its existing native coverage stays in the Reconcile `verify:dashboard-surface` stage (D19, §10).
- **D16** Session-3 waves are tray-model + dashboard-panel, then remaining-rate + tray-host, then resident-app + gauge-app. All 11 plans move to `impl-plans/completed/` together with the README and dispatch JSON (§11).
- **D17** Per-plan outputs are split: generated binaries, traces, closure exports and fixtures go to `.raven/sysmon-cpu-mem-20261227/<planId>/`, and logs go to `tmp/sysmon-cpu-mem-20261227/<planId>/`. Shared Raven-home writers stay in the serial Reconcile stage (§10, SYS-DES-13).
- **D18** Production closures are checked by explicit `deps.py --forbid-tests-under odin` commands per §2 boundary. The four untagged test files get `#+test` from their owners (§10, SYS-DES-12).
- **D19** Existing aggregate AppKit invocations get only the missing defines and an unoptimized mode from the repository convention (`-o:"$mode"` in loops, `check_modes.modes()[0]` in helper-importing drivers, otherwise `-o:none`), in serial Reconcile step 0b. From revision 8, every other `odin test` reached by a required Reconcile gate gets only the unoptimized mode (`mise.toml:64, 137, 138, 266, 267, 426, 446, 483`; `odin/gauge_app/check.py:687, 701`) and no AppKit define. Valid mode loops and explicit `-debug` modes are kept. Full-suite recovery covers failures in `[tasks.test].depends` (including `verify:gauge-app` `g2-live`) and in `[tasks.test].run`, and the original suite result is kept. Native WindowServer stages, including `dashboard_surface_live` through `verify:dashboard-surface`, are kept and recorded separately as `native-blocked` or pass. A blocked native stage is never a suite pass (§10, SYS-DES-11).
- **D20** The memory bar uses prefix-clamped used segments, Cached bounded by available and Free as the remainder. One edge helper serves drawing and hover, and the legend keeps raw values (§9.2.1, SYS-DES-14).
- **D21** (revision 9) In session 4, `plan-sysmon-resident-app` runs before `plan-sysmon-gauge-app`. `odin/gauge_app/app/main.odin:22` imports `ra "../../resident_app"`, and the intake requires this order whenever such an import exists. The two plans' `writePaths` do not overlap, so the order only keeps the gauge-app gates from compiling a `resident_app` that is still being edited (§20).
- **D22** (revision 9) The `system-monitor-v1` read and save code stays in the new `odin/gauge_app/app/system.odin`, as `plan-sysmon-gauge-app` §3 says. The intake names `prefs.odin`, but `prefs.odin` (`settings-v1`) is not changed (D4). Archive: all 11 plan files, `README-sysmon.md` and `sysmon-cpu-mem-20261227-dispatch.json` move to `impl-plans/completed/`, following the existing `odin-audit-resolution-20261222-dispatch.json` example there (§20).
- **D23** (revision 12) The resident work is split into two parallel wave-1 plans that write disjoint files and share package `resident_app`. 1A `plan-sysmon-resident-runtime` covers the runtime: `System_Scope`, tray merge, guarded correction, scene push, collapse persistence and `system_panel_wanted`. 1B `plan-sysmon-resident-settings` covers Settings: bounds, hit test, Tab order, painting, labels and the label cap. `plan-sysmon-gauge-app` is wave 2 and depends on both. `plan-sysmon-resident-app` is superseded and archived without being implemented (§21).
- **D24** (revision 12, round 2) Wave-1 `writePaths` are exactly the effective input lists plus the authorized log and generated roots. 1B's §7 outcomes technically need four more files: `settings.odin` (labels and help text), `types.odin` (`PANEL_MAX_LABELS` 64 → 72), and expectation-only edits in `settings_test.odin` and `usage_keyboard_test.odin`. Without them the rows are unlabeled, the help overlaps the CPU row, labels are dropped and three focused tests fail. These files form scope amendment A-S5-1, which needs explicit user approval (Q6) before 1B is dispatched. It is never assumed by default. `tray.odin`, `settings_visual_test.odin`, `settings_geometry_replay_test.odin`, `check.py` and the package `design.md`/`tests.md` are not edited (§21).
- **D25** (revision 12) `system_idle_bound` takes the effective demand `demand && sampler_ok`, so a failed `sampler_init` never shortens the idle sleep (§5, §21).
- **Divergence from btm**: memory "used" follows Activity Monitor (app + wired + compressed); every component is still shown (Q3).
- User decisions are recorded in `design-docs/user-qa/system-monitor-defaults.md`: Q1–Q5 have defaults, and Q6 (scope amendment A-S5-1) needs explicit approval before 1B is dispatched.

## 14. Review feedback addressed (revisions 2 and 3)

| Finding | Resolution |
|---|---|
| SYS-DES-01 (high) | Quint parameters renamed (`nativeFail`, `authUpdate`, `idles`). Guard coverage is accounted for in §12. Reviewer results are recorded. The Step 2 rerun is blocked by sandbox approval and recorded as unverified |
| SYS-DES-02 (high) | §4 specifies the revision-1 152-byte/38-word layout with offsets, input count `HOST_VM_INFO64_REV1_COUNT`, the returned-count rule `36 ≤ n ≤ 38`, and independent source failure. §10 adds valid and short reply tests |
| SYS-DES-03 (mid) | §7 places the IDs inside `1 … USAGE_BACK` and spells out the full Tab, Shift-Tab and activation path through the unmodified ingress. §10 gives the exact sequence |
| SYS-DES-04 (mid) | §3 adds timestamped points with expiry. §5 sets the ≥ 1 s cadence and a gap rebaseline. §9.2/§9.3 map age to columns and define hover age and gaps. §10 covers uninterrupted, skipped and 120 s stall cases |
| SYS-DES-05 (mid) | §9.2 wraps per-core rows so all 128 cores show. §3 adds nice and idle permille, swap presence, and per-point memory bytes. §9.2/§9.3 add explicit current used/total/available/swap fields and historical tooltips from the point. §10 adds fixtures |
| SYS-DES-06 (mid) | §8.1 bases equality on projected output; same-percent label changes dirty `.VendorRows`. §10 and Q2 are aligned |

### Revision 3 (review comm-000006)

| Finding | Resolution |
|---|---|
| SYS-DES-01 (high, open) | The Quint grouping is fixed (`liveEvicted' = (liveEvicted or evictsLive(kept))`). The §12 replay has no pipes, records each tool's real exit status in `sysmon-status.txt` with full per-command logs, and exits non-zero on any failure. The evidence log keeps the revision 1 (QNT101) and revision 2 (QNT200/QNT000) failure baselines and the Lean pass. Current-source runs are still blocked by sandbox approval in Step 2 and are recorded as unverified, not passed |
| SYS-DES-04 (mid, partial) | §5 keeps `next_due_ns` across demand changes. A rising edge only calls `cpu_reset`, and a sample runs when the existing deadline is reached, or in the same turn if it has already passed. §3 adds `cpu_reset`. §10 adds quick-toggle, elapsed-resume and edge-count tests. §12 adds `deadlineHonoured`, `quickToggleTest` (no sample at 60.2 s, a `resume` baseline at 61.0 s, 60 points, no live eviction) and `resumeElapsedTest`. D10 is recorded |

## 15. Revision 4 (session-2 intake)

| Item | Resolution |
|---|---|
| Blocker (a): evidence root | §10 verification policy: per-plan evidence only under `tmp/sysmon-cpu-mem-20261227/<planId>/`. `target/` is never created, required or read. Intake grep: no `target/` reference in `impl-plans/active/*.md` or this design |
| Blocker (b): label limit and write scope | §8.2: `SYSTEM_LABEL_MAX` = 128 bytes (worst cases 73 and 44 bytes). `model_more_test.odin` joins the `plan-sysmon-tray-model` write scope, keeps the 3682 legacy assertion and covers `STRIP_MAX_W = 3890` (§8.2, §11). `plan-sysmon-tray-model.md` lines 81 and 119 move from 64 to 128 in Step 4 |
| Blocker (c): AppKit defines | §10 command list and policy: every `odin test odin/gauge_app/app` uses `-define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1`. `plan-sysmon-gauge-app.md` line 142 is updated in Step 4. The archived `plan-sysmon-panel-order` re-check uses the same defines |
| New requirement: remaining rate | §8.4, D11, D12, new `plan-menubar-remaining-rate` (§11), formal check §12.1 |
| Already committed plans | `plan-sysmon-policy-guard` and `plan-sysmon-panel-order`: integration re-check and archive only (§11) |

### Revision 4, round 2 (review comm-000059)

| Finding | Resolution |
|---|---|
| SYS-DES-07 (high) | The Quint binder is renamed to `creditEnabled`, and the related name and literal hazards are removed (§12.1 evidence log). The 6 directed tests and `remainingSafe` are kept. The QNT101 baseline is recorded. The current-source replay is pending, because the author sandbox blocks `quint` |
| SYS-DES-08 (high) | `remLabel_le` now splits zero and positive budget and uses the strict quotient bound through `Nat.div_lt_iff_lt_mul`. The statement is unchanged, with no `sorry`, `admit` or axioms. The `sorryAx` baseline is recorded. The current-source `lean` run is pending, because the author sandbox blocks `lean` |
| SYS-DES-09 (mid) | §11 names `plan-sysmon-panel-order.md:99` and `dispatch.json:207` and assigns Step 4 to replace them with the flagged integration-only recheck. It gives the exact command, log path and `rg` completion check, and applies the same flags to the gauge-app plan and dispatch gates |

### Revision 4, round 3 (review comm-000061)

| Finding | Resolution |
|---|---|
| SYS-DES-07, SYS-DES-08 | Verified resolved by the reviewer; evidence is recorded in §12.1. The Quint and Lean sources are unchanged in round 3 |
| SYS-DES-10 (mid) | In the §10 per-plan command block, every runnable `odin test` has `-o:none` and an `-out:` under its owning plan's `tmp/sysmon-cpu-mem-20261227/<planId>/`, using the plans' existing names. The gauge_app line keeps both AppKit defines. Reconcile-only `mise` gates are separated and labelled. The §11 integration-only AppKit command and the Step 4 assignments are unchanged |

## 16. Revision 5 (session-3 intake)

| Item | Resolution |
|---|---|
| Remaining rate for every chart, including index 4 / chart 5 (Gemini 5h) | §8.4.1 chart table. The observed window set `{0,1,2,3,4,5,7,8}` corrects the stale `0,1,2,3,5,7,8` plan text. Always-on `gemini_5h_strip_shows_remaining` and 11-chart iteration tests. Observed fixture gate (`11 of 11`). Formal check §12.2. D14 |
| Shared helper question (intake unknown) | Only the `tray_model` strip changes. Dashboard code does not use `chart_fraction`, `ratio_percent` or `budget_fraction`, and the dropdown output is byte-identical (§8.4.1) |
| `resident_app` test flags and focused names | §10 policy: both AppKit defines and a literal `ODIN_TEST_NAMES` list. The unguarded `dashboard_surface_live` is excluded, and the `Finished N tests` count is checked. D15 |
| Five committed plans | Archive only, after rechecks (§11 revision 5). Not re-dispatched |
| Waves and archive | §11 revision 5 table. Archive goes to `impl-plans/completed/`. D16 |
| Unchanged | §§2–7, §8.1–§8.3, §8.4 rules, §9, §12, §12.1 and their decisions D1–D13 |

## 17. Revision 6 (Step 3 review comm-000106)

| Finding | Resolution |
|---|---|
| SYS-DES-11 (mid) | §10 "Aggregate gates and native stages" lists the 8 invocations missing an AppKit define (`mise.toml:131,184,187,269,507,627`, `tests/settings_gesture.py:59–62`, `odin/resident_app/check.py:53–58`). Each gets a define-only fix in a serial Reconcile flag-alignment step before wave 1, with ownership amended first. Native stages are named and kept, including `dashboard_surface_live` through `verify:dashboard-surface`. They are recorded separately: `native-blocked` is never a pass, and the remaining `test` entries run individually. The full-suite exit status and `tmp/sysmon-cpu-mem-20261227/reconcile/test.log` are recorded. D15 is narrowed; D19 |
| SYS-DES-12 (mid) | `verify:packages` is removed. Explicit `deps.py --forbid-tests-under odin` commands cover every §2 boundary, with the existing `--forbid` rules kept. The four untagged test files are assigned to owners for a `#+test`-only edit, with platform lines kept and test counts checked. D18 |
| SYS-DES-13 (mid) | Two roots per plan: generated outputs in `.raven/sysmon-cpu-mem-20261227/<planId>/` (created by Reconcile, logical and resolved form in the dispatch), logs in `tmp/sysmon-cpu-mem-20261227/<planId>/`. The §10 commands, the §8.4.1 fixture gate and the §11 recheck are updated. Step 4 updates the README, plans and dispatch together, and plan review checks the paths with `rg` and `json.tool` before dispatch. D17 |
| SYS-DES-14 (mid) | §9.2.1 nonnegative partition (prefix clamp, Cached ≤ available, Free = remainder), one shared edge helper for drawing and hover, half-open ranges, no hover on zero-width segments, raw legend and bounded tooltip, fixtures (a)–(c). Formal check §12.3. D20 |

## 18. Revision 7 (Step 3 review comm-000108)

| Finding | Resolution |
|---|---|
| SYS-DES-11 (mid, open part) | Step 0b now aligns both defines **and** the unoptimized mode, following the `scripts/check_modes.py` convention (loop `-o:"$mode"`, `check_modes.modes()[0]` in helper-importing drivers, `-o:none` elsewhere, which check-modes C1 and C2 allow). The audit table covers `mise.toml:131,184,187,269,270,507,550,565,627`, `tests/settings_gesture.py:59–62`, `odin/gauge_app/check.py:641–652` and `odin/resident_app/check.py:53–58`, and `verify:check-modes` must still pass. `verify:gauge-app` `g2-live` is added to the native stages. Full-suite recovery handles failures in `[tasks.test].depends` (rerun every dependency, then every run entry from the first) and in `[tasks.test].run` (entries after the failure). The original `test.log` and its exit status are kept, native stages still needing a rerun are listed, and only the original exit 0 counts as a pass. D19 updated |
| SYS-DES-12 (mid, open part) | The scalar `$D` is replaced by eight full commands, with no variable, function, eval or shell-option change, so they run unchanged in zsh and sh. Entries, `--forbid-tests-under odin`, import rules and tag-only ownership are unchanged. The README copies them verbatim |
| SYS-DES-13 (mid, open part) | Reconcile step 0a runs `mise run builds:prepare` and creates the `.raven` and `tmp` roots of all five archive-only plans plus `tmp/sysmon-cpu-mem-20261227/reconcile`, checked with `test -d`. It runs before step 0b and the pre-wave-1 rechecks (0c). Per-wave preparation for active plans is kept, the five plans stay outside fanout, and the README and dispatch handoff carry the timing |
| SYS-DES-14 | Resolved in comm-000108 (Quint and Lean checks passed). Unchanged |

## 19. Revision 8 (Step 3 review comm-000110)

| Finding | Resolution |
|---|---|
| SYS-DES-11 (mid, open part) | §10 replaces the "Out of scope" paragraph with a mode-only table that covers every modeless `odin test` reached by a required Reconcile gate: `mise.toml:64` (tray_model/replay), `137`, `138`, `266`, `267` (dashboard_scene), `426`, `446` and `483` (dashboard_scene) get the literal `-o:none`, and `odin/gauge_app/check.py:687, 701` get `"-o:" + check_modes.modes()[0]`. AppKit defines stay limited to `odin/gauge_app/app` and `odin/resident_app`. Valid mode loops and explicit `-debug` modes are listed as unchanged. Out-of-gate drivers are listed with the reason. The completion check adds `grep -nE "odin test" mise.toml \| grep -vE -- "-o:\|-debug"`, which must print only line 592 (a `run_odin` body whose callers pass `-o:"$mode"`). Step 0b ownership and the §11 handoff name the exact lines in the same four files. Test names, counts, native stages and the full-suite recovery are unchanged. D19 updated |
| SYS-DES-12, SYS-DES-13, SYS-DES-14 | Resolved in comm-000110. Unchanged |

## 20. Revision 9 (session-4 intake)

**Issue reference.** The effective `workflowInput` of execution `opus-terra-design-and-implement-review-loop-session-4` (`workflowMode: issue-resolution`, `gitPush=false`). No GitHub issue URL or number was supplied. Title: "Complete final 2 sysmon plans (plan-sysmon-resident-app and plan-sysmon-gauge-app) and archive all completed sysmon plans". No Codex-reference input applies.

**Baseline at HEAD `820c9c0`.** Checked with `grep` and `ls` before this revision.
- Nine plans are committed and become archive-only: policy-guard and panel-order (`350bb50`); core, darwin-sampler and resident-contract (`2406274`); tray-model, menubar-remaining-rate, dashboard-panel and tray-host (`820c9c0`). They are never re-dispatched.
- Every contract the two remaining plans consume already exists:
  - `ra.Input.system`/`system_mask` (`resident_app/types.odin:253–254`), `View.system_panel_wanted` (`:192`) and `Settings_Panel.system_mask` (`:142`);
  - the six system IDs with `USAGE_BACK = USAGE_NONE+9`, `is_system_setting`, `system_cell` and `system_bit` (`usage.odin:15–56`), plus the temporary `usage_bounds` early return (`usage.odin:190`), which resident-app replaces;
  - `pol.system_correct_allowed` (`policy/transition.odin:432`);
  - `ds.set_system`, `ds.system_toggle_count` and `Sys_Hover_Kind` (`dashboard_scene/system_panel.odin:6–13`);
  - `sm.cpu_reset`, `cpu_step`, `mem_build`, `history_record`, `point_of` and `frame_build`; `smd.sampler_init`, `sample`, `sampler_destroy` and `monotonic_ns -> (ns, ok)`;
  - `tm.System_Input`, `tm.Input.system` and `tm.system_input_valid`.
- Not started: `odin/resident_app/system.odin`, `system_test.odin`, `system_settings_test.odin`, `odin/gauge_app/app/system.odin` and `system_test.odin`. `view_of` does not yet set `system_panel_wanted`.
- Line counts: `resident_app/app.odin` 964, `usage.odin` 240, `settings.odin` 325, `tray.odin` 207; `gauge_app/app/main.odin` 820, `app_loop.odin` 509, `usage.odin` 195. The plan anchors (`toggle_usage` at `usage.odin:92`, `ra.run` at `main.odin:784`, `out.panel` at `app_loop.odin:421–430`) are unchanged.
- Step 0b has **not** run: `grep -nE "odin test" mise.toml | grep -vE -- "-o:|-debug" | wc -l` prints 16, and `odin/resident_app/check.py` `TEST_FLAGS` (lines 53–58) has no `ODIN_TEST_THREADS` define. README step 0b and the R2 precondition (§10) apply unchanged: 0b runs in serial Reconcile before the wave-3 aggregates.
- The six preserved files still carry their pre-existing edits (`git status`), and `tmp/` is untracked.

**Session-4 topology (D21).** The two plans run in sequence. Their `writePaths` do not overlap: resident-app writes only `odin/resident_app/**`, and gauge-app writes `odin/gauge_app/**` and `mise.toml`.

| Order | Plan | dependsOn (effective) |
|---|---|---|
| committed | the nine plans above | – |
| 1 | `plan-sysmon-resident-app` | committed plans only |
| 2 | `plan-sysmon-gauge-app` | committed plans, `plan-sysmon-resident-app` |
| archive | all 11 plan files, `README-sysmon.md`, `sysmon-cpu-mem-20261227-dispatch.json` → `impl-plans/completed/` | after the Reconcile stage below |

- README rule 9's wave-3 row (resident-app ↔ gauge-app) no longer applies. The gauge-app gates compile the resident-app tree after it has passed its own gates. A resident-app diagnostic found during gauge-app goes back to resident-app for serial repair, and gauge-app never edits it.
- Each plan's contract, tests, gates and end-of-file session-3 amendments stay as written: resident-app has 27 focused names and `Finished 27 tests`; gauge-app has commands 1–10, with command 9 relative. No new plan, file or abstraction is added.

**Reconcile after order 2 (serial, foreground; logs `tmp/sysmon-cpu-mem-20261227/reconcile/<step>.log`, each with its exit status).**
1. Step 0a also creates `G` and `L` for the four plans committed at `820c9c0`, with every path written out: `mkdir -p .raven/sysmon-cpu-mem-20261227/<planId> tmp/sysmon-cpu-mem-20261227/<planId>` for `plan-sysmon-tray-model`, `plan-menubar-remaining-rate`, `plan-sysmon-dashboard-panel` and `plan-sysmon-tray-host`, then `test -d` on each.
2. Step 0b runs as specified in §10, if it has not run yet.
3. Committed-plan rechecks. The five README 0c rechecks run unchanged. The four newly committed plans are rechecked with their own §10 per-plan command lines, each with its existing `-out:` under its `G` and a log under its `L`:
   - `odin test odin/tray_model …` (tray-model and remaining-rate lines) → 94/94;
   - `odin test odin/tray_host …` → 14/14 portable and 16/16 host;
   - `odin test odin/dashboard_scene …` → 73/73, the count the dashboard-panel plan recorded;
   - `odin test odin/dashboard_scene/state …`, with the count unchanged from its baseline;
   - the remaining-rate `odin test odin/gauge_app/app …` line, with both AppKit defines.

   The panel-order `gauge_app/app` recheck counts at least 146 tests, plus the gauge-app plan's new tests after order 2.
4. R2 after the last order: `verify:gauge-app`, `verify:resident-app`, `verify:dashboard-panels`, `verify:sys-metrics`, `verify:safety`, `verify:check-modes`. Then R3 `deps.py` tags `resident_app` and `gauge_app`, then R4 (the §12 script with the `rem`, `cov` and `seg` lines appended), then R5 (full suite and recovery), then R6 (protected hashes).
5. Classification and recovery follow §10 unchanged: `native-blocked` is never a pass, and only an original `mise run test` exit 0 counts as a suite pass.

**Archive and commit.**
- `impl-plans/active/` holds exactly 13 sysmon files at HEAD and nothing else. All 13 move with `git mv` to `impl-plans/completed/`, and `impl-plans/active/` ends up with no sysmon file. Completion check: `ls impl-plans/active` prints nothing sysmon-related, and `ls impl-plans/completed | grep -cE '^(plan-sysmon-|plan-menubar-remaining-rate|README-sysmon|sysmon-cpu-mem-20261227-dispatch)'` prints 13.
- One local commit on `main`, with no push, merge or base integration. It stages, explicitly, only these files:
  - the two plans' `writePaths` source, test and doc files;
  - their progress logs;
  - the step-0b flag edits;
  - the 13 renames;
  - this design revision.

  It never stages the six preserved files, `tmp/` or `.raven/`. Completion check: `git diff --cached --name-only` lists none of them, and their SHA-256 values equal `reconcile/protected-before.log`.

**Acceptance invariant for this session.** The behavior that is still unimplemented is exactly what the reviewed model `safe` (`.riela/design-check/system_monitor_design.qnt`, §12) covers. No new model is needed.
- gauge-app `system_turn` must refine the model's cadence:
  - initial state: `lastAt` unset, `demand=false`, `resetPending=false`, history empty;
  - transitions: `sampleWith` is enabled only when `demand ∧ t − lastAt ≥ INTERVAL`; `tickWith`; `demandWith`, where a rising edge sets `resetPending` and leaves `lastAt` unchanged;
  - failure cases: a quick toggle before the deadline, an elapsed resume, a 120 s stall, a core-count change and a counter reset.

  The invariants are `deadlineHonoured`, `noLiveEviction`, `histBounded` and `noValueWithoutDelta`, with directed tests `quickToggleTest` and `resumeElapsedTest`.
- resident-app `sync_system` must refine `correctionSafe`: a correction happens only under the guard, it keeps `accepted`, `modelToggle` and `prefsDirty = false`, and it sets `modelSys = sysWanted`. The directed test is `gateTest`, and the omitted production conjuncts are covered by the `system_correction_guard_table` unit test.
- The Lean counterparts in `.riela/design-check/SystemMonitorDesign.lean` are `systemCorrect_preserves`, `systemCorrect_blocked_when_dirty`, `push_length_le`, `push_full_evicts`, `push_not_full_keeps` and `expire_ages_lt_window`. The file has 18 theorems, and `grep -nE "sorry|admit|^axiom"` finds no match.
- Replay: the §12 script, unchanged (seed `0x5157`, `--max-samples 300 --max-steps 80`, 10 directed tests). gauge-app runs it as its command 6 with `out=` redirected to its `L/design-check`, and Reconcile R4 runs it again with `out=.raven/design-check`.

**Evidence (revision 9, Step 2 author run).**
- `which quint lean` resolved `quint` 0.35.0 and `lean` 4.36.0 (mise installs). Both are installed.
- `quint --version` and `lean --version` returned "This command requires approval" in this sandbox, by name and by absolute path, with no exit code and no log. `shasum -a 256` of the two sources returned the same message.
- So the revision-9 Step 2 replay is **blocked, not passed**. The last passing replay of these unchanged sources is the comm-000106 reviewer run in §12.2: `typecheck` 0, `test` 10 passed, `run --invariant=safe` exit 0 with no violation in 136 s, and `lean` 0.
- Acceptance still needs the §12 script to exit 0 for the current sources, in gauge-app command 6 and in Reconcile R4.

| Intake item | Resolution |
|---|---|
| Implement only resident-app and gauge-app | §20 topology. The nine committed plans are only rechecked and archived |
| Order resident-app first if `gauge_app/app` imports `resident_app` | It does (`main.odin:22`). D21, ordered 1 → 2 |
| Settings toggles, `set_system` redraw and preserved chromeless edits | §7, §8.3, §9.4 unchanged; §11 protected files; the commit excludes them |
| 1 s realtime tick, prefs and feeds into tray and dashboard | §5 and §6 unchanged. The code lives in `gauge_app/app/system.odin`, and `prefs.odin` is unchanged (D22) |
| `odin check`, focused `-o:none` tests and AppKit defines | §10 unchanged. Plan commands are authoritative |
| Earlier suites still pass | Reconcile step 3 above |
| Archive 11 plans, README and dispatch JSON | §20 archive (D22) |
| One local commit, no push | §20 commit |

**Step 3 reviewer evidence (comm-000169) for the reused §12 sources.** `quint --version` and `lean --version` exited 0 (Quint 0.35.0, Lean 4.36.0). `quint typecheck` exited 0. `quint test --backend rust --match 'Test$'` exited 0 with 10 passing tests. `quint run --backend rust --invariant=safe --max-samples 300 --max-steps 80 --seed=0x5157` exited 0 with no violation. `lean SystemMonitorDesign.lean` exited 0, with axioms `propext` and `Quot.sound`. `python3 -B tests/check_modes/check.py` exited 0. The revision-9 blocked Step 2 status is therefore superseded for `safe`.

### 20.1 Revision 10 (Step 3 review comm-000169)

**Step 4 handoff before any dispatch (SYS-DES-S4-01).** Step 4 updates these four files together, and no worker is dispatched until the completion check passes. Source ownership, behavioral gates, the six protected files, the 13-file archive and `gitPush=false` stay unchanged.
- `impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json`:
  - `session` becomes `opus-terra-design-and-implement-review-loop-session-4`; `originalHead` becomes `820c9c04354f84fa4b51d46212733e6964de74b1`; `designRevision` becomes `11`.
  - `waves` becomes `[{"wave": 1, "plans": ["plan-sysmon-resident-app"]}, {"wave": 2, "plans": ["plan-sysmon-gauge-app"]}]`.
  - `plans[]` holds exactly these two entries, with their `writePaths`, gates and artifact roots unchanged. resident-app has `wave: 1` and `dependsOn: []`. gauge-app has `wave: 2` and `dependsOn: ["plan-sysmon-resident-app"]`, meaning resident-app has completed and passed its gates.
  - The four plans committed at `820c9c0` (`plan-sysmon-tray-model`, `plan-menubar-remaining-rate`, `plan-sysmon-dashboard-panel`, `plan-sysmon-tray-host`) move from `plans[]` to `acceptedDependencies[]`. Their `recheck` is their §10 per-plan command lines (§20 Reconcile step 3), with their `G`/`L` roots kept.
  - `acceptedDependencies[]` therefore lists exactly nine planIds, and the archive list holds the 13 files.
  - **`reconcile` fields (revision 11, SYS-DES-S4-01).** These are rewritten with the topology, so that final integration and the archive follow gauge-app wave 2:
    - `step0a`: the 0a commands for the roots of all nine archive-only plans (the five existing ones plus `plan-sysmon-tray-model`, `plan-menubar-remaining-rate`, `plan-sysmon-dashboard-panel`, `plan-sysmon-tray-host`) and `tmp/sysmon-cpu-mem-20261227/reconcile`, with protected-file SHA-256 recording.
    - `step0c`: "Run `acceptedDependencies[].recheck` (all nine) in the first serial Reconcile stage that executes, after 0a/0b, and again in `afterWave2`."
    - `step0Timing`: 0b has not run at HEAD `820c9c0` (16 modeless `odin test` lines; `TEST_FLAGS` has no `ODIN_TEST_THREADS`). It runs at the latest before the `afterWave2` aggregates, and `reconcile/check-modes-alignment.log` passing is a precondition of `afterWave2`.
    - `afterWave1` (after resident-app): `["odin/resident_app gates recorded by the worker (commands 0–7); no Raven-home writer"]`. The serial stage only checks the worker's recorded exit statuses and the protected hashes before gauge-app is dispatched.
    - `afterWave2` (after gauge-app; the final Reconcile), in this order:
      1. the 0b precondition;
      2. `mise run verify:gauge-app`, `mise run verify:resident-app`, `mise run verify:dashboard-panels`, `mise run verify:sys-metrics`, `mise run verify:safety`, `mise run verify:check-modes`;
      3. `deps.py: resident_app, gauge_app` (the §10 lines);
      4. `step0c again` (all nine rechecks);
      5. the design-check replay: §12 plus `rem-*`, `cov-*`, `seg-*` and `turn-*` (§20.1);
      6. `mise run test` with full-suite recovery (README R5);
      7. protected SHA-256 unchanged (R6).
    - `afterWave3` is deleted. The session-3 `afterWave1`/`afterWave2` tray and dashboard entries are replaced; their checks survive as the four plans' rechecks in `step0c`.
    - `aggregateForm` keeps `<task>-w<N>.log`, so the final aggregates log as `-w2`.
    - `archive`: "After the `afterWave2` Reconcile stage passes and its results are recorded, the workflow plan-archive node (Step 8) moves the 11 plan files, `README-sysmon.md` and this file to `impl-plans/completed/`."
    - `step0b`, `depsCommands`, `nativeStages`, `nativeRule` and `fullSuiteRecovery` are unchanged.
- `impl-plans/active/README-sysmon.md`:
  - the plan table shows the nine committed plans as archive-only, then order 1 resident-app and order 2 gauge-app;
  - rule 9's wave-3 row is replaced by "none (serial session-4 order)";
  - the R2 list "after wave 3" reads "after order 2 (wave 2)", and the R2 "after wave 1/2" tray and dashboard lists are replaced by the `afterWave1`/`afterWave2` entries above. R4 after wave 2 appends `turn-*`. The plan table's archive row reads "after the wave-2 Reconcile stage";
  - step 0a adds the four plans' roots (§20 Reconcile step 1);
  - the serial Reconcile stage, R1–R7 and the Step 8 archive are otherwise unchanged.
- `impl-plans/active/plan-sysmon-resident-app.md` and `plan-sysmon-gauge-app.md`: each gains an end-of-file "Amendment (session 4, design revision 10)" that overrides every earlier "Wave-3 sibling" and rule-9 sibling instruction: resident-app line 166 and its session-3 amendment's "Wave-3 sibling" line; gauge-app line 152 and its session-3 amendment's "Commands 1 and 2 compile `odin/resident_app`" sibling line. resident-app is order 1 with no sibling. gauge-app is order 2 and starts only after resident-app has passed commands 0–7. A resident-app diagnostic seen by gauge-app goes back to resident-app for serial repair, never `blocked-by-sibling`. The amendments also carry the S4-02/03/04 plan text below.
- Completion check (Step 4 records the exit status of each):
  - `python3 -B -m json.tool impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → exit 0;
  - `jq -e '([.plans[].planId] == ["plan-sysmon-resident-app","plan-sysmon-gauge-app"]) and ((.acceptedDependencies | length) == 9) and ((.plans[] | select(.planId=="plan-sysmon-gauge-app") | .dependsOn) == ["plan-sysmon-resident-app"]) and ((.waves | length) == 2)' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → `true`;
  - `rg -n '"waves"|"dependsOn"|"acceptedDependencies"|Wave-3 sibling' impl-plans/active` → every `Wave-3 sibling` hit lies above a session-4 amendment that overrides it;
  - (revision 11) final gates and the archive trigger:
    ```sh
    jq -e '(.waves == [{wave:1,plans:["plan-sysmon-resident-app"]},{wave:2,plans:["plan-sysmon-gauge-app"]}]) and (.reconcile | has("afterWave3") | not) and (.reconcile.afterWave2 | join(" ") | (contains("mise run verify:gauge-app") and contains("mise run verify:resident-app") and contains("mise run verify:sys-metrics") and contains("mise run verify:safety") and contains("mise run verify:check-modes") and contains("deps.py: resident_app, gauge_app") and contains("step0c again") and contains("turn-*") and contains("mise run test") and contains("protected SHA-256") and (contains("verify:tray-host") | not))) and (.reconcile.archive | contains("afterWave2")) and (.reconcile.step0c | contains("afterWave2")) and (.reconcile.step0Timing | contains("afterWave2"))' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json
    ```
    → `true`. It fails while any final gate, the archive trigger or 0c/0b timing still names wave 3, or while the old wave-2 tray-host entry remains;
  - `jq -r '.reconcile | .step0a, .step0c, .step0Timing, (.afterWave2[]), .archive' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → output recorded in Step 4's handoff. `step0a` names all nine archive-only plans.

**gauge-app plan text (SYS-DES-S4-02, S4-03), applied by Step 4 in the amendment.**
- `system_turn` follows §5 exactly: compute `rising := demand && !st.demand_prev` first; reset on `rising`; run the due branch (sample, stamp, `cpu_step`, `mem_build`, `history_record`, `frame_build`, `next_due_ns`); then set `st.demand_prev = demand` on every path; then return `sampled`. The plan §3 line "Return true" inside step 2 is superseded.
- `real_sample` returns `true` whenever the sampler filled `Raw`, including a partial `Sample_Error`. The host never clears the `*_ok` flags because of the error value. Plan §3 line 72 ("marks CPU and memory absent") is superseded by §5 "Partial sampler errors".
- New §7 cases in `system_test.odin`, using the fake `Sample_Proc` and placed in the existing test procs or new ones (new names are added to the progress log):
  - consecutive due turns at exactly 0, 1 and 2 s with no turn in between: CPU absent, present, present, and the `delta.has_prev` reset count is 1;
  - swap-only error (`swap_ok=false`, `Sample_Error.Swap`) after a baseline: CPU and memory present, `swap_present=false`, one point;
  - CPU-only error (`cpu_ok=false`, `.Cpu`) after a baseline: memory and swap present, CPU absent. The next good turn is a baseline (CPU absent), and the one after it shows CPU.
- Gate: unchanged command 2, `env -u GAUGE_G2 -u ODIN_CHECK_RELEASE odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_app_test`, logged to `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/gauge_app_test.log` with its exit status → exit 0.

**resident-app plan text (SYS-DES-S4-04), applied by Step 4 in the amendment.** §4 `app.odin` adds one change: the attribute above `do_correct` (`app.odin:289`) goes from `@(private = "file")` to `@(private = "package")` (§8.3 "Visibility"). `sync_system` stays behind `pol.system_correct_allowed` and reuses the existing correction, outcome and resync paths. Gates: unchanged command 1 (`odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap`), command 2 (the 27-name focused run, `rg -n 'Finished 27 tests' tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-app/resident_app_test.log`) and command 7 (protected hashes).

**Turn-level design check (new, gitignored scratch, same §12 conventions).** The §12 model handles demand in its own transition and never runs the Odin turn control flow, which is how S4-02 escaped it. This check models one `system_turn` call per action.
- `.riela/design-check/system_turn.qnt`, invariant `turnSafe` = `cpuRecovers ∧ cpuNeedsOk ∧ partialIndependent ∧ demandRecorded ∧ spacing`:
  - *Initial state*: `now=0`, `demandPrev=false`, `hasPrev=false`, `nextDue=0`, no output.
  - *Transition* `turnWith(dt, dem, cpuOk, memOk, swapOk, recordOnSample)` with `dt ∈ {0,1,5,10,15,30}` ds and every flag nondeterministic (`step` always passes `recordOnSample=true`). The rising edge uses the prior `demandPrev`. Sampling happens only when `dem ∧ t ≥ nextDue`. `cpuOut = cpuOk ∧ held ∧ gap ≤ 25`, `memOut = memOk`, `swapOut = memOk ∧ swapOk`, and demand is recorded on both branches.
  - *Failure cases*: CPU-only, memory-only and swap-only errors; a demand toggle before the deadline; long gaps; and the rejected early-return variant (`recordOnSample=false`).
  - `cpuRecovers`: a due sample under steady demand after a good CPU read, with a good read and gap ≤ 2.5 s, shows CPU.
  - Directed tests (5): `consecutiveDueTest`, `earlyReturnBugTest` (non-vacuity: the early return violates `cpuRecovers` and `demandRecorded`), `swapOnlyErrorTest`, `cpuOnlyErrorTest`, `toggleResetTest`.
- `.riela/design-check/SystemTurn.lean` (core Lean 4, no imports, `sorry`, `admit` or axioms): `turn_records_demand`, `sampled_mem`, `sampled_swap` (general), and `consecutive_due`, `early_return_loses_cpu`, `swap_only_error`, `cpu_only_error`, `toggle_reset` (by `decide` on the same traces), plus `#print axioms`.
- Replay (append to the §12 script before `cat`, same `check` helper; gauge-app command 6 and Reconcile R4 run it):
  ```sh
  check turn-typecheck quint typecheck "$dir/system_turn.qnt"
  check turn-test      quint test --backend rust --match 'Test$' "$dir/system_turn.qnt"
  check turn-run       quint run --backend rust --invariant=turnSafe --max-samples 500 --max-steps 30 --seed=0x5354 --verbosity 1 "$dir/system_turn.qnt"
  check turn-lean      lean "$dir/SystemTurn.lean"
  ```
  Acceptance: every `turn-*` line reads `exit=0`; `sysmon-turn-test.log` lists 5 passing tests; `sysmon-turn-run.log` reports no violation at seed `0x5354`, 500 samples and 30 steps; `sysmon-turn-lean.log` has no errors and axioms limited to `propext`, `Quot.sound` (and `Classical.choice` if it appears). gauge-app command 6 therefore expects 10 + 5 directed tests.
- **Evidence (revision 10, Step 2 author run).** `quint typecheck` and `lean` on the new sources returned "This command requires approval" in this sandbox, with no exit code and no log. They are **unverified (blocked), not passed**. A hand trace of every directed test against the transition (recorded in the Step 2 handoff) matches each `.expect`. Acceptance needs the replay above to exit 0 in Step 3, gauge-app command 6 or Reconcile R4.
- **Evidence (revision 10, Step 3 reviewer run, comm-000171), the failing baseline.** `quint typecheck`, `quint test --backend rust --match 'Test$'` and `quint run --backend rust --invariant=turnSafe --max-samples 500 --max-steps 30 --seed=0x5354` each exited **1** with **QNT000** at `turnWith` (line 43). The ungrouped `cpuOut' = cpuOk and held and …` (line 50), `swapOut' = memOk and swapOk` (line 52) and `steady' = steady and dem` (line 74) parse as `(x' = a) and b`, so the two branches assign different variable sets. `lean SystemTurn.lean` exited 0: 8 theorems, axioms limited to `propext`.
- **Revision 11 change (SYS-DES-S4-05).** Each of those three right-hand sides is parenthesized, following `liveEvicted' = (liveEvicted or evictsLive(kept))` in `system_monitor_design.qnt`. The `demandPrev' = (if (recordOnSample) dem else demandPrev)` right-hand side is grouped too. `grep -nE "' = .* (and|or) |' = if "` over the file now matches only lines 50, 52 and 74, and each of them has a parenthesized right-hand side. `turnSafe`, the five directed tests, the early-return counterexample, per-source validity and `SystemTurn.lean` are unchanged.
- **Revision 11 Step 2 status.** `quint typecheck .riela/design-check/system_turn.qnt` again returned "This command requires approval" in this sandbox, with no exit code. The corrected Quint source is therefore **unverified (blocked), not passed**. Acceptance requires all four commands to exit 0 on the corrected source (Step 3 rerun, gauge-app command 6 via `sh tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check.sh`, and Reconcile `afterWave2`): `quint typecheck`, `quint test` with 5 passing, `quint run --invariant=turnSafe` with seed `0x5354`, 500 samples, 30 steps and no violation, and `lean` exit 0.

| Finding | Resolution |
|---|---|
| SYS-DES-S4-01 (mid) | §20.1 Step 4 handoff: dispatch `waves`/`plans`/`dependsOn`/`acceptedDependencies` (2 ordered workers, gauge-app depends on resident-app, 9 archive-only plans), README rows, and session-4 amendments in both plans that override the sibling text, with a `json.tool` + `jq` + `rg` completion check. Serial Reconcile and the 13-file Step 8 archive are unchanged |
| SYS-DES-S4-02 (mid) | §5 "Every path records demand"; gauge-app plan text supersedes the early `Return true`; consecutive-due test; turn model `cpuRecovers`/`demandRecorded` with the early-return non-vacuity test |
| SYS-DES-S4-03 (mid) | §5 "Partial sampler errors"; `real_sample` keeps `Raw` flags; swap-only and CPU-only tests; turn model `partialIndependent` |
| SYS-DES-S4-04 (mid) | §8.3 "Visibility": `do_correct` becomes `@(private = "package")` in resident-app's existing `app.odin` edit; no export, duplication, guard bypass or protected-file edit |
| SYS-DES-S4-01 (mid, revision 11) | The handoff also rewrites `reconcile.step0a`/`step0c`/`step0Timing`/`afterWave1`/`afterWave2`, deletes `afterWave3`, and makes `archive` follow `afterWave2`. Final R2–R6, the nine rechecks and the `turn-*` replay are bound to gauge-app wave 2. The extended `jq -e` predicate fails while any final gate or the archive still refers to wave 3 |
| SYS-DES-S4-05 (mid, revision 11) | `system_turn.qnt` assignments are grouped. The QNT000 baseline is kept above. The four-command replay is pending, because the Step 2 sandbox needs approval |

## 21. Revision 12 (session-5 intake)

**Issue reference.** The effective `workflowInput` of execution `opus-terra-design-and-implement-review-loop-session-5` (`workflowMode: issue-resolution`, `gitPush=false`). No GitHub issue URL or number was supplied. Title: "Finish final sysmon resident-app (split into 2 parallel plans) and gauge-app wiring, then archive all completed plans". No Codex-reference input applies.

**Baseline at HEAD `8e8285f`.** Checked with `ls`, `grep`, `wc` and `jq` before this revision.
- The nine committed plans of §20 stay archive-only. `odin/resident_app/system.odin`, `system_test.odin`, `system_settings_test.odin`, `odin/gauge_app/app/system.odin` and `system_test.odin` do not exist. `impl-plans/progress/` does not exist. Session-5 workers keep progress records in their log root (§21 ownership rule).
- `usage.odin:190` still returns `{}` for system IDs. `settings_chrome` (`settings_layout.odin:140`) paints only ids `2 … USAGE_BUDGET_PERCENT`. `settings_labels` (`settings.odin:157`) draws the help at All/None bottom + 8.
- Line counts: `app.odin` 964, `usage.odin` 240, `settings.odin` 325, `settings_layout.odin` 241, `tray.odin` 207.
- `system_ids_test.odin` is the only `odin/resident_app` test file without `#+test` (`grep -rL "^#+test"`). Its line 19 asserts `usage_bounds(id,960,720) == {}`.
- The dispatch has `waves` = resident-app (1), gauge-app (2), and `reconcile.archive` names 11 plan files.

**Baseline drift observed in round 3.** During this Step 2 run, HEAD moved from the intake head `8e8285f` to `f13bf3df6b54025d137533706f968fbd84154b63`, "Hide dashboard title bar and keep window draggable", authored by the user. That commit contains exactly the six preserved chromeless-window files, so `git status` no longer lists them as modified. This design's handling:
- The six files stay **protected**: no plan edits them.
- Reconcile step 0a records their SHA-256 values from the current committed content into `reconcile/protected-before.log`. Every later protected-hash check compares against that file.
- They cannot enter the session commit, because they have no diff.
- Step 4 writes `originalHead` as the HEAD at Step 4 time (`git rev-parse HEAD`, currently `f13bf3d…`). It keeps `8e8285f` as `intakeHead`.
- The design anchors in that commit were re-verified unchanged: `dashboard.odin:91/903` (`PANEL_MAX_LABELS`), `:193` (`hook_outcome`), `:359` (`settings_chrome(a,width,height,…)`) and `:735–753` (the Tab loop).

**Facts that settle the split (intake unknowns).** The pitch is `min(42, int((h-105)/13))`.

| Size | Pitch | CPU row (13) | Memory row (14) | Help | Labels (today 58) |
|---|---|---|---|---|---|
| 960×720 | 42 | 631–672, visible | 673–714, visible | hidden (714+24 > 720) | 65 |
| 300×320 | 16 | 293–308, visible | hidden (323 > 320) | hidden (308+24 > 320) | 61 |
| h ≥ 738 (pitch 42) | 42 | visible | visible | shown | 66 |

- Today the help label sits at 638–656 (All/None bottom 630 + 8), inside the CPU row at 960×720. So the label code in `settings.odin` has to change.
- `PANEL_MAX_LABELS :: 64` (`types.odin:105`) is smaller than 65 and 66. `add` (`settings.odin:165`) silently drops the overflow, so the constant becomes 72 (D24). All users refer to it by name, including the protected `dashboard.odin:91/903`, so the protected bytes do not change.
- Three focused tests pin the old behavior:
  - `usage_grid` asserts `n == 58` (`settings_test.odin:211`);
  - `usage_keyboard_navigation` expects Tab from USAGE_NONE to reach USAGE_BACK at 300×320 (`usage_keyboard_test.odin:67–70`);
  - `budget_submitted_pointer_and_keyboard` expects USAGE_NONE → Tab → USAGE_BACK at both sizes (`:140–143`).

  The CPU row is visible at both sizes, so all three change. `PANEL_MAX_KEYS :: 8` still holds the 8-key sequence.
- `odin/resident_app/check.py:901–903` requires `#+test` as the **first** line of every `*_test.odin`. §10's old wording ("`#+build darwin` kept above `#+test`") would fail `verify:resident-app`, so it is corrected (§10 table).
- No change is needed in these files:
  - `tray.odin`: the merge goes through the `system.odin` wrapper (§8.3).
  - `settings_visual_test.odin`: `settings_visual` only writes PNGs when `VISUAL_PATH` is set, with no golden image, and its loops stop at `USAGE_BUDGET_PERCENT`.
  - `settings_geometry_replay_test.odin`: it is guarded by `SETTINGS_GEOMETRY_REPLAY` and never calls `usage_bounds`.
  - `check.py`: test files come from `rglob`, the mirror copies the whole tree, and `TEST_FLAGS` belongs to Reconcile step 0b.

**Session-5 topology (D23).** `writePaths` in the same wave never overlap.

| Wave | Plan | dependsOn |
|---|---|---|
| committed | the nine plans of §20 (archive only) | – |
| superseded | `plan-sysmon-resident-app` (never implemented; archived with a "superseded by 1A + 1B" note) | – |
| 1 (parallel) | `plan-sysmon-resident-runtime` (1A) and `plan-sysmon-resident-settings` (1B) | `[]` |
| 2 | `plan-sysmon-gauge-app` | `["plan-sysmon-resident-runtime", "plan-sysmon-resident-settings"]` |
| archive (Step 8) | 15 files → `impl-plans/completed/` | after `afterWave2` |

**Ownership rule (revision 12, SYS-DES-S5-01).** Each Wave-1 plan writes exactly the files the effective input lists, plus its own log root `L` and generated root `G`, which the input authorizes separately. **Progress policy (revision 12 round 3, SYS-DES-S5-01).** One rule covers all three session-5 workers (1A, 1B and gauge-app): the progress record is `tmp/sysmon-cpu-mem-20261227/<planId>/progress.md`, inside that plan's own log root `L`. No worker writes under `impl-plans/progress/`.
- The record keeps everything README rule 6 requires: tasks started and finished, `shasum -a 256` of each edited file before and after the edit, every verification command with its exit status and full `L/<step>.log` path, every changed test expectation (old → new and the reason), and drift notes.
- It also holds the attribution record defined below.
- Progress records are evidence under `tmp/`, so they are never staged or committed. `odin/resident_app/design.md` and `tests.md` are **not** edited in session 5; this design's §7, §8.3, §9.4 and §21 are the authoritative description. Any file beyond the input lists needs the explicit scope amendment A-S5-1 below, approved by the user before that plan is dispatched.

**1A `plan-sysmon-resident-runtime`.**
- `writePaths` (exactly the effective input):
  - `odin/resident_app/system.odin` (new);
  - `odin/resident_app/app.odin`;
  - `odin/resident_app/system_test.odin` (new; line 1 `#+test`, line 2 `#+build darwin`);
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime` (`L`, which holds the logs and `progress.md`).
- Generated root: `.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime`, which the worker creates with `mkdir -p` (external, not in `writePaths`).
- 1A needs no amendment. `tray.odin` is not edited (§8.3 wrapper), and every other helper it uses is already package-visible or is recomputed in `system.odin`.
- Contract (unchanged names from the superseded plan §3): `System_Scope`, `system_tray_of`, `system_take_input`, `system_panel_wanted` and `sync_system`, plus the wrapper `system_tray_input(sc, snap, open) -> tm.Input` (§8.3).
- `sync_system` order: tray correction only when `system.tray != system.submitted && pol.system_correct_allowed(sc.s)`; then the §9.4 scene push; then collapse persistence into `view_state`.
- `app.odin` (≤ 20 added lines, result < 1000):
  - the `Scope.system` field;
  - `system_take_input` right after `sc.cfg.next` in `do_next`;
  - `system_panel_wanted` in `view_of`;
  - `sync_system` after `sync_dashboard_spinner(sc)` in `ordinary_turn`;
  - `a.system_mask != b.system_mask` in `panel_changed`;
  - `do_update`/`do_correct` call `system_tray_input`, and record `sc.system.submitted = in_.system` only when `rep.model_accepted`;
  - the `do_correct` attribute becomes `@(private = "package")`.
- Pinned tests: `system_tray_of_mapping`, `system_correction_guard_table`, `system_update_carries_tray`, `system_click_routed_before_correction`, `system_scene_push_rules`, `system_collapse_persistence_and_repaint`, `system_panel_wanted_rules`. The last one also asserts that `panel_changed` reports a `system_mask` difference.

**1B `plan-sysmon-resident-settings`.**
- Base `writePaths` (exactly the effective input):
  - `odin/resident_app/usage.odin`;
  - `odin/resident_app/settings_layout.odin`;
  - `odin/resident_app/system_ids_test.odin`;
  - `odin/resident_app/system_settings_test.odin` (new; `#+test` then `#+build darwin`);
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings` (`L`, which holds the logs and `progress.md`).
- Generated root: `.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings`, created with `mkdir -p` (external).
- **Scope amendment A-S5-1 (pending; needs explicit user approval before 1B is dispatched; user-QA Q6).** It adds exactly these four paths, and nothing else:
  - `odin/resident_app/settings.odin`: the `CPU`/`Memory` row names, the cell titles and the help anchor (§7, revision 12). The label renderer `settings_labels` lives only here (`settings.odin:157–207`).
  - `odin/resident_app/types.odin`: only the line `PANEL_MAX_LABELS :: 72`. The 64 cap drops the 65th and 66th labels.
  - `odin/resident_app/settings_test.odin`: only the `usage_grid` count.
  - `odin/resident_app/usage_keyboard_test.odin`: only the two Tab expectations below.

  The four base files cannot reach the §7 labels, the label capacity or green focused gates. Every pinned 1B test below depends on A-S5-1.

  Dispatch rule:
  - Step 4 writes the plan and the manifest entry with the base `writePaths` and a `scopeAmendment` object `{"id": "A-S5-1", "paths": [the four paths], "approved": false}`.
  - The dispatcher must not start 1B while `scopeAmendment.approved != true`. 1A dispatches independently.
  - When the user approves Q6, a checkpoint amendment sets `approved: true` and appends exactly the four paths to `writePaths` in both the plan and the manifest. Then 1B dispatches.
  - If the user declines, 1B is recorded as `blocked-awaiting-scope-approval` and Wave 2 does not start. 1B is never dispatched with a reduced scope or weakened gates.
- Changes in the base files:
  - `usage.odin`: `usage_bounds` rows 13/14 (the temporary `{}` is removed), `usage_hit` scans the system IDs and skips zero rectangles, and `system_on(p, id)`.
  - `settings_layout.odin`: only the `settings_chrome` system loop from the round-1 checkpoint amendment; the signature stays byte-identical.
- Changes in the A-S5-1 files: `settings.odin` labels and help anchor, and `PANEL_MAX_LABELS :: 72`.
- Expectation deltas, and nothing else in those files (the first three need A-S5-1):
  - `usage_grid`: `n == 58` becomes `n == 65`.
  - `usage_keyboard_navigation`: 8 Tabs from USAGE_BUDGET_ICON give `USAGE_BUDGET_PERCENT, USAGE_ALL, USAGE_NONE, SYSTEM_CPU_MENU, SYSTEM_CPU_ICON, SYSTEM_CPU_VALUE, USAGE_BACK, USAGE_TAB` (Memory is hidden at 300×320).
  - `budget_submitted_pointer_and_keyboard`: USAGE_NONE + Tab gives `SYSTEM_CPU_MENU`.
  - `system_id_contract`: line 19 becomes the real-bounds assertion; first line `#+test`.
- Pinned tests: `system_settings_geometry`, `system_settings_hit`, `system_settings_keyboard`, `system_settings_drawing`. Drawing covers the `CPU`/`Memory` labels, hidden help at 960×720, help below the Memory row at 960×800, 65 labels at 960×720 and painted visible cells.

**Wave-1 sibling rule (README rule 9, both directions).** 1A and 1B compile the same package. A diagnostic that points only into the sibling's `writePaths` is recorded with its log path as `blocked-by-sibling` and rerun after the sibling's edit lands. A worker never edits sibling files. 1A needs nothing from 1B and 1B needs nothing from 1A, because each one's tests use only its own new names.

**Gates (foreground; worker creates `G` and `L` with `mkdir -p`; full output in `L/<step>.log` with exit status).** Both plans run:
- command 0: protected SHA-256 values;
- command 1: `odin check odin/resident_app -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap`;
- command 3: `odin test odin/resident_app/policy -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:<G>/resident_policy_test`;
- commands 4–7 as in the superseded plan, each over its own files, and command 7 re-hashes the protected files:
  - 1A: `python3 -B .agents/odin-safety/check.py odin/resident_app/system.odin odin/resident_app/system_test.odin odin/resident_app/app.odin`, and `wc -l` on `app.odin` and `system.odin`.
  - 1B: `python3 -B .agents/odin-safety/check.py odin/resident_app/usage.odin odin/resident_app/settings_layout.odin odin/resident_app/system_ids_test.odin odin/resident_app/system_settings_test.odin odin/resident_app/settings.odin odin/resident_app/types.odin odin/resident_app/settings_test.odin odin/resident_app/usage_keyboard_test.odin`, and `wc -l` on `usage.odin`, `settings_layout.odin` and `settings.odin`. The last four paths are present because A-S5-1 is a dispatch precondition.
- **Per-worker attribution (SYS-DES-S5-05).** A worker never checks a checkout-wide diff against its own paths: the sibling's authorized edits are visible in the same tree, and untracked new files do not appear in `git diff`. Instead, each worker keeps an `## Attribution` block in `L/progress.md`. It holds:
  - `edited:` the exact list of repository files the worker created or changed, including new files such as `system.odin`, `system_test.odin` and `system_settings_test.odin`;
  - for each listed file, its `before` hash (`absent` for a new file) and its `after` hash.

  The worker's gate passes only if every `edited:` path is in its own `writePaths` and each file's current `shasum -a 256` equals its recorded `after`. Sibling edits never enter this check, so they cannot fail it.

Command 2 differs:
- 1A: `odin test odin/resident_app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=resident_app.system_tray_of_mapping,resident_app.system_correction_guard_table,resident_app.system_update_carries_tray,resident_app.system_click_routed_before_correction,resident_app.system_scene_push_rules,resident_app.system_collapse_persistence_and_repaint,resident_app.system_panel_wanted_rules,resident_app.limits_dashboard_states -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime/resident_app_test`, which must report `Finished 8 tests`. 1A also runs the superseded plan's checks 8–9 (`do_correct` attribute, guarded calls).
- 1B: the same flags with `-define:ODIN_TEST_NAMES=resident_app.system_id_contract,resident_app.legacy_usage_bounds_contract,resident_app.system_settings_geometry,resident_app.system_settings_hit,resident_app.system_settings_keyboard,resident_app.system_settings_drawing,resident_app.usage_keyboard_navigation,resident_app.budget_submitted_pointer_and_keyboard,resident_app.usage_failed_settings_frame_rejects_pointer,resident_app.usage_resize_discards_unsubmitted_candidate,resident_app.usage_promoted_icon_journey,resident_app.usage_back_keyboard,resident_app.usage_compact_legibility,resident_app.settings_style,resident_app.usage_grid,resident_app.settings_labels_are_bounded,resident_app.label_text_never_touches_a_saturated_slot,resident_app.settings_controls_use_visible_half_open_bounds,resident_app.usage_budget_targets_and_last_icon,resident_app.usage_hidden_targets_reject_hits,resident_app.usage_controls_do_not_overlap` and `-out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings/resident_app_test`, which must report `Finished 21 tests`. 1B also runs the round-1 checks 10–11 (`settings_chrome` signature, `dashboard.odin:359`) and `sed -n 1,2p odin/resident_app/system_ids_test.odin`, which must print `#+test` then `#+build darwin`.

Neither list contains `dashboard_surface_live` or a fixture define.

**Session-5 Reconcile order (SYS-DES-S5-05, round 5).** This is the only order. It supersedes the inherited "first serial Reconcile stage" timing of steps 0a, 0b and 0c (README lines 111 and 154, manifest `step0Timing`). Each step records its exit status and full log path, and a failed step stops everything after it.
- **`beforeWave1`, pre-dispatch, common to both workers.** It runs serially in this order:
  1. Step 4 checks 1–3.
  2. Step 0a, unchanged in content: the roots, including `tmp/sysmon-cpu-mem-20261227/reconcile` and `.raven/sysmon-cpu-mem-20261227/reconcile`, checked with `test -d`; `reconcile/protected-before.log`; and `reconcile/prepare.log`. 0a therefore stays before 0b and 0c, and whatever it creates is in the baseline.
  3. The joined-tree self-test (Step 4 handoff), which must pass.
  4. The capture.

  **Dispatch precondition for both 1A and 1B:** `test -s tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json`, the self-test log records a pass, and the capture hashes are in the Riela stage output. If the capture failed or is missing, neither worker is dispatched. Q6 (`scopeAmendment.approved == true`) is an additional precondition for 1B only. If 1B is approved after 1A started, the baseline is not re-captured, and the approval edits are recorded in `O`.
- **`afterWave1`, serial.** Both Wave-1 results must exist first. The steps run in this order:
  1. Worker exit statuses and protected SHA-256 values.
  2. The 29-test run.
  3. The joined-tree check, which must exit 0.
  4. Step 0b, unchanged in content.
  5. Step 0c, all nine rechecks writing their archive-only logs.
  6. Gauge-app is dispatched.

  The joined-tree check runs before any Reconcile writer outside `E`. That way the 0b edits (`mise.toml`, `tests/settings_gesture.py`, `odin/gauge_app/check.py`, `odin/resident_app/check.py`) and the nine 0c log roots never enter its comparison, and no extra exemption is needed. The 0b/0c obligations and the `check-modes-alignment.log` precondition of `afterWave2` are unchanged, and `step0c again` stays in `afterWave2`.

**`afterWave1` detail (serial, before gauge-app is dispatched).**
- Check the exit statuses both workers recorded, and check that the protected SHA-256 values are unchanged.
- Run the combined focused run once: the 29 names above, with `-out:.raven/sysmon-cpu-mem-20261227/reconcile/resident_app_wave1_test`, logged to `tmp/sysmon-cpu-mem-20261227/reconcile/resident_app_wave1_test.log`. It must exit 0 and report `Finished 29 tests`.
- **Joined-tree check (SYS-DES-S5-05, round 4).** This check covers the whole checkout: tracked and untracked files, content changes as well as status changes, and additions as well as removals. `.raven/` is gitignored and `tmp/` is not, so files under `tmp/` appear in `git status`. One script, `tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py`, has two modes, `capture` and `check`. Step 4 writes it and self-tests it (see the handoff). It reads `git status --porcelain=v1 -z --untracked-files=all` and parses the NUL-separated records. For an `R` or `C` record it reads both the destination and the source field, and both enter the path set. For each path it records a digest:
  - a regular file: `shasum -a 256`;
  - a missing path: `absent`;
  - a symlink: `link:<readlink>`;
  - a directory entry (a submodule or nested repository): its `git -C <p> rev-parse HEAD` plus the SHA-256 of its own `-z` status.
  - **Capture (`reconcile.beforeWave1` step 4), bound to the pre-dispatch handoff.** It runs once, after checks 1–3, step 0a and the self-test pass, and before either Wave-1 worker is dispatched:
    1. `mkdir -p tmp/sysmon-cpu-mem-20261227/reconcile` and `test -d` on it (idempotent after 0a), exit status recorded.
    2. `python3 -B …/joined_tree.py capture` writes `reconcile/status-before-wave1.z` (raw status) and `reconcile/tree-before-wave1.json`: `{head, entries: {path: {xy, digest}}}`.
    3. The script runs `git status` before it creates either file, so the baseline never lists its own snapshot. The baseline does list `joined_tree.py`, which already exists at that point.
    4. Reconcile writes the `shasum -a 256` of `tree-before-wave1.json` and of `joined_tree.py` into its stage output, the Riela communication record outside the checkout. The check recomputes both and stops if either differs, so the baseline cannot be edited inside the tree without detection.
  - **Check (`afterWave1` step 3: after the 29-test run, before 0b and 0c).** `joined_tree.py check` writes `reconcile/status-after-wave1.z` and `reconcile/tree-after-wave1.json`, then evaluates the rules below. It writes one line per violation, naming the rule and the path, to `reconcile/joined-tree.log`, and exits non-zero on any violation. The sets are:
    - `B`: the baseline entries.
    - `A`: the after entries.
    - `now(p)`: the current digest of any path.
    - `E`, the evidence prefixes: exactly `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime/`, `tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings/` and `tmp/sysmon-cpu-mem-20261227/reconcile/`. These three roots are named explicitly, and nothing else under `tmp/` is exempt. The reconcile prefix covers the two snapshot pairs (`status-*-wave1.z`, `tree-*-wave1.json`), `joined_tree.py`, `joined-tree.log`, `resident_app_wave1_test.log`, `protected-before.log` and `orchestration-changes.txt`.
    - `W`, the worker source paths: 1A's three files, 1B's four base files, and the four A-S5-1 files only when `scopeAmendment.approved == true`. The `tmp/` roots in `writePaths` are covered by `E`.
    - `O`, the authorized orchestration changes. These are the lines of `reconcile/orchestration-changes.txt`, `path<TAB>before<TAB>after<TAB>reason`, which Reconcile appends when it edits a file after capture. The only such edit is the Q6 approval checkpoint, which may touch only `impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` (`approved: true`), `impl-plans/active/plan-sysmon-resident-settings.md` and `impl-plans/active/README-sysmon.md`. An `O` line is valid only if its path is one of these three, its `before` equals `B`'s digest (or the HEAD blob digest if the path is clean at baseline), and its `after` equals `now(p)`. Any other `O` line fails.
  - The rules:
    1. **Baseline preserved.** Every `p ∈ B` that is not in `W ∪ O` and not under `E` must have `now(p) == B[p].digest` and the same `xy`. This catches further edits to a file that was dirty at baseline, the deletion of a baseline untracked file (`absent`), a revert of a baseline-dirty file to HEAD (it leaves the status, but its digest changes), and status changes. The six protected files are clean at HEAD `f13bf3d`, so they are not in `B`. If one of them changes it appears in `A \ B` and fails rule 2, and rule 4 checks them again.
    2. **No unauthorized new or removed path.** Every `p ∈ A \ B` must be in `W ∪ O` or under `E`. This catches new untracked files and tracked deletions (` D`, `D `) outside the authorized set. With rule 1, both directions of the path-set difference are checked.
    3. **Source delta equals attribution.** For `p ∈ W`, the baseline digest is `B[p].digest`, or for a path clean at baseline the `shasum -a 256` of `git show <head>:<p>` (`absent` if the path is not in HEAD). `changed(W) = {p ∈ W : now(p) ≠ baseline digest}` must equal the union of 1A's and 1B's `edited:` lists. For each listed file, `before` must equal its baseline digest and `after` must equal `now(p)`. A source file that changed without attribution, or an attributed file that did not change, fails.
    4. **Protected SHA-256**, unchanged and independent: the six protected files' hashes equal `reconcile/protected-before.log`.
  - The stage passes only if `joined-tree.log` records exit 0, rules 1–4 report no violation, and the 29-test run passed. The check never writes outside `E`. Steps 0b and 0c start only after this pass.
- Step 0a, which runs in `beforeWave1`, adds `mkdir -p .raven/sysmon-cpu-mem-20261227/reconcile` and `test -d` for it.
- No Raven-home writer runs here.

**Wave 2 `plan-sysmon-gauge-app` (delta only; revision-10/11 amendment text kept).**
- `dependsOn` is `["plan-sysmon-resident-runtime", "plan-sysmon-resident-settings"]`. It starts after `afterWave1` passes.
- `system_idle_bound(&c.system, demand && c.system.sampler_ok, now, idle_timeout_ms(c, v))`. This supersedes plan §4 line 91 (raw `demand`), following §5 Idle and D25.
- **Production-entry regression (SYS-DES-S5-04).** New test `system_app_next_sampler_failure_no_busy_wake` in the already-owned `odin/gauge_app/app/system_test.odin`. It is headless and follows the `make_ctx`/`free_ctx` + `app_next(ra.View{phase = .Live, attempt = 7}, c)` fixture in `intent_test.odin:99–118`.
  - Arrange:
    - `c.system.mask = SYSTEM_DEFAULT_MASK`, so the CPU row is enabled and raw demand is true;
    - `c.system.sampler_ok = false`;
    - `c.system.next_due_ns = 0` and `seq = 0`;
    - a base idle of 1000 ms, asserted as the precondition `idle_timeout_ms(c, v) == 1000`. If `make_ctx` gives a different base, the test clears only its own `Ctx` fields (`state.deadline_secs = 0`, no cached limits) and records that.
  - Act: `out := app_next(v, c)`, the production call site.
  - Assert:
    - `out.idle_timeout_ms == 1000`, so there is no 16 ms wake;
    - `out.system == nil`, so no frame is published;
    - `c.system.next_due_ns == 0` and `c.system.seq == 0`, so no sample ran;
    - `out.system_mask == SYSTEM_DEFAULT_MASK`.

  With the legacy raw-demand wiring (plan §4 line 91), the idle value is 16 and the test fails. The helper-level `system_idle_bound` cases stay. No native window, no new file, and no ownership change. The test runs in the unchanged command 2 (`gauge_app_test.log`).
- **Command 6 (SYS-DES-S5-03).** `L/design-check.sh` is the §12 script with `out=tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check`, plus the four §20.1 `turn-*` lines and the four `s5-*` lines below, before `cat`. That gives 6 + 4 + 4 = 14 status lines. Expect:
  - `sh tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check.sh` → exit 0;
  - `grep -c 'exit=0' tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/design-check/sysmon-status.txt` → `14`;
  - `sysmon-test.log` → 10 passing, `sysmon-turn-test.log` → 5 passing, `sysmon-s5-test.log` → 5 passing;
  - `sysmon-run.log`, `sysmon-turn-run.log` and `sysmon-s5-run.log` → no violation;
  - `sysmon-lean.log`, `sysmon-turn-lean.log` and `sysmon-s5-lean.log` → no errors.

  This supersedes the session-4 "→ 10" status count.
- `writePaths`, preferences in `system.odin` (D22), the sampler, cadence, host wiring, gates 1–5 and 7–11 and the AppKit defines are unchanged.

**Step 4 handoff (before dispatch).**
- New plan files `plan-sysmon-resident-runtime.md` and `plan-sysmon-resident-settings.md` carry the text above.
- `plan-sysmon-resident-app.md` gains a "Superseded (session 5, revision 12)" amendment: do not dispatch, archive only.
- `plan-sysmon-gauge-app.md` gains the wave-2 delta.
- `README-sysmon.md`: the plan table, rule 9's wave-1 row for 1A ↔ 1B, `afterWave1`, and step 0a adding the `reconcile` generated root.
- Dispatch JSON:
  - `session` session-5, `originalHead` = `git rev-parse HEAD` at Step 4 (currently `f13bf3df6b54025d137533706f968fbd84154b63`), `intakeHead` `8e8285f26360aa4d8c9da6fa33fc210b806ef0e8`, `designRevision` 12;
  - `waves`, and `plans[]` holding the three active plans;
  - `supersededPlans: ["plan-sysmon-resident-app"]` and nine `acceptedDependencies`;
  - 1A `writePaths` exactly as above; 1B base `writePaths` plus `scopeAmendment` (A-S5-1, `approved: false`);
  - `reconcile.beforeWave1` (capture) and `reconcile.afterWave1` as above, and `afterWave2` (revision 11 order) whose replay entry names both `turn-*` and `s5-*`;
  - `archive` naming the 15 files and triggered after `afterWave2`.
- `plan-sysmon-gauge-app.md` gains the command-6 count of 14 and the `app_next` regression. `README-sysmon.md` R4 and the manifest replay list `turn-*` and `s5-*`.
- **Progress policy carried through (SYS-DES-S5-01).**
  - `README-sysmon.md` rule 6 now reads: "Each session-5 plan writes its progress record only to `tmp/sysmon-cpu-mem-20261227/<planId>/progress.md` (inside its log root)". The required contents are unchanged, plus the `## Attribution` block. Rule 4's "record `shasum` in your progress log" points to the same file.
  - `plan-sysmon-resident-runtime.md` and `plan-sysmon-resident-settings.md` name `L/progress.md` as their only progress path.
  - In `plan-sysmon-gauge-app.md` (line 16) and in its manifest entry, Step 4 removes `impl-plans/progress/plan-sysmon-gauge-app.md` from `writePaths`. It adds an amendment line saying its progress record is `tmp/sysmon-cpu-mem-20261227/plan-sysmon-gauge-app/progress.md`. Every earlier "progress log" reference in that plan means this file.
  - README `afterWave1` gains the joined-tree check (round 4). README's step-0a/0b/0c timing lines (111 and 154) are rewritten to the session-5 Reconcile order (round 5): 0a, self-test and capture are in `beforeWave1`, before either dispatch; 0b and 0c run in `afterWave1` after the joined-tree check passes and before gauge-app; `step0c again` stays in `afterWave2`.
- **Joined-tree script and self-test (SYS-DES-S5-05, round 4).**
  - Step 4 writes `tmp/sysmon-cpu-mem-20261227/reconcile/joined_tree.py`, with stdlib only and `subprocess` calls to `git status --porcelain=v1 -z --untracked-files=all`, `git show` and `shasum -a 256`. It takes `--root`, `--config` (W, E, the allowed `O` paths and the `edited:` sources) and `--out`.
  - The manifest gains `reconcile.beforeWave1`, an ordered array: checks 1–3, step 0a, the self-test, the capture, and the dispatch precondition for both workers. `reconcile.afterWave1` is an ordered array: statuses and protected hashes, the 29-test run, `joined_tree.py check` (naming `tree-before-wave1.json`, `orchestration-changes.txt` and rules 1–4), `step0b`, `step0c`, then gauge-app dispatch. The tokens `step0b` and `step0c` appear only in their own elements, so check 2's index-order test is unambiguous. `reconcile.step0Timing` is rewritten: "0a in beforeWave1; 0b and 0c in afterWave1 after the joined-tree check passes; check-modes-alignment.log passing is a precondition of afterWave2; step0c again in afterWave2". `reconcile.step0c` keeps "again in `afterWave2`".
  - Self-test, in the foreground, after step 0a and before the capture. The config takes `W` and the log roots from the real manifest (`jq -r '.plans[] | select(.wave==1) | .writePaths[]'`, with A-S5-1 included only if approved) and uses `E` and the three `O` paths above. The scratch repository creates those real relative paths. It runs in a scratch repository created with `git init` under `.raven/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest/` (gitignored, so it never appears in the checkout's status), using the same script with `--root` pointed at the scratch repository. The fixture has: a committed clean `W` file; a committed file left modified (dirty) outside `W`; an untracked file outside `W`; and a `tmp/.../reconcile/` directory. Each case captures, mutates and then checks, and the full output and exit status go to `tmp/sysmon-cpu-mem-20261227/reconcile/joined-tree-selftest.log`:
    - T0 (valid, prescribed order):
      1. capture;
      2. edit a 1A file and create a 1B file (`system_settings_test.odin`), with both `edited:` lists matching;
      3. write reconcile snapshots, logs and the 29-test log under `E`;
      4. check → exit 0;
      5. only then simulate the 0b edits (`mise.toml`, `tests/settings_gesture.py`, `odin/gauge_app/check.py`, `odin/resident_app/check.py`) and a 0c log under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-core/`.

      T0 records the check's exit 0 before the simulated 0b/0c writes, as the log order shows;
    - T1: T0, plus a further edit to the baseline-dirty file → non-zero (rule 1);
    - T2: T0, plus deletion of the baseline untracked file → non-zero (rule 1);
    - T3: T0, plus a new file outside `W ∪ E` → non-zero (rule 2);
    - T4: T0, plus `git checkout --` of the baseline-dirty file (a revert to HEAD) → non-zero (rule 1);
    - T5: T0, with the second `W` file left out of `edited:` → non-zero (rule 3);
    - T6: T0, plus an `O` line for a path outside the three allowed files → non-zero;
    - T7 (order guard): T0 steps 1–3, then the simulated 0b/0c writes, then check → non-zero (rule 2). This shows why the check must precede 0b and 0c;
    - T8 (missing capture): check with no `tree-before-wave1.json` → non-zero. The dispatch precondition `test -s …/tree-before-wave1.json` also fails, so neither worker is dispatched.

    Completion: T0 exits 0, and T1–T8 each exit non-zero with the expected rule or reason in the log.
- Completion check for this part, with exit status recorded: `rg -n 'impl-plans/progress' impl-plans/active/README-sysmon.md impl-plans/active/plan-sysmon-resident-runtime.md impl-plans/active/plan-sysmon-resident-settings.md impl-plans/active/plan-sysmon-gauge-app.md impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json`.
  - Hits are allowed only in superseded pre-session-5 plan text that a later session-5 amendment overrides. There must be no hit in rule 6 or in any `writePaths`. Check it with `jq -e '[.plans[].writePaths[] | select(startswith("impl-plans/progress"))] | length == 0' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → `true`.
- Completion check: three commands on the **same** session-5 manifest, each with its exit status recorded. These replace the revision-11 predicate of §20.1, which encodes the session-4 topology and must not be evaluated in session 5.
  1. `python3 -B -m json.tool impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → exit 0.
  2. Structure and scope:
     ```sh
     jq -e '([.plans[].planId] == ["plan-sysmon-resident-runtime","plan-sysmon-resident-settings","plan-sysmon-gauge-app"]) and (.waves == [{wave:1,plans:["plan-sysmon-resident-runtime","plan-sysmon-resident-settings"]},{wave:2,plans:["plan-sysmon-gauge-app"]}]) and ((.plans[] | select(.planId=="plan-sysmon-gauge-app") | .dependsOn) == ["plan-sysmon-resident-runtime","plan-sysmon-resident-settings"]) and ((.acceptedDependencies | length) == 9) and (.supersededPlans == ["plan-sysmon-resident-app"]) and ((.plans[] | select(.planId=="plan-sysmon-resident-runtime") | .writePaths | sort) == (["odin/resident_app/system.odin","odin/resident_app/app.odin","odin/resident_app/system_test.odin","tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-runtime"] | sort)) and ((.plans[] | select(.planId=="plan-sysmon-resident-settings") | .scopeAmendment.paths | sort) == (["odin/resident_app/settings.odin","odin/resident_app/types.odin","odin/resident_app/settings_test.odin","odin/resident_app/usage_keyboard_test.odin"] | sort)) and ((.plans[] | select(.planId=="plan-sysmon-resident-settings")) as $p | ($p.writePaths | sort) == ((["odin/resident_app/usage.odin","odin/resident_app/settings_layout.odin","odin/resident_app/system_ids_test.odin","odin/resident_app/system_settings_test.odin","tmp/sysmon-cpu-mem-20261227/plan-sysmon-resident-settings"] + (if $p.scopeAmendment.approved == true then $p.scopeAmendment.paths else [] end)) | sort)) and ([.plans[] | select(.wave==1) | .writePaths[]] | group_by(.) | all(length == 1)) and (.reconcile.afterWave1 | join(" ") | (contains("Finished 29 tests") and contains("joined_tree.py check") and contains("tree-before-wave1.json") and contains("orchestration-changes.txt"))) and (.reconcile.beforeWave1 | join(" ") | (contains("mkdir -p tmp/sysmon-cpu-mem-20261227/reconcile") and contains("joined_tree.py capture") and contains("step0a") and contains("self-test") and contains("test -s tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json"))) and (.reconcile.afterWave1 | (map(test("joined_tree.py check")) | index(true)) as $j | (map(test("step0b")) | index(true)) as $b | (map(test("step0c")) | index(true)) as $c | ($j != null and $b != null and $c != null and $j < $b and $b < $c)) and (.reconcile.step0Timing | contains("after the joined-tree check"))' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json
     ```
     → `true`.
  3. Final gates and archive:
     ```sh
     jq -e '(.reconcile | has("afterWave3") | not) and (.reconcile.afterWave2 | join(" ") | (contains("mise run verify:gauge-app") and contains("mise run verify:resident-app") and contains("mise run verify:dashboard-panels") and contains("mise run verify:sys-metrics") and contains("mise run verify:safety") and contains("mise run verify:check-modes") and contains("deps.py: resident_app, gauge_app") and contains("step0c again") and contains("turn-*") and contains("s5-*") and contains("mise run test") and contains("protected SHA-256") and (contains("verify:tray-host") | not))) and (.reconcile.archive | contains("afterWave2")) and (.reconcile.archive | contains("15")) and (.reconcile.step0c | contains("afterWave2")) and (.reconcile.step0Timing | contains("afterWave2"))' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json
     ```
     → `true`.
- Common dispatch gate for 1A and 1B: checks 1–3 → `true`, step 0a exit 0, the self-test completion above, and `test -s tmp/sysmon-cpu-mem-20261227/reconcile/tree-before-wave1.json` → exit 0, with the capture hashes in the Riela stage output.
- Additional gate for 1B only: `jq -e '.plans[] | select(.planId=="plan-sysmon-resident-settings") | .scopeAmendment.approved == true' impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json` → `true`. Until then 1B is not dispatched. 1A needs the common gate only, never Q6.

**Archive and commit (Step 8).**
- Move these 15 files with `git mv` to `impl-plans/completed/`:
  - the 13 plan files: the nine committed plans, `plan-sysmon-resident-app` (superseded), `plan-sysmon-resident-runtime`, `plan-sysmon-resident-settings` and `plan-sysmon-gauge-app`;
  - `README-sysmon.md`;
  - `sysmon-cpu-mem-20261227-dispatch.json`.
- Completion checks:
  - `ls impl-plans/active | grep -cE '^(plan-sysmon-|plan-menubar-remaining-rate|README-sysmon|sysmon-cpu-mem-20261227-dispatch)'` prints `0`;
  - the same `grep -cE` over `impl-plans/completed` prints `15`.
- One local commit on `main`, with no push, merge or base integration. This replaces the §20 commit list, including its "progress logs" item. Stage paths explicitly:
  - each plan's source and test files from `writePaths`, excluding the `tmp/` log roots (1B's A-S5-1 files only if the amendment was approved). No `impl-plans/progress/` file exists or is staged, and the three `L/progress.md` records stay uncommitted under `tmp/`;
  - the step-0b edits;
  - the 15 renames;
  - this design and `design-docs/user-qa/system-monitor-defaults.md`.
- `git diff --cached --name-only` lists none of the six protected files, `tmp/` or `.raven/`, and their SHA-256 values equal `reconcile/protected-before.log`. Progress records stay in `tmp/` and are not committed.

**Acceptance invariant (revision 12).** `session5Safe` in `.riela/design-check/session5.qnt` (gitignored scratch):
- `noBusyWake`: `!samplerOk ⇒ idle == ms`.
- `idleBounded`: `idle ≤ ms`, and under effective demand with `ms ≥ 16`, `idle ≥ 16`.
- `cadenceKept`: under effective demand with `nextDue − now ≥ 16`, `idle ≤ nextDue − now`.
- `labelsFit`: `labelCount(h) ≤ 72`.
- `rowsHideBottomUp`: `memVis ⇒ cpuVis`.
- `tabOrder`: after Show/Hide all, Tab visits the visible system IDs in ascending order, then Back.
- `helpBelowRows`: the help label never overlaps a visible system row.

Model:
- Initial state: `initWith(h0, ok)` with `h0 ∈ {320, 400, 560, 670, 671, 720, 737, 738, 900}`, `ok` nondeterministic, `now = nextDue = 0` and idle 1000.
- Transitions:
  - `turnWith(dt, dem, ms)` is one `app_next`: effective demand, then a sample when due, then the idle bound. `dt ∈ {0, 5, 300, 995, 1000, 2500, 60000}` ms and `ms ∈ {0, 5, 16, 500, 1000}`.
  - `resize(h1)` changes the window height.
- Failure cases: a failed sampler, the rejected raw-demand variant (`idleBug`), the minimum window, the row-hiding boundaries 670/671 and 737/738, and the old 64-label cap.
- Directed tests (5): `samplerFailNoBusyWakeTest` (non-vacuity: `idleBug == 16`), `samplerOkCadenceTest`, `settings960x720Test`, `settings300x320Test`, `tallWindowOverflowsOldCapTest` (non-vacuity: 66 > 64).

`.riela/design-check/Session5.lean` (core Lean 4, no imports, `sorry`, `admit` or axioms) proves `no_busy_wake`, `idle_le_ms`, `wakes_by_deadline`, `raw_demand_busy_wakes`, `ok_cadence`, `b2n_le`, `labels_fit`, `mem_implies_cpu`, `at_960x720`, `at_300x320` and `old_cap_overflows`, plus `#print axioms`.

The reviewed `safe` (§12, `correctionSafe`/`gateTest` for 1A's guard) and `turnSafe` (§20.1) are reused unchanged.

Replay: append these lines to the §12 script before `cat`, using the same `check` helper. They run in gauge-app command 6 and in `afterWave2`.
```sh
check s5-typecheck quint typecheck "$dir/session5.qnt"
check s5-test      quint test --backend rust --match 'Test$' "$dir/session5.qnt"
check s5-run       quint run --backend rust --invariant=session5Safe --max-samples 500 --max-steps 30 --seed=0x5335 --verbosity 1 "$dir/session5.qnt"
check s5-lean      lean "$dir/Session5.lean"
```
Acceptance:
- every `s5-*` line reads `exit=0`;
- `sysmon-s5-test.log` lists 5 passing tests;
- `sysmon-s5-run.log` reports no violation at seed `0x5335`, 500 samples and 30 steps;
- `sysmon-s5-lean.log` has no errors, and its axioms are limited to `propext`, `Quot.sound` (and `Classical.choice` if it appears).

**Evidence (revision 12, Step 2 author run).**
- `quint --version`, `lean --version` and `mise exec -- quint --version` each returned "This command requires approval" in this sandbox, with no exit code and no log. The new sources are therefore **unverified (blocked), not passed**.
- A hand evaluation of every directed test matches its `.expect`. Example at 960×720: pitch 42, rows 631/673, Memory bottom 714, 714 + 24 > 720, labels 57 + 4 + 4 = 65.
- Acceptance needs the four `s5-*` commands to exit 0 in the Step 3 rerun, gauge-app command 6 or `afterWave2`.

**Evidence (Step 3 reviewer run, comm-000201; Quint 0.35.0, Lean 4.36.0).** This is the exit-1 baseline.
- Sources:
  - `session5.qnt`, unchanged since that run;
  - `Session5.lean`, which that run checked at its revision-12 first version.
- Results:
  - `quint typecheck .riela/design-check/session5.qnt` → exit 0 (transcript `9ccc9d`).
  - `quint test --backend rust --match 'Test$' .riela/design-check/session5.qnt` → exit 0, 5 passing (`24106f`).
  - `quint run --backend rust --invariant=session5Safe --max-samples 500 --max-steps 30 --seed=0x5335 --verbosity 1 .riela/design-check/session5.qnt` → exit 0, no violation (`173f26`).
  - `lean .riela/design-check/Session5.lean` → **exit 1** at line 69 (`mem_implies_cpu`: "No usable constraints found"; its axiom report includes `sorryAx`) (`456023`).
  - Same run, reused sources: the `system_turn.qnt` typecheck, test (5 passing) and run (`turnSafe`, seed `0x5354`, no violation) each exited 0; `lean SystemTurn.lean` exited 0 with 8 theorems.
- That run created no log files; the transcripts are identified by chunk ID.

**Revision-12 round-2 change (SYS-DES-S5-02).** `mem_implies_cpu` keeps its statement. The proof no longer uses `simp` and works in three steps:
1. `of_decide_eq_true hm` turns the Boolean hypothesis into `rowTop h 14 + pitchOf h - 2 ≤ h`.
2. After `unfold rowTop`, `omega` derives `rowTop h 13 + pitchOf h - 2 ≤ h` from the same pitch.
3. `decide_eq_true` closes the Boolean goal.

No other theorem, definition, model line or replay command changed, and the file has no `sorry`, `admit` or axiom.

**Round-2 Step 2 status.** `quint --version` and `lean --version` again returned "This command requires approval", with no exit code. The revised `Session5.lean` is therefore **unverified (blocked), not passed**.

Required current-source replay, from the repository root with the §12 `check` helper and `out=.raven/design-check`:
- `sysmon-s5-typecheck.log`, `sysmon-s5-test.log`, `sysmon-s5-run.log` and `sysmon-s5-lean.log` must exist, and `sysmon-status.txt` must show four `s5-* exit=0` lines;
- the test log shows 5 passing, and the run log shows no violation at seed `0x5335`, 500 samples and 30 steps;
- the Lean log shows no errors and 11 `#print axioms` reports, none of which contains `sorryAx`.

This runs in the Step 3 rerun, in gauge-app command 6 and in `afterWave2`. The exit-1 baseline above stays recorded.

| Intake item | Resolution |
|---|---|
| Split resident-app into 2 parallel plans whose files never overlap | 1A/1B above (D23). Overlap and exact-scope checks are in Step 4 check 2 |
| 1A scope (`system.odin`, `app.odin`, `system_test.odin`) | Exactly these 3 files plus the authorized `L`/`G` roots. `tray.odin` is not needed (§8.3 wrapper), and no package docs or `impl-plans/progress` path is written |
| 1B scope (4 files) | Base `writePaths` are exactly these 4 plus the roots. The 4 extra files are amendment A-S5-1, pending explicit user approval (Q6). 1B does not dispatch until approval is given (D24) |
| `system_ids_test.odin` tags | `#+test` line 1, `#+build darwin` line 2 (check.py rule) |
| Wave 2 sampler, cadence, prefs and host; no busy wake | Gauge-app delta above; §5 Idle; D25; `noBusyWake`; `system_app_next_sampler_failure_no_busy_wake` through production `app_next`; command 6 = 14 statuses |
| `odin check` and focused `-o:none` runs with logs and binaries roots | Gates above; §10 unchanged |
| Archive all completed plans at Step 8; one local commit | 15-file archive and commit above |

**Revision 12, round 2 (Step 3 review comm-000201).**

| Finding | Resolution |
|---|---|
| SYS-DES-S5-01 (high) | Wave-1 `writePaths` are exactly the input lists plus the authorized roots. Package docs and `impl-plans/progress` are removed, and progress goes to `L/progress.md`. The four extra Settings files are amendment A-S5-1, with `approved: false` until the user approves Q6, and 1B dispatch is gated by `jq -e … .scopeAmendment.approved == true`. The 8, 21 and 29-test gates and the protected checks stay. D24 and Q6 are rewritten (no default) |
| SYS-DES-S5-02 (mid) | `mem_implies_cpu` is proved through Nat bounds (`of_decide_eq_true` → `omega` → `decide_eq_true`) with the statement unchanged. The reviewer's exit-1 baseline and Quint passes are recorded. The current-source Lean replay is pending, because the author sandbox needs approval |
| SYS-DES-S5-03 (mid) | The revision-11 predicate is not used in session 5. Step 4 checks 2 (structure and scope) and 3 (final gates with `turn-*` and `s5-*`, archive, `step0c`, `step0Timing` after `afterWave2`) both run on the same manifest. Gauge-app command 6 now expects 14 statuses and 10/5/5 passing tests |
| SYS-DES-S5-04 (mid) | The headless `system_app_next_sampler_failure_no_busy_wake` test runs through production `app_next` in the owned `system_test.odin`: idle 1000, no frame, deadline and seq unchanged. It fails under raw-demand wiring |

**Revision 12, round 3 (Step 3 review comm-000203).** Step 3 verified S5-02, S5-03 and S5-04 as resolved: `lean Session5.lean` exit 0 with 11 reports (transcript `273a9b`); `session5.qnt` typecheck 0, test 0 (5 passing), run 0 with no violation (`6cfb72`, `8334ab`, `bbe6b4`).

| Finding | Resolution |
|---|---|
| SYS-DES-S5-01 (mid, remaining part) | One progress policy for 1A, 1B and gauge-app: `tmp/sysmon-cpu-mem-20261227/<planId>/progress.md`, with rule-6 contents kept. Step 4 rewrites README rule 6 (and rule 4's pointer), names `L/progress.md` in both Wave-1 plans, and removes `impl-plans/progress/plan-sysmon-gauge-app.md` from the gauge-app plan and manifest `writePaths`, with an `rg` and `jq` completion check. Step-8 staging excludes progress records |
| SYS-DES-S5-05 (mid) | The checkout-wide per-worker `git diff` gate is removed. Workers attribute their own edits (`edited:` list with before/after hashes, new files included). Serial `afterWave1` compares `git status --porcelain=v1 --untracked-files=all` against the recorded pre-wave baseline and checks that every new path is in the union of the authorized Wave-1 paths and log roots, so tracked and untracked files are both covered. The protected SHA-256 check stays separate |

**Revision 12, round 4 (Step 3 review comm-000205).** Step 3 verified S5-01 through S5-04 and the S5-05 attribution as resolved, and confirmed baseline HEAD `f13bf3d`. Q6 is still pending.

| Finding | Resolution |
|---|---|
| SYS-DES-S5-05 (mid, joined-tree gate) | The line-diff gate is replaced by `joined_tree.py`. The capture (`reconcile.beforeWave1`) is bound to the pre-dispatch handoff: it runs after checks 1–3 and the self-test, immediately before the first Wave-1 dispatch, and after `mkdir -p`/`test -d` of the reconcile root. It records `-z` status plus a per-path digest. Its own snapshot and script hashes go to the Riela stage output. The check exempts only three named evidence roots (the two worker log roots and the reconcile root, which holds both snapshot pairs), with no global `tmp/` exemption. Rule 1 keeps every baseline path's digest and status (content edits, removals and reverts). Rule 2 rejects any after-only path outside `W ∪ O ∪ E` (additions and tracked deletions). Rule 3 makes the `W` content delta equal the union of the `edited:` lists. Rule 4 is the independent protected SHA-256 check. Authorized orchestration edits (the Q6 approval checkpoint, three named files) are listed with before/after hashes in `orchestration-changes.txt`. Step 4 self-tests T0 (pass) and T1–T6 (fail) in a gitignored scratch repository and adds `beforeWave1`/`afterWave1` terms to check 2. `writePaths`, attribution, the Q6 gate, the 29-test gate and the protected hashes are unchanged |

**Revision 12, round 5 (Step 3 review comm-000207).** Step 3 verified that the gate accounts for its own snapshots and detects changes to baseline-dirty files. Q6 is still pending.

| Finding | Resolution |
|---|---|
| SYS-DES-S5-05 (mid, sequencing) | There is now one "Session-5 Reconcile order". `beforeWave1` runs checks 1–3 → step 0a (roots, `protected-before.log`) → self-test → capture. Both workers need `test -s …/tree-before-wave1.json` and a passing self-test. Q6 applies only to 1B, and the "1A on checks 1–3 alone" clause is replaced. `afterWave1` runs statuses/protected → 29-test run → joined-tree check (exit 0) → step 0b → step 0c → gauge-app dispatch, so 0b edits and 0c logs never enter the comparison and need no new exemption. The README timing lines 111/154 and manifest `beforeWave1`, `afterWave1` and `step0Timing` are rewritten. Check 2 asserts the presence and the index order `joined_tree.py check` < `step0b` < `step0c`; the jq expression returned `true` on an ordered sample and `false` on a reordered one. The self-test T0 follows the prescribed order using the real manifest scope (check exit 0 before simulated 0b/0c writes). T7 (check after 0b/0c → fail) and T8 (missing capture → fail, blocks both dispatches) are added, and T1–T6 are kept. The 0b/0c obligations, `step0c again` in `afterWave2`, attribution, protected hashes, the 29-test gate and Q6 are unchanged |


