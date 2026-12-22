#+test
package usage_sources

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:sys/posix"
import "core:time"

@(private)
test_dir :: proc(t: ^testing.T, name: string) -> string {
	td, err := os.temp_dir(context.temp_allocator)
	testing.expect(t, err == nil)
	dir := fmt.tprintf("%s/gauge-usage-sources-%s", td, name)
	os.remove_all(dir)
	testing.expect(t, os.make_directory_all(dir) == nil)
	return dir
}

@(private)
write_test_file :: proc(t: ^testing.T, path, data: string, append_mode := false) {
	flags: os.File_Flags = {.Write, .Create}
	if append_mode { flags += {.Append} } else { flags += {.Trunc} }
	f, err := os.open(path, flags)
	testing.expect(t, err == nil && f != nil)
	_, werr := os.write(f, transmute([]u8)data)
	testing.expect(t, werr == nil)
	testing.expect(t, os.close(f) == nil)
}

@(private)
test_limits :: proc() -> Limits {
	l := default_limits()
	l.chunk_bytes = 7
	return l
}

@(private)
coverage_all :: proc() -> Coverage { return Coverage{zone_id = "UTC"} }

@(private)
always_stop :: proc(ctx: rawptr) -> bool { return true }

claude_row1 :: `{"type":"assistant","timestamp":"2024-01-01T00:00:00Z","sessionId":"cs","requestId":"r1","cwd":"/work","message":{"role":"assistant","id":"m1","model":"claude-x","usage":{"input_tokens":4,"output_tokens":2,"cache_creation_input_tokens":5,"cache_read_input_tokens":1,"cache_creation":{"ephemeral_5m_input_tokens":2,"ephemeral_1h_input_tokens":3}}}}` + "\n"

codex_rows :: `{"timestamp":"2024-01-01T00:00:00Z","type":"session_meta","payload":{"id":"s","cwd":"/work"}}
{"timestamp":"2024-01-01T00:00:00Z","type":"turn_context","payload":{"model":"m","effort":"high"}}
{"timestamp":"2024-01-01T00:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":10,"cached_input_tokens":3,"output_tokens":2,"reasoning_output_tokens":1},"total_token_usage":{"input_tokens":10,"cached_input_tokens":3,"output_tokens":2,"reasoning_output_tokens":1,"total_tokens":12}}}}
`

antigravity_row :: `{"step_index":7,"source":"MODEL","created_at":"2024-01-01T00:00:00Z","model":"gemini-xhigh","input_tokens":4}` + "\n"

@(test)
scanner_cold_mixed_and_reuse :: proc(t: ^testing.T) {
	dir := test_dir(t, "cold")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	ap := fmt.tprintf("%s/transcript.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	write_test_file(t, xp, codex_rows)
	write_test_file(t, ap, antigravity_row)

	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	_, verr := view(&s)
	testing.expect(t, verr == .NoSnapshot)

	locs := []Location{
		{path = cp, source = .Claude},
		{path = xp, source = .Codex},
		{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/ag", has_workspace = true},
	}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, verr2 := view(&s)
	testing.expect(t, verr2 == .None && v.generation == 1 && len(v.events) == 3)
	if len(v.events) == 3 {
		testing.expect(t, v.events[0].source == .Claude && v.events[0].input_tokens == 4 && v.events[0].cache_creation_5m_tokens == 2)
		testing.expect(t, v.events[1].source == .Codex && v.events[1].session_id == "s" && v.events[1].request_id == "10:3:2:1:12")
		testing.expect(t, v.events[1].input_tokens == 7 && v.events[1].cache_read_tokens == 3 && v.events[1].output_tokens == 2)
		testing.expect(t, v.events[1].has_directory && v.events[1].directory == "/work" && v.events[1].has_effort && v.events[1].effort == "high")
		testing.expect(t, v.events[2].source == .Antigravity && v.events[2].model == "gemini" && v.events[2].request_id == "7")
		testing.expect(t, v.events[2].has_effort && v.events[2].effort == "xhigh" && v.events[2].input_tokens == 4)
		total := v.events[0].input_tokens + v.events[0].output_tokens + v.events[0].cache_creation_tokens + v.events[0].cache_read_tokens +
			v.events[1].input_tokens + v.events[1].output_tokens + v.events[1].cache_read_tokens +
			v.events[2].input_tokens
		testing.expect(t, total == 28)
	}
	testing.expect(t, len(v.reports) == 3)

	// Unchanged poll: reuse, zero payload reads.
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, v2.generation == 2 && len(v2.events) == 3)
	for r in v2.reports { testing.expect(t, r.payload_bytes_read == 0 && r.boundary_bytes_read == 0) }

	// Empty selection clears.
	testing.expect(t, refresh(&s, {}, coverage_all(), {}) == .None)
	v3, _ := view(&s)
	testing.expect(t, len(v3.events) == 0 && len(v3.reports) == 0)
}

@(test)
scanner_split_append_and_cold_parity :: proc(t: ^testing.T) {
	dir := test_dir(t, "split")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1[:len(claude_row1)-3]) // no LF yet

	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 0 && len(v.reports) == 1 && v.reports[0].step == .Rescan && v.reports[0].tail_state == .Pending)

	write_test_file(t, cp, claude_row1[len(claude_row1)-3:], true)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.events[0].input_tokens == 4)

	// Cold scanner over same file must agree.
	s2: Scanner
	testing.expect(t, init(&s2, test_limits(), context.allocator) == .None)
	defer destroy(&s2)
	testing.expect(t, refresh(&s2, locs, coverage_all(), {}) == .None)
	vc, _ := view(&s2)
	testing.expect(t, len(vc.events) == 1 && vc.events[0] == v2.events[0])
}

@(test)
scanner_split_utf8_and_cold_parity :: proc(t: ^testing.T) {
	dir := test_dir(t, "utf8-split")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	row := strings_replace_all(claude_row1, "claude-x", "claude-é")
	pos := strings.index(row, "é")
	testing.expect(t, pos >= 0)
	if pos < 0 { return }
	write_test_file(t, cp, row[:pos+1])
	locs := []Location{{path = cp, source = .Claude}}
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 0 && v.reports[0].step == .Rescan && v.reports[0].tail_state == .Pending && v.reports[0].counts.malformed == 0)
	write_test_file(t, cp, row[pos+1:], true)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	cold: Scanner
	testing.expect(t, init(&cold, test_limits(), context.allocator) == .None)
	defer destroy(&cold)
	testing.expect(t, refresh(&cold, locs, coverage_all(), {}) == .None)
	vc, _ := view(&cold)
	testing.expect(t, len(v2.events) == 1 && len(vc.events) == 1)
	if len(v2.events) == 1 && len(vc.events) == 1 {
		testing.expect(t, v2.events[0].model == "claude-é" && v2.events[0] == vc.events[0])
	}
}

@(test)
scanner_truncate_epoch_and_malformed :: proc(t: ^testing.T) {
	dir := test_dir(t, "trunc")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, "not json\n"+claude_row1)

	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.reports[0].counts.malformed == 1 && v.reports[0].counts.candidate == 1)

	// Truncate to zero: shrink below observed rescans, stale key gone.
	write_test_file(t, cp, "")
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 0)

	// Same-size rewrite with bumped epoch rescans.
	write_test_file(t, cp, claude_row1)
	locs2 := []Location{{path = cp, source = .Claude, content_epoch = 1}}
	testing.expect(t, refresh(&s, locs2, coverage_all(), {}) == .None)
	v3, _ := view(&s)
	testing.expect(t, len(v3.events) == 1 && v3.events[0].model == "claude-x")
	replaced := strings_replace_all(claude_row1, "claude-x", "claude-y")
	write_test_file(t, cp, replaced)
	locs3 := []Location{{path = cp, source = .Claude, content_epoch = 2}}
	testing.expect(t, refresh(&s, locs3, coverage_all(), {}) == .None)
	v4, _ := view(&s)
	testing.expect(t, len(v4.events) == 1 && v4.events[0].model == "claude-y")
}

@(private)
strings_replace_all :: proc(s, old, new: string) -> string {
	// single occurrence helper for the test fixtures above
	out: [dynamic]u8
	out.allocator = context.temp_allocator
	i := 0
	for i < len(s) {
		if i + len(old) <= len(s) && s[i:i+len(old)] == old {
			append(&out, ..transmute([]u8)new)
			i += len(old)
		} else {
			append(&out, s[i]); i += 1
		}
	}
	return string(out[:])
}

@(test)
scanner_codex_corrections_and_session_reset :: proc(t: ^testing.T) {
	dir := test_dir(t, "codex")
	defer os.remove_all(dir)
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	write_test_file(t, xp, codex_rows)

	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = xp, source = .Codex}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.events[0].input_tokens == 7)

	// Repeat the same total vector with smaller last counts: replaces.
	repeat := `{"timestamp":"2024-01-01T00:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":6,"cached_input_tokens":2,"output_tokens":1,"reasoning_output_tokens":0},"total_token_usage":{"input_tokens":10,"cached_input_tokens":3,"output_tokens":2,"reasoning_output_tokens":1,"total_tokens":12}}}}` + "\n"
	write_test_file(t, xp, repeat, true)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.events[0].input_tokens == 4 && v2.events[0].cache_read_tokens == 2 && v2.events[0].output_tokens == 1)

	// New session id clears the turn: token before a new turn is missing_context.
	reset := `{"timestamp":"2024-01-01T00:02:00Z","type":"session_meta","payload":{"id":"s2"}}
{"timestamp":"2024-01-01T00:03:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1},"total_token_usage":{"input_tokens":1,"total_tokens":1}}}}
`
	write_test_file(t, xp, reset, true)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v3, _ := view(&s)
	testing.expect(t, len(v3.events) == 1)
	testing.expect(t, v3.reports[0].counts.missing_context == 1)

	// A fresh turn admits the same vector under the new session.
	turn := `{"timestamp":"2024-01-01T00:04:00Z","type":"turn_context","payload":{"model":"m2"}}
{"timestamp":"2024-01-01T00:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1},"total_token_usage":{"input_tokens":1,"total_tokens":1}}}}
`
	write_test_file(t, xp, turn, true)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v4, _ := view(&s)
	testing.expect(t, len(v4.events) == 2)
}

