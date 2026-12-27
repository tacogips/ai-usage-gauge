#+build darwin
package resident_app

// Public vocabulary of the resident driver. See design.md for the contract and
// ownership.md for ownership and failure precedence.

import "core:mem"
import sm "../sys_metrics"
import po "../dashboard_scene/panel_order"
import pol "policy"
import dst "../dashboard_scene/state"
import ds "../dashboard_scene"
import th "../tray_host"
import tm "../tray_model"
import uw "../usage_windows"
import gp "gekko:scene_paint"
import si "gekko:status_item"
import win "gekko:window"

Phase :: pol.Phase
Quit_Source :: pol.Quit_Source
Intent :: tm.Intent

// Limits for admitted snapshots.
MAX_PROVIDERS :: 5
MAX_COMMANDS :: 5
MAX_ERROR_BYTES :: 4096
MAX_LABEL_BYTES :: 256
MAX_PATH_BYTES :: 2048
MAX_FIELD_BYTES :: 256
MAX_SESSIONS :: 1024
MAX_SUBDAY_SESSIONS :: 2048
MAX_COLOR_RULES :: 256
MAX_OFFSETS :: 64
REQUIRED_DAYS :: 30

// Dashboard window geometry, logical points.
WINDOW_WIDTH :: 960
WINDOW_HEIGHT :: 720
WINDOW_TITLE :: "AI Usage Gauge"
PUMP_TIMEOUT_MS :: 16
// Upper bound for an idle pump sleep; equals Gekko status_item MAX_TIMEOUT_MS.
MAX_IDLE_PUMP_TIMEOUT_MS :: 1000
MAX_QUADS :: 32768
SETTINGS_MAX_QUADS :: 24576
MAX_LABELS :: 1024

// Smallest settings viewport that fits every control without overlap.
SETTINGS_MIN_WIDTH :: 300
SETTINGS_MIN_HEIGHT :: 320

Content :: enum u8 {Loading, Ready, Error}

Origin :: enum u8 {Internal, Native_Host, Source, Driver, Hook}

Stage :: enum u8 {
	None, Guard, Allocate, Init, Validate, Update, Launch, Attach, Pump, Poll,
	Action, Correct, Resync, Prepare, Issue, Bind, Resize, Input, Apply, Draw,
	Close, Ended, Release, Return, Invalidate, Protocol,
}

Disposition :: enum u8 {Observed, Accepted, Rejected, Coalesced, Queued, Canceled, Failed}
Severity :: enum u8 {Clean, Recovered, Fatal, Incomplete}

Error :: enum u8 {
	None, Reentry, Config, Allocation, Wrong_Thread, Invalid_Snapshot, Revision,
	Host, Accessory, Scene, Paint, Window, Exhaustion, Protocol, Cleanup,
}

// Typed first-failure detail. Read only the detail matching code and stage.
Failure :: struct {
	code:            Error,
	stage:           Stage,
	attempt, revision: u64,
	status:          si.Result,
	host:            th.Report,
	scene:           ds.Error,
	reject:          dst.Reject,
	paint:           gp.Error,
	window:          win.Result,
}

// Settings-page vocabulary. Zero-valued additions keep existing callers
// working: no panel is presented and no keys are captured until supplied.

Panel_Focus :: enum u8 {Budget, Interval, Cycle, Sources, Apply, Cancel_Edit, Cancel_Refresh, Back}

Panel_Target :: enum u8 {None, Budget, Interval, Cycle, Claude, Codex, Agy, Apply, Cancel_Edit, Cancel_Refresh, Back}

Panel_Key_Kind :: enum u8 {None, Pointer, Tab, Back_Tab, Digit, Dot, Backspace, Space, Return, Escape}

Panel_Key :: struct {
 attempt, epoch, geometry: u64,
 usage_open: bool,
 submitted_focus: u8,
 submitted_draft_focus: Panel_Focus,
	usage_id: u8,
	kind:  Panel_Key_Kind,
	target: Panel_Target,
	digit: u8,
	shift: bool,
}

PANEL_MAX_KEYS :: 8
PANEL_MAX_LABELS :: 72
PANEL_MAX_TEXT :: 160

Settings_Panel :: struct {
 interaction_epoch: u64,
	usage_open: bool,
	usage_focus: u8,
	usage: Usage_Masks,
	// Applied General values (not draft text): Show cost, current refresh
	// seconds and observed launch-at-login state (LOGIN_*).
	show_cost: bool,
	// Automatic session: Budget & sources offers Change Sources...
	sources_available: bool,
	refresh_secs: u32,
	login: u8,
	active:        bool,
	focus:         Panel_Focus,
	budget_text:   [16]u8,
	budget_len:    u8,
	budget_blank:  bool,
	interval_text: [8]u8,
	interval_len:  u8,
	cycle_weekly:  bool,
	custom_cycle_hours: u32, // 0 = Daily/Weekly, >0 = rolling N-hour cycle
	scan_controls_hidden: bool, // no directory scanner: hide Clear cache and Custom
	enabled_mask:  u32,
	configured_mask: u32,
	fetch_disabled_mask: u32, // bit 0 = Kiro disabled, bit 1 = Muse disabled
	in_flight:     bool,
	error:         [PANEL_MAX_TEXT]u8,
	error_len:     u8,
	feedback:      [PANEL_MAX_TEXT]u8,
	feedback_len:  u8,
	// Host-authored refresh policy, for display only. Zero means omitted.
	refresh_default: u32,
	refresh_min:     u32,
	refresh_max:     u32,
	system_mask: u8,
}

