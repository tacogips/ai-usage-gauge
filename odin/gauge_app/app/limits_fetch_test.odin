#+test
#+build darwin
package main

import "core:os"
import "core:path/filepath"
import "core:testing"
import gauge ".."
import tm "../../tray_model"

@(test)
limits_fetch_without_observation_file :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	worker := &c.limits_worker
	worker.ctx = c
	now := i64(1_766_500_000)

	testing.expect(t, !needs_limits_worker(c))
	c.automatic = true
	testing.expect_value(t, needs_limits_worker(c), FIXTURE_DIR == "")
	testing.expect(t, !has_limits_file(c))
	before := limits_read_cached(worker)
	testing.expect(t, !before.valid)

	updates: [5]Fetch_Observation
	updates[0] = {valid = true, observed_secs = now, windows = {0 = {"weekly", 604800, 22.5, 77.5, false, 0}}, window_count = 1}
	testing.expect(t, merge_live_limits(&worker.live_obs, &updates, c.allocator))
	publish_fetched_now(worker)
	first, got := limits_worker_take(worker)
	testing.expect(t, got && first.observed_present[0])

	updates = {}
	updates[1] = {valid = true, observed_secs = now + 1, windows = {0 = {"weekly", 604800, 76, 24, false, 0}}, window_count = 1}
	testing.expect(t, merge_live_limits(&worker.live_obs, &updates, c.allocator))
	publish_fetched_now(worker)
	second, got_second := limits_worker_take(worker)
	testing.expect(t, got_second && second.observed_present[1])
	testing.expect_value(t, second.observed_at[0], now)
	providers: [5]tm.Provider
	project_limits(&second, now + 1, &providers)
	testing.expect(t, providers[0].weekly.used.present && providers[1].weekly.used.present)
	testing.expect_value(t, providers[0].weekly.used.value, 22.5)
	testing.expect_value(t, providers[1].weekly.used.value, 76.0)
	testing.expect(t, !providers[2].weekly.used.present)
}

@(test)
limits_fetch_parse_agy_usage_command :: proc(t: ^testing.T) {
	response :: `{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
		{"buckets":[{"id":"3p-weekly","remaining_fraction":1}]},
		{"buckets":[{"id":"gemini-weekly","remaining_fraction":0.875,"reset_time":"2026-12-27T22:40:02Z"},
		            {"id":"gemini-5h","remaining_fraction":0.75,"reset_in_seconds":3600}]}
	]}}}`
	now :: i64(1_766_500_000)
	obs, ok := parse_gemini_usage(transmute([]u8)string(response), now, context.allocator)
	if !testing.expect(t, ok && obs.valid && obs.window_count == 2) { return }
	testing.expect_value(t, obs.windows[0].kind, "weekly")
	testing.expect_value(t, obs.windows[0].used_percent, 12.5)
	testing.expect(t, obs.windows[0].has_reset)
	testing.expect_value(t, obs.windows[1].kind, "fiveHour")
	testing.expect_value(t, obs.windows[1].used_percent, 25.0)
	testing.expect_value(t, obs.windows[1].reset_secs, now + 3600)

	other_only :: `{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"3p-5h","remaining_fraction":1}]}]}}}`
	_, found := parse_gemini_usage(transmute([]u8)string(other_only), now, context.allocator)
	testing.expect(t, !found)
}

