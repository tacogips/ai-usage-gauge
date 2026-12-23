package usage_snapshot_windows

import "core:mem"

// Port of aggregation/rolling.rs at fd49d63: exact scans, the legacy
// partition decision and allocation, and the unified selected-period query.
//
// Ownership: every input is a borrowed slice that must stay unchanged for the
// duration of the call. `scratch` supplies temporary memory that is released
// on every exit path. Results are scalars (Decimal) and need no allocation.
// Any Error other than .None means no usable partial result.

// ------------------------------------------------------------------ validation

validate_decimal :: proc(d: Decimal) -> Error {
	if !decimal_valid(d) {
		return .InvalidDecimal
	}
	return .None
}

validate_events :: proc(events: []PricedEvent) -> Error {
	for row in events {
		if !instant_valid(row.timestamp) {
			return .InvalidTimestamp
		}
		if e := validate_decimal(row.cost); e != .None {
			return e
		}
	}
	return .None
}

validate_daily :: proc(rows: []DailyRecord) -> Error {
	for row in rows {
		if !date_valid(row.date) {
			return .InvalidCalendar
		}
		if len(row.machine) == 0 {
			return .InvalidPartition
		}
		if e := validate_decimal(row.cost); e != .None {
			return e
		}
	}
	return .None
}

validate_sessions :: proc(rows: []SessionRecord) -> Error {
	for row in rows {
		if !instant_valid(row.timestamp) {
			return .InvalidTimestamp
		}
		if len(row.machine) == 0 {
			return .InvalidPartition
		}
		if e := validate_decimal(row.cost); e != .None {
			return e
		}
	}
	return .None
}

// ---------------------------------------------------------------- exact scans

// Sum events with start <= t < end whose directory passes the filter.
sum_events_in :: proc(rows: []PricedEvent, lo, hi: Instant, dirs: DirSet) -> (Decimal, Error) {
	total: Decimal
	for row in rows {
		if instant_in_window(row.timestamp, lo, hi) && dir_matches(dirs, row.directory) {
			next, err := decimal_add(total, row.cost)
			if err != .None {
				return Decimal{}, err
			}
			total = next
		}
	}
	return total, .None
}

sum_sessions_in :: proc(rows: []SessionRecord, lo, hi: Instant, dirs: DirSet) -> (Decimal, Error) {
	total: Decimal
	for row in rows {
		if instant_in_window(row.timestamp, lo, hi) && dir_matches(dirs, row.directory) {
			next, err := decimal_add(total, row.cost)
			if err != .None {
				return Decimal{}, err
			}
			total = next
		}
	}
	return total, .None
}

// Exact timestamp sum, independent of chart buckets. start >= end is zero.
exact_event_cost :: proc(
	events: []PricedEvent,
	start, end: Instant,
	directories: []string,
	scratch := context.allocator,
) -> (
	Decimal,
	Error,
) {
	if !instant_valid(start) || !instant_valid(end) {
		return Decimal{}, .InvalidTimestamp
	}
	if !instant_less(start, end) {
		return Decimal{}, .None
	}
	if e := validate_events(events); e != .None {
		return Decimal{}, e
	}
	dirs, derr := dirset_build(directories, scratch)
	if derr != .None {
		return Decimal{}, derr
	}
	defer dirset_destroy(&dirs, scratch)
	return sum_events_in(events, start, end, dirs)
}

// The same scan over stored session rows (each contributes at its timestamp).
exact_session_cost :: proc(
	rows: []SessionRecord,
	start, end: Instant,
	directories: []string,
	scratch := context.allocator,
) -> (
	Decimal,
	Error,
) {
	if !instant_valid(start) || !instant_valid(end) {
		return Decimal{}, .InvalidTimestamp
	}
	if !instant_less(start, end) {
		return Decimal{}, .None
	}
	if e := validate_sessions(rows); e != .None {
		return Decimal{}, e
	}
	dirs, derr := dirset_build(directories, scratch)
	if derr != .None {
		return Decimal{}, derr
	}
	defer dirset_destroy(&dirs, scratch)
	return sum_sessions_in(rows, start, end, dirs)
}

// ------------------------------------------------------- legacy partition logic

