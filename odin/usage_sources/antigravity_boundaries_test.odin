#+test
package usage_sources

import "core:testing"
import "core:fmt"

// These cases exercise the private production decoder, not an ingestion path.
@(test)
antigravity_decoder_boundaries :: proc(t: ^testing.T) {
 scratch: [2048]u8
 cases := [8]struct { line: string, want: RowDisposition }{
  {`{"source":"MODEL","step_index":-9223372036854775808,"created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":2147483647}`, .Candidate},
  {`{"source":"MODEL","step_index":9223372036854775808,"created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":1}`, .Malformed},
  {`{"source":"MODEL","step_index":1,"created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":null,"output_tokens":1}`, .Candidate},
  {`{"source":"MODEL","step_index":1,"created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":1.0}`, .Malformed},
  {`{"source":"MODEL","step_index":1,"created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":true}`, .Malformed},
  {`{"source":"MODEL","step_index":1,"created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":0}`, .Unrelated},
  {`{"source":"MODEL","step_index":1,"created_at":"2024-01-01T00:00:00Z","model":"m","output_tokens":1,"source":"MODEL"}`, .Malformed},
  {`{"source":"OTHER","broken":}`, .Malformed},
 }
 for c in cases {
  _, got := decode_antigravity(c.line, scratch[:], 64)
  testing.expectf(t, got == c.want, "line %s: got %v, want %v", c.line, got, c.want)
 }
 line := `{"source":"MODEL","step_index":1,"created_at":"2024-01-01T00:00:00Z","model":"m-high","input_tokens":1}`
 row, got := decode_antigravity(line, scratch[:2*len(line)], 64)
 testing.expect(t, got == .Candidate && row.model == "m" && row.effort == "high")
 _, got = decode_antigravity(line, scratch[:2*len(line)-1], 64)
 testing.expect(t, got == .Malformed)
}

// Only one exact, case-sensitive suffix is removed from a model name.
@(test)
antigravity_effort_suffixes :: proc(t: ^testing.T) {
 scratch: [2048]u8
 cases := [9]struct { model, expected, effort: string }{
  {"m-xhigh", "m", "xhigh"}, {"m-high", "m", "high"},
  {"m-medium", "m", "medium"}, {"m-low", "m", "low"},
  {"m-max", "m", "max"}, {"m-minimal", "m", "minimal"},
  {"m-HIGH", "m-HIGH", ""}, {"m-high-low", "m-high", "low"},
  {"m-high-extra", "m-high-extra", ""},
 }
 for c in cases {
  line := fmt.tprintf("%s%s%s", `{"source":"MODEL","step_index":1,"created_at":"2024-01-01T00:00:00Z","model":"`, c.model, `","input_tokens":1}`)
  row, got := decode_antigravity(line, scratch[:], 64)
  testing.expectf(t, got == .Candidate && row.model == c.expected && row.effort == c.effort,
   "line %s: got %v, %s, %s", line, got, row.model, row.effort)
 }
}
