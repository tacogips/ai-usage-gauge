package dashboard_scene

// Source admission: borrowed synthetic usage_windows rows become an owned,
// fully precomputed set of views. Every fold uses checked arithmetic, and each
// view is folded twice (by day and by provider) and required to agree, so no
// later filter switch can surface an overflow. See design.md steps 1-5.

import "core:mem"
import "core:slice"
import "core:unicode/utf8"
import dst "state"
import uw "../usage_windows"

DAYS :: dst.MAX_DAYS

Error :: enum u8 {
	None,
	Busy, // nested call during a transaction
	Closed, // scene destroyed
	Malformed, // row field, timestamp, decimal, agent or token sum
	Calendar, // day table, offsets or coverage
	Negative_Cost,
	Cost_Overflow,
	Token_Overflow,
	Query, // usage_windows.cost_series failed (see Scene.last_query)
	Too_Many_Providers,
	Inconsistent, // day and provider folds disagree
	Metrics, // viewport or scale not representable exactly
	Rejected, // reducer refused the event (see Scene.last_reject)
	Text, // shaping failed or text too large
	Frame, // ui frame staging failed
	Ids, // semantic ID space exhausted
	Alloc,
}

Grouping :: enum u8 {Agents, Models, Machines, Directories, Efforts}
Granularity :: enum u8 {Daily, Min15, Hourly, SixHour}

@(private)
group_key :: proc(p: uw.SeriesPoint, grouping: Grouping) -> string {
	switch grouping {
	case .Agents:      return p.agent
	case .Models:      return p.model
	case .Machines:    return p.machine
	case .Directories: return p.directory.value if (p.directory.present && len(p.directory.value) > 0) else "(unknown)"
	case .Efforts:     return p.effort.value if (p.effort.present && len(p.effort.value) > 0) else "default"
	}
	return ""
}

Subscription :: struct {
	provider: u8,
	weekly_or_credit, five_hour: i16, // remaining percentage or -1 when unavailable
	stale: bool,
}

Subscriptions :: struct {
	count: int,
	items: [5]Subscription,
}

// The budget period is independent of the chart filters.
Budget :: struct {
	configured, measured, weekly: bool,
	custom_hours: u32, // > 0: rolling N-hour budget instead of daily/weekly
	spend, limit: uw.Decimal,
}

// User color override for one exact catalog key.
Color_Rule :: struct {
	key:   string,
	color: Color,
}

Series_Colors :: struct {
	models, machines: []Color_Rule,
}

STATUS_NOTE_BYTES :: 160

// The caller-owned input. Everything is borrowed for the duration of
// replace_source only.
Source_Input :: struct {
	history_days:    i64,
	grouping:        Grouping,
	granularity:     Granularity, // default .Daily (0)
	tz_label:        string, // optional display timezone label (defaults to "UTC")
	budget:          Budget,
	subscriptions:   Subscriptions,
	table:           uw.DayTable, // exactly 30 UTC days
	offsets:         []uw.OffsetSegment, // zero-offset segments covering the interval
	sessions:        []uw.SessionRecord,
	subday_sessions: []uw.SessionRecord, // optional 15-minute UTC session buckets
	end:             uw.Instant, // exclusive end, equal to the last day's end
	colors:          Series_Colors, // optional overrides for .Models/.Machines
	status_note:     string, // optional one-line notice (e.g. remote sync state)
}

// Exact sums for one (range, provider) view cell.
Summary :: struct {
	t:         uw.Totals,
	tokens:    u64, // input + output + creation + read, checked
	present:   bool, // at least one contributing row (even a zero row)
	estimated: bool, // any contributing row was SessionEstimated
}

View_Data :: struct {
	days:              [DAYS]Summary, // displayed days 0..N-1 (oldest first)
	total:             Summary,
	rows:              []Summary, // catalog order; All views hold every provider, a provider view holds only its own row
	row_base:          int, // catalog index of rows[0]
	empty:             bool,
	subday_start_secs: i64,
	subday_step_secs:  i64,
	subday_buckets:    []Summary, // non-nil only when granularity != .Daily
}