LegacyDecision :: enum u8 {
	Complete,
	PartialOrUnverifiable,
	Absent,
}

// Checked sum of the four token components of one event.
event_total_tokens :: proc(e: PricedEvent) -> (u64, Error) {
	t := e.input_tokens
	if !add_u64_fits(t, e.output_tokens) {
		return 0, .TokenOverflow
	}
	t = add_u64(t, e.output_tokens)
	if !add_u64_fits(t, e.cache_creation_tokens) {
		return 0, .TokenOverflow
	}
	t = add_u64(t, e.cache_creation_tokens)
	if !add_u64_fits(t, e.cache_read_tokens) {
		return 0, .TokenOverflow
	}
	t = add_u64(t, e.cache_read_tokens)
	return t, .None
}

// Full cost sum equals zero; an overflowing sum is not "known zero".
daily_cost_is_zero :: proc(rows: []DailyRecord) -> bool {
	total: Decimal
	for row in rows {
		next, err := decimal_add(total, row.cost)
		if err != .None {
			return false
		}
		total = next
	}
	return decimal_is_zero(total)
}

events_cost_is_zero :: proc(rows: []PricedEvent) -> bool {
	total: Decimal
	for row in rows {
		next, err := decimal_add(total, row.cost)
		if err != .None {
			return false
		}
		total = next
	}
	return decimal_is_zero(total)
}

// Classify one whole partition. Each raw token total is validated first, so a
// token overflow is an error rather than a decision. Empty raw is Absent.
// Otherwise cached daily rows must exist and the four u128 component sums
// must agree, with at least one component positive or both full costs zero.
legacy_partition_decision :: proc(cached: []DailyRecord, raw: []PricedEvent) -> (LegacyDecision, Error) {
	for row in raw {
		if _, e := event_total_tokens(row); e != .None {
			return .Absent, e
		}
	}
	if len(raw) == 0 {
		return .Absent, .None
	}
	expected: [4]u128
	actual: [4]u128
	for row in cached {
		expected[0] += u128(row.input_tokens)
		expected[1] += u128(row.output_tokens)
		expected[2] += u128(row.cache_creation_tokens)
		expected[3] += u128(row.cache_read_tokens)
	}
	for row in raw {
		actual[0] += u128(row.input_tokens)
		actual[1] += u128(row.output_tokens)
		actual[2] += u128(row.cache_creation_tokens)
		actual[3] += u128(row.cache_read_tokens)
	}
	positive := false
	for n in expected {
		if n > 0 {
			positive = true
		}
	}
	if len(cached) > 0 &&
	   expected == actual &&
	   (positive || (daily_cost_is_zero(cached) && events_cost_is_zero(raw))) {
		return .Complete, .None
	}
	return .PartialOrUnverifiable, .None
}

RollingPartition :: struct {
	raw:             []PricedEvent,
	cached_daily:    []DailyRecord,
	cached_sessions: []SessionRecord,
	native_or_today: bool, // always selects raw, even if empty
}

// One (local day, agent, model) partition. The caller supplies every raw
// event of the partition, in the order the allocation must follow.
partition_cost_set :: proc(p: RollingPartition, start, end: Instant, dirs: DirSet) -> (Decimal, Error) {
	if p.native_or_today {
		return sum_events_in(p.raw, start, end, dirs)
	}
	decision, derr := legacy_partition_decision(p.cached_daily, p.raw)
	if derr != .None {
		return Decimal{}, derr
	}
	if decision != .Complete {
		return sum_sessions_in(p.cached_sessions, start, end, dirs)
	}

	cached_cost: Decimal
	for row in p.cached_daily {
		next, err := decimal_add(cached_cost, row.cost)
		if err != .None {
			return Decimal{}, err
		}
		cached_cost = next
	}
	raw_cost: Decimal
	for row in p.raw {
		next, err := decimal_add(raw_cost, row.cost)
		if err != .None {
			return Decimal{}, err
		}
		raw_cost = next
	}
	allocated: Decimal
	selected: Decimal
	last := len(p.raw) - 1
	for row, i in p.raw {
		share: Decimal
		err: Error
		if i == last {
			share, err = decimal_sub(cached_cost, allocated)
		} else if decimal_is_zero(raw_cost) {
			share = Decimal{}
		} else {
			share, err = decimal_mul_div(cached_cost, row.cost, raw_cost)
		}
		if err != .None {
			return Decimal{}, err
		}
		next_alloc, aerr := decimal_add(allocated, share)
		if aerr != .None {
			return Decimal{}, aerr
		}
		allocated = next_alloc
		if instant_in_window(row.timestamp, start, end) && dir_matches(dirs, row.directory) {
			next_sel, serr := decimal_add(selected, share)
			if serr != .None {
				return Decimal{}, serr
			}
			selected = next_sel
		}
	}
	return selected, .None
}

