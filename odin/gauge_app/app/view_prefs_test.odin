#+test
#+build darwin
package main

import "core:os"
import "core:strings"
import "core:testing"
import p "core:sys/posix"
import po "../../dashboard_scene/panel_order"
import ra "../../resident_app"

@(private = "file")
view_with :: proc(key: string) -> ra.View_State {
	v: ra.View_State
	ra.set_view_key(&v, .Models, key)
	v.collapsed = {po.Panel.Charts, po.Panel.Detail}
	return v
}

@(test)
view_prefs_roundtrip :: proc(t: ^testing.T) {
	for key in ([3]string{"", "m1", "モデル"}) {
		want := view_with(key)
		rec, n, ok := encode_view(want)
		testing.expect(t, ok)
		testing.expect_value(t, n, VIEW_HEADER + len(key))
		got, dok := decode_view(rec[:n])
		testing.expect(t, dok)
		testing.expect_value(t, got, want)
	}
}

@(test)
view_prefs_rejects_malformed :: proc(t: ^testing.T) {
	bad := [?][]u8{
		{},
		{1, 0, 0, 0},
		{2, 0, 0, 0, 0}, // version
		{1, 5, 0, 0, 0}, // grouping
		{1, 0, 32, 0, 0}, // mask
		{1, 0, 0, 1, 0}, // short key
		{1, 0, 0, 0, 0, 'a'}, // long key
		{1, 0, 0, 1, 0, '\n'}, // control byte
	}
	for buf in bad {
		_, ok := decode_view(buf)
		testing.expect(t, !ok)
	}
}

@(test)
view_prefs_normalize_scopes_key :: proc(t: ^testing.T) {
	v := view_with("m1")
	same := normalize_view(v, .Models)
	testing.expect_value(t, same, v)
	other := normalize_view(v, .Machines)
	testing.expect(t, other.key_len == 0 && other.grouping == .Machines)
	testing.expect_value(t, other.collapsed, v.collapsed)
	testing.expect_value(t, normalize_view(other, .Machines), other)
}

@(test)
view_prefs_disk_save_and_restore :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "gauge-view-test-*", context.temp_allocator)
	if !testing.expect(t, derr == nil) { return }
	defer _ = os.remove_all(dir)
	cdir, cerr := strings.clone_to_cstring(dir, context.temp_allocator)
	if !testing.expect(t, cerr == nil) { return }
	fd := p.open(cdir, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
	if !testing.expect(t, fd >= 0) { return }
	defer p.close(fd)

	testing.expect_value(t, read_view(fd), default_view())
	want := view_with("claude")
	testing.expect(t, save_view(fd, want))
	testing.expect_value(t, read_view(fd), want)
	testing.expect(t, write_setting(fd, VIEW_FILE, []u8{9, 9, 9, 9, 9}))
	testing.expect_value(t, read_view(fd), default_view())
}

@(test)
system_view_masks :: proc(t: ^testing.T) {
 for mask in 0..<32 {
  buf := [5]u8{VIEW_VERSION,0,u8(mask),0,0}
  v, ok := decode_view(buf[:])
  testing.expect(t, ok)
  rec,n,encoded := encode_view(v)
  testing.expect(t, encoded && n == len(buf) && rec[2] == u8(mask))
  testing.expect(t, (.System in v.collapsed) == (mask & 16 != 0))
 }
}

@(test)
order_disk_legacy_and_current :: proc(t: ^testing.T) {
 dir, err := os.make_directory_temp("", "gauge-order-test-*", context.temp_allocator)
 if !testing.expect(t, err == nil) {return}
 defer _ = os.remove_all(dir)
 cdir, cerr := strings.clone_to_cstring(dir, context.temp_allocator)
 if !testing.expect(t, cerr == nil) {return}
 fd := p.open(cdir, {.DIRECTORY,.NOFOLLOW,.CLOEXEC})
 if !testing.expect(t, fd >= 0) {return}
 defer p.close(fd)
 for text in ([2]string{"1234","12345"}) {
  testing.expect(t, write_setting(fd,PANEL_FILE,transmute([]u8)text))
  testing.expect_value(t, read_order(fd), po.Order{items=po.DEFAULT})
 }
 testing.expect(t, write_setting(fd,PANEL_FILE,[]u8{'1','2','3','4','5','6'}))
 testing.expect_value(t, read_order(fd), po.Order{})
}