@(test)
scanner_rollback_coverage_and_oversized :: proc(t: ^testing.T) {
	dir := test_dir(t, "rollback")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)

	s: Scanner
	lim := test_limits(); lim.max_line_bytes = 4096
	testing.expect(t, init(&s, lim, context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1)

	// Cancelled refresh leaves the view untouched.
	testing.expect(t, refresh(&s, locs, coverage_all(), Stop{should_stop = always_stop}) == .Cancelled)
	v2, _ := view(&s)
	testing.expect(t, v2.generation == v.generation && len(v2.events) == 1)

	// Missing file also rolls back.
	bad := []Location{{path = fmt.tprintf("%s/missing.jsonl", dir), source = .Claude}}
	testing.expect(t, refresh(&s, bad, coverage_all(), {}) == .IO)
	v3, _ := view(&s)
	testing.expect(t, len(v3.events) == 1)

	// Coverage after the event excludes it but is a successful rescan.
	cov := Coverage{since = Instant{secs = 1704067201}, has_since = true, zone_id = "UTC"}
	testing.expect(t, refresh(&s, locs, cov, {}) == .None)
	v4, _ := view(&s)
	testing.expect(t, len(v4.events) == 0 && v4.reports[0].counts.before_since == 1)

	// Oversized line (limit 256) is discarded once; next valid row survives.
	os.remove_all(cp)
	big := [600]u8{}
	for i in 0..<len(big) { big[i] = 'x' }
	write_test_file(t, cp, fmt.tprintf("%s\n%s", string(big[:]), claude_row1))
	s2: Scanner
	lim2 := test_limits(); lim2.max_line_bytes = 512
	testing.expect(t, init(&s2, lim2, context.allocator) == .None)
	defer destroy(&s2)
	locs2 := []Location{{path = cp, source = .Claude, content_epoch = 9}}
	testing.expect(t, refresh(&s2, locs2, coverage_all(), {}) == .None)
	v5, _ := view(&s2)
	testing.expect(t, len(v5.events) == 1 && v5.reports[0].counts.oversized == 1)
	_ = mem.Allocator{}
}

@(test)
scanner_discard_across_polls :: proc(t: ^testing.T) {
	dir := test_dir(t, "discard")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	big := [600]u8{}
	for i in 0..<len(big) { big[i] = 'y' }
	write_test_file(t, cp, string(big[:])) // no LF: still discarding at poll end

	s: Scanner
	lim := test_limits(); lim.max_line_bytes = 512
	testing.expect(t, init(&s, lim, context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 0 && v.reports[0].step == .Rescan && v.reports[0].tail_state == .Discarding && v.reports[0].counts.oversized == 0)

	write_test_file(t, cp, "\n"+claude_row1, true)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.reports[0].counts.oversized == 1 && v2.reports[0].counts.candidate == 1)
}

@(test)
scanner_backdated_rules :: proc(t: ^testing.T) {
	dir := test_dir(t, "backdated")
	defer os.remove_all(dir)
	ap := fmt.tprintf("%s/transcript.jsonl", dir)
	write_test_file(t, ap,
		`{"step_index":3,"source":"MODEL","created_at":"2024-01-02T00:00:00Z","model":"m","input_tokens":9}`+"\n"+
		`{"step_index":3,"source":"MODEL","created_at":"2024-01-01T00:00:00Z","model":"m","input_tokens":5}`+"\n")
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	older := `{"type":"assistant","timestamp":"2023-01-01T00:00:00Z","sessionId":"cs","requestId":"r1","message":{"role":"assistant","id":"m1","model":"claude-x","usage":{"input_tokens":99}}}` + "\n"
	write_test_file(t, cp, fmt.tprintf("%s%s", claude_row1, older))

	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{
		{path = ap, source = .Antigravity, conversation = "conv1"},
		{path = cp, source = .Claude},
	}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 2)
	for e in v.events {
		if e.source == .Antigravity { testing.expect(t, e.input_tokens == 5) } // last wins, backdated
		if e.source == .Claude { testing.expect(t, e.input_tokens == 4) } // greatest timestamp wins
	}
}

@(private)
failing_alloc :: proc(allocator_data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	return nil, .Out_Of_Memory
}

@(test)
scanner_lifecycle_and_alloc_failure :: proc(t: ^testing.T) {
	s: Scanner
	_, verr := view(&s)
	testing.expect(t, verr == .InvalidState)
	testing.expect(t, refresh(&s, {}, coverage_all(), {}) == .InvalidState)
	destroy(&s) // safe on zero

	bad := mem.Allocator{procedure = failing_alloc}
	testing.expect(t, init(&s, default_limits(), bad) == .AllocationFailure)
	destroy(&s) // safe after failed init, leaves zero
	_, verr2 := view(&s)
	testing.expect(t, verr2 == .InvalidState)

	lim := default_limits(); lim.max_depth = 65
	testing.expect(t, init(&s, lim, context.allocator) == .InvalidLimits)
	lim2 := default_limits(); lim2.chunk_bytes = 0
	testing.expect(t, init(&s, lim2, context.allocator) == .InvalidLimits)
}

@(private)
Ordinal_Allocator :: struct {
	backing: mem.Allocator,
	calls: int,
	fail_at: int,
}

