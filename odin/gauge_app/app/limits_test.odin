#+test
#+build darwin
package main

import "core:testing"
import "core:time"
import tm "../../tray_model"

@(test)
limits_snapshot :: proc(t: ^testing.T) {
	raw :: `{"codex":{"credits":{"enabled":true,"balance":12.75},"observedAt":"2026-12-19T08:12:00.123Z","windows":[{"kind":"weekly","remainingPercent":0},{"kind":"fiveHour","usedPercent":27.5}]},"kiro":{"observedAt":"2026-12-19T08:12:00Z","credits":{"enabled":true,"usedPercent":28,"used":245}},"muse":{"observedAt":"2026-12-19T08:01:00Z","windows":[{"kind":"weekly","remainingPercent":98.5}]}}`
	now,_ := time.rfc3339_to_time_utc("2026-12-19T08:13:00Z")
	bank: Bank
	c := make_ctx(t)
	defer free_ctx(c)
	load_limits(c,&bank,0)
	testing.expect(t, !bank.snap.tray.response_present && bank.snap.source.subscriptions.count == 5)
	for item,i in bank.snap.source.subscriptions.items {
		testing.expect(t, item.provider == u8(i) && item.weekly_or_credit == -1 && item.five_hour == -1)
	}
	out: [5]tm.Provider
	testing.expect(t, decode_limits(transmute([]u8)string(raw),time.time_to_unix(now),&out))
	bank.snap.tray.response_present = true
	bank.providers = out
	bank.codex_observed = time.time_to_unix(now)-60
	merge_codex(&bank,{at={secs=time.time_to_unix(now)},weekly={present=true,used=15}},time.time_to_unix(now))
	testing.expect(t,bank.providers[1].credits.balance == tm.OptF64{true,12.75} && bank.providers[1].weekly.used.value == 15)
	testing.expect(t, out[1].key == .Codex && out[1].status == .Ok)
	testing.expect(t, out[1].weekly.remaining.present && out[1].weekly.remaining.value == 0)
	testing.expect(t, out[1].five_hour.remaining.value == 72.5)
	testing.expect(t, out[3].credits.enabled && out[3].credits.used == tm.OptF64{true,28})
	testing.expect(t, out[4].status == .Stale && out[4].weekly.remaining.value == 98.5)
	testing.expect(t, out[0].status == .Unavailable && !out[0].weekly.present)
	testing.expect(t, !decode_limits(transmute([]u8)string("["),0,&out))
}
