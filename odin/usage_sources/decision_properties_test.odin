#+test
package usage_sources

import "core:testing"

// Independent reference: classify each complete physical line by its length.
// Exercise every split of a stream, including a pending oversized suffix.
@(test)
test_framing_all_poll_splits :: proc(t: ^testing.T) {
	stream := "ab\r\n1234\nx\nzz"
	for limit in u64(1)..=4 {
		for split in 0..=len(stream) {
			state: FrameState
			line_length: u64
			for part in 0..<2 {
				start, end := 0, split
				if part == 1 { start, end = split, len(stream) }
				for i in start..<end {
					b := stream[i]
					action := frame_byte(&state, b, limit)
					if b == '\n' {
						if line_length > limit {
							testing.expect_value(t, action, FrameAction.Oversized)
						} else {
							testing.expect_value(t, action, FrameAction.Complete)
						}
						line_length = 0
					} else {
						line_length += 1
						if line_length > limit {
							testing.expect_value(t, action, FrameAction.Discard)
						} else {
							testing.expect_value(t, action, FrameAction.Append)
						}
					}
				}
			}
			testing.expect_value(t, state.discarding, line_length > limit)
		}
	}
}

@(test)
test_checkpoint_small_exhaustive :: proc(t: ^testing.T) {
	for complete in u64(0)..=3 {
		for observed in u64(0)..=3 {
			for size in u64(0)..=3 {
				for bit in 0..=1 {
					stamps := bit == 1
					x := CheckpointInput{true, true, true, true, complete, observed, size, stamps}
					expected := CheckpointDecision.Rescan
					if complete <= observed && size >= observed {
						if size > observed { expected = .Verify_Growth } else if stamps { expected = .Reuse }
					}
					testing.expect_value(t, checkpoint_decision(x), expected)
				}
			}
		}
	}
}

// Every prerequisite is independently required, including when metadata
// otherwise indicates either unchanged content or growth.
@(test)
test_checkpoint_rejects_each_missing_prerequisite :: proc(t: ^testing.T) {
	for size in u64(8)..=9 {
		for missing in 0..<4 {
			x := CheckpointInput{true, true, true, true, 5, 8, size, true}
			switch missing {
			case 0: x.present = false
			case 1: x.binding_matches = false
			case 2: x.metadata_reliable = false
			case 3: x.identity_matches = false
			}
			testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Rescan)
		}
	}
}

// A local reduction followed by a global reduction must match a single
// traversal. Distinct time values include a tie and a backwards correction.
@(test)
test_winner_partition_equivalence :: proc(t: ^testing.T) {
	times := [?]Instant{{-1, 999_999_999}, {0, 0}, {0, 0}, {0, 1}}
	sources := [?]Source{.Claude, .Codex, .Antigravity}
	for source in sources {
		for a in 0..<len(times) {
			for b in 0..<len(times) {
				for c in 0..<len(times) {
					rows := [?]int{a, b, c}
					whole := 0
					for i in 1..<len(rows) {
						if winner_replaced(source, times[rows[whole]], times[rows[i]]) { whole = i }
					}
					for split in 1..<len(rows) {
						left := 0
						for i in 1..<split {
							if winner_replaced(source, times[rows[left]], times[rows[i]]) { left = i }
						}
						right := split
						for i in split+1..<len(rows) {
							if winner_replaced(source, times[rows[right]], times[rows[i]]) { right = i }
						}
						merged := left
						if winner_replaced(source, times[rows[left]], times[rows[right]]) { merged = right }
						testing.expect_value(t, merged, whole)
					}
				}
			}
		}
	}
}
