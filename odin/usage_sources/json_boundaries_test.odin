#+test
package usage_sources

import "core:testing"

// Each example is a complete physical record; malformed records must never be
// accepted merely because a valid JSON prefix precedes the error.
@(test)
test_json_record_boundaries :: proc(t: ^testing.T) {
 valid := []string{
  `{"":0,"array":[{},[],"\\", "\/", "\b\f\n\r\t"]}`,
  `{"n":-0.0e-10,"unicode":"\u0000\uDBFF\uDFFF"}`,
  "\t{\"x\":1}\r\n",
 }
 invalid := []string{
  `{"a":1} {"b":2}`, `{"a":00}`, `{"a":-01}`, `{"a":1e+}`,
  `{"a":.1}`, `{"a":truex}`, `{"a":null,}`, `{"a":{},}`,
  `{"a":"\uD800\uDBFF"}`, `{"a":"\uD800\\uDC00"}`,
  "{\"a\":\"\x01\"}", "{\"a\":\"\xc0\x80\"}",
  "{\"a\":\"\xed\xa0\x80\"}", "{\"a\":\"\xf4\x90\x80\x80\"}",
  "{\"a\":\"\xe2\x82\"}",
 }
 for s in valid { testing.expect(t, json_object_valid(s, 64), s) }
 for s in invalid { testing.expect(t, !json_object_valid(s, 64), s) }
}
