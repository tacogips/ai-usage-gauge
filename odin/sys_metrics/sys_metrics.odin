package sys_metrics

MAX_CORES :: 128
HISTORY :: 60
WINDOW_NS :: i64(60_000_000_000)
INTERVAL_NS :: i64(1_000_000_000)
MAX_DELTA_GAP_NS :: i64(2_500_000_000)
WRAP_GUARD :: u32(1) << 31
MEM_MAX :: u64(1) << 50

Core_Ticks :: struct { user, system, idle, nice: u32 }
Vm_Pages :: struct { active, wire, purgeable, compressor, external, internal: u64 }
Raw :: struct {
 now_ns: i64, ncores: u32, cores: [MAX_CORES]Core_Ticks, cpu_ok: bool,
 vm: Vm_Pages, page_size, mem_total: u64, vm_ok, mem_ok: bool,
 swap_used, swap_total: u64, swap_ok: bool,
}
Cpu :: struct {
 present: bool, busy, user, system, nice, idle: u16, ncores: u16,
 core: [MAX_CORES]u16, core_present: [MAX_CORES]bool,
}
Mem :: struct {
 present: bool, total, used, available, app, active, wired, compressed, cached: u64,
 swap_present: bool, swap_used, swap_total: u64,
}
Point :: struct {
 at_ns: i64, cpu_present: bool, busy, user, system, nice, idle: u16,
 mem_present: bool, mem_used, mem_total: u64,
}
History :: struct { points: [HISTORY]Point, head, count: u8 }
Delta_State :: struct { has_prev: bool, prev_ns: i64, ncores: u32, prev: [MAX_CORES]Core_Ticks }
Frame :: struct { seq: u64, now_ns: i64, cpu: Cpu, mem: Mem, history: History }
