package usage_sources

import "core:strings"

// Decoding never mutates retained context. All strings borrow scratch and must
// be copied by the scanner before its scratch buffer is reused.
@(private)
CodexRowKind :: enum { Unrelated, Malformed, Session, Turn, Usage }
@(private)
CodexRow :: struct {
 kind: CodexRowKind,
 quota: Codex_Quota,
 timestamp: Instant,
 session, directory, model, effort: string,
 has_directory, has_effort: bool,
 last, total: [5]u64,
}

@(private)
decode_codex :: proc(line: string, scratch: []u8, depth: int) -> CodexRow {
 bad := CodexRow{kind = .Malformed}
 if len(scratch)/2 < len(line) { return bad }
 keys := scratch[:len(line)]
 values := scratch[len(line):]
 used := 0
 line_names := [3]string{"type", "payload", "timestamp"}
 line_slots: [3]Field_Slot
 if !json_extract_fields(line, line_names[:], line_slots[:], keys, depth) { return bad }
 raw, found, ok := slot_get(line_slots[0])
 if !ok || !found { return bad }
 kind, valid := json_decode_string(raw, values[used:])
 if !valid { return bad }
 used += len(kind)
 if kind != "session_meta" && kind != "turn_context" && kind != "event_msg" { return {kind = .Unrelated} }
 row: CodexRow
 payload, present, good := slot_get(line_slots[1])
 if !good || !present || !json_is_object(payload) { return bad }
 payload_names := [7]string{"type", "id", "cwd", "model", "effort", "rate_limits", "info"}
 payload_slots: [7]Field_Slot
 if !json_extract_fields(payload, payload_names[:], payload_slots[:], keys, depth) { return bad }
 if kind == "event_msg" {
  raw, found, ok = slot_get(payload_slots[0])
  if !ok { return bad }
  if !found || raw == "null" { return {kind = .Unrelated} }
  subtype, subtype_valid := json_decode_string(raw, values[used:])
  if !subtype_valid { return bad }
  if subtype != "token_count" { return {kind = .Unrelated} }
 }
 raw, found, ok = slot_get(line_slots[2])
 if !ok || !found { return bad }
 stamp: string
 stamp, valid = json_decode_string(raw, values[used:])
 if !valid { return bad }
 row.timestamp, valid = parse_timestamp(stamp)
 if !valid { return bad }
 used += len(stamp)
 if kind == "session_meta" {
  raw, found, ok = slot_get(payload_slots[1])
  if !ok { return bad }
  if found && raw != "null" {
   row.session, valid = json_decode_string(raw, values[used:]); if !valid { return bad }
   used += len(row.session)
  }
  raw, found, ok = slot_get(payload_slots[2])
  if !ok { return bad }
  if found && raw != "null" {
   row.directory, valid = json_decode_string(raw, values[used:]); if !valid { return bad }
   row.has_directory = !cwd_blank(row.directory)
   if !row.has_directory { row.directory = "" }
  }
  row.kind = .Session
  return row
 }
 if kind == "turn_context" {
  raw, found, ok = slot_get(payload_slots[3])
  if !ok { return bad }
  if found && raw != "null" {
   row.model, valid = json_decode_string(raw, values[used:]); if !valid { return bad }
   used += len(row.model)
  }
  raw, found, ok = slot_get(payload_slots[4])
  if !ok { return bad }
  if found && len(raw) > 0 && raw[0] == '"' {
   effort: string
   effort, valid = json_decode_string(raw, values[used:]); if !valid { return bad }
   effort = strings.trim_space(effort)
   if len(effort) > 0 && len(effort) <= 32 {
    row.has_effort = true
    for &b in transmute([]u8)effort {
     if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
     if !(b >= 'a' && b <= 'z') && !(b >= '0' && b <= '9') && b != '_' && b != '-' { row.has_effort = false }
    }
    if row.has_effort { row.effort = effort }
   }
  }
  if len(row.model) == 0 { return {kind = .Unrelated} }
  row.kind = .Turn
  return row
 }
 row.quota = decode_quota_limits(payload_slots[5],row.timestamp,keys,depth)
 info, has_info, info_ok := slot_get(payload_slots[6])
 if !info_ok { return bad }
 if !has_info || info == "null" { return row }
 if !json_is_object(info) { return bad }
 info_names := [2]string{"last_token_usage", "total_token_usage"}
 info_slots: [2]Field_Slot
 if !json_extract_fields(info, info_names[:], info_slots[:], keys, depth) { return bad }
 last, has_last, last_ok := slot_get(info_slots[0])
 total, has_total, total_ok := slot_get(info_slots[1])
 if !last_ok || !total_ok { return bad }
 if !has_last || last == "null" || !has_total || total == "null" { return row }
 if !json_is_object(last) || !json_is_object(total) { return bad }
 names := [5]string{"input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens", "total_tokens"}
 last_slots, total_slots: [5]Field_Slot
 if !json_extract_fields(last, names[:], last_slots[:], keys, depth) { return bad }
 if !json_extract_fields(total, names[:], total_slots[:], keys, depth) { return bad }
 for i in 0..<5 {
  raw, found, ok = slot_get(last_slots[i])
  if !ok { return bad }
  if found { row.last[i], valid = json_unsigned_integer(raw); if !valid { return bad } }
  raw, found, ok = slot_get(total_slots[i])
  if !ok { return bad }
  if found { row.total[i], valid = json_unsigned_integer(raw); if !valid { return bad } }
 }
 input := uncached_input(row.last[0], row.last[1])
 if row.last[1] > max(u64)-input || row.last[2] > max(u64)-input-row.last[1] { return bad }
 row.kind = .Usage
 return row
}
