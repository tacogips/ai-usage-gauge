package usage_sources

// Pure decisions shared by the eventual file adapter and replay driver. Strings
// in CodexContext are borrowed; the owner must retain them across transitions.
Source :: enum { Claude, Codex, Antigravity }
Instant :: struct { secs: i64, nanos: u32 }

CheckpointDecision :: enum { Rescan, Reuse, Verify_Growth }
CheckpointInput :: struct {
	present, binding_matches, metadata_reliable, identity_matches: bool,
	complete, observed, size: u64,
	stamps_match: bool,
}

// I1: shrinking below observed, not just complete, invalidates a pending tail.
checkpoint_decision :: proc(x: CheckpointInput) -> CheckpointDecision {
	if !x.present || !x.binding_matches || !x.metadata_reliable || !x.identity_matches ||
	   x.complete > x.observed || x.size < x.observed {
		return .Rescan
	}
	if x.size == x.observed {
		if x.stamps_match { return .Reuse }
		return .Rescan
	}
	return .Verify_Growth
}

FrameState :: struct { length: u64, discarding: bool }
FrameAction :: enum { Append, Discard, Complete, Oversized }

// I2: length counts physical bytes, including CR, before LF. The caller owns
// the retained bytes and strips at most one trailing CR only on Complete.
frame_byte :: proc(state: ^FrameState, byte: u8, limit: u64) -> FrameAction {
	if byte == '\n' {
		oversized := state.discarding
		state^ = {}
		if oversized { return .Oversized }
		return .Complete
	}
	if state.discarding { return .Discard }
	if state.length >= limit {
		state.discarding = true
		return .Discard
	}
	state.length += 1
	return .Append
}

CodexContext :: struct { session, model, directory, effort: string }

// A changed nonempty session clears the turn, while metadata always replaces
// the directory. Strings remain borrowed from the caller.
codex_session_meta :: proc(ctx: ^CodexContext, id, directory: string) {
	if len(id) > 0 && id != ctx.session {
		ctx.session = id
		ctx.model = ""
		ctx.effort = ""
	}
	ctx.directory = directory
}

codex_turn :: proc(ctx: ^CodexContext, model, effort: string) {
	if len(model) > 0 {
		ctx.model = model
		ctx.effort = effort
	}
}

uncached_input :: proc(input, cached: u64) -> u64 {
	if cached >= input { return 0 }
	return input - cached
}

// A later traversal always replaces Codex and Antigravity; Claude uses time
// first, with later traversal breaking ties. Inputs are already the same key.
winner_replaced :: proc(source: Source, old, candidate: Instant) -> bool {
	if source != .Claude { return true }
	if candidate.secs != old.secs { return candidate.secs > old.secs }
	return candidate.nanos >= old.nanos
}
