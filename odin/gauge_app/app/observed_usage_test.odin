#+build darwin
#+test
package main

import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"
import tm "../../tray_model"

// Opt in with a read-only rate-limits file. Report counts only. Compare each
// observed window to the opposite endpoint without changing the file.
OBSERVED_RATES :: #config(OBSERVED_RATES, "")
when OBSERVED_RATES != "" {
	@(test)
	observed_usage :: proc(t: ^testing.T) {check_observations(t)}
}

check_observations :: proc(t: ^testing.T) {
	c := make_ctx(t)
	defer free_ctx(c)
	c.cfg.rate_limits = OBSERVED_RATES
	c.cfg.limits_explicit = true
	b: Bank
	now := time.time_to_unix(time.now())
	c.cached_limits = limits_read(c)
	c.worker.fixed_now, c.worker.fixed_secs = true, now
	publish_limits(c,&b,now)
	if !testing.expect(t,b.snap.tray.response_present) {return}
	m := new(tm.Model)
	defer free(m)
	scratch,err := mem.make_aligned([]u8,tm.SCRATCH_BYTES,tm.SCRATCH_ALIGN)
	if !testing.expect(t,err == nil) {return}
	defer delete(scratch)
	testing.expect_value(t,tm.init(m,1),tm.Error.None)
	checked := 0
	for chart,index in ([11]int{0,0,1,1,2,2,3,4,4,0,1}) {
		item := &b.providers[chart]
		value := &item.weekly.remaining
		credit := false
		switch index {
		case 0,2,4,7: value = &item.five_hour.remaining
		case 6,9,10:
			if !item.credits.enabled {continue}
			value = &item.credits.used
			credit = true
		}
		if !value.present {
			if credit && item.credits.balance.present {
				mask := u32(1)<<tm.CHART_BITS[1+index]
				inp := tm.Input{now={secs=now},cycle={kind=.Daily},default_refresh=60,
					response_present=true,providers=b.providers[:],pie_mask=mask,ratio_mask=mask}
				e,_ := tm.update(m,&inp,scratch)
				v,ve := tm.view(m)
				if !testing.expect(t,e == .None && ve == .None && v.strip.w2 > 36 && v.strip.w1*2 == v.strip.w2) {return}
				checked += 1
			}
			continue
		}
		old := value.value
		inp := tm.Input{now={secs=now},cycle={kind=.Daily},default_refresh=60,
			response_present=true,providers=b.providers[:],pie_mask=u32(1)<<tm.CHART_BITS[1+index]}
		prev1,prev2: u64
		for sample,i in ([2]f64{old,100 if old < 50 else 0}) {
			value.value = sample
			e,changes := tm.update(m,&inp,scratch)
			if !testing.expect_value(t,e,tm.Error.None) {return}
			v,ve := tm.view(m)
			if !testing.expect(t,ve == .None && v.strip.w2 == 36 && v.strip.w1 == 18) {return}
			sum1,sum2: u64
			for a in v.strip.px1 {sum1 += u64(a)}
			for a in v.strip.px2 {sum2 += u64(a)}
			if i == 1 {
				increases := sample > old
				if credit {increases = sample < old}
				if !testing.expect(t,.StripKey in changes && sum1 != prev1 && sum2 != prev2 &&
					(sum1 > prev1) == increases && (sum2 > prev2) == increases) {return}
			}
			prev1,prev2 = sum1,sum2
		}
		value.value = old
		checked += 1
	}
	testing.expect(t,checked > 0)
	fmt.println("Verified observed usage at 1x and 2x for",checked,"of 11 windows")
}
