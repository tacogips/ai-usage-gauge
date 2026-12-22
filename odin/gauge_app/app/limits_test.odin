#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import p "core:sys/posix"
import gauge ".."
import ra "../../resident_app"
import tm "../../tray_model"

@(test)
limits_snapshot :: proc(t: ^testing.T) {
	raw :: `{"codex":{"credits":{"enabled":true,"balance":12.75},"observedAt":"2026-12-19T08:12:00.123Z","windows":[{"kind":"weekly","remainingPercent":0},{"kind":"fiveHour","usedPercent":27.5}]},"kiro":{"observedAt":"2026-12-19T08:12:00Z","credits":{"enabled":true,"usedPercent":28,"used":245}},"muse":{"observedAt":"2026-12-19T08:01:00Z","windows":[{"kind":"weekly","remainingPercent":98.5}]}}`
	now,_ := time.rfc3339_to_time_utc("2026-12-19T08:13:00Z")
	bank: Bank
	c := make_ctx(t)
	defer free_ctx(c)
	publish_limits(c,&bank,0)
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

// Runs one request through the production Limits_Worker (request, off-UI
// read, completion) and adopts the result the way app_next does.
limits_roundtrip :: proc(c: ^Ctx) -> bool {
	if !c.limits_worker.started && !limits_worker_start(c) {return false}
	limits_worker_request(&c.limits_worker)
	for _ in 0 ..< 5000 {
		if res, got := limits_worker_take(&c.limits_worker); got {
			c.cached_limits = res
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

// W3-LIMITS-PUBLICATION-CLOCK: one cached completion is reprojected against
// the live clock; no new worker read is involved.
@(test)
limits_cached_observation_ages_with_the_publication_clock :: proc(t: ^testing.T) {
	raw :: `{"claude":{"observedAt":"1970-01-01T00:11:40Z","windows":[{"kind":"fiveHour","usedPercent":40}]}}`
	c := make_ctx(t)
	defer free_ctx(c)
	testing.expect(t, parse_limits(transmute([]u8)string(raw), &c.cached_limits))
	testing.expect(t, c.cached_limits.observed_present[0] && c.cached_limits.observed_at[0] == 700)
	c.worker.fixed_now = true
	checks := [?]struct{ now: i64, want: tm.Status }{
		{1000, .Ok}, {1001, .Stale}, {700 + 60, .Ok}, {700 - 61, .Unavailable},
	}
	for tc in checks {
		c.worker.fixed_secs = tc.now
		b: Bank
		publish_limits(c, &b, ctx_now_secs(c))
		testing.expect(t, b.snap.tray.response_present)
		testing.expect_value(t, b.providers[0].status, tc.want)
		testing.expect_value(t, b.snap.tray.now.secs, tc.now)
	}
	testing.expect(t, !limits_worker_in_flight(&c.limits_worker)) // no read was requested
}

@(test)
limits_reset_expiry_and_local_offsets_follow_the_live_clock :: proc(t: ^testing.T) {
	raw :: `{"claude":{"observedAt":"1970-01-01T00:16:40Z","windows":[{"kind":"weekly","usedPercent":10,"resetsAt":"1970-01-01T00:20:00Z"}]},"kiro":{"observedAt":"1970-01-01T00:16:40Z","credits":{"enabled":true,"usedPercent":5,"resetsAt":"1970-01-01T00:20:00Z"}}}`
	cache: Limits_Result
	testing.expect(t, parse_limits(transmute([]u8)string(raw), &cache))
	out: [5]tm.Provider
	project_limits(&cache, 1100, &out)
	testing.expect_value(t, out[0].status, tm.Status.Ok)
	testing.expect_value(t, out[3].status, tm.Status.Ok)
	testing.expect_value(t, out[0].weekly.reset.offset, local_offset(1200))
	testing.expect_value(t, out[3].credits.reset.offset, local_offset(1200))
	project_limits(&cache, 1200, &out)
	testing.expect_value(t, out[0].status, tm.Status.Stale)
	testing.expect_value(t, out[3].status, tm.Status.Stale)
	testing.expect_value(t, out[1].status, tm.Status.Unavailable)
}

@(test)
limits_local_offsets_follow_daylight_saving :: proc(t: ^testing.T) {
	// getenv's pointer is invalidated by setenv: keep an owned copy.
	old := p.getenv("TZ")
	saved: cstring
	if old != nil {saved = strings.clone_to_cstring(string(old))}
	defer {
		if saved != nil {_ = p.setenv("TZ", saved, true)} else {_ = p.unsetenv("TZ")}
		p.tzset()
		if saved != nil {delete(saved)}
	}
	if !testing.expect_value(t, p.setenv("TZ", "America/New_York", true), p.result.OK) {return}
	p.tzset()
	winter, summer := local_offset(1_768_000_000), local_offset(1_784_000_000) // Jan / Jul 2026
	testing.expect_value(t, winter, i32(-5 * 3600))
	testing.expect_value(t, summer, i32(-4 * 3600))

	c := make_ctx(t)
	defer free_ctx(c)
	cases := [?]struct{ raw: string, now: i64, want: i32 }{
		{`{"claude":{"observedAt":"2026-01-09T23:05:40Z","windows":[{"kind":"weekly","usedPercent":10,"resetsAt":"2026-01-10T00:06:40Z"}]}}`, 1_768_000_000, -5 * 3600},
		{`{"claude":{"observedAt":"2026-07-14T03:32:20Z","windows":[{"kind":"weekly","usedPercent":10,"resetsAt":"2026-07-14T04:33:20Z"}]}}`, 1_784_000_000, -4 * 3600},
	}
	for tc in cases {
		testing.expect(t, parse_limits(transmute([]u8)string(tc.raw), &c.cached_limits))
		b: Bank
		publish_limits(c, &b, tc.now)
		testing.expect_value(t, b.snap.tray.now_offset, tc.want)
		testing.expect_value(t, b.providers[0].weekly.reset.offset, tc.want)
	}
}

// Quotas publish in every spend state from the in-memory caches; the spend
// content and status are untouched, and the live clock (not proj.now_secs)
// decides eligibility.
@(test)
limits_publish_independently_of_spend_state :: proc(t: ^testing.T) {
	raw :: `{"claude":{"observedAt":"1970-01-01T00:11:40Z","windows":[{"kind":"fiveHour","usedPercent":40}]}}`
	c := make_ctx(t)
	defer free_ctx(c)
	testing.expect(t, limits_worker_start(c))
	testing.expect(t, parse_limits(transmute([]u8)string(raw), &c.cached_limits))
	c.worker.fixed_now = true
	for status in ([?]gauge.Display_Status{.Loading, .Error, .Canceled}) {
		for now, i in ([?]i64{1000, 1001}) {
			c.state.status = status
			c.worker.fixed_secs = now
			testing.expect(t, build_snapshot(c, 0, u64(i + 1)))
			b := &c.banks[0]
			testing.expect(t, b.snap.tray.response_present)
			testing.expect_value(t, b.providers[0].status, tm.Status.Ok if now == 1000 else tm.Status.Stale)
			testing.expect_value(t, b.snap.tray.now.secs, now)
			testing.expect_value(t, c.state.status, status)
			if status == .Loading {testing.expect_value(t, b.snap.content, ra.Content.Loading)}
			if status != .Loading {testing.expect_value(t, b.snap.content, ra.Content.Error)}
			testing.expect(t, !b.snap.tray.sample.present)
		}
	}
	testing.expect(t, !limits_worker_in_flight(&c.limits_worker))
	bank_free(&c.banks[0], c.allocator)
}

// A display edit rereads a rewritten limits file off the UI thread, and
// disabling Codex clears the committed log quota immediately.
@(test)
limits_display_edit_rereads_and_codex_disable_clears_quota :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	td, terr := os.temp_dir(context.temp_allocator)
	testing.expect(t, terr == nil)
	dir := fmt.tprintf("%s/gauge-limits-edit-%d", td, os.get_pid())
	_ = os.remove_all(dir)
	testing.expect(t, os.make_directory_all(dir) == nil)
	defer os.remove_all(dir)
	file := fmt.aprintf("%s/limits.json", dir)
	defer delete(file)
	c.cfg.rate_limits = file
	c.cfg.limits_explicit = true
	c.worker.fixed_now = true
	c.worker.fixed_secs = 1000
	write :: proc(path: string, used: int) {
		body := fmt.tprintf(`{{"claude":{{"observedAt":"1970-01-01T00:11:40Z","windows":[{{"kind":"fiveHour","usedPercent":%d}}]}}}}`, used)
		_ = os.write_entire_file(path, transmute([]u8)body)
	}
	write(file, 40)
	testing.expect(t, limits_roundtrip(c))
	testing.expect_value(t, c.cached_limits.providers[0].five_hour.used, 40.0)
	write(file, 55)
	_ = do_step(c, gauge.Event{kind = .Edit_Display, patch = {}})
	got := false
	for _ in 0 ..< 5000 {
		if res, ok := limits_worker_take(&c.limits_worker); ok {
			c.cached_limits = res
			got = true
			break
		}
		time.sleep(time.Millisecond)
	}
	testing.expect(t, got)
	testing.expect_value(t, c.cached_limits.providers[0].five_hour.used, 55.0)

	// Disabling Codex drops the committed log quota and its binding.
	c.cached_codex_quota = gauge.Codex_Quota{at = {secs = 5}, weekly = {present = true, used = 20}}
	c.cached_codex_binding = 99
	_ = do_step(c, gauge.Event{kind = .Edit_Query, configured = c.configured_mask,
		patch = {enabled_set = true, enabled_mask = gauge.SRC_CLAUDE_BIT}})
	testing.expect(t, c.cached_codex_quota == gauge.Codex_Quota{})
	testing.expect_value(t, c.cached_codex_binding, u64(0))
}

// A minute boundary republishes a Codex-log-only quota (no limits file) so
// countdowns and staleness follow the live clock.
@(test)
limits_minute_boundary_republishes_codex_log_only_quota :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	testing.expect(t, limits_worker_start(c))
	c.start_sent = true
	c.worker.fixed_now = true
	c.worker.fixed_secs = 1000
	c.limits_minute = 1000 / 60
	c.cached_codex_quota = gauge.Codex_Quota{at = {secs = 990}, weekly = {present = true, used = 20}}
	testing.expect(t, !c.cached_limits.valid)
	out := app_next(ra.View{}, c)
	testing.expect(t, out.replacement == nil) // same minute: nothing to republish
	c.worker.fixed_secs = 1000 + 60
	out = app_next(ra.View{}, c)
	if testing.expect(t, out.replacement != nil) {
		testing.expect_value(t, out.replacement.tray.now.secs, i64(1060))
		testing.expect(t, out.replacement.tray.response_present)
	}
	for i in 0 ..< len(c.banks) {bank_free(&c.banks[i], c.allocator)}
	// Drain the minute-boundary reread so the worker joins cleanly.
	for _ in 0 ..< 2000 {
		if !limits_worker_in_flight(&c.limits_worker) {break}
		_, _ = limits_worker_take(&c.limits_worker)
		time.sleep(time.Millisecond)
	}
}

@(test)
limits_over_limit_usage_is_clamped :: proc(t: ^testing.T) {
	raw :: `{"claude":{"observedAt":"1970-01-01T00:00:00Z","windows":[{"kind":"fiveHour","usedPercent":120}]}}`
	out: [5]tm.Provider
	testing.expect(t, decode_limits(transmute([]u8)string(raw), 0, &out))
	w := out[0].five_hour
	testing.expect(t, w.present && w.used.value == 100 && w.remaining.value == 0)
}

@(test)
limits_codex_credit_expires_independently_of_fresh_log_windows :: proc(t: ^testing.T) {
	now :: i64(10_000)
	for tc in ([?]struct{ cache_at: i64, want: tm.Status }{{now - 60, .Ok}, {now - 400, .Stale}}) {
		b: Bank
		b.snap.tray.response_present = true
		b.codex_observed = tc.cache_at
		b.providers[1] = {key = .Codex, status = .Stale, // expired cached window
			weekly = {present = true, used = {true, 50}, remaining = {true, 50}, reset = {present = true, at = {secs = now - 10}}},
			credits = {present = true, enabled = true, balance = {true, 3}}}
		merge_codex(&b, {at = {secs = now}, weekly = {present = true, used = 15}}, now)
		testing.expect_value(t, b.providers[1].status, tc.want)
		testing.expect(t, b.providers[1].credits.balance == tm.OptF64{true, 3})
		testing.expect_value(t, b.providers[1].weekly.used.value, 15)
	}
}

@(test)
limits_worker_coalesces_requests_and_joins :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	testing.expect(t, limits_worker_start(c))
	for _ in 0 ..< 50 {limits_worker_request(&c.limits_worker)}
	testing.expect(t, limits_roundtrip(c))
	for _ in 0 ..< 2000 {
		if !limits_worker_in_flight(&c.limits_worker) {break}
		_, _ = limits_worker_take(&c.limits_worker)
		time.sleep(time.Millisecond)
	}
	testing.expect(t, !limits_worker_in_flight(&c.limits_worker))
}

// Same-path rotation: a committed empty quota replaces the cached one even
// when spend failed; uncommitted, canceled or foreign-binding completions
// leave it alone.
@(test)
limits_committed_codex_quota_replaces_or_preserves_cache :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	prior := gauge.Codex_Quota{at = {secs = 5}, weekly = {present = true, used = 20}}
	live := proc(c: ^Ctx) {
		c.state.busy, c.state.issued_job, c.state.running_epoch, c.state.settings_epoch = true, 1, 1, 1
		c.state.canceled = false
	}
	res := gauge.Result{id = 1, epoch = 1, outcome = .Err, codex_quota_committed = true, codex_binding_key = binding_key_now(c)}

	c.cached_codex_quota = prior
	live(c)
	bad := res
	bad.codex_quota_committed = false
	adopt_codex_quota(c, bad)
	testing.expect(t, c.cached_codex_quota == prior) // failed/rolled-back scan
	bad = res
	bad.codex_binding_key += 1
	adopt_codex_quota(c, bad)
	testing.expect(t, c.cached_codex_quota == prior) // foreign binding
	c.state.canceled = true
	adopt_codex_quota(c, res)
	testing.expect(t, c.cached_codex_quota == prior) // canceled
	live(c)
	adopt_codex_quota(c, res) // committed, empty, spend .Err
	testing.expect(t, c.cached_codex_quota == gauge.Codex_Quota{})

	// Present quota is visible with no limits file and a spend error.
	live(c)
	res.codex_quota = prior
	adopt_codex_quota(c, res)
	b: Bank
	publish_limits(c, &b, 5)
	testing.expect(t, b.snap.tray.response_present && b.providers[1].weekly.used.value == 20)
}