@(private)
ordinal_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	a := cast(^Ordinal_Allocator)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		a.calls += 1
		if a.calls == a.fail_at { return nil, .Out_Of_Memory }
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Every allocation made by an incremental refresh must either succeed or
// leave the previously published snapshot intact and permit a later retry.
@(test)
scanner_refresh_allocation_rollback :: proc(t: ^testing.T) {
	dir := test_dir(t, "allocation-rollback")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	locs := []Location{{path = cp, source = .Claude}}
	completed := false
	for ordinal in 1..=256 {
		a := Ordinal_Allocator{backing = context.allocator}
		s: Scanner
		testing.expect(t, init(&s, test_limits(), {procedure = ordinal_alloc, data = &a}) == .None)
		testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
		a.calls = 0
		a.fail_at = ordinal
		err := refresh(&s, locs, coverage_all(), {})
		a.fail_at = 0
		if err == .None {
			completed = true
			destroy(&s)
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
		v, ve := view(&s)
		testing.expect(t, ve == .None && v.generation == 1 && len(v.events) == 1)
		if len(v.events) == 1 { testing.expect(t, v.events[0].input_tokens == 4) }
		testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
		destroy(&s)
	}
	testing.expect(t, completed)
}

@(private)
events_equal :: proc(a, b: []Event) -> bool {
	if len(a) != len(b) { return false }
	for i in 0..<len(a) { if a[i] != b[i] { return false } }
	return true
}

@(private)
cat2 :: proc(a, b: string) -> string { return fmt.tprintf("%s%s", a, b) }

@(private)
cat3 :: proc(a, b, c: string) -> string { return fmt.tprintf("%s%s%s", a, b, c) }

@(private)
counting_stop :: proc(ctx: rawptr) -> bool {
	n := cast(^int)ctx
	n^ += 1
	return n^ > 3
}

@(test)
scanner_multifile_shadow_restore_and_order :: proc(t: ^testing.T) {
	dir := test_dir(t, "shadow")
	defer os.remove_all(dir)
	ap := fmt.tprintf("%s/a.jsonl", dir)
	bp := fmt.tprintf("%s/b.jsonl", dir)
	row_a := strings_replace_all(claude_row1, "claude-x", "claude-a")
	row_b := strings_replace_all(strings_replace_all(claude_row1, "claude-x", "claude-b"), "\"input_tokens\":4", "\"input_tokens\":9")
	write_test_file(t, ap, row_a)
	write_test_file(t, bp, row_b)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs_ab := []Location{{path = ap, source = .Claude}, {path = bp, source = .Claude}}
	locs_ba := []Location{{path = bp, source = .Claude}, {path = ap, source = .Claude}}
	testing.expect(t, refresh(&s, locs_ab, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.events[0].model == "claude-b" && v.events[0].input_tokens == 9)
	// Reversed caller order: same winner (canonical path order decides).
	testing.expect(t, refresh(&s, locs_ba, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.events[0].model == "claude-b")
	// Removing the winning file restores the shadowed event.
	testing.expect(t, refresh(&s, locs_ab[:1], coverage_all(), {}) == .None)
	v3, _ := view(&s)
	testing.expect(t, len(v3.events) == 1 && v3.events[0].model == "claude-a" && v3.events[0].input_tokens == 4)
	// Missing still-selected file fails and rolls back.
	testing.expect(t, refresh(&s, locs_ab, coverage_all(), {}) == .None)
	bad := []Location{{path = ap, source = .Claude}, {path = fmt.tprintf("%s/gone.jsonl", dir), source = .Claude}}
	testing.expect(t, refresh(&s, bad, coverage_all(), {}) == .IO)
	v4, _ := view(&s)
	testing.expect(t, len(v4.events) == 1 && v4.events[0].model == "claude-b")
}

@(private)
split_parity_loop :: proc(t: ^testing.T, dir, name, path: string, content: string, loc: Location, lim: Limits) {
	testing.expect(t, name != "")
	// Cold oracle over the complete content.
	write_test_file(t, path, content)
	oracle: Scanner
	testing.expect(t, init(&oracle, lim, context.allocator) == .None)
	defer destroy(&oracle)
	testing.expect(t, refresh(&oracle, []Location{loc}, coverage_all(), {}) == .None)
	ov, _ := view(&oracle)
	want_n := len(ov.events)
	testing.expect(t, want_n >= 1)
	// Snapshot oracle events by value (strings borrowed from oracle scanner,
	// which stays alive until this helper returns).
	s: Scanner
	testing.expect(t, init(&s, lim, context.allocator) == .None)
	defer destroy(&s)
	for cut in 0 ..= len(content) {
		epoch_loc := loc
		epoch_loc.content_epoch = u64(cut + 1)
		write_test_file(t, path, content[:cut])
		testing.expect(t, refresh(&s, []Location{epoch_loc}, coverage_all(), {}) == .None)
		pv, _ := view(&s)
		// Prefix parity: the incremental prefix view must exactly match a
		// cold scan of content[:cut] — events, tail state and counts.
		{
			prefix: Scanner
			testing.expect(t, init(&prefix, lim, context.allocator) == .None)
			testing.expect(t, refresh(&prefix, []Location{loc}, coverage_all(), {}) == .None)
			pov, _ := view(&prefix)
			testing.expect(t, events_equal(pv.events, pov.events))
			if len(pv.reports) == 1 && len(pov.reports) == 1 {
				testing.expect(t, pv.reports[0].tail_state == pov.reports[0].tail_state)
				testing.expect(t, pv.reports[0].counts == pov.reports[0].counts)
				testing.expect(t, pv.reports[0].observed_size == u64(cut))
				testing.expect(t, pv.reports[0].new_complete_offset == pov.reports[0].new_complete_offset)
			} else {
				testing.expect(t, len(pv.reports) == 1 && len(pov.reports) == 1)
			}
			destroy(&prefix)
		}
		write_test_file(t, path, content[cut:], true)
		testing.expect(t, refresh(&s, []Location{epoch_loc}, coverage_all(), {}) == .None)
		fv, _ := view(&s)
		testing.expect(t, events_equal(fv.events, ov.events))
		// Final counts/offsets must match the cold oracle exactly.
		if len(fv.reports) == 1 && len(ov.reports) == 1 {
			testing.expect(t, fv.reports[0].counts == ov.reports[0].counts)
			testing.expect(t, fv.reports[0].new_complete_offset == ov.reports[0].new_complete_offset &&
				fv.reports[0].observed_size == ov.reports[0].observed_size &&
				fv.reports[0].tail_state == ov.reports[0].tail_state)
		} else {
			testing.expect(t, len(fv.reports) == 1 && len(ov.reports) == 1)
		}
	}
	_ = dir
}

@(test)
scanner_per_byte_splits_all_sources :: proc(t: ^testing.T) {
	dir := test_dir(t, "perbyte")
	defer os.remove_all(dir)
	// Claude with CRLF line ending: every cut includes CR|LF split and the
	// final-LF-alone cut.
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	crlf := claude_row1[:len(claude_row1)-1] + "\r\n"
	split_parity_loop(t, dir, "claude", cp, crlf, Location{path = cp, source = .Claude}, test_limits())
	// Codex with chunk size 1.
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	lim1 := test_limits(); lim1.chunk_bytes = 1
	split_parity_loop(t, dir, "codex", xp, codex_rows, Location{path = xp, source = .Codex}, lim1)
	// Antigravity with chunk size 1.
	ap := fmt.tprintf("%s/transcript.jsonl", dir)
	split_parity_loop(t, dir, "antigravity", ap, antigravity_row, Location{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/ag", has_workspace = true}, lim1)
}

@(test)
scanner_pending_only_shrink_and_inode_rotation :: proc(t: ^testing.T) {
	dir := test_dir(t, "shrink")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1 + "abc")
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.reports[0].tail_state == .Pending && v.reports[0].new_complete_offset == u64(len(claude_row1)))
	// Pending-only shrink: size still >= complete, below observed.
	write_test_file(t, cp, claude_row1 + "a")
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.reports[0].step == .Rescan && v2.reports[0].new_complete_offset == u64(len(claude_row1)))
	// Inode rotation via rename replacement with different content.
	np := fmt.tprintf("%s/new.jsonl", dir)
	write_test_file(t, np, strings_replace_all(claude_row1, "claude-x", "claude-z"))
	testing.expect(t, os.rename(np, cp) == nil)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v3, _ := view(&s)
	testing.expect(t, len(v3.events) == 1 && v3.events[0].model == "claude-z" && v3.reports[0].step == .Rescan)
}

@(test)
scanner_equal_size_mtime_rewrite_and_boundary_mismatch :: proc(t: ^testing.T) {
	dir := test_dir(t, "rewrite")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	// Equal-size rewrite, mtime forced far away: stamps differ -> Rescan.
	write_test_file(t, cp, strings_replace_all(claude_row1, "\"input_tokens\":4", "\"input_tokens\":9"))
	testing.expect(t, os.change_times(cp, time.unix(1893456000, 0), time.unix(1893456000, 0)) == nil)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.events[0].input_tokens == 9 && v.reports[0].step == .Rescan)
	// Boundary mismatch on growth: complete row plus pending partial, then
	// the saved boundary bytes under the complete offset change.
	row2 := strings_replace_all(claude_row1, "\"requestId\":\"r1\"", "\"requestId\":\"r2\"")
	row2 = strings_replace_all(row2, "\"message\":{\"role\":\"assistant\",\"id\":\"m1\"", "\"message\":{\"role\":\"assistant\",\"id\":\"m2\"")
	base := strings_replace_all(claude_row1, "\"input_tokens\":4", "\"input_tokens\":7")
	write_test_file(t, cp, cat2(base, row2[:20]))
	write_test_file(t, cp, "", false)
	write_test_file(t, cp, cat2(strings_replace_all(claude_row1, "\"input_tokens\":4", "\"input_tokens\":7"), row2[:20]))
	s2: Scanner
	testing.expect(t, init(&s2, test_limits(), context.allocator) == .None)
	defer destroy(&s2)
	testing.expect(t, refresh(&s2, locs, coverage_all(), {}) == .None)
	// Rewrite boundary bytes (inside row 1) and complete row 2: growth
	// verification must reject the boundary and rescan.
	mutated := cat2(strings_replace_all(claude_row1, "\"input_tokens\":4", "\"input_tokens\":3"), row2)
	write_test_file(t, cp, mutated)
	testing.expect(t, refresh(&s2, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s2)
	testing.expect(t, v2.reports[0].step == .Rescan)
	found3, found2: bool
	for e in v2.events {
		if e.input_tokens == 3 { found3 = true }
		if e.request_id == "r2" { found2 = true }
	}
	testing.expect(t, found3 && found2)
}

@(test)
scanner_binding_changes_rescan :: proc(t: ^testing.T) {
	dir := test_dir(t, "binding")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	// zone_id change -> Rescan, then unchanged -> Reuse.
	testing.expect(t, refresh(&s, locs, Coverage{zone_id = "Europe/Paris"}, {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.reports[0].step == .Rescan)
	testing.expect(t, refresh(&s, locs, Coverage{zone_id = "Europe/Paris"}, {}) == .None)
	v, _ = view(&s)
	testing.expect(t, v.reports[0].step == .Reuse)
	// since narrowing then widening: both Rescan.
	narrow := Coverage{since = Instant{secs = 1704067201}, has_since = true, zone_id = "Europe/Paris"}
	testing.expect(t, refresh(&s, locs, narrow, {}) == .None)
	v, _ = view(&s)
	testing.expect(t, len(v.events) == 0 && v.reports[0].step == .Rescan && v.reports[0].counts.before_since == 1)
	testing.expect(t, refresh(&s, locs, Coverage{zone_id = "Europe/Paris"}, {}) == .None)
	v, _ = view(&s)
	testing.expect(t, len(v.events) == 1 && v.reports[0].step == .Rescan)
	// Source change on the same path -> Rescan.
	testing.expect(t, refresh(&s, []Location{{path = cp, source = .Codex}}, Coverage{zone_id = "Europe/Paris"}, {}) == .None)
	v, _ = view(&s)
	testing.expect(t, v.reports[0].step == .Rescan && v.reports[0].source == .Codex)
	// Antigravity workspace and conversation changes -> Rescan.
	ap := fmt.tprintf("%s/transcript.jsonl", dir)
	write_test_file(t, ap, antigravity_row)
	s3: Scanner
	testing.expect(t, init(&s3, test_limits(), context.allocator) == .None)
	defer destroy(&s3)
	ag1 := []Location{{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/one", has_workspace = true}}
	testing.expect(t, refresh(&s3, ag1, coverage_all(), {}) == .None)
	ag2 := []Location{{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/two", has_workspace = true}}
	testing.expect(t, refresh(&s3, ag2, coverage_all(), {}) == .None)
	v3, _ := view(&s3)
	testing.expect(t, len(v3.events) == 1 && v3.events[0].directory == "/work/two" && v3.reports[0].step == .Rescan)
	ag3 := []Location{{path = ap, source = .Antigravity, conversation = "conv2", workspace = "/work/two", has_workspace = true}}
	testing.expect(t, refresh(&s3, ag3, coverage_all(), {}) == .None)
	v3, _ = view(&s3)
	testing.expect(t, len(v3.events) == 1 && v3.events[0].session_id == "conv2" && v3.reports[0].step == .Rescan)
}

@(private)
codex_token_row :: proc(ts, last, total: string) -> string {
	return fmt.tprintf("%s%s%s%s%s%s%s", "{\"timestamp\":\"", ts, "\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{", last, "},\"total_token_usage\":{", total, "}}}}\n")
}

@(test)
scanner_codex_transitions_matrix :: proc(t: ^testing.T) {
	dir := test_dir(t, "codexmatrix")
	defer os.remove_all(dir)
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	pad: [12000]u8
	for i in 0..<len(pad) { pad[i] = 'x' }
	long_meta := cat3("{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"s1\",\"cwd\":\"/w\",\"pad\":\"", string(pad[:]), "\"}}\n")
	cb: strings.Builder
	strings.builder_init(&cb, context.temp_allocator)
	strings.write_string(&cb, long_meta)
	strings.write_string(&cb, "{\"timestamp\":\"2024-01-01T00:00:01Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"mA\",\"effort\":\"high\"}}\n")
	strings.write_string(&cb, codex_token_row("2023-06-01T00:00:00Z", "\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1", "\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1,\"total_tokens\":12"))
	strings.write_string(&cb, "{\"timestamp\":\"2024-01-01T00:00:02Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"mB\"}}\n")
	strings.write_string(&cb, codex_token_row("2024-01-01T00:00:03Z", "\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1", "\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1,\"total_tokens\":12"))
	strings.write_string(&cb, codex_token_row("2024-01-01T00:00:04Z", "\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":2", "\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":2,\"total_tokens\":13"))
	strings.write_string(&cb, codex_token_row("2024-01-01T00:00:05Z", "\"input_tokens\":1,\"cached_input_tokens\":0,\"output_tokens\":1,\"reasoning_output_tokens\":0", "\"input_tokens\":5,\"cached_input_tokens\":0,\"output_tokens\":1,\"reasoning_output_tokens\":0,\"total_tokens\":6"))
	strings.write_string(&cb, codex_token_row("2024-01-01T00:00:06Z", "\"input_tokens\":5,\"cached_input_tokens\":9,\"output_tokens\":1,\"reasoning_output_tokens\":0", "\"input_tokens\":5,\"cached_input_tokens\":9,\"output_tokens\":1,\"reasoning_output_tokens\":0,\"total_tokens\":15"))
	strings.write_string(&cb, "{\"timestamp\":\"2024-01-01T00:00:07Z\",\"type\":\"session_meta\",\"payload\":{\"id\":42}}\n")
	strings.write_string(&cb, "{\"timestamp\":\"2024-01-01T00:00:08Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"s1\",\"cwd\":\"/w2\"}}\n")
	strings.write_string(&cb, codex_token_row("2024-01-01T00:00:09Z", "\"input_tokens\":8,\"cached_input_tokens\":2,\"output_tokens\":1,\"reasoning_output_tokens\":0", "\"input_tokens\":20,\"cached_input_tokens\":2,\"output_tokens\":3,\"reasoning_output_tokens\":0,\"total_tokens\":25"))
	strings.write_string(&cb, codex_token_row("2024-01-01T00:00:10Z", "\"input_tokens\":1", "\"input_tokens\":1,\"total_tokens\":1"))
	strings.write_string(&cb, "{\"timestamp\":\"2024-01-01T00:00:11Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":null}}\n")
	content := strings.to_string(cb)
	write_test_file(t, xp, content)
	s: Scanner
	lim := test_limits(); lim.chunk_bytes = 4096; lim.max_line_bytes = 65536
	testing.expect(t, init(&s, lim, context.allocator) == .None)
	defer destroy(&s)
	cov := Coverage{since = Instant{secs = 1704067200}, has_since = true, zone_id = "UTC"}
	locs := []Location{{path = xp, source = .Codex}}
	testing.expect(t, refresh(&s, locs, cov, {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.reports) == 1)
	r := v.reports[0]
	testing.expect(t, r.counts.before_since == 1)
	testing.expect(t, r.counts.malformed >= 1)
	testing.expect(t, r.counts.candidate >= 5)
	testing.expect(t, r.counts.unrelated >= 1)
	// Resume path without a new turn reuses context across polls: append a
	// token on a later poll, still attributed to mB / s1.
	extra := codex_token_row("2024-01-01T00:00:12Z", "\"input_tokens\":30,\"cached_input_tokens\":5,\"output_tokens\":4,\"reasoning_output_tokens\":0", "\"input_tokens\":50,\"cached_input_tokens\":5,\"output_tokens\":7,\"reasoning_output_tokens\":0,\"total_tokens\":62")
	write_test_file(t, xp, extra, true)
	testing.expect(t, refresh(&s, locs, cov, {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, v2.reports[0].step == .Resume)
	found := false
	for e in v2.events {
		if e.request_id == "50:5:7:0:62" {
			found = true
			testing.expect(t, e.model == "mB" && e.session_id == "s1" && e.input_tokens == 25)
		}
		if e.request_id == "5:9:1:0:15" {
			testing.expect(t, e.input_tokens == 0 && e.cache_read_tokens == 9) // cached > input floors
		}
	}
	testing.expect(t, found)
	// Filename-stem fallback: no session_meta at all in a fresh file.
	sp := fmt.tprintf("%s/stemfile.jsonl", dir)
	write_test_file(t, sp, cat2("{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"mm\"}}\n",
		codex_token_row("2024-01-01T00:00:01Z", "\"input_tokens\":3,\"cached_input_tokens\":1,\"output_tokens\":1", "\"input_tokens\":3,\"cached_input_tokens\":1,\"output_tokens\":1,\"total_tokens\":5")))
	s2: Scanner
	testing.expect(t, init(&s2, lim, context.allocator) == .None)
	defer destroy(&s2)
	testing.expect(t, refresh(&s2, []Location{{path = sp, source = .Codex}}, coverage_all(), {}) == .None)
	v3, _ := view(&s2)
	testing.expect(t, len(v3.events) == 1 && v3.events[0].session_id == "stemfile")
}

@(test)
scanner_identity_ties_and_delimiters :: proc(t: ^testing.T) {
	dir := test_dir(t, "identity")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	offset_row := strings_replace_all(claude_row1, "2024-01-01T00:00:00Z", "2024-01-01T02:00:00+02:00")
	zulu_row := strings_replace_all(strings_replace_all(claude_row1, "\"input_tokens\":4", "\"input_tokens\":9"), "2024-01-01T00:00:00Z", "2024-01-01T00:00:00Z")
	delim1 := strings_replace_all(strings_replace_all(claude_row1, "\"sessionId\":\"cs\"", "\"sessionId\":\"a:b\""), "\"requestId\":\"r1\"", "\"requestId\":\"c\"")
	delim1 = strings_replace_all(strings_replace_all(delim1, "\"id\":\"m1\"", "\"id\":\"mm1\""), "2024-01-01T00:00:00Z", "2024-01-02T00:00:00Z")
	delim2 := strings_replace_all(strings_replace_all(claude_row1, "\"sessionId\":\"cs\"", "\"sessionId\":\"a\""), "\"requestId\":\"r1\"", "\"requestId\":\"b:c\"")
	delim2 = strings_replace_all(strings_replace_all(delim2, "\"id\":\"m1\"", "\"id\":\"mm2\""), "2024-01-01T00:00:00Z", "2024-01-02T00:00:00Z")
	write_test_file(t, cp, fmt.tprintf("%s%s%s%s", offset_row, zulu_row, delim1, delim2))
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .None)
	v, _ := view(&s)
	// Equal instants in different offsets: later traversal wins (input 9).
	// Delimiter-collision identities stay distinct. Total 3 events.
	testing.expect(t, len(v.events) == 3)
	seen9, seen_c, seen_bc: bool
	for e in v.events {
		if e.request_id == "r1" && e.input_tokens == 9 && e.timestamp.secs == 1704067200 { seen9 = true }
		if e.session_id == "a:b" && e.request_id == "c" { seen_c = true }
		if e.session_id == "a" && e.request_id == "b:c" { seen_bc = true }
	}
	testing.expect(t, seen9 && seen_c && seen_bc)
}

@(test)
scanner_disposition_matrix :: proc(t: ^testing.T) {
	dir := test_dir(t, "dispositions")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	big: [700]u8
	for i in 0..<len(big) { big[i] = 'x' }
	before_row := strings_replace_all(claude_row1, "2024-01-01T00:00:00Z", "2023-01-01T00:00:00Z")
	after_row := strings_replace_all(strings_replace_all(claude_row1, "\"requestId\":\"r1\"", "\"requestId\":\"r9\""), "2024-01-01T00:00:00Z", "2024-01-01T00:00:02Z")
	after_row = strings_replace_all(after_row, "\"id\":\"m1\"", "\"id\":\"m9\"")
	content := fmt.tprintf("%s%s%s%s%s%s%s", "\n \n", "{\"type\":\"user\",\"timestamp\":\"2024-01-01T00:00:00Z\"}\n", "not json\n", string(big[:]), "\n", before_row, after_row)
	write_test_file(t, cp, content)
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	write_test_file(t, xp,
		"{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"s\"}}\n" +
		"{\"timestamp\":\"2024-01-01T00:00:01Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":1},\"total_token_usage\":{\"input_tokens\":1,\"total_tokens\":1}}}}\n" +
		"{\"timestamp\":\"2024-01-01T00:00:02Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"m\"}}\n" +
		"{\"timestamp\":\"2023-01-01T00:00:03Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":1},\"total_token_usage\":{\"input_tokens\":1,\"total_tokens\":1}}}}\n")
	s: Scanner
	lim := test_limits(); lim.max_line_bytes = 512
	testing.expect(t, init(&s, lim, context.allocator) == .None)
	defer destroy(&s)
	cov := Coverage{since = Instant{secs = 1704067200}, has_since = true, zone_id = "UTC"}
	locs := []Location{{path = cp, source = .Claude}, {path = xp, source = .Codex}}
	testing.expect(t, refresh(&s, locs, cov, {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.reports) == 2)
	// Canonical order: claude.jsonl before sess.jsonl (same directory).
	cr, xr := v.reports[0], v.reports[1]
	testing.expect(t, cr.source == .Claude && cr.counts.blank == 2 && cr.counts.unrelated == 1 &&
		cr.counts.malformed == 1 && cr.counts.oversized == 1 && cr.counts.before_since == 1 && cr.counts.candidate == 1)
	testing.expect(t, xr.source == .Codex && xr.counts.context_rows == 2 && xr.counts.missing_context == 1 &&
		xr.counts.before_since == 1 && xr.counts.candidate == 0)
}

@(test)
scanner_bounds_exact :: proc(t: ^testing.T) {
	dir := test_dir(t, "bounds")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	row_len := len(claude_row1) - 1 // bytes before LF
	// Exact line cap accepts; cap-1 oversizes the row.
	{
		s: Scanner
		lim := test_limits(); lim.max_line_bytes = u64(row_len)
		testing.expect(t, init(&s, lim, context.allocator) == .None)
		defer destroy(&s)
		testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .None)
		v, _ := view(&s)
		testing.expect(t, len(v.events) == 1)
	}
	{
		s: Scanner
		lim := test_limits(); lim.max_line_bytes = u64(row_len - 1)
		testing.expect(t, init(&s, lim, context.allocator) == .None)
		defer destroy(&s)
		testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .None)
		v, _ := view(&s)
		testing.expect(t, len(v.events) == 0 && v.reports[0].counts.oversized == 1)
	}
	// max_files exact and exceed-by-one.
	ap := fmt.tprintf("%s/transcript.jsonl", dir)
	write_test_file(t, ap, antigravity_row)
	{
		s: Scanner
		lim := test_limits(); lim.max_files = 2
		testing.expect(t, init(&s, lim, context.allocator) == .None)
		defer destroy(&s)
		two := []Location{{path = cp, source = .Claude}, {path = ap, source = .Antigravity, conversation = "c"}}
		testing.expect(t, refresh(&s, two, coverage_all(), {}) == .None)
		three := []Location{{path = cp, source = .Claude}, {path = ap, source = .Antigravity, conversation = "c"}, {path = cp, source = .Claude}}
		testing.expect(t, refresh(&s, three, coverage_all(), {}) == .LimitExceeded)
		v, _ := view(&s)
		testing.expect(t, len(v.events) == 2)
	}
	// max_local_entries exact and exceed.
	{
		s: Scanner
		lim := test_limits(); lim.max_local_entries = 1
		testing.expect(t, init(&s, lim, context.allocator) == .None)
		testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .None)
		write_test_file(t, cp, cat2(claude_row1, strings_replace_all(strings_replace_all(claude_row1, "\"requestId\":\"r1\"", "\"requestId\":\"r2\""), "\"id\":\"m1\"", "\"id\":\"m2\"")), true)
		testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .LimitExceeded)
		v, _ := view(&s)
		testing.expect(t, len(v.events) == 1)
		destroy(&s)
		write_test_file(t, cp, claude_row1)
	}
	// max_total_bytes: init charges scratch before allocating.
	{
		s: Scanner
		lim := test_limits(); lim.chunk_bytes = 16; lim.max_line_bytes = 16; lim.max_total_bytes = 63
		testing.expect(t, init(&s, lim, context.allocator) == .LimitExceeded)
		lim.max_total_bytes = 64
		testing.expect(t, init(&s, lim, context.allocator) == .None)
		destroy(&s)
	}
	// max_bank_variable_bytes: exact fit, exceed-by-one, and same-key
	// replacement at exact capacity reclaims instead of failing.
	{
		s0: Scanner
		testing.expect(t, init(&s0, test_limits(), context.allocator) == .None)
		testing.expect(t, refresh(&s0, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .None)
		var_bytes := s0.current.variable
		destroy(&s0)
		{
			s: Scanner
			lim := test_limits(); lim.max_bank_variable_bytes = var_bytes - 1
			testing.expect(t, init(&s, lim, context.allocator) == .None)
			defer destroy(&s)
			testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .LimitExceeded)
			_, verr := view(&s)
			testing.expect(t, verr == .NoSnapshot)
		}
		{
			s: Scanner
			lim := test_limits(); lim.max_bank_variable_bytes = var_bytes
			testing.expect(t, init(&s, lim, context.allocator) == .None)
			defer destroy(&s)
			testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .None)
			// Same-length correction at exact capacity: reclaim succeeds.
			corr := strings_replace_all(strings_replace_all(claude_row1, "\"input_tokens\":4", "\"input_tokens\":9"), "2024-01-01T00:00:00Z", "2024-01-01T00:00:01Z")
			write_test_file(t, cp, corr, true)
			testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, coverage_all(), {}) == .None)
			v, _ := view(&s)
			testing.expect(t, len(v.events) == 1 && v.events[0].input_tokens == 9)
			write_test_file(t, cp, claude_row1)
		}
	}
}

@(test)
scanner_constant_memory_corrections :: proc(t: ^testing.T) {
	dir := test_dir(t, "streaming")
	defer os.remove_all(dir)
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	token := "{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1},\"total_token_usage\":{\"input_tokens\":10,\"cached_input_tokens\":3,\"output_tokens\":2,\"reasoning_output_tokens\":1,\"total_tokens\":12}}}}\n"
	repeats := 20000
	cb: strings.Builder
	strings.builder_init(&cb, context.temp_allocator)
	strings.write_string(&cb, "{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"s\"}}\n{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"m\"}}\n")
	for _ in 0..<repeats { strings.write_string(&cb, token) }
	content := strings.to_string(cb)
	testing.expect(t, u64(len(content)) > 100 * 4096) // far beyond the variable budget below
	write_test_file(t, xp, content)
	s: Scanner
	lim := test_limits(); lim.chunk_bytes = 4096
	// Retained variable budget (4 KiB) and live-key budget (1) are both far
	// below the ~4 MiB streamed input: success proves streaming with
	// constant live keys, not retention of every row's strings.
	lim.max_bank_variable_bytes = 4096
	lim.max_local_entries = 1
	testing.expect(t, init(&s, lim, context.allocator) == .None)
	defer destroy(&s)
	testing.expect(t, refresh(&s, []Location{{path = xp, source = .Codex}}, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.reports[0].local_unique == 1 && v.reports[0].counts.candidate == u64(repeats))
	testing.expect(t, s.current.variable <= lim.max_bank_variable_bytes)
}

@(test)
scanner_caller_poisoning_and_location_validation :: proc(t: ^testing.T) {
	dir := test_dir(t, "poison")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	// Mutable caller buffers poisoned after a successful refresh must not
	// affect the published view (inputs are deep-copied).
	path_buf := make([]u8, len(cp))
	copy(path_buf, transmute([]u8)cp)
	defer delete(path_buf)
	zone_buf := make([]u8, 3)
	copy(zone_buf, []u8{'U', 'T', 'C'})
	defer delete(zone_buf)
	locs := []Location{{path = string(path_buf), source = .Claude}}
	cov := Coverage{zone_id = string(zone_buf)}
	testing.expect(t, refresh(&s, locs, cov, {}) == .None)
	for i in 0..<len(path_buf) { path_buf[i] = 'x' }
	for i in 0..<len(zone_buf) { zone_buf[i] = 'y' }
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.events[0].model == "claude-x" && v.events[0].input_tokens == 4)
	// Retained report path is a deep copy of the canonical path, immune to
	// the caller-buffer poisoning above.
	{
		info, serr := os.stat(cp, context.temp_allocator)
		testing.expect(t, serr == nil)
		testing.expect(t, len(v.reports) == 1 && v.reports[0].path == info.fullpath)
		testing.expect(t, len(v.reports) == 1 && v.reports[0].path != string(path_buf))
	}
	// Retained zone_id is likewise a copy: refreshing with a fresh "UTC"
	// must reuse the checkpoint, not rescan against poisoned bytes.
	testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}}, Coverage{zone_id = "UTC"}, {}) == .None)
	{
		zv, _ := view(&s)
		testing.expect(t, len(zv.reports) == 1 && zv.reports[0].step == .Reuse)
	}
	// Location validation negatives (each must be InvalidInput, view intact).
	ap := fmt.tprintf("%s/transcript.jsonl", dir)
	write_test_file(t, ap, antigravity_row)
	bad_src := Location{path = cp, source = .Claude}
	(cast(^int)&bad_src.source)^ = 99
	nul_bytes := []u8{'/', 'a', 0, 'b'}
	nul_path_str := string(nul_bytes)
	bad_bytes := []u8{0xff, 0xfe}
	bad_utf8_str := string(bad_bytes)
	bads := []Location{
		{path = "relative.jsonl", source = .Claude},
		{path = nul_path_str, source = .Claude},
		{path = ap, source = .Antigravity},
		{path = ap, source = .Antigravity, conversation = bad_utf8_str},
		{path = ap, source = .Antigravity, conversation = "c", workspace = "relative/ws", has_workspace = true},
		{path = cp, source = .Claude, conversation = "x"},
		{path = cp, source = .Claude, workspace = "/stray"},
		{path = dir, source = .Claude},
		bad_src,
	}
	for bad in bads {
		testing.expect(t, refresh(&s, []Location{bad}, coverage_all(), {}) == .InvalidInput)
	}
	dup := []Location{{path = cp, source = .Claude}, {path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, dup, coverage_all(), {}) == .InvalidInput)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.events[0].input_tokens == 4)
}