Source_Data :: struct {
	history_days:  i64,
	grouping:      Grouping,
	granularity:   Granularity,
	tz_label:      [16]u8,
	tz_label_len:  u8,
	budget:        Budget,
	subscriptions: Subscriptions,
	allocator:     mem.Allocator,
	first_ordinal: i64, // date ordinal of the oldest of the 30 days
	dates:         [DAYS]uw.Date,
	catalog:       []string, // byte-sorted unique agent keys, owned
	views:         []View_Data, // index range*(providers+1)+provider
	empty:         []bool,
	// Override colors resolved by catalog index; alpha 0 means no override.
	// nil when no rule matched.
	catalog_colors: []Color,
	status_note:     [STATUS_NOTE_BYTES]u8,
	status_note_len: u8,
}

source_destroy :: proc(s: ^Source_Data) {
	a := s.allocator
	if s.catalog_colors != nil {
		delete(s.catalog_colors, a)
	}
	for k in s.catalog {
		if len(k) > 0 {
			delete(k, a)
		}
	}
	if s.catalog != nil {
		delete(s.catalog, a)
	}
	for &v in s.views {
		if v.rows != nil {
			delete(v.rows, a)
		}
		if v.subday_buckets != nil {
			delete(v.subday_buckets, a)
		}
	}
	if s.views != nil {
		delete(s.views, a)
	}
	if s.empty != nil {
		delete(s.empty, a)
	}
	s^ = {}
}

@(private)
view_index :: proc(providers: int, r: dst.Range, p: i64) -> int {
	return int(r) * (providers + 1) + int(p)
}

// Reject empty keys, malformed UTF-8, C0/C1 controls, DEL and Unicode line or
// paragraph separators. Shared with the provider key and error reason rules.
single_line_ok :: proc(s: string, allow_empty := false) -> bool {
	if len(s) == 0 {
		return allow_empty
	}
	if !utf8.valid_string(s) {
		return false
	}
	for r in s {
		if r < 0x20 || (r >= 0x7f && r <= 0x9f) || r == 0x2028 || r == 0x2029 {
			return false
		}
	}
	return true
}

@(private)
map_uw :: proc(e: uw.Error) -> Error {
	#partial switch e {
	case .None:
		return .None
	case .CostOverflow, .InexactCost:
		return .Cost_Overflow
	case .TokenOverflow:
		return .Token_Overflow
	case .AllocationFailure:
		return .Alloc
	case .InvalidDecimal, .InvalidTimestamp, .InvalidPartition:
		return .Malformed
	case .InvalidCalendar, .MissingBoundary, .UnsupportedDate:
		return .Calendar
	}
	return .Query
}

@(private)
add_checked :: proc(a, b: u64) -> (u64, bool) {
	if a > max(u64) - b {
		return 0, false
	}
	return a + b, true
}

@(private)
token_sum :: proc(i, o, c, r: u64) -> (u64, bool) {
	s := i
	ok: bool
	if s, ok = add_checked(s, o); !ok {
		return 0, false
	}
	if s, ok = add_checked(s, c); !ok {
		return 0, false
	}
	if s, ok = add_checked(s, r); !ok {
		return 0, false
	}
	return s, true
}

// Add one contribution to a summary; checked cost, components and total.
@(private)
summary_add :: proc(s: ^Summary, cost: uw.Decimal, i, o, c, r: u64, est: bool) -> Error {
	t := s.t
	if e := uw.totals_add_parts(&t, cost, i, o, c, r); e != .None {
		return map_uw(e)
	}
	total, terr := uw.totals_total(t)
	if terr != .None {
		return map_uw(terr)
	}
	s.t = t
	s.tokens = total
	s.present = true
	s.estimated = s.estimated || est
	return .None
}

@(private)
summary_merge :: proc(s: ^Summary, o: Summary) -> Error {
	if !o.present {
		return .None
	}
	return summary_add(s, o.t.cost, o.t.input, o.t.output, o.t.creation, o.t.read, o.estimated)
}

@(private)
summary_equal :: proc(a, b: Summary) -> bool {
	if uw.decimal_cmp(a.t.cost, b.t.cost) != 0 {
		return false
	}
	return(
		a.t.input == b.t.input &&
		a.t.output == b.t.output &&
		a.t.creation == b.t.creation &&
		a.t.read == b.t.read &&
		a.tokens == b.tokens &&
		a.present == b.present &&
		a.estimated == b.estimated
	)
}

