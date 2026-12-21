package portable

import tm "../../tray_model"

// Portable host core: desired model token D, optional installed native token B,
// publication bookkeeping and the routing decision. No native types. The macOS
// adapter performs facade calls and reports scalar observations back through
// these procedures; replay and oracle call the same procedures.

MARKER :: u64(0x5452_4159_484F_5354) // "TRAYHOST"

Phase :: enum u8 {
	Zero,
	Detached,
	Synced,
	Behind,
	Closing,
}

Stage :: enum u8 {
	None,
	Guard,
	Init,
	Update,
	View,
	Map,
	Revision,
	Overflow,
	Attach,
	Replace,
	Poll,
	Route,
	Activate,
	Detach,
	Invalidate,
}

Outcome :: enum u8 {
	Ok,
	Empty,
	Wrong_Thread,
	Nil_Host,
	Misaligned,
	Busy,
	Dirty,
	Already_Initialized,
	Uninitialized,
	Closing,
	Already_Attached,
	Unpublished,
	Closed,
	Not_Attached,
	Nil_Input,
	Model_Error,
	Invalid_View,
	Revision_Exhausted,
	Native_Error,
	Lost_Ownership,
	Stale_Handle,
	Stale_Revision,
	Foreign_Instance,
	Stale_Generation,
	Unknown,
	Disabled,
}

// Single-use pending operation. At most one exists. A prepare procedure
// creates it and the matching finish procedure (commit_attach, commit_replace,
// finish_detach) or abandon_pending after a refused native call consumes it.
// Every other mutation and every routing step is refused with Busy while one
// is pending. Completion ends the read-only view loan: the View returned by
// the prepare step must not be used afterwards.
Pending :: enum u8 {
	None,
	Attach,
	Replace,
	Detach,
}

Model_Token :: struct {
	instance, generation: u64,
	closed:               bool,
}

Native_Token :: struct {
	slot:                                        u32,
	lifetime, revision, instance, generation:    u64,
	row_count:                                   u32,
}

// The macOS adapter embeds this and adds the raw facade status.
Report :: struct {
	outcome:                                                  Outcome,
	stage:                                                    Stage,
	phase:                                                    Phase,
	snapshot_valid, has_desired, has_installed, cleanup_complete: bool,
	desired:                                                  Model_Token,
	installed:                                                Native_Token,
	tm_attempted, model_accepted:                             bool,
	tm_error:                                                 tm.Error,
	changes:                                                  tm.Changes,
	intent:                                                   tm.Intent,
	si_attempted:                                             bool,
	overflow_observed, overflow, poll_attempted, event_consumed: bool,
	publication_attempted, publication_committed, detach_attempted: bool,
}

// Caller-owned, zeroed, heap-allocated. `scratch` is first so that an aligned
// start gives an aligned scratch.
Core :: struct #align(16) {
	scratch:      [tm.SCRATCH_BYTES]u8,
	marker:       u64,
	busy:         u64,
	closing:      u64,
	pending:      Pending,
	prepared:     Model_Token,
	has_desired:  bool,
	attached:     bool,
	desired:      Model_Token,
	installed:    Native_Token,
	model:        tm.Model,
}

// The event as observed from the facade. It carries no model stamp.
Event_In :: struct {
	slot:               u32,
	lifetime, revision: u64,
	id:                 u64,
}

fail :: proc(rep: ^Report, o: Outcome, s: Stage) {
	if rep.outcome == .Ok {
		rep.outcome = o
		rep.stage = s
	}
}

synced :: proc(c: ^Core) -> bool {
	return c.attached && c.desired.instance == c.installed.instance && c.desired.generation == c.installed.generation
}

phase_of :: proc(c: ^Core) -> Phase {
	switch {
	case c.marker != MARKER:
		return .Zero
	case c.closing != 0:
		return .Closing
	case !c.attached:
		return .Detached
	case synced(c):
		return .Synced
	}
	return .Behind
}

// Final state snapshot, taken after the guard is released.
snapshot :: proc(c: ^Core, rep: ^Report) {
	rep.snapshot_valid = true
	rep.phase = phase_of(c)
	rep.has_desired = c.has_desired
	rep.has_installed = c.attached
	rep.desired = c.desired
	rep.installed = c.installed
}

// Reads D from the model after an accepted update or activation.
refresh_desired :: proc(c: ^Core, rep: ^Report) -> bool {
	if c.pending != .None {
		fail(rep, .Busy, .Guard)
		return false
	}
	v, e := tm.view(&c.model)
	if e != .None {
		rep.tm_error = e
		fail(rep, .Model_Error, .View)
		return false
	}
	c.desired = Model_Token{v.instance, v.generation, v.closed}
	c.has_desired = true
	return true
}

// A publication is required only when attached and D differs from B.
needs_publication :: proc(c: ^Core) -> bool {
	return c.attached && !synced(c)
}

