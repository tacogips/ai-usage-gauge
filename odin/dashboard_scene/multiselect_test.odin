#+test
package dashboard_scene

import "core:strings"
import "core:testing"
import dst "state"
import uw "../usage_windows"

@(private = "file")
click_provider_slot :: proc(t: ^testing.T, s: ^Scene, slot_idx: i64) {
	l, lok := layout_cached(s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), true, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	if !testing.expect(t, lok) { return }
	r := dst.provider_slot(l, slot_idx)
	cx := f64(r.x + r.w / 2)
	cy := f64(r.y + r.h / 2)
	_, e1 := on_pointer(s, .Down, cx, cy)
	testing.expect_value(t, e1, Error.None)
	_, e2 := on_pointer(s, .Up, cx, cy)
	testing.expect_value(t, e2, Error.None)
}

@(test)
resident_multiselect_filter_toggles_and_combines_totals :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a := context.allocator
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, a), Error.None)
	defer destroy(&s)

	f := fixture_make()
	defer fixture_destroy(&f)
	base := fixture_input(f)
	day_last := base.table.days[DAYS - 1].start
	rows := []uw.SessionRecord{
		{timestamp = day_last, agent = "claude", model = "m1", machine = "local", cost = uw.Decimal{mag = 1, scale = 0}, input_tokens = 100, output_tokens = 50, total_tokens = 150},
		{timestamp = day_last, agent = "codex",  model = "m2", machine = "local", cost = uw.Decimal{mag = 2, scale = 0}, input_tokens = 200, output_tokens = 50, total_tokens = 250},
		{timestamp = day_last, agent = "agy",    model = "m3", machine = "local", cost = uw.Decimal{mag = 4, scale = 0}, input_tokens = 400, output_tokens = 50, total_tokens = 450},
	}
	in_ := base
	in_.grouping = .Models
	in_.sessions = rows
	testing.expect_value(t, replace_source(&s, in_), Error.None)
	testing.expect_value(t, len(s.src.catalog), 3)

	// 1. Click m1 (slot 1): single select.
	click_provider_slot(t, &s, 1)
	testing.expect_value(t, s.selected_mask, u64(1))
	testing.expect_value(t, s.st.provider, i64(1))
	testing.expect(t, !has_multi_select(&s))

	// 2. Click m2 (slot 2): multi-select m1 + m2 (mask = 3).
	click_provider_slot(t, &s, 2)
	testing.expect_value(t, s.selected_mask, u64(3))
	testing.expect_value(t, s.st.provider, i64(0))
	testing.expect(t, has_multi_select(&s))
	testing.expect_value(t, multi_selected_count(&s), 2)
	has_2sel := false
	for lbl in s.labels {
		if strings.contains(lbl.text, "2 selected") { has_2sel = true; break }
	}
	testing.expect(t, has_2sel)

	// 3. Click m3 (slot 3): all 3 selected -> normalizes to All (mask = 0).
	click_provider_slot(t, &s, 3)
	testing.expect_value(t, s.selected_mask, u64(0))
	testing.expect_value(t, s.st.provider, i64(0))

	// 4. Select m1 + m2 again, then toggle m1 off -> single select m2.
	click_provider_slot(t, &s, 1)
	click_provider_slot(t, &s, 2)
	testing.expect_value(t, s.selected_mask, u64(3))
	click_provider_slot(t, &s, 1)
	testing.expect_value(t, s.selected_mask, u64(2))
	testing.expect_value(t, s.st.provider, i64(2))

	// 5. Select m1 + m2, then click All (slot 0) -> resets to All.
	click_provider_slot(t, &s, 1)
	testing.expect_value(t, s.selected_mask, u64(3))
	click_provider_slot(t, &s, 0)
	testing.expect_value(t, s.selected_mask, u64(0))
	testing.expect_value(t, s.st.provider, i64(0))

	// 6. Select m1 + m2, then replace_source with same grouping -> preserves multi-select.
	click_provider_slot(t, &s, 1)
	click_provider_slot(t, &s, 2)
	testing.expect_value(t, s.selected_mask, u64(3))
	testing.expect_value(t, replace_source(&s, in_), Error.None)
	testing.expect_value(t, s.selected_mask, u64(3))

	// 7. Switch grouping to .Agents -> clears multi-select.
	in_agents := in_
	in_agents.grouping = .Agents
	testing.expect_value(t, replace_source(&s, in_agents), Error.None)
	testing.expect_value(t, s.selected_mask, u64(0))
}
