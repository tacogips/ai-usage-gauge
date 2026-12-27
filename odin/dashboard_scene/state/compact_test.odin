#+test
package dashboard_state

import "core:testing"

@(test)
test_compact_tokens_boundaries :: proc(t: ^testing.T) {
	cases := [?]struct { value, whole: u64, fraction: u8, suffix: string } {
		{0, 0, 0, ""}, {999, 999, 0, ""}, {1000, 1, 0, "K"},
		{1250, 1, 3, "K"}, {999950, 1, 0, "M"},
		{999950000, 1, 0, "B"},
		{18446744073709551615, 18446744073, 7, "B"},
	}
	for c in cases {
		got := compact_tokens(c.value)
		testing.expectf(t, got.whole == c.whole && got.fraction == c.fraction && got.suffix == c.suffix, "compact %v: got %v", c.value, got)
	}
}
