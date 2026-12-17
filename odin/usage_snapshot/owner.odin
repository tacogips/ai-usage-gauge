package usage_snapshot

import "core:mem"
import W "windows"

@(private)
stored_request :: struct {
	req: Request,
}

@(private)
mark :: struct {
	machine:  string, // owned
	epoch:    u64,
	generation: u64,
	observed: W.Instant,
	has_since: bool,
	since:    W.Instant,
	// High-water observed_through of accepted Fresh inputs only (N4):
	// a Stale input with a lower cutoff must not lower this bound.
	fresh_observed: W.Instant,
	has_fresh:      bool,
}

Owner :: struct {
	allocator:       mem.Allocator,
	limits:          Limits,
	initialized:     bool,
	exhausted:       bool,
	next_serial:     u64,
	has_pending:     bool,
	pending_serial:  u64,
	pending:         stored_request,
	has_published:   bool,
	published:       View,
	marks:           [dynamic]mark,
	has_last_rate:   bool,
	last_rate_rev:   u64,
	last_rate_book:  RateBook,
}

@(private)
valid_limits :: proc(l: Limits) -> bool {
	if l.max_machines == 0 || l.max_reports == 0 || l.max_events == 0 ||
	   l.max_selector_entries == 0 || l.max_rates == 0 || l.max_days == 0 ||
	   l.max_offset_segments == 0 || l.max_text_bytes == 0 || l.max_borrowed_text_bytes == 0 ||
	   l.max_pending_bytes == 0 || l.max_bank_bytes == 0 || l.max_scratch_bytes == 0 {
		return false
	}
	// Peak live payload: 2 pending + 2 banks + scratch <= 800 MiB (design I4).
	peak: u128 = 2 * u128(l.max_pending_bytes) + 2 * u128(l.max_bank_bytes) + u128(l.max_scratch_bytes)
	return peak <= 800 * 1024 * 1024
}

init :: proc(owner: ^Owner, limits: Limits, allocator: mem.Allocator) -> Error {
	if owner.initialized {
		return .InvalidState
	}
	if !valid_limits(limits) {
		return .InvalidLimits
	}
	a := allocator
	if a.procedure == nil {
		a = context.allocator
	}
	owner^ = Owner{allocator = a, limits = limits, initialized = true, next_serial = 1}
	owner.marks.allocator = a
	return .None
}

destroy :: proc(owner: ^Owner) {
	if !owner.initialized {
		owner^ = {}
		return
	}
	a := owner.allocator
	if owner.has_pending {
		free_stored_request(&owner.pending, a)
	}
	if owner.has_published {
		free_view(&owner.published, a)
	}
	for &m in owner.marks {
		if len(m.machine) > 0 {
			delete(m.machine, a)
		}
	}
	if owner.marks != nil {
		delete(owner.marks)
	}
	free_rate_book(&owner.last_rate_book, a)
	owner^ = {}
}

view :: proc(owner: ^Owner) -> (View, Error) {
	if !owner.initialized {
		return {}, .InvalidState
	}
	if !owner.has_published {
		return {}, .NoSnapshot
	}
	return owner.published, .None
}

cancel :: proc(owner: ^Owner, ticket: Ticket) -> Error {
	if !owner.initialized {
		return .InvalidState
	}
	if !ticket_may_publish(owner.has_pending, owner.pending_serial, ticket.serial) {
		return .StaleTicket
	}
	free_stored_request(&owner.pending, owner.allocator)
	owner.pending = {}
	owner.has_pending = false
	owner.pending_serial = 0
	return .None
}

@(private)
clone_str_a :: proc(s: string, a: mem.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	buf, err := make([]u8, len(s), a)
	if err != nil {
		return "", false
	}
	copy(buf, transmute([]u8)s)
	return string(buf), true
}

@(private)
free_str_a :: proc(s: string, a: mem.Allocator) {
	if len(s) > 0 {
		delete(transmute([]u8)s, a)
	}
}

@(private)
clone_opt :: proc(o: W.OptString, a: mem.Allocator) -> (W.OptString, bool) {
	if !o.present {
		return {}, true
	}
	v, ok := clone_str_a(o.value, a)
	return W.OptString{present = true, value = v}, ok
}

