#+build darwin
package resident_app

// Public vocabulary of the resident driver. See design.md for the contract and
// ownership.md for ownership and failure precedence.

import "core:mem"
import pol "policy"
import dst "../dashboard_scene/state"
import ds "../dashboard_scene"
import th "../tray_host"
import tm "../tray_model"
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
MAX_SESSIONS :: 256
MAX_OFFSETS :: 64
REQUIRED_DAYS :: 30

// Dashboard window geometry, logical points.
WINDOW_WIDTH :: 960
WINDOW_HEIGHT :: 720
WINDOW_TITLE :: "Gauge"
PUMP_TIMEOUT_MS :: 16
MAX_QUADS :: 8192
MAX_LABELS :: 8192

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

// By-value observation handed to `next` at every ordinary turn.
View :: struct {
	phase:                                                   Phase,
	attempt, accepted_revision, applied_revision, draw_sequence: u64,
	pending_open, quitting, gpu_valid:                       bool,
	gpu:                                                     win.Gpu_Snapshot,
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

Command :: enum u8 {None, Open, Close, Quit}

// At most one replacement and one command per ordinary turn. Open and Close carry the
// attempt number observed in the View they answer (zero before the first open).
Input :: struct {
	replacement: ^Snapshot,
	command:     Command,
	attempt:     u64,
}

Config :: struct {
	instance:  u64,
	initial:   ^Snapshot,
	next:      proc(view: View, user: rawptr) -> Input,
	action:    proc(intent: tm.Intent, user: rawptr),
	observe:   proc(event: Event, user: rawptr),
	user:      rawptr,
	allocator: mem.Allocator,
}
