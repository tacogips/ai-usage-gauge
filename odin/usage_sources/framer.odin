package usage_sources

import "core:bytes"

// The caller provides a buffer of exactly the configured physical line limit.
// A completed row borrows that buffer until the next call. Discarded rows
// retain no line bytes; the rolling sample includes bytes preceding the row.
@(private)
LineFramer :: struct {
 state: FrameState,
 buffer: []u8,
 sample: [256]u8,
 sample_count: int,
 sample_next: int,
}

@(private)
framer_byte :: proc(f: ^LineFramer, byte: u8) -> (FrameAction, []u8) {
 f.sample[f.sample_next] = byte
 f.sample_next = (f.sample_next + 1) % len(f.sample)
 if f.sample_count < len(f.sample) { f.sample_count += 1 }
 old_length := f.state.length
 action := frame_byte(&f.state, byte, u64(len(f.buffer)))
 switch action {
 case .Append:
  f.buffer[int(old_length)] = byte
 case .Complete:
  n := int(old_length)
  if n > 0 && f.buffer[n-1] == '\r' { n -= 1 }
  return action, f.buffer[:n]
 case .Discard, .Oversized:
 }
 return action, nil
}

// Copy the trailing sample in file order, without exposing ring storage.
@(private)
framer_sample :: proc(f: ^LineFramer, out: []u8) -> int {
 n := min(f.sample_count, len(out))
 start := (f.sample_next - n + len(f.sample)) % len(f.sample)
 for i in 0..<n { out[i] = f.sample[(start+i) % len(f.sample)] }
 return n
}

// Bulk twin of framer_byte for a newline-free run. Consumes the longest prefix
// of data that contains no LF and cannot cross the physical limit (or, while
// discarding, the whole LF-free run), copying it and updating the rolling
// sample in one step. The result is byte-for-byte identical to feeding the
// same prefix through framer_byte. The caller feeds the next byte (LF or the
// byte that crosses the limit) through framer_byte.
@(private)
framer_span :: proc(f: ^LineFramer, data: []u8) -> int {
 k := len(data)
 if nl := bytes.index_byte(data, '\n'); nl >= 0 { k = nl }
 if !f.state.discarding {
  room := int(u64(len(f.buffer)) - min(f.state.length, u64(len(f.buffer))))
  if k > room { k = room }
  copy(f.buffer[int(f.state.length):], data[:k])
  f.state.length += u64(k)
 }
 if k == 0 { return 0 }
 tail := data[:k]
 if k > len(f.sample) { tail = data[k-len(f.sample):k] }
 for c in tail {
  f.sample[f.sample_next] = c
  f.sample_next = (f.sample_next + 1) % len(f.sample)
 }
 f.sample_count = min(f.sample_count + k, len(f.sample))
 return k
}
