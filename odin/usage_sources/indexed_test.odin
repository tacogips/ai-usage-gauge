#+test
package usage_sources

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

// In-memory Index_IO: read_buf is the previous generation payload,
// write_buf accumulates the staged next generation (the test plays
// the host's finish/install by adopting write_buf on success).
Mem_Index :: struct {
	read_buf:  []u8,
	write_buf: [dynamic]u8,
}

mem_read_at :: proc(ctx: rawptr, offset: u64, buf: []u8) -> (int, Error) {
	m := cast(^Mem_Index)ctx
	if offset >= u64(len(m.read_buf)) { return 0, .None }
	n := copy(buf, m.read_buf[offset:])
	return n, .None
}

mem_write :: proc(ctx: rawptr, buf: []u8) -> Error {
	m := cast(^Mem_Index)ctx
	if len(buf) == 0 { return .None }
	if append(&m.write_buf, ..buf) == 0 { return .AllocationFailure }
	return .None
}

mem_write_at :: proc(ctx: rawptr, offset: u64, buf: []u8) -> Error {
	m := cast(^Mem_Index)ctx
	if offset + u64(len(buf)) > u64(len(m.write_buf)) { return .InvalidInput }
	copy(m.write_buf[offset:], buf)
	return .None
}

mem_io :: proc(m: ^Mem_Index, generation: []u8) -> Index_IO {
	m.read_buf = generation
	clear(&m.write_buf)
	return Index_IO{ctx = m, read_at = mem_read_at, write = mem_write, write_at = mem_write_at, has_index = len(generation) > 0}
}

mem_adopt :: proc(m: ^Mem_Index, a: mem.Allocator) -> []u8 {
	out := make([]u8, len(m.write_buf), a)
	copy(out, m.write_buf[:])
	return out
}

test_key :: proc() -> Index_Key {
	fp: [32]u8
	for i in 0 ..< 32 { fp[i] = u8(i + 1) }
	return Index_Key{schema = INDEX_SCHEMA_V, parser = PARSER_GENERATION, rate_fingerprint = fp}
}

events_match :: proc(a, b: []Event) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x.source != y.source || x.timestamp != y.timestamp ||
			x.session_id != y.session_id || x.request_id != y.request_id || x.message_id != y.message_id ||
			x.model != y.model || x.directory != y.directory || x.has_directory != y.has_directory ||
			x.effort != y.effort || x.has_effort != y.has_effort ||
			x.input_tokens != y.input_tokens || x.output_tokens != y.output_tokens ||
			x.cache_creation_tokens != y.cache_creation_tokens || x.cache_read_tokens != y.cache_read_tokens ||
			x.cache_creation_5m_tokens != y.cache_creation_5m_tokens || x.cache_creation_1h_tokens != y.cache_creation_1h_tokens {
			return false
		}
	}
	return true
}

counts_match :: proc(a, b: []FileReport) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		if a[i].counts != b[i].counts || a[i].local_unique != b[i].local_unique { return false }
	}
	return true
}

claude_row2 :: `{"type":"assistant","timestamp":"2024-01-01T01:00:00Z","sessionId":"cs","requestId":"r2","cwd":"/work","message":{"role":"assistant","id":"m2","model":"claude-x","usage":{"input_tokens":10,"output_tokens":3}}}` + "\n"

codex_tail_row :: `{"timestamp":"2024-01-01T01:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":20,"cached_input_tokens":5,"output_tokens":4,"reasoning_output_tokens":1},"total_token_usage":{"input_tokens":30,"cached_input_tokens":8,"output_tokens":6,"reasoning_output_tokens":2,"total_tokens":36}}}}` + "\n"