@(test)
scanner_antigravity_poisoning :: proc(t: ^testing.T) {
	dir := test_dir(t, "ag-poison")
	defer os.remove_all(dir)
	ap := fmt.tprintf("%s/transcript.jsonl", dir)
	write_test_file(t, ap, antigravity_row)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	conv_buf := make([]u8, len("conv1"))
	copy(conv_buf, transmute([]u8)string("conv1"))
	defer delete(conv_buf)
	ws_buf := make([]u8, len("/work/ag"))
	copy(ws_buf, transmute([]u8)string("/work/ag"))
	defer delete(ws_buf)
	locs := []Location{{path = ap, source = .Antigravity, conversation = string(conv_buf), workspace = string(ws_buf), has_workspace = true}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	for i in 0..<len(conv_buf) { conv_buf[i] = 'x' }
	for i in 0..<len(ws_buf) { ws_buf[i] = 'y' }
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.events[0].session_id == "conv1" &&
		v.events[0].has_directory && v.events[0].directory == "/work/ag")
	// Fresh identical strings must hit the retained binding (Reuse).
	fresh := []Location{{path = ap, source = .Antigravity, conversation = "conv1", workspace = "/work/ag", has_workspace = true}}
	testing.expect(t, refresh(&s, fresh, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.reports) == 1 && v2.reports[0].step == .Reuse &&
		len(v2.events) == 1 && v2.events[0].session_id == "conv1" && v2.events[0].directory == "/work/ag")
}

