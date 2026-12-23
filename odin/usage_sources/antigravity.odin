package usage_sources

// AntigravityRow borrows all strings from caller-owned storage and inputs. The
// caller must copy admitted values before reusing scratch or retaining a row.
@(private)
AntigravityRow :: struct {
 timestamp: Instant,
 step: i64,
 model, effort: string,
 input, output, cache_read, cache_creation: u64,
}

@(private)
RowDisposition :: enum { Unrelated, Malformed, Candidate }

// Scratch is partitioned between field-name lookup and decoded values, and
// must be at least twice the line length. The object is validated before any
// field is used, so a malformed suffix cannot mutate scanner state.
@(private)
decode_antigravity :: proc(line: string, scratch: []u8, depth: int) -> (AntigravityRow, RowDisposition) {
 row: AntigravityRow
 if len(scratch)/2 < len(line) || !json_object_valid(line, depth) { return {}, .Malformed }
 keys := scratch[:len(line)]
 values := scratch[len(line):]
 used := 0
 raw, found, ok := json_field(line, "source", keys, depth)
 if !ok || !found { return {}, .Malformed }
 source, valid := json_decode_string(raw, values[used:])
 if !valid { return {}, .Malformed }
 if source != "MODEL" { return {}, .Unrelated }
 used += len(source)
 raw, found, ok = json_field(line, "step_index", keys, depth)
 if !ok || !found { return {}, .Malformed }
 row.step, valid = json_signed_integer(raw)
 if !valid { return {}, .Malformed }
 raw, found, ok = json_field(line, "created_at", keys, depth)
 if !ok || !found { return {}, .Malformed }
 stamp: string
 stamp, valid = json_decode_string(raw, values[used:])
 if !valid { return {}, .Malformed }
 row.timestamp, valid = parse_timestamp(stamp)
 if !valid { return {}, .Malformed }
 used += len(stamp)
 raw, found, ok = json_field(line, "model", keys, depth)
 if !ok { return {}, .Malformed }
 if !found || raw == "null" { return {}, .Unrelated }
 row.model, valid = json_decode_string(raw, values[used:])
 if !valid || len(row.model) == 0 { return {}, .Malformed }
 suffixes := [6]string{"xhigh", "high", "medium", "low", "max", "minimal"}
 for suffix in suffixes {
  if len(row.model) > len(suffix) && row.model[len(row.model)-len(suffix)-1] == '-' && row.model[len(row.model)-len(suffix):] == suffix {
   row.model = row.model[:len(row.model)-len(suffix)-1]
   row.effort = suffix
   break
  }
 }
 if len(row.model) == 0 { return {}, .Malformed }
 counts: [4]u64
 names := [4]string{"input_tokens", "output_tokens", "cache_read_tokens", "cache_creation_tokens"}
 for name, i in names {
  raw, found, ok = json_field(line, name, keys, depth)
  if !ok { return {}, .Malformed }
  if !found || raw == "null" { continue }
  value, count_valid := json_signed_integer(raw)
  if !count_valid || value < 0 || value > 2147483647 { return {}, .Malformed }
  counts[i] = u64(value)
 }
 if counts[0] == 0 && counts[1] == 0 && counts[2] == 0 && counts[3] == 0 { return {}, .Unrelated }
 row.input, row.output, row.cache_read, row.cache_creation = counts[0], counts[1], counts[2], counts[3]
 return row, .Candidate
}
