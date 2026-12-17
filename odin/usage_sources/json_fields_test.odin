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