partition_cost :: proc(
	p: RollingPartition,
	start, end: Instant,
	directories: []string,
	scratch := context.allocator,
) -> (
	Decimal,
	Error,
) {
	if !instant_valid(start) || !instant_valid(end) {
		return Decimal{}, .InvalidTimestamp
	}
	if e := validate_events(p.raw); e != .None {
		return Decimal{}, e
	}
	if e := validate_daily(p.cached_daily); e != .None {
		return Decimal{}, e
	}
	if e := validate_sessions(p.cached_sessions); e != .None {
		return Decimal{}, e
	}
	dirs, derr := dirset_build(directories, scratch)
	if derr != .None {
		return Decimal{}, derr
	}
	defer dirset_destroy(&dirs, scratch)
	return partition_cost_set(p, start, end, dirs)
}

// ---------------------------------------------------------- selected period

// Borrowed inputs of the unified query.
RollingInputs :: struct {
	local_raw_events:   []PricedEvent,
	daily_metrics:      []DailyRecord,
	session_metrics:    []SessionRecord,
	legacy_local_days:  []Date,
	today:              Date, // supplied; independent of the selected date
	retention_floor:    Date, // interior days strictly before it use cached totals
	has_watermark:      bool,
	live_day_watermark: Instant, // cached sessions cover [today_start, w), raw covers [w, now)
}

@(private)
Src_Kind :: enum u8 {
	Raw,
	Daily,
	Session,
}

@(private)
Item :: struct {
	day: int, // index into the day table
	src: Src_Kind,
	idx: int, // index into the source slice
}

@(private)
Item_Ctx :: struct {
	items:    []Item,
	raw:      []PricedEvent,
	daily:    []DailyRecord,
	sessions: []SessionRecord,
}

item_agent :: proc(c: ^Item_Ctx, it: Item) -> string {
	switch it.src {
	case .Raw:
		return c.raw[it.idx].agent
	case .Daily:
		return c.daily[it.idx].agent
	case .Session:
		return c.sessions[it.idx].agent
	}
	return ""
}

item_model :: proc(c: ^Item_Ctx, it: Item) -> string {
	switch it.src {
	case .Raw:
		return c.raw[it.idx].model
	case .Daily:
		return c.daily[it.idx].model
	case .Session:
		return c.sessions[it.idx].model
	}
	return ""
}

item_key_cmp :: proc(c: ^Item_Ctx, a, b: Item) -> int {
	if a.day != b.day {
		return -1 if a.day < b.day else 1
	}
	if k := string_cmp(item_agent(c, a), item_agent(c, b)); k != 0 {
		return k
	}
	return string_cmp(item_model(c, a), item_model(c, b))
}

item_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Item_Ctx)ctx
	return item_key_cmp(c, c.items[a], c.items[b]) < 0
}

validate_watermark :: proc(inputs: RollingInputs, table: DayTable) -> Error {
	if !inputs.has_watermark {
		return .None
	}
	w := inputs.live_day_watermark
	if !instant_valid(w) || !watermark_aligned(w.secs, w.nanos) {
		return .InvalidWatermark
	}
	idx, ok := day_index_for_date(table, inputs.today)
	if !ok {
		return .MissingBoundary
	}
	day := table.days[idx]
	if instant_less(w, day.start) || instant_less(day.end, w) {
		return .InvalidWatermark
	}
	return .None
}

date_in_list :: proc(list: []Date, d: Date) -> bool {
	for x in list {
		if date_equal(x, d) {
			return true
		}
	}
	return false
}