@(private)
free_opt :: proc(o: W.OptString, a: mem.Allocator) {
	if o.present {
		free_str_a(o.value, a)
	}
}

@(private)
free_rate_book :: proc(b: ^RateBook, a: mem.Allocator) {
	for e in b.entries {
		free_str_a(e.model, a)
	}
	if len(b.entries) > 0 {
		delete(b.entries, a)
	}
	b^ = {}
}

@(private)
clone_rate_book :: proc(src: RateBook, a: mem.Allocator) -> (RateBook, bool) {
	out := RateBook{revision = src.revision}
	if len(src.entries) == 0 {
		return out, true
	}
	entries, err := make([]RateEntry, len(src.entries), a)
	if err != nil {
		return {}, false
	}
	out.entries = entries
	for e, i in src.entries {
		entries[i] = e
		entries[i].model = ""
		v, ok := clone_str_a(e.model, a)
		if !ok {
			// Free only already-cloned entries; entries[i].model is still
			// borrowed from src and must never be freed here (bad free).
			for j in 0 ..< i {
				free_str_a(entries[j].model, a)
			}
			delete(entries, a)
			return {}, false
		}
		entries[i].model = v
	}
	return out, true
}

@(private)
free_stored_request :: proc(sr: ^stored_request, a: mem.Allocator) {
	r := &sr.req
	free_str_a(r.zone_id, a)
	if len(r.days) > 0 {
		delete(r.days, a)
	}
	if len(r.offsets) > 0 {
		delete(r.offsets, a)
	}
	free_rate_book(&r.rates, a)
	for b in r.bindings {
		free_str_a(b.machine, a)
		free_str_a(b.coverage.zone_id, a)
	}
	if len(r.bindings) > 0 {
		delete(r.bindings, a)
	}
	for sel in r.selectors {
		free_str_a(sel.machine, a)
		for d in sel.directories {
			free_str_a(d, a)
		}
		if len(sel.directories) > 0 {
			delete(sel.directories, a)
		}
	}
	if len(r.selectors) > 0 {
		delete(r.selectors, a)
	}
	sr^ = {}
}

