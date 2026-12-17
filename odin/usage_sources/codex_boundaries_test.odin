#+test
package usage_sources

import "core:testing"

@(test)
test_codex_decoder_failure_isolation :: proc(t: ^testing.T) {
 scratch: [4096]u8
 bad := [5]string{
  `{"timestamp":"2025-01-01T00:00:00Z","type":"session_meta","payload":{"id":12}}`,
  `{"timestamp":"2025-01-01T00:00:00Z","type":"turn_context","payload":{"model":false}}`,
  `{"timestamp":"2025-01-01T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":18446744073709551616},"total_token_usage":{}}}}`,
  `{"timestamp":"2025-01-01T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":-1},"total_token_usage":{}}}}`,
  `{"timestamp":"2025-01-01T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{},"total_token_usage":{"output_tokens":1,"output_tokens":2}}}}`,
 }
 for line in bad {
  testing.expect(t, decode_codex(line, scratch[:], 64).kind == .Malformed)
  valid := decode_codex(`{"timestamp":"2025-01-01T00:00:00Z","type":"turn_context","payload":{"model":"after"}}`, scratch[:], 64)
  testing.expect(t, valid.kind == .Turn && valid.model == "after")
 }
 line := `{"timestamp":"2025-01-01T00:00:00Z","type":"turn_context","payload":{"model":"m"}}`
 testing.expect(t, decode_codex(line, scratch[:2*len(line)-1], 64).kind == .Malformed)
 testing.expect(t, decode_codex(line, scratch[:2*len(line)], 64).kind == .Turn)
}
