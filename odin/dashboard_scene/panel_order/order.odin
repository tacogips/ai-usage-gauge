package panel_order

Panel :: enum u8 { None, Overview, Subscription, Charts, Detail }
Order :: [4]Panel
DEFAULT :: Order{.Overview, .Subscription, .Charts, .Detail}
Gesture :: struct { source, over: Panel, dragged: bool }
Action :: enum u8 { Down, Drag, Up, Cancel }

valid :: proc(o: Order) -> bool {
	seen: bit_set[Panel]
	for p in o {
		if p < .Overview || p > .Detail || p in seen {return false}
		seen += {p}
	}
	return true
}

resolve :: proc(o: Order) -> Order {
	return o if valid(o) else DEFAULT
}

// The zero order is the default until the first successful drop.
step :: proc(order: ^Order, g: ^Gesture, action: Action, target: Panel) -> bool {
	switch action {
	case .Down:
		g^ = {source = target}
	case .Drag:
		if g.source != .None {
			g.dragged = true
			g.over = target
		}
	case .Cancel:
		g^ = {}
	case .Up:
		src, dragged := g.source, g.dragged
		g^ = {}
		if !dragged || src == .None || target == .None || src == target {return false}
		o := resolve(order^)
		from, to := -1, -1
		for p,i in o {
			if p == src {from = i}
			if p == target {to = i}
		}
		if from < 0 || to < 0 {return false}
		dir := 1 if from < to else -1
		for from != to {
			next := from + dir
			o[from], o[next] = o[next], o[from]
			from = next
		}
		order^ = o
		return true
	}
	return false
}

// Stable v1 wire IDs. Never deserialize arbitrary bytes into an enum.
Record :: [4]u8

encode :: proc(o: Order) -> (data: Record, ok: bool) {
	if !valid(o) {return {},false}
	for p,i in o {
		switch p {
		case .Overview: data[i] = '1'
		case .Subscription: data[i] = '2'
		case .Charts: data[i] = '3'
		case .Detail: data[i] = '4'
		case .None: return {},false
		}
	}
	return data,true
}

decode :: proc(data: []u8) -> (o: Order, ok: bool) {
	if len(data) != len(o) {return {},false}
	for v,i in data {
		switch v {
		case '1': o[i] = .Overview
		case '2': o[i] = .Subscription
		case '3': o[i] = .Charts
		case '4': o[i] = .Detail
		case: return {},false
		}
	}
	if !valid(o) {return {},false}
	return o,true
}
