package usage_snapshot

import S "../usage_sources"
import W "windows"

// Immutable snapshot publication over scanner winner views (design.md I1-I4).
// One headless package: host owns scanners, discovery, clock, zone data and
// scheduling. No file, network, persistence, ambient time or UI access here.

Error :: enum u8 {
	None,
	InvalidState,
	InvalidLimits,
	InvalidInput,
	InvalidRate,
	InvalidDecimal,
	InvalidTimestamp,
	InvalidCalendar,
	UnsupportedDate,
	MissingBoundary,
	InvalidBucket,
	InvalidCycle,
	TokenOverflow,
	CostOverflow,
	InexactCost,
	DivisionByZero,
	LimitExceeded,
	AllocationFailure,
	Cancelled,
	NoSnapshot,
	StaleTicket,
	NoData,
	Overflow,
}

Limits :: struct {
	max_machines:            u64,
	max_reports:             u64,
	max_events:              u64,
	max_selector_entries:    u64,
	max_rates:               u64,
	max_days:                u64,
	max_offset_segments:     u64,
	max_text_bytes:          u64,
	max_borrowed_text_bytes: u64,
	max_pending_bytes:       u64,
	max_bank_bytes:          u64,
	max_scratch_bytes:       u64,
}

default_limits :: proc() -> Limits {
	return Limits{
		max_machines = 64,
		max_reports = 4096,
		max_events = 65536,
		max_selector_entries = 4096,
		max_rates = 4096,
		max_days = 36600,
		max_offset_segments = 1024,
		max_text_bytes = 4096,
		max_borrowed_text_bytes = 64 * 1024 * 1024,
		max_pending_bytes = 16 * 1024 * 1024,
		max_bank_bytes = 256 * 1024 * 1024,
		max_scratch_bytes = 256 * 1024 * 1024,
	}
}

Disposition :: enum u8 { Current, Historical }
InputStatus :: enum u8 { Fresh, Stale, Missing }
CoverageQuality :: enum u8 { Exact, Partial, Unavailable }

// Reason bits carried on machine rows, summaries and blocks.
Reason_Stale :: u32(1 << 0)
Reason_MissingInput :: u32(1 << 1)
Reason_NotAdmitted :: u32(1 << 2)
Reason_IncompleteCoverage :: u32(1 << 3)
Reason_Malformed :: u32(1 << 4)
Reason_Oversized :: u32(1 << 5)
Reason_MissingContext :: u32(1 << 6)
Reason_Pending :: u32(1 << 7)
Reason_Discarding :: u32(1 << 8)
Reason_Unpriced :: u32(1 << 9)
Reason_Estimated :: u32(1 << 10)
Reason_InvalidSplit :: u32(1 << 11)
Reason_BlankSession :: u32(1 << 12)
Reason_UncertainBlockPrefix :: u32(1 << 13)
Reason_Excluded :: u32(1 << 14)

// Source bits for Binding.sources_mask.
SRC_CLAUDE :: u32(1 << 0)
SRC_CODEX :: u32(1 << 1)
SRC_ANTIGRAVITY :: u32(1 << 2)
SRC_ALL :: u32(SRC_CLAUDE | SRC_CODEX | SRC_ANTIGRAVITY)

source_bit :: proc(s: S.Source) -> u32 {
	switch s {
	case .Claude: return SRC_CLAUDE
	case .Codex: return SRC_CODEX
	case .Antigravity: return SRC_ANTIGRAVITY
	}
	return 0
}

provider_of :: proc(s: S.Source) -> string {
	switch s {
	case .Claude: return "claude"
	case .Codex: return "codex"
	case .Antigravity: return "agy"
	}
	return "unknown"
}

// Rates are nonnegative integer picodollars per token (1 USD = 10^12 pico).
// Explicit zero differs from absent for every optional lane.
RateEntry :: struct {
	model:              string, // normalized ASCII-lowercase key, unique
	input:              u64,
	output:             u64,
	has_read:           bool,
	read:               u64,
	has_5m:             bool,
	five:               u64,
	has_1h:             bool,
	oneh:               u64,
	has_upper_input:    bool,
	upper_input:        u64,
	has_upper_output:   bool,
	upper_output:       u64,
	has_upper_read:     bool,
	upper_read:         u64,
	has_upper_creation: bool,
	upper_creation:     u64,
}

RateBook :: struct {
	revision: u64, // positive
	entries:  []RateEntry,
}

Binding :: struct {
	machine:      string, // unique, nonempty
	epoch:        u64, // nonzero
	sources_mask: u32,
	coverage:     S.Coverage,
}

// Optional projection sections. The zero value of Request.sections means
// ALL sections (existing callers are unaffected); a non-empty mask builds
// only the named sections plus the mandatory machine rows, totals and
// summaries.
Section_Flag :: enum u8 {
	Daily,
	Sessions,
	Hourly,
	Six_Hour,
	Blocks,
	Budget,
	Details,
}

Section_Mask :: bit_set[Section_Flag;u16]

