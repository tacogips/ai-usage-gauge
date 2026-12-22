package usage_snapshot_windows

import "core:mem"

// Port of aggregation/buckets.rs. One pass over the same priced events builds
// two independent, lexicographically sorted projections:
//   * daily keys   (local date, agent, model); machine "local", no directory
//     and no effort;
//   * session keys (15-minute UTC bucket, agent, model, directory, effort);
//     machine "local", Timestamped quality, effort preserved.
// Each event enters exactly one group of each projection, so the cost and
// every token column summed over either output equal the input sums.
// A UTC bucket may straddle local midnight: daily totals and exact interval
// membership are never derived from buckets.

Aggregation :: struct {
	daily:     []DailyRecord,
	sessions:  []SessionRecord,
	allocator: mem.Allocator,
}

// Release every owned string and both result slices. Safe on partial builds.
aggregation_destroy :: proc(a: ^Aggregation) {
	al := a.allocator
	for row in a.daily {
		delete_string(row.agent, al)
		delete_string(row.model, al)
	}
	for row in a.sessions {
		delete_string(row.agent, al)
		delete_string(row.model, al)
		delete_opt_string(row.directory, al)
		delete_opt_string(row.effort, al)
	}
	if len(a.daily) > 0 {
		delete(a.daily, al)
	}
	if len(a.sessions) > 0 {
		delete(a.sessions, al)
	}
	a^ = Aggregation{}
}

Totals :: struct {
	cost:     Decimal,
	input:    u64,
	output:   u64,
	creation: u64,
	read:     u64,
}

// Cost first, then input, output, creation, read; the first failure wins.
totals_add :: proc(t: ^Totals, e: PricedEvent) -> Error {
	return totals_add_parts(t, e.cost, e.input_tokens, e.output_tokens, e.cache_creation_tokens, e.cache_read_tokens)
}

totals_add_parts :: proc(t: ^Totals, cost_in: Decimal, input, output, creation, read: u64) -> Error {
	cost, cerr := decimal_add(t.cost, cost_in)
	if cerr != .None {
		return cerr
	}
	if !add_u64_fits(t.input, input) {
		return .TokenOverflow
	}
	if !add_u64_fits(t.output, output) {
		return .TokenOverflow
	}
	if !add_u64_fits(t.creation, creation) {
		return .TokenOverflow
	}
	if !add_u64_fits(t.read, read) {
		return .TokenOverflow
	}
	t.cost = cost
	t.input = add_u64(t.input, input)
	t.output = add_u64(t.output, output)
	t.creation = add_u64(t.creation, creation)
	t.read = add_u64(t.read, read)
	return .None
}

totals_total :: proc(t: Totals) -> (u64, Error) {
	s := t.input
	if !add_u64_fits(s, t.output) {
		return 0, .TokenOverflow
	}
	s = add_u64(s, t.output)
	if !add_u64_fits(s, t.creation) {
		return 0, .TokenOverflow
	}
	s = add_u64(s, t.creation)
	if !add_u64_fits(s, t.read) {
		return 0, .TokenOverflow
	}
	return add_u64(s, t.read), .None
}

@(private)
Agg_Ctx :: struct {
	events: []PricedEvent,
	bucket: []i64, // floored UTC bucket seconds per event
	day:    []int, // local day index per event, -1 when uncovered
}

agg_session_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Agg_Ctx)ctx
	ea := c.events[a]
	eb := c.events[b]
	if c.bucket[a] != c.bucket[b] {
		return c.bucket[a] < c.bucket[b]
	}
	if k := string_cmp(ea.agent, eb.agent); k != 0 {
		return k < 0
	}
	if k := string_cmp(ea.model, eb.model); k != 0 {
		return k < 0
	}
	if k := opt_string_cmp(ea.directory, eb.directory); k != 0 {
		return k < 0
	}
	return opt_string_cmp(ea.effort, eb.effort) < 0
}

