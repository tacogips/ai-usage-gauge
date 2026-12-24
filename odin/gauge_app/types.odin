package gauge_app

// Headless resident coordinator: parse explicit file arguments, run one
// bounded worker over usage_sources -> usage_snapshot, and project one
// immutable replacement for resident_app. No UI, clock-owner, storage or
// provider access lives here; the Darwin entry in ./app owns those.

import "core:mem"
import S "../usage_sources"
import SW "../usage_snapshot/windows"

MAX_FILES :: 128
MAX_PATH_BYTES :: 2048
MAX_CONVERSATION_BYTES :: 256
MAX_REASON_BYTES :: 160
MAX_CELLS :: IDENTITY_GROUP_LIMIT
MAX_SUBDAY_CELLS :: 2048
DAYS :: 30
GUARD_DAYS :: 7
REUSE_COMPARE_MAX_BYTES :: 16 * 1024 * 1024

BUDGET_BIT :: u32(1)
CHART_LEGACY_MASK :: u32(1 << 3 | 1 << 6)
VENDOR_MENU_MASK :: u32(0x3fff) &~ (CHART_LEGACY_MASK | BUDGET_BIT)

SRC_CLAUDE_BIT :: u32(1 << 0)
SRC_CODEX_BIT :: u32(1 << 1)
SRC_AGY_BIT :: u32(1 << 2)
SRC_ALL_BITS :: u32(SRC_CLAUDE_BIT | SRC_CODEX_BIT | SRC_AGY_BIT)

MACHINE :: "local"
ZONE_UTC :: "UTC"
RATE_REVISION :: u64(1)

Config_Error :: enum u8 {
	None,
	Usage, // syntax: unknown/repeated scalar, bad shapes
	Budget,
	Refresh,
	Path, // not absolute, too long, multiline, duplicate, symlink, special
	Files, // count bounds, no kind, ambiguous mapping
	State_Dir,
	Disabled, // edit would enable no configured kind
	Interval,
	Allocation,
}

File_Spec :: struct {
	path:         string, // owned clone, absolute, cleaned
	source:       S.Source,
	conversation: string, // owned clone; Antigravity only, else ""
}

Launch_Mode :: enum u8 { Menu_Only, Dashboard, Settings, Menu_Settings }

Config :: struct {
	launch_mode:   Launch_Mode,
	state_dir:     string, // owned clone
	rate_limits:   string, // optional read-only observations file
	limits_explicit: bool, // --rate-limits was consumed; a synthesized default path never authorizes a read
	files:         []File_Spec, // owned
	has_budget:    bool,
	budget_cents:  u64,
	refresh_secs:  u32,
	has_refresh:   bool, // --refresh was explicit, even when it equals 60
	device_inodes: [MAX_FILES][2]u64, // (device, inode) per file, zero if unknown
	ident_count:   int,
	allocator:     mem.Allocator,
}

Cycle_Kind :: enum u8 { Daily, Weekly }

Launch_Login :: enum u8 { Off, On, Requires_Approval, Unavailable }

// Injected launch-at-login adapter. Read back before showing success; the
// unbundled CLI adapter honestly returns Unavailable.
Launch_Adapter :: struct {
	get: proc(ctx: rawptr) -> Launch_Login,
	set: proc(ctx: rawptr, on: bool) -> Launch_Login,
	ctx: rawptr,
}

// Refresh interval policy in whole seconds, inclusive.
DEFAULT_REFRESH_SECS :: 60
MIN_REFRESH_SECS :: 1
MAX_REFRESH_SECS :: 3600

@(private)
valid_refresh_secs :: proc(v: u32) -> bool {
	return v >= MIN_REFRESH_SECS && v <= MAX_REFRESH_SECS
}

Settings :: struct {
	has_budget:   bool,
	budget_cents: u64, // valid only when has_budget; 1..=99_999_999
	cycle:        Cycle_Kind,
	refresh_secs: u32, // MIN_REFRESH_SECS..=MAX_REFRESH_SECS
	menu_mask:    u32,
	pie_mask:     u32, // normalized: nonempty, legacy stripped
	ratio_mask:   u32, // legacy stripped, empty preserved
	show_cost:    bool,
	cost_only:    bool,
	enabled_mask: u32, // SRC_* bits over configured kinds
	login:        Launch_Login,
}

default_settings :: proc(configured_mask: u32) -> Settings {
	return Settings{
		cycle = .Daily,
		refresh_secs = DEFAULT_REFRESH_SECS,
		menu_mask = VENDOR_MENU_MASK,
		pie_mask = BUDGET_BIT,
		ratio_mask = BUDGET_BIT,
		show_cost = true,
		enabled_mask = configured_mask & SRC_ALL_BITS,
		login = .Unavailable,
	}
}

normalize_pie_mask :: proc(m: u32) -> u32 {
	v := m & u32(0x3fff) &~ CHART_LEGACY_MASK
	if v == 0 { return BUDGET_BIT }
	return v
}

