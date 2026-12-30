package onboarding

// Pure decision logic for first-launch source setup. Nothing in this file
// touches the OS: the draft, the commit decision and the finite model that
// the Quint trace replay drives are all deterministic and allocation-owned
// by the caller's allocator.

import "core:mem"
import "core:strings"
import gauge ".."

MARKER :: "GAUGESRC"
VERSION :: u8(1)
HEADER_BYTES :: len(MARKER) + 1
MAX_RECORD_BYTES :: 1 << 20
MAX_CALLBACKS :: 1024
STATE_FILE :: "selection-v1"
LOCK_FILE :: "gauge.lock"

// Wire tags. The conversation id of an Antigravity log is never stored; it
// is derived again from the canonical path on every load.
Provider :: enum u8 {
	Claude      = 1,
	Codex       = 2,
	Antigravity = 3,
}

provider_valid :: proc(v: Provider) -> bool {
	return v == .Claude || v == .Codex || v == .Antigravity
}

Entry :: struct {
	provider: Provider,
	path:     string, // owned by the selection's allocator
}

// A decoded or staged selection. entries and limits are owned.
Selection :: struct {
	revision: u32,
	entries:  []Entry,
	limits:   string, // "" when no rate limits file is approved
}

selection_destroy :: proc(sel: ^Selection, a: mem.Allocator) {
	for e in sel.entries {
		if e.path != "" { delete(e.path, a) }
	}
	if sel.entries != nil { delete(sel.entries, a) }
	if sel.limits != "" { delete(sel.limits, a) }
	sel^ = {}
}

// ---- commit decision ---------------------------------------------------------

Commit_Facts :: struct {
	approved: bool, // the user chose Save on the review step
	valid:    bool, // the staged selection passed validation and parse
	lease:    bool, // this process holds the single-writer lease
	expected: u32, // revision the draft was based on
	stored:   u32, // revision found in the store under the lease
}

Commit_Verdict :: enum u8 {
	Allowed,
	Denied, // missing approval, validation or lease
	Stale, // base revision no longer matches
	Overflow, // revision counter would wrap (or exceed cap)
}

// The one place that decides whether a publication may begin. Mirrors the
// Lean theorem in proofs/Commit.lean and the Quint commit action.
commit_verdict :: proc(f: Commit_Facts, limit: u32) -> Commit_Verdict {
	if !(f.approved && f.valid && f.lease) { return .Denied }
	if f.expected != f.stored { return .Stale }
	if f.stored >= limit { return .Overflow }
	return .Allowed
}

// ---- draft ---------------------------------------------------------------------

Draft :: struct {
	entries:        [dynamic]Entry, // owned paths
	limits:         string, // owned, "" when none
	limits_decided: bool, // the user answered the rate limits step
	allocator:      mem.Allocator,
}

draft_init :: proc(a: mem.Allocator) -> Draft {
	return Draft{entries = make([dynamic]Entry, 0, 8, a), allocator = a}
}

draft_destroy :: proc(d: ^Draft) {
	draft_clear(d)
	delete(d.entries)
	d^ = {}
}

// Start Over: clears the draft only, never anything published.
draft_clear :: proc(d: ^Draft) {
	for e in d.entries { delete(e.path, d.allocator) }
	clear(&d.entries)
	draft_clear_limits(d)
}

draft_clear_limits :: proc(d: ^Draft) {
	if d.limits != "" { delete(d.limits, d.allocator) }
	d.limits = ""
	d.limits_decided = false
}

Draft_Add :: enum u8 { Ok, Count, Allocation }

// .Count (the draft already holds gauge.MAX_FILES files) leaves the draft
// untouched and is distinct from an allocation failure.
draft_add :: proc(d: ^Draft, provider: Provider, path: string) -> Draft_Add {
	if len(d.entries) >= gauge.MAX_FILES { return .Count }
	owned, err := strings.clone(path, d.allocator)
	if err != nil { return .Allocation }
	_, aerr := append(&d.entries, Entry{provider = provider, path = owned})
	if aerr != nil {
		delete(owned, d.allocator)
		return .Allocation
	}
	return .Ok
}

