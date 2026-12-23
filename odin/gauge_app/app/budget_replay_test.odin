#+test
#+build darwin
package main

import "core:os"
import "core:fmt"
import "core:strings"
import "core:testing"
import ra "../../resident_app"
import q "../../../vendor/gekko/vendor/raven/quint-odin"
import tm "../../tray_model"

Budget_Replay_Row :: struct {
 op, outcome: string,
 input: int,
 pie, ratio, menu: u32,
 cost_only, transition_safe: bool,
}

budget_decode_set :: proc(v: q.Value, menu: bool) -> (mask: u32, err: q.Decode_Error) {
 values := q.expect_set(v) or_return
 for value in values {
  bit := q.expect_int(value, int) or_return
  switch bit {
  case 0:
   if menu { return 0, q.Decode_Fault{.Type_Mismatch, "budget in menu", 0} }
   mask |= tm.BUDGET_BIT
  case 1: mask |= u32(1 << 1)
  case 12: mask |= u32(1 << 12)
  case 99:
   if !menu { return 0, q.Decode_Fault{.Type_Mismatch, "vendor group outside menu", 0} }
   mask |= tm.CHART_ELIGIBLE_MASK &~ (tm.BUDGET_BIT | u32(1 << 1) | u32(1 << 12))
  case: return 0, q.Decode_Fault{.Type_Mismatch, "unknown chart", 0}
  }
 }
 return
}

decode_budget_row :: proc(row: q.Record) -> (r: Budget_Replay_Row, err: q.Decode_Error) {
 r.op = q.expect_string(q.require_field(row, "op") or_return) or_return
 r.input = q.expect_int(q.require_field(row, "input") or_return, int) or_return
 r.outcome = q.expect_string(q.require_field(row, "outcome") or_return) or_return
 r.pie = budget_decode_set(q.require_field(row, "pie") or_return, false) or_return
 r.ratio = budget_decode_set(q.require_field(row, "ratio") or_return, false) or_return
 r.menu = budget_decode_set(q.require_field(row, "menu") or_return, true) or_return
 r.cost_only = q.expect_bool(q.require_field(row, "costOnly") or_return) or_return
 r.transition_safe = q.expect_bool(q.require_field(row, "transitionSafe") or_return) or_return
 switch r.op {
 case "init":
  if r.input != 0 || r.outcome != "init" { return {}, q.Decode_Fault{.Type_Mismatch, "invalid init", 0} }
 case "press":
  switch r.input {
  case 2, 3, 4, 8, 9, 10, 35, 36, 37, 38:
  case: return {}, q.Decode_Fault{.Type_Mismatch, "invalid input", 0}
  }
  if r.outcome != "applied" && r.outcome != "blocked" { return {}, q.Decode_Fault{.Type_Mismatch, "invalid outcome", 0} }
 case: return {}, q.Decode_Fault{.Type_Mismatch, "invalid operation", 0}
 }
 return
}

// Compare only values observed from the live host after dispatch.
budget_matches :: proc(c: ^Ctx, row: Budget_Replay_Row, outcome: string) -> bool {
 s := c.state.settings
 return s.pie_mask == row.pie && s.ratio_mask == row.ratio &&
        s.menu_mask == row.menu && s.cost_only == row.cost_only &&
        row.transition_safe && row.outcome == outcome
}

@(test)
budget_itf_dispatch :: proc(t: ^testing.T) {
 dir := os.get_env_alloc("BUDGET_ITF_DIR", context.temp_allocator)
 if dir == "" { return }
 files, err := os.read_all_directory_by_path(dir, context.temp_allocator)
 if !testing.expect(t, err == nil) { return }
 count := 0
 for file in files {
  if !strings.has_prefix(file.name, "budget_") || !strings.has_suffix(file.name, ".itf.json") { continue }
  count += 1
  path := fmt.tprintf("%s/%s", dir, file.name)
  trace: q.Trace
  derr, oerr := q.read_trace(&trace, path, context.allocator)
  if !testing.expectf(t, derr == nil && oerr == nil, "cannot read %s", path) { continue }
  c := make_ctx(t)
  apply_intent(c, {kind=.OpenSettings})
  apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_TAB})
  c.state.settings.pie_mask = tm.BUDGET_BIT
  c.state.settings.ratio_mask = tm.BUDGET_BIT
  c.state.settings.menu_mask = VENDORS
  c.state.settings.cost_only = false
  testing.expectf(t, len(trace.states) > 0, "empty trace %s", path)
  for value, i in trace.states {
   record, ok := value.(q.Record)
   if !testing.expectf(t, ok, "%s step %d: expected record", path, i) { break }
   row, e := decode_budget_row(record)
   if !testing.expectf(t, e == nil, "%s step %d: decode error", path, i) { break }
   outcome := "init"
   if i > 0 {
    if !testing.expect(t, row.op == "press") { break }
    before := c.state.settings
    apply_panel_key(c, {kind=.Pointer, usage_id=u8(row.input)})
    after := c.state.settings
    outcome = "applied"
    if (row.input == 3 || row.input == 9 || row.input == 37) && before.pie_mask == after.pie_mask { outcome = "blocked" }
   } else if !testing.expect(t, row.op == "init") { break }
   testing.expectf(t, budget_matches(c, row, outcome), "%s step %d: dispatch divergence", path, i)
   if i == 0 {
    altered := row
    altered.pie ~= tm.BUDGET_BIT
    testing.expect(t, !budget_matches(c, altered, outcome))
   }
  }
  free_ctx(c)
  q.destroy_trace(&trace)
 }
 testing.expectf(t, count > 0, "no budget ITF corpus in %s", dir)
}
