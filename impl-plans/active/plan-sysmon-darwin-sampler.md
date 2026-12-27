# Implementation Plan: `plan-sysmon-darwin-sampler`

- **planId**: `plan-sysmon-darwin-sampler`
- **planPath**: `impl-plans/active/plan-sysmon-darwin-sampler.md`
- **wave / dependsOn**: wave 2, `["plan-sysmon-core"]`
- **designReference**: `design-docs/specs/design-system-monitor.md` §2, §4, §10 ("sys_metrics/darwin"), D1, D7, D9
- **writePaths**:
  - `odin/sys_metrics/darwin/sampler.odin`
  - `odin/sys_metrics/darwin/sampler_test.odin`
  - `odin/sys_metrics/darwin/design.md`
  - `impl-plans/progress/plan-sysmon-darwin-sampler.md`
  - `tmp/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler` (artifact root; amendment round 1)
- **sharedPaths**: `[]`
- **artifactRoots**: `["tmp/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler"]` (session 3: archive-only; only the Reconcile recheck writes here). The external generated root `G = .raven/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler` is not an artifact root because `.raven` resolves outside the working directory (README rule 3, plan-contract-validate round 1).
- **Session 3 status**: committed in HEAD `2406274`. This is an archive-only accepted dependency, never dispatched. See the end-of-file amendment.
- Shared rules: `impl-plans/active/README-sysmon.md`

## 1. Intent and context

Create `package sys_metrics_darwin` (`#+build darwin`, directory `odin/sys_metrics/darwin`, importing `sm ".."`). It fills a `sm.Raw` from direct Mach and sysctl calls. There is no subprocess, allocation, thread, callback or retained kernel memory.

It runs on the main thread once per second (D1). `plan-sysmon-gauge-app` owns the `Sampler` and calls it.

## 2. Non-goals and forbidden edits

- Do not edit `odin/sys_metrics/*.odin` (core plan). If a core shape is missing, log the gap; do not add it here.
- No `core:os` process APIs and no `exec`.
- No global mutable state apart from the foreign `mach_task_self_` symbol.
- Do not cache anything across calls apart from the `Sampler` fields.

## 3. Contract (exact; used by `plan-sysmon-gauge-app`)

```
Sampler :: struct { host: u32, page_size: u64, ok: bool }
Sample_Error :: enum u8 { None, Not_Initialized, Clock, Cpu, Vm, Memsize, Swap }
sampler_init    :: proc(s: ^Sampler) -> Sample_Error
sampler_destroy :: proc(s: ^Sampler)                                // idempotent; accepts zero value
sample          :: proc(s: ^Sampler, out: ^sm.Raw) -> Sample_Error  // first failing source, or None
monotonic_ns    :: proc() -> (ns: i64, ok: bool)                    // clock_gettime(CLOCK_MONOTONIC)
```

`sample`:
- Zero `out^` first.
- Set `out.now_ns` from `monotonic_ns`. A clock failure returns `.Clock` with every `*_ok` false.
- Then query CPU, VM, memsize and swap independently. Each sets only its own flag.
- Return the first failing source's error, but always attempt every source.

## 4. File-level details (`sampler.odin`)

**Foreign declarations.** One `@(default_calling_convention="c", private="file") foreign` block from `foreign import sys_lib "system:System.framework"`. It declares:
- `mach_task_self_: u32`, `mach_host_self`, `mach_port_deallocate`;
- `host_page_size`, `host_processor_info`, `host_statistics64`, `vm_deallocate`;
- `sysctlbyname`, `clock_gettime`. `clock_gettime` may come from `core:sys/posix`; prefer posix if it exposes `CLOCK_MONOTONIC`.

Use exact C widths: `kern_return_t = i32`, `natural_t = u32`, `mach_msg_type_number_t = u32`, `vm_address_t = uint`, `vm_size_t = uint`.

**CPU.**
- Call `host_processor_info(host, PROCESSOR_CPU_LOAD_INFO=2, &count, &info, &info_count)`.
- On `KERN_SUCCESS`, the very next statement is `defer vm_deallocate(mach_task_self_, vm_address_t(uintptr(info)), vm_size_t(info_count) * size_of(i32))`, before any validation.
- Require `info_count == count*4` and `1 <= count <= sm.MAX_CORES`. Otherwise `cpu_ok = false`.
- Copy with `CPU_STATE_USER=0, SYSTEM=1, IDLE=2, NICE=3` into `out.cores[k]` and set `out.ncores = count`.

**VM.**
- `@(private="file") Vm_Statistics64_Rev1`, a C-layout struct of exactly 152 bytes, with `#assert(size_of == 152)` and `#assert(offset_of(...))` for each offset:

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

  Fill the remaining fields with the real field list from `<mach/vm_statistics.h>`, or with padding arrays that satisfy the offsets.
- Constants: `HOST_VM_INFO64 :: 4`, `HOST_VM_INFO64_REV1_COUNT :: 38`, `VM_NEEDED_WORDS :: 36`.
- Call `host_statistics64(host, HOST_VM_INFO64, &buf, &n)` with `n = 38` on input.
- Decode through `@(private) vm_decode :: proc(buf: ^Vm_Statistics64_Rev1, n: u32, kr: i32, out: ^sm.Raw)`. Package-private, so the test can call it. It sets `vm_ok` only if `kr == 0 && 36 <= n && n <= 38`, and then fills `out.vm`.

**Memsize and swap.**
- `sysctlbyname("hw.memsize", &u64, &len=8, nil, 0)`: require return 0 and `len == 8`. Then set `mem_total` and `mem_ok`.
- `vm.swapusage` into `Xsw_Usage{total, avail, used: u64, pagesize: u32, encrypted: b8 + pad}` with `#assert(size_of == 32)`: require return 0 and `len == 32`. Then set `swap_total`, `swap_used` and `swap_ok`.

