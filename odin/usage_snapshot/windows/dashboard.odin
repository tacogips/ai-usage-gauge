package usage_snapshot_windows

import "core:mem"

// Pure dashboard composition (design.md I3 and I5, dashboard/query.rs):
//   * MachineFilter: a machine-scoped directory filter;
//   * select_cost_points*: day and period point selection over CostRecord;
//   * cost_series: wall-clock bucketed projection of stored rows.
// Nothing here reads a clock, zone database, file or network. Day boundaries
// and instant-specific offsets are supplied and validated by the caller.

// ------------------------------------------------------------- machine filter

MachineSelector :: struct {
	machine:     string,
	directories: []string, // may be empty: the machine then matches nothing
}

// Sorted unique machines, each with its own directory set. Machine strings are
// borrowed from the caller; the sets are owned. An empty filter is inactive
// and accepts every row. An active filter requires the row's machine to be
// listed and its directory to be present in that machine's set. Duplicate
// machine entries merge by union.
MachineFilter :: struct {
	machines: []string,
	sets:     []DirSet,
}

@(private)
Machine_Ctx :: struct {
	selectors: []MachineSelector,
}

@(private)
machine_selector_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Machine_Ctx)ctx
	return string_cmp(c.selectors[a].machine, c.selectors[b].machine) < 0
}

machine_filter_active :: proc(f: MachineFilter) -> bool {
	return len(f.machines) > 0
}

machine_filter_destroy :: proc(f: ^MachineFilter, allocator := context.allocator) {
	for i in 0 ..< len(f.sets) {
		dirset_destroy(&f.sets[i], allocator)
	}
	if len(f.sets) > 0 {
		delete(f.sets, allocator)
	}
	if len(f.machines) > 0 {
		delete(f.machines, allocator)
	}
	f^ = MachineFilter{}
}

machine_filter_build :: proc(
	selectors: []MachineSelector,
	scratch := context.allocator,
	allocator := context.allocator,
) -> (
	filter: MachineFilter,
	err: Error,
) {
	n := len(selectors)
	if n == 0 {
		return MachineFilter{}, .None
	}
	for s in selectors {
		if len(s.machine) == 0 {
			return MachineFilter{}, .InvalidPartition
		}
	}
	order, oerr := make_indices(n, scratch)
	if oerr != .None {
		return MachineFilter{}, oerr
	}
	defer delete(order, scratch)
	ctx := Machine_Ctx {
		selectors = selectors,
	}
	if e := sort_indices(order, &ctx, machine_selector_less, scratch); e != .None {
		return MachineFilter{}, e
	}

	groups := 0
	for p in 0 ..< n {
		if p == 0 || selectors[order[p - 1]].machine != selectors[order[p]].machine {
			groups += 1
		}
	}
	machines, merr := make([]string, groups, allocator)
	if merr != nil {
		return MachineFilter{}, .AllocationFailure
	}
	sets, serr := make([]DirSet, groups, allocator)
	if serr != nil {
		delete(machines, allocator)
		return MachineFilter{}, .AllocationFailure
	}
	out := MachineFilter {
		machines = machines,
		sets     = sets,
	}

	g := 0
	pos := 0
	for pos < n {
		q := pos
		total := 0
		for q < n && selectors[order[q]].machine == selectors[order[pos]].machine {
			total += len(selectors[order[q]].directories)
			q += 1
		}
		merged: []string
		set: DirSet
		if total > 0 {
			buf, aerr := make([]string, total, scratch)
			if aerr != nil {
				machine_filter_destroy(&out, allocator)
				return MachineFilter{}, .AllocationFailure
			}
			merged = buf
			k := 0
			for r in pos ..< q {
				for d in selectors[order[r]].directories {
					merged[k] = d
					k += 1
				}
			}
		}
		if total > 0 {
			// Sort and deduplicate on scratch; only the final backing slice
			// comes from the long-lived allocator.
			if e := sort_strings(merged, scratch); e != .None {
				delete(merged, scratch)
				machine_filter_destroy(&out, allocator)
				return MachineFilter{}, e
			}
			unique := 0
			for i in 0 ..< total {
				if i == 0 || merged[i] != merged[unique - 1] {
					merged[unique] = merged[i]
					unique += 1
				}
			}
			backing, berr := make([]string, unique, allocator)
			if berr != nil {
				delete(merged, scratch)
				machine_filter_destroy(&out, allocator)
				return MachineFilter{}, .AllocationFailure
			}
			copy(backing, merged[:unique])
			delete(merged, scratch)
			set = DirSet {
				items   = backing,
				backing = backing,
			}
		}
		out.machines[g] = selectors[order[pos]].machine
		out.sets[g] = set
		g += 1
		pos = q
	}
	return out, .None
}

