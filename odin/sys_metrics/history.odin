package sys_metrics

history_expire :: proc(h: ^History, now_ns: i64) {
 for h.count > 0 && i128(now_ns)-i128(h.points[h.head].at_ns) >= i128(WINDOW_NS) {
  h.head = u8((int(h.head)+1)%HISTORY)
  h.count -= 1
 }
}
history_record :: proc(h: ^History, p: Point) {
 history_expire(h, p.at_ns)
 if h.count == HISTORY { h.head = u8((int(h.head)+1)%HISTORY); h.count -= 1 }
 h.points[(int(h.head)+int(h.count))%HISTORY] = p
 h.count += 1
}
history_at :: proc(h: ^History, i: int) -> Point {
 assert(i >= 0 && i < int(h.count))
 return h.points[(int(h.head)+i)%HISTORY]
}
point_of :: proc(now_ns: i64, cpu: ^Cpu, mem: ^Mem) -> Point {
 return Point{at_ns = now_ns, cpu_present = cpu.present, busy = cpu.busy, user = cpu.user, system = cpu.system, nice = cpu.nice, idle = cpu.idle, mem_present = mem.present, mem_used = mem.used, mem_total = mem.total}
}
frame_build :: proc(seq: u64, now_ns: i64, cpu: ^Cpu, mem: ^Mem, h: ^History) -> Frame {
 return Frame{seq = seq, now_ns = now_ns, cpu = cpu^, mem = mem^, history = h^}
}