@(test)
limits_isolate_bad_providers :: proc(t: ^testing.T) {
	raw :: `{"claude":{"observedAt":"2026-12-19T08:12:30Z","windows":[{"kind":"weekly","remainingPercent":10},{"kind":"weekly","remainingPercent":20},{"kind":"fiveHour","usedPercent":40}],"credits":{"enabled":true,"balance":3}},"codex":{"observedAt":"2026-12-19T08:12:30Z","windows":[]},"gemini":{"observedAt":"bad","windows":[{"kind":"weekly","remainingPercent":5}]},"kiro":{"observedAt":"2026-12-19T08:12:30Z","credits":{"enabled":false,"usedPercent":5}},"muse":{"observedAt":"2026-12-19T08:12:30Z","windows":[{"kind":"fiveHour","remainingPercent":0}]}}`
	now,_ := time.rfc3339_to_time_utc("2026-12-19T08:13:00Z")
	n := time.time_to_unix(now)
	out: [5]tm.Provider
	testing.expect(t, decode_limits(transmute([]u8)string(raw),n,&out))
	// Duplicate weekly drops only that kind; sibling window and credit stay.
	testing.expect(t, out[0].status == .Ok && !out[0].weekly.present)
	testing.expect(t, out[0].five_hour.present && out[0].five_hour.remaining.value == 60)
	testing.expect(t, out[0].credits.present && out[0].credits.balance == tm.OptF64{true,3})
	// Valid stamp without any value, bad stamp and disabled credit are not observed.
	for i in 1..<4 {
		testing.expect(t, out[i].status == .Unavailable && !out[i].weekly.present && !out[i].five_hour.present && !out[i].credits.present)
	}
	// Zero remaining is an observation.
	testing.expect(t, out[4].status == .Ok && out[4].five_hour.present && out[4].five_hour.remaining == tm.OptF64{true,0})
	for item,i in out {testing.expect(t, item.key == tm.ProviderKey(i))}
}

