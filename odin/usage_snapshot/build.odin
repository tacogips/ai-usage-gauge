package usage_snapshot

import "core:mem"
import S "../usage_sources"
import W "windows"

@(private)
stop_requested :: proc(stop: S.Stop) -> bool {
	return stop.should_stop != nil && stop.should_stop(stop.ctx)
}

@(private)
free_totals_rows :: proc(s: ^Summary, a: mem.Allocator) {
	for r in s.machines {
		free_str_a(r.machine, a)
	}
	if len(s.machines) > 0 {
		delete(s.machines, a)
	}
	for r in s.providers {
		free_str_a(r.provider, a)
	}
	if len(s.providers) > 0 {
		delete(s.providers, a)
	}
	for r in s.models {
		free_str_a(r.provider, a)
		free_str_a(r.model, a)
	}
	if len(s.models) > 0 {
		delete(s.models, a)
	}
	for r in s.details {
		free_str_a(r.machine, a)
		free_str_a(r.session_id, a)
		free_str_a(r.model, a)
		free_opt(r.directory, a)
		free_opt(r.effort, a)
	}
	if len(s.details) > 0 {
		delete(s.details, a)
	}
	s.machines = nil
	s.providers = nil
	s.models = nil
	s.details = nil
}

@(private)
free_view :: proc(v: ^View, a: mem.Allocator) {
	free_str_a(v.zone_id, a)
	for r in v.machines {
		free_str_a(r.machine, a)
		free_str_a(r.zone_id, a)
	}
	if len(v.machines) > 0 {
		delete(v.machines, a)
	}
	free_totals_rows(&v.selected, a)
	free_totals_rows(&v.active, a)
	for r in v.daily {
		free_str_a(r.machine, a)
		free_str_a(r.agent, a)
		free_str_a(r.model, a)
	}
	if len(v.daily) > 0 {
		delete(v.daily, a)
	}
	for r in v.sessions {
		free_str_a(r.machine, a)
		free_str_a(r.agent, a)
		free_str_a(r.model, a)
		free_opt(r.directory, a)
		free_opt(r.effort, a)
	}
	if len(v.sessions) > 0 {
		delete(v.sessions, a)
	}
	for r in v.hourly {
		free_str_a(r.machine, a)
		free_str_a(r.agent, a)
		free_str_a(r.model, a)
	}
	if len(v.hourly) > 0 {
		delete(v.hourly, a)
	}
	for r in v.six_hour {
		free_str_a(r.machine, a)
		free_str_a(r.agent, a)
		free_str_a(r.model, a)
	}
	if len(v.six_hour) > 0 {
		delete(v.six_hour, a)
	}
	for r in v.blocks {
		free_str_a(r.machine, a)
		for m in r.models {
			free_str_a(m, a)
		}
		if len(r.models) > 0 {
			delete(r.models, a)
		}
	}
	if len(v.blocks) > 0 {
		delete(v.blocks, a)
	}
	v^ = {}
}

// Design bound: every aggregate cost in picodollars (scale-12 magnitude)
// must stay <= 2^96-1. W.Decimal caps the normalized magnitude at 2^96,
// which is weaker for scale < 12 values, so convert back to picodollars.
@(private)
cost_within_pico_limit :: proc(d: W.Decimal) -> bool {
	if d.mag == 0 || int(d.scale) > 12 {
		return true
	}
	factor: u128 = 1
	for _ in 0 ..< (12 - int(d.scale)) {
		factor *= 10
	}
	return d.mag <= (PICO_LIMIT - 1) / factor
}

@(private)
totals_add_ev :: proc(t: ^Totals, ev: PricedEv) -> Error {
	parts := [5]u64{1, ev.input, ev.output, ev.creation, ev.read}
	_ = parts
	next_events := t.events
	if next_events == max(u64) {
		return .TokenOverflow
	}
	t.events += 1
	fields := [4]^u64{&t.input, &t.output, &t.creation, &t.read}
	vals := [4]u64{ev.input, ev.output, ev.creation, ev.read}
	for i in 0 ..< 4 {
		if fields[i]^ > max(u64) - vals[i] {
			return .TokenOverflow
		}
		fields[i]^ += vals[i]
	}
	if ev.unpriced {
		t.unpriced += 1
	}
	if ev.estimated {
		t.estimated += 1
	}
	if t.has_cost || ev.cost.mag != 0 || !ev.unpriced {
		c, cerr := W.decimal_add(t.cost, ev.cost)
		if cerr != .None {
			return map_w_error(cerr)
		}
		if !cost_within_pico_limit(c) {
			return .CostOverflow
		}
		t.cost = c
		t.has_cost = true
	}
	// total_tokens recomputed at fold end.
	return .None
}

@(private)
totals_finish :: proc(t: ^Totals) -> Error {
	s: u64
	vals4 := [4]u64{t.input, t.output, t.creation, t.read}
	for v in vals4 {
		if s > max(u64) - v {
			return .TokenOverflow
		}
		s += v
	}
	t.total_tokens = s
	// N2: uniform has_cost semantics — any group with events carries a
	// known (possibly zero) cost, matching DailyRow/SessionRow.
	if t.events > 0 {
		t.has_cost = true
	}
	return .None
}

@(private)
trimmed :: proc(s: string) -> string {
	lo := 0
	hi := len(s)
	for lo < hi && s[lo] <= ' ' {
		lo += 1
	}
	for hi > lo && s[hi - 1] <= ' ' {
		hi -= 1
	}
	return s[lo:hi]
}

@(private)
PricedEv :: struct {
	machine:       string, // borrowed from pending binding
	source:        S.Source,
	provider:      string,
	ts:            W.Instant,
	session_id:    string,
	model:         string,
	directory:     W.OptString,
	effort:        W.OptString,
	input:         u64,
	output:        u64,
	creation:      u64,
	read:          u64,
	cost:          W.Decimal,
	unpriced:      bool,
	estimated:     bool,
	invalid_split: bool,
}

@(private)
MachInfo :: struct {
	binding:     Binding,
	input:       Input,
	required:    bool,
	admitted:    bool,
	history_dyn: [dynamic]int, // into priced_all, scratch-owned
	sel_refs:    []int,
	act_refs:    []int,
	sel_dyn:     [dynamic]int,
	act_dyn:     [dynamic]int,
	tainted:     bool,
	reasons:     u32,
	counts:      S.Counts,
	report_count: u64,
	latest:      W.Instant,
	has_latest:  bool,
}

@(private)
in_interval :: proc(t, start, end: W.Instant) -> bool {
	return !W.instant_less(t, start) && W.instant_less(t, end)
}

@(private)
clip_interval :: proc(start, end, now: W.Instant) -> (W.Instant, W.Instant) {
	e := W.instant_min(end, now)
	if W.instant_less(e, start) {
		e = start
	}
	return start, e
}

@(private)
books_equal :: proc(a, b: RateBook, scratch: mem.Allocator) -> (bool, Error) {
	if len(a.entries) != len(b.entries) {
		return false, .None
	}
	ia, ea := W.make_indices(len(a.entries), scratch)
	if ea != .None {
		return false, .AllocationFailure
	}
	defer delete(ia, scratch)
	ib, eb := W.make_indices(len(b.entries), scratch)
	if eb != .None {
		return false, .AllocationFailure
	}
	defer delete(ib, scratch)
	ca := Rate_Ctx{entries = a.entries}
	cb := Rate_Ctx{entries = b.entries}
	if se := W.sort_indices(ia, &ca, rate_less, scratch); se != .None {
		return false, map_w_error(se)
	}
	if se := W.sort_indices(ib, &cb, rate_less, scratch); se != .None {
		return false, map_w_error(se)
	}
	for k in 0 ..< len(ia) {
		x := a.entries[ia[k]]
		y := b.entries[ib[k]]
		if x.model != y.model || x.input != y.input || x.output != y.output ||
		   x.has_read != y.has_read || x.read != y.read ||
		   x.has_5m != y.has_5m || x.five != y.five ||
		   x.has_1h != y.has_1h || x.oneh != y.oneh ||
		   x.has_upper_input != y.has_upper_input || x.upper_input != y.upper_input ||
		   x.has_upper_output != y.has_upper_output || x.upper_output != y.upper_output ||
		   x.has_upper_read != y.has_upper_read || x.upper_read != y.upper_read ||
		   x.has_upper_creation != y.has_upper_creation || x.upper_creation != y.upper_creation {
			return false, .None
		}
	}
	return true, .None
}

@(private)
Rate_Ctx :: struct {
	entries: []RateEntry,
}

rate_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Rate_Ctx)ctx
	return W.string_cmp(c.entries[a].model, c.entries[b].model) < 0
}

@(private)
Input_Ctx :: struct {
	inputs: []Input,
}

input_machine_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Input_Ctx)ctx
	return W.string_cmp(c.inputs[a].machine, c.inputs[b].machine) < 0
}

@(private)
Event_Ctx :: struct {
	events: []S.Event,
}

event_identity_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Event_Ctx)ctx
	ea := c.events[a]
	eb := c.events[b]
	if ea.source != eb.source {
		return ea.source < eb.source
	}
	if ea.session_id != eb.session_id {
		return W.string_cmp(ea.session_id, eb.session_id) < 0
	}
	if ea.request_id != eb.request_id {
		return W.string_cmp(ea.request_id, eb.request_id) < 0
	}
	return W.string_cmp(ea.message_id, eb.message_id) < 0
}

@(private)
same_identity_s :: proc(a, b: S.Event) -> bool {
	return a.source == b.source && a.session_id == b.session_id &&
		a.request_id == b.request_id && a.message_id == b.message_id
}

// ---- bank builder with byte charging ----

@(private)
section_wanted :: #force_inline proc(m: Section_Mask, f: Section_Flag) -> bool {
	return m == {} || f in m
}

@(private)
Builder :: struct {
	a:     mem.Allocator,
	cap:   u64,
	used:  u64,
	alloc_failed: bool,
	limit_exceeded: bool,
}

@(private)
builder_error :: proc(b: ^Builder) -> Error {
	if b.alloc_failed {
		return .AllocationFailure
	}
	if b.limit_exceeded {
		return .LimitExceeded
	}
	return .None
}

@(private)
bstr :: proc(b: ^Builder, s: string) -> string {
	if b.alloc_failed || b.limit_exceeded {
		return ""
	}
	if u64(len(s)) > b.cap || b.used > b.cap - u64(len(s)) {
		b.limit_exceeded = true
		return ""
	}
	b.used += u64(len(s))
	v, ok := clone_str_a(s, b.a)
	if !ok {
		b.alloc_failed = true
	}
	return v
}

@(private)
bopt :: proc(b: ^Builder, o: W.OptString) -> W.OptString {
	if !o.present {
		return {}
	}
	return W.OptString{present = true, value = bstr(b, o.value)}
}

@(private)
bcharge :: proc(b: ^Builder, n: u64) {
	if n > b.cap || b.used > b.cap - n {
		b.limit_exceeded = true
		return
	}
	b.used += n
}

@(private)
Ref_Ctx :: struct {
	evs: []PricedEv,
	refs: []int,
	mode: int, // 0 machine, 1 provider+model, 2 detail, 3 distinct-session, 4 ts
}

