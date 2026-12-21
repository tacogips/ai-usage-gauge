package onboarding

// Host-facing API. A native host passes synchronous dialog callbacks
// (choices of 2..4 labelled actions including Cancel, and a single-file
// open panel) and receives an owned gauge.Config plus, for automatic
// launches, the session holding the writer lease.
//
// Boundary: this package performs no UI, GPU, network, sign-in, process
// launch or directory browsing. The bundle integration that connects it to
// main, Gekko dialogs and the menu is listed in impl-plans/gauge-onboarding.

import "core:mem"
import "core:strings"
import p "core:sys/posix"
import gauge ".."

APP_DIR :: "Gauge"

Status :: enum u8 {
	Ready, // config is valid and owned by the caller
	Cancelled, // user cancelled or dismissed setup; nothing was published
	Busy, // another launch holds the lease; nothing was done
	Stale, // the store changed under the draft, or the revision would wrap
	Invalid, // malformed state, unsafe input, parser error or bad host reply
	IO,
	Allocation,
	Reset, // visible Reset command removed the saved selection
}

Reason :: enum u8 {
	None,
	Explicit_Args, // parser verdict for non-empty argv, see parse_error
	Location, // Application Support could not be resolved
	Lock,
	Unsafe_State, // state entry is a symlink, special, loose or oversized
	Unrecognized_State, // bytes preserved; fix externally then retry
	Damaged_State, // v1 header with a bad payload and recovery was not approved
	Selection, // a stored or chosen file failed validation
	Parse, // gauge.parse rejected the typed arguments
	Callback, // callback missing, failed, unknown choice or oversized reply
	Callback_Limit, // more than 1024 callbacks in one interaction
	Revision, // revision counter would wrap
	Publish, // write, sync or rename failed before commit
	Absent, // reload found no saved selection
}

Result :: struct {
	status:               Status,
	reason:               Reason,
	config:               gauge.Config, // owned, valid only when status == .Ready
	session:              ^Session, // lease holder for automatic Ready, else nil
	explicit:             bool, // non-empty argv went straight to gauge.parse
	parse_error:          gauge.Config_Error, // retained for diagnostics
	has_limits:           bool, // an approved rate limits file is configured
	revision:             u32,
	durability_uncertain: bool, // committed but the directory sync failed
}

Pick_Status :: enum u8 { Picked, Dismissed, Failed }

// Callbacks run synchronously on the caller's thread. Returned strings are
// borrowed and copied before the next callback.
Dialogs :: struct {
	ctx:       rawptr,
	choose:    proc(ctx: rawptr, title: string, body: string, options: []string) -> (int, bool),
	open_file: proc(ctx: rawptr, title: string) -> (string, Pick_Status),
}

destroy_result :: proc(r: ^Result) {
	if r.status == .Ready { gauge.destroy_config(&r.config) }
	session_close(r.session)
	r^ = {}
}

// ---- Application Support ---------------------------------------------------------------

// Per-user Application Support from the account database (not from an
// environment variable), failing closed.
system_env :: proc() -> Env {
	return Env{app_support = proc(ctx: rawptr, a: mem.Allocator) -> (string, bool) {
		pw := p.getpwuid(p.geteuid())
		if pw == nil || pw.pw_dir == nil { return "", false }
		home := string(pw.pw_dir)
		path, err := strings.concatenate({home, "/Library/Application Support"}, a)
		if err != nil { return "", false }
		return path, true
	}}
}

@(private)
state_dir_for :: proc(env: Env, a: mem.Allocator) -> (dir: string, ok: bool) {
	if env.app_support == nil { return "", false }
	base, bok := env.app_support(env.ctx, a)
	if !bok { return "", false }
	defer delete(base, a)
	if path_canonical(base, a) != .Ok { return "", false }
	joined, err := strings.concatenate({base, "/", APP_DIR}, a)
	if err != nil { return "", false }
	if path_canonical(joined, a) != .Ok {
		delete(joined, a)
		return "", false
	}
	return joined, true
}

