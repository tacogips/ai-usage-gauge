#+test
package usage_sources

import "core:testing"

@(test)
claude_decoder_test :: proc(t: ^testing.T) {
 scratch: [4096]u8
 line := `{"type":"assistant","timestamp":"2024-01-01T09:00:00+09:00","sessionId":"s","requestId":"","cwd":" /work ","effort":false,"perTurnEffort":" HIGH ","message":{"role":"assistant","id":"id","model":"m","usage":{"input_tokens":4,"output_tokens":2,"cache_creation_input_tokens":5,"cache_read_input_tokens":1,"cache_creation":{"ephemeral_5m_input_tokens":2,"ephemeral_1h_input_tokens":3}}}}`
 row, result := decode_claude(line, scratch[:], 64)
 testing.expect(t, result == .Candidate)
 testing.expect(t, row.timestamp.secs == 1704067200 && row.session == "s" && row.request == "" && row.message == "id")
 testing.expect(t, row.has_directory && row.directory == " /work " && row.has_effort && row.effort == "high")
 testing.expect(t, row.input == 4 && row.output == 2 && row.cache_creation == 5 && row.cache_read == 1 && row.cache_5m == 2 && row.cache_1h == 3)
 fallback := `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","effort":"?","perTurnEffort":"high","cwd":"\u2003","message":{"role":"assistant","id":"id","model":"m","usage":{}}}`
 row, result = decode_claude(fallback, scratch[:], 64)
 testing.expect(t, result == .Candidate && row.request == "id" && !row.has_effort && !row.has_directory)
 bad := `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","message":{"role":"assistant","id":"id","model":"m","usage":{"input_tokens":18446744073709551615,"output_tokens":1}}}`
 _, result = decode_claude(bad, scratch[:], 64)
 testing.expect(t, result == .Malformed)
}
