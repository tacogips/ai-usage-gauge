#+build darwin
package main

import "core:encoding/json"
import "core:math"
import "core:strings"
import "core:time"
import p "core:sys/posix"
import tm "../../tray_model"

limit_number :: proc(v: json.Value) -> tm.OptF64 {
	n, ok := v.(f64)
	if !ok || math.is_nan(n) || math.is_inf(n) || n < 0 {return {}}
	return {true, n}
}

limit_stamp :: proc(v: json.Value) -> (i64, bool) {
	stamp, ok := v.(string)
	if !ok || len(stamp) < 20 || len(stamp) > 40 {return 0, false}
	// The pinned core parser accepts exactly two fractional digits.
	// Reset and freshness comparisons only use seconds.
	buf: [40]u8
	if stamp[19] == '.' {
		i := 20
		for i < len(stamp) && stamp[i] >= '0' && stamp[i] <= '9' {i += 1}
		if i == 20 || i > 29 || i == len(stamp) {return 0, false}
		copy(buf[:19], stamp[:19])
		n := copy(buf[19:], stamp[i:])
		stamp = string(buf[:19+n])
	}
	t, consumed := time.rfc3339_to_time_utc(stamp)
	return time.time_to_unix(t), consumed == len(stamp)
}

// Observations are a cache, never estimates derived from token cost. Keep
// the five slots stable even when a provider has no current observation.
decode_limits :: proc(data: []u8, now: i64, out: ^[5]tm.Provider) -> bool {
	doc, err := json.parse(data, .JSON)
	if err != nil {return false}
	defer json.destroy_value(doc)
	root, ok := doc.(json.Object)
	if !ok {return false}
	for name, i in ([5]string{"claude","codex","gemini","kiro","muse"}) {
		item := &out[i]
		item^ = {key = tm.ProviderKey(i), status = .Unavailable}
		obj, found := root[name].(json.Object)
		if !found {continue}
		at, valid := limit_stamp(obj["observedAt"])
		if !valid || at > now+60 {continue}
		item.status = .Stale if now-at > 300 else .Ok
		windows, _ := obj["windows"].(json.Array)
		for entry in windows {
			w, is_obj := entry.(json.Object)
			if !is_obj {continue}
			kind, _ := w["kind"].(string)
			if kind != "weekly" && kind != "fiveHour" {continue}
			slot := &item.weekly if kind == "weekly" else &item.five_hour
			if slot.present {return false}
			remaining := limit_number(w["remainingPercent"])
			used := limit_number(w["usedPercent"])
			if remaining.value > 100 || used.value > 100 {continue}
			if !remaining.present && used.present {remaining = {true, 100-used.value}}
			if !remaining.present {continue}
			if !used.present {used = {true, 100-remaining.value}}
			slot^ = {present = true, remaining = remaining, used = used}
			if reset, rok := limit_stamp(w["resetsAt"]); rok {
				slot.reset.present = true
				slot.reset.at.secs = reset
				if reset <= now {item.status = .Stale}
			}
		}
		if credits, has := obj["credits"].(json.Object); has {
			enabled, _ := credits["enabled"].(bool)
			item.credits = {present = true, enabled = enabled, used = limit_number(credits["usedPercent"]), balance = limit_number(credits["balance"])}
		}
	}
	return true
}

load_limits :: proc(c: ^Ctx, b: ^Bank, now: i64) {
	b.snap.tray.response_present = false
	b.snap.tray.providers = nil
	// Keep provider slots visible while offline without manufacturing a
	// successful tray response or presenting missing data as zero.
	subs := &b.snap.source.subscriptions
	subs.count = len(b.providers)
	for i in 0..<subs.count {
		subs.items[i] = {u8(i),-1,-1,true}
	}
	file := c.cfg.rate_limits
	if file == "" {return}
	name := strings.clone_to_cstring(file, c.allocator)
	defer delete(name, c.allocator)
	fd := p.open(name, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 {return}
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK || !p.S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > 65536 {return}
	buf, err := make([]u8, int(st.st_size), c.allocator)
	if err != nil {return}
	defer delete(buf, c.allocator)
	n := 0
	for n < len(buf) {
		count := p.read(fd, raw_data(buf[n:]), uint(len(buf)) - uint(n))
		if count <= 0 {return}
		n += int(count)
	}
	if decode_limits(buf, now, &b.providers) {
		subs^ = {} // resident_app derives these from the accepted response
		b.snap.tray.providers = b.providers[:]
		b.snap.tray.response_present = true
	}
}
