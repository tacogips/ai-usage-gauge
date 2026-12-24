#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
chart_colors_parse_shapes :: proc(t: ^testing.T) {
	cases := [4]struct { text: string, models: int }{
		{`{"dark":{"models":{"a":"#ff0000"}},"light":{"models":{"a":"#000000","b":"#000000"}}}`, 1},
		{`{"models":{"a":"#ff0000","b":"#00FF00"}}`, 2},
		{`{"light":{"models":{"a":"#ff0000"}}}`, 0},
		{`{}`, 0},
	}
	for tc in cases {
		colors, ok := chart_colors_parse(transmute([]u8)tc.text, context.allocator)
		testing.expectf(t, ok, "rejected %s", tc.text)
		testing.expect_value(t, len(colors.models), tc.models)
		colors_destroy(&colors, context.allocator)
	}
}

@(test)
chart_colors_reject_invalid :: proc(t: ^testing.T) {
	cases := [6]string{
		`{"models":{"a":"#fff"}}`,
		`{"models":{"a":"ff0000f"}}`,
		`{"models":{"":"#ff0000"}}`,
		`{"models":["#ff0000"]}`,
		`{"dark":1}`,
		`[]`,
	}
	for text in cases {
		colors, ok := chart_colors_parse(transmute([]u8)text, context.allocator)
		testing.expectf(t, !ok, "accepted %s", text)
		colors_destroy(&colors, context.allocator)
	}
}

@(test)
override_file_keeps_last_good :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "gauge-colors-*", context.temp_allocator)
	if !testing.expect(t, derr == nil) { return }
	defer _ = os.remove_all(dir)
	path := fmt.tprintf("%s/%s", dir, CHART_COLORS_FILE)
	stamp: Override_Stamp
	colors, ok := chart_colors_parse(transmute([]u8)string(`{}`), context.allocator)
	testing.expect(t, ok)
	defer colors_destroy(&colors, context.allocator)

	good := `{"models":{"a":"#ff0000"}}`
	testing.expect(t, os.write_entire_file(path, transmute([]u8)good) == nil)
	testing.expect(t, colors_refresh(dir, &stamp, &colors, context.allocator))
	testing.expect_value(t, len(colors.models), 1)
	testing.expect(t, !colors_refresh(dir, &stamp, &colors, context.allocator))

	// A different size guarantees a different stamp.
	broken := `{"models":`
	testing.expect(t, os.write_entire_file(path, transmute([]u8)broken) == nil)
	testing.expect(t, !colors_refresh(dir, &stamp, &colors, context.allocator))
	testing.expect_value(t, len(colors.models), 1)

	testing.expect(t, os.remove(path) == nil)
	testing.expect(t, colors_refresh(dir, &stamp, &colors, context.allocator))
	testing.expect_value(t, len(colors.models), 0)
}

@(test)
colors_clone_is_deep :: proc(t: ^testing.T) {
	text := strings.clone(`{"models":{"a":"#ff0000"},"machines":{"m":"#00ff00"}}`)
	src, ok := chart_colors_parse(transmute([]u8)text, context.allocator)
	delete(text)
	if !testing.expect(t, ok) { return }
	copy_, cok := colors_clone(src, context.allocator)
	colors_destroy(&src, context.allocator)
	defer colors_destroy(&copy_, context.allocator)
	testing.expect(t, cok && len(copy_.models) == 1 && len(copy_.machines) == 1)
	testing.expect_value(t, copy_.models[0].key, "a")
	testing.expect_value(t, copy_.machines[0].key, "m")
}
