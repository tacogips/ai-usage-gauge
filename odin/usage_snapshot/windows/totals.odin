package usage_snapshot_windows

import "core:mem"

// Direct raw scans grouped by directory and by session. Each event counts
// once at its exact timestamp inside [start, end) and passes the directory
// filter. Keys are sorted: absent directory first, then byte order.

DirectoryTotal :: struct {
	directory: OptString, // absent is its own key, distinct from present ""
	cost:      Decimal,
	events:    int,
}

SessionTotal :: struct {
	agent:      string,
	session_id: string,
	cost:       Decimal,
	events:     int,
}

@(private)
Total_Ctx :: struct {
	events: []PricedEvent,
}

directory_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Total_Ctx)ctx
	return opt_string_cmp(c.events[a].directory, c.events[b].directory) < 0
}

session_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Total_Ctx)ctx
	if k := string_cmp(c.events[a].agent, c.events[b].agent); k != 0 {
		return k < 0
	}
	return string_cmp(c.events[a].session_id, c.events[b].session_id) < 0
}

// Indices of events inside the window that pass the filter, in input order.
select_events :: proc(
	events: []PricedEvent,
	start, end: Instant,
	dirs: DirSet,
	scratch: mem.Allocator,
) -> (
	[]int,
	Error,
) {
	count := 0
	for row in events {
		if instant_in_window(row.timestamp, start, end) && dir_matches(dirs, row.directory) {
			count += 1
		}
	}
	idx, aerr := make([]int, count, scratch)
	if aerr != nil {
		return nil, .AllocationFailure
	}
	k := 0
	for row, i in events {
		if instant_in_window(row.timestamp, start, end) && dir_matches(dirs, row.directory) {
			idx[k] = i
			k += 1
		}
	}
	return idx, .None
}

directory_totals_destroy :: proc(rows: []DirectoryTotal, allocator := context.allocator) {
	for row in rows {
		delete_opt_string(row.directory, allocator)
	}
	if len(rows) > 0 {
		delete(rows, allocator)
	}
}

session_totals_destroy :: proc(rows: []SessionTotal, allocator := context.allocator) {
	for row in rows {
		delete_string(row.agent, allocator)
		delete_string(row.session_id, allocator)
	}
	if len(rows) > 0 {
		delete(rows, allocator)
	}
}

// Failure cleanup: release the strings of the first `filled` rows and the
// whole allocation even when `filled` is zero.
directory_totals_abort :: proc(rows: []DirectoryTotal, filled: int, allocator: mem.Allocator) {
	for i in 0 ..< filled {
		delete_opt_string(rows[i].directory, allocator)
	}
	if len(rows) > 0 {
		delete(rows, allocator)
	}
}

session_totals_abort :: proc(rows: []SessionTotal, filled: int, allocator: mem.Allocator) {
	for i in 0 ..< filled {
		delete_string(rows[i].agent, allocator)
		delete_string(rows[i].session_id, allocator)
	}
	if len(rows) > 0 {
		delete(rows, allocator)
	}
}

// Per-directory totals, including a separate absent-directory key.
directory_totals :: proc(
	events: []PricedEvent,
	start, end: Instant,
	directories: []string,
	scratch := context.allocator,
	allocator := context.allocator,
) -> (
	rows: []DirectoryTotal,
	err: Error,
) {
	if !instant_valid(start) || !instant_valid(end) {
		return nil, .InvalidTimestamp
	}
	if !instant_less(start, end) {
		return nil, .None
	}
	if e := validate_events(events); e != .None {
		return nil, e
	}
	dirs, derr := dirset_build(directories, scratch)
	if derr != .None {
		return nil, derr
	}
	defer dirset_destroy(&dirs, scratch)
	picked, perr := select_events(events, start, end, dirs, scratch)
	if perr != .None {
		return nil, perr
	}
	defer delete(picked, scratch)
	if len(picked) == 0 {
		return nil, .None
	}
	ctx := Total_Ctx{events = events}
	if e := sort_indices(picked, &ctx, directory_less, scratch); e != .None {
		return nil, e
	}
	groups := 0
	for p in 0 ..< len(picked) {
		if p == 0 || opt_string_cmp(events[picked[p - 1]].directory, events[picked[p]].directory) != 0 {
			groups += 1
		}
	}
	out, aerr := make([]DirectoryTotal, groups, allocator)
	if aerr != nil {
		return nil, .AllocationFailure
	}
	g := -1
	for p in 0 ..< len(picked) {
		ev := events[picked[p]]
		if p == 0 || opt_string_cmp(events[picked[p - 1]].directory, ev.directory) != 0 {
			g += 1
			dir, ok := clone_opt_string(ev.directory, allocator)
			if !ok {
				directory_totals_abort(out, g, allocator)
				return nil, .AllocationFailure
			}
			out[g].directory = dir
		}
		sum, serr := decimal_add(out[g].cost, ev.cost)
		if serr != .None {
			directory_totals_abort(out, g + 1, allocator)
			return nil, serr
		}
		out[g].cost = sum
		out[g].events += 1
	}
	return out, .None
}

// Per-session totals keyed by (agent, session id) from the raw events.
// Stored session metrics carry no session id and cannot reconstruct this.
session_totals :: proc(
	events: []PricedEvent,
	start, end: Instant,
	directories: []string,
	scratch := context.allocator,
	allocator := context.allocator,
) -> (
	rows: []SessionTotal,
	err: Error,
) {
	if !instant_valid(start) || !instant_valid(end) {
		return nil, .InvalidTimestamp
	}
	if !instant_less(start, end) {
		return nil, .None
	}
	if e := validate_events(events); e != .None {
		return nil, e
	}
	dirs, derr := dirset_build(directories, scratch)
	if derr != .None {
		return nil, derr
	}
	defer dirset_destroy(&dirs, scratch)
	picked, perr := select_events(events, start, end, dirs, scratch)
	if perr != .None {
		return nil, perr
	}
	defer delete(picked, scratch)
	if len(picked) == 0 {
		return nil, .None
	}
	ctx := Total_Ctx{events = events}
	if e := sort_indices(picked, &ctx, session_less, scratch); e != .None {
		return nil, e
	}
	groups := 0
	for p in 0 ..< len(picked) {
		if p == 0 || session_less(&ctx, picked[p - 1], picked[p]) {
			groups += 1
		}
	}
	out, aerr := make([]SessionTotal, groups, allocator)
	if aerr != nil {
		return nil, .AllocationFailure
	}
	g := -1
	for p in 0 ..< len(picked) {
		ev := events[picked[p]]
		if p == 0 || session_less(&ctx, picked[p - 1], picked[p]) {
			g += 1
			agent, ok1 := clone_string(ev.agent, allocator)
			sid, ok2 := clone_string(ev.session_id, allocator)
			out[g].agent = agent
			out[g].session_id = sid
			if !ok1 || !ok2 {
				session_totals_abort(out, g + 1, allocator)
				return nil, .AllocationFailure
			}
		}
		sum, serr := decimal_add(out[g].cost, ev.cost)
		if serr != .None {
			session_totals_abort(out, g + 1, allocator)
			return nil, serr
		}
		out[g].cost = sum
		out[g].events += 1
	}
	return out, .None
}
