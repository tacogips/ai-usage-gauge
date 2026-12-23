#+test
#+build darwin
package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import tm "../../tray_model"
import gauge ".."

// Synthetic New York spring transition at 2026-03-08 07:00Z.
spring_offset :: proc(ctx: rawptr, secs: i64) -> (i32, bool) {
	transition := (^i64)(ctx)^
	return -18000 if secs < transition else -14400, true
}

// The public tray projection of one staged refresh: local reset label, status
// suffixes and no private input text on any published surface.
@(test)
limits_public_projections :: proc(t: ^testing.T) {
	dir, dir_err := os.make_directory_temp("", "gauge-limits-public-*", context.temp_allocator)
	if !testing.expect(t, dir_err == nil) {return}
	defer os.remove_all(dir)
	path := strings.concatenate({dir, "/SENTINEL-PATH.json"}, context.temp_allocator)
	doc := `{"claude":{"observedAt":"2026-03-08T06:55:00Z","account":"SENTINEL-ACCOUNT","windows":[{"kind":"fiveHour","usedPercent":40,"resetsAt":"2026-03-08T07:05:00Z"}]},"gemini":{"observedAt":"SENTINEL-STAMP"}}`
	if !testing.expect(t, os.write_entire_file(path, transmute([]u8)doc) == nil) {return}

	at, _ := time.rfc3339_to_time_utc("2026-03-08T06:55:00Z")
	transition, _ := time.rfc3339_to_time_utc("2026-03-08T07:00:00Z")
	switch_at := time.time_to_unix(transition)
	c := make_ctx(t)
	defer free_ctx(c)
	c.cfg.rate_limits = path
	c.cfg.limits_explicit = true
	// Seed the cache the reader would publish, at a fixed clock and zone.
	c.cached_limits = limits_read(c)
	c.worker.fixed_now, c.worker.fixed_secs = true, time.time_to_unix(at)
	c.zone = {ctx = &switch_at, offset = spring_offset}
	proj := new(gauge.Projection)
	defer free(proj)
	proj.now_secs = time.time_to_unix(at)
	c.state.status = .Ready
	c.state.has_projection = true
	c.state.last_projection = proj
	c.state.settings.menu_mask = VENDORS
	if !testing.expect(t, build_snapshot(c, 0, 1)) {return}
	defer bank_free(&c.banks[0], c.allocator)
	inp := c.banks[0].snap.tray
	if !testing.expect(t, inp.response_present && len(inp.providers) == 5) {return}
	testing.expect_value(t, inp.now_offset, i32(-18000))
	testing.expect_value(t, inp.providers[0].five_hour.reset.offset, i32(-14400))
	for item in inp.providers[1:] {
		testing.expect(t, item.status == .Unavailable && !item.weekly.present && !item.five_hour.present && !item.credits.present)
	}

	m := new(tm.Model)
	defer free(m)
	scratch, err := mem.make_aligned([]u8, tm.SCRATCH_BYTES, tm.SCRATCH_ALIGN)
	if !testing.expect(t, err == nil) {return}
	defer delete(scratch)
	if !testing.expect_value(t, tm.init(m, 1), tm.Error.None) {return}
	e, _ := tm.update(m, &inp, scratch)
	v, ve := tm.view(m)
	if !testing.expect(t, e == .None && ve == .None) {return}

	reset, unavailable := false, false
	for entry in v.entries {
		reset = reset || strings.contains(entry.label, "Reset: 03:05 (10m)")
		unavailable = unavailable || strings.contains(entry.label, "— Unavailable")
		testing.expect(t, !strings.contains(entry.label, "SENTINEL"))
	}
	testing.expect(t, reset)
	testing.expect(t, unavailable)
	for text in ([3]string{v.title, v.tooltip, v.diagnostics}) {
		testing.expect(t, !strings.contains(text, "SENTINEL"))
	}
}
