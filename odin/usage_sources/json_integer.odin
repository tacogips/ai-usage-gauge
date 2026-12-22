package usage_sources

// Integer readers consume an entire JSON number lexeme. They never convert
// through floating point, so identifiers and counters retain full precision.
@(private)
json_unsigned_integer :: proc(s: string) -> (u64, bool) {
 if len(s) == 0 || (len(s) > 1 && s[0] == '0') { return 0, false }
 value: u64
 for i in 0..<len(s) {
  b := s[i]
  if b < '0' || b > '9' { return 0, false }
  digit := u64(b - '0')
  if value > (max(u64) - digit) / 10 { return 0, false }
  value = value * 10 + digit
 }
 return value, true
}

@(private)
json_signed_integer :: proc(s: string) -> (i64, bool) {
 if len(s) == 0 { return 0, false }
 negative := s[0] == '-'
 digits := s
 if negative { digits = s[1:] }
 magnitude, ok := json_unsigned_integer(digits)
 if !ok { return 0, false }
 limit := u64(max(i64))
 if negative {
  if magnitude > limit + 1 { return 0, false }
  if magnitude == limit + 1 { return min(i64), true }
  return -i64(magnitude), true
 }
 if magnitude > limit { return 0, false }
 return i64(magnitude), true
}