@(test)
indexed_cold_warm_append_parity :: proc(t: ^testing.T) {
	dir := test_dir(t, "idx-main")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	xp := fmt.tprintf("%s/sess.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	write_test_file(t, xp, codex_rows)
	locs := []Location{{path = cp, source = .Claude}, {path = xp, source = .Codex}}

	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	m: Mem_Index
	m.write_buf.allocator = context.allocator
	defer delete(m.write_buf)
	gen: []u8 = nil
	defer if gen != nil { delete(gen, context.allocator) }

	// Cold indexed run equals cold ordinary run.
	stats: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, coverage_all(), {}, mem_io(&m, gen), test_key(), &stats) == .None)
	testing.expect(t, stats.misses == 2 && stats.hits == 0 && !stats.write_failed)
	v1, _ := view(&s)
	testing.expect(t, len(v1.events) == 2)
	oracle: Scanner
	testing.expect(t, init(&oracle, test_limits(), context.allocator) == .None)
	defer destroy(&oracle)
	testing.expect(t, refresh(&oracle, locs, coverage_all(), {}) == .None)
	ov, _ := view(&oracle)
	testing.expect(t, events_match(v1.events, ov.events))
	testing.expect(t, counts_match(v1.reports, ov.reports))
	gen = mem_adopt(&m, context.allocator)

	// Wholly unchanged warm hit: zero decoder calls, no rewrite (N6).
	stats2: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, coverage_all(), {}, mem_io(&m, gen), test_key(), &stats2) == .None)
	testing.expect(t, stats2.hits == 2 && stats2.misses == 0)
	testing.expect_value(t, stats2.decoder_calls, u64(0)) // M4 kill
	testing.expect(t, stats2.index_unchanged)
	testing.expect_value(t, stats2.staged_bytes, u64(0))
	v2, _ := view(&s)
	testing.expect(t, events_match(v2.events, ov.events))
	testing.expect(t, counts_match(v2.reports, ov.reports))

	// Append one Claude row: warm hit decodes only the new row.
	write_test_file(t, cp, claude_row2, true)
	stats3: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, coverage_all(), {}, mem_io(&m, gen), test_key(), &stats3) == .None)
	testing.expect(t, stats3.hits == 2)
	testing.expect_value(t, stats3.decoder_calls, u64(1))
	testing.expect(t, !stats3.index_unchanged && !stats3.write_failed)
	delete(gen, context.allocator)
	gen = mem_adopt(&m, context.allocator)
	testing.expect(t, refresh(&oracle, locs, coverage_all(), {}) == .None)
	ov2, _ := view(&oracle)
	v3, _ := view(&s)
	testing.expect(t, len(v3.events) == 3)
	testing.expect(t, events_match(v3.events, ov2.events))
	testing.expect(t, counts_match(v3.reports, ov2.reports))

	// Append a Codex usage row: restored context attributes it.
	write_test_file(t, xp, codex_tail_row, true)
	stats4: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, coverage_all(), {}, mem_io(&m, gen), test_key(), &stats4) == .None)
	testing.expect(t, stats4.hits == 2)
	delete(gen, context.allocator)
	gen = mem_adopt(&m, context.allocator)
	testing.expect(t, refresh(&oracle, locs, coverage_all(), {}) == .None)
	ov3, _ := view(&oracle)
	v4, _ := view(&s)
	testing.expect(t, len(v4.events) == 4)
	testing.expect(t, events_match(v4.events, ov3.events))
	testing.expect(t, counts_match(v4.reports, ov3.reports))
	for ev in v4.events {
		if ev.source == .Codex {
			testing.expect_value(t, ev.session_id, "s")
			testing.expect_value(t, ev.model, "m")
		}
	}
}

@(test)
indexed_prefix_tamper_and_since_shift :: proc(t: ^testing.T) {
	dir := test_dir(t, "idx-tamper")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	locs := []Location{{path = cp, source = .Claude}}
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	m: Mem_Index
	m.write_buf.allocator = context.allocator
	defer delete(m.write_buf)
	gen: []u8 = nil
	defer if gen != nil { delete(gen, context.allocator) }
	future := Coverage{since = Instant{secs = 1704153600}, has_since = true, zone_id = "UTC"} // 2024-01-02
	st1: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, future, {}, mem_io(&m, gen), test_key(), &st1) == .None)
	gen = mem_adopt(&m, context.allocator)
	v1, _ := view(&s)
	testing.expect(t, len(v1.events) == 0) // before since

	// Coverage moves earlier: pre-since candidate must reappear on a hit.
	st2: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, coverage_all(), {}, mem_io(&m, gen), test_key(), &st2) == .None)
	testing.expect(t, st2.hits == 1 && st2.decoder_calls == 0)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.events[0].input_tokens == 4)
	delete(gen, context.allocator)
	gen = mem_adopt(&m, context.allocator)

	// Same-size prefix rewrite (4 -> 9 tokens): SHA mismatch forces a
	// miss; stale candidates must never replay (M3 kill).
	tampered, allocated := strings.replace(claude_row1, `"input_tokens":4`, `"input_tokens":9`, 1, context.allocator)
	testing.expect(t, allocated)
	defer delete(tampered, context.allocator)
	testing.expect_value(t, len(tampered), len(claude_row1))
	write_test_file(t, cp, tampered)
	st3: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, coverage_all(), {}, mem_io(&m, gen), test_key(), &st3) == .None)
	testing.expect(t, st3.misses == 1 && st3.hits == 0)
	v3, _ := view(&s)
	testing.expect(t, len(v3.events) == 1 && v3.events[0].input_tokens == 9)

	// Selection change: empty selection carries no sections forward.
	st4: Index_Stats
	testing.expect(t, refresh_indexed(&s, {}, coverage_all(), {}, mem_io(&m, nil), test_key(), &st4) == .None)
	v4, _ := view(&s)
	testing.expect(t, len(v4.events) == 0 && len(v4.reports) == 0)
}

@(test)
indexed_split_tail_and_codex_stem :: proc(t: ^testing.T) {
	dir := test_dir(t, "idx-split")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	row := string(claude_row1)
	half := len(row) / 2
	write_test_file(t, cp, row[:half]) // no LF: complete == 0
	locs := []Location{{path = cp, source = .Claude}}
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	m: Mem_Index
	m.write_buf.allocator = context.allocator
	defer delete(m.write_buf)
	gen: []u8 = nil
	defer if gen != nil { delete(gen, context.allocator) }
	st1: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, coverage_all(), {}, mem_io(&m, gen), test_key(), &st1) == .None)
	gen = mem_adopt(&m, context.allocator)
	v1, _ := view(&s)
	testing.expect(t, len(v1.events) == 0 && v1.reports[0].new_complete_offset == 0)
	// Complete the split row: hit with a one-row tail decode.
	write_test_file(t, cp, row[half:], true)
	st2: Index_Stats
	testing.expect(t, refresh_indexed(&s, locs, coverage_all(), {}, mem_io(&m, gen), test_key(), &st2) == .None)
	testing.expect(t, st2.hits == 1)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.events[0].input_tokens == 4)
}