// The unified per-partition precedence for [start, end).
//
// Contract: start >= end returns zero before any calendar lookup. Otherwise
// the day table must be valid and cover every local day touched by the
// interval (from the day of start through the day of end - 1ns). Every row
// outside that whole-day span is ignored before grouping.
selected_period_cost :: proc(
	cycle: Cycle,
	start, end: Instant,
	inputs: RollingInputs,
	table: DayTable,
	directories: []string,
	scratch := context.allocator,
) -> (
	total: Decimal,
	err: Error,
) {
	if !instant_valid(start) || !instant_valid(end) {
		return Decimal{}, .InvalidTimestamp
	}
	if !instant_less(start, end) {
		return Decimal{}, .None
	}
	if e := day_table_validate(table); e != .None {
		return Decimal{}, e
	}
	if !date_valid(inputs.today) || !date_valid(inputs.retention_floor) {
		return Decimal{}, .InvalidCalendar
	}
	for d in inputs.legacy_local_days {
		if !date_valid(d) {
			return Decimal{}, .InvalidCalendar
		}
	}
	if e := validate_events(inputs.local_raw_events); e != .None {
		return Decimal{}, e
	}
	if e := validate_daily(inputs.daily_metrics); e != .None {
		return Decimal{}, e
	}
	if e := validate_sessions(inputs.session_metrics); e != .None {
		return Decimal{}, e
	}
	if e := validate_watermark(inputs, table); e != .None {
		return Decimal{}, e
	}
	if cycle.kind == .CustomHours && cycle.hours == 0 {
		return Decimal{}, .InvalidCycle
	}

	start_day, found_start := day_index_for_instant(table, start)
	last_instant, can_step := instant_sub_one_nano(end)
	if !found_start || !can_step {
		return Decimal{}, .MissingBoundary
	}
	end_day, found_end := day_index_for_instant(table, last_instant)
	if !found_end {
		return Decimal{}, .MissingBoundary
	}

	dirs, derr := dirset_build(directories, scratch)
	if derr != .None {
		return Decimal{}, derr
	}
	defer dirset_destroy(&dirs, scratch)

	// 1. Remote machine sessions: always filtered by [start, end) and directory.
	for row in inputs.session_metrics {
		if row.machine == LOCAL_MACHINE {
			continue
		}
		if instant_in_window(row.timestamp, start, end) && dir_matches(dirs, row.directory) {
			next, aerr := decimal_add(total, row.cost)
			if aerr != .None {
				return Decimal{}, aerr
			}
			total = next
		}
	}

	// 2. Local rows inside the whole-day span, tagged with their day index.
	capacity := len(inputs.local_raw_events) + len(inputs.daily_metrics) + len(inputs.session_metrics)
	items, ierr := make([]Item, capacity, scratch)
	if ierr != nil {
		return Decimal{}, .AllocationFailure
	}
	defer delete(items, scratch)
	count := 0
	for row, i in inputs.local_raw_events {
		day, ok := day_index_for_instant(table, row.timestamp)
		if ok && day >= start_day && day <= end_day {
			items[count] = Item{day = day, src = .Raw, idx = i}
			count += 1
		}
	}
	for row, i in inputs.daily_metrics {
		if row.machine != LOCAL_MACHINE {
			continue
		}
		day, ok := day_index_for_date(table, row.date)
		if ok && day >= start_day && day <= end_day {
			items[count] = Item{day = day, src = .Daily, idx = i}
			count += 1
		}
	}
	for row, i in inputs.session_metrics {
		if row.machine != LOCAL_MACHINE {
			continue
		}
		day, ok := day_index_for_instant(table, row.timestamp)
		if ok && day >= start_day && day <= end_day {
			items[count] = Item{day = day, src = .Session, idx = i}
			count += 1
		}
	}

	ctx := Item_Ctx {
		items    = items[:count],
		raw      = inputs.local_raw_events,
		daily    = inputs.daily_metrics,
		sessions = inputs.session_metrics,
	}
	order, oerr := make_indices(count, scratch)
	if oerr != .None {
		return Decimal{}, oerr
	}
	defer delete(order, scratch)
	if e := sort_indices(order, &ctx, item_less, scratch); e != .None {
		return Decimal{}, e
	}

	// Per-partition buffers only need the largest single partition, not the
	// span-wide totals.
	max_raw := 0
	max_daily := 0
	max_sess := 0
	{
		gp := 0
		for gp < count {
			gq := gp + 1
			gfirst := ctx.items[order[gp]]
			for gq < count && item_key_cmp(&ctx, gfirst, ctx.items[order[gq]]) == 0 {
				gq += 1
			}
			gr, gd, gs := 0, 0, 0
			for k in gp ..< gq {
				switch ctx.items[order[k]].src {
				case .Raw:
					gr += 1
				case .Daily:
					gd += 1
				case .Session:
					gs += 1
				}
			}
			max_raw = max(max_raw, gr)
			max_daily = max(max_daily, gd)
			max_sess = max(max_sess, gs)
			gp = gq
		}
	}

	raw_buf, e1 := make([]PricedEvent, max_raw, scratch)
	if e1 != nil {
		return Decimal{}, .AllocationFailure
	}
	defer delete(raw_buf, scratch)
	daily_buf, e2 := make([]DailyRecord, max_daily, scratch)
	if e2 != nil {
		return Decimal{}, .AllocationFailure
	}
	defer delete(daily_buf, scratch)
	sess_buf, e3 := make([]SessionRecord, max_sess, scratch)
	if e3 != nil {
		return Decimal{}, .AllocationFailure
	}
	defer delete(sess_buf, scratch)

	cur_day := -1
	is_today := false
	is_legacy := false
	is_interior := false

	p := 0
	for p < count {
		first := ctx.items[order[p]]
		q := p + 1
		for q < count && item_key_cmp(&ctx, first, ctx.items[order[q]]) == 0 {
			q += 1
		}
		if first.day != cur_day {
			cur_day = first.day
			date := table.days[cur_day].date
			is_today = date_equal(date, inputs.today)
			is_legacy = !is_today && date_in_list(inputs.legacy_local_days, date)
			is_interior =
				cycle.kind == .CustomHours &&
				cur_day > start_day &&
				cur_day < end_day &&
				date_less(date, inputs.retention_floor)
		}

		nr := 0
		nd := 0
		ns := 0
		for k in p ..< q {
			it := ctx.items[order[k]]
			switch it.src {
			case .Raw:
				raw_buf[nr] = inputs.local_raw_events[it.idx]
				nr += 1
			case .Daily:
				daily_buf[nd] = inputs.daily_metrics[it.idx]
				nd += 1
			case .Session:
				sess_buf[ns] = inputs.session_metrics[it.idx]
				ns += 1
			}
		}
		raw := raw_buf[:nr]
		daily := daily_buf[:nd]
		sess := sess_buf[:ns]

		source := choose_source(is_today, is_interior, inputs.has_watermark, is_legacy, nr > 0, ns > 0)
		part: Decimal
		perr: Error
		switch source {
		case .Interior:
			part, perr = interior_cost(daily, sess, dirs)
		case .TodayWatermark:
			w := inputs.live_day_watermark
			part, perr = watermark_cost(raw, sess, start, end, w, dirs)
		case .TodaySessions, .HistoricalSessions:
			part, perr = sum_sessions_in(sess, start, end, dirs)
		case .TodayRaw, .HistoricalRaw:
			part, perr = sum_events_in(raw, start, end, dirs)
		case .Legacy:
			part, perr = partition_cost_set(
				RollingPartition{raw = raw, cached_daily = daily, cached_sessions = sess, native_or_today = false},
				start,
				end,
				dirs,
			)
		}
		if perr != .None {
			return Decimal{}, perr
		}
		next, aerr := decimal_add(total, part)
		if aerr != .None {
			return Decimal{}, aerr
		}
		total = next
		p = q
	}
	return total, .None
}

