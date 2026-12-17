#+test
package usage_sources

import "core:testing"

@(test)
test_codex_typed_rows :: proc(t: ^testing.T) {
 scratch: [4096]u8
 session := decode_codex(`{"timestamp":"2025-01-01T00:00:00Z","type":"session_meta","payload":{"id":"s","cwd":" /tmp "}}`, scratch[:], 64)
 testing.expect(t, session.kind == .Session && session.session == "s" && session.has_directory && session.directory == " /tmp ")
 turn := decode_codex(`{"timestamp":"2025-01-01T00:00:00Z","type":"turn_context","payload":{"model":"m","effort":" HIGH "}}`, scratch[:], 64)
 testing.expect(t, turn.kind == .Turn && turn.model == "m" && turn.has_effort && turn.effort == "high")
 blank := decode_codex(`{"timestamp":"2025-01-01T00:00:00Z","type":"turn_context","payload":{"model":null}}`, scratch[:], 64)
 testing.expect(t, blank.kind == .Unrelated)
 usage := decode_codex(`{"timestamp":"2025-01-01T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":5,"cached_input_tokens":7,"output_tokens":2},"total_token_usage":{"input_tokens":20,"reasoning_output_tokens":3,"total_tokens":23}}}}`, scratch[:], 64)
 testing.expect(t, usage.kind == .Usage && usage.last[0] == 5 && usage.last[1] == 7 && usage.total[3] == 3 && usage.total[4] == 23)
 missing := decode_codex(`{"timestamp":"2025-01-01T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{}}}}`, scratch[:], 64)
 testing.expect(t, missing.kind == .Unrelated)
 invalid := decode_codex(`{"timestamp":"2025-01-01T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":null},"total_token_usage":{}}}}`, scratch[:], 64)
 testing.expect(t, invalid.kind == .Malformed)
 duplicate := decode_codex(`{"timestamp":"2025-01-01T00:00:00Z","type":"turn_context","payload":{"model":"a","mo\u0064el":"b"}}`, scratch[:], 64)
 testing.expect(t, duplicate.kind == .Malformed)
}