// Persisted dashboard filter state (`dashboard-filters-v1`).
Filter_State :: struct {
	valid:          bool,
	grouping:       ds.Grouping,
	range:          u8, // 0=Today, 1=Days7, 2=Days30
	granularity:    ds.Granularity,
	sidebar_folded: bool,
}

// Persisted view state (`dashboard-view-v1`): the provider the user selected,
// scoped to its grouping, and the collapsed panels. An empty key means All.
View_State :: struct {
	valid:     bool,
	grouping:  ds.Grouping,
	collapsed: bit_set[po.Panel; u8],
	key_len:   u16,
	key:       [MAX_FIELD_BYTES]u8,
}

// Store a user's selection. A key that does not fit is not recorded.
set_view_key :: proc(v: ^View_State, grouping: ds.Grouping, key: string) {
	if len(key) > len(v.key) {return}
	v.valid = true
	v.grouping = grouping
	v.key = {}
	v.key_len = u16(copy(v.key[:], key))
}

view_key :: proc(v: ^View_State) -> string {
	return string(v.key[:v.key_len])
}

// By-value observation handed to `next` at every ordinary turn.
View :: struct {
	panel_order: po.Order,
	filter_state: Filter_State,
	view_state: View_State,
	phase:                                                   Phase,
	attempt, accepted_revision, applied_revision, draw_sequence: u64,
	closed_attempt: u64,
	pending_open, quitting, gpu_valid:                       bool,
	gpu:                                                     win.Gpu_Snapshot,
	toolbar: ds.Toolbar,
	period_days: i64,
	panel_keys:       [PANEL_MAX_KEYS]Panel_Key,
	panel_key_count:  u8,
	panel_overflow:   bool,
	system_panel_wanted: bool,
}

Event :: struct {
	view:                              View,
	origin:                            Origin,
	stage:                             Stage,
	disposition:                       Disposition,
	failure:                           Failure,
	has_host, has_pump, has_result:    bool,
	host:                              th.Report,
	pump:                              si.Pump_Status,
	status:                            si.Result,
	result:                            win.Result,
	intent:                            tm.Intent,
	init_calls, accepted_inits, draw_calls, close_calls: u64,
}

Report :: struct {
	severity:                                        Severity,
	first_error, first_terminal, cleanup_error:      Failure,
	cleanup:                                         th.Report,
	has_driver, has_ended, cleanup_attempted, cleanup_complete, counter_overflow: bool,
	driver, last_ended:                              win.Result,
	quit_source:                                     Quit_Source,
	accepted_updates, rejected_updates, overflows, drops, intents, opens, ended: u64,
	failures, releases, rollbacks, attaches, detach_attempts: u64,
	pumps, polls, draws, turns:                      u64,
	serial, released:                                u64,
}

// One complete admitted usage snapshot. Everything reachable is borrowed from the caller
// until the caller sees a later View confirming replacement, or `run` returns.
Snapshot :: struct {
	revision: u64,
	tray:     tm.Input,
	content:  Content,
	source:   ds.Source_Input,
	reason:   string,
}

// Slice aliases for the admitted snapshot vocabulary, so integrators can
// own bank storage without naming usage_windows directly.
Day_Slice :: []uw.DayBoundary
Session_Slice :: []uw.SessionRecord
Offset_Slice :: []uw.OffsetSegment

Command :: enum u8 {None, Open, Close, Quit}

// At most one replacement and one command per ordinary turn. Open and Close carry the
// attempt number observed in the View they answer (zero before the first open).
Input :: struct {
	replacement: ^Snapshot,
	command:     Command,
	attempt:     u64,
	panel_present: bool,
	panel:       Settings_Panel,
	// Longest sleep the caller allows the next pump while the driver is Idle
	// (no window, no worker). Zero means PUMP_TIMEOUT_MS. Ignored when not Idle.
	idle_timeout_ms: u32,
	// Borrowed until next returns; nil means no new sample.
	system: ^sm.Frame,
	system_mask: u8,
}

Config :: struct {
	defer_display: bool,
	// The caller already succeeded in begin_accessory on this thread (so native
	// dialogs could run before the first window); run must not begin it again.
	accessory_begun: bool,
	initial_order: po.Order,
	initial_filter: Filter_State,
	initial_view:   View_State,
	instance:  u64,
	initial:   ^Snapshot,
	next:      proc(view: View, user: rawptr) -> Input,
	action:    proc(intent: tm.Intent, user: rawptr),
	observe:   proc(event: Event, user: rawptr),
	user:      rawptr,
	allocator: mem.Allocator,
}