// Interior completed day: all cached daily totals without a filter,
// otherwise only directory-matching cached sessions. Raw rows and legacy
// flags are ignored, and no [start, end) test applies to the cached rows.
interior_cost :: proc(daily: []DailyRecord, sess: []SessionRecord, dirs: DirSet) -> (Decimal, Error) {
	total: Decimal
	if len(dirs.items) == 0 {
		for row in daily {
			next, err := decimal_add(total, row.cost)
			if err != .None {
				return Decimal{}, err
			}
			total = next
		}
		return total, .None
	}
	for row in sess {
		if row.directory.present && dir_matches(dirs, row.directory) {
			next, err := decimal_add(total, row.cost)
			if err != .None {
				return Decimal{}, err
			}
			total = next
		}
	}
	return total, .None
}

// Today with a live watermark w: cached sessions cover [start, min(end, w))
// and raw events cover [max(start, w), end). The two ranges are disjoint.
watermark_cost :: proc(
	raw: []PricedEvent,
	sess: []SessionRecord,
	start, end, w: Instant,
	dirs: DirSet,
) -> (
	Decimal,
	Error,
) {
	cached, e1 := sum_sessions_in(sess, start, instant_min(end, w), dirs)
	if e1 != .None {
		return Decimal{}, e1
	}
	live, e2 := sum_events_in(raw, instant_max(start, w), end, dirs)
	if e2 != .None {
		return Decimal{}, e2
	}
	return decimal_add(cached, live)
}

