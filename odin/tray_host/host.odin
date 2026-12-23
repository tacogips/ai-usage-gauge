package tray_host

import "core:mem"
import si "gekko:status_item"
import tm "../tray_model"
import p "portable"

// Main-thread host connecting one Gauge model to at most one Gekko status
// item. Decisions live in `portable`; this layer performs facade calls and
// reports their scalar results back. See design.md.
//
// Contract: one owner serializes all calls on the process main thread. An
// intent exists only through the exact installed revision and the current,
// open model publication that supplied its rows. A committed model action
// returns its intent once, even when showing the result fails.

foreign import libsystem "system:System"
@(default_calling_convention = "c")
foreign libsystem {
	pthread_main_np :: proc() -> i32 ---
}

Phase :: p.Phase
Stage :: p.Stage
Outcome :: p.Outcome
Model_Token :: p.Model_Token
Native_Token :: p.Native_Token

// Portable report plus the raw status of the last facade call (valid when
// `si_attempted`).
Report :: struct {
	using base: p.Report,
	si_result:  si.Result,
}

@(private = "package")
Impl :: struct #align(16) {
	core: p.Core,
	fixture_updates: u64,
}

Host :: struct #align(16) {
	storage: [size_of(Impl)]u8,
}

#assert(align_of(Host) == tm.SCRATCH_ALIGN)
#assert(align_of(Impl) == 16)
#assert(size_of(Host) >= size_of(Impl))
#assert((offset_of(Host, storage) + offset_of(Impl, core) + offset_of(p.Core, scratch)) % tm.SCRATCH_ALIGN == 0)

@(private = "package")
impl :: proc(h: ^Host) -> ^Impl {
	return (^Impl)(h)
}

when ODIN_TEST {
	// Owned snapshot; callers can compare snapshots after the model reuses its buffers.
	Fixture_Installed_State :: struct {
		installed: Native_Token,
		pie_budget_checked: bool,
		strip1_len, strip2_len: int,
		strip1: [p.STRIP_MAX_W * p.STRIP_H * 4]u8,
		strip2: [p.STRIP_MAX_W * p.STRIP_H * 16]u8,
	}

	fixture_update_count :: proc(h: ^Host) -> (u64, bool) {
		if h == nil || uintptr(h) % 16 != 0 || pthread_main_np() != 1 {return 0, false}
		c := &impl(h).core
		if c.marker != p.MARKER || !c.attached || c.installed.lifetime == 0 || c.installed.revision == 0 {return 0, false}
		return impl(h).fixture_updates, true
	}

	fixture_installed_state :: proc(h: ^Host, out: ^Fixture_Installed_State) -> bool {
		if h == nil || out == nil {return false}
		c := &impl(h).core
		if c.marker != p.MARKER || !c.attached || c.installed.lifetime == 0 || c.installed.revision == 0 {return false}
		v, err := tm.view(&c.model)
		if err != .None || v.closed || v.instance != c.installed.instance || v.generation != c.installed.generation {return false}
		if len(v.strip.px1) == 0 || len(v.strip.px2) == 0 || len(v.strip.px1) > len(out.strip1) || len(v.strip.px2) > len(out.strip2) {return false}
		found := false
		checked := false
		for entry in v.entries {
			if entry.id == "pie_budget" && entry.enabled {
				found = true
				checked = entry.checked
				break
			}
		}
		if !found {return false}
		out^ = {}
		out.installed = c.installed
		out.pie_budget_checked = checked
		out.strip1_len = len(v.strip.px1)
		out.strip2_len = len(v.strip.px2)
		copy(out.strip1[:], v.strip.px1)
		copy(out.strip2[:], v.strip.px2)
		return true
	}

	// Owned copy of the last spec accepted by si.attach or si.update. Gekko has
	// no installed-menu readback; this is the exact projection it was given.
	Published_Row :: struct {
		separator: bool,
		id: u64,
		enabled, checked: bool,
		title_len: int,
		title: [p.MAX_LABEL]u8,
		image1, image2: int,
	}

	Published_Spec :: struct {
		count: int,
		sections: int,
		strip1, strip2: int,
		rows: [p.MAX_ROWS]Published_Row,
	}

	@(private = "package")
	last_published: Published_Spec

	@(private = "package")
	record_spec :: proc(spec: si.Spec) {
		out := &last_published
		out^ = {}
		out.sections = len(spec.sections)
		out.strip1 = len(spec.images.one.pixels)
		out.strip2 = len(spec.images.two.pixels)
		for sec in spec.sections {
			for r in sec.rows {
				if out.count >= p.MAX_ROWS {return}
				o := &out.rows[out.count]
				out.count += 1
				o.separator = r.kind == .Separator
				o.id = r.id
				o.enabled = r.enabled
				o.checked = r.checked
				o.title_len = copy(o.title[:], r.title)
				o.image1 = len(r.images.one.pixels)
				o.image2 = len(r.images.two.pixels)
			}
		}
	}

	fixture_published :: proc(out: ^Published_Spec) -> bool {
		if out == nil || last_published.sections == 0 {return false}
		out^ = last_published
		return true
	}

	// Delivers a native action id through the live status item (real polling).
	fixture_perform_id :: proc(h: ^Host, id: u64) -> bool {
		if h == nil {return false}
		c := &impl(h).core
		if !c.attached {return false}
		return si.test_perform_action(handle_of(c), id)
	}

	// Id of the first published row with this title, or 0.
	fixture_published_id :: proc(title: string) -> u64 {
		for i in 0 ..< last_published.count {
			r := &last_published.rows[i]
			if !r.separator && string(r.title[:r.title_len]) == title {return r.id}
		}
		return 0
	}

	// Forges an id that exists in the current model view but is not published.
	fixture_hidden_id :: proc(h: ^Host, entry_id: string) -> u64 {
		if h == nil {return 0}
		view, err := tm.view(&impl(h).core.model)
		if err != .None {return 0}
		for entry, i in view.entries {
			if entry.id == entry_id {return p.numeric_id(i)}
		}
		return 0
	}

	fixture_perform_pie_budget :: proc(h: ^Host) -> bool {
		if h == nil {return false}
		c := &impl(h).core
		if !c.attached {return false}
		view, err := tm.view(&c.model)
		if err != .None {return false}
		for entry, i in view.entries {
			if entry.id == "pie_budget" && entry.enabled {
				return si.test_perform_action(handle_of(c), p.numeric_id(i))
			}
		}
		return false
	}
}

