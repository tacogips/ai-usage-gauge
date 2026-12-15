#+test
package usage_windows

import "core:mem"
import "core:testing"

// Shared fixtures. Everything is synthetic: fixed dates, fixed zone rules and
// in-memory rows. No clock, file, network or environment access.

at :: proc(y: i32, m: u8, d: u8, hh: i64 = 0, mm: i64 = 0, ss: i64 = 0, nanos: u32 = 0) -> Instant {
	return Instant{secs = date_ordinal(Date{y, m, d}) * 86_400 + hh * 3600 + mm * 60 + ss, nanos = nanos}
}

dec :: proc(t: ^testing.T, text: string) -> Decimal {
	d, err := decimal_parse(text)
	testing.expectf(t, err == .None, "decimal_parse(%q) failed: %v", text, err)
	return d
}

// ----------------------------------------------------------------- zone rules

// Offset in seconds of local midnight (UTC = local - offset).
Zone_Proc :: #type proc(d: Date) -> i64

utc_zone :: proc(d: Date) -> i64 {
	return 0
}

tokyo_zone :: proc(d: Date) -> i64 {
	return 9 * 3600
}

kolkata_zone :: proc(d: Date) -> i64 {
	return 19_800
}

// America/New_York in 2026: EDT (-4h) from the local midnight of 2026-03-09
// through the local midnight of 2026-11-01, EST (-5h) otherwise.
ny_zone :: proc(d: Date) -> i64 {
	o := date_ordinal(d)
	if o >= date_ordinal(Date{2026, 3, 9}) && o <= date_ordinal(Date{2026, 11, 1}) {
		return -4 * 3600
	}
	return -5 * 3600
}

build_days :: proc(first: Date, count: int, zone: Zone_Proc) -> []DayBoundary {
	days := make([]DayBoundary, count)
	base := date_ordinal(first)
	for i in 0 ..< count {
		d := date_from_ordinal(base + i64(i))
		n := date_from_ordinal(base + i64(i) + 1)
		days[i] = DayBoundary {
			date  = d,
			start = Instant{secs = date_ordinal(d) * 86_400 - zone(d)},
			end   = Instant{secs = date_ordinal(n) * 86_400 - zone(n)},
		}
	}
	return days
}

// ------------------------------------------------------------ failing allocator

// Allows `limit` allocation requests, then reports Out_Of_Memory.
Fail_Alloc :: struct {
	backing: mem.Allocator,
	limit:   int,
	calls:   int,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := cast(^Fail_Alloc)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls > f.limit {
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(f: ^Fail_Alloc) -> mem.Allocator {
	return mem.Allocator{procedure = fail_alloc_proc, data = f}
}

// ------------------------------------------------------------------ builders

ev :: proc(
	ts: Instant,
	cost: Decimal,
	agent := "claude",
	model := "m",
	directory := OptString{},
	tokens: u64 = 0,
) -> PricedEvent {
	return PricedEvent {
		timestamp = ts,
		agent = agent,
		model = model,
		session_id = "s",
		input_tokens = tokens,
		directory = directory,
		cost = cost,
	}
}

sess :: proc(
	ts: Instant,
	cost: Decimal,
	agent := "claude",
	model := "m",
	directory := OptString{},
	machine := LOCAL_MACHINE,
) -> SessionRecord {
	return SessionRecord{timestamp = ts, agent = agent, model = model, cost = cost, machine = machine, directory = directory}
}

daily :: proc(
	date: Date,
	cost: Decimal,
	agent := "claude",
	model := "m",
	tokens: u64 = 0,
	machine := LOCAL_MACHINE,
) -> DailyRecord {
	return DailyRecord {
		date = date,
		agent = agent,
		model = model,
		cost = cost,
		input_tokens = tokens,
		total_tokens = tokens,
		machine = machine,
	}
}