@(test)
scanner_midfile_cancellation :: proc(t: ^testing.T) {
	dir := test_dir(t, "cancel")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	// Append a second row; a stopper firing after a few checks cancels
	// mid-file and leaves the prior view intact.
	write_test_file(t, cp, strings_replace_all(strings_replace_all(claude_row1, "\"requestId\":\"r1\"", "\"requestId\":\"r2\""), "\"id\":\"m1\"", "\"id\":\"m2\""), true)
	n := 0
	testing.expect(t, refresh(&s, locs, coverage_all(), Stop{should_stop = counting_stop, ctx = &n}) == .Cancelled)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.events[0].request_id == "r1")
	// Retry without cancellation succeeds.
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 2)
}

@(test)
scanner_alloc_rollback_cold :: proc(t: ^testing.T) {
	dir := test_dir(t, "alloc-cold")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	locs := []Location{{path = cp, source = .Claude}}
	completed := false
	for ordinal in 1..=400 {
		a := Ordinal_Allocator{backing = context.allocator}
		s: Scanner
		testing.expect(t, init(&s, test_limits(), {procedure = ordinal_alloc, data = &a}) == .None)
		a.calls = 0
		a.fail_at = ordinal
		err := refresh(&s, locs, coverage_all(), {})
		a.fail_at = 0
		if err == .None {
			v, _ := view(&s)
			testing.expect(t, len(v.events) == 1)
			completed = true
			destroy(&s)
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
		_, ve := view(&s)
		testing.expect(t, ve == .NoSnapshot)
		testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
		destroy(&s)
	}
	testing.expect(t, completed)
}

@(test)
scanner_alloc_rollback_resume_and_merge :: proc(t: ^testing.T) {
	dir := test_dir(t, "alloc-resume")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	bp := fmt.tprintf("%s/b.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	write_test_file(t, bp, strings_replace_all(claude_row1, "claude-x", "claude-b"))
	locs := []Location{{path = cp, source = .Claude}, {path = bp, source = .Claude}}
	corr := strings_replace_all(strings_replace_all(claude_row1, "\"requestId\":\"r1\"", "\"requestId\":\"r9\""), "\"id\":\"m1\"", "\"id\":\"m9\"")
	// Resume path: baseline in cp only, then append correction row.
	completed := false
	for ordinal in 1..=400 {
		a := Ordinal_Allocator{backing = context.allocator}
		s: Scanner
		testing.expect(t, init(&s, test_limits(), {procedure = ordinal_alloc, data = &a}) == .None)
		testing.expect(t, refresh(&s, locs[:1], coverage_all(), {}) == .None)
		write_test_file(t, cp, corr, true)
		a.calls = 0
		a.fail_at = ordinal
		err := refresh(&s, locs[:1], coverage_all(), {})
		a.fail_at = 0
		write_test_file(t, cp, claude_row1)
		if err == .None {
			completed = true
			destroy(&s)
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
		v, ve := view(&s)
		testing.expect(t, ve == .None && v.generation == 1 && len(v.events) == 1 && v.events[0].request_id == "r1")
		destroy(&s)
	}
	testing.expect(t, completed)
	// Merge path: two files, winner in b; fail allocations during merge by
	// appending a winning correction to b (canonical-later file).
	completed = false
	for ordinal in 1..=400 {
		a := Ordinal_Allocator{backing = context.allocator}
		s: Scanner
		testing.expect(t, init(&s, test_limits(), {procedure = ordinal_alloc, data = &a}) == .None)
		testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
		write_test_file(t, bp, strings_replace_all(strings_replace_all(claude_row1, "\"input_tokens\":4", "\"input_tokens\":8"), "2024-01-01T00:00:00Z", "2024-01-01T00:00:01Z"), true)
		a.calls = 0
		a.fail_at = ordinal
		err := refresh(&s, locs, coverage_all(), {})
		a.fail_at = 0
		write_test_file(t, bp, strings_replace_all(claude_row1, "claude-x", "claude-b"))
		if err == .None {
			completed = true
			destroy(&s)
			break
		}
		testing.expect_value(t, err, Error.AllocationFailure)
		v, ve := view(&s)
		testing.expect(t, ve == .None && v.generation == 1 && len(v.events) == 1)
		destroy(&s)
	}
	testing.expect(t, completed)
}

@(test)
scanner_blank_cwd_absent :: proc(t: ^testing.T) {
	dir := test_dir(t, "blankcwd")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, strings_replace_all(claude_row1, "\"cwd\":\"/work\"", "\"cwd\":\"   \""))
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	write_test_file(t, xp,
		"{\"timestamp\":\"2024-01-01T00:00:00Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"s\",\"cwd\":\"\\u2003\"}}\n" +
		"{\"timestamp\":\"2024-01-01T00:00:01Z\",\"type\":\"turn_context\",\"payload\":{\"model\":\"m\"}}\n" +
		"{\"timestamp\":\"2024-01-01T00:00:02Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":2},\"total_token_usage\":{\"input_tokens\":2,\"total_tokens\":2}}}}\n")
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	testing.expect(t, refresh(&s, []Location{{path = cp, source = .Claude}, {path = xp, source = .Codex}}, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 2)
	for e in v.events {
		testing.expect(t, !e.has_directory && e.directory == "")
	}
}

@(test)
scanner_nonregular_and_symlink_inputs :: proc(t: ^testing.T) {
	dir := test_dir(t, "nonregular")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	// A directory as an explicit input is InvalidInput, never IO.
	testing.expect(t, refresh(&s, []Location{{path = dir, source = .Claude}}, coverage_all(), {}) == .InvalidInput)
	// A symlink to a regular file resolves once to its canonical target.
	linkp := fmt.tprintf("%s/link.jsonl", dir)
	testing.expect(t, os.symlink(cp, linkp) == nil)
	testing.expect(t, refresh(&s, []Location{{path = linkp, source = .Claude}}, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && len(v.reports) == 1)
	// Target and symlink together are duplicate canonical paths.
	dup := []Location{{path = cp, source = .Claude}, {path = linkp, source = .Claude}}
	testing.expect(t, refresh(&s, dup, coverage_all(), {}) == .InvalidInput)
	v2, ve := view(&s)
	testing.expect(t, ve == .None && v2.generation == v.generation)
}

// ---- H4: post-read recheck, opt-in append-only growth, private retry cache ----

@(private)
Mutator :: struct {
	scanner: ^Scanner,
	// Called once per mutation opportunity while the second file is open.
	mutate:  proc(m: ^Mutator),
	path_a:  string,
	path_b:  string,
	times:   int,
	max_times: int,
	count:   int,
	armed:   bool,
	t:       ^testing.T,
	path_c:  string,
	staged_at: int, // staged files when firing (0 means 1)
	min_locals: int, // fire only once the file under construction holds this many rows
}

@(private)
mutating_stop :: proc(ctx: rawptr) -> bool {
	m := cast(^Mutator)ctx
	m.count += 1
	// Mid-way through the second file: one file staged, one under construction.
	// Arm at the start of every attempt so each attempt mutates at most once.
	if len(m.scanner.staging.files) == 0 && m.scanner.active == nil { m.armed = true }
	if m.armed && m.times < m.max_times && len(m.scanner.staging.files) == (m.staged_at if m.staged_at > 0 else 1) && m.scanner.active != nil &&
	   len(m.scanner.active.locals) >= m.min_locals {
		m.armed = false
		m.times += 1
		m.mutate(m)
	}
	return false
}

@(private)
append_row_to_b :: proc(m: ^Mutator) {
	f, err := os.open(m.path_b, {.Write, .Append})
	if err != nil || f == nil { return }
	extra := strings.concatenate({claude_row1_variant("mx", m.times)}, context.temp_allocator)
	os.write(f, transmute([]u8)extra)
	os.close(f)
}

@(private)
claude_row1_variant :: proc(id: string, n: int) -> string {
	return fmt.tprintf(`{{"type":"assistant","timestamp":"2024-01-0%dT00:00:00Z","sessionId":"cs","requestId":"%s%d","cwd":"/work","message":{{"role":"assistant","id":"%s%d","model":"claude-x","usage":{{"input_tokens":1,"output_tokens":1}}}}}}`+"\n", 1 + n % 8, id, n, id, n)
}

@(private)
h4_setup :: proc(t: ^testing.T, name: string, eligible: bool) -> (dir, pa, pb: string, locs: [2]Location) {
	dir = test_dir(t, name)
	pa = fmt.tprintf("%s/a.jsonl", dir)
	pb = fmt.tprintf("%s/b.jsonl", dir)
	write_test_file(t, pa, claude_row1)
	write_test_file(t, pb, claude_row1_variant("b", 0))
	locs = [2]Location{
		{path = pa, source = .Claude},
		{path = pb, source = .Claude, append_only_eligible = eligible},
	}
	return
}

@(test)
scanner_h4_unqualified_growth_rejected_then_retry_reuses_cache :: proc(t: ^testing.T) {
	dir, pa, pb, locs := h4_setup(t, "h4-retry", false)
	defer os.remove_all(dir)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)

	// No retries: growth of an unqualified file mid-scan is .Changed and
	// nothing is published.
	m := Mutator{scanner = &s, mutate = append_row_to_b, path_a = pa, path_b = pb, max_times = 1}
	stop := Stop{should_stop = mutating_stop, ctx = &m}
	testing.expect(t, refresh(&s, locs[:], coverage_all(), stop, 0) == .Changed)
	_, verr := view(&s)
	testing.expect(t, verr == .NoSnapshot)
	testing.expect(t, len(s.retry.files) == 0 && len(s.staging.files) == 0)

	// Fresh scanner state for the retry run: b grew by one row already (the
	// failed run appended), so re-arm with another growth mid-scan.
	m2 := Mutator{scanner = &s, mutate = append_row_to_b, path_a = pa, path_b = pb, max_times = 1}
	stop2 := Stop{should_stop = mutating_stop, ctx = &m2}
	testing.expect(t, refresh(&s, locs[:], coverage_all(), stop2, 2) == .None)
	v, ve := view(&s)
	testing.expect(t, ve == .None && v.generation == 1)
	testing.expect(t, len(v.reports) == 2)
	if len(v.reports) == 2 {
		// a was completed in the failed attempt and revalidated from the
		// private cache; b was rescanned from disk.
		testing.expect(t, v.reports[0].step == .Reuse)
		testing.expect(t, v.reports[1].step == .Rescan)
	}
	testing.expect(t, len(s.retry.files) == 0)
	// Cold parity with an independent scanner.
	c: Scanner
	testing.expect(t, init(&c, test_limits(), context.allocator) == .None)
	defer destroy(&c)
	testing.expect(t, refresh(&c, locs[:], coverage_all(), {}) == .None)
	cv, _ := view(&c)
	testing.expect(t, events_equal(v.events, cv.events))
}

@(private)
rewrite_a_and_append_b :: proc(m: ^Mutator) {
	write_test_file(m.t, m.path_a, claude_row1_variant("a2", 3))
	append_row_to_b(m)
}

@(test)
scanner_h4_cache_entry_rescanned_when_file_changed_before_retry :: proc(t: ^testing.T) {
	dir, pa, pb, locs := h4_setup(t, "h4-stale-cache", false)
	defer os.remove_all(dir)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	m := Mutator{t = t, scanner = &s, mutate = rewrite_a_and_append_b, path_a = pa, path_b = pb, max_times = 1}
	stop := Stop{should_stop = mutating_stop, ctx = &m}
	testing.expect(t, refresh(&s, locs[:], coverage_all(), stop, 2) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.reports) == 2)
	if len(v.reports) == 2 {
		// a changed after being cached: the stale entry is discarded.
		testing.expect(t, v.reports[0].step == .Rescan)
	}
	testing.expect(t, len(v.events) == 3)
	testing.expect(t, len(s.retry.files) == 0)
}

@(test)
scanner_h4_retry_exhaustion_keeps_published_snapshot :: proc(t: ^testing.T) {
	dir, pa, pb, locs := h4_setup(t, "h4-exhaust", false)
	defer os.remove_all(dir)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	testing.expect(t, refresh(&s, locs[:], coverage_all(), {}) == .None)
	before, _ := view(&s)
	before_events := make([]Event, len(before.events))
	defer delete(before_events)
	copy(before_events, before.events)
	gen := before.generation
	// b grows between refreshes so the next refresh must read it (reuse never
	// reads, so it would give the mutator no window); a stays a borrowed
	// reuse that travels through the private cache across attempts.
	append_row_to_b(&Mutator{path_b = pb, times = 7})
	m := Mutator{scanner = &s, mutate = append_row_to_b, path_a = pa, path_b = pb, max_times = 99}
	stop := Stop{should_stop = mutating_stop, ctx = &m}
	testing.expect(t, refresh(&s, locs[:], coverage_all(), stop, 2) == .Changed)
	after, ve := view(&s)
	testing.expect(t, ve == .None && after.generation == gen)
	testing.expect(t, events_equal(before_events, after.events))
	testing.expect(t, len(s.retry.files) == 0 && len(s.staging.files) == 0)
	testing.expect(t, m.times == 3) // three attempts each saw one growth
}

@(private)
two_row_b :: proc(t: ^testing.T, pb: string) -> int {
	// Two rows (> 256 bytes): row 0 lies wholly before the trailing 256-byte
	// boundary window that a recheck would verify.
	data := strings.concatenate({claude_row1_variant("b", 0), claude_row1_variant("c", 1)}, context.temp_allocator)
	write_test_file(t, pb, data)
	return len(data)
}

// Rewrites bytes inside row 0 (offset < len-256) keeping the length and the
// trailing 256 bytes verbatim, then optionally appends a row.
@(private)
rewrite_row0_interior :: proc(m: ^Mutator, append_row: bool) {
	data, err := os.read_entire_file(m.path_b, context.temp_allocator)
	if err != nil { return }
	patched := make([]u8, len(data), context.temp_allocator)
	copy(patched, data)
	needle := transmute([]u8)string(`"b0"`)
	for i in 0..<len(patched) - len(needle) {
		if string(patched[i:i+len(needle)]) == `"b0"` && i < len(patched) - 256 {
			patched[i+1] = 'q'
			break
		}
	}
	out := string(patched)
	if append_row { out = strings.concatenate({out, claude_row1_variant("tail", 2)}, context.temp_allocator) }
	write_test_file(m.t, m.path_b, out)
}

@(private)
interior_rewrite_and_append_b :: proc(m: ^Mutator) { rewrite_row0_interior(m, true) }

@(private)
equal_size_mtime_rewrite_b :: proc(m: ^Mutator) {
	rewrite_row0_interior(m, false)
	ts := time.unix(1893456000, 0)
	os.change_times(m.path_b, ts, ts)
}

@(test)
scanner_h4_interior_rewrite_with_matching_tail_rejected :: proc(t: ^testing.T) {
	// Unqualified: an interior rewrite before an untouched trailing 256
	// bytes, plus an append, mid-scan after row 0 was read, is .Changed.
	dir, pa, pb, locs := h4_setup(t, "h4-interior", false)
	defer os.remove_all(dir)
	size := two_row_b(t, pb)
	testing.expect(t, size > 256)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	m := Mutator{t = t, scanner = &s, mutate = interior_rewrite_and_append_b, path_a = pa, path_b = pb, max_times = 1, min_locals = 1}
	testing.expect(t, refresh(&s, locs[:], coverage_all(), Stop{should_stop = mutating_stop, ctx = &m}, 0) == .Changed)
	testing.expect(t, m.times == 1)
	_, verr := view(&s)
	testing.expect(t, verr == .NoSnapshot)
}

@(test)
scanner_h4_midscan_equal_size_mtime_rewrite_rejected :: proc(t: ^testing.T) {
	for eligible in ([2]bool{false, true}) {
		dir, pa, pb, locs := h4_setup(t, "h4-eqsize", eligible)
		defer os.remove_all(dir)
		two_row_b(t, pb)
		s: Scanner
		testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
		defer destroy(&s)
		// A published snapshot must survive the rejected refresh untouched.
		testing.expect(t, refresh(&s, locs[:], coverage_all(), {}) == .None)
		gen := s.generation
		// Make b need a real read again (changed content, same inode).
		write_test_file(t, pb, strings.concatenate({claude_row1_variant("b", 0), claude_row1_variant("d", 5)}, context.temp_allocator))
		m := Mutator{t = t, scanner = &s, mutate = equal_size_mtime_rewrite_b, path_a = pa, path_b = pb, max_times = 1, min_locals = 1}
		testing.expect(t, refresh(&s, locs[:], coverage_all(), Stop{should_stop = mutating_stop, ctx = &m}, 0) == .Changed)
		testing.expect(t, m.times == 1)
		v, ve := view(&s)
		testing.expect(t, ve == .None && v.generation == gen)
	}
}

@(test)
scanner_h4_eligible_append_accepted_and_resumes_to_cold_parity :: proc(t: ^testing.T) {
	dir, pa, pb, locs := h4_setup(t, "h4-eligible", true)
	defer os.remove_all(dir)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	info, _ := os.stat(pb, context.temp_allocator)
	scanned := u64(info.size)
	m := Mutator{scanner = &s, mutate = append_row_to_b, path_a = pa, path_b = pb, max_times = 1}
	testing.expect(t, refresh(&s, locs[:], coverage_all(), Stop{should_stop = mutating_stop, ctx = &m}, 0) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.reports) == 2)
	if len(v.reports) == 2 {
		// observed stays at the scanned size: the end is never chased.
		testing.expect(t, v.reports[1].observed_size == scanned)
	}
	// Next refresh resumes over the grown suffix and matches a cold scan.
	testing.expect(t, refresh(&s, locs[:], coverage_all(), {}, 0) == .None)
	v2, _ := view(&s)
	if len(v2.reports) == 2 { testing.expect(t, v2.reports[1].step == .Resume) }
	c: Scanner
	testing.expect(t, init(&c, test_limits(), context.allocator) == .None)
	defer destroy(&c)
	testing.expect(t, refresh(&c, locs[:], coverage_all(), {}) == .None)
	cv, _ := view(&c)
	testing.expect(t, events_equal(v2.events, cv.events))
}

