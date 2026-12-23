#+test
package usage_sources

import "core:testing"

// A valid but unrelated discriminator must be classified before typed fields.
@(test)
claude_unrelated_role_precedes_timestamp_test :: proc(t: ^testing.T) {
 line := `{"type":"assistant","timestamp":"invalid","message":{"role":"user"}}`
 scratch: [1024]u8
 _, disposition := decode_claude(line, scratch[:], 64)
 testing.expect_value(t, disposition, RowDisposition.Unrelated)
}

// An unrelated Codex event subtype must not be rejected for token-only fields.
@(test)
codex_unrelated_subtype_precedes_timestamp_test :: proc(t: ^testing.T) {
 line := `{"type":"event_msg","timestamp":"invalid","payload":{"type":"user_message"}}`
 scratch: [1024]u8
 row := decode_codex(line, scratch[:], 64)
 testing.expect_value(t, row.kind, CodexRowKind.Unrelated)
}
