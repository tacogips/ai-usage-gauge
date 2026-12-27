#+test
#+build darwin
package main

import "core:testing"
import "core:os"
import p "core:sys/posix"
import sm "../../sys_metrics"
import ra "../../resident_app"

System_Fake :: struct { count: u32 }
system_fake_sample :: proc(user: rawptr, raw: ^sm.Raw) -> bool {
 f := cast(^System_Fake)user
 f.count += 1
 raw^ = {ncores = 1, cpu_ok = true, vm_ok = true, mem_ok = true, swap_ok = true, page_size = 1, mem_total = 100, swap_total = 10}
 raw.cores[0] = {f.count * 10, f.count * 2, f.count * 20, f.count}
 raw.vm = {1, 1, 0, 1, 1, 1}
 return true
}

@(test)
system_host_turn_clock_fail_rebaselines :: proc(t: ^testing.T) {
 st := System_State{sampler_ok = true}
 f: System_Fake
 for i in 0..<60 {
  sampled, bound := system_host_turn(&st, true, true, i64(i)*sm.INTERVAL_NS, system_fake_sample, &f)
  testing.expect(t, sampled && bound)
 }
 testing.expect_value(t, st.history.count, u8(60))
 seq := st.seq
 sampled, bound := system_host_turn(&st, false, false, 59_100_000_000, system_fake_sample, &f)
 testing.expect(t, !sampled && !bound && !st.demand_prev)
 testing.expect_value(t, system_idle_bound(&st, bound, 59_100_000_000, 1000), u32(1000))
 testing.expect(t, st.seq == seq && st.frame.seq == seq && st.history.count == 60 && st.next_due_ns == 60_000_000_000)
 sampled, bound = system_host_turn(&st, true, true, 59_200_000_000, system_fake_sample, &f)
 testing.expect(t, !sampled && bound && !st.delta.has_prev && st.next_due_ns == 60_000_000_000)
 sampled, _ = system_host_turn(&st, true, true, 59_900_000_000, system_fake_sample, &f)
 testing.expect(t, !sampled)
 sampled, _ = system_host_turn(&st, true, true, 60_000_000_000, system_fake_sample, &f)
 testing.expect(t, sampled && !st.frame.cpu.present && st.frame.mem.present && st.history.count == 60)
 testing.expect_value(t, sm.history_at(&st.history, 0).at_ns, i64(1_000_000_000))
 sampled, _ = system_host_turn(&st, true, true, 61_000_000_000, system_fake_sample, &f)
 testing.expect(t, sampled && st.frame.cpu.present)
 st.sampler_ok = false
 sampled, bound = system_host_turn(&st, true, false, 62_000_000_000, system_fake_sample, &f)
 testing.expect(t, !sampled && !bound && system_idle_bound(&st, bound, 62_000_000_000, 1000) == 1000)
}

@(test)
system_app_next_sampler_failure_no_busy_wake :: proc(t: ^testing.T) {
 c := make_ctx(t)
 defer free_ctx(c)
 c.system.mask = SYSTEM_DEFAULT_MASK
 c.system.sampler_ok = false
 c.start_sent = true
 v := ra.View{phase = .Live, attempt = 7}
 testing.expect_value(t, idle_timeout_ms(c, v), u32(1000))
 out := app_next(v, c)
 testing.expect(t, out.idle_timeout_ms == 1000 && out.system == nil && out.system_mask == SYSTEM_DEFAULT_MASK)
 testing.expect(t, c.system.next_due_ns == 0 && c.system.seq == 0)
}

@(test)
system_turn_cadence_and_demand :: proc(t: ^testing.T) {
 st: System_State
 f: System_Fake
 for i in 0..<31 {
  sampled := system_turn(&st, true, i64(i)*100_000_000, system_fake_sample, &f)
  testing.expect(t, sampled == (i % 10 == 0))
 }
 testing.expect(t, f.count == 4 && st.frame.cpu.present && st.demand_prev)
 due := st.next_due_ns
 testing.expect(t, !system_turn(&st, false, 3_100_000_000, system_fake_sample, &f) && st.next_due_ns == due)
 testing.expect(t, !system_turn(&st, true, 3_200_000_000, system_fake_sample, &f) && !st.delta.has_prev && st.next_due_ns == due)
 testing.expect(t, system_turn(&st, true, 4_000_000_000, system_fake_sample, &f) && !st.frame.cpu.present && st.frame.mem.present)
 testing.expect(t, system_turn(&st, true, 125_000_000_000, system_fake_sample, &f) && st.history.count == 1)
 st.next_due_ns = 125_300_000_000
 testing.expect_value(t, system_idle_bound(&st, true, 125_000_000_000, 1000), u32(300))
 testing.expect_value(t, system_idle_bound(&st, true, 125_295_000_000, 1000), u32(16))
 testing.expect_value(t, system_idle_bound(&st, false, 125_295_000_000, 1000), u32(1000))
 testing.expect(t, !system_demand(0, ra.View{}) && system_demand(8, ra.View{}) && system_demand(0, ra.View{system_panel_wanted = true}))
}

