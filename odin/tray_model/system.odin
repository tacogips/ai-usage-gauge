package tray_model

// Absent payloads are ignored; display masks are always checked.
system_input_valid :: proc(s: System_Input) -> bool {
 if s.strip &~ SYSTEM_STRIP_MASK != 0 || s.rows &~ SYSTEM_ROWS_MASK != 0 {return false}
 if s.cpu_present && (s.cpu_pct > 100 || s.cpu_user_pct > 100 || s.cpu_system_pct > 100 || s.cpu_idle_pct > 100) {return false}
 if s.mem_present && (s.mem_total == 0 || s.mem_total > SYSTEM_MEM_MAX || s.mem_used > s.mem_total) {return false}
 if s.swap_present && (s.swap_total > SYSTEM_MEM_MAX || s.swap_used > s.swap_total) {return false}
 return true
}

@(private)
SYSTEM_LABEL_MAX :: 128

@(private)
system_gb :: proc(p: ^Pool, bytes: u64) {
 tenths := (u128(bytes)*10 + (u128(1)<<29)) >> 30
 pool_u128(p, tenths / 10)
 pool_bytes(p, ".")
 pool_u128(p, tenths % 10)
}

@(private)
add_system_rows :: proc(b: ^Builder, inp: ^Input) {
 s := inp.system
 if s.rows == 0 {return}
 add_entry(b, "sep_system", "", .Separator, false, false, Meta{})
 for k in 0..<2 {
  if s.rows & (u8(1)<<u8(k)) == 0 {continue}
  buf: [SYSTEM_LABEL_MAX]u8
  p := Pool{buf=buf[:], ok=true}
  if k == 0 {
   pool_bytes(&p, "CPU")
   if !s.cpu_present {pool_bytes(&p, " —")} else {
    pool_bytes(&p, " "); pool_u128(&p, u128(s.cpu_pct)); pool_bytes(&p, "%  ·  user ")
    pool_u128(&p, u128(s.cpu_user_pct)); pool_bytes(&p, "%  sys ")
    pool_u128(&p, u128(s.cpu_system_pct)); pool_bytes(&p, "%  idle ")
    pool_u128(&p, u128(s.cpu_idle_pct)); pool_bytes(&p, "%")
   }
  } else {
   pool_bytes(&p, "Memory")
   if !s.mem_present {pool_bytes(&p, " —")} else {
    pool_bytes(&p, " "); system_gb(&p, s.mem_used); pool_bytes(&p, " / "); system_gb(&p, s.mem_total)
    pool_bytes(&p, " GB ("); pool_u128(&p, (u128(s.mem_used)*100+u128(s.mem_total)/2)/u128(s.mem_total)); pool_bytes(&p, "%)  ·  swap ")
    if s.swap_present {system_gb(&p, s.swap_used); pool_bytes(&p, " / "); system_gb(&p, s.swap_total); pool_bytes(&p, " GB")} else {pool_bytes(&p, "n/a")}
   }
  }
  if !p.ok {b.ok = false; return}
  mark := b.p.n
  pool_bytes(&b.p, string(buf[:p.n]))
  label := pool_str(&b.p, mark)
  if k == 0 {add_entry(b, "system_cpu", label, .Text, false, false, Meta{comp=.Vendor})} else {add_entry(b, "system_mem", label, .Text, false, false, Meta{comp=.Vendor})}
 }
}
