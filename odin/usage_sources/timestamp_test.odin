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
