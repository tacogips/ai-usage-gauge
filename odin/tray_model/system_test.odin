#+test
package tray_model

import "core:testing"
import "core:mem"
import uw "../usage_windows"

@(test)
system_validation_contract :: proc(t: ^testing.T) {
 s := System_Input{}
 testing.expect(t, system_input_valid(s))
 s.strip = 0x10
 testing.expect(t, !system_input_valid(s))
 s.strip = 0
 s.rows = 4
 testing.expect(t, !system_input_valid(s))
 s.rows = 0
 s.cpu_pct = 101
 s.mem_used = 2
 s.mem_total = 1
 s.swap_used = 2
 s.swap_total = 1
 testing.expect(t, system_input_valid(s))
 s.cpu_present = true
 testing.expect(t, !system_input_valid(s))
 s.cpu_pct = 100
 testing.expect(t, system_input_valid(s))
 s.mem_present = true
 testing.expect(t, !system_input_valid(s))
 s.mem_used = 1
 testing.expect(t, system_input_valid(s))
 s.swap_present = true
 testing.expect(t, !system_input_valid(s))
 s.swap_used = 1
 testing.expect(t, system_input_valid(s))
 s.mem_total = SYSTEM_MEM_MAX + 1
 testing.expect(t, !system_input_valid(s))
}

@(test)
system_rows_projection :: proc(t: ^testing.T) {
 m := new(Model)
 defer free(m)
 scratch, alloc_err := mem.make_aligned([]u8, SCRATCH_BYTES, SCRATCH_ALIGN)
 if alloc_err != nil {panic("scratch allocation failed")}
 defer delete(scratch)
 init(m, 222)
 inp := Input{cycle = uw.Cycle{kind = .Daily}, pie_mask = BUDGET_BIT, default_refresh = 60}
 inp.system.rows = 3
 err, _ := update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 v, _ := view(m)
 found := false
 for e, i in v.entries {
  if e.id == "sep_system" && i + 3 < len(v.entries) {
   testing.expect_value(t, v.entries[i+1].id, "system_cpu")
   testing.expect_value(t, v.entries[i+1].label, "CPU —")
   testing.expect_value(t, v.entries[i+2].id, "system_mem")
   testing.expect_value(t, v.entries[i+2].label, "Memory —")
   testing.expect_value(t, v.entries[i+3].id, "sep_options")
   found = true
  }
 }
 testing.expect(t, found)
}

@(test)
system_worst_case_labels :: proc(t: ^testing.T) {
 m := new(Model)
 defer free(m)
 scratch, alloc_err := mem.make_aligned([]u8, SCRATCH_BYTES, SCRATCH_ALIGN)
 if alloc_err != nil {panic("scratch allocation failed")}
 defer delete(scratch)
 init(m, 223)
 inp := Input{cycle = uw.Cycle{kind = .Daily}, pie_mask = BUDGET_BIT, default_refresh = 60}
 inp.system = System_Input{rows=3, cpu_present=true, cpu_pct=100, cpu_user_pct=100, cpu_system_pct=100, cpu_idle_pct=100, mem_present=true, mem_used=SYSTEM_MEM_MAX, mem_total=SYSTEM_MEM_MAX, swap_present=true, swap_used=SYSTEM_MEM_MAX, swap_total=SYSTEM_MEM_MAX}
 err, _ := update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 v, _ := view(m)
 found := 0
 for e in v.entries {
  if e.id == "system_cpu" {testing.expect_value(t, len(e.label), 44); found += 1}
  if e.id == "system_mem" {testing.expect_value(t, len(e.label), 73); found += 1}
 }
 testing.expect_value(t, found, 2)
 testing.expect_value(t, SYSTEM_LABEL_MAX, 128)
}
