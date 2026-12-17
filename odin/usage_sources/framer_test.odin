#+test
package usage_sources

import "core:testing"

@(test)
test_buffered_framer_resume_and_sample :: proc(t: ^testing.T) {
 storage: [3]u8
 f := LineFramer{buffer = storage[:]}
 first := [3]u8{'a', 'b', '\r'}
 for b in first {
  action, _ := framer_byte(&f, b)
  testing.expect_value(t, action, FrameAction.Append)
 }
 action, row := framer_byte(&f, '\n')
 testing.expect_value(t, action, FrameAction.Complete)
 testing.expect_value(t, string(row), "ab")
 oversized := [5]u8{'1', '2', '3', '4', '5'}
 for b in oversized { framer_byte(&f, b) }
 testing.expect(t, f.state.discarding)
 action, _ = framer_byte(&f, '\n')
 testing.expect_value(t, action, FrameAction.Oversized)
 framer_byte(&f, 'z')
 action, row = framer_byte(&f, '\n')
 testing.expect_value(t, action, FrameAction.Complete)
 testing.expect_value(t, string(row), "z")
 sample: [256]u8
 n := framer_sample(&f, sample[:])
 testing.expect_value(t, string(sample[:n]), "ab\r\n12345\nz\n")
}

@(test)
test_buffered_framer_sample_wrap :: proc(t: ^testing.T) {
 storage: [1]u8
 f := LineFramer{buffer = storage[:]}
 for i in 0..<300 { framer_byte(&f, u8(i % 251)) }
 sample: [256]u8
 n := framer_sample(&f, sample[:])
 testing.expect_value(t, n, 256)
 for i in 0..<n { testing.expect_value(t, sample[i], u8((i+44) % 251)) }
}

// A resumed oversized row must retain bytes before the row as well as its
// discarded suffix, so the next complete boundary needs no file reread.
@(test)
test_discard_resume_preserves_boundary_sample :: proc(t: ^testing.T) {
 storage: [3]u8
 f := LineFramer{buffer = storage[:]}
 history: [300]u8
 for i in 0..<len(history) {
  history[i] = 'a'
  framer_byte(&f, history[i])
 }
 testing.expect(t, f.state.discarding)
 framer_byte(&f, 'b')
 framer_byte(&f, '\n')
 sample: [256]u8
 n := framer_sample(&f, sample[:])
 testing.expect_value(t, n, 256)
 for i in 0..<254 { testing.expect_value(t, sample[i], u8('a')) }
 testing.expect_value(t, sample[254], u8('b'))
 testing.expect_value(t, sample[255], u8('\n'))
}

// Physical limits include CR; empty records remain valid even at limit zero.
@(test)
test_buffered_framer_boundaries :: proc(t: ^testing.T) {
 empty: [0]u8
 f := LineFramer{buffer = empty[:]}
 action, row := framer_byte(&f, '\n')
 testing.expect_value(t, action, FrameAction.Complete)
 testing.expect_value(t, len(row), 0)
 action, _ = framer_byte(&f, 'x')
 testing.expect_value(t, action, FrameAction.Discard)
 action, _ = framer_byte(&f, '\n')
 testing.expect_value(t, action, FrameAction.Oversized)
 action, row = framer_byte(&f, '\n')
 testing.expect_value(t, action, FrameAction.Complete)
 testing.expect_value(t, len(row), 0)

 storage: [2]u8
 g := LineFramer{buffer = storage[:]}
 framer_byte(&g, '\r')
 framer_byte(&g, '\r')
 action, row = framer_byte(&g, '\n')
 testing.expect_value(t, action, FrameAction.Complete)
 testing.expect_value(t, string(row), "\r")
 framer_byte(&g, 'a')
 framer_byte(&g, 'b')
 framer_byte(&g, '\r')
 action, _ = framer_byte(&g, '\n')
 testing.expect_value(t, action, FrameAction.Oversized)
 sample: [3]u8
 n := framer_sample(&g, sample[:])
 testing.expect_value(t, n, 3)
 testing.expect_value(t, string(sample[:]), "b\r\n")
}

// Compare the exposed trailing sample with a separate linear byte history at
// every wrap position and for shorter caller buffers, including empty output.
@(test)
test_buffered_framer_sample_all_lengths :: proc(t: ^testing.T) {
 storage: [4]u8
 f := LineFramer{buffer = storage[:]}
 history: [520]u8
 for i in 0..<len(history) {
  history[i] = u8((i * 37) % 256)
  framer_byte(&f, history[i])
  for capacity in 0..=256 {
   output: [256]u8
   n := framer_sample(&f, output[:capacity])
   expected := min(i + 1, capacity)
   testing.expect_value(t, n, expected)
   for j in 0..<expected {
    testing.expect_value(t, output[j], history[i + 1 - expected + j])
   }
  }
 }
}
