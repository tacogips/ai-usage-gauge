#+build darwin
package main

import p "core:sys/posix"
import gauge ".."

SETTINGS_FILE :: "settings-v1"

// Missing is the normal first launch. Invalid is a rejected record that an
// explicit edit may replace. Unreadable is an I/O or ownership failure, so the
// record is protected from blind overwrite for this launch.
Load_Status :: enum u8 { Missing, Loaded, Invalid, Unreadable }

// Descriptor-relative, no symlinks, nonblocking, owner, regular, single link,
// exact length and a complete read.
read_record :: proc(dir: p.FD, name: cstring, buf: []u8) -> Load_Status {
	fd := p.openat(dir,name,{.NOFOLLOW,.NONBLOCK,.CLOEXEC})
	if fd < 0 {return .Missing if p.get_errno() == .ENOENT else .Unreadable}
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd,&st) != .OK || !p.S_ISREG(st.st_mode) || st.st_uid != p.geteuid() || st.st_nlink != 1 {return .Unreadable}
	// A group- or other-accessible record is rejected; an explicit save
	// replaces it with an owner-only file.
	if st.st_mode & GROUP_OTHER_BITS != {} {return .Invalid}
	if int(st.st_size) != len(buf) {return .Invalid}
	if !read_full(fd,buf) {return .Unreadable}
	return .Loaded
}

read_prefs :: proc(dir: p.FD, s: ^gauge.Settings) -> Load_Status {
	buf: [gauge.PREFS_LEN]u8
	if st := read_record(dir,SETTINGS_FILE,buf[:]); st != .Loaded {return st}
	return .Loaded if gauge.decode_prefs(buf[:],s) == .None else .Invalid
}

save_prefs :: proc(dir: p.FD, s: gauge.Settings) -> bool {
	buf,err := gauge.encode_prefs(s)
	return err == .None && write_setting(dir,SETTINGS_FILE,buf[:])
}

// Whether a candidate changes the committed bytes of each record.
usage_record :: proc(s: gauge.Settings) -> [7]u8 {
	buf: [7]u8
	for mask,i in usage_masks(s) {buf[2*i],buf[2*i+1] = u8(mask),u8(mask>>8)}
	buf[6] = u8(s.cost_only)
	return buf
}

prefs_differ :: proc(old, next: gauge.Settings) -> bool {
	a,ae := gauge.encode_prefs(old)
	b,be := gauge.encode_prefs(next)
	return ae != be || a != b
}

// Persist the records a candidate changes before any live state moves. The
// usage and settings records are independent; if the second write fails the
// first is restored so one gesture never commits half.
persist_candidate :: proc(c: ^Ctx, next: gauge.Settings) -> bool {
	old := c.saved
	// The usage fields are never overridden, so the live view must match the
	// record too; an unwritten live change still reaches disk.
	uchg := usage_record(old) != usage_record(next) || usage_record(c.state.settings) != usage_record(next)
	pchg := prefs_differ(old,next)
	if uchg {
		if c.usage_blocked || !save_usage(c.state_fd,next) {return false}
	}
	if pchg {
		if c.prefs_blocked || !save_prefs(c.state_fd,next) {
			if uchg && !save_usage(c.state_fd,old) {c.usage_blocked = true}
			return false
		}
	}
	return true
}
