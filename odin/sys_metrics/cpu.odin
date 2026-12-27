package sys_metrics

permille :: proc(x, total: u64) -> u16 {
 assert(total > 0 && x <= total)
 return u16((u128(2000)*u128(x)+u128(total))/(u128(2)*u128(total)))
}

cpu_reset :: proc(st: ^Delta_State) { st.has_prev = false }

@(private)
cpu_baseline :: proc(st: ^Delta_State, raw: ^Raw) {
 st.prev = raw.cores
 st.prev_ns = raw.now_ns
 st.ncores = raw.ncores
 st.has_prev = true
}

cpu_step :: proc(st: ^Delta_State, raw: ^Raw) -> Cpu {
 result: Cpu
 if !raw.cpu_ok || raw.ncores == 0 || raw.ncores > MAX_CORES {
  st.has_prev = false
  return result
 }
 if !st.has_prev || raw.ncores != st.ncores || (i128(raw.now_ns)-i128(st.prev_ns)) > i128(MAX_DELTA_GAP_NS) {
  cpu_baseline(st, raw)
  return result
 }
 sums: [4]u64
 for k in 0..<int(raw.ncores) {
  c, p := raw.cores[k], st.prev[k]
  d := [4]u32{c.user - p.user, c.system - p.system, c.nice - p.nice, c.idle - p.idle}
  for v in d { if v > WRAP_GUARD { cpu_baseline(st, raw); return Cpu{} } }
  busy := u64(d[0])+u64(d[1])+u64(d[2])
  total := busy+u64(d[3])
  if total > 0 {
   result.core_present[k] = true
   result.core[k] = permille(busy, total)
   for j in 0..<4 { sums[j] += u64(d[j]) }
  }
 }
 cpu_baseline(st, raw)
 busy := sums[0]+sums[1]+sums[2]
 total := busy+sums[3]
 if total == 0 { return result }
 result.present = true
 result.ncores = u16(raw.ncores)
 result.busy = permille(busy, total)
 result.user = permille(sums[0], total)
 result.system = permille(sums[1], total)
 result.nice = permille(sums[2], total)
 result.idle = permille(sums[3], total)
 return result
}