ref_cmp :: proc(c: ^Ref_Ctx, a, b: int) -> int {
	ea := c.evs[c.refs[a]]
	eb := c.evs[c.refs[b]]
	switch c.mode {
	case 0:
		if k := W.string_cmp(ea.machine, eb.machine); k != 0 { return k }
	case 1:
		if k := W.string_cmp(ea.provider, eb.provider); k != 0 { return k }
		if k := W.string_cmp(ea.model, eb.model); k != 0 { return k }
	case 2:
		if k := W.string_cmp(ea.machine, eb.machine); k != 0 { return k }
		if ea.source != eb.source { return -1 if ea.source < eb.source else 1 }
		if k := W.string_cmp(ea.session_id, eb.session_id); k != 0 { return k }
		if k := W.string_cmp(ea.model, eb.model); k != 0 { return k }
		if k := W.opt_string_cmp(ea.directory, eb.directory); k != 0 { return k }
		return W.opt_string_cmp(ea.effort, eb.effort)
	case 3:
		if k := W.string_cmp(ea.machine, eb.machine); k != 0 { return k }
		if ea.source != eb.source { return -1 if ea.source < eb.source else 1 }
		return W.string_cmp(trimmed(ea.session_id), trimmed(eb.session_id))
	case 4:
		return W.instant_cmp(ea.ts, eb.ts)
	}
	return 0
}

// refs here are positions into ctx.refs; sort_indices permutes the given
// index slice whose values are positions. We sort a copy of positions.
ref_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Ref_Ctx)ctx
	return ref_cmp(c, a, b) < 0
}

@(private)
sorted_ref_positions :: proc(evs: []PricedEv, refs: []int, mode: int, scratch: mem.Allocator) -> ([]int, Error) {
	pos, e := W.make_indices(len(refs), scratch)
	if e != .None {
		return nil, .AllocationFailure
	}
	ctx := Ref_Ctx{evs = evs, refs = refs, mode = mode}
	// sort_indices permutes pos values; comparator receives pos values
	// (positions), and ref_cmp indexes refs[] by them.
	if se := W.sort_indices(pos, &ctx, ref_less, scratch); se != .None {
		delete(pos, scratch)
		return nil, map_w_error(se)
	}
	return pos, .None
}

@(private)
coverage_quality :: proc(
	machs: []MachInfo, req_start, req_end: W.Instant, empty: bool,
) -> (CoverageQuality, u32) {
	reasons: u32
	if empty {
		return .Exact, reasons
	}
	required := 0
	overlap := false
	all_exact := true
	for m in machs {
		if !m.required {
			continue
		}
		required += 1
		inst := m.input
		if inst.status == .Missing || !m.admitted {
			all_exact = false
			if inst.status == .Missing {
				reasons |= Reason_MissingInput
			} else {
				reasons |= Reason_NotAdmitted
			}
			continue
		}
		if inst.status == .Stale {
			reasons |= Reason_Stale
			all_exact = false
		}
		obs := w_instant(inst.observed_through)
		cov_before := m.binding.coverage.has_since &&
			!W.instant_less(w_instant(m.binding.coverage.since), req_end)
		cov_after := !W.instant_less(req_start, obs)
		if !cov_before && !cov_after {
			overlap = true
		}
		// covers: since <= start (or no since) and observed >= end
		covers := ((!m.binding.coverage.has_since) ||
			W.instant_less(w_instant(m.binding.coverage.since), req_start) ||
			w_instant(m.binding.coverage.since) == req_start) &&
			(!W.instant_less(obs, req_end))
		if !covers {
			all_exact = false
			// B4: incomplete coverage is reported whenever a required
			// admitted machine does not cover, regardless of the running
			// overlap flag from earlier machines in byte order.
			reasons |= Reason_IncompleteCoverage
		}
		if m.tainted {
			all_exact = false
			// B4: carry only the taint bits actually recorded for this
			// machine, never fabricate the full taint set.
			reasons |= m.reasons & (Reason_Malformed | Reason_Oversized | Reason_MissingContext |
				Reason_Pending | Reason_Discarding)
		}
	}
	if required == 0 {
		return .Exact, reasons
	}
	if !overlap {
		// Admitted inputs exist (else NoData earlier) but none overlap.
		if reasons == 0 {
			reasons |= Reason_IncompleteCoverage
		}
		return .Unavailable, reasons
	}
	if all_exact {
		return .Exact, reasons
	}
	return .Partial, reasons
}

@(private)
build_summary :: proc(
	b: ^Builder,
	machs: []MachInfo,
	priced: []PricedEv,
	refs: []int,
	req_start, req_end, eff_start, eff_end: W.Instant,
	required_machines: []string,
	want_details: bool,
	scratch: mem.Allocator,
	stop: S.Stop,
) -> (Summary, Error) {
	out: Summary
	out.requested_start = req_start
	out.requested_end = req_end
	out.effective_start = eff_start
	out.effective_end = eff_end
	empty := !W.instant_less(eff_start, eff_end)
	quality, reasons := coverage_quality(machs, eff_start, eff_end, empty)
	out.quality = quality
	out.token_quality = quality
	out.reasons = reasons
	if quality == .Unavailable {
		out.cost_quality = .Unavailable
		out.session_quality = .Unavailable
		return out, .None
	}
	out.has_totals = true
	// Direct totals.
	tot: Totals
	for r in refs {
		if e := totals_add_ev(&tot, priced[r]); e != .None {
			return {}, e
		}
		if priced[r].unpriced {
			out.reasons |= Reason_Unpriced
		}
		if priced[r].estimated {
			out.reasons |= Reason_Estimated
		}
		if priced[r].invalid_split {
			out.reasons |= Reason_InvalidSplit
		}
	}
	if e := totals_finish(&tot); e != .None {
		return {}, e
	}
	if len(refs) == 0 {
		tot.has_cost = true
	}
	out.totals = tot
	// Machine rows: one per required machine, in byte order.
	if len(required_machines) > 0 {
		rows, err := make([]MachineTotal, len(required_machines), b.a)
		if err != nil {
			return {}, .AllocationFailure
		}
		// Assign before filling so every failure path below frees rows
		// plus any already-cloned machine strings (B2 leak fix).
		out.machines = rows
		for name, i in required_machines {
			rows[i].machine = bstr(b, name)
			mt: Totals
			for r in refs {
				if priced[r].machine == name {
					if e := totals_add_ev(&mt, priced[r]); e != .None {
						free_totals_rows(&out, b.a)
						return {}, e
					}
				}
			}
			// N2: per-machine has_cost, not global refs emptiness.
			if mt.events == 0 {
				mt.has_cost = true
			}
			if fe := totals_finish(&mt); fe != .None {
				free_totals_rows(&out, b.a)
				return {}, fe
			}
			rows[i].totals = mt
		}
		bcharge(b, u64(len(rows)) * u64(size_of(MachineTotal)))
	}
	// Provider / model / detail rows: propagate every error (B2); a failed
	// partition must never publish as an empty partition.
	{
		perr: Error
		out.providers, perr = build_partition_providers(b, priced, refs, scratch, stop)
		if perr != .None {
			free_totals_rows(&out, b.a)
			return {}, perr
		}
		out.models, perr = build_partition_models(b, priced, refs, scratch, stop)
		if perr != .None {
			free_totals_rows(&out, b.a)
			return {}, perr
		}
		if want_details {
			out.details, perr = build_partition_details(b, priced, refs, scratch, stop)
			if perr != .None {
				free_totals_rows(&out, b.a)
				return {}, perr
			}
		}
	}
	if berr := builder_error(b); berr != .None {
		free_totals_rows(&out, b.a)
		return {}, berr
	}
	// Distinct sessions over trimmed ids; blank sessions counted.
	blank: u64 = 0
	for r in refs {
		if len(trimmed(priced[r].session_id)) == 0 {
			blank += 1
		}
	}
	out.blank_sessions = blank
	if blank > 0 {
		out.reasons |= Reason_BlankSession
	}
	pos, perr := sorted_ref_positions(priced, refs, 3, scratch)
	if perr != .None {
		free_totals_rows(&out, b.a)
		return {}, perr
	}
	defer delete(pos, scratch)
	distinct_count: u64 = 0
	for i in 0 ..< len(pos) {
		ev := priced[refs[pos[i]]]
		key := trimmed(ev.session_id)
		if len(key) == 0 {
			continue
		}
		if i == 0 || !same_session_key(priced[refs[pos[i - 1]]], ev) {
			distinct_count += 1
		}
	}
	out.distinct_sessions = distinct_count
	out.has_distinct = true
	// Session quality.
	if distinct_count == 0 && blank > 0 {
		out.session_quality = .Unavailable
	} else if distinct_count == 0 && quality != .Exact {
		out.session_quality = .Unavailable
	} else if blank > 0 || quality != .Exact {
		out.session_quality = .Partial
	} else {
		out.session_quality = .Exact
	}
	// Cost quality.
	if quality == .Unavailable {
		out.cost_quality = .Unavailable
	} else if quality != .Exact || tot.unpriced > 0 || tot.estimated > 0 {
		out.cost_quality = .Partial
	} else {
		out.cost_quality = .Exact
	}
	return out, .None
}

@(private)
same_session_key :: proc(a, b: PricedEv) -> bool {
	return a.machine == b.machine && a.source == b.source &&
		trimmed(a.session_id) == trimmed(b.session_id)
}

@(private)
build_partition_providers :: proc(
	b: ^Builder, priced: []PricedEv, refs: []int, scratch: mem.Allocator, stop: S.Stop,
) -> ([]ProviderTotal, Error) {
	if len(refs) == 0 {
		return nil, .None
	}
	pos, e := sorted_ref_positions(priced, refs, 1, scratch)
	if e != .None {
		return nil, e
	}
	defer delete(pos, scratch)
	rows_dyn: [dynamic]ProviderTotal
	rows_dyn.allocator = b.a
	defer if rows_dyn != nil {
		// On success ownership transfers via slice conversion below; the
		// caller frees with delete(slice). Guarded by failed flag handling
		// in build_summary (b.failed frees rows). Here we delete on error
		// paths only; success path sets rows_dyn to nil manually.
	}
	cur: ProviderTotal
	have := false
	// flush clones cur's borrowed keys into builder storage and appends.
	// On append failure the just-cloned strings are freed here (B2 leak
	// fix); totals_finish errors propagate instead of being discarded.
	flush :: proc(b: ^Builder, dyn: ^[dynamic]ProviderTotal, cur: ^ProviderTotal, have: bool) -> Error {
		if !have {
			return .None
		}
		if fe := totals_finish(&cur.totals); fe != .None {
			return fe
		}
		cur.provider = bstr(b, cur.provider)
		if append(dyn, cur^) == 0 {
			free_str_a(cur.provider, b.a)
			return .AllocationFailure
		}
		bcharge(b, u64(size_of(ProviderTotal)))
		return .None
	}
	for i in 0 ..< len(pos) {
		if i % 1024 == 0 && stop_requested(stop) {
			for r in rows_dyn {
				free_str_a(r.provider, b.a)
			}
			delete(rows_dyn)
			return nil, .Cancelled
		}
		ev := priced[refs[pos[i]]]
		if !have || ev.provider != cur.provider {
			if fe := flush(b, &rows_dyn, &cur, have); fe != .None {
				for r in rows_dyn {
					free_str_a(r.provider, b.a)
				}
				delete(rows_dyn)
				return nil, fe
			}
			cur = ProviderTotal{provider = ev.provider}
			have = true
		}
		if te := totals_add_ev(&cur.totals, ev); te != .None {
			for r in rows_dyn {
				free_str_a(r.provider, b.a)
			}
			delete(rows_dyn)
			return nil, te
		}
	}
	if fe := flush(b, &rows_dyn, &cur, have); fe != .None {
		for r in rows_dyn {
			free_str_a(r.provider, b.a)
		}
		delete(rows_dyn)
		return nil, fe
	}
	out := rows_dyn[:]
	rows_dyn = {}
	return out, .None
}