ALL_SECTIONS :: Section_Mask{.Daily, .Sessions, .Hourly, .Six_Hour, .Blocks, .Budget, .Details}

Request :: struct {
	now:           W.Instant,
	cycle:         W.Cycle,
	has_budget:    bool,
	budget:        W.Decimal, // positive USD when present
	sel_start:     W.Instant,
	sel_end:       W.Instant,
	zone_id:       string,
	zone_revision: u64,
	days:          []W.DayBoundary,
	offsets:       []W.OffsetSegment,
	rates:         RateBook,
	disposition:   Disposition,
	bindings:      []Binding,
	selectors:     []W.MachineSelector,
	sections:      Section_Mask, // {} == ALL_SECTIONS
}

Ticket :: struct {
	serial: u64,
}

Input :: struct {
	machine:           string,
	epoch:             u64,
	status:            InputStatus,
	observed_through:  S.Instant,
	has_observed:      bool,
	view:              S.View, // Fresh/Stale only; Missing carries no rows
}

Totals :: struct {
	events:       u64,
	input:        u64,
	output:       u64,
	creation:     u64,
	read:         u64,
	total_tokens: u64,
	unpriced:     u64,
	estimated:    u64,
	cost:         W.Decimal,
	has_cost:     bool,
}

MachineRow :: struct {
	machine:          string,
	epoch:            u64,
	generation:       u64,
	has_generation:   bool,
	status:           InputStatus,
	has_input:        bool, // a Fresh/Stale input was supplied
	included:         bool, // required and admitted
	required:         bool,
	observed_through: W.Instant,
	has_observed:     bool,
	since:            W.Instant,
	has_since:        bool,
	zone_id:          string,
	latest_event:     W.Instant,
	has_latest:       bool,
	reasons:          u32,
	counts:           S.Counts,
	report_count:     u64,
	tainted:          bool,
}

MachineTotal :: struct {
	machine: string,
	totals:  Totals,
}

ProviderTotal :: struct {
	provider: string,
	totals:   Totals,
}

ModelTotal :: struct {
	provider: string,
	model:    string,
	totals:   Totals,
}

DetailRow :: struct {
	machine:    string,
	source:     S.Source,
	session_id: string,
	model:      string,
	directory:  W.OptString,
	effort:     W.OptString,
	totals:     Totals,
}

Summary :: struct {
	requested_start:  W.Instant,
	requested_end:    W.Instant,
	effective_start:  W.Instant,
	effective_end:    W.Instant,
	quality:          CoverageQuality,
	token_quality:    CoverageQuality,
	cost_quality:     CoverageQuality,
	session_quality:  CoverageQuality,
	has_totals:       bool,
	totals:           Totals,
	machines:         []MachineTotal,
	providers:        []ProviderTotal,
	models:           []ModelTotal,
	details:          []DetailRow,
	distinct_sessions: u64,
	has_distinct:     bool,
	blank_sessions:   u64,
	reasons:          u32,
}

DailyRow :: struct {
	date:    W.Date,
	machine: string,
	agent:   string,
	model:   string,
	totals:  Totals,
}

SessionRow :: struct {
	bucket:    i64,
	machine:   string,
	agent:     string,
	model:     string,
	directory: W.OptString,
	effort:    W.OptString,
	totals:    Totals,
}

// Hourly / six-hour graph rollup over selected events, grouped by local
// date and floored wall seconds (repeated wall labels merge).
GraphRow :: struct {
	date:       W.Date,
	wall_secs:  i64,
	bucket:     W.Instant, // UTC day start + floored wall seconds
	machine:    string,
	agent:      string,
	model:      string,
	totals:     Totals,
}

BlockRow :: struct {
	machine:          string,
	start:            W.Instant,
	last:             W.Instant,
	cost:             W.Decimal,
	models:           []string,
	quality:          CoverageQuality,
	reasons:          u32,
	uncertain_prefix: bool,
}

Budget :: struct {
	has_cap:      bool,
	cap:          W.Decimal,
	has_spent:    bool,
	spent:        W.Decimal,
	remaining:    W.Decimal,
	has_remaining: bool,
	overage:      W.Decimal,
	has_overage:  bool,
	pct_num:      u128,
	pct_den:      u128,
	has_pct:      bool,
	visual_num:   u128,
	visual_den:   u128,
	has_visual:   bool,
	quality:      CoverageQuality,
}

View :: struct {
	serial:           u64,
	now:              W.Instant,
	zone_id:          string,
	zone_revision:    u64,
	rate_revision:    u64,
	disposition:      Disposition,
	machines:         []MachineRow,
	selected:         Summary,
	active:           Summary,
	budget:           Budget,
	daily:            []DailyRow,
	sessions:         []SessionRow,
	hourly:           []GraphRow,
	six_hour:         []GraphRow,
	blocks:           []BlockRow,
	observed_min:     W.Instant,
	has_observed_min: bool,
}

// ----- pure decision helpers (also exercised by replay/model.qnt) -----