// ---- interaction -------------------------------------------------------------------------

@(private)
Interaction :: struct {
	dlg:    Dialogs,
	calls:  int,
	reason: Reason,
}

@(private)
ask :: proc(it: ^Interaction, title, body: string, options: []string) -> (index: int, ok: bool) {
	if len(options) < 2 || len(options) > 4 || it.dlg.choose == nil {
		it.reason = .Callback
		return 0, false
	}
	it.calls += 1
	if it.calls > MAX_CALLBACKS {
		it.reason = .Callback_Limit
		return 0, false
	}
	i, cok := it.dlg.choose(it.dlg.ctx, title, body, options)
	if !cok || i < 0 || i >= len(options) {
		it.reason = .Callback
		return 0, false
	}
	return i, true
}

@(private)
ask_file :: proc(it: ^Interaction, title: string) -> (path: string, st: Pick_Status, ok: bool) {
	if it.dlg.open_file == nil {
		it.reason = .Callback
		return "", .Failed, false
	}
	it.calls += 1
	if it.calls > MAX_CALLBACKS {
		it.reason = .Callback_Limit
		return "", .Failed, false
	}
	raw, pst := it.dlg.open_file(it.dlg.ctx, title)
	switch pst {
	case .Picked:
		if len(raw) == 0 || len(raw) > gauge.MAX_PATH_BYTES {
			it.reason = .Callback
			return "", .Failed, false
		}
		return raw, .Picked, true
	case .Dismissed:
		return "", .Dismissed, true
	case .Failed:
		it.reason = .Callback
		return "", .Failed, false
	}
	it.reason = .Callback
	return "", .Failed, false
}

// ---- configuration -----------------------------------------------------------------------

Build_Error :: enum u8 { None, Parse, Allocation }

// Reuse the real parser on transient typed arguments. When no rate limits
// file is approved the parser's implicit state_dir/rate-limits.json default
// is released and cleared so it is never consumed.
build_config :: proc(sel: Selection, state_dir: string, a: mem.Allocator) -> (cfg: gauge.Config, err: Build_Error, perr: gauge.Config_Error) {
	args := make([dynamic]string, 0, 2 + 2 + 3 * len(sel.entries) + 2, a)
	convs := make([dynamic]string, 0, 4, a)
	defer {
		for c in convs { delete(c, a) }
		delete(convs)
		delete(args)
	}
	append(&args, "--state-dir", state_dir)
	for e in sel.entries {
		switch e.provider {
		case .Claude: append(&args, "--claude", e.path)
		case .Codex: append(&args, "--codex", e.path)
		case .Antigravity:
			conv, ok := conversation_of(e.path, a)
			if !ok { return {}, .Parse, .Files }
			append(&convs, conv)
			append(&args, "--agy", conv, e.path)
		}
	}
	if sel.limits != "" { append(&args, "--rate-limits", sel.limits) }
	c, e := gauge.parse(args[:], a)
	if e == .Allocation { return {}, .Allocation, e }
	if e != .None { return {}, .Parse, e }
	if sel.limits == "" {
		if c.rate_limits != "" { delete(c.rate_limits, c.allocator) }
		c.rate_limits = ""
	}
	return c, .None, .None
}

// ---- loading -----------------------------------------------------------------------------

Load :: enum u8 { Absent, Valid, Damaged, Unrecognized, Unsafe, IO, Allocation }

load_snapshot :: proc(s: ^Session, snap: Snapshot, a: mem.Allocator) -> (sel: Selection, l: Load) {
	if !snap.present { return {}, .Absent }
	dsel, dst := decode(snap.data, a)
	switch dst {
	case .Ok:
	case .Unrecognized: return {}, .Unrecognized
	case .Damaged: return {}, .Damaged
	case .Allocation: return {}, .Allocation
	}
	anchor := s.anchor
	switch validate_selection(dsel, &anchor, a) {
	case .None: return dsel, .Valid
	case .IO:
		selection_destroy(&dsel, a)
		return {}, .IO
	case .Allocation:
		selection_destroy(&dsel, a)
		return {}, .Allocation
	case .Syntax, .Missing, .Unsafe, .Excluded, .Duplicate, .Conversation, .Count:
		selection_destroy(&dsel, a)
		return {}, .Damaged
	}
	selection_destroy(&dsel, a)
	return {}, .Damaged
}

