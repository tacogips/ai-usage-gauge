#+test
#+build darwin
package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import p "core:sys/posix"
import ra "../../resident_app"
import tm "../../tray_model"
import gauge ".."

@(test)
usage_dispatch_snapshot_projection :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c, {kind=.OpenSettings})
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_TAB})
	for id in ([5]u8{3, ra.USAGE_BUDGET_ICON, 3, ra.USAGE_BUDGET_ICON, ra.USAGE_BUDGET_PERCENT}) {
		apply_panel_key(c, {kind=.Pointer, usage_id=id})
		if !testing.expect(t, build_snapshot(c, 0, 1)) {return}
		tray := c.banks[0].snap.tray
		testing.expect_value(t, tray.pie_mask, c.state.settings.pie_mask)
		testing.expect_value(t, tray.ratio_mask, c.state.settings.ratio_mask)
		testing.expect_value(t, tray.menu_mask, c.state.settings.menu_mask)
		testing.expect_value(t, tray.cost_only, c.state.settings.cost_only)
	}
}

@(test)
usage_dispatch_rejects_empty_icon_mask :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	before := c.state.settings
	epoch := c.state.settings_epoch
	apply_intent(c, {kind = .SetPieMask, mask = 0})
	apply_intent(c, {kind = .SetPieMask, mask = ~tm.CHART_ELIGIBLE_MASK})
	testing.expect_value(t, usage_masks(c.state.settings), usage_masks(before))
	testing.expect_value(t, c.state.settings_epoch, epoch)
}

@(test)
usage_last_vendor_icon_is_preserved :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c,{kind=.OpenSettings})
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_TAB})
	for id in u8(2)..<u8(ra.USAGE_ALL) {
		col,bit,ok := ra.usage_cell(id)
		if ok && col == 1 {
			c.state.settings.pie_mask = bit
			before := usage_masks(c.state.settings)
			epoch := c.state.settings_epoch
			apply_panel_key(c,{kind=.Pointer,usage_id=id})
			testing.expect_value(t,usage_masks(c.state.settings),before)
			testing.expect_value(t,c.state.settings_epoch,epoch)
		}
	}
}

@(test)
usage_preferences :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c,{kind=.OpenSettings})
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_TAB})
	testing.expect(t,c.usage_open)
	epoch := c.state.settings_epoch
	for id in u8(2)..<u8(ra.USAGE_ALL) {
		before := usage_masks(c.state.settings)
		apply_panel_key(c,{kind=.Pointer,usage_id=id})
		col,bit,_ := ra.usage_cell(id)
		expected := before
		expected[col] ~= bit
		testing.expect_value(t,usage_masks(c.state.settings),expected)
	}
	testing.expect(t,c.state.settings_epoch == epoch && !c.state.busy)
	testing.expect(t,c.state.settings.menu_mask == 0 && c.state.settings.pie_mask == tm.CHART_ELIGIBLE_MASK)
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_ALL})
	testing.expect(t,c.state.settings.menu_mask == VENDORS)
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_NONE})
	testing.expect(t,c.state.settings.menu_mask == 0)
	dir :: #config(USAGE_STATE_DIR,"")
	if dir != "" {
		fd := p.open(cstring(dir),{.DIRECTORY,.CLOEXEC})
		if !testing.expect(t,fd >= 0) {return}
		defer p.close(fd)
		testing.expect(t,save_usage(fd,c.state.settings))
		restored := gauge.default_settings(0)
		read_usage(fd,&restored)
		testing.expect_value(t,usage_masks(restored),usage_masks(c.state.settings))
		testing.expect(t,write_setting(fd,USAGE_FILE,[]u8{255,255,0,0,0,0,1}))
		read_usage(fd,&restored)
		testing.expect_value(t,usage_masks(restored),usage_masks(c.state.settings))
	}
}

