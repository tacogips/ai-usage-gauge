#+build darwin
package main

import "core:sync"
import p "core:sys/posix"
import gauge ".."
import ra "../../resident_app"
import tm "../../tray_model"

USAGE_FILE :: "menu-usage-v1"
FETCH_FILE :: "fetch-sources-v1"
CYCLE_FILE :: "budget-cycle-v1"
VENDORS :: tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT
#assert(VENDORS == gauge.VENDOR_MENU_MASK)

usage_masks :: proc(s: gauge.Settings) -> ra.Usage_Masks {
	return {s.menu_mask,s.pie_mask,s.ratio_mask}
}

General_Sig :: struct {
	show_cost: bool,
	refresh: u32,
	login: gauge.Launch_Login,
}

general_sig :: proc(s: gauge.Settings) -> General_Sig {
	return {s.show_cost,s.refresh_secs,s.login}
}

// General page commands. Each reuses the tray intent path or the same
// validated patch as Apply, so unsupported actions stay honest and nothing
// here touches a login item except through the injected adapter.
apply_general :: proc(c: ^Ctx,id: u8) {
	if c.usage_open || !c.panel.active {return}
	s := c.state.settings
	gauge.panel_set_feedback(&c.panel,"")
	switch id {
	case ra.SOURCES_CHANGE:
		// Only an automatic session can reconfigure; the dialog itself runs
		// later in app_next, outside native event dispatch.
		if c.automatic {c.sources_request = true}
	case ra.FETCH_KIRO, ra.FETCH_MUSE:
		bit := ra.FETCH_KIRO_BIT if id == ra.FETCH_KIRO else ra.FETCH_MUSE_BIT
		c.fetch_disabled_mask ~= bit
		if c.has_lock {
			_ = save_fetch_mask(c.state_fd, c.fetch_disabled_mask)
		}
		sync_fetch_skip_mask(c)
		c.publish_pending = true
	case ra.CACHE_CLEAR:
		if c.worker.dir_scan == nil {return}
		dir_cache_request_clear(&c.dir_cache)
		_ = do_step(c, gauge.Event{kind = .Refresh})
		gauge.panel_set_feedback(&c.panel, "Cache cleared; rescanning...")
	case ra.CYCLE_CUSTOM:
		if c.worker.dir_scan == nil {return}
		presets := [6]u32{0, 5, 12, 24, 48, 72}
		next_h := u32(0)
		for p_h, pi in presets {
			if c.custom_cycle_hours == p_h {
				next_h = presets[(pi + 1) % len(presets)]
				break
			}
		}
		c.custom_cycle_hours = next_h
		if c.has_lock { _ = save_custom_cycle_hours(c.state_fd, next_h) }
		_ = do_step(c, gauge.Event{kind = .Refresh})
		gauge.panel_set_feedback(&c.panel, "Rolling custom cycle updated" if next_h > 0 else "Using Daily/Weekly reset cycle")
	case ra.GENERAL_COST:
		apply_intent(c,tm.Intent{kind=.SetShowCost,flag=!s.show_cost})
	case ra.GENERAL_REFRESH:
		def := gauge.default_settings(0).refresh_secs
		// A CLI-held 60 still differs from a saved value, so compare both.
		if s.refresh_secs == def && (!c.saved_ready || c.saved.refresh_secs == def) {return}
		_ = do_step(c,{kind=.Edit_Display,patch={refresh_set=true,refresh_secs=def},configured=c.configured_mask})
		if !c.edit_ok {return}
		gauge.rearm_deadline(&c.state,now_mono_secs())
		// Only the interval draft follows; other unapplied edits stay.
		gauge.write_u32_text(c.panel.interval_text[:],&c.panel.interval_len,def)
		c.panel.interval_edited = false
	case ra.GENERAL_LOGIN:
		switch s.login {
		case .Off,.On: apply_intent(c,tm.Intent{kind=.SetLaunchAtLogin,flag=s.login != .On})
		case .Requires_Approval:
			gauge.panel_set_feedback(&c.panel,"Launch at login needs approval in System Settings")
		case .Unavailable:
			gauge.panel_set_feedback(&c.panel,"Launch at login unavailable in this build; setting unchanged")
		}
	}
}

