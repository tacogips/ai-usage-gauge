# Design: Realtime CPU and Memory Monitor (menu bar, popover, dashboard)

Revision 3. It addresses Step 3 findings SYS-DES-01 … SYS-DES-06 (revision 2) and the open SYS-DES-01 and SYS-DES-04 items from the revision 2 review; see §14.

## 1. Context and baseline

- **Issue reference**: `workflowInput` (`workflowMode: issue-resolution`). No issue URL or number was supplied. Title: "Add realtime CPU and memory usage monitoring to menu bar icon, popover, and dashboard (btm-inspired)".
- **Baseline checked**: `design-docs/specs/design-odin-audit-resolution.md` keeps its package-boundary, quad-budget, pump-timeout, tray-generation and settings-record rules. `design-docs/user-qa/codex-quota-policy.md` is unrelated. Per-package contracts read: `odin/tray_model/design.md`, `odin/tray_host/design.md`, `odin/resident_app/design.md` + `ownership.md`, `odin/dashboard_scene/design.md` + `panel_order/design.md`, `odin/gauge_app/design.md`. None covers system resources. This dedicated document exists because the feature adds a package and touches seven existing ones. Per-package `design.md`/`tests.md` files receive only the deltas named here during implementation.
- **Scope**:
  - Sampling about once per second on macOS. CPU: overall busy, user, system, nice and idle, plus per core. Memory: used, total, available, app, active, wired, compressed, cached files. Swap: used and total.
  - Four surfaces: menu bar strip, stay-open popover rows, a dashboard System panel, and Settings → Menu bar toggles.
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
- **Resumption**: the deadline survives demand changes. A quick toggle does not sample early. Example: last sample at 59.0 s, demand off at 59.1 s and back on at 59.2 s. Nothing is sampled at 59.2 s. The next sample waits for the existing deadline at 60.0 s, so it is 1 s after the previous point and the 60-point capacity bound still holds. If the deadline has already passed when demand returns (an off period ≥ 1 s), the sample runs in that same turn. In both cases the first sample after resumption is a CPU baseline, because of `cpu_reset`. CPU is absent for that one frame, while memory is present. Expiry drops stale points without any history reset.
- **Idle**: under demand, `idle_timeout_ms = min(existing, clamp(next_due - now, 16, 1000))`. Without demand it is unchanged.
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
- `STRIP_MAX_W` becomes `3682 + 2*(14+36+6+48) = 3890` at 2x (1945 at 1x). `tray_host.STRIP_MAX_W` becomes 1945. Lean bounds change in `tray_model/proofs/TrayModel.lean` (3682 → 3890) and `tray_host/proofs/TrayHost.lean` (1841/3682 → 1945/3890, still ≤ 4096).
- **Rows**: after the vendor sections and before `sep_options`, emitted only for set row bits. `sep_system` is a Separator; `system_cpu` and `system_mem` are disabled Text rows. Labels:
  - `CPU 23%  ·  user 15%  sys 8%  idle 77%`. Absent: `CPU —`.
  - `Memory 11.2 / 32.0 GB (35%)  ·  swap 0.5 / 2.0 GB`. When swap is absent: `…  ·  swap n/a`. When memory is absent: `Memory —`.
  - GB uses GiB tenths `(bytes*10 + 2^29) >> 30` in `u128`. Percent is `(used*100 + total/2)/total`. `MEM_MAX` keeps each label ≤ 64 bytes.
- **Dirty classification** adds no `Change` bit: system strip fields belong to `StripKey`; system row labels belong to `.VendorRows`, now documented as "vendor and system status rows"; row presence is covered by `.Structure`.
- **Capacity**: `SLOT_ENTRIES` 64 → **67**. That is the current 63 without approval, plus 1 for approval, plus 3 system rows. The pool grows to 26,152 ≤ 32,768.
- **`tray_host`**: `portable.published` accepts `system_cpu` and `system_mem`. `portable.MAX_ROWS` 64 → 67 (Gekko allows 128). `TrayHost.lean` sets `maxRows`/`nativeRows` to 67.

### 8.3 System correction (`resident_app/system.odin`, guard in `resident_app/policy`)
- **`Scope` additions**: `system_frame`, `have_system_frame`, `system_mask`, `system_tray: tm.System_Input`, `system_submitted: tm.System_Input`, `system_pushed_attempt`, `system_pushed_seq`. `do_next` copies `in_.system^` when it is non-nil, copies `in_.system_mask`, and recomputes `system_tray`.
- `tray_input(sc, snap, open)` merges `sc.system_tray` into every authoritative update (`do_update`, `do_correct`) and records `system_submitted` after the model accepts it.
- **Guard**: the pure read-only predicate `pol.system_correct_allowed(s: State) -> bool` lives in the policy package. It adds no `Op` and no state. It is true iff all of these hold:
  - `s.initialized && s.attached`
  - `s.accepted > 0` and `s.candidate == 0`
  - `!s.quitting` and `!s.tray_model_closed`
  - `!s.host_behind` and `!s.model_prefs_dirty`
  - `s.terminal == .None` and phase `!= .Done`
