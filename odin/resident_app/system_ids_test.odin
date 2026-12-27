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
  pitch := min(f64(42),f64(int((720-105)/13)))
  testing.expect(t, r.top == f32(631+row*42) && r.left == vendor.left && r.width == vendor.width && r.height == f32(pitch)-1)
 }
 _, _, ok := system_cell(USAGE_BACK)
 testing.expect(t, !ok && system_bit(USAGE_BACK) == 0)
}

@(test)
legacy_usage_bounds_contract :: proc(t: ^testing.T) {
 // Captured before the ID change; columns are wide and minimum viewport rectangles.
 expected := [?][8]f32{
  {484, 44, 332, 25, 154, 44, 130, 25},
  {268, 85, 181.66667, 41, 140, 85, 47, 15},
  {450.66666, 85, 181.66667, 41, 188, 85, 47, 15},
  {633.3334, 85, 181.66667, 41, 236, 85, 47, 15},
  {268, 127, 181.66667, 41, 140, 101, 47, 15},
  {450.66666, 127, 181.66667, 41, 188, 101, 47, 15},
  {633.3334, 127, 181.66667, 41, 236, 101, 47, 15},
  {268, 169, 181.66667, 41, 140, 117, 47, 15},
  {450.66666, 169, 181.66667, 41, 188, 117, 47, 15},
  {633.3334, 169, 181.66667, 41, 236, 117, 47, 15},
  {268, 211, 181.66667, 41, 140, 133, 47, 15},
  {450.66666, 211, 181.66667, 41, 188, 133, 47, 15},
  {633.3334, 211, 181.66667, 41, 236, 133, 47, 15},
  {268, 253, 181.66667, 41, 140, 149, 47, 15},
  {450.66666, 253, 181.66667, 41, 188, 149, 47, 15},
  {633.3334, 253, 181.66667, 41, 236, 149, 47, 15},
  {268, 295, 181.66667, 41, 140, 165, 47, 15},
  {450.66666, 295, 181.66667, 41, 188, 165, 47, 15},
  {633.3334, 295, 181.66667, 41, 236, 165, 47, 15},
  {268, 337, 181.66667, 41, 140, 181, 47, 15},
  {450.66666, 337, 181.66667, 41, 188, 181, 47, 15},
  {633.3334, 337, 181.66667, 41, 236, 181, 47, 15},
  {268, 379, 181.66667, 41, 140, 197, 47, 15},
  {450.66666, 379, 181.66667, 41, 188, 197, 47, 15},
  {633.3334, 379, 181.66667, 41, 236, 197, 47, 15},
  {268, 421, 181.66667, 41, 140, 213, 47, 15},
  {450.66666, 421, 181.66667, 41, 188, 213, 47, 15},
  {633.3334, 421, 181.66667, 41, 236, 213, 47, 15},
  {268, 463, 181.66667, 41, 140, 229, 47, 15},
  {450.66666, 463, 181.66667, 41, 188, 229, 47, 15},
  {633.3334, 463, 181.66667, 41, 236, 229, 47, 15},
  {268, 505, 181.66667, 41, 140, 245, 47, 15},
  {450.66666, 505, 181.66667, 41, 188, 245, 47, 15},
  {633.3334, 505, 181.66667, 41, 236, 245, 47, 15},
  {268, 589, 181.66667, 41, 140, 277, 47, 15},
  {450.66666, 589, 181.66667, 41, 188, 277, 47, 15},
  {450.66666, 547, 181.66667, 41, 188, 261, 47, 15},
  {633.3334, 547, 181.66667, 41, 236, 261, 47, 15},
 }
 for row, i in expected {
  id := u8(i+1)
  a := usage_bounds(id,960,720); b := usage_bounds(id,300,320)
  testing.expect(t, a.left == row[0] && a.top == row[1] && a.width == row[2] && a.height == row[3])
  testing.expect(t, b.left == row[4] && b.top == row[5] && b.width == row[6] && b.height == row[7])
 }
}