machine_filter_matches :: proc(f: MachineFilter, machine: string, directory: OptString) -> bool {
	if len(f.machines) == 0 {
		return true
	}
	lo := 0
	hi := len(f.machines)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		c := string_cmp(f.machines[mid], machine)
		if c == 0 {
			return dirset_contains(f.sets[mid], directory)
		}
		if c < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return false
}

// ---------------------------------------------------------- point selection

// Indices (input order) of cost points with start <= timestamp < end that
// pass the machine filter. start >= end selects nothing. Only timestamps are
// validated here: selection never reads cost, so cost validation (and
// overflow) is reported by cost_points_total where costs are summed. The caller owns the
// result and releases it with delete(result, allocator).
select_cost_points :: proc(
	records: []CostRecord,
	start, end: Instant,
	filter: MachineFilter,
	allocator := context.allocator,
) -> (
	indices: []int,
	err: Error,
) {
	if !instant_valid(start) || !instant_valid(end) {
		return nil, .InvalidTimestamp
	}
	for r in records {
		if !instant_valid(r.timestamp) {
			return nil, .InvalidTimestamp
		}
	}
	if !instant_less(start, end) {
		return nil, .None
	}
	count := 0
	for r in records {
		if instant_in_window(r.timestamp, start, end) && machine_filter_matches(filter, r.machine, r.directory) {
			count += 1
		}
	}
	if count == 0 {
		return nil, .None
	}
	out, aerr := make([]int, count, allocator)
	if aerr != nil {
		return nil, .AllocationFailure
	}
	k := 0
	for r, i in records {
		if instant_in_window(r.timestamp, start, end) && machine_filter_matches(filter, r.machine, r.directory) {
			out[k] = i
			k += 1
		}
	}
	return out, .None
}

// Selection over exactly one local day of a validated table.
select_cost_points_for_day :: proc(
	records: []CostRecord,
	table: DayTable,
	date: Date,
	filter: MachineFilter,
	allocator := context.allocator,
) -> (
	indices: []int,
	err: Error,
) {
	start, end, derr := day_interval(table, date)
	if derr != .None {
		return nil, derr
	}
	return select_cost_points(records, start, end, filter, allocator)
}

// Checked cost sum of the selected points.
cost_points_total :: proc(records: []CostRecord, indices: []int) -> (Decimal, Error) {
	total: Decimal
	for i in indices {
		if i < 0 || i >= len(records) {
			return Decimal{}, .InvalidPartition
		}
		if e := validate_decimal(records[i].cost); e != .None {
			return Decimal{}, e
		}
		next, err := decimal_add(total, records[i].cost)
		if err != .None {
			return Decimal{}, err
		}
		total = next
	}
	return total, .None
}

// -------------------------------------------------------------- cost series

SeriesGranularity :: enum u8 {
	Min15,
	Hourly,
	SixHour,
	Daily,
}

SeriesQuery :: struct {
	granularity:  SeriesGranularity,
	start:        Instant, // window over stored timestamps, [start, end)
	end:          Instant,
	by_directory: bool,
	by_effort:    bool,
	filter:       MachineFilter,
}

// Quality of a projected point. Distinct from Quality so session inputs
// cannot forge Daily.
SeriesQuality :: enum u8 {
	Timestamped,
	SessionEstimated,
	Daily,
}

SeriesPoint :: struct {
	bucket:                Instant, // local midnight (UTC) + floored wall seconds
	date:                  Date, // local date
	machine:               string,
	agent:                 string,
	model:                 string,
	directory:             OptString, // absent unless by_directory
	effort:                OptString, // absent unless by_effort
	cost:                  Decimal,
	input_tokens:          u64,
	output_tokens:         u64,
	cache_creation_tokens: u64,
	cache_read_tokens:     u64,
	total_tokens:          u64,
	quality:               SeriesQuality, // SessionEstimated dominates; Daily on plain daily series
}

Series :: struct {
	points:    []SeriesPoint,
	allocator: mem.Allocator,
}

series_destroy :: proc(s: ^Series) {
	al := s.allocator
	for p in s.points {
		delete_string(p.machine, al)
		delete_string(p.agent, al)
		delete_string(p.model, al)
		delete_opt_string(p.directory, al)
		delete_opt_string(p.effort, al)
	}
	if len(s.points) > 0 {
		delete(s.points, al)
	}
	s^ = Series{}
}

@(private)
Series_Item :: struct {
	bucket:    Instant,
	day:       int,
	machine:   string,
	agent:     string,
	model:     string,
	directory: OptString,
	effort:    OptString,
	cost:      Decimal,
	input:     u64,
	output:    u64,
	creation:  u64,
	read:      u64,
	estimated: bool,
}