- **`sync_system(sc)`** runs in `ordinary_turn` after the `.Decide` effects. If `system_tray != system_submitted` and the guard holds, it calls `do_correct(sc, sc.s.model_toggle, 0)`. The existing `.Correct` feed records the outcome. A replacement failure leaves the host behind, followed by a resync, as today.
- **What it leaves alone**: the accepted revision, `model_toggle` and optimistic deferred preferences are never disturbed. While `model_prefs_dirty` is set it waits for the authoritative update, which then carries the system view.
- **Click ordering**: the turn's tray poll runs before `do_next` and `sync_system`. A stale queued click is still rejected and never retargeted.
- **Validation**: `resident_app` checks `system_tray` against §8.1 before submitting. Invalid values are dropped and never sent, so a `tm` rejection cannot become a fatal `.Input`.
- **Efficiency**: a native `si.update` happens only when the projected output changes (§8.1). Gekko cannot report whether the popover is open, so enabled popover rows republish on visible label changes even while it is closed (user-QA Q2).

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
- **Memory panel**: under the graph, one stacked bar (App, Wired, Compressed, Cached, Free), followed by legend rows:
  - `Used 11.2 / 32.0 GB (35%) · Available 20.8 GB`
  - `App 8.1 GB · Wired 2.0 GB · Compressed 1.1 GB`
  - `Active 6.0 GB · Cached 4.3 GB`
  - `Swap 0.5 / 2.0 GB`, or `Swap unavailable`.
- **CPU header line**: `user 15% · sys 8% · nice 0% · idle 77%`.
- **Placeholders**: no frame yet: `Waiting for first sample…`. CPU absent: `CPU —`.
- **Height**: wide `SYSTEM_H = 42 + 16 + 120 + 8 + 64 + 16 = 266`. Narrow `42 + 2*(16+120+8+64) + 16 = 474`. Collapsed uses `COLLAPSED_H`.
- **Budget**: at most 2×60×2 graph quads, 128 core quads, and about 40 breakdown, grid and tooltip quads (≈ 410 total), plus ≤ 26 labels. This sits well within `MAX_QUADS 32768` / `MAX_LABELS 1024` and the existing degradation path.

### 9.3 Hover
- `Scene` gains non-reducer fields `sys_hover_kind: enum {None, Cpu_Plot, Mem_Plot, Core, Mem_Segment}` and `sys_hover_idx: int`. `on_pointer` sets them on Move/Enter/Down by hit-testing the System panel rectangles, the same way `subday_hover_*` works. Leave or a miss clears them. A change re-stages the frame. The reducer, `dst.State`, gestures and chart pan are untouched.
- **Tooltip**: a semi-transparent card in the `compose_hover_tooltip` style, drawn last and clamped to the viewport. Values come only from the selected point or current frame:
  - Plot column with a point: `-Ns` (N = whole seconds of that point's age), `CPU 23% (user 15% · sys 8% · nice 0% · idle 77%)` from the point's CPU fields, and `Memory 35% · 11.2 / 32.0 GB` from the point's `mem_used`/`mem_total`. Each series line shows `—` when absent in that point.
  - Gap column: `-Ns · no sample`.
  - Core bar: `Core 3 · 45%` (current frame).
  - Memory segment: `Wired · 2.0 GB · 6%` (current frame).

### 9.4 API
- `set_system(s: ^Scene, f: ^sm.Frame) -> (changed: bool, err: Error)` copies the frame into scene-owned fixed storage, with no allocation. It re-stages through `stage_and_commit` only when resident, `.System` is not collapsed, and the panel intersects the viewport. On failure the previous frame and view are kept. Busy, Closed and reentrancy rules match the other mutators.
- `resident_app.sync_system` calls it when the scene is Live and ready, Settings is inactive, and either the frame `seq` or the attempt serial has changed since the last push. When it returns `changed`, it calls `win.request_display`. The same call seeds newly opened windows without editing `dashboard.odin`.

## 10. Verification plan

Focused foreground commands from the repository root. Modes come from `scripts/check_modes.py`: `-o:none`, plus `-o:speed` only when `ODIN_CHECK_RELEASE=1`.
```
odin check odin/sys_metrics -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap
odin check odin/sys_metrics/darwin -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap
odin test odin/sys_metrics -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin test odin/sys_metrics/darwin -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin test odin/tray_model -o:none -vet -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin test odin/tray_host -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin test odin/dashboard_scene -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin test odin/resident_app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin test odin/gauge_app/app -o:none -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
mise run verify:tray-model && mise run verify:tray-host && mise run verify:dashboard-panels
mise run verify:packages && mise run verify:safety && mise run verify:check-modes && mise run test
```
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
- **Divergence from btm**: memory "used" follows Activity Monitor (app + wired + compressed); every component is still shown (Q3).
- User decisions with defaults are recorded in `design-docs/user-qa/system-monitor-defaults.md` (Q1–Q4).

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
