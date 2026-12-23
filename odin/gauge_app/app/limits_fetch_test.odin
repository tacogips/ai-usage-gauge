#+build darwin
package main

import "core:os"
import "core:path/filepath"
import "core:testing"
import gauge ".."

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

	// 4. Kiro /usage text (with ANSI codes)
	{
		raw := "\x1b[32mEstimated Usage | 2026-12 | KIRO PRO+ | resets on 2027-01-01\x1b[0m\nCredits (17.34 of 1,928.0 covered in plan)\n"
		obs, ok := parse_kiro_usage(raw, now, a)
		defer fetch_observation_destroy(&obs, a)
		testing.expect(t, ok && obs.valid && obs.plan_type == "KIRO PRO+" && obs.credits.present)
		testing.expect(t, obs.credits.has_used && obs.credits.used == 17.34 && obs.credits.limit == 1928.0 && obs.credits.has_reset)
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
