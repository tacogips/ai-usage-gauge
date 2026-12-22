package gauge_app

// Committed preferences record "settings-v1": exactly ten bytes, no paths,
// account, login, draft or worker data. Pure validation, encoding and restore;
// the Darwin host owns I/O. Encode validates before narrowing and decode fills
// a temporary, so a malformed record never partially applies.
//
//   0 version(1) | 1 show_cost 0/1 | 2 cycle 0/1 | 3 enabled bits (nonzero)
//   4-5 refresh secs LE 1..3600 | 6-9 budget cents LE, 0 absent or 1..99_999_999

PREFS_LEN :: 10
PREFS_VERSION :: 1

Prefs_Error :: enum u8 { None, Length, Version, Show_Cost, Cycle, Sources, Refresh, Budget }

encode_prefs :: proc(s: Settings) -> (buf: [PREFS_LEN]u8, err: Prefs_Error) {
	if s.refresh_secs < 1 || s.refresh_secs > 3600 { return {}, .Refresh }
	if s.enabled_mask == 0 || s.enabled_mask &~ u32(SRC_ALL_BITS) != 0 { return {}, .Sources }
	if s.has_budget && (s.budget_cents < 1 || s.budget_cents > 99_999_999) { return {}, .Budget }
	if !s.has_budget && s.budget_cents != 0 { return {}, .Budget }
	if s.cycle != .Daily && s.cycle != .Weekly { return {}, .Cycle }
	cents := u32(s.budget_cents)
	buf = {PREFS_VERSION, u8(s.show_cost), u8(s.cycle), u8(s.enabled_mask),
		u8(s.refresh_secs), u8(s.refresh_secs >> 8),
		u8(cents), u8(cents >> 8), u8(cents >> 16), u8(cents >> 24)}
	return buf, .None
}

// decode_prefs replaces only the record's fields of `s`, and only when the
// whole record is valid.
decode_prefs :: proc(buf: []u8, s: ^Settings) -> Prefs_Error {
	if len(buf) != PREFS_LEN { return .Length }
	if buf[0] != PREFS_VERSION { return .Version }
	if buf[1] > 1 { return .Show_Cost }
	if buf[2] > 1 { return .Cycle }
	if buf[3] == 0 || u32(buf[3]) &~ u32(SRC_ALL_BITS) != 0 { return .Sources }
	refresh := u32(buf[4]) | u32(buf[5]) << 8
	if refresh < 1 || refresh > 3600 { return .Refresh }
	cents := u32(buf[6]) | u32(buf[7]) << 8 | u32(buf[8]) << 16 | u32(buf[9]) << 24
	if cents > 99_999_999 { return .Budget }
	next := s^
	next.show_cost = buf[1] == 1
	next.cycle = Cycle_Kind(buf[2])
	next.enabled_mask = u32(buf[3])
	next.refresh_secs = refresh
	next.has_budget = cents != 0
	next.budget_cents = u64(cents)
	s^ = next
	return .None
}

// Explicit command-line values that outrank saved preferences for this launch.
Overrides :: struct {
	has_refresh:  bool,
	refresh_secs: u32,
	has_budget:   bool,
	budget_cents: u64,
}

// live_from_saved derives the running settings: saved enabled bits are
// intersected with the configured sources (all configured when nothing
// remains), then only the supplied overrides are overlaid. `saved` is not
// modified, so its bits survive until an explicit source edit.
live_from_saved :: proc(saved: Settings, configured: u32, o: Overrides) -> Settings {
	live := saved
	live.enabled_mask = saved.enabled_mask & configured & SRC_ALL_BITS
	if live.enabled_mask == 0 { live.enabled_mask = configured & SRC_ALL_BITS }
	if o.has_refresh { live.refresh_secs = o.refresh_secs }
	if o.has_budget { live.has_budget = true; live.budget_cents = o.budget_cents }
	return live
}

// enable_newly_configured auto-enables source kinds that became configured
// (added = new & ~old) while keeping previously configured, disabled kinds
// off. Pure: the 10-byte settings-v1 wire format is unchanged.
enable_newly_configured :: proc(saved: Settings, old_configured, new_configured: u32) -> Settings {
	next := saved
	added := (new_configured &~ old_configured) & SRC_ALL_BITS
	if added != 0 { next.enabled_mask = (saved.enabled_mask | added) & SRC_ALL_BITS }
	return next
}