toggle_usage :: proc(c: ^Ctx,id: u8) {
	if id == ra.USAGE_SPENT_AMOUNT {
		if !c.usage_open {return}
		gauge.panel_set_feedback(&c.panel, "")
		apply_intent(c, tm.Intent{kind = .SetShowCost, flag = !c.state.settings.show_cost})
		return
	}
 if ra.is_system_setting(id) { apply_system(c, id); return }
	if ra.is_general(id) || id == ra.SOURCES_CHANGE || ra.is_fetch_source(id) || ra.is_extra_setting(id) {apply_general(c,id); return}
	if id == ra.USAGE_TAB {gauge.panel_set_feedback(&c.panel,""); c.usage_open = !c.usage_open; return}
	if !c.usage_open {return}
	s := c.state.settings
	patch: gauge.Patch
	if id == ra.USAGE_ALL || id == ra.USAGE_NONE {
		patch = {menu_set=true,menu_mask=VENDORS if id == ra.USAGE_ALL else 0}
	} else if id == ra.USAGE_ICON_ALL || id == ra.USAGE_ICON_NONE {
		patch = {pie_set=true,pie_mask=tm.CHART_ELIGIBLE_MASK if id == ra.USAGE_ICON_ALL else tm.BUDGET_BIT}
	} else if id == ra.USAGE_VALUE_ALL || id == ra.USAGE_VALUE_NONE {
		all_on := id == ra.USAGE_VALUE_ALL
		patch = {ratio_set=true,ratio_mask=tm.CHART_ELIGIBLE_MASK if all_on else 0,cost_only_set=true,cost_only=!all_on}
	} else {
		col,bit,ok := ra.usage_cell(id)
		if !ok {return}
		switch col {
		case 0: patch = {menu_set=true,menu_mask=s.menu_mask ~ bit}
		case 1:
			if (s.pie_mask ~ bit) & tm.CHART_ELIGIBLE_MASK == 0 {return}
			patch = {pie_set=true,pie_mask=s.pie_mask ~ bit}
		case 2:
			if bit == tm.BUDGET_BIT {
				on := s.ratio_mask & bit != 0 && !s.cost_only
				mask := s.ratio_mask &~ bit if on else s.ratio_mask | bit
				patch = {ratio_set=true,ratio_mask=mask,cost_only_set=true,cost_only=on}
			} else {
				patch = {ratio_set=true,ratio_mask=s.ratio_mask ~ bit}
			}
		}
	}
	gauge.panel_set_feedback(&c.panel,"")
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

read_usage :: proc(dir: p.FD,s: ^gauge.Settings) -> Load_Status {
	buf: [7]u8
	if st := read_record(dir,USAGE_FILE,buf[:]); st != .Loaded {return st}
	m: ra.Usage_Masks
	for &v,i in m {
		v = u32(buf[2*i]) | (u32(buf[2*i+1])<<8)
		if v &~ tm.CHART_ELIGIBLE_MASK != 0 {return .Invalid}
	}
	if m[0]&tm.BUDGET_BIT != 0 || m[1] == 0 || buf[6] > 1 {return .Invalid}
	s.menu_mask,s.pie_mask,s.ratio_mask,s.cost_only = m[0],m[1],m[2],buf[6] == 1
	return .Loaded
}

read_fetch_mask :: proc(dir: p.FD) -> u32 {
	fd := p.openat(dir, FETCH_FILE, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 { return 0 }
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK || !p.S_ISREG(st.st_mode) || st.st_size != 1 || st.st_uid != p.geteuid() { return 0 }
	buf: [1]u8
	if !read_full(fd, buf[:]) { return 0 }
	return u32(buf[0]) & (ra.FETCH_KIRO_BIT | ra.FETCH_MUSE_BIT)
}

save_fetch_mask :: proc(dir: p.FD, mask: u32) -> bool {
	buf := [1]u8{u8(mask & (ra.FETCH_KIRO_BIT | ra.FETCH_MUSE_BIT))}
	return write_setting(dir, FETCH_FILE, buf[:])
}

read_custom_cycle_hours :: proc(dir: p.FD) -> u32 {
	fd := p.openat(dir, CYCLE_FILE, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
	if fd < 0 { return 0 }
	defer p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK || !p.S_ISREG(st.st_mode) || st.st_size != 2 || st.st_uid != p.geteuid() { return 0 }
	buf: [2]u8
	if !read_full(fd, buf[:]) { return 0 }
	v := u32(buf[0]) | (u32(buf[1]) << 8)
	return v if v <= 720 else 0
}

save_custom_cycle_hours :: proc(dir: p.FD, hours: u32) -> bool {
	v := hours if hours <= 720 else 0
	buf := [2]u8{u8(v & 0xff), u8((v >> 8) & 0xff)}
	return write_setting(dir, CYCLE_FILE, buf[:])
}

// Provider skip bitmask: bit 0=claude, 1=codex, 2=gemini(agy), 3=kiro, 4=muse.
current_fetch_skip_mask :: proc(c: ^Ctx) -> u32 {
	skip: u32
	disabled_src := c.configured_mask &~ c.state.settings.enabled_mask
	if disabled_src & gauge.SRC_CLAUDE_BIT != 0 { skip |= 1 << 0 }
	if disabled_src & gauge.SRC_CODEX_BIT != 0  { skip |= 1 << 1 }
	if disabled_src & gauge.SRC_AGY_BIT != 0    { skip |= 1 << 2 }
	if c.fetch_disabled_mask & ra.FETCH_KIRO_BIT != 0 { skip |= 1 << 3 }
	if c.fetch_disabled_mask & ra.FETCH_MUSE_BIT != 0 { skip |= 1 << 4 }
	return skip
}

// Sync atomic provider skip mask to the background limits fetcher.
sync_fetch_skip_mask :: proc(c: ^Ctx) {
	sync.atomic_store(&c.limits_worker.fetch_skip_mask, current_fetch_skip_mask(c))
}
