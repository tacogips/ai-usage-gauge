#+test
package usage_sources

import "core:testing"

@(test)
antigravity_decoder_test :: proc(t: ^testing.T) {
 scratch: [4096]u8
 line := `{"step_index":7,"source":"MODEL","created_at":"2024-01-01T09:00:00+09:00","model":"gemini-xhigh","input_tokens":4,"output_tokens":2,"cache_read_tokens":1,"cache_creation_tokens":3}`
 row, disposition := decode_antigravity(line, scratch[:], 64)
 testing.expect(t, disposition == .Candidate)
 testing.expect(t, row.step == 7 && row.model == "gemini" && row.effort == "xhigh")
 testing.expect(t, row.timestamp.secs == 1704067200 && row.input == 4 && row.output == 2 && row.cache_read == 1 && row.cache_creation == 3)
 invalid := [5]string{
  `{"step_index":1,"source":"MODEL","created_at":"2024-01-01T00:00:00Z","model":"-high","input_tokens":1}`,
  `{"step_index":1,"source":"MODEL","created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":-1}`,
  `{"step_index":1,"source":"MODEL","created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":2147483648}`,
  `{"step_index":1,"source":"MODEL","created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":1,"input_\u0074okens":2}`,
  `{"step_index":1,"source":"MODEL","created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":1}x`,
 }
 for item in invalid {
  _, result := decode_antigravity(item, scratch[:], 64)
  testing.expect(t, result == .Malformed)
 }
 _, result := decode_antigravity(`{"source":"OTHER"}`, scratch[:], 64)
 testing.expect(t, result == .Unrelated)
 _, result = decode_antigravity(`{"step_index":0,"source":"MODEL","created_at":"2024-01-01T00:00:00Z","model":"m"}`, scratch[:], 64)
 testing.expect(t, result == .Unrelated)
}
