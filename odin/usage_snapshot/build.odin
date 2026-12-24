package usage_snapshot

import "core:mem"
import S "../usage_sources"
import W "windows"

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