@(private)
clone_request :: proc(src: Request, a: mem.Allocator, byte_cap: u64) -> (stored_request, Error) {
	// Charged size estimate before copying (design: no truncation to fit).
	charge: u64
	add :: proc(charge: ^u64, n: u64) -> bool {
		if n > max(u64) - charge^ {
			return false
		}
		charge^ += n
		return true
	}
	est_ok := add(&charge, u64(len(src.zone_id)) + u64(len(src.days)) * u64(size_of(W.DayBoundary)) +
		u64(len(src.offsets)) * u64(size_of(W.OffsetSegment)) +
		u64(len(src.bindings)) * u64(size_of(Binding)) + u64(len(src.selectors)) * u64(size_of(W.MachineSelector)) +
		u64(len(src.rates.entries)) * u64(size_of(RateEntry)))
	if !est_ok || charge > byte_cap {
		return {}, .LimitExceeded
	}
	for b in src.bindings {
		charge += u64(len(b.machine)) + u64(len(b.coverage.zone_id))
	}
	for sel in src.selectors {
		charge += u64(len(sel.machine)) + u64(len(sel.directories)) * u64(size_of(string))
		for d in sel.directories {
			charge += u64(len(d))
		}
	}
	for e in src.rates.entries {
		charge += u64(len(e.model))
	}
	if charge > byte_cap {
		return {}, .LimitExceeded
	}
	out: stored_request
	r := src
	out.req = r
	// Zero string/slice headers first; clone fills them below.
	out.req.zone_id = ""
	out.req.days = nil
	out.req.offsets = nil
	out.req.rates = {}
	out.req.bindings = nil
	out.req.selectors = nil
	ok := true
	if out.req.zone_id, ok = clone_str_a(src.zone_id, a); !ok {
		{ free_stored_request(&out, a); return {}, .AllocationFailure }
	}
	if len(src.days) > 0 {
		days, err := make([]W.DayBoundary, len(src.days), a)
		if err != nil {
			{ free_stored_request(&out, a); return {}, .AllocationFailure }
		}
		copy(days, src.days)
		out.req.days = days
	}
	if len(src.offsets) > 0 {
		offs, err := make([]W.OffsetSegment, len(src.offsets), a)
		if err != nil {
			{ free_stored_request(&out, a); return {}, .AllocationFailure }
		}
		copy(offs, src.offsets)
		out.req.offsets = offs
	}
	{
		rb, bok := clone_rate_book(src.rates, a)
		if !bok {
			{ free_stored_request(&out, a); return {}, .AllocationFailure }
		}
		out.req.rates = rb
	}
	if len(src.bindings) > 0 {
		bs, err := make([]Binding, len(src.bindings), a)
		if err != nil {
			{ free_stored_request(&out, a); return {}, .AllocationFailure }
		}
		out.req.bindings = bs
		for b, i in src.bindings {
			bs[i] = b
			bs[i].machine = ""
			bs[i].coverage.zone_id = ""
			if bs[i].machine, ok = clone_str_a(b.machine, a); !ok {
				{ free_stored_request(&out, a); return {}, .AllocationFailure }
			}
			if bs[i].coverage.zone_id, ok = clone_str_a(b.coverage.zone_id, a); !ok {
				{ free_stored_request(&out, a); return {}, .AllocationFailure }
			}
		}
	}
	if len(src.selectors) > 0 {
		ss, err := make([]W.MachineSelector, len(src.selectors), a)
		if err != nil {
			{ free_stored_request(&out, a); return {}, .AllocationFailure }
		}
		out.req.selectors = ss
		for sel, i in src.selectors {
			ss[i].machine = ""
			ss[i].directories = nil
			if ss[i].machine, ok = clone_str_a(sel.machine, a); !ok {
				{ free_stored_request(&out, a); return {}, .AllocationFailure }
			}
			if len(sel.directories) > 0 {
				dirs, derr := make([]string, len(sel.directories), a)
				if derr != nil {
					{ free_stored_request(&out, a); return {}, .AllocationFailure }
				}
				ss[i].directories = dirs
				for d, j in sel.directories {
					if dirs[j], ok = clone_str_a(d, a); !ok {
						{ free_stored_request(&out, a); return {}, .AllocationFailure }
					}
				}
			}
		}
	}
	return out, .None
}

@(private)
text_ok :: proc(owner: ^Owner, s: string) -> bool {
	return u64(len(s)) <= owner.limits.max_text_bytes
}

@(private)
shifted_date_ok :: proc(table: W.DayTable, offsets: []W.OffsetSegment, at: W.Instant, want: W.Date) -> bool {
	// B5: an offset hole at a checked instant is a rejection, never a pass.
	// Binary search over the strictly ordered segments (O(log Z)).
	off, ok := offset_at_bsearch(offsets, at)
	if !ok {
		return false
	}
	local := i128(at.secs) + i128(off)
	day_ord := local / i128(W.SECONDS_PER_DAY)
	if local < 0 && local % i128(W.SECONDS_PER_DAY) != 0 {
		day_ord -= 1
	}
	return i64(day_ord) == W.date_ordinal(want)
}

