#+build darwin
package main

import "core:encoding/json"
import "core:math"
import "core:strings"
import "core:time"
import p "core:sys/posix"
import gauge ".."
import tm "../../tray_model"
import ob "../onboarding"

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
decode_limits :: proc(data: []u8, now: i64, out: ^[5]tm.Provider, codex_at: ^i64 = nil) -> bool {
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
		if !valid || gauge.quota_pick(now,true,at,false,0) != .Cache {continue}
		if item.key == .Codex && codex_at != nil {codex_at^ = at}
		item.status = .Stale if i128(now)-i128(at) > 300 else .Ok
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
			used := limit_number(credits["usedPercent"])
			spent,cap := limit_number(credits["used"]),limit_number(credits["limit"])
			if !used.present && spent.present && cap.present && cap.value > 0 {
				used = {true,100*(spent.value/cap.value)}
			}
			if used.value > 100 {used = {}}
			item.credits = {present = true, enabled = enabled, used = used, balance = limit_number(credits["balance"])}
			if reset,parsed := limit_stamp(credits["resetsAt"]); parsed {
				item.credits.reset.present = true
				item.credits.reset.at.secs = reset
				if reset <= now && enabled {item.status = .Stale}
			}
		}
	}
	return true
}

load_limits :: proc(c: ^Ctx, b: ^Bank, now: i64) {
	b.codex_observed = 0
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
	// Only an explicitly supplied or approved file may be read; the parser's
	// synthesized default path never authorizes a read.
	if file == "" || !c.cfg.limits_explicit {return}
	// Automatic sessions check the approved file again right before opening it.
	if c.automatic && ob.recheck_limits(c.session, file, c.allocator) != .None {return}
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
	if decode_limits(buf, now, &b.providers,&b.codex_observed) {
		subs^ = {} // resident_app derives these from the accepted response
		b.snap.tray.providers = b.providers[:]
		b.snap.tray.response_present = true
	}
}

// Prefer one complete observation. Never combine windows from different
// observation times, or carry a provider over from a reused snapshot bank.
merge_codex :: proc(b: ^Bank, q: gauge.Codex_Quota, now: i64) {
	p := &b.providers[int(tm.ProviderKey.Codex)]
	cached := b.snap.tray.response_present && (p.weekly.present || p.five_hour.present)
	if gauge.quota_pick(now,cached,b.codex_observed,q.weekly.present || q.five_hour.present,q.at.secs) != .Log {return}
	if !b.snap.tray.response_present {
		for &p,i in b.providers {p = {key=tm.ProviderKey(i),status=.Unavailable}}
		b.snap.source.subscriptions = {}
		b.snap.tray.providers = b.providers[:]
		b.snap.tray.response_present = true
	}
	// The log supplies subscription windows only. Preserve the independent
	// cache balance and its stale warning when replacing those windows.
	credits := p.credits
	stale := i128(now)-i128(q.at.secs) > 300 || credits.enabled && p.status == .Stale
	p^ = {key=.Codex,credits=credits,status=.Stale if stale else .Ok}
	b.codex_observed = q.at.secs
	for w,i in ([2]type_of(q.weekly){q.weekly,q.five_hour}) {
		if !w.present {continue}
		slot := &p.weekly if i == 0 else &p.five_hour
		slot^ = {present=true,used={true,w.used},remaining={true,100-w.used}}
		if w.has_reset {
			slot.reset.present = true
			slot.reset.at.secs = w.reset
			if w.reset <= now {p.status = .Stale}
		}
	}
}
