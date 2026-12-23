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

// One requested field of an object. A recognized name seen twice sets dup and
// keeps the first value; consumers treat a dup slot as invalid at the point
// they would have used the field, so classification order is unchanged.
@(private)
Field_Slot :: struct { value: string, found, dup: bool }

// Validate one root object and record every requested top-level field in a
// single walk. Keys without escapes are compared in place; escaped keys are
// decoded into scratch and compared afterwards, so \uXXXX spellings of a
// recognized name still collide as duplicates. Returns false for any invalid
// object, trailing content, depth violation or key that does not fit scratch.
// Values borrow object.
@(private)
json_extract_fields :: proc(object: string, names: []string, slots: []Field_Slot, scratch: []u8, max_depth: int) -> bool {
 for &s in slots { s = {} }
 if max_depth < 1 || max_depth > 64 || len(slots) < len(names) { return false }
 c := JsonCursor{text = object, max_depth = max_depth}
 json_space(&c)
 if c.pos >= len(object) || object[c.pos] != '{' { return false }
 c.pos += 1; json_space(&c)
 if c.pos < len(object) && object[c.pos] == '}' {
  c.pos += 1; json_space(&c)
  return c.pos == len(object)
 }
 for {
  start := c.pos
  if !json_string(&c) { return false }
  raw_key := c.text[start+1:c.pos-1]
  key := raw_key
  escaped := false
  for ch in transmute([]u8)raw_key { if ch == '\\' { escaped = true; break } }
  if escaped {
   decoded, ok := json_decode_string(c.text[start:c.pos], scratch)
   if !ok { return false }
   key = decoded
  }
  json_space(&c)
  if c.pos >= len(object) || object[c.pos] != ':' { return false }
  c.pos += 1; json_space(&c)
  vstart := c.pos
  if !json_value(&c, 1) { return false }
  for name, i in names {
   if key == name {
    if slots[i].found { slots[i].dup = true } else { slots[i].found = true; slots[i].value = object[vstart:c.pos] }
    break
   }
  }
  json_space(&c)
  if c.pos >= len(object) { return false }
  if object[c.pos] == '}' { c.pos += 1; break }
  if object[c.pos] != ',' { return false }
  c.pos += 1; json_space(&c)
 }
 json_space(&c)
 return c.pos == len(object)
}

// Slot adapter with the json_field result shape: (value, found, ok) where a
// duplicated recognized name is not ok.
@(private)
slot_get :: proc(s: Field_Slot) -> (string, bool, bool) {
 if s.dup { return "", false, false }
 return s.value, s.found, true
}

// Single-name convenience over json_extract_fields. Escaped names are compared
// after decoding; duplicate recognized names are rejected. Value and decoded
// key storage are borrowed from object and scratch respectively.
@(private)
json_field :: proc(object, name: string, scratch: []u8, max_depth: int) -> (string, bool, bool) {
 names := [1]string{name}
 slots: [1]Field_Slot
 if !json_extract_fields(object, names[:], slots[:], scratch, max_depth) { return "", false, false }
 return slot_get(slots[0])
}

// A value taken from an already validated enclosing object is a valid object
// exactly when it opens with a brace.
@(private)
json_is_object :: proc(s: string) -> bool { return len(s) > 0 && s[0] == '{' }