@(private)
validate_calendar :: proc(owner: ^Owner, req: Request) -> Error {
	lim := owner.limits
	if u64(len(req.days)) > lim.max_days {
		return .LimitExceeded
	}
	if u64(len(req.offsets)) > lim.max_offset_segments {
		return .LimitExceeded
	}
	table := W.DayTable{days = req.days}
	if e := W.day_table_validate(table); e != .None {
		return map_w_error(e)
	}
	if e := W.offsets_validate(req.offsets); e != .None {
		return map_w_error(e)
	}
	// Strictly ordered, non-overlapping segments before binary search.
	for i in 1 ..< len(req.offsets) {
		if W.instant_less(req.offsets[i].start, req.offsets[i - 1].end) {
			return .InvalidCalendar
		}
	}
	if len(req.days) == 0 {
		return .MissingBoundary
	}
	// Review note 8: shifted local date at [start, end-1ns] of each day and
	// at offset segment endpoints inside the table range.
	table_start := req.days[0].start
	table_end := req.days[len(req.days) - 1].end
	// B2: offsets must cover [table_start, table_end) contiguously; an
	// interior hole with no checked endpoint inside it is rejected here.
	{
		cursor := table_start
		for seg in req.offsets {
			if !W.instant_less(seg.end, table_end) || W.instant_less(cursor, seg.end) {
				if W.instant_less(cursor, seg.start) && W.instant_less(cursor, table_end) &&
				   W.instant_less(seg.start, table_end) {
					return .InvalidCalendar
				}
			}
			if W.instant_less(cursor, seg.end) {
				cursor = seg.end
			}
			if !W.instant_less(cursor, table_end) {
				break
			}
		}
		if W.instant_less(cursor, table_end) {
			return .InvalidCalendar
		}
	}
	for day in req.days {
		if !shifted_date_ok(table, req.offsets, day.start, day.date) {
			return .InvalidCalendar
		}
		last, lok := W.instant_sub_one_nano(day.end)
		if !lok || !shifted_date_ok(table, req.offsets, last, day.date) {
			return .InvalidCalendar
		}
	}
	for seg in req.offsets {
		pts := [2]W.Instant{seg.start, seg.end}
		for pi in 0 ..< 2 {
			at := pts[pi]
			if pi == 1 {
				v, lok := W.instant_sub_one_nano(seg.end)
				if !lok {
					continue
				}
				at = v
			}
			if W.instant_less(at, table_start) || !W.instant_less(at, table_end) {
				continue
			}
			idx, found := W.day_index_for_instant(table, at)
			if !found {
				continue
			}
			if !shifted_date_ok(table, req.offsets, at, table.days[idx].date) {
				return .InvalidCalendar
			}
		}
	}
	// Coverage + shifted-date checks for now, the selected interval and
	// the scheduled active interval (B5: at now, and table coverage of the
	// CustomHours active start, which aggregation_interval does not check).
	check_point :: proc(table: W.DayTable, offsets: []W.OffsetSegment, at: W.Instant) -> Error {
		idx, found := W.day_index_for_instant(table, at)
		if !found {
			return .MissingBoundary
		}
		if !shifted_date_ok(table, offsets, at, table.days[idx].date) {
			return .InvalidCalendar
		}
		return .None
	}
	if e := check_point(table, req.offsets, req.now); e != .None {
		return e
	}
	if W.instant_less(req.sel_start, req.sel_end) {
		last, lok := W.instant_sub_one_nano(req.sel_end)
		if !lok {
			return .MissingBoundary
		}
		if e := check_point(table, req.offsets, req.sel_start); e != .None {
			return e
		}
		if e := check_point(table, req.offsets, last); e != .None {
			return e
		}
	}
	// Scheduled active interval must be computable and table-covered.
	act_start, act_end, aerr := W.aggregation_interval(req.cycle, req.now, table, req.offsets)
	if aerr != .None {
		return map_w_error(aerr)
	}
	if e := check_point(table, req.offsets, act_start); e != .None {
		return e
	}
	if W.instant_less(act_start, act_end) && !W.instant_less(table_end, act_end) {
		// act_end inside (or at) the table end: its last instant is covered.
		last, lok := W.instant_sub_one_nano(act_end)
		if !lok {
			return .MissingBoundary
		}
		if e := check_point(table, req.offsets, last); e != .None {
			return e
		}
	}
	return .None
}