@(private)
Series_Ctx :: struct {
	items: []Series_Item,
}

@(private)
series_item_cmp :: proc(x, y: Series_Item) -> int {
	if k := instant_cmp(x.bucket, y.bucket); k != 0 {
		return k
	}
	if x.day != y.day {
		return -1 if x.day < y.day else 1
	}
	if k := string_cmp(x.machine, y.machine); k != 0 {
		return k
	}
	if k := string_cmp(x.agent, y.agent); k != 0 {
		return k
	}
	if k := string_cmp(x.model, y.model); k != 0 {
		return k
	}
	if k := opt_string_cmp(x.directory, y.directory); k != 0 {
		return k
	}
	return opt_string_cmp(x.effort, y.effort)
}

@(private)
series_item_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Series_Ctx)ctx
	return series_item_cmp(c.items[a], c.items[b]) < 0
}

@(private)
series_width :: proc(g: SeriesGranularity) -> i64 {
	switch g {
	case .Min15:
		return 900
	case .Hourly:
		return 3600
	case .SixHour:
		return 21_600
	case .Daily:
		return SECONDS_PER_DAY
	}
	return SECONDS_PER_DAY
}

// Project stored rows into wall-clock buckets.
//
// Sessions feed every query except the plain daily series (daily granularity,
// no breakdown, inactive filter), which uses the daily rows of every touched
// local date and reports Daily quality. For sessions, rows outside
// [start, end) are dropped first, then each survivor is placed on the local
// day containing its instant. Its bucket is that day's UTC start plus the
// local wall-clock second of day floored to the granularity, using the offset
// in force at that instant, so a repeated wall time coalesces by design.
// Rows group by (bucket, date, machine, agent, model, enabled dimensions),
// are summed with checked arithmetic, and are emitted in key order. A group
// containing a SessionEstimated row is SessionEstimated.
//
// `table` must cover every kept row's day and `offsets` its instant; a local
// date derived from the offset that disagrees with the day table is an
// InvalidCalendar error. start >= end returns no rows before calendar lookup.
cost_series :: proc(
	sessions: []SessionRecord,
	daily_rows: []DailyRecord,
	q: SeriesQuery,
	table: DayTable,
	offsets: []OffsetSegment,
	scratch := context.allocator,
	allocator := context.allocator,
) -> (
	result: Series,
	err: Error,
) {
	if !instant_valid(q.start) || !instant_valid(q.end) {
		return Series{}, .InvalidTimestamp
	}
	if e := validate_sessions(sessions); e != .None {
		return Series{}, e
	}
	if e := validate_daily(daily_rows); e != .None {
		return Series{}, e
	}
	if !instant_less(q.start, q.end) {
		return Series{allocator = allocator}, .None
	}
	if e := day_table_validate(table); e != .None {
		return Series{}, e
	}
	plain_daily := q.granularity == .Daily && !q.by_directory && !q.by_effort && !machine_filter_active(q.filter)

	items: [dynamic]Series_Item
	items.allocator = scratch
	defer delete(items)

	if plain_daily {
		last_instant, lok := instant_sub_one_nano(q.end)
		if !lok {
			return Series{allocator = allocator}, .None
		}
		first_idx, f1 := day_index_for_instant(table, q.start)
		last_idx, f2 := day_index_for_instant(table, last_instant)
		if !f1 || !f2 {
			return Series{}, .MissingBoundary
		}
		lo := date_ordinal(table.days[first_idx].date)
		hi := date_ordinal(table.days[last_idx].date)
		for row in daily_rows {
			o := date_ordinal(row.date)
			if o < lo || o > hi {
				continue
			}
			di, found := day_index_for_date(table, row.date)
			if !found {
				return Series{}, .MissingBoundary
			}
			item := Series_Item {
				bucket   = table.days[di].start,
				day      = di,
				machine  = row.machine,
				agent    = row.agent,
				model    = row.model,
				cost     = row.cost,
				input    = row.input_tokens,
				output   = row.output_tokens,
				creation = row.cache_creation_tokens,
				read     = row.cache_read_tokens,
			}
			if _, aerr := append(&items, item); aerr != nil {
				return Series{}, .AllocationFailure
			}
		}
	} else {
		if e := offsets_validate(offsets); e != .None {
			return Series{}, e
		}
		width := series_width(q.granularity)
		for row in sessions {
			if !instant_in_window(row.timestamp, q.start, q.end) {
				continue
			}
			if !machine_filter_matches(q.filter, row.machine, row.directory) {
				continue
			}
			di, found := day_index_for_instant(table, row.timestamp)
			if !found {
				return Series{}, .MissingBoundary
			}
			off, oerr := offset_lookup(offsets, row.timestamp)
			if oerr != .None {
				return Series{}, oerr
			}
			local := i128(row.timestamp.secs) + i128(off)
			local_day := local / i128(SECONDS_PER_DAY)
			if local < 0 && local % i128(SECONDS_PER_DAY) != 0 {
				local_day -= 1
			}
			if i64(local_day) != date_ordinal(table.days[di].date) {
				return Series{}, .InvalidCalendar
			}
			wall := i64(local - local_day * i128(SECONDS_PER_DAY))
			floored := wall - wall % width
			bucket, bok := instant_add_seconds(table.days[di].start, floored)
			if !bok {
				return Series{}, .InvalidTimestamp
			}
			item := Series_Item {
				bucket    = bucket,
				day       = di,
				machine   = row.machine,
				agent     = row.agent,
				model     = row.model,
				cost      = row.cost,
				input     = row.input_tokens,
				output    = row.output_tokens,
				creation  = row.cache_creation_tokens,
				read      = row.cache_read_tokens,
				estimated = row.quality == .SessionEstimated,
			}
			if q.by_directory {
				item.directory = row.directory
			}
			if q.by_effort {
				item.effort = row.effort
			}
			if _, aerr := append(&items, item); aerr != nil {
				return Series{}, .AllocationFailure
			}
		}
	}

	n := len(items)
	if n == 0 {
		return Series{allocator = allocator}, .None
	}
	order, oerr := make_indices(n, scratch)
	if oerr != .None {
		return Series{}, oerr
	}
	defer delete(order, scratch)
	ctx := Series_Ctx {
		items = items[:],
	}
	if e := sort_indices(order, &ctx, series_item_less, scratch); e != .None {
		return Series{}, e
	}

	group_of, g1 := make([]int, n, scratch)
	if g1 != nil {
		return Series{}, .AllocationFailure
	}
	defer delete(group_of, scratch)
	groups := 0
	for p in 0 ..< n {
		if p > 0 && series_item_cmp(items[order[p - 1]], items[order[p]]) != 0 {
			groups += 1
		}
		group_of[p] = groups
	}
	groups += 1

	sums, g2 := make([]Totals, groups, scratch)
	if g2 != nil {
		return Series{}, .AllocationFailure
	}
	defer delete(sums, scratch)
	estimated, g3 := make([]bool, groups, scratch)
	if g3 != nil {
		return Series{}, .AllocationFailure
	}
	defer delete(estimated, scratch)
	first_item, g4 := make([]int, groups, scratch)
	if g4 != nil {
		return Series{}, .AllocationFailure
	}
	defer delete(first_item, scratch)

	for p in 0 ..< n {
		it := items[order[p]]
		g := group_of[p]
		if p == 0 || group_of[p - 1] != g {
			first_item[g] = order[p]
		}
		if e := totals_add_parts(&sums[g], it.cost, it.input, it.output, it.creation, it.read); e != .None {
			return Series{}, e
		}
		if it.estimated {
			estimated[g] = true
		}
	}

	out := Series {
		allocator = allocator,
	}
	points, perr := make([]SeriesPoint, groups, allocator)
	if perr != nil {
		return Series{}, .AllocationFailure
	}
	out.points = points
	for g in 0 ..< groups {
		total, terr := totals_total(sums[g])
		if terr != .None {
			series_destroy(&out)
			return Series{}, terr
		}
		rep := items[first_item[g]]
		pt := SeriesPoint {
			bucket                = rep.bucket,
			date                  = table.days[rep.day].date,
			cost                  = sums[g].cost,
			input_tokens          = sums[g].input,
			output_tokens         = sums[g].output,
			cache_creation_tokens = sums[g].creation,
			cache_read_tokens     = sums[g].read,
			total_tokens          = total,
			quality               = .Daily if plain_daily else (.SessionEstimated if estimated[g] else .Timestamped),
		}
		ok1, ok2, ok3, ok4, ok5: bool
		pt.machine, ok1 = clone_string(rep.machine, allocator)
		pt.agent, ok2 = clone_string(rep.agent, allocator)
		pt.model, ok3 = clone_string(rep.model, allocator)
		pt.directory, ok4 = clone_opt_string(rep.directory, allocator)
		pt.effort, ok5 = clone_opt_string(rep.effort, allocator)
		points[g] = pt
		if !(ok1 && ok2 && ok3 && ok4 && ok5) {
			series_destroy(&out)
			return Series{}, .AllocationFailure
		}
	}
	return out, .None
}
