#+test
package usage_sources

import "core:testing"
import "core:fmt"

@(test)
test_timestamp_profile :: proc(t: ^testing.T) {
	good := []struct { text: string, expected: Instant }{
		{"1970-01-01T00:00:00Z", {0, 0}},
		{"1969-12-31t23:59:59.1z", {-1, 100_000_000}},
		{"1970-01-01T09:30:00+09:30", {0, 0}},
		{"1969-12-31T22:30:00-01:30", {0, 0}},
		{"2000-02-29T00:00:00.000000001Z", {951782400, 1}},
	}
	for test in good {
		value, ok := parse_timestamp(test.text)
		testing.expect(t, ok, test.text)
		testing.expect_value(t, value, test.expected)
	}
	bad := []string{
		"1900-02-29T00:00:00Z", "2024-04-31T00:00:00Z",
		"2024-01-01T00:00:60Z", "2024-01-01T00:00:00.Z",
		"2024-01-01T00:00:00.1234567890Z", "2024-01-01T00:00:00+24:00",
		"2024-01-01T00:00:00-00:60", "2024-01-01T00:00:00",
		"2024-01-01T00:00:00Zextra", "2024-01-01 00:00:00Z",
	}
	for text in bad {
		_, ok := parse_timestamp(text)
		testing.expect(t, !ok, text)
	}
}

// For a fixed local time, each legal numeric offset must shift the UTC
// instant by exactly the signed offset, including date-crossing offsets.
@(test)
test_timestamp_all_numeric_offsets :: proc(t: ^testing.T) {
	signs := []string{"+", "-"}
	for hour in 0..=23 {
		for minute in 0..=59 {
			for sign in signs {
				text := fmt.tprintf("1970-01-01T00:00:00.123456789%s%02d:%02d", sign, hour, minute)
				value, ok := parse_timestamp(text)
				expected := i64(hour*3600 + minute*60)
				if sign == "+" { expected = -expected }
				testing.expect(t, ok, text)
				testing.expect_value(t, value, Instant{expected, 123_456_789})
			}
		}
	}
}

@(test)
test_timestamp_and_integer_boundaries :: proc(t: ^testing.T) {
	v, ok := parse_timestamp("2024-02-29T23:59:59.999999999+23:59")
	testing.expect(t, ok && v.nanos == 999_999_999)
	_, ok = parse_timestamp("2023-02-29T00:00:00Z")
	testing.expect(t, !ok)
	_, ok = parse_timestamp("2024-01-01T23:59:60Z")
	testing.expect(t, !ok)
	// Extreme four-digit years stay inside i64 without wrapping.
	lo, lok := parse_timestamp("0000-01-01T00:00:00+23:59")
	hi, hok := parse_timestamp("9999-12-31T23:59:59-23:59")
	testing.expect(t, lok && hok && lo.secs < 0 && hi.secs > 253_402_300_799)
	u, uok := json_unsigned_integer("18446744073709551615")
	testing.expect(t, uok && u == max(u64))
	_, uok = json_unsigned_integer("18446744073709551616")
	testing.expect(t, !uok)
	for bad in ([]string{"1e3", "01", "-1", "1.0", "", "+1", "1 "}) {
		_, bok := json_unsigned_integer(bad)
		testing.expect(t, !bok, bad)
	}
	i, iok := json_signed_integer("-9223372036854775808")
	testing.expect(t, iok && i == min(i64))
	_, iok = json_signed_integer("-9223372036854775809")
	testing.expect(t, !iok)
	_, iok = json_signed_integer("9223372036854775808")
	testing.expect(t, !iok)
}