@(test)
system_toggle_keeps_live_value_without_lock :: proc(t: ^testing.T) {
 c := make_ctx(t)
 defer free_ctx(c)
 c.system.mask = SYSTEM_DEFAULT_MASK
 toggle_usage(c, ra.SYSTEM_MEM_MENU)
 testing.expect_value(t, c.system.mask, SYSTEM_DEFAULT_MASK ~ ra.system_bit(ra.SYSTEM_MEM_MENU))
 testing.expect(t, !c.publish_pending)
}

System_Error_Fake :: struct { fake: System_Fake, cpu_error, swap_error: bool }
system_error_sample :: proc(user: rawptr, raw: ^sm.Raw) -> bool {
 f := cast(^System_Error_Fake)user
 _ = system_fake_sample(&f.fake, raw)
 if f.cpu_error { raw.cpu_ok = false }
 if f.swap_error { raw.swap_ok = false }
 return false
}

@(test)
system_turn_partial_errors :: proc(t: ^testing.T) {
 st: System_State
 f: System_Error_Fake
 testing.expect(t, system_turn(&st, true, 0, system_error_sample, &f) && !st.frame.cpu.present && st.frame.mem.present)
 f.swap_error = true
 testing.expect(t, system_turn(&st, true, 1_000_000_000, system_error_sample, &f) && st.frame.cpu.present && st.frame.mem.present && !st.frame.mem.swap_present)
 f.swap_error = false
 f.cpu_error = true
 testing.expect(t, system_turn(&st, true, 2_000_000_000, system_error_sample, &f) && !st.frame.cpu.present && st.frame.mem.present && st.frame.mem.swap_present)
 f.cpu_error = false
 testing.expect(t, system_turn(&st, true, 3_000_000_000, system_error_sample, &f) && !st.frame.cpu.present)
 testing.expect(t, system_turn(&st, true, 4_000_000_000, system_error_sample, &f) && st.frame.cpu.present && st.history.count == 5)
}

@(test)
system_mask_disk_validation :: proc(t: ^testing.T) {
 f: Prefs_Fixture
 if !prefs_fixture(t, &f) { return }
 defer os.remove_all(f.dir)
 defer p.close(f.fd)
 testing.expect_value(t, read_system_mask(f.fd), SYSTEM_DEFAULT_MASK)
 testing.expect(t, p.openat(f.fd, SYSTEM_FILE, {.NOFOLLOW, .CLOEXEC}) < 0)
 testing.expect(t, write_setting(f.fd, SYSTEM_FILE, []u8{1, 2}))
 testing.expect_value(t, read_system_mask(f.fd), SYSTEM_DEFAULT_MASK)
 testing.expect(t, write_setting(f.fd, SYSTEM_FILE, []u8{0x40}))
 testing.expect_value(t, read_system_mask(f.fd), SYSTEM_DEFAULT_MASK)
 testing.expect(t, save_system_mask(f.fd, 0x12))
 testing.expect_value(t, read_system_mask(f.fd), u8(0x12))
 fd := p.openat(f.fd, SYSTEM_FILE, {.WRONLY, .NOFOLLOW, .CLOEXEC})
 if testing.expect(t, fd >= 0) {
  testing.expect(t, p.fchmod(fd, p.mode_t{.IRUSR, .IWUSR, .IWGRP}) == .OK)
  p.close(fd)
  testing.expect_value(t, read_system_mask(f.fd), SYSTEM_DEFAULT_MASK)
 }
 c := make_ctx(t)
 defer free_ctx(c)
 c.has_lock = true
 c.state_fd = f.fd
 c.system.mask = SYSTEM_DEFAULT_MASK
 apply_system(c, ra.SYSTEM_MEM_ICON)
 testing.expect_value(t, read_system_mask(f.fd), c.system.mask)
 c.state_fd = p.FD(-1)
 old := c.system.mask
 apply_system(c, ra.SYSTEM_MEM_ICON)
 testing.expect_value(t, c.system.mask, old ~ ra.system_bit(ra.SYSTEM_MEM_ICON))
}

@(test)
system_turn_elapsed_resume_and_edges :: proc(t: ^testing.T) {
 st: System_State
 f: System_Fake
 for i in 0..<3 {
  testing.expect(t, system_turn(&st, true, i64(i)*sm.INTERVAL_NS, system_fake_sample, &f))
  testing.expect(t, st.demand_prev && st.frame.cpu.present == (i > 0))
 }
 testing.expect(t, !system_turn(&st, false, 2_100_000_000, system_fake_sample, &f) && st.delta.has_prev)
 testing.expect(t, system_turn(&st, true, 5_000_000_000, system_fake_sample, &f) && !st.frame.cpu.present && st.frame.mem.present)
 testing.expect(t, system_turn(&st, true, 6_000_000_000, system_fake_sample, &f) && st.frame.cpu.present)
}
