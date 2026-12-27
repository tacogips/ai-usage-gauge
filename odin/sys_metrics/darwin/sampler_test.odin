#+build darwin
#+test
package sys_metrics_darwin

import "core:testing"
import "core:time"
import sm ".."

foreign import test_sys_lib "system:System.framework"

@(private = "file")
Task_Info :: struct { virtual_size, resident_size, resident_size_max: u64, user_sec, user_usec, sys_sec, sys_usec, policy, suspend_count: i32 }
@(default_calling_convention = "c", private = "file")
foreign test_sys_lib { mach_task_self :: proc() -> u32 ---; task_info :: proc(task: u32, flavor: u32, info: rawptr, count: ^u32) -> i32 --- }

@(private = "file")
resident :: proc() -> (u64, bool) {
 info: Task_Info
 n := u32(size_of(Task_Info)/4)
 if task_info(mach_task_self(), 20, &info, &n) != 0 || n < 12 do return 0, false
 return info.resident_size, true
}

@(test)
live_and_lifetime :: proc(t: ^testing.T) {
 s: Sampler
 r: sm.Raw
 testing.expect(t, sample(&s, &r) == .Not_Initialized && !r.cpu_ok && !r.vm_ok && !r.mem_ok && !r.swap_ok)
 sampler_destroy(&s)
 testing.expect(t, sampler_init(&s) == .None)
 defer sampler_destroy(&s)
 _ = sample(&s, &r)
 testing.expect(t, r.cpu_ok && r.ncores >= 1 && r.vm_ok && r.mem_ok && r.mem_total > 0)
 m := sm.mem_build(&r)
 testing.expect(t, m.present && m.used <= m.total)
 first := r.now_ns
 time.sleep(time.Second)
 _ = sample(&s, &r)
 testing.expect(t, r.cpu_ok && r.ncores >= 1 && r.vm_ok && r.mem_ok && r.mem_total > 0 && r.now_ns > first)
 // Warm the kernel paths before measuring repeated calls.
 for _ in 0..<10 { _ = sample(&s, &r) }
 before, ok := resident()
 testing.expect(t, ok)
 for _ in 0..<1000 { _ = sample(&s, &r) }
 after, ok2 := resident()
 testing.expect(t, ok2 && (after <= before || after-before <= 1024*1024))
 sampler_destroy(&s)
 sampler_destroy(&s)
 testing.expect(t, s.host == 0)
}