@(private)
validate_calendar :: proc(in_: Source_Input) -> Error {
	if len(in_.table.days) != DAYS {
		return .Calendar
	}
	if uw.day_table_validate(in_.table) != .None {
		return .Calendar
	}
	for d in in_.table.days {
		start := i128(uw.date_ordinal(d.date)) * i128(uw.SECONDS_PER_DAY)
		end := start + i128(uw.SECONDS_PER_DAY)
		if i128(d.start.secs) != start || d.start.nanos != 0 || i128(d.end.secs) != end || d.end.nanos != 0 {
			return .Calendar
		}
	}
	first := in_.table.days[0]
	last := in_.table.days[DAYS - 1]
	if in_.end != last.end || !uw.instant_valid(in_.end) {
		return .Calendar
	}
	if len(in_.offsets) == 0 || uw.offsets_validate(in_.offsets) != .None {
		return .Calendar
	}
	for seg, i in in_.offsets {
		if seg.offset_seconds != 0 {
			return .Calendar
		}
		if i > 0 && in_.offsets[i - 1].end != seg.start {
			return .Calendar
		}
	}
	if uw.instant_less(first.start, in_.offsets[0].start) || uw.instant_less(in_.offsets[len(in_.offsets) - 1].end, in_.end) {
		return .Calendar
	}
	return .None
}

@(private)
validate_sessions :: proc(rows: []uw.SessionRecord) -> Error {
	for row in rows {
		single := [1]uw.SessionRecord{row}
		if e := uw.validate_sessions(single[:]); e != .None {
			return .Malformed
		}
		if uw.decimal_sign(row.cost) < 0 {
			return .Negative_Cost
		}
		if !single_line_ok(row.agent) {
			return .Malformed
		}
		if _, ok := token_sum(row.input_tokens, row.output_tokens, row.cache_creation_tokens, row.cache_read_tokens); !ok {
			return .Token_Overflow
		}
	}
	return .None
}

