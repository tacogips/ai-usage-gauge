#+test
package usage_sources

import "core:testing"

@(test)
test_json_structural_validation :: proc(t: ^testing.T) {
 valid := [5]string{`{}`, ` {"a":[true,false,null,-12.3e+4]} `, `{"x":"\uD834\uDD1E"}`, `{"x":"é"}`, `{"x":{"y":[]}}`}
 for s in valid { testing.expect(t, json_object_valid(s, 64), s) }
 invalid := [18]string{`[]`, `{"a":01}`, `{"a":1.}`, `{"a":1e}`, `{"a":+1}`, `{"a":true,}`, `{"a" 1}`, `{"a":"\uD800"}`, `{"a":"\uDC00"}`, `{"a":"\uD800\u0041"}`, `{"a":"\q"}`, `{"a":null}x`, `{"a":[1,]}`, `{"a":false`, `{"a":NaN}`, `{"a":"`, `{"a":true false}`, `{"a":--1}`}
 for s in invalid { testing.expect(t, !json_object_valid(s, 64), s) }
 testing.expect(t, !json_object_valid("{\"x\":\"\xff\"}", 64))
 testing.expect(t, json_object_valid(`{"a":{}}`, 2))
 testing.expect(t, !json_object_valid(`{"a":{}}`, 1))
 testing.expect(t, !json_object_valid(`{}`, 0))
 testing.expect(t, !json_object_valid(`{}`, 65))
}