@(private)
build_partition_models :: proc(
	b: ^Builder, priced: []PricedEv, refs: []int, scratch: mem.Allocator, stop: S.Stop,
) -> ([]ModelTotal, Error) {
	if len(refs) == 0 {
		return nil, .None
	}
	pos, e := sorted_ref_positions(priced, refs, 1, scratch)
	if e != .None {
		return nil, e
	}
	defer delete(pos, scratch)
	rows_dyn: [dynamic]ModelTotal
	rows_dyn.allocator = b.a
	cur: ModelTotal
	have := false
	flush :: proc(b: ^Builder, dyn: ^[dynamic]ModelTotal, cur: ^ModelTotal, have: bool) -> Error {
		if !have {
			return .None
		}
		if fe := totals_finish(&cur.totals); fe != .None {
			return fe
		}
		prov := cur.provider
		mod := cur.model
		cur.provider = bstr(b, prov)
		cur.model = bstr(b, mod)
		if append(dyn, cur^) == 0 {
			free_str_a(cur.provider, b.a)
			free_str_a(cur.model, b.a)
			return .AllocationFailure
		}
		bcharge(b, u64(size_of(ModelTotal)))
		return .None
	}
	for i in 0 ..< len(pos) {
		if i % 1024 == 0 && stop_requested(stop) {
			for r in rows_dyn {
				free_str_a(r.provider, b.a)
				free_str_a(r.model, b.a)
			}
			delete(rows_dyn)
			return nil, .Cancelled
		}
		ev := priced[refs[pos[i]]]
		if !have || ev.provider != cur.provider || ev.model != cur.model {
			if fe := flush(b, &rows_dyn, &cur, have); fe != .None {
				for r in rows_dyn {
					free_str_a(r.provider, b.a)
					free_str_a(r.model, b.a)
				}
				delete(rows_dyn)
				return nil, fe
			}
			cur = ModelTotal{provider = ev.provider, model = ev.model}
			have = true
		}
		if te := totals_add_ev(&cur.totals, ev); te != .None {
			for r in rows_dyn {
				free_str_a(r.provider, b.a)
				free_str_a(r.model, b.a)
			}
			delete(rows_dyn)
			return nil, te
		}
	}
	if fe := flush(b, &rows_dyn, &cur, have); fe != .None {
		for r in rows_dyn {
			free_str_a(r.provider, b.a)
			free_str_a(r.model, b.a)
		}
		delete(rows_dyn)
		return nil, fe
	}
	out := rows_dyn[:]
	rows_dyn = {}
	return out, .None
}

@(private)
build_partition_details :: proc(
	b: ^Builder, priced: []PricedEv, refs: []int, scratch: mem.Allocator, stop: S.Stop,
) -> ([]DetailRow, Error) {
	if len(refs) == 0 {
		return nil, .None
	}
	pos, e := sorted_ref_positions(priced, refs, 2, scratch)
	if e != .None {
		return nil, e
	}
	defer delete(pos, scratch)
	rows_dyn: [dynamic]DetailRow
	rows_dyn.allocator = b.a
	cur: DetailRow
	have := false
	flush :: proc(b: ^Builder, dyn: ^[dynamic]DetailRow, cur: ^DetailRow, have: bool) -> Error {
		if !have {
			return .None
		}
		if fe := totals_finish(&cur.totals); fe != .None {
			return fe
		}
		mach := cur.machine
		sess := cur.session_id
		mod := cur.model
		dir := cur.directory
		eff := cur.effort
		cur.machine = bstr(b, mach)
		cur.session_id = bstr(b, sess)
		cur.model = bstr(b, mod)
		cur.directory = bopt(b, dir)
		cur.effort = bopt(b, eff)
		if append(dyn, cur^) == 0 {
			free_str_a(cur.machine, b.a)
			free_str_a(cur.session_id, b.a)
			free_str_a(cur.model, b.a)
			free_opt(cur.directory, b.a)
			free_opt(cur.effort, b.a)
			return .AllocationFailure
		}
		bcharge(b, u64(size_of(DetailRow)))
		return .None
	}
	same :: proc(a: DetailRow, ev: PricedEv) -> bool {
		return a.machine == ev.machine && a.source == ev.source &&
			a.session_id == ev.session_id && a.model == ev.model &&
			W.opt_string_equal(a.directory, ev.directory) &&
			W.opt_string_equal(a.effort, ev.effort)
	}
	for i in 0 ..< len(pos) {
		if i % 1024 == 0 && stop_requested(stop) {
			free_detail_dyn(&rows_dyn, b.a)
			return nil, .Cancelled
		}
		ev := priced[refs[pos[i]]]
		if !have || !same(cur, ev) {
			if fe := flush(b, &rows_dyn, &cur, have); fe != .None {
				free_detail_dyn(&rows_dyn, b.a)
				return nil, fe
			}
			cur = DetailRow{
				machine = ev.machine, source = ev.source, session_id = ev.session_id,
				model = ev.model, directory = ev.directory, effort = ev.effort,
			}
			have = true
		}
		if te := totals_add_ev(&cur.totals, ev); te != .None {
			free_detail_dyn(&rows_dyn, b.a)
			return nil, te
		}
	}
	if fe := flush(b, &rows_dyn, &cur, have); fe != .None {
		free_detail_dyn(&rows_dyn, b.a)
		return nil, fe
	}
	out := rows_dyn[:]
	rows_dyn = {}
	return out, .None
}

// later - earlier >= secs (lexicographic, no overflow-prone addition).
@(private)
elapsed_at_least :: proc(later, earlier: W.Instant, secs: i64) -> bool {
	dsecs := i128(later.secs) - i128(earlier.secs)
	if dsecs > i128(secs) {
		return true
	}
	if dsecs == i128(secs) {
		return i64(later.nanos) >= i64(earlier.nanos)
	}
	return false
}

@(private)
offset_at_bsearch :: proc(offsets: []W.OffsetSegment, at: W.Instant) -> (i32, bool) {
	lo := 0
	hi := len(offsets)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if W.instant_less(at, offsets[mid].start) {
			hi = mid
		} else if !W.instant_less(at, offsets[mid].end) {
			lo = mid + 1
		} else {
			return offsets[mid].offset_seconds, true
		}
	}
	return 0, false
}

@(private)
GraphItem :: struct {
	date:    W.Date,
	day_idx: int,
	wall:    i64,
	bucket:  W.Instant,
	machine: string,
	agent:   string,
	model:   string,
	ev:      PricedEv,
}

@(private)
Graph_Ctx :: struct {
	items: []GraphItem,
	width: i64,
}

graph_item_cmp :: proc(c: ^Graph_Ctx, a, b: int) -> int {
	x := c.items[a]
	y := c.items[b]
	if k := W.date_ordinal(x.date) - W.date_ordinal(y.date); k != 0 {
		return -1 if k < 0 else 1
	}
	xw := x.wall - x.wall % c.width
	yw := y.wall - y.wall % c.width
	if xw != yw {
		return -1 if xw < yw else 1
	}
	if k := W.string_cmp(x.machine, y.machine); k != 0 { return k }
	if k := W.string_cmp(x.agent, y.agent); k != 0 { return k }
	return W.string_cmp(x.model, y.model)
}

graph_item_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Graph_Ctx)ctx
	return graph_item_cmp(c, a, b) < 0
}

@(private)
build_graph :: proc(
	b: ^Builder, items_in: []GraphItem, width: i64, scratch: mem.Allocator, stop: S.Stop,
) -> ([]GraphRow, Error) {
	if len(items_in) == 0 {
		return nil, .None
	}
	// items_in is read-only here: no per-call copy of the GraphItem slice.
	items := items_in
	pos, e := W.make_indices(len(items), scratch)
	if e != .None {
		return nil, .AllocationFailure
	}
	defer delete(pos, scratch)
	ctx := Graph_Ctx{items = items, width = width}
	if se := W.sort_indices(pos, &ctx, graph_item_less, scratch); se != .None {
		return nil, map_w_error(se)
	}
	rows: [dynamic]GraphRow
	rows.allocator = b.a
	cur: GraphRow
	have := false
	flush :: proc(b: ^Builder, dyn: ^[dynamic]GraphRow, cur: ^GraphRow, have: bool) -> Error {
		if !have {
			return .None
		}
		if fe := totals_finish(&cur.totals); fe != .None {
			return fe
		}
		mach := cur.machine
		ag := cur.agent
		mod := cur.model
		cur.machine = bstr(b, mach)
		cur.agent = bstr(b, ag)
		cur.model = bstr(b, mod)
		if append(dyn, cur^) == 0 {
			free_str_a(cur.machine, b.a)
			free_str_a(cur.agent, b.a)
			free_str_a(cur.model, b.a)
			return .AllocationFailure
		}
		bcharge(b, u64(size_of(GraphRow)))
		return .None
	}
	sameg :: proc(cur: GraphRow, it: GraphItem, width: i64) -> bool {
		return cur.date == it.date &&
			cur.wall_secs == it.wall - it.wall % width &&
			cur.machine == it.machine && cur.agent == it.agent && cur.model == it.model
	}
	free_graph_rows :: proc(rows: [dynamic]GraphRow, a: mem.Allocator) {
		for r in rows {
			free_str_a(r.machine, a)
			free_str_a(r.agent, a)
			free_str_a(r.model, a)
		}
	}
	for i in 0 ..< len(pos) {
		if i % 1024 == 0 && stop_requested(stop) {
			free_graph_rows(rows, b.a)
			delete(rows)
			return nil, .Cancelled
		}
		it := items[pos[i]]
		if !have || !sameg(cur, it, width) {
			if fe := flush(b, &rows, &cur, have); fe != .None {
				free_graph_rows(rows, b.a)
				delete(rows)
				return nil, fe
			}
			cur = GraphRow{
				date = it.date, wall_secs = it.wall - it.wall % width,
				bucket = it.bucket, machine = it.machine, agent = it.agent, model = it.model,
			}
			have = true
		}
		if te := totals_add_ev(&cur.totals, it.ev); te != .None {
			for r in rows {
				free_str_a(r.machine, b.a)
				free_str_a(r.agent, b.a)
				free_str_a(r.model, b.a)
			}
			delete(rows)
			return nil, te
		}
	}
	if fe := flush(b, &rows, &cur, have); fe != .None {
		free_graph_rows(rows, b.a)
		delete(rows)
		return nil, fe
	}
	out := rows[:]
	rows = {}
	return out, .None
}

