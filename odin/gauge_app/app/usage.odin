#+build darwin
package main

import p "core:sys/posix"
import gauge ".."
import ra "../../resident_app"
import tm "../../tray_model"

USAGE_FILE :: "menu-usage-v1"
VENDORS :: tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT
#assert(VENDORS == gauge.VENDOR_MENU_MASK)

usage_masks :: proc(s: gauge.Settings) -> ra.Usage_Masks {
	return {s.menu_mask,s.pie_mask,s.ratio_mask}
}

toggle_usage :: proc(c: ^Ctx,id: u8) {
	if id == ra.USAGE_TAB {gauge.panel_set_feedback(&c.panel,""); c.usage_open = !c.usage_open; return}
	if !c.usage_open {return}
	gauge.panel_set_feedback(&c.panel,"")
	s := c.state.settings
	patch: gauge.Patch
	if id == ra.USAGE_ALL || id == ra.USAGE_NONE {
		patch = {menu_set=true,menu_mask=VENDORS if id == ra.USAGE_ALL else 0}
	} else {
		col,bit,ok := ra.usage_cell(id)
		if !ok {return}
		switch col {
		case 0: patch = {menu_set=true,menu_mask=s.menu_mask ~ bit}
		case 1: patch = {pie_set=true,pie_mask=s.pie_mask ~ bit}
		case 2: patch = {ratio_set=true,ratio_mask=s.ratio_mask ~ bit}
		}
	}
	_ = do_step(c,{kind=.Edit_Display,patch=patch,configured=c.configured_mask})
}

// Three little-endian masks plus one boolean. Validate the whole record
// before replacing any defaults. Scope writes to the locked state directory.
save_usage :: proc(dir: p.FD,s: gauge.Settings) -> bool {
	buf: [7]u8
	for mask,i in usage_masks(s) {
		buf[2*i],buf[2*i+1] = u8(mask),u8(mask>>8)
	}
	buf[6] = u8(s.cost_only)
	return write_setting(dir,USAGE_FILE,buf[:])
}

read_usage :: proc(dir: p.FD,s: ^gauge.Settings) {
	fd := p.openat(dir,USAGE_FILE,{.NOFOLLOW,.NONBLOCK,.CLOEXEC})
	if fd < 0 {return}
	defer p.close(fd)
	st: p.stat_t
	buf: [7]u8
	if p.fstat(fd,&st) != .OK || !p.S_ISREG(st.st_mode) || st.st_size != len(buf) ||
	   st.st_uid != p.geteuid() || st.st_nlink != 1 || p.read(fd,raw_data(buf[:]),len(buf)) != len(buf) {return}
	m: ra.Usage_Masks
	for &v,i in m {
		v = u32(buf[2*i]) | (u32(buf[2*i+1])<<8)
		if v &~ tm.CHART_ELIGIBLE_MASK != 0 {return}
	}
	if m[0]&tm.BUDGET_BIT != 0 || m[1] == 0 || buf[6] > 1 {return}
	s.menu_mask,s.pie_mask,s.ratio_mask,s.cost_only = m[0],m[1],m[2],buf[6] == 1
}
