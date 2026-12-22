package gauge_app

// Settings patch validation: all-or-none. A patch names edited fields only;
// validation runs against the latest applied settings plus immutable config
// facts (configured source kinds) before anything commits.

Patch :: struct {
	has_budget:   bool,
	budget_cents: u64, // meaningful when budget_set below
	budget_set:   bool,
	budget_clear: bool,
	cycle_set:    bool,
	cycle:        Cycle_Kind,
	refresh_set:  bool,
	refresh_secs: u32,
	menu_set: bool,
	menu_mask: u32,
	pie_set:      bool,
	pie_mask:     u32,
	ratio_set:    bool,
	ratio_mask:   u32,
	show_cost_set: bool,
	show_cost:    bool,
	cost_only_set: bool,
	cost_only:    bool,
	enabled_set:  bool,
	enabled_mask: u32,
	login_set:    bool,
	login:        Launch_Login,
}

Patch_Error :: enum u8 { None, Budget, Interval, Sources, Login }

validate_patch :: proc(p: Patch, configured: u32) -> Patch_Error {
	// budget_set && budget_clear is the legitimate "clear the budget"
	// patch (blank panel field); it is valid only with zero cents.
	if p.budget_clear && !p.budget_set { return .Budget }
	if p.budget_set && p.budget_clear {
		if p.budget_cents != 0 { return .Budget }
	}
	if p.budget_set && !p.budget_clear {
		if p.budget_cents < 1 || p.budget_cents > 99_999_999 { return .Budget }
	}
	if p.refresh_set && (p.refresh_secs < 1 || p.refresh_secs > 3600) { return .Interval }
	if p.enabled_set {
		enabled := p.enabled_mask & configured
		if enabled == 0 { return .Sources }
	}
	return .None
}

// Applies a validated patch atomically; masks normalized. Returns false and
// leaves `s` untouched when validation fails.
apply_patch :: proc(s: ^Settings, p: Patch, configured: u32) -> (Patch_Error, bool) {
	if e := validate_patch(p, configured); e != .None { return e, false }
	next := s^
	if p.budget_set {
		next.has_budget = !p.budget_clear
		next.budget_cents = 0 if p.budget_clear else p.budget_cents
	}
	if p.cycle_set { next.cycle = p.cycle }
	if p.refresh_set { next.refresh_secs = p.refresh_secs }
	if p.menu_set { next.menu_mask = p.menu_mask & VENDOR_MENU_MASK }
	if p.pie_set { next.pie_mask = normalize_pie_mask(p.pie_mask) }
	if p.ratio_set { next.ratio_mask = normalize_ratio_mask(p.ratio_mask) }
	if p.show_cost_set { next.show_cost = p.show_cost }
	if p.cost_only_set { next.cost_only = p.cost_only }
	if p.enabled_set { next.enabled_mask = p.enabled_mask & configured & SRC_ALL_BITS }
	if p.login_set { next.login = p.login }
	s^ = next
	return .None, true
}

// Whether applying `next` on top of `cur` changes query inputs (data), as
// opposed to presentation only. Query fields: budget, cycle, enabled sources.
patch_changes_query :: proc(cur: Settings, p: Patch, configured: u32 = SRC_ALL_BITS) -> bool {
	if p.budget_set {
		if p.budget_clear && cur.has_budget { return true }
		if !p.budget_clear && (!cur.has_budget || cur.budget_cents != p.budget_cents) { return true }
	}
	if p.cycle_set && p.cycle != cur.cycle { return true }
	cfg := configured & SRC_ALL_BITS
	if p.enabled_set && (p.enabled_mask & cfg) != (cur.enabled_mask & cfg) { return true }
	return false
}