// Admit one source revision. On success the result is owned by `allocator`
// and must be released with source_destroy. On failure nothing is retained.
source_build :: proc(
	in_: Source_Input,
	allocator := context.allocator,
	scratch := context.temp_allocator,
) -> (
	out: Source_Data,
	err: Error,
) {
	if err = validate_calendar(in_); err != .None {
		return {}, err
	}
	if err = validate_sessions(in_.sessions); err != .None {
		return {}, err
	}
	first := in_.table.days[0]
	q := uw.SeriesQuery {
		granularity  = .Daily,
		start        = first.start,
		end          = in_.end,
		by_directory = in_.grouping == .Directories,
		by_effort    = true,
	}
	series, qerr := uw.cost_series(in_.sessions, nil, q, in_.table, in_.offsets, scratch, scratch)
	if qerr != .None {
		return {}, map_uw(qerr)
	}
	defer uw.series_destroy(&series)

	// Catalog: unique dimension keys of the returned points, byte-sorted.
	keys := make([dynamic]string, 0, len(series.points), scratch)
	defer delete(keys)
	for p in series.points {
		if _, aerr := append(&keys, group_key(p,in_.grouping)); aerr != nil {
			return {}, .Alloc
		}
	}
	slice.sort_by(keys[:], proc(a, b: string) -> bool {return uw.string_cmp(a, b) < 0})
	unique := make([dynamic]string, 0, len(keys), scratch)
	defer delete(unique)
	for k, i in keys {
		if i == 0 || k != keys[i - 1] {
			if _, aerr := append(&unique, k); aerr != nil {
				return {}, .Alloc
			}
		}
	}
	P := len(unique)
	if P > dst.MAX_PROVIDERS {
		return {}, .Too_Many_Providers
	}

	// `res` stays addressable for the cleanup defer even after `return {}, e`
	// has overwritten the named result.
	res: Source_Data
	res.allocator = allocator
	if in_.history_days < 0 {return {}, .Malformed}
	res.history_days = in_.history_days
	res.grouping = in_.grouping
	res.granularity = in_.granularity
	if len(in_.tz_label) > 0 {
		n := min(len(in_.tz_label), len(res.tz_label))
		copy(res.tz_label[:n], in_.tz_label[:n])
		res.tz_label_len = u8(n)
	}
	res.budget = in_.budget
	res.subscriptions = in_.subscriptions
	if res.subscriptions.count < 0 || res.subscriptions.count > len(res.subscriptions.items) { return {}, .Malformed }
	seen: [5]bool
	for item in res.subscriptions.items[:res.subscriptions.count] {
		if item.provider >= 5 || seen[item.provider] || item.weekly_or_credit < -1 || item.weekly_or_credit > 100 ||
		   item.five_hour < -1 || item.five_hour > 100 { return {}, .Malformed }
		seen[item.provider] = true
	}
	if res.budget.configured && (!uw.decimal_valid(res.budget.limit) || res.budget.limit.neg || res.budget.limit.mag == 0) ||
	   res.budget.measured && (!uw.decimal_valid(res.budget.spend) || res.budget.spend.neg) {
		return {}, .Malformed
	}
	defer if err != .None {
		source_destroy(&res)
	}
	res.first_ordinal = uw.date_ordinal(first.date)
	for d, i in in_.table.days {
		res.dates[i] = d.date
	}
	cat, cerr := make([]string, P, allocator)
	if cerr != nil {
		return {}, .Alloc
	}
	res.catalog = cat
	for k, i in unique {
		if !single_line_ok(k) { return {}, .Malformed }
		c, ok := uw.clone_string(k, allocator)
		if !ok {
			return {}, .Alloc
		}
		res.catalog[i] = c
	}
	rules: []Color_Rule
	#partial switch in_.grouping {
	case .Models:   rules = in_.colors.models
	case .Machines: rules = in_.colors.machines
	}
	for rule in rules {
		j, found := catalog_index(res.catalog, rule.key)
		if !found {
			continue
		}
		if res.catalog_colors == nil {
			colors, aerr := make([]Color, P, allocator)
			if aerr != nil {
				return {}, .Alloc
			}
			res.catalog_colors = colors
		}
		res.catalog_colors[j] = rule.color
	}
	if len(in_.status_note) <= len(res.status_note) && single_line_ok(in_.status_note) {
		copy(res.status_note[:], in_.status_note)
		res.status_note_len = u8(len(in_.status_note))
	}

	// Cells: (day, provider) folded in emitted point order across machines,
	// models and effort.
	cells, kerr := make([]Summary, DAYS * max(P, 1), scratch)
	if kerr != nil {
		return {}, .Alloc
	}
	defer delete(cells, scratch)
	for p in series.points {
		d := int(uw.date_ordinal(p.date) - res.first_ordinal)
		if d < 0 || d >= DAYS {
			return {}, .Calendar
		}
		j, found := catalog_index(res.catalog, group_key(p,in_.grouping))
		if !found {
			return {}, .Inconsistent
		}
		est := p.quality == .SessionEstimated
		if e := summary_add(&cells[d * P + j], p.cost, p.input_tokens, p.output_tokens, p.cache_creation_tokens, p.cache_read_tokens, est); e != .None {
			return {}, e
		}
	}

	nviews := 3 * (P + 1)
	views, verr := make([]View_Data, nviews, allocator)
	if verr != nil {
		return {}, .Alloc
	}
	res.views = views
	empties, eerr := make([]bool, nviews, allocator)
	if eerr != nil {
		return {}, .Alloc
	}
	res.empty = empties
	for r in dst.Range {
		for p in 0 ..= i64(P) {
			vi := view_index(P, r, p)
			// A provider view contributes one row, so admission stays O(P).
			nrows := P if p == 0 else 1
			rows, rerr := make([]Summary, nrows, allocator)
			if rerr != nil {
				return {}, .Alloc
			}
			res.views[vi].rows = rows
			res.views[vi].row_base = 0 if p == 0 else int(p) - 1
			if e := fold_view(&res.views[vi], cells, P, r, p); e != .None {
				return {}, e
			}
			res.empty[vi] = res.views[vi].empty
		}
	}
	if in_.granularity != .Daily {
		src_rows := in_.subday_sessions if len(in_.subday_sessions) > 0 else in_.sessions
		if e := fold_subday_views(&res, src_rows, in_.granularity, in_.grouping, allocator); e != .None {
			return {}, e
		}
	}
	return res, .None
}

@(private)
subday_step :: proc(g: Granularity) -> i64 {
	switch g {
	case .Min15:   return 900
	case .Hourly:  return 3600
	case .SixHour: return 21600
	case .Daily:   return 86400
	}
	return 86400
}

@(private)
subday_key :: proc(r: uw.SessionRecord, g: Grouping) -> string {
	switch g {
	case .Agents:      return r.agent
	case .Models:      return r.model
	case .Machines:    return r.machine
	case .Directories: return r.directory.value if (r.directory.present && len(r.directory.value) > 0) else "(unknown)"
	case .Efforts:     return r.effort.value if (r.effort.present && len(r.effort.value) > 0) else "default"
	}
	return ""
}