// Test seam: observe or refuse a facade call just before it happens. A
// refusal must be a non-Ok, non-Invalid_Handle status. Never fabricates a
// successful observation or ownership loss.
@(private = "package")
Call :: enum u8 {
	Attach,
	Take_Overflow,
	Poll,
	Update,
	Detach,
}

when ODIN_TEST {
	@(private = "package")
	before_call: proc(call: Call, data: rawptr) -> si.Result
	@(private = "package")
	before_data: rawptr
}

@(private = "file")
seam :: proc(call: Call) -> (si.Result, bool) {
	when ODIN_TEST {
		if before_call != nil {
			r := before_call(call, before_data)
			if r != .Ok && r != .Invalid_Handle {
				return r, true
			}
		}
	}
	return .Ok, false
}

@(private = "file")
Op :: enum u8 {
	Init,
	Update,
	Attach,
	Poll,
	Resync,
	Detach,
	Invalidate,
}

@(private = "file")
enter :: proc(h: ^Host, op: Op, rep: ^Report) -> (c: ^p.Core, ok: bool) {
	if pthread_main_np() != 1 {
		p.fail(rep, .Wrong_Thread, .Guard)
		return
	}
	if h == nil {
		p.fail(rep, .Nil_Host, .Guard)
		return
	}
	if uintptr(h) % 16 != 0 {
		p.fail(rep, .Misaligned, .Guard)
		return
	}
	c = &impl(h).core
	switch {
	case c.marker == p.MARKER:
		if c.busy != 0 {
			p.fail(rep, .Busy, .Guard)
			return nil, false
		}
		if op == .Init {
			p.fail(rep, .Closing if c.closing != 0 else .Already_Initialized, .Guard)
			p.snapshot(c, rep)
			return nil, false
		}
		if c.closing != 0 && op != .Invalidate {
			p.fail(rep, .Closing, .Guard)
			p.snapshot(c, rep)
			return nil, false
		}
	case c.marker != 0:
		p.fail(rep, .Dirty, .Guard)
		return nil, false
	case:
		// Marker clear: the whole storage must be zero before it is trusted,
		// for every operation, not only init.
		bytes := mem.byte_slice(h, size_of(Host))
		for b in bytes {
			if b != 0 {
				p.fail(rep, .Dirty, .Guard)
				return nil, false
			}
		}
		if op == .Invalidate {
			return c, true // zero storage: idempotent no-op
		}
		if op != .Init {
			p.fail(rep, .Uninitialized, .Guard)
			p.snapshot(c, rep)
			return nil, false
		}
	}
	c.busy = 1
	return c, true
}

@(private = "file")
// Snapshot before returning. Odin copies named results before deferred calls run.
leave :: proc(c: ^p.Core, rep: ^Report) -> Report {
	c.busy = 0
	p.snapshot(c, rep)
	return rep^
}