@(test)
limits_fetch_parse_claude_codex_gemini_kiro_muse :: proc(t: ^testing.T) {
	a := context.allocator
	now := i64(1_766_500_000)

	// 1. Claude OAuth usage
	{
		body := `{"five_hour":{"utilization":22.5,"resets_at":"2026-12-24T05:00:00Z"},"seven_day":{"utilization":88.0,"resets_at":"2026-12-27T17:00:00Z"},"extra_usage":{"is_enabled":true,"used_credits":1250,"monthly_limit":3000}}`
		obs, ok := parse_claude_usage(transmute([]u8)body, "max", now, a)
		defer fetch_observation_destroy(&obs, a)
		testing.expect(t, ok && obs.valid && obs.plan_type == "max" && obs.window_count == 2)
		testing.expect(t, obs.windows[0].kind == "fiveHour" && obs.windows[0].remaining_percent == 77.5)
		testing.expect(t, obs.windows[1].kind == "weekly" && obs.windows[1].remaining_percent == 12.0)
		testing.expect(t, obs.credits.present && obs.credits.enabled && obs.credits.used == 12.5 && obs.credits.limit == 30.0)
	}

	// 1b. Claude OAuth usage with explicit JSON null for five_hour and +00:00 offset
	{
		body := `{"five_hour":null,"seven_day":{"utilization":0.0,"utilization_precise":0.0,"resets_at":"2026-12-27T17:00:00+00:00"},"extra_usage":null}`
		obs, ok := parse_claude_usage(transmute([]u8)body, "max", now, a)
		defer fetch_observation_destroy(&obs, a)
		testing.expect(t, ok && obs.valid && obs.window_count == 1)
		testing.expect(t, obs.windows[0].kind == "weekly" && obs.windows[0].remaining_percent == 100.0 && obs.windows[0].has_reset)
	}

	// 2. Codex live usage
	{
		body := `{"plan_type":"promax","rate_limit":{"primary_window":{"used_percent":76.0,"limit_window_seconds":604800,"reset_at":1766786348}},"credits":{"has_credits":true,"unlimited":false,"balance":"3298.68"}}`
		obs, ok := parse_codex_live_usage(transmute([]u8)body, now, a)
		defer fetch_observation_destroy(&obs, a)
		testing.expect(t, ok && obs.valid && obs.plan_type == "promax" && obs.window_count == 1)
		testing.expect(t, obs.windows[0].kind == "weekly" && obs.windows[0].remaining_percent == 24.0)
		testing.expect(t, obs.credits.present && obs.credits.has_balance && obs.credits.balance > 3298.0)
	}

	// 3. Gemini (agy) status.json
	{
		body := `{"product":"antigravity","plan_tier":"pro","quota":{"gemini-5h":{"remaining_fraction":0.91,"reset_in_seconds":3600},"gemini-weekly":{"remaining_fraction":0.55,"reset_time":"2026-12-27T22:40:02Z"}}}`
		obs, ok := parse_gemini_status(transmute([]u8)body, now, a)
		defer fetch_observation_destroy(&obs, a)
		testing.expect(t, ok && obs.valid && obs.window_count == 2)
		testing.expect(t, obs.windows[0].kind == "fiveHour" && obs.windows[0].remaining_percent > 90.9 && obs.windows[0].remaining_percent < 91.1)
		testing.expect(t, obs.windows[1].kind == "weekly" && obs.windows[1].remaining_percent > 54.9 && obs.windows[1].remaining_percent < 55.1)
	}

	// 4. Kiro /usage text (with ANSI codes and current header column order)
	{
		raw := "\x1b[32mEstimated Usage | 2026-12 | KIRO PRO+ | resets on 2027-01-01\x1b[0m\nCredits (17.34 of 1,928.0 covered in plan)\n"
		obs, ok := parse_kiro_usage(raw, now, a)
		defer fetch_observation_destroy(&obs, a)
		testing.expect(t, ok && obs.valid && obs.plan_type == "KIRO PRO+" && obs.credits.present)
		testing.expect(t, obs.credits.has_used && obs.credits.used == 17.34 && obs.credits.limit == 1928.0 && obs.credits.has_reset)

		raw_v2 := "Estimated Usage | resets on 2027-01-01 | KIRO PRO+\nCredits (17.34 of 1928 covered in plan), 0.9%\n"
		obs2, ok2 := parse_kiro_usage(raw_v2, now, a)
		defer fetch_observation_destroy(&obs2, a)
		testing.expect(t, ok2 && obs2.valid && obs2.plan_type == "KIRO PRO+" && obs2.credits.present)
		testing.expect(t, obs2.credits.has_used && obs2.credits.used == 17.34 && obs2.credits.limit == 1928.0 && obs2.credits.has_reset)
	}

	// 5. Muse JSON (both allowance and server_sent_no_usage)
	{
		raw := `{"reason":"server_sent_no_usage"}`
		obs, ok := parse_muse_usage(raw, now, a)
		defer fetch_observation_destroy(&obs, a)
		testing.expect(t, ok && obs.valid && obs.window_count == 2 && obs.windows[0].remaining_percent == 100.0)
	}

	// 6. Atomic upsert preserves untouched providers and round-trips through gauge.parse_limit_cache
	{
		raw_dir, err := os.make_directory_temp("", "gauge-limits-fetch-*", a)
		testing.expect(t, err == nil)
		defer delete(raw_dir, a)
		defer os.remove_all(raw_dir)
		p, perr := filepath.join({raw_dir, "rate-limits.json"}, a)
		testing.expect(t, perr == nil)
		defer delete(p, a)

		seed := `{"kiro":{"planType":"KIRO PRO+","observedAt":"2026-12-23T07:54:29Z","windows":[],"credits":{"unit":"credits","enabled":true,"unlimited":false,"used":17.34,"limit":1928.0,"balance":1910.66,"usedPercent":0.9,"resetsAt":"2027-01-01T00:00:00Z"}}}`
		testing.expect(t, os.write_entire_file(p, transmute([]u8)seed) == nil)

		updates: [5]Fetch_Observation
		defer for i in 0 ..< 5 { fetch_observation_destroy(&updates[i], a) }
		cbody := `{"seven_day":{"utilization":35.0,"resets_at":"2026-12-27T17:00:00Z"}}`
		cobs, cok := parse_claude_usage(transmute([]u8)cbody, "max", now, a)
		testing.expect(t, cok)
		updates[0] = cobs

		testing.expect(t, upsert_rate_limits_file(p, &updates, a))
		written, rerr := os.read_entire_file(p, a)
		testing.expect(t, rerr == nil && len(written) > 0)
		defer delete(written, a)

		parsed: gauge.Limit_Observation
		testing.expect(t, gauge.parse_limit_cache(written, &parsed, a))
		testing.expect(t, parsed.valid)
		testing.expect(t, parsed.providers[0].weekly.present && parsed.providers[0].weekly.remaining == 65.0)
		testing.expect(t, parsed.providers[3].credits.present)
	}
}