@(private)
fail :: proc(s: ^Session, status: Status, reason: Reason) -> Result {
	session_close(s)
	return Result{status = status, reason = reason}
}

@(private)
ready :: proc(s: ^Session, cfg: gauge.Config, revision: u32, uncertain: bool) -> Result {
	return Result{
		status = .Ready,
		config = cfg,
		session = s,
		has_limits = cfg.rate_limits != "",
		revision = revision,
		durability_uncertain = uncertain,
	}
}

@(private)
load_reason :: proc(l: Load) -> (Status, Reason) {
	switch l {
	case .Absent: return .Invalid, .Absent
	case .Valid: return .Ready, .None
	case .Damaged: return .Invalid, .Damaged_State
	case .Unrecognized: return .Invalid, .Unrecognized_State
	case .Unsafe: return .Invalid, .Unsafe_State
	case .IO: return .IO, .None
	case .Allocation: return .Allocation, .None
	}
	return .Invalid, .None
}

// ---- resolve -----------------------------------------------------------------------------

// args excludes the executable name. A non-empty argv is handed unchanged to
// gauge.parse: no lease, prompt, merge or persistence, and the saved state is
// ignored, so explicit arguments keep their existing priority and errors.
resolve :: proc(args: []string, a: mem.Allocator, dlg: Dialogs, env: Env) -> Result {
	if len(args) > 0 {
		cfg, err := gauge.parse(args, a)
		if err != .None { return Result{status = .Invalid, reason = .Explicit_Args, explicit = true, parse_error = err} }
		r := ready(nil, cfg, 0, false)
		r.explicit = true
		return r
	}
	dir, dok := state_dir_for(env, a)
	if !dok { return Result{status = .Invalid, reason = .Location} }
	defer delete(dir, a)
	s, ost := open_session(dir, env, a)
	switch ost {
	case .Ok:
	case .Busy: return Result{status = .Busy, reason = .Lock}
	case .IO: return Result{status = .IO, reason = .Lock}
	case .Allocation: return Result{status = .Allocation}
	}
	it := Interaction{dlg = dlg}
	for {
		snap, rs := read_snapshot(s.dir_fd, a)
		switch rs {
		case .Ok:
		case .Unsafe: return fail(s, .Invalid, .Unsafe_State)
		case .IO: return fail(s, .IO, .None)
		case .Allocation: return fail(s, .Allocation, .None)
		}
		snapshot_free(&s.snap, a)
		s.snap = snap
		sel, l := load_snapshot(s, snap, a)
		switch l {
		case .Valid:
			defer selection_destroy(&sel, a)
			cfg, berr, perr := build_config(sel, s.state_dir, a)
			if berr == .Allocation { return fail(s, .Allocation, .None) }
			if berr != .None {
				session_close(s)
				return Result{status = .Invalid, reason = .Parse, parse_error = perr}
			}
			return ready(s, cfg, sel.revision, false)
		case .Absent:
			return setup_flow(s, &it, nil, 0, true, a)
		case .Damaged:
			idx, ok := ask(&it, "Saved setup is damaged",
				"The saved Gauge source selection could not be used. Retry after correcting it, start a fresh selection that replaces only the damaged record, or cancel and leave it untouched.",
				[]string{"Retry", "Start Fresh", "Cancel"})
			if !ok { return fail(s, .Invalid, it.reason) }
			switch idx {
			case 0: continue
			case 1: return setup_flow(s, &it, nil, header_revision(snap.data), true, a)
			case: return fail(s, .Cancelled, .Damaged_State)
			}
		case .Unrecognized: return fail(s, .Invalid, .Unrecognized_State)
		case .Unsafe: return fail(s, .Invalid, .Unsafe_State)
		case .IO: return fail(s, .IO, .None)
		case .Allocation: return fail(s, .Allocation, .None)
		}
	}
}

