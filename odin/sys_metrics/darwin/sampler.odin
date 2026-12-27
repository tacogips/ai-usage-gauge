#+build darwin
package sys_metrics_darwin

import sm ".."
import "core:sys/posix"
import "core:testing"
when !ODIN_TEST { @(private = "file") Test_Type :: testing.T }

foreign import sys_lib "system:System.framework"

Sampler :: struct { host: u32, page_size: u64, ok: bool }
Sample_Error :: enum u8 { None, Not_Initialized, Clock, Cpu, Vm, Memsize, Swap }

@(private = "file")
Vm_Statistics64_Rev1 :: struct {
 free_count, active_count, inactive_count, wire_count: u32,
 zero_fill_count: u64,
 padding0: [64]u8,
 purgeable_count: u32,
 padding1: [36]u8,
 compressor_page_count: u32,
 padding2: u32,
 external_page_count, internal_page_count: u32,
 total_uncompressed_pages_in_compressor: u64,
}
#assert(size_of(Vm_Statistics64_Rev1) == 152)
#assert(offset_of(Vm_Statistics64_Rev1, free_count) == 0)
#assert(offset_of(Vm_Statistics64_Rev1, active_count) == 4)
#assert(offset_of(Vm_Statistics64_Rev1, wire_count) == 12)
#assert(offset_of(Vm_Statistics64_Rev1, zero_fill_count) == 16)
#assert(offset_of(Vm_Statistics64_Rev1, purgeable_count) == 88)
#assert(offset_of(Vm_Statistics64_Rev1, compressor_page_count) == 128)
#assert(offset_of(Vm_Statistics64_Rev1, external_page_count) == 136)
#assert(offset_of(Vm_Statistics64_Rev1, internal_page_count) == 140)
#assert(offset_of(Vm_Statistics64_Rev1, total_uncompressed_pages_in_compressor) == 144)

@(private = "file")
Xsw_Usage :: struct { total, avail, used: u64, pagesize: u32, encrypted: b8, padding: [3]u8 }
#assert(size_of(Xsw_Usage) == 32)

@(default_calling_convention = "c", private = "file")
foreign sys_lib {
 mach_task_self_: u32
 mach_host_self :: proc() -> u32 ---
 mach_port_deallocate :: proc(task, name: u32) -> i32 ---
 host_page_size :: proc(host: u32, size: ^uint) -> i32 ---
 host_processor_info :: proc(host: u32, flavor: i32, count: ^u32, info: ^^i32, info_count: ^u32) -> i32 ---
 host_statistics64 :: proc(host: u32, flavor: i32, info: rawptr, count: ^u32) -> i32 ---
 vm_deallocate :: proc(task: u32, address, size: uint) -> i32 ---
 sysctlbyname :: proc(name: cstring, old: rawptr, oldlen: ^uint, new: rawptr, newlen: uint) -> i32 ---
}

sampler_init :: proc(s: ^Sampler) -> Sample_Error {
 s^ = {}
 s.host = mach_host_self()
 if s.host == 0 do return .Not_Initialized
 page: uint
 if host_page_size(s.host, &page) != 0 || page == 0 do return .Not_Initialized
 s.page_size = u64(page)
 s.ok = true
 return .None
}

sampler_destroy :: proc(s: ^Sampler) {
 if s.host != 0 do _ = mach_port_deallocate(mach_task_self_, s.host)
 s^ = {}
}

monotonic_ns :: proc() -> (ns: i64, ok: bool) {
 t: posix.timespec
 if posix.clock_gettime(.MONOTONIC, &t) != .OK do return 0, false
 return i64(t.tv_sec)*1_000_000_000 + i64(t.tv_nsec), true
}

@(private)
vm_decode :: proc(buf: ^Vm_Statistics64_Rev1, n: u32, kr: i32, out: ^sm.Raw) {
 out.vm_ok = false
 if kr != 0 || n < 36 || n > 38 do return
 out.vm = {u64(buf.active_count), u64(buf.wire_count), u64(buf.purgeable_count), u64(buf.compressor_page_count), u64(buf.external_page_count), u64(buf.internal_page_count)}
 out.vm_ok = true
}

@(private = "file")
cpu_read :: proc(host: u32, out: ^sm.Raw) -> bool {
 count, info_count: u32
 info: ^i32
 if host_processor_info(host, 2, &count, &info, &info_count) != 0 do return false
 defer _ = vm_deallocate(mach_task_self_, uint(uintptr(info)), uint(info_count)*size_of(i32))
 if count == 0 || count > sm.MAX_CORES || info_count != count*4 || info == nil do return false
 ticks := ([^]u32)(info)
 for i in 0..<int(count) {
  out.cores[i] = {ticks[i*4], ticks[i*4+1], ticks[i*4+2], ticks[i*4+3]}
 }
 out.ncores = count
 return true
}

sample :: proc(s: ^Sampler, out: ^sm.Raw) -> Sample_Error {
 out^ = {}
 if !s.ok do return .Not_Initialized
 now, ok := monotonic_ns()
 if !ok do return .Clock
 out.now_ns = now
 out.page_size = s.page_size
 result := Sample_Error.None
 out.cpu_ok = cpu_read(s.host, out)
 if !out.cpu_ok do result = .Cpu
 vm: Vm_Statistics64_Rev1
 n: u32 = 38
 kr := host_statistics64(s.host, 4, &vm, &n)
 vm_decode(&vm, n, kr, out)
 if !out.vm_ok && result == .None do result = .Vm
 len_mem := uint(size_of(u64))
 out.mem_ok = sysctlbyname("hw.memsize", &out.mem_total, &len_mem, nil, 0) == 0 && len_mem == size_of(u64)
 if !out.mem_ok && result == .None do result = .Memsize
 swap: Xsw_Usage
 len_swap := uint(size_of(Xsw_Usage))
 out.swap_ok = sysctlbyname("vm.swapusage", &swap, &len_swap, nil, 0) == 0 && len_swap == size_of(Xsw_Usage)
 if out.swap_ok { out.swap_total = swap.total; out.swap_used = swap.used } else if result == .None { result = .Swap }
 return result
}

when ODIN_TEST {
@(test)
vm_layout_and_independence :: proc(t: ^testing.T) {
 buf := Vm_Statistics64_Rev1{active_count=1, wire_count=2, purgeable_count=3, compressor_page_count=4, external_page_count=5, internal_page_count=6}
 r := sm.Raw{cpu_ok=true, swap_ok=true}
 vm_decode(&buf, 38, 0, &r)
 testing.expect(t, r.vm_ok && r.vm == sm.Vm_Pages{1,2,3,4,5,6})
 vm_decode(&buf, 36, 0, &r)
 testing.expect(t, r.vm_ok)
 vm_decode(&buf, 35, 0, &r)
 testing.expect(t, !r.vm_ok && r.cpu_ok && r.swap_ok)
 vm_decode(&buf, 38, 5, &r)
 testing.expect(t, !r.vm_ok)
 vm_decode(&buf, 39, 0, &r)
 testing.expect(t, !r.vm_ok)
}

}