@(private)
Peak_Allocator :: struct {
	backing: mem.Allocator,
	current: int,
	peak:    int,
}

@(private)
peak_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	a := cast(^Peak_Allocator)data
	out, err := a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err != nil { return out, err }
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed: a.current += size
	case .Resize, .Resize_Non_Zeroed: a.current += size - old_size
	case .Free: a.current -= old_size
	}
	if a.current > a.peak { a.peak = a.current }
	return out, err
}

@(test)
scanner_live_in_progress_file_counts_against_max_total_bytes :: proc(t: ^testing.T) {
	dir := test_dir(t, "b09")
	defer os.remove_all(dir)
	p := fmt.tprintf("%s/big.jsonl", dir)
	sb := strings.builder_make(context.temp_allocator)
	for i in 0..<400 { strings.write_string(&sb, claude_row1_variant("k", i)) }
	write_test_file(t, p, strings.to_string(sb))
	lim := test_limits()
	lim.max_line_bytes = 4096
	scratch := lim.chunk_bytes + lim.max_line_bytes * 3
	lim.max_total_bytes = scratch + 16 * 1024
	pa := Peak_Allocator{backing = context.allocator}
	s: Scanner
	testing.expect(t, init(&s, lim, mem.Allocator{procedure = peak_alloc, data = &pa}) == .None)
	defer destroy(&s)
	testing.expect(t, refresh(&s, []Location{{path = p, source = .Claude}}, coverage_all(), {}) == .LimitExceeded)
	_, verr := view(&s)
	testing.expect(t, verr == .NoSnapshot)
	testing.expect(t, s.retry.variable == 0 && s.staging.files == nil)
	// The in-progress file's locals/index growth must be refused during
	// admission, before the budget is overrun (not caught by the post-scan
	// merge check): peak live bytes stay within the budget plus small
	// transient path/stat allocations.
	testing.expectf(t, u64(pa.peak) <= lim.max_total_bytes + 4096, "peak %d exceeds budget %d", pa.peak, lim.max_total_bytes)
}