agg_daily_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Agg_Ctx)ctx
	ea := c.events[a]
	eb := c.events[b]
	if c.day[a] != c.day[b] {
		return c.day[a] < c.day[b]
	}
	if k := string_cmp(ea.agent, eb.agent); k != 0 {
		return k < 0
	}
	return string_cmp(ea.model, eb.model) < 0
}

// Assign a dense group id to every event given the sorted order and a
// "same group" predicate. Returns the number of groups.
assign_groups :: proc(order: []int, group_of: []int, first_of: []int, same: proc(ctx: rawptr, a, b: int) -> bool, ctx: rawptr) -> int {
	groups := 0
	for p in 0 ..< len(order) {
		if p == 0 || !same(ctx, order[p - 1], order[p]) {
			first_of[groups] = order[p]
			groups += 1
		}
		group_of[order[p]] = groups - 1
	}
	return groups
}

agg_session_same :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Agg_Ctx)ctx
	ea := c.events[a]
	eb := c.events[b]
	return(
		c.bucket[a] == c.bucket[b] &&
		ea.agent == eb.agent &&
		ea.model == eb.model &&
		opt_string_cmp(ea.directory, eb.directory) == 0 &&
		opt_string_cmp(ea.effort, eb.effort) == 0 \
	)
}

agg_daily_same :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Agg_Ctx)ctx
	ea := c.events[a]
	eb := c.events[b]
	return c.day[a] == c.day[b] && ea.agent == eb.agent && ea.model == eb.model
}

