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