// Fetches and validates the view for a publication. `replacing` enforces the
// revision ceiling before any addition and before any native call.
begin_publication :: proc(c: ^Core, rep: ^Report, replacing: bool) -> (tm.View, bool) {
	if c.pending != .None {
		fail(rep, .Busy, .Guard)
		return {}, false
	}
	if c.attached != replacing {
		fail(rep, .Not_Attached if replacing else .Already_Attached, .Guard)
		return {}, false
	}
	v, e := tm.view(&c.model)
	if e != .None {
		rep.tm_error = e
		fail(rep, .Model_Error, .View)
		return {}, false
	}
	if me := check_view(v); me != .None {
		fail(rep, .Invalid_View, .Map)
		return {}, false
	}
	if replacing && c.installed.revision == max(u64) {
		fail(rep, .Revision_Exhausted, .Revision)
		return {}, false
	}
	c.prepared = Model_Token{v.instance, v.generation, v.closed}
	c.pending = .Replace if replacing else .Attach
	return v, true
}

// Consumes a pending operation after a refused or failed native call. B is
// not advanced. Returns false when nothing was pending.
abandon_pending :: proc(c: ^Core) -> bool {
	was := c.pending
	c.pending = .None
	return was != .None
}

// Starts a detach. Completed by finish_detach or abandon_pending.
prepare_detach :: proc(c: ^Core, rep: ^Report) -> bool {
	if c.pending != .None {
		fail(rep, .Busy, .Guard)
		return false
	}
	if !c.attached {
		fail(rep, .Not_Attached, .Guard)
		return false
	}
	c.pending = .Detach
	return true
}

prepared_matches :: proc(c: ^Core, v: tm.View) -> bool {
	return c.prepared.instance == v.instance && c.prepared.generation == v.generation && c.prepared.closed == v.closed
}

// Observed successful attach: revision starts at the returned lifetime.
// Requires the matching pending attach and consumes it.
commit_attach :: proc(c: ^Core, v: tm.View, slot: u32, lifetime: u64) -> bool {
	if c.pending != .Attach || c.attached || lifetime == 0 || !prepared_matches(c, v) {
		return false
	}
	c.pending = .None
	c.prepared = {}
	c.installed = Native_Token{slot, lifetime, lifetime, v.instance, v.generation, u32(len(v.entries))}
	c.attached = true
	return true
}

// Observed successful replacement: same handle, checked successor. Requires
// the matching pending replacement and consumes it.
commit_replace :: proc(c: ^Core, v: tm.View) -> bool {
	if c.pending != .Replace || !c.attached || !prepared_matches(c, v) {
		return false
	}
	c.pending = .None
	c.prepared = {}
	c.installed.revision += 1
	c.installed.instance = v.instance
	c.installed.generation = v.generation
	c.installed.row_count = u32(len(v.entries))
	return true
}

// Completes a prepared detach after the native call succeeded. Returns false
// and changes nothing unless a detach is pending.
finish_detach :: proc(c: ^Core) -> bool {
	if c.pending != .Detach || !c.attached {
		return false
	}
	lose_ownership(c)
	return true
}

// Unconditional teardown of authority (Invalid_Handle / Lost_Ownership). Also
// consumes any pending operation.
lose_ownership :: proc(c: ^Core) {
	c.pending = .None
	c.prepared = {}
	c.attached = false
	c.installed = {}
}

// Routing decision up to, not including, tm.activate. On success returns the
// complete stable string ID of the enabled Command/Check row. A borrowed ID is
// valid only until the next model operation.
route :: proc(c: ^Core, ev: Event_In, rep: ^Report) -> (id: string, ok: bool) {
	b := c.installed
	if c.pending != .None {
		fail(rep, .Busy, .Guard)
		return
	}
	if !c.attached || ev.slot != b.slot || ev.lifetime == 0 || ev.lifetime != b.lifetime {
		fail(rep, .Stale_Handle, .Route)
		return
	}
	if ev.revision == 0 || ev.revision != b.revision {
		fail(rep, .Stale_Revision, .Route)
		return
	}
	v, e := tm.view(&c.model)
	if e != .None {
		rep.tm_error = e
		fail(rep, .Model_Error, .View)
		return
	}
	if v.instance != b.instance {
		fail(rep, .Foreign_Instance, .Route)
		return
	}
	if v.generation != b.generation {
		fail(rep, .Stale_Generation, .Route)
		return
	}
	if v.closed {
		fail(rep, .Closed, .Route)
		return
	}
	count := min(int(b.row_count), len(v.entries))
	i, found := index_of(ev.id, count)
	if !found || v.entries[i].kind == .Separator || !published(v.entries[i].id) {
		fail(rep, .Unknown, .Route)
		return
	}
	en := v.entries[i]
	if (en.kind != .Command && en.kind != .Check) || !en.enabled {
		fail(rep, .Disabled, .Route)
		return
	}
	return en.id, true
}

// Activation of a routed ID with the bound token. Exactly one intent per
// success. D is refreshed from the model on success.
activate :: proc(c: ^Core, id: string, rep: ^Report) -> bool {
	if c.pending != .None {
		fail(rep, .Busy, .Guard)
		return false
	}
	rep.tm_attempted = true
	err, changes, intent := tm.activate(&c.model, c.installed.instance, c.installed.generation, id, c.scratch[:])
	if err != .None {
		rep.tm_error = err
		fail(rep, .Model_Error, .Activate)
		return false
	}
	rep.model_accepted = true
	rep.changes = changes
	rep.intent = intent
	return refresh_desired(c, rep)
}
