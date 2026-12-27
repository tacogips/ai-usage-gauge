package panel_order

Panel :: enum u8 { None, Overview, Subscription, Charts, Detail, System }
Order :: struct {
	items: [5]Panel,
	left: bit_set[Panel], // next item shares this row
}
Side :: enum u8 { Before, After, Left, Right }
DEFAULT :: [5]Panel{.Overview, .Subscription, .Charts, .Detail, .System}
// Panels laid out right now. A pair that touches a hidden panel is not a
// visible row, so gestures must ignore it exactly as layout_compute does.
ALL_PANELS :: bit_set[Panel]{.Overview, .Subscription, .Charts, .Detail, .System}
Gesture :: struct { source, over: Panel, dragged: bool, side: Side }
Action :: enum u8 { Down, Drag, Up, Cancel, Scroll }

valid :: proc(o: Order) -> bool {
	seen: bit_set[Panel]
	if .None in o.left {return false}
	for p,i in o.items {
		if p in o.left && (i == len(o.items)-1 || o.items[i+1] in o.left) {return false}
		if p < .Overview || p > .System || p in seen {return false}
		seen += {p}
	}
	return true
}

resolve :: proc(o: Order) -> Order {
	return o if valid(o) else Order{items=DEFAULT}
}

// Item i shares a visible row with item i+1 (both among the first `live`
// items and in `visible`).
@(private)
paired :: proc(o: Order, i, live: int, visible: bit_set[Panel]) -> bool {
	return i >= 0 && i+1 < live && o.items[i] in o.left && o.items[i] in visible && o.items[i+1] in visible
}

// The zero order is the default until the first successful drop. `visible`
// names the panels that layout currently shows; pairing with any other panel
// is ignored when choosing the insertion point.
step :: proc(order: ^Order, g: ^Gesture, action: Action, target: Panel, side := Side.Before, visible := ALL_PANELS) -> bool {
	switch action {
	case .Down:
		g^ = {source = target}
	case .Drag:
		if g.source != .None {
			g.dragged = true
			g.over = target
			g.side = side
		}
	case .Scroll:
		// A wheel event moves the content, not the pointer capture.
		// Re-hit-test the destination on the next drag or release.
		g.over, g.side = .None, .Before
	case .Cancel:
		g^ = {}
	case .Up:
		src, dragged := g.source, g.dragged
		g^ = {}
		if !dragged || src == .None || target == .None || src == target {return false}
		o := resolve(order^)
		// Detach the source, preserving every other pair by identity.
		at, anchor := -1,-1
		for p,i in o.items {
			if p == src {
				at = i
				o.left -= {src}
				if i > 0 {o.left -= {o.items[i-1]}}
			}
			if p == target {anchor = i}
		}
		if at < 0 || anchor < 0 {return false}
		for i in at..<len(o.items)-1 {o.items[i] = o.items[i+1]}
		if at < anchor {anchor -= 1}
		if paired(o, anchor-1, len(o.items)-1, visible) {anchor -= 1}
		full := paired(o, anchor, len(o.items)-1, visible)
		if !full {
			// Drop pairing that only touched a hidden panel so the new
			// neighbour never inherits it.
			o.left -= {o.items[anchor]}
			if anchor > 0 {o.left -= {o.items[anchor-1]}}
			if side == .Left {o.left += {src}}
			if side == .Right {o.left += {target}}
		}
		if side == .After || side == .Right {anchor += 2 if full else 1}
		for i := len(o.items)-1; i > anchor; i -= 1 {o.items[i] = o.items[i-1]}
		o.items[anchor] = src
		if o == resolve(order^) || !valid(o) {return false}
		order^ = o
		return true
	}
	return false
}

// Stable v1 wire IDs. Never deserialize arbitrary bytes into an enum.
Record :: [5]u8
LEGACY_RECORD_LEN :: 4

encode :: proc(o: Order) -> (data: Record, ok: bool) {
	if !valid(o) {return {},false}
	for p,i in o.items {
		switch p {
		case .Overview: data[i] = '1'
		case .Subscription: data[i] = '2'
		case .Charts: data[i] = '3'
		case .Detail: data[i] = '4'
		case .System: data[i] = '5'
		case .None: return {},false
		}
		if p in o.left {data[i] += 16}
	}
	return data,true
}

decode :: proc(data: []u8) -> (o: Order, ok: bool) {
	if len(data) != len(o.items) && len(data) != LEGACY_RECORD_LEN {return {},false}
	if len(data) == LEGACY_RECORD_LEN {o.items[LEGACY_RECORD_LEN] = .System}
	for v,i in data {
		paired := v >= 'A' && v <= 'E'
		switch (v-16 if paired else v) {
		case '1': o.items[i] = .Overview
		case '2': o.items[i] = .Subscription
		case '3': o.items[i] = .Charts
		case '4': o.items[i] = .Detail
		case '5': o.items[i] = .System
		case: return {},false
		}
		if paired {o.left += {o.items[i]}}
	}
	if !valid(o) {return {},false}
	return o,true
}