@(test)
vendor_usage_pixels :: proc(t: ^testing.T) {
	m := new(tm.Model)
	defer free(m)
	scratch,err := mem.make_aligned([]u8,tm.SCRATCH_BYTES,tm.SCRATCH_ALIGN)
	if !testing.expect(t,err == nil) {return}
	defer delete(scratch)
	testing.expect_value(t,tm.init(m,1),tm.Error.None)
	providers: [5]tm.Provider
	for &provider,i in providers {provider.key = tm.ProviderKey(i); provider.status = .Ok}
	for chart in 1..<tm.CHART_COUNT {
		inp := tm.Input{now={secs=1760000000},cycle={kind=.Daily},default_refresh=60,
			response_present=true,providers=providers[:],pie_mask=u32(1)<<tm.CHART_BITS[chart]}
		old1,old2: u64
		for used in ([2]f64{10,90}) {
			for &item in providers {
				item.weekly = {present=true,used={true,used},remaining={true,100-used}}
				item.five_hour = item.weekly
				item.credits = {present=true,enabled=true,used={true,used}}
			}
			e,changes := tm.update(m,&inp,scratch)
			if !testing.expect_value(t,e,tm.Error.None) {return}
			v,ve := tm.view(m)
			if !testing.expect(t,ve == .None && v.strip.w2 == 36 && v.strip.w1 == 18) {return}
			sum1,sum2: u64
			for a in v.strip.px1 {sum1 += u64(a)}
			for a in v.strip.px2 {sum2 += u64(a)}
			if used == 90 {
				testing.expectf(t,.StripKey in changes && sum1 > old1 && sum2 > old2,"chart %d: %d -> %d, %d -> %d",chart,old1,sum1,old2,sum2)
			}
			old1,old2 = sum1,sum2
		}
	}
}

@(test)
usage_budget_icon_journey :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c,{kind=.OpenSettings})
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_TAB})
	c.state.settings.pie_mask = tm.BUDGET_BIT
	before := usage_masks(c.state.settings)
	claude_icon :: u8(3)
	apply_panel_key(c,{kind=.Pointer,usage_id=claude_icon})
	_,claude,_ := ra.usage_cell(claude_icon)
	testing.expect_value(t,c.state.settings.pie_mask,tm.BUDGET_BIT|claude)
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_ICON})
	testing.expect_value(t,c.state.settings.pie_mask,claude)
	epoch := c.state.settings_epoch
	apply_panel_key(c,{kind=.Pointer,usage_id=claude_icon})
	testing.expect_value(t,c.state.settings.pie_mask,claude)
	testing.expect_value(t,c.state.settings_epoch,epoch)
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_ICON})
	testing.expect_value(t,c.state.settings.pie_mask,tm.BUDGET_BIT|claude)
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_PERCENT})
	testing.expect_value(t,c.state.settings.ratio_mask,before[2] ~ tm.BUDGET_BIT)
	testing.expect_value(t,c.state.settings.menu_mask,before[0])
}

@(test)
usage_budget_percent_after_tray_hide :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c,{kind=.OpenSettings})
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_TAB})
	c.state.settings.cost_only = true
	c.state.settings.ratio_mask &~= tm.BUDGET_BIT
	before := c.state.settings
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_PERCENT})
	testing.expect(t,c.state.settings.ratio_mask & tm.BUDGET_BIT != 0 && !c.state.settings.cost_only)
	testing.expect_value(t,c.state.settings.pie_mask,before.pie_mask)
	testing.expect_value(t,c.state.settings.menu_mask,before.menu_mask)
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_PERCENT})
	testing.expect(t,c.state.settings.ratio_mask & tm.BUDGET_BIT == 0 && c.state.settings.cost_only)
}

@(test)
usage_percent_can_be_empty_without_changing_icons_or_menu :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c,{kind=.OpenSettings})
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_TAB})
	c.state.settings.ratio_mask = tm.BUDGET_BIT
	c.state.settings.cost_only = false
	before := usage_masks(c.state.settings)
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_PERCENT})
	after := usage_masks(c.state.settings)
	testing.expect_value(t,after[2],u32(0))
	testing.expect_value(t,after[0],before[0])
	testing.expect_value(t,after[1],before[1])
}

@(test)
usage_failed_save_keeps_live_settings :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c,{kind=.OpenSettings})
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_TAB})
	before := c.state.settings
	c.has_lock = true
	c.state_fd = -1
	apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_PERCENT})
	c.has_lock = false
	testing.expect_value(t,usage_masks(c.state.settings),usage_masks(before))
	testing.expect_value(t,c.state.settings.cost_only,before.cost_only)
	testing.expect(t,c.panel.feedback_len > 0)
}

