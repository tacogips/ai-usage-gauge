#+test
package usage_sources

import "core:testing"

@(test)
claude_decoder_boundaries_test :: proc(t: ^testing.T) {
 scratch: [4096]u8
 valid := `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","sessionId":null,"requestId":null,"message":{"role":"assistant","id":"id","model":"m","usage":{"input_tokens":null,"cache_creation":{"ephemeral_5m_input_tokens":18446744073709551615}}}}`
 row, result := decode_claude(valid, scratch[:], 64)
 testing.expect(t, result == .Candidate && row.session == "" && row.request == "id")
 testing.expect(t, row.input == 0 && row.cache_creation == 0 && row.cache_5m == max(u64))
 _, result = decode_claude(valid, scratch[:2*len(valid)-1], 64)
 testing.expect(t, result == .Malformed)
 bad := [6]string{
  `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","message":{"role":"assistant","id":"id","model":"m","usage":{"input_tokens":-1}}}`,
  `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","message":{"role":"assistant","id":"id","model":"m","usage":{"output_tokens":1.0}}}`,
  `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","message":{"role":"assistant","id":"id","model":"m","usage":{"output_tokens":18446744073709551616}}}`,
  `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","message":{"role":"assistant","id":"id","model":"m","usage":{"input_tokens":1,"input_\u0074okens":2}}}`,
  `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","message":{"role":"assistant","id":"id","model":"m","usage":{}}} trailing`,
  `{"type":"assistant","timestamp":"2024-02-30T00:00:00Z","message":{"role":"assistant","id":"id","model":"m","usage":{}}}`,
 }
 for line in bad {
  _, disposition := decode_claude(line, scratch[:], 64)
  testing.expect(t, disposition == .Malformed)
 }
 unrelated := `{"type":"user","message":{}}`
 _, result = decode_claude(unrelated, scratch[:], 64)
 testing.expect(t, result == .Unrelated)
 row, result = decode_claude(valid, scratch[:], 64)
 testing.expect(t, result == .Candidate && row.request == "id")
}
