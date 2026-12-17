package usage_sources

import "core:unicode/utf8"

// A bounded, allocation-free structural cursor. Callers may retain byte ranges
// only while the input line remains alive. Depth includes the root container.
@(private)
JsonCursor :: struct { text: string, pos, max_depth: int }

@(private)
json_space :: proc(c: ^JsonCursor) {
 for c.pos < len(c.text) {
  switch c.text[c.pos] {
  case ' ', '\t', '\r', '\n': c.pos += 1
  case: return
  }
 }
}

@(private)
json_hex4 :: proc(c: ^JsonCursor) -> (int, bool) {
 if len(c.text)-c.pos < 4 { return 0, false }
 n := 0
 for _ in 0..<4 {
  b := c.text[c.pos]; c.pos += 1
  n *= 16
  switch {
  case b >= '0' && b <= '9': n += int(b-'0')
  case b >= 'a' && b <= 'f': n += int(b-'a')+10
  case b >= 'A' && b <= 'F': n += int(b-'A')+10
  case: return 0, false
  }
 }
 return n, true
}

@(private)
json_string :: proc(c: ^JsonCursor) -> bool {
 if c.pos >= len(c.text) || c.text[c.pos] != '"' { return false }
 c.pos += 1
 for c.pos < len(c.text) {
  b := c.text[c.pos]; c.pos += 1
  if b == '"' { return true }
  if b < 0x20 { return false }
  if b == '\\' {
   if c.pos >= len(c.text) { return false }
   e := c.text[c.pos]; c.pos += 1
   switch e {
   case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
   case 'u':
    n, ok := json_hex4(c)
    if !ok { return false }
    if n >= 0xd800 && n <= 0xdbff {
     if len(c.text)-c.pos < 6 || c.text[c.pos] != '\\' || c.text[c.pos+1] != 'u' { return false }
     c.pos += 2
     low, valid := json_hex4(c)
     if !valid || low < 0xdc00 || low > 0xdfff { return false }
    } else if n >= 0xdc00 && n <= 0xdfff { return false }
   case: return false
   }
  } else if b >= 0x80 {
   _, width := utf8.decode_rune_in_string(c.text[c.pos-1:])
   if width <= 1 { return false }
   c.pos += width-1
  }
 }
 return false
}

@(private)
json_number :: proc(c: ^JsonCursor) -> bool {
 s := c.text
 if c.pos < len(s) && s[c.pos] == '-' { c.pos += 1 }
 if c.pos >= len(s) { return false }
 if s[c.pos] == '0' { c.pos += 1 } else {
  if s[c.pos] < '1' || s[c.pos] > '9' { return false }
  for c.pos < len(s) && s[c.pos] >= '0' && s[c.pos] <= '9' { c.pos += 1 }
 }
 if c.pos < len(s) && s[c.pos] == '.' {
  c.pos += 1; start := c.pos
  for c.pos < len(s) && s[c.pos] >= '0' && s[c.pos] <= '9' { c.pos += 1 }
  if start == c.pos { return false }
 }
 if c.pos < len(s) && (s[c.pos] == 'e' || s[c.pos] == 'E') {
  c.pos += 1
  if c.pos < len(s) && (s[c.pos] == '+' || s[c.pos] == '-') { c.pos += 1 }
  start := c.pos
  for c.pos < len(s) && s[c.pos] >= '0' && s[c.pos] <= '9' { c.pos += 1 }
  if start == c.pos { return false }
 }
 return true
}

@(private)
json_value :: proc(c: ^JsonCursor, depth: int) -> bool {
 json_space(c)
 if c.pos >= len(c.text) { return false }
 b := c.text[c.pos]
 if b == '"' { return json_string(c) }
 if b == '{' || b == '[' {
  if depth >= c.max_depth { return false }
  c.pos += 1; json_space(c)
  end: u8 = ']'
  if b == '{' { end = '}' }
  if c.pos < len(c.text) && c.text[c.pos] == end { c.pos += 1; return true }
  for {
   if b == '{' {
    if !json_string(c) { return false }
    json_space(c)
    if c.pos >= len(c.text) || c.text[c.pos] != ':' { return false }
    c.pos += 1
   }
   if !json_value(c, depth+1) { return false }
   json_space(c)
   if c.pos >= len(c.text) { return false }
   if c.text[c.pos] == end { c.pos += 1; return true }
   if c.text[c.pos] != ',' { return false }
   c.pos += 1; json_space(c)
  }
 }
 literals := [3]string{"true", "false", "null"}
 for literal in literals {
  if len(c.text)-c.pos >= len(literal) && c.text[c.pos:c.pos+len(literal)] == literal {
   c.pos += len(literal); return true
  }
 }
 return json_number(c)
}

// Validate exactly one root object before any decoder mutates state.
@(private)
json_object_valid :: proc(s: string, max_depth: int) -> bool {
 if max_depth < 1 || max_depth > 64 { return false }
 c := JsonCursor{text = s, max_depth = max_depth}
 json_space(&c)
 if c.pos >= len(s) || s[c.pos] != '{' || !json_value(&c, 0) { return false }
 json_space(&c)
 return c.pos == len(s)
}