@(test)
test_posix_timespec_and_device_normalization :: proc(t: ^testing.T) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
		testing.expect_value(t, timespec_nanos(1704067200, 500), i64(1704067200_000_000_500))
		testing.expect_value(t, timespec_nanos(10_000_000_000, 0), max(i64))
		testing.expect_value(t, timespec_nanos(max(i64), 999_999_999), max(i64))
		testing.expect_value(t, timespec_nanos(-10_000_000_000, 0), min(i64))
		testing.expect_value(t, timespec_nanos(min(i64), 0), min(i64))
		testing.expect_value(t, timespec_nanos(-1, 999_999_999), i64(-1))
	}
	when ODIN_OS == .Darwin || ODIN_OS == .OpenBSD {
		testing.expect_value(t, normalize_device(transmute(u64)i64(-1)), u64(0xffff_ffff))
		testing.expect_value(t, normalize_device(0xffff_ffff_8000_0001), u64(0x8000_0001))
		testing.expect_value(t, normalize_device(0x0100_0004), u64(0x0100_0004))
	} else {
		testing.expect_value(t, normalize_device(0xffff_ffff_8000_0001), u64(0xffff_ffff_8000_0001))
	}
}

@(test)
scanner_hard_link_alias_is_deduplicated :: proc(t: ^testing.T) {
	dir := test_dir(t, "alias")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	hp := fmt.tprintf("%s/hard.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	testing.expect(t, os.link(cp, hp) == nil)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	two := []Location{{path = cp, source = .Claude}, {path = hp, source = .Claude}}
	testing.expect(t, refresh(&s, two, coverage_all(), {}) == .InvalidInput)
	_, verr := view(&s)
	testing.expect(t, verr == .NoSnapshot)
}

@(test)
scanner_reuse_borrow_survives_failed_refresh_and_commit :: proc(t: ^testing.T) {
	dir := test_dir(t, "borrow")
	defer os.remove_all(dir)
	pa := fmt.tprintf("%s/a.jsonl", dir)
	pb := fmt.tprintf("%s/b.jsonl", dir)
	write_test_file(t, pa, claude_row1)
	write_test_file(t, pb, claude_row1_variant("b", 0))
	locs := []Location{{path = pa, source = .Claude}, {path = pb, source = .Claude}}
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	// Both files reuse; a later cancellation must leave s.current intact.
	n := 0
	testing.expect(t, refresh(&s, locs, coverage_all(), Stop{should_stop = counting_stop, ctx = &n}) == .Cancelled)
	v, ve := view(&s)
	testing.expect(t, ve == .None && v.generation == 1 && len(v.events) == 2 && len(v.reports) == 2)
	// A successful all-reuse refresh moves ownership at commit.
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, v2.generation == 2 && len(v2.events) == 2)
	for r in v2.reports { testing.expect(t, r.step == .Reuse) }
	// And again, to prove the moved heap is owned exactly once.
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
}