// Owned inputs: one deep copy that the caller destroys exactly once.
RollingSnapshot :: struct {
	inputs:    RollingInputs,
	allocator: mem.Allocator,
}

snapshot_clone :: proc(inputs: RollingInputs, allocator := context.allocator) -> (snap: RollingSnapshot, err: Error) {
	snap.allocator = allocator
	snap.inputs = inputs
	snap.inputs.local_raw_events = nil
	snap.inputs.daily_metrics = nil
	snap.inputs.session_metrics = nil
	snap.inputs.legacy_local_days = nil

	events, e1 := make([]PricedEvent, len(inputs.local_raw_events), allocator)
	if e1 != nil {
		return RollingSnapshot{}, .AllocationFailure
	}
	snap.inputs.local_raw_events = events
	daily, e2 := make([]DailyRecord, len(inputs.daily_metrics), allocator)
	if e2 != nil {
		snapshot_destroy(&snap)
		return RollingSnapshot{}, .AllocationFailure
	}
	snap.inputs.daily_metrics = daily
	sessions, e3 := make([]SessionRecord, len(inputs.session_metrics), allocator)
	if e3 != nil {
		snapshot_destroy(&snap)
		return RollingSnapshot{}, .AllocationFailure
	}
	snap.inputs.session_metrics = sessions
	days, e4 := make([]Date, len(inputs.legacy_local_days), allocator)
	if e4 != nil {
		snapshot_destroy(&snap)
		return RollingSnapshot{}, .AllocationFailure
	}
	copy(days, inputs.legacy_local_days)
	snap.inputs.legacy_local_days = days

	for row, i in inputs.local_raw_events {
		events[i] = row
		events[i].agent, _ = clone_string(row.agent, allocator)
		events[i].model, _ = clone_string(row.model, allocator)
		events[i].session_id, _ = clone_string(row.session_id, allocator)
		events[i].directory, _ = clone_opt_string(row.directory, allocator)
		events[i].effort, _ = clone_opt_string(row.effort, allocator)
		if !snapshot_row_ok(row.agent, events[i].agent) ||
		   !snapshot_row_ok(row.model, events[i].model) ||
		   !snapshot_row_ok(row.session_id, events[i].session_id) ||
		   !snapshot_opt_ok(row.directory, events[i].directory) ||
		   !snapshot_opt_ok(row.effort, events[i].effort) {
			snapshot_destroy(&snap)
			return RollingSnapshot{}, .AllocationFailure
		}
	}
	for row, i in inputs.daily_metrics {
		daily[i] = row
		daily[i].agent, _ = clone_string(row.agent, allocator)
		daily[i].model, _ = clone_string(row.model, allocator)
		daily[i].machine, _ = clone_string(row.machine, allocator)
		daily[i].directory, _ = clone_opt_string(row.directory, allocator)
		daily[i].effort, _ = clone_opt_string(row.effort, allocator)
		if !snapshot_row_ok(row.agent, daily[i].agent) ||
		   !snapshot_row_ok(row.model, daily[i].model) ||
		   !snapshot_row_ok(row.machine, daily[i].machine) ||
		   !snapshot_opt_ok(row.directory, daily[i].directory) ||
		   !snapshot_opt_ok(row.effort, daily[i].effort) {
			snapshot_destroy(&snap)
			return RollingSnapshot{}, .AllocationFailure
		}
	}
	for row, i in inputs.session_metrics {
		sessions[i] = row
		sessions[i].agent, _ = clone_string(row.agent, allocator)
		sessions[i].model, _ = clone_string(row.model, allocator)
		sessions[i].machine, _ = clone_string(row.machine, allocator)
		sessions[i].directory, _ = clone_opt_string(row.directory, allocator)
		sessions[i].effort, _ = clone_opt_string(row.effort, allocator)
		if !snapshot_row_ok(row.agent, sessions[i].agent) ||
		   !snapshot_row_ok(row.model, sessions[i].model) ||
		   !snapshot_row_ok(row.machine, sessions[i].machine) ||
		   !snapshot_opt_ok(row.directory, sessions[i].directory) ||
		   !snapshot_opt_ok(row.effort, sessions[i].effort) {
			snapshot_destroy(&snap)
			return RollingSnapshot{}, .AllocationFailure
		}
	}
	return snap, .None
}

