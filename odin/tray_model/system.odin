package tray_model

import "core:sync"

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

// Static storage owns the artwork slices for the lifetime of the process.
@(private) sys_solid, sys_interior, sys_outline: [2][ART_N * ART_N]u8
@(private) sys_art: [2]Artwork
@(private) sys_once: sync.Once

@(private)
system_art_build :: proc() {
 for y in 0 ..< ART_N {
  for x in 0 ..< ART_N {
   cpu := x >= 9 && x < 27 && y >= 9 && y < 27
   for p in 0 ..< 3 {
    offset := 12 + 5*p
    cpu = cpu || ((x >= offset && x < offset+2) && ((y >= 4 && y < 9) || (y >= 27 && y < 32))) || ((y >= offset && y < offset+2) && ((x >= 4 && x < 9) || (x >= 27 && x < 32)))
   }
   memory := x >= 3 && x < 33 && y >= 10 && y < 24
   for p in 0 ..< 7 {memory = memory || (x >= 5+4*p && x < 7+4*p && y >= 24 && y < 29)}
   if cpu {sys_solid[0][y*ART_N+x] = 255}
   if memory {sys_solid[1][y*ART_N+x] = 255}
  }
 }
 for k in 0 ..< 2 {sys_art[k] = artwork_build(sys_solid[k][:], sys_interior[k][:], sys_outline[k][:])}
}

@(private)
system_art_init :: proc() {sync.once_do(&sys_once, system_art_build)}

@(private)
system_key :: proc(inp: ^Input, key: ^StripKey) {
 s := inp.system
 for k in 0 ..< 2 {
  icon := s.strip & (u8(1) << u8(2*k)) != 0
  value := s.strip & (u8(2) << u8(2*k)) != 0
  it := &key.system[k]
  it.show_icon = icon || value
  if !it.show_icon {continue}
  it.has_data = s.cpu_present if k == 0 else s.mem_present
  if it.has_data {
   if k == 0 {it.pct = s.cpu_pct} else {it.pct = u8((u128(s.mem_used)*100 + u128(s.mem_total)/2)/u128(s.mem_total))}
  }
  if value && it.has_data {
   p := Pool{buf=it.label[:], ok=true}
   pool_u128(&p, u128(it.pct)); pool_bytes(&p, "%")
   if p.ok {it.has_label = true; it.label_len = u8(p.n)}
  }
 }
}