// ---- Limit enforcement on borrowed / moved / cloned state (US-AR-01) ----

@(private)
append_text :: proc(path, text: string) {
	f, err := os.open(path, {.Write, .Append})
	if err != nil || f == nil { return }
	os.write(f, transmute([]u8)text)
	os.close(f)
}

@(private)
grow_a_and_c :: proc(m: ^Mutator) {
	append_text(m.path_a, claude_row1_variant("ga", 4))
	append_text(m.path_c, "\n")
}

@(test)
scanner_retry_take_enforces_max_local_entries :: proc(t: ^testing.T) {
	dir := test_dir(t, "limits-retry")
	defer os.remove_all(dir)
	pa := fmt.tprintf("%s/a.jsonl", dir)
	pb := fmt.tprintf("%s/b.jsonl", dir)
	pc := fmt.tprintf("%s/c.jsonl", dir)
	write_test_file(t, pa, claude_row1)
	write_test_file(t, pb, claude_row1_variant("b", 0))
	write_test_file(t, pc, "\n\n")
	locs := []Location{{path = pa, source = .Claude}, {path = pb, source = .Claude}, {path = pc, source = .Claude}}
	lim := test_limits()
	lim.max_local_entries = 2
	s: Scanner
	testing.expect(t, init(&s, lim, context.allocator) == .None)
	defer destroy(&s)
	// a and b are cached after c changes; a then grows to two entries, so
	// moving b out of the cache would exceed max_local_entries.
	m := Mutator{t = t, scanner = &s, mutate = grow_a_and_c, path_a = pa, path_b = pb, path_c = pc, max_times = 1, staged_at = 2}
	testing.expect(t, refresh(&s, locs, coverage_all(), Stop{should_stop = mutating_stop, ctx = &m}, 2) == .LimitExceeded)
	testing.expect(t, m.times == 1)
	_, verr := view(&s)
	testing.expect(t, verr == .NoSnapshot)
	testing.expect(t, len(s.retry.files) == 0 && len(s.staging.files) == 0)
}

@(test)
scanner_reuse_and_resume_enforce_max_local_entries :: proc(t: ^testing.T) {
	for resume in ([2]bool{false, true}) {
		dir := test_dir(t, "limits-reuse")
		defer os.remove_all(dir)
		pa := fmt.tprintf("%s/a.jsonl", dir)
		pb := fmt.tprintf("%s/b.jsonl", dir)
		write_test_file(t, pa, claude_row1)
		write_test_file(t, pb, claude_row1_variant("b", 0))
		locs := []Location{{path = pa, source = .Claude}, {path = pb, source = .Claude}}
		lim := test_limits()
		lim.max_local_entries = 2
		s: Scanner
		testing.expect(t, init(&s, lim, context.allocator) == .None)
		defer destroy(&s)
		testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
		gen := s.generation
		append_text(pa, claude_row1_variant("ga", 4)) // a now needs two entries
		if resume { append_text(pb, "\n") } // b resumes (clone path) instead of reusing
		testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .LimitExceeded)
		v, ve := view(&s)
		testing.expect(t, ve == .None && v.generation == gen && len(v.events) == 2)
	}
}

@(test)
scanner_far_future_mtime_is_stable_across_fd_and_path_snapshots :: proc(t: ^testing.T) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
		dir := test_dir(t, "farfuture")
		defer os.remove_all(dir)
		p := fmt.tprintf("%s/a.jsonl", dir)
		write_test_file(t, p, claude_row1)
		cp := strings.clone_to_cstring(p, context.temp_allocator)
		times := [2]posix.timespec{{tv_sec = 10_000_000_000, tv_nsec = 0}, {tv_sec = 10_000_000_000, tv_nsec = 0}}
		if posix.utimensat(posix.AT_FDCWD, cp, &times, {}) != .OK { return } // filesystem rejects it
		s: Scanner
		testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
		defer destroy(&s)
		fh, oerr := os.open(p, {.Read})
		testing.expect(t, oerr == nil)
		fs, fe := fd_snapshot(&s, fh)
		os.close(fh)
		ps, pe := path_snapshot(p, context.allocator)
		testing.expect(t, fe == .None && pe == .None)
		testing.expect(t, fs.mtime == ps.mtime && fs.ctime == ps.ctime && fs.device == ps.device)
		testing.expect(t, ps.mtime._nsec == max(i64))
		locs := []Location{{path = p, source = .Claude}}
		testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
		testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
		v, _ := view(&s)
		testing.expect(t, len(v.reports) == 1 && v.reports[0].step == .Reuse)
	}
}
