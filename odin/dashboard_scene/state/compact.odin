package dashboard_state

// Compact_Tokens represents an exact integer below 1000, or rounded tenths
// in the unit identified by suffix. u128 keeps max-u64 multiplication safe.
Compact_Tokens :: struct {
	whole: u64,
	fraction: u8,
	suffix: string,
}

compact_tokens :: proc(value: u64) -> Compact_Tokens {
	if value < 1000 {
		return {value, 0, ""}
	}
	unit: u64 = 1000
	suffix := "K"
	if value >= 1_000_000_000 {
		unit = 1_000_000_000
		suffix = "B"
	} else if value >= 1_000_000 {
		unit = 1_000_000
		suffix = "M"
	}
	tenths := (u128(value) * 10 + u128(unit) / 2) / u128(unit)
	if tenths >= 10000 && unit < 1_000_000_000 {
		unit *= 1000
		suffix = "M" if unit == 1_000_000 else "B"
		tenths = (u128(value) * 10 + u128(unit) / 2) / u128(unit)
	}
	return {u64(tenths / 10), u8(tenths % 10), suffix}
}
