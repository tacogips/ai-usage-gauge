#+test
#+build darwin
package main

import "core:os"
import "core:strings"
import "core:testing"
import p "core:sys/posix"
import ds "../../dashboard_scene"
import ra "../../resident_app"

@(test)
filter_prefs_roundtrip_all_valid :: proc(t: ^testing.T) {
	for g in 0 ..< 5 {
		for r in 0 ..< 3 {
			for gr in 0 ..< 4 {
				for sf in ([2]bool{false, true}) {
					f := ra.Filter_State{
						valid          = true,
						grouping       = ds.Grouping(g),
						range          = u8(r),
						granularity    = ds.Granularity(gr),
						sidebar_folded = sf,
					}
					rec, enc_ok := encode_filter(f)
					testing.expect(t, enc_ok)
					back, dec_ok := decode_filter(rec[:])
					testing.expect(t, dec_ok)
					testing.expect_value(t, back, f)
				}
			}
		}
	}
}

@(test)
filter_prefs_rejects_malformed :: proc(t: ^testing.T) {
	bad_cases := [?][]u8{
		{},
		{1, 0, 1, 0},
		{1, 0, 1, 0, 0, 0},
		{2, 0, 1, 0, 0}, // bad version
		{1, 5, 1, 0, 0}, // bad grouping
		{1, 0, 3, 0, 0}, // bad range
		{1, 0, 1, 4, 0}, // bad granularity
		{1, 0, 1, 0, 2}, // bad sidebar_folded
	}
	for bc in bad_cases {
		_, ok := decode_filter(bc)
		testing.expect(t, !ok)
	}
}

@(test)
filter_prefs_disk_save_and_restore :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "gauge-filter-test-*", context.temp_allocator)
	if !testing.expect(t, derr == nil) { return }
	defer _ = os.remove_all(dir)
	cdir, cerr := strings.clone_to_cstring(dir, context.temp_allocator)
	if !testing.expect(t, cerr == nil) { return }
	fd := p.open(cdir, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
	if !testing.expect(t, fd >= 0) { return }
	defer p.close(fd)

	// Missing file falls back to default_filter().
	testing.expect_value(t, read_filter(fd), default_filter())

	want := ra.Filter_State{valid = true, grouping = .Models, range = 0, granularity = .Min15, sidebar_folded = true}
	testing.expect(t, save_filter(fd, want))
	testing.expect_value(t, read_filter(fd), want)

	// Corrupt file falls back to default_filter().
	testing.expect(t, write_setting(fd, FILTER_FILE, []u8{9, 9, 9, 9, 9}))
	testing.expect_value(t, read_filter(fd), default_filter())
}