// Stage a replacement from the current store without touching the active
// config. The caller keeps its config until it has handed the new one off.
// A failure leaves the session and the caller's active config unchanged.
reload :: proc(s: ^Session, a: mem.Allocator) -> Result {
	snap, rs := read_snapshot(s.dir_fd, a)
	switch rs {
	case .Ok:
	case .Unsafe: return Result{status = .Invalid, reason = .Unsafe_State}
	case .IO: return Result{status = .IO}
	case .Allocation: return Result{status = .Allocation}
	}
	sel, l := load_snapshot(s, snap, a)
	if l != .Valid {
		snapshot_free(&snap, a)
		st, reason := load_reason(l)
		return Result{status = st, reason = reason}
	}
	defer selection_destroy(&sel, a)
	cfg, berr, perr := build_config(sel, s.state_dir, a)
	if berr != .None {
		snapshot_free(&snap, a)
		if berr == .Allocation { return Result{status = .Allocation} }
		return Result{status = .Invalid, reason = .Parse, parse_error = perr}
	}
	snapshot_free(&s.snap, a)
	s.snap = snap
	r := ready(nil, cfg, sel.revision, false)
	return r
}

// Visible Change Sources command: an editable draft against the loaded
// revision. Cancelling or failing leaves the store and session unchanged.
change_sources :: proc(s: ^Session, a: mem.Allocator, dlg: Dialogs) -> Result {
	it := Interaction{dlg = dlg}
	sel, l := load_snapshot(s, s.snap, a)
	switch l {
	case .Valid:
		defer selection_destroy(&sel, a)
		d, ok := draft_from(sel, a)
		if !ok { return Result{status = .Allocation} }
		return edit_flow(s, &it, &d, sel.revision, false, a)
	case .Absent:
		return edit_flow(s, &it, nil, 0, true, a)
	case .Damaged, .Unrecognized, .Unsafe, .IO, .Allocation:
		st, reason := load_reason(l)
		return Result{status = st, reason = reason}
	}
	return Result{status = .Invalid}
}

// Visible Reset command: after confirmation remove only a recognized owned
// record that still equals what this session read.
reset_selection :: proc(s: ^Session, a: mem.Allocator, dlg: Dialogs) -> Result {
	it := Interaction{dlg = dlg}
	idx, ok := ask(&it, "Reset Gauge sources",
		"This removes the saved list of usage log paths. The log files themselves are not touched.",
		[]string{"Reset", "Cancel"})
	if !ok { return Result{status = .Invalid, reason = it.reason} }
	if idx != 0 { return Result{status = .Cancelled} }
	switch remove_state(s) {
	case .Committed: return Result{status = .Reset}
	case .Uncertain: return Result{status = .Reset, durability_uncertain = true}
	case .Stale: return Result{status = .Stale}
	case .IO: return Result{status = .IO, reason = .Publish}
	}
	return Result{status = .IO}
}

// ---- setup flow --------------------------------------------------------------------------

@(private)
Phase :: enum u8 { Provider, After_Add, Limits, Review }

// First launch (or fresh start after damage): consent, then edit_flow. A
// non-Ready result closes the session.
@(private)
setup_flow :: proc(s: ^Session, it: ^Interaction, seed: ^Draft, base: u32, consent: bool, a: mem.Allocator) -> Result {
	r := edit_flow(s, it, seed, base, consent, a)
	if r.status != .Ready { session_close(s) }
	return r
}