**Init and destroy.**
- `sampler_init` stores `mach_host_self()` and `host_page_size(host, &ps)`. It requires kr 0 and `ps > 0`, then sets `ok = true`.
- `sampler_destroy`: if `s.host != 0`, call `mach_port_deallocate(mach_task_self_, s.host)` once, then set `s^ = {}`.
- `sample` copies `s.page_size` into `out.page_size`.

## 5. Patterns to imitate

- `vendor/gekko/gputest/sample.odin:11-51`: file-private foreign block, `#assert` struct size, count check after a Mach call.
- `.agents/odin-safety/GUIDE.md`: `defer` immediately after successful acquisition; no early return between acquisition and `defer`.

## 6. Pitfalls

- `defer vm_deallocate` must come immediately after the success check, before the `info_count` validation. Otherwise a malformed reply leaks.
- Never pass the full-structure count (104) with the 152-byte buffer. Use 38.
- `host_page_size` is the kernel page size (16 KiB on Apple silicon). Do not use `getpagesize()` and do not hardcode 4096.
- `mach_host_self()` returns a send right that must be released once. Do not call it per sample.
- Swap failure must not clear `vm_ok`/`mem_ok`, and VM failure must not clear `cpu_ok`.
- `CLOCK_MONOTONIC` on macOS continues across sleep. Do not substitute `mach_absolute_time`, which pauses during sleep.

## 7. Tests (`sampler_test.odin`): situation → expected

- live: init → `.None`; two samples about 1 s apart (`time.sleep`) → both `cpu_ok`, `ncores >= 1`, `vm_ok`, `mem_ok`, `mem_total > 0`; `sm.mem_build` gives `used <= total`; the second `now_ns` is greater than the first.
- `vm_decode` with `kr = 0`, `n = 38` → `vm_ok` and fields copied (sentinel values per field). `n = 35` → `vm_ok == false`. `kr = 5` → false. `n = 39` → false.
- independence: `out` pre-set with `cpu_ok = true, swap_ok = true`, then `vm_decode` with a short reply → `cpu_ok` and `swap_ok` unchanged, `vm_ok` false.
- leak: 1,000 `sample` calls → the resident size, read with `task_info` (`MACH_TASK_BASIC_INFO`, as in gputest), grows by ≤ 1 MiB.
- `sampler_destroy` twice, and `sampler_destroy` on a zero value → no crash; `s.host == 0`.
- `sample` on a zero `Sampler` → `.Not_Initialized`, every `*_ok` false.
- The layout `#assert`s compile (an implicit check).

## 8. Verification (foreground; exit code and log path for each)

`G` = `.raven/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler` (binaries) and `L` = `tmp/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler` (logs). Reconcile step 0a creates both.

1. `odin check odin/sys_metrics/darwin -no-entry-point -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` → exit 0.
2. `odin test odin/sys_metrics/darwin -o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler/sys_metrics_darwin_test` → exit 0.
3. Plan-local dependency closure (README rule 10): tag `darwin`, package `odin/sys_metrics/darwin`, rules `+odin/sys_metrics/darwin +odin/sys_metrics` → exit 0 and `ok`. No `vendor/gekko` and no other in-repo package. The Raven `deps.py` form writes under `.raven/` and runs only in the Reconcile stage after wave 2.
4. `python3 -B .agents/odin-safety/check.py odin/sys_metrics/darwin` → exit 0. This plan owns the whole directory. There must be no unsafe `defer` or foreign findings. The repo-wide check runs at reconcile.
5. `grep -n "exec\|posix_spawn\|popen" odin/sys_metrics/darwin/sampler.odin` → no matches.

## 9. Done criteria

- §3 names are exact.
- Commands 1–5 pass, with logs under `tmp/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler/`.
- `design.md` records the ABI table (416/104/38, the 152-byte prefix, offsets, `36 ≤ n ≤ 38`) and the independent-failure rule.
- The progress log is complete.

## Amendment 2026-12-27 (blocked-wave-scope-or-contract, round 1)

- **Trigger**: this wave-2 plan has not been dispatched yet, but it had the same defect that blocked wave 1. Its test wrote `.raven/sysmon/sys_metrics_darwin_test`, and `build:port-raven` plus `deps.py` write under `.raven/` while `artifactRoots` was empty.
- **Decision**:
  - Declare the bounded artifact root `tmp/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler`. It is in `writePaths` and is the only `artifactRoots` entry.
  - The test binary and logs go there.
  - `deps.py` moves to the README Reconcile stage (after wave 2). It is replaced per plan by the README rule 10 export under `R`.
- **Unchanged**: planId, wave, dependsOn, source `writePaths`, the §3 contract and the §7 tests.

## Amendment 2026-12-27 (session 3, design revision 8): archive-only

- Committed in HEAD `2406274` (2/2 live Darwin tests). The closure is verified. No Quint or Lean model is needed for this thin FFI wrapper. The plan is not dispatched and not reimplemented.
- Reconcile step 0c (before wave 1, again after wave 3) runs §8 commands 1–2 with binaries in `.raven/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler/` and logs in `tmp/sysmon-cpu-mem-20261227/plan-sysmon-darwin-sampler/`. The exact commands are in the dispatch JSON `acceptedDependencies`.
- The `deps.py` gate `darwin` (`--forbid-tests-under odin --forbid vendor/gekko`, README R3) runs after wave 1.
- At Step 8 the workflow `plan-archive` node moves this file to `impl-plans/completed/`.