// Directed production dispatch coverage for the budget model's initial state.
@(test)
budget_replay_directed :: proc(t: ^testing.T) {
 c := make_ctx(t)
 defer free_ctx(c)
 apply_intent(c,{kind=.OpenSettings})
 apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_TAB})
 c.state.settings.pie_mask = tm.BUDGET_BIT
 c.state.settings.ratio_mask = tm.BUDGET_BIT
 c.state.settings.menu_mask = VENDORS
 c.state.settings.cost_only = false
 apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_ICON})
 testing.expect_value(t,c.state.settings.pie_mask,tm.BUDGET_BIT)
 testing.expect_value(t,c.state.settings.ratio_mask,tm.BUDGET_BIT)
 testing.expect_value(t,c.state.settings.menu_mask,VENDORS)
 testing.expect(t,!c.state.settings.cost_only)
 apply_panel_key(c,{kind=.Pointer,usage_id=ra.USAGE_BUDGET_PERCENT})
 testing.expect_value(t,c.state.settings.pie_mask,tm.BUDGET_BIT)
 testing.expect_value(t,c.state.settings.ratio_mask,u32(0))
 testing.expect_value(t,c.state.settings.menu_mask,VENDORS)
 testing.expect(t,c.state.settings.cost_only)
}

@(test)
usage_persist_restart_and_rollback :: proc(t: ^testing.T) {
	parent :: #config(USAGE_STATE_DIR, "")
	dir, err := os.make_directory_temp(parent, "gauge-usage-rollback-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(dir)
	dir_c := strings.clone_to_cstring(dir, context.temp_allocator)
	fd := p.open(dir_c, {.DIRECTORY, .CLOEXEC})
	if !testing.expect(t, fd >= 0) {return}
	defer p.close(fd)
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c, {kind=.OpenSettings})
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_TAB})
	c.state.settings.menu_mask = VENDORS
	c.state.settings.pie_mask = tm.BUDGET_BIT
	c.state.settings.ratio_mask = tm.BUDGET_BIT
	c.state.settings.cost_only = false
	if !testing.expect(t, save_usage(fd, c.state.settings)) {return}
	c.state_fd = fd
	c.has_lock = true
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
	restored := gauge.default_settings(0)
	read_usage(fd, &restored)
	testing.expect_value(t, usage_masks(restored), usage_masks(c.state.settings))
	apply_panel_key(c, {kind=.Pointer, usage_id=3})
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_PERCENT})
	// Persist and reload the sole vendor state, then restore Budget through
	// the same production dispatch path and reload that state too.
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
	_, claude, _ := ra.usage_cell(3)
	testing.expect_value(t, c.state.settings.pie_mask, claude)
	read_usage(fd, &restored)
	testing.expect_value(t, usage_masks(restored), usage_masks(c.state.settings))
	epoch := c.state.settings_epoch
	apply_panel_key(c, {kind=.Pointer, usage_id=3})
	testing.expect_value(t, c.state.settings_epoch, epoch)
	testing.expect_value(t, c.state.settings.pie_mask, claude)
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
	testing.expect_value(t, c.state.settings.pie_mask, claude | tm.BUDGET_BIT)
	saved := c.state.settings
	restarted := make_ctx(t)
	defer free_ctx(restarted)
	read_usage(fd, &restarted.state.settings)
	testing.expect_value(t, usage_masks(restarted.state.settings), usage_masks(saved))
	testing.expect_value(t, restarted.state.settings.cost_only, saved.cost_only)
	c.state_fd = -1
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_PERCENT})
	c.has_lock = false
	testing.expect_value(t, usage_masks(c.state.settings), usage_masks(saved))
	testing.expect_value(t, c.state.settings.cost_only, saved.cost_only)
	read_usage(fd, &restored)
	testing.expect_value(t, usage_masks(restored), usage_masks(saved))
	testing.expect_value(t, restored.cost_only, saved.cost_only)
	testing.expect(t, c.panel.feedback_len > 0)
}

// Compare a rectangular 2x region, including transparent pixels, across layouts.
usage_region_equal :: proc(a: []u8, aw, ax: int, b: []u8, bw, bx, width: int) -> bool {
	for y in 0..<36 {
		for x in 0..<width*4 {
			if a[(y*aw+ax)*4+x] != b[(y*bw+bx)*4+x] {return false}
		}
	}
	return true
}