ticket_may_publish :: proc(has_pending: bool, pending_serial, ticket_serial: u64) -> bool {
	return has_pending && pending_serial != 0 && pending_serial == ticket_serial
}

// High-water mark rule (I1, review note 3): equal generations require the
// identical observed_through and since; strictly increasing generations
// require non-regressing observed_through for Fresh inputs.
mark_accepts :: proc(
	has_mark: bool,
	mark_gen: u64,
	mark_observed_secs: i64, mark_observed_nanos: u32,
	new_gen: u64,
	new_observed_secs: i64, new_observed_nanos: u32,
	fresh: bool,
	equal_same_bounds: bool,
) -> bool {
	if new_gen == 0 {
		return false
	}
	if !has_mark {
		return true
	}
	if new_gen < mark_gen {
		return false
	}
	if new_gen == mark_gen {
		return equal_same_bounds
	}
	if fresh {
		if new_observed_secs != mark_observed_secs {
			return new_observed_secs > mark_observed_secs
		}
		return new_observed_nanos >= mark_observed_nanos
	}
	return true
}

// High-water state of one (machine, epoch) mark as seen by the pure rules
// (mirrors Verified.lean HighWaterMark). Production finish builds this from
// its stored mark and calls hw_accepts / hw_update, so the differential
// oracle exercises the very code that publishes.
Mark_HW :: struct {
	has_mark:  bool,
	gen:       u64,
	obs:       W.Instant, // last accepted observed_through
	has_fresh: bool,
	fresh_obs: W.Instant, // Fresh-only high-water cutoff (N4)
}

// N4: Fresh inputs are fenced against the Fresh-only cutoff when one exists.
hw_accepts :: proc(m: Mark_HW, fresh: bool, gen: u64, obs: W.Instant, same_bounds: bool) -> bool {
	basis := m.fresh_obs if (fresh && m.has_fresh) else m.obs
	return mark_accepts(m.has_mark, m.gen, basis.secs, basis.nanos, gen, obs.secs, obs.nanos, fresh, same_bounds)
}

// Update after an accepted non-Missing input: only Fresh advances the Fresh
// cutoff and it never lowers it.
hw_update :: proc(m: Mark_HW, fresh: bool, gen: u64, obs: W.Instant) -> Mark_HW {
	out := m
	out.has_mark = true
	out.gen = gen
	out.obs = obs
	if fresh {
		if !out.has_fresh || W.instant_less(out.fresh_obs, obs) {
			out.fresh_obs = obs
		}
		out.has_fresh = true
	}
	return out
}

gcd_u128 :: proc(a, b: u128) -> u128 {
	x, y := a, b
	for y != 0 {
		x, y = y, x % y
	}
	return x
}

// Reduce num/den by gcd; zero numerator canonicalizes to 0/1.
ratio_reduce :: proc(num, den: u128) -> (u128, u128) {
	if num == 0 || den == 0 {
		return 0, 1
	}
	g := gcd_u128(num, den)
	return num / g, den / g
}

w_instant :: proc(s: S.Instant) -> W.Instant {
	return W.Instant{secs = s.secs, nanos = s.nanos}
}

s_instant :: proc(w: W.Instant) -> S.Instant {
	return S.Instant{secs = w.secs, nanos = w.nanos}
}

@(private)
map_w_error :: proc(e: W.Error) -> Error {
	switch e {
	case .None: return .None
	case .CostOverflow: return .CostOverflow
	case .InexactCost: return .InexactCost
	case .TokenOverflow: return .TokenOverflow
	case .InvalidDecimal: return .InvalidDecimal
	case .InvalidTimestamp: return .InvalidTimestamp
	case .InvalidBucket: return .InvalidBucket
	case .InvalidCalendar: return .InvalidCalendar
	case .MissingBoundary: return .MissingBoundary
	case .UnsupportedDate: return .UnsupportedDate
	case .InvalidCycle: return .InvalidCycle
	case .InvalidPartition: return .InvalidInput
	case .InvalidWatermark: return .InvalidInput
	case .DivisionByZero: return .DivisionByZero
	case .AllocationFailure: return .AllocationFailure
	}
	return .InvalidInput
}

// Decimal -> picodollar magnitude at fixed scale 12. Fails when the value
// needs more than 12 fractional digits or overflows the 96-bit domain.
decimal_to_pico :: proc(d: W.Decimal) -> (u128, bool) {
	if d.neg || !W.decimal_valid(d) {
		return 0, false
	}
	if int(d.scale) > 12 {
		return 0, false
	}
	m := d.mag
	for _ in int(d.scale) ..< 12 {
		if m > (W.DECIMAL_MAG_LIMIT - 1) / 10 {
			return 0, false
		}
		m *= 10
	}
	if m >= W.DECIMAL_MAG_LIMIT {
		return 0, false
	}
	return m, true
}

pico_to_decimal :: proc(mag: u128) -> (W.Decimal, bool) {
	d, e := W.decimal_make(mag, 12, false)
	return d, e == .None
}
