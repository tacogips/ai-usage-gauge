#+test
package usage_sources

import "core:testing"
import "core:fmt"

@(test)
test_codex_request_identity :: proc(t: ^testing.T) {
	buf: [104]u8
	identity, ok := codex_request_identity({10, 3, 2, 1, 12}, buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, identity, "10:3:2:1:12")
	identity, ok = codex_request_identity({0, 0, 0, 0, 0}, buf[:9])
	testing.expect(t, ok)
	testing.expect_value(t, identity, "0:0:0:0:0")
	_, ok = codex_request_identity({0, 0, 0, 0, 0}, buf[:8])
	testing.expect(t, !ok)
	identity, ok = codex_request_identity({max(u64), max(u64), max(u64), max(u64), max(u64)}, buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, identity, "18446744073709551615:18446744073709551615:18446744073709551615:18446744073709551615:18446744073709551615")
}

// Compare every decimal-width boundary to the standard formatter, and ensure
// rejected short buffers do not receive a partially formatted identity.
@(test)
test_codex_identity_decimal_boundaries :: proc(t: ^testing.T) {
	values := [?]u64{0, 1, 9, 10, 99, 100, 999, 1000, 999999999, 1000000000, max(u64)}
	for value in values {
		counters := [5]u64{value, 0, 10, max(u64), value}
		expected := fmt.tprintf("%d:%d:%d:%d:%d", counters[0], counters[1], counters[2], counters[3], counters[4])
		buffer: [104]u8
		for &byte in buffer { byte = 0xa5 }
		_, ok := codex_request_identity(counters, buffer[:len(expected)-1])
		testing.expect(t, !ok)
		for byte in buffer { testing.expect_value(t, byte, u8(0xa5)) }
		actual: string
		actual, ok = codex_request_identity(counters, buffer[:len(expected)])
		testing.expect(t, ok)
		testing.expect_value(t, actual, expected)
	}
}