@(private = "file")
handle_of :: proc(c: ^p.Core) -> si.Handle {
	return si.Handle{slot = c.installed.slot, lifetime = c.installed.lifetime}
}

// Invalid_Handle overrides ordinary preservation: authority is dropped and the
// report says so.
@(private = "file")
native_fail :: proc(c: ^p.Core, rep: ^Report, stage: Stage, res: si.Result) {
	if res == .Invalid_Handle {
		p.lose_ownership(c)
		p.fail(rep, .Lost_Ownership, stage)
	} else {
		p.fail(rep, .Native_Error, stage)
	}
}

@(private = "file")
observe_overflow :: proc(c: ^p.Core, rep: ^Report) -> bool {
	rep.si_attempted = true
	res := si.Result.Ok
	ov := false
	if r, refused := seam(.Take_Overflow); refused {
		res = r
	} else {
		ov, res = si.take_overflow(handle_of(c))
	}
	rep.si_result = res
	if res != .Ok {
		native_fail(c, rep, .Overflow, res)
		return false
	}
	rep.overflow_observed = true
	rep.overflow = ov
	return true
}

// Shared consumed-event transition; the publisher supplies the native boundary.
@(private = "file")
poll_event :: proc(c: ^p.Core, ev: p.Event_In, rep: ^Report, publisher: proc(^p.Core, ^Report)) {
 rep.event_consumed = true
 id, routed := p.route(c, ev, rep)
 if !routed {return}
 if !p.activate(c, id, rep) {return}
 if p.needs_publication(c) {publisher(c, rep)}
}

@(private = "file")
poll_publish :: proc(c: ^p.Core, rep: ^Report) {
 publish(c, rep, false)
}

// Publishes the current view: attach when `attaching`, otherwise one
// replacement. B advances only on a successful facade result.
@(private = "file")
publish :: proc(c: ^p.Core, rep: ^Report, attaching: bool) -> bool {
	v, ok := p.begin_publication(c, rep, !attaching)
	if !ok {
		return false
	}
	if !attaching && !rep.overflow_observed {
		if !observe_overflow(c, rep) {
			p.abandon_pending(c)
			return false
		}
	}
	rows: [p.MAX_ROWS]si.Row
	secs: [1]si.Section
	spec := map_spec(v, &rows, &secs)
	rep.publication_attempted = true
	rep.si_attempted = true
	if attaching {
		h: si.Handle
		res: si.Result
		if r, refused := seam(.Attach); refused {
			res = r
		} else {
			h, res = si.attach(spec)
		}
		rep.si_result = res
		if res != .Ok {
			p.abandon_pending(c)
			p.fail(rep, .Native_Error, .Attach)
			return false
		}
		if !p.commit_attach(c, v, h.slot, h.lifetime) {
			_ = si.detach(h) // do not leak the native handle
			p.abandon_pending(c)
			p.fail(rep, .Invalid_View, .Attach)
			return false
		}
	} else {
		res: si.Result
		if r, refused := seam(.Update); refused {
			res = r
		} else {
			when ODIN_TEST {
				// Core is the first field of the validated host implementation.
				(^Impl)(c).fixture_updates += 1
			}
			res = si.update(handle_of(c), spec)
		}
		rep.si_result = res
		if res != .Ok {
			p.abandon_pending(c)
			native_fail(c, rep, .Replace, res)
			return false
		}
		if !p.commit_replace(c, v) {
			p.abandon_pending(c)
			p.fail(rep, .Invalid_View, .Replace)
			return false
		}
	}
	rep.publication_committed = true
	when ODIN_TEST {
		record_spec(spec)
	}
	return true
}

// ---- public operations -------------------------------------------------------------

init :: proc(h: ^Host, instance: u64) -> (rep: Report) {
	c, ok := enter(h, .Init, &rep)
	if !ok {
		return
	}
	rep.tm_attempted = true
	if err := tm.init(&c.model, instance); err != .None {
		rep.tm_error = err
		p.fail(&rep, .Model_Error, .Init)
		return leave(c, &rep)
	}
	c.marker = p.MARKER
	return leave(c, &rep)
}

// Complete authoritative replacement. While detached only D is stored.
update :: proc(h: ^Host, input: ^tm.Input) -> (rep: Report) {
	c, ok := enter(h, .Update, &rep)
	if !ok {
		return
	}
	if c.has_desired && c.desired.closed {
		p.fail(&rep, .Closed, .Guard)
		return leave(c, &rep)
	}
	if input == nil {
		p.fail(&rep, .Nil_Input, .Guard)
		return leave(c, &rep)
	}
	rep.tm_attempted = true
	err, changes := tm.update(&c.model, input, c.scratch[:])
	if err != .None {
		rep.tm_error = err
		p.fail(&rep, .Model_Error, .Update)
		return leave(c, &rep)
	}
	rep.model_accepted = true
	rep.changes = changes
	if !p.refresh_desired(c, &rep) {
		return leave(c, &rep)
	}
	if p.needs_publication(c) {
		publish(c, &rep, false)
	}
	return leave(c, &rep)
}