@(test)
usage_projected_blocked_icon_pixels :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	defer bank_free(&c.banks[0], c.allocator)
	m := new(tm.Model)
	defer free(m)
	scratch, err := mem.make_aligned([]u8, tm.SCRATCH_BYTES, tm.SCRATCH_ALIGN)
	if !testing.expect(t, err == nil) {return}
	defer delete(scratch)
	if !testing.expect_value(t, tm.init(m, 1), tm.Error.None) {return}
	apply_intent(c, {kind=.OpenSettings})
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_TAB})
	apply_panel_key(c, {kind=.Pointer, usage_id=3})
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
	_, claude, _ := ra.usage_cell(3)
	if !testing.expect_value(t, c.state.settings.pie_mask, claude) {return}
	images: [3][]u8
	widths: [3]int
	defer for image in images {delete(image)}
	for stage in 0..<3 {
		if stage == 1 {
			epoch := c.state.settings_epoch
			apply_panel_key(c, {kind=.Pointer, usage_id=3})
			testing.expect_value(t, c.state.settings_epoch, epoch)
			testing.expect_value(t, c.state.settings.pie_mask, claude)
		} else if stage == 2 {
			apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
		}
		if !testing.expect(t, build_snapshot(c, 0, u64(stage + 1))) {return}
		inp := c.banks[0].snap.tray
		e, _ := tm.update(m, &inp, scratch)
		v, ve := tm.view(m)
		if !testing.expect(t, e == .None && ve == .None) {return}
		widths[stage] = int(v.strip.w2)
		images[stage] = make([]u8, len(v.strip.px2))
		copy(images[stage], v.strip.px2)
	}
	if !testing.expect(t, widths[0] > 0 && widths[0] == widths[1] && widths[2] > widths[1]) {return}
	testing.expect(t, usage_region_equal(images[0], widths[0], 0, images[1], widths[1], 0, widths[0]))
}

@(test)
dispatched_usage_pixels :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	m := new(tm.Model)
	defer free(m)
	scratch, err := mem.make_aligned([]u8, tm.SCRATCH_BYTES, tm.SCRATCH_ALIGN)
	if !testing.expect(t, err == nil) {return}
	defer delete(scratch)
	if !testing.expect_value(t, tm.init(m, 1), tm.Error.None) {return}
	parent :: #config(USAGE_STATE_DIR, "")
	dir, dir_err := os.make_directory_temp(parent, "gauge-ready-journey-*", context.temp_allocator)
	if !testing.expect(t, dir_err == nil) {return}
	defer os.remove_all(dir)
	fd := p.open(strings.clone_to_cstring(dir, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
	if !testing.expect(t, fd >= 0) {return}
	defer p.close(fd)
	fixture := `{"claude":{"observedAt":"1970-01-01T00:00:00Z","windows":[{"kind":"fiveHour","usedPercent":60}]}}`
	if !testing.expect(t, write_setting(fd, "limits.json", transmute([]u8)fixture)) {return}
	c.cfg.rate_limits = strings.concatenate({dir, "/limits.json"}, context.temp_allocator)
	c.cfg.limits_explicit = true
	c.state.status = .Ready
	c.state.has_projection = true
	proj := new(gauge.Projection)
	defer free(proj)
	proj.has_spend = true
	proj.spend = {mag=25, scale=1}
	c.state.last_projection = proj
	// The rate-limits file is read off the UI thread; seed the cache the
	// reader would publish, at the fixed clock the fixture was written for.
	c.worker.fixed_now, c.worker.fixed_secs = true, 0
	c.cached_limits = limits_read(c)
	c.state.settings.has_budget = true
	c.state.settings.budget_cents = 1000
	c.has_lock = true
	c.state_fd = fd
	defer bank_free(&c.banks[0], c.allocator)
	images: [7][]u8
	widths: [7]int
	defer for image in images {delete(image)}
	apply_intent(c, {kind=.OpenSettings})
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_TAB})
	for stage in 0..<7 {
		switch stage {
		case 1: apply_panel_key(c, {kind=.Pointer, usage_id=3})
		case 2: apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
		case 3:
			before := c.state.settings
			epoch := c.state.settings_epoch
			apply_panel_key(c, {kind=.Pointer, usage_id=3})
			testing.expect_value(t, usage_masks(c.state.settings), usage_masks(before))
			testing.expect_value(t, c.state.settings_epoch, epoch)
		case 4: apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
		case 5: apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_PERCENT})
		case 6:
			apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_PERCENT})
			restored := gauge.default_settings(0)
			read_usage(fd, &restored)
			testing.expect_value(t, usage_masks(restored), usage_masks(c.state.settings))
			testing.expect_value(t, restored.cost_only, c.state.settings.cost_only)
		}
		if !testing.expect(t, build_snapshot(c, 0, u64(stage+1))) {return}
		inp := c.banks[0].snap.tray
		if !testing.expect(t, c.banks[0].snap.content == .Ready && inp.response_present && inp.sample.present && inp.providers[0].five_hour.present) {return}
		e, _ := tm.update(m, &inp, scratch)
		v, ve := tm.view(m)
		if !testing.expect(t, e == .None && ve == .None) {return}
		widths[stage] = int(v.strip.w2)
		images[stage] = make([]u8, len(v.strip.px2))
		copy(images[stage], v.strip.px2)
	}
	if !testing.expect(t, widths[2] > 0 && widths[2] == widths[3] && widths[4] > widths[3] && widths[5] < widths[4] && widths[6] == widths[4]) {return}
	testing.expect(t, usage_region_equal(images[2], widths[2], 0, images[3], widths[3], 0, widths[2]))
	testing.expect(t, usage_region_equal(images[4], widths[4], 0, images[6], widths[6], 0, widths[4]))
	testing.expect(t, usage_region_equal(images[2], widths[2], widths[2]-36, images[4], widths[4], widths[4]-36, 36))
	testing.expect(t, usage_region_equal(images[4], widths[4], widths[4]-36, images[5], widths[5], widths[5]-36, 36))
	testing.expect_value(t, c.state.settings.menu_mask, VENDORS)

}

