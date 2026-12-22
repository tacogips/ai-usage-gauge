#+test
package gauge_app

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import S "../usage_sources"

@(private = "file")
unix :: proc(stamp: string) -> i64 {
	t, _ := time.rfc3339_to_time_utc(stamp)
	return time.time_to_unix(t)
}

// Synthetic zone: `before` up to the transition instant, `after` from it on.
@(private = "file")
Zone :: struct {
	transition:    i64,
	before, after: i32,
	fail_at:       i64, // this instant has no conversion
}

@(private = "file")
zone_offset :: proc(ctx: rawptr, secs: i64) -> (i32, bool) {
	z := (^Zone)(ctx)
	if secs == z.fail_at {return 0, false}
	return z.before if secs < z.transition else z.after, true
}

@(private = "file")
decode :: proc(t: ^testing.T, raw: string, now: S.Instant) -> (out: Limits) {
	testing.expect(t, decode_limit_cache(transmute([]u8)raw, now, &out, context.allocator))
	out.present = true
	return
}

@(test)
limits_offsets_follow_injected_rules :: proc(t: ^testing.T) {
	raw :: `{"claude":{"observedAt":"2026-03-08T06:55:00Z","windows":[{"kind":"weekly","usedPercent":1,"resetsAt":"2026-03-08T07:05:00Z"}]}}`
	now := S.Instant{secs = unix("2026-03-08T06:55:00Z")}
	z := Zone{transition = unix("2026-03-08T07:00:00Z"), before = -18000, after = -14400, fail_at = min(i64)}
	host := Limits_Host{ctx = &z, offset = zone_offset}
	lim := decode(t, raw, now)
	localize_limits(&lim, host, now)
	reset := lim.providers[0].weekly.reset
	testing.expect_value(t, lim.now_offset, i32(-18000))
	testing.expect(t, reset.present && !reset.omit)
	testing.expect_value(t, reset.offset, i32(-14400))

	// Fall repeat and a non-hour offset use the rules at each instant.
	for c in ([2]Zone{{unix("2026-03-08T07:00:00Z"), -14400, -18000, min(i64)}, {unix("2026-03-08T07:00:00Z"), 20700, 20700, min(i64)}}) {
		zone := c
		lim = decode(t, raw, now)
		localize_limits(&lim, {ctx = &zone, offset = zone_offset}, now)
		testing.expect_value(t, lim.now_offset, zone.before)
		testing.expect_value(t, lim.providers[0].weekly.reset.offset, zone.after)
	}

	// A failed lookup omits the label and changes no value or status.
	for failed in ([2]i64{unix("2026-03-08T07:05:00Z"), now.secs}) {
		zone := z
		zone.fail_at = failed
		lim = decode(t, raw, now)
		localize_limits(&lim, {ctx = &zone, offset = zone_offset}, now)
		p := lim.providers[0]
		testing.expect(t, p.status == .Ok && p.weekly.present && p.weekly.reset.omit)
	}
	lim = decode(t, raw, now)
	localize_limits(&lim, {}, now)
	testing.expect(t, lim.providers[0].weekly.reset.omit)
}

@(test)
limits_reset_nanos_and_fallback :: proc(t: ^testing.T) {
	now := S.Instant{secs = unix("2026-12-19T08:13:00Z"), nanos = 500_000_000}
	expired := decode(t, `{"claude":{"observedAt":"2026-12-19T08:13:00Z","windows":[{"kind":"weekly","usedPercent":1,"resetsAt":"2026-12-19T08:13:00.5Z"}]}}`, now)
	testing.expect(t, expired.providers[0].status == .Stale)
	for stamp in ([2]string{"2026-12-19T08:13:00.500000001Z", "2026-12-19T08:13:00.999Z"}) {
		lim := decode(t, fmt.tprintf(`{{"claude":{{"observedAt":"2026-12-19T08:13:00Z","windows":[{{"kind":"weekly","usedPercent":1,"resetsAt":"%s"}}]}}}}`, stamp), now)
		testing.expect(t, lim.providers[0].status == .Ok)
	}
	bad := decode(t, `{"claude":{"observedAt":"2026-12-19T08:13:00.1234567890Z","windows":[{"kind":"weekly","usedPercent":1}]}}`, now)
	testing.expect(t, bad.providers[0].status == .Unavailable)

	testing.expect(t, S.quota_admissible(max(i64), max(i64)))
	testing.expect(t, !S.quota_admissible(max(i64), 0))
	testing.expect(t, limit_aged(min(i64), max(i64)))
	// An out-of-domain log reset keeps the value and drops only its label.
	lim: Limits
	testing.expect(t, merge_limit_log(&lim, {at = {secs = now.secs}, weekly = {present = true, used = 3, has_reset = true, reset = max(i64)}}, now))
	z := Zone{fail_at = min(i64)}
	localize_limits(&lim, {ctx = &z, offset = zone_offset}, now)
	testing.expect(t, lim.providers[1].weekly.present && lim.providers[1].weekly.reset.omit)
}