@(private)
build_budget :: proc(req: Request, act: Summary) -> Budget {
	out: Budget
	// B4: budget quality is the spend (cost) quality, not coverage quality.
	out.quality = act.cost_quality
	if !req.has_budget {
		if act.has_totals {
			// Spend present, no cap: ratios/remaining omitted, overage 0.
			out.has_spent = true
			out.spent = act.totals.cost
			out.overage = W.Decimal{}
			out.has_overage = true
		}
		return out
	}
	cap_pico, cok := decimal_to_pico(req.budget)
	if !cok || cap_pico == 0 {
		return out // validated at begin; unreachable
	}
	out.has_cap = true
	out.cap = req.budget
	if !act.has_totals {
		// Review note 6: unavailable active summary => all derived absent.
		return out
	}
	spend_pico, sok := decimal_to_pico(act.totals.cost)
	if !sok {
		return out
	}
	out.has_spent = true
	out.spent = act.totals.cost
	if cap_pico >= spend_pico {
		rem, _ := pico_to_decimal(cap_pico - spend_pico)
		out.remaining = rem
		out.has_remaining = true
		out.overage = W.Decimal{}
	} else {
		out.remaining = W.Decimal{}
		out.has_remaining = true
		ov, _ := pico_to_decimal(spend_pico - cap_pico)
		out.overage = ov
	}
	out.has_overage = true
	// Percentage 100*S/B, visual min(S,B)/B, gcd-reduced (0/1 for zero).
	pnum: u128 = 100 * spend_pico
	out.pct_num, out.pct_den = ratio_reduce(pnum, cap_pico)
	out.has_pct = true
	vis := min(spend_pico, cap_pico)
	out.visual_num, out.visual_den = ratio_reduce(vis, cap_pico)
	out.has_visual = true
	return out
}

@(private)
to_w_events :: proc(priced: []PricedEv, refs: []int, scratch: mem.Allocator) -> ([]W.PricedEvent, Error) {
	if len(refs) == 0 {
		return nil, .None
	}
	out, err := make([]W.PricedEvent, len(refs), scratch)
	if err != nil {
		return nil, .AllocationFailure
	}
	for r, i in refs {
		ev := priced[r]
		out[i] = W.PricedEvent{
			timestamp = ev.ts, agent = ev.provider, model = ev.model,
			session_id = ev.session_id,
			input_tokens = ev.input, output_tokens = ev.output,
			cache_creation_tokens = ev.creation, cache_read_tokens = ev.read,
			directory = ev.directory, effort = ev.effort, cost = ev.cost,
		}
	}
	return out, .None
}

free_detail_dyn :: proc(dyn: ^[dynamic]DetailRow, a: mem.Allocator) {
	for r in dyn^ {
		free_str_a(r.machine, a)
		free_str_a(r.session_id, a)
		free_str_a(r.model, a)
		free_opt(r.directory, a)
		free_opt(r.effort, a)
	}
	if dyn^ != nil {
		delete(dyn^)
	}
	dyn^ = {}
}

// ---- scratch byte budget (H1) ----

@(private)
Scratch_Meter :: struct {
	inner:    mem.Allocator,
	live:     u64,
	cap:      u64,
	exceeded: bool,
}

@(private)
scratch_meter_allocator :: proc(m: ^Scratch_Meter) -> mem.Allocator {
	return mem.Allocator{procedure = scratch_meter_proc, data = m}
}