@(private)
edit_flow :: proc(s: ^Session, it: ^Interaction, seed: ^Draft, base: u32, consent: bool, a: mem.Allocator) -> Result {
	// A seeded draft is moved in: this procedure owns and destroys it.
	d: Draft
	if seed == nil {
		d = draft_init(a)
	} else {
		d = seed^
		seed^ = {}
	}
	defer draft_destroy(&d)

	if consent {
		idx, ok := ask(it, "Set up Gauge",
			"Gauge reads usage log files that you choose, on this Mac only. It will remember the paths of the files you select in its private Application Support folder. It does not search your folders, sign in to anything or store log contents or credentials.",
			[]string{"Continue", "Cancel"})
		if !ok { return Result{status = .Invalid, reason = it.reason} }
		if idx != 0 { return Result{status = .Cancelled} }
	}

	phase := Phase.Provider
	if len(d.entries) > 0 { phase = .After_Add }
	notice := ""
	for {
		anchor := s.anchor
		switch phase {
		case .Provider:
			idx, ok := ask(it, "Choose a usage log", with_notice(notice, "Pick the kind of usage log to add."),
				[]string{"Claude", "Codex", "Antigravity", "Cancel"})
			notice = ""
			if !ok { return Result{status = .Invalid, reason = it.reason} }
			if idx == 3 { return Result{status = .Cancelled} }
			provider := Provider(idx + 1)
			path, pst, pok := ask_file(it, "Choose a usage log file")
			if !pok { return Result{status = .Invalid, reason = it.reason} }
			if pst == .Dismissed { continue }
			if !draft_add(&d, provider, path) { return Result{status = .Allocation} }
			if err := validate_selection(draft_view(&d, 0), &anchor, a); err != .None {
				draft_pop_log(&d)
				if err == .Allocation { return Result{status = .Allocation} }
				notice = file_notice(err)
				continue
			}
			phase = .After_Add
		case .After_Add:
			idx, ok := ask(it, "Usage logs", with_notice(notice, selection_summary(&d, a)),
				[]string{"Add Another", "Continue", "Back", "Cancel"})
			notice = ""
			if !ok { return Result{status = .Invalid, reason = it.reason} }
			switch idx {
			case 0: phase = .Provider
			case 1:
				phase = .Limits
				if d.limits_decided { phase = .Review }
			case 2:
				draft_pop_log(&d)
				if len(d.entries) == 0 { phase = .Provider }
			case: return Result{status = .Cancelled}
			}
		case .Limits:
			idx, ok := ask(it, "Rate limits file (optional)",
				with_notice(notice, "Optionally choose a rate limits file for credits and windows, or skip it."),
				[]string{"Choose File", "Skip", "Back", "Cancel"})
			notice = ""
			if !ok { return Result{status = .Invalid, reason = it.reason} }
			switch idx {
			case 0:
				path, pst, pok := ask_file(it, "Choose a rate limits file")
				if !pok { return Result{status = .Invalid, reason = it.reason} }
				if pst == .Dismissed { continue }
				if !draft_set_limits(&d, path) { return Result{status = .Allocation} }
				if err := validate_selection(draft_view(&d, 0), &anchor, a); err != .None {
					draft_clear_limits(&d)
					if err == .Allocation { return Result{status = .Allocation} }
					notice = file_notice(err)
					continue
				}
				phase = .Review
			case 1:
				if !draft_set_limits(&d, "") { return Result{status = .Allocation} }
				phase = .Review
			case 2: phase = .After_Add
			case: return Result{status = .Cancelled}
			}
		case .Review:
			idx, ok := ask(it, "Review and save", review_text(&d, a),
				[]string{"Save", "Back", "Start Over", "Cancel"})
			if !ok { return Result{status = .Invalid, reason = it.reason} }
			switch idx {
			case 0: return commit_draft(s, &d, base, a)
			case 1:
				draft_clear_limits(&d)
				phase = .Limits
			case 2:
				draft_clear(&d)
				phase = .Provider
			case: return Result{status = .Cancelled}
			}
		}
	}
}

