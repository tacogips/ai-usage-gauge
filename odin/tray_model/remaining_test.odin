#+test
package tray_model

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import uw "../usage_windows"

@(private = "file")
remaining_fixture :: proc() -> (^Model, []u8) {
 m := new(Model)
 init(m, 7001)
 scratch, err := mem.make_aligned([]u8, SCRATCH_BYTES + 64, SCRATCH_ALIGN)
 if err != nil {panic("scratch allocation failed")}
 return m, scratch
}

@(private = "file")
remaining_label :: proc(item: ^StripItem) -> string {
 return string(item.label[:item.label_len])
}

@(private = "file")
remaining_meta :: proc(slot: ^Slot, id: string) -> (Meta, string, bool) {
 for i in 0 ..< slot.n {
  if slot_text(slot, slot.entries[i].id) == id {
   return slot.meta[i], slot_text(slot, slot.entries[i].label), true
  }
 }
 return {}, "", false
}

@(test)
all_charts_match_dropdown_remaining :: proc(t: ^testing.T) {
 ids := [11]string{"vendor_gauge_claude_5h", "vendor_gauge_claude_weekly", "vendor_gauge_codex_5h", "vendor_gauge_codex_weekly", "vendor_gauge_gemini_5h", "vendor_gauge_gemini_weekly", "vendor_gauge_kiro_credit", "vendor_gauge_muse_5h", "vendor_gauge_muse_weekly", "vendor_gauge_claude_credit", "vendor_gauge_codex_credit"}
 providers_idx := [11]int{0, 0, 1, 1, 2, 2, 3, 4, 4, 0, 1}
 m, scratch := remaining_fixture()
 defer free(m)
 defer delete(scratch)
 iterations := 0
 for chart in 1 ..= 11 {
  iterations += 1
  for value in ([10]OptF64{{}, {true, math.nan_f64()}, {true, -5}, {true, 0}, {true, 12.5}, {true, 28.5}, {true, 70}, {true, 99.5}, {true, 100}, {true, 120}}) {
   providers := [5]Provider{{key = .Claude}, {key = .Codex}, {key = .Gemini}, {key = .Kiro}, {key = .Muse}}
   p := &providers[providers_idx[chart-1]]
   switch chart {
   case 1, 3, 5, 8: p.five_hour = Window{present = true, used = {true, 30}, remaining = value}
   case 2, 4, 6, 9: p.weekly = Window{present = true, used = {true, 30}, remaining = value}
   case: p.credits = Credits{present = true, enabled = true, used = {value.present, 100 - value.value}}
   }
   bit := CHARTS[chart].bit
   inp := Input{response_present = true, providers = providers[:], pie_mask = bit, ratio_mask = bit, menu_mask = bit, default_refresh = 60}
   err, _ := update(m, &inp, scratch[:SCRATCH_BYTES])
   testing.expect_value(t, err, Error.None)
   slot := &m.slots[m.slot]
   item := slot.key.items[0]
   meta, label, found := remaining_meta(slot, ids[chart-1])
   testing.expectf(t, found, "chart %d dropdown missing", chart)
   expected_present := value.present && !math.is_nan(value.value)
   testing.expectf(t, item.has_frac == expected_present && meta.rem_present == expected_present, "chart %d value %v presence", chart, value.value)
   if expected_present {
    expected := clamp_f64(value.value, 0, 100)
    expected_label := fmt.tprintf("%d%%", u64(math.round(expected)))
    testing.expectf(t, remaining_label(&item) == expected_label, "chart %d strip %s expected %s", chart, remaining_label(&item), expected_label)
    testing.expectf(t, strings.contains(label, expected_label), "chart %d dropdown %s expected %s", chart, label, expected_label)
    testing.expectf(t, transmute(f64)item.frac == expected / 100, "chart %d fraction", chart)
   } else {
    testing.expect(t, !item.has_label && strings.contains(label, "‒‒%"))
   }
  }
 }
 testing.expect_value(t, iterations, 11)
}

@(test)
gemini_5h_strip_shows_remaining :: proc(t: ^testing.T) {
 m, scratch := remaining_fixture()
 defer free(m)
 defer delete(scratch)
 providers := [1]Provider{{key = .Gemini, five_hour = {present = true, used = {true, 30}, remaining = {true, 70}}}}
 bit := CHARTS[5].bit
 inp := Input{response_present = true, providers = providers[:], pie_mask = bit, ratio_mask = bit, menu_mask = bit, default_refresh = 60}
 err, _ := update(m, &inp, scratch[:SCRATCH_BYTES])
 testing.expect_value(t, err, Error.None)
 slot := &m.slots[m.slot]
 item := slot.key.items[0]
 _, label, found := remaining_meta(slot, "vendor_gauge_gemini_5h")
 testing.expect(t, found && item.has_frac && remaining_label(&item) == "70%" && transmute(f64)item.frac == 0.70 && strings.contains(label, "70%"))
 providers[0].five_hour.remaining = {}
 err, _ = update(m, &inp, scratch[:SCRATCH_BYTES])
 testing.expect_value(t, err, Error.None)
 slot = &m.slots[m.slot]
 item = slot.key.items[0]
 _, label, found = remaining_meta(slot, "vendor_gauge_gemini_5h")
 testing.expect(t, found && !item.has_frac && !item.has_label && strings.contains(label, "‒‒%"))
}

