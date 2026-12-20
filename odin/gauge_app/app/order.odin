#+build darwin
package main

import "core:fmt"
import p "core:sys/posix"
import po "../../dashboard_scene/panel_order"

PANEL_FILE :: "dashboard-panels-v1"

// The directory descriptor belongs to the active instance lock. A missing,
// malformed or unreadable file leaves the resident default untouched.
read_order :: proc(dir: p.FD) -> po.Order {
	fd := p.openat(dir,PANEL_FILE,{.NOFOLLOW,.NONBLOCK,.CLOEXEC})
	if fd < 0 {return {}}
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd,&st) != .OK || !p.S_ISREG(st.st_mode) ||
	   st.st_size != size_of(po.Record) || st.st_uid != p.geteuid() || st.st_nlink != 1 {return {}}
	buf: po.Record
	if p.read(fd,raw_data(buf[:]),len(buf)) != len(buf) {return {}}
	o,_ := po.decode(buf[:])
	return o
}

// Only called on the ordinary app turn, never inside an AppKit hook.
// Replace the file atomically. Any error before rename preserves the old one.
save_order :: proc(dir: p.FD, o: po.Order) -> bool {
	buf,valid := po.encode(o)
	if !valid {return false}
	return write_setting(dir,PANEL_FILE,buf[:])
}

write_setting :: proc(dir: p.FD, file: cstring, buf: []u8) -> bool {
	name: [96]u8
	_ = fmt.bprintf(name[:95],".%s-%d",file,p.getpid())
	temp := cstring(raw_data(name[:]))
	fd := p.openat(dir,temp,{.WRONLY,.CREAT,.EXCL,.NOFOLLOW,.CLOEXEC},p.mode_t{.IRUSR,.IWUSR})
	if fd < 0 {return false}
	defer _ = p.unlinkat(dir,temp,{})
	written := p.write(fd,raw_data(buf[:]),len(buf)) == len(buf) && p.fsync(fd) == .OK
	closed := p.close(fd) == .OK
	return written && closed && p.renameat(dir,temp,dir,file) == .OK
}

sync_order :: proc(c: ^Ctx, o: po.Order) {
	if !c.has_lock || o == c.last_order || !po.valid(o) {return}
	if !save_order(c.state_fd,o) {
		fmt.eprintln("gauge: could not save dashboard panel order")
	}
	// Avoid retrying a failed write every frame. The next drop tries again.
	c.last_order = o
}