@(test)
budget_store_roundtrip :: proc(t: ^testing.T) {
	parent :: #config(USAGE_STATE_DIR, "")
	dir, err := os.make_directory_temp(parent, "gauge-usage-roundtrip-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(dir)
	dir_c := strings.clone_to_cstring(dir, context.temp_allocator)
	fd := p.open(dir_c, {.DIRECTORY, .CLOEXEC})
	if !testing.expect(t, fd >= 0) {return}
	c := make_ctx(t)
	defer free_ctx(c)
	apply_intent(c, {kind=.OpenSettings})
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_TAB})
	c.state.settings.pie_mask = tm.BUDGET_BIT
	c.state.settings.ratio_mask = tm.BUDGET_BIT
	c.state.settings.cost_only = false
	if !testing.expect(t, save_usage(fd, c.state.settings)) {p.close(fd); return}
	c.has_lock = true
	c.state_fd = fd
	apply_panel_key(c, {kind=.Pointer, usage_id=3})
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
	sole := c.state.settings
	_, claude, _ := ra.usage_cell(3)
	testing.expect_value(t, sole.pie_mask, claude)
	p.close(fd)
	fd = p.open(dir_c, {.DIRECTORY, .CLOEXEC})
	if !testing.expect(t, fd >= 0) {return}
	c.state_fd = fd
	restarted := make_ctx(t)
	defer free_ctx(restarted)
	read_usage(fd, &restarted.state.settings)
	testing.expect_value(t, usage_masks(restarted.state.settings), usage_masks(sole))
	testing.expect_value(t, restarted.state.settings.cost_only, sole.cost_only)
	// A rejected-write directory makes even an identical attempted save observable.
	c.state_fd = -1
	testing.expect(t, !save_usage(c.state_fd, sole))
	epoch := c.state.settings_epoch
	apply_panel_key(c, {kind=.Pointer, usage_id=3})
	testing.expect_value(t, c.state.settings_epoch, epoch)
	testing.expect_value(t, usage_masks(c.state.settings), usage_masks(sole))
	testing.expect_value(t, c.panel.feedback_len, u8(0))
	c.state_fd = fd
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
	both := c.state.settings
	p.close(fd)
	fd = p.open(dir_c, {.DIRECTORY, .CLOEXEC})
	if !testing.expect(t, fd >= 0) {return}
	defer p.close(fd)
	c.state_fd = fd
	read_usage(fd, &restarted.state.settings)
	testing.expect_value(t, usage_masks(restarted.state.settings), usage_masks(both))
	testing.expect_value(t, restarted.state.settings.cost_only, both.cost_only)
	apply_panel_key(c, {kind=.Pointer, usage_id=3})
	budget := c.state.settings
	c.state_fd = -1
	testing.expect(t, !save_usage(c.state_fd, budget))
	epoch = c.state.settings_epoch
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_ICON})
	testing.expect_value(t, c.state.settings_epoch, epoch)
	testing.expect_value(t, usage_masks(c.state.settings), usage_masks(budget))
	testing.expect_value(t, c.panel.feedback_len, u8(0))
	apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_BUDGET_PERCENT})
	testing.expect_value(t, usage_masks(c.state.settings), usage_masks(budget))
	testing.expect_value(t, c.state.settings.cost_only, budget.cost_only)
	testing.expect_value(t, c.state.settings_epoch, epoch)
	testing.expect(t, c.panel.feedback_len > 0)
	read_usage(fd, &restarted.state.settings)
	testing.expect_value(t, usage_masks(restarted.state.settings), usage_masks(budget))
	testing.expect_value(t, restarted.state.settings.cost_only, budget.cost_only)
	c.has_lock = false
}

