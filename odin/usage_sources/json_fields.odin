package usage_sources

import "core:unicode/utf8"

// Decode a validated JSON string into caller-owned scratch. The returned slice
// borrows scratch. Failure also covers insufficient capacity.
@(private)
json_decode_string :: proc(raw: string, scratch: []u8) -> (string, bool) {
 c := JsonCursor{text = raw}
 if !json_string(&c) || c.pos != len(raw) { return "", false }
 n := 0
 i := 1
 for i < len(raw)-1 {
  b := raw[i]; i += 1
  if b != '\\' {
   if n >= len(scratch) { return "", false }
   scratch[n] = b; n += 1
   continue
  }
  e := raw[i]; i += 1
  switch e {
  case 'u':
   h := JsonCursor{text = raw, pos = i}
   cp, _ := json_hex4(&h); i = h.pos
   if cp >= 0xd800 && cp <= 0xdbff {
    h.pos += 2
    low, _ := json_hex4(&h); i = h.pos
    cp = 0x10000 + (cp-0xd800)*0x400 + low-0xdc00
   }
   encoded, count := utf8.encode_rune(rune(cp))
   if count > len(scratch)-n { return "", false }
   copy(scratch[n:n+count], encoded[:count]); n += count
  case:
   v := e
   switch e {
   case 'b': v = '\b'
   case 'f': v = '\f'
   case 'n': v = '\n'
   case 'r': v = '\r'
   case 't': v = '\t'
   }
   if n >= len(scratch) { return "", false }
   scratch[n] = v; n += 1
  }
 }
 return string(scratch[:n]), true
}

// Look up one recognized field in an already validated object. Escaped names
// are compared after decoding; duplicate recognized names are rejected. Value
// and decoded key storage are borrowed from object and scratch respectively.
@(private)
json_field :: proc(object, name: string, scratch: []u8, max_depth: int) -> (string, bool, bool) {
 if !json_object_valid(object, max_depth) { return "", false, false }
 c := JsonCursor{text = object, max_depth = max_depth}
 json_space(&c); c.pos += 1; json_space(&c)
 found := false
 value := ""
 for c.text[c.pos] != '}' {
  start := c.pos
  if !json_string(&c) { return "", false, false }
  key, ok := json_decode_string(c.text[start:c.pos], scratch)
  if !ok { return "", false, false }
  match := key == name
  json_space(&c); c.pos += 1; json_space(&c)
  start = c.pos
  if !json_value(&c, 1) { return "", false, false }
  if match {
   if found { return "", false, false }
   found = true; value = c.text[start:c.pos]
  }
  json_space(&c)
  if c.text[c.pos] == '}' { break }
  c.pos += 1; json_space(&c)
 }
 return value, found, true
}