@(private)
fold_subday_views :: proc(res: ^Source_Data, rows: []uw.SessionRecord, gran: Granularity, grouping: Grouping, allocator: mem.Allocator) -> Error {
	step := subday_step(gran)
	P := len(res.catalog)
	end_ord := res.first_ordinal + DAYS // exclusive
	for r in dst.Range {
		span_days := dst.days_in_range(r)
		// Keep sub-day bucket counts crisp and bounded for Month:
		// 15m/1h show the newest 7 days at most (96 buckets for Today, 168 for Week 1h).
		if gran == .Min15 && span_days > 1 { span_days = 1 }
		if gran == .Hourly && span_days > 7 { span_days = 7 }
		start_secs := (end_ord - span_days) * 86400
		end_secs := end_ord * 86400
		nbuckets := int((end_secs - start_secs) / step)
		if nbuckets <= 0 { continue }
		for p in 0 ..= i64(P) {
			vi := view_index(P, r, p)
			buckets, berr := make([]Summary, nbuckets, allocator)
			if berr != nil { return .Alloc }
			res.views[vi].subday_start_secs = start_secs
			res.views[vi].subday_step_secs = step
			res.views[vi].subday_buckets = buckets
		}
		for row in rows {
			ts := row.timestamp.secs
			if ts < start_secs || ts >= end_secs { continue }
			bi := int((ts - start_secs) / step)
			if bi < 0 || bi >= nbuckets { continue }
			j, found := catalog_index(res.catalog, subday_key(row, grouping))
			if !found { continue }
			est := row.quality == .SessionEstimated
			vi_all := view_index(P, r, 0)
			if e := summary_add(&res.views[vi_all].subday_buckets[bi], row.cost, row.input_tokens, row.output_tokens, row.cache_creation_tokens, row.cache_read_tokens, est); e != .None {
				return e
			}
			vi_p := view_index(P, r, i64(j) + 1)
			if e := summary_add(&res.views[vi_p].subday_buckets[bi], row.cost, row.input_tokens, row.output_tokens, row.cache_creation_tokens, row.cache_read_tokens, est); e != .None {
				return e
			}
		}
	}
	return .None
}

// Index of `key` in the byte-sorted catalog.
catalog_index :: proc(catalog: []string, key: string) -> (int, bool) {
	lo := 0
	hi := len(catalog)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		c := uw.string_cmp(catalog[mid], key)
		if c == 0 {
			return mid, true
		}
		if c < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return 0, false
}

// Fold one view both by day and by provider and require agreement.
@(private)
fold_view :: proc(v: ^View_Data, cells: []Summary, P: int, r: dst.Range, p: i64) -> Error {
	n := int(dst.days_in_range(r))
	d0 := DAYS - n
	// Days, each across providers in catalog order.
	for i in 0 ..< n {
		d := d0 + i
		if p == 0 {
			for j in 0 ..< P {
				if e := summary_merge(&v.days[i], cells[d * P + j]); e != .None {
					return e
				}
			}
		} else {
			if e := summary_merge(&v.days[i], cells[d * P + int(p) - 1]); e != .None {
				return e
			}
		}
	}
	// Providers across ascending dates.
	for k in 0 ..< len(v.rows) {
		j := v.row_base + k
		for d in d0 ..< DAYS {
			if e := summary_merge(&v.rows[k], cells[d * P + j]); e != .None {
				return e
			}
		}
	}
	// Grand totals both ways.
	by_days: Summary
	for i in 0 ..< n {
		if e := summary_merge(&by_days, v.days[i]); e != .None {
			return e
		}
	}
	by_rows: Summary
	for k in 0 ..< len(v.rows) {
		if e := summary_merge(&by_rows, v.rows[k]); e != .None {
			return e
		}
	}
	if !summary_equal(by_days, by_rows) {
		return .Inconsistent
	}
	v.total = by_days
	v.empty = !by_days.present
	return .None
}

// Admit `in_` under every grouping and discard the results. A host calls this
// once at admission so that a later regroup (which rebuilds the source with a
// different key) cannot fail on data the first grouping accepted, such as a
// model or machine name with control characters.
source_validate_all_groupings :: proc(in_: Source_Input, allocator := context.allocator, scratch := context.temp_allocator) -> Error {
	for g in Grouping {
		candidate := in_
		candidate.grouping = g
		built, e := source_build(candidate, allocator, scratch)
		if e != .None {
			return e
		}
		source_destroy(&built)
	}
	return .None
}
