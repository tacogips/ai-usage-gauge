package usage_sources

import "core:strings"

// All strings borrow the supplied scratch buffer; retainers must copy them.
@(private)
ClaudeRow :: struct {
 timestamp: Instant,
 session, request, message, model, directory, effort: string,
 has_directory, has_effort: bool,
 input, output, cache_creation, cache_read, cache_5m, cache_1h: u64,
}

@(private)
decode_claude :: proc(line: string, scratch: []u8, depth: int) -> (ClaudeRow, RowDisposition) {
 row: ClaudeRow
 if len(scratch)/2 < len(line) { return {}, .Malformed }
 keys := scratch[:len(line)]
 values := scratch[len(line):]
 used := 0
 // One validating walk records every top-level field this row can use.
 line_names := [8]string{"type", "message", "timestamp", "sessionId", "requestId", "cwd", "effort", "perTurnEffort"}
 line_slots: [8]Field_Slot
 if !json_extract_fields(line, line_names[:], line_slots[:], keys, depth) { return {}, .Malformed }
 raw, found, ok := slot_get(line_slots[0])
 if !ok || !found { return {}, .Malformed }
 kind, valid := json_decode_string(raw, values[used:])
 if !valid { return {}, .Malformed }
 if kind != "assistant" { return {}, .Unrelated }
 used += len(kind)
 msg, present, good := slot_get(line_slots[1])
 // The line is already a validated object, so a nested value that opens with
 // a brace is a valid object at a shallower relative depth.
 if !good || !present || !json_is_object(msg) { return {}, .Malformed }
 msg_names := [4]string{"role", "id", "model", "usage"}
 msg_slots: [4]Field_Slot
 if !json_extract_fields(msg, msg_names[:], msg_slots[:], keys, depth) { return {}, .Malformed }
 raw, found, ok = slot_get(msg_slots[0])
 if !ok || !found { return {}, .Malformed }
 role: string
 role, valid = json_decode_string(raw, values[used:])
 if !valid { return {}, .Malformed }
 if role != "assistant" { return {}, .Unrelated }
 used += len(role)
 raw, found, ok = slot_get(line_slots[2])
 if !ok || !found { return {}, .Malformed }
 stamp: string
 stamp, valid = json_decode_string(raw, values[used:])
 if !valid { return {}, .Malformed }
 row.timestamp, valid = parse_timestamp(stamp)
 if !valid { return {}, .Malformed }
 used += len(stamp)
 raw, found, ok = slot_get(msg_slots[1])
 if !ok || !found { return {}, .Malformed }
 row.message, valid = json_decode_string(raw, values[used:])
 if !valid { return {}, .Malformed }
 used += len(row.message)
 raw, found, ok = slot_get(msg_slots[2])
 if !ok || !found { return {}, .Malformed }
 row.model, valid = json_decode_string(raw, values[used:])
 if !valid || len(row.model) == 0 { return {}, .Malformed }
 used += len(row.model)
 raw, found, ok = slot_get(line_slots[3])
 if !ok { return {}, .Malformed }
 if found && raw != "null" {
  row.session, valid = json_decode_string(raw, values[used:]); if !valid { return {}, .Malformed }
  used += len(row.session)
 }
 raw, found, ok = slot_get(line_slots[4])
 if !ok { return {}, .Malformed }
 row.request = row.message
 if found && raw != "null" {
  row.request, valid = json_decode_string(raw, values[used:]); if !valid { return {}, .Malformed }
  used += len(row.request)
 }
 raw, found, ok = slot_get(line_slots[5])
 if !ok { return {}, .Malformed }
 if found && raw != "null" {
  row.directory, valid = json_decode_string(raw, values[used:]); if !valid { return {}, .Malformed }
  used += len(row.directory)
  row.has_directory = !cwd_blank(row.directory)
  if !row.has_directory { row.directory = "" }
 }
 // A string effort takes precedence even if normalization rejects it.
 effort_raw: [2]string
 effort_found: [2]bool
 for i in 0..<2 {
  effort_raw[i], effort_found[i], ok = slot_get(line_slots[6+i])
  if !ok { return {}, .Malformed }
 }
 for i in 0..<2 {
  raw, found = effort_raw[i], effort_found[i]
  if !found || len(raw) == 0 || raw[0] != '"' { continue }
  value: string
  value, valid = json_decode_string(raw, values[used:]); if !valid { return {}, .Malformed }
  used += len(value)
  value = strings.trim_space(value)
  if len(value) > 0 && len(value) <= 32 {
   normalized := transmute([]u8)value
   row.has_effort = true
   for &b in normalized {
    if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
    if !(b >= 'a' && b <= 'z') && !(b >= '0' && b <= '9') && b != '_' && b != '-' { row.has_effort = false }
   }
   if row.has_effort { row.effort = value }
  }
  break
 }
 usage, has_usage, usage_ok := slot_get(msg_slots[3])
 if !usage_ok || !has_usage || !json_is_object(usage) { return {}, .Malformed }
 counts: [6]u64
 usage_names := [5]string{"input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "cache_creation"}
 usage_slots: [5]Field_Slot
 if !json_extract_fields(usage, usage_names[:], usage_slots[:], keys, depth) { return {}, .Malformed }
 for i in 0..<4 {
  raw, found, ok = slot_get(usage_slots[i])
  if !ok { return {}, .Malformed }
  if found && raw != "null" { counts[i], valid = json_unsigned_integer(raw); if !valid { return {}, .Malformed } }
 }
 cache, has_cache, cache_ok := slot_get(usage_slots[4])
 if !cache_ok { return {}, .Malformed }
 if has_cache && cache != "null" {
  if !json_is_object(cache) { return {}, .Malformed }
  subtype_names := [2]string{"ephemeral_5m_input_tokens", "ephemeral_1h_input_tokens"}
  subtype_slots: [2]Field_Slot
  if !json_extract_fields(cache, subtype_names[:], subtype_slots[:], keys, depth) { return {}, .Malformed }
  for i in 0..<2 {
   raw, found, ok = slot_get(subtype_slots[i])
   if !ok { return {}, .Malformed }
   if found && raw != "null" { counts[i+4], valid = json_unsigned_integer(raw); if !valid { return {}, .Malformed } }
  }
 }
 sum: u64
 for i in 0..<4 { if counts[i] > max(u64)-sum { return {}, .Malformed }; sum += counts[i] }
 row.input, row.output, row.cache_creation, row.cache_read = counts[0], counts[1], counts[2], counts[3]
 row.cache_5m, row.cache_1h = counts[4], counts[5]
 return row, .Candidate
}
