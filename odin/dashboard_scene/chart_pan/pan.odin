package chart_pan

// Coordinates and offsets use 1/256 pt. The dashboard admits bounded
// wheel deltas and pointer coordinates before entering this reducer.
State :: struct {
	held: bool,
	last, edge: i64,
}

Action :: enum {Down, Drag, Up, Cancel, Wheel}

step :: proc(s: ^State, pos, limit_in: i64, op: Action, x: i64, y: i64 = 0, shift := false) -> (next, period: i64) {
	limit := max(limit_in, 0)
	switch op {
	case .Down:
		s^ = {held=true,last=x}
	case .Drag:
		if !s.held {return pos,0}
		delta := s.last-x
		s.last = x
		if pos <= 128 && delta < 0 {
			s.edge = min(s.edge,0)+delta
		} else if pos >= limit-128 && delta > 0 {
			s.edge = max(s.edge,0)+delta
		} else {
			s.edge = 0
		}
		if abs(s.edge) >= 80*256 {
			period = 1 if s.edge > 0 else -1
			s.edge = 0
		}
		return clamp(pos+delta,0,limit),period
	case .Up,.Cancel:
		s^ = {}
	case .Wheel:
		if s.held {return pos,0}
		dx := y if x == 0 && shift else x
		return clamp(pos-dx,0,limit),0
	}
	return pos,0
}

// Match GPUI stop_propagation only when the chart actually moved.
page_delta :: proc(before, after, dy: i64) -> i64 {
	return dy if before == after else 0
}
