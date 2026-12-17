#+test
package usage_sources

import "core:testing"

@(test)
test_checkpoint_pending_shrink :: proc(t: ^testing.T) {
	x := CheckpointInput{true, true, true, true, 10, 15, 14, true}
	testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Rescan)
	x.size = 15
	testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Reuse)
	x.stamps_match = false
	testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Rescan)
	x.size = 16
	testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Verify_Growth)
	x.complete = 16
	testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Rescan)
}

@(test)
test_frame_discard_recovery :: proc(t: ^testing.T) {
	s: FrameState
	testing.expect_value(t, frame_byte(&s, 'a', 2), FrameAction.Append)
	testing.expect_value(t, frame_byte(&s, '\r', 2), FrameAction.Append)
	testing.expect_value(t, frame_byte(&s, '\n', 2), FrameAction.Complete)
	testing.expect_value(t, frame_byte(&s, 'a', 1), FrameAction.Append)
	testing.expect_value(t, frame_byte(&s, 'b', 1), FrameAction.Discard)
	testing.expect_value(t, frame_byte(&s, 'c', 1), FrameAction.Discard)
	testing.expect_value(t, frame_byte(&s, '\n', 1), FrameAction.Oversized)
	testing.expect_value(t, frame_byte(&s, 'd', 1), FrameAction.Append)
	testing.expect_value(t, frame_byte(&s, '\n', 1), FrameAction.Complete)
}

@(test)
test_context_and_winners :: proc(t: ^testing.T) {
	c := CodexContext{session = "s", model = "m", directory = "/a", effort = "high"}
	codex_session_meta(&c, "s", "")
	testing.expect_value(t, c.model, "m")
	testing.expect_value(t, c.directory, "")
	codex_session_meta(&c, "other", "/b")
	testing.expect_value(t, c.model, "")
	testing.expect_value(t, c.effort, "")
	codex_turn(&c, "m2", "low")
	codex_turn(&c, "", "high")
	testing.expect_value(t, c.effort, "low")
	testing.expect_value(t, uncached_input(2, 3), u64(0))
	testing.expect_value(t, uncached_input(10, 3), u64(7))
	testing.expect(t, !winner_replaced(.Claude, {1, 1}, {1, 0}))
	testing.expect(t, winner_replaced(.Claude, {1, 1}, {1, 1}))
	testing.expect(t, winner_replaced(.Codex, {1, 1}, {0, 0}))
}

@(test)
test_checkpoint_invalidation_matrix :: proc(t: ^testing.T) {
	base := CheckpointInput{true, true, true, true, 4, 5, 5, true}
	for i in 0..<4 {
		x := base
		switch i {
		case 0: x.present = false
		case 1: x.binding_matches = false
		case 2: x.metadata_reliable = false
		case 3: x.identity_matches = false
		}
		testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Rescan)
		x.size = 6
		testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Rescan)
	}
	x := base
	x.complete = 6
	testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Rescan)
	x = base
	x.size = 4
	testing.expect_value(t, checkpoint_decision(x), CheckpointDecision.Rescan)
}

@(test)
test_frame_zero_limit_and_recovery :: proc(t: ^testing.T) {
	s: FrameState
	testing.expect_value(t, frame_byte(&s, '\n', 0), FrameAction.Complete)
	testing.expect_value(t, frame_byte(&s, 'x', 0), FrameAction.Discard)
	testing.expect(t, s.discarding)
	testing.expect_value(t, frame_byte(&s, '\n', 0), FrameAction.Oversized)
	testing.expect(t, !s.discarding && s.length == 0)
	testing.expect_value(t, frame_byte(&s, '\n', 0), FrameAction.Complete)
}

@(test)
test_session_and_counter_boundaries :: proc(t: ^testing.T) {
	c := CodexContext{session = "s", model = "model", directory = "/old", effort = "high"}
	codex_session_meta(&c, "", "/new")
	testing.expect_value(t, c.session, "s")
	testing.expect_value(t, c.model, "model")
	testing.expect_value(t, c.directory, "/new")
	codex_session_meta(&c, "new", "")
	testing.expect_value(t, c.session, "new")
	testing.expect_value(t, c.model, "")
	testing.expect_value(t, c.effort, "")
	max := ~u64(0)
	testing.expect_value(t, uncached_input(max, 0), max)
	testing.expect_value(t, uncached_input(max, max), u64(0))
	testing.expect_value(t, uncached_input(0, max), u64(0))
	testing.expect(t, winner_replaced(.Antigravity, {10, 0}, {-10, 0}))
	testing.expect(t, winner_replaced(.Claude, {-1, 999_999_999}, {0, 0}))
}
