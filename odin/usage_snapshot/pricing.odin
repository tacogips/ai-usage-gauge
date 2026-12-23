package usage_snapshot

import "core:mem"
import S "../usage_sources"
import W "windows"

// Exact integer pricing in 1/100 picodollars, rounded once per event to
// picodollars by nearest-even (design I2). No floating point anywhere.

PICO_LIMIT :: u128(1) << 96

@(private)
fallback_entry :: proc(model: string, input_pair, output_pair: u64) -> RateEntry {
	// Rust pairs are Decimal::new(pair, 8) USD/token = pair * 10^4 picodollars.
	return RateEntry{model = model, input = input_pair * 10_000, output = output_pair * 10_000}
}

// Pre-sorted in byte order of model (verified by test_fallback_table_sorted);
// lookups binary-search the table directly, no per-finish index sort.
@(private)
fallback_data: []RateEntry = {
		RateEntry{model = "claude-3-5-haiku", input = 1000000, output = 5000000},
		RateEntry{model = "claude-3-5-sonnet-20241022", input = 3000000, output = 15000000},
		RateEntry{model = "claude-3-7-sonnet", input = 3000000, output = 15000000},
		RateEntry{model = "claude-fable-5-1", input = 8000000, output = 40000000},
		RateEntry{model = "claude-fable-5-2", input = 8000000, output = 40000000},
		RateEntry{model = "claude-haiku-4-5", input = 1000000, output = 5000000},
		RateEntry{model = "claude-haiku-4.5", input = 1000000, output = 5000000},
		RateEntry{model = "claude-haiku-5", input = 1000000, output = 5000000},
		RateEntry{model = "claude-haiku-5-5", input = 1000000, output = 5000000},
		RateEntry{model = "claude-haiku-5.5", input = 1000000, output = 5000000},
		RateEntry{model = "claude-opus-4", input = 15000000, output = 75000000},
		RateEntry{model = "claude-opus-4-1", input = 15000000, output = 75000000},
		RateEntry{model = "claude-opus-4-5", input = 5000000, output = 25000000},
		RateEntry{model = "claude-opus-4-6", input = 5000000, output = 25000000},
		RateEntry{model = "claude-opus-4.1", input = 15000000, output = 75000000},
		RateEntry{model = "claude-opus-4.5", input = 5000000, output = 25000000},
		RateEntry{model = "claude-opus-4.6", input = 5000000, output = 25000000},
		RateEntry{model = "claude-opus-5", input = 4000000, output = 20000000},
		RateEntry{model = "claude-opus-5-5", input = 4000000, output = 20000000},
		RateEntry{model = "claude-opus-5-6", input = 4000000, output = 20000000},
		RateEntry{model = "claude-opus-5.5", input = 4000000, output = 20000000},
		RateEntry{model = "claude-sonnet-4", input = 3000000, output = 15000000},
		RateEntry{model = "claude-sonnet-4-5", input = 3000000, output = 15000000},
		RateEntry{model = "claude-sonnet-4-6", input = 3000000, output = 15000000},
		RateEntry{model = "claude-sonnet-4.5", input = 3000000, output = 15000000},
		RateEntry{model = "claude-sonnet-4.6", input = 3000000, output = 15000000},
		RateEntry{model = "claude-sonnet-5", input = 3000000, output = 15000000},
		RateEntry{model = "claude-sonnet-5-5", input = 3000000, output = 15000000},
		RateEntry{model = "claude-sonnet-5-6", input = 3000000, output = 15000000},
		RateEntry{model = "claude-sonnet-5.5", input = 3000000, output = 15000000},
		RateEntry{model = "gemini-2.0-flash", input = 100000, output = 400000},
		RateEntry{model = "gemini-2.5-flash", input = 300000, output = 2500000},
		RateEntry{model = "gemini-2.5-pro", input = 1250000, output = 10000000},
		RateEntry{model = "gemini-4-neon", input = 3000000, output = 15000000},
		RateEntry{model = "gpt-4.1", input = 2000000, output = 8000000},
		RateEntry{model = "gpt-5", input = 1250000, output = 10000000},
		RateEntry{model = "gpt-5-codex", input = 1250000, output = 10000000},
		RateEntry{model = "gpt-5.1", input = 1250000, output = 10000000},
		RateEntry{model = "gpt-5.1-codex", input = 1250000, output = 10000000},
		RateEntry{model = "gpt-5.2", input = 1750000, output = 14000000},
		RateEntry{model = "gpt-5.2-codex", input = 1250000, output = 10000000},
		RateEntry{model = "gpt-5.3-codex", input = 1750000, output = 14000000},
		RateEntry{model = "gpt-5.4", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-5.5", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-5.6", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-6", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-6-luna", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-6.1", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-6.1-sol", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-6.1-terra", input = 1000000, output = 5000000},
		RateEntry{model = "gpt-6.2", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-6.2-astra", input = 2500000, output = 15000000},
		RateEntry{model = "gpt-6.2-sol", input = 2000000, output = 10000000},
		RateEntry{model = "o3", input = 2000000, output = 8000000},
		RateEntry{model = "o4-mini", input = 1100000, output = 4400000},
	}

@(private)
fallback_table :: proc() -> []RateEntry {
	return fallback_data
}

@(private)
lower_ascii :: proc(s: string, scratch: mem.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	// Fast path: already lowercase, return the input without allocating.
	has_upper := false
	for i in 0 ..< len(s) {
		if s[i] >= 'A' && s[i] <= 'Z' {
			has_upper = true
			break
		}
	}
	if !has_upper {
		return s, true
	}
	buf, err := make([]u8, len(s), scratch)
	if err != nil {
		return "", false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 'A' && c <= 'Z' {
			c += 32
		}
		buf[i] = c
	}
	return string(buf), true
}

is_reserved_model :: proc(lower: string) -> bool {
	return lower == "unknown" || (len(lower) > 0 && lower[0] == '<')
}

@(private)
bare_name :: proc(lower: string) -> string {
	for i in 0 ..< len(lower) {
		if lower[i] == '/' {
			return lower[i + 1:]
		}
	}
	return lower
}

@(private)
strip_suffixes :: proc(name: string) -> string {
	s := name
	for len(s) >= 2 && s[len(s) - 2] == ':' && s[len(s) - 1] == '0' {
		s = s[:len(s) - 2]
	}
	digits :: proc(c: u8) -> bool { return c >= '0' && c <= '9' }
	if len(s) >= 9 && s[len(s) - 9] == '-' {
		ok := true
		for i in len(s) - 8 ..< len(s) {
			ok = ok && digits(s[i])
		}
		if ok {
			return s[:len(s) - 9]
		}
	}
	if len(s) >= 11 && s[len(s) - 11] == '-' && s[len(s) - 6] == '-' && s[len(s) - 3] == '-' {
		ok := true
		for i in len(s) - 10 ..< len(s) {
			ok = ok && (i == len(s) - 6 || i == len(s) - 3 || digits(s[i]))
		}
		if ok {
			return s[:len(s) - 11]
		}
	}
	return s
}

// Sorted-index rate lookup (B5): entries are indexed once per finish in
// model byte order, so each event lookup is O(log K) binary searches
// instead of linear scans over the table.
@(private)
sorted_rate_indices :: proc(entries: []RateEntry, scratch: mem.Allocator) -> ([]int, Error) {
	if len(entries) == 0 {
		return nil, .None
	}
	idx, e := W.make_indices(len(entries), scratch)
	if e != .None {
		return nil, .AllocationFailure
	}
	ctx := Rate_Ctx{entries = entries}
	if se := W.sort_indices(idx, &ctx, rate_less, scratch); se != .None {
		delete(idx, scratch)
		return nil, map_w_error(se)
	}
	return idx, .None
}

// Compare an entry model against the virtual target prefix+key without
// materializing the concatenated string.
@(private)
cmp_virtual :: proc(model: string, prefix: string, key: string) -> int {
	lt := len(prefix) + len(key)
	n := min(len(model), lt)
	for i in 0 ..< n {
		c := key[i - len(prefix)] if i >= len(prefix) else prefix[i]
		if model[i] != c {
			return -1 if model[i] < c else 1
		}
	}
	if len(model) != lt {
		return -1 if len(model) < lt else 1
	}
	return 0
}

@(private)
try_key_in_table :: proc(table: []RateEntry, idx: []int, key: string) -> (RateEntry, bool) {
	// Binary search idx (sorted by model) for an exact model == target,
	// where target is key (prefix "") or prefix+key for each prefix.
	search :: proc(table: []RateEntry, idx: []int, prefix: string, key: string) -> (RateEntry, bool) {
		// idx == nil means the table itself is already sorted (fallback).
		lo, hi := 0, len(idx) if idx != nil else len(table)
		for lo < hi {
			mid := lo + (hi - lo) / 2
			at := idx[mid] if idx != nil else mid
			c := cmp_virtual(table[at].model, prefix, key)
			if c == 0 {
				return table[at], true
			} else if c < 0 {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		return RateEntry{}, false
	}
	if e, ok := search(table, idx, "", key); ok {
		return e, true
	}
	prefixes := [6]string{"anthropic/", "openai/", "google/", "gemini/", "vertex_ai/", "bedrock/"}
	for p in prefixes {
		if e, ok := search(table, idx, p, key); ok {
			return e, true
		}
	}
	return RateEntry{}, false
}

@(private)
resolve_in_table :: proc(table: []RateEntry, idx: []int, lower: string, depth: int) -> (RateEntry, bool) {
	if depth > 8 {
		return RateEntry{}, false
	}
	if e, ok := try_key_in_table(table, idx, lower); ok {
		return e, true
	}
	bare := bare_name(lower)
	if bare != lower {
		if e, ok := try_key_in_table(table, idx, bare); ok {
			return e, true
		}
	}
	stripped := strip_suffixes(bare)
	if stripped != bare {
		return resolve_in_table(table, idx, stripped, depth + 1)
	}
	return RateEntry{}, false
}

@(private)
family_fallback :: proc(lower: string) -> (RateEntry, bool) {
	name := bare_name(lower)
	if is_reserved_model(name) {
		return RateEntry{}, false
	}
	has_prefix :: proc(s, p: string) -> bool {
		return len(s) >= len(p) && s[:len(p)] == p
	}
	pair: [2]u64
	if has_prefix(name, "claude-opus-") {
		pair = {500, 2500}
	} else if has_prefix(name, "claude-haiku-") {
		pair = {100, 500}
	} else if has_prefix(name, "claude-sonnet-") || has_prefix(name, "claude-fable-") {
		pair = {300, 1500}
	} else if has_prefix(name, "gpt-6") || has_prefix(name, "gpt-5") {
		pair = {250, 1500}
	} else {
		return RateEntry{}, false
	}
	return fallback_entry(name, pair[0], pair[1]), true
}

@(private)
agy_schedule_entry :: proc(lower: string, secs: i64) -> (RateEntry, bool) {
	// Rates are Decimal::new(v, 9) USD/token -> v * 1000 picodollars.
	mk :: proc(model: string, input, output, read: u64) -> RateEntry {
		return RateEntry{
			model = model,
			input = input * 1000,
			output = output * 1000,
			has_read = true,
			read = read * 1000,
		}
	}
	switch lower {
	case "gemini-4-neon":
		return mk(lower, 3000, 15000, 150), true
	case "gemini-4-hydrogen":
		return mk(lower, 1500, 7500, 75), true
	case "gemini-4-argon", "gemini-4-carbon":
		if secs < 1_796_083_200 {
			return mk(lower, 2000, 10000, 100), true
		}
		return mk(lower, 4000, 20000, 200), true
	case "gemini-3.8-flash":
		if secs < 1_798_761_600 {
			return mk(lower, 750, 3750, 75), true
		}
		return mk(lower, 1500, 7500, 150), true
	}
	return RateEntry{}, false
}

@(private)
agy_scheduled :: proc(lower: string, secs: i64) -> (RateEntry, bool) {
	// Review note 5: same provider prefixes and suffix stripping as tables.
	if e, ok := agy_schedule_entry(lower, secs); ok {
		return e, true
	}
	bare := bare_name(lower)
	if bare != lower {
		if e, ok := agy_schedule_entry(bare, secs); ok {
			return e, true
		}
	}
	cands := [2]string{lower, bare}
	for cand in cands {
		stripped := strip_suffixes(cand)
		if stripped != cand {
			if e, ok := agy_schedule_entry(stripped, secs); ok {
				return e, true
			}
		}
	}
	return RateEntry{}, false
}

Priced :: struct {
	cost:          W.Decimal,
	unpriced:      bool,
	estimated:     bool,
	invalid_split: bool,
}

// Hundredths of a picodollar -> picodollars, nearest, ties to even.
round_half_even_100 :: proc(hundredths: u128) -> (u128, bool) {
	q := hundredths / 100
	r := hundredths % 100
	if r > 50 || (r == 50 && q % 2 == 1) {
		q += 1
	}
	if q >= PICO_LIMIT {
		return 0, false
	}
	return q, true
}

@(private)
lane_hundredths :: proc(n: u64, base_h: u128, upper_h: u128) -> (u128, bool) {
	lo := min(n, u64(200_000))
	hi := n - lo
	if base_h != 0 && u128(lo) > max(u128) / base_h {
		return 0, false
	}
	if upper_h != 0 && u128(hi) > max(u128) / upper_h {
		return 0, false
	}
	a: u128 = u128(lo) * base_h
	b: u128 = u128(hi) * upper_h
	s := a + b
	if s < a {
		return 0, false
	}
	return s, true
}

// Tiered lane cost in picodollars: min(n, threshold) * base +
// max(n - threshold, 0) * upper. Mirrors Verified.lean tierCost.
tier_cost_pico :: proc(n, threshold, base, upper: u64) -> (u128, bool) {
	lo := min(n, threshold)
	hi := n - lo
	if base != 0 && u128(lo) > max(u128) / u128(base) {
		return 0, false
	}
	if upper != 0 && u128(hi) > max(u128) / u128(upper) {
		return 0, false
	}
	a: u128 = u128(lo) * u128(base)
	b: u128 = u128(hi) * u128(upper)
	s := a + b
	if s < a {
		return 0, false
	}
	return s, true
}

@(private)
add_hundredths :: proc(acc: u128, v_new: u128) -> (u128, bool) {
	s := acc + v_new
	if s < acc {
		return 0, false
	}
	return s, true
}

// Price one event. model is the event's original model name.
// Builds sorted rate indices for this single call (used by tests/directed
// checks); the production finish path uses price_event_idx with indices
// built once per finish.
price_event :: proc(
	source: S.Source,
	model: string,
	unix_secs: i64,
	input_tokens, output_tokens, creation_tokens, read_tokens, five_tokens, oneh_tokens: u64,
	book: RateBook,
	scratch: mem.Allocator,
) -> (Priced, Error) {
	// Empty scratch means the context allocator, mirroring finish (B1).
	sc := scratch
	if sc.procedure == nil {
		sc = context.allocator
	}
	book_idx, berr := sorted_rate_indices(book.entries, sc)
	if berr != .None {
		return Priced{}, berr
	}
	defer if len(book_idx) > 0 {
		delete(book_idx, sc)
	}
	fb_idx: []int // nil: fallback table is pre-sorted
	return price_event_idx(
		source, model, unix_secs,
		input_tokens, output_tokens, creation_tokens, read_tokens, five_tokens, oneh_tokens,
		book, book_idx, fb_idx, sc)
}

@(private)
price_event_idx :: proc(
	source: S.Source,
	model: string,
	unix_secs: i64,
	input_tokens, output_tokens, creation_tokens, read_tokens, five_tokens, oneh_tokens: u64,
	book: RateBook,
	book_idx: []int,
	fb_idx: []int,
	scratch: mem.Allocator,
) -> (Priced, Error) {
	// Invalid creation split: retain counters, bill nothing.
	split: u128 = u128(five_tokens) + u128(oneh_tokens)
	if split > u128(creation_tokens) {
		return Priced{unpriced = true, invalid_split = true}, .None
	}
	lower, lok := lower_ascii(model, scratch)
	if !lok {
		return Priced{}, .AllocationFailure
	}
	defer if len(lower) > 0 && raw_data(lower) != raw_data(model) {
		delete(transmute([]u8)lower, scratch)
	}
	// H3: an all-zero billable-token event is exact $0 regardless of model
	// (including <synthetic>); non-zero <synthetic> stays unpriced below.
	if input_tokens == 0 && output_tokens == 0 && creation_tokens == 0 && read_tokens == 0 {
		zero, zok := pico_to_decimal(0)
		if !zok {
			return Priced{}, .CostOverflow
		}
		return Priced{cost = zero}, .None
	}
	if is_reserved_model(lower) || is_reserved_model(bare_name(lower)) {
		return Priced{unpriced = true}, .None
	}
	entry: RateEntry
	found := false
	estimated := false
	if source == .Antigravity {
		entry, found = agy_scheduled(lower, unix_secs)
	}
	if !found {
		entry, found = resolve_in_table(book.entries, book_idx, lower, 0)
	}
	if !found {
		entry, found = resolve_in_table(fallback_table(), fb_idx, lower, 0)
	}
	if !found {
		entry, found = family_fallback(lower)
		estimated = found
	}
	if !found {
		return Priced{unpriced = true}, .None
	}
	// Lane rates in hundredths of a picodollar per token.
	plain :: proc(pico: u64) -> u128 { return u128(pico) * 100 }
	hundredths: u128
	ok := true
	add_lane :: proc(acc: ^u128, n: u64, base_h: u128, upper_h: u128) -> bool {
		v, vok := lane_hundredths(n, base_h, upper_h)
		if !vok {
			return false
		}
		s, aok := add_hundredths(acc^, v)
		if !aok {
			return false
		}
		acc^ = s
		return true
	}
	in_up := plain(entry.input)
	if entry.has_upper_input {
		in_up = plain(entry.upper_input)
	}
	ok = ok && add_lane(&hundredths, input_tokens, plain(entry.input), in_up)
	out_up := plain(entry.output)
	if entry.has_upper_output {
		out_up = plain(entry.upper_output)
	}
	ok = ok && add_lane(&hundredths, output_tokens, plain(entry.output), out_up)
	read_base: u128 = entry.has_read ? plain(entry.read) : u128(entry.input) * 10
	read_up := read_base
	if entry.has_upper_read {
		read_up = plain(entry.upper_read)
	}
	ok = ok && add_lane(&hundredths, read_tokens, read_base, read_up)
	creation_up: u128
	has_creation_up := entry.has_upper_creation
	if has_creation_up {
		creation_up = plain(entry.upper_creation)
	}
	five_base: u128 = entry.has_5m ? plain(entry.five) : u128(entry.input) * 125
	five_lane_tokens := creation_tokens - oneh_tokens
	five_up := has_creation_up ? creation_up : five_base
	ok = ok && add_lane(&hundredths, five_lane_tokens, five_base, five_up)
	one_base: u128 = entry.has_1h ? plain(entry.oneh) : u128(entry.input) * 200
	one_up := has_creation_up ? creation_up : one_base
	ok = ok && add_lane(&hundredths, oneh_tokens, one_base, one_up)
	if !ok {
		return Priced{}, .CostOverflow
	}
	q, fits := round_half_even_100(hundredths)
	if !fits {
		return Priced{}, .CostOverflow
	}
	cost, derr_ok := pico_to_decimal(q)
	if !derr_ok {
		return Priced{}, .CostOverflow
	}
	return Priced{cost = cost, estimated = estimated}, .None
}

