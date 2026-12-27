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

@(test)
system_masks_match_literal_vectors :: proc(t: ^testing.T) {
 m := new(Model)
 defer free(m)
 init(m, 224)
 cpu := [36]string{
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "............##...##...##............",
  "............##...##...##............",
  "............##...##...##............",
  "............##...##...##............",
  "............##...##...##............",
  ".........##################.........",
  ".........##################.........",
  ".........##################.........",
  "....############################....",
  "....############################....",
  ".........##################.........",
  ".........##################.........",
  ".........##################.........",
  "....############################....",
  "....############################....",
  ".........##################.........",
  ".........##################.........",
  ".........##################.........",
  "....############################....",
  "....############################....",
  ".........##################.........",
  ".........##################.........",
  ".........##################.........",
  "............##...##...##............",
  "............##...##...##............",
  "............##...##...##............",
  "............##...##...##............",
  "............##...##...##............",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
 }
 memory := [36]string{
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  "...##############################...",
  ".....##..##..##..##..##..##..##.....",
  ".....##..##..##..##..##..##..##.....",
  ".....##..##..##..##..##..##..##.....",
  ".....##..##..##..##..##..##..##.....",
  ".....##..##..##..##..##..##..##.....",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
  "....................................",
 }
 for y in 0..<36 {
  for x in 0..<36 {
   want_cpu := u8(255) if cpu[y][x] == '#' else u8(0)
   want_mem := u8(255) if memory[y][x] == '#' else u8(0)
   testing.expect_value(t, sys_art[0].solid[y*36+x], want_cpu)
   testing.expect_value(t, sys_art[1].solid[y*36+x], want_mem)
  }
 }
}

@(test)
system_strip_bits_and_absent_values :: proc(t: ^testing.T) {
 inp := Input{}
 inp.system = System_Input{cpu_present=true, cpu_pct=23, mem_present=true, mem_used=35, mem_total=100}
 masks := [?]u8{1, 2, 3, 4, 8, 15}
 widths := [?]int{36, 78, 78, 36, 78, 170}
 for mask, i in masks {
  inp.system.strip = mask
  key: StripKey
  system_key(&inp, &key)
  testing.expect_value(t, strip_width(&key), widths[i])
  testing.expect_value(t, key.system[0].show_icon, mask & 3 != 0)
  testing.expect_value(t, key.system[1].show_icon, mask & 12 != 0)
  testing.expect_value(t, key.system[0].has_label, mask & 2 != 0)
  testing.expect_value(t, key.system[1].has_label, mask & 8 != 0)
 }
 inp.system.cpu_present = false
 inp.system.mem_present = false
 inp.system.strip = 10
 key: StripKey
 system_key(&inp, &key)
 testing.expect_value(t, strip_width(&key), 86)
 testing.expect(t, !key.system[0].has_data && !key.system[0].has_label)
 testing.expect(t, !key.system[1].has_data && !key.system[1].has_label)
}

@(test)
system_labels_and_projected_changes :: proc(t: ^testing.T) {
 m := new(Model)
 defer free(m)
 scratch, alloc_err := mem.make_aligned([]u8, SCRATCH_BYTES, SCRATCH_ALIGN)
 if alloc_err != nil {panic("scratch allocation failed")}
 defer delete(scratch)
 init(m, 225)
 gib :: u64(1) << 30
 inp := Input{cycle = uw.Cycle{kind = .Daily}, pie_mask = BUDGET_BIT, default_refresh = 60}
 inp.system = System_Input{rows=3, cpu_present=true, cpu_pct=23, cpu_user_pct=15, cpu_system_pct=8, cpu_idle_pct=77, mem_present=true, mem_used=112*gib/10, mem_total=32*gib, swap_present=true, swap_used=gib/2, swap_total=2*gib}
 err, _ := update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 v, _ := view(m)
 found := 0
 for e in v.entries {
  if e.id == "system_cpu" {testing.expect_value(t, e.label, "CPU 23%  ·  user 15%  sys 8%  idle 77%"); found += 1}
  if e.id == "system_mem" {testing.expect_value(t, e.label, "Memory 11.2 / 32.0 GB (35%)  ·  swap 0.5 / 2.0 GB"); found += 1}
 }
 testing.expect_value(t, found, 2)
 gen := v.generation
 ch: Changes
 err, ch = update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 testing.expect_value(t, ch, Changes{})
 v, _ = view(m)
 testing.expect_value(t, v.generation, gen)
 inp.system.mem_used = 113*gib/10
 err, ch = update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 testing.expect_value(t, ch, Changes{.VendorRows})
 inp.system.swap_present = false
 err, ch = update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 testing.expect_value(t, ch, Changes{.VendorRows})
 v, _ = view(m)
 for e in v.entries {if e.id == "system_mem" {testing.expect_value(t, e.label, "Memory 11.3 / 32.0 GB (35%)  ·  swap n/a")}}
 inp.system.strip = 3
 err, ch = update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 testing.expect_value(t, ch, Changes{.StripKey})
 inp.system.cpu_pct = 24
 err, ch = update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 testing.expect(t, .StripKey in ch && .VendorRows in ch)
 inp.system.rows = 0
 err, ch = update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 testing.expect(t, .Structure in ch)
 inp.system.cpu_pct = 101
 err, _ = update(m, &inp, scratch)
 testing.expect_value(t, err, Error.InvalidInput)
}

@(test)
system_rows_fit_at_full_capacity :: proc(t: ^testing.T) {
 m := new(Model)
 defer free(m)
 scratch, alloc_err := mem.make_aligned([]u8, SCRATCH_BYTES, SCRATCH_ALIGN)
 if alloc_err != nil {panic("scratch allocation failed")}
 defer delete(scratch)
 init(m, 226)
 inp := Input{
  sample=Sample{present=true, spend=uw.Decimal{mag=25, scale=1}},
  budget=OptDecimal{present=true, value=uw.Decimal{mag=10}},
  cycle=uw.Cycle{kind=.Daily}, pie_mask=BUDGET_BIT, ratio_mask=BUDGET_BIT,
  menu_mask=CHART_ELIGIBLE_MASK &~ BUDGET_BIT, show_cost=true,
  default_refresh=60, now=uw.Instant{secs=1_700_000_000}, approval_required=true,
 }
 err, _ := update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 v, _ := view(m)
 testing.expect_value(t, len(v.entries), 64)
 inp.system.rows = 3
 err, _ = update(m, &inp, scratch)
 testing.expect_value(t, err, Error.None)
 v, _ = view(m)
 testing.expect_value(t, len(v.entries), 67)
}

@(test)
system_strip_never_empty_for_all_masks :: proc(t: ^testing.T) {
 bank := new(Bank)
 defer free(bank)
 inp := Input{cycle=uw.Cycle{kind=.Daily}, default_refresh=60}
 for selection in 0 ..< (1 << CHART_COUNT) {
  inp.pie_mask = 0
  for i in 0 ..< CHART_COUNT {
   if selection & (1 << u32(i)) != 0 {inp.pie_mask |= CHARTS[i].bit}
  }
  testing.expect(t, bank_store(bank, &inp))
  for mask in 0 ..< 16 {
   bank.inp.system.strip = u8(mask)
   key := build_key(&bank.inp)
   testing.expectf(t, strip_width(&key) >= 1, "pie %x strip %x", inp.pie_mask, mask)
  }
 }
}
