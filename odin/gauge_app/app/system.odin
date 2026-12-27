#+build darwin
package main

import p "core:sys/posix"
import sm "../../sys_metrics"
import smd "../../sys_metrics/darwin"
import ra "../../resident_app"

SYSTEM_FILE :: "system-monitor-v1"
SYSTEM_DEFAULT_MASK :: u8(0b001001)
System_State :: struct {
 sampler: smd.Sampler, sampler_ok: bool,
 delta: sm.Delta_State, history: sm.History, frame: sm.Frame,
 mask: u8, next_due_ns: i64, demand_prev: bool, seq: u64,
}
Sample_Proc :: #type proc(user: rawptr, raw: ^sm.Raw) -> bool

system_turn :: proc(st: ^System_State, demand: bool, now_ns: i64, sample: Sample_Proc, user: rawptr) -> (sampled: bool) {
 if demand && !st.demand_prev { sm.cpu_reset(&st.delta) }
 if demand && now_ns >= st.next_due_ns {
  raw: sm.Raw
  _ = sample(user, &raw)
  raw.now_ns = now_ns
  cpu := sm.cpu_step(&st.delta, &raw)
  mem := sm.mem_build(&raw)
  sm.history_record(&st.history, sm.point_of(now_ns, &cpu, &mem))
  st.seq += 1
  st.frame = sm.frame_build(st.seq, now_ns, &cpu, &mem, &st.history)
  st.next_due_ns = now_ns + sm.INTERVAL_NS
  sampled = true
 }
 st.demand_prev = demand
 return sampled
}

system_host_turn :: proc(st: ^System_State, demand, clock_ok: bool, now_ns: i64, sample: Sample_Proc, user: rawptr) -> (sampled: bool, bound_demand: bool) {
 eff := demand && st.sampler_ok
 if clock_ok {
  sampled = system_turn(st, eff, now_ns, sample, user)
 } else {
  if eff && !st.demand_prev { sm.cpu_reset(&st.delta) }
  st.demand_prev = eff
 }
 bound_demand = eff && clock_ok
 return
}

system_demand :: proc(mask: u8, v: ra.View) -> bool {
 return mask & 0x3f != 0 || v.system_panel_wanted
}

system_idle_bound :: proc(st: ^System_State, demand: bool, now_ns: i64, ms: u32) -> u32 {
 if !demand { return ms }
 remaining := clamp((i128(st.next_due_ns) - i128(now_ns)) / 1_000_000, 16, 1000)
 return min(ms, u32(remaining))
}

real_sample :: proc(user: rawptr, raw: ^sm.Raw) -> bool {
 st := cast(^System_State)user
 _ = smd.sample(&st.sampler, raw)
 return true
}

read_system_mask :: proc(dir: p.FD) -> u8 {
 fd := p.openat(dir, SYSTEM_FILE, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
 if fd < 0 { return SYSTEM_DEFAULT_MASK }
 defer p.close(fd)
 st: p.stat_t
 if p.fstat(fd, &st) != .OK || !p.S_ISREG(st.st_mode) || st.st_size != 1 || st.st_uid != p.geteuid() || st.st_nlink != 1 || st.st_mode & GROUP_OTHER_BITS != {} { return SYSTEM_DEFAULT_MASK }
 buf: [1]u8
 if !read_full(fd, buf[:]) || buf[0] & 0xc0 != 0 { return SYSTEM_DEFAULT_MASK }
 return buf[0]
}

save_system_mask :: proc(dir: p.FD, mask: u8) -> bool {
 buf := [1]u8{mask & 0x3f}
 return write_setting(dir, SYSTEM_FILE, buf[:])
}

apply_system :: proc(c: ^Ctx, id: u8) {
 c.system.mask ~= ra.system_bit(id)
 if c.has_lock { _ = save_system_mask(c.state_fd, c.system.mask) }
}
