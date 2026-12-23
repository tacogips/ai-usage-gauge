#+test
package usage_sources

import "core:testing"

// Field names are compared as decoded Unicode, and unrelated nested names must
// not be mistaken for top-level fields. Invalid objects must never yield data.
@(test)
test_json_field_name_and_structure_boundaries :: proc(t: ^testing.T) {
 scratch: [128]u8
 cases := [?]struct { object, name, value: string, found, ok: bool }{
  {`{}`, "id", "", false, true},
  {` { "nested": {"id": 1}, "id": [2, 3] } `, "id", `[2, 3]`, true, true},
  {`{"\u0069d":null}`, "id", "null", true, true},
  {`{"\ud83d\ude00":true}`, "😀", "true", true, true},
  {`{"id":1,"\u0069\u0064":2}`, "id", "", false, false},
  {`{"id":1} trailing`, "id", "", false, false},
  {`{"id":1,}`, "id", "", false, false},
 }
 for c in cases {
  value, found, ok := json_field(c.object, c.name, scratch[:], 64)
  testing.expect(t, ok == c.ok)
  if ok { testing.expect(t, found == c.found && value == c.value) }
 }
}

@(test)
test_json_string_decoding_boundaries :: proc(t: ^testing.T) {
 scratch: [32]u8
 cases := [?]struct { raw, decoded: string }{
  {`""`, ""},
  {`"\"\\\/\b\f\n\r\t"`, "\"\\/\b\f\n\r\t"},
  {`"\u0000\u007f\u0080\u0800"`, "\x00\x7f\u0080\u0800"},
  {`"\ud800\udc00"`, "𐀀"},
  {`"\udbff\udfff"`, "􏿿"},
 }
 for c in cases {
  decoded, ok := json_decode_string(c.raw, scratch[:])
  testing.expect(t, ok && decoded == c.decoded)
  if len(c.decoded) > 0 {
   _, fits := json_decode_string(c.raw, scratch[:len(c.decoded)-1])
   testing.expect(t, !fits)
  }
 }
 invalid := [?]string{`"\ud800"`, `"\udc00"`, `"\ud800\u0041"`, `"\x00"`, `"unterminated`}
 for raw in invalid {
  _, ok := json_decode_string(raw, scratch[:])
  testing.expect(t, !ok)
 }
}