// Aggregate priced events into the daily and session projections. `table`
// must cover every event's local day. Temporary memory comes from `scratch`
// and is released on every exit; results own their strings (`allocator`).
aggregate_events :: proc(
	events: []PricedEvent,
	table: DayTable,
	scratch := context.allocator,
	allocator := context.allocator,
) -> (
	result: Aggregation,
	err: Error,
) {
	if e := validate_events(events); e != .None {
		return Aggregation{}, e
	}
	if e := day_table_validate(table); e != .None {
		return Aggregation{}, e
	}
	n := len(events)
	if n == 0 {
		return Aggregation{allocator = allocator}, .None
	}

	bucket, b1 := make([]i64, n, scratch)
	day, b2 := make([]int, n, scratch)
	if b1 != nil || b2 != nil {
		if b1 == nil {
			delete(bucket, scratch)
		}
		if b2 == nil {
			delete(day, scratch)
		}
		return Aggregation{}, .AllocationFailure
	}
	defer delete(bucket, scratch)
	defer delete(day, scratch)
	bucket_ok, b3 := make([]bool, n, scratch)
	if b3 != nil {
		return Aggregation{}, .AllocationFailure
	}
	defer delete(bucket_ok, scratch)

	for i in 0 ..< n {
		secs := events[i].timestamp.secs
		if floor_multiple_fits(secs, BUCKET_SECONDS) {
			bucket[i] = floor_multiple(secs, BUCKET_SECONDS)
			bucket_ok[i] = true
		}
		idx, found := day_index_for_instant(table, events[i].timestamp)
		day[i] = idx if found else -1
	}

	ctx := Agg_Ctx{events = events, bucket = bucket, day = day}

	s_order, e1 := make_indices(n, scratch)
	if e1 != .None {
		return Aggregation{}, e1
	}
	defer delete(s_order, scratch)
	if e := sort_indices(s_order, &ctx, agg_session_less, scratch); e != .None {
		return Aggregation{}, e
	}
	d_order, e2 := make_indices(n, scratch)
	if e2 != .None {
		return Aggregation{}, e2
	}
	defer delete(d_order, scratch)
	if e := sort_indices(d_order, &ctx, agg_daily_less, scratch); e != .None {
		return Aggregation{}, e
	}

	s_group, m1 := make([]int, n, scratch)
	s_first, m2 := make([]int, n, scratch)
	d_group, m3 := make([]int, n, scratch)
	d_first, m4 := make([]int, n, scratch)
	if m1 != nil || m2 != nil || m3 != nil || m4 != nil {
		if m1 == nil {
			delete(s_group, scratch)
		}
		if m2 == nil {
			delete(s_first, scratch)
		}
		if m3 == nil {
			delete(d_group, scratch)
		}
		if m4 == nil {
			delete(d_first, scratch)
		}
		return Aggregation{}, .AllocationFailure
	}
	defer delete(s_group, scratch)
	defer delete(s_first, scratch)
	defer delete(d_group, scratch)
	defer delete(d_first, scratch)

	n_sessions := assign_groups(s_order, s_group, s_first, agg_session_same, &ctx)
	n_daily := assign_groups(d_order, d_group, d_first, agg_daily_same, &ctx)

	s_tot, t1 := make([]Totals, n_sessions, scratch)
	if t1 != nil {
		return Aggregation{}, .AllocationFailure
	}
	defer delete(s_tot, scratch)
	d_tot, t2 := make([]Totals, n_daily, scratch)
	if t2 != nil {
		return Aggregation{}, .AllocationFailure
	}
	defer delete(d_tot, scratch)

	// Replay in input order so the first failing event decides the error,
	// exactly like the reference: bucket, session add, day, daily add.
	for i in 0 ..< n {
		if !bucket_ok[i] {
			return Aggregation{}, .InvalidBucket
		}
		if e := totals_add(&s_tot[s_group[i]], events[i]); e != .None {
			return Aggregation{}, e
		}
		if day[i] < 0 {
			return Aggregation{}, .MissingBoundary
		}
		if e := totals_add(&d_tot[d_group[i]], events[i]); e != .None {
			return Aggregation{}, e
		}
	}

	out := Aggregation{allocator = allocator}
	daily, a1 := make([]DailyRecord, n_daily, allocator)
	if a1 != nil {
		return Aggregation{}, .AllocationFailure
	}
	out.daily = daily
	sessions, a2 := make([]SessionRecord, n_sessions, allocator)
	if a2 != nil {
		aggregation_destroy(&out)
		return Aggregation{}, .AllocationFailure
	}
	out.sessions = sessions

	for g in 0 ..< n_daily {
		total, terr := totals_total(d_tot[g])
		if terr != .None {
			aggregation_destroy(&out)
			return Aggregation{}, terr
		}
		rep := events[d_first[g]]
		row := DailyRecord {
			date                  = table.days[day[d_first[g]]].date,
			cost                  = d_tot[g].cost,
			input_tokens          = d_tot[g].input,
			output_tokens         = d_tot[g].output,
			cache_creation_tokens = d_tot[g].creation,
			cache_read_tokens     = d_tot[g].read,
			total_tokens          = total,
			machine               = LOCAL_MACHINE,
		}
		ok1, ok2: bool
		row.agent, ok1 = clone_string(rep.agent, allocator)
		row.model, ok2 = clone_string(rep.model, allocator)
		daily[g] = row
		if !ok1 || !ok2 {
			aggregation_destroy(&out)
			return Aggregation{}, .AllocationFailure
		}
	}
	for g in 0 ..< n_sessions {
		total, terr := totals_total(s_tot[g])
		if terr != .None {
			aggregation_destroy(&out)
			return Aggregation{}, terr
		}
		rep := events[s_first[g]]
		row := SessionRecord {
			timestamp             = Instant{secs = bucket[s_first[g]], nanos = 0},
			cost                  = s_tot[g].cost,
			input_tokens          = s_tot[g].input,
			output_tokens         = s_tot[g].output,
			cache_creation_tokens = s_tot[g].creation,
			cache_read_tokens     = s_tot[g].read,
			total_tokens          = total,
			quality               = .Timestamped,
			machine               = LOCAL_MACHINE,
		}
		ok1, ok2, ok3, ok4: bool
		row.agent, ok1 = clone_string(rep.agent, allocator)
		row.model, ok2 = clone_string(rep.model, allocator)
		row.directory, ok3 = clone_opt_string(rep.directory, allocator)
		row.effort, ok4 = clone_opt_string(rep.effort, allocator)
		sessions[g] = row
		if !ok1 || !ok2 || !ok3 || !ok4 {
			aggregation_destroy(&out)
			return Aggregation{}, .AllocationFailure
		}
	}
	return out, .None
}