@(test)
deferred_tray_rejects_stale_and_forged_changes :: proc(t: ^testing.T) {
 c := make_ctx(t)
 defer free_ctx(c)
 c.state.settings.pie_mask = tm.BUDGET_BIT | u32(1 << 2)
 before := c.state.settings
 bit := tm.BUDGET_BIT
 // The old model included bit 1; accepting its toggle would overwrite bit 2.
 stale := tm.Intent{kind = .SetPieMask, deferred_display = true, origin_mask = tm.BUDGET_BIT | u32(1 << 1), chart_bit = bit, mask = u32(1 << 1)}
 apply_intent(c, stale)
 testing.expect_value(t, c.state.settings.pie_mask, before.pie_mask)
 forged := tm.Intent{kind = .SetPieMask, deferred_display = true, origin_mask = before.pie_mask, chart_bit = bit, mask = 0}
 apply_intent(c, forged)
 testing.expect_value(t, c.state.settings.pie_mask, before.pie_mask)
}

@(test)
draft_keyboard_activation_requires_submitted_focus :: proc(t: ^testing.T) {
 c := make_ctx(t)
 defer free_ctx(c)
 apply_intent(c, {kind=.OpenSettings})
 c.panel.focus = .Sources
 before := c.state.settings_epoch
 // General controls sit between Sources and Apply in tab order.
 apply_panel_key(c, {kind=.Tab, submitted_draft_focus=.Sources})
 testing.expect_value(t, c.usage_focus, u8(ra.GENERAL_COST))
 for _ in 0..<3 {apply_panel_key(c, {kind=.Tab, submitted_draft_focus=.Sources})}
 testing.expect_value(t, c.usage_focus, u8(0))
 if !testing.expect(t, c.panel.focus == .Apply) {return}
 apply_panel_key(c, {kind=.Return, submitted_draft_focus=.Sources})
 testing.expect(t, c.state.settings_epoch == before, "unsubmitted Apply focus must not commit")
}

@(test)
draft_keyboard_activation_rejects_submitted_usage_tab :: proc(t: ^testing.T) {
 for activation in ([2]ra.Panel_Key_Kind{.Return, .Space}) {
  c := make_ctx(t)
  apply_intent(c, {kind=.OpenSettings})
  c.panel.focus = .Back
  c.usage_focus = ra.USAGE_TAB
  c.panel.budget_edited = true
  c.panel.budget_text[0] = '7'
  before := c.panel
  apply_panel_key(c, {kind=.Back_Tab, submitted_focus=ra.USAGE_TAB, submitted_draft_focus=.Back})
  apply_panel_key(c, {kind=activation, submitted_focus=ra.USAGE_TAB, submitted_draft_focus=.Back})
  testing.expect(t, c.panel.active, "queued activation must not close Settings")
  testing.expect(t, c.panel.budget_edited && c.panel.budget_text == before.budget_text, "unsaved draft must survive")
  free_ctx(c)
 }
}

