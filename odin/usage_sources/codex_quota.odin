package usage_sources

import "core:math"
import "core:strconv"

// A token_count observation is independent of the billable token deltas.
// Keep only scalars so file-state copies never borrow scanner scratch.
Quota_Window :: struct {
	present: bool,
	used: f64,
	has_reset: bool,
	reset: i64,
}

Codex_Quota :: struct {
	at: Instant,
	weekly, five_hour: Quota_Window,
}

quota_present :: proc(q: Codex_Quota) -> bool {
	return q.weekly.present || q.five_hour.present
}

keep_latest_quota :: proc(best: ^Codex_Quota, q: Codex_Quota) {
	if !quota_present(q) {return}
	if !quota_present(best^) || q.at.secs > best.at.secs ||
	   q.at.secs == best.at.secs && q.at.nanos >= best.at.nanos {best^ = q}
}

// Rows up to a minute ahead of the refresh clock are eligible. Wide
// arithmetic keeps the boundary defined at max(i64).
quota_admissible :: proc(at, now: i64) -> bool {
	return i128(at) <= i128(now)+60
}

// set_quota_now fixes the clock for the next refresh.
set_quota_now :: proc(s: ^Scanner, now: i64) {
	s.quota_bounded = true
	s.quota_now = now
}

// Filter before reducing, so a future row never hides an eligible one.
@(private)
admit_quota :: proc(s: ^Scanner, f: ^file_state, q: Codex_Quota) {
	if !quota_present(q) {return}
	if s.quota_bounded && !quota_admissible(q.at.secs, s.quota_now) {
		if !f.quota_deferred || q.at.secs < f.quota_deferred_at {
			f.quota_deferred = true
			f.quota_deferred_at = q.at.secs
		}
		return
	}
	keep_latest_quota(&f.quota, q)
}

// Only published files count. Deleted, disabled or rolled-back inputs cannot
// keep a quota alive independently of their usage snapshot.
codex_quota :: proc(s: ^Scanner) -> (best: Codex_Quota) {
	if !s.initialized || !s.has_snapshot {return}
	for &f in s.current.files {keep_latest_quota(&best,f.quota)}
	return
}

@(private)
decode_quota :: proc(payload: string, at: Instant, keys: []u8, depth: int) -> (q: Codex_Quota) {
	slot: [1]Field_Slot
	names := [1]string{"rate_limits"}
	if !json_extract_fields(payload,names[:],slot[:],keys,depth) {return}
	return decode_quota_limits(slot[0],at,keys,depth)
}

// rate_limits already extracted from a validated payload: one walk of the
// limits object finds both windows and one walk per window finds its fields.
@(private)
decode_quota_limits :: proc(limits_slot: Field_Slot, at: Instant, keys: []u8, depth: int) -> (q: Codex_Quota) {
	limits,found,valid := slot_get(limits_slot)
	if !valid || !found || !json_is_object(limits) {return}
	win_keys := [2]string{"primary","secondary"}
	win_slots: [2]Field_Slot
	if !json_extract_fields(limits,win_keys[:],win_slots[:],keys,depth) {return}
	for i in 0..<2 {
		w,present,ok := slot_get(win_slots[i])
		if !ok || !present || !json_is_object(w) {continue}
		field_names := [4]string{"window_minutes","used_percent","resets_at","resets_in_seconds"}
		f: [4]Field_Slot
		if !json_extract_fields(w,field_names[:],f[:],keys,depth) {continue}
		span,has_span,span_ok := slot_get(f[0])
		raw,has_used,used_ok := slot_get(f[1])
		if !has_span || !span_ok || !has_used || !used_ok {continue}
		minutes,integer := json_unsigned_integer(span)
		if !integer || minutes != 300 && minutes != 10080 {continue}
		n: int
		used,number := strconv.parse_f64(raw,&n)
		if !number || n != len(raw) || math.is_nan(used) || math.is_inf(used) || used < 0 {continue}
		slot := &q.weekly if minutes == 10080 else &q.five_hour
		if slot.present {return {}}
		slot^ = {present=true,used=min(used,100)}
		reset,has_reset,reset_ok := slot_get(f[2])
		if has_reset && reset_ok {slot.reset,slot.has_reset = json_signed_integer(reset)}
		if !slot.has_reset {
			rel,has_rel,rel_ok := slot_get(f[3])
			if has_rel && rel_ok {
				seconds,parsed := json_signed_integer(rel)
				if parsed && seconds >= 0 && at.secs <= max(i64)-seconds {
					slot.reset,slot.has_reset = at.secs+seconds,true
				}
			}
		}
		q.at = at
	}
	return
}