@(private)
scratch_meter_proc :: proc(
	allocator_data: rawptr, mode: mem.Allocator_Mode,
	size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	m := cast(^Scratch_Meter)allocator_data
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if size > 0 && (u64(size) > m.cap || m.live > m.cap - u64(size)) {
			m.exceeded = true
			return nil, .Out_Of_Memory
		}
		p, err := m.inner.procedure(m.inner.data, mode, size, alignment, old_memory, old_size, loc)
		if err == .None {
			m.live += u64(size)
		}
		return p, err
	case .Resize, .Resize_Non_Zeroed:
		old := u64(old_size) if old_memory != nil else 0
		if u64(size) > old {
			grow := u64(size) - old
			if grow > m.cap || m.live > m.cap - grow {
				m.exceeded = true
				return nil, .Out_Of_Memory
			}
		}
		p, err := m.inner.procedure(m.inner.data, mode, size, alignment, old_memory, old_size, loc)
		if err == .None {
			m.live = m.live - min(m.live, old) + u64(size)
		}
		return p, err
	case .Free:
		p, err := m.inner.procedure(m.inner.data, mode, size, alignment, old_memory, old_size, loc)
		if err == .None && old_memory != nil {
			m.live -= min(m.live, u64(old_size))
		}
		return p, err
	case .Free_All:
		p, err := m.inner.procedure(m.inner.data, mode, size, alignment, old_memory, old_size, loc)
		if err == .None {
			m.live = 0
		}
		return p, err
	case .Query_Features, .Query_Info:
		return m.inner.procedure(m.inner.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
finish_inner :: proc(
	owner: ^Owner, ticket: Ticket, req: Request, inputs: []Input,
	scratch: mem.Allocator, stop: S.Stop,
) -> (View, [dynamic]mark, RateBook, Error) {
	lim := owner.limits
	a := owner.allocator
	if stop_requested(stop) {
		return {}, {}, {}, .Cancelled
	}
	table := W.DayTable{days = req.days}
	act_sched_start, act_sched_end, aerr := W.aggregation_interval(req.cycle, req.now, table, req.offsets)
	if aerr != .None {
		return {}, {}, {}, map_w_error(aerr)
	}
	sel_eff_start, sel_eff_end := clip_interval(req.sel_start, req.sel_end, req.now)
	act_eff_start, act_eff_end := clip_interval(act_sched_start, act_sched_end, req.now)
	// Bounded lengths before allocation or sorting.
	total_events: u64
	total_reports: u64
	borrowed: u64
	bounded_seen: u64
	for inp in inputs {
		bounded_seen += 1
		if bounded_seen % 1024 == 0 && stop_requested(stop) {
			return {}, {}, {}, .Cancelled
		}
		if u64(len(inp.machine)) > lim.max_text_bytes {
			return {}, {}, {}, .InvalidInput
		}
		borrowed += u64(len(inp.machine))
		total_events += u64(len(inp.view.events))
		if total_events > lim.max_events {
			return {}, {}, {}, .LimitExceeded
		}
		total_reports += u64(len(inp.view.reports))
		if total_reports > lim.max_reports {
			return {}, {}, {}, .LimitExceeded
		}
		for ev in inp.view.events {
			bounded_seen += 1
			if bounded_seen % 1024 == 0 && stop_requested(stop) {
				return {}, {}, {}, .Cancelled
			}
			text_fields := [6]string{ev.session_id, ev.request_id, ev.message_id, ev.model, ev.directory, ev.effort}
			for s in text_fields {
				if u64(len(s)) > lim.max_text_bytes {
					return {}, {}, {}, .InvalidInput
				}
				borrowed += u64(len(s))
				if borrowed > lim.max_borrowed_text_bytes {
					return {}, {}, {}, .LimitExceeded
				}
			}
		}
		for r in inp.view.reports {
			if u64(len(r.path)) > lim.max_text_bytes {
				return {}, {}, {}, .InvalidInput
			}
			borrowed += u64(len(r.path))
			if borrowed > lim.max_borrowed_text_bytes {
				return {}, {}, {}, .LimitExceeded
			}
		}
	}
	if u64(len(inputs)) != u64(len(req.bindings)) {
		return {}, {}, {}, .InvalidInput
	}
	// Machine filter (scratch-owned, destroyed on every exit below).
	filter, ferr := W.machine_filter_build(req.selectors, scratch, scratch)
	if ferr != .None {
		return {}, {}, {}, map_w_error(ferr)
	}
	defer W.machine_filter_destroy(&filter, scratch)
	filter_active := W.machine_filter_active(filter)
	machine_listed :: proc(filter: W.MachineFilter, machine: string) -> bool {
		for m in filter.machines {
			if m == machine {
				return true
			}
		}
		return false
	}
	// Sort inputs by machine (byte order) for validation/processing.
	order, oerr := W.make_indices(len(inputs), scratch)
	if oerr != .None {
		return {}, {}, {}, .AllocationFailure
	}
	defer delete(order, scratch)
	ic := Input_Ctx{inputs = inputs}
	if se := W.sort_indices(order, &ic, input_machine_less, scratch); se != .None {
		return {}, {}, {}, map_w_error(se)
	}
	if stop_requested(stop) {
		return {}, {}, {}, .Cancelled
	}
	machs, merr := make([]MachInfo, len(order), scratch)
	if merr != nil {
		return {}, {}, {}, .AllocationFailure
	}
	defer delete(machs, scratch)
	required_machines_dyn: [dynamic]string
	required_machines_dyn.allocator = scratch
	defer delete(required_machines_dyn)
	// Validate in machine order.
	for pos_i in 0 ..< len(order) {
		inp := inputs[order[pos_i]]
		if pos_i > 0 && inputs[order[pos_i - 1]].machine == inp.machine {
			return {}, {}, {}, .InvalidInput
		}
		binding: Binding
		found := false
		for cand in req.bindings {
			if cand.machine == inp.machine {
				binding = cand
				found = true
				break
			}
		}
		if !found || inp.epoch != binding.epoch {
			return {}, {}, {}, .InvalidInput
		}
		mi := &machs[pos_i]
		mi.binding = binding
		mi.input = inp
		mi.required = !filter_active || machine_listed(filter, inp.machine)
		if mi.required {
			if append(&required_machines_dyn, inp.machine) == 0 {
				return {}, {}, {}, .AllocationFailure
			}
		}
		switch inp.status {
		case .Missing:
			if len(inp.view.events) > 0 || len(inp.view.reports) > 0 || inp.view.generation != 0 {
				return {}, {}, {}, .InvalidInput
			}
			mi.reasons |= Reason_MissingInput
		case .Fresh, .Stale:
			if inp.view.generation == 0 || !inp.has_observed {
				return {}, {}, {}, .InvalidInput
			}
			obs := w_instant(inp.observed_through)
			if !W.instant_valid(obs) || W.instant_less(req.now, obs) {
				return {}, {}, {}, .InvalidInput
			}
			if binding.coverage.has_since {
				since := w_instant(binding.coverage.since)
				if !W.instant_valid(since) || W.instant_less(obs, since) {
					return {}, {}, {}, .InvalidInput
				}
			}
			mi.admitted = inp.status == .Fresh ||
				(req.disposition == .Historical && inp.status == .Stale)
			if inp.status == .Stale && !mi.admitted {
				mi.reasons |= Reason_NotAdmitted
			}
			if inp.status == .Stale && mi.admitted {
				mi.reasons |= Reason_Stale
			}
			// Event structure validation.
			for ev, evi in inp.view.events {
				if evi % 1024 == 0 && stop_requested(stop) {
					return {}, {}, {}, .Cancelled
				}
				if (source_bit(ev.source) & binding.sources_mask) == 0 {
					return {}, {}, {}, .InvalidInput
				}
				if !W.instant_valid(w_instant(ev.timestamp)) || len(ev.model) == 0 {
					return {}, {}, {}, .InvalidInput
				}
			}
			for r, ri2 in inp.view.reports {
				if ri2 % 1024 == 0 && stop_requested(stop) {
					return {}, {}, {}, .Cancelled
				}
				if (source_bit(r.source) & binding.sources_mask) == 0 {
					return {}, {}, {}, .InvalidInput
				}
			}
			// Identity uniqueness within machine.
			if len(inp.view.events) > 1 {
				eorder, ee := W.make_indices(len(inp.view.events), scratch)
				if ee != .None {
					return {}, {}, {}, .AllocationFailure
				}
				ec := Event_Ctx{events = inp.view.events}
				se2 := W.sort_indices(eorder, &ec, event_identity_less, scratch)
				if se2 != .None {
					delete(eorder, scratch)
					return {}, {}, {}, map_w_error(se2)
				}
				dup := false
				for i in 1 ..< len(eorder) {
					if same_identity_s(inp.view.events[eorder[i - 1]], inp.view.events[eorder[i]]) {
						dup = true
						break
					}
				}
				delete(eorder, scratch)
				if dup {
					return {}, {}, {}, .InvalidInput
				}
			}
			// High-water mark. N4: Fresh inputs are fenced against the
			// Fresh-only high-water cutoff (fresh_observed); a Stale input
			// with a lower cutoff must not lower that bound.
			obs_w := w_instant(inp.observed_through)
			for m in owner.marks {
				if m.machine == inp.machine && m.epoch == inp.epoch {
					is_fresh := inp.status == .Fresh
					since_now := binding.coverage.has_since
					// B3: equal-generation identity is against the mark's
					// last observed_through (m.observed), which a
					// Historical Stale may have lowered; the Fresh-only
					// high-water (N4) still bounds increasing Fresh gens.
					same_bounds := since_now == m.has_since &&
						(!since_now || w_instant(binding.coverage.since) == m.since) &&
						obs_w == m.observed
					hw := Mark_HW{has_mark = true, gen = m.generation, obs = m.observed,
						has_fresh = m.has_fresh, fresh_obs = m.fresh_observed}
					if !hw_accepts(hw, is_fresh, inp.view.generation, obs_w, same_bounds) {
						return {}, {}, {}, .InvalidInput
					}
					break
				}
			}
			// Latest event strictly before min(now, observed), pre-filter.
			limit := W.instant_min(req.now, obs_w)
			for ev in inp.view.events {
				t := w_instant(ev.timestamp)
				if W.instant_less(t, limit) && (!mi.has_latest || W.instant_less(mi.latest, t)) {
					mi.latest = t
					mi.has_latest = true
				}
			}
			// Report aggregation (checked) and taint.
			cnt: S.Counts
			addc :: proc(dst: ^u64, v: u64) -> bool {
				if dst^ > max(u64) - v {
					return false
				}
				dst^ += v
				return true
			}
			for r in inp.view.reports {
				c := r.counts
				okc := addc(&cnt.blank, c.blank) && addc(&cnt.unrelated, c.unrelated) &&
					addc(&cnt.malformed, c.malformed) && addc(&cnt.oversized, c.oversized) &&
					addc(&cnt.context_rows, c.context_rows) && addc(&cnt.missing_context, c.missing_context) &&
					addc(&cnt.before_since, c.before_since) && addc(&cnt.candidate, c.candidate)
				if !okc {
					return {}, {}, {}, .TokenOverflow
				}
				if r.tail_state == .Pending {
					mi.tainted = true
					mi.reasons |= Reason_Pending
				}
				if r.tail_state == .Discarding {
					mi.tainted = true
					mi.reasons |= Reason_Discarding
				}
			}
			mi.counts = cnt
			mi.report_count = u64(len(inp.view.reports))
			if cnt.malformed > 0 {
				mi.tainted = true
				mi.reasons |= Reason_Malformed
			}
			if cnt.oversized > 0 {
				mi.tainted = true
				mi.reasons |= Reason_Oversized
			}
			if cnt.missing_context > 0 {
				mi.tainted = true
				mi.reasons |= Reason_MissingContext
			}
		}
	}
	// Rate revision monotonicity / exact equality. Scratch failure inside
	// books_equal is AllocationFailure, never conflated with InvalidRate.
	if owner.has_last_rate {
		if req.rates.revision < owner.last_rate_rev {
			return {}, {}, {}, .InvalidInput
		}
		if req.rates.revision == owner.last_rate_rev {
			equal, beerr := books_equal(owner.last_rate_book, req.rates, scratch)
			if beerr != .None {
				return {}, {}, {}, beerr
			}
			if !equal {
				return {}, {}, {}, .InvalidRate
			}
		}
	}
	// NoData (review note 7).
	admitted_required := 0
	for m in machs {
		if m.required && m.admitted {
			admitted_required += 1
		}
	}
	both_empty := !W.instant_less(sel_eff_start, sel_eff_end) &&
		!W.instant_less(act_eff_start, act_eff_end)
	if len(required_machines_dyn) > 0 && admitted_required == 0 && !both_empty {
		return {}, {}, {}, .NoData
	}
	if stop_requested(stop) {
		return {}, {}, {}, .Cancelled
	}
	// Sorted rate indices built once per finish (B5): per-event lookup is
	// binary search over book and fallback tables.
	book_idx, bidx_err := sorted_rate_indices(req.rates.entries, scratch)
	if bidx_err != .None {
		return {}, {}, {}, bidx_err
	}
	defer if len(book_idx) > 0 {
		delete(book_idx, scratch)
	}
	fb_idx: []int // nil: fallback_data is pre-sorted at compile time
	// Price history events for required admitted machines, in machine and
	// supplied-event order.
	priced_all: [dynamic]PricedEv
	priced_all.allocator = scratch
	defer delete(priced_all)
	// Registered before the pricing loop so early returns inside it
	// release every machine's scratch refs (B1).
	defer for &m in machs {
		if len(m.history_dyn) > 0 {
			delete(m.history_dyn)
		}
		if m.sel_dyn != nil {
			delete(m.sel_dyn)
		}
		if m.act_dyn != nil {
			delete(m.act_dyn)
		}
	}
	rows_seen: u64
	for &mi in machs {
		if !mi.required || !mi.admitted {
			continue
		}
		inp := mi.input
		obs := w_instant(inp.observed_through)
		mi.history_dyn.allocator = scratch
		for ev in inp.view.events {
			rows_seen += 1
			if rows_seen % 1024 == 0 && stop_requested(stop) {
				return {}, {}, {}, .Cancelled
			}
			t := w_instant(ev.timestamp)
			if mi.binding.coverage.has_since &&
			   W.instant_less(t, w_instant(mi.binding.coverage.since)) {
				continue
			}
			if !W.instant_less(t, obs) {
				continue
			}
			dir: W.OptString
			if ev.has_directory {
				dir = W.OptString{present = true, value = ev.directory}
			}
			eff: W.OptString
			if ev.has_effort {
				eff = W.OptString{present = true, value = ev.effort}
			}
			if !W.machine_filter_matches(filter, inp.machine, dir) {
				continue
			}
			pr, perr := price_event_idx(ev.source, ev.model, t.secs,
				ev.input_tokens, ev.output_tokens, ev.cache_creation_tokens,
				ev.cache_read_tokens, ev.cache_creation_5m_tokens, ev.cache_creation_1h_tokens,
				req.rates, book_idx, fb_idx, scratch)
			if perr != .None {
				return {}, {}, {}, perr
			}
			pev := PricedEv{
				machine = inp.machine, source = ev.source, provider = provider_of(ev.source),
				ts = t, session_id = ev.session_id, model = ev.model,
				directory = dir, effort = eff,
				input = ev.input_tokens, output = ev.output_tokens,
				creation = ev.cache_creation_tokens, read = ev.cache_read_tokens,
				cost = pr.cost, unpriced = pr.unpriced, estimated = pr.estimated,
				invalid_split = pr.invalid_split,
			}
			if append(&priced_all, pev) == 0 {
				return {}, {}, {}, .AllocationFailure
			}
			if append(&mi.history_dyn, len(priced_all) - 1) == 0 {
				return {}, {}, {}, .AllocationFailure
			}
			if pev.unpriced {
				mi.reasons |= Reason_Unpriced
			}
			if pev.estimated {
				mi.reasons |= Reason_Estimated
			}
			if pev.invalid_split {
				mi.reasons |= Reason_InvalidSplit
			}
		}
		mi.sel_dyn.allocator = scratch
		mi.act_dyn.allocator = scratch
		for r in mi.history_dyn {
			if in_interval(priced_all[r].ts, sel_eff_start, sel_eff_end) {
				if append(&mi.sel_dyn, r) == 0 {
					return {}, {}, {}, .AllocationFailure
				}
			}
			if in_interval(priced_all[r].ts, act_eff_start, act_eff_end) {
				if append(&mi.act_dyn, r) == 0 {
					return {}, {}, {}, .AllocationFailure
				}
			}
		}
		mi.sel_refs = mi.sel_dyn[:]
		mi.act_refs = mi.act_dyn[:]
	}
	// Global selected refs (for daily/graph) in machine order.
	sel_all: [dynamic]int
	sel_all.allocator = scratch
	defer delete(sel_all)
	act_all: [dynamic]int
	act_all.allocator = scratch
	defer delete(act_all)
	for m in machs {
		for r in m.sel_refs {
			if append(&sel_all, r) == 0 {
				return {}, {}, {}, .AllocationFailure
			}
		}
		for r in m.act_refs {
			if append(&act_all, r) == 0 {
				return {}, {}, {}, .AllocationFailure
			}
		}
	}
	if stop_requested(stop) {
		return {}, {}, {}, .Cancelled
	}
	// ---- bank assembly ----
	b := Builder{a = a, cap = lim.max_bank_bytes}
	out := View{}
	out.serial = ticket.serial
	out.now = req.now
	out.zone_id = bstr(&b, req.zone_id)
	out.zone_revision = req.zone_revision
	out.rate_revision = req.rates.revision
	out.disposition = req.disposition
	commit_err: Error
	// Machine rows.
	{
		rows, rerr := make([]MachineRow, len(machs), a)
		if rerr != nil {
			free_view(&out, a)
			return {}, {}, {}, .AllocationFailure
		}
		out.machines = rows
		bcharge(&b, u64(len(rows)) * u64(size_of(MachineRow)))
		for m, i in machs {
			row := &rows[i]
			row.machine = bstr(&b, m.binding.machine)
			row.zone_id = bstr(&b, m.binding.coverage.zone_id)
			row.epoch = m.binding.epoch
			row.status = m.input.status
			row.has_input = m.input.status != .Missing
			row.required = m.required
			row.included = m.required && m.admitted
			row.reasons = m.reasons
			if !m.required && m.input.status != .Missing {
				row.reasons |= Reason_Excluded
			}
			if m.input.status != .Missing {
				row.generation = m.input.view.generation
				row.has_generation = true
				row.observed_through = w_instant(m.input.observed_through)
				row.has_observed = m.input.has_observed
			}
			if m.binding.coverage.has_since {
				row.since = w_instant(m.binding.coverage.since)
				row.has_since = true
			}
			row.latest_event = m.latest
			row.has_latest = m.has_latest
			row.counts = m.counts
			row.report_count = m.report_count
			row.tainted = m.tainted
		}
	}
	// observed_min among required supplied inputs.
	for m in machs {
		if m.required && m.input.status != .Missing && m.input.has_observed {
			t := w_instant(m.input.observed_through)
			if !out.has_observed_min || W.instant_less(t, out.observed_min) {
				out.observed_min = t
				out.has_observed_min = true
			}
		}
	}
	// W cross-checks per machine and daily/session projections.
	daily_dyn: [dynamic]DailyRow
	daily_dyn.allocator = a
	sess_dyn: [dynamic]SessionRow
	sess_dyn.allocator = a
	blocks_dyn: [dynamic]BlockRow
	blocks_dyn.allocator = a
	proj_err: Error
	proj_ok := true
	for &mi in machs {
		if proj_ok == false {
			break
		}
		if !mi.required || !mi.admitted {
			continue
		}
		if stop_requested(stop) {
			proj_err = .Cancelled
			break
		}
		hist_w, herr := to_w_events(priced_all[:], mi.history_dyn[:], scratch)
		if herr != .None {
			proj_err = herr
			break
		}
		defer if hist_w != nil {
			delete(hist_w, scratch)
		}
		// exact_event_cost cross-checks (selected, then active).
		cfgs := [2][2]W.Instant{{sel_eff_start, sel_eff_end}, {act_eff_start, act_eff_end}}
		for cfg in cfgs {
			when ODIN_TEST || ODIN_DEBUG {
				// Debug/test-only cross-check against the W kernel; the
				// release path keeps only the direct bounded re-sum below.
				we, werr := W.exact_event_cost(hist_w, cfg[0], cfg[1], nil, scratch)
				if werr != .None {
					proj_err = map_w_error(werr)
					break
				}
			}
			direct: W.Decimal
			for r in mi.history_dyn[:] {
				ev := priced_all[r]
				if in_interval(ev.ts, cfg[0], cfg[1]) {
					c2, cerr := W.decimal_add(direct, ev.cost)
					if cerr != .None {
						proj_err = map_w_error(cerr)
						break
					}
					if !cost_within_pico_limit(c2) {
						proj_err = .CostOverflow
						break
					}
					direct = c2
				}
			}
			if proj_err != .None {
				break
			}
			when ODIN_TEST || ODIN_DEBUG {
				if direct != we {
					proj_err = .InvalidInput
					break
				}
			}
		}
		if proj_err != .None {
			break
		}
		// Daily/session projection via W on selected events.
		if len(mi.sel_refs) > 0 {
			sel_w, serr := to_w_events(priced_all[:], mi.sel_refs, scratch)
			if serr != .None {
				proj_err = serr
				break
			}
			agg, aerr2 := W.aggregate_events(sel_w, table, scratch, scratch)
			if sel_w != nil {
				delete(sel_w, scratch)
			}
			if aerr2 != .None {
				proj_err = map_w_error(aerr2)
				break
			}
			agg_bad := false
			for row in agg.daily {
				if !cost_within_pico_limit(row.cost) {
					agg_bad = true
				}
			}
			for row in agg.sessions {
				if !cost_within_pico_limit(row.cost) {
					agg_bad = true
				}
			}
			if agg_bad {
				W.aggregation_destroy(&agg)
				proj_err = .CostOverflow
				break
			}
			// Parallel unpriced/estimated counts per W row.
			d_unp, de1 := make([]u64, len(agg.daily), scratch)
			d_est, de2 := make([]u64, len(agg.daily), scratch)
			d_cnt, de3 := make([]u64, len(agg.daily), scratch)
			s_unp, se1 := make([]u64, len(agg.sessions), scratch)
			s_est, se2 := make([]u64, len(agg.sessions), scratch)
			s_cnt, se3 := make([]u64, len(agg.sessions), scratch)
			if de1 != nil || de2 != nil || de3 != nil || se1 != nil || se2 != nil || se3 != nil {
				// Free whichever count slices succeeded (B2 leak fix).
				if d_unp != nil { delete(d_unp, scratch) }
				if d_est != nil { delete(d_est, scratch) }
				if d_cnt != nil { delete(d_cnt, scratch) }
				if s_unp != nil { delete(s_unp, scratch) }
				if s_est != nil { delete(s_est, scratch) }
				if s_cnt != nil { delete(s_cnt, scratch) }
				W.aggregation_destroy(&agg)
				proj_err = .AllocationFailure
				break
			}
			d_ok := true
			d_cancelled := false
			for r, seli in mi.sel_refs {
				if seli % 1024 == 0 && stop_requested(stop) {
					d_cancelled = true
					break
				}
				ev := priced_all[r]
				di, dfound := W.day_index_for_instant(table, ev.ts)
				if !dfound {
					d_ok = false
					break
				}
				// Binary search daily rows by (day date, agent, model).
				lo, hi := 0, len(agg.daily)
				found_i := -1
				for lo < hi {
					mid := lo + (hi - lo) / 2
					row := agg.daily[mid]
					cmpd := W.date_ordinal(row.date) - W.date_ordinal(table.days[di].date)
					if cmpd == 0 {
						cmpd = i64(W.string_cmp(row.agent, ev.provider))
					}
					if cmpd == 0 {
						cmpd = i64(W.string_cmp(row.model, ev.model))
					}
					if cmpd < 0 {
						lo = mid + 1
					} else if cmpd > 0 {
						hi = mid
					} else {
						found_i = mid
						break
					}
				}
				if found_i < 0 {
					d_ok = false
					break
				}
				d_cnt[found_i] += 1
				if ev.unpriced {
					d_unp[found_i] += 1
				}
				if ev.estimated {
					d_est[found_i] += 1
				}
				// Session bucket.
				bucket := W.floor_multiple(ev.ts.secs, 900)
				lo2, hi2 := 0, len(agg.sessions)
				found_s := -1
				for lo2 < hi2 {
					mid2 := lo2 + (hi2 - lo2) / 2
					row := agg.sessions[mid2]
					cmp2: int
					if row.timestamp.secs != bucket {
						cmp2 = -1 if row.timestamp.secs < bucket else 1
					} else if kk := W.string_cmp(row.agent, ev.provider); kk != 0 {
						cmp2 = kk
					} else if kk2 := W.string_cmp(row.model, ev.model); kk2 != 0 {
						cmp2 = kk2
					} else if kk3 := W.opt_string_cmp(row.directory, ev.directory); kk3 != 0 {
						cmp2 = kk3
					} else {
						cmp2 = W.opt_string_cmp(row.effort, ev.effort)
					}
					if cmp2 < 0 {
						lo2 = mid2 + 1
					} else if cmp2 > 0 {
						hi2 = mid2
					} else {
						found_s = mid2
						break
					}
				}
				if found_s < 0 {
					d_ok = false
					break
				}
				s_cnt[found_s] += 1
				if ev.unpriced {
					s_unp[found_s] += 1
				}
				if ev.estimated {
					s_est[found_s] += 1
				}
			}
			if !d_ok || d_cancelled {
				delete(d_unp, scratch)
				delete(d_est, scratch)
				delete(d_cnt, scratch)
				delete(s_unp, scratch)
				delete(s_est, scratch)
				delete(s_cnt, scratch)
				W.aggregation_destroy(&agg)
				proj_err = .Cancelled if d_cancelled else .InvalidInput
				break
			}
			for row, i in agg.daily {
				if !section_wanted(req.sections, .Daily) {
					break
				}
				if i % 1024 == 0 && stop_requested(stop) {
					proj_err = .Cancelled
					break
				}
				tot := Totals{
					events = 0, input = row.input_tokens, output = row.output_tokens,
					creation = row.cache_creation_tokens, read = row.cache_read_tokens,
					total_tokens = row.total_tokens, unpriced = d_unp[i], estimated = d_est[i],
					cost = row.cost, has_cost = true,
				}
				// Event count accumulated per key during the binary-search
				// pass above (d_cnt), avoiding a per-row rescan of refs.
				tot.events = d_cnt[i]
				nrow := DailyRow{
					date = row.date, machine = bstr(&b, mi.binding.machine),
					agent = bstr(&b, row.agent), model = bstr(&b, row.model), totals = tot,
				}
				if append(&daily_dyn, nrow) == 0 {
					free_str_a(nrow.machine, a)
					free_str_a(nrow.agent, a)
					free_str_a(nrow.model, a)
					proj_err = .AllocationFailure
					break
				}
				bcharge(&b, u64(size_of(DailyRow)))
			}
			if proj_err == .None && section_wanted(req.sections, .Sessions) {
				for row, i in agg.sessions {
					if i % 1024 == 0 && stop_requested(stop) {
						proj_err = .Cancelled
						break
					}
					tot := Totals{
						input = row.input_tokens, output = row.output_tokens,
						creation = row.cache_creation_tokens, read = row.cache_read_tokens,
						total_tokens = row.total_tokens, unpriced = s_unp[i], estimated = s_est[i],
						cost = row.cost, has_cost = true,
					}
					// Event count accumulated per key above (s_cnt).
					tot.events = s_cnt[i]
					nrow := SessionRow{
						bucket = row.timestamp.secs, machine = bstr(&b, mi.binding.machine),
						agent = bstr(&b, row.agent), model = bstr(&b, row.model),
						directory = bopt(&b, row.directory), effort = bopt(&b, row.effort),
						totals = tot,
					}
					if append(&sess_dyn, nrow) == 0 {
						free_str_a(nrow.machine, a)
						free_str_a(nrow.agent, a)
						free_str_a(nrow.model, a)
						free_opt(nrow.directory, a)
						free_opt(nrow.effort, a)
						proj_err = .AllocationFailure
						break
					}
					bcharge(&b, u64(size_of(SessionRow)))
				}
			}
			delete(d_unp, scratch)
			delete(d_est, scratch)
			delete(d_cnt, scratch)
			delete(s_unp, scratch)
			delete(s_est, scratch)
			delete(s_cnt, scratch)
			W.aggregation_destroy(&agg)
			if proj_err != .None {
				break
			}
		}
		// Blocks (review note 2: skip entirely for empty selection).
		if section_wanted(req.sections, .Blocks) && W.instant_less(sel_eff_start, sel_eff_end) && len(mi.history_dyn[:]) > 0 {
			recs, berr := W.build_blocks(hist_w, sel_eff_start, sel_eff_end, scratch, scratch)
			if berr != .None {
				proj_err = map_w_error(berr)
				break
			}
			for rec in recs {
				if !cost_within_pico_limit(rec.cost) {
					proj_err = .CostOverflow
				}
			}
			if proj_err == .None && len(recs) > 0 {
				// B3 single O(N) pass over time-sorted history: compute each
				// regenerative block's last event plus per-block unpriced /
				// estimated / invalid-split flags, and the first proven
				// 5-hour quiet gap. A block is uncertain iff its chain starts
				// before that first quiet gap (or none exists): the prefix is
				// proven quiet at index 0 when there is no since (inception
				// coverage) or the first event is >= since+5h, and at index k
				// when adjacent events are >=5h apart. Any-event checks that
				// ignore intervening events are unsound and not used here.
				hist_pos, hperr := sorted_ref_positions(priced_all[:], mi.history_dyn[:], 4, scratch)
				if hperr != .None {
					proj_err = hperr
				}
				c_start: []W.Instant
				c_last: []W.Instant
				c_idx: []int
				c_unp: []bool
				c_est: []bool
				c_inv: []bool
				nb := 0
				first_quiet := -1
				if proj_err == .None {
					var1: mem.Allocator_Error
					c_start, var1 = make([]W.Instant, len(hist_pos), scratch)
					if var1 != nil { proj_err = .AllocationFailure }
				}
				if proj_err == .None {
					e1: mem.Allocator_Error
					c_last, e1 = make([]W.Instant, len(hist_pos), scratch)
					if e1 != nil { proj_err = .AllocationFailure }
				}
				if proj_err == .None {
					e1: mem.Allocator_Error
					c_idx, e1 = make([]int, len(hist_pos), scratch)
					if e1 != nil { proj_err = .AllocationFailure }
				}
				if proj_err == .None {
					e1: mem.Allocator_Error
					c_unp, e1 = make([]bool, len(hist_pos), scratch)
					if e1 != nil { proj_err = .AllocationFailure }
				}
				if proj_err == .None {
					e1: mem.Allocator_Error
					c_est, e1 = make([]bool, len(hist_pos), scratch)
					if e1 != nil { proj_err = .AllocationFailure }
				}
				if proj_err == .None {
					e1: mem.Allocator_Error
					c_inv, e1 = make([]bool, len(hist_pos), scratch)
					if e1 != nil { proj_err = .AllocationFailure }
				}
				if proj_err == .None && len(hist_pos) > 0 {
					ts_at :: proc(priced: []PricedEv, refs: []int, pos: []int, k: int) -> W.Instant {
						return priced[refs[pos[k]]].ts
					}
					if !mi.binding.coverage.has_since {
						first_quiet = 0
					} else if elapsed_at_least(ts_at(priced_all[:], mi.history_dyn[:], hist_pos, 0), w_instant(mi.binding.coverage.since), 5 * 3600) {
						first_quiet = 0
					}
					if first_quiet < 0 {
						for k in 1 ..< len(hist_pos) {
							if elapsed_at_least(ts_at(priced_all[:], mi.history_dyn[:], hist_pos, k), ts_at(priced_all[:], mi.history_dyn[:], hist_pos, k - 1), 5 * 3600) {
								first_quiet = k
								break
							}
						}
					}
					cur_start: W.Instant
					prev_ts: W.Instant
					cur_open := false
					for k in 0 ..< len(hist_pos) {
						if k % 1024 == 0 && stop_requested(stop) {
							proj_err = .Cancelled
							break
						}
						bev := priced_all[mi.history_dyn[:][hist_pos[k]]]
						ts := bev.ts
						opens := !cur_open || elapsed_at_least(ts, cur_start, 5 * 3600) || elapsed_at_least(ts, prev_ts, 5 * 3600)
						if opens {
							cur_start = W.Instant{secs = W.floor_multiple(ts.secs, 3600), nanos = 0}
							c_start[nb] = cur_start
							c_idx[nb] = k
							c_unp[nb] = false
							c_est[nb] = false
							c_inv[nb] = false
							nb += 1
							cur_open = true
						}
						c_last[nb - 1] = ts
						if bev.unpriced { c_unp[nb - 1] = true }
						if bev.estimated { c_est[nb - 1] = true }
						if bev.invalid_split { c_inv[nb - 1] = true }
						prev_ts = ts
					}
				}
				if proj_err == .None {
					ci := 0
					for rec in recs {
						for ci < nb && c_start[ci] != rec.timestamp {
							ci += 1
						}
						brow := BlockRow{
							machine = bstr(&b, mi.binding.machine),
							start = rec.timestamp, cost = rec.cost,
							quality = .Exact,
						}
						// Carry machine taint/stale reasons to the block (B3);
						// pricing reasons are per-block, not machine-global.
						brow.reasons |= mi.reasons & (Reason_Stale | Reason_Malformed | Reason_Oversized |
							Reason_MissingContext | Reason_Pending | Reason_Discarding)
						b_uncertain := true
						b_unp, b_est, b_inv := false, false, false
						if ci < nb {
							brow.last = c_last[ci]
							b_uncertain = first_quiet < 0 || c_idx[ci] < first_quiet
							b_unp = c_unp[ci]
							b_est = c_est[ci]
							b_inv = c_inv[ci]
							ci += 1
						} else {
							brow.last = rec.timestamp
						}
						if b_unp { brow.reasons |= Reason_Unpriced }
						if b_est { brow.reasons |= Reason_Estimated }
						if b_inv { brow.reasons |= Reason_InvalidSplit }
						if b_unp || b_est || b_inv || brow.reasons != 0 {
							brow.quality = .Partial
						}
						if b_uncertain {
							brow.uncertain_prefix = true
							brow.quality = .Partial
							brow.reasons |= Reason_UncertainBlockPrefix
						}
						if len(rec.models) > 0 {
							models, merr2 := make([]string, len(rec.models), a)
							if merr2 != nil {
								free_str_a(brow.machine, a)
								proj_err = .AllocationFailure
								break
							}
							for mname, j in rec.models {
								models[j] = bstr(&b, mname)
							}
							brow.models = models
							bcharge(&b, u64(len(models)) * u64(size_of(string)))
						}
						if append(&blocks_dyn, brow) == 0 {
							free_str_a(brow.machine, a)
							for mname in brow.models {
								free_str_a(mname, a)
							}
							if len(brow.models) > 0 {
								delete(brow.models, a)
							}
							proj_err = .AllocationFailure
							break
						}
						bcharge(&b, u64(size_of(BlockRow)))
					}
				}
				if c_start != nil { delete(c_start, scratch) }
				if c_last != nil { delete(c_last, scratch) }
				if c_idx != nil { delete(c_idx, scratch) }
				if c_unp != nil { delete(c_unp, scratch) }
				if c_est != nil { delete(c_est, scratch) }
				if c_inv != nil { delete(c_inv, scratch) }
				if hist_pos != nil { delete(hist_pos, scratch) }
			}
			if len(recs) > 0 {
				W.cost_records_destroy(recs, scratch)
			}
			if proj_err != .None {
				break
			}
		}
	}
	// Free daily/sess/blocks dynamics on all exits from here by ownership
	// transfer at the end; error paths below free them explicitly.
	if proj_err != .None {
		for r in daily_dyn {
			free_str_a(r.machine, a)
			free_str_a(r.agent, a)
			free_str_a(r.model, a)
		}
		delete(daily_dyn)
		for r in sess_dyn {
			free_str_a(r.machine, a)
			free_str_a(r.agent, a)
			free_str_a(r.model, a)
			free_opt(r.directory, a)
			free_opt(r.effort, a)
		}
		delete(sess_dyn)
		for r in blocks_dyn {
			free_str_a(r.machine, a)
			for m in r.models {
				free_str_a(m, a)
			}
			if len(r.models) > 0 {
				delete(r.models, a)
			}
		}
		delete(blocks_dyn)
		free_view(&out, a)
		return {}, {}, {}, proj_err
	}
	// Transfer ownership first, then sort in place: a sort scratch failure
	// propagates as AllocationFailure with the whole bank freed (B2),
	// never as silently unsorted rows.
	// B-22b: charge unused [dynamic] capacity against max_bank_bytes.
	bcharge(&b, u64(cap(daily_dyn) - len(daily_dyn)) * u64(size_of(DailyRow)))
	bcharge(&b, u64(cap(sess_dyn) - len(sess_dyn)) * u64(size_of(SessionRow)))
	bcharge(&b, u64(cap(blocks_dyn) - len(blocks_dyn)) * u64(size_of(BlockRow)))
	if berr0 := builder_error(&b); berr0 != .None {
		free_view(&out, a)
		for r in daily_dyn { free_str_a(r.machine, a); free_str_a(r.agent, a); free_str_a(r.model, a) }
		delete(daily_dyn)
		for r in sess_dyn {
			free_str_a(r.machine, a); free_str_a(r.agent, a); free_str_a(r.model, a)
			free_opt(r.directory, a); free_opt(r.effort, a)
		}
		delete(sess_dyn)
		for r in blocks_dyn {
			free_str_a(r.machine, a)
			for m in r.models { free_str_a(m, a) }
			if len(r.models) > 0 { delete(r.models, a) }
		}
		delete(blocks_dyn)
		return {}, {}, {}, berr0
	}
	out.daily = daily_dyn[:]
	daily_dyn = {}
	out.sessions = sess_dyn[:]
	sess_dyn = {}
	out.blocks = blocks_dyn[:]
	blocks_dyn = {}
	// Sort daily/session/blocks into displayed key order.
	if serr := sort_daily_rows(out.daily, scratch); serr != .None {
		free_view(&out, a)
		return {}, {}, {}, serr
	}
	if serr := sort_session_rows(out.sessions, scratch); serr != .None {
		free_view(&out, a)
		return {}, {}, {}, serr
	}
	if serr := sort_block_rows(out.blocks, scratch); serr != .None {
		free_view(&out, a)
		return {}, {}, {}, serr
	}
	// Graph rollups from selected events (review note 1).
	graph_items: [dynamic]GraphItem
	graph_items.allocator = scratch
	defer delete(graph_items)
	graph_err: Error
	want_graph := section_wanted(req.sections, .Hourly) || section_wanted(req.sections, .Six_Hour)
	for r, gi in sel_all {
		if !want_graph {
			break
		}
		if gi % 1024 == 0 && stop_requested(stop) {
			graph_err = .Cancelled
			break
		}
		ev := priced_all[r]
		off, ok := offset_at_bsearch(req.offsets, ev.ts)
		if !ok {
			graph_err = .MissingBoundary
			break
		}
		di, dfound := W.day_index_for_instant(table, ev.ts)
		if !dfound {
			graph_err = .MissingBoundary
			break
		}
		local := i128(ev.ts.secs) + i128(off)
		local_day := local / i128(W.SECONDS_PER_DAY)
		if local < 0 && local % i128(W.SECONDS_PER_DAY) != 0 {
			local_day -= 1
		}
		if i64(local_day) != W.date_ordinal(table.days[di].date) {
			graph_err = .InvalidCalendar
			break
		}
		wall := i64(local - local_day * i128(W.SECONDS_PER_DAY))
		bucket_h, bok := W.instant_add_seconds(table.days[di].start, wall - wall % 3600)
		if !bok {
			graph_err = .InvalidTimestamp
			break
		}
		item := GraphItem{
			date = table.days[di].date, day_idx = di, wall = wall,
			bucket = bucket_h, machine = ev.machine, agent = ev.provider,
			model = ev.model, ev = ev,
		}
		if append(&graph_items, item) == 0 {
			graph_err = .AllocationFailure
			break
		}
	}
	if graph_err != .None {
		free_view(&out, a)
		return {}, {}, {}, graph_err
	}
	hourly_rows: []GraphRow
	gerr: Error
	if section_wanted(req.sections, .Hourly) {
		hourly_rows, gerr = build_graph(&b, graph_items[:], 3600, scratch, stop)
	}
	if gerr != .None {
		free_view(&out, a)
		return {}, {}, {}, gerr
	}
	out.hourly = hourly_rows
	// Six-hour buckets reuse items; bucket field recomputed on fold via
	// wall, but GraphRow.bucket must be day_start + floored6. build_graph
	// stores item.bucket (hour bucket). Fix up after build by recomputing
	// from date: find day start+ (wall_secs).
	six_rows: []GraphRow
	gerr2: Error
	if section_wanted(req.sections, .Six_Hour) {
		six_rows, gerr2 = build_graph(&b, graph_items[:], 21600, scratch, stop)
	}
	if gerr2 != .None {
		free_view(&out, a)
		return {}, {}, {}, gerr2
	}
	out.six_hour = six_rows
	for i in 0 ..< len(out.six_hour) {
		di, dfound := W.day_index_for_date(table, out.six_hour[i].date)
		if dfound {
			bk, bok := W.instant_add_seconds(table.days[di].start, out.six_hour[i].wall_secs)
			if bok {
				out.six_hour[i].bucket = bk
			}
		}
	}
	// Summaries.
	required_list := required_machines_dyn[:]
	sel_sum, serr2 := build_summary(&b, machs, priced_all[:], sel_all[:],
		req.sel_start, req.sel_end, sel_eff_start, sel_eff_end, required_list,
		section_wanted(req.sections, .Details), scratch, stop)
	if serr2 != .None {
		free_view(&out, a)
		return {}, {}, {}, serr2
	}
	out.selected = sel_sum
	act_sum, serr3 := build_summary(&b, machs, priced_all[:], act_all[:],
		act_sched_start, act_sched_end, act_eff_start, act_eff_end, required_list,
		section_wanted(req.sections, .Details), scratch, stop)
	if serr3 != .None {
		// selected rows now owned by out; free_view handles both.
		free_view(&out, a)
		return {}, {}, {}, serr3
	}
	out.active = act_sum
	if section_wanted(req.sections, .Budget) {
		out.budget = build_budget(req, out.active)
	}
	// Machine reasons: blank sessions in either summary set.
	for &mi in machs {
		blank := false
		for r in mi.sel_refs {
			if len(trimmed(priced_all[r].session_id)) == 0 {
				blank = true
			}
		}
		for r in mi.act_refs {
			if len(trimmed(priced_all[r].session_id)) == 0 {
				blank = true
			}
		}
		if blank {
			mi.reasons |= Reason_BlankSession
		}
	}
	// Patch machine row reasons (rows already cloned; update in place).
	for i in 0 ..< len(out.machines) {
		out.machines[i].reasons = machs[i].reasons
		if !machs[i].required && machs[i].input.status != .Missing {
			out.machines[i].reasons |= Reason_Excluded
		}
	}
	// Block quality inherits selected quality when partial/unavailable,
	// and coverage reasons downgrading a block are carried onto it (B3/I4).
	for i in 0 ..< len(out.blocks) {
		if (out.selected.reasons & Reason_IncompleteCoverage) != 0 {
			out.blocks[i].reasons |= Reason_IncompleteCoverage
		}
		if out.blocks[i].quality == .Exact && out.selected.quality != .Exact {
			out.blocks[i].quality = out.selected.quality
		}
	}
	if berr := builder_error(&b); berr != .None {
		free_view(&out, a)
		return {}, {}, {}, berr
	}
	if stop_requested(stop) {
		free_view(&out, a)
		return {}, {}, {}, .Cancelled
	}
	// New marks.
	new_marks: [dynamic]mark
	new_marks.allocator = a
	for m in owner.marks {
		nm := m
		{
			cloned, cok := clone_str_a(m.machine, a)
			nm.machine = cloned
			_ = cok
		}
		if nm.machine == "" && len(m.machine) > 0 {
			// allocation failure cleanup
			for mm in new_marks {
				free_str_a(mm.machine, a)
			}
			delete(new_marks)
			free_view(&out, a)
			return {}, {}, {}, .AllocationFailure
		}
		if append(&new_marks, nm) == 0 {
			free_str_a(nm.machine, a)
			for mm in new_marks {
				free_str_a(mm.machine, a)
			}
			delete(new_marks)
			free_view(&out, a)
			return {}, {}, {}, .AllocationFailure
		}
	}
	for mi in machs {
		if mi.input.status == .Missing {
			continue
		}
		obs := w_instant(mi.input.observed_through)
		has_s := mi.binding.coverage.has_since
		since_v := w_instant(mi.binding.coverage.since) if has_s else W.Instant{}
		found_i := -1
		for mm, idx in new_marks {
			if mm.machine == mi.binding.machine && mm.epoch == mi.binding.epoch {
				found_i = idx
				break
			}
		}
		if found_i >= 0 {
			hw := hw_update(Mark_HW{has_mark = true, gen = new_marks[found_i].generation,
				obs = new_marks[found_i].observed, has_fresh = new_marks[found_i].has_fresh,
				fresh_obs = new_marks[found_i].fresh_observed},
				mi.input.status == .Fresh, mi.input.view.generation, obs)
			new_marks[found_i].generation = hw.gen
			new_marks[found_i].observed = hw.obs
			new_marks[found_i].has_since = has_s
			new_marks[found_i].since = since_v
			new_marks[found_i].fresh_observed = hw.fresh_obs
			new_marks[found_i].has_fresh = hw.has_fresh
		} else {
			cloned_m, _ := clone_str_a(mi.binding.machine, a)
			nm := mark{
				machine = cloned_m,
				epoch = mi.binding.epoch, generation = mi.input.view.generation,
				observed = obs, has_since = has_s, since = since_v,
				fresh_observed = obs if mi.input.status == .Fresh else W.Instant{},
				has_fresh = mi.input.status == .Fresh,
			}
			if len(mi.binding.machine) > 0 && nm.machine == "" {
				for mm in new_marks {
					free_str_a(mm.machine, a)
				}
				delete(new_marks)
				free_view(&out, a)
				return {}, {}, {}, .AllocationFailure
			}
			if append(&new_marks, nm) == 0 {
				free_str_a(nm.machine, a)
				for mm in new_marks {
					free_str_a(mm.machine, a)
				}
				delete(new_marks)
				free_view(&out, a)
				return {}, {}, {}, .AllocationFailure
			}
		}
	}
	new_book, bok2 := clone_rate_book(req.rates, a)
	if !bok2 {
		for mm in new_marks {
			free_str_a(mm.machine, a)
		}
		delete(new_marks)
		free_view(&out, a)
		return {}, {}, {}, .AllocationFailure
	}
	commit_err = .None
	_ = commit_err
	return out, new_marks, new_book, .None
}

@(private)
Daily_Ctx :: struct { rows: []DailyRow }
daily_row_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Daily_Ctx)ctx
	x := c.rows[a]
	y := c.rows[b]
	if k := W.date_ordinal(x.date) - W.date_ordinal(y.date); k != 0 { return k < 0 }
	if k := W.string_cmp(x.machine, y.machine); k != 0 { return k < 0 }
	if k := W.string_cmp(x.agent, y.agent); k != 0 { return k < 0 }
	return W.string_cmp(x.model, y.model) < 0
}

