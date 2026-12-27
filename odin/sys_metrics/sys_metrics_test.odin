#+test
package sys_metrics
import "core:testing"

@(test)
cpu_edges :: proc(t: ^testing.T) {
 st: Delta_State
 r := Raw{cpu_ok=true, ncores=1, now_ns=INTERVAL_NS}
 r.cores[0].user = 0xffff_fffd
 testing.expect(t, !cpu_step(&st, &r).present)
 r.now_ns += INTERVAL_NS; r.cores[0].user = 4; r.cores[0].idle = 3
 c := cpu_step(&st, &r)
 testing.expect(t, c.present && c.busy == 700 && c.user == 700 && c.idle == 300)
 r.now_ns += INTERVAL_NS; r.cores[0].user -= 1
 testing.expect(t, !cpu_step(&st, &r).present)
 r.now_ns += INTERVAL_NS; r.cores[0].user += 1; r.cores[0].idle += 1
 testing.expect(t, cpu_step(&st, &r).busy == 500)
 r.now_ns += INTERVAL_NS
 testing.expect(t, !cpu_step(&st, &r).present)
 r.now_ns += INTERVAL_NS
 testing.expect(t, !cpu_step(&st, &r).present && st.has_prev)
 r.ncores = 2; r.now_ns += INTERVAL_NS
 testing.expect(t, !cpu_step(&st, &r).present && st.ncores == 2)
 r.ncores = 129
 testing.expect(t, !cpu_step(&st, &r).present && !st.has_prev)
 r.ncores = 1; r.cpu_ok = false
 testing.expect(t, !cpu_step(&st, &r).present && !st.has_prev)
 r.cpu_ok = true; _ = cpu_step(&st, &r)
 r.now_ns += 2_600_000_000; r.cores[0].user += 1
 testing.expect(t, !cpu_step(&st, &r).present)
 r.now_ns += MAX_DELTA_GAP_NS; r.cores[0].user += 1
 testing.expect(t, cpu_step(&st, &r).present)
 prev, count, time := st.prev, st.ncores, st.prev_ns
 cpu_reset(&st)
 testing.expect(t, !st.has_prev && st.prev == prev && st.ncores == count && st.prev_ns == time)
 r.now_ns += INTERVAL_NS; r.cores[0].user += 1
 testing.expect(t, !cpu_step(&st, &r).present)
 r.now_ns += INTERVAL_NS; r.cores[0].nice += 6; r.cores[0].idle += 4
 c = cpu_step(&st, &r)
 testing.expect(t, c.present && c.busy == 600 && c.nice == 600 && c.user == 0 && c.system == 0 && c.idle == 400)
 r.ncores = 2; r.now_ns += INTERVAL_NS; _ = cpu_step(&st, &r)
 r.now_ns += INTERVAL_NS; r.cores[1].user += 3; r.cores[1].idle += 7
 c = cpu_step(&st, &r)
 testing.expect(t, c.present && !c.core_present[0] && c.core_present[1] && c.core[1] == 300 && c.busy == 300)
}
@(test)
rounding :: proc(t: ^testing.T) {
 testing.expect(t, permille(1,2000)==1 && permille(1,2001)==0 && permille(3,2000)==2 && permille(max(u64),max(u64))==1000)
}
@(test)
memory_edges :: proc(t: ^testing.T) {
 r := Raw{vm_ok=true, mem_ok=true, page_size=4096, mem_total=32768, vm=Vm_Pages{internal=3, purgeable=4, external=2, wire=1, compressor=2}, swap_ok=true}
 m := mem_build(&r)
 testing.expect(t, m.present && m.app==0 && m.used==12288 && m.available+m.used==m.total && m.cached==24576 && m.swap_present)
 r.swap_used=2; r.swap_total=1; m=mem_build(&r)
 testing.expect(t, m.present && !m.swap_present && m.swap_used==0 && m.swap_total==0)
 r.vm.internal=10; m=mem_build(&r)
 testing.expect(t, m.present && m.used==m.total && m.used+m.available==m.total)
 r.vm.active=max(u64); testing.expect(t, !mem_build(&r).present)
 r.vm.active=0; r.mem_total=MEM_MAX+1; testing.expect(t, !mem_build(&r).present)
 r.mem_total=1; r.vm_ok=false; testing.expect(t, !mem_build(&r).present)
}
@(test)
history_edges :: proc(t: ^testing.T) {
 h: History
 for i in 1..=200 {
  now := i64(i)*INTERVAL_NS
  for j in 0..<int(h.count) { p:=history_at(&h,j); if now-p.at_ns < WINDOW_NS { testing.expect(t, now-p.at_ns >= 0) } }
  history_record(&h, Point{at_ns=now})
  expected := min(i,60)
  testing.expect(t, int(h.count)==expected && history_at(&h,0).at_ns==i64(i-expected+1)*INTERVAL_NS)
 }
 h = {}
 history_record(&h, Point{at_ns=INTERVAL_NS}); history_record(&h, Point{at_ns=2*INTERVAL_NS}); history_record(&h, Point{at_ns=5*INTERVAL_NS})
 testing.expect(t, h.count==3 && history_at(&h,2).at_ns==5*INTERVAL_NS)
 c: Cpu; m: Mem
 f:=frame_build(1,5*INTERVAL_NS,&c,&m,&h)
 history_record(&h, Point{at_ns=125*INTERVAL_NS})
 testing.expect(t, h.count==1 && f.history.count==3 && history_at(&f.history,0).at_ns==INTERVAL_NS)
 p:=point_of(7,&c,&m); testing.expect(t, p.at_ns==7 && !p.cpu_present && !p.mem_present)
}