normalize_ratio_mask :: proc(m: u32) -> u32 {
	return m & u32(0x3fff) &~ CHART_LEGACY_MASK
}

configured_mask :: proc(cfg: ^Config) -> u32 {
	mask: u32
	for f in cfg.files {
		switch f.source {
		case .Claude: mask |= SRC_CLAUDE_BIT
		case .Codex: mask |= SRC_CODEX_BIT
		case .Antigravity: mask |= SRC_AGY_BIT
		}
	}
	return mask
}

source_enabled :: proc(mask: u32, src: S.Source) -> bool {
	switch src {
	case .Claude: return mask & SRC_CLAUDE_BIT != 0
	case .Codex: return mask & SRC_CODEX_BIT != 0
	case .Antigravity: return mask & SRC_AGY_BIT != 0
	}
	return false
}

source_bit_of :: proc(src: S.Source) -> u32 {
	switch src {
	case .Claude: return SRC_CLAUDE_BIT
	case .Codex: return SRC_CODEX_BIT
	case .Antigravity: return SRC_AGY_BIT
	}
	return 0
}

// Checked USD text (<=2 fraction digits, no exponent/rounding) -> cents.
// Valid range 0.01..=999999.99.
parse_budget_cents :: proc(text: string) -> (u64, bool) {
	if len(text) == 0 || len(text) > 16 { return 0, false }
	whole: u64
	frac: u64
	frac_digits := 0
	seen_dot := false
	seen_digit := false
	for i in 0 ..< len(text) {
		c := text[i]
		if c == '.' {
			if seen_dot { return 0, false }
			seen_dot = true
			continue
		}
		if c < '0' || c > '9' { return 0, false }
		seen_digit = true
		d := u64(c - '0')
		if !seen_dot {
			if whole > (max(u64) - d) / 10 { return 0, false }
			whole = whole * 10 + d
			if whole > 999_999 { return 0, false }
		} else {
			frac_digits += 1
			if frac_digits > 2 { return 0, false }
			frac = frac * 10 + d
		}
	}
	if !seen_digit { return 0, false }
	if seen_dot && frac_digits == 0 { return 0, false }
	if frac_digits == 1 { frac *= 10 }
	cents := whole * 100 + frac
	if cents < 1 || cents > 99_999_999 { return 0, false }
	return cents, true
}

budget_decimal :: proc(cents: u64) -> SW.Decimal {
	// cents * 10^10 picodollars at scale 12, canonicalized.
	d, err := SW.decimal_make(u128(cents) * 10_000_000_000, 12, false)
	if err != .None { return {} } // unreachable for validated cents
	return d
}

// Snapshot-windows values only: this package never imports
// odin/usage_windows (identical package name, vendored copy in
// usage_snapshot). The app entry converts field by field through
// inferred resident/tray types without naming either package.

// Calendar helpers re-exported in scalar form so the app entry never has
// to name either windows package.
floor_div :: proc(a, b: i64) -> i64 {
	return SW.floor_div_i64(a, b)
}

ordinal_date :: proc(ord: i64) -> (year: i32, month: u8, day: u8) {
	d := SW.date_from_ordinal(ord)
	return d.year, d.month, d.day
}

Stage :: enum u8 {
	None,
	Config,
	Allocation,
	Clock,
	Scan,
	Snapshot,
	Quality,
	Projection,
}

// Fixed-width diagnostic. reason is sanitized by the producer: single line,
// <=160 bytes, no paths or raw input content.
Diagnostic :: struct {
	stage:  Stage,
	code:   u32,
	reason: [MAX_REASON_BYTES]u8,
	reason_len: u8,
	unpriced: u64,
	malformed: u64,
}

set_reason :: proc(d: ^Diagnostic, text: string) {
	n := min(len(text), MAX_REASON_BYTES)
	copy(d.reason[:], text[:n])
	d.reason_len = u8(n)
}

reason_string :: proc(d: ^Diagnostic) -> string {
	return string(d.reason[:d.reason_len])
}

Outcome :: enum u8 { Ok, Err, Canceled }

Cell :: struct {
	date_ordinal: i64,
	key:          [3]Identity_Span, // machine, agent, model
	dir_span:     Identity_Span,    // optional directory display name (length 0 if absent)
	effort_span:  Identity_Span,    // optional effort tag (length 0 if absent)
	input:        u64,
	output:       u64,
	creation:     u64,
	read:         u64,
	total_tokens: u64,
	cost:         SW.Decimal,
	estimated:    bool,
}

// One worker result by value. No borrowed scanner/snapshot memory crosses
// the thread boundary; every field is a fixed-width scalar or fixed array.
Codex_Quota :: S.Codex_Quota

// Keep seven guard days and the 30-day projection within the snapshot calendar.
MAX_HISTORY :: 36600-37

