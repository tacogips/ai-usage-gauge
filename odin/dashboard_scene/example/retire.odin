package main

// Deferred release of text sprites that a submitted frame may still read.
// A sprite encoded into a frame stays alive until the window reports every
// submission settled (window.gpu_snapshot(w).settled), or at close after the
// window drained. Reclaiming is decided by the caller-supplied `settled` flag so
// unsettled, settled and close sequences are testable without a window.

import text "../../../vendor/gekko/text"

// Bound on retained sprites; beyond it the host coalesces redraws.
MAX_RETIRED :: 1 << 16

Retire :: struct {
	pending: [dynamic]^text.Sprite,
	release: proc(s: ^text.Sprite), // frees the sprite and its heap record
}

default_release :: proc(s: ^text.Sprite) {
	text.sprite_destroy(s)
	free(s)
}

retire_init :: proc(r: ^Retire, release: proc(s: ^text.Sprite) = default_release) {
	r^ = {}
	r.release = release
}

// Reserve room for `n` more sprites before any are encoded. False when the
// bound would be exceeded or allocation fails; nothing changes then.
retire_reserve :: proc(r: ^Retire, n: int) -> bool {
	if n < 0 || len(r.pending) + n > MAX_RETIRED {
		return false
	}
	return reserve(&r.pending, len(r.pending) + n) == nil
}

// Move a sprite into retirement. Capacity must have been reserved first.
retire_add :: proc(r: ^Retire, s: ^text.Sprite) -> bool {
	if len(r.pending) >= cap(r.pending) {
		return false
	}
	append(&r.pending, s)
	return true
}

// Release everything when the GPU is settled; returns how many were released.
retire_reclaim :: proc(r: ^Retire, settled: bool) -> int {
	if !settled {
		return 0
	}
	n := len(r.pending)
	for s in r.pending {
		r.release(s)
	}
	clear(&r.pending)
	return n
}

// Unconditional release after the window drained.
retire_close :: proc(r: ^Retire) -> int {
	n := retire_reclaim(r, true)
	delete(r.pending)
	r.pending = nil
	return n
}
