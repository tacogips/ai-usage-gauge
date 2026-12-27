package tray_model

import uw "../usage_windows"

// Headless tray model: selection rules, projection, snapshot diff, action
// validation and rasterization for one status item. It performs no native
// calls. A host maps `View` to its status item and performs the effects of the
// `Intent` values returned by `activate`.
//
// Lifetime: every slice and string in `View` borrows caller-owned `Model`
// storage until the next successful change or `invalidate`. One owner
// serializes all calls.

Error :: enum u8 {
	None,
	Uninitialized, // update/view/activate before init
	InvalidInstance, // init with instance 0
	AlreadyInitialized,
	Unpublished, // initialized, nothing accepted yet
	Closed, // quit was accepted
	InvalidScratch,
	InvalidInput,
	CapacityExceeded, // a fixed slot or pool bound would be exceeded
	GenerationExhausted, // a +1 operation at max(u64)
	ForeignInstance,
	StaleGeneration,
	UnknownAction, // id absent from the published view (unknown or hidden)
	DisabledAction, // visible id that is disabled or has no action (separator, text, gauge)
}

ProviderKey :: enum u8 {
	Claude,
	Codex,
	Gemini,
	Kiro,
	Muse,
}

Status :: enum u8 {
	Ok,
	Stale,
	Unauthorized,
	Unavailable,
}

// A missing value is distinct from zero. Non-finite payloads are normalized
// to absent when the input is accepted.
OptF64 :: struct {
	present: bool,
	value:   f64,
}

OptU32 :: struct {
	present: bool,
	value:   u32,
}

OptDecimal :: struct {
	present: bool,
	value:   uw.Decimal,
}

// A reset instant with its own UTC offset in seconds.
Stamp :: struct {
	present: bool,
	at:      uw.Instant,
	offset:  i32,
}

Window :: struct {
	present:   bool,
	used:      OptF64,
	remaining: OptF64,
	reset:     Stamp,
}

Credits :: struct {
	present: bool,
	enabled: bool,
	used:    OptF64,
	balance: OptF64,
	reset:   Stamp,
}

Provider :: struct {
	key:       ProviderKey,
	status:    Status,
	five_hour: Window,
	weekly:    Window,
	credits:   Credits,
}

CommandId :: enum u8 {
	Agy,
	Codex,
	Muse,
	Kiro,
	Other, // tooltip only
}

CommandReport :: struct {
	id:              CommandId,
	label:           string,
	executable:      bool,
	default_command: string,
	configured_path: uw.OptString,
}

Sample :: struct {
	present: bool,
	spend:   uw.Decimal,
}

SYSTEM_STRIP_MASK :: u8(0xF)
SYSTEM_ROWS_MASK :: u8(0x3)
SYSTEM_MEM_MAX :: u64(1) << 50

System_Input :: struct {
 cpu_present: bool,
 cpu_pct, cpu_user_pct, cpu_system_pct, cpu_idle_pct: u8,
 mem_present: bool,
 mem_used, mem_total: u64,
 swap_present: bool,
 swap_used, swap_total: u64,
 strip, rows: u8,
}

// The complete replacement input of `update`. The host resolves every value;
// the model reads no clock, file, setting or process.
Input :: struct {
	sample:           Sample,
	budget:           OptDecimal,
	cycle:            uw.Cycle,
	response_present: bool,
	providers:        []Provider,
	error:            uw.OptString,
	commands:         []CommandReport,
	now:              uw.Instant,
	now_offset:       i32,
	pie_mask:         u32,
	ratio_mask:       u32,
	menu_mask:        u32,
	show_cost:        bool,
	cost_only:        bool,
	dashboard_open:   bool,
	default_refresh:  u32,
	override_refresh: OptU32,
	login_enabled:    bool,
	approval_required: bool,
	refreshing:       bool,
	system:           System_Input,
}

// Bits of the chart masks. Bits 3 and 6 are legacy credit charts that are
// stripped on input.
CHART_COUNT :: 12
CHART_BITS := [CHART_COUNT]u8{0, 1, 2, 4, 5, 7, 8, 9, 10, 11, 12, 13}
CHART_LEGACY_MASK :: u32(1 << 3 | 1 << 6)
CHART_VALID_MASK :: u32(0x3FFF)
CHART_ELIGIBLE_MASK :: CHART_VALID_MASK &~ CHART_LEGACY_MASK
BUDGET_BIT :: u32(1)

Intent_Kind :: enum u8 {
	None,
	OpenDashboard,
	Refresh,
	OpenSettings,
	ClearRefreshOverride,
	SetLaunchAtLogin,
	SetShowCost,
	SetBudgetDisplay, // ratio mask and cost_only change together
	SetPieMask,
	SetRatioMask,
	Quit,
}

// A value intent returned after a successful activation. The host performs
// the effect and then supplies an authoritative update.
Intent :: struct {
	deferred_display: bool,
	origin_mask: u32,
	origin_cost_only: bool,
	chart_bit: u32,
	kind:      Intent_Kind,
	flag:      bool, // SetLaunchAtLogin, SetShowCost: desired value; SetBudgetDisplay: cost_only
	mask:      u32, // SetPieMask, SetRatioMask, SetBudgetDisplay: desired mask
}

EntryKind :: enum u8 {
	Separator,
	Text,
	Gauge,
	Command,
	Check,
}

// RGBA8, straight alpha, top-down, tight rows. `px1` is the 1x image and
// `px2` the 2x image. Both cover the same logical bounds.
Image :: struct {
	w1, h1: u32,
	w2, h2: u32,
	stride1, stride2: u32,
	px1, px2: []u8,
	template: bool,
}

Entry :: struct {
	id:      string,
	kind:    EntryKind,
	label:   string,
	enabled: bool,
	checked: bool,
	image:   Image, // absent when px2 is empty
}

// Dirty component bits.
Change :: enum u8 {
	Title,
	Tooltip,
	StripKey,
	BudgetSummary,
	VendorRows,
	Controls,
	Diagnostics,
	Structure,
}
Changes :: bit_set[Change; u8]

// A borrowed adapter-ready projection. Valid until the next successful change.
View :: struct {
	instance:   u64,
	generation: u64,
	pie_mask:   u32, // normalized selection, including Settings-only charts
	title:      string,
	tooltip:    string,
	diagnostics: string, // read-only used-rate lines, LF separated, outside the menu
	strip:      Image,
	entries:    []Entry,
	closed:     bool,
}