Projection :: struct {
	history_days: i64,
	codex_quota: Codex_Quota,
	limits:      Limits, // quota observations staged on the worker pass
	now_secs:     i64,
	now_nanos:    u32,
	has_spend:    bool,
	spend:        SW.Decimal, // active-cycle spend
	cells:        [MAX_CELLS]Cell,
	subday_cells: [MAX_SUBDAY_CELLS]Cell, // 15-minute UTC buckets (date_ordinal stores bucket_secs)
	pool:         [IDENTITY_POOL_BYTES]u8,
	used:         u32,
	cell_count:   int,
	subday_count: int,
	today_ordinal: i64,
	sel_start:    SW.Instant, // 30-day window start (UTC midnight)
	sel_end:      SW.Instant, // exclusive midnight after the selected last day
}

Job :: struct {
	history_days: i64,
	id:           u64,
	epoch:        u64, // settings epoch
	enabled_mask: u32,
	cycle:        Cycle_Kind,
	custom_cycle_hours: u32, // 0 = Daily/Weekly; >0 = rolling N-hour cycle
	has_budget:   bool,
	budget_cents: u64,
	binding_key:  u64, // hash of locations+enabled for reinit detection
}

// Four-owner heap slot machine for the two worker-owned Projection slots.
Slot_Owner :: enum u8 { Free, Worker_Writing, Pending_Completion, Retained }
SLOT_NONE :: i8(-1)
SLOT_COUNT :: 2

// Lightweight completion. The Projection itself lives in a Worker heap slot;
// projection_slot is lent on EVERY posted completion (Ok, Err, Canceled) and
// projection is non-nil only when outcome == .Ok.
Result :: struct {
	id:                    u64,
	epoch:                 u64,
	outcome:               Outcome,
	diagnostic:            Diagnostic,
	projection_slot:       i8,
	projection:            ^Projection,
	reused:                bool, // true when fast-path reused the cached projection unchanged
	codex_quota_committed: bool, // true iff S.refresh committed a scan (present or empty quota)
	codex_quota:           Codex_Quota,
	codex_binding_key:     u64,
}

// Packed identity storage limits for the full-key projection. Offsets must
// cover the whole pool, including strings beginning beyond 64 KiB.
IDENTITY_GROUP_LIMIT :: 1024
IDENTITY_MACHINE_BYTES :: 256
IDENTITY_AGENT_BYTES :: 24
IDENTITY_MODEL_BYTES :: 256
IDENTITY_DIR_BYTES :: 256
IDENTITY_EFFORT_BYTES :: 32
IDENTITY_POOL_BYTES :: IDENTITY_GROUP_LIMIT * (IDENTITY_MACHINE_BYTES + IDENTITY_AGENT_BYTES + IDENTITY_MODEL_BYTES)
#assert(IDENTITY_POOL_BYTES <= max(u32))

Identity_Span :: struct {
	offset: u32,
	length: u16,
}

// Validate before slicing, using subtraction to avoid an overflowing end.
identity_span_valid :: proc(span: Identity_Span, used: u32, field_limit: u32) -> bool {
	return used <= IDENTITY_POOL_BYTES && span.offset <= used &&
		u32(span.length) <= field_limit && u32(span.length) <= used - span.offset
}

IDENTITY_LIMITS :: [3]u32{IDENTITY_MACHINE_BYTES, IDENTITY_AGENT_BYTES, IDENTITY_MODEL_BYTES}

valid_projection :: proc(p: ^Projection) -> bool {
	limits := IDENTITY_LIMITS
	if p.cell_count < 0 || p.cell_count > MAX_CELLS || p.subday_count < 0 || p.subday_count > MAX_SUBDAY_CELLS || p.used > IDENTITY_POOL_BYTES { return false }
	if p.cell_count == 0 && p.subday_count == 0 && p.used != 0 { return false }
	for &cell in p.cells[:p.cell_count] {
		for span, i in cell.key {
			if !identity_span_valid(span, p.used, limits[i]) { return false }
		}
		if cell.dir_span.length > 0 && !identity_span_valid(cell.dir_span, p.used, IDENTITY_DIR_BYTES) { return false }
		if cell.effort_span.length > 0 && !identity_span_valid(cell.effort_span, p.used, IDENTITY_EFFORT_BYTES) { return false }
	}
	for &cell in p.subday_cells[:p.subday_count] {
		for span, i in cell.key {
			if !identity_span_valid(span, p.used, limits[i]) { return false }
		}
		if cell.dir_span.length > 0 && !identity_span_valid(cell.dir_span, p.used, IDENTITY_DIR_BYTES) { return false }
		if cell.effort_span.length > 0 && !identity_span_valid(cell.effort_span, p.used, IDENTITY_EFFORT_BYTES) { return false }
	}
	return true
}

identity_text :: proc(pool: []u8, span: Identity_Span) -> string {
	return string(pool[span.offset:span.offset+u32(span.length)])
}
