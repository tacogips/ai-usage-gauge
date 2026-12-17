package usage_snapshot_windows

// Shared value types. Every row type is a plain value struct whose strings are
// borrowed from the caller for the duration of a call. Result types that own
// memory carry their allocator and have one destroy procedure each.

LOCAL_MACHINE :: "local"

// Explicit failure modes. A procedure that returns anything but .None has
// produced no usable partial result.
Error :: enum u8 {
	None,
	CostOverflow, // exact result outside the 96-bit decimal domain
	InexactCost, // exact result needs rounding (non-terminating or scale > 28)
	TokenOverflow, // u64 token component or total sum overflowed
	InvalidDecimal, // malformed text or value outside the decimal domain
	InvalidTimestamp, // nanos >= 1e9 or shifted instant outside i64 seconds
	InvalidBucket, // bucket or hour floor underflows i64 seconds
	InvalidCalendar, // malformed day table, offset table or date
	MissingBoundary, // required local day or offset is not covered
	UnsupportedDate, // a local date label was skipped by the zone
	InvalidCycle, // zero custom hours
	InvalidWatermark, // not a UTC quarter hour inside today
	InvalidPartition, // malformed row (empty machine, bad date, ...)
	DivisionByZero,
	AllocationFailure,
}

// An optional string. present=false (absent) differs from present with "".
OptString :: struct {
	present: bool,
	value:   string,
}

some_string :: proc(s: string) -> OptString {
	return OptString{present = true, value = s}
}

opt_string_equal :: proc(a, b: OptString) -> bool {
	if a.present != b.present {
		return false
	}
	return !a.present || a.value == b.value
}

// Byte-order three-way compare.
string_cmp :: proc(a, b: string) -> int {
	n := min(len(a), len(b))
	for i in 0 ..< n {
		if a[i] != b[i] {
			return -1 if a[i] < b[i] else 1
		}
	}
	if len(a) == len(b) {
		return 0
	}
	return -1 if len(a) < len(b) else 1
}

// Absent sorts before present, then byte order.
opt_string_cmp :: proc(a, b: OptString) -> int {
	if a.present != b.present {
		return 1 if a.present else -1
	}
	if !a.present {
		return 0
	}
	return string_cmp(a.value, b.value)
}

Quality :: enum u8 {
	Timestamped,
	SessionEstimated,
}

// An already priced, caller-deduplicated usage event.
PricedEvent :: struct {
	timestamp:             Instant,
	agent:                 string,
	model:                 string,
	session_id:            string,
	input_tokens:          u64,
	output_tokens:         u64,
	cache_creation_tokens: u64, // includes creation subtypes
	cache_read_tokens:     u64,
	directory:             OptString,
	effort:                OptString,
	cost:                  Decimal,
}

// Daily projection row. total_tokens is ignored on input and recomputed.
DailyRecord :: struct {
	date:                  Date,
	agent:                 string,
	model:                 string,
	cost:                  Decimal,
	input_tokens:          u64,
	output_tokens:         u64,
	cache_creation_tokens: u64,
	cache_read_tokens:     u64,
	total_tokens:          u64,
	machine:               string,
	directory:             OptString,
	effort:                OptString,
}

// Session projection row (15-minute UTC bucket when produced by aggregation).
SessionRecord :: struct {
	timestamp:             Instant,
	agent:                 string,
	model:                 string,
	cost:                  Decimal,
	input_tokens:          u64,
	output_tokens:         u64,
	cache_creation_tokens: u64,
	cache_read_tokens:     u64,
	total_tokens:          u64,
	quality:               Quality,
	machine:               string,
	directory:             OptString,
	effort:                OptString,
}

// Five-hour block point.
CostRecord :: struct {
	timestamp: Instant,
	cost:      Decimal,
	models:    []string, // sorted, unique
	machine:   string,
	directory: OptString,
}

clone_string :: proc(s: string, allocator := context.allocator) -> (r: string, ok: bool) {
	if len(s) == 0 {
		return "", true
	}
	buf, err := make([]u8, len(s), allocator)
	if err != nil {
		return "", false
	}
	copy(buf, transmute([]u8)s)
	return string(buf), true
}

clone_opt_string :: proc(s: OptString, allocator := context.allocator) -> (r: OptString, ok: bool) {
	if !s.present {
		return OptString{}, true
	}
	v, fine := clone_string(s.value, allocator)
	if !fine {
		return OptString{}, false
	}
	return OptString{present = true, value = v}, true
}

delete_string :: proc(s: string, allocator := context.allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}

delete_opt_string :: proc(s: OptString, allocator := context.allocator) {
	if s.present {
		delete_string(s.value, allocator)
	}
}