@(test)
limits_stale_boundaries_and_ties :: proc(t: ^testing.T) {
	now := S.Instant{secs = 1000}
	for at in ([2]i64{699, 700}) {
		lim: Limits
		testing.expect(t, merge_limit_log(&lim, {at = {secs = at}, weekly = {present = true, used = 1}}, now))
		testing.expect_value(t, lim.providers[1].status, Limit_Status.Stale if at == 699 else Limit_Status.Ok)
	}
	cache :: `{"codex":{"observedAt":"1970-01-01T00:16:00Z","windows":[{"kind":"weekly","usedPercent":83},{"kind":"fiveHour","usedPercent":5,"resetsAt":"1970-01-01T00:16:01Z"}],"credits":{"enabled":true,"balance":7}}}`
	lim := decode(t, cache, now)
	q := S.Codex_Quota{at = {secs = 960, nanos = 9}, weekly = {present = true, used = 64}}
	testing.expect(t, !merge_limit_log(&lim, q, now)) // equal second: cache
	q.at.secs = 961
	testing.expect(t, merge_limit_log(&lim, q, now))
	p := lim.providers[1]
	testing.expect(t, p.status == .Ok && p.weekly.used == 64 && !p.five_hour.present)
	testing.expect(t, p.credits.present && p.credits.balance == 7)
	// The same retained credit, now 301 seconds old, makes the result stale.
	later := S.Instant{secs = 960 + 301}
	lim = decode(t, cache, now)
	q.at.secs = later.secs
	testing.expect(t, merge_limit_log(&lim, q, later))
	testing.expect(t, lim.providers[1].status == .Stale)
}

@(private = "file")
quota_row :: proc(stamp: string, used: int) -> string {
	return fmt.tprintf("{{\"timestamp\":\"%s\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"info\":null,\"rate_limits\":{{\"primary\":{{\"window_minutes\":10080,\"used_percent\":%d}}}}}}}}\n", stamp, used)
}

@(test)
limits_future_log_rows_cold_and_incremental :: proc(t: ^testing.T) {
	dir := g1_dir(t, "limits-future")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/usage.jsonl", dir)
	g1_write(t, path, fmt.tprintf("%s%s", codex_head(), codex_line(80000)))
	// With N a minute past noon, the second row is one second too far ahead.
	g1_write(t, path, quota_row("2024-01-01T12:00:01Z", 10), true)
	g1_write(t, path, quota_row("2024-01-01T12:02:01Z", 20), true)
	cfg, err := parse([]string{"--state-dir", dir, "--codex", path}, context.allocator)
	if !testing.expect_value(t, err, Config_Error.None) {return}
	defer destroy_config(&cfg)
	warm, cold: Worker
	if !testing.expect(t, init_worker(&warm, &cfg, context.allocator)) {return}
	defer destroy_worker(&warm)
	if !testing.expect(t, init_worker(&cold, &cfg, context.allocator)) {return}
	defer destroy_worker(&cold)
	key := binding_key_for(&cfg, SRC_CODEX_BIT)

	first := run_job(t, &warm, 1, SRC_CODEX_BIT, .Daily, key, G1_NOON+60)
	// A failed run has no projection: return so the deferred cleanup still runs.
	if !testing.expect_value(t, first.outcome, Outcome.Ok) {return}
	testing.expect_value(t, first.projection.codex_quota.weekly.used, 10)
	// Nothing is appended: the deferred row becomes eligible at N+1.
	next := run_job(t, &warm, 2, SRC_CODEX_BIT, .Daily, key, G1_NOON+61)
	fresh := run_job(t, &cold, 1, SRC_CODEX_BIT, .Daily, key, G1_NOON+61)
	if !testing.expect_value(t, next.outcome, Outcome.Ok) {return}
	if !testing.expect_value(t, fresh.outcome, Outcome.Ok) {return}
	testing.expect_value(t, next.projection.codex_quota.weekly.used, 20)
	testing.expect_value(t, fresh.projection.codex_quota.weekly.used, 20)
	testing.expect_value(t, next.projection.limits.providers[1].weekly.used, 20)
	testing.expect_value(t, next.projection.spend, first.projection.spend)

	// Both directions on the scanner, where an earlier clock is not refused: an
	// unchanged file is read again only when its eligible quota rows change.
	scanner: S.Scanner
	if !testing.expect_value(t, S.init(&scanner, S.default_limits(), context.allocator), S.Error.None) {return}
	defer S.destroy(&scanner)
	Step :: struct {
		now:  i64,
		used: f64,
		scan: S.ScanStep,
	}
	for c in ([5]Step{
		{G1_NOON+61, 20, .Rescan},
		{G1_NOON+59, 10, .Rescan}, // the retained row is now too far ahead
		{G1_NOON+59, 10, .Reuse},
		{G1_NOON+61, 20, .Rescan}, // the deferred row is eligible again
		{G1_NOON+61, 20, .Reuse},
	}) {
		S.set_quota_now(&scanner, c.now)
		serr := S.refresh(&scanner, []S.Location{{path = path, source = .Codex}}, {zone_id = "UTC"})
		if !testing.expect_value(t, serr, S.Error.None) {return}
		view, verr := S.view(&scanner)
		if !testing.expect_value(t, verr, S.Error.None) {return}
		testing.expect_value(t, S.codex_quota(&scanner).weekly.used, c.used)
		testing.expect_value(t, view.reports[0].step, c.scan)
	}
}

