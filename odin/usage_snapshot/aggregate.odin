package usage_snapshot

import "core:mem"
import S "../usage_sources"
import W "windows"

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

