#+test
#+build darwin
package main

import "core:mem"
import "core:testing"
import p "core:sys/posix"
import ra "../../resident_app"
import tm "../../tray_model"
import gauge ".."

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
	when dir != "" {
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