@(test)
remaining_budget_and_system_utilization :: proc(t: ^testing.T) {
 inp := Input{sample = {present = true, spend = uw.Decimal{mag = 25, scale = 1}}, budget = {present = true, value = uw.Decimal{mag = 10}}, pie_mask = BUDGET_BIT, ratio_mask = BUDGET_BIT, system = {strip = 15, cpu_present = true, cpu_pct = 23, mem_present = true, mem_used = 35, mem_total = 100}}
 for c in ([3]struct{spend: uw.Decimal, label: string, fraction: f64}{{{mag = 25, scale = 1}, "75%", 0.75}, {{mag = 0}, "100%", 1.0}, {{mag = 12}, "0%", 0.0}}) {
  inp.sample.spend = c.spend
  key := build_key(&inp)
  testing.expect(t, key.items[0].has_frac && remaining_label(&key.items[0]) == c.label && transmute(f64)key.items[0].frac == c.fraction)
  testing.expect_value(t, string(key.system[0].label[:key.system[0].label_len]), "23%")
  testing.expect_value(t, string(key.system[1].label[:key.system[1].label_len]), "35%")
 }
 inp.budget.present = false
 key := build_key(&inp)
 testing.expect(t, key.items[0].unset && !key.items[0].has_label)
 inp.budget.present = true
 inp.sample.present = false
 key = build_key(&inp)
 testing.expect(t, key.items[0].unknown && !key.items[0].has_label)
}

@(test)
remaining_credit_disabled_and_balance :: proc(t: ^testing.T) {
 m, scratch := remaining_fixture()
 defer free(m)
 defer delete(scratch)
 providers := [1]Provider{{key = .Kiro, credits = {present = true, enabled = true, used = {true, 32}}}}
 bit := CHARTS[7].bit
 inp := Input{response_present = true, providers = providers[:], pie_mask = bit, ratio_mask = bit, menu_mask = bit, default_refresh = 60}
 err, _ := update(m, &inp, scratch[:SCRATCH_BYTES])
 testing.expect_value(t, err, Error.None)
 slot := &m.slots[m.slot]
 meta, label, found := remaining_meta(slot, "vendor_gauge_kiro_credit")
 testing.expect(t, found && meta.rem_present && remaining_label(&slot.key.items[0]) == "68%" && label == " 68% Credit")
 providers[0].credits.enabled = false
 err, _ = update(m, &inp, scratch[:SCRATCH_BYTES])
 testing.expect_value(t, err, Error.None)
 slot = &m.slots[m.slot]
 meta, label, found = remaining_meta(slot, "vendor_gauge_kiro_credit")
 testing.expect(t, found && !meta.rem_present && !slot.key.items[0].has_frac && !slot.key.items[0].has_label && label == " ‒‒% Credit")
 providers[0].credits = Credits{present = true, enabled = true, balance = {true, 12.75}}
 err, _ = update(m, &inp, scratch[:SCRATCH_BYTES])
 testing.expect_value(t, err, Error.None)
 slot = &m.slots[m.slot]
 meta, label, found = remaining_meta(slot, "vendor_gauge_kiro_credit")
 testing.expect(t, found && !meta.rem_present && !slot.key.items[0].has_frac && remaining_label(&slot.key.items[0]) == "12.75" && label == "12.75 Credit")
}

@(test)
remaining_dropdown_snapshot :: proc(t: ^testing.T) {
 m, scratch := remaining_fixture()
 defer free(m)
 defer delete(scratch)
 win := Window{present = true, used = {true, 30}, remaining = {true, 70}}
 cr := Credits{present = true, enabled = true, used = {true, 32}}
 providers := [5]Provider{
  {key = .Claude, five_hour = win, weekly = win, credits = cr},
  {key = .Codex, five_hour = win, weekly = win, credits = cr},
  {key = .Gemini, five_hour = win, weekly = win},
  {key = .Kiro, credits = cr},
  {key = .Muse, five_hour = win, weekly = win},
 }
 inp := Input{response_present = true, providers = providers[:], menu_mask = CHART_ELIGIBLE_MASK &~ BUDGET_BIT, default_refresh = 60}
 err, _ := update(m, &inp, scratch[:SCRATCH_BYTES])
 testing.expect_value(t, err, Error.None)
 slot := &m.slots[m.slot]
 cases := [11]struct{id, label: string, value: f64}{
  {"vendor_gauge_claude_5h", " 70% /5h", 70}, {"vendor_gauge_claude_weekly", " 70% /W", 70},
  {"vendor_gauge_codex_5h", " 70% /5h", 70}, {"vendor_gauge_codex_weekly", " 70% /W", 70},
  {"vendor_gauge_gemini_5h", " 70% /5h", 70}, {"vendor_gauge_gemini_weekly", " 70% /W", 70},
  {"vendor_gauge_kiro_credit", " 68% Credit", 68}, {"vendor_gauge_muse_5h", " 70% /5h", 70},
  {"vendor_gauge_muse_weekly", " 70% /W", 70}, {"vendor_gauge_claude_credit", " 68% Credit", 68},
  {"vendor_gauge_codex_credit", " 68% Credit", 68},
 }
 for c in cases {
  meta, label, found := remaining_meta(slot, c.id)
  testing.expectf(t, found && label == c.label && meta.rem_present && meta.rem_bits == transmute(u64)c.value, "snapshot %s: %s", c.id, label)
 }
}
