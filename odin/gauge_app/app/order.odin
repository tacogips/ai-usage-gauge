#+build darwin
package main

import "core:fmt"
import "core:sync"
import p "core:sys/posix"
import ds "../../dashboard_scene"
import po "../../dashboard_scene/panel_order"
import ra "../../resident_app"

PANEL_FILE  :: "dashboard-panels-v1"
FILTER_FILE :: "dashboard-filters-v1"
FILTER_VERSION :: u8(1)
Filter_Record :: [5]u8

// The directory descriptor belongs to the active instance lock. A missing,
// malformed or unreadable file leaves the resident default untouched.
read_order :: proc(dir: p.FD) -> po.Order {
	fd := p.openat(dir,PANEL_FILE,{.NOFOLLOW,.NONBLOCK,.CLOEXEC})
	if fd < 0 {return {}}
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd,&st) != .OK || !p.S_ISREG(st.st_mode) ||
	   (st.st_size != size_of(po.Record) && st.st_size != po.LEGACY_RECORD_LEN) || st.st_uid != p.geteuid() || st.st_nlink != 1 {return {}}
	if st.st_mode & GROUP_OTHER_BITS != {} {return {}}
	buf: po.Record
	if !read_full(fd,buf[:int(st.st_size)]) {return {}}
	o,_ := po.decode(buf[:int(st.st_size)])
	return o
}

// Only called on the ordinary app turn, never inside an AppKit hook.
// Replace the file atomically. Any error before rename preserves the old one.
save_order :: proc(dir: p.FD, o: po.Order) -> bool {
	buf,valid := po.encode(o)
	if !valid {return false}
	return write_setting(dir,PANEL_FILE,buf[:])
}

GROUP_OTHER_BITS :: p.mode_t{.IRGRP,.IWGRP,.IXGRP,.IROTH,.IWOTH,.IXOTH}

// Unique temporary names: process id plus a process-wide counter.
setting_tmp_counter: u32

// read_full reads exactly len(buf) bytes, resuming short reads and EINTR.
read_full :: proc(fd: p.FD, buf: []u8) -> bool {
	n := 0
	for n < len(buf) {
		count := p.read(fd,raw_data(buf[n:]),uint(len(buf)) - uint(n))
		if count < 0 && p.get_errno() == .EINTR {continue}
		if count <= 0 {return false}
		n += int(count)
	}
	return true
}

// write_full writes all of buf, resuming short writes and EINTR.
write_full :: proc(fd: p.FD, buf: []u8) -> bool {
	n := 0
	for n < len(buf) {
		count := p.write(fd,raw_data(buf[n:]),uint(len(buf)) - uint(n))
		if count < 0 && p.get_errno() == .EINTR {continue}
		if count <= 0 {return false}
		n += int(count)
	}
	return true
}

// write_setting replaces `file` atomically and durably: a fresh exclusive
// temporary, a full write, fsync of the file, rename, then fsync of the
// directory so the rename itself survives a crash.
write_setting :: proc(dir: p.FD, file: cstring, buf: []u8) -> bool {
	name: [96]u8
	temp: cstring
	fd := p.FD(-1)
	for _ in 0 ..< 32 {
		name = {}
		n := sync.atomic_add(&setting_tmp_counter,1)
		_ = fmt.bprintf(name[:95],".%s-%d-%d",file,p.getpid(),n)
		temp = cstring(raw_data(name[:]))
		fd = p.openat(dir,temp,{.WRONLY,.CREAT,.EXCL,.NOFOLLOW,.CLOEXEC},p.mode_t{.IRUSR,.IWUSR})
		if fd >= 0 {break}
		if e := p.get_errno(); e != .EEXIST && e != .EINTR {return false}
	}
	if fd < 0 {return false}
	defer _ = p.unlinkat(dir,temp,{})
	written := write_full(fd,buf) && p.fsync(fd) == .OK
	closed := p.close(fd) == .OK
	if !(written && closed) || p.renameat(dir,temp,dir,file) != .OK {return false}
	return p.fsync(dir) == .OK
}

sync_order :: proc(c: ^Ctx, o: po.Order) {
	if !c.has_lock || o == c.last_order || !po.valid(o) {return}
	if !save_order(c.state_fd,o) {
		fmt.eprintln("gauge: could not save dashboard panel order")
	}
	// Avoid retrying a failed write every frame. The next drop tries again.
	c.last_order = o
}

default_filter :: proc() -> ra.Filter_State {
	return ra.Filter_State{valid = true, grouping = .Agents, range = 1, granularity = .Daily, sidebar_folded = false}
}

valid_filter :: proc(f: ra.Filter_State) -> bool {
	return f.valid && u8(f.grouping) < 5 && f.range < 3 && u8(f.granularity) < 4
}

encode_filter :: proc(f: ra.Filter_State) -> (rec: Filter_Record, ok: bool) {
	if !valid_filter(f) { return {}, false }
	rec = {FILTER_VERSION, u8(f.grouping), f.range, u8(f.granularity), 1 if f.sidebar_folded else 0}
	return rec, true
}

decode_filter :: proc(buf: []u8) -> (f: ra.Filter_State, ok: bool) {
	if len(buf) != size_of(Filter_Record) { return {}, false }
	if buf[0] != FILTER_VERSION || buf[1] >= 5 || buf[2] >= 3 || buf[3] >= 4 || buf[4] > 1 { return {}, false }
	return ra.Filter_State{
		valid          = true,
		grouping       = ds.Grouping(buf[1]),
		range          = buf[2],
		granularity    = ds.Granularity(buf[3]),
		sidebar_folded = buf[4] == 1,
	}, true
}