@(private)
sort_daily_rows :: proc(rows: []DailyRow, scratch: mem.Allocator) -> Error {
	if len(rows) < 2 { return .None }
	idx, e := W.make_indices(len(rows), scratch)
	if e != .None { return .AllocationFailure }
	defer delete(idx, scratch)
	ctx := Daily_Ctx{rows = rows}
	if se := W.sort_indices(idx, &ctx, daily_row_less, scratch); se != .None { return map_w_error(se) }
	tmp, aerr := make([]DailyRow, len(rows), scratch)
	if aerr != nil { return .AllocationFailure }
	defer delete(tmp, scratch)
	for i in 0 ..< len(rows) { tmp[i] = rows[idx[i]] }
	copy(rows, tmp)
	return .None
}

@(private)
Sess_Ctx :: struct { rows: []SessionRow }
sess_row_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Sess_Ctx)ctx
	x := c.rows[a]
	y := c.rows[b]
	if x.bucket != y.bucket { return x.bucket < y.bucket }
	if k := W.string_cmp(x.machine, y.machine); k != 0 { return k < 0 }
	if k := W.string_cmp(x.agent, y.agent); k != 0 { return k < 0 }
	if k := W.string_cmp(x.model, y.model); k != 0 { return k < 0 }
	if k := W.opt_string_cmp(x.directory, y.directory); k != 0 { return k < 0 }
	return W.opt_string_cmp(x.effort, y.effort) < 0
}

