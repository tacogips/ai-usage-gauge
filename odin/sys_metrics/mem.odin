package sys_metrics

mem_build :: proc(raw: ^Raw) -> Mem {
 if !raw.vm_ok || !raw.mem_ok || raw.page_size == 0 || raw.mem_total == 0 || raw.mem_total > MEM_MAX { return {} }
 v := raw.vm
 pages := [6]u64{v.active, v.wire, v.purgeable, v.compressor, v.external, v.internal}
 bytes: [6]u64
 for p, i in pages {
  n := u128(p)*u128(raw.page_size)
  if n > u128(max(u64)) { return {} }
  bytes[i] = u64(n)
 }
 active, wired, purgeable, compressed, external, internal := bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]
 app := internal - min(internal, purgeable)
 cached := u128(external)+u128(purgeable)
 used := u128(app)+u128(wired)+u128(compressed)
 if cached > u128(max(u64)) || used > u128(max(u64)) { return {} }
 m := Mem{present = true, total = raw.mem_total, app = app, active = active, wired = wired, compressed = compressed, cached = u64(cached)}
 m.used = min(raw.mem_total, u64(used))
 m.available = m.total-m.used
 if raw.swap_ok && raw.swap_used <= raw.swap_total && raw.swap_total <= MEM_MAX {
  m.swap_present = true
  m.swap_used = raw.swap_used
  m.swap_total = raw.swap_total
 }
 return m
}