// ---- commit ------------------------------------------------------------------------------

@(private)
commit_draft :: proc(s: ^Session, d: ^Draft, base: u32, a: mem.Allocator) -> Result {
	if base == max(u32) { return Result{status = .Stale, reason = .Revision} }
	next := base + 1
	sel := draft_view(d, next)
	anchor := s.anchor
	switch validate_selection(sel, &anchor, a) {
	case .None:
	case .IO: return Result{status = .IO}
	case .Allocation: return Result{status = .Allocation}
	case .Syntax, .Missing, .Unsafe, .Excluded, .Duplicate, .Conversation, .Count:
		return Result{status = .Invalid, reason = .Selection}
	}
	cfg, berr, perr := build_config(sel, s.state_dir, a)
	if berr == .Allocation { return Result{status = .Allocation} }
	if berr != .None { return Result{status = .Invalid, reason = .Parse, parse_error = perr} }
	data, eok := encode(sel, a)
	if !eok {
		gauge.destroy_config(&cfg)
		return Result{status = .Allocation}
	}
	defer delete(data, a)
	// The revision the session last read (0 when absent) must equal the base
	// the draft was made against; publish then rechecks the exact bytes.
	facts := Commit_Facts{approved = true, valid = true, lease = true, expected = base, stored = header_revision(s.snap.data)}
	if commit_verdict(facts, max(u32)) != .Allowed {
		gauge.destroy_config(&cfg)
		return Result{status = .Stale, reason = .Revision}
	}
	switch publish(s, data) {
	case .Committed: return ready(s, cfg, next, false)
	case .Uncertain: return ready(s, cfg, next, true)
	case .Stale:
		gauge.destroy_config(&cfg)
		return Result{status = .Stale}
	case .IO:
		gauge.destroy_config(&cfg)
		return Result{status = .IO, reason = .Publish}
	}
	gauge.destroy_config(&cfg)
	return Result{status = .IO}
}

// ---- text --------------------------------------------------------------------------------

@(private)
with_notice :: proc(notice, body: string) -> string {
	if notice == "" { return body }
	return strings.concatenate({notice, "\n\n", body}, context.temp_allocator) or_else body
}

@(private)
file_notice :: proc(e: File_Error) -> string {
	switch e {
	case .None: return ""
	case .Syntax: return "That path was not accepted: it must be an absolute, normalized path."
	case .Missing: return "That file does not exist."
	case .Unsafe: return "That file was not accepted: it must be a regular file reached without symbolic links."
	case .Excluded: return "That file belongs to Gauge's own storage and cannot be used."
	case .Duplicate: return "That file is already selected."
	case .Conversation: return "That Antigravity file was not accepted: it must be a transcript inside brain/<conversation id>/.system_generated/logs."
	case .Count: return "Too many files are selected."
	case .IO: return "That file could not be checked."
	case .Allocation: return "Out of memory."
	}
	return ""
}

@(private)
provider_name :: proc(v: Provider) -> string {
	switch v {
	case .Claude: return "Claude"
	case .Codex: return "Codex"
	case .Antigravity: return "Antigravity"
	}
	return "Unknown"
}

@(private)
selection_summary :: proc(d: ^Draft, a: mem.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for e in d.entries {
		strings.write_string(&b, provider_name(e.provider))
		strings.write_string(&b, ": ")
		strings.write_string(&b, e.path)
		strings.write_string(&b, "\n")
	}
	return strings.to_string(b)
}

@(private)
review_text :: proc(d: ^Draft, a: mem.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	strings.write_string(&b, selection_summary(d, a))
	if d.limits != "" {
		strings.write_string(&b, "Rate limits file: ")
		strings.write_string(&b, d.limits)
	} else {
		strings.write_string(&b, "Rate limits file: none")
	}
	strings.write_string(&b, "\n\nSave remembers these file paths in Gauge's private Application Support folder. Nothing is saved until you choose Save.")
	return strings.to_string(b)
}
