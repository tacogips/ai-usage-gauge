#+test
package usage_sources

import "core:testing"

@(test)
json_fields_test :: proc(t: ^testing.T) {
 scratch: [128]u8
 value, found, ok := json_field(`{"ignored":[1,{}],"\u0069d":"ok"}`, "id", scratch[:], 64)
 testing.expect(t, ok && found && value == `"ok"`)
 _, _, duplicate_ok := json_field(`{"id":1,"\u0069d":2}`, "id", scratch[:], 64)
 testing.expect(t, !duplicate_ok)
 _, found, ok = json_field(`{"other":null}`, "id", scratch[:], 64)
 testing.expect(t, ok && !found)
 decoded, valid := json_decode_string(`"a\n\ud83d\ude00"`, scratch[:])
 testing.expect(t, valid && decoded == "a\n😀")
 _, valid = json_decode_string(`"abc"`, scratch[:2])
 testing.expect(t, !valid)
}

@(test)
json_extract_fields_single_pass :: proc(t: ^testing.T) {
 scratch: [128]u8
 names := [3]string{"a", "b", "c"}
 slots: [3]Field_Slot
 testing.expect(t, json_extract_fields(`{"a":1,"x":{"b":9},"\u0062":[2],"c":"z"}`, names[:], slots[:], scratch[:], 64))
 testing.expect(t, slots[0].found && !slots[0].dup && slots[0].value == "1")
 testing.expect(t, slots[1].found && !slots[1].dup && slots[1].value == "[2]")
 testing.expect(t, slots[2].found && slots[2].value == `"z"`)
 // A duplicate (including through an escaped spelling) flags only that slot.
 testing.expect(t, json_extract_fields(`{"a":1,"\u0061":2,"c":3}`, names[:], slots[:], scratch[:], 64))
 testing.expect(t, slots[0].dup && !slots[2].dup && slots[2].found)
 _, _, ok := slot_get(slots[0])
 testing.expect(t, !ok)
 // Invalid structure, trailing content and depth fail the whole walk.
 bad := [?]string{`{"a":1,}`, `{"a":1} x`, `[1]`, `{"a":{"b":{}}}`, `{"a"}`, ``}
 for s, i in bad {
  depth := 64
  if i == 3 { depth = 2 }
  testing.expect(t, !json_extract_fields(s, names[:], slots[:], scratch[:], depth), s)
 }
 // Name decoding that cannot fit scratch fails closed.
 tiny: [1]u8
 testing.expect(t, !json_extract_fields(`{"\u0061\u0061":1}`, names[:], slots[:], tiny[:], 64))
}
