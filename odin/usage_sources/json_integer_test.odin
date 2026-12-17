#+test
package usage_sources

import "core:testing"

@(test)
test_json_integer_ranges :: proc(t: ^testing.T) {
 for s in ([]string{"", "00", "-1", "+1", "1.0", "1e2", "18446744073709551616"}) {
  _, ok := json_unsigned_integer(s)
  testing.expect(t, !ok, s)
 }
 for s in ([]string{"0", "1", "18446744073709551615"}) {
  _, ok := json_unsigned_integer(s)
  testing.expect(t, ok, s)
 }
 for s in ([]string{"", "-", "01", "-01", "+1", "1.0", "9223372036854775808", "-9223372036854775809"}) {
  _, ok := json_signed_integer(s)
  testing.expect(t, !ok, s)
 }
 low, low_ok := json_signed_integer("-9223372036854775808")
 high, high_ok := json_signed_integer("9223372036854775807")
 testing.expect(t, low_ok && low == min(i64))
 testing.expect(t, high_ok && high == max(i64))
}