draft_pop_log :: proc(d: ^Draft) {
	if len(d.entries) == 0 { return }
	e := pop(&d.entries)
	delete(e.path, d.allocator)
}

// path == "" records an explicit Skip.
draft_set_limits :: proc(d: ^Draft, path: string) -> bool {
	draft_clear_limits(d)
	if path != "" {
		owned, err := strings.clone(path, d.allocator)
		if err != nil { return false }
		d.limits = owned
	}
	d.limits_decided = true
	return true
}

draft_from :: proc(sel: Selection, a: mem.Allocator) -> (d: Draft, ok: bool) {
	d = draft_init(a)
	for e in sel.entries {
		if draft_add(&d, e.provider, e.path) != .Ok {
			draft_destroy(&d)
			return {}, false
		}
	}
	if !draft_set_limits(&d, sel.limits) {
		draft_destroy(&d)
		return {}, false
	}
	return d, true
}

// Borrowed view; valid until the draft changes.
draft_view :: proc(d: ^Draft, revision: u32) -> Selection {
	return Selection{revision = revision, entries = d.entries[:], limits = d.limits}
}

// ---- finite model ----------------------------------------------------------------
// Two contenders edit a source choice (0 = none, 1 and 2 = the two choices)
// against a published record. The model is deliberately tiny so Quint can
// check it exhaustively; the replay runner feeds ITF actions through
// model_apply, which calls the production commit_verdict.

Outcome :: enum u8 { None, Committed, Stale, Denied, Overflow, Failed }

Action :: enum u8 { Init, Acquire, Release, Edit, Approve, Cancel, Commit, Fail, External }

Model :: struct {
	published: u8,
	revision:  u32,
	holder:    u8, // 0 = nobody, otherwise contender number 1..2
	draft:     [2]u8,
	base:      [2]u32,
	approved:  [2]bool,
	last:      Outcome,
}

// who is a contender number (1..2). arg is a source choice (1..2).
// Raven checks every reachable state of onboarding.qnt, and replay compares this procedure
// with traces of that model. Change the model first when a transition changes.
model_apply :: proc(m: ^Model, act: Action, who: int, arg: u8, limit: u32) {
	i := who - 1
	if act != .Init && act != .External && (i < 0 || i > 1) { return }
	switch act {
	case .Init:
		m^ = {}
	case .Acquire:
		// A second launch while the lease is held performs no setup.
		if m.holder != 0 { m.last = .Denied; return }
		m.holder = u8(who)
		m.last = .None
	case .Release:
		if m.holder == u8(who) { m.holder = 0 }
		m.approved[i] = false
		m.last = .None
	case .Edit:
		if m.holder != u8(who) || arg < 1 || arg > 2 { m.last = .Denied; return }
		if m.draft[i] == 0 { m.base[i] = m.revision }
		m.draft[i] = arg
		m.approved[i] = false
		m.last = .None
	case .Approve:
		if m.draft[i] == 0 { m.last = .Denied; return }
		m.approved[i] = true
		m.last = .None
	case .Cancel:
		m.draft[i] = 0
		m.base[i] = 0
		m.approved[i] = false
		m.last = .None
	case .Commit:
		facts := Commit_Facts{
			approved = m.approved[i],
			valid    = m.draft[i] != 0,
			lease    = m.holder == u8(who),
			expected = m.base[i],
			stored   = m.revision,
		}
		switch commit_verdict(facts, limit) {
		case .Allowed:
			m.published = m.draft[i]
			m.revision += 1
			m.draft[i] = 0
			m.base[i] = 0
			m.approved[i] = false
			m.last = .Committed
		case .Denied: m.last = .Denied
		case .Stale: m.last = .Stale
		case .Overflow: m.last = .Overflow
		}
	case .Fail:
		// Any failure before the rename: the published record and the draft
		// survive, only the approval is withdrawn.
		m.approved[i] = false
		m.last = .Failed
	case .External:
		// An out-of-protocol writer replaced the owned record.
		if arg < 1 || arg > 2 { return }
		if m.revision >= limit { m.last = .Overflow; return }
		m.published = arg
		m.revision += 1
		m.last = .None
	}
}