@(test)
limits_read_refusals :: proc(t: ^testing.T) {
	dir := g1_dir(t, "limits-refusals")
	defer os.remove_all(dir)
	doc :: `{"claude":{"observedAt":"2026-12-19T08:13:00Z","windows":[{"kind":"weekly","usedPercent":1}]}}`
	good := fmt.tprintf("%s/rate-limits.json", dir)
	link := fmt.tprintf("%s/link.json", dir)
	big := fmt.tprintf("%s/big.json", dir)
	empty := fmt.tprintf("%s/empty.json", dir)
	g1_write(t, good, doc)
	testing.expect(t, os.symlink(good, link) == nil)
	pad := strings.repeat(" ", LIMIT_FILE_MAX, context.temp_allocator)
	g1_write(t, big, strings.concatenate({doc, pad}, context.temp_allocator))
	g1_write(t, empty, "")
	now := S.Instant{secs = unix("2026-12-19T08:13:00Z")}
	read :: proc(path: string, explicit: bool, now: S.Instant, host: Limits_Host = {}) -> Limits {
		cfg: Config
		cfg.rate_limits = path
		cfg.limits_explicit = explicit
		return stage_limits(&cfg, host, now, {}, context.allocator)
	}
	testing.expect(t, read(good, true, now).present)
	testing.expect(t, !read(good, false, now).present) // readable implicit decoy
	for path in ([4]string{link, big, empty, fmt.tprintf("%s/missing.json", dir)}) {
		testing.expect(t, !read(path, true, now).present)
	}
	refuse :: proc(ctx: rawptr, path: string, allocator: mem.Allocator) -> bool {
		(^int)(ctx)^ += 1
		return false
	}
	asked := 0
	testing.expect(t, !read(good, true, now, {ctx = &asked, approve = refuse}).present)
	testing.expect_value(t, asked, 1)
}

@(private = "file")
Budget :: struct {
	left, live: int,
	backing:    mem.Allocator,
}

@(private = "file")
budget_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	b := (^Budget)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if b.left <= 0 {return nil, .Out_Of_Memory}
		b.left -= 1
		b.live += 1
	case .Free:
		if old != nil {b.live -= 1}
	}
	return b.backing.procedure(b.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
limits_allocation_failures :: proc(t: ^testing.T) {
	dir := g1_dir(t, "limits-oom")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/rate-limits.json", dir)
	g1_write(t, path, `{"claude":{"observedAt":"2026-12-19T08:13:00Z","windows":[{"kind":"weekly","usedPercent":1}]}}`)
	cfg: Config
	cfg.rate_limits = path
	cfg.limits_explicit = true
	now := S.Instant{secs = unix("2026-12-19T08:13:00Z")}
	// Path copy, file bytes and parse block.
	for left in 0 ..= 3 {
		b := Budget{left = left, backing = context.allocator}
		lim := stage_limits(&cfg, {}, now, {}, {procedure = budget_alloc, data = &b})
		testing.expect_value(t, lim.present, left == 3)
		testing.expect_value(t, b.live, 0)
	}
}
