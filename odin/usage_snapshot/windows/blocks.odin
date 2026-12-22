package usage_snapshot_windows

import "core:mem"

// Port of aggregation/blocks.rs build_blocks: replay a complete, deduplicated
// event history from a known regenerative reset into five-hour blocks.
// Prefix discovery and persisted file anchors stay outside this package.
//
// A block starts at the UTC hour floor of its first event. A new block opens
// when the event is at least five hours after the block start, or at least
// five hours after the previous event (equal timestamps stay together).
// Whole blocks are returned when their last event is at or after range_start
// and their start is before range_end: block overlap, which differs from a
// per-record point selection.

BLOCK_SECONDS :: i64(5 * 3600)

// later >= earlier + secs, evaluated with an i128 difference so no i64 domain
// instant can overflow.
@(private)
block_elapsed_at_least :: proc(later, earlier: Instant, secs: i64) -> bool {
	dsecs := i128(later.secs) - i128(earlier.secs)
	if dsecs > i128(secs) {
		return true
	}
	if dsecs == i128(secs) {
		return later.nanos >= earlier.nanos
	}
	return false
}

@(private)
Block_Acc :: struct {
	start:  Instant,
	last:   Instant,
	cost:   Decimal,
	models: [dynamic]string, // borrowed from the events
}

@(private)
Block_Ctx :: struct {
	events: []PricedEvent,
}

block_event_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^Block_Ctx)ctx
	return instant_less(c.events[a].timestamp, c.events[b].timestamp)
}

cost_records_destroy :: proc(records: []CostRecord, allocator := context.allocator) {
	for rec in records {
		for m in rec.models {
			delete_string(m, allocator)
		}
		if len(rec.models) > 0 {
			delete(rec.models, allocator)
		}
	}
	if len(records) > 0 {
		delete(records, allocator)
	}
}

// Failure cleanup for a partially filled result, including filled == 0.
cost_records_abort :: proc(records: []CostRecord, filled: int, allocator: mem.Allocator) {
	for i in 0 ..< filled {
		for m in records[i].models {
			delete_string(m, allocator)
		}
		if len(records[i].models) > 0 {
			delete(records[i].models, allocator)
		}
	}
	if len(records) > 0 {
		delete(records, allocator)
	}
}

build_blocks :: proc(
	events: []PricedEvent,
	range_start, range_end: Instant,
	scratch := context.allocator,
	allocator := context.allocator,
) -> (
	records: []CostRecord,
	err: Error,
) {
	if !instant_valid(range_start) || !instant_valid(range_end) {
		return nil, .InvalidTimestamp
	}
	if e := validate_events(events); e != .None {
		return nil, e
	}
	n := len(events)
	if n == 0 {
		return nil, .None
	}
	ctx := Block_Ctx{events = events}
	order, oerr := make_indices(n, scratch)
	if oerr != .None {
		return nil, oerr
	}
	defer delete(order, scratch)
	if e := sort_indices(order, &ctx, block_event_less, scratch); e != .None {
		return nil, e
	}

	blocks, berr := make([dynamic]Block_Acc, 0, 8, scratch)
	if berr != nil {
		return nil, .AllocationFailure
	}
	defer {
		for &b in blocks {
			delete(b.models)
		}
		delete(blocks)
	}

	for oi in order {
		ev := events[oi]
		ts := ev.timestamp
		opens := len(blocks) == 0
		if !opens {
			cur := &blocks[len(blocks) - 1]
			opens = block_elapsed_at_least(ts, cur.start, BLOCK_SECONDS) || block_elapsed_at_least(ts, cur.last, BLOCK_SECONDS)
		}
		if opens {
			if !floor_multiple_fits(ts.secs, HOUR_SECONDS) {
				return nil, .InvalidBucket
			}
			models, merr := make([dynamic]string, 0, 4, scratch)
			if merr != nil {
				return nil, .AllocationFailure
			}
			if _, e := append(&models, ev.model); e != nil {
				delete(models)
				return nil, .AllocationFailure
			}
			acc := Block_Acc {
				start  = Instant{secs = floor_multiple(ts.secs, HOUR_SECONDS), nanos = 0},
				last   = ts,
				cost   = ev.cost,
				models = models,
			}
			if _, e := append(&blocks, acc); e != nil {
				delete(models)
				return nil, .AllocationFailure
			}
		} else {
			cur := &blocks[len(blocks) - 1]
			sum, serr := decimal_add(cur.cost, ev.cost)
			if serr != .None {
				return nil, serr
			}
			cur.cost = sum
			seen := false
			for m in cur.models {
				if m == ev.model {
					seen = true
					break
				}
			}
			if !seen {
				if _, e := append(&cur.models, ev.model); e != nil {
					return nil, .AllocationFailure
				}
			}
			cur.last = ts
		}
	}

	kept := 0
	for b in blocks {
		if instant_less_eq(range_start, b.last) && instant_less(b.start, range_end) {
			kept += 1
		}
	}
	if kept == 0 {
		return nil, .None
	}
	out, aerr := make([]CostRecord, kept, allocator)
	if aerr != nil {
		return nil, .AllocationFailure
	}
	filled := 0
	for &b in blocks {
		if !(instant_less_eq(range_start, b.last) && instant_less(b.start, range_end)) {
			continue
		}
		if e := sort_strings(b.models[:], scratch); e != .None {
			cost_records_abort(out, filled, allocator)
			return nil, e
		}
		models, merr := make([]string, len(b.models), allocator)
		if merr != nil {
			cost_records_abort(out, filled, allocator)
			return nil, .AllocationFailure
		}
		cloned := 0
		for m, i in b.models {
			s, ok := clone_string(m, allocator)
			if !ok {
				for j in 0 ..< cloned {
					delete_string(models[j], allocator)
				}
				delete(models, allocator)
				cost_records_abort(out, filled, allocator)
				return nil, .AllocationFailure
			}
			models[i] = s
			cloned += 1
		}
		out[filled] = CostRecord {
			timestamp = b.start,
			cost      = b.cost,
			models    = models,
			machine   = LOCAL_MACHINE,
		}
		filled += 1
	}
	return out, .None
}
