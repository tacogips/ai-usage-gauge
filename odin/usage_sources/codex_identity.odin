package usage_sources

// The request identity is the five total counters in decimal order. The
// returned string borrows out; 104 bytes suffice for all five u64 values.
@(private)
codex_request_identity :: proc(total: [5]u64, out: []u8) -> (string, bool) {
	needed := 4
	for value in total {
		n := value
		needed += 1
		for n >= 10 { n /= 10; needed += 1 }
	}
	if len(out) < needed { return "", false }
	pos := 0
	for value, i in total {
		if i > 0 { out[pos] = ':'; pos += 1 }
		digits: [20]u8
		n := 0
		remaining := value
		for {
			digits[n] = u8(remaining % 10) + '0'
			n += 1
			remaining /= 10
			if remaining == 0 { break }
		}
		for n > 0 { n -= 1; out[pos] = digits[n]; pos += 1 }
	}
	return string(out[:pos]), true
}