@(private)
sort_session_rows :: proc(rows: []SessionRow, scratch: mem.Allocator) -> Error {
	if len(rows) < 2 { return .None }
	idx, e := W.make_indices(len(rows), scratch)
	if e != .None { return .AllocationFailure }
	defer delete(idx, scratch)
	ctx := Sess_Ctx{rows = rows}
	if se := W.sort_indices(idx, &ctx, sess_row_less, scratch); se != .None { return map_w_error(se) }
	tmp, aerr := make([]SessionRow, len(rows), scratch)
	if aerr != nil { return .AllocationFailure }
	defer delete(tmp, scratch)
	for i in 0 ..< len(rows) { tmp[i] = rows[idx[i]] }
	copy(rows, tmp)
	return .None
}

@(private)
Block_Ctx2 :: struct { rows: []BlockRow }
block_row_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Block_Ctx2)ctx
	x := c.rows[a]
	y := c.rows[b]
	if k := W.instant_cmp(x.start, y.start); k != 0 { return k < 0 }
	return W.string_cmp(x.machine, y.machine) < 0
}

@(private)
sort_block_rows :: proc(rows: []BlockRow, scratch: mem.Allocator) -> Error {
	if len(rows) < 2 { return .None }
	idx, e := W.make_indices(len(rows), scratch)
	if e != .None { return .AllocationFailure }
	defer delete(idx, scratch)
	ctx := Block_Ctx2{rows = rows}
	if se := W.sort_indices(idx, &ctx, block_row_less, scratch); se != .None { return map_w_error(se) }
	tmp, aerr := make([]BlockRow, len(rows), scratch)
	if aerr != nil { return .AllocationFailure }
	defer delete(tmp, scratch)
	for i in 0 ..< len(rows) { tmp[i] = rows[idx[i]] }
	copy(rows, tmp)
	return .None
}