read_filter :: proc(dir: p.FD) -> ra.Filter_State {
	fd := p.openat(dir, FILTER_FILE, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 { return default_filter() }
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK || !p.S_ISREG(st.st_mode) ||
	   st.st_size != size_of(Filter_Record) || st.st_uid != p.geteuid() || st.st_nlink != 1 { return default_filter() }
	if st.st_mode & GROUP_OTHER_BITS != {} { return default_filter() }
	buf: Filter_Record
	if !read_full(fd, buf[:]) { return default_filter() }
	f, ok := decode_filter(buf[:])
	return f if ok else default_filter()
}

save_filter :: proc(dir: p.FD, f: ra.Filter_State) -> bool {
	buf, ok := encode_filter(f)
	if !ok { return false }
	return write_setting(dir, FILTER_FILE, buf[:])
}

sync_filter :: proc(c: ^Ctx, f: ra.Filter_State) {
	if !c.has_lock || !valid_filter(f) || f == c.last_filter { return }
	if !save_filter(c.state_fd, f) {
		fmt.eprintln("gauge: could not save dashboard filters")
	}
	c.last_filter = f
}

// ---- Saved provider and collapsed panels ------------------------------------

// [version, grouping, collapsed mask, key length (u16 LE), key bytes]
VIEW_FILE :: "dashboard-view-v1"
VIEW_VERSION :: u8(1)
VIEW_HEADER :: 5
View_Record :: [VIEW_HEADER + ra.MAX_FIELD_BYTES]u8

default_view :: proc() -> ra.View_State {
	return ra.View_State{valid = true, grouping = .Agents}
}

// Mask bits are part of the record format, independent of po.Panel's values.
@(private = "file")
panel_bit :: proc(panel: po.Panel) -> u8 {
	switch panel {
	case .Overview: return 1 << 0
	case .Subscription: return 1 << 1
	case .Charts: return 1 << 2
	case .Detail: return 1 << 3
	case .System: return 1 << 4
	case .None:
	}
	return 0
}

valid_view :: proc(v: ra.View_State) -> bool {
	saved := v
	if !saved.valid || u8(saved.grouping) >= 5 || int(saved.key_len) > len(saved.key) { return false }
	for panel in saved.collapsed {
		if panel_bit(panel) == 0 { return false }
	}
	return ds.single_line_ok(ra.view_key(&saved), true)
}

encode_view :: proc(v: ra.View_State) -> (rec: View_Record, n: int, ok: bool) {
	if !valid_view(v) { return {}, 0, false }
	saved := v
	rec[0] = VIEW_VERSION
	rec[1] = u8(saved.grouping)
	for panel in saved.collapsed { rec[2] |= panel_bit(panel) }
	rec[3] = u8(saved.key_len & 0xff)
	rec[4] = u8(saved.key_len >> 8)
	copy(rec[VIEW_HEADER:], ra.view_key(&saved))
	return rec, VIEW_HEADER + int(saved.key_len), true
}

decode_view :: proc(buf: []u8) -> (v: ra.View_State, ok: bool) {
	if len(buf) < VIEW_HEADER || buf[0] != VIEW_VERSION || buf[1] >= 5 || buf[2] >= 32 { return {}, false }
	n := int(buf[3]) | int(buf[4]) << 8
	if n > ra.MAX_FIELD_BYTES || len(buf) != VIEW_HEADER + n { return {}, false }
	key := string(buf[VIEW_HEADER:])
	if !ds.single_line_ok(key, true) { return {}, false }
	ra.set_view_key(&v, ds.Grouping(buf[1]), key)
	for panel in po.DEFAULT {
		if buf[2] & panel_bit(panel) != 0 { v.collapsed += {panel} }
	}
	return v, true
}

read_view :: proc(dir: p.FD) -> ra.View_State {
	fd := p.openat(dir, VIEW_FILE, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 { return default_view() }
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK || !p.S_ISREG(st.st_mode) ||
	   st.st_size < VIEW_HEADER || st.st_size > size_of(View_Record) || st.st_uid != p.geteuid() || st.st_nlink != 1 { return default_view() }
	if st.st_mode & GROUP_OTHER_BITS != {} { return default_view() }
	buf: View_Record
	n := int(st.st_size)
	if !read_full(fd, buf[:n]) { return default_view() }
	v, ok := decode_view(buf[:n])
	return v if ok else default_view()
}

save_view :: proc(dir: p.FD, v: ra.View_State) -> bool {
	buf, n, ok := encode_view(v)
	if !ok { return false }
	return write_setting(dir, VIEW_FILE, buf[:n])
}

// A key belongs to one grouping; restoring under another keeps only the
// collapsed panels.
normalize_view :: proc(v: ra.View_State, grouping: ds.Grouping) -> ra.View_State {
	out := v
	if !out.valid { out = default_view() }
	if out.grouping != grouping {
		out.grouping = grouping
		out.key = {}
		out.key_len = 0
	}
	return out
}

sync_view :: proc(c: ^Ctx, v: ra.View_State) {
	if !c.has_lock || !valid_view(v) || v == c.last_view { return }
	if !save_view(c.state_fd, v) {
		fmt.eprintln("gauge: could not save dashboard view")
	}
	c.last_view = v
}
