package gauge_app

Quota_Source :: enum u8 { None, Cache, Log }

// Both clocks are whole UTC seconds. Reject times more than a minute
// ahead. Wide arithmetic keeps the boundary defined even at max(i64).
quota_pick :: proc(now: i64, cached: bool, cache_at: i64, logged: bool, log_at: i64) -> Quota_Source {
	cutoff := i128(now)+60
	has_cache := cached && i128(cache_at) <= cutoff
	has_log := logged && i128(log_at) <= cutoff
	if has_log && (!has_cache || log_at > cache_at) {return .Log}
	if has_cache {return .Cache}
	return .None
}
