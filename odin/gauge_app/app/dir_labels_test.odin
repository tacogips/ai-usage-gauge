#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// Adds one interned directory; dir_cache_destroy owns the clone.
@(private = "file")
add_dir :: proc(dc: ^Dir_Cache, name: string) -> u16 {
	cloned, _ := strings.clone(name, dc.allocator)
	append(&dc.dirs, cloned)
	return u16(len(dc.dirs) - 1)
}

@(test)
dir_label_machine_scope_wins :: proc(t: ^testing.T) {
	text := `{"names":{"/Users/me/work/api":"API","srv/web":" Web "},"machines":{"buildbox":{"work/api":"API (build)"},"local":{"work/api":"API (here)"}}}`
	labels, ok := dir_labels_parse(transmute([]u8)text, context.allocator)
	if !testing.expect(t, ok) { return }

	dc: Dir_Cache
	dir_cache_init(&dc, "/nonexistent", "/nonexistent", context.allocator)
	defer dir_cache_destroy(&dc)
	dc.labels = labels
	api := add_dir(&dc, "work/api")
	web := add_dir(&dc, "srv/web")

	testing.expect_value(t, dir_label(&dc, "buildbox", api), "API (build)")
	testing.expect_value(t, dir_label(&dc, "local", api), "API (here)")
	testing.expect_value(t, dir_label(&dc, "other", api), "API")
	testing.expect_value(t, dir_label(&dc, "buildbox", web), "Web")
	testing.expect_value(t, dir_label(&dc, "local", 0), "")
}

// Map order varies, so every insertion order must give the same answer.
@(test)
dir_label_ambiguous_dropped :: proc(t: ^testing.T) {
	texts := [?]string{
		`{"names":{"/a/work/api":"One","/b/work/api":"Two"}}`,
		`{"names":{"/a/work/api":"One","/b/work/api":"Two","/c/work/api":"One"}}`,
	}
	for text in texts {
		labels, ok := dir_labels_parse(transmute([]u8)text, context.allocator)
		if !testing.expect(t, ok) { return }
		testing.expect_value(t, len(labels.by_key), 0)
		dir_labels_destroy(&labels, context.allocator)
	}
}

@(test)
dir_label_invalid_rejected :: proc(t: ^testing.T) {
	texts := [?]string{
		`{"names":{"":"x"}}`,
		`{"names":{"work/api":"(unknown)"}}`,
		`{"names":{"work/api":"two\nlines"}}`,
		`{"names":{"work/api":7}}`,
		`{"names":[]}`,
		`not json`,
	}
	for text in texts {
		labels, ok := dir_labels_parse(transmute([]u8)text, context.allocator)
		testing.expectf(t, !ok, "accepted: %s", text)
		if ok { dir_labels_destroy(&labels, context.allocator) }
	}
}

@(test)
dir_label_refresh_keeps_last_good :: proc(t: ^testing.T) {
	state, err := os.make_directory_temp("", "gauge-labels-state-*", context.temp_allocator)
	if !testing.expect(t, err == nil) { return }
	defer _ = os.remove_all(state)
	path := fmt.tprintf("%s/%s", state, DIR_NAMES_FILE)

	dc: Dir_Cache
	dir_cache_init(&dc, "/nonexistent", state, context.allocator)
	defer dir_cache_destroy(&dc)
	api := add_dir(&dc, "work/api")

	good := `{"names":{"work/api":"API"}}`
	if !testing.expect(t, os.write_entire_file(path, transmute([]u8)good) == nil) { return }
	dir_labels_refresh(&dc)
	testing.expect_value(t, dir_label(&dc, "local", api), "API")

	broken := `{"names":`
	if !testing.expect(t, os.write_entire_file(path, transmute([]u8)broken) == nil) { return }
	dir_labels_refresh(&dc)
	testing.expect_value(t, dir_label(&dc, "local", api), "API")

	testing.expect(t, os.remove(path) == nil)
	dir_labels_refresh(&dc)
	testing.expect_value(t, dir_label(&dc, "local", api), "work/api")
	testing.expect(t, !dc.dirty)
}