@(test)
real_host_deferred_pie_proposal_reaches_app :: proc(t: ^testing.T) {
 parent :: #config(USAGE_STATE_DIR, "")
 dir, err := os.make_directory_temp(parent, "gauge-proposal-*", context.temp_allocator)
 if !testing.expect(t, err == nil) {return}
 fd := p.open(strings.clone_to_cstring(dir, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
 if !testing.expect(t, fd >= 0) {return}
 defer p.close(fd)
 c := make_ctx(t)
 defer free_ctx(c)
 defer free_banks(c)
 c.has_lock = true
 c.state_fd = fd
 // This journey starts after the resident host has completed startup.
 // Avoid starting an unrelated worker while draining the proposal queue.
 c.start_sent = true
 origin := tm.BUDGET_BIT | u32(1 << 1)
 c.state.settings.pie_mask = origin
 if !testing.expect(t, save_usage(fd, c.state.settings)) {return}
 // The live installed menu offers only Settings…: a real status-item action
 // reaches the app as OpenSettings; the preference itself is a Settings edit.
 if !testing.expect(t, ra.proposal_fixture(app_action, c)) {return}
 if !testing.expect(t, c.pending_n == 1 && c.pending[0].kind == .OpenSettings && !c.pending[0].deferred_display) {return}
 apply_intent(c, c.pending[0])
 c.pending_n = 0
 if !testing.expect(t, c.panel.active) {return}
 apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_TAB})
 apply_panel_key(c, {kind=.Pointer, usage_id=3})
 newer := c.state.settings
 if !testing.expect(t, newer.pie_mask != origin) {return}
 restored := gauge.default_settings(0)
 read_usage(fd, &restored)
 testing.expect_value(t, usage_masks(restored), usage_masks(newer))
 // The Settings edit is what the next republished snapshot carries.
 if !testing.expect(t, build_snapshot(c, 0, 1)) {return}
 testing.expect_value(t, c.banks[0].snap.tray.pie_mask, newer.pie_mask)
 // A failed save is rejected with state, file and snapshot unchanged.
 c.state_fd = -1
 apply_panel_key(c, {kind=.Pointer, usage_id=3})
 c.state_fd = fd
 testing.expect_value(t, c.state.settings.pie_mask, newer.pie_mask)
 testing.expect(t, c.panel.feedback_len > 0)
 read_usage(fd, &restored)
 testing.expect_value(t, restored.pie_mask, newer.pie_mask)
 if !testing.expect(t, build_snapshot(c, 0, 2)) {return}
 testing.expect_value(t, c.banks[0].snap.tray.pie_mask, newer.pie_mask)
 c.has_lock = false
}

@(test)
usage_back_requires_submitted_focus :: proc(t: ^testing.T) {
 for activation in ([2]ra.Panel_Key_Kind{.Return, .Space}) {
  c := make_ctx(t)
  apply_intent(c, {kind = .OpenSettings})
  c.usage_open = true
  c.usage_focus = ra.USAGE_BACK
  c.panel.budget_edited = true
  c.panel.budget_text[0] = '7'
  apply_panel_key(c, {kind = activation, usage_id = ra.USAGE_BACK, submitted_focus = ra.USAGE_TAB})
  testing.expect(t, c.panel.active && c.usage_open)
  testing.expect(t, c.panel.budget_edited && c.panel.budget_text[0] == '7')
  apply_panel_key(c, {kind = activation, usage_id = ra.USAGE_BACK, submitted_focus = ra.USAGE_BACK})
  testing.expect(t, !c.panel.active && !c.usage_open)
  free_ctx(c)
 }
}

@(test)
usage_tab_focus_resets_on_open_and_escape :: proc(t: ^testing.T) {
 c := make_ctx(t)
 defer free_ctx(c)
 c.usage_focus = ra.USAGE_TAB
 apply_intent(c, {kind = .OpenSettings})
 testing.expect(t, c.panel.active && c.usage_focus == 0)
 c.usage_focus = ra.USAGE_TAB
 apply_panel_key(c, {kind = .Escape})
 testing.expect(t, !c.panel.active && c.usage_focus == 0 && !c.usage_open)
 apply_intent(c, {kind = .OpenSettings})
 testing.expect(t, c.panel.active && c.usage_focus == 0 && c.panel.focus == .Budget)
 apply_panel_key(c, {kind = .Tab, submitted_draft_focus = .Budget})
 testing.expect(t, c.panel.focus == .Interval && c.usage_focus == 0)
}
