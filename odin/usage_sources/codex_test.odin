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

@(test)
codex_quota_fields :: proc(t: ^testing.T) {
	keys: [2048]u8
	at := Instant{secs=100}
	good := decode_quota(`{"rate_limits":{"primary":{"window_minutes":10080,"used_percent":120,"resets_at":160},"secondary":{"window_minutes":300,"used_percent":0,"resets_in_seconds":5}}}`,at,keys[:],64)
	testing.expect(t,good.weekly.present && good.weekly.used == 100 && good.weekly.reset == 160)
	testing.expect(t,good.five_hour.present && good.five_hour.used == 0 && good.five_hour.reset == 105)
	for bad in ([6]string{
		`{"rate_limits":{"primary":{"window_minutes":300,"used_percent":-1}}}`,
		`{"rate_limits":{"primary":{"window_minutes":300,"used_percent":"47"}}}`,
		`{"rate_limits":{"primary":{"window_minutes":60,"used_percent":47}}}`,
		`{"rate_limits":{"primary":{"window_minutes":300,"used_percent":1e999}}}`,
		`{"rate_limits":{"primary":{"window_minutes":300,"used_percent":1,"used_percent":2}}}`,
		`{"rate_limits":{"primary":{"window_minutes":300,"used_percent":1},"secondary":{"window_minutes":300,"used_percent":2}}}`,
	}) {
		testing.expect(t,!quota_present(decode_quota(bad,at,keys[:],64)),bad)
	}
}