attach :: proc(h: ^Host) -> (rep: Report) {
	c, ok := enter(h, .Attach, &rep)
	if !ok {
		return
	}
	switch {
	case c.attached:
		p.fail(&rep, .Already_Attached, .Guard)
	case !c.has_desired:
		p.fail(&rep, .Unpublished, .Guard)
	case c.desired.closed:
		p.fail(&rep, .Closed, .Guard)
	case:
		publish(c, &rep, true)
	}
	return leave(c, &rep)
}

// Observes overflow, polls once and routes at most one event.
poll_one :: proc(h: ^Host) -> (rep: Report) {
	c, ok := enter(h, .Poll, &rep)
	if !ok {
		return
	}
	if !c.attached {
		p.fail(&rep, .Not_Attached, .Guard)
		return leave(c, &rep)
	}
	if !observe_overflow(c, &rep) {
		return leave(c, &rep)
	}
	rep.poll_attempted = true
	rep.si_attempted = true
	ev: si.Event
	res: si.Result
	if r, refused := seam(.Poll); refused {
		res = r
	} else {
		ev, res = si.poll(handle_of(c))
	}
	rep.si_result = res
	if res == .Empty {
		rep.outcome = .Empty
		rep.stage = .Poll
		return leave(c, &rep)
	}
	if res != .Ok {
		native_fail(c, &rep, .Poll, res)
		return leave(c, &rep)
	}
	poll_event(c, p.Event_In{ev.handle.slot, ev.handle.lifetime, ev.revision, ev.id}, &rep, poll_publish)

	return leave(c, &rep)
}

// Publishes the current view if the installation is behind. Never mutates the
// model and never produces an intent.
resync :: proc(h: ^Host) -> (rep: Report) {
	c, ok := enter(h, .Resync, &rep)
	if !ok {
		return
	}
	if !c.attached {
		p.fail(&rep, .Not_Attached, .Guard)
		return leave(c, &rep)
	}
	if p.needs_publication(c) {
		publish(c, &rep, false)
	}
	return leave(c, &rep)
}

detach :: proc(h: ^Host) -> (rep: Report) {
	c, ok := enter(h, .Detach, &rep)
	if !ok {
		return
	}
	if !c.attached {
		return leave(c, &rep)
	}
	if !observe_overflow(c, &rep) {
		return leave(c, &rep)
	}
	do_detach(c, &rep)
	return leave(c, &rep)
}

@(private = "file")
do_detach :: proc(c: ^p.Core, rep: ^Report) -> bool {
	if !p.prepare_detach(c, rep) {
		return false
	}
	rep.detach_attempted = true
	rep.si_attempted = true
	res: si.Result
	if r, refused := seam(.Detach); refused {
		res = r
	} else {
		res = si.detach(handle_of(c))
	}
	rep.si_result = res
	if res != .Ok {
		p.abandon_pending(c)
		native_fail(c, rep, .Detach, res)
		return false
	}
	if !p.finish_detach(c) {
		p.fail(rep, .Invalid_View, .Detach)
		return false
	}
	return true
}

// Idempotent teardown. Routing is revoked first; cleanup incomplete leaves the
// host Closing so that invalidate can be retried.
invalidate :: proc(h: ^Host) -> (rep: Report) {
	c, ok := enter(h, .Invalidate, &rep)
	if !ok {
		return
	}
	if c.marker != p.MARKER {
		rep.cleanup_complete = true
		p.snapshot(c, &rep)
		return
	}
	c.busy = 1
	c.closing = 1
	if c.attached {
		if !observe_overflow(c, &rep) && c.attached {
			leave(c, &rep)
			return
		}
		if c.attached && !do_detach(c, &rep) && c.attached {
			leave(c, &rep)
			return
		}
	}
	tm.invalidate(&c.model)
	mem.zero(h, size_of(Host))
	rep.cleanup_complete = true
	p.snapshot(c, &rep)
	return
}

set_defer_display :: proc(h: ^Host, enabled: bool) {
	rep: Report
	c, ok := enter(h, .Update, &rep)
	if !ok {
		return
	}
	tm.set_defer_display(&c.model, enabled)
	leave(c, &rep)
}