@(private)
validate_begin_shapes :: proc(owner: ^Owner, req: Request) -> Error {
	lim := owner.limits
	if !W.instant_valid(req.now) || !W.instant_valid(req.sel_start) || !W.instant_valid(req.sel_end) {
		return .InvalidTimestamp
	}
	if W.instant_less(req.sel_end, req.sel_start) {
		return .InvalidInput
	}
	if len(req.zone_id) == 0 || !text_ok(owner, req.zone_id) {
		return .InvalidInput
	}
	if u64(len(req.bindings)) > lim.max_machines {
		return .LimitExceeded
	}
	borrowed: u64 = u64(len(req.zone_id))
	for b in req.bindings {
		if len(b.machine) == 0 || !text_ok(owner, b.machine) || b.epoch == 0 {
			return .InvalidInput
		}
		if b.sources_mask == 0 || (b.sources_mask & ~SRC_ALL) != 0 {
			return .InvalidInput
		}
		if len(b.coverage.zone_id) == 0 || b.coverage.zone_id != req.zone_id {
			return .InvalidInput
		}
		if b.coverage.has_since && !W.instant_valid(w_instant(b.coverage.since)) {
			return .InvalidTimestamp
		}
		borrowed += u64(len(b.machine)) + u64(len(b.coverage.zone_id))
	}
	for i in 0 ..< len(req.bindings) {
		for j in i + 1 ..< len(req.bindings) {
			if req.bindings[i].machine == req.bindings[j].machine {
				return .InvalidInput
			}
		}
	}
	selector_entries: u64
	for sel in req.selectors {
		if len(sel.machine) == 0 || !text_ok(owner, sel.machine) {
			return .InvalidInput
		}
		selector_entries += 1
		borrowed += u64(len(sel.machine))
		for d in sel.directories {
			if !text_ok(owner, d) {
				return .InvalidInput
			}
			selector_entries += 1
			borrowed += u64(len(d))
		}
	}
	if selector_entries > lim.max_selector_entries {
		return .LimitExceeded
	}
	if borrowed > lim.max_borrowed_text_bytes {
		return .LimitExceeded
	}
	return .None
}

@(private)
validate_budget_and_rates :: proc(owner: ^Owner, req: Request) -> Error {
	lim := owner.limits
	if req.has_budget {
		d := req.budget
		if !W.decimal_valid(d) {
			return .InvalidDecimal
		}
		if d.neg || d.mag == 0 {
			return .InvalidInput
		}
		if _, ok := decimal_to_pico(d); !ok {
			return .InvalidDecimal
		}
	}
	book := req.rates
	if book.revision == 0 {
		return .InvalidRate
	}
	if u64(len(book.entries)) > lim.max_rates {
		return .LimitExceeded
	}
	for e in book.entries {
		if len(e.model) == 0 || !text_ok(owner, e.model) {
			return .InvalidRate
		}
		lower := true
		for i in 0 ..< len(e.model) {
			c := e.model[i]
			if (c >= 'A' && c <= 'Z') || c >= 0x80 {
				lower = false
			}
		}
		if !lower {
			return .InvalidRate
		}
		// Review note 4: reserved synthetic names never enter the book,
		// also behind a provider prefix (N4: bare_name check).
		if is_reserved_model(e.model) || is_reserved_model(bare_name(e.model)) {
			return .InvalidRate
		}
	}
	// Duplicate models via sorted indices + adjacent scan, O(K log K) (B5).
	if len(book.entries) > 1 {
		idx, ierr := W.make_indices(len(book.entries), owner.allocator)
		if ierr != .None {
			return .AllocationFailure
		}
		defer delete(idx, owner.allocator)
		ctx := Rate_Ctx{entries = book.entries}
		if se := W.sort_indices(idx, &ctx, rate_less, owner.allocator); se != .None {
			return map_w_error(se)
		}
		for i in 1 ..< len(idx) {
			if book.entries[idx[i - 1]].model == book.entries[idx[i]].model {
				return .InvalidRate
			}
		}
	}
	return .None
}

begin :: proc(owner: ^Owner, req: Request) -> (Ticket, Error) {
	if !owner.initialized {
		return {}, .InvalidState
	}
	if owner.exhausted || owner.next_serial == 0 {
		return {}, .Overflow
	}
	// Order: shapes, calendar/interval, budget, rates (design failure order).
	if e := validate_begin_shapes(owner, req); e != .None {
		return {}, e
	}
	if e := validate_calendar(owner, req); e != .None {
		return {}, e
	}
	if e := validate_budget_and_rates(owner, req); e != .None {
		return {}, e
	}
	copied, cerr := clone_request(req, owner.allocator, owner.limits.max_pending_bytes)
	if cerr != .None {
		return {}, cerr
	}
	serial := owner.next_serial
	if serial == max(u64) {
		owner.exhausted = true
		owner.next_serial = 0
	} else {
		owner.next_serial = serial + 1
	}
	if owner.has_pending {
		free_stored_request(&owner.pending, owner.allocator)
	}
	owner.pending = copied
	owner.has_pending = true
	owner.pending_serial = serial
	return Ticket{serial = serial}, .None
}