@(test)
limits_credit_staleness_is_independent :: proc(t: ^testing.T) {
	now :: i64(2_000_000_000)
	bank: Bank
	bank.snap.tray.response_present = true
	bank.providers[1] = {key=.Codex,status=.Stale,weekly={present=true},
		credits={present=true,enabled=true,balance={true,1},reset={present=true,at={secs=now+3600}}}}
	bank.codex_observed = now-10
	// Fresh credit with an expired discarded window must not poison the log.
	merge_codex(&bank,{at={secs=now},weekly={present=true,used=15}},now)
	testing.expect(t, bank.providers[1].status == .Ok && bank.providers[1].credits.balance.present)
	// Expired retained credit makes the result Stale.
	bank.providers[1].credits.reset.at.secs = now
	bank.providers[1].status = .Ok
	bank.codex_observed = now-10
	merge_codex(&bank,{at={secs=now+1},weekly={present=true,used=15}},now+1)
	testing.expect(t, bank.providers[1].status == .Stale)
}

@(test)
limits_suppress_unknown_clears_fields :: proc(t: ^testing.T) {
	for st in ([2]tm.Status{.Unauthorized,.Unavailable}) {
		item := tm.Provider{key=.Gemini,status=st,weekly={present=true},five_hour={present=true},credits={present=true,enabled=true}}
		suppress_unknown(&item)
		testing.expect(t, item.key == .Gemini && item.status == st && !item.weekly.present && !item.five_hour.present && !item.credits.present)
	}
	ok := tm.Provider{key=.Gemini,status=.Ok,weekly={present=true}}
	suppress_unknown(&ok)
	testing.expect(t, ok.weekly.present)
}

