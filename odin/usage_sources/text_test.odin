#+test
package usage_sources

import "core:testing"

@(test)
test_filename_stem :: proc(t: ^testing.T) {
	tests := [][2]string{
		{"/sessions/foo.bar.jsonl", "foo.bar"},
		{"/sessions/.jsonl", ".jsonl"},
		{"/sessions/noext", "noext"},
		{"/sessions/.hidden.jsonl", ".hidden"},
		{"/sessions/file.", "file"},
	}
	for pair in tests { testing.expect_value(t, filename_stem(pair[0]), pair[1]) }
}

@(test)
test_distinct_blank_rules :: proc(t: ^testing.T) {
	testing.expect(t, json_blank_line(" \t\r"))
	testing.expect(t, !json_blank_line("\u00a0"))
	testing.expect(t, !json_blank_line("\n"))
	testing.expect(t, cwd_blank(" \t\u00a0\u2003"))
	testing.expect(t, !cwd_blank(" \u00a0/work "))
}

@(test)
test_filename_stem_dot_dot :: proc(t: ^testing.T) {
	testing.expect_value(t, filename_stem("/a/.."), "..")
	testing.expect_value(t, filename_stem(".."), "..")
	testing.expect_value(t, filename_stem("/a/."), ".")
	testing.expect_value(t, filename_stem("/a/..x"), ".")
}