// A clone that failed leaves a zero string where the source was non-empty.
snapshot_row_ok :: proc(source, dup: string) -> bool {
	return len(source) == len(dup)
}

snapshot_opt_ok :: proc(source, dup: OptString) -> bool {
	return source.present == dup.present && len(source.value) == len(dup.value)
}

snapshot_destroy :: proc(s: ^RollingSnapshot) {
	a := s.allocator
	for row in s.inputs.local_raw_events {
		delete_string(row.agent, a)
		delete_string(row.model, a)
		delete_string(row.session_id, a)
		delete_opt_string(row.directory, a)
		delete_opt_string(row.effort, a)
	}
	for row in s.inputs.daily_metrics {
		delete_string(row.agent, a)
		delete_string(row.model, a)
		delete_string(row.machine, a)
		delete_opt_string(row.directory, a)
		delete_opt_string(row.effort, a)
	}
	for row in s.inputs.session_metrics {
		delete_string(row.agent, a)
		delete_string(row.model, a)
		delete_string(row.machine, a)
		delete_opt_string(row.directory, a)
		delete_opt_string(row.effort, a)
	}
	if len(s.inputs.local_raw_events) > 0 {
		delete(s.inputs.local_raw_events, a)
	}
	if len(s.inputs.daily_metrics) > 0 {
		delete(s.inputs.daily_metrics, a)
	}
	if len(s.inputs.session_metrics) > 0 {
		delete(s.inputs.session_metrics, a)
	}
	if len(s.inputs.legacy_local_days) > 0 {
		delete(s.inputs.legacy_local_days, a)
	}
	s^ = RollingSnapshot{}
}

// Snapshot entry point; delegates to the same query as the borrowed one.
selected_period_cost_snapshot :: proc(
	cycle: Cycle,
	start, end: Instant,
	snap: ^RollingSnapshot,
	table: DayTable,
	directories: []string,
	scratch := context.allocator,
) -> (
	Decimal,
	Error,
) {
	return selected_period_cost(cycle, start, end, snap.inputs, table, directories, scratch)
}

// Selected day: the daily policy over exactly that day's boundary pair. The
// supplied `today` in the inputs is independent of the selected date.
selected_day_cost :: proc(
	date: Date,
	inputs: RollingInputs,
	table: DayTable,
	directories: []string,
	scratch := context.allocator,
) -> (
	Decimal,
	Error,
) {
	start, end, err := day_interval(table, date)
	if err != .None {
		return Decimal{}, err
	}
	return selected_period_cost(Cycle{kind = .Daily}, start, end, inputs, table, directories, scratch)
}

// A reset cycle at an explicit now: compute its interval, then the cost.
reset_cycle_cost :: proc(
	cycle: Cycle,
	now: Instant,
	offsets: []OffsetSegment,
	inputs: RollingInputs,
	table: DayTable,
	directories: []string,
	scratch := context.allocator,
) -> (
	Decimal,
	Error,
) {
	start, end, err := aggregation_interval(cycle, now, table, offsets)
	if err != .None {
		return Decimal{}, err
	}
	return selected_period_cost(cycle, start, end, inputs, table, directories, scratch)
}
