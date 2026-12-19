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
 if len(scratch)/2 < len(line) || !json_object_valid(line, depth) { return bad }
 keys := scratch[:len(line)]
 values := scratch[len(line):]
 used := 0
 raw, found, ok := json_field(line, "type", keys, depth)
 if !ok || !found { return bad }
 kind, valid := json_decode_string(raw, values[used:])
 if !valid { return bad }
 used += len(kind)
 if kind != "session_meta" && kind != "turn_context" && kind != "event_msg" { return {kind = .Unrelated} }
 row: CodexRow
 payload, present, good := json_field(line, "payload", keys, depth)
 if !good || !present || !json_object_valid(payload, depth) { return bad }
 if kind == "event_msg" {
  raw, found, ok = json_field(payload, "type", keys, depth)
  if !ok { return bad }
  if !found || raw == "null" { return {kind = .Unrelated} }
  subtype, subtype_valid := json_decode_string(raw, values[used:])
  if !subtype_valid { return bad }
  if subtype != "token_count" { return {kind = .Unrelated} }
 }
 raw, found, ok = json_field(line, "timestamp", keys, depth)
 if !ok || !found { return bad }
 stamp: string
 stamp, valid = json_decode_string(raw, values[used:])
 if !valid { return bad }
 row.timestamp, valid = parse_timestamp(stamp)
 if !valid { return bad }
 used += len(stamp)
 if kind == "session_meta" {
  raw, found, ok = json_field(payload, "id", keys, depth)
  if !ok { return bad }
  if found && raw != "null" {
   row.session, valid = json_decode_string(raw, values[used:]); if !valid { return bad }
   used += len(row.session)
  }
  raw, found, ok = json_field(payload, "cwd", keys, depth)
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
  raw, found, ok = json_field(payload, "model", keys, depth)
  if !ok { return bad }
  if found && raw != "null" {
   row.model, valid = json_decode_string(raw, values[used:]); if !valid { return bad }
   used += len(row.model)
  }
  raw, found, ok = json_field(payload, "effort", keys, depth)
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
 row.quota = decode_quota(payload,row.timestamp,keys,depth)
 info, has_info, info_ok := json_field(payload, "info", keys, depth)
 if !info_ok { return bad }
 if !has_info || info == "null" { return row }
 if !json_object_valid(info, depth) { return bad }
 last, has_last, last_ok := json_field(info, "last_token_usage", keys, depth)
 total, has_total, total_ok := json_field(info, "total_token_usage", keys, depth)
 if !last_ok || !total_ok { return bad }
 if !has_last || last == "null" || !has_total || total == "null" { return row }
 if !json_object_valid(last, depth) || !json_object_valid(total, depth) { return bad }
 names := [5]string{"input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens", "total_tokens"}
 for name, i in names {
  raw, found, ok = json_field(last, name, keys, depth)
  if !ok { return bad }
  if found { row.last[i], valid = json_unsigned_integer(raw); if !valid { return bad } }
  raw, found, ok = json_field(total, name, keys, depth)
  if !ok { return bad }
  if found { row.total[i], valid = json_unsigned_integer(raw); if !valid { return bad } }
 }
 input := uncached_input(row.last[0], row.last[1])
 if row.last[1] > max(u64)-input || row.last[2] > max(u64)-input-row.last[1] { return bad }
 row.kind = .Usage
 return row
}
