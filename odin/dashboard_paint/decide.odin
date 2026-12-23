#+build darwin
package dashboard_paint

// Pure scalar admission decisions used directly by init, attach, submit and
// cleanup. Nothing here touches memory, pointers or Gekko. Each decision takes
// the facts established so far and returns the 1-based index of the first
// failing guard (0 when all pass) with its error. proofs/Verified.lean states
// the same ordered lists; package tests compare both.

import gp "../../vendor/gekko/scene_paint"

MAX_AXIS :: 16384

// ---- init -------------------------------------------------------------------

@(private)
Init_Facts :: struct {
	p_nil:      bool, // 1 Bad_Input
	live:       bool, // 2 Already_Initialized
	bad_config: bool, // 3 Bad_Input: invalid mode, negative limit, missing allocator
	count_over: bool, // 4 Capacity
}

@(private)
init_decide :: proc(f: Init_Facts) -> (guard: int, err: gp.Error) {
	switch {
	case f.p_nil:
		return 1, .Bad_Input
	case f.live:
		return 2, .Already_Initialized
	case f.bad_config:
		return 3, .Bad_Input
	case f.count_over:
		return 4, .Capacity
	}
	return 0, .None
}

// ---- attach -----------------------------------------------------------------

@(private)
Attach_Facts :: struct {
	nil_arg:    bool, // 1 Bad_Input: p or h nil
	not_ready:  bool, // 2 Not_Ready: dead or wrong mode
	occupied:   bool, // 3 Already_Initialized: association or occupied painter slot
	bad_host:   bool, // 4 Bad_Input: draw missing or Host.scene not zero
}

@(private)
attach_decide :: proc(f: Attach_Facts) -> (guard: int, err: gp.Error) {
	switch {
	case f.nil_arg:
		return 1, .Bad_Input
	case f.not_ready:
		return 2, .Not_Ready
	case f.occupied:
		return 3, .Already_Initialized
	case f.bad_host:
		return 4, .Bad_Input
	}
	return 0, .None
}

// ---- submit (draw and capture) ----------------------------------------------

@(private)
Submit_Facts :: struct {
	p_nil:         bool, // 1 Bad_Input
	state_bad:     bool, // 2 Not_Ready: zero state, wrong mode, unattached window painter
	s_nil:         bool, // 3 Bad_Input
	scene_bad:     bool, // 4 Not_Ready: closed, busy, different bound scene
	seq_exhausted: bool, // 5 Capacity
	geometry_bad:  bool, // 6 Bad_Input: invalid viewport or frame mismatch
	labels_over:   bool, // 7 Capacity
}

@(private)
submit_decide :: proc(f: Submit_Facts) -> (guard: int, err: gp.Error) {
	switch {
	case f.p_nil:
		return 1, .Bad_Input
	case f.state_bad:
		return 2, .Not_Ready
	case f.s_nil:
		return 3, .Bad_Input
	case f.scene_bad:
		return 4, .Not_Ready
	case f.seq_exhausted:
		return 5, .Capacity
	case f.geometry_bad:
		return 6, .Bad_Input
	case f.labels_over:
		return 7, .Capacity
	}
	return 0, .None
}

// ---- arithmetic -------------------------------------------------------------

// count * stride <= max(int), written without overflow. stride must be > 0.
@(private)
count_fits :: proc(count, stride: int) -> bool {
	return stride > 0 && count >= 0 && count <= max(int) / stride
}

// n <= capacity (inclusive budget).
@(private)
list_fits :: proc(n, capacity: int) -> bool {
	return n >= 0 && n <= capacity
}

// Logical axes in 1..MAX_AXIS, scale 1 or 2, both products within MAX_AXIS.
@(private)
viewport_ok :: proc(w, h, scale: i64) -> bool {
	if scale != 1 && scale != 2 {
		return false
	}
	if w < 1 || h < 1 || w > MAX_AXIS || h > MAX_AXIS {
		return false
	}
	return w * scale <= MAX_AXIS && h * scale <= MAX_AXIS
}

// Agreement of the window's metrics with the published viewport. The viewport
// carries the floored logical extent; the window may report a fractional logical
// extent (e.g. 539.5 at 2x) whose physical drawable is still integral. Scale and
// the drawable pixels must match exactly: pixels == metric extent * scale, and
// the floored logical extent must equal the viewport.
@(private)
metrics_match :: proc(w, h, scale: i64, mw, mh, ms: f64, pw, ph: int) -> bool {
	if ms != f64(scale) || !(mw >= 1) || !(mh >= 1) {
		return false
	}
	// mw, mh >= 1 here, so truncation is floor.
	if i64(mw) != w || i64(mh) != h {
		return false
	}
	if pw < 1 || pw > MAX_AXIS || ph < 1 || ph > MAX_AXIS {
		return false
	}
	return f64(pw) == mw * ms && f64(ph) == mh * ms
}

// ---- sequence ---------------------------------------------------------------

// Admission: the successor must exist. Success advances by exactly one.
@(private)
seq_exhausted :: proc(seq: u64) -> bool {
	return seq == max(u64)
}

@(private)
seq_next :: proc(seq: u64) -> u64 {
	return seq + 1
}

// ---- owner ------------------------------------------------------------------

// A scene address is admitted when none is bound yet or it is the bound one.
@(private)
owner_admits :: proc(has_bound: bool, bound, candidate: rawptr) -> bool {
	return !has_bound || bound == candidate
}
