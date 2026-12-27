#+test
#+build darwin
package resident_app

import "core:testing"

@(test)
system_id_contract :: proc(t: ^testing.T) {
 testing.expect(t, USAGE_BUDGET_PERCENT < SYSTEM_CPU_MENU && SYSTEM_MEM_VALUE + 1 == USAGE_BACK && GENERAL_COST == USAGE_BACK + 1)
 ids := [6]u8{SYSTEM_CPU_MENU, SYSTEM_CPU_ICON, SYSTEM_CPU_VALUE, SYSTEM_MEM_MENU, SYSTEM_MEM_ICON, SYSTEM_MEM_VALUE}
 for id, i in ids {testing.expect_value(t, id, u8(SYSTEM_CPU_MENU)+u8(i))}
 p: Settings_Panel
 for id in u8(SYSTEM_CPU_MENU)..=u8(SYSTEM_MEM_VALUE) {
  n := int(id - SYSTEM_CPU_MENU)
  row, col, ok := system_cell(id)
  testing.expect(t, ok && row == n / 3 && col == n % 3)
  testing.expect_value(t, system_bit(id), u8(1) << u32(n))
  _, _, usage_ok := usage_cell(id)
  testing.expect(t, !usage_ok && usage_enabled(&p,id))
  r := usage_bounds(id,960,720)
  vendor := usage_bounds(u8(2+col),960,720)
  pitch := min(f64(36),f64(int((720-16-86)/15)))
  testing.expect(t, r.top == f32(86+(3+len(USAGE_ROWS)+row)*int(pitch)) && r.left == vendor.left && r.width == vendor.width && r.height == f32(pitch)-1)
 }
 _, _, ok := system_cell(USAGE_BACK)
 testing.expect(t, !ok && system_bit(USAGE_BACK) == 0)
}

@(test)
legacy_usage_bounds_contract :: proc(t: ^testing.T) {
 // Top-placed Show all / Hide all (Row 0, Col 0), followed by 11 providers, Budget, CPU, Memory.
 for size in ([2][2]f64{{960, 720}, {300, 320}}) {
  w, h := size[0], size[1]
  all_r := usage_bounds(USAGE_ALL, w, h)
  none_r := usage_bounds(USAGE_NONE, w, h)
  first_r := usage_bounds(2, w, h)
  testing.expect(t, all_r.top == 86 && none_r.top == 86 && all_r.left + all_r.width < none_r.left)
  testing.expect(t, first_r.top > all_r.top + all_r.height)
  for id in u8(1)..=u8(USAGE_BUDGET_PERCENT) {
   r := usage_bounds(id, w, h)
   testing.expect(t, r.width > 0 && r.height >= 14)
  }
 }
}