finish :: proc(owner: ^Owner, ticket: Ticket, inputs: []Input, stop: S.Stop, scratch: mem.Allocator) -> Error {
	if !owner.initialized {
		return .InvalidState
	}
	if !ticket_may_publish(owner.has_pending, owner.pending_serial, ticket.serial) {
		return .StaleTicket
	}
	sr := owner.pending
	owner.pending = {}
	owner.has_pending = false
	owner.pending_serial = 0
	defer free_stored_request(&sr, owner.allocator)
	sc := scratch
	if sc.procedure == nil {
		sc = owner.allocator
	}
	// H1 / B-10: enforce Limits.max_scratch_bytes with a byte-counting adapter.
	meter := Scratch_Meter{inner = sc, cap = owner.limits.max_scratch_bytes}
	new_view, new_marks, new_book, err := finish_inner(owner, ticket, sr.req, inputs, scratch_meter_allocator(&meter), stop)
	if err != .None {
		if meter.exceeded && err == .AllocationFailure {
			return .LimitExceeded
		}
		return err
	}
	if stop_requested(stop) {
		free_view(&new_view, owner.allocator)
		for mm in new_marks {
			free_str_a(mm.machine, owner.allocator)
		}
		delete(new_marks)
		free_rate_book(&new_book, owner.allocator)
		return .Cancelled
	}
	// Commit: swap published bank, marks and rate book.
	if owner.has_published {
		free_view(&owner.published, owner.allocator)
	}
	owner.published = new_view
	owner.has_published = true
	for mm in owner.marks {
		free_str_a(mm.machine, owner.allocator)
	}
	if owner.marks != nil {
		delete(owner.marks)
	}
	owner.marks = new_marks
	free_rate_book(&owner.last_rate_book, owner.allocator)
	owner.last_rate_book = new_book
	owner.last_rate_rev = new_book.revision
	owner.has_last_rate = true
	return .None
}



