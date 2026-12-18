package dashboard_surface

// Pure, allocation-free resident dashboard surface policy. See design.md.
// No Gekko, platform, model or replay imports: the resident host decodes a
// verified Gekko Appearance into a Sample (named fields only) and feeds it
// here; this package decides the straight-alpha clear for one draw.

Page :: enum u8 {
	Dashboard,
	Settings,
}

Sample :: enum u8 {
	Invalid,
	Blur,
	Reduced,
	Unsupported,
}

State :: struct {
	last: Sample,
}

Plan :: struct {
	ok:        bool,
	next:      State,
	page:      Page,
	alpha_pct: u8,
}

DASHBOARD_RGB :: [3]f32{0.965, 0.969, 0.976}
SETTINGS_RGB :: [3]f32{0.07, 0.08, 0.10}

page_valid :: proc(p: Page) -> bool {
	return p == .Dashboard || p == .Settings
}

sample_valid :: proc(s: Sample) -> bool {
	return s == .Invalid || s == .Blur || s == .Reduced || s == .Unsupported
}

@(private)
allowed :: proc(prev, s: Sample) -> bool {
	switch prev {
	case .Invalid:
		return s == .Blur || s == .Reduced || s == .Unsupported
	case .Blur:
		return s == .Blur || s == .Reduced
	case .Reduced:
		return s == .Reduced
	case .Unsupported:
		return s == .Unsupported
	}
	return false
}

@(private)
alpha_of :: proc(s: Sample, p: Page) -> u8 {
	switch s {
	case .Blur:
		return 82 if p == .Dashboard else 88
	case .Reduced, .Unsupported:
		return 100
	case .Invalid:
	}
	return 0
}

// Pure candidate decision, no writes. Out-of-range enum values and any
// transition outside the table reject with ok=false, the previous state
// unchanged and the zero alpha sentinel, never to be submitted.
decide :: proc(previous: State, sample: Sample, page: Page) -> Plan {
	if !page_valid(page) || !sample_valid(previous.last) || !sample_valid(sample) {
		return Plan{ok = false, next = previous, page = page, alpha_pct = 0}
	}
	if !allowed(previous.last, sample) {
		return Plan{ok = false, next = previous, page = page, alpha_pct = 0}
	}
	return Plan{
		ok = true,
		next = State{last = sample},
		page = page,
		alpha_pct = alpha_of(sample, page),
	}
}

// Straight-alpha clear for an accepted plan. Rejected or inconsistent
// plans return the zero sentinel and are never submitted.
straight :: proc(plan: Plan) -> [4]f32 {
	if !plan.ok || !page_valid(plan.page) || plan.alpha_pct > 100 {
		return {}
	}
	rgb := DASHBOARD_RGB if plan.page == .Dashboard else SETTINGS_RGB
	return {rgb[0], rgb[1], rgb[2], f32(plan.alpha_pct) / 100}
}