@(test)
ready_without_observation_is_unavailable :: proc(t: ^testing.T) {
	bank: Bank
	ready_unavailable(&bank)
	testing.expect(t, bank.snap.tray.response_present && len(bank.snap.tray.providers) == 5)
	for item,i in bank.snap.tray.providers {
		testing.expect(t, item.key == tm.ProviderKey(i) && item.status == .Unavailable && !item.weekly.present)
	}
}

@(test)
limits_stale_boundaries :: proc(t: ^testing.T) {
	raw :: `{"claude":{"observedAt":"2026-12-19T08:08:00Z","windows":[{"kind":"weekly","remainingPercent":10}]},"codex":{"observedAt":"2026-12-19T08:07:59Z","windows":[{"kind":"weekly","remainingPercent":10}]},"gemini":{"observedAt":"2026-12-19T08:12:00Z","windows":[{"kind":"weekly","remainingPercent":10,"resetsAt":"2026-12-19T08:13:00Z"}]},"kiro":{"observedAt":"2026-12-19T08:12:00Z","credits":{"enabled":true,"balance":1,"resetsAt":"2026-12-19T08:12:59Z"}}}`
	now,_ := time.rfc3339_to_time_utc("2026-12-19T08:13:00Z")
	out: [5]tm.Provider
	testing.expect(t, decode_limits(transmute([]u8)string(raw),time.time_to_unix(now),&out))
	testing.expect(t, out[0].status == .Ok)    // exactly 300s old is current
	testing.expect(t, out[1].status == .Stale) // 301s old is stale
	testing.expect(t, out[2].status == .Stale) // reset at now is stale
	testing.expect(t, out[3].status == .Stale && out[3].credits.present)
	testing.expect(t, out[4].status == .Unavailable)
}

@(test)
ready_unavailable_keeps_existing_response :: proc(t: ^testing.T) {
	bank: Bank
	bank.providers[0] = {key=.Claude,status=.Ok,weekly={present=true}}
	bank.snap.tray.response_present = true
	ready_unavailable(&bank)
	testing.expect(t, bank.providers[0].status == .Ok && bank.providers[0].weekly.present)
}
